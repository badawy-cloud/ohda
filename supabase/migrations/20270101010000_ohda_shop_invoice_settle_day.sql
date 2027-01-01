-- تسوية فاتورة المحل تتحسب بيوم التحصيل مش يوم الفاتورة.
-- قبل كده فاتورة من يوم تقفيله اتعتمد كانت مستحيلة التسوية
-- للأبد (التقفيل المعتمد ما بيترجعش): الكاش المحصّل ما يدخلش
-- أي تقفيل والآجل ما يبقاش دين عميل. دلوقتي الحارس على يوم
-- التسوية، وملخص التقفيل بيجمع فواتير المحل بيوم settled_at،
-- فيفضل يوم الفاتورة المعتمد ثابت والكاش يدخل يوم تحصيله.

create or replace function public.ohda_closing_summary(
  p_business_id uuid, p_rep_id uuid, p_closing_date date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_cash_sales bigint; v_transfer_sales bigint; v_credit_sales bigint;
  v_delivery_cash bigint; v_delivery_transfer bigint; v_delivery_credit bigint;
  v_coll_cash bigint; v_coll_transfer bigint;
  v_shop_cash bigint; v_shop_transfer bigint; v_shop_credit bigint;
  v_exp_submitted bigint; v_exp_approved bigint;
  v_gross_cash bigint; v_expenses bigint; v_custody jsonb;
begin
  select coalesce(sum(o.paid_piasters) filter (where o.paid_method='cash'),0),
         coalesce(sum(o.paid_piasters) filter (where o.paid_method='transfer'),0),
         coalesce(sum(o.debt_added_piasters),0)
    into v_cash_sales,v_transfer_sales,v_credit_sales
  from public.orders o
  where o.business_id=p_business_id and o.rep_id=p_rep_id
    and o.status='completed'
    and public.ohda_cairo_date(o.created_at)=p_closing_date;

  select coalesce(sum(d.paid_piasters) filter (where d.paid_method='cash'),0),
         coalesce(sum(d.paid_piasters) filter (where d.paid_method='transfer'),0),
         coalesce(sum(d.debt_added_piasters),0)
    into v_delivery_cash,v_delivery_transfer,v_delivery_credit
  from public.delivery_orders d
  where d.business_id=p_business_id and d.assigned_rep_id=p_rep_id
    and d.status='delivered'
    and public.ohda_cairo_date(d.delivered_at)=p_closing_date;

  select coalesce(sum(amount) filter (where method='cash'),0),
         coalesce(sum(amount) filter (where method='transfer'),0)
    into v_coll_cash,v_coll_transfer
  from (
    select -l.amount_piasters as amount, coalesce(l.payment_type,'cash') as method
    from public.customer_ledger l
    where l.business_id=p_business_id and l.rep_id=p_rep_id
      and l.type='collection' and l.reference_id is null
      and public.ohda_cairo_date(l.created_at)=p_closing_date
    union all
    select o.old_debt_collected_piasters, coalesce(o.paid_method,'cash')
    from public.orders o
    where o.business_id=p_business_id and o.rep_id=p_rep_id
      and o.status='completed' and o.old_debt_collected_piasters>0
      and public.ohda_cairo_date(o.created_at)=p_closing_date
  ) collections;

  select coalesce(sum(round(i.paid_amount*100)::bigint)
           filter (where i.paid_method='cash'),0),
         coalesce(sum(round(i.paid_amount*100)::bigint)
           filter (where i.paid_method='transfer'),0),
         coalesce(sum(round(i.remaining_amount*100)::bigint),0)
    into v_shop_cash,v_shop_transfer,v_shop_credit
  from public.invoices i
  where i.business_id=p_business_id and i.rep_id=p_rep_id
    and i.settlement_status='settled'
    and i.status <> 'cancelled'
    and coalesce(public.ohda_cairo_date(i.settled_at), i.invoice_date)=p_closing_date;

  select coalesce(sum(e.amount_piasters) filter (where e.status='submitted'),0),
         coalesce(sum(e.amount_piasters) filter (where e.status='approved'),0)
    into v_exp_submitted,v_exp_approved
  from public.expenses e
  where e.business_id=p_business_id and e.rep_id=p_rep_id
    and e.expense_date=p_closing_date and e.status in ('submitted','approved');

  v_expenses := v_exp_submitted+v_exp_approved;
  v_gross_cash := v_cash_sales+v_delivery_cash+v_coll_cash+v_shop_cash;
  select coalesce(jsonb_agg(jsonb_build_object(
           'product_id',p.id,'product_name',p.name,
           'balance_pieces',public.ohda_balance_pieces(p_business_id,p_rep_id,p.id))
           order by p.name),'[]'::jsonb)
    into v_custody from public.products p where p.business_id=p_business_id;

  return jsonb_build_object(
    'closing_date',p_closing_date,
    'cash_sales_piasters',v_cash_sales,
    'transfer_sales_piasters',v_transfer_sales,
    'credit_sales_piasters',v_credit_sales,
    'delivery_cash_piasters',v_delivery_cash,
    'delivery_transfer_piasters',v_delivery_transfer,
    'delivery_credit_piasters',v_delivery_credit,
    'shop_invoice_cash_piasters',v_shop_cash,
    'shop_invoice_transfer_piasters',v_shop_transfer,
    'shop_invoice_credit_piasters',v_shop_credit,
    'collections_cash_piasters',v_coll_cash,
    'collections_transfer_piasters',v_coll_transfer,
    'collections_total_piasters',v_coll_cash+v_coll_transfer,
    'expenses_piasters',v_expenses,
    'expenses_submitted_piasters',v_exp_submitted,
    'expenses_approved_piasters',v_exp_approved,
    'gross_cash_piasters',v_gross_cash,
    'net_cash_due_piasters',v_gross_cash-v_expenses,
    'transfer_total_piasters',v_transfer_sales+v_delivery_transfer+v_coll_transfer+v_shop_transfer,
    'credit_total_piasters',v_credit_sales+v_delivery_credit+v_shop_credit,
    'custody_snapshot',v_custody);
end;
$$;

create or replace function public.settle_shop_invoice(
  p_invoice_id uuid,
  p_paid_piasters bigint,
  p_paid_method text default 'cash',
  p_client_op_id text default null,
  p_client_created_at timestamptz default null
) returns public.invoices
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_invoice public.invoices;
  v_customer public.customers;
  v_total bigint;
  v_debt bigint;
  v_before bigint;
  v_after bigint;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  if p_client_op_id is null or char_length(btrim(p_client_op_id)) not between 1 and 128 then
    raise exception 'client_op_id مطلوب لتسوية فاتورة المحل'
      using errcode='22023', hint='client_op_id_required';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  select i.* into v_invoice from public.invoices i
   where i.id=p_invoice_id or i.client_op_id=p_invoice_id::text
   for update;
  if not found then
    -- الفاتورة الأوفلاين id بتاعها هو client_op_id قبل المزامنة.
    select i.* into v_invoice from public.invoices i
     where i.client_op_id = p_invoice_id::text for update;
  end if;
  if not found or not (v_invoice.rep_id=v_uid
                       or public.ohda_is_manager_or_super(v_invoice.business_id)) then
    raise exception 'فاتورة المحل مش موجودة' using errcode='P0002', hint='invoice_not_found';
  end if;
  if v_invoice.settlement_status='settled' then
    if v_invoice.settlement_client_op_id=btrim(p_client_op_id) then
      return v_invoice;
    end if;
    raise exception 'فاتورة المحل اتسوت قبل كده'
      using errcode='P0001', hint='invoice_already_settled';
  end if;
  if v_invoice.settlement_status <> 'unsettled'
     or v_invoice.status in ('cancelled','rejected') then
    raise exception 'فاتورة المحل دي لا يمكن تسويتها'
      using errcode='P0001', hint='invoice_not_settleable';
  end if;
  v_total := round(v_invoice.total_amount*100)::bigint;
  if p_paid_piasters is null or p_paid_piasters < 0 or p_paid_piasters > v_total then
    raise exception 'المدفوع لازم يكون بين صفر وقيمة الفاتورة'
      using errcode='22023', hint='invalid_paid_amount';
  end if;
  if p_paid_piasters > 0 and p_paid_method not in ('cash','transfer') then
    raise exception 'اختار كاش أو تحويل للجزء المدفوع'
      using errcode='22023', hint='invalid_paid_method';
  end if;
  if exists (select 1 from public.day_closings dc
             where dc.business_id=v_invoice.business_id
               and dc.rep_id=v_invoice.rep_id
               and dc.closing_date=public.ohda_cairo_date(coalesce(p_client_created_at, now()))
               and dc.status='approved' and not dc.needs_reapproval) then
    raise exception 'تقفيل اليوم ده معتمد — التسوية تحتاج إعادة اعتماد'
      using errcode='P0001', hint='closing_already_approved';
  end if;

  v_debt := v_total - p_paid_piasters;
  if v_debt > 0 then
    if v_invoice.customer_id is null then
      raise exception 'الآجل محتاج عميل مرتبط بالفاتورة'
        using errcode='22023', hint='customer_required_for_credit';
    end if;
    select c.* into v_customer from public.customers c
     where c.business_id=v_invoice.business_id and c.id=v_invoice.customer_id
     for update;
    v_before := v_customer.current_debt_piasters;
    v_after := v_before + v_debt;
    update public.customers
       set current_debt_piasters=v_after, updated_at=now()
     where business_id=v_invoice.business_id and id=v_invoice.customer_id;
    insert into public.customer_ledger (
      business_id, customer_id, rep_id, type, amount_piasters,
      balance_before_piasters, balance_after_piasters, payment_type,
      reference_id, client_op_id, note, created_by, client_created_at)
    values (
      v_invoice.business_id, v_invoice.customer_id, v_invoice.rep_id,
      'shop_invoice', v_debt, v_before, v_after,
      case when p_paid_piasters>0 then p_paid_method else null end,
      v_invoice.id, gen_random_uuid(),
      'آجل فاتورة محل يدوية — لا يخصم من عهدة العربية',
      v_uid, p_client_created_at);
  end if;

  perform set_config('ohda.settle_invoice','1',true);
  update public.invoices
     set paid_amount=p_paid_piasters::numeric/100,
         paid_method=case when p_paid_piasters>0 then p_paid_method else null end,
         settlement_status='settled',
         settled_at=coalesce(p_client_created_at, now()),
         settlement_client_op_id=btrim(p_client_op_id),
         updated_at=now()
   where id=v_invoice.id
  returning * into v_invoice;

  perform public.ohda_write_audit(
    'settle_shop_invoice','invoice',v_invoice.id::text,v_invoice.business_id,
    jsonb_build_object('rep_id',v_invoice.rep_id,
      'customer_id',v_invoice.customer_id,
      'paid_piasters',p_paid_piasters,'debt_piasters',v_debt,
      'paid_method',case when p_paid_piasters>0 then p_paid_method else null end));

  -- إشعار مديرين النشاط بالتحصيل (مرة واحدة: dedupe على id الفاتورة،
  -- ومسار إعادة المحاولة فوق بيرجع قبل ما يوصل هنا).
  perform public.ohda_notify_managers(
    v_invoice.business_id, 'shop_invoice_collected',
    'تسوية فاتورة محل',
    'فاتورة محل «' || v_invoice.shop_name || '» اتسوّت: '
      || case when p_paid_piasters > 0
              then 'مدفوع '
                   || to_char(p_paid_piasters::numeric/100,
                              'FM999999999990.00')
                   || ' جنيه '
                   || case p_paid_method when 'cash' then 'كاش'
                                          else 'تحويل' end
              else 'من غير دفع'
         end
      || case when v_debt > 0
              then '، وآجل '
                   || to_char(v_debt::numeric/100, 'FM999999999990.00')
                   || ' جنيه على العميل'
              else ''
         end
      || '.',
    jsonb_build_object(
      'business_id', v_invoice.business_id,
      'invoice_id', v_invoice.id,
      'customer_id', v_invoice.customer_id,
      'rep_id', v_invoice.rep_id,
      'paid_piasters', p_paid_piasters,
      'debt_piasters', v_debt,
      'paid_method', case when p_paid_piasters>0 then p_paid_method end),
    'shop_invoice_collected:' || v_invoice.id::text);
  return v_invoice;
end;
$$;
