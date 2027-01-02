-- 2027-01-02: تحصيل الدين يسجل زيارة route_visit بنتيجة
-- 'collected' على السيرفر. قبل كده الزيارة كانت محلية بس في
-- التطبيق (الجدول ما بيقبلش غير purchased/no_purchase ودالة
-- التحصيل ما بتكتبش زيارة)، فبعد المزامنة بتختفي من ملف العميل
-- وعداد زيارات اليوم و«اتزار النهاردة»، والمدير ما يشوفهاش.
-- سبب عدم الشراء يفضل مطلوبًا لزيارات no_purchase بس.

do $$
declare
  v_con record;
begin
  for v_con in
    select conname from pg_constraint
     where conrelid = 'public.route_visits'::regclass
       and contype = 'c'
       and pg_get_constraintdef(oid) like '%result%'
  loop
    execute format('alter table public.route_visits drop constraint %I',
                   v_con.conname);
  end loop;
end $$;

alter table public.route_visits
  add constraint route_visits_result_check
    check (result in ('purchased', 'no_purchase', 'collected')),
  add constraint route_visits_no_purchase_reason_check
    check (result <> 'no_purchase' or reason is not null);

create or replace function public.collect_customer_debt(
  p_client_op_id uuid,
  p_business_id uuid,
  p_customer_id uuid,
  p_amount_piasters bigint,
  p_payment_type text default 'cash',
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_customer public.customers;
  v_ledger public.customer_ledger;
  v_movement public.movements;
  v_payment_type text := coalesce(
    nullif(btrim(coalesce(p_payment_type, '')), ''), 'cash');
  v_note text := public.ohda_clean_note(p_note);
  v_ledger_op uuid;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null or p_business_id is null
     or p_customer_id is null then
    raise exception 'client_op_id والنشاط والعميل مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  v_ledger_op := md5('ledger:collect:' || p_client_op_id::text)::uuid;
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:collect:' || p_client_op_id::text, 0));

  if not public.is_rep(p_business_id, v_uid) then
    raise exception 'تحصيل الدين للمندوب النشط في النشاط بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;

  select l.* into v_ledger from public.customer_ledger l
   where l.client_op_id = v_ledger_op;
  if found then
    if v_ledger.business_id = p_business_id
       and v_ledger.customer_id = p_customer_id
       and v_ledger.rep_id = v_uid
       and v_ledger.type = 'collection'
       and v_ledger.amount_piasters = -coalesce(p_amount_piasters, 0) then
      return jsonb_build_object(
        'customer_id', p_customer_id,
        'amount_piasters', -v_ledger.amount_piasters,
        'debt_before_piasters', v_ledger.balance_before_piasters,
        'debt_after_piasters', v_ledger.balance_after_piasters,
        'ledger_id', v_ledger.id,
        'already_existed', true);
    end if;
    raise exception 'client_op_id مستخدم في تحصيل مختلف'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  if v_payment_type not in ('cash', 'transfer') then
    raise exception 'تحصيل الدين كاش أو تحويل بس'
      using errcode = '22023', hint = 'invalid_payment_type';
  end if;
  if p_amount_piasters is null or p_amount_piasters <= 0 then
    raise exception 'مبلغ التحصيل بالقرش لازم يكون أكبر من صفر'
      using errcode = '22023', hint = 'invalid_amount';
  end if;
  perform public.ohda_assert_day_open(
    p_business_id, v_uid, public.ohda_cairo_date(now()));

  select c.* into v_customer from public.customers c
   where c.id = p_customer_id and c.business_id = p_business_id
  for update;
  if not found then
    raise exception 'العميل مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'customer_not_found';
  end if;
  if v_customer.assigned_rep_id is distinct from v_uid then
    raise exception 'العميل ده مش مسند ليك'
      using errcode = '42501', hint = 'customer_not_assigned';
  end if;
  if p_amount_piasters > v_customer.current_debt_piasters then
    raise exception 'مبلغ التحصيل أكبر من دين العميل الحالي'
      using errcode = '22023',
            hint = 'collection_exceeds_debt: current_debt_piasters='
                   || v_customer.current_debt_piasters::text;
  end if;

  insert into public.movements (
    business_id, rep_id, product_id, type, quantity, unit_price,
    total_amount, payment_type, customer_name, note, client_op_id,
    created_by, client_created_at, customer_id)
  values (
    p_business_id, v_uid, null, 'collection', 0, null, p_amount_piasters,
    v_payment_type, v_customer.name, v_note,
    'collect:' || p_client_op_id::text, v_uid, p_client_created_at,
    p_customer_id)
  returning * into v_movement;

  perform public.ohda_set_debt_override();
  update public.customers
     set current_debt_piasters = current_debt_piasters - p_amount_piasters
   where id = p_customer_id;

  insert into public.customer_ledger (
    business_id, customer_id, rep_id, type, amount_piasters,
    balance_before_piasters, balance_after_piasters, payment_type,
    reference_id, client_op_id, note, created_by, client_created_at)
  values (
    p_business_id, p_customer_id, v_uid, 'collection', -p_amount_piasters,
    v_customer.current_debt_piasters,
    v_customer.current_debt_piasters - p_amount_piasters,
    v_payment_type, null, v_ledger_op, v_note, v_uid, p_client_created_at)
  returning * into v_ledger;


  -- زيارة «تحصيل» على السيرفر زي زيارة الشراء: من غيرها الزيارة
  -- المحلية بتختفي بعد المزامنة من ملف العميل وعداد زيارات اليوم،
  -- والمدير ما يشوفهاش. نفس client_op_id فدمج التطبيق ما يكررهاش.
  insert into public.route_visits (
    business_id, customer_id, rep_id, result, reason, note, visited_at,
    client_op_id, client_created_at)
  values (
    p_business_id, p_customer_id, v_uid, 'collected', null,
    left('تحصيل ' ||
      regexp_replace(
        to_char(p_amount_piasters / 100.0, 'FM999999999990.00'),
        '\.?0+$', '') || ' ج' ||
      case when v_note is null then '' else ' — ' || v_note end, 1000),
    coalesce(p_client_created_at, now()), p_client_op_id,
    p_client_created_at)
  on conflict (client_op_id) do nothing;

  return jsonb_build_object(
    'customer_id', p_customer_id,
    'amount_piasters', p_amount_piasters,
    'payment_type', v_payment_type,
    'debt_before_piasters', v_ledger.balance_before_piasters,
    'debt_after_piasters', v_ledger.balance_after_piasters,
    'ledger_id', v_ledger.id,
    'movement_id', v_movement.id,
    'already_existed', false);
end;
$$;

revoke execute on function public.collect_customer_debt(
  uuid, uuid, uuid, bigint, text, text, timestamptz)
  from public, anon;
grant execute on function public.collect_customer_debt(
  uuid, uuid, uuid, bigint, text, text, timestamptz)
  to authenticated;
