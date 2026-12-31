-- عهدة — فاتورة المحل: المدير بس اللي ينشئها، والمندوب المعيّن هو اللي يحصّلها.
-- rep_id في invoices = المندوب المسؤول عن التحصيل (مش المنشئ؛ المنشئ created_by).
-- الإنشاء: مدير النشاط أو السوبر أدمن، وp_rep_id إلزامي (مندوب نشط في النشاط).
-- التحصيل (settle): المندوب المعيّن أو المدير/السوبر. إعادة التعيين: مدير/سوبر
-- لفاتورة لسه ما اتسوّتش، عبر reassign_shop_invoice بس.
-- كل اللي هنا idempotent وقابل لإعادة التشغيل (ohda-all.sql بيتطبق كله كل مرة).

-- ----------------------------------------------------------------------------
-- 1) أنواع إشعارات جديدة: تعيين فاتورة محل لمندوب + تحصيلها.
-- ----------------------------------------------------------------------------
alter table public.notification_events
  drop constraint if exists notification_events_type_check;
alter table public.notification_events
  add constraint notification_events_type_check
  check (type in ('delivery_new', 'delivery_cancelled',
                  'custody_issued', 'closing_approved',
                  'closing_returned', 'stock_alert', 'sync_rejected',
                  'order_edited',
                  'shop_invoice_assigned', 'shop_invoice_collected'));

-- ----------------------------------------------------------------------------
-- 2) مسار صورة الفاتورة: كان مربوط بمجلد المندوب الحالي
--    (<business_id>/<rep_id>/<file>)، وده كان هيمنع إعادة تعيين فاتورة ليها
--    صورة (الـ check بيتقيّم على الصف كله في أي update). الصورة بتفضل في
--    مكانها في التخزين؛ القيد الجديد بيطلب مجلد النشاط + مجلد وسيط شكله uuid
--    + اسم ملف، من غير ما يربطه بالمكلّف الحالي.
-- ----------------------------------------------------------------------------
alter table public.invoices
  drop constraint if exists invoices_image_path_check;
alter table public.invoices
  add constraint invoices_image_path_check
  check (image_path is null or (
    char_length(image_path) <= 512
    and image_path like business_id::text || '/%/%'
    and array_length(string_to_array(image_path, '/'), 1) = 3
    and split_part(image_path, '/', 2)
        ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    and split_part(image_path, '/', 3) not in ('', '.', '..')
  ));

-- سياسات تخزين صور الفواتير: نفس اللي في 20261224020000 مع إضافتين لازمتين
-- للتصميم الجديد: السوبر أدمن يرفع صورة فاتورة أنشأها في مجلد المندوب المعيّن،
-- والمندوب المعيّن حاليًا يقدر يقرأ صورة فاتورته حتى لو اترفعت في مجلد مندوب
-- تاني قبل إعادة التعيين.
drop policy if exists ohda_invoices_storage_select on storage.objects;
create policy ohda_invoices_storage_select on storage.objects
  for select to authenticated
  using (
    bucket_id = 'invoices'
    and array_length(storage.foldername(name), 1) = 2
    and (
      public.is_supplier(
        public.ohda_uuid_or_null((storage.foldername(name))[1]))
      or ((storage.foldername(name))[2] = auth.uid()::text
          and public.is_member(
            public.ohda_uuid_or_null((storage.foldername(name))[1])))
      or exists (
        select 1 from public.invoices i
        where i.image_path = name
          and i.rep_id = auth.uid()
          and public.is_member(i.business_id))
    )
  );

drop policy if exists ohda_invoices_storage_insert on storage.objects;
create policy ohda_invoices_storage_insert on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'invoices'
    and array_length(storage.foldername(name), 1) = 2
    and storage.filename(name) not in ('', '.', '..')
    and (
      -- rep uploads into his own folder only
      ((storage.foldername(name))[2] = auth.uid()::text
       and public.is_rep(
             public.ohda_uuid_or_null((storage.foldername(name))[1]),
             auth.uid()))
      -- manager/super uploads into the assigned rep's folder
      or (public.ohda_is_manager_or_super(
            public.ohda_uuid_or_null((storage.foldername(name))[1]))
          and public.is_rep(
            public.ohda_uuid_or_null((storage.foldername(name))[1]),
            public.ohda_uuid_or_null((storage.foldername(name))[2])))
    )
  );

-- ----------------------------------------------------------------------------
-- 3) الحارس: نسخة 20261225010000 بالحرف، بثلاثة تعديلات بس:
--    أ) تغيير rep_id مسموح فقط من reassign_shop_invoice (علم محلي
--       ohda.reassign_invoice='1') ولفاتورة لسه ما اتسوّتش ولا اتلغت/اترفضت،
--       ومن غير أي تغيير تاني في الصف (ما عدا updated_at بتاع الـ trigger).
--    ب) تسوية السوبر أدمن: كانت هتترفض هنا لأن الشرط كان is_supplier بس،
--       فبقى ohda_is_manager_or_super زي باقي عمليات المدير/السوبر.
--    ج) تعديل المحتوى والإلغاء للمدير/السوبر بس (ohda_is_manager_or_super):
--       المندوب المعيّن بيحصّل (settle) بس، ما يعدّلش بنود/قيمة/عميل/تاريخ/
--       محل/رقم/ملحوظة/صورة ولا يلغي. المدير/السوبر يعدّل المحتوى وهي
--       pending/rejected ولسه ما اتسوّتش (قفل المحتوى بعد التسوية زي ما هو)،
--       ويلغي (المعتمدة بسبب مسجل زي ما كان). فرعا التسوية والمراجعة
--       من غير تغيير تاني.
-- ----------------------------------------------------------------------------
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

  -- إعادة تعيين المندوب المكلّف بالتحصيل: من RPC إعادة التعيين بس.
  if new.rep_id is distinct from old.rep_id then
    if coalesce(current_setting('ohda.reassign_invoice', true),'') = '1'
       and old.settlement_status = 'unsettled'
       and old.status not in ('cancelled','rejected')
       and (to_jsonb(new) - 'rep_id' - 'updated_at')
           = (to_jsonb(old) - 'rep_id' - 'updated_at') then
      return new;
    end if;
    raise exception 'بيانات هوية الفاتورة لا يمكن تغييرها'
      using errcode='42501', hint='immutable_invoice';
  end if;
  if new.id <> old.id or new.business_id <> old.business_id
     or new.client_op_id <> old.client_op_id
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

  -- تسوية واحدة: المندوب المعيّن أو مدير النشاط/السوبر، والمحتوى ثابت.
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
       and not public.ohda_is_manager_or_super(old.business_id) then
      raise exception 'تسوية فاتورة المحل للمندوب المعيّن أو مدير النشاط بس'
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
    if v_uid is not null
       and not public.ohda_is_manager_or_super(old.business_id) then
      raise exception 'تعديل فاتورة المحل للمدير بس، والمندوب المعيّن بيحصّلها بس'
        using errcode='42501', hint='manager_only_edit_invoice';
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
      if v_uid is not null
         and not public.ohda_is_manager_or_super(old.business_id) then
        raise exception 'إلغاء فاتورة معتمدة للمدير بس وبسبب مسجل'
          using errcode='42501', hint='manager_only_cancel_approved';
      end if;
      if new.review_note is null then
        raise exception 'سبب إلغاء الفاتورة المعتمدة مطلوب'
          using errcode='22023', hint='cancel_reason_required';
      end if;
    elsif v_uid is not null
       and not public.ohda_is_manager_or_super(old.business_id) then
      raise exception 'إلغاء فاتورة المحل للمدير بس، والمندوب المعيّن بيحصّلها بس'
        using errcode='42501', hint='manager_only_cancel_invoice';
    end if;
    return new;
  end if;

  raise exception 'انتقال حالة الفاتورة ده غير مسموح'
    using errcode='42501', hint='invalid_invoice_transition';
end;
$$;

-- ----------------------------------------------------------------------------
-- 4) إشعار المندوب المعيّن بفاتورة محل (داخلي؛ dedupe بيمنع التكرار).
-- ----------------------------------------------------------------------------
create or replace function public.ohda_notify_shop_invoice_assigned(
  p_invoice public.invoices, p_dedupe_key text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.ohda_notify(
    p_invoice.business_id, p_invoice.rep_id, 'shop_invoice_assigned',
    'فاتورة محل للتحصيل',
    'المدير سجّل فاتورة محل «' || p_invoice.shop_name || '» بقيمة '
      || to_char(p_invoice.total_amount, 'FM999999999990.00')
      || ' جنيه وكلّفك بتحصيلها.',
    jsonb_build_object(
      'business_id', p_invoice.business_id,
      'invoice_id', p_invoice.id,
      'customer_id', p_invoice.customer_id,
      'rep_id', p_invoice.rep_id,
      'total_piasters', round(p_invoice.total_amount * 100)::bigint),
    p_dedupe_key);
end;
$$;

-- ----------------------------------------------------------------------------
-- 5) إنشاء فاتورة المحل: المدير/السوبر بس، والمندوب المعيّن إلزامي.
--    باقي التحقق والإيدمبوتنسي زي 20261225010000 بالحرف. العميل أي عميل
--    نشط في النشاط (مش شرط خط سير المندوب، لأن المنشئ هو المدير).
-- ----------------------------------------------------------------------------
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
  v_rep uuid := p_rep_id;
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
  if not public.ohda_is_manager_or_super(p_business_id) then
    raise exception 'إنشاء فاتورة المحل للمدير بس، والمندوب المعيّن هو اللي يحصّلها'
      using errcode='42501', hint='shop_invoice_manager_only';
  end if;
  if v_rep is null then
    raise exception 'اختار المندوب اللي هيحصّل فاتورة المحل'
      using errcode='22023', hint='shop_invoice_rep_required';
  end if;
  if not public.is_rep(p_business_id,v_rep) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode='42501', hint='rep_not_active';
  end if;
  select c.* into v_customer from public.customers c
   where c.business_id=p_business_id and c.id=p_customer_id and c.active;
  if not found then
    raise exception 'العميل مش موجود أو مش نشط في النشاط'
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
      -- إعادة المحاولة ما تكررش الإشعار: dedupe على id الفاتورة.
      perform public.ohda_notify_shop_invoice_assigned(
        v_existing, 'shop_invoice_assigned:' || v_existing.id::text);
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
  perform public.ohda_notify_shop_invoice_assigned(
    v_invoice, 'shop_invoice_assigned:' || v_invoice.id::text);
  return v_invoice;
exception when unique_violation then
  select i.* into v_existing from public.invoices i
   where i.client_op_id=btrim(p_client_op_id);
  if found and v_existing.business_id=p_business_id
     and v_existing.customer_id=p_customer_id then
    perform public.ohda_notify_shop_invoice_assigned(
      v_existing, 'shop_invoice_assigned:' || v_existing.id::text);
    return v_existing;
  end if;
  raise;
end;
$$;

-- ----------------------------------------------------------------------------
-- 6) تسوية/تحصيل فاتورة المحل: المندوب المعيّن أو المدير/السوبر، مرة واحدة.
--    زي 20261225010000 بالحرف ما عدا صلاحية السوبر وإشعار المديرين بعدها.
-- ----------------------------------------------------------------------------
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

-- ----------------------------------------------------------------------------
-- 7) إعادة تعيين فاتورة محل لمندوب تاني: مدير/سوبر بس، وفاتورة لسه ما
--    اتسوّتش ولا اتلغت/اترفضت، والمندوب الجديد نشط في النشاط.
--    نفس المندوب = no-op بيرجع الفاتورة زي ما هي من غير إشعار ولا تدقيق.
-- ----------------------------------------------------------------------------
create or replace function public.reassign_shop_invoice(
  p_invoice_id uuid,
  p_new_rep_id uuid
) returns public.invoices
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_invoice public.invoices;
  v_old_rep uuid;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  select i.* into v_invoice from public.invoices i
   where i.id = p_invoice_id
   for update;
  if not found
     or not public.ohda_is_manager_or_super(v_invoice.business_id) then
    raise exception 'فاتورة المحل مش موجودة' using errcode='P0002', hint='invoice_not_found';
  end if;
  if v_invoice.settlement_status <> 'unsettled'
     or v_invoice.status in ('cancelled','rejected') then
    raise exception 'فاتورة المحل دي لا يمكن إعادة تعيينها'
      using errcode='P0001', hint='invoice_not_reassignable';
  end if;
  if p_new_rep_id is null
     or not public.is_rep(v_invoice.business_id, p_new_rep_id) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode='42501', hint='rep_not_active';
  end if;
  if p_new_rep_id = v_invoice.rep_id then
    return v_invoice;
  end if;
  v_old_rep := v_invoice.rep_id;

  -- العلم المحلي ده هو اللي بيعدّي تغيير rep_id من الحارس، وبيتقفل على طول
  -- بعد الـ update عشان ما يفضلش مفتوح لباقي الترانزاكشن.
  perform set_config('ohda.reassign_invoice','1',true);
  update public.invoices
     set rep_id = p_new_rep_id
   where id = v_invoice.id
  returning * into v_invoice;
  perform set_config('ohda.reassign_invoice','',true);

  perform public.ohda_write_audit(
    'reassign_shop_invoice','invoice',v_invoice.id::text,v_invoice.business_id,
    jsonb_build_object('old_rep_id',v_old_rep,'new_rep_id',p_new_rep_id,
      'customer_id',v_invoice.customer_id,
      'total_piasters',round(v_invoice.total_amount*100)::bigint));
  -- dedupe فريد لكل إعادة تعيين فعلية (إعادة نفس الطلب no-op فوق،
  -- وإعادة التعيين رايح جاي بين مندوبين لازم تبلّغ كل مرة).
  perform public.ohda_notify_shop_invoice_assigned(
    v_invoice,
    'shop_invoice_assigned:' || v_invoice.id::text
      || ':reassign:' || gen_random_uuid()::text);
  return v_invoice;
end;
$$;

-- ----------------------------------------------------------------------------
-- 8) الصلاحيات: نفس نمط باقي الـ RPCs؛ المساعد الداخلي مش مكشوف.
-- ----------------------------------------------------------------------------
revoke execute on function public.ohda_notify_shop_invoice_assigned(public.invoices, text) from public, anon, authenticated;
revoke execute on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) from public, anon;
revoke execute on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) from public, anon;
revoke execute on function public.reassign_shop_invoice(uuid,uuid) from public, anon;
grant execute on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) to authenticated;
grant execute on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) to authenticated;
grant execute on function public.reassign_shop_invoice(uuid,uuid) to authenticated;

comment on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) is
  'Manager/super-only manual shop invoice assigned to a rep (p_rep_id required) who collects it; notifies the rep. Never deducts car custody.';
comment on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) is
  'One-time shop invoice settlement by the assigned rep or manager/super: cash/transfer/credit/partial; unpaid part increases customer debt once; notifies managers.';
comment on function public.reassign_shop_invoice(uuid,uuid) is
  'Manager/super reassigns an unsettled shop invoice to another active rep; audited and the new rep is notified.';

-- ----------------------------------------------------------------------------
-- 9) إدخال مباشر في invoices: مدير/سوبر بس. السياسة القديمة
--    (20261224020000) كانت بتسمح للمندوب يدخل فاتورته pending/unsettled
--    مباشرة ويتخطى submit_shop_invoice (مدير بس + مندوب معيّن إلزامي +
--    إشعار). الإنشاء الطبيعي من الـ RPC؛ وأي إدخال مباشر لازم يكون من
--    مدير/سوبر، باسمه (created_by)، pending من غير مراجعة، ومسند لمندوب
--    نشط في النشاط — نفس شكل صف الـ RPC بالظبط. الحارس فوق بيكمّل:
--    unsettled وعميل مرتبط ومدفوع صفر. drop+create عشان إعادة تشغيل
--    ohda-all.sql كله تخلّي الحالة الأخيرة هي المقيدة دي (السياسة
--    القديمة بتتعاد في قسمها فوق وبعدين بتتبدل هنا).
-- ----------------------------------------------------------------------------
drop policy if exists ohda_invoices_insert on public.invoices;
create policy ohda_invoices_insert on public.invoices
  for insert to authenticated
  with check (
    public.ohda_is_manager_or_super(business_id)
    and created_by = auth.uid()
    and status = 'pending'
    and review_note is null
    and reviewed_by is null
    and reviewed_at is null
    and public.is_rep(business_id, rep_id)
  );

-- ----------------------------------------------------------------------------
-- 10) إلغاء فاتورة المحل: المدير/السوبر بس، والمندوب المعيّن بيحصّل بس.
--     نسخة 20261224020000 بنفس التوقيع والإرجاع والتدقيق، بصلاحية جديدة:
--     ohda_is_manager_or_super بدل صاحب الفاتورة/المدير حسب الحالة، فالمندوب
--     ما يقدرش يلغي لا pending ولا rejected ولا approved (وبياخد نفس خطأ
--     «مش موجودة» زي reassign_shop_invoice). المسوّاة (settled) ما تتلغيش
--     خالص؛ اللي لسه ما اتسوّتش تتلغي، والمعتمدة بسبب مسجل إلزامي،
--     وpending/rejected السبب اختياري. تكرار الإلغاء idempotent للمدير/
--     السوبر زي ما كان. فواتير legacy (قبل نظام التسوية) مش settled،
--     فإلغاء المدير ليها شغال زي ما كان والحارس فوق بيمنع settled بس.
--     السبب لو اتكتب بيبقى review_note، ولو ما اتكتبش في pending/rejected
--     بيفضل note المراجعة القديم؛ reviewed_by/reviewed_at ما بيتغيروش.
-- ----------------------------------------------------------------------------
create or replace function public.cancel_invoice(
  p_invoice_id uuid, p_reason text default null)
returns public.invoices
language plpgsql security definer set search_path = '' as $$
declare
  v_uid             uuid := auth.uid();
  v_reason          text := nullif(btrim(coalesce(p_reason, '')), '');
  v_invoice         public.invoices;
  v_previous_status text;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if v_reason is not null and char_length(v_reason) > 1000 then
    raise exception 'سبب الإلغاء طويل زيادة'
      using errcode = '22023', hint = 'invalid_reason';
  end if;

  select i.* into v_invoice
  from public.invoices i where i.id = p_invoice_id
  for update;
  -- الإلغاء للمدير/السوبر بس: نفس الخطأ لـ«مش موجودة» و«مش من حقك»
  -- (المندوب المعيّن included)، عشان ما تتسربش حالة فاتورة لغير المدير.
  if not found
     or not public.ohda_is_manager_or_super(v_invoice.business_id) then
    raise exception 'الفاتورة مش موجودة'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  if v_invoice.status = 'cancelled' then
    return v_invoice; -- idempotent repeat
  end if;
  if v_invoice.settlement_status = 'settled' then
    raise exception 'فاتورة محل اتسوت ماليًا لا يمكن إلغاؤها'
      using errcode = 'P0001', hint = 'settled_invoice_cannot_cancel';
  end if;
  v_previous_status := v_invoice.status;

  -- اللي فاضل pending/rejected/approved بس (قيد الحالة في الجدول).
  if v_previous_status = 'approved' and v_reason is null then
    raise exception 'سبب إلغاء الفاتورة المعتمدة مطلوب'
      using errcode = '22023', hint = 'cancel_reason_required';
  end if;

  update public.invoices
     set status      = 'cancelled',
         review_note = coalesce(v_reason, review_note),
         updated_at  = now()
   where id = p_invoice_id
   returning * into v_invoice;

  perform public.ohda_write_audit(
    'cancel_invoice', 'invoice', v_invoice.id::text, v_invoice.business_id,
    jsonb_build_object(
      'previous_status', v_previous_status,
      'status', 'cancelled',
      'rep_id', v_invoice.rep_id,
      'cancelled_by_role',
        case when public.is_supplier(v_invoice.business_id)
             then 'supplier' else 'super_admin' end,
      'has_reason', v_reason is not null));

  return v_invoice;
end;
$$;

revoke execute on function public.cancel_invoice(uuid, text) from public, anon;
grant execute on function public.cancel_invoice(uuid, text) to authenticated;

comment on function public.cancel_invoice(uuid, text) is
  'Manager/super-only cancel (never delete) of an unsettled shop invoice: reason optional from pending/rejected, mandatory from approved. Settled invoices cannot be cancelled; the assigned rep only collects. Idempotent repeat. Audited.';

-- ----------------------------------------------------------------------------
-- 11) تعديل مباشر في invoices: مدير/سوبر بس، على pending/rejected اللي
--     لسه ما اتسوّتش. السياسة القديمة (20261224020000) كانت للمندوب صاحب
--     الفاتورة بس، فالمدير ما كانش يقدر يعدّل محتوى فاتورة هو أنشأها
--     مباشرة، والمندوب كان يقدر يعدّل/يلغي بنفسه. دلوقتي المندوب ما لوش
--     أي update مباشر (التحصيل من settle_shop_invoice بس، وهي security
--     definer فمش محتاجة السياسة دي)، والمدير/السوبر يعدّل أو يلغي
--     pending/rejected غير المسوّاة. الحارس فوق بيكمّل: المحتوى ثابت في
--     الإلغاء، والمعتمدة ما تتعدلش هنا (إلغاؤها من cancel_invoice بسبب
--     وتدقيق)، والمراجعة approved/rejected من review_invoice بس لأن
--     with check ما فيهاش approved، والتسوية المباشرة مقفولة لأن
--     with check بتطلب settlement_status غير settled. drop+create عشان
--     إعادة تشغيل ohda-all.sql كله تخلّي الحالة الأخيرة هي المقيدة دي
--     (السياسة القديمة بتتعاد في قسمها فوق وبعدين بتتبدل هنا).
-- ----------------------------------------------------------------------------
drop policy if exists ohda_invoices_update on public.invoices;
create policy ohda_invoices_update on public.invoices
  for update to authenticated
  using (
    public.ohda_is_manager_or_super(business_id)
    and status in ('pending', 'rejected')
    and settlement_status <> 'settled'
  )
  with check (
    public.ohda_is_manager_or_super(business_id)
    -- 'rejected' هنا شكل التعديل قبل الحارس بس: الحارس بيحوّل أي تعديل
    -- لفاتورة مرفوضة لـ'pending' ويمسح بيانات المراجعة.
    and status in ('pending', 'rejected', 'cancelled')
    and settlement_status <> 'settled'
  );
