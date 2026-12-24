-- ============================================================================
-- اختبار سعر بند طلب التوصيل الخاص بالطلب الحالي فقط.
--
-- يتشغّل بعد كل الـmigrations (خصوصًا 20261224110000) من Supabase
-- SQL Editor أو psql بدور مميّز (postgres) — لا يتشغّل عبر PostgREST
-- لأن fixtures بتتكتب في auth.users وبتضبط claims يدويًا.
-- كل حاجة داخل transaction وتنتهي بـrollback: مفيش بيانات بتفضل.
-- أي فشل يرمي exception برسالة تبدأ بـFAIL.
-- ============================================================================

begin;

do $$
declare
  v_manager  uuid := gen_random_uuid();
  v_rep      uuid := gen_random_uuid();
  v_business uuid;
  v_customer uuid;
  v_product1 uuid;
  v_product2 uuid;
  v_unit1    uuid;
  v_unit2    uuid;
  v_op       uuid := gen_random_uuid();
  v_op2      uuid := gen_random_uuid();
  v_items    jsonb;
  v_result   jsonb;
  v_item     public.delivery_order_items;
begin
  -- Fixtures من غير claims (مسار SQL editor الموثوق، الـguards بتعدّي).
  insert into auth.users (id, email) values
    (v_manager, 'ohda-test-manager-' || v_manager::text || '@example.invalid'),
    (v_rep,     'ohda-test-rep-'     || v_rep::text     || '@example.invalid')
  on conflict (id) do nothing;

  insert into public.businesses (name, owner_id, invite_code)
  values ('نشاط اختبار التوصيل', v_manager,
          'T' || substr(md5(gen_random_uuid()::text), 1, 12))
  returning id into v_business;

  insert into public.business_members (business_id, user_id, role, display_name)
  values (v_business, v_manager, 'supplier', 'مدير الاختبار'),
         (v_business, v_rep,     'rep',      'مندوب الاختبار');

  insert into public.customers (business_id, assigned_rep_id, name)
  values (v_business, v_rep, 'عميل اختبار التوصيل')
  returning id into v_customer;

  insert into public.products (business_id, name, unit, created_by)
  values (v_business, 'صنف اختبار أول', 'قطعة', v_manager)
  returning id into v_product1;
  insert into public.products (business_id, name, unit, created_by)
  values (v_business, 'صنف اختبار تاني', 'قطعة', v_manager)
  returning id into v_product2;

  -- وحدة القطعة بتتزرع تلقائيًا مع الصنف؛ نحط سعرها الأساسي.
  update public.product_units set price_piasters = 12000
   where product_id = v_product1 and unit_kind = 'piece'
  returning id into v_unit1;
  update public.product_units set price_piasters = 5000
   where product_id = v_product2 and unit_kind = 'piece'
  returning id into v_unit2;

  -- من هنا إحنا المدير.
  perform set_config('request.jwt.claim.sub', v_manager::text, true);
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', v_manager, 'role', 'authenticated')::text,
    true);

  -- 1) إنشاء بسعر خاص 100 ج بدل الأساسي 120 ج + بند بالأساسي.
  v_items := jsonb_build_array(
    jsonb_build_object('product_id', v_product1, 'unit_id', v_unit1,
                       'quantity_units', 2,
                       'order_unit_price_piasters', 10000),
    jsonb_build_object('product_id', v_product2, 'unit_id', v_unit2,
                       'quantity_units', 1));
  v_result := public.create_delivery_order(
    v_op, v_business, v_customer, v_rep, v_items, 'ملاحظة اختبار', now());
  if (v_result ->> 'already_existed')::boolean then
    raise exception 'FAIL: أول إنشاء رجع already_existed';
  end if;
  if (v_result -> 'delivery_order' ->> 'total_piasters')::bigint <> 25000 then
    raise exception 'FAIL: إجمالي الطلب مش 25000: %', v_result;
  end if;

  select i.* into v_item from public.delivery_order_items i
   where i.delivery_order_id = v_op and i.product_id = v_product1;
  if v_item.unit_price_piasters <> 10000
     or v_item.base_unit_price_piasters <> 12000
     or not v_item.price_overridden
     or v_item.price_override_by <> v_manager
     or v_item.price_override_at is null
     or v_item.total_piasters <> 20000 then
    raise exception 'FAIL: بند السعر الخاص مش محفوظ صح: %', to_jsonb(v_item);
  end if;
  if (select price_piasters from public.product_units where id = v_unit1)
       <> 12000 then
    raise exception 'FAIL: سعر المنتج الأساسي اتغيّر';
  end if;
  if not exists (select 1 from public.audit_log a
                  where a.target_id = v_op::text
                    and jsonb_array_length(a.details -> 'price_overrides') = 1) then
    raise exception 'FAIL: مفيش audit row لتعديل السعر';
  end if;

  -- 2) الأساسي يتغيّر بعد الإنشاء: إعادة نفس الحمولة idempotent
  --    (البند الخاص يطابق سعره، والبند العادي لا يعاد تسعيره).
  update public.product_units set price_piasters = 13000 where id = v_unit1;
  update public.product_units set price_piasters = 6000  where id = v_unit2;
  v_result := public.create_delivery_order(
    v_op, v_business, v_customer, v_rep, v_items, 'ملاحظة اختبار', now());
  if not (v_result ->> 'already_existed')::boolean then
    raise exception 'FAIL: إعادة نفس الحمولة مش already_existed';
  end if;
  if (select count(*) from public.delivery_orders where id = v_op) <> 1 then
    raise exception 'FAIL: إعادة الإرسال عملت طلب تاني';
  end if;

  -- 3) نفس client_op_id بسعر خاص مختلف = تعارض، مش رجوع صامت للقديم.
  begin
    perform public.create_delivery_order(
      v_op, v_business, v_customer, v_rep,
      jsonb_build_array(
        jsonb_build_object('product_id', v_product1, 'unit_id', v_unit1,
                           'quantity_units', 2,
                           'order_unit_price_piasters', 9000),
        jsonb_build_object('product_id', v_product2, 'unit_id', v_unit2,
                           'quantity_units', 1)),
      'ملاحظة اختبار', now());
    raise exception 'FAIL: تعارض client_op_id ما اترفضش';
  exception when sqlstate '23505' then null;
  end;

  -- 4) المندوب لا ينشئ طلب توصيل ولا يفرض سعرًا.
  perform set_config('request.jwt.claim.sub', v_rep::text, true);
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', v_rep, 'role', 'authenticated')::text, true);
  begin
    perform public.create_delivery_order(
      gen_random_uuid(), v_business, v_customer, v_rep, v_items, null, now());
    raise exception 'FAIL: المندوب قدر ينشئ طلب توصيل';
  exception when sqlstate '42501' then null;
  end;
  perform set_config('request.jwt.claim.sub', v_manager::text, true);
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', v_manager, 'role', 'authenticated')::text,
    true);

  -- 5) خصم / مفتاح سعر غلط / سعر كسري / فوق السقف: كله يترفض.
  begin
    perform public.create_delivery_order(
      gen_random_uuid(), v_business, v_customer, v_rep,
      jsonb_build_array(jsonb_build_object(
        'product_id', v_product1, 'unit_id', v_unit1, 'quantity_units', 1,
        'discount_piasters', 100)), null, now());
    raise exception 'FAIL: مفتاح الخصم ما اترفضش';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform public.create_delivery_order(
      gen_random_uuid(), v_business, v_customer, v_rep,
      jsonb_build_array(jsonb_build_object(
        'product_id', v_product1, 'unit_id', v_unit1, 'quantity_units', 1,
        'unit_price_piasters', 10000)), null, now());
    raise exception 'FAIL: unit_price_piasters ما اترفضش في التوصيل';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform public.create_delivery_order(
      gen_random_uuid(), v_business, v_customer, v_rep,
      jsonb_build_array(jsonb_build_object(
        'product_id', v_product1, 'unit_id', v_unit1, 'quantity_units', 1,
        'order_unit_price_piasters', 100.5)), null, now());
    raise exception 'FAIL: السعر الكسري ما اترفضش';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform public.create_delivery_order(
      gen_random_uuid(), v_business, v_customer, v_rep,
      jsonb_build_array(jsonb_build_object(
        'product_id', v_product1, 'unit_id', v_unit1, 'quantity_units', 1,
        'order_unit_price_piasters', 100000001)), null, now());
    raise exception 'FAIL: السعر فوق السقف ما اترفضش';
  exception when sqlstate '22023' then null;
  end;

  -- 6) parser البيع المشترك زي ما هو: سعر مختلف يترفض في طلب عميل/عهدة.
  begin
    perform public.ohda_parse_sale_items(v_business,
      jsonb_build_array(jsonb_build_object(
        'product_id', v_product1, 'unit_id', v_unit1, 'quantity_units', 1,
        'unit_price_piasters', 10000)));
    raise exception 'FAIL: parser البيع قبل سعر مختلف عن الأساسي';
  exception when sqlstate '22023' then null;
  end;

  -- 7) طلب بلا سعر خاص يتسعّر بالأساسي الحالي وقت الإنشاء/المزامنة.
  v_result := public.create_delivery_order(
    v_op2, v_business, v_customer, v_rep,
    jsonb_build_array(jsonb_build_object(
      'product_id', v_product1, 'unit_id', v_unit1, 'quantity_units', 1)),
    null, now());
  select i.* into v_item from public.delivery_order_items i
   where i.delivery_order_id = v_op2;
  if v_item.unit_price_piasters <> 13000
     or v_item.base_unit_price_piasters <> 13000
     or v_item.price_overridden then
    raise exception 'FAIL: البند العادي ما اتسعّرش بالأساسي الحالي: %',
      to_jsonb(v_item);
  end if;

  raise notice 'delivery_order_price_test: OK';
end;
$$;

rollback;
