-- تصليب صلاحيات: إيميل مؤكد، دعوات المسجلين، إلغاء فعلي، حركات المندوب.

create or replace function public.ohda_sync_user_access(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_email text;
  v_name text;
  v_is_super boolean := false;
  v_can_manage boolean := false;
  r record;
begin
  select lower(u.email),
         nullif(btrim(coalesce(u.raw_user_meta_data->>'full_name',
                               u.raw_user_meta_data->>'display_name','')),'')
    into v_email, v_name
  from auth.users u where u.id = p_user_id and u.email_confirmed_at is not null;
  if v_email is null then
    return jsonb_build_object('is_super_admin', false, 'can_create_business', false);
  end if;

  perform public.ohda_set_admin_override();
  insert into public.profiles(id, display_name)
  values (p_user_id, v_name)
  on conflict (id) do update
    set display_name = coalesce(public.profiles.display_name, excluded.display_name),
        updated_at = now();

  if exists (select 1 from public.platform_admin_emails e where e.email=v_email) then
    insert into public.platform_admins(user_id, created_by)
    values (p_user_id, p_user_id) on conflict (user_id) do nothing;
  end if;
  v_is_super := exists (select 1 from public.platform_admins pa where pa.user_id=p_user_id);
  update public.profiles set is_super_admin=v_is_super, updated_at=now()
   where id=p_user_id and is_super_admin is distinct from v_is_super;

  -- Manager grants attached to a business become supplier memberships.
  for r in
    select g.* from public.manager_grants g
    where g.email=v_email and g.active and g.business_id is not null and g.claimed_at is null
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'supplier',v_name,true)
    on conflict (business_id,user_id) do update
      set role='supplier', active=true, updated_at=now();
    update public.manager_grants
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  -- Rep invites become rep memberships unless already a manager there.
  for r in
    select i.* from public.rep_invites i
    where i.email=v_email and i.active and i.claimed_at is null
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'rep',v_name,true)
    on conflict (business_id,user_id) do update
      set active=true, updated_at=now()
      where public.business_members.role='rep';
    update public.rep_invites
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  v_can_manage := v_is_super
    or exists (select 1 from public.manager_grants g
               where g.email=v_email and g.active
                 and g.business_id is null and g.claimed_at is null)
    or exists (select 1 from public.business_members bm
               join public.businesses b on b.id=bm.business_id
               where bm.user_id=p_user_id and bm.role='supplier'
                 and bm.active and b.active);
  return jsonb_build_object(
    'user_id',p_user_id,'email',v_email,
    'is_super_admin',v_is_super,
    'can_create_business',v_can_manage);
end; $$;

do $$
begin
  if to_regclass('auth.users') is not null then
    begin
      execute 'drop trigger if exists ohda_on_auth_user_sync on auth.users';
      execute 'create trigger ohda_on_auth_user_sync
                 after insert or update of email, email_confirmed_at on auth.users
                 for each row execute function public.ohda_auth_user_sync()';
    exception when insufficient_privilege then
      raise notice 'ohda: auth sync trigger not created';
    end;
  end if;
end; $$;

create or replace function public.create_business(p_name text, p_display_name text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_uid uuid := auth.uid();
  v_business public.businesses;
  v_code text;
  v_attempt integer := 0;
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_access jsonb;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  v_access := public.ohda_sync_user_access(v_uid);
  if coalesce((v_access->>'can_create_business')::boolean,false) is not true then
    raise exception 'إنشاء نشاط للمديرين بس، اطلب من السوبر أدمن يضيفك مدير'
      using errcode='42501', hint='manager_only';
  end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 120 then
    raise exception 'اسم النشاط مطلوب' using errcode='22023', hint='invalid_name';
  end if;
  if p_display_name is null or char_length(btrim(p_display_name)) not between 1 and 80 then
    raise exception 'اسمك مطلوب' using errcode='22023', hint='invalid_display_name';
  end if;
  loop
    v_attempt := v_attempt + 1;
    select string_agg(substr(v_alphabet,
      (('x'||substr(md5(gen_random_uuid()::text),g*2-1,2))::bit(8)::integer % 31)+1,1),'')
      into v_code from generate_series(1,12) as g;
    begin
      insert into public.businesses(name,owner_id,invite_code)
      values (btrim(p_name),v_uid,v_code) returning * into v_business;
      exit;
    exception when unique_violation then
      if v_attempt >= 20 then
        raise exception 'تعذر إنشاء كود دعوة، حاول تاني'
          using errcode='P0001', hint='invite_code_generation_failed';
      end if;
    end;
  end loop;
  insert into public.business_members(business_id,user_id,role,display_name,active)
  values (v_business.id,v_uid,'supplier',btrim(p_display_name),true);
  update public.manager_grants
     set active=false, claimed_user_id=v_uid, claimed_at=now(), updated_at=now()
   where email=lower(coalesce(v_access->>'email',''))
     and business_id is null and active and claimed_at is null;
  perform public.ohda_set_admin_override();
  insert into public.profiles(id,display_name) values (v_uid,btrim(p_display_name))
  on conflict(id) do update set display_name=excluded.display_name,updated_at=now();
  return jsonb_build_object('business_id',v_business.id,'name',v_business.name,
    'invite_code',v_business.invite_code,'role','supplier');
end; $$;

create or replace function public.admin_add_manager(p_email text, p_business_id uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_actor uuid;
  v_email text;
  v_user_id uuid;
  v_grant public.manager_grants;
begin
  v_actor := public.ohda_require_super_admin();
  v_email := public.ohda_normalize_email(p_email);
  if p_business_id is not null and not exists
      (select 1 from public.businesses b where b.id=p_business_id) then
    raise exception 'النشاط مش موجود' using errcode='P0002', hint='business_not_found';
  end if;
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  insert into public.manager_grants(email,business_id,created_by,claimed_user_id,claimed_at,active)
  values (v_email,p_business_id,v_actor,null,null,true)
  on conflict (email, coalesce(business_id,'00000000-0000-0000-0000-000000000000'::uuid))
    where active
  do update set active=true, updated_at=now(),
                claimed_user_id=null, claimed_at=null
  returning * into v_grant;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('admin_add_manager','manager_grant',v_grant.id::text,
    p_business_id,jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('id',v_grant.id,'email',v_email,
    'business_id',p_business_id,'pending',v_user_id is null,'user_id',v_user_id);
end; $$;

create or replace function public.admin_cancel_manager_grant(p_grant_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_grant public.manager_grants;
begin
  perform public.ohda_require_super_admin();
  update public.manager_grants set active=false,updated_at=now()
   where id=p_grant_id and active returning * into v_grant;
  if not found then
    raise exception 'دعوة المدير مش موجودة أو اتلغت' using errcode='P0002', hint='grant_not_found';
  end if;
  if v_grant.business_id is not null and v_grant.claimed_user_id is not null then
    perform public.ohda_set_admin_override();
    update public.business_members set role='rep', updated_at=now()
     where business_id=v_grant.business_id
       and user_id=v_grant.claimed_user_id and role='supplier';
  end if;
  perform public.ohda_write_audit('admin_cancel_manager_grant','manager_grant',
    p_grant_id::text,v_grant.business_id,jsonb_build_object('changed',true));
  return jsonb_build_object('id',p_grant_id,'active',false);
end; $$;

create or replace function public.manager_add_rep(p_business_id uuid, p_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_uid uuid:=auth.uid(); v_email text; v_user_id uuid; v_invite public.rep_invites;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  if not public.is_supplier(p_business_id) then
    raise exception 'إضافة الموزعين للمدير صاحب النشاط بس'
      using errcode='42501', hint='manager_only';
  end if;
  v_email := public.ohda_normalize_email(p_email);
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  insert into public.rep_invites(business_id,email,created_by,claimed_user_id,claimed_at,active)
  values(p_business_id,v_email,v_uid,null,null,true)
  on conflict(business_id,email) do update
    set active=true,updated_at=now(),
        claimed_user_id=null, claimed_at=null
  returning * into v_invite;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('manager_add_rep','rep_invite',v_invite.id::text,
    p_business_id,jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('id',v_invite.id,'email',v_email,
    'business_id',p_business_id,'pending',true);
end; $$;

create or replace function public.manager_cancel_rep_invite(p_invite_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_invite public.rep_invites;
begin
  select i.* into v_invite from public.rep_invites i where i.id=p_invite_id;
  if not found or not public.is_supplier(v_invite.business_id) then
    raise exception 'دعوة الموزع مش موجودة في نشاطك' using errcode='P0002', hint='invite_not_found';
  end if;
  update public.rep_invites set active=false,updated_at=now() where id=p_invite_id;
  if v_invite.claimed_user_id is not null then
    perform public.ohda_set_admin_override();
    update public.business_members set active=false, updated_at=now()
     where business_id=v_invite.business_id
       and user_id=v_invite.claimed_user_id and role='rep';
  end if;
  perform public.ohda_write_audit('manager_cancel_rep_invite','rep_invite',
    p_invite_id::text,v_invite.business_id,jsonb_build_object('changed',true));
  return jsonb_build_object('id',p_invite_id,'active',false);
end; $$;

create or replace function public.admin_demote_manager(
  p_user_id uuid, p_business_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member       public.business_members;
  v_is_owner     boolean;
  v_other_active integer;
  v_prev_role    text;
begin
  perform public.ohda_require_super_admin();
  if p_user_id is null or p_business_id is null then
    raise exception 'حدد المستخدم والنشاط'
      using errcode = '22023', hint = 'invalid_params';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:business:' || p_business_id::text, 0));

  select bm.* into v_member
  from public.business_members bm
  where bm.business_id = p_business_id and bm.user_id = p_user_id
  for update;
  if not found then
    raise exception 'المستخدم مش عضو في النشاط ده'
      using errcode = 'P0002', hint = 'member_not_found';
  end if;
  v_prev_role := v_member.role;

  select exists (
    select 1 from public.businesses b
    where b.id = p_business_id and b.owner_id = p_user_id
  ) into v_is_owner;

  if v_member.role = 'supplier' and v_member.active then
    select count(*) into v_other_active
    from public.business_members bm
    where bm.business_id = p_business_id
      and bm.role = 'supplier' and bm.active
      and bm.user_id <> p_user_id;
    if v_other_active = 0 then
      raise exception 'مش هينفع تنزّل آخر مدير نشط في النشاط، رقّي مدير تاني الأول'
        using errcode = 'P0001', hint = 'last_active_manager';
    end if;
  end if;

  perform public.ohda_set_admin_override();
  update public.manager_grants g set active=false, updated_at=now()
   where g.business_id=p_business_id and g.active
     and (g.claimed_user_id=p_user_id
          or g.email=(select lower(u.email) from auth.users u where u.id=p_user_id));
  update public.business_members
     set role = 'rep', updated_at = now()
   where business_id = p_business_id and user_id = p_user_id
   returning * into v_member;

  perform public.ohda_write_audit(
    'admin_demote_manager', 'user', p_user_id::text, p_business_id,
    jsonb_build_object(
      'previous_role', v_prev_role,
      'active', v_member.active,
      'was_owner', v_is_owner,
      'changed', v_prev_role <> 'rep'));

  return jsonb_build_object(
    'user_id', p_user_id, 'business_id', p_business_id,
    'role', 'rep', 'active', v_member.active, 'was_owner', v_is_owner);
end;
$$;

create or replace function public.guard_expense_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.id <> old.id or new.business_id <> old.business_id
     or new.rep_id <> old.rep_id
     or new.client_op_id <> old.client_op_id
     or new.created_at <> old.created_at
     or new.client_created_at is distinct from old.client_created_at then
    raise exception 'بيانات المصروف الأساسية لا تُغيّر'
      using errcode = '42501', hint = 'immutable_expense';
  end if;
  if auth.uid() is null then
    return new;
  end if;
  if auth.uid() = old.rep_id and public.is_rep(old.business_id, auth.uid()) then
    if old.status <> 'submitted' or new.status <> old.status then
      raise exception 'المصروف اتراجع خلاص ومينفعش يتعدل'
        using errcode = 'P0001', hint = 'expense_reviewed';
    end if;
    perform public.ohda_assert_day_open(
      old.business_id, old.rep_id, old.expense_date);
    perform public.ohda_assert_day_open(
      old.business_id, old.rep_id, new.expense_date);
    return new;
  end if;
  if public.is_supplier(old.business_id) then
    if old.status <> 'submitted'
       or new.status not in ('approved', 'rejected')
       or new.category <> old.category
       or new.amount_piasters <> old.amount_piasters
       or new.note is distinct from old.note
       or new.image_path is distinct from old.image_path
       or new.expense_date <> old.expense_date then
      raise exception 'المدير يعتمد أو يرفض المصروف بس من غير ما يغير بياناته'
        using errcode = '42501', hint = 'expense_review_only';
    end if;
    perform public.ohda_assert_day_open(
      old.business_id, old.rep_id, old.expense_date);
    return new;
  end if;
  raise exception 'مش مسموح تعدل المصروف ده'
    using errcode = '42501', hint = 'not_authorized';
end;
$$;

create or replace function public.record_movement(
  p_business_id uuid,
  p_rep_id uuid,
  p_product_id uuid,
  p_movement_type text,
  p_quantity_pieces integer,
  p_unit_price_piasters bigint default null,
  p_total_amount_piasters bigint default null,
  p_payment_type text default null,
  p_customer_name text default null,
  p_note text default null,
  p_client_op_id uuid default null,
  p_client_created_at timestamptz default null
)
returns public.movements
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.movements;
  v_product public.products;
  v_movement public.movements;
  v_unit_price bigint;
  v_total bigint;
  v_available bigint;
  v_needed bigint;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null then
    raise exception 'client_op_id مطلوب عشان ما تتكررش الحركة'
      using errcode = '22023', hint = 'client_op_id_required';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  if p_movement_type in ('sale', 'collection') then
    raise exception 'البيع والتحصيل من طلبات العميل عشان الدين يتسجل صح'
      using errcode = '22023', hint = 'use_order_rpc';
  end if;
  if p_movement_type is null or p_movement_type not in (
       'customer_return', 'supplier_return', 'damaged', 'adjustment') then
    raise exception 'نوع حركة غير صحيح'
      using errcode = '22023', hint = 'invalid_movement_type';
  end if;
  if p_movement_type = 'adjustment' then
    if not public.is_supplier(p_business_id) then
      raise exception 'تسوية المخزون للمدير بس'
        using errcode = '42501', hint = 'manager_only';
    end if;
  elsif not (public.is_supplier(p_business_id)
             or (v_uid = p_rep_id
                 and public.is_rep(p_business_id, v_uid))) then
    raise exception 'مش مسموح تسجل حركة هنا'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if not public.is_rep(p_business_id, p_rep_id) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode = '22023', hint = 'rep_not_active';
  end if;

  select m.* into v_existing from public.movements m
   where m.client_op_id = p_client_op_id::text;
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.rep_id = p_rep_id
       and v_existing.type = p_movement_type
       and v_existing.product_id is not distinct from p_product_id
       and v_existing.quantity = p_quantity_pieces then
      return v_existing;
    end if;
    raise exception 'client_op_id مستخدم في حركة مختلفة'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  if p_payment_type is not null
     and p_payment_type not in ('cash', 'credit', 'transfer') then
    raise exception 'طريقة دفع غير صحيحة'
      using errcode = '22023', hint = 'invalid_payment_type';
  end if;
  if (p_unit_price_piasters is not null and p_unit_price_piasters < 0)
     or (p_total_amount_piasters is not null
         and p_total_amount_piasters < 0) then
    raise exception 'السعر/الإجمالي بالقرش لا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_amount';
  end if;
  if p_movement_type = 'adjustment' then
    if p_quantity_pieces is null or p_quantity_pieces = 0 then
      raise exception 'كمية التسوية بالقطع لازم تكون غير صفر'
        using errcode = '22023', hint = 'invalid_quantity';
    end if;
  elsif p_quantity_pieces is null or p_quantity_pieces <= 0 then
    raise exception 'الكمية بالقطع لازم تكون أكبر من صفر'
      using errcode = '22023', hint = 'invalid_quantity';
  end if;

  select p.* into v_product from public.products p
   where p.id = p_product_id and p.business_id = p_business_id;
  if not found then
    raise exception 'المنتج مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'product_not_found';
  end if;
  perform public.ohda_assert_day_open(
    p_business_id, p_rep_id, public.ohda_cairo_date(now()));

  v_unit_price := (select u.price_piasters from public.product_units u
      where u.product_id = p_product_id and u.unit_kind = 'piece');
  if p_unit_price_piasters is not null and v_unit_price is not null
     and p_unit_price_piasters <> v_unit_price then
    raise exception 'سعر الحركة من وحدات البيع المعتمدة'
      using errcode = '22023', hint = 'movement_price_mismatch';
  end if;
  v_total := case when v_unit_price is not null
         then abs(p_quantity_pieces)::bigint * v_unit_price end;
  if p_total_amount_piasters is not null and v_total is not null
     and p_total_amount_piasters <> v_total then
    raise exception 'إجمالي الحركة بيتحسب من السعر المعتمد'
      using errcode = '22023', hint = 'movement_total_mismatch';
  end if;
  if p_movement_type = 'customer_return'
     and not public.is_supplier(p_business_id) then
    select coalesce(sum(case when m.type='sale' then m.quantity
                             when m.type='customer_return' then -m.quantity
                             else 0 end),0)::bigint
      into v_available
    from public.movements m
    where m.business_id=p_business_id and m.rep_id=p_rep_id
      and m.product_id=p_product_id and m.type in ('sale','customer_return');
    if p_quantity_pieces::bigint > greatest(v_available,0) then
      raise exception 'مرتجع العميل أكبر من اللي اتباع من الصنف ده'
        using errcode = 'P0001', hint = 'return_exceeds_sales';
    end if;
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(p_business_id::text || ':' || p_rep_id::text
                     || ':' || p_product_id::text, 0));
  if p_movement_type in ('supplier_return', 'damaged')
     or (p_movement_type = 'adjustment' and p_quantity_pieces < 0) then
    v_needed := case when p_movement_type = 'adjustment'
                     then -p_quantity_pieces::bigint
                     else p_quantity_pieces::bigint end;
    v_available := public.ohda_balance_pieces(
      p_business_id, p_rep_id, p_product_id);
    if v_needed > v_available then
      raise exception 'الكمية أكبر من رصيد العربية بالقطع'
        using errcode = 'P0001',
              hint = 'insufficient_stock: available_pieces='
                     || v_available::text
                     || ' requested_pieces=' || v_needed::text;
    end if;
  end if;

  insert into public.movements (
    business_id, rep_id, product_id, type, quantity, unit_price,
    total_amount, payment_type, customer_name, note, client_op_id,
    created_by, client_created_at)
  values (
    p_business_id, p_rep_id, p_product_id, p_movement_type,
    p_quantity_pieces, v_unit_price, v_total, p_payment_type,
    nullif(btrim(coalesce(p_customer_name, '')), ''),
    public.ohda_clean_note(p_note), p_client_op_id::text, v_uid,
    p_client_created_at)
  returning * into v_movement;
  return v_movement;
end;
$$;

create or replace function public.reverse_movement(
  p_movement_id uuid,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns public.movements
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_orig public.movements;
  v_existing public.movements;
  v_reversal public.movements;
  v_delta bigint;
  v_rev_qty integer;
  v_available bigint;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);

  select m.* into v_orig from public.movements m where m.id = p_movement_id
  for update;
  if not found
     or not (public.is_supplier(v_orig.business_id)
             or (v_orig.rep_id = v_uid
                 and v_orig.created_by = v_uid
                 and v_orig.type <> 'adjustment'
                 and public.is_member(v_orig.business_id))) then
    raise exception 'الحركة مش موجودة'
      using errcode = 'P0002', hint = 'movement_not_found';
  end if;
  if v_orig.type = 'reversal' then
    raise exception 'حركة العكس نفسها لا يمكن عكسها'
      using errcode = 'P0001', hint = 'cannot_reverse_reversal';
  end if;
  if v_orig.order_id is not null then
    raise exception 'حركات الطلب بتتلغي من cancel_customer_order بس'
      using errcode = '22023', hint = 'use_cancel_order';
  end if;

  select m.* into v_existing from public.movements m
   where m.reverses_id = v_orig.id;
  if found then
    return v_existing;
  end if;
  perform public.ohda_assert_day_open(
    v_orig.business_id, v_orig.rep_id,
    public.ohda_cairo_date(v_orig.created_at));

  v_delta := case v_orig.type
               when 'sale'            then -v_orig.quantity::bigint
               when 'customer_return' then  v_orig.quantity::bigint
               when 'supplier_return' then -v_orig.quantity::bigint
               when 'damaged'         then -v_orig.quantity::bigint
               when 'collection'      then  0
               when 'adjustment'      then  v_orig.quantity::bigint
               else 0 end;
  v_rev_qty := (-v_delta)::integer;

  if v_orig.product_id is not null then
    perform pg_advisory_xact_lock(
      hashtextextended(v_orig.business_id::text || ':'
                       || v_orig.rep_id::text || ':'
                       || v_orig.product_id::text, 0));
    if v_rev_qty < 0 then
      v_available := public.ohda_balance_pieces(
        v_orig.business_id, v_orig.rep_id, v_orig.product_id);
      if v_available + v_rev_qty < 0 then
        raise exception 'العكس هيخلي رصيد العربية بالسالب'
          using errcode = 'P0001',
                hint = 'insufficient_stock_to_reverse: available_pieces='
                       || v_available::text;
      end if;
    end if;
  end if;

  insert into public.movements (
    business_id, rep_id, product_id, type, quantity, unit_price,
    total_amount, payment_type, customer_name, note, client_op_id,
    reverses_id, created_by, client_created_at, customer_id)
  values (
    v_orig.business_id, v_orig.rep_id, v_orig.product_id, 'reversal',
    v_rev_qty, v_orig.unit_price,
    case when v_orig.total_amount is null then null
         else -v_orig.total_amount end,
    v_orig.payment_type, v_orig.customer_name,
    coalesce(public.ohda_clean_note(p_note), 'عكس حركة'),
    'reversal:' || v_orig.id::text, v_orig.id, v_uid,
    p_client_created_at, v_orig.customer_id)
  returning * into v_reversal;
  return v_reversal;
end;
$$;

update public.manager_grants g
   set claimed_user_id=null, claimed_at=null, updated_at=now()
 where g.active and g.business_id is not null and g.claimed_at is not null
   and not exists (select 1 from public.business_members bm
                   join auth.users u on u.id=bm.user_id
                   where bm.business_id=g.business_id
                     and lower(u.email)=g.email and bm.role='supplier');
update public.rep_invites i
   set claimed_user_id=null, claimed_at=null, updated_at=now()
 where i.active and i.claimed_at is not null
   and not exists (select 1 from public.business_members bm
                   join auth.users u on u.id=bm.user_id
                   where bm.business_id=i.business_id
                     and lower(u.email)=i.email);
