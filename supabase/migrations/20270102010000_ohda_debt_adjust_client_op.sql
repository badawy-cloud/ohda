-- 2027-01-02: adjust_customer_debt ياخد p_client_op_id ويخزّنه في
-- قيد السجل بدل gen_random_uuid()، فدمج السجل في التطبيق يطابق
-- القيد المحلي المعلّق بصف السيرفر وما يظهرش القيد مرتين طول ما
-- العملية في الطابور والسيرفر نفّذها. اختياري (default null):
-- إصدارات قديمة ما تبعتوش تفضل شغالة زي ما هي.
drop function if exists public.adjust_customer_debt(
  uuid, uuid, bigint, text, timestamptz);

create or replace function public.adjust_customer_debt(
  p_business_id uuid,
  p_customer_id uuid,
  p_new_debt_piasters bigint,
  p_note text default null,
  p_client_created_at timestamptz default null,
  p_client_op_id uuid default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_customer public.customers;
  v_ledger public.customer_ledger;
  v_note text := public.ohda_clean_note(p_note);
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_business_id is null or p_customer_id is null then
    raise exception 'النشاط والعميل مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if not public.ohda_is_manager_or_super(p_business_id) then
    raise exception 'تعديل دين العميل بعد إنشائه للمدير أو السوبر أدمن بس'
      using errcode = '42501', hint = 'manager_or_super_only';
  end if;
  if p_new_debt_piasters is null or p_new_debt_piasters < 0 then
    raise exception 'الدين الجديد بالقرش لا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_amount';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);

  select c.* into v_customer from public.customers c
   where c.id = p_customer_id and c.business_id = p_business_id
  for update;
  if not found then
    raise exception 'العميل مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'customer_not_found';
  end if;

  -- إعادة إرسال نفس العملية (الرد ضاع بعد التنفيذ): القيد موجود
  -- بنفس client_op_id، فما نكتبش قيد تاني ولا نخبط في unique.
  if p_client_op_id is not null and exists (
    select 1 from public.customer_ledger l
     where l.client_op_id = p_client_op_id
       and l.customer_id = p_customer_id) then
    return jsonb_build_object(
      'customer_id', p_customer_id,
      'debt_before_piasters', v_customer.current_debt_piasters,
      'debt_after_piasters', v_customer.current_debt_piasters,
      'changed', false,
      'ledger_id', (select l.id from public.customer_ledger l
                     where l.client_op_id = p_client_op_id));
  end if;

  if v_customer.current_debt_piasters = p_new_debt_piasters then
    return jsonb_build_object(
      'customer_id', p_customer_id,
      'debt_before_piasters', v_customer.current_debt_piasters,
      'debt_after_piasters', v_customer.current_debt_piasters,
      'changed', false,
      'ledger_id', null);
  end if;

  perform public.ohda_set_debt_override();
  update public.customers
     set current_debt_piasters = p_new_debt_piasters
   where id = p_customer_id;

  insert into public.customer_ledger (
    business_id, customer_id, rep_id, type, amount_piasters,
    balance_before_piasters, balance_after_piasters, reference_id,
    client_op_id, note, created_by, client_created_at)
  values (
    p_business_id, p_customer_id, null, 'adjustment',
    p_new_debt_piasters - v_customer.current_debt_piasters,
    v_customer.current_debt_piasters, p_new_debt_piasters, null,
    coalesce(p_client_op_id, gen_random_uuid()), v_note, v_uid,
    p_client_created_at)
  returning * into v_ledger;

  perform public.ohda_write_audit(
    'adjust_customer_debt', 'customer', p_customer_id::text, p_business_id,
    jsonb_build_object(
      'debt_before_piasters', v_customer.current_debt_piasters,
      'debt_after_piasters', p_new_debt_piasters,
      'by_super_admin', public.is_super_admin()
                        and not public.is_supplier(p_business_id)));

  return jsonb_build_object(
    'customer_id', p_customer_id,
    'debt_before_piasters', v_customer.current_debt_piasters,
    'debt_after_piasters', p_new_debt_piasters,
    'changed', true,
    'ledger_id', v_ledger.id);
end;
$$;

revoke execute on function public.adjust_customer_debt(
  uuid, uuid, bigint, text, timestamptz, uuid)
  from public, anon;
grant execute on function public.adjust_customer_debt(
  uuid, uuid, bigint, text, timestamptz, uuid)
  to authenticated;
