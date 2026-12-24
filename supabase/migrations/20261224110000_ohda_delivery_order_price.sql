-- ============================================================================
-- عهدة (Ohda) — سعر بند خاص بطلب التوصيل الحالي فقط.
--
-- المشكلة: ohda_parse_sale_items المشترك (طلب عميل/عهدة/توصيل) يرفض أي
-- سعر مختلف عن product_units.price_piasters، فتعديل سعر بند في طلب
-- توصيل كان إما يترفض أو يتعاد تسعيره بالأساسي عند المزامنة.
--
-- الحل الآمن، محصور في التوصيل فقط:
--   * parser خاص بالتوصيل (ohda_parse_delivery_items) يقبل مفتاحًا
--     واحدًا إضافيًا: order_unit_price_piasters (قروش صحيحة، 0..سقف).
--     أي مفتاح خصم/سعر آخر/مجهول يترفض زي ما هو. parser البيع
--     المشترك لا يتغيّر، فطلبات العملاء والعهدة تفضل تسعير سيرفر فقط.
--   * create_delivery_order أصلًا للمدير/السوبر فقط
--     (ohda_is_manager_or_super قبل أي parsing) — المندوب لا يقدر
--     ينشئ طلب توصيل ولا يفرض سعرًا. السعر الخاص لا يكتب أبدًا في
--     products/product_units؛ يتحفظ في delivery_order_items مع لقطة
--     السعر الأساسي ومن عدّله ومتى، والبنود immutable بالتريجر القائم.
--   * غياب المفتاح = السيرفر يسعّر بالأساسي الحالي وقت المزامنة
--     (سلوك الطابور الأوفلاين القديم كما هو). وجوده = السعر ده
--     بالظبط، حتى لو الأساسي اتغيّر بعد الإنشاء أوفلاين.
--   * idempotency أقوى: إعادة نفس client_op_id بنفس العميل/المندوب/
--     الملاحظة/البنود (بما فيها السعر الخاص) ترجع already_existed،
--     وأي اختلاف يترفض 23505 بدل ما يرجع الطلب القديم بصمت.
--   * أي تعديل سعر يسيب audit row بتفاصيل الأساسي مقابل سعر الطلب.
--
-- Idempotent: آمن يتشغّل مرتين (add column if not exists،
-- create or replace، constraint محمي بفحص وجوده).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1) أعمدة تدقيق السعر الخاص في بنود التوصيل
-- ----------------------------------------------------------------------------

alter table public.delivery_order_items
  add column if not exists base_unit_price_piasters bigint
    check (base_unit_price_piasters is null
           or base_unit_price_piasters >= 0),
  add column if not exists price_overridden boolean not null default false,
  add column if not exists price_override_by uuid
    references auth.users (id) on delete set null,
  add column if not exists price_override_at timestamptz;

-- بنود قديمة: الأساسي هو سعرها المسجل نفسه، ومفيش تعديل سعر فيها.
update public.delivery_order_items
   set base_unit_price_piasters = unit_price_piasters
 where base_unit_price_piasters is null;

alter table public.delivery_order_items
  alter column base_unit_price_piasters set not null;

do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'delivery_items_price_override_consistent'
                   and conrelid = 'public.delivery_order_items'::regclass) then
    alter table public.delivery_order_items
      add constraint delivery_items_price_override_consistent
      check (
        (price_overridden
           and unit_price_piasters <> base_unit_price_piasters
           and price_override_at is not null)
        or (not price_overridden and price_override_at is null)
      );
  end if;
end;
$$;

comment on column public.delivery_order_items.base_unit_price_piasters is
  'Snapshot of product_units.price_piasters at creation; never rewritten by an order-price override.';
comment on column public.delivery_order_items.price_overridden is
  'True when a manager/super set a unit price for this delivery order only (unit_price_piasters); the product base price is unchanged.';
comment on column public.delivery_order_items.price_override_by is
  'Manager/super who set the order-only price (null if that user is later deleted).';
comment on column public.delivery_order_items.price_override_at is
  'When the order-only price was set on the server.';

-- ----------------------------------------------------------------------------
-- 2) Parser بنود التوصيل: نفس تحققات parser البيع + سعر طلب اختياري
-- ----------------------------------------------------------------------------

create or replace function public.ohda_parse_delivery_items(
  p_business_id uuid, p_items jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_item      jsonb;
  v_lines     jsonb := '[]'::jsonb;
  v_product   public.products;
  v_unit      public.product_units;
  v_qty       numeric;
  v_key       text;
  v_override  bigint;
  v_effective bigint;
  v_seen      text[] := '{}';
  v_line_key  text;
  -- نفس سقف العميل (maxDeliveryUnitPricePiasters): 1,000,000 ج للوحدة.
  c_max_price constant bigint := 100000000;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'لازم صنف واحد على الأقل في الطلب'
      using errcode = '22023', hint = 'items_required';
  end if;
  if jsonb_array_length(p_items) > 200 then
    raise exception 'أصناف الطلب كتير زيادة (200 بالكتير)'
      using errcode = '22023', hint = 'too_many_items';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(v_item) <> 'object' then
      raise exception 'كل صنف لازم يكون object'
        using errcode = '22023', hint = 'invalid_items';
    end if;
    for v_key in select jsonb_object_keys(v_item) loop
      if v_key in ('discount', 'discount_piasters', 'discount_amount',
                   'خصم') then
        raise exception 'مفيش خصومات في عهدة'
          using errcode = '22023', hint = 'discount_not_allowed';
      end if;
      if v_key = 'unit_price_piasters' then
        raise exception 'سعر الطلب الخاص يتبعت في order_unit_price_piasters بس'
          using errcode = '22023', hint = 'invalid_items';
      end if;
      if v_key not in ('product_id', 'unit_id', 'quantity_units',
                       'quantity', 'base_quantity_pieces',
                       'order_unit_price_piasters') then
        raise exception 'حقل غير معروف في الصنف: %', v_key
          using errcode = '22023', hint = 'invalid_items';
      end if;
    end loop;

    select p.* into v_product from public.products p
     where p.id = public.ohda_uuid_or_null(v_item ->> 'product_id')
       and p.business_id = p_business_id;
    if not found then
      raise exception 'منتج مش موجود في النشاط ده'
        using errcode = 'P0002', hint = 'product_not_found';
    end if;
    if not v_product.active then
      raise exception 'المنتج ده موقوف ومينفعش يتباع: %', v_product.name
        using errcode = 'P0001', hint = 'product_inactive';
    end if;

    select u.* into v_unit from public.product_units u
     where u.id = public.ohda_uuid_or_null(v_item ->> 'unit_id')
       and u.product_id = v_product.id
       and u.business_id = p_business_id;
    if not found then
      raise exception 'لازم وحدة بيع صحيحة تابعة للمنتج: %', v_product.name
        using errcode = 'P0002', hint = 'unit_not_found';
    end if;
    if not v_unit.active then
      raise exception 'وحدة البيع دي موقوفة: %', v_unit.name
        using errcode = 'P0001', hint = 'unit_inactive';
    end if;

    v_line_key := v_product.id::text || '|' || v_unit.id::text;
    if v_line_key = any (v_seen) then
      raise exception 'الصنف مكرر بنفس الوحدة في الطلب: %', v_product.name
        using errcode = '22023', hint = 'duplicate_item';
    end if;
    v_seen := array_append(v_seen, v_line_key);

    if coalesce(v_item ->> 'quantity_units', v_item ->> 'quantity', '')
         !~ '^[0-9]+$' then
      raise exception 'الكمية لازم تكون عدد صحيح من الوحدات: %', v_product.name
        using errcode = '22023', hint = 'invalid_quantity';
    end if;
    v_qty := coalesce(v_item ->> 'quantity_units',
                      v_item ->> 'quantity')::numeric;
    if v_qty <= 0 or v_qty > 1000000 then
      raise exception 'الكمية لازم تكون بين 1 و1,000,000: %', v_product.name
        using errcode = '22023', hint = 'invalid_quantity';
    end if;
    if v_qty * v_unit.conversion_to_base > 2147483647 then
      raise exception 'الكمية بالقطع أكبر من الحد المسموح: %', v_product.name
        using errcode = '22023', hint = 'invalid_quantity';
    end if;
    if v_item ->> 'base_quantity_pieces' is not null
       and (v_item ->> 'base_quantity_pieces')::numeric
           <> v_qty * v_unit.conversion_to_base then
      raise exception 'الكمية بالقطع بيحسبها السيرفر من معامل التحويل'
        using errcode = '22023', hint = 'base_quantity_mismatch';
    end if;

    -- السعر الخاص بالطلب: رقم صحيح بالقرش فقط، بلا كسور ولا سالب.
    v_override := null;
    if v_item ? 'order_unit_price_piasters'
       and v_item -> 'order_unit_price_piasters' <> 'null'::jsonb then
      if jsonb_typeof(v_item -> 'order_unit_price_piasters') <> 'number'
         or (v_item ->> 'order_unit_price_piasters') !~ '^[0-9]+$'
         or char_length(v_item ->> 'order_unit_price_piasters') > 9 then
        raise exception 'سعر الطلب لازم يكون قروش صحيحة بين صفر و1,000,000 ج: %',
          v_product.name
          using errcode = '22023', hint = 'invalid_order_price';
      end if;
      v_override := (v_item ->> 'order_unit_price_piasters')::bigint;
      if v_override > c_max_price then
        raise exception 'سعر الطلب لازم يكون قروش صحيحة بين صفر و1,000,000 ج: %',
          v_product.name
          using errcode = '22023', hint = 'invalid_order_price';
      end if;
    end if;

    v_effective := coalesce(v_override, v_unit.price_piasters);
    if v_effective < 0 or v_effective > c_max_price then
      raise exception 'سعر الوحدة خارج الحد المسموح: %', v_product.name
        using errcode = '22023', hint = 'invalid_order_price';
    end if;
    if v_qty * v_effective > 9000000000000000 then
      raise exception 'إجمالي البند أكبر من الحد المسموح: %', v_product.name
        using errcode = '22023', hint = 'invalid_order_price';
    end if;

    v_lines := v_lines || jsonb_build_object(
      'product_id',              v_product.id,
      'unit_id',                 v_unit.id,
      'unit_kind',               v_unit.unit_kind,
      'unit_name',               v_unit.name,
      'quantity_units',          v_qty::integer,
      'conversion_to_base',      v_unit.conversion_to_base,
      'pieces_per_carton',       v_unit.pieces_per_carton,
      'dozens_per_carton',       v_unit.dozens_per_carton,
      'base_quantity_pieces',    (v_qty * v_unit.conversion_to_base)::integer,
      'base_unit_price_piasters', v_unit.price_piasters,
      'price_overridden',        v_override is not null
                                   and v_override <> v_unit.price_piasters,
      'unit_price_piasters',     v_effective,
      'total_piasters',          (v_qty::bigint * v_effective));
  end loop;

  return v_lines;
end;
$$;

-- ----------------------------------------------------------------------------
-- 3) مطابقة بنود إعادة الإرسال (idempotent retry) من غير إعادة تسعير:
--    بند بلا سعر خاص يطابق أي سعر أساسي اتسجل وقت الإنشاء (الأساسي
--    ممكن يكون اتغيّر بعدها)، وبند بسعر خاص لازم يطابق سعره بالظبط.
--    لا تتحقق من نشاط المنتج/الوحدة: إعادة إرسال طلب اتعمل خلاص
--    لازم تنجح حتى لو الصنف اتوقف بعدها.
-- ----------------------------------------------------------------------------

create or replace function public.ohda_delivery_items_match(
  p_delivery_id uuid, p_items jsonb)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare
  v_item  jsonb;
  v_key   text;
  v_bad   integer;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0
     or jsonb_array_length(p_items) > 200 then
    return false;
  end if;

  for v_item in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(v_item) <> 'object' then
      return false;
    end if;
    for v_key in select jsonb_object_keys(v_item) loop
      if v_key not in ('product_id', 'unit_id', 'quantity_units',
                       'quantity', 'base_quantity_pieces',
                       'order_unit_price_piasters') then
        return false;
      end if;
    end loop;
    if public.ohda_uuid_or_null(v_item ->> 'product_id') is null
       or public.ohda_uuid_or_null(v_item ->> 'unit_id') is null
       or coalesce(v_item ->> 'quantity_units', v_item ->> 'quantity', '')
            !~ '^[0-9]+$' then
      return false;
    end if;
    if v_item ? 'order_unit_price_piasters'
       and v_item -> 'order_unit_price_piasters' <> 'null'::jsonb
       and (jsonb_typeof(v_item -> 'order_unit_price_piasters') <> 'number'
            or (v_item ->> 'order_unit_price_piasters') !~ '^[0-9]+$'
            or char_length(v_item ->> 'order_unit_price_piasters') > 9) then
      return false;
    end if;
  end loop;

  if (select count(*) from public.delivery_order_items i
       where i.delivery_order_id = p_delivery_id)
     <> jsonb_array_length(p_items) then
    return false;
  end if;

  if exists (select 1 from jsonb_array_elements(p_items) e
              group by e ->> 'product_id', e ->> 'unit_id'
             having count(*) > 1) then
    return false;
  end if;

  select count(*) into v_bad
  from jsonb_array_elements(p_items) e
  where not exists (
    select 1 from public.delivery_order_items i
     where i.delivery_order_id = p_delivery_id
       and i.product_id = public.ohda_uuid_or_null(e ->> 'product_id')
       and i.unit_id = public.ohda_uuid_or_null(e ->> 'unit_id')
       and i.quantity_units
             = coalesce(e ->> 'quantity_units', e ->> 'quantity')::numeric
       and case
             when i.price_overridden then
               (e ->> 'order_unit_price_piasters') is not null
               and (e ->> 'order_unit_price_piasters')::bigint
                     = i.unit_price_piasters
             else
               (e ->> 'order_unit_price_piasters') is null
               or (e ->> 'order_unit_price_piasters')::bigint
                     = i.unit_price_piasters
           end);
  return v_bad = 0;
end;
$$;

-- ----------------------------------------------------------------------------
-- 4) create_delivery_order: نفس العقد والصلاحيات، بparser التوصيل
--    وحفظ لقطة الأساسي/السعر الخاص، وidempotency يتحقق من البنود.
-- ----------------------------------------------------------------------------

create or replace function public.create_delivery_order(
  p_client_op_id uuid,
  p_business_id uuid,
  p_customer_id uuid,
  p_rep_id uuid,
  p_items jsonb,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.delivery_orders;
  v_customer public.customers;
  v_lines jsonb;
  v_line jsonb;
  v_total bigint;
  v_delivery public.delivery_orders;
  v_note text := public.ohda_clean_note(p_note);
  v_id uuid := coalesce(p_client_op_id, gen_random_uuid());
  v_overrides jsonb;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_business_id is null or p_customer_id is null or p_rep_id is null then
    raise exception 'النشاط والعميل والمندوب مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  -- الصلاحية قبل أي parsing: سعر الطلب الخاص للمدير/السوبر بس،
  -- لأن إنشاء طلب التوصيل نفسه لهم بس.
  if not public.ohda_is_manager_or_super(p_business_id) then
    raise exception 'إنشاء طلبية التوصيل للمدير أو السوبر أدمن بس'
      using errcode = '42501', hint = 'manager_or_super_only';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  if p_client_op_id is not null then
    perform pg_advisory_xact_lock(
      hashtextextended('ohda:delivery:' || p_client_op_id::text, 0));
    select d.* into v_existing from public.delivery_orders d
     where d.id = p_client_op_id;
    if found then
      if v_existing.business_id = p_business_id
         and v_existing.customer_id = p_customer_id
         and v_existing.assigned_rep_id = p_rep_id
         and v_existing.note is not distinct from v_note
         and public.ohda_delivery_items_match(p_client_op_id, p_items) then
        return public.ohda_delivery_json(v_existing.id)
          || jsonb_build_object('already_existed', true);
      end if;
      raise exception 'client_op_id مستخدم في طلبية توصيل مختلفة'
        using errcode = '23505', hint = 'client_op_id_conflict';
    end if;
  end if;
  if not public.is_rep(p_business_id, p_rep_id) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode = '22023', hint = 'rep_not_active';
  end if;

  select c.* into v_customer from public.customers c
   where c.id = p_customer_id and c.business_id = p_business_id
  for update;
  if not found then
    raise exception 'العميل مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'customer_not_found';
  end if;
  if not v_customer.active then
    raise exception 'العميل ده موقوف ومينفعش التوصيل له'
      using errcode = 'P0001', hint = 'customer_inactive';
  end if;
  if v_customer.assigned_rep_id is not null
     and v_customer.assigned_rep_id <> p_rep_id then
    raise exception 'العميل مسند لمندوب تاني، غيّر الإسناد الأول'
      using errcode = '22023', hint = 'customer_assigned_to_other_rep';
  end if;
  if v_customer.assigned_rep_id is null then
    perform public.ohda_set_field_rpc();
    update public.customers set assigned_rep_id = p_rep_id
     where id = p_customer_id;
  end if;

  v_lines := public.ohda_parse_delivery_items(p_business_id, p_items);
  select coalesce(sum((l ->> 'total_piasters')::bigint), 0) into v_total
  from jsonb_array_elements(v_lines) l;

  insert into public.delivery_orders (
    id, business_id, customer_id, assigned_rep_id, total_piasters, status,
    note, created_by, client_created_at)
  values (
    v_id, p_business_id, p_customer_id, p_rep_id, v_total, 'pending',
    v_note, v_uid, p_client_created_at)
  returning * into v_delivery;

  for v_line in select value from jsonb_array_elements(v_lines) loop
    insert into public.delivery_order_items (
      delivery_order_id, product_id, unit_id, unit_kind, unit_name,
      quantity_units, conversion_to_base, pieces_per_carton,
      dozens_per_carton, base_quantity_pieces, unit_price_piasters,
      total_piasters, base_unit_price_piasters, price_overridden,
      price_override_by, price_override_at)
    values (
      v_delivery.id,
      (v_line ->> 'product_id')::uuid,
      (v_line ->> 'unit_id')::uuid,
      v_line ->> 'unit_kind',
      v_line ->> 'unit_name',
      (v_line ->> 'quantity_units')::integer,
      (v_line ->> 'conversion_to_base')::integer,
      nullif(v_line ->> 'pieces_per_carton', '')::integer,
      nullif(v_line ->> 'dozens_per_carton', '')::numeric,
      (v_line ->> 'base_quantity_pieces')::integer,
      (v_line ->> 'unit_price_piasters')::bigint,
      (v_line ->> 'total_piasters')::bigint,
      (v_line ->> 'base_unit_price_piasters')::bigint,
      (v_line ->> 'price_overridden')::boolean,
      case when (v_line ->> 'price_overridden')::boolean
           then v_uid end,
      case when (v_line ->> 'price_overridden')::boolean
           then now() end);
  end loop;

  select coalesce(jsonb_agg(jsonb_build_object(
           'product_id', l -> 'product_id',
           'unit_id', l -> 'unit_id',
           'base_unit_price_piasters',
             (l ->> 'base_unit_price_piasters')::bigint,
           'order_unit_price_piasters',
             (l ->> 'unit_price_piasters')::bigint)), '[]'::jsonb)
    into v_overrides
  from jsonb_array_elements(v_lines) l
  where (l ->> 'price_overridden')::boolean;

  if (public.is_super_admin() and not public.is_supplier(p_business_id))
     or jsonb_array_length(v_overrides) > 0 then
    perform public.ohda_write_audit(
      'create_delivery_order', 'delivery_order', v_delivery.id::text,
      p_business_id,
      jsonb_build_object('customer_id', p_customer_id,
                         'assigned_rep_id', p_rep_id,
                         'total_piasters', v_total,
                         'price_overrides', v_overrides));
  end if;

  return public.ohda_delivery_json(v_delivery.id)
    || jsonb_build_object('already_existed', false);
end;
$$;

-- ----------------------------------------------------------------------------
-- 5) صلاحيات التنفيذ: الـhelpers داخلية، والـRPC للمسجلين فقط
--    (فحص المدير/السوبر داخل الدالة نفسها).
-- ----------------------------------------------------------------------------

revoke execute on function
  public.ohda_parse_delivery_items(uuid, jsonb),
  public.ohda_delivery_items_match(uuid, jsonb)
from public, anon, authenticated;

revoke execute on function
  public.create_delivery_order(uuid, uuid, uuid, uuid, jsonb, text,
                               timestamptz)
from public, anon;
grant execute on function
  public.create_delivery_order(uuid, uuid, uuid, uuid, jsonb, text,
                               timestamptz)
to authenticated;

comment on function public.create_delivery_order(uuid, uuid, uuid, uuid, jsonb, text, timestamptz) is
  'Manager/super creates a separate delivery order for an assigned rep. Items may carry order_unit_price_piasters: an order-only unit price saved on delivery_order_items with the base snapshot, never changing product_units. No price key = server base price at sync time. Idempotent by client UUID with full payload match; delivering never deducts car custody.';
