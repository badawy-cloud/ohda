-- ============================================================================
-- عهدة (Ohda) — field sales + notifications outbox (phase 1 backend)
-- Runs AFTER init + permissions + invoices + auth_roles + app_updates, in
-- filename order. Idempotent: the whole migration sequence is safe to run
-- twice (create table/index if not exists, add column if not exists, drop
-- policy/trigger/function if exists before recreate, create or replace
-- functions). No secrets, NO FCM server key anywhere in SQL/repo: push
-- sending is a later Edge Function/Worker holding its own external secret
-- and draining public.notification_events with service_role.
--
-- Binding rules implemented here (Youssef, 2026-12-24):
-- * Money in every NEW table/RPC is integer piasters (bigint *_piasters).
--   No numeric money, no discounts: there is no discount column/parameter,
--   item payloads carrying a discount key or a price different from the
--   product_units price are rejected; the server always prices from
--   product_units.price_piasters.
-- * Stock is integer pieces only, never negative, no main warehouse.
--   Breaking a carton is normal: custody is loaded in cartons/dozens and
--   sold in pieces against the same piece balance.
-- * Units per product: piece (قطعة, conversion_to_base = 1), dozen
--   (دستة, conversion_to_base = 12 always), carton (كرتونة,
--   conversion_to_base = pieces_per_carton; dozens_per_carton optional,
--   and when both are present pieces_per_carton = dozens_per_carton * 12,
--   otherwise the write is rejected). Manager or super admin sets/changes
--   unit prices and conversions; a rep never can. Creating/editing the
--   product itself stays super-admin only.
-- * Sale payment types cash / transfer / credit / partial; partial (and
--   any paid amount) records paid_method cash|transfer, the rest is debt.
--   Collection never exceeds customers.current_debt_piasters.
-- * Opening debt: anyone who creates a customer (rep included) may enter
--   an opening balance >= 0 piasters; it is written as an audited
--   customer_ledger 'opening_balance' entry with actor + device/server
--   time, the customer is assigned to the creating rep, and afterwards
--   nobody edits current_debt_piasters directly (RPCs only).
-- * A rep sees only customers assigned to him (customers.assigned_rep_id);
--   manager/super see all. customer_ledger is manager/super read only.
-- * Delivery orders are separate goods from the shop: delivering one
--   NEVER deducts car custody and writes NO stock movement; it only
--   updates customer debt/ledger and records cash/transfer/credit paid.
-- * Cancel a customer order only on the same Africa/Cairo day and before
--   that day's closing is submitted/approved, by reversing movements +
--   ledger entries (never deleting), status -> cancelled, idempotent.
-- * Edit a customer order (edit_customer_order): the owning rep may edit
--   only within 10 minutes of the order's SERVER created_at (inclusive);
--   manager/super may edit at any time. p_note is the mandatory edit
--   reason and becomes the order note. The edit is one transaction: an
--   audited order_revisions row (before/after snapshots, actor, reason),
--   reversal movements + reversal ledger entries, then the new sale/
--   collection movements + ledger entries; old order_items are marked
--   superseded, never deleted. Stock (pieces), credit debt and
--   cash/transfer paid are recomputed server-side (items reprice from
--   current product_units); negative stock/debt and collecting more old
--   debt than existed apart from this invoice are refused. Idempotent by
--   p_client_op_id (same actor + same payload returns the stored result).
-- * Closed day (strongest rule): once that rep/day closing is submitted
--   or approved, the rep can NEVER edit that day's invoice, even inside
--   the 10 minutes. Manager/super still can; the edit then flags the
--   closing needs_reapproval with the correction reason/actor/time/order,
--   recomputes its summary, and an approved closing is reopened to
--   'submitted' until a manager approves it again (approval clears the
--   flag). A 'returned' closing keeps its status but is flagged too.
-- * Daily closing is server-computed (cash/transfer/credit sales +
--   delivery, collections, expenses, remaining custody in pieces).
--   Expenses of the day (submitted or approved, not rejected) are
--   deducted from the day's cash: net_cash_due_piasters =
--   gross_cash_piasters - expenses_piasters, with gross, expenses and
--   net all shown separately in the summary. Manager approves/returns.
-- * One-time rep invite codes expire 48 hours after creation; only the
--   SHA-256 hash is stored. Redeeming links the rep to the manager's
--   business once; expired/used codes are rejected. The old permanent
--   businesses.invite_code join path is closed: join_business() now
--   redeems a one-time code.
-- * Suspended member (business_members.active = false) or suspended
--   business (businesses.active = false): every operational RPC and RLS
--   read/write for that business is refused server-side. Super-admin
--   platform functions from earlier migrations are untouched.
-- * Every operation carries client_created_at (device time) and
--   created_at (server time). Day boundaries (cancel window, closing)
--   use server time in Africa/Cairo, so a device clock cannot backdate.
-- * Idempotency by client-generated UUID (client_op_id) on every
--   mutating field RPC.
-- * Notifications: device_tokens + notification_events outbox. Hooks
--   enqueue events for delivery_new / delivery_cancelled /
--   custody_issued / closing_approved / closing_returned / stock_alert.
--   'sync_rejected' is a reserved type for the later sync layer (no hook
--   yet). RLS: a user sees only his own tokens and notifications.
--
-- Preserved from earlier migrations: super admin / Google auth roles,
-- invoices, daily closings table, app_releases. Legacy core columns keep
-- their names for re-run compatibility (movements.quantity is now integer
-- pieces, movements.unit_price/total_amount are bigint piasters) and gain
-- generated *_pieces / *_piasters mirror columns; products.sale_price is
-- deprecated, forced null and ignored — prices live in product_units.
--
-- Main RPCs (all return jsonb unless noted):
--   super_create_product(p_business_id, p_name, p_category, p_sku,
--     p_barcode, p_piece_price_piasters, p_client_created_at)
--   upsert_product_unit(p_business_id, p_product_id, p_unit_kind, p_name,
--     p_price_piasters, p_pieces_per_carton, p_dozens_per_carton,
--     p_active, p_client_created_at)          -- manager/super
--   create_customer(p_client_op_id, p_business_id, p_name, p_phone,
--     p_whatsapp, p_address, p_latitude, p_longitude, p_route_order,
--     p_opening_balance_piasters, p_assigned_rep_id, p_client_created_at,
--     p_note)                                 -- any active member/super
--   manager_issue_custody(p_client_op_id, p_business_id, p_rep_id,
--     p_items, p_note, p_client_created_at)   -- manager, pending load
--   confirm_load(p_load_id, p_client_created_at) -> loads (rep confirms)
--   create_customer_order(p_client_op_id, p_business_id, p_customer_id,
--     p_items, p_payment_type, p_paid_piasters, p_paid_method,
--     p_old_debt_collection_piasters, p_note, p_client_created_at)
--   cancel_customer_order(p_client_op_id, p_order_id, p_reason,
--     p_client_created_at)                    -- rep owner / manager
--   edit_customer_order(p_order_id, p_client_op_id, p_items,
--     p_payment_type, p_paid_amount_piasters, p_paid_method,
--     p_old_debt_collection_piasters, p_note, p_client_created_at)
--     -- full replacement state, not a patch; rep owner <=10 server
--     -- minutes and day not closed, manager/super any time
--   collect_customer_debt(p_client_op_id, p_business_id, p_customer_id,
--     p_amount_piasters, p_payment_type, p_note, p_client_created_at)
--   record_no_purchase(p_client_op_id, p_business_id, p_customer_id,
--     p_reason, p_note, p_client_created_at)
--   create_delivery_order(p_client_op_id, p_business_id, p_customer_id,
--     p_rep_id, p_items, p_note, p_client_created_at) -- manager/super
--   deliver_delivery_order(p_delivery_id, p_client_op_id, p_payment_type,
--     p_paid_piasters, p_paid_method, p_note, p_client_created_at)
--   submit_expense(p_client_op_id, p_business_id, p_category,
--     p_amount_piasters, p_note, p_image_path, p_expense_date,
--     p_client_created_at)
--   create_stock_alert(p_client_op_id, p_business_id, p_product_id,
--     p_unit_name, p_quantity_left_pieces, p_note, p_client_created_at)
--   adjust_customer_debt(p_business_id, p_customer_id,
--     p_new_debt_piasters, p_note, p_client_created_at) -- manager/super
--   record_movement(...) piasters/pieces, returns/damaged/adjustment only
--   reverse_movement(p_movement_id, p_note, p_client_created_at)
--   submit_day_closing(p_client_op_id, p_business_id, p_closing_date,
--     p_note, p_client_created_at)            -- server-computed summary
--   manager_approve_closing(p_closing_id, p_approve, p_note,
--     p_client_created_at)                    -- manager approve/return
--   manager_create_invite_code(p_business_id, p_client_created_at)
--   redeem_invite_code(p_code, p_display_name, p_client_created_at)
--   register_device_token(p_business_id, p_token, p_platform,
--     p_app_version, p_client_created_at)
--   unregister_device_token(p_token)
--   items = [{product_id, unit_id, quantity_units}] — quantity_units is
--   an integer count of that unit; base pieces and price are server-side.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 0) Legacy column conversion (only fires when an older shape is present:
-- a database that already ran the previous draft of this migration, or the
-- core numeric columns from init). Fresh databases skip every call.
-- ----------------------------------------------------------------------------

drop view if exists public.rep_stock_balances;

-- Policies from a previous draft may depend on columns converted below;
-- drop them now, section 19 recreates every policy.
do $$
declare
  r record;
begin
  for r in
    select schemaname, tablename, policyname from pg_policies
    where schemaname = 'public'
      and tablename in ('product_units', 'customers', 'customer_ledger',
                        'orders', 'order_items', 'delivery_orders',
                        'delivery_order_items', 'expenses', 'stock_alerts',
                        'route_visits')
  loop
    execute format('drop policy if exists %I on public.%I',
                   r.policyname, r.tablename);
  end loop;
end;
$$;

create or replace function public.ohda_legacy_column(
  p_table text, p_old text, p_new text, p_type text, p_using text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_old_type text;
  v_new_type text;
begin
  if to_regclass('public.' || p_table) is null then
    return;
  end if;
  select data_type into v_old_type from information_schema.columns
   where table_schema = 'public' and table_name = p_table
     and column_name = p_old;
  select data_type into v_new_type from information_schema.columns
   where table_schema = 'public' and table_name = p_table
     and column_name = p_new;
  if p_old <> p_new and v_old_type is not null and v_new_type is null then
    execute format('alter table public.%I rename column %I to %I',
                   p_table, p_old, p_new);
    v_new_type := v_old_type;
  end if;
  if v_new_type is not null and v_new_type <> p_type then
    execute format('alter table public.%I alter column %I type %s using %s',
                   p_table, p_new, p_type, p_using);
  end if;
end;
$$;

select public.ohda_legacy_column('load_items', 'quantity', 'quantity',
  'integer', 'round(quantity)::integer');
select public.ohda_legacy_column('movements', 'quantity', 'quantity',
  'integer', 'round(quantity)::integer');
select public.ohda_legacy_column('movements', 'unit_price', 'unit_price',
  'bigint', 'round(unit_price * 100)::bigint');
select public.ohda_legacy_column('movements', 'total_amount', 'total_amount',
  'bigint', 'round(total_amount * 100)::bigint');
select public.ohda_legacy_column('product_units', 'price', 'price_piasters',
  'bigint', 'coalesce(round(price_piasters * 100), 0)::bigint');
select public.ohda_legacy_column('product_units', 'conversion_to_base',
  'conversion_to_base', 'integer', 'round(conversion_to_base)::integer');
select public.ohda_legacy_column('customers', 'current_debt',
  'current_debt_piasters', 'bigint',
  'round(current_debt_piasters * 100)::bigint');
select public.ohda_legacy_column('customer_ledger', 'amount',
  'amount_piasters', 'bigint', 'round(amount_piasters * 100)::bigint');
select public.ohda_legacy_column('customer_ledger', 'balance_before',
  'balance_before_piasters', 'bigint',
  'round(balance_before_piasters * 100)::bigint');
select public.ohda_legacy_column('customer_ledger', 'balance_after',
  'balance_after_piasters', 'bigint',
  'round(balance_after_piasters * 100)::bigint');
select public.ohda_legacy_column('orders', 'total', 'total_piasters',
  'bigint', 'round(total_piasters * 100)::bigint');
select public.ohda_legacy_column('orders', 'paid', 'paid_piasters',
  'bigint', 'round(paid_piasters * 100)::bigint');
select public.ohda_legacy_column('orders', 'debt_added', 'debt_added_piasters',
  'bigint', 'round(debt_added_piasters * 100)::bigint');
select public.ohda_legacy_column('orders', 'old_debt_collected',
  'old_debt_collected_piasters', 'bigint',
  'round(old_debt_collected_piasters * 100)::bigint');
select public.ohda_legacy_column('order_items', 'quantity', 'quantity_units',
  'integer', 'round(quantity_units)::integer');
select public.ohda_legacy_column('order_items', 'base_quantity',
  'base_quantity_pieces', 'integer', 'round(base_quantity_pieces)::integer');
select public.ohda_legacy_column('order_items', 'unit_price',
  'unit_price_piasters', 'bigint', 'round(unit_price_piasters * 100)::bigint');
select public.ohda_legacy_column('order_items', 'total', 'total_piasters',
  'bigint', 'round(total_piasters * 100)::bigint');
select public.ohda_legacy_column('delivery_orders', 'total', 'total_piasters',
  'bigint', 'round(total_piasters * 100)::bigint');
select public.ohda_legacy_column('delivery_orders', 'paid', 'paid_piasters',
  'bigint', 'round(paid_piasters * 100)::bigint');
select public.ohda_legacy_column('delivery_orders', 'debt_added',
  'debt_added_piasters', 'bigint', 'round(debt_added_piasters * 100)::bigint');
select public.ohda_legacy_column('delivery_order_items', 'quantity',
  'quantity_units', 'integer', 'round(quantity_units)::integer');
select public.ohda_legacy_column('delivery_order_items', 'base_quantity',
  'base_quantity_pieces', 'integer', 'round(base_quantity_pieces)::integer');
select public.ohda_legacy_column('delivery_order_items', 'unit_price',
  'unit_price_piasters', 'bigint', 'round(unit_price_piasters * 100)::bigint');
select public.ohda_legacy_column('delivery_order_items', 'total',
  'total_piasters', 'bigint', 'round(total_piasters * 100)::bigint');
select public.ohda_legacy_column('expenses', 'amount', 'amount_piasters',
  'bigint', 'round(amount_piasters * 100)::bigint');
select public.ohda_legacy_column('stock_alerts', 'quantity_left',
  'quantity_left_pieces', 'integer', 'round(quantity_left_pieces)::integer');

drop function public.ohda_legacy_column(text, text, text, text, text);

drop function if exists public.create_customer_order(
  uuid, uuid, uuid, jsonb, text, numeric, numeric, text);
drop function if exists public.collect_customer_debt(
  uuid, uuid, uuid, numeric, text, text);
drop function if exists public.record_no_purchase(uuid, uuid, uuid, text, text);
drop function if exists public.create_delivery_order(uuid, uuid, uuid, jsonb, text);
drop function if exists public.deliver_delivery_order(uuid, uuid, text, numeric, text);
drop function if exists public.submit_expense(
  uuid, uuid, text, numeric, text, text, date);
drop function if exists public.create_stock_alert(uuid, uuid, text, numeric, text);
drop function if exists public.adjust_customer_debt(uuid, uuid, numeric, text);
drop function if exists public.record_movement(
  uuid, uuid, uuid, text, numeric, numeric, numeric, text, text, text, text);
drop function if exists public.confirm_load(uuid);
drop function if exists public.reverse_movement(uuid, text);
drop function if exists public.submit_day_closing(uuid, date, jsonb, text);

-- ----------------------------------------------------------------------------
-- 1) products catalogue columns + core extensions
-- ----------------------------------------------------------------------------

alter table public.products
  add column if not exists category  text,
  add column if not exists sku       text,
  add column if not exists base_unit text,
  add column if not exists barcode   text,
  add column if not exists client_created_at timestamptz;

do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'products_category_len'
                   and conrelid = 'public.products'::regclass) then
    alter table public.products add constraint products_category_len
      check (category is null or char_length(btrim(category)) between 1 and 80);
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'products_sku_len'
                   and conrelid = 'public.products'::regclass) then
    alter table public.products add constraint products_sku_len
      check (sku is null or char_length(btrim(sku)) between 1 and 64);
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'products_base_unit_len'
                   and conrelid = 'public.products'::regclass) then
    alter table public.products add constraint products_base_unit_len
      check (base_unit is null or char_length(btrim(base_unit)) between 1 and 40);
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'products_barcode_len'
                   and conrelid = 'public.products'::regclass) then
    alter table public.products add constraint products_barcode_len
      check (barcode is null or char_length(btrim(barcode)) between 1 and 64);
  end if;
end;
$$;

create unique index if not exists uq_products_business_sku
  on public.products (business_id, sku) where sku is not null;
create unique index if not exists uq_products_business_barcode
  on public.products (business_id, barcode) where barcode is not null;

update public.products set base_unit = unit where base_unit is null;

alter table public.loads
  add column if not exists client_op_id uuid,
  add column if not exists client_created_at timestamptz,
  add column if not exists confirmed_client_created_at timestamptz,
  add column if not exists confirmed_by uuid
    references auth.users (id) on delete set null,
  add column if not exists cancelled_by uuid
    references auth.users (id) on delete set null,
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancellation_client_created_at timestamptz;
create unique index if not exists uq_loads_client_op_id
  on public.loads (client_op_id) where client_op_id is not null;

alter table public.load_items
  add column if not exists unit_id uuid,
  add column if not exists unit_kind text
    check (unit_kind is null or unit_kind in ('piece', 'dozen', 'carton')),
  add column if not exists unit_name text
    check (unit_name is null or char_length(btrim(unit_name)) between 1 and 40),
  add column if not exists quantity_units integer
    check (quantity_units is null or quantity_units > 0),
  add column if not exists conversion_to_base integer
    check (conversion_to_base is null or conversion_to_base > 0),
  add column if not exists pieces_per_carton integer
    check (pieces_per_carton is null or pieces_per_carton > 0),
  add column if not exists dozens_per_carton numeric(10, 3)
    check (dozens_per_carton is null or dozens_per_carton > 0);
alter table public.load_items
  add column if not exists quantity_pieces integer
    generated always as (quantity) stored;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'load_items_pieces_consistent'
                   and conrelid = 'public.load_items'::regclass) then
    alter table public.load_items add constraint load_items_pieces_consistent
      check (quantity_units is null or conversion_to_base is null
             or quantity = quantity_units * conversion_to_base);
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'load_items_carton_consistent'
                   and conrelid = 'public.load_items'::regclass) then
    alter table public.load_items add constraint load_items_carton_consistent
      check (dozens_per_carton is null or pieces_per_carton is null
             or pieces_per_carton = dozens_per_carton * 12);
  end if;
end;
$$;

alter table public.movements
  add column if not exists client_created_at timestamptz,
  add column if not exists customer_id uuid,
  add column if not exists order_id uuid,
  add column if not exists delivery_order_id uuid;
alter table public.movements
  add column if not exists quantity_pieces integer
    generated always as (quantity) stored,
  add column if not exists unit_price_piasters bigint
    generated always as (unit_price) stored,
  add column if not exists total_amount_piasters bigint
    generated always as (total_amount) stored;
alter table public.movements
  drop constraint if exists movements_payment_type_check;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'movements_payment_type_check'
                   and conrelid = 'public.movements'::regclass) then
    alter table public.movements add constraint movements_payment_type_check
      check (payment_type is null
             or payment_type in ('cash', 'credit', 'transfer'));
  end if;
end;
$$;
-- A reversal of a collection movement has product_id null (like the
-- collection itself); the init check only exempted 'collection', which
-- made reversing/cancelling/editing any order with an old-debt collection
-- fail. Replace it with a named check that also exempts 'reversal'
-- (reverses_id still pins a reversal to its original movement).
alter table public.movements drop constraint if exists movements_check;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'movements_product_required'
                   and conrelid = 'public.movements'::regclass) then
    alter table public.movements
      add constraint movements_product_required
      check (type in ('collection', 'reversal')
             or product_id is not null);
  end if;
end;
$$;
create index if not exists idx_movements_order
  on public.movements (order_id) where order_id is not null;
create index if not exists idx_movements_customer
  on public.movements (customer_id, created_at desc)
  where customer_id is not null;

alter table public.day_closings
  add column if not exists client_op_id uuid,
  add column if not exists client_created_at timestamptz,
  add column if not exists reviewed_by uuid
    references auth.users (id) on delete set null,
  add column if not exists reviewed_client_created_at timestamptz,
  add column if not exists cash_sales_piasters bigint not null default 0,
  add column if not exists transfer_sales_piasters bigint not null default 0,
  add column if not exists credit_sales_piasters bigint not null default 0,
  add column if not exists delivery_cash_piasters bigint not null default 0,
  add column if not exists delivery_transfer_piasters bigint not null default 0,
  add column if not exists delivery_credit_piasters bigint not null default 0,
  add column if not exists collections_cash_piasters bigint not null default 0,
  add column if not exists collections_transfer_piasters bigint not null default 0,
  add column if not exists collections_total_piasters bigint not null default 0,
  add column if not exists expenses_piasters bigint not null default 0,
  add column if not exists expenses_submitted_piasters bigint not null default 0,
  add column if not exists expenses_approved_piasters bigint not null default 0,
  add column if not exists gross_cash_piasters bigint not null default 0,
  add column if not exists net_cash_due_piasters bigint not null default 0,
  add column if not exists transfer_total_piasters bigint not null default 0,
  add column if not exists credit_total_piasters bigint not null default 0,
  add column if not exists custody_snapshot jsonb not null default '[]'::jsonb,
  add column if not exists needs_reapproval boolean not null default false,
  add column if not exists correction_reason text
    check (correction_reason is null
           or char_length(correction_reason) <= 1000),
  add column if not exists correction_by uuid
    references auth.users (id) on delete set null,
  add column if not exists correction_at timestamptz,
  add column if not exists correction_order_id uuid,
  add column if not exists correction_revision_id uuid,
  add column if not exists correction_client_op_id uuid;
create unique index if not exists uq_day_closings_client_op_id
  on public.day_closings (client_op_id) where client_op_id is not null;
create index if not exists idx_day_closings_needs_reapproval
  on public.day_closings (business_id, closing_date desc)
  where needs_reapproval;

-- ----------------------------------------------------------------------------
-- 2) product_units: piece = 1, dozen = 12 always, carton per product.
-- price_piasters is the price of THIS unit, set by manager or super admin.
-- ----------------------------------------------------------------------------

create table if not exists public.product_units (
  id                 uuid primary key default gen_random_uuid(),
  business_id        uuid not null references public.businesses (id)
                       on delete cascade,
  product_id         uuid not null,
  unit_kind          text not null default 'piece'
                     check (unit_kind in ('piece', 'dozen', 'carton')),
  name               text not null
                     check (char_length(btrim(name)) between 1 and 40),
  conversion_to_base integer not null check (conversion_to_base > 0),
  pieces_per_carton  integer check (pieces_per_carton is null
                                    or pieces_per_carton > 0),
  dozens_per_carton  numeric(10, 3) check (dozens_per_carton is null
                                           or dozens_per_carton > 0),
  price_piasters     bigint not null default 0 check (price_piasters >= 0),
  active             boolean not null default true,
  created_by         uuid references auth.users (id) on delete set null
                       default auth.uid(),
  client_created_at  timestamptz,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  unique (business_id, id),
  unique (product_id, name),
  unique (product_id, unit_kind),
  foreign key (business_id, product_id)
    references public.products (business_id, id) on delete cascade,
  check (case unit_kind
           when 'piece'  then conversion_to_base = 1
                              and pieces_per_carton is null
                              and dozens_per_carton is null
           when 'dozen'  then conversion_to_base = 12
                              and pieces_per_carton is null
                              and dozens_per_carton is null
           when 'carton' then pieces_per_carton is not null
                              and conversion_to_base = pieces_per_carton
                              and (dozens_per_carton is null
                                   or pieces_per_carton
                                      = dozens_per_carton * 12)
         end)
);

alter table public.product_units
  add column if not exists unit_kind text,
  add column if not exists pieces_per_carton integer,
  add column if not exists dozens_per_carton numeric(10, 3),
  add column if not exists client_created_at timestamptz;
update public.product_units
   set unit_kind = case
         when conversion_to_base = 1 then 'piece'
         when name in ('دستة', 'dozen') or conversion_to_base = 12 then 'dozen'
         else 'carton' end
 where unit_kind is null;
update public.product_units
   set pieces_per_carton = conversion_to_base
 where unit_kind = 'carton' and pieces_per_carton is null;
alter table public.product_units
  alter column unit_kind set default 'piece',
  alter column unit_kind set not null,
  alter column price_piasters set default 0;
update public.product_units set price_piasters = 0 where price_piasters is null;
alter table public.product_units alter column price_piasters set not null;
create unique index if not exists uq_product_units_product_kind
  on public.product_units (product_id, unit_kind);
create index if not exists idx_product_units_business_product
  on public.product_units (business_id, product_id, active);
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'product_units_kind_check'
                   and conrelid = 'public.product_units'::regclass) then
    alter table public.product_units add constraint product_units_kind_check
      check (unit_kind in ('piece', 'dozen', 'carton'));
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'product_units_conversion_check'
                   and conrelid = 'public.product_units'::regclass) then
    alter table public.product_units
      add constraint product_units_conversion_check
      check (case unit_kind
               when 'piece'  then conversion_to_base = 1
                                  and pieces_per_carton is null
                                  and dozens_per_carton is null
               when 'dozen'  then conversion_to_base = 12
                                  and pieces_per_carton is null
                                  and dozens_per_carton is null
               when 'carton' then pieces_per_carton is not null
                                  and conversion_to_base = pieces_per_carton
                                  and (dozens_per_carton is null
                                       or pieces_per_carton
                                          = dozens_per_carton * 12)
             end);
  end if;
end;
$$;

-- Every existing product gets its piece unit (conversion 1). The legacy
-- products.sale_price (EGP numeric) seeds the piece price once, in
-- piasters, then is nulled: prices live in product_units from now on.
insert into public.product_units
  (business_id, product_id, unit_kind, name, conversion_to_base,
   price_piasters, created_by)
select p.business_id, p.id, 'piece', coalesce(p.base_unit, p.unit), 1,
       coalesce(round(p.sale_price * 100), 0)::bigint, p.created_by
from public.products p
on conflict (product_id, unit_kind) do nothing;
update public.products set sale_price = null where sale_price is not null;

-- ----------------------------------------------------------------------------
-- 3) customers + customer_ledger
-- current_debt_piasters is maintained ONLY by RPCs (guard trigger).
-- Opening balance is entered at creation by whoever creates the customer
-- and lands in the ledger as 'opening_balance'.
-- ----------------------------------------------------------------------------

create table if not exists public.customers (
  id                       uuid primary key default gen_random_uuid(),
  business_id              uuid not null references public.businesses (id)
                             on delete cascade,
  assigned_rep_id          uuid,
  name                     text not null
                           check (char_length(btrim(name)) between 1 and 160),
  phone                    text check (phone is null
                             or char_length(btrim(phone)) between 3 and 32),
  whatsapp                 text check (whatsapp is null
                             or char_length(btrim(whatsapp)) between 3 and 32),
  address                  text check (address is null
                                      or char_length(address) <= 500),
  latitude                 numeric(9, 6) check (latitude is null
                             or latitude between -90 and 90),
  longitude                numeric(9, 6) check (longitude is null
                             or longitude between -180 and 180),
  route_order              integer not null default 0 check (route_order >= 0),
  opening_balance_piasters bigint not null default 0
                           check (opening_balance_piasters >= 0),
  current_debt_piasters    bigint not null default 0
                           check (current_debt_piasters >= 0),
  active                   boolean not null default true,
  created_by               uuid references auth.users (id) on delete set null
                             default auth.uid(),
  client_created_at        timestamptz,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  unique (business_id, id),
  foreign key (business_id, assigned_rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict
);

alter table public.customers
  add column if not exists assigned_rep_id uuid,
  add column if not exists opening_balance_piasters bigint
    not null default 0 check (opening_balance_piasters >= 0),
  add column if not exists client_created_at timestamptz;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'customers_assigned_rep_fk'
                   and conrelid = 'public.customers'::regclass) then
    alter table public.customers add constraint customers_assigned_rep_fk
      foreign key (business_id, assigned_rep_id)
      references public.business_members (business_id, user_id)
      on delete restrict;
  end if;
end;
$$;
create index if not exists idx_customers_business_route
  on public.customers (business_id, active, route_order, name);
create index if not exists idx_customers_assigned_rep
  on public.customers (business_id, assigned_rep_id, active);
create index if not exists idx_customers_business_phone
  on public.customers (business_id, phone) where phone is not null;

-- Signed debt ledger in piasters. amount_piasters is the delta:
-- opening_balance +opening, sale/delivery +debt_added, collection -amount,
-- cancellation mirrors the cancelled order, adjustment new-old.
-- created_by is the actor; client_created_at device time, created_at server.
create table if not exists public.customer_ledger (
  id                      uuid primary key default gen_random_uuid(),
  business_id             uuid not null references public.businesses (id)
                            on delete cascade,
  customer_id             uuid not null,
  rep_id                  uuid,
  type                    text not null check (type in
                            ('opening_balance', 'sale', 'collection',
                             'adjustment', 'delivery', 'cancellation',
                             'edit_reversal', 'edit_sale',
                             'edit_collection')),
  amount_piasters         bigint not null,
  balance_before_piasters bigint not null check (balance_before_piasters >= 0),
  balance_after_piasters  bigint not null check (balance_after_piasters >= 0),
  payment_type            text check (payment_type is null
                                      or payment_type in ('cash', 'transfer')),
  reference_id            uuid,
  client_op_id            uuid not null unique,
  note                    text check (note is null or char_length(note) <= 1000),
  created_by              uuid references auth.users (id) on delete set null,
  client_created_at       timestamptz,
  created_at              timestamptz not null default now(),
  foreign key (business_id, customer_id)
    references public.customers (business_id, id) on delete restrict,
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict,
  check (balance_after_piasters = balance_before_piasters + amount_piasters)
);

alter table public.customer_ledger
  add column if not exists payment_type text
    check (payment_type is null or payment_type in ('cash', 'transfer')),
  add column if not exists client_created_at timestamptz;
alter table public.customer_ledger
  drop constraint if exists customer_ledger_type_check;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'customer_ledger_type_check'
                   and conrelid = 'public.customer_ledger'::regclass) then
    alter table public.customer_ledger add constraint customer_ledger_type_check
      check (type in ('opening_balance', 'sale', 'collection',
                      'adjustment', 'delivery', 'cancellation',
                      'edit_reversal', 'edit_sale', 'edit_collection'));
  end if;
end;
$$;
create index if not exists idx_customer_ledger_customer_created
  on public.customer_ledger (customer_id, created_at desc);
create index if not exists idx_customer_ledger_business_created
  on public.customer_ledger (business_id, created_at desc);

-- ----------------------------------------------------------------------------
-- 4) orders + order_items (rep sale at his customer, deducted from car
-- custody in pieces). The order id is the client-generated UUID.
-- ----------------------------------------------------------------------------

create table if not exists public.orders (
  id                          uuid primary key,
  business_id                 uuid not null references public.businesses (id)
                                on delete cascade,
  customer_id                 uuid not null,
  rep_id                      uuid not null,
  total_piasters              bigint not null check (total_piasters >= 0),
  paid_piasters               bigint not null default 0
                                check (paid_piasters >= 0),
  paid_method                 text check (paid_method is null
                                or paid_method in ('cash', 'transfer')),
  debt_added_piasters         bigint not null default 0
                                check (debt_added_piasters >= 0),
  old_debt_collected_piasters bigint not null default 0
                                check (old_debt_collected_piasters >= 0),
  payment_type                text not null check (payment_type in
                                ('cash', 'credit', 'transfer', 'partial')),
  status                      text not null default 'completed'
                                check (status in ('completed', 'cancelled')),
  sync_status                 text not null default 'synced'
                                check (sync_status in ('synced', 'pending')),
  note                        text check (note is null
                                           or char_length(note) <= 1000),
  cancelled_by                uuid references auth.users (id)
                                on delete set null,
  cancelled_at                timestamptz,
  cancellation_reason         text check (cancellation_reason is null
                                or char_length(cancellation_reason) <= 1000),
  cancellation_client_op_id   uuid,
  cancellation_client_created_at timestamptz,
  revision_number             integer not null default 0
                                check (revision_number >= 0),
  last_edited_by              uuid references auth.users (id)
                                on delete set null,
  last_edited_at              timestamptz,
  last_edit_client_op_id      uuid,
  last_edit_client_created_at timestamptz,
  client_created_at           timestamptz,
  created_at                  timestamptz not null default now(),
  updated_at                  timestamptz not null default now(),
  foreign key (business_id, customer_id)
    references public.customers (business_id, id) on delete restrict,
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict,
  check (paid_piasters <= total_piasters),
  check (debt_added_piasters = total_piasters - paid_piasters),
  check ((paid_piasters = 0 and paid_method is null)
         or (paid_piasters > 0 and paid_method in ('cash', 'transfer'))),
  check ((status = 'cancelled') = (cancelled_at is not null))
);

alter table public.orders
  add column if not exists paid_method text
    check (paid_method is null or paid_method in ('cash', 'transfer')),
  add column if not exists cancelled_by uuid
    references auth.users (id) on delete set null,
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancellation_reason text
    check (cancellation_reason is null
           or char_length(cancellation_reason) <= 1000),
  add column if not exists cancellation_client_op_id uuid,
  add column if not exists cancellation_client_created_at timestamptz,
  add column if not exists revision_number integer not null default 0
    check (revision_number >= 0),
  add column if not exists last_edited_by uuid
    references auth.users (id) on delete set null,
  add column if not exists last_edited_at timestamptz,
  add column if not exists last_edit_client_op_id uuid,
  add column if not exists last_edit_client_created_at timestamptz,
  add column if not exists client_created_at timestamptz;
update public.orders
   set paid_method = case when payment_type in ('cash', 'transfer')
                          then payment_type else 'cash' end
 where paid_piasters > 0 and paid_method is null;
update public.orders set cancelled_at = updated_at
 where status = 'cancelled' and cancelled_at is null;
create index if not exists idx_orders_business_created
  on public.orders (business_id, created_at desc);
create index if not exists idx_orders_rep_created
  on public.orders (rep_id, created_at desc);
create index if not exists idx_orders_customer_created
  on public.orders (customer_id, created_at desc);

create table if not exists public.order_items (
  id                    uuid primary key default gen_random_uuid(),
  order_id              uuid not null references public.orders (id)
                          on delete cascade,
  product_id            uuid not null references public.products (id)
                          on delete restrict,
  unit_id               uuid references public.product_units (id)
                          on delete restrict,
  unit_kind             text check (unit_kind is null
                          or unit_kind in ('piece', 'dozen', 'carton')),
  unit_name             text not null
                          check (char_length(btrim(unit_name)) between 1 and 40),
  quantity_units        integer not null check (quantity_units > 0),
  conversion_to_base    integer check (conversion_to_base is null
                                       or conversion_to_base > 0),
  pieces_per_carton     integer check (pieces_per_carton is null
                                       or pieces_per_carton > 0),
  dozens_per_carton     numeric(10, 3) check (dozens_per_carton is null
                                              or dozens_per_carton > 0),
  base_quantity_pieces  integer not null check (base_quantity_pieces > 0),
  unit_price_piasters   bigint not null check (unit_price_piasters >= 0),
  total_piasters        bigint not null check (total_piasters >= 0),
  revision_number       integer not null default 0
                          check (revision_number >= 0),
  superseded_at         timestamptz,
  superseded_by_revision integer
                          check (superseded_by_revision is null
                                 or superseded_by_revision > 0),
  created_at            timestamptz not null default now(),
  check (total_piasters = quantity_units::bigint * unit_price_piasters),
  check (conversion_to_base is null
         or base_quantity_pieces = quantity_units * conversion_to_base)
);

alter table public.order_items
  add column if not exists revision_number integer not null default 0
    check (revision_number >= 0),
  add column if not exists superseded_at timestamptz,
  add column if not exists superseded_by_revision integer
    check (superseded_by_revision is null or superseded_by_revision > 0),
  add column if not exists unit_kind text
    check (unit_kind is null or unit_kind in ('piece', 'dozen', 'carton')),
  add column if not exists conversion_to_base integer
    check (conversion_to_base is null or conversion_to_base > 0),
  add column if not exists pieces_per_carton integer
    check (pieces_per_carton is null or pieces_per_carton > 0),
  add column if not exists dozens_per_carton numeric(10, 3)
    check (dozens_per_carton is null or dozens_per_carton > 0);
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'order_items_superseded_consistent'
                   and conrelid = 'public.order_items'::regclass) then
    alter table public.order_items
      add constraint order_items_superseded_consistent
      check ((superseded_at is null) = (superseded_by_revision is null)
             and (superseded_by_revision is null
                  or superseded_by_revision > revision_number));
  end if;
end;
$$;
create index if not exists idx_order_items_order
  on public.order_items (order_id);
create index if not exists idx_order_items_order_current
  on public.order_items (order_id) where superseded_at is null;
create index if not exists idx_order_items_product
  on public.order_items (product_id);

-- ----------------------------------------------------------------------------
-- 4b) order_revisions: audited edit history. One row per successful
-- edit_customer_order, with exact before/after snapshots (order + current
-- items + customer debt + closing status), actor + role, mandatory reason,
-- and the closing correction it caused. Immutable evidence; the movements
-- and ledger entries of the edit point back here via order_revision_id
-- (deferrable FKs: the revision row is written last, in the same
-- transaction, so its after_snapshot is exact).
-- ----------------------------------------------------------------------------

create table if not exists public.order_revisions (
  id                        uuid primary key default gen_random_uuid(),
  business_id               uuid not null references public.businesses (id)
                              on delete cascade,
  order_id                  uuid not null references public.orders (id)
                              on delete restrict,
  customer_id               uuid not null,
  rep_id                    uuid not null,
  revision_number           integer not null check (revision_number > 0),
  client_op_id              uuid not null unique,
  request_hash              text not null
                              check (char_length(request_hash) = 32),
  actor_id                  uuid references auth.users (id)
                              on delete set null,
  actor_role                text not null
                              check (actor_role in
                                     ('rep', 'manager', 'super_admin')),
  reason                    text not null
                              check (char_length(btrim(reason))
                                     between 1 and 1000),
  before_snapshot           jsonb not null
                              check (jsonb_typeof(before_snapshot) = 'object'),
  after_snapshot            jsonb not null
                              check (jsonb_typeof(after_snapshot) = 'object'),
  debt_before_piasters      bigint not null check (debt_before_piasters >= 0),
  debt_after_piasters       bigint not null check (debt_after_piasters >= 0),
  closing_id                uuid references public.day_closings (id)
                              on delete restrict,
  closing_status_before     text
                              check (closing_status_before is null
                                     or closing_status_before in
                                        ('submitted', 'approved', 'returned')),
  closing_status_after      text
                              check (closing_status_after is null
                                     or closing_status_after in
                                        ('submitted', 'approved', 'returned')),
  closing_needs_reapproval  boolean not null default false,
  closing_after_snapshot    jsonb
                              check (closing_after_snapshot is null
                                     or jsonb_typeof(closing_after_snapshot)
                                        = 'object'),
  client_created_at         timestamptz,
  created_at                timestamptz not null default now(),
  unique (order_id, revision_number),
  foreign key (business_id, customer_id)
    references public.customers (business_id, id) on delete restrict,
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict,
  check ((closing_id is null) = (closing_status_before is null)),
  check (closing_needs_reapproval = false or closing_id is not null)
);
create index if not exists idx_order_revisions_order
  on public.order_revisions (order_id, revision_number);
create index if not exists idx_order_revisions_business_created
  on public.order_revisions (business_id, created_at desc);
create index if not exists idx_order_revisions_actor
  on public.order_revisions (actor_id, created_at desc);

alter table public.movements
  add column if not exists order_revision_id uuid;
alter table public.customer_ledger
  add column if not exists order_revision_id uuid;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'movements_order_revision_fk'
                   and conrelid = 'public.movements'::regclass) then
    alter table public.movements add constraint movements_order_revision_fk
      foreign key (order_revision_id)
      references public.order_revisions (id) on delete restrict
      deferrable initially deferred;
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'customer_ledger_order_revision_fk'
                   and conrelid = 'public.customer_ledger'::regclass) then
    alter table public.customer_ledger
      add constraint customer_ledger_order_revision_fk
      foreign key (order_revision_id)
      references public.order_revisions (id) on delete restrict
      deferrable initially deferred;
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'day_closings_correction_order_fk'
                   and conrelid = 'public.day_closings'::regclass) then
    alter table public.day_closings
      add constraint day_closings_correction_order_fk
      foreign key (correction_order_id)
      references public.orders (id) on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'day_closings_correction_revision_fk'
                   and conrelid = 'public.day_closings'::regclass) then
    alter table public.day_closings
      add constraint day_closings_correction_revision_fk
      foreign key (correction_revision_id)
      references public.order_revisions (id) on delete restrict
      deferrable initially deferred;
  end if;
end;
$$;
create index if not exists idx_movements_order_revision
  on public.movements (order_revision_id) where order_revision_id is not null;
create index if not exists idx_customer_ledger_order_revision
  on public.customer_ledger (order_revision_id)
  where order_revision_id is not null;

-- ----------------------------------------------------------------------------
-- 5) delivery_orders + items. Separate shop goods: NO car-custody
-- deduction and NO stock movement, ever; debt changes only on delivery.
-- ----------------------------------------------------------------------------

create table if not exists public.delivery_orders (
  id                          uuid primary key default gen_random_uuid(),
  business_id                 uuid not null references public.businesses (id)
                                on delete cascade,
  customer_id                 uuid not null,
  assigned_rep_id             uuid not null,
  total_piasters              bigint not null check (total_piasters >= 0),
  paid_piasters               bigint not null default 0
                                check (paid_piasters >= 0),
  paid_method                 text check (paid_method is null
                                or paid_method in ('cash', 'transfer')),
  debt_added_piasters         bigint not null default 0
                                check (debt_added_piasters >= 0),
  payment_type                text check (payment_type is null
                                or payment_type in
                                ('cash', 'credit', 'transfer', 'partial')),
  status                      text not null default 'pending'
                                check (status in
                                ('pending', 'delivered', 'cancelled')),
  note                        text check (note is null
                                           or char_length(note) <= 1000),
  created_by                  uuid references auth.users (id)
                                on delete set null default auth.uid(),
  client_created_at           timestamptz,
  created_at                  timestamptz not null default now(),
  updated_at                  timestamptz not null default now(),
  delivered_at                timestamptz,
  delivered_client_created_at timestamptz,
  cancelled_by                uuid references auth.users (id)
                                on delete set null,
  cancelled_at                timestamptz,
  cancellation_client_created_at timestamptz,
  client_op_id                uuid unique,
  foreign key (business_id, customer_id)
    references public.customers (business_id, id) on delete restrict,
  foreign key (business_id, assigned_rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict,
  check (paid_piasters <= total_piasters),
  check ((status = 'delivered') = (delivered_at is not null)),
  check (case when status = 'delivered'
              then debt_added_piasters = total_piasters - paid_piasters
              else paid_piasters = 0 and debt_added_piasters = 0 end),
  check ((paid_piasters = 0 and paid_method is null)
         or (paid_piasters > 0 and paid_method in ('cash', 'transfer')))
);

alter table public.delivery_orders
  add column if not exists paid_method text
    check (paid_method is null or paid_method in ('cash', 'transfer')),
  add column if not exists client_created_at timestamptz,
  add column if not exists delivered_client_created_at timestamptz,
  add column if not exists cancelled_by uuid
    references auth.users (id) on delete set null,
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancellation_client_created_at timestamptz;
update public.delivery_orders
   set paid_method = case when payment_type in ('cash', 'transfer')
                          then payment_type else 'cash' end
 where paid_piasters > 0 and paid_method is null;
create index if not exists idx_delivery_orders_business_status
  on public.delivery_orders (business_id, status, created_at desc);
create index if not exists idx_delivery_orders_rep_status
  on public.delivery_orders (assigned_rep_id, status, created_at desc);
create index if not exists idx_delivery_orders_customer
  on public.delivery_orders (customer_id, created_at desc);

create table if not exists public.delivery_order_items (
  id                    uuid primary key default gen_random_uuid(),
  delivery_order_id     uuid not null references public.delivery_orders (id)
                          on delete cascade,
  product_id            uuid not null references public.products (id)
                          on delete restrict,
  unit_id               uuid references public.product_units (id)
                          on delete restrict,
  unit_kind             text check (unit_kind is null
                          or unit_kind in ('piece', 'dozen', 'carton')),
  unit_name             text not null
                          check (char_length(btrim(unit_name)) between 1 and 40),
  quantity_units        integer not null check (quantity_units > 0),
  conversion_to_base    integer check (conversion_to_base is null
                                       or conversion_to_base > 0),
  pieces_per_carton     integer check (pieces_per_carton is null
                                       or pieces_per_carton > 0),
  dozens_per_carton     numeric(10, 3) check (dozens_per_carton is null
                                              or dozens_per_carton > 0),
  base_quantity_pieces  integer not null check (base_quantity_pieces > 0),
  unit_price_piasters   bigint not null check (unit_price_piasters >= 0),
  total_piasters        bigint not null check (total_piasters >= 0),
  created_at            timestamptz not null default now(),
  check (total_piasters = quantity_units::bigint * unit_price_piasters),
  check (conversion_to_base is null
         or base_quantity_pieces = quantity_units * conversion_to_base)
);

alter table public.delivery_order_items
  add column if not exists unit_kind text
    check (unit_kind is null or unit_kind in ('piece', 'dozen', 'carton')),
  add column if not exists conversion_to_base integer
    check (conversion_to_base is null or conversion_to_base > 0),
  add column if not exists pieces_per_carton integer
    check (pieces_per_carton is null or pieces_per_carton > 0),
  add column if not exists dozens_per_carton numeric(10, 3)
    check (dozens_per_carton is null or dozens_per_carton > 0);
create index if not exists idx_delivery_order_items_order
  on public.delivery_order_items (delivery_order_id);
create index if not exists idx_delivery_order_items_product
  on public.delivery_order_items (product_id);

-- ----------------------------------------------------------------------------
-- 6) expenses / stock_alerts / route_visits
-- ----------------------------------------------------------------------------

create table if not exists public.expenses (
  id                uuid primary key,
  business_id       uuid not null references public.businesses (id)
                      on delete cascade,
  rep_id            uuid not null,
  category          text not null check (category in
                      ('fuel', 'toll', 'maintenance', 'other')),
  amount_piasters   bigint not null check (amount_piasters > 0),
  note              text check (note is null or char_length(note) <= 1000),
  image_path        text check (image_path is null
                                or char_length(image_path) <= 512),
  expense_date      date not null default current_date
                      check (expense_date >= date '2020-01-01'),
  client_op_id      uuid not null unique,
  status            text not null default 'submitted'
                      check (status in ('submitted', 'approved', 'rejected')),
  client_created_at timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict
);
alter table public.expenses
  add column if not exists client_created_at timestamptz;
create index if not exists idx_expenses_business_date
  on public.expenses (business_id, expense_date desc);
create index if not exists idx_expenses_rep_date
  on public.expenses (rep_id, expense_date desc);

create table if not exists public.stock_alerts (
  id                    uuid primary key default gen_random_uuid(),
  business_id           uuid not null references public.businesses (id)
                          on delete cascade,
  rep_id                uuid not null,
  product_id            uuid not null,
  unit_name             text not null
                          check (char_length(btrim(unit_name)) between 1 and 40),
  quantity_left_pieces  integer not null check (quantity_left_pieces >= 0),
  note                  text check (note is null or char_length(note) <= 1000),
  status                text not null default 'open'
                          check (status in ('open', 'acknowledged', 'resolved')),
  last_client_op_id     uuid,
  client_created_at     timestamptz,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  foreign key (business_id, product_id)
    references public.products (business_id, id) on delete restrict,
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict
);
alter table public.stock_alerts
  add column if not exists last_client_op_id uuid,
  add column if not exists client_created_at timestamptz;
create index if not exists idx_stock_alerts_business_status
  on public.stock_alerts (business_id, status, created_at desc);
create index if not exists idx_stock_alerts_rep_status
  on public.stock_alerts (rep_id, status, created_at desc);

create table if not exists public.route_visits (
  id                uuid primary key default gen_random_uuid(),
  business_id       uuid not null references public.businesses (id)
                      on delete cascade,
  customer_id       uuid not null,
  rep_id            uuid not null,
  result            text not null check (result in ('purchased', 'no_purchase')),
  reason            text check (reason is null
                      or char_length(btrim(reason)) between 1 and 500),
  note              text check (note is null or char_length(note) <= 1000),
  visited_at        timestamptz not null default now(),
  client_op_id      uuid not null unique,
  client_created_at timestamptz,
  created_at        timestamptz not null default now(),
  foreign key (business_id, customer_id)
    references public.customers (business_id, id) on delete restrict,
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id)
    on delete restrict,
  check (result = 'purchased' or reason is not null)
);
alter table public.route_visits
  add column if not exists client_created_at timestamptz;
create index if not exists idx_route_visits_business_visited
  on public.route_visits (business_id, visited_at desc);
create index if not exists idx_route_visits_rep_visited
  on public.route_visits (rep_id, visited_at desc);
create index if not exists idx_route_visits_customer_visited
  on public.route_visits (customer_id, visited_at desc);

-- ----------------------------------------------------------------------------
-- 7) rep_invite_codes: one-time, 48 hours, hash only
-- ----------------------------------------------------------------------------

create table if not exists public.rep_invite_codes (
  id                uuid primary key default gen_random_uuid(),
  business_id       uuid not null references public.businesses (id)
                      on delete cascade,
  code_hash         text not null unique
                      check (code_hash ~ '^[a-f0-9]{64}$'),
  created_by        uuid not null references auth.users (id)
                      on delete restrict,
  expires_at        timestamptz not null,
  used_by           uuid references auth.users (id) on delete set null,
  used_at           timestamptz,
  client_created_at timestamptz,
  created_at        timestamptz not null default now(),
  check ((used_by is null) = (used_at is null)),
  check (expires_at > created_at)
);
create index if not exists idx_rep_invite_codes_business
  on public.rep_invite_codes (business_id, created_at desc);

-- ----------------------------------------------------------------------------
-- 8) Notifications: device tokens + outbox (no FCM key in SQL/repo;
-- a later Edge Function/Worker with an external secret drains the outbox
-- as service_role and updates status/attempts/sent_at/error).
-- ----------------------------------------------------------------------------

create table if not exists public.device_tokens (
  id                uuid primary key default gen_random_uuid(),
  user_id           uuid not null references auth.users (id) on delete cascade,
  business_id       uuid references public.businesses (id) on delete cascade,
  token             text not null unique
                      check (char_length(btrim(token)) between 10 and 4096),
  platform          text not null default 'android'
                      check (platform in ('android', 'ios', 'web', 'other')),
  app_version       text check (app_version is null
                                or char_length(btrim(app_version)) between 1 and 64),
  active            boolean not null default true,
  last_seen_at      timestamptz not null default now(),
  client_created_at timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
create index if not exists idx_device_tokens_user_active
  on public.device_tokens (user_id, active);
create index if not exists idx_device_tokens_business
  on public.device_tokens (business_id) where business_id is not null;

create table if not exists public.notification_events (
  id                uuid primary key default gen_random_uuid(),
  business_id       uuid references public.businesses (id) on delete cascade,
  recipient_user_id uuid not null references auth.users (id) on delete cascade,
  type              text not null check (type in
                      ('delivery_new', 'delivery_cancelled',
                       'custody_issued', 'closing_approved',
                       'closing_returned', 'stock_alert', 'sync_rejected',
                       'order_edited')),
  title             text not null
                      check (char_length(btrim(title)) between 1 and 160),
  body              text not null
                      check (char_length(btrim(body)) between 1 and 500),
  data              jsonb not null default '{}'::jsonb
                      check (jsonb_typeof(data) = 'object'),
  status            text not null default 'pending'
                      check (status in ('pending', 'sent', 'failed')),
  attempts          integer not null default 0 check (attempts >= 0),
  dedupe_key        text unique
                      check (dedupe_key is null
                             or char_length(dedupe_key) between 1 and 200),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  sent_at           timestamptz,
  error             text check (error is null or char_length(error) <= 2000),
  check ((status = 'sent') = (sent_at is not null))
);
alter table public.notification_events
  drop constraint if exists notification_events_type_check;
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'notification_events_type_check'
                   and conrelid = 'public.notification_events'::regclass) then
    alter table public.notification_events
      add constraint notification_events_type_check
      check (type in ('delivery_new', 'delivery_cancelled',
                      'custody_issued', 'closing_approved',
                      'closing_returned', 'stock_alert', 'sync_rejected',
                      'order_edited'));
  end if;
end;
$$;
create index if not exists idx_notification_events_recipient_created
  on public.notification_events (recipient_user_id, created_at desc);
create index if not exists idx_notification_events_outbox
  on public.notification_events (status, created_at)
  where status in ('pending', 'failed');
create index if not exists idx_notification_events_business
  on public.notification_events (business_id, created_at desc)
  where business_id is not null;

-- Deferred FKs for core columns added in section 1
do $$
begin
  if not exists (select 1 from pg_constraint
                 where conname = 'load_items_unit_fk'
                   and conrelid = 'public.load_items'::regclass) then
    alter table public.load_items add constraint load_items_unit_fk
      foreign key (unit_id) references public.product_units (id)
      on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'movements_customer_fk'
                   and conrelid = 'public.movements'::regclass) then
    alter table public.movements add constraint movements_customer_fk
      foreign key (customer_id) references public.customers (id)
      on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'movements_order_fk'
                   and conrelid = 'public.movements'::regclass) then
    alter table public.movements add constraint movements_order_fk
      foreign key (order_id) references public.orders (id)
      on delete restrict;
  end if;
  if not exists (select 1 from pg_constraint
                 where conname = 'movements_delivery_order_fk'
                   and conrelid = 'public.movements'::regclass) then
    alter table public.movements add constraint movements_delivery_order_fk
      foreign key (delivery_order_id) references public.delivery_orders (id)
      on delete restrict;
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- 9) Internal helpers. ohda_* helpers are NOT granted to authenticated
-- (except the role checks RLS policies evaluate as the querying user).
-- Transaction-local flags are set only inside definer RPCs after their
-- role checks; PostgREST clients cannot set them.
-- ----------------------------------------------------------------------------

create or replace function public.ohda_set_debt_override()
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform set_config('ohda.debt_override', '1', true);
end;
$$;

create or replace function public.ohda_set_field_rpc()
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform set_config('ohda.field_rpc', '1', true);
end;
$$;

-- Set only inside edit_customer_order, after its role/window/closing
-- checks; lets the orders/order_items guards accept exactly that edit.
create or replace function public.ohda_set_order_edit()
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform set_config('ohda.order_edit', '1', true);
end;
$$;

create or replace function public.ohda_cairo_date(p_ts timestamptz)
returns date language sql stable set search_path = '' as $$
  select (p_ts at time zone 'Africa/Cairo')::date;
$$;

create or replace function public.ohda_business_active(p_business_id uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  return exists (select 1 from public.businesses b
                 where b.id = p_business_id and b.active);
end;
$$;

-- Operational manager/super: a suspended business refuses everyone,
-- including the super admin (reactivation is the admin RPCs' job).
create or replace function public.ohda_is_manager_or_super(p_business_id uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  return public.is_supplier(p_business_id)
      or (public.is_super_admin()
          and public.ohda_business_active(p_business_id));
end;
$$;

-- Read-only variant for RLS oversight rows (ledger/customers/delivery):
-- the super admin may still read a suspended business's records.
create or replace function public.ohda_can_read_manager_or_super(
  p_business_id uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  return public.is_supplier(p_business_id) or public.is_super_admin();
end;
$$;

create or replace function public.ohda_clean_note(p_note text)
returns text language plpgsql immutable set search_path = '' as $$
declare
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if v_note is not null and char_length(v_note) > 1000 then
    raise exception 'الملحوظة طويلة زيادة (1000 حرف بالكتير)'
      using errcode = '22023', hint = 'note_too_long';
  end if;
  return v_note;
end;
$$;

create or replace function public.ohda_check_client_time(
  p_client_created_at timestamptz)
returns timestamptz language plpgsql stable set search_path = '' as $$
begin
  if p_client_created_at is not null
     and p_client_created_at < timestamptz '2020-01-01 00:00:00+00' then
    raise exception 'وقت الجهاز غير صحيح'
      using errcode = '22023', hint = 'invalid_client_created_at';
  end if;
  return p_client_created_at;
end;
$$;

-- A submitted/approved closing locks that rep's day: no new sales,
-- collections, deliveries, expenses, visits, alerts, custody confirms or
-- cancellations for that Cairo date until the manager returns it.
create or replace function public.ohda_assert_day_open(
  p_business_id uuid, p_rep_id uuid, p_date date)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if exists (select 1 from public.day_closings dc
             where dc.business_id = p_business_id
               and dc.rep_id = p_rep_id
               and dc.closing_date = p_date
               and dc.status in ('submitted', 'approved')) then
    raise exception 'اليوم ده اتقفل خلاص، لازم المدير يرجّع التقفيل الأول'
      using errcode = 'P0001', hint = 'day_closed';
  end if;
end;
$$;

-- Car custody balance in integer pieces. rep_product_balance() keeps its
-- legacy numeric return shape for re-run compatibility; the value is
-- always a whole number of pieces.
create or replace function public.ohda_balance_pieces(
  p_business_id uuid, p_rep_id uuid, p_product_id uuid)
returns bigint language plpgsql stable security definer set search_path = '' as $$
declare
  v_loaded bigint;
  v_moved  bigint;
begin
  select coalesce(sum(li.quantity), 0)::bigint into v_loaded
  from public.loads l
  join public.load_items li on li.load_id = l.id
  where l.business_id = p_business_id
    and l.rep_id = p_rep_id
    and l.status = 'confirmed'
    and li.product_id = p_product_id;

  select coalesce(sum(case m.type
           when 'sale'            then -m.quantity
           when 'customer_return' then  m.quantity
           when 'supplier_return' then -m.quantity
           when 'damaged'         then -m.quantity
           when 'collection'      then  0
           when 'adjustment'      then  m.quantity
           when 'reversal'        then  m.quantity
           else 0 end), 0)::bigint into v_moved
  from public.movements m
  where m.business_id = p_business_id
    and m.rep_id = p_rep_id
    and m.product_id = p_product_id;

  return v_loaded + v_moved;
end;
$$;

create or replace function public.rep_product_balance(
  p_business_id uuid, p_rep_id uuid, p_product_id uuid)
returns numeric language plpgsql stable security definer set search_path = '' as $$
begin
  return public.ohda_balance_pieces(
    p_business_id, p_rep_id, p_product_id)::numeric;
end;
$$;

-- Validate payment shape. Returns the normalized paid_method.
-- cash/transfer = paid in full by that method; credit = nothing paid;
-- partial = part paid (method required), the rest becomes debt.
create or replace function public.ohda_validate_payment(
  p_payment_type text, p_paid_piasters bigint, p_total_piasters bigint,
  p_paid_method text)
returns text language plpgsql immutable set search_path = '' as $$
declare
  v_type   text := coalesce(nullif(btrim(coalesce(p_payment_type, '')), ''),
                            'cash');
  v_method text := nullif(btrim(coalesce(p_paid_method, '')), '');
  v_paid   bigint := coalesce(p_paid_piasters, 0);
begin
  if v_type not in ('cash', 'credit', 'transfer', 'partial') then
    raise exception 'طريقة دفع غير صحيحة (cash/transfer/credit/partial)'
      using errcode = '22023', hint = 'invalid_payment_type';
  end if;
  if v_paid < 0 or v_paid > p_total_piasters then
    raise exception 'المدفوع لازم يكون بين صفر وإجمالي الطلب'
      using errcode = '22023',
            hint = 'paid_exceeds_total: total_piasters='
                   || p_total_piasters::text;
  end if;
  if v_method is not null and v_method not in ('cash', 'transfer') then
    raise exception 'طريقة دفع الجزء المدفوع كاش أو تحويل بس'
      using errcode = '22023', hint = 'invalid_paid_method';
  end if;
  if p_total_piasters = 0 then
    return null;
  end if;
  if v_type in ('cash', 'transfer') then
    if v_paid <> p_total_piasters then
      raise exception 'الدفع الكاش/التحويل لازم يكون الإجمالي كله، والجزئي يبقى partial'
        using errcode = '22023', hint = 'paid_must_equal_total';
    end if;
    if v_method is not null and v_method <> v_type then
      raise exception 'طريقة الدفع مش مطابقة لنوع الدفع'
        using errcode = '22023', hint = 'paid_method_mismatch';
    end if;
    return v_type;
  end if;
  if v_type = 'credit' then
    if v_paid <> 0 then
      raise exception 'الآجل يعني مفيش مدفوع، والجزئي يبقى partial'
        using errcode = '22023', hint = 'credit_must_be_unpaid';
    end if;
    return null;
  end if;
  -- partial
  if v_paid <= 0 or v_paid >= p_total_piasters then
    raise exception 'الدفع الجزئي لازم يكون جزء من الإجمالي والباقي آجل'
      using errcode = '22023', hint = 'invalid_partial_payment';
  end if;
  if v_method is null then
    raise exception 'حدد الجزء المدفوع كاش ولا تحويل'
      using errcode = '22023', hint = 'paid_method_required';
  end if;
  return v_method;
end;
$$;

-- Validate + normalize an items array shared by orders, delivery orders
-- and custody issue. Server prices and converts; the client sends only
-- {product_id, unit_id, quantity_units}. Any discount key, unknown key,
-- fractional quantity or a price different from product_units is refused.
create or replace function public.ohda_parse_sale_items(
  p_business_id uuid, p_items jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_item     jsonb;
  v_lines    jsonb := '[]'::jsonb;
  v_product  public.products;
  v_unit     public.product_units;
  v_qty      numeric;
  v_key      text;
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
      if v_key not in ('product_id', 'unit_id', 'quantity_units',
                       'quantity', 'base_quantity_pieces',
                       'unit_price_piasters') then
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

    if coalesce(v_item ->> 'quantity_units', v_item ->> 'quantity', '')
         !~ '^[0-9]+$' then
      raise exception 'الكمية لازم تكون عدد صحيح من الوحدات: %', v_product.name
        using errcode = '22023', hint = 'invalid_quantity';
    end if;
    v_qty := coalesce(v_item ->> 'quantity_units',
                      v_item ->> 'quantity')::numeric;
    if v_qty <= 0 or v_qty > 1000000000 then
      raise exception 'الكمية لازم تكون أكبر من صفر: %', v_product.name
        using errcode = '22023', hint = 'invalid_quantity';
    end if;

    if v_item ->> 'base_quantity_pieces' is not null
       and (v_item ->> 'base_quantity_pieces')::numeric
           <> v_qty * v_unit.conversion_to_base then
      raise exception 'الكمية بالقطع بيحسبها السيرفر من معامل التحويل'
        using errcode = '22023', hint = 'base_quantity_mismatch';
    end if;
    if v_item ->> 'unit_price_piasters' is not null
       and (v_item ->> 'unit_price_piasters')::numeric
           <> v_unit.price_piasters then
      raise exception 'السعر بيحدده المدير أو السوبر أدمن، ومفيش خصومات'
        using errcode = '22023', hint = 'price_mismatch';
    end if;

    v_lines := v_lines || jsonb_build_object(
      'product_id',           v_product.id,
      'unit_id',              v_unit.id,
      'unit_kind',            v_unit.unit_kind,
      'unit_name',            v_unit.name,
      'quantity_units',       v_qty::integer,
      'conversion_to_base',   v_unit.conversion_to_base,
      'pieces_per_carton',    v_unit.pieces_per_carton,
      'dozens_per_carton',    v_unit.dozens_per_carton,
      'base_quantity_pieces', (v_qty * v_unit.conversion_to_base)::integer,
      'unit_price_piasters',  v_unit.price_piasters,
      'total_piasters',       (v_qty::bigint * v_unit.price_piasters));
  end loop;

  return v_lines;
end;
$$;

create or replace function public.ohda_order_json(p_order_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_order public.orders;
  v_items jsonb;
begin
  select o.* into v_order from public.orders o where o.id = p_order_id;
  select coalesce(jsonb_agg(to_jsonb(i) order by i.created_at, i.id),
                  '[]'::jsonb)
    into v_items
  from public.order_items i
  where i.order_id = p_order_id and i.superseded_at is null;
  return jsonb_build_object('order', to_jsonb(v_order), 'items', v_items);
end;
$$;

create or replace function public.ohda_delivery_json(p_delivery_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_delivery public.delivery_orders;
  v_items    jsonb;
begin
  select d.* into v_delivery
  from public.delivery_orders d where d.id = p_delivery_id;
  select coalesce(jsonb_agg(to_jsonb(i) order by i.created_at, i.id),
                  '[]'::jsonb)
    into v_items
  from public.delivery_order_items i
  where i.delivery_order_id = p_delivery_id;
  return jsonb_build_object(
    'delivery_order', to_jsonb(v_delivery), 'items', v_items);
end;
$$;

-- Enqueue one notification (internal; dedupe_key makes hooks idempotent).
create or replace function public.ohda_notify(
  p_business_id uuid, p_recipient uuid, p_type text, p_title text,
  p_body text, p_data jsonb, p_dedupe_key text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_recipient is null then
    return;
  end if;
  insert into public.notification_events (
    business_id, recipient_user_id, type, title, body, data, dedupe_key)
  values (
    p_business_id, p_recipient, p_type, p_title, p_body,
    coalesce(p_data, '{}'::jsonb), p_dedupe_key)
  on conflict (dedupe_key) do nothing;
end;
$$;

create or replace function public.ohda_notify_managers(
  p_business_id uuid, p_type text, p_title text, p_body text,
  p_data jsonb, p_dedupe_prefix text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  r record;
begin
  for r in
    select bm.user_id from public.business_members bm
    join public.businesses b on b.id = bm.business_id
    where bm.business_id = p_business_id
      and bm.role = 'supplier' and bm.active and b.active
  loop
    perform public.ohda_notify(
      p_business_id, r.user_id, p_type, p_title, p_body, p_data,
      case when p_dedupe_prefix is null then null
           else p_dedupe_prefix || ':' || r.user_id::text end);
  end loop;
end;
$$;

-- ----------------------------------------------------------------------------
-- 10) Guard triggers
-- ----------------------------------------------------------------------------

-- products: super admin only creates/edits/deletes; sale_price is dead.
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
    if not public.is_super_admin() then
      raise exception 'إنشاء وتعديل الأصناف للسوبر أدمن بس'
        using errcode = '42501', hint = 'super_admin_only';
    end if;
    if not public.ohda_business_active(new.business_id) then
      raise exception 'النشاط ده موقوف'
        using errcode = '42501', hint = 'business_inactive';
    end if;
    if tg_op = 'INSERT' and new.created_by is distinct from auth.uid() then
      raise exception 'created_by لازم يكون السوبر أدمن المنشئ'
        using errcode = '42501', hint = 'creator_mismatch';
    end if;
  end if;
  new.base_unit := coalesce(nullif(btrim(coalesce(new.base_unit, '')), ''),
                            new.unit);
  return new;
end;
$$;

drop trigger if exists trg_products_default_base_unit on public.products;
drop trigger if exists trg_products_guard on public.products;
create trigger trg_products_guard
  before insert or update or delete on public.products
  for each row execute function public.guard_product_change();

-- New product gets its piece unit at price 0; manager/super sets the price.
create or replace function public.ohda_seed_product_base_unit()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.product_units
    (business_id, product_id, unit_kind, name, conversion_to_base,
     price_piasters, created_by)
  values (new.business_id, new.id, 'piece',
          coalesce(new.base_unit, new.unit), 1, 0, new.created_by)
  on conflict (product_id, unit_kind) do nothing;
  return new;
end;
$$;

drop trigger if exists trg_products_seed_base_unit on public.products;
create trigger trg_products_seed_base_unit
  after insert on public.products
  for each row execute function public.ohda_seed_product_base_unit();

-- product_units: manager or super sets price + conversion; rep never.
-- Conversion shape is also a table check; the guard gives clear errors
-- and the actor rule.
create or replace function public.guard_product_unit_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if auth.uid() is not null
       and not public.ohda_is_manager_or_super(old.business_id) then
      raise exception 'وحدات البيع للمدير أو السوبر أدمن بس'
        using errcode = '42501', hint = 'manager_or_super_only';
    end if;
    return old;
  end if;
  if tg_op = 'UPDATE'
     and (new.id <> old.id or new.business_id <> old.business_id
          or new.product_id <> old.product_id
          or new.unit_kind <> old.unit_kind
          or new.created_at <> old.created_at) then
    raise exception 'هوية وحدة البيع لا تُغيّر'
      using errcode = '42501', hint = 'immutable_product_unit';
  end if;
  if new.unit_kind = 'piece' and new.conversion_to_base <> 1 then
    raise exception 'القطعة معاملها 1 دايمًا'
      using errcode = '22023', hint = 'piece_conversion_fixed';
  end if;
  if new.unit_kind = 'dozen' and new.conversion_to_base <> 12 then
    raise exception 'الدستة دايمًا 12 قطعة'
      using errcode = '22023', hint = 'dozen_conversion_fixed';
  end if;
  if new.unit_kind = 'carton' then
    if new.pieces_per_carton is null then
      raise exception 'حدد عدد القطع في الكرتونة للصنف ده'
        using errcode = '22023', hint = 'pieces_per_carton_required';
    end if;
    if new.conversion_to_base <> new.pieces_per_carton then
      raise exception 'معامل الكرتونة لازم يساوي عدد القطع فيها'
        using errcode = '22023', hint = 'carton_conversion_mismatch';
    end if;
    if new.dozens_per_carton is not null
       and new.pieces_per_carton <> new.dozens_per_carton * 12 then
      raise exception 'تعارض: القطع في الكرتونة لازم تساوي الدستات × 12'
        using errcode = '22023', hint = 'carton_dozen_conflict';
    end if;
  end if;
  if auth.uid() is not null
     and coalesce(current_setting('ohda.field_rpc', true), '') <> '1'
     and not public.ohda_is_manager_or_super(new.business_id) then
    raise exception 'أسعار ومعاملات الوحدات للمدير أو السوبر أدمن بس'
      using errcode = '42501', hint = 'manager_or_super_only';
  end if;
  return new;
end;
$$;

create or replace function public.ohda_audit_product_unit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_row public.product_units;
begin
  if tg_op = 'DELETE' then
    v_row := old;
  else
    v_row := new;
  end if;
  if tg_op = 'UPDATE'
     and new.price_piasters = old.price_piasters
     and new.conversion_to_base = old.conversion_to_base
     and new.pieces_per_carton is not distinct from old.pieces_per_carton
     and new.dozens_per_carton is not distinct from old.dozens_per_carton
     and new.name = old.name and new.active = old.active then
    return new;
  end if;
  perform public.ohda_write_audit(
    'product_unit_' || lower(tg_op), 'product_unit', v_row.id::text,
    v_row.business_id,
    jsonb_build_object(
      'product_id', v_row.product_id,
      'unit_kind', v_row.unit_kind,
      'price_piasters', v_row.price_piasters,
      'conversion_to_base', v_row.conversion_to_base,
      'pieces_per_carton', v_row.pieces_per_carton,
      'dozens_per_carton', v_row.dozens_per_carton,
      'active', v_row.active));
  return coalesce(new, old);
end;
$$;

drop trigger if exists trg_product_units_guard on public.product_units;
create trigger trg_product_units_guard
  before insert or update or delete on public.product_units
  for each row execute function public.guard_product_unit_change();
drop trigger if exists trg_product_units_audit on public.product_units;
create trigger trg_product_units_audit
  after insert or update or delete on public.product_units
  for each row execute function public.ohda_audit_product_unit();
drop trigger if exists trg_product_units_updated_at on public.product_units;
create trigger trg_product_units_updated_at
  before update on public.product_units
  for each row execute function public.set_updated_at();

-- customers: creation only via create_customer (opening balance + ledger
-- + assignment); debt only via RPCs; assignment/active manager/super.
create or replace function public.guard_customer_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null
       and coalesce(current_setting('ohda.field_rpc', true), '') <> '1' then
      raise exception 'إضافة العميل من create_customer عشان الرصيد الافتتاحي يتسجل'
        using errcode = '42501', hint = 'customer_rpc_only';
    end if;
    if new.current_debt_piasters <> new.opening_balance_piasters then
      raise exception 'دين العميل الجديد لازم يساوي رصيده الافتتاحي'
        using errcode = '22023', hint = 'opening_balance_mismatch';
    end if;
    return new;
  end if;
  if new.id <> old.id or new.business_id <> old.business_id
     or new.created_by is distinct from old.created_by
     or new.created_at <> old.created_at
     or new.opening_balance_piasters <> old.opening_balance_piasters
     or new.client_created_at is distinct from old.client_created_at then
    raise exception 'بيانات العميل الأساسية لا تُغيّر'
      using errcode = '42501', hint = 'immutable_customer';
  end if;
  if new.current_debt_piasters is distinct from old.current_debt_piasters
     and coalesce(current_setting('ohda.debt_override', true), '') <> '1'
     and auth.uid() is not null then
    raise exception 'دين العميل بيتغير من عمليات البيع والتحصيل بس'
      using errcode = '42501', hint = 'debt_rpc_only';
  end if;
  if auth.uid() is not null
     and coalesce(current_setting('ohda.field_rpc', true), '') <> '1'
     and coalesce(current_setting('ohda.debt_override', true), '') <> '1' then
    if public.ohda_is_manager_or_super(old.business_id) then
      null; -- manager/super may edit anything except the immutable/debt above
    elsif old.assigned_rep_id = auth.uid()
          and public.is_rep(old.business_id, auth.uid()) then
      if new.assigned_rep_id is distinct from old.assigned_rep_id
         or new.active is distinct from old.active then
        raise exception 'إسناد العميل وتفعيله للمدير أو السوبر أدمن بس'
          using errcode = '42501', hint = 'manager_or_super_only';
      end if;
    else
      raise exception 'مش مسموح تعدل العميل ده'
        using errcode = '42501', hint = 'not_authorized';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_customers_guard on public.customers;
create trigger trg_customers_guard
  before insert or update on public.customers
  for each row execute function public.guard_customer_change();
drop trigger if exists trg_customers_updated_at on public.customers;
create trigger trg_customers_updated_at
  before update on public.customers
  for each row execute function public.set_updated_at();

-- orders: identity never changes. Financial fields/note/revision fields
-- change only inside edit_customer_order (ohda.order_edit flag, set after
-- its role/window/closing checks); status only via the field RPCs
-- (cancel). Direct writes can do neither.
create or replace function public.guard_order_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.id <> old.id or new.business_id <> old.business_id
     or new.customer_id <> old.customer_id or new.rep_id <> old.rep_id
     or new.created_at <> old.created_at
     or new.client_created_at is distinct from old.client_created_at then
    raise exception 'بيانات الطلب الأساسية لا تُغيّر'
      using errcode = '42501', hint = 'immutable_order';
  end if;
  if (new.total_piasters <> old.total_piasters
      or new.paid_piasters <> old.paid_piasters
      or new.paid_method is distinct from old.paid_method
      or new.debt_added_piasters <> old.debt_added_piasters
      or new.old_debt_collected_piasters
         <> old.old_debt_collected_piasters
      or new.payment_type <> old.payment_type
      or new.note is distinct from old.note
      or new.revision_number <> old.revision_number
      or new.last_edited_by is distinct from old.last_edited_by
      or new.last_edited_at is distinct from old.last_edited_at
      or new.last_edit_client_op_id is distinct from old.last_edit_client_op_id
      or new.last_edit_client_created_at
         is distinct from old.last_edit_client_created_at)
     and auth.uid() is not null
     and coalesce(current_setting('ohda.order_edit', true), '') <> '1' then
    raise exception 'تعديل الفاتورة من edit_customer_order بس'
      using errcode = '42501', hint = 'order_edit_rpc_only';
  end if;
  if old.status = 'cancelled' and new.status <> 'cancelled' then
    raise exception 'الطلب الملغي لا يرجع'
      using errcode = 'P0001', hint = 'order_cancelled_terminal';
  end if;
  if new.status is distinct from old.status
     and auth.uid() is not null
     and coalesce(current_setting('ohda.field_rpc', true), '') <> '1' then
    raise exception 'إلغاء الطلب من cancel_customer_order بس'
      using errcode = '42501', hint = 'order_rpc_only';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_orders_guard on public.orders;
create trigger trg_orders_guard
  before update on public.orders
  for each row execute function public.guard_order_change();
drop trigger if exists trg_orders_updated_at on public.orders;
create trigger trg_orders_updated_at
  before update on public.orders
  for each row execute function public.set_updated_at();

-- delivery_orders: direct writes may only cancel a pending order (manager
-- or super, note edit allowed while pending); delivering is RPC-only.
create or replace function public.guard_delivery_order_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.id <> old.id or new.business_id <> old.business_id
     or new.customer_id <> old.customer_id
     or new.assigned_rep_id <> old.assigned_rep_id
     or new.total_piasters <> old.total_piasters
     or new.created_by is distinct from old.created_by
     or new.created_at <> old.created_at
     or new.client_created_at is distinct from old.client_created_at then
    raise exception 'بيانات طلب التوصيل الأساسية لا تُغيّر'
      using errcode = '42501', hint = 'immutable_delivery_order';
  end if;
  if coalesce(current_setting('ohda.field_rpc', true), '') = '1'
     or auth.uid() is null then
    return new;
  end if;
  if old.status <> 'pending' then
    raise exception 'طلب التوصيل ده مش مستني، مينفعش يتغير'
      using errcode = 'P0001', hint = 'delivery_not_pending';
  end if;
  if not public.ohda_is_manager_or_super(old.business_id) then
    raise exception 'إلغاء طلب التوصيل للمدير أو السوبر أدمن بس'
      using errcode = '42501', hint = 'manager_or_super_only';
  end if;
  if new.status not in ('pending', 'cancelled')
     or new.paid_piasters <> old.paid_piasters
     or new.paid_method is distinct from old.paid_method
     or new.debt_added_piasters <> old.debt_added_piasters
     or new.payment_type is distinct from old.payment_type
     or new.delivered_at is distinct from old.delivered_at
     or new.delivered_client_created_at
        is distinct from old.delivered_client_created_at
     or new.client_op_id is distinct from old.client_op_id then
    raise exception 'التسليم بيتم من deliver_delivery_order بس، والمباشر إلغاء فقط'
      using errcode = '42501', hint = 'delivery_rpc_only';
  end if;
  if new.status = 'cancelled' and old.status = 'pending' then
    new.cancelled_by := auth.uid();
    new.cancelled_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists trg_delivery_orders_guard on public.delivery_orders;
create trigger trg_delivery_orders_guard
  before update on public.delivery_orders
  for each row execute function public.guard_delivery_order_change();
drop trigger if exists trg_delivery_orders_updated_at
  on public.delivery_orders;
create trigger trg_delivery_orders_updated_at
  before update on public.delivery_orders
  for each row execute function public.set_updated_at();

create or replace function public.guard_expense_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.id <> old.id or new.business_id <> old.business_id
     or new.rep_id <> old.rep_id
     or new.client_op_id <> old.client_op_id
     or new.created_at <> old.created_at
     or new.client_created_at is distinct from old.client_created_at then
    raise exception 'بيانات المصروف الأساسية لا تُغيّر'
      using errcode = '42501', hint = 'immutable_expense';
  end if;
  if auth.uid() is null then
    return new;
  end if;
  if auth.uid() = old.rep_id and public.is_rep(old.business_id, auth.uid()) then
    if old.status <> 'submitted' or new.status <> old.status then
      raise exception 'المصروف اتراجع خلاص ومينفعش يتعدل'
        using errcode = 'P0001', hint = 'expense_reviewed';
    end if;
    perform public.ohda_assert_day_open(
      old.business_id, old.rep_id, old.expense_date);
    return new;
  end if;
  if public.is_supplier(old.business_id) then
    if old.status <> 'submitted'
       or new.status not in ('approved', 'rejected')
       or new.category <> old.category
       or new.amount_piasters <> old.amount_piasters
       or new.note is distinct from old.note
       or new.image_path is distinct from old.image_path
       or new.expense_date <> old.expense_date then
      raise exception 'المدير يعتمد أو يرفض المصروف بس من غير ما يغير بياناته'
        using errcode = '42501', hint = 'expense_review_only';
    end if;
    return new;
  end if;
  raise exception 'مش مسموح تعدل المصروف ده'
    using errcode = '42501', hint = 'not_authorized';
end;
$$;

drop trigger if exists trg_expenses_guard on public.expenses;
create trigger trg_expenses_guard
  before update on public.expenses
  for each row execute function public.guard_expense_change();
drop trigger if exists trg_expenses_updated_at on public.expenses;
create trigger trg_expenses_updated_at
  before update on public.expenses
  for each row execute function public.set_updated_at();

create or replace function public.guard_stock_alert_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.id <> old.id or new.business_id <> old.business_id
     or new.rep_id <> old.rep_id or new.product_id <> old.product_id
     or new.unit_name <> old.unit_name
     or new.created_at <> old.created_at then
    raise exception 'بيانات تنبيه المخزون الأساسية لا تُغيّر'
      using errcode = '42501', hint = 'immutable_stock_alert';
  end if;
  if not ((old.status = 'open'
           and new.status in ('open', 'acknowledged', 'resolved'))
          or (old.status = 'acknowledged'
              and new.status in ('acknowledged', 'resolved'))
          or (old.status = 'resolved' and new.status = 'resolved')) then
    raise exception 'حالة التنبيه مينفعش ترجع لورا'
      using errcode = 'P0001', hint = 'invalid_alert_transition';
  end if;
  if auth.uid() is null
     or coalesce(current_setting('ohda.field_rpc', true), '') = '1' then
    return new;
  end if;
  if public.is_supplier(old.business_id) then
    if new.quantity_left_pieces <> old.quantity_left_pieces then
      raise exception 'الكمية المتبقية بيحدثها المندوب بس'
        using errcode = '42501', hint = 'alert_quantity_rep_only';
    end if;
    return new;
  end if;
  if auth.uid() = old.rep_id and public.is_rep(old.business_id, auth.uid()) then
    if new.status = 'acknowledged' and old.status = 'open' then
      raise exception 'الإقرار بالتنبيه للمدير بس'
        using errcode = '42501', hint = 'alert_ack_manager_only';
    end if;
    return new;
  end if;
  raise exception 'مش مسموح تعدل التنبيه ده'
    using errcode = '42501', hint = 'not_authorized';
end;
$$;

drop trigger if exists trg_stock_alerts_guard on public.stock_alerts;
create trigger trg_stock_alerts_guard
  before update on public.stock_alerts
  for each row execute function public.guard_stock_alert_change();
drop trigger if exists trg_stock_alerts_updated_at on public.stock_alerts;
create trigger trg_stock_alerts_updated_at
  before update on public.stock_alerts
  for each row execute function public.set_updated_at();

-- Ledger, items and visits are evidence: never edited or deleted.
create or replace function public.guard_field_immutable()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception '% سجل ثابت لا يُعدّل ولا يُحذف', tg_table_name
    using errcode = '42501', hint = 'field_record_immutable';
end;
$$;

drop trigger if exists trg_customer_ledger_immutable on public.customer_ledger;
create trigger trg_customer_ledger_immutable
  before update or delete on public.customer_ledger
  for each row execute function public.guard_field_immutable();
drop trigger if exists trg_order_revisions_immutable
  on public.order_revisions;
create trigger trg_order_revisions_immutable
  before update or delete on public.order_revisions
  for each row execute function public.guard_field_immutable();

-- order_items: never deleted and never rewritten. The one allowed update
-- is edit_customer_order marking the current lines superseded (the new
-- lines are inserted with the new revision_number), so every generation
-- of the invoice stays on record.
create or replace function public.guard_order_item_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'أصناف الطلب سجل ثابت لا يُحذف، التعديل بيعلّمها superseded'
      using errcode = '42501', hint = 'field_record_immutable';
  end if;
  if coalesce(current_setting('ohda.order_edit', true), '') = '1'
     and old.superseded_at is null
     and new.superseded_at is not null
     and new.superseded_by_revision is not null
     and new.id = old.id and new.order_id = old.order_id
     and new.product_id = old.product_id
     and new.unit_id is not distinct from old.unit_id
     and new.unit_kind is not distinct from old.unit_kind
     and new.unit_name = old.unit_name
     and new.quantity_units = old.quantity_units
     and new.conversion_to_base is not distinct from old.conversion_to_base
     and new.pieces_per_carton is not distinct from old.pieces_per_carton
     and new.dozens_per_carton is not distinct from old.dozens_per_carton
     and new.base_quantity_pieces = old.base_quantity_pieces
     and new.unit_price_piasters = old.unit_price_piasters
     and new.total_piasters = old.total_piasters
     and new.revision_number = old.revision_number
     and new.created_at = old.created_at then
    return new;
  end if;
  raise exception 'أصناف الطلب لا تُعدّل مباشرة، التعديل من edit_customer_order بس'
    using errcode = '42501', hint = 'order_edit_rpc_only';
end;
$$;

drop trigger if exists trg_order_items_immutable on public.order_items;
drop trigger if exists trg_order_items_guard on public.order_items;
create trigger trg_order_items_guard
  before update or delete on public.order_items
  for each row execute function public.guard_order_item_change();
drop trigger if exists trg_delivery_order_items_immutable
  on public.delivery_order_items;
create trigger trg_delivery_order_items_immutable
  before update or delete on public.delivery_order_items
  for each row execute function public.guard_field_immutable();
drop trigger if exists trg_route_visits_immutable on public.route_visits;
create trigger trg_route_visits_immutable
  before update or delete on public.route_visits
  for each row execute function public.guard_field_immutable();

-- loads: pending -> confirmed only by the rep (confirm_load), pending ->
-- cancelled only by the manager; confirmed/cancelled loads are frozen.
create or replace function public.guard_load_update()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.id <> old.id or new.business_id <> old.business_id
     or new.rep_id <> old.rep_id
     or new.created_by is distinct from old.created_by
     or new.created_at <> old.created_at
     or new.client_op_id is distinct from old.client_op_id
     or new.client_created_at is distinct from old.client_created_at then
    raise exception 'بيانات العهدة الأساسية لا تُغيّر'
      using errcode = '42501', hint = 'immutable_load';
  end if;
  if old.status <> 'pending' then
    raise exception 'العهدة المؤكدة أو الملغية لا تُغيّر'
      using errcode = 'P0001', hint = 'load_not_pending';
  end if;
  if new.status = 'confirmed' then
    if auth.uid() is not null and auth.uid() <> old.rep_id then
      raise exception 'المندوب بس هو اللي يؤكد استلام عهدته'
        using errcode = '42501', hint = 'only_rep_confirms';
    end if;
    new.confirmed_at := coalesce(new.confirmed_at, now());
    new.confirmed_by := coalesce(new.confirmed_by, auth.uid());
  elsif new.status = 'cancelled' then
    if auth.uid() is not null
       and coalesce(current_setting('ohda.field_rpc', true), '') <> '1'
       and not public.is_supplier(old.business_id) then
      raise exception 'إلغاء العهدة المعلّقة للمدير بس'
        using errcode = '42501', hint = 'manager_only';
    end if;
    new.confirmed_at := null;
    new.cancelled_by := coalesce(new.cancelled_by, auth.uid());
    new.cancelled_at := coalesce(new.cancelled_at, now());
  elsif new.status = 'pending' then
    new.confirmed_at := null;
  else
    raise exception 'حالة عهدة غير صحيحة'
      using errcode = '22023', hint = 'invalid_load_status';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_loads_guard on public.loads;
create trigger trg_loads_guard
  before update on public.loads
  for each row execute function public.guard_load_update();

create or replace function public.guard_load_item()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_load public.loads;
  v_product_business uuid;
begin
  select l.* into v_load from public.loads l
   where l.id = coalesce(new.load_id, old.load_id);
  if not found then
    return coalesce(new, old);
  end if;
  if v_load.status <> 'pending' then
    raise exception 'أصناف عهدة مؤكدة أو ملغية لا تُغيّر'
      using errcode = '42501', hint = 'load_not_pending';
  end if;
  if tg_op <> 'DELETE' then
    select p.business_id into v_product_business
    from public.products p where p.id = new.product_id;
    if v_product_business is distinct from v_load.business_id then
      raise exception 'المنتج مش تابع لنشاط العهدة'
        using errcode = '23514', hint = 'product_business_mismatch';
    end if;
    return new;
  end if;
  return old;
end;
$$;

drop trigger if exists trg_load_items_guard on public.load_items;
create trigger trg_load_items_guard
  before insert or update or delete on public.load_items
  for each row execute function public.guard_load_item();

drop trigger if exists trg_device_tokens_updated_at on public.device_tokens;
create trigger trg_device_tokens_updated_at
  before update on public.device_tokens
  for each row execute function public.set_updated_at();
drop trigger if exists trg_notification_events_updated_at
  on public.notification_events;
create trigger trg_notification_events_updated_at
  before update on public.notification_events
  for each row execute function public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 11) Notification hooks (outbox only; sending is external, later)
-- ----------------------------------------------------------------------------

create or replace function public.ohda_notify_delivery_new()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform public.ohda_notify(
    new.business_id, new.assigned_rep_id, 'delivery_new',
    'طلبية توصيل جديدة',
    'عندك طلبية توصيل جديدة من المحل، افتح التطبيق للتفاصيل.',
    jsonb_build_object('business_id', new.business_id,
                       'delivery_order_id', new.id,
                       'customer_id', new.customer_id,
                       'total_piasters', new.total_piasters),
    'delivery_new:' || new.id::text);
  return new;
end;
$$;

drop trigger if exists trg_delivery_orders_notify_new
  on public.delivery_orders;
create trigger trg_delivery_orders_notify_new
  after insert on public.delivery_orders
  for each row execute function public.ohda_notify_delivery_new();

create or replace function public.ohda_notify_delivery_cancelled()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.status = 'pending' and new.status = 'cancelled' then
    perform public.ohda_notify(
      new.business_id, new.assigned_rep_id, 'delivery_cancelled',
      'طلبية توصيل اتلغت',
      'طلبية التوصيل اللي كانت عندك اتلغت.',
      jsonb_build_object('business_id', new.business_id,
                         'delivery_order_id', new.id,
                         'customer_id', new.customer_id),
      'delivery_cancelled:' || new.id::text);
  end if;
  return new;
end;
$$;

drop trigger if exists trg_delivery_orders_notify_cancelled
  on public.delivery_orders;
create trigger trg_delivery_orders_notify_cancelled
  after update of status on public.delivery_orders
  for each row execute function public.ohda_notify_delivery_cancelled();

create or replace function public.ohda_notify_custody_issued()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform public.ohda_notify(
    new.business_id, new.rep_id, 'custody_issued',
    'عهدة جديدة',
    'المدير صرف لك عهدة جديدة، أكّد الاستلام من التطبيق.',
    jsonb_build_object('business_id', new.business_id,
                       'load_id', new.id),
    'custody_issued:' || new.id::text);
  return new;
end;
$$;

drop trigger if exists trg_loads_notify_issued on public.loads;
create trigger trg_loads_notify_issued
  after insert on public.loads
  for each row execute function public.ohda_notify_custody_issued();

create or replace function public.ohda_notify_closing_reviewed()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.status = 'submitted' and new.status in ('approved', 'returned') then
    perform public.ohda_notify(
      new.business_id, new.rep_id,
      case when new.status = 'approved'
           then 'closing_approved' else 'closing_returned' end,
      case when new.status = 'approved'
           then 'تقفل اليوم اتعتمد' else 'تقفل اليوم اترجّع' end,
      case when new.status = 'approved'
           then 'المدير اعتمد تقفيل يومك.'
           else 'المدير رجّع تقفيل يومك، راجعه وابعته تاني.' end,
      jsonb_build_object('business_id', new.business_id,
                         'closing_id', new.id,
                         'closing_date', new.closing_date,
                         'status', new.status,
                         'net_cash_due_piasters', new.net_cash_due_piasters),
      'closing_' || new.status || ':' || new.id::text || ':'
        || coalesce(new.reviewed_at, now())::text);
  end if;
  return new;
end;
$$;

drop trigger if exists trg_day_closings_notify_reviewed
  on public.day_closings;
create trigger trg_day_closings_notify_reviewed
  after update of status on public.day_closings
  for each row execute function public.ohda_notify_closing_reviewed();

create or replace function public.ohda_notify_stock_alert()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform public.ohda_notify_managers(
    new.business_id, 'stock_alert',
    'تنبيه نقص مخزون',
    'مندوب بلّغ إن صنف قرب يخلص من عربيته.',
    jsonb_build_object('business_id', new.business_id,
                       'stock_alert_id', new.id,
                       'rep_id', new.rep_id,
                       'product_id', new.product_id,
                       'quantity_left_pieces', new.quantity_left_pieces),
    'stock_alert:' || new.id::text);
  return new;
end;
$$;

drop trigger if exists trg_stock_alerts_notify on public.stock_alerts;
create trigger trg_stock_alerts_notify
  after insert on public.stock_alerts
  for each row execute function public.ohda_notify_stock_alert();

-- ----------------------------------------------------------------------------
-- 12) RPCs: products/units, customers, custody
-- ----------------------------------------------------------------------------

create or replace function public.super_create_product(
  p_business_id uuid,
  p_name text,
  p_category text default null,
  p_sku text default null,
  p_barcode text default null,
  p_piece_price_piasters bigint default 0,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_product public.products;
  v_unit public.product_units;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if not public.is_super_admin() then
    raise exception 'إنشاء الأصناف للسوبر أدمن بس'
      using errcode = '42501', hint = 'super_admin_only';
  end if;
  if p_business_id is null
     or not public.ohda_business_active(p_business_id) then
    raise exception 'النشاط مش موجود أو موقوف'
      using errcode = 'P0002', hint = 'business_not_found_or_inactive';
  end if;
  if coalesce(p_piece_price_piasters, 0) < 0 then
    raise exception 'سعر القطعة لا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_price';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);

  insert into public.products (
    business_id, name, unit, base_unit, category, sku, barcode,
    client_created_at, created_by)
  values (
    p_business_id, btrim(p_name), 'قطعة', 'قطعة',
    nullif(btrim(coalesce(p_category, '')), ''),
    nullif(btrim(coalesce(p_sku, '')), ''),
    nullif(btrim(coalesce(p_barcode, '')), ''),
    p_client_created_at, v_uid)
  returning * into v_product;

  -- seed trigger created the piece unit at 0; set the requested price
  perform public.ohda_set_field_rpc();
  update public.product_units
     set price_piasters = coalesce(p_piece_price_piasters, 0),
         client_created_at = p_client_created_at
   where product_id = v_product.id and unit_kind = 'piece'
  returning * into v_unit;

  perform public.ohda_write_audit(
    'super_create_product', 'product', v_product.id::text, p_business_id,
    jsonb_build_object('piece_price_piasters', v_unit.price_piasters));
  return jsonb_build_object(
    'product', to_jsonb(v_product), 'piece_unit', to_jsonb(v_unit));
end;
$$;

-- Manager or super admin sets a unit's price and conversion.
-- piece: conversion 1. dozen: conversion 12 always. carton: pieces (and
-- optionally dozens) per carton for THIS product; conflict is rejected.
create or replace function public.upsert_product_unit(
  p_business_id uuid,
  p_product_id uuid,
  p_unit_kind text,
  p_name text default null,
  p_price_piasters bigint default null,
  p_pieces_per_carton integer default null,
  p_dozens_per_carton numeric default null,
  p_active boolean default true,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_product public.products;
  v_unit public.product_units;
  v_name text;
  v_conversion integer;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_business_id is null or p_product_id is null
     or p_unit_kind is null
     or p_unit_kind not in ('piece', 'dozen', 'carton') then
    raise exception 'حدد النشاط والصنف ونوع الوحدة (piece/dozen/carton)'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if not public.ohda_is_manager_or_super(p_business_id) then
    raise exception 'أسعار ومعاملات الوحدات للمدير أو السوبر أدمن بس'
      using errcode = '42501', hint = 'manager_or_super_only';
  end if;
  select p.* into v_product from public.products p
   where p.id = p_product_id and p.business_id = p_business_id;
  if not found then
    raise exception 'المنتج مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'product_not_found';
  end if;
  if p_price_piasters is null or p_price_piasters < 0 then
    raise exception 'سعر الوحدة بالقرش مطلوب ولا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_price';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);

  v_name := coalesce(nullif(btrim(coalesce(p_name, '')), ''),
                     case p_unit_kind when 'piece' then 'قطعة'
                                      when 'dozen' then 'دستة'
                                      else 'كرتونة' end);
  if p_unit_kind = 'piece' then
    v_conversion := 1;
    p_pieces_per_carton := null;
    p_dozens_per_carton := null;
  elsif p_unit_kind = 'dozen' then
    v_conversion := 12;
    p_pieces_per_carton := null;
    p_dozens_per_carton := null;
  else
    if p_pieces_per_carton is null and p_dozens_per_carton is not null then
      if p_dozens_per_carton * 12
           <> trunc(p_dozens_per_carton * 12) then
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
    v_conversion := p_pieces_per_carton;
  end if;

  perform public.ohda_set_field_rpc();
  insert into public.product_units (
    business_id, product_id, unit_kind, name, conversion_to_base,
    pieces_per_carton, dozens_per_carton, price_piasters, active,
    created_by, client_created_at)
  values (
    p_business_id, p_product_id, p_unit_kind, v_name, v_conversion,
    p_pieces_per_carton, p_dozens_per_carton, p_price_piasters,
    coalesce(p_active, true), v_uid, p_client_created_at)
  on conflict (product_id, unit_kind) do update
    set name = excluded.name,
        conversion_to_base = excluded.conversion_to_base,
        pieces_per_carton = excluded.pieces_per_carton,
        dozens_per_carton = excluded.dozens_per_carton,
        price_piasters = excluded.price_piasters,
        active = excluded.active,
        client_created_at = excluded.client_created_at
  returning * into v_unit;

  return jsonb_build_object('product_unit', to_jsonb(v_unit));
end;
$$;

-- Anyone active may create a customer, rep included, with an optional
-- opening balance. The customer is assigned to the creating rep; a
-- manager/super may assign a rep explicitly (or leave unassigned).
create or replace function public.create_customer(
  p_client_op_id uuid,
  p_business_id uuid,
  p_name text,
  p_phone text default null,
  p_whatsapp text default null,
  p_address text default null,
  p_latitude numeric default null,
  p_longitude numeric default null,
  p_route_order integer default 0,
  p_opening_balance_piasters bigint default 0,
  p_assigned_rep_id uuid default null,
  p_client_created_at timestamptz default null,
  p_note text default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.customers;
  v_customer public.customers;
  v_ledger public.customer_ledger;
  v_opening bigint := coalesce(p_opening_balance_piasters, 0);
  v_assigned uuid;
  v_note text := public.ohda_clean_note(p_note);
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null or p_business_id is null
     or nullif(btrim(coalesce(p_name, '')), '') is null then
    raise exception 'client_op_id والنشاط واسم العميل مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if v_opening < 0 then
    raise exception 'الرصيد الافتتاحي لا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_opening_balance';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:customer:' || p_client_op_id::text, 0));

  -- suspended member/business: refused even for an idempotent retry
  if not (public.is_member(p_business_id)
          or public.ohda_is_manager_or_super(p_business_id)) then
    raise exception 'مش عضو نشط في النشاط ده'
      using errcode = '42501', hint = 'not_authorized';
  end if;

  select c.* into v_existing from public.customers c
   where c.id = p_client_op_id;
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.created_by = v_uid
       and v_existing.name = btrim(p_name)
       and v_existing.opening_balance_piasters = v_opening then
      return jsonb_build_object(
        'customer', to_jsonb(v_existing), 'already_existed', true);
    end if;
    raise exception 'client_op_id مستخدم في عميل مختلف'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  if public.is_rep(p_business_id, v_uid)
     and not public.is_supplier(p_business_id) then
    if p_assigned_rep_id is not null and p_assigned_rep_id <> v_uid then
      raise exception 'العميل اللي تضيفه بيتسند ليك إنت'
        using errcode = '42501', hint = 'customer_assigned_to_creator';
    end if;
    v_assigned := v_uid;
  else
    v_assigned := p_assigned_rep_id;
    if v_assigned is not null
       and not public.is_rep(p_business_id, v_assigned) then
      raise exception 'المندوب المسند إليه مش عضو نشط في النشاط'
        using errcode = '22023', hint = 'rep_not_active';
    end if;
  end if;

  perform public.ohda_set_field_rpc();
  insert into public.customers (
    id, business_id, assigned_rep_id, name, phone, whatsapp, address,
    latitude, longitude, route_order, opening_balance_piasters,
    current_debt_piasters, created_by, client_created_at)
  values (
    p_client_op_id, p_business_id, v_assigned, btrim(p_name),
    nullif(btrim(coalesce(p_phone, '')), ''),
    nullif(btrim(coalesce(p_whatsapp, '')), ''),
    nullif(btrim(coalesce(p_address, '')), ''),
    p_latitude, p_longitude, coalesce(p_route_order, 0), v_opening,
    v_opening, v_uid, p_client_created_at)
  returning * into v_customer;

  insert into public.customer_ledger (
    business_id, customer_id, rep_id, type, amount_piasters,
    balance_before_piasters, balance_after_piasters, reference_id,
    client_op_id, note, created_by, client_created_at)
  values (
    p_business_id, v_customer.id, v_assigned, 'opening_balance', v_opening,
    0, v_opening, v_customer.id,
    md5('ledger:opening:' || p_client_op_id::text)::uuid,
    v_note, v_uid, p_client_created_at)
  returning * into v_ledger;

  perform public.ohda_write_audit(
    'create_customer', 'customer', v_customer.id::text, p_business_id,
    jsonb_build_object(
      'assigned_rep_id', v_assigned,
      'opening_balance_piasters', v_opening,
      'ledger_id', v_ledger.id));

  return jsonb_build_object(
    'customer', to_jsonb(v_customer),
    'opening_ledger_id', v_ledger.id,
    'already_existed', false);
end;
$$;

-- Manager issues custody to a rep (web, temporary manager surface):
-- creates a pending load in pieces; the rep confirms receipt.
create or replace function public.manager_issue_custody(
  p_client_op_id uuid,
  p_business_id uuid,
  p_rep_id uuid,
  p_items jsonb,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.loads;
  v_load public.loads;
  v_lines jsonb;
  v_line jsonb;
  v_items jsonb;
  v_note text := public.ohda_clean_note(p_note);
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null or p_business_id is null or p_rep_id is null then
    raise exception 'client_op_id والنشاط والمندوب مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if not public.is_supplier(p_business_id) then
    raise exception 'صرف العهدة لمدير النشاط بس'
      using errcode = '42501', hint = 'manager_only';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:custody:' || p_client_op_id::text, 0));

  select l.* into v_existing from public.loads l
   where l.client_op_id = p_client_op_id;
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.rep_id = p_rep_id
       and v_existing.created_by = v_uid then
      select coalesce(jsonb_agg(to_jsonb(i) order by i.created_at, i.id),
                      '[]'::jsonb)
        into v_items from public.load_items i where i.load_id = v_existing.id;
      return jsonb_build_object(
        'load', to_jsonb(v_existing), 'items', v_items,
        'already_existed', true);
    end if;
    raise exception 'client_op_id مستخدم في عهدة مختلفة'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  if not public.is_rep(p_business_id, p_rep_id) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode = '22023', hint = 'rep_not_active';
  end if;

  v_lines := public.ohda_parse_sale_items(p_business_id, p_items);

  insert into public.loads (
    business_id, rep_id, created_by, status, note, client_op_id,
    client_created_at)
  values (
    p_business_id, p_rep_id, v_uid, 'pending', v_note, p_client_op_id,
    p_client_created_at)
  returning * into v_load;

  for v_line in select value from jsonb_array_elements(v_lines) loop
    insert into public.load_items (
      load_id, product_id, quantity, unit_id, unit_kind, unit_name,
      quantity_units, conversion_to_base, pieces_per_carton,
      dozens_per_carton)
    values (
      v_load.id,
      (v_line ->> 'product_id')::uuid,
      (v_line ->> 'base_quantity_pieces')::integer,
      (v_line ->> 'unit_id')::uuid,
      v_line ->> 'unit_kind',
      v_line ->> 'unit_name',
      (v_line ->> 'quantity_units')::integer,
      (v_line ->> 'conversion_to_base')::integer,
      nullif(v_line ->> 'pieces_per_carton', '')::integer,
      nullif(v_line ->> 'dozens_per_carton', '')::numeric)
    on conflict (load_id, product_id) do update
      set quantity = public.load_items.quantity + excluded.quantity,
          quantity_units = coalesce(public.load_items.quantity_units, 0)
                           + excluded.quantity_units;
  end loop;
  select coalesce(jsonb_agg(to_jsonb(i) order by i.created_at, i.id),
                  '[]'::jsonb)
    into v_items from public.load_items i where i.load_id = v_load.id;
  return jsonb_build_object(
    'load', to_jsonb(v_load), 'items', v_items, 'already_existed', false);
end;
$$;

create or replace function public.confirm_load(
  p_load_id uuid,
  p_client_created_at timestamptz default null
)
returns public.loads
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_load public.loads;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  select l.* into v_load from public.loads l where l.id = p_load_id
  for update;
  if not found or v_load.rep_id <> v_uid then
    raise exception 'العهدة مش موجودة'
      using errcode = 'P0002', hint = 'load_not_found';
  end if;
  if not public.is_rep(v_load.business_id, v_uid) then
    raise exception 'عضويتك موقوفة، كلم المدير'
      using errcode = '42501', hint = 'membership_inactive';
  end if;
  if v_load.status = 'confirmed' then
    return v_load;
  end if;
  if v_load.status = 'cancelled' then
    raise exception 'العهدة دي ملغية'
      using errcode = 'P0001', hint = 'load_cancelled';
  end if;
  perform public.ohda_assert_day_open(
    v_load.business_id, v_uid,
    public.ohda_cairo_date(now()));
  update public.loads
     set status = 'confirmed', confirmed_at = now(), confirmed_by = v_uid,
         confirmed_client_created_at = p_client_created_at
   where id = p_load_id
  returning * into v_load;
  return v_load;
end;
$$;

-- ----------------------------------------------------------------------------
-- 13) RPCs: customer orders (sale + edit + cancel), collection, visits
-- ----------------------------------------------------------------------------

create or replace function public.create_customer_order(
  p_client_op_id uuid,
  p_business_id uuid,
  p_customer_id uuid,
  p_items jsonb,
  p_payment_type text,
  p_paid_piasters bigint,
  p_paid_method text default null,
  p_old_debt_collection_piasters bigint default 0,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.orders;
  v_customer public.customers;
  v_lines jsonb;
  v_line jsonb;
  v_idx integer;
  v_total bigint;
  v_paid bigint := coalesce(p_paid_piasters, 0);
  v_old_coll bigint := coalesce(p_old_debt_collection_piasters, 0);
  v_payment_type text := coalesce(
    nullif(btrim(coalesce(p_payment_type, '')), ''), 'cash');
  v_paid_method text;
  v_note text := public.ohda_clean_note(p_note);
  v_debt_added bigint;
  v_debt_before bigint;
  v_debt_after bigint;
  v_need record;
  v_available bigint;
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
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:order:' || p_client_op_id::text, 0));

  if not public.is_rep(p_business_id, v_uid) then
    raise exception 'البيع للعميل للمندوب النشط في النشاط بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;

  select o.* into v_existing from public.orders o where o.id = p_client_op_id;
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.customer_id = p_customer_id
       and v_existing.rep_id = v_uid then
      select l.balance_before_piasters into v_debt_before
      from public.customer_ledger l
      where l.client_op_id =
        md5('ledger:order:' || p_client_op_id::text || ':sale')::uuid;
      select l.balance_after_piasters into v_debt_after
      from public.customer_ledger l
      where l.client_op_id =
        md5('ledger:order:' || p_client_op_id::text || ':collection')::uuid;
      if v_debt_after is null then
        select l.balance_after_piasters into v_debt_after
        from public.customer_ledger l
        where l.client_op_id =
          md5('ledger:order:' || p_client_op_id::text || ':sale')::uuid;
      end if;
      return public.ohda_order_json(p_client_op_id)
        || jsonb_build_object(
             'customer_id', p_customer_id,
             'debt_before_piasters', v_debt_before,
             'debt_after_piasters', v_debt_after,
             'already_existed', true);
    end if;
    raise exception 'client_op_id مستخدم في طلب مختلف'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  perform public.ohda_assert_day_open(
    p_business_id, v_uid, public.ohda_cairo_date(now()));
  if v_old_coll < 0 then
    raise exception 'المبالغ لا يمكن تكون سالبة'
      using errcode = '22023', hint = 'invalid_amount';
  end if;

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
  if not v_customer.active then
    raise exception 'العميل ده موقوف ومينفعش البيع له'
      using errcode = 'P0001', hint = 'customer_inactive';
  end if;

  v_lines := public.ohda_parse_sale_items(p_business_id, p_items);
  select coalesce(sum((l ->> 'total_piasters')::bigint), 0) into v_total
  from jsonb_array_elements(v_lines) l;
  v_paid_method := public.ohda_validate_payment(
    v_payment_type, v_paid, v_total, p_paid_method);

  v_debt_before := v_customer.current_debt_piasters;
  if v_old_coll > v_debt_before then
    raise exception 'تحصيل الدين القديم أكبر من دين العميل الحالي'
      using errcode = '22023',
            hint = 'collection_exceeds_debt: current_debt_piasters='
                   || v_debt_before::text;
  end if;
  v_debt_added := v_total - v_paid;
  v_debt_after := v_debt_before + v_debt_added - v_old_coll;

  for v_need in
    select (l ->> 'product_id')::uuid as product_id,
           sum((l ->> 'base_quantity_pieces')::bigint) as needed
    from jsonb_array_elements(v_lines) l
    group by 1 order by 1
  loop
    perform pg_advisory_xact_lock(
      hashtextextended(p_business_id::text || ':' || v_uid::text
                       || ':' || v_need.product_id::text, 0));
    v_available := public.ohda_balance_pieces(
      p_business_id, v_uid, v_need.product_id);
    if v_need.needed > v_available then
      raise exception 'الكمية أكبر من رصيد العربية بالقطع للمنتج ده'
        using errcode = 'P0001',
              hint = 'insufficient_stock: product_id='
                     || v_need.product_id::text
                     || ' available_pieces=' || v_available::text
                     || ' requested_pieces=' || v_need.needed::text;
    end if;
  end loop;

  insert into public.orders (
    id, business_id, customer_id, rep_id, total_piasters, paid_piasters,
    paid_method, debt_added_piasters, old_debt_collected_piasters,
    payment_type, status, sync_status, note, client_created_at)
  values (
    p_client_op_id, p_business_id, p_customer_id, v_uid, v_total, v_paid,
    v_paid_method, v_debt_added, v_old_coll, v_payment_type, 'completed',
    'synced', v_note, p_client_created_at);

  v_idx := 0;
  for v_line in select value from jsonb_array_elements(v_lines) loop
    v_idx := v_idx + 1;
    insert into public.order_items (
      order_id, product_id, unit_id, unit_kind, unit_name, quantity_units,
      conversion_to_base, pieces_per_carton, dozens_per_carton,
      base_quantity_pieces, unit_price_piasters, total_piasters)
    values (
      p_client_op_id,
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
      (v_line ->> 'total_piasters')::bigint);

    insert into public.movements (
      business_id, rep_id, product_id, type, quantity, unit_price,
      total_amount, payment_type, customer_name, note, client_op_id,
      created_by, client_created_at, customer_id, order_id)
    values (
      p_business_id, v_uid, (v_line ->> 'product_id')::uuid, 'sale',
      (v_line ->> 'base_quantity_pieces')::integer,
      -- per-piece price in piasters, rounded; line total stays exact
      round((v_line ->> 'total_piasters')::numeric
            / (v_line ->> 'base_quantity_pieces')::numeric)::bigint,
      (v_line ->> 'total_piasters')::bigint,
      case when v_payment_type in ('cash', 'transfer')
           then v_payment_type else 'credit' end,
      v_customer.name, v_note,
      'order:' || p_client_op_id::text || ':' || v_idx::text,
      v_uid, p_client_created_at, p_customer_id, p_client_op_id);
  end loop;

  if v_old_coll > 0 then
    insert into public.movements (
      business_id, rep_id, product_id, type, quantity, unit_price,
      total_amount, payment_type, customer_name, note, client_op_id,
      created_by, client_created_at, customer_id, order_id)
    values (
      p_business_id, v_uid, null, 'collection', 0, null, v_old_coll,
      coalesce(v_paid_method, 'cash'), v_customer.name, v_note,
      'order:' || p_client_op_id::text || ':collection',
      v_uid, p_client_created_at, p_customer_id, p_client_op_id);
  end if;

  perform public.ohda_set_debt_override();
  update public.customers
     set current_debt_piasters = v_debt_after
   where id = p_customer_id;

  insert into public.customer_ledger (
    business_id, customer_id, rep_id, type, amount_piasters,
    balance_before_piasters, balance_after_piasters, payment_type,
    reference_id, client_op_id, note, created_by, client_created_at)
  values (
    p_business_id, p_customer_id, v_uid, 'sale', v_debt_added,
    v_debt_before, v_debt_before + v_debt_added, v_paid_method,
    p_client_op_id,
    md5('ledger:order:' || p_client_op_id::text || ':sale')::uuid,
    v_note, v_uid, p_client_created_at);

  if v_old_coll > 0 then
    insert into public.customer_ledger (
      business_id, customer_id, rep_id, type, amount_piasters,
      balance_before_piasters, balance_after_piasters, payment_type,
      reference_id, client_op_id, note, created_by, client_created_at)
    values (
      p_business_id, p_customer_id, v_uid, 'collection', -v_old_coll,
      v_debt_before + v_debt_added, v_debt_after,
      coalesce(v_paid_method, 'cash'), p_client_op_id,
      md5('ledger:order:' || p_client_op_id::text || ':collection')::uuid,
      v_note, v_uid, p_client_created_at);
  end if;

  insert into public.route_visits (
    business_id, customer_id, rep_id, result, reason, note, visited_at,
    client_op_id, client_created_at)
  values (
    p_business_id, p_customer_id, v_uid, 'purchased', null, v_note,
    coalesce(p_client_created_at, now()), p_client_op_id,
    p_client_created_at)
  on conflict (client_op_id) do nothing;

  return public.ohda_order_json(p_client_op_id)
    || jsonb_build_object(
         'customer_id', p_customer_id,
         'debt_before_piasters', v_debt_before,
         'debt_after_piasters', v_debt_after,
         'already_existed', false);
end;
$$;

-- Cancel same Cairo day, before closing, by reversal — never deletion.
create or replace function public.cancel_customer_order(
  p_client_op_id uuid,
  p_order_id uuid,
  p_reason text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_order public.orders;
  v_customer public.customers;
  v_movement record;
  v_debt_before bigint;
  v_debt_after bigint;
  v_reason text := public.ohda_clean_note(p_reason);
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null or p_order_id is null then
    raise exception 'client_op_id والطلب مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:cancel-order:' || p_order_id::text, 0));

  select o.* into v_order from public.orders o where o.id = p_order_id
  for update;
  if not found then
    raise exception 'الطلب مش موجود'
      using errcode = 'P0002', hint = 'order_not_found';
  end if;
  if not ((v_order.rep_id = v_uid
           and public.is_rep(v_order.business_id, v_uid))
          or public.is_supplier(v_order.business_id)) then
    raise exception 'إلغاء الطلب للمندوب صاحبه أو المدير بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;

  if v_order.status = 'cancelled' then
    return public.ohda_order_json(p_order_id)
      || jsonb_build_object('already_cancelled', true);
  end if;

  if public.ohda_cairo_date(v_order.created_at)
       <> public.ohda_cairo_date(now()) then
    raise exception 'إلغاء الطلب في نفس يوم البيع بس (بتوقيت القاهرة)'
      using errcode = 'P0001', hint = 'cancel_same_day_only';
  end if;
  perform public.ohda_assert_day_open(
    v_order.business_id, v_order.rep_id,
    public.ohda_cairo_date(v_order.created_at));

  select c.* into v_customer from public.customers c
   where c.id = v_order.customer_id
  for update;
  v_debt_before := v_customer.current_debt_piasters;
  v_debt_after := v_debt_before - v_order.debt_added_piasters
                  + v_order.old_debt_collected_piasters;
  if v_debt_after < 0 then
    raise exception 'مينفعش إلغاء الطلب لأن دينه اتحصّل بعد البيع'
      using errcode = 'P0001',
            hint = 'cancel_would_negative_debt: current_debt_piasters='
                   || v_debt_before::text;
  end if;

  -- reverse the current generation of movements (sale lines + old-debt
  -- collection); generations already reversed by an edit stay untouched,
  -- so cancelling an edited order returns exactly the current pieces
  for v_movement in
    select m.* from public.movements m
    where m.order_id = p_order_id and m.type in ('sale', 'collection')
      and not exists (select 1 from public.movements r
                      where r.reverses_id = m.id)
    order by m.created_at, m.id
  loop
    if v_movement.product_id is not null then
      perform pg_advisory_xact_lock(
        hashtextextended(v_order.business_id::text || ':'
                         || v_order.rep_id::text || ':'
                         || v_movement.product_id::text, 0));
    end if;
    insert into public.movements (
      business_id, rep_id, product_id, type, quantity, unit_price,
      total_amount, payment_type, customer_name, note, client_op_id,
      reverses_id, created_by, client_created_at, customer_id, order_id)
    values (
      v_movement.business_id, v_movement.rep_id, v_movement.product_id,
      'reversal',
      case when v_movement.type = 'sale' then v_movement.quantity else 0 end,
      v_movement.unit_price,
      case when v_movement.total_amount is null then null
           else -v_movement.total_amount end,
      v_movement.payment_type, v_movement.customer_name,
      coalesce(v_reason, 'إلغاء طلب'),
      'cancel:' || p_client_op_id::text || ':' || v_movement.id::text,
      v_movement.id, v_uid, p_client_created_at,
      v_order.customer_id, p_order_id)
    on conflict (client_op_id) do nothing;
  end loop;

  perform public.ohda_set_debt_override();
  update public.customers
     set current_debt_piasters = v_debt_after
   where id = v_order.customer_id;

  insert into public.customer_ledger (
    business_id, customer_id, rep_id, type, amount_piasters,
    balance_before_piasters, balance_after_piasters, payment_type,
    reference_id, client_op_id, note, created_by, client_created_at)
  values (
    v_order.business_id, v_order.customer_id, v_order.rep_id,
    'cancellation', -v_order.debt_added_piasters,
    v_debt_before, v_debt_before - v_order.debt_added_piasters,
    v_order.paid_method, p_order_id,
    md5('ledger:cancel:' || p_order_id::text || ':sale')::uuid,
    v_reason, v_uid, p_client_created_at)
  on conflict (client_op_id) do nothing;

  if v_order.old_debt_collected_piasters > 0 then
    insert into public.customer_ledger (
      business_id, customer_id, rep_id, type, amount_piasters,
      balance_before_piasters, balance_after_piasters, payment_type,
      reference_id, client_op_id, note, created_by, client_created_at)
    values (
      v_order.business_id, v_order.customer_id, v_order.rep_id,
      'cancellation', v_order.old_debt_collected_piasters,
      v_debt_before - v_order.debt_added_piasters, v_debt_after,
      coalesce(v_order.paid_method, 'cash'), p_order_id,
      md5('ledger:cancel:' || p_order_id::text || ':collection')::uuid,
      v_reason, v_uid, p_client_created_at)
    on conflict (client_op_id) do nothing;
  end if;

  perform public.ohda_set_field_rpc();
  update public.orders
     set status = 'cancelled', cancelled_by = v_uid, cancelled_at = now(),
         cancellation_reason = v_reason,
         cancellation_client_op_id = p_client_op_id,
         cancellation_client_created_at = p_client_created_at
   where id = p_order_id;

  perform public.ohda_write_audit(
    'cancel_customer_order', 'order', p_order_id::text,
    v_order.business_id,
    jsonb_build_object(
      'rep_id', v_order.rep_id,
      'total_piasters', v_order.total_piasters,
      'debt_before_piasters', v_debt_before,
      'debt_after_piasters', v_debt_after));

  return public.ohda_order_json(p_order_id)
    || jsonb_build_object(
         'customer_id', v_order.customer_id,
         'debt_before_piasters', v_debt_before,
         'debt_after_piasters', v_debt_after,
         'already_cancelled', false);
end;
$$;

-- Edit a customer order (full replacement state, not a patch).
-- Who/when (server clock only; p_client_created_at is recorded, never
-- trusted for the window):
--   * owning rep: only while clock_timestamp() <= orders.created_at
--     + 10 minutes AND that rep/day closing is not submitted/approved.
--     A submitted/approved closing locks the rep out even inside the
--     10 minutes (strongest rule).
--   * manager (supplier) / super admin: any time, including after the
--     closing is submitted/approved. Such an edit flags the closing
--     needs_reapproval with correction reason/actor/time/order/revision,
--     recomputes its summary, and reopens an approved closing back to
--     'submitted' until a manager approves again (approval clears the
--     flag). A 'returned' closing stays returned but is flagged too.
-- What happens, in one transaction: before snapshot -> reversal movements
-- for the current sale/collection movements -> old items superseded ->
-- new items + new sale/collection movements -> order row updated ->
-- customer debt updated -> reversal ledger entries then new ledger
-- entries -> closing correction -> order_revisions row (before/after,
-- actor, reason) + audit log + order_edited notification. Nothing is
-- deleted. Items reprice from current product_units (no discounts, same
-- parser as create). Stock check per product: new pieces must fit in
-- current car balance + pieces the reversal returns, so the balance in
-- pieces can never go negative. Debt check: debt that existed apart from
-- this invoice (current - old debt_added + old old-debt collection) must
-- be >= 0 (otherwise this invoice's debt was already collected/adjusted
-- and rewriting it would drive debt negative) and the new old-debt
-- collection may not exceed that amount. p_note is the mandatory edit
-- reason and becomes the order note. Idempotent by p_client_op_id: a
-- retry by the same actor with the same payload returns the stored
-- revision result (even after the window/closing), a different payload
-- or actor with the same id is a conflict.
create or replace function public.edit_customer_order(
  p_order_id uuid,
  p_client_op_id uuid,
  p_items jsonb,
  p_payment_type text default null,
  p_paid_amount_piasters bigint default 0,
  p_paid_method text default null,
  p_old_debt_collection_piasters bigint default 0,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := clock_timestamp();
  v_order public.orders;
  v_customer public.customers;
  v_closing public.day_closings;
  v_existing public.order_revisions;
  v_is_manager boolean;
  v_is_super boolean;
  v_is_owner_rep boolean;
  v_actor_role text;
  v_reason text := public.ohda_clean_note(p_note);
  v_lines jsonb;
  v_line jsonb;
  v_idx integer;
  v_total bigint;
  v_paid bigint := coalesce(p_paid_amount_piasters, 0);
  v_new_old_coll bigint := coalesce(p_old_debt_collection_piasters, 0);
  v_payment_type text := coalesce(
    nullif(btrim(coalesce(p_payment_type, '')), ''), 'cash');
  v_paid_method text;
  v_debt_added_new bigint;
  v_debt_before bigint;
  v_debt_excl bigint;
  v_debt_after bigint;
  v_balance_running bigint;
  v_revision_id uuid := gen_random_uuid();
  v_revision_number integer;
  v_before_snapshot jsonb;
  v_after_snapshot jsonb;
  v_closing_found boolean := false;
  v_closing_status_before text;
  v_closing_status_after text;
  v_needs_reapproval boolean := false;
  v_closing_snapshot jsonb;
  v_request_hash text;
  v_movement record;
  v_need record;
  v_available bigint;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_order_id is null or p_client_op_id is null then
    raise exception 'الطلب وclient_op_id مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if v_reason is null then
    raise exception 'اكتب سبب تعديل الفاتورة'
      using errcode = '22023', hint = 'edit_reason_required';
  end if;
  if v_paid < 0 or v_new_old_coll < 0 then
    raise exception 'المبالغ لا يمكن تكون سالبة'
      using errcode = '22023', hint = 'invalid_amount';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  v_request_hash := md5(jsonb_build_object(
    'order_id', p_order_id,
    'items', p_items,
    'payment_type', v_payment_type,
    'paid_amount_piasters', v_paid,
    'paid_method', nullif(btrim(coalesce(p_paid_method, '')), ''),
    'old_debt_collection_piasters', v_new_old_coll,
    'note', v_reason)::text);
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:edit-order-op:' || p_client_op_id::text, 0));

  select o.* into v_order from public.orders o where o.id = p_order_id
  for update;
  if not found then
    raise exception 'الطلب مش موجود'
      using errcode = 'P0002', hint = 'order_not_found';
  end if;

  -- Idempotent retry: return the stored result before any window/closing
  -- check, so a retry after 10 minutes or after closing still succeeds
  -- without applying the edit twice.
  select r.* into v_existing from public.order_revisions r
   where r.client_op_id = p_client_op_id;
  if found then
    if v_existing.order_id = p_order_id
       and v_existing.actor_id = v_uid
       and v_existing.request_hash = v_request_hash then
      return jsonb_build_object(
        'order', v_existing.after_snapshot -> 'order',
        'items', v_existing.after_snapshot -> 'items',
        'revision', to_jsonb(v_existing) - 'request_hash',
        'customer_id', v_existing.customer_id,
        'debt_before_piasters', v_existing.debt_before_piasters,
        'debt_after_piasters', v_existing.debt_after_piasters,
        'closing', v_existing.closing_after_snapshot,
        'closing_needs_reapproval', v_existing.closing_needs_reapproval,
        'already_existed', true);
    end if;
    raise exception 'client_op_id مستخدم في تعديل مختلف'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  v_is_manager := public.is_supplier(v_order.business_id);
  v_is_super := public.is_super_admin()
                and public.ohda_business_active(v_order.business_id);
  v_is_owner_rep := v_order.rep_id = v_uid
                    and public.is_rep(v_order.business_id, v_uid);
  if not (v_is_manager or v_is_super or v_is_owner_rep) then
    raise exception 'تعديل الفاتورة للمندوب صاحبها أو المدير أو السوبر أدمن بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  v_actor_role := case when v_is_manager then 'manager'
                       when v_is_super then 'super_admin'
                       else 'rep' end;

  if v_order.status <> 'completed' then
    raise exception 'الفاتورة الملغية لا تُعدّل'
      using errcode = 'P0001', hint = 'order_not_completed';
  end if;

  select dc.* into v_closing from public.day_closings dc
   where dc.business_id = v_order.business_id
     and dc.rep_id = v_order.rep_id
     and dc.closing_date = public.ohda_cairo_date(v_order.created_at)
  for update;
  v_closing_found := found;
  if v_closing_found then
    v_closing_status_before := v_closing.status;
  end if;

  if not (v_is_manager or v_is_super) then
    if v_closing_found
       and v_closing.status in ('submitted', 'approved') then
      raise exception 'اليوم اتقفل خلاص، تعديل الفاتورة بعد التقفيل للمدير أو السوبر أدمن بس'
        using errcode = 'P0001', hint = 'day_closed_edit_manager_only';
    end if;
    if v_now > v_order.created_at + interval '10 minutes' then
      raise exception 'عدّت 10 دقائق على الفاتورة، التعديل بعد كده للمدير أو السوبر أدمن بس'
        using errcode = 'P0001',
              hint = 'edit_window_expired: edit_deadline='
                     || (v_order.created_at
                         + interval '10 minutes')::text;
    end if;
  end if;

  select c.* into v_customer from public.customers c
   where c.id = v_order.customer_id
  for update;
  if not found then
    raise exception 'العميل مش موجود'
      using errcode = 'P0002', hint = 'customer_not_found';
  end if;

  v_lines := public.ohda_parse_sale_items(v_order.business_id, p_items);
  select coalesce(sum((l ->> 'total_piasters')::bigint), 0) into v_total
  from jsonb_array_elements(v_lines) l;
  v_paid_method := public.ohda_validate_payment(
    v_payment_type, v_paid, v_total, p_paid_method);
  v_debt_added_new := v_total - v_paid;

  v_debt_before := v_customer.current_debt_piasters;
  v_debt_excl := v_debt_before - v_order.debt_added_piasters
                 + v_order.old_debt_collected_piasters;
  if v_debt_excl < 0 then
    raise exception 'مينفعش تعديل الفاتورة لأن دينها اتحصّل أو اتسوّى بعد البيع والتعديل هيخلي الدين بالسالب'
      using errcode = 'P0001',
            hint = 'edit_would_negative_debt: current_debt_piasters='
                   || v_debt_before::text;
  end if;
  if v_new_old_coll > v_debt_excl then
    raise exception 'تحصيل الدين القديم أكبر من دين العميل اللي كان موجود قبل الفاتورة دي'
      using errcode = '22023',
            hint = 'collection_exceeds_debt: available_debt_piasters='
                   || v_debt_excl::text;
  end if;
  v_debt_after := v_debt_excl + v_debt_added_new - v_new_old_coll;

  for v_need in
    select product_id,
           sum(old_pieces)::bigint as old_pieces,
           sum(new_pieces)::bigint as new_pieces
    from (
      select i.product_id, i.base_quantity_pieces::bigint as old_pieces,
             0::bigint as new_pieces
      from public.order_items i
      where i.order_id = p_order_id and i.superseded_at is null
      union all
      select (l ->> 'product_id')::uuid, 0::bigint,
             (l ->> 'base_quantity_pieces')::bigint
      from jsonb_array_elements(v_lines) l
    ) s
    group by product_id
    order by product_id
  loop
    perform pg_advisory_xact_lock(
      hashtextextended(v_order.business_id::text || ':'
                       || v_order.rep_id::text || ':'
                       || v_need.product_id::text, 0));
    v_available := public.ohda_balance_pieces(
                     v_order.business_id, v_order.rep_id,
                     v_need.product_id)
                   + v_need.old_pieces;
    if v_need.new_pieces > v_available then
      raise exception 'الكمية أكبر من رصيد العربية بالقطع للمنتج ده بعد عكس الفاتورة القديمة'
        using errcode = 'P0001',
              hint = 'insufficient_stock: product_id='
                     || v_need.product_id::text
                     || ' available_pieces=' || v_available::text
                     || ' requested_pieces=' || v_need.new_pieces::text;
    end if;
  end loop;

  v_before_snapshot := public.ohda_order_json(p_order_id)
    || jsonb_build_object(
         'customer_debt_piasters', v_debt_before,
         'closing_status', v_closing_status_before);
  v_revision_number := v_order.revision_number + 1;

  perform public.ohda_set_field_rpc();
  perform public.ohda_set_order_edit();
  perform public.ohda_set_debt_override();

  -- Reverse the current generation of movements (earlier generations are
  -- already reversed and stay untouched; cancel after an edit therefore
  -- reverses only the current generation too).
  for v_movement in
    select m.* from public.movements m
    where m.order_id = p_order_id and m.type in ('sale', 'collection')
      and not exists (select 1 from public.movements r
                      where r.reverses_id = m.id)
    order by m.created_at, m.id
  loop
    insert into public.movements (
      business_id, rep_id, product_id, type, quantity, unit_price,
      total_amount, payment_type, customer_name, note, client_op_id,
      reverses_id, created_by, client_created_at, customer_id, order_id,
      order_revision_id)
    values (
      v_movement.business_id, v_movement.rep_id, v_movement.product_id,
      'reversal',
      case when v_movement.type = 'sale' then v_movement.quantity else 0 end,
      v_movement.unit_price,
      case when v_movement.total_amount is null then null
           else -v_movement.total_amount end,
      v_movement.payment_type, v_movement.customer_name,
      v_reason,
      'edit:' || p_client_op_id::text || ':reversal:'
        || v_movement.id::text,
      v_movement.id, v_uid, p_client_created_at,
      v_order.customer_id, p_order_id, v_revision_id);
  end loop;

  update public.order_items
     set superseded_at = v_now,
         superseded_by_revision = v_revision_number
   where order_id = p_order_id and superseded_at is null;

  v_idx := 0;
  for v_line in select value from jsonb_array_elements(v_lines) loop
    v_idx := v_idx + 1;
    insert into public.order_items (
      order_id, product_id, unit_id, unit_kind, unit_name, quantity_units,
      conversion_to_base, pieces_per_carton, dozens_per_carton,
      base_quantity_pieces, unit_price_piasters, total_piasters,
      revision_number)
    values (
      p_order_id,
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
      v_revision_number);

    insert into public.movements (
      business_id, rep_id, product_id, type, quantity, unit_price,
      total_amount, payment_type, customer_name, note, client_op_id,
      created_by, client_created_at, customer_id, order_id,
      order_revision_id)
    values (
      v_order.business_id, v_order.rep_id,
      (v_line ->> 'product_id')::uuid, 'sale',
      (v_line ->> 'base_quantity_pieces')::integer,
      round((v_line ->> 'total_piasters')::numeric
            / (v_line ->> 'base_quantity_pieces')::numeric)::bigint,
      (v_line ->> 'total_piasters')::bigint,
      case when v_payment_type in ('cash', 'transfer')
           then v_payment_type else 'credit' end,
      v_customer.name, v_reason,
      'edit:' || p_client_op_id::text || ':sale:' || v_idx::text,
      v_uid, p_client_created_at, v_order.customer_id, p_order_id,
      v_revision_id);
  end loop;

  if v_new_old_coll > 0 then
    insert into public.movements (
      business_id, rep_id, product_id, type, quantity, unit_price,
      total_amount, payment_type, customer_name, note, client_op_id,
      created_by, client_created_at, customer_id, order_id,
      order_revision_id)
    values (
      v_order.business_id, v_order.rep_id, null, 'collection', 0, null,
      v_new_old_coll, coalesce(v_paid_method, 'cash'), v_customer.name,
      v_reason,
      'edit:' || p_client_op_id::text || ':collection',
      v_uid, p_client_created_at, v_order.customer_id, p_order_id,
      v_revision_id);
  end if;

  update public.orders
     set total_piasters = v_total,
         paid_piasters = v_paid,
         paid_method = v_paid_method,
         debt_added_piasters = v_debt_added_new,
         old_debt_collected_piasters = v_new_old_coll,
         payment_type = v_payment_type,
         note = v_reason,
         revision_number = v_revision_number,
         last_edited_by = v_uid,
         last_edited_at = v_now,
         last_edit_client_op_id = p_client_op_id,
         last_edit_client_created_at = p_client_created_at
   where id = p_order_id;

  update public.customers
     set current_debt_piasters = v_debt_after
   where id = v_order.customer_id;

  -- Ledger: reversals first (old collection back, then old sale debt off),
  -- then the new sale debt and new collection. This order never dips the
  -- running balance below zero given the debt checks above.
  v_balance_running := v_debt_before;
  if v_order.old_debt_collected_piasters > 0 then
    insert into public.customer_ledger (
      business_id, customer_id, rep_id, type, amount_piasters,
      balance_before_piasters, balance_after_piasters, payment_type,
      reference_id, client_op_id, note, created_by, client_created_at,
      order_revision_id)
    values (
      v_order.business_id, v_order.customer_id, v_order.rep_id,
      'edit_reversal', v_order.old_debt_collected_piasters,
      v_balance_running,
      v_balance_running + v_order.old_debt_collected_piasters,
      coalesce(v_order.paid_method, 'cash'), p_order_id,
      md5('ledger:edit:' || p_client_op_id::text
          || ':reversal-collection')::uuid,
      v_reason, v_uid, p_client_created_at, v_revision_id);
    v_balance_running := v_balance_running
                         + v_order.old_debt_collected_piasters;
  end if;

  insert into public.customer_ledger (
    business_id, customer_id, rep_id, type, amount_piasters,
    balance_before_piasters, balance_after_piasters, payment_type,
    reference_id, client_op_id, note, created_by, client_created_at,
    order_revision_id)
  values (
    v_order.business_id, v_order.customer_id, v_order.rep_id,
    'edit_reversal', -v_order.debt_added_piasters,
    v_balance_running, v_balance_running - v_order.debt_added_piasters,
    v_order.paid_method, p_order_id,
    md5('ledger:edit:' || p_client_op_id::text || ':reversal-sale')::uuid,
    v_reason, v_uid, p_client_created_at, v_revision_id);
  v_balance_running := v_balance_running - v_order.debt_added_piasters;

  insert into public.customer_ledger (
    business_id, customer_id, rep_id, type, amount_piasters,
    balance_before_piasters, balance_after_piasters, payment_type,
    reference_id, client_op_id, note, created_by, client_created_at,
    order_revision_id)
  values (
    v_order.business_id, v_order.customer_id, v_order.rep_id,
    'edit_sale', v_debt_added_new,
    v_balance_running, v_balance_running + v_debt_added_new,
    v_paid_method, p_order_id,
    md5('ledger:edit:' || p_client_op_id::text || ':sale')::uuid,
    v_reason, v_uid, p_client_created_at, v_revision_id);
  v_balance_running := v_balance_running + v_debt_added_new;

  if v_new_old_coll > 0 then
    insert into public.customer_ledger (
      business_id, customer_id, rep_id, type, amount_piasters,
      balance_before_piasters, balance_after_piasters, payment_type,
      reference_id, client_op_id, note, created_by, client_created_at,
      order_revision_id)
    values (
      v_order.business_id, v_order.customer_id, v_order.rep_id,
      'edit_collection', -v_new_old_coll,
      v_balance_running, v_balance_running - v_new_old_coll,
      coalesce(v_paid_method, 'cash'), p_order_id,
      md5('ledger:edit:' || p_client_op_id::text || ':collection')::uuid,
      v_reason, v_uid, p_client_created_at, v_revision_id);
    v_balance_running := v_balance_running - v_new_old_coll;
  end if;

  if v_balance_running <> v_debt_after then
    raise exception 'خطأ داخلي في إعادة حساب الدين بعد التعديل'
      using errcode = 'XX000', hint = 'edit_debt_mismatch';
  end if;

  -- Closing correction: flag + clear correction record + recomputed
  -- summary; an approved closing reopens to 'submitted' for reapproval.
  if v_closing_found then
    v_needs_reapproval := true;
    update public.day_closings
       set status = case when status = 'approved'
                         then 'submitted' else status end,
           needs_reapproval = true,
           correction_reason = v_reason,
           correction_by = v_uid,
           correction_at = v_now,
           correction_order_id = p_order_id,
           correction_revision_id = v_revision_id,
           correction_client_op_id = p_client_op_id,
           reviewed_at = case when status = 'approved'
                              then null else reviewed_at end,
           reviewed_by = case when status = 'approved'
                              then null else reviewed_by end,
           review_note = case when status = 'approved'
                              then null else review_note end,
           reviewed_client_created_at =
             case when status = 'approved'
                  then null else reviewed_client_created_at end,
           updated_at = v_now
     where id = v_closing.id
    returning * into v_closing;
    v_closing := public.ohda_apply_closing_summary(
      v_closing.id,
      public.ohda_closing_summary(
        v_closing.business_id, v_closing.rep_id, v_closing.closing_date));
    v_closing_status_after := v_closing.status;
    v_closing_snapshot := to_jsonb(v_closing);
  end if;

  v_after_snapshot := public.ohda_order_json(p_order_id)
    || jsonb_build_object(
         'customer_debt_piasters', v_debt_after,
         'closing_status', v_closing_status_after);

  insert into public.order_revisions (
    id, business_id, order_id, customer_id, rep_id, revision_number,
    client_op_id, request_hash, actor_id, actor_role, reason,
    before_snapshot, after_snapshot, debt_before_piasters,
    debt_after_piasters, closing_id, closing_status_before,
    closing_status_after, closing_needs_reapproval,
    closing_after_snapshot, client_created_at)
  values (
    v_revision_id, v_order.business_id, p_order_id, v_order.customer_id,
    v_order.rep_id, v_revision_number, p_client_op_id, v_request_hash,
    v_uid, v_actor_role, v_reason, v_before_snapshot, v_after_snapshot,
    v_debt_before, v_debt_after,
    case when v_closing_found then v_closing.id end,
    v_closing_status_before, v_closing_status_after, v_needs_reapproval,
    v_closing_snapshot, p_client_created_at)
  returning * into v_existing;

  perform public.ohda_write_audit(
    'edit_customer_order', 'order', p_order_id::text, v_order.business_id,
    jsonb_build_object(
      'revision_id', v_revision_id,
      'revision_number', v_revision_number,
      'actor_role', v_actor_role,
      'reason', v_reason,
      'rep_id', v_order.rep_id,
      'total_before_piasters', v_order.total_piasters,
      'total_after_piasters', v_total,
      'debt_before_piasters', v_debt_before,
      'debt_after_piasters', v_debt_after,
      'closing_id', case when v_closing_found then v_closing.id end,
      'closing_status_before', v_closing_status_before,
      'closing_status_after', v_closing_status_after,
      'closing_needs_reapproval', v_needs_reapproval));

  if v_uid <> v_order.rep_id then
    perform public.ohda_notify(
      v_order.business_id, v_order.rep_id, 'order_edited',
      'فاتورة اتعدلت',
      'فاتورة من فواتيرك اتعدلت، افتح التطبيق للتفاصيل.',
      jsonb_build_object(
        'business_id', v_order.business_id,
        'order_id', p_order_id,
        'revision_id', v_revision_id,
        'revision_number', v_revision_number,
        'closing_needs_reapproval', v_needs_reapproval),
      'order_edited:' || p_client_op_id::text || ':rep');
  end if;
  if v_actor_role = 'rep' then
    perform public.ohda_notify_managers(
      v_order.business_id, 'order_edited',
      'مندوب عدّل فاتورة',
      'مندوب عدّل فاتورة خلال 10 دقائق، افتح التطبيق للتفاصيل.',
      jsonb_build_object(
        'business_id', v_order.business_id,
        'order_id', p_order_id,
        'rep_id', v_order.rep_id,
        'revision_id', v_revision_id,
        'revision_number', v_revision_number),
      'order_edited:' || p_client_op_id::text);
  end if;

  return jsonb_build_object(
    'order', v_after_snapshot -> 'order',
    'items', v_after_snapshot -> 'items',
    'revision', to_jsonb(v_existing) - 'request_hash',
    'customer_id', v_order.customer_id,
    'debt_before_piasters', v_debt_before,
    'debt_after_piasters', v_debt_after,
    'closing', v_closing_snapshot,
    'closing_needs_reapproval', v_needs_reapproval,
    'already_existed', false);
end;
$$;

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

create or replace function public.record_no_purchase(
  p_client_op_id uuid,
  p_business_id uuid,
  p_customer_id uuid,
  p_reason text,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.route_visits;
  v_visit public.route_visits;
  v_customer public.customers;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_note text := public.ohda_clean_note(p_note);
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
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:visit:' || p_client_op_id::text, 0));
  if not public.is_rep(p_business_id, v_uid) then
    raise exception 'تسجيل الزيارة للمندوب النشط في النشاط بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;

  select v.* into v_existing from public.route_visits v
   where v.client_op_id = p_client_op_id;
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.customer_id = p_customer_id
       and v_existing.rep_id = v_uid
       and v_existing.result = 'no_purchase' then
      return jsonb_build_object(
        'visit', to_jsonb(v_existing), 'already_existed', true);
    end if;
    raise exception 'client_op_id مستخدم في زيارة مختلفة'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  if v_reason is null or char_length(v_reason) > 500 then
    raise exception 'سبب عدم الشراء مطلوب (500 حرف بالكتير)'
      using errcode = '22023', hint = 'reason_required';
  end if;
  perform public.ohda_assert_day_open(
    p_business_id, v_uid, public.ohda_cairo_date(now()));
  select c.* into v_customer from public.customers c
   where c.id = p_customer_id and c.business_id = p_business_id;
  if not found then
    raise exception 'العميل مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'customer_not_found';
  end if;
  if v_customer.assigned_rep_id is distinct from v_uid then
    raise exception 'العميل ده مش مسند ليك'
      using errcode = '42501', hint = 'customer_not_assigned';
  end if;

  insert into public.route_visits (
    business_id, customer_id, rep_id, result, reason, note, visited_at,
    client_op_id, client_created_at)
  values (
    p_business_id, p_customer_id, v_uid, 'no_purchase', v_reason, v_note,
    coalesce(p_client_created_at, now()), p_client_op_id,
    p_client_created_at)
  returning * into v_visit;

  return jsonb_build_object(
    'visit', to_jsonb(v_visit), 'already_existed', false);
end;
$$;

-- ----------------------------------------------------------------------------
-- 14) RPCs: delivery orders (separate goods, never car custody),
-- expenses, stock alerts, debt adjustment, legacy movements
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
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_business_id is null or p_customer_id is null or p_rep_id is null then
    raise exception 'النشاط والعميل والمندوب مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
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
         and v_existing.assigned_rep_id = p_rep_id then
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

  v_lines := public.ohda_parse_sale_items(p_business_id, p_items);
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
      total_piasters)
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
      (v_line ->> 'total_piasters')::bigint);
  end loop;

  if public.is_super_admin() and not public.is_supplier(p_business_id) then
    perform public.ohda_write_audit(
      'create_delivery_order', 'delivery_order', v_delivery.id::text,
      p_business_id,
      jsonb_build_object('customer_id', p_customer_id,
                         'assigned_rep_id', p_rep_id,
                         'total_piasters', v_total));
  end if;

  return public.ohda_delivery_json(v_delivery.id)
    || jsonb_build_object('already_existed', false);
end;
$$;

-- Delivering separate shop goods: debt/ledger only. This function must
-- never touch loads, load_items, movements or the car piece balance.
create or replace function public.deliver_delivery_order(
  p_delivery_id uuid,
  p_client_op_id uuid,
  p_payment_type text,
  p_paid_piasters bigint,
  p_paid_method text default null,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_delivery public.delivery_orders;
  v_customer public.customers;
  v_ledger public.customer_ledger;
  v_paid bigint := coalesce(p_paid_piasters, 0);
  v_payment_type text := coalesce(
    nullif(btrim(coalesce(p_payment_type, '')), ''), 'cash');
  v_paid_method text;
  v_note text := public.ohda_clean_note(p_note);
  v_debt_added bigint;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_delivery_id is null or p_client_op_id is null then
    raise exception 'طلبية التوصيل وclient_op_id مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:deliver:' || p_client_op_id::text, 0));

  select d.* into v_delivery from public.delivery_orders d
   where d.id = p_delivery_id
  for update;
  if not found or v_delivery.assigned_rep_id <> v_uid then
    raise exception 'طلبية التوصيل مش موجودة'
      using errcode = 'P0002', hint = 'delivery_not_found';
  end if;
  if not public.is_rep(v_delivery.business_id, v_uid) then
    raise exception 'عضويتك موقوفة، كلم المدير'
      using errcode = '42501', hint = 'membership_inactive';
  end if;

  if v_delivery.status = 'delivered' then
    if v_delivery.client_op_id = p_client_op_id then
      select l.* into v_ledger from public.customer_ledger l
       where l.client_op_id =
         md5('ledger:deliver:' || p_client_op_id::text)::uuid;
      return public.ohda_delivery_json(p_delivery_id)
        || jsonb_build_object(
             'customer_id', v_delivery.customer_id,
             'debt_before_piasters', v_ledger.balance_before_piasters,
             'debt_after_piasters', v_ledger.balance_after_piasters,
             'already_existed', true);
    end if;
    raise exception 'طلبية التوصيل دي اتسلمت خلاص'
      using errcode = 'P0001', hint = 'already_delivered';
  end if;
  if v_delivery.status = 'cancelled' then
    raise exception 'طلبية التوصيل دي ملغية'
      using errcode = 'P0001', hint = 'delivery_cancelled';
  end if;
  perform public.ohda_assert_day_open(
    v_delivery.business_id, v_uid, public.ohda_cairo_date(now()));
  v_paid_method := public.ohda_validate_payment(
    v_payment_type, v_paid, v_delivery.total_piasters, p_paid_method);
  v_debt_added := v_delivery.total_piasters - v_paid;

  select c.* into v_customer from public.customers c
   where c.id = v_delivery.customer_id
     and c.business_id = v_delivery.business_id
  for update;
  if not found then
    raise exception 'العميل مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'customer_not_found';
  end if;

  perform public.ohda_set_field_rpc();
  update public.delivery_orders
     set status = 'delivered',
         paid_piasters = v_paid,
         paid_method = v_paid_method,
         debt_added_piasters = v_debt_added,
         payment_type = v_payment_type,
         note = coalesce(v_note, note),
         delivered_at = now(),
         delivered_client_created_at = p_client_created_at,
         client_op_id = p_client_op_id
   where id = p_delivery_id
  returning * into v_delivery;

  perform public.ohda_set_debt_override();
  update public.customers
     set current_debt_piasters = current_debt_piasters + v_debt_added
   where id = v_delivery.customer_id;

  insert into public.customer_ledger (
    business_id, customer_id, rep_id, type, amount_piasters,
    balance_before_piasters, balance_after_piasters, payment_type,
    reference_id, client_op_id, note, created_by, client_created_at)
  values (
    v_delivery.business_id, v_delivery.customer_id, v_uid, 'delivery',
    v_debt_added, v_customer.current_debt_piasters,
    v_customer.current_debt_piasters + v_debt_added, v_paid_method,
    p_delivery_id,
    md5('ledger:deliver:' || p_client_op_id::text)::uuid,
    v_note, v_uid, p_client_created_at)
  returning * into v_ledger;

  return public.ohda_delivery_json(p_delivery_id)
    || jsonb_build_object(
         'customer_id', v_delivery.customer_id,
         'debt_before_piasters', v_ledger.balance_before_piasters,
         'debt_after_piasters', v_ledger.balance_after_piasters,
         'already_existed', false);
end;
$$;

create or replace function public.submit_expense(
  p_client_op_id uuid,
  p_business_id uuid,
  p_category text,
  p_amount_piasters bigint,
  p_note text default null,
  p_image_path text default null,
  p_expense_date date default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.expenses;
  v_expense public.expenses;
  v_date date := coalesce(p_expense_date,
                          public.ohda_cairo_date(now()));
  v_note text := public.ohda_clean_note(p_note);
  v_image text := nullif(btrim(coalesce(p_image_path, '')), '');
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null or p_business_id is null then
    raise exception 'client_op_id والنشاط مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:expense:' || p_client_op_id::text, 0));
  if not public.is_rep(p_business_id, v_uid) then
    raise exception 'تسجيل المصروف للمندوب النشط في النشاط بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;

  select e.* into v_existing from public.expenses e
   where e.client_op_id = p_client_op_id;
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.rep_id = v_uid
       and v_existing.category = p_category
       and v_existing.amount_piasters = coalesce(p_amount_piasters, 0) then
      return jsonb_build_object(
        'expense', to_jsonb(v_existing), 'already_existed', true);
    end if;
    raise exception 'client_op_id مستخدم في مصروف مختلف'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  if p_category is null or p_category not in
       ('fuel', 'toll', 'maintenance', 'other') then
    raise exception 'نوع مصروف غير صحيح (fuel/toll/maintenance/other)'
      using errcode = '22023', hint = 'invalid_category';
  end if;
  if p_amount_piasters is null or p_amount_piasters <= 0 then
    raise exception 'مبلغ المصروف بالقرش لازم يكون أكبر من صفر'
      using errcode = '22023', hint = 'invalid_amount';
  end if;
  if v_date < date '2020-01-01'
     or v_date > public.ohda_cairo_date(now()) + 1 then
    raise exception 'تاريخ المصروف غير صحيح'
      using errcode = '22023', hint = 'invalid_expense_date';
  end if;
  if v_image is not null and char_length(v_image) > 512 then
    raise exception 'مسار صورة المصروف طويل زيادة'
      using errcode = '22023', hint = 'invalid_image_path';
  end if;
  perform public.ohda_assert_day_open(p_business_id, v_uid, v_date);

  insert into public.expenses (
    id, business_id, rep_id, category, amount_piasters, note, image_path,
    expense_date, client_op_id, status, client_created_at)
  values (
    p_client_op_id, p_business_id, v_uid, p_category, p_amount_piasters,
    v_note, v_image, v_date, p_client_op_id, 'submitted',
    p_client_created_at)
  returning * into v_expense;

  return jsonb_build_object(
    'expense', to_jsonb(v_expense), 'already_existed', false);
end;
$$;

create or replace function public.create_stock_alert(
  p_client_op_id uuid,
  p_business_id uuid,
  p_product_id uuid,
  p_unit_name text default null,
  p_quantity_left_pieces integer default null,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_product public.products;
  v_alert public.stock_alerts;
  v_unit_name text;
  v_note text := public.ohda_clean_note(p_note);
  v_changed boolean := false;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null or p_business_id is null
     or p_product_id is null then
    raise exception 'client_op_id والنشاط والمنتج مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  if not public.is_rep(p_business_id, v_uid) then
    raise exception 'تنبيه المخزون للمندوب النشط في النشاط بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if p_quantity_left_pieces is null or p_quantity_left_pieces < 0 then
    raise exception 'الكمية المتبقية بالقطع لا يمكن تكون سالبة'
      using errcode = '22023', hint = 'invalid_quantity';
  end if;
  perform public.ohda_assert_day_open(
    p_business_id, v_uid, public.ohda_cairo_date(now()));

  select p.* into v_product from public.products p
   where p.id = p_product_id and p.business_id = p_business_id;
  if not found then
    raise exception 'المنتج مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'product_not_found';
  end if;
  v_unit_name := coalesce(
    nullif(btrim(coalesce(p_unit_name, '')), ''),
    v_product.base_unit, v_product.unit);
  if char_length(v_unit_name) > 40 then
    raise exception 'اسم الوحدة طويل زيادة'
      using errcode = '22023', hint = 'invalid_unit_name';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:alert:' || p_business_id::text || ':'
                     || v_uid::text || ':' || p_product_id::text
                     || ':' || v_unit_name, 0));

  select a.* into v_alert from public.stock_alerts a
   where a.business_id = p_business_id
     and a.rep_id = v_uid
     and a.product_id = p_product_id
     and a.unit_name = v_unit_name
     and a.status in ('open', 'acknowledged')
   order by a.created_at desc
   limit 1
  for update;

  if found then
    if v_alert.last_client_op_id = p_client_op_id then
      return jsonb_build_object(
        'stock_alert', to_jsonb(v_alert), 'already_existed', true);
    end if;
    v_changed := v_alert.quantity_left_pieces <> p_quantity_left_pieces;
    perform public.ohda_set_field_rpc();
    update public.stock_alerts
       set quantity_left_pieces = p_quantity_left_pieces,
           note = coalesce(v_note, note),
           last_client_op_id = p_client_op_id,
           client_created_at = p_client_created_at
     where id = v_alert.id
    returning * into v_alert;
    if v_changed then
      perform public.ohda_notify_managers(
        p_business_id, 'stock_alert',
        'تنبيه نقص مخزون',
        'مندوب حدّث كمية صنف قرب يخلص من عربيته.',
        jsonb_build_object('business_id', p_business_id,
                           'stock_alert_id', v_alert.id,
                           'rep_id', v_uid,
                           'product_id', p_product_id,
                           'quantity_left_pieces', p_quantity_left_pieces),
        'stock_alert_refresh:' || p_client_op_id::text);
    end if;
    return jsonb_build_object(
      'stock_alert', to_jsonb(v_alert), 'already_existed', true);
  end if;

  insert into public.stock_alerts (
    business_id, rep_id, product_id, unit_name, quantity_left_pieces,
    note, status, last_client_op_id, client_created_at)
  values (
    p_business_id, v_uid, p_product_id, v_unit_name,
    p_quantity_left_pieces, v_note, 'open', p_client_op_id,
    p_client_created_at)
  returning * into v_alert;

  return jsonb_build_object(
    'stock_alert', to_jsonb(v_alert), 'already_existed', false);
end;
$$;

-- Post-creation debt correction: manager/super only, audited ledger entry.
-- (Opening balance at creation is open to anyone; see create_customer.)
create or replace function public.adjust_customer_debt(
  p_business_id uuid,
  p_customer_id uuid,
  p_new_debt_piasters bigint,
  p_note text default null,
  p_client_created_at timestamptz default null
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
    gen_random_uuid(), v_note, v_uid, p_client_created_at)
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

-- Legacy stock movements in pieces/piasters. Sales and collections go
-- through the order/collection RPCs so customer debt stays consistent;
-- this RPC is for customer/supplier returns, damaged and (manager-only)
-- adjustment. Stock can never go negative.
create or replace function public.record_movement(
  p_business_id uuid,
  p_rep_id uuid,
  p_product_id uuid,
  p_movement_type text,
  p_quantity_pieces integer,
  p_unit_price_piasters bigint default null,
  p_total_amount_piasters bigint default null,
  p_payment_type text default null,
  p_customer_name text default null,
  p_note text default null,
  p_client_op_id uuid default null,
  p_client_created_at timestamptz default null
)
returns public.movements
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_existing public.movements;
  v_product public.products;
  v_movement public.movements;
  v_unit_price bigint;
  v_total bigint;
  v_available bigint;
  v_needed bigint;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null then
    raise exception 'client_op_id مطلوب عشان ما تتكررش الحركة'
      using errcode = '22023', hint = 'client_op_id_required';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  if p_movement_type in ('sale', 'collection') then
    raise exception 'البيع والتحصيل من طلبات العميل عشان الدين يتسجل صح'
      using errcode = '22023', hint = 'use_order_rpc';
  end if;
  if p_movement_type is null or p_movement_type not in (
       'customer_return', 'supplier_return', 'damaged', 'adjustment') then
    raise exception 'نوع حركة غير صحيح'
      using errcode = '22023', hint = 'invalid_movement_type';
  end if;
  if p_movement_type = 'adjustment' then
    if not public.is_supplier(p_business_id) then
      raise exception 'تسوية المخزون للمدير بس'
        using errcode = '42501', hint = 'manager_only';
    end if;
  elsif not (public.is_supplier(p_business_id)
             or (v_uid = p_rep_id
                 and public.is_rep(p_business_id, v_uid))) then
    raise exception 'مش مسموح تسجل حركة هنا'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if not public.is_rep(p_business_id, p_rep_id) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode = '22023', hint = 'rep_not_active';
  end if;

  select m.* into v_existing from public.movements m
   where m.client_op_id = p_client_op_id::text;
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.rep_id = p_rep_id
       and v_existing.type = p_movement_type
       and v_existing.product_id is not distinct from p_product_id
       and v_existing.quantity = p_quantity_pieces then
      return v_existing;
    end if;
    raise exception 'client_op_id مستخدم في حركة مختلفة'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  if p_payment_type is not null
     and p_payment_type not in ('cash', 'credit', 'transfer') then
    raise exception 'طريقة دفع غير صحيحة'
      using errcode = '22023', hint = 'invalid_payment_type';
  end if;
  if (p_unit_price_piasters is not null and p_unit_price_piasters < 0)
     or (p_total_amount_piasters is not null
         and p_total_amount_piasters < 0) then
    raise exception 'السعر/الإجمالي بالقرش لا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_amount';
  end if;
  if p_movement_type = 'adjustment' then
    if p_quantity_pieces is null or p_quantity_pieces = 0 then
      raise exception 'كمية التسوية بالقطع لازم تكون غير صفر'
        using errcode = '22023', hint = 'invalid_quantity';
    end if;
  elsif p_quantity_pieces is null or p_quantity_pieces <= 0 then
    raise exception 'الكمية بالقطع لازم تكون أكبر من صفر'
      using errcode = '22023', hint = 'invalid_quantity';
  end if;

  select p.* into v_product from public.products p
   where p.id = p_product_id and p.business_id = p_business_id;
  if not found then
    raise exception 'المنتج مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'product_not_found';
  end if;
  perform public.ohda_assert_day_open(
    p_business_id, p_rep_id, public.ohda_cairo_date(now()));

  v_unit_price := coalesce(p_unit_price_piasters,
    (select u.price_piasters from public.product_units u
      where u.product_id = p_product_id and u.unit_kind = 'piece'));
  v_total := coalesce(p_total_amount_piasters,
    case when v_unit_price is not null
         then abs(p_quantity_pieces)::bigint * v_unit_price end);

  perform pg_advisory_xact_lock(
    hashtextextended(p_business_id::text || ':' || p_rep_id::text
                     || ':' || p_product_id::text, 0));
  if p_movement_type in ('supplier_return', 'damaged')
     or (p_movement_type = 'adjustment' and p_quantity_pieces < 0) then
    v_needed := case when p_movement_type = 'adjustment'
                     then -p_quantity_pieces::bigint
                     else p_quantity_pieces::bigint end;
    v_available := public.ohda_balance_pieces(
      p_business_id, p_rep_id, p_product_id);
    if v_needed > v_available then
      raise exception 'الكمية أكبر من رصيد العربية بالقطع'
        using errcode = 'P0001',
              hint = 'insufficient_stock: available_pieces='
                     || v_available::text
                     || ' requested_pieces=' || v_needed::text;
    end if;
  end if;

  insert into public.movements (
    business_id, rep_id, product_id, type, quantity, unit_price,
    total_amount, payment_type, customer_name, note, client_op_id,
    created_by, client_created_at)
  values (
    p_business_id, p_rep_id, p_product_id, p_movement_type,
    p_quantity_pieces, v_unit_price, v_total, p_payment_type,
    nullif(btrim(coalesce(p_customer_name, '')), ''),
    public.ohda_clean_note(p_note), p_client_op_id::text, v_uid,
    p_client_created_at)
  returning * into v_movement;
  return v_movement;
end;
$$;

create or replace function public.reverse_movement(
  p_movement_id uuid,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns public.movements
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_orig public.movements;
  v_existing public.movements;
  v_reversal public.movements;
  v_delta bigint;
  v_rev_qty integer;
  v_available bigint;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);

  select m.* into v_orig from public.movements m where m.id = p_movement_id
  for update;
  if not found
     or not (public.is_supplier(v_orig.business_id)
             or (v_orig.rep_id = v_uid
                 and public.is_member(v_orig.business_id))) then
    raise exception 'الحركة مش موجودة'
      using errcode = 'P0002', hint = 'movement_not_found';
  end if;
  if v_orig.type = 'reversal' then
    raise exception 'حركة العكس نفسها لا يمكن عكسها'
      using errcode = 'P0001', hint = 'cannot_reverse_reversal';
  end if;
  if v_orig.order_id is not null then
    raise exception 'حركات الطلب بتتلغي من cancel_customer_order بس'
      using errcode = '22023', hint = 'use_cancel_order';
  end if;

  select m.* into v_existing from public.movements m
   where m.reverses_id = v_orig.id;
  if found then
    return v_existing;
  end if;
  perform public.ohda_assert_day_open(
    v_orig.business_id, v_orig.rep_id,
    public.ohda_cairo_date(v_orig.created_at));

  v_delta := case v_orig.type
               when 'sale'            then -v_orig.quantity::bigint
               when 'customer_return' then  v_orig.quantity::bigint
               when 'supplier_return' then -v_orig.quantity::bigint
               when 'damaged'         then -v_orig.quantity::bigint
               when 'collection'      then  0
               when 'adjustment'      then  v_orig.quantity::bigint
               else 0 end;
  v_rev_qty := (-v_delta)::integer;

  if v_orig.product_id is not null then
    perform pg_advisory_xact_lock(
      hashtextextended(v_orig.business_id::text || ':'
                       || v_orig.rep_id::text || ':'
                       || v_orig.product_id::text, 0));
    if v_rev_qty < 0 then
      v_available := public.ohda_balance_pieces(
        v_orig.business_id, v_orig.rep_id, v_orig.product_id);
      if v_available + v_rev_qty < 0 then
        raise exception 'العكس هيخلي رصيد العربية بالسالب'
          using errcode = 'P0001',
                hint = 'insufficient_stock_to_reverse: available_pieces='
                       || v_available::text;
      end if;
    end if;
  end if;

  insert into public.movements (
    business_id, rep_id, product_id, type, quantity, unit_price,
    total_amount, payment_type, customer_name, note, client_op_id,
    reverses_id, created_by, client_created_at, customer_id)
  values (
    v_orig.business_id, v_orig.rep_id, v_orig.product_id, 'reversal',
    v_rev_qty, v_orig.unit_price,
    case when v_orig.total_amount is null then null
         else -v_orig.total_amount end,
    v_orig.payment_type, v_orig.customer_name,
    coalesce(public.ohda_clean_note(p_note), 'عكس حركة'),
    'reversal:' || v_orig.id::text, v_orig.id, v_uid,
    p_client_created_at, v_orig.customer_id)
  returning * into v_reversal;
  return v_reversal;
end;
$$;

-- ----------------------------------------------------------------------------
-- 15) Daily closing: server-computed summary, submit + manager review.
-- Expenses (submitted/approved) deduct from the day's cash; gross cash,
-- expenses and net cash due are separate fields.
-- ----------------------------------------------------------------------------

create or replace function public.ohda_closing_summary(
  p_business_id uuid, p_rep_id uuid, p_closing_date date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_cash_sales bigint;
  v_transfer_sales bigint;
  v_credit_sales bigint;
  v_delivery_cash bigint;
  v_delivery_transfer bigint;
  v_delivery_credit bigint;
  v_coll_cash bigint;
  v_coll_transfer bigint;
  v_exp_submitted bigint;
  v_exp_approved bigint;
  v_gross_cash bigint;
  v_expenses bigint;
  v_custody jsonb;
begin
  select
    coalesce(sum(o.paid_piasters) filter (where o.paid_method = 'cash'), 0),
    coalesce(sum(o.paid_piasters) filter (where o.paid_method = 'transfer'), 0),
    coalesce(sum(o.debt_added_piasters), 0)
    into v_cash_sales, v_transfer_sales, v_credit_sales
  from public.orders o
  where o.business_id = p_business_id and o.rep_id = p_rep_id
    and o.status = 'completed'
    and public.ohda_cairo_date(o.created_at) = p_closing_date;

  select
    coalesce(sum(d.paid_piasters) filter (where d.paid_method = 'cash'), 0),
    coalesce(sum(d.paid_piasters) filter (where d.paid_method = 'transfer'), 0),
    coalesce(sum(d.debt_added_piasters), 0)
    into v_delivery_cash, v_delivery_transfer, v_delivery_credit
  from public.delivery_orders d
  where d.business_id = p_business_id and d.assigned_rep_id = p_rep_id
    and d.status = 'delivered'
    and public.ohda_cairo_date(d.delivered_at) = p_closing_date;

  -- Collections, edit-aware: standalone collections from the ledger on
  -- their own day, plus each completed order's CURRENT old-debt
  -- collection attributed to the order's sale day (an edit rewrites that
  -- amount/method, and its edit_collection ledger entry must not be
  -- counted again on the edit day). Cancelled orders contribute nothing.
  select
    coalesce(sum(amount) filter (where method = 'cash'), 0),
    coalesce(sum(amount) filter (where method = 'transfer'), 0)
    into v_coll_cash, v_coll_transfer
  from (
    select -l.amount_piasters as amount,
           coalesce(l.payment_type, 'cash') as method
    from public.customer_ledger l
    where l.business_id = p_business_id and l.rep_id = p_rep_id
      and l.type = 'collection' and l.reference_id is null
      and public.ohda_cairo_date(l.created_at) = p_closing_date
    union all
    select o.old_debt_collected_piasters,
           coalesce(o.paid_method, 'cash')
    from public.orders o
    where o.business_id = p_business_id and o.rep_id = p_rep_id
      and o.status = 'completed'
      and o.old_debt_collected_piasters > 0
      and public.ohda_cairo_date(o.created_at) = p_closing_date
  ) collections;

  select
    coalesce(sum(e.amount_piasters) filter (where e.status = 'submitted'), 0),
    coalesce(sum(e.amount_piasters) filter (where e.status = 'approved'), 0)
    into v_exp_submitted, v_exp_approved
  from public.expenses e
  where e.business_id = p_business_id and e.rep_id = p_rep_id
    and e.expense_date = p_closing_date
    and e.status in ('submitted', 'approved');

  v_expenses := v_exp_submitted + v_exp_approved;
  v_gross_cash := v_cash_sales + v_delivery_cash + v_coll_cash;

  select coalesce(jsonb_agg(
           jsonb_build_object(
             'product_id', p.id,
             'product_name', p.name,
             'balance_pieces',
               public.ohda_balance_pieces(p_business_id, p_rep_id, p.id))
           order by p.name), '[]'::jsonb)
    into v_custody
  from public.products p
  where p.business_id = p_business_id;

  return jsonb_build_object(
    'closing_date', p_closing_date,
    'cash_sales_piasters', v_cash_sales,
    'transfer_sales_piasters', v_transfer_sales,
    'credit_sales_piasters', v_credit_sales,
    'delivery_cash_piasters', v_delivery_cash,
    'delivery_transfer_piasters', v_delivery_transfer,
    'delivery_credit_piasters', v_delivery_credit,
    'collections_cash_piasters', v_coll_cash,
    'collections_transfer_piasters', v_coll_transfer,
    'collections_total_piasters', v_coll_cash + v_coll_transfer,
    'expenses_piasters', v_expenses,
    'expenses_submitted_piasters', v_exp_submitted,
    'expenses_approved_piasters', v_exp_approved,
    'gross_cash_piasters', v_gross_cash,
    'net_cash_due_piasters', v_gross_cash - v_expenses,
    'transfer_total_piasters',
      v_transfer_sales + v_delivery_transfer + v_coll_transfer,
    'credit_total_piasters', v_credit_sales + v_delivery_credit,
    'custody_snapshot', v_custody);
end;
$$;

create or replace function public.ohda_apply_closing_summary(
  p_closing_id uuid, p_summary jsonb)
returns public.day_closings
language plpgsql security definer set search_path = '' as $$
declare
  v_closing public.day_closings;
begin
  update public.day_closings
     set totals = p_summary,
         cash_sales_piasters =
           (p_summary ->> 'cash_sales_piasters')::bigint,
         transfer_sales_piasters =
           (p_summary ->> 'transfer_sales_piasters')::bigint,
         credit_sales_piasters =
           (p_summary ->> 'credit_sales_piasters')::bigint,
         delivery_cash_piasters =
           (p_summary ->> 'delivery_cash_piasters')::bigint,
         delivery_transfer_piasters =
           (p_summary ->> 'delivery_transfer_piasters')::bigint,
         delivery_credit_piasters =
           (p_summary ->> 'delivery_credit_piasters')::bigint,
         collections_cash_piasters =
           (p_summary ->> 'collections_cash_piasters')::bigint,
         collections_transfer_piasters =
           (p_summary ->> 'collections_transfer_piasters')::bigint,
         collections_total_piasters =
           (p_summary ->> 'collections_total_piasters')::bigint,
         expenses_piasters =
           (p_summary ->> 'expenses_piasters')::bigint,
         expenses_submitted_piasters =
           (p_summary ->> 'expenses_submitted_piasters')::bigint,
         expenses_approved_piasters =
           (p_summary ->> 'expenses_approved_piasters')::bigint,
         gross_cash_piasters =
           (p_summary ->> 'gross_cash_piasters')::bigint,
         net_cash_due_piasters =
           (p_summary ->> 'net_cash_due_piasters')::bigint,
         transfer_total_piasters =
           (p_summary ->> 'transfer_total_piasters')::bigint,
         credit_total_piasters =
           (p_summary ->> 'credit_total_piasters')::bigint,
         custody_snapshot = p_summary -> 'custody_snapshot',
         updated_at = now()
   where id = p_closing_id
  returning * into v_closing;
  return v_closing;
end;
$$;

create or replace function public.submit_day_closing(
  p_client_op_id uuid,
  p_business_id uuid,
  p_closing_date date,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_closing public.day_closings;
  v_summary jsonb;
  v_note text := public.ohda_clean_note(p_note);
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null or p_business_id is null
     or p_closing_date is null then
    raise exception 'client_op_id والنشاط وتاريخ التقفيل مطلوبين'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  if not public.is_rep(p_business_id, v_uid) then
    raise exception 'مش مسموح تقفل يوم هنا'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if p_closing_date > public.ohda_cairo_date(now())
     or p_closing_date < date '2020-01-01' then
    raise exception 'تاريخ التقفيل غير صحيح'
      using errcode = '22023', hint = 'invalid_closing_date';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:closing:' || p_business_id::text || ':'
                     || v_uid::text || ':' || p_closing_date::text, 0));

  select dc.* into v_closing from public.day_closings dc
   where dc.business_id = p_business_id and dc.rep_id = v_uid
     and dc.closing_date = p_closing_date
  for update;

  if found and v_closing.client_op_id = p_client_op_id
     and v_closing.status in ('submitted', 'approved')
     and not v_closing.needs_reapproval then
    return jsonb_build_object(
      'closing', to_jsonb(v_closing), 'summary', v_closing.totals,
      'already_existed', true);
  end if;
  if found and v_closing.status = 'approved'
     and not v_closing.needs_reapproval then
    raise exception 'تقفل اليوم ده اتعتمد خلاص ومينفعش يتعدل'
      using errcode = 'P0001', hint = 'closing_already_approved';
  end if;

  v_summary := public.ohda_closing_summary(
    p_business_id, v_uid, p_closing_date);

  if found then
    -- needs_reapproval/correction_* deliberately survive a resubmit: only
    -- manager approval clears the flag
    update public.day_closings
       set status = 'submitted', note = v_note, submitted_at = now(),
           reviewed_at = null, reviewed_by = null, review_note = null,
           reviewed_client_created_at = null,
           client_op_id = p_client_op_id,
           client_created_at = p_client_created_at, updated_at = now()
     where id = v_closing.id
    returning * into v_closing;
  else
    insert into public.day_closings (
      business_id, rep_id, closing_date, status, totals, note,
      submitted_at, client_op_id, client_created_at)
    values (
      p_business_id, v_uid, p_closing_date, 'submitted', v_summary,
      v_note, now(), p_client_op_id, p_client_created_at)
    returning * into v_closing;
  end if;
  v_closing := public.ohda_apply_closing_summary(v_closing.id, v_summary);

  return jsonb_build_object(
    'closing', to_jsonb(v_closing), 'summary', v_summary,
    'already_existed', false);
end;
$$;

create or replace function public.manager_approve_closing(
  p_closing_id uuid,
  p_approve boolean,
  p_note text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_closing public.day_closings;
  v_summary jsonb;
  v_note text := public.ohda_clean_note(p_note);
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_closing_id is null or p_approve is null then
    raise exception 'حدد التقفيل واعتماد أو إرجاع'
      using errcode = '22023', hint = 'invalid_decision';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);

  select dc.* into v_closing from public.day_closings dc
   where dc.id = p_closing_id
  for update;
  if not found or not public.is_supplier(v_closing.business_id) then
    raise exception 'التقفيل مش موجود'
      using errcode = 'P0002', hint = 'closing_not_found';
  end if;

  if v_closing.status = 'approved' and p_approve then
    return jsonb_build_object(
      'closing', to_jsonb(v_closing), 'summary', v_closing.totals,
      'already_existed', true);
  end if;
  if v_closing.status = 'returned' and not p_approve then
    return jsonb_build_object(
      'closing', to_jsonb(v_closing), 'summary', v_closing.totals,
      'already_existed', true);
  end if;
  if v_closing.status <> 'submitted' then
    raise exception 'التقفيل ده مش مستني مراجعة (المندوب يعيد الإرسال الأول)'
      using errcode = 'P0001', hint = 'closing_not_submitted';
  end if;
  if not p_approve and v_note is null then
    raise exception 'اكتب سبب إرجاع التقفيل'
      using errcode = '22023', hint = 'return_reason_required';
  end if;

  if p_approve then
    -- freeze the server truth at approval time
    v_summary := public.ohda_closing_summary(
      v_closing.business_id, v_closing.rep_id, v_closing.closing_date);
    v_closing := public.ohda_apply_closing_summary(
      v_closing.id, v_summary);
  end if;

  update public.day_closings
     set status = case when p_approve then 'approved' else 'returned' end,
         needs_reapproval = case when p_approve then false
                                 else needs_reapproval end,
         review_note = v_note, reviewed_at = now(), reviewed_by = v_uid,
         reviewed_client_created_at = p_client_created_at,
         updated_at = now()
   where id = p_closing_id
  returning * into v_closing;

  perform public.ohda_write_audit(
    case when p_approve then 'closing_approved' else 'closing_returned' end,
    'day_closing', v_closing.id::text, v_closing.business_id,
    jsonb_build_object(
      'rep_id', v_closing.rep_id,
      'closing_date', v_closing.closing_date,
      'net_cash_due_piasters', v_closing.net_cash_due_piasters,
      'gross_cash_piasters', v_closing.gross_cash_piasters,
      'expenses_piasters', v_closing.expenses_piasters));

  return jsonb_build_object(
    'closing', to_jsonb(v_closing), 'summary', v_closing.totals,
    'already_existed', false);
end;
$$;

-- Legacy name kept as a thin wrapper over manager_approve_closing.
create or replace function public.review_day_closing(
  p_closing_id uuid, p_approve boolean, p_note text default null)
returns public.day_closings
language plpgsql security definer set search_path = '' as $$
declare
  v_result jsonb;
  v_closing public.day_closings;
begin
  v_result := public.manager_approve_closing(p_closing_id, p_approve, p_note);
  select dc.* into v_closing from public.day_closings dc
   where dc.id = p_closing_id;
  return v_closing;
end;
$$;

-- ----------------------------------------------------------------------------
-- 16) Invite codes: manager creates (48h, one-time), rep redeems.
-- The plaintext code is returned once; only its SHA-256 hash is stored.
-- ----------------------------------------------------------------------------

create or replace function public.ohda_invite_code_hash(p_code text)
returns text language sql immutable set search_path = '' as $$
  select encode(
    sha256(convert_to(
      upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g')),
      'UTF8')), 'hex');
$$;

create or replace function public.manager_create_invite_code(
  p_business_id uuid,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_code text;
  v_invite public.rep_invite_codes;
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_attempt integer := 0;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_business_id is null or not public.is_supplier(p_business_id) then
    raise exception 'إنشاء كود الدعوة لمدير النشاط بس'
      using errcode = '42501', hint = 'manager_only';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);

  loop
    v_attempt := v_attempt + 1;
    select string_agg(
             substr(v_alphabet,
                    (('x' || substr(md5(gen_random_uuid()::text),
                                    g * 2 - 1, 2))::bit(8)::integer % 31) + 1,
                    1), '')
      into v_code
      from generate_series(1, 16) as g;
    begin
      insert into public.rep_invite_codes (
        business_id, code_hash, created_by, expires_at, client_created_at)
      values (
        p_business_id, public.ohda_invite_code_hash(v_code), v_uid,
        now() + interval '48 hours', p_client_created_at)
      returning * into v_invite;
      exit;
    exception when unique_violation then
      if v_attempt >= 20 then
        raise exception 'تعذر إنشاء كود دعوة، حاول تاني'
          using errcode = 'P0001', hint = 'invite_code_generation_failed';
      end if;
    end;
  end loop;

  perform public.ohda_write_audit(
    'manager_create_invite_code', 'rep_invite_code', v_invite.id::text,
    p_business_id,
    jsonb_build_object('expires_at', v_invite.expires_at));

  return jsonb_build_object(
    'invite_code', v_code,
    'invite_id', v_invite.id,
    'business_id', p_business_id,
    'manager_id', v_uid,
    'expires_at', v_invite.expires_at);
end;
$$;

create or replace function public.redeem_invite_code(
  p_code text,
  p_display_name text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_invite public.rep_invite_codes;
  v_business public.businesses;
  v_member public.business_members;
  v_name text := nullif(btrim(coalesce(p_display_name, '')), '');
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  if char_length(upper(regexp_replace(
       coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'))) < 8 then
    raise exception 'كود الدعوة غير صحيح'
      using errcode = '22023', hint = 'invalid_invite_code';
  end if;

  select i.* into v_invite from public.rep_invite_codes i
   where i.code_hash = public.ohda_invite_code_hash(p_code)
  for update;
  if not found then
    raise exception 'كود الدعوة غير صحيح'
      using errcode = '22023', hint = 'invalid_invite_code';
  end if;

  select b.* into v_business from public.businesses b
   where b.id = v_invite.business_id;
  select bm.* into v_member from public.business_members bm
   where bm.business_id = v_invite.business_id and bm.user_id = v_uid;

  if v_invite.used_by is not null then
    if v_invite.used_by = v_uid
       and v_member.user_id is not null and v_member.active
       and v_business.active then
      return jsonb_build_object(
        'business_id', v_business.id, 'name', v_business.name,
        'manager_id', v_invite.created_by, 'role', v_member.role,
        'already_member', true);
    end if;
    raise exception 'كود الدعوة ده اتستخدم خلاص'
      using errcode = 'P0001', hint = 'invite_code_used';
  end if;
  if v_invite.expires_at <= now() then
    raise exception 'كود الدعوة ده انتهى (صلاحيته 48 ساعة)'
      using errcode = 'P0001', hint = 'invite_code_expired';
  end if;
  if not v_business.active then
    raise exception 'النشاط ده موقوف حاليًا، كلم الإدارة'
      using errcode = '42501', hint = 'business_inactive';
  end if;
  if v_member.user_id is not null then
    if not v_member.active then
      raise exception 'عضويتك موقوفة، كلم المدير'
        using errcode = '42501', hint = 'membership_inactive';
    end if;
    raise exception 'إنت عضو في النشاط ده خلاص'
      using errcode = 'P0001', hint = 'already_member';
  end if;

  if v_name is null then
    select nullif(btrim(coalesce(p.display_name, '')), '') into v_name
    from public.profiles p where p.id = v_uid;
  end if;

  insert into public.business_members (
    business_id, user_id, role, display_name, active)
  values (v_invite.business_id, v_uid, 'rep', v_name, true);

  update public.rep_invite_codes
     set used_by = v_uid, used_at = now()
   where id = v_invite.id;

  insert into public.profiles (id, display_name)
  values (v_uid, v_name)
  on conflict (id) do update
    set display_name = coalesce(public.profiles.display_name,
                                excluded.display_name),
        updated_at = now();

  perform public.ohda_write_audit(
    'redeem_invite_code', 'rep_invite_code', v_invite.id::text,
    v_invite.business_id,
    jsonb_build_object('manager_id', v_invite.created_by));

  return jsonb_build_object(
    'business_id', v_business.id, 'name', v_business.name,
    'manager_id', v_invite.created_by, 'role', 'rep',
    'already_member', false);
end;
$$;

-- The permanent businesses.invite_code join is closed: the same call
-- shape now redeems a one-time 48-hour code.
create or replace function public.join_business(
  p_invite_code text, p_display_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  return public.redeem_invite_code(p_invite_code, p_display_name, null);
end;
$$;

-- ----------------------------------------------------------------------------
-- 17) Device tokens (own tokens only; sending stays external)
-- ----------------------------------------------------------------------------

create or replace function public.register_device_token(
  p_business_id uuid,
  p_token text,
  p_platform text default 'android',
  p_app_version text default null,
  p_client_created_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_token public.device_tokens;
  v_platform text := coalesce(
    nullif(btrim(coalesce(p_platform, '')), ''), 'android');
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_token is null
     or char_length(btrim(p_token)) not between 10 and 4096 then
    raise exception 'توكن الجهاز غير صحيح'
      using errcode = '22023', hint = 'invalid_device_token';
  end if;
  if v_platform not in ('android', 'ios', 'web', 'other') then
    raise exception 'منصة غير صحيحة'
      using errcode = '22023', hint = 'invalid_platform';
  end if;
  perform public.ohda_check_client_time(p_client_created_at);
  if p_business_id is not null
     and not (public.is_member(p_business_id)
              or public.ohda_is_manager_or_super(p_business_id)) then
    raise exception 'مش عضو نشط في النشاط ده'
      using errcode = '42501', hint = 'not_authorized';
  end if;

  insert into public.device_tokens (
    user_id, business_id, token, platform, app_version, active,
    last_seen_at, client_created_at)
  values (
    v_uid, p_business_id, btrim(p_token), v_platform,
    nullif(btrim(coalesce(p_app_version, '')), ''), true, now(),
    p_client_created_at)
  on conflict (token) do update
    set user_id = excluded.user_id,
        business_id = excluded.business_id,
        platform = excluded.platform,
        app_version = excluded.app_version,
        active = true,
        last_seen_at = now(),
        client_created_at = excluded.client_created_at,
        updated_at = now()
  returning * into v_token;

  return jsonb_build_object('device_token', to_jsonb(v_token));
end;
$$;

create or replace function public.unregister_device_token(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_count integer;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  update public.device_tokens
     set active = false, updated_at = now()
   where token = btrim(coalesce(p_token, '')) and user_id = v_uid;
  get diagnostics v_count = row_count;
  return jsonb_build_object('unregistered', v_count > 0);
end;
$$;

-- ----------------------------------------------------------------------------
-- 18) Car balance reads (pieces). get_car_balance keeps its legacy return
-- shape (balance is whole pieces, sale_price deprecated null);
-- get_car_balance_pieces is the explicit new shape.
-- ----------------------------------------------------------------------------

create or replace function public.get_car_balance(
  p_business_id uuid, p_rep_id uuid default null)
returns table (
  product_id uuid, product_name text, unit text, sale_price numeric,
  active boolean, balance numeric)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_rep uuid := coalesce(p_rep_id, auth.uid());
begin
  if v_uid is null or not public.is_member(p_business_id) then
    raise exception 'مش عضو في النشاط ده'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if v_rep <> v_uid and not public.is_supplier(p_business_id) then
    raise exception 'تقدر تشوف رصيد عربيتك بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if not exists (
    select 1 from public.business_members bm
    where bm.business_id = p_business_id and bm.user_id = v_rep
      and bm.role = 'rep') then
    raise exception 'المندوب مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'rep_not_found';
  end if;
  return query
    select p.id, p.name, p.unit, null::numeric, p.active,
           public.ohda_balance_pieces(
             p_business_id, v_rep, p.id)::numeric
    from public.products p
    where p.business_id = p_business_id
    order by p.active desc, p.name;
end;
$$;

create or replace function public.get_car_balance_pieces(
  p_business_id uuid, p_rep_id uuid default null)
returns table (
  product_id uuid, product_name text, active boolean,
  balance_pieces bigint)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_rep uuid := coalesce(p_rep_id, auth.uid());
begin
  if v_uid is null or not public.is_member(p_business_id) then
    raise exception 'مش عضو في النشاط ده'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if v_rep <> v_uid and not public.is_supplier(p_business_id) then
    raise exception 'تقدر تشوف رصيد عربيتك بس'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  return query
    select p.id, p.name, p.active,
           public.ohda_balance_pieces(p_business_id, v_rep, p.id)
    from public.products p
    where p.business_id = p_business_id
    order by p.active desc, p.name;
end;
$$;

-- Balance view keeps the exact legacy column shape so re-running init
-- can replace it; balance is whole pieces, sale_price deprecated null.
create or replace view public.rep_stock_balances
with (security_invoker = true) as
select
  bm.business_id,
  bm.user_id       as rep_id,
  bm.display_name  as rep_name,
  p.id             as product_id,
  p.name           as product_name,
  p.unit,
  null::numeric(14, 2) as sale_price,
  p.active         as product_active,
  coalesce(loaded.qty, 0) + coalesce(moved.qty, 0) as balance
from public.business_members bm
join public.products p
  on p.business_id = bm.business_id
left join lateral (
  select sum(li.quantity) as qty
  from public.loads l
  join public.load_items li on li.load_id = l.id
  where l.business_id = bm.business_id
    and l.rep_id = bm.user_id
    and l.status = 'confirmed'
    and li.product_id = p.id
) loaded on true
left join lateral (
  select sum(case m.type
           when 'sale'            then -m.quantity
           when 'customer_return' then  m.quantity
           when 'supplier_return' then -m.quantity
           when 'damaged'         then -m.quantity
           when 'collection'      then  0
           when 'adjustment'      then  m.quantity
           when 'reversal'        then  m.quantity
           else 0 end) as qty
  from public.movements m
  where m.business_id = bm.business_id
    and m.rep_id = bm.user_id
    and m.product_id = p.id
) moved on true
where bm.role = 'rep'
  and (public.is_supplier(bm.business_id) or bm.user_id = auth.uid());

-- ----------------------------------------------------------------------------
-- 19) Row Level Security. Suspended member/business loses operational
-- read/write because is_member/is_supplier/is_rep require active member
-- + active business, and super operational writes require active business.
-- ----------------------------------------------------------------------------

alter table public.product_units        enable row level security;
alter table public.customers            enable row level security;
alter table public.customer_ledger      enable row level security;
alter table public.orders               enable row level security;
alter table public.order_items          enable row level security;
alter table public.order_revisions      enable row level security;
alter table public.delivery_orders      enable row level security;
alter table public.delivery_order_items enable row level security;
alter table public.expenses             enable row level security;
alter table public.stock_alerts         enable row level security;
alter table public.route_visits         enable row level security;
alter table public.rep_invite_codes     enable row level security;
alter table public.device_tokens        enable row level security;
alter table public.notification_events  enable row level security;

-- products: members + super read; super only writes (guard enforces too)
drop policy if exists ohda_products_select on public.products;
create policy ohda_products_select on public.products
  for select to authenticated
  using (public.is_member(business_id) or public.is_super_admin());
drop policy if exists ohda_products_insert on public.products;
create policy ohda_products_insert on public.products
  for insert to authenticated
  with check (public.is_super_admin()
              and public.ohda_business_active(business_id)
              and created_by = auth.uid());
drop policy if exists ohda_products_update on public.products;
create policy ohda_products_update on public.products
  for update to authenticated
  using (public.is_super_admin()
         and public.ohda_business_active(business_id))
  with check (public.is_super_admin()
              and public.ohda_business_active(business_id));
drop policy if exists ohda_products_delete on public.products;
create policy ohda_products_delete on public.products
  for delete to authenticated
  using (public.is_super_admin()
         and public.ohda_business_active(business_id));

-- product_units: members + super read; manager/super write price/conversion
drop policy if exists ohda_product_units_select on public.product_units;
create policy ohda_product_units_select on public.product_units
  for select to authenticated
  using (public.is_member(business_id) or public.is_super_admin());
drop policy if exists ohda_product_units_insert on public.product_units;
create policy ohda_product_units_insert on public.product_units
  for insert to authenticated
  with check (public.ohda_is_manager_or_super(business_id));
drop policy if exists ohda_product_units_update on public.product_units;
create policy ohda_product_units_update on public.product_units
  for update to authenticated
  using (public.ohda_is_manager_or_super(business_id))
  with check (public.ohda_is_manager_or_super(business_id));
drop policy if exists ohda_product_units_delete on public.product_units;
create policy ohda_product_units_delete on public.product_units
  for delete to authenticated
  using (public.ohda_is_manager_or_super(business_id));

-- customers: rep only his assigned; manager/super all. Creation RPC only.
drop policy if exists ohda_customers_select on public.customers;
create policy ohda_customers_select on public.customers
  for select to authenticated
  using (public.ohda_can_read_manager_or_super(business_id)
         or (assigned_rep_id = auth.uid()
             and public.is_rep(business_id, auth.uid())));
drop policy if exists ohda_customers_insert on public.customers;
drop policy if exists ohda_customers_update on public.customers;
create policy ohda_customers_update on public.customers
  for update to authenticated
  using (public.ohda_is_manager_or_super(business_id)
         or (assigned_rep_id = auth.uid()
             and public.is_rep(business_id, auth.uid())))
  with check (public.ohda_is_manager_or_super(business_id)
              or (assigned_rep_id = auth.uid()
                  and public.is_rep(business_id, auth.uid())));

-- customer_ledger: manager/super read ONLY, no direct writes for anyone
drop policy if exists ohda_customer_ledger_select on public.customer_ledger;
create policy ohda_customer_ledger_select on public.customer_ledger
  for select to authenticated
  using (public.ohda_can_read_manager_or_super(business_id));

-- orders: manager all, rep his own; writes via RPCs only
drop policy if exists ohda_orders_select on public.orders;
create policy ohda_orders_select on public.orders
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));
drop policy if exists ohda_order_items_select on public.order_items;
create policy ohda_order_items_select on public.order_items
  for select to authenticated
  using (exists (
    select 1 from public.orders o
    where o.id = order_id
      and (public.is_supplier(o.business_id)
           or (o.rep_id = auth.uid() and public.is_member(o.business_id)))));

-- order revisions: manager/super all, rep his own invoices' history;
-- writes via edit_customer_order only
drop policy if exists ohda_order_revisions_select on public.order_revisions;
create policy ohda_order_revisions_select on public.order_revisions
  for select to authenticated
  using (public.ohda_can_read_manager_or_super(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));

-- delivery orders: manager/super all, assigned rep his; direct update is
-- manager/super cancelling a pending order (guard enforces)
drop policy if exists ohda_delivery_orders_select on public.delivery_orders;
create policy ohda_delivery_orders_select on public.delivery_orders
  for select to authenticated
  using (public.ohda_can_read_manager_or_super(business_id)
         or (assigned_rep_id = auth.uid()
             and public.is_member(business_id)));
drop policy if exists ohda_delivery_orders_update on public.delivery_orders;
create policy ohda_delivery_orders_update on public.delivery_orders
  for update to authenticated
  using (public.ohda_is_manager_or_super(business_id))
  with check (public.ohda_is_manager_or_super(business_id));
drop policy if exists ohda_delivery_order_items_select
  on public.delivery_order_items;
create policy ohda_delivery_order_items_select on public.delivery_order_items
  for select to authenticated
  using (exists (
    select 1 from public.delivery_orders d
    where d.id = delivery_order_id
      and (public.ohda_can_read_manager_or_super(d.business_id)
           or (d.assigned_rep_id = auth.uid()
               and public.is_member(d.business_id)))));

-- expenses / stock alerts / route visits: manager all, rep his own
drop policy if exists ohda_expenses_select on public.expenses;
create policy ohda_expenses_select on public.expenses
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));
drop policy if exists ohda_expenses_update on public.expenses;
create policy ohda_expenses_update on public.expenses
  for update to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)))
  with check (public.is_supplier(business_id)
              or (rep_id = auth.uid() and public.is_member(business_id)));

drop policy if exists ohda_stock_alerts_select on public.stock_alerts;
create policy ohda_stock_alerts_select on public.stock_alerts
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));
drop policy if exists ohda_stock_alerts_update on public.stock_alerts;
create policy ohda_stock_alerts_update on public.stock_alerts
  for update to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)))
  with check (public.is_supplier(business_id)
              or (rep_id = auth.uid() and public.is_member(business_id)));

drop policy if exists ohda_route_visits_select on public.route_visits;
create policy ohda_route_visits_select on public.route_visits
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));

-- invite codes: manager sees his business's codes (hash only); RPC writes
drop policy if exists ohda_rep_invite_codes_select on public.rep_invite_codes;
create policy ohda_rep_invite_codes_select on public.rep_invite_codes
  for select to authenticated
  using (public.is_supplier(business_id));

-- loads: manager all, rep his own. Issue via manager_issue_custody,
-- confirm via confirm_load; direct update only manager cancelling a
-- pending load (guard enforces). No direct insert.
drop policy if exists ohda_loads_select on public.loads;
create policy ohda_loads_select on public.loads
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));
drop policy if exists ohda_loads_insert on public.loads;
drop policy if exists ohda_loads_update on public.loads;
create policy ohda_loads_update on public.loads
  for update to authenticated
  using (public.is_supplier(business_id) and status = 'pending')
  with check (public.is_supplier(business_id)
              and status in ('pending', 'cancelled'));

drop policy if exists ohda_load_items_select on public.load_items;
create policy ohda_load_items_select on public.load_items
  for select to authenticated
  using (exists (
    select 1 from public.loads l
    where l.id = load_id
      and (public.is_supplier(l.business_id)
           or (l.rep_id = auth.uid() and public.is_member(l.business_id)))));
drop policy if exists ohda_load_items_insert on public.load_items;
drop policy if exists ohda_load_items_update on public.load_items;
drop policy if exists ohda_load_items_delete on public.load_items;

-- movements / day closings: manager all, rep his own; RPC writes only
drop policy if exists ohda_movements_select on public.movements;
create policy ohda_movements_select on public.movements
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));

drop policy if exists ohda_day_closings_select on public.day_closings;
create policy ohda_day_closings_select on public.day_closings
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));

-- notifications: own tokens, own notifications only
drop policy if exists ohda_device_tokens_select on public.device_tokens;
create policy ohda_device_tokens_select on public.device_tokens
  for select to authenticated using (user_id = auth.uid());
drop policy if exists ohda_device_tokens_insert on public.device_tokens;
create policy ohda_device_tokens_insert on public.device_tokens
  for insert to authenticated
  with check (user_id = auth.uid()
              and (business_id is null or public.is_member(business_id)
                   or public.ohda_is_manager_or_super(business_id)));
drop policy if exists ohda_device_tokens_update on public.device_tokens;
create policy ohda_device_tokens_update on public.device_tokens
  for update to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid()
              and (business_id is null or public.is_member(business_id)
                   or public.ohda_is_manager_or_super(business_id)));
drop policy if exists ohda_device_tokens_delete on public.device_tokens;
create policy ohda_device_tokens_delete on public.device_tokens
  for delete to authenticated using (user_id = auth.uid());

drop policy if exists ohda_notification_events_select
  on public.notification_events;
create policy ohda_notification_events_select on public.notification_events
  for select to authenticated using (recipient_user_id = auth.uid());

-- ----------------------------------------------------------------------------
-- 20) Realtime (idempotent)
-- ----------------------------------------------------------------------------

alter table public.delivery_orders      replica identity full;
alter table public.delivery_order_items replica identity full;
alter table public.customers            replica identity full;
alter table public.orders               replica identity full;
alter table public.order_revisions      replica identity full;
alter table public.stock_alerts         replica identity full;
alter table public.notification_events  replica identity full;

do $$
declare
  t text;
begin
  if exists (select 1 from pg_publication
             where pubname = 'supabase_realtime') then
    foreach t in array array[
      'delivery_orders', 'delivery_order_items', 'customers', 'orders',
      'order_revisions', 'stock_alerts', 'notification_events'
    ] loop
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = t
      ) then
        execute format(
          'alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- 21) Grants (RLS is the real gate; anon gets nothing operational)
-- ----------------------------------------------------------------------------

revoke all on public.product_units, public.customers,
              public.customer_ledger, public.orders, public.order_items,
              public.order_revisions,
              public.delivery_orders, public.delivery_order_items,
              public.expenses, public.stock_alerts, public.route_visits,
              public.rep_invite_codes, public.device_tokens,
              public.notification_events
  from public, anon, authenticated;

grant select, insert, update, delete on public.product_units to authenticated;
grant select, update on public.customers to authenticated;
grant select on public.customer_ledger to authenticated;
grant select on public.orders to authenticated;
grant select on public.order_items to authenticated;
grant select on public.order_revisions to authenticated;
grant select, update on public.delivery_orders to authenticated;
grant select on public.delivery_order_items to authenticated;
grant select, update on public.expenses to authenticated;
grant select, update on public.stock_alerts to authenticated;
grant select on public.route_visits to authenticated;
grant select on public.rep_invite_codes to authenticated;
grant select, insert, update, delete on public.device_tokens to authenticated;
grant select on public.notification_events to authenticated;
grant select, insert, update, delete on public.products to authenticated;
grant select, update on public.loads to authenticated;
grant select on public.load_items to authenticated;
grant select on public.movements to authenticated;
grant select on public.day_closings to authenticated;
grant select on public.rep_stock_balances to authenticated;

revoke execute on function
  public.ohda_is_manager_or_super(uuid),
  public.ohda_can_read_manager_or_super(uuid),
  public.ohda_business_active(uuid),
  public.ohda_cairo_date(timestamptz),
  public.ohda_clean_note(text),
  public.ohda_check_client_time(timestamptz),
  public.ohda_assert_day_open(uuid, uuid, date),
  public.ohda_balance_pieces(uuid, uuid, uuid),
  public.ohda_validate_payment(text, bigint, bigint, text),
  public.ohda_parse_sale_items(uuid, jsonb),
  public.ohda_order_json(uuid),
  public.ohda_delivery_json(uuid),
  public.ohda_notify(uuid, uuid, text, text, text, jsonb, text),
  public.ohda_notify_managers(uuid, text, text, text, jsonb, text),
  public.ohda_closing_summary(uuid, uuid, date),
  public.ohda_apply_closing_summary(uuid, jsonb),
  public.ohda_invite_code_hash(text),
  public.ohda_set_debt_override(),
  public.ohda_set_field_rpc(),
  public.ohda_set_order_edit(),
  public.ohda_seed_product_base_unit(),
  public.ohda_audit_product_unit(),
  public.guard_product_change(),
  public.guard_product_unit_change(),
  public.guard_customer_change(),
  public.guard_order_change(),
  public.guard_order_item_change(),
  public.guard_delivery_order_change(),
  public.guard_expense_change(),
  public.guard_stock_alert_change(),
  public.guard_field_immutable(),
  public.ohda_notify_delivery_new(),
  public.ohda_notify_delivery_cancelled(),
  public.ohda_notify_custody_issued(),
  public.ohda_notify_closing_reviewed(),
  public.ohda_notify_stock_alert(),
  public.super_create_product(uuid, text, text, text, text, bigint,
                              timestamptz),
  public.upsert_product_unit(uuid, uuid, text, text, bigint, integer,
                             numeric, boolean, timestamptz),
  public.create_customer(uuid, uuid, text, text, text, text, numeric,
                         numeric, integer, bigint, uuid, timestamptz, text),
  public.manager_issue_custody(uuid, uuid, uuid, jsonb, text, timestamptz),
  public.confirm_load(uuid, timestamptz),
  public.create_customer_order(uuid, uuid, uuid, jsonb, text, bigint, text,
                               bigint, text, timestamptz),
  public.cancel_customer_order(uuid, uuid, text, timestamptz),
  public.edit_customer_order(uuid, uuid, jsonb, text, bigint, text,
                             bigint, text, timestamptz),
  public.collect_customer_debt(uuid, uuid, uuid, bigint, text, text,
                               timestamptz),
  public.record_no_purchase(uuid, uuid, uuid, text, text, timestamptz),
  public.create_delivery_order(uuid, uuid, uuid, uuid, jsonb, text,
                               timestamptz),
  public.deliver_delivery_order(uuid, uuid, text, bigint, text, text,
                                timestamptz),
  public.submit_expense(uuid, uuid, text, bigint, text, text, date,
                        timestamptz),
  public.create_stock_alert(uuid, uuid, uuid, text, integer, text,
                            timestamptz),
  public.adjust_customer_debt(uuid, uuid, bigint, text, timestamptz),
  public.record_movement(uuid, uuid, uuid, text, integer, bigint, bigint,
                         text, text, text, uuid, timestamptz),
  public.reverse_movement(uuid, text, timestamptz),
  public.submit_day_closing(uuid, uuid, date, text, timestamptz),
  public.manager_approve_closing(uuid, boolean, text, timestamptz),
  public.review_day_closing(uuid, boolean, text),
  public.manager_create_invite_code(uuid, timestamptz),
  public.redeem_invite_code(text, text, timestamptz),
  public.join_business(text, text),
  public.register_device_token(uuid, text, text, text, timestamptz),
  public.unregister_device_token(text),
  public.get_car_balance(uuid, uuid),
  public.get_car_balance_pieces(uuid, uuid)
from public, anon, authenticated;

-- Role checks used inside RLS policies evaluate as the querying user.
grant execute on function
  public.ohda_is_manager_or_super(uuid),
  public.ohda_can_read_manager_or_super(uuid),
  public.ohda_business_active(uuid),
  public.super_create_product(uuid, text, text, text, text, bigint,
                              timestamptz),
  public.upsert_product_unit(uuid, uuid, text, text, bigint, integer,
                             numeric, boolean, timestamptz),
  public.create_customer(uuid, uuid, text, text, text, text, numeric,
                         numeric, integer, bigint, uuid, timestamptz, text),
  public.manager_issue_custody(uuid, uuid, uuid, jsonb, text, timestamptz),
  public.confirm_load(uuid, timestamptz),
  public.create_customer_order(uuid, uuid, uuid, jsonb, text, bigint, text,
                               bigint, text, timestamptz),
  public.cancel_customer_order(uuid, uuid, text, timestamptz),
  public.edit_customer_order(uuid, uuid, jsonb, text, bigint, text,
                             bigint, text, timestamptz),
  public.collect_customer_debt(uuid, uuid, uuid, bigint, text, text,
                               timestamptz),
  public.record_no_purchase(uuid, uuid, uuid, text, text, timestamptz),
  public.create_delivery_order(uuid, uuid, uuid, uuid, jsonb, text,
                               timestamptz),
  public.deliver_delivery_order(uuid, uuid, text, bigint, text, text,
                                timestamptz),
  public.submit_expense(uuid, uuid, text, bigint, text, text, date,
                        timestamptz),
  public.create_stock_alert(uuid, uuid, uuid, text, integer, text,
                            timestamptz),
  public.adjust_customer_debt(uuid, uuid, bigint, text, timestamptz),
  public.record_movement(uuid, uuid, uuid, text, integer, bigint, bigint,
                         text, text, text, uuid, timestamptz),
  public.reverse_movement(uuid, text, timestamptz),
  public.submit_day_closing(uuid, uuid, date, text, timestamptz),
  public.manager_approve_closing(uuid, boolean, text, timestamptz),
  public.review_day_closing(uuid, boolean, text),
  public.manager_create_invite_code(uuid, timestamptz),
  public.redeem_invite_code(text, text, timestamptz),
  public.join_business(text, text),
  public.register_device_token(uuid, text, text, text, timestamptz),
  public.unregister_device_token(text),
  public.get_car_balance(uuid, uuid),
  public.get_car_balance_pieces(uuid, uuid)
to authenticated;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant all on public.product_units, public.customers,
             public.customer_ledger, public.orders, public.order_items,
             public.order_revisions,
             public.delivery_orders, public.delivery_order_items,
             public.expenses, public.stock_alerts, public.route_visits,
             public.rep_invite_codes, public.device_tokens,
             public.notification_events to service_role';
  end if;
end;
$$;

comment on table public.product_units is
  'Selling units per product: piece conversion 1, dozen conversion 12 always, carton conversion = pieces_per_carton (dozens_per_carton optional, pieces = dozens*12 when both present). price_piasters bigint >= 0, set by manager or super admin only. No warehouse: stock is the rep car balance in pieces.';
comment on table public.customers is
  'Shop customers assigned to one rep (assigned_rep_id); a rep sees only his. current_debt_piasters is RPC-maintained only, never negative. Opening balance may be entered by whoever creates the customer and is ledger-audited.';
comment on table public.customer_ledger is
  'Signed customer-debt ledger in piasters: opening_balance/sale/delivery/collection/cancellation/adjustment plus edit_reversal/edit_sale/edit_collection for invoice edits. Manager/super read ONLY; reps can never read it. Immutable evidence with actor + device/server time.';
comment on table public.orders is
  'Rep sale at his assigned customer; id is the client UUID. Car custody deducted in pieces via sale movements. Cancel same Cairo day before closing, by reversal. Edit via edit_customer_order: rep owner within 10 server minutes and day not closed, manager/super any time; revision_number/last_edited_* track the current generation.';
comment on table public.order_revisions is
  'Audited invoice edit history: before/after snapshots, actor + role, mandatory reason, debt before/after and the closing correction caused. Immutable; movements/ledger entries of an edit carry order_revision_id. Manager/super read all, rep his own.';
comment on column public.day_closings.needs_reapproval is
  'True after an invoice edit touched this closing day (correction_reason/by/at/order/revision record who and why) until a manager approves the closing again. An approved closing is reopened to submitted by the edit.';
comment on table public.delivery_orders is
  'Separate shop goods for an assigned rep: delivering NEVER deducts car custody and writes NO stock movement; debt/ledger only.';
comment on table public.expenses is
  'Rep expenses in piasters; id is the client UUID. Day expenses (submitted/approved) deduct from closing gross cash.';
comment on table public.stock_alerts is
  'Rep low-stock alerts in pieces; create_stock_alert refreshes an open alert and notifies managers via the outbox.';
comment on table public.route_visits is
  'Route visit log: purchased (from create_customer_order) or no_purchase with a reason. Immutable, idempotent by client_op_id.';
comment on table public.rep_invite_codes is
  'One-time rep invite codes: SHA-256 hash only, expires 48 hours after creation, redeem links the rep to the manager business once.';
comment on table public.device_tokens is
  'Push device tokens, own rows only. No FCM server key in SQL/repo; sending is an external Edge Function/Worker.';
comment on table public.notification_events is
  'Notification outbox: pending/sent/failed with attempts/sent_at/error, drained later by an Edge Function/Worker with an external secret. Recipient reads only his own.';
comment on column public.products.sale_price is
  'Deprecated and ignored (forced null): prices live in product_units.price_piasters.';
comment on column public.movements.quantity is
  'Integer pieces (signed only for adjustment/reversal). See quantity_pieces mirror.';
comment on column public.movements.total_amount is
  'Bigint piasters, signed only on reversals. See total_amount_piasters mirror.';
comment on column public.load_items.quantity is
  'Integer pieces issued. See quantity_pieces mirror and unit snapshot columns.';
comment on function public.create_customer_order(uuid, uuid, uuid, jsonb, text, bigint, text, bigint, text, timestamptz) is
  'Rep sale at his assigned customer: server-priced from product_units, no discounts, car custody checked/deducted in pieces, debt/ledger updated, idempotent by client UUID.';
comment on function public.cancel_customer_order(uuid, uuid, text, timestamptz) is
  'Cancel a customer order the same Cairo day before closing, by reversing movements and ledger entries; idempotent, never deletes.';
comment on function public.edit_customer_order(uuid, uuid, jsonb, text, bigint, text, bigint, text, timestamptz) is
  'Edit a customer invoice (full replacement, p_note = mandatory reason): rep owner within 10 server minutes and day not submitted/approved, manager/super any time. One transaction: order_revisions before/after, reversal movements/ledger then new ones, superseded items kept, stock pieces/debt/cash-transfer recomputed, no negative stock or debt, collection capped at pre-invoice debt. Closed/approved day: manager/super only, closing flagged needs_reapproval and approved closing reopened to submitted. Idempotent by p_client_op_id.';
comment on function public.collect_customer_debt(uuid, uuid, uuid, bigint, text, text, timestamptz) is
  'Assigned rep collects customer debt in piasters (cash/transfer); refuses amounts above current_debt_piasters. Idempotent by client UUID.';
comment on function public.deliver_delivery_order(uuid, uuid, text, bigint, text, text, timestamptz) is
  'Assigned rep delivers separate shop goods: debt/ledger only, NO car custody deduction, NO stock movement. Idempotent by client UUID.';
comment on function public.manager_issue_custody(uuid, uuid, uuid, jsonb, text, timestamptz) is
  'Manager issues custody (pending load) to a rep in pieces via unit conversions; rep confirms receipt. Idempotent by client UUID.';
comment on function public.manager_create_invite_code(uuid, timestamptz) is
  'Manager creates a one-time rep invite code expiring in 48 hours; plaintext returned once, hash stored.';
comment on function public.redeem_invite_code(text, text, timestamptz) is
  'Redeem a one-time invite code once, linking the rep to the manager business; expired/used codes rejected.';
comment on function public.submit_day_closing(uuid, uuid, date, text, timestamptz) is
  'Server-computed daily closing: cash/transfer/credit, collections, expenses deducted from gross cash, remaining custody in pieces.';
comment on function public.manager_approve_closing(uuid, boolean, text, timestamptz) is
  'Manager approves (freezing the server summary) or returns a submitted closing with a reason.';
