-- عهدة — فاتورة محل يدوية من بضاعة المحل، لا تخصم عهدة العربية.
-- البنود وصف يدوي، والتسوية مرة واحدة: كاش/تحويل/آجل/جزئي.
alter table public.invoices
  add column if not exists customer_id uuid,
  add column if not exists manual_items jsonb not null default '[]'::jsonb,
  add column if not exists settlement_status text not null default 'legacy',
  add column if not exists paid_method text,
  add column if not exists settled_at timestamptz,
  add column if not exists settlement_client_op_id text,
  add column if not exists client_created_at timestamptz;

update public.invoices
set settlement_status = 'legacy'
where settlement_status is null;

alter table public.invoices
  drop constraint if exists invoices_settlement_status_check,
  drop constraint if exists invoices_paid_method_check,
  drop constraint if exists invoices_manual_items_check;
alter table public.invoices
  add constraint invoices_settlement_status_check
    check (settlement_status in ('unsettled','settled','legacy')),
  add constraint invoices_paid_method_check
    check (paid_method is null or paid_method in ('cash','transfer')),
  add constraint invoices_manual_items_check
    check (jsonb_typeof(manual_items) = 'array'
           and jsonb_array_length(manual_items) <= 100);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'invoices_business_customer_fk'
      and conrelid = 'public.invoices'::regclass
  ) then
    alter table public.invoices
      add constraint invoices_business_customer_fk
      foreign key (business_id, customer_id)
      references public.customers (business_id, id) on delete restrict;
  end if;
end;
$$;

create unique index if not exists uq_invoices_settlement_client_op_id
  on public.invoices (settlement_client_op_id)
  where settlement_client_op_id is not null;
create index if not exists idx_invoices_customer_date
  on public.invoices (customer_id, invoice_date desc)
  where customer_id is not null;

-- دفتر العميل: نوع مستقل لفاتورة المحل حتى لا تختلط ببيع العربية.
alter table public.customer_ledger
  drop constraint if exists customer_ledger_type_check;
alter table public.customer_ledger
  add constraint customer_ledger_type_check
  check (type in ('opening_balance','sale','collection','adjustment',
                  'delivery','cancellation','edit_reversal','edit_sale',
                  'edit_collection','shop_invoice'));

-- الحارس: يسمح بتسوية واحدة فقط، ويمنع رفض/إلغاء فاتورة اتسوت ماليًا.
create or replace function public.guard_invoice_change()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_content_changed boolean;
  v_settlement_changed boolean;
begin
  if tg_op = 'INSERT' then
    if v_uid is not null then
      if new.status <> 'pending' or new.review_note is not null
         or new.reviewed_by is not null or new.reviewed_at is not null then
        raise exception 'الفاتورة بتتسجل معلّقة الأول والمدير يراجعها'
          using errcode='42501', hint='invoice_must_start_pending';
      end if;
      if new.created_by is distinct from v_uid then
        raise exception 'created_by لازم يكون اللي بيسجل الفاتورة'
          using errcode='42501', hint='invoice_creator_mismatch';
      end if;
      if new.settlement_status <> 'unsettled'
         or new.customer_id is null
         or coalesce(new.paid_amount,0) <> 0
         or new.settled_at is not null
         or new.settlement_client_op_id is not null then
        raise exception 'تسوية فاتورة المحل تتم بعد إنشائها'
          using errcode='42501', hint='invoice_must_start_unsettled';
      end if;
    end if;
    return new;
  end if;

  if new.id <> old.id or new.business_id <> old.business_id
     or new.rep_id <> old.rep_id or new.client_op_id <> old.client_op_id
     or new.created_by is distinct from old.created_by
     or new.created_at <> old.created_at then
    raise exception 'بيانات هوية الفاتورة لا يمكن تغييرها'
      using errcode='42501', hint='immutable_invoice';
  end if;
  if old.status = 'cancelled' then
    raise exception 'الفاتورة الملغية لا يمكن تغييرها'
      using errcode='42501', hint='invoice_cancelled_terminal';
  end if;

  v_content_changed :=
       new.invoice_date is distinct from old.invoice_date
    or new.shop_name is distinct from old.shop_name
    or new.invoice_number is distinct from old.invoice_number
    or new.total_amount is distinct from old.total_amount
    or new.note is distinct from old.note
    or new.image_path is distinct from old.image_path
    or new.customer_id is distinct from old.customer_id
    or new.manual_items is distinct from old.manual_items;
  v_settlement_changed :=
       new.paid_amount is distinct from old.paid_amount
    or new.paid_method is distinct from old.paid_method
    or new.settlement_status is distinct from old.settlement_status
    or new.settled_at is distinct from old.settled_at
    or new.settlement_client_op_id is distinct from old.settlement_client_op_id;

  -- تسوية واحدة: صاحب الفاتورة أو مدير النشاط، والمحتوى ثابت.
  if old.settlement_status = 'unsettled'
     and new.settlement_status = 'settled'
     and new.status = old.status then
    if v_content_changed then
      raise exception 'التسوية لا تغيّر بنود أو قيمة الفاتورة'
        using errcode='42501', hint='invoice_content_locked_on_settle';
    end if;
    if v_uid is not null
       and coalesce(current_setting('ohda.settle_invoice', true),'') <> '1' then
      raise exception 'تسوية فاتورة المحل تتم من عملية التسوية بس عشان الدين والتقفيل يتحدثوا مرة واحدة'
        using errcode='42501', hint='invoice_settle_rpc_only';
    end if;
    if v_uid is not null
       and v_uid <> old.rep_id
       and not public.is_supplier(old.business_id) then
      raise exception 'تسوية فاتورة المحل لصاحبها أو مدير النشاط بس'
        using errcode='42501', hint='invoice_settle_not_authorized';
    end if;
    return new;
  end if;
  if v_settlement_changed then
    raise exception 'فاتورة المحل اتسوت قبل كده أو تسويتها غير مسموحة'
      using errcode='42501', hint='invoice_settlement_locked';
  end if;

  if (old.status='pending' and new.status='pending')
     or (old.status='rejected' and new.status in ('pending','rejected')) then
    if old.settlement_status = 'settled' and new.status = 'rejected' then
      raise exception 'فاتورة محل اتسوت ماليًا لا يمكن رفضها'
        using errcode='P0001', hint='settled_invoice_cannot_reject';
    end if;
    if v_uid is not null and v_uid <> old.rep_id then
      raise exception 'المندوب صاحب الفاتورة بس هو اللي يعدّلها'
        using errcode='42501', hint='only_rep_edits_invoice';
    end if;
    if old.settlement_status = 'settled' and v_content_changed then
      raise exception 'فاتورة محل اتسوت ماليًا لا يمكن تعديل محتواها'
        using errcode='42501', hint='settled_invoice_content_locked';
    end if;
    new.status := 'pending';
    new.review_note := null;
    new.reviewed_by := null;
    new.reviewed_at := null;
    return new;
  end if;

  if old.status='pending' and new.status in ('approved','rejected') then
    if v_content_changed then
      raise exception 'المراجعة لا تغيّر بيانات الفاتورة'
        using errcode='42501', hint='invoice_content_locked_on_review';
    end if;
    if old.settlement_status='settled' and new.status='rejected' then
      raise exception 'فاتورة محل اتسوت ماليًا لا يمكن رفضها'
        using errcode='P0001', hint='settled_invoice_cannot_reject';
    end if;
    if v_uid is not null and not public.is_supplier(old.business_id) then
      raise exception 'مراجعة الفواتير للمدير بس'
        using errcode='42501', hint='manager_only_review';
    end if;
    new.review_note := nullif(btrim(coalesce(new.review_note,'')),'');
    if new.status='rejected' and new.review_note is null then
      raise exception 'سبب الرفض مطلوب'
        using errcode='22023', hint='rejection_reason_required';
    end if;
    if v_uid is not null then
      new.reviewed_by := v_uid;
      new.reviewed_at := now();
    end if;
    return new;
  end if;

  if new.status='cancelled' and old.status in ('pending','rejected','approved') then
    if old.settlement_status='settled' then
      raise exception 'فاتورة محل اتسوت ماليًا لا يمكن إلغاؤها مباشرة'
        using errcode='P0001', hint='settled_invoice_cannot_cancel';
    end if;
    if v_content_changed then
      raise exception 'الإلغاء لا يغيّر بيانات الفاتورة'
        using errcode='42501', hint='invoice_content_locked_on_cancel';
    end if;
    new.review_note := nullif(btrim(coalesce(new.review_note,'')),'');
    if old.status='approved' then
      if v_uid is not null and not public.is_supplier(old.business_id) then
        raise exception 'إلغاء فاتورة معتمدة للمدير بس وبسبب مسجل'
          using errcode='42501', hint='manager_only_cancel_approved';
      end if;
      if new.review_note is null then
        raise exception 'سبب إلغاء الفاتورة المعتمدة مطلوب'
          using errcode='22023', hint='cancel_reason_required';
      end if;
    elsif v_uid is not null and v_uid <> old.rep_id then
      raise exception 'صاحب الفاتورة بس هو اللي يلغيها وهي معلّقة أو مرفوضة'
        using errcode='42501', hint='only_owner_cancels_invoice';
    end if;
    return new;
  end if;

  raise exception 'انتقال حالة الفاتورة ده غير مسموح'
    using errcode='42501', hint='invalid_invoice_transition';
end;
$$;

-- إنشاء فاتورة محل يدوية مرتبطة بعميل. لا علاقة لها بعهدة العربية.
create or replace function public.submit_shop_invoice(
  p_business_id uuid,
  p_invoice_date date,
  p_customer_id uuid,
  p_shop_name text,
  p_invoice_number text default null,
  p_total_piasters bigint default null,
  p_manual_items jsonb default '[]'::jsonb,
  p_note text default null,
  p_image_path text default null,
  p_client_op_id text default null,
  p_rep_id uuid default null,
  p_client_created_at timestamptz default null
) returns public.invoices
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_rep uuid := coalesce(p_rep_id, auth.uid());
  v_shop text := nullif(btrim(coalesce(p_shop_name,'')),'');
  v_items jsonb := coalesce(p_manual_items, '[]'::jsonb);
  v_items_total bigint := 0;
  v_item jsonb;
  v_existing public.invoices;
  v_invoice public.invoices;
  v_customer public.customers;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  if p_client_op_id is null or char_length(btrim(p_client_op_id)) not between 1 and 128 then
    raise exception 'client_op_id مطلوب عشان ما تتكررش الفاتورة'
      using errcode='22023', hint='client_op_id_required';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  if not (public.is_supplier(p_business_id)
          or (v_rep=v_uid and public.is_rep(p_business_id,v_uid))) then
    raise exception 'مش مسموح تسجل فاتورة محل هنا'
      using errcode='42501', hint='not_authorized';
  end if;
  if not public.is_rep(p_business_id,v_rep) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode='42501', hint='rep_not_active';
  end if;
  select c.* into v_customer from public.customers c
   where c.business_id=p_business_id and c.id=p_customer_id and c.active;
  if not found or (v_rep=v_uid and not public.is_supplier(p_business_id)
                   and coalesce(v_customer.assigned_rep_id,v_customer.created_by) <> v_uid) then
    raise exception 'العميل مش موجود في خط سير المندوب'
      using errcode='42501', hint='customer_not_assigned';
  end if;
  if p_invoice_date is null or p_invoice_date > public.ohda_cairo_date(now())
     or p_invoice_date < date '2020-01-01' then
    raise exception 'تاريخ فاتورة المحل غير صحيح'
      using errcode='22023', hint='invalid_invoice_date';
  end if;
  if v_shop is null then v_shop := v_customer.name; end if;
  if char_length(v_shop) > 160 then
    raise exception 'اسم المحل طويل زيادة' using errcode='22023', hint='invalid_shop_name';
  end if;
  if p_total_piasters is null or p_total_piasters <= 0 then
    raise exception 'قيمة فاتورة المحل مطلوبة وأكبر من صفر'
      using errcode='22023', hint='invalid_total_amount';
  end if;
  if jsonb_typeof(v_items) <> 'array' or jsonb_array_length(v_items) > 100 then
    raise exception 'بنود فاتورة المحل غير صحيحة'
      using errcode='22023', hint='invalid_manual_items';
  end if;
  for v_item in select value from jsonb_array_elements(v_items) loop
    if jsonb_typeof(v_item) <> 'object'
       or nullif(btrim(coalesce(v_item->>'description','')),'') is null
       or coalesce((v_item->>'quantity')::numeric,0) <= 0
       or coalesce((v_item->>'unit_price_piasters')::bigint,-1) < 0 then
      raise exception 'كل بند محتاج وصف وكمية وسعر'
        using errcode='22023', hint='invalid_manual_item';
    end if;
    v_items_total := v_items_total + round(
      (v_item->>'quantity')::numeric *
      (v_item->>'unit_price_piasters')::bigint)::bigint;
  end loop;
  if jsonb_array_length(v_items) > 0 and v_items_total <> p_total_piasters then
    raise exception 'مجموع البنود لازم يساوي قيمة فاتورة المحل'
      using errcode='22023', hint='manual_items_total_mismatch';
  end if;
  if jsonb_array_length(v_items)=0
     and nullif(btrim(coalesce(p_image_path,'')),'') is null
     and nullif(btrim(coalesce(p_note,'')),'') is null then
    raise exception 'اكتب بنود الفاتورة أو صوّرها وحط قيمتها'
      using errcode='22023', hint='invoice_items_or_photo_required';
  end if;

  select i.* into v_existing from public.invoices i
   where i.client_op_id=btrim(p_client_op_id);
  if found then
    if v_existing.business_id=p_business_id and v_existing.rep_id=v_rep
       and v_existing.customer_id=p_customer_id
       and v_existing.invoice_date=p_invoice_date
       and round(v_existing.total_amount*100)::bigint=p_total_piasters
       and v_existing.manual_items=v_items then
      return v_existing;
    end if;
    raise exception 'client_op_id مستخدم في فاتورة مختلفة'
      using errcode='23505', hint='client_op_id_conflict';
  end if;

  insert into public.invoices (
    business_id, rep_id, customer_id, invoice_date, shop_name,
    invoice_number, total_amount, paid_amount, manual_items,
    settlement_status, note, image_path, status, client_op_id,
    created_by, client_created_at)
  values (
    p_business_id, v_rep, p_customer_id, p_invoice_date, v_shop,
    nullif(btrim(coalesce(p_invoice_number,'')),''),
    p_total_piasters::numeric/100, 0, v_items, 'unsettled',
    nullif(btrim(coalesce(p_note,'')),''),
    nullif(btrim(coalesce(p_image_path,'')),'') , 'pending',
    btrim(p_client_op_id), v_uid, p_client_created_at)
  returning * into v_invoice;
  return v_invoice;
exception when unique_violation then
  select i.* into v_existing from public.invoices i
   where i.client_op_id=btrim(p_client_op_id);
  if found and v_existing.business_id=p_business_id
     and v_existing.customer_id=p_customer_id then
    return v_existing;
  end if;
  raise;
end;
$$;

-- تسوية مرة واحدة. الجزء غير المدفوع يزيد دين العميل ويسجل في الدفتر.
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
                       or public.is_supplier(v_invoice.business_id)) then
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
               and dc.closing_date=v_invoice.invoice_date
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
  return v_invoice;
end;
$$;

-- التقفيل: فواتير المحل المسوّاة تدخل كاش/تحويل/آجل مرة واحدة،
-- ولا تدخل العهدة ولا تخصم منها.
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
    and i.invoice_date=p_closing_date;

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

revoke execute on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) from public, anon;
revoke execute on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) from public, anon;
grant execute on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) to authenticated;
grant execute on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) to authenticated;

comment on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) is
  'Manual shop invoice from shop goods, handwritten items or photo+value; never deducts car custody.';
comment on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) is
  'One-time shop invoice settlement: cash/transfer/credit/partial; unpaid part increases customer debt once.';
