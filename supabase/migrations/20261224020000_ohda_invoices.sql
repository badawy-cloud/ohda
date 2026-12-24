-- ============================================================================
-- عهدة (Ohda) — invoices (فواتير المحلات)
-- Runs AFTER 20261224000000_ohda_init.sql and
-- 20261224010000_ohda_permissions.sql, in filename order. It depends on
-- is_member()/is_supplier()/is_rep() (active member + active business) and
-- on audit_log + ohda_write_audit() from the permissions migration.
-- WARNING: always run the three files in order. Re-running the init file
-- alone would restore the old helpers (no businesses.active check) and
-- silently weaken every policy here.
-- Idempotent: safe to run twice (create table/index if not exists,
-- drop policy/trigger if exists before create, create or replace functions,
-- bucket insert on conflict do nothing).
-- No secrets. Run in the Supabase SQL editor or via `supabase db push`.
--
-- What an invoice is: a rep sells to a shop and records the shop's invoice
-- (date, shop, total, how much was paid, optional photo). The manager
-- reviews it (approve / reject with a reason). Invoices are evidence:
-- they are NEVER deleted by anyone (no delete policy, no delete grant);
-- cancelling is a status, and the photo stays in storage.
--
-- Status machine (enforced by guard_invoice_change, not just by RLS):
--   pending  -> pending    rep edits his own invoice
--   pending  -> approved   manager only, via review_invoice()
--   pending  -> rejected   manager only, via review_invoice(), reason required
--   pending  -> cancelled  owner rep only, via cancel_invoice() or direct
--                          update; reason optional
--   rejected -> pending    rep edits it = resubmit (review fields cleared)
--   rejected -> cancelled  owner rep only; reason optional
--   approved -> cancelled  manager only, via cancel_invoice(), reason
--                          REQUIRED and audited. No other change to an
--                          approved invoice is possible.
--   cancelled -> (nothing) terminal
-- Content fields (date/shop/number/amounts/note/image) may change only on
-- the pending/rejected edit transitions; a review or a cancel can never
-- quietly rewrite the amounts. Identity fields (id, business, rep,
-- client_op_id, created_by, created_at) are immutable.
--
-- Who sees what (RLS):
--   Rep          : his own invoices only. Direct insert (pending only, for
--                  himself), direct update of pending/rejected (edit or
--                  cancel). Creation normally goes through submit_invoice().
--   Manager      : (role 'supplier') all invoices of his business, read
--                  only directly; review/cancel-approved via RPCs, and he
--                  may submit on behalf of a rep (p_rep_id) — created_by
--                  keeps who actually entered it. He cannot edit or cancel
--                  a rep's pending/rejected invoice.
--   Super admin  : NO operational access. No policy and no RPC here opens
--                  invoices (or their photos) to him; if he is not a member
--                  of the business he sees nothing, exactly like movements.
--
-- RPC signatures (call these from the app):
--   submit_invoice(p_business_id uuid, p_invoice_date date,
--                  p_shop_name text,
--                  p_invoice_number text default null,
--                  p_total_amount numeric,
--                  p_paid_amount numeric default 0,
--                  p_note text default null,
--                  p_image_path text default null,
--                  p_client_op_id text default null,  -- required in practice
--                  p_rep_id uuid default null)        -- manager on behalf
--                                                        -> public.invoices
--   review_invoice(p_invoice_id uuid, p_approve boolean,
--                  p_note text default null)          -> public.invoices
--   cancel_invoice(p_invoice_id uuid,
--                  p_reason text default null)        -> public.invoices
-- submit_invoice is idempotent by client_op_id (offline retry with the same
-- core payload returns the existing row). review_invoice/cancel_invoice are
-- idempotent repeats of the same decision. Every review and every cancel
-- writes one audit_log row (ids/status only, never shop names or note text).
--
-- Storage: private bucket 'invoices', 5 MB limit, image mime types only.
-- Object path shape (exactly three segments, enforced in the table check,
-- in submit_invoice, and by the storage policies):
--     <business_id>/<rep_id>/<file_name>
--   e.g. 3f2a.../9b1c.../inv-2026-12-24.jpg
-- The rep uploads only into his own folder; a manager may upload into a
-- rep's folder of his own business (so an on-behalf invoice can carry the
-- photo he holds). Reads mirror the table: rep reads his folder, manager
-- reads every folder in his business, super admin reads nothing.
-- There is deliberately NO update and NO delete policy on the bucket:
-- photos are evidence and are kept even for rejected/cancelled invoices.
-- Consequences for the app: upload with a unique file name per attempt
-- (upsert/overwrite will be refused), and an orphaned upload (photo sent,
-- invoice never submitted) can only be cleaned from the SQL editor /
-- service_role, never from the app.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Table
-- (business_id, rep_id) references business_members, like loads/movements:
-- an invoice can only exist for someone who is (or was) a member of that
-- business. Role ('rep') and active state are enforced by RLS/RPCs, the
-- composite FK enforces belonging.
-- ----------------------------------------------------------------------------

create table if not exists public.invoices (
  id               uuid primary key default gen_random_uuid(),
  business_id      uuid not null,
  rep_id           uuid not null,
  invoice_date     date not null check (invoice_date >= date '2020-01-01'),
  shop_name        text not null
                   check (char_length(btrim(shop_name)) between 1 and 160),
  invoice_number   text
                   check (invoice_number is null
                          or char_length(btrim(invoice_number)) between 1 and 64),
  total_amount     numeric(14, 2) not null check (total_amount >= 0),
  paid_amount      numeric(14, 2) not null default 0 check (paid_amount >= 0),
  remaining_amount numeric(14, 2)
                   generated always as (total_amount - paid_amount) stored,
  note             text check (note is null or char_length(note) <= 1000),
  -- storage object path: <business_id>/<rep_id>/<file_name> (see header)
  image_path       text check (
                     image_path is null or (
                       char_length(image_path) <= 512
                       and image_path like
                           business_id::text || '/' || rep_id::text || '/%'
                       and array_length(string_to_array(image_path, '/'), 1) = 3
                       and split_part(image_path, '/', 3)
                           not in ('', '.', '..')
                     )),
  status           text not null default 'pending'
                   check (status in ('pending', 'approved',
                                     'rejected', 'cancelled')),
  review_note      text check (review_note is null
                               or char_length(review_note) <= 1000),
  reviewed_by      uuid references auth.users (id) on delete set null,
  reviewed_at      timestamptz,
  client_op_id     text not null unique
                   check (char_length(btrim(client_op_id)) between 1 and 128),
  created_by       uuid references auth.users (id) on delete set null
                   default auth.uid(),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (business_id, id),
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict,
  check (paid_amount <= total_amount),
  -- pending means "not reviewed yet"; approved/rejected must carry the
  -- review moment. Cancelled may or may not (cancelled from pending has
  -- none, cancelled from rejected/approved keeps the original review).
  check (status <> 'pending'
         or (reviewed_by is null and reviewed_at is null)),
  check (status not in ('approved', 'rejected') or reviewed_at is not null)
);

create index if not exists idx_invoices_business_date
  on public.invoices (business_id, invoice_date desc);
create index if not exists idx_invoices_rep_date
  on public.invoices (rep_id, invoice_date desc);
create index if not exists idx_invoices_status
  on public.invoices (status);

-- ----------------------------------------------------------------------------
-- Helper: parse a uuid or return null (storage folder names are user input;
-- a bare ::uuid cast in a policy would throw on a malformed path instead of
-- simply not matching). Pure parser, safe to grant: policies evaluate as
-- the querying user, so authenticated needs execute on it.
-- ----------------------------------------------------------------------------

create or replace function public.ohda_uuid_or_null(p_text text)
returns uuid
language sql
immutable
set search_path = ''
as $$
  select case
    when p_text ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      then p_text::uuid
  end;
$$;

-- ----------------------------------------------------------------------------
-- Guard trigger: the status machine + who may drive each transition.
-- RLS decides which rows a client can touch at all; this trigger decides
-- which changes to a touched row are legal, including inside the definer
-- RPCs (they run with the caller's auth.uid()). A context with no user JWT
-- (SQL editor / service_role, already fully trusted) skips the actor checks
-- but still obeys the state machine — manual repair of a cancelled invoice
-- means disabling this trigger deliberately, in the open.
-- ----------------------------------------------------------------------------

create or replace function public.guard_invoice_change()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_uid             uuid := auth.uid();
  v_content_changed boolean;
begin
  if tg_op = 'INSERT' then
    -- every invoice is born pending and unreviewed, whoever enters it
    if v_uid is not null then
      if new.status <> 'pending'
         or new.review_note is not null
         or new.reviewed_by is not null
         or new.reviewed_at is not null then
        raise exception 'الفاتورة بتتسجل معلّقة الأول والمدير يراجعها'
          using errcode = '42501', hint = 'invoice_must_start_pending';
      end if;
      if new.created_by is distinct from v_uid then
        raise exception 'created_by لازم يكون اللي بيسجل الفاتورة'
          using errcode = '42501', hint = 'invoice_creator_mismatch';
      end if;
    end if;
    return new;
  end if;

  if new.id <> old.id or new.business_id <> old.business_id
     or new.rep_id <> old.rep_id or new.client_op_id <> old.client_op_id
     or new.created_by is distinct from old.created_by
     or new.created_at <> old.created_at then
    raise exception 'بيانات هوية الفاتورة لا يمكن تغييرها'
      using errcode = '42501', hint = 'immutable_invoice';
  end if;

  if old.status = 'cancelled' then
    raise exception 'الفاتورة الملغية لا يمكن تغييرها'
      using errcode = '42501', hint = 'invoice_cancelled_terminal';
  end if;

  v_content_changed :=
       new.invoice_date   is distinct from old.invoice_date
    or new.shop_name      is distinct from old.shop_name
    or new.invoice_number is distinct from old.invoice_number
    or new.total_amount   is distinct from old.total_amount
    or new.paid_amount    is distinct from old.paid_amount
    or new.note           is distinct from old.note
    or new.image_path     is distinct from old.image_path;

  -- Edit / resubmit: owner rep only. Editing a rejected invoice resubmits
  -- it (back to pending, review fields cleared) so the manager can review
  -- the corrected version; there is no separate resubmit step.
  if (old.status = 'pending' and new.status = 'pending')
     or (old.status = 'rejected' and new.status in ('pending', 'rejected')) then
    if v_uid is not null and v_uid <> old.rep_id then
      raise exception 'المندوب صاحب الفاتورة بس هو اللي يعدّلها'
        using errcode = '42501', hint = 'only_rep_edits_invoice';
    end if;
    new.status      := 'pending';
    new.review_note := null;
    new.reviewed_by := null;
    new.reviewed_at := null;
    return new;
  end if;

  -- Review: manager only, content frozen, rejection needs a reason.
  if old.status = 'pending' and new.status in ('approved', 'rejected') then
    if v_content_changed then
      raise exception 'المراجعة لا تغيّر بيانات الفاتورة'
        using errcode = '42501', hint = 'invoice_content_locked_on_review';
    end if;
    if v_uid is not null and not public.is_supplier(old.business_id) then
      raise exception 'مراجعة الفواتير للمدير بس'
        using errcode = '42501', hint = 'manager_only_review';
    end if;
    new.review_note := nullif(btrim(coalesce(new.review_note, '')), '');
    if new.status = 'rejected' and new.review_note is null then
      raise exception 'سبب الرفض مطلوب'
        using errcode = '22023', hint = 'rejection_reason_required';
    end if;
    if v_uid is not null then
      new.reviewed_by := v_uid;
      new.reviewed_at := now();
    end if;
    return new;
  end if;

  -- Cancel: owner rep from pending/rejected (reason optional), manager
  -- from approved (reason required, audited by cancel_invoice). The
  -- original reviewed_by/reviewed_at stay as the review record;
  -- review_note becomes the cancel reason when one is given.
  if new.status = 'cancelled'
     and old.status in ('pending', 'rejected', 'approved') then
    if v_content_changed then
      raise exception 'الإلغاء لا يغيّر بيانات الفاتورة'
        using errcode = '42501', hint = 'invoice_content_locked_on_cancel';
    end if;
    new.review_note := nullif(btrim(coalesce(new.review_note, '')), '');
    if old.status = 'approved' then
      if v_uid is not null and not public.is_supplier(old.business_id) then
        raise exception 'إلغاء فاتورة معتمدة للمدير بس وبسبب مسجل'
          using errcode = '42501', hint = 'manager_only_cancel_approved';
      end if;
      if new.review_note is null then
        raise exception 'سبب إلغاء الفاتورة المعتمدة مطلوب'
          using errcode = '22023', hint = 'cancel_reason_required';
      end if;
    else
      if v_uid is not null and v_uid <> old.rep_id then
        raise exception 'صاحب الفاتورة بس هو اللي يلغيها وهي معلّقة أو مرفوضة'
          using errcode = '42501', hint = 'only_owner_cancels_invoice';
      end if;
    end if;
    return new;
  end if;

  raise exception 'انتقال حالة الفاتورة ده غير مسموح'
    using errcode = '42501', hint = 'invalid_invoice_transition';
end;
$$;

drop trigger if exists trg_invoices_guard on public.invoices;
create trigger trg_invoices_guard
  before insert or update on public.invoices
  for each row execute function public.guard_invoice_change();

drop trigger if exists trg_invoices_updated_at on public.invoices;
create trigger trg_invoices_updated_at
  before update on public.invoices
  for each row execute function public.set_updated_at();

-- ----------------------------------------------------------------------------
-- Row Level Security
-- Rep: own invoices, insert pending for himself, update pending/rejected
-- (edit = resubmit, or cancel). Manager: read all in his business; his
-- writes go through the RPCs (review, cancel-approved, submit on behalf),
-- so there is no manager insert/update policy. Super admin: nothing.
-- DELETE: no policy for anyone, on purpose — cancellation is a status.
-- ----------------------------------------------------------------------------

alter table public.invoices enable row level security;

drop policy if exists ohda_invoices_select on public.invoices;
create policy ohda_invoices_select on public.invoices
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));

drop policy if exists ohda_invoices_insert on public.invoices;
create policy ohda_invoices_insert on public.invoices
  for insert to authenticated
  with check (
    rep_id = auth.uid()
    and created_by = auth.uid()
    and status = 'pending'
    and review_note is null
    and reviewed_by is null
    and reviewed_at is null
    and public.is_rep(business_id, auth.uid())
  );

drop policy if exists ohda_invoices_update on public.invoices;
create policy ohda_invoices_update on public.invoices
  for update to authenticated
  using (
    rep_id = auth.uid()
    and status in ('pending', 'rejected')
    and public.is_member(business_id)
  )
  with check (
    rep_id = auth.uid()
    -- 'rejected' here is only the pre-guard shape of an edit: the guard
    -- turns any edit of a rejected invoice back into 'pending'.
    and status in ('pending', 'rejected', 'cancelled')
    and public.is_member(business_id)
  );

-- No ohda_invoices_delete policy exists, and none must be added:
-- invoices are evidence; cancel instead of deleting.

-- ----------------------------------------------------------------------------
-- RPCs (security definer; every one re-checks auth.uid() and role itself)
-- ----------------------------------------------------------------------------

-- Submit an invoice. The rep submits for himself; a manager may submit on
-- behalf of a rep of his business by passing p_rep_id (created_by = the
-- manager). Idempotent by client_op_id: a retry with the same core payload
-- (business, rep, date, shop, amounts) returns the existing row untouched,
-- whatever its current status; the same client_op_id with a different core
-- payload is a conflict, exactly like record_movement().
create or replace function public.submit_invoice(
  p_business_id    uuid,
  p_invoice_date   date,
  p_shop_name      text,
  p_invoice_number text default null,
  p_total_amount   numeric default null,
  p_paid_amount    numeric default 0,
  p_note           text default null,
  p_image_path     text default null,
  p_client_op_id   text default null,
  p_rep_id         uuid default null
)
returns public.invoices
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid      uuid := auth.uid();
  v_rep      uuid := coalesce(p_rep_id, auth.uid());
  v_paid     numeric := coalesce(p_paid_amount, 0);
  v_shop     text := nullif(btrim(coalesce(p_shop_name, '')), '');
  v_number   text := nullif(btrim(coalesce(p_invoice_number, '')), '');
  v_note     text := nullif(btrim(coalesce(p_note, '')), '');
  v_image    text := nullif(btrim(coalesce(p_image_path, '')), '');
  v_existing public.invoices;
  v_invoice  public.invoices;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null
     or char_length(btrim(p_client_op_id)) not between 1 and 128 then
    raise exception 'client_op_id مطلوب عشان ما تتكررش الفاتورة'
      using errcode = '22023', hint = 'client_op_id_required';
  end if;
  -- the rep submits his own invoices; a manager may submit on his behalf
  if not (public.is_supplier(p_business_id)
          or (v_rep = v_uid and public.is_rep(p_business_id, v_uid))) then
    raise exception 'مش مسموح تسجل فاتورة هنا'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if not public.is_rep(p_business_id, v_rep) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode = '42501', hint = 'rep_not_active';
  end if;

  if p_invoice_date is null or p_invoice_date > current_date + 1
     or p_invoice_date < date '2020-01-01' then
    raise exception 'تاريخ الفاتورة غير صحيح'
      using errcode = '22023', hint = 'invalid_invoice_date';
  end if;
  if v_shop is null or char_length(v_shop) > 160 then
    raise exception 'اسم المحل مطلوب'
      using errcode = '22023', hint = 'invalid_shop_name';
  end if;
  if v_number is not null and char_length(v_number) > 64 then
    raise exception 'رقم الفاتورة طويل زيادة'
      using errcode = '22023', hint = 'invalid_invoice_number';
  end if;
  if p_total_amount is null or p_total_amount < 0
     or p_total_amount > 999999999999.99 then
    raise exception 'إجمالي الفاتورة مطلوب ولا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_total_amount';
  end if;
  if v_paid < 0 or v_paid > p_total_amount then
    raise exception 'المدفوع لا يمكن يكون سالب أو أكبر من الإجمالي'
      using errcode = '22023', hint = 'invalid_paid_amount';
  end if;
  if v_note is not null and char_length(v_note) > 1000 then
    raise exception 'الملحوظة طويلة زيادة'
      using errcode = '22023', hint = 'invalid_note';
  end if;
  if v_image is not null and not (
       char_length(v_image) <= 512
       and v_image like p_business_id::text || '/' || v_rep::text || '/%'
       and array_length(string_to_array(v_image, '/'), 1) = 3
       and split_part(v_image, '/', 3) not in ('', '.', '..')) then
    raise exception 'مسار صورة الفاتورة غير صحيح'
      using errcode = '22023', hint = 'invalid_image_path';
  end if;

  -- idempotent retry: same client_op_id + same core payload returns the row
  select i.* into v_existing
  from public.invoices i where i.client_op_id = btrim(p_client_op_id);
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.rep_id = v_rep
       and v_existing.invoice_date = p_invoice_date
       and btrim(v_existing.shop_name) = v_shop
       and v_existing.total_amount = p_total_amount
       and v_existing.paid_amount = v_paid then
      return v_existing;
    end if;
    raise exception 'client_op_id مستخدم في فاتورة مختلفة'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  begin
    insert into public.invoices (
      business_id, rep_id, invoice_date, shop_name, invoice_number,
      total_amount, paid_amount, note, image_path, status,
      client_op_id, created_by)
    values (
      p_business_id, v_rep, p_invoice_date, v_shop, v_number,
      p_total_amount, v_paid, v_note, v_image, 'pending',
      btrim(p_client_op_id), v_uid)
    returning * into v_invoice;
  exception when unique_violation then
    -- concurrent retry with the same client_op_id won the race
    select i.* into v_existing
    from public.invoices i where i.client_op_id = btrim(p_client_op_id);
    if found and v_existing.business_id = p_business_id
       and v_existing.rep_id = v_rep
       and v_existing.invoice_date = p_invoice_date
       and btrim(v_existing.shop_name) = v_shop
       and v_existing.total_amount = p_total_amount
       and v_existing.paid_amount = v_paid then
      return v_existing;
    end if;
    raise;
  end;
  return v_invoice;
end;
$$;

-- Manager review of a pending invoice. Rejection requires a reason;
-- approval note is optional. Repeating the same decision is idempotent
-- (returns the row, no second audit row). An approved invoice cannot be
-- un-approved here — cancel_invoice() with a reason is the only way back.
-- A rejected invoice must be edited/resubmitted by the rep before it can
-- be reviewed again.
create or replace function public.review_invoice(
  p_invoice_id uuid, p_approve boolean, p_note text default null)
returns public.invoices
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_note    text := nullif(btrim(coalesce(p_note, '')), '');
  v_invoice public.invoices;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_approve is null then
    raise exception 'حدد اعتماد أو رفض'
      using errcode = '22023', hint = 'invalid_decision';
  end if;
  if v_note is not null and char_length(v_note) > 1000 then
    raise exception 'ملحوظة المراجعة طويلة زيادة'
      using errcode = '22023', hint = 'invalid_note';
  end if;

  select i.* into v_invoice
  from public.invoices i where i.id = p_invoice_id
  for update;
  -- same error whether it does not exist or is not his business's invoice;
  -- the super admin gets this too (no operational access)
  if not found or not public.is_supplier(v_invoice.business_id) then
    raise exception 'الفاتورة مش موجودة'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  if v_invoice.status = 'approved' and p_approve then
    return v_invoice; -- idempotent repeat
  end if;
  if v_invoice.status = 'rejected' and not p_approve then
    return v_invoice; -- idempotent repeat
  end if;
  if v_invoice.status = 'approved' then
    raise exception 'الفاتورة معتمدة خلاص، الإلغاء بسبب مسجل من cancel_invoice'
      using errcode = 'P0001', hint = 'invoice_already_approved';
  end if;
  if v_invoice.status = 'cancelled' then
    raise exception 'الفاتورة دي ملغية'
      using errcode = 'P0001', hint = 'invoice_cancelled';
  end if;
  if v_invoice.status <> 'pending' then
    raise exception 'الفاتورة دي مش مستنية مراجعة (المندوب يعدّلها ويعيد إرسالها الأول)'
      using errcode = 'P0001', hint = 'invoice_not_pending';
  end if;
  if not p_approve and v_note is null then
    raise exception 'سبب الرفض مطلوب'
      using errcode = '22023', hint = 'rejection_reason_required';
  end if;

  update public.invoices
     set status      = case when p_approve then 'approved' else 'rejected' end,
         review_note = v_note,
         reviewed_by = v_uid,
         reviewed_at = now(),
         updated_at  = now()
   where id = p_invoice_id
   returning * into v_invoice;

  perform public.ohda_write_audit(
    'review_invoice', 'invoice', v_invoice.id::text, v_invoice.business_id,
    jsonb_build_object(
      'previous_status', 'pending',
      'status', v_invoice.status,
      'rep_id', v_invoice.rep_id,
      'has_note', v_note is not null));

  return v_invoice;
end;
$$;

-- Cancel an invoice (never delete it). Owner rep: pending/rejected, reason
-- optional. Manager: approved only, reason REQUIRED. Every cancel is
-- audited. Repeating a cancel is idempotent. The reason, when given,
-- becomes review_note (the previous review note is kept when no reason is
-- given on a pending/rejected cancel); reviewed_by/reviewed_at keep the
-- original review record.
create or replace function public.cancel_invoice(
  p_invoice_id uuid, p_reason text default null)
returns public.invoices
language plpgsql
security definer
set search_path = ''
as $$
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
  -- visible to the business manager and to the owner rep only; same error
  -- for "does not exist" and "not yours" (super admin included)
  if not found
     or not (public.is_supplier(v_invoice.business_id)
             or (v_invoice.rep_id = v_uid
                 and public.is_member(v_invoice.business_id))) then
    raise exception 'الفاتورة مش موجودة'
      using errcode = 'P0002', hint = 'invoice_not_found';
  end if;

  if v_invoice.status = 'cancelled' then
    return v_invoice; -- idempotent repeat
  end if;
  v_previous_status := v_invoice.status;

  if v_previous_status = 'approved' then
    if not public.is_supplier(v_invoice.business_id) then
      raise exception 'إلغاء فاتورة معتمدة للمدير بس وبسبب مسجل'
        using errcode = '42501', hint = 'manager_only_cancel_approved';
    end if;
    if v_reason is null then
      raise exception 'سبب إلغاء الفاتورة المعتمدة مطلوب'
        using errcode = '22023', hint = 'cancel_reason_required';
    end if;
  else
    -- pending / rejected: the owner rep cancels his own; the manager
    -- reviews instead of cancelling a rep's unreviewed invoice
    if v_invoice.rep_id <> v_uid then
      raise exception 'صاحب الفاتورة بس هو اللي يلغيها وهي معلّقة أو مرفوضة'
        using errcode = '42501', hint = 'only_owner_cancels_invoice';
    end if;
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
        case when v_uid = v_invoice.rep_id then 'rep' else 'supplier' end,
      'has_reason', v_reason is not null));

  return v_invoice;
end;
$$;

-- ----------------------------------------------------------------------------
-- Storage: private 'invoices' bucket + policies on storage.objects.
-- Path: <business_id>/<rep_id>/<file_name> — storage.foldername(name)[1] is
-- the business, [2] is the rep. Reads mirror the invoices table (rep: his
-- folder; manager: all folders in his business; super admin: nothing).
-- Upload: rep into his own folder only; manager into a rep's folder of his
-- business (on-behalf invoices). Update/delete: NO policy, on purpose —
-- photos are evidence and survive rejection/cancellation (see header).
-- ----------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit,
                             allowed_mime_types)
values ('invoices', 'invoices', false, 5242880,
        array['image/jpeg', 'image/png', 'image/webp',
              'image/heic', 'image/heif'])
on conflict (id) do nothing;

-- If the bucket already existed with looser settings, tighten it back:
-- private, 5 MB, images only. (on conflict do nothing above keeps the
-- insert idempotent; this update keeps the guarantees true.)
update storage.buckets
   set public = false,
       file_size_limit = 5242880,
       allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp',
                                  'image/heic', 'image/heif']
 where id = 'invoices'
   and (public is distinct from false
        or file_size_limit is distinct from 5242880
        or allowed_mime_types is distinct from
           array['image/jpeg', 'image/png', 'image/webp',
                 'image/heic', 'image/heif']);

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
      -- manager uploads into a rep's folder of his own business
      or (public.is_supplier(
            public.ohda_uuid_or_null((storage.foldername(name))[1]))
          and public.is_rep(
            public.ohda_uuid_or_null((storage.foldername(name))[1]),
            public.ohda_uuid_or_null((storage.foldername(name))[2])))
    )
  );

-- No update/delete policies for invoice photos, and re-running this file
-- removes any that were created under these names: evidence is not edited
-- or erased from the app (cleanup is SQL editor / service_role only).
drop policy if exists ohda_invoices_storage_update on storage.objects;
drop policy if exists ohda_invoices_storage_delete on storage.objects;

-- ----------------------------------------------------------------------------
-- Realtime (same idempotent pattern as the init migration)
-- ----------------------------------------------------------------------------

alter table public.invoices replica identity full;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'invoices'
    ) then
      execute 'alter publication supabase_realtime add table public.invoices';
    end if;
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- Grants (RLS + in-function checks are the real gate; anon gets nothing,
-- and nobody gets delete on invoices)
-- ----------------------------------------------------------------------------

revoke all on public.invoices from public, anon, authenticated;
grant select, insert, update on public.invoices to authenticated;

revoke execute on function
  public.ohda_uuid_or_null(text),
  public.guard_invoice_change(),
  public.submit_invoice(uuid, date, text, text, numeric, numeric,
                        text, text, text, uuid),
  public.review_invoice(uuid, boolean, text),
  public.cancel_invoice(uuid, text)
from public, anon, authenticated;

grant execute on function
  public.ohda_uuid_or_null(text),
  public.submit_invoice(uuid, date, text, text, numeric, numeric,
                        text, text, text, uuid),
  public.review_invoice(uuid, boolean, text),
  public.cancel_invoice(uuid, text)
to authenticated;
-- guard_invoice_change stays ungranted on purpose: triggers do not need it.

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant all on public.invoices to service_role';
  end if;
end;
$$;

comment on table public.invoices is
  'Shop invoices recorded by reps, reviewed by the manager. Never deleted (no delete policy/grant); cancellation is a status. Editing a rejected invoice resubmits it as pending. image_path is a storage path <business_id>/<rep_id>/<file_name> in the private invoices bucket.';
comment on function public.submit_invoice(uuid, date, text, text, numeric, numeric, text, text, text, uuid) is
  'Submits a pending invoice for the calling rep, or on behalf of p_rep_id when the caller is the business manager. Idempotent by client_op_id.';
comment on function public.review_invoice(uuid, boolean, text) is
  'Manager-only review of a pending invoice; rejection requires a reason. Audited. Approved invoices can only leave via cancel_invoice with a reason.';
comment on function public.cancel_invoice(uuid, text) is
  'Cancels (never deletes) an invoice: owner rep from pending/rejected, manager from approved with a mandatory reason. Audited.';
