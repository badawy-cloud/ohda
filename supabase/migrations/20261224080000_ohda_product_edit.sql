-- تعديل تفاصيل المنتج للمدير أو السوبر أدمن فقط، ذريًا مع وحدات البيع.
-- المخزون والفواتير القديمة لا يُمسّان: الأسعار والتحويلات الجديدة
-- تسري على العمليات الجديدة فقط لأن البنود القديمة محفوظة بلقطتها.
-- Idempotent: آمن لإعادة التشغيل ضمن ohda-all.sql.

-- الحارس: الإنشاء والحذف للسوبر فقط. التعديل للسوبر، أو للمدير/السوبر
-- من داخل RPC معتمد فقط (ohda.field_rpc) حتى لا يوجد تعديل مباشر جانبي.
create or replace function public.guard_product_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if auth.uid() is not null and not public.is_super_admin() then
      raise exception 'حذف الأصناف للسوبر أدمن بس'
        using errcode = '42501', hint = 'super_admin_only';
    end if;
    return old;
  end if;
  if tg_op = 'UPDATE'
     and (new.id <> old.id or new.business_id <> old.business_id
          or new.created_by is distinct from old.created_by
          or new.created_at <> old.created_at) then
    raise exception 'بيانات الصنف الأساسية لا تُغيّر'
      using errcode = '42501', hint = 'immutable_product';
  end if;
  if new.sale_price is not null then
    raise exception 'سعر الصنف بيتحط في وحدات البيع بالقرش، مش في الصنف'
      using errcode = '22023', hint = 'price_in_product_units';
  end if;
  if auth.uid() is not null then
    if tg_op = 'INSERT' then
      if not public.is_super_admin() then
        raise exception 'إنشاء الأصناف للسوبر أدمن بس'
          using errcode = '42501', hint = 'super_admin_only';
      end if;
      if new.created_by is distinct from auth.uid() then
        raise exception 'created_by لازم يكون السوبر أدمن المنشئ'
          using errcode = '42501', hint = 'creator_mismatch';
      end if;
    elsif tg_op = 'UPDATE' then
      if not public.is_super_admin()
         and not (coalesce(current_setting('ohda.field_rpc', true), '') = '1'
                  and public.ohda_is_manager_or_super(new.business_id)) then
        raise exception 'تعديل الأصناف للمدير أو السوبر أدمن بس'
          using errcode = '42501', hint = 'manager_or_super_only';
      end if;
    end if;
    if not public.ohda_business_active(new.business_id) then
      raise exception 'النشاط ده موقوف'
        using errcode = '42501', hint = 'business_inactive';
    end if;
  end if;
  new.base_unit := coalesce(nullif(btrim(coalesce(new.base_unit, '')), ''),
                            new.unit);
  return new;
end;
$$;

drop trigger if exists trg_products_guard on public.products;
create trigger trg_products_guard
  before insert or update or delete on public.products
  for each row execute function public.guard_product_change();

-- RLS: القراءة للأعضاء/السوبر، الإنشاء والحذف للسوبر، والتعديل
-- للمدير/السوبر (والحارس أعلاه يمنع تعديل المدير المباشر خارج RPC).
drop policy if exists ohda_products_update on public.products;
create policy ohda_products_update on public.products
  for update to authenticated
  using (public.ohda_is_manager_or_super(business_id))
  with check (public.ohda_is_manager_or_super(business_id));

create or replace function public.update_product_details(
  p_business_id uuid,
  p_product_id uuid,
  p_name text,
  p_sku text,
  p_category text default null,
  p_barcode text default null,
  p_base_unit text default 'قطعة',
  p_active boolean default true,
  p_piece_price_piasters bigint default null,
  p_dozen_price_piasters bigint default null,
  p_dozen_active boolean default false,
  p_carton_price_piasters bigint default null,
  p_carton_active boolean default false,
  p_pieces_per_carton integer default null,
  p_dozens_per_carton numeric default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_product public.products;
  v_name text := btrim(coalesce(p_name, ''));
  v_sku text := nullif(upper(btrim(coalesce(p_sku, ''))), '');
  v_category text := nullif(btrim(coalesce(p_category, '')), '');
  v_barcode text := nullif(btrim(coalesce(p_barcode, '')), '');
  v_base_unit text := coalesce(nullif(btrim(coalesce(p_base_unit, '')), ''),
                               'قطعة');
  v_units jsonb;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_business_id is null or p_product_id is null then
    raise exception 'حدد النشاط والمنتج'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if not public.ohda_is_manager_or_super(p_business_id) then
    raise exception 'تعديل الأصناف للمدير أو السوبر أدمن بس'
      using errcode = '42501', hint = 'manager_or_super_only';
  end if;
  if char_length(v_name) not between 1 and 160 then
    raise exception 'اكتب اسم المنتج'
      using errcode = '22023', hint = 'invalid_product_name';
  end if;
  if v_sku is null or char_length(v_sku) > 64 then
    raise exception 'اكتب كود المنتج (64 حرف بالكتير)'
      using errcode = '22023', hint = 'invalid_product_code';
  end if;
  if v_category is not null and char_length(v_category) > 80 then
    raise exception 'التصنيف طويل زيادة (80 حرف بالكتير)'
      using errcode = '22023', hint = 'invalid_category';
  end if;
  if v_barcode is not null and char_length(v_barcode) > 64 then
    raise exception 'الباركود طويل زيادة (64 حرف بالكتير)'
      using errcode = '22023', hint = 'invalid_barcode';
  end if;
  if char_length(v_base_unit) > 40 then
    raise exception 'اسم الوحدة الأساسية طويل زيادة (40 حرف بالكتير)'
      using errcode = '22023', hint = 'invalid_base_unit';
  end if;
  if p_piece_price_piasters is null or p_piece_price_piasters < 0 then
    raise exception 'سعر القطعة مطلوب ولا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_price';
  end if;
  if coalesce(p_dozen_active, false)
     and (p_dozen_price_piasters is null or p_dozen_price_piasters < 0) then
    raise exception 'سعر الدستة مطلوب ولا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_price';
  end if;
  if coalesce(p_carton_active, false) then
    if p_carton_price_piasters is null or p_carton_price_piasters < 0 then
      raise exception 'سعر الكرتونة مطلوب ولا يمكن يكون سالب'
        using errcode = '22023', hint = 'invalid_price';
    end if;
    if p_pieces_per_carton is null and p_dozens_per_carton is not null then
      if p_dozens_per_carton * 12 <> trunc(p_dozens_per_carton * 12) then
        raise exception 'عدد القطع في الكرتونة لازم يكون عدد صحيح'
          using errcode = '22023', hint = 'carton_dozen_conflict';
      end if;
      p_pieces_per_carton := (p_dozens_per_carton * 12)::integer;
    end if;
    if p_pieces_per_carton is null or p_pieces_per_carton <= 0 then
      raise exception 'حدد عدد القطع في الكرتونة للصنف ده'
        using errcode = '22023', hint = 'pieces_per_carton_required';
    end if;
    if p_dozens_per_carton is not null
       and p_pieces_per_carton <> p_dozens_per_carton * 12 then
      raise exception 'تعارض: القطع في الكرتونة لازم تساوي الدستات × 12'
        using errcode = '22023', hint = 'carton_dozen_conflict';
    end if;
  end if;
  perform public.ohda_check_client_time(p_client_created_at);

  select p.* into v_product
    from public.products p
   where p.id = p_product_id and p.business_id = p_business_id
   for update;
  if not found then
    raise exception 'المنتج مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'product_not_found';
  end if;

  if exists (
    select 1 from public.products p
     where p.business_id = p_business_id
       and p.id <> p_product_id
       and upper(btrim(p.sku)) = v_sku
  ) then
    raise exception 'الكود ده مستخدم لمنتج تاني'
      using errcode = '23505', hint = 'duplicate_product_code';
  end if;
  if v_barcode is not null and exists (
    select 1 from public.products p
     where p.business_id = p_business_id
       and p.id <> p_product_id
       and p.barcode = v_barcode
  ) then
    raise exception 'الباركود ده مستخدم لمنتج تاني'
      using errcode = '23505', hint = 'duplicate_barcode';
  end if;

  perform public.ohda_set_field_rpc();

  update public.products
     set name = v_name,
         sku = v_sku,
         category = v_category,
         barcode = v_barcode,
         unit = v_base_unit,
         base_unit = v_base_unit,
         active = coalesce(p_active, true)
   where id = p_product_id and business_id = p_business_id
  returning * into v_product;

  insert into public.product_units (
    business_id, product_id, unit_kind, name, conversion_to_base,
    pieces_per_carton, dozens_per_carton, price_piasters, active,
    created_by, client_created_at)
  values (
    p_business_id, p_product_id, 'piece', v_base_unit, 1,
    null, null, p_piece_price_piasters, true, v_uid, p_client_created_at)
  on conflict (product_id, unit_kind) do update
    set name = excluded.name,
        conversion_to_base = 1,
        pieces_per_carton = null,
        dozens_per_carton = null,
        price_piasters = excluded.price_piasters,
        active = true,
        client_created_at = excluded.client_created_at;

  if coalesce(p_dozen_active, false) then
    insert into public.product_units (
      business_id, product_id, unit_kind, name, conversion_to_base,
      pieces_per_carton, dozens_per_carton, price_piasters, active,
      created_by, client_created_at)
    values (
      p_business_id, p_product_id, 'dozen', 'دستة', 12,
      null, null, p_dozen_price_piasters, true, v_uid, p_client_created_at)
    on conflict (product_id, unit_kind) do update
      set name = excluded.name,
          conversion_to_base = 12,
          pieces_per_carton = null,
          dozens_per_carton = null,
          price_piasters = excluded.price_piasters,
          active = true,
          client_created_at = excluded.client_created_at;
  else
    update public.product_units
       set active = false, client_created_at = p_client_created_at
     where product_id = p_product_id and unit_kind = 'dozen';
  end if;

  if coalesce(p_carton_active, false) then
    insert into public.product_units (
      business_id, product_id, unit_kind, name, conversion_to_base,
      pieces_per_carton, dozens_per_carton, price_piasters, active,
      created_by, client_created_at)
    values (
      p_business_id, p_product_id, 'carton', 'كرتونة', p_pieces_per_carton,
      p_pieces_per_carton, p_dozens_per_carton, p_carton_price_piasters,
      true, v_uid, p_client_created_at)
    on conflict (product_id, unit_kind) do update
      set name = excluded.name,
          conversion_to_base = excluded.conversion_to_base,
          pieces_per_carton = excluded.pieces_per_carton,
          dozens_per_carton = excluded.dozens_per_carton,
          price_piasters = excluded.price_piasters,
          active = true,
          client_created_at = excluded.client_created_at;
  else
    update public.product_units
       set active = false, client_created_at = p_client_created_at
     where product_id = p_product_id and unit_kind = 'carton';
  end if;

  select coalesce(jsonb_agg(to_jsonb(u) order by
           case u.unit_kind when 'carton' then 0
                            when 'dozen' then 1 else 2 end), '[]'::jsonb)
    into v_units
    from public.product_units u
   where u.business_id = p_business_id and u.product_id = p_product_id;

  perform public.ohda_write_audit(
    'update_product_details', 'product', v_product.id::text, p_business_id,
    jsonb_build_object(
      'name', v_product.name,
      'sku', v_product.sku,
      'active', v_product.active,
      'piece_price_piasters', p_piece_price_piasters,
      'dozen_active', coalesce(p_dozen_active, false),
      'dozen_price_piasters', p_dozen_price_piasters,
      'carton_active', coalesce(p_carton_active, false),
      'carton_price_piasters', p_carton_price_piasters,
      'pieces_per_carton', p_pieces_per_carton,
      'dozens_per_carton', p_dozens_per_carton));

  return jsonb_build_object(
    'product', to_jsonb(v_product), 'product_units', v_units);
end;
$$;

revoke execute on function public.update_product_details(
  uuid, uuid, text, text, text, text, text, boolean, bigint, bigint,
  boolean, bigint, boolean, integer, numeric, timestamptz)
from public, anon, authenticated;
grant execute on function public.update_product_details(
  uuid, uuid, text, text, text, text, text, boolean, bigint, bigint,
  boolean, bigint, boolean, integer, numeric, timestamptz)
to authenticated;

comment on function public.update_product_details(
  uuid, uuid, text, text, text, text, text, boolean, bigint, bigint,
  boolean, bigint, boolean, integer, numeric, timestamptz) is
  'Manager/super atomically edits product details and piece/dozen/carton units. Stock stays in pieces and old invoice snapshots are untouched.';
