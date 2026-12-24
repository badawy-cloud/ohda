-- ============================================================================
-- عهدة — Google/email auth roles correction
-- Runs after init + permissions + invoices. Idempotent.
-- * youssefbadawy5002@gmail.com is always super admin (seeded in DB).
-- * No first-claim/bootstrap path.
-- * Super admin can add managers by email before they register.
-- * Manager can add distributors/reps by email before they register.
-- ============================================================================

alter table public.profiles
  add column if not exists is_super_admin boolean not null default false;
update public.profiles set is_super_admin = false where is_super_admin is null;
alter table public.profiles alter column is_super_admin set default false;
alter table public.profiles alter column is_super_admin set not null;

create table if not exists public.platform_admin_emails (
  email text primary key check (email = lower(btrim(email)) and position('@' in email) > 1),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.manager_grants (
  id uuid primary key default gen_random_uuid(),
  email text not null check (email = lower(btrim(email)) and position('@' in email) > 1),
  business_id uuid references public.businesses(id) on delete cascade,
  created_by uuid references auth.users(id) on delete set null,
  claimed_user_id uuid references auth.users(id) on delete set null,
  claimed_at timestamptz,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists uq_manager_grants_email_business
  on public.manager_grants(email, coalesce(business_id, '00000000-0000-0000-0000-000000000000'::uuid))
  where active;

create table if not exists public.rep_invites (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  email text not null check (email = lower(btrim(email)) and position('@' in email) > 1),
  created_by uuid references auth.users(id) on delete set null,
  claimed_user_id uuid references auth.users(id) on delete set null,
  claimed_at timestamptz,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (business_id, email)
);
create index if not exists idx_rep_invites_email on public.rep_invites(email) where active;
create index if not exists idx_manager_grants_email on public.manager_grants(email) where active;

insert into public.platform_admin_emails(email)
values ('youssefbadawy5002@gmail.com')
on conflict (email) do nothing;

alter table public.platform_admin_emails enable row level security;
alter table public.manager_grants enable row level security;
alter table public.rep_invites enable row level security;
revoke all on public.platform_admin_emails, public.manager_grants, public.rep_invites
  from public, anon, authenticated;

-- A client can never flip profiles.is_super_admin directly.
create or replace function public.guard_profile_super_admin()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.is_super_admin
       and coalesce(current_setting('ohda.admin_override', true), '') <> '1'
       and auth.uid() is not null then
      raise exception 'صلاحية السوبر أدمن لا تُمنح من التطبيق مباشرة'
        using errcode='42501', hint='super_admin_protected';
    end if;
  elsif new.is_super_admin is distinct from old.is_super_admin
       and coalesce(current_setting('ohda.admin_override', true), '') <> '1'
       and auth.uid() is not null then
    raise exception 'صلاحية السوبر أدمن لا تُغيّر مباشرة'
      using errcode='42501', hint='super_admin_protected';
  end if;
  return new;
end; $$;
drop trigger if exists trg_profiles_super_admin_guard on public.profiles;
create trigger trg_profiles_super_admin_guard
before insert or update on public.profiles
for each row execute function public.guard_profile_super_admin();

create or replace function public.ohda_normalize_email(p_email text)
returns text language plpgsql immutable set search_path='' as $$
declare v_email text := lower(btrim(coalesce(p_email,'')));
begin
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'اكتب إيميل صحيح' using errcode='22023', hint='invalid_email';
  end if;
  return v_email;
end; $$;

-- Apply every pending grant for one auth user. Internal only.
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
  from auth.users u where u.id = p_user_id;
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
    where g.email=v_email and g.active and g.business_id is not null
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
    where i.email=v_email and i.active
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'rep',v_name,true)
    on conflict (business_id,user_id) do nothing;
    update public.rep_invites
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  v_can_manage := v_is_super
    or exists (select 1 from public.manager_grants g where g.email=v_email and g.active)
    or exists (select 1 from public.business_members bm
               where bm.user_id=p_user_id and bm.role='supplier' and bm.active);
  return jsonb_build_object(
    'user_id',p_user_id,'email',v_email,
    'is_super_admin',v_is_super,
    'can_create_business',v_can_manage);
end; $$;

create or replace function public.sync_my_access()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  if auth.uid() is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  return public.ohda_sync_user_access(auth.uid());
end; $$;

create or replace function public.ohda_auth_user_sync()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  begin
    perform public.ohda_sync_user_access(new.id);
  exception when others then
    -- Auth creation must not fail because of app profile sync; app calls
    -- sync_my_access() after every sign-in as the repair path.
    null;
  end;
  return new;
end; $$;

do $$
begin
  if to_regclass('auth.users') is not null then
    begin
      execute 'drop trigger if exists ohda_on_auth_user_sync on auth.users';
      execute 'create trigger ohda_on_auth_user_sync
                 after insert or update of email on auth.users
                 for each row execute function public.ohda_auth_user_sync()';
    exception when insufficient_privilege then
      raise notice 'ohda: auth sync trigger not created; sync_my_access repairs on sign-in';
    end;
  end if;
end; $$;

-- Backfill every existing account, including Youssef if already registered.
do $$
declare r record;
begin
  for r in select id from auth.users loop
    perform public.ohda_sync_user_access(r.id);
  end loop;
end; $$;

-- Remove the old first-claim path completely.
drop function if exists public.bootstrap_super_admin(text);

-- Only super admin / granted manager can create a business. A rep cannot
-- bypass the hierarchy by creating his own activity.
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
  perform public.ohda_set_admin_override();
  insert into public.profiles(id,display_name) values (v_uid,btrim(p_display_name))
  on conflict(id) do update set display_name=excluded.display_name,updated_at=now();
  return jsonb_build_object('business_id',v_business.id,'name',v_business.name,
    'invite_code',v_business.invite_code,'role','supplier');
end; $$;

-- Super admin adds a manager by email. Business is optional: without one,
-- the grant lets that person create his own activity as manager after signup.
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
  values (v_email,p_business_id,v_actor,v_user_id,
          case when v_user_id is null then null else now() end,true)
  on conflict (email, coalesce(business_id,'00000000-0000-0000-0000-000000000000'::uuid))
    where active
  do update set active=true, updated_at=now(),
                claimed_user_id=coalesce(public.manager_grants.claimed_user_id,excluded.claimed_user_id),
                claimed_at=coalesce(public.manager_grants.claimed_at,excluded.claimed_at)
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
  perform public.ohda_write_audit('admin_cancel_manager_grant','manager_grant',
    p_grant_id::text,v_grant.business_id,jsonb_build_object('changed',true));
  return jsonb_build_object('id',p_grant_id,'active',false);
end; $$;

create or replace function public.admin_add_super_admin_email(p_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_actor uuid; v_email text; v_user_id uuid;
begin
  v_actor := public.ohda_require_super_admin();
  v_email := public.ohda_normalize_email(p_email);
  insert into public.platform_admin_emails(email,created_by)
  values(v_email,v_actor) on conflict(email) do nothing;
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('admin_add_super_admin_email','user',
    coalesce(v_user_id::text,'pending'),null,
    jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('email',v_email,'pending',v_user_id is null,'user_id',v_user_id);
end; $$;

create or replace function public.admin_remove_super_admin_email(p_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_email text; v_user_id uuid;
begin
  perform public.ohda_require_super_admin();
  v_email := public.ohda_normalize_email(p_email);
  if v_email='youssefbadawy5002@gmail.com' then
    raise exception 'حساب مالك المنصة لا يمكن سحب السوبر أدمن منه'
      using errcode='42501', hint='owner_super_admin_protected';
  end if;
  delete from public.platform_admin_emails where email=v_email;
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  if v_user_id is not null then
    -- Explicit removal also removes a manually granted row, unless last admin.
    if (select count(*) from public.platform_admins) > 1 then
      delete from public.platform_admins where user_id=v_user_id;
    end if;
    perform public.ohda_sync_user_access(v_user_id);
  end if;
  perform public.ohda_write_audit('admin_remove_super_admin_email','user',
    coalesce(v_user_id::text,'pending'),null,jsonb_build_object('changed',true));
  return jsonb_build_object('email',v_email,'active',false);
end; $$;

-- Protect Youssef in the older grant/revoke RPC too, and keep profile in sync.
create or replace function public.admin_set_super_admin(p_user_id uuid, p_grant boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_uid uuid:=auth.uid(); v_is_admin boolean; v_total integer; v_changed boolean:=false; v_email text;
begin
  perform public.ohda_require_super_admin();
  if p_user_id is null or p_grant is null then
    raise exception 'حدد المستخدم والعملية' using errcode='22023', hint='invalid_params';
  end if;
  select lower(u.email) into v_email from auth.users u where u.id=p_user_id;
  if v_email is null then
    raise exception 'المستخدم مش موجود' using errcode='P0002', hint='user_not_found';
  end if;
  if not p_grant and v_email='youssefbadawy5002@gmail.com' then
    raise exception 'حساب مالك المنصة لا يمكن سحب السوبر أدمن منه'
      using errcode='42501', hint='owner_super_admin_protected';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('ohda:platform_admins',0));
  select exists(select 1 from public.platform_admins pa where pa.user_id=p_user_id) into v_is_admin;
  if p_grant and not v_is_admin then
    insert into public.platform_admins(user_id,created_by) values(p_user_id,v_uid)
    on conflict(user_id) do nothing; v_changed:=true;
  elsif not p_grant and v_is_admin then
    select count(*) into v_total from public.platform_admins;
    if v_total<=1 then
      raise exception 'مش هينفع تسحب آخر سوبر أدمن، عيّن واحد تاني الأول'
        using errcode='P0001', hint='last_super_admin';
    end if;
    delete from public.platform_admin_emails where email=v_email;
    delete from public.platform_admins where user_id=p_user_id; v_changed:=true;
  end if;
  perform public.ohda_sync_user_access(p_user_id);
  perform public.ohda_write_audit('admin_set_super_admin','user',p_user_id::text,null,
    jsonb_build_object('grant',p_grant,'changed',v_changed));
  return jsonb_build_object('user_id',p_user_id,'is_super_admin',p_grant,'changed',v_changed);
end; $$;

-- Manager adds distributor/rep by email to his own business.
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
  values(p_business_id,v_email,v_uid,v_user_id,
         case when v_user_id is null then null else now() end,true)
  on conflict(business_id,email) do update
    set active=true,updated_at=now(),
        claimed_user_id=coalesce(public.rep_invites.claimed_user_id,excluded.claimed_user_id),
        claimed_at=coalesce(public.rep_invites.claimed_at,excluded.claimed_at)
  returning * into v_invite;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('manager_add_rep','rep_invite',v_invite.id::text,
    p_business_id,jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('id',v_invite.id,'email',v_email,
    'business_id',p_business_id,'pending',v_user_id is null,'user_id',v_user_id);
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
  perform public.ohda_write_audit('manager_cancel_rep_invite','rep_invite',
    p_invite_id::text,v_invite.business_id,jsonb_build_object('changed',true));
  return jsonb_build_object('id',p_invite_id,'active',false);
end; $$;

create or replace function public.manager_pending_reps(p_business_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if not public.is_supplier(p_business_id) then
    raise exception 'القائمة دي لمدير النشاط بس' using errcode='42501', hint='manager_only';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id',i.id,'email',i.email,'pending',i.claimed_user_id is null,
      'created_at',i.created_at) order by i.created_at desc)
    from public.rep_invites i where i.business_id=p_business_id and i.active),'[]'::jsonb);
end; $$;

-- Extend overview with pending grants/invites while preserving old keys.
create or replace function public.admin_overview()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_result jsonb;
begin
  perform public.ohda_require_super_admin();
  select jsonb_build_object(
    'businesses_count',(select count(*) from public.businesses),
    'active_businesses_count',(select count(*) from public.businesses b where b.active),
    'managers_count',(select count(distinct bm.user_id) from public.business_members bm where bm.role='supplier' and bm.active),
    'reps_count',(select count(distinct bm.user_id) from public.business_members bm where bm.role='rep' and bm.active),
    'users_count',(select count(*) from auth.users),
    'super_admins_count',(select count(*) from public.platform_admins),
    'businesses',coalesce((select jsonb_agg(jsonb_build_object(
        'id',b.id,'name',b.name,'active',b.active,'owner_id',b.owner_id,
        'owner_name',(select p.display_name from public.profiles p where p.id=b.owner_id),
        'members_count',(select count(*) from public.business_members bm where bm.business_id=b.id),
        'managers_count',(select count(*) from public.business_members bm where bm.business_id=b.id and bm.role='supplier' and bm.active),
        'reps_count',(select count(*) from public.business_members bm where bm.business_id=b.id and bm.role='rep' and bm.active),
        'created_at',b.created_at) order by b.created_at) from public.businesses b),'[]'::jsonb),
    'users',coalesce((select jsonb_agg(jsonb_build_object(
        'id',u.id,'display_name',p.display_name,'email',u.email,
        'is_super_admin',pa.user_id is not null,'role',first_m.role,
        'active',first_m.active,'business_id',first_m.business_id,
        'memberships',coalesce(m.memberships,'[]'::jsonb),'created_at',u.created_at)
        order by u.created_at)
      from auth.users u
      left join public.profiles p on p.id=u.id
      left join public.platform_admins pa on pa.user_id=u.id
      left join lateral (select bm.role,bm.active,bm.business_id
        from public.business_members bm join public.businesses b on b.id=bm.business_id
        where bm.user_id=u.id order by b.created_at limit 1) first_m on true
      left join lateral (select jsonb_agg(jsonb_build_object(
          'business_id',bm.business_id,'business_name',b.name,
          'business_active',b.active,'role',bm.role,'active',bm.active)
          order by b.created_at) as memberships
        from public.business_members bm join public.businesses b on b.id=bm.business_id
        where bm.user_id=u.id) m on true),'[]'::jsonb),
    'pending_managers',coalesce((select jsonb_agg(jsonb_build_object(
        'id',g.id,'email',g.email,'business_id',g.business_id,
        'business_name',b.name,'pending',g.claimed_user_id is null,
        'created_at',g.created_at) order by g.created_at desc)
      from public.manager_grants g left join public.businesses b on b.id=g.business_id
      where g.active),'[]'::jsonb),
    'pending_reps',coalesce((select jsonb_agg(jsonb_build_object(
        'id',i.id,'email',i.email,'business_id',i.business_id,
        'business_name',b.name,'pending',i.claimed_user_id is null,
        'created_at',i.created_at) order by i.created_at desc)
      from public.rep_invites i join public.businesses b on b.id=i.business_id
      where i.active),'[]'::jsonb),
    'super_admin_emails',coalesce((select jsonb_agg(e.email order by e.created_at)
      from public.platform_admin_emails e),'[]'::jsonb)
  ) into v_result;
  return v_result;
end; $$;

revoke execute on function
  public.ohda_normalize_email(text),
  public.ohda_sync_user_access(uuid),
  public.ohda_auth_user_sync(),
  public.guard_profile_super_admin()
from public, anon, authenticated;
revoke execute on function
  public.sync_my_access(),
  public.admin_add_manager(text,uuid),
  public.admin_cancel_manager_grant(uuid),
  public.admin_add_super_admin_email(text),
  public.admin_remove_super_admin_email(text),
  public.manager_add_rep(uuid,text),
  public.manager_cancel_rep_invite(uuid),
  public.manager_pending_reps(uuid)
from public, anon, authenticated;
grant execute on function
  public.sync_my_access(),
  public.admin_add_manager(text,uuid),
  public.admin_cancel_manager_grant(uuid),
  public.admin_add_super_admin_email(text),
  public.admin_remove_super_admin_email(text),
  public.manager_add_rep(uuid,text),
  public.manager_cancel_rep_invite(uuid),
  public.manager_pending_reps(uuid)
to authenticated;

do $$ begin
  if exists(select 1 from pg_roles where rolname='service_role') then
    execute 'grant all on public.platform_admin_emails, public.manager_grants, public.rep_invites to service_role';
  end if;
end; $$;

comment on table public.platform_admin_emails is
  'Emails that are always super admin; seeded with platform owner. Written only by super-admin RPCs/SQL editor.';
comment on table public.manager_grants is
  'Manager grants by email, including before signup; optional business attachment.';
comment on table public.rep_invites is
  'Distributor/rep invites by email per business, including before signup.';
