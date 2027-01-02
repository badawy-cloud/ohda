-- ===== 20261224000000_ohda_init.sql =====
-- ============================================================================
-- عهدة (Ohda) — initial schema
-- Supplier loads a sales rep's car; the rep confirms receipt, records
-- sales / returns / damaged / collections, and submits a day closing
-- that the supplier approves or returns.
--
-- Idempotent: safe to run twice (create table/index if not exists,
-- drop policy/trigger if exists before create, create or replace functions).
-- No secrets. Run in the Supabase SQL editor or via `supabase db push`.
--
-- RPC signatures (call these from the app, not direct writes, for anything
-- that must enforce rules):
--   create_business(p_name text, p_display_name text)            -> jsonb
--   join_business(p_invite_code text, p_display_name text)       -> jsonb
--   confirm_load(p_load_id uuid)                                 -> loads
--   record_movement(p_business_id uuid, p_rep_id uuid, p_product_id uuid,
--                   p_movement_type text, p_quantity numeric,
--                   p_unit_price numeric default null,
--                   p_total_amount numeric default null,
--                   p_payment_type text default null,
--                   p_customer_name text default null,
--                   p_note text default null,
--                   p_client_op_id text default null)            -> movements
--   reverse_movement(p_movement_id uuid, p_note text default null)
--                                                                -> movements
--   submit_day_closing(p_business_id uuid, p_closing_date date,
--                      p_totals jsonb default '{}', p_note text default null)
--                                                                -> day_closings
--   review_day_closing(p_closing_id uuid, p_approve boolean,
--                      p_note text default null)                 -> day_closings
--   get_car_balance(p_business_id uuid, p_rep_id uuid default null)
--                                                                -> table
--   view public.rep_stock_balances (security_invoker, RLS applies)
--
-- Movement quantity semantics:
--   sale / customer_return / supplier_return / damaged : quantity > 0
--   collection  : quantity = 0, product_id may be null, total_amount > 0
--   adjustment  : quantity is signed (+ adds stock, - removes stock)
--   reversal    : quantity is the signed stock delta that undoes the
--                 original movement; total_amount is negated. Created only
--                 by reverse_movement(). Movements are never updated/deleted.
-- Car balance per rep/product =
--   confirmed loads - sale + customer_return - supplier_return - damaged
--   + adjustment + reversal
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Tables
-- ----------------------------------------------------------------------------

create table if not exists public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  display_name text check (display_name is null or char_length(btrim(display_name)) between 1 and 80),
  phone        text check (phone is null or char_length(btrim(phone)) between 3 and 32),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table if not exists public.businesses (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(btrim(name)) between 1 and 120),
  owner_id    uuid not null references auth.users (id) on delete restrict,
  invite_code text not null unique check (char_length(invite_code) between 8 and 32),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table if not exists public.business_members (
  business_id  uuid not null references public.businesses (id) on delete cascade,
  user_id      uuid not null references auth.users (id) on delete cascade,
  role         text not null check (role in ('supplier', 'rep')),
  display_name text check (display_name is null or char_length(btrim(display_name)) between 1 and 80),
  active       boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  primary key (business_id, user_id)
);

create table if not exists public.products (
  id          uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses (id) on delete cascade,
  name        text not null check (char_length(btrim(name)) between 1 and 160),
  unit        text not null default 'قطعة' check (char_length(btrim(unit)) between 1 and 40),
  sale_price  numeric(14, 2) check (sale_price is null or sale_price >= 0),
  active      boolean not null default true,
  created_by  uuid references auth.users (id) on delete set null default auth.uid(),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  -- target for composite FKs that keep product + business consistent
  unique (business_id, id)
);

-- (business_id, rep_id) references business_members: a load/movement/closing
-- can only exist for someone who is (or was) a member of that business.
create table if not exists public.loads (
  id           uuid primary key default gen_random_uuid(),
  business_id  uuid not null,
  rep_id       uuid not null,
  created_by   uuid references auth.users (id) on delete set null default auth.uid(),
  status       text not null default 'pending'
               check (status in ('pending', 'confirmed', 'cancelled')),
  note         text check (note is null or char_length(note) <= 1000),
  created_at   timestamptz not null default now(),
  confirmed_at timestamptz,
  unique (business_id, id),
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id) on delete restrict,
  check (status = 'confirmed' or confirmed_at is null)
);

create table if not exists public.load_items (
  id         uuid primary key default gen_random_uuid(),
  load_id    uuid not null references public.loads (id) on delete cascade,
  product_id uuid not null references public.products (id) on delete restrict,
  quantity   numeric(14, 3) not null check (quantity > 0),
  created_at timestamptz not null default now(),
  unique (load_id, product_id)
);

create table if not exists public.movements (
  id            uuid primary key default gen_random_uuid(),
  business_id   uuid not null,
  rep_id        uuid not null,
  product_id    uuid,
  type          text not null check (type in (
                  'sale', 'customer_return', 'supplier_return', 'damaged',
                  'collection', 'adjustment', 'reversal')),
  quantity      numeric(14, 3) not null default 0,
  unit_price    numeric(14, 2) check (unit_price is null or unit_price >= 0),
  total_amount  numeric(14, 2),
  payment_type  text check (payment_type is null or payment_type in ('cash', 'credit')),
  customer_name text check (customer_name is null or char_length(btrim(customer_name)) between 1 and 160),
  note          text check (note is null or char_length(note) <= 1000),
  client_op_id  text unique check (client_op_id is null or char_length(btrim(client_op_id)) between 1 and 128),
  reverses_id   uuid references public.movements (id) on delete restrict,
  created_by    uuid references auth.users (id) on delete set null,
  created_at    timestamptz not null default now(),
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id) on delete restrict,
  -- product must belong to the same business (skipped when product_id is null)
  foreign key (business_id, product_id)
    references public.products (business_id, id) on delete restrict,
  check (type = 'collection' or product_id is not null),
  check ((type = 'reversal') = (reverses_id is not null)),
  check (
    (type = 'collection' and quantity = 0)
    or (type = 'adjustment' and quantity <> 0)
    or (type = 'reversal')
    or (type in ('sale', 'customer_return', 'supplier_return', 'damaged') and quantity > 0)
  ),
  check (type = 'reversal' or total_amount is null or total_amount >= 0)
);

create table if not exists public.day_closings (
  id           uuid primary key default gen_random_uuid(),
  business_id  uuid not null,
  rep_id       uuid not null,
  closing_date date not null,
  status       text not null default 'submitted'
               check (status in ('submitted', 'approved', 'returned')),
  totals       jsonb not null default '{}'::jsonb
               check (jsonb_typeof(totals) = 'object'),
  note         text check (note is null or char_length(note) <= 1000),
  review_note  text check (review_note is null or char_length(review_note) <= 1000),
  submitted_at timestamptz not null default now(),
  reviewed_at  timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (business_id, rep_id, closing_date),
  foreign key (business_id, rep_id)
    references public.business_members (business_id, user_id) on delete restrict
);

-- ----------------------------------------------------------------------------
-- Indexes
-- ----------------------------------------------------------------------------

create index if not exists idx_businesses_owner
  on public.businesses (owner_id);
create index if not exists idx_business_members_user
  on public.business_members (user_id);
create index if not exists idx_business_members_business_role
  on public.business_members (business_id, role) where active;
create index if not exists idx_products_business_active
  on public.products (business_id, active);
create index if not exists idx_loads_business_rep_status
  on public.loads (business_id, rep_id, status);
create index if not exists idx_loads_rep_status
  on public.loads (rep_id, status);
create index if not exists idx_load_items_load
  on public.load_items (load_id);
create index if not exists idx_load_items_product
  on public.load_items (product_id);
create index if not exists idx_movements_business_rep_created
  on public.movements (business_id, rep_id, created_at desc);
create index if not exists idx_movements_business_created
  on public.movements (business_id, created_at desc);
create index if not exists idx_movements_rep_product
  on public.movements (business_id, rep_id, product_id);
-- a movement can be reversed at most once
create unique index if not exists uq_movements_reverses
  on public.movements (reverses_id) where reverses_id is not null;
create index if not exists idx_day_closings_business_status_date
  on public.day_closings (business_id, status, closing_date desc);
create index if not exists idx_day_closings_rep_date
  on public.day_closings (rep_id, closing_date desc);

-- ----------------------------------------------------------------------------
-- Helper functions (security definer, fixed empty search_path, fully qualified)
-- Used by RLS policies, so they must bypass RLS themselves to avoid recursion.
-- ----------------------------------------------------------------------------

create or replace function public.is_member(p_business_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or p_business_id is null then
    return false;
  end if;
  return exists (
    select 1 from public.business_members bm
    where bm.business_id = p_business_id
      and bm.user_id = auth.uid()
      and bm.active
  );
end;
$$;

create or replace function public.is_supplier(p_business_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or p_business_id is null then
    return false;
  end if;
  return exists (
    select 1 from public.business_members bm
    where bm.business_id = p_business_id
      and bm.user_id = auth.uid()
      and bm.role = 'supplier'
      and bm.active
  );
end;
$$;

-- Is p_user_id (default: caller) an active rep of the business?
create or replace function public.is_rep(p_business_id uuid, p_user_id uuid default null)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := coalesce(p_user_id, auth.uid());
begin
  if v_user_id is null or p_business_id is null then
    return false;
  end if;
  return exists (
    select 1 from public.business_members bm
    where bm.business_id = p_business_id
      and bm.user_id = v_user_id
      and bm.role = 'rep'
      and bm.active
  );
end;
$$;

-- Internal: current car balance for one rep/product. NOT granted to
-- authenticated (it would bypass RLS); only definer RPCs / the view call it.
create or replace function public.rep_product_balance(
  p_business_id uuid, p_rep_id uuid, p_product_id uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_loaded numeric;
  v_moved  numeric;
begin
  select coalesce(sum(li.quantity), 0) into v_loaded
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
           else 0 end), 0) into v_moved
  from public.movements m
  where m.business_id = p_business_id
    and m.rep_id = p_rep_id
    and m.product_id = p_product_id;

  return v_loaded + v_moved;
end;
$$;

-- ----------------------------------------------------------------------------
-- Trigger functions
-- ----------------------------------------------------------------------------

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Create a profile row when a user signs up. Never blocks signup.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  begin
    insert into public.profiles (id, display_name, phone)
    values (
      new.id,
      nullif(btrim(coalesce(new.raw_user_meta_data ->> 'display_name',
                            new.raw_user_meta_data ->> 'full_name', '')), ''),
      nullif(btrim(coalesce(new.phone, '')), '')
    )
    on conflict (id) do nothing;
  exception when others then
    -- profile creation must never break auth signup; RPCs upsert it later
    null;
  end;
  return new;
end;
$$;

create or replace function public.guard_business_update()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id <> old.id or new.owner_id <> old.owner_id then
    raise exception 'business id/owner cannot be changed'
      using errcode = '42501', hint = 'immutable_business_owner';
  end if;
  return new;
end;
$$;

create or replace function public.guard_member_change()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_is_owner boolean;
  v_suppliers integer;
begin
  select exists (
    select 1 from public.businesses b
    where b.id = old.business_id and b.owner_id = old.user_id
  ) into v_is_owner;

  if tg_op = 'DELETE' then
    if v_is_owner then
      raise exception 'the business owner cannot be removed'
        using errcode = '42501', hint = 'owner_cannot_be_removed';
    end if;
    return old;
  end if;

  if new.business_id <> old.business_id or new.user_id <> old.user_id then
    raise exception 'membership identity cannot be changed'
      using errcode = '42501', hint = 'immutable_membership';
  end if;

  if v_is_owner and (new.role <> 'supplier' or not new.active) then
    raise exception 'the business owner must stay an active supplier'
      using errcode = '42501', hint = 'owner_must_stay_supplier';
  end if;

  if old.role = 'supplier' and old.active
     and (new.role <> 'supplier' or not new.active) then
    select count(*) into v_suppliers
    from public.business_members bm
    where bm.business_id = old.business_id
      and bm.role = 'supplier' and bm.active;
    if v_suppliers <= 1 then
      raise exception 'a business must keep at least one active supplier'
        using errcode = '42501', hint = 'last_supplier';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_load_update()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id <> old.id or new.business_id <> old.business_id
     or new.created_at <> old.created_at then
    raise exception 'load identity cannot be changed'
      using errcode = '42501', hint = 'immutable_load';
  end if;
  if old.status <> 'pending' then
    raise exception 'a confirmed/cancelled load cannot be changed'
      using errcode = '42501', hint = 'load_not_pending';
  end if;
  if new.status = 'confirmed' and old.status = 'pending' then
    -- only the rep confirms receipt (service_role has no auth.uid())
    if auth.uid() is not null and auth.uid() <> old.rep_id then
      raise exception 'only the rep can confirm this load'
        using errcode = '42501', hint = 'only_rep_confirms';
    end if;
    new.confirmed_at := coalesce(new.confirmed_at, now());
  elsif new.status <> 'confirmed' then
    new.confirmed_at := null;
  end if;
  return new;
end;
$$;

create or replace function public.guard_load_item()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_load public.loads;
  v_product_business uuid;
begin
  select l.* into v_load
  from public.loads l
  where l.id = coalesce(new.load_id, old.load_id);
  if not found then
    return coalesce(new, old); -- let the FK raise the real error
  end if;
  if v_load.status <> 'pending' then
    raise exception 'items of a confirmed/cancelled load cannot be changed'
      using errcode = '42501', hint = 'load_not_pending';
  end if;
  if tg_op <> 'DELETE' then
    select p.business_id into v_product_business
    from public.products p where p.id = new.product_id;
    if v_product_business is distinct from v_load.business_id then
      raise exception 'product does not belong to the load business'
        using errcode = '23514', hint = 'product_business_mismatch';
    end if;
    return new;
  end if;
  return old;
end;
$$;

create or replace function public.guard_movement_immutable()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'movements are immutable; use reverse_movement'
    using errcode = '42501', hint = 'movement_immutable';
end;
$$;

-- ----------------------------------------------------------------------------
-- Triggers
-- ----------------------------------------------------------------------------

drop trigger if exists trg_profiles_updated_at on public.profiles;
create trigger trg_profiles_updated_at
  before update on public.profiles
  for each row execute function public.set_updated_at();

drop trigger if exists trg_businesses_updated_at on public.businesses;
create trigger trg_businesses_updated_at
  before update on public.businesses
  for each row execute function public.set_updated_at();

drop trigger if exists trg_businesses_guard on public.businesses;
create trigger trg_businesses_guard
  before update on public.businesses
  for each row execute function public.guard_business_update();

drop trigger if exists trg_business_members_updated_at on public.business_members;
create trigger trg_business_members_updated_at
  before update on public.business_members
  for each row execute function public.set_updated_at();

drop trigger if exists trg_business_members_guard on public.business_members;
create trigger trg_business_members_guard
  before update or delete on public.business_members
  for each row execute function public.guard_member_change();

drop trigger if exists trg_products_updated_at on public.products;
create trigger trg_products_updated_at
  before update on public.products
  for each row execute function public.set_updated_at();

drop trigger if exists trg_loads_guard on public.loads;
create trigger trg_loads_guard
  before update on public.loads
  for each row execute function public.guard_load_update();

drop trigger if exists trg_load_items_guard on public.load_items;
create trigger trg_load_items_guard
  before insert or update or delete on public.load_items
  for each row execute function public.guard_load_item();

drop trigger if exists trg_movements_immutable on public.movements;
create trigger trg_movements_immutable
  before update or delete on public.movements
  for each row execute function public.guard_movement_immutable();

drop trigger if exists trg_day_closings_updated_at on public.day_closings;
create trigger trg_day_closings_updated_at
  before update on public.day_closings
  for each row execute function public.set_updated_at();

-- Profile on signup + backfill for existing users (only if auth exists and
-- we are allowed to touch it; otherwise skip with a notice).
do $$
begin
  if to_regclass('auth.users') is not null then
    begin
      execute 'drop trigger if exists ohda_on_auth_user_created on auth.users';
      execute 'create trigger ohda_on_auth_user_created
                 after insert on auth.users
                 for each row execute function public.handle_new_user()';
    exception when insufficient_privilege then
      raise notice 'ohda: cannot create auth.users trigger (insufficient privilege); profiles will be created by RPCs';
    end;
    execute $sql$
      insert into public.profiles (id, display_name, phone)
      select u.id,
             nullif(btrim(coalesce(u.raw_user_meta_data ->> 'display_name',
                                   u.raw_user_meta_data ->> 'full_name', '')), ''),
             nullif(btrim(coalesce(u.phone, '')), '')
      from auth.users u
      on conflict (id) do nothing
    $sql$;
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- Row Level Security
-- Direct writes are allowed only where column-level abuse is impossible.
-- Movements and day closings have NO direct write policies: they go through
-- the RPCs below, which validate balance / role / state.
-- ----------------------------------------------------------------------------

alter table public.profiles         enable row level security;
alter table public.businesses       enable row level security;
alter table public.business_members enable row level security;
alter table public.products         enable row level security;
alter table public.loads            enable row level security;
alter table public.load_items       enable row level security;
alter table public.movements        enable row level security;
alter table public.day_closings      enable row level security;

-- profiles: own row only (member display names live on business_members)
drop policy if exists ohda_profiles_select on public.profiles;
create policy ohda_profiles_select on public.profiles
  for select to authenticated using (id = auth.uid());
drop policy if exists ohda_profiles_insert on public.profiles;
create policy ohda_profiles_insert on public.profiles
  for insert to authenticated with check (id = auth.uid());
drop policy if exists ohda_profiles_update on public.profiles;
create policy ohda_profiles_update on public.profiles
  for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- businesses: members read; supplier edits (name / invite code rotation).
-- Creation only via create_business(); no direct insert/delete.
drop policy if exists ohda_businesses_select on public.businesses;
create policy ohda_businesses_select on public.businesses
  for select to authenticated using (public.is_member(id));
drop policy if exists ohda_businesses_update on public.businesses;
create policy ohda_businesses_update on public.businesses
  for update to authenticated
  using (public.is_supplier(id)) with check (public.is_supplier(id));

-- business_members: members see the roster; supplier manages it.
-- Joining only via join_business() (invite code checked there).
drop policy if exists ohda_members_select on public.business_members;
create policy ohda_members_select on public.business_members
  for select to authenticated using (public.is_member(business_id));
drop policy if exists ohda_members_insert on public.business_members;
create policy ohda_members_insert on public.business_members
  for insert to authenticated with check (public.is_supplier(business_id));
drop policy if exists ohda_members_update on public.business_members;
create policy ohda_members_update on public.business_members
  for update to authenticated
  using (public.is_supplier(business_id))
  with check (public.is_supplier(business_id));
drop policy if exists ohda_members_delete on public.business_members;
create policy ohda_members_delete on public.business_members
  for delete to authenticated using (public.is_supplier(business_id));

-- products: members read; supplier manages.
drop policy if exists ohda_products_select on public.products;
create policy ohda_products_select on public.products
  for select to authenticated using (public.is_member(business_id));
drop policy if exists ohda_products_insert on public.products;
create policy ohda_products_insert on public.products
  for insert to authenticated
  with check (public.is_supplier(business_id) and created_by = auth.uid());
drop policy if exists ohda_products_update on public.products;
create policy ohda_products_update on public.products
  for update to authenticated
  using (public.is_supplier(business_id))
  with check (public.is_supplier(business_id));
drop policy if exists ohda_products_delete on public.products;
create policy ohda_products_delete on public.products
  for delete to authenticated using (public.is_supplier(business_id));

-- loads: supplier sees all in the business; rep sees only his own.
-- Supplier creates (pending only, for an active rep) and may edit/cancel a
-- pending load. Confirmation only via confirm_load() by the rep.
drop policy if exists ohda_loads_select on public.loads;
create policy ohda_loads_select on public.loads
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));
drop policy if exists ohda_loads_insert on public.loads;
create policy ohda_loads_insert on public.loads
  for insert to authenticated
  with check (
    public.is_supplier(business_id)
    and created_by = auth.uid()
    and status = 'pending'
    and confirmed_at is null
    and public.is_rep(business_id, rep_id)
  );
drop policy if exists ohda_loads_update on public.loads;
create policy ohda_loads_update on public.loads
  for update to authenticated
  using (public.is_supplier(business_id) and status = 'pending')
  with check (
    public.is_supplier(business_id)
    and status in ('pending', 'cancelled')
    and confirmed_at is null
    -- cancelling stays possible even if the rep was deactivated meanwhile
    and (status = 'cancelled' or public.is_rep(business_id, rep_id))
  );

-- load_items: visible with their load; supplier edits while load is pending.
drop policy if exists ohda_load_items_select on public.load_items;
create policy ohda_load_items_select on public.load_items
  for select to authenticated
  using (exists (
    select 1 from public.loads l
    where l.id = load_id
      and (public.is_supplier(l.business_id)
           or (l.rep_id = auth.uid() and public.is_member(l.business_id)))
  ));
drop policy if exists ohda_load_items_insert on public.load_items;
create policy ohda_load_items_insert on public.load_items
  for insert to authenticated
  with check (exists (
    select 1 from public.loads l
    where l.id = load_id and l.status = 'pending'
      and public.is_supplier(l.business_id)
  ));
drop policy if exists ohda_load_items_update on public.load_items;
create policy ohda_load_items_update on public.load_items
  for update to authenticated
  using (exists (
    select 1 from public.loads l
    where l.id = load_id and l.status = 'pending'
      and public.is_supplier(l.business_id)
  ))
  with check (exists (
    select 1 from public.loads l
    where l.id = load_id and l.status = 'pending'
      and public.is_supplier(l.business_id)
  ));
drop policy if exists ohda_load_items_delete on public.load_items;
create policy ohda_load_items_delete on public.load_items
  for delete to authenticated
  using (exists (
    select 1 from public.loads l
    where l.id = load_id and l.status = 'pending'
      and public.is_supplier(l.business_id)
  ));

-- movements: supplier sees all in the business; rep sees only his own.
-- No insert/update/delete policies at all (RPC + reversal only).
drop policy if exists ohda_movements_select on public.movements;
create policy ohda_movements_select on public.movements
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));

-- day_closings: supplier sees all; rep sees his own. Writes via RPCs only.
drop policy if exists ohda_day_closings_select on public.day_closings;
create policy ohda_day_closings_select on public.day_closings
  for select to authenticated
  using (public.is_supplier(business_id)
         or (rep_id = auth.uid() and public.is_member(business_id)));

-- ----------------------------------------------------------------------------
-- RPCs (security definer; every one re-checks auth.uid() and role itself)
-- ----------------------------------------------------------------------------

create or replace function public.create_business(p_name text, p_display_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid      uuid := auth.uid();
  v_business public.businesses;
  v_code     text;
  v_attempt  integer := 0;
  -- 31 unambiguous characters (no I, L, O, 0, 1); 12 chars ~= 59 bits
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 120 then
    raise exception 'اسم النشاط مطلوب' using errcode = '22023', hint = 'invalid_name';
  end if;
  if p_display_name is null or char_length(btrim(p_display_name)) not between 1 and 80 then
    raise exception 'اسمك مطلوب' using errcode = '22023', hint = 'invalid_display_name';
  end if;

  loop
    v_attempt := v_attempt + 1;
    select string_agg(
             substr(v_alphabet,
                    (('x' || substr(md5(gen_random_uuid()::text), g * 2 - 1, 2))::bit(8)::integer % 31) + 1,
                    1),
             '')
      into v_code
      from generate_series(1, 12) as g;
    begin
      insert into public.businesses (name, owner_id, invite_code)
      values (btrim(p_name), v_uid, v_code)
      returning * into v_business;
      exit;
    exception when unique_violation then
      if v_attempt >= 20 then
        raise exception 'تعذر إنشاء كود دعوة، حاول تاني'
          using errcode = 'P0001', hint = 'invite_code_generation_failed';
      end if;
    end;
  end loop;

  insert into public.business_members (business_id, user_id, role, display_name, active)
  values (v_business.id, v_uid, 'supplier', btrim(p_display_name), true);

  insert into public.profiles (id, display_name)
  values (v_uid, btrim(p_display_name))
  on conflict (id) do update
    set display_name = excluded.display_name, updated_at = now();

  return jsonb_build_object(
    'business_id', v_business.id,
    'name', v_business.name,
    'invite_code', v_business.invite_code,
    'role', 'supplier'
  );
end;
$$;

create or replace function public.join_business(p_invite_code text, p_display_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid      uuid := auth.uid();
  v_code     text;
  v_business public.businesses;
  v_member   public.business_members;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_display_name is null or char_length(btrim(p_display_name)) not between 1 and 80 then
    raise exception 'اسمك مطلوب' using errcode = '22023', hint = 'invalid_display_name';
  end if;

  -- accept codes typed with spaces/dashes/lowercase
  v_code := upper(regexp_replace(coalesce(p_invite_code, ''), '[^A-Za-z0-9]', '', 'g'));
  if char_length(v_code) < 8 then
    raise exception 'كود الدعوة غير صحيح' using errcode = '22023', hint = 'invalid_invite_code';
  end if;

  select b.* into v_business
  from public.businesses b where b.invite_code = v_code;
  if not found then
    raise exception 'كود الدعوة غير صحيح' using errcode = '22023', hint = 'invalid_invite_code';
  end if;

  select bm.* into v_member
  from public.business_members bm
  where bm.business_id = v_business.id and bm.user_id = v_uid;
  if found then
    if not v_member.active then
      -- a deactivated member cannot sneak back in with the code
      raise exception 'عضويتك موقوفة، كلم المورد'
        using errcode = '42501', hint = 'membership_inactive';
    end if;
    return jsonb_build_object(
      'business_id', v_business.id, 'name', v_business.name,
      'role', v_member.role, 'already_member', true);
  end if;

  begin
    insert into public.business_members (business_id, user_id, role, display_name, active)
    values (v_business.id, v_uid, 'rep', btrim(p_display_name), true);
  exception when unique_violation then
    -- concurrent join of the same user: treat as already a member
    select bm.* into v_member
    from public.business_members bm
    where bm.business_id = v_business.id and bm.user_id = v_uid;
    return jsonb_build_object(
      'business_id', v_business.id, 'name', v_business.name,
      'role', v_member.role, 'already_member', true);
  end;

  insert into public.profiles (id, display_name)
  values (v_uid, btrim(p_display_name))
  on conflict (id) do update
    set display_name = excluded.display_name, updated_at = now();

  return jsonb_build_object(
    'business_id', v_business.id, 'name', v_business.name,
    'role', 'rep', 'already_member', false);
end;
$$;

create or replace function public.confirm_load(p_load_id uuid)
returns public.loads
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := auth.uid();
  v_load public.loads;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;

  select l.* into v_load
  from public.loads l where l.id = p_load_id
  for update;
  -- same error whether it does not exist or is not his load
  if not found or v_load.rep_id <> v_uid then
    raise exception 'التحميلة مش موجودة' using errcode = 'P0002', hint = 'load_not_found';
  end if;
  if v_load.status = 'confirmed' then
    return v_load; -- idempotent retry
  end if;
  if v_load.status = 'cancelled' then
    raise exception 'التحميلة دي ملغية' using errcode = 'P0001', hint = 'load_cancelled';
  end if;
  if not public.is_rep(v_load.business_id, v_uid) then
    raise exception 'عضويتك موقوفة، كلم المورد'
      using errcode = '42501', hint = 'membership_inactive';
  end if;

  update public.loads
     set status = 'confirmed', confirmed_at = now()
   where id = p_load_id
   returning * into v_load;
  return v_load;
end;
$$;

create or replace function public.record_movement(
  p_business_id   uuid,
  p_rep_id        uuid,
  p_product_id    uuid,
  p_movement_type text,
  p_quantity      numeric,
  p_unit_price    numeric default null,
  p_total_amount  numeric default null,
  p_payment_type  text default null,
  p_customer_name text default null,
  p_note          text default null,
  p_client_op_id  text default null
)
returns public.movements
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid        uuid := auth.uid();
  v_existing   public.movements;
  v_product    public.products;
  v_movement   public.movements;
  v_quantity   numeric;
  v_unit_price numeric;
  v_total      numeric;
  v_available  numeric;
  v_needed     numeric;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_client_op_id is null or char_length(btrim(p_client_op_id)) not between 1 and 128 then
    raise exception 'client_op_id مطلوب عشان ما تتكررش الحركة'
      using errcode = '22023', hint = 'client_op_id_required';
  end if;
  -- the rep records his own movements; a supplier may record on his behalf
  -- (created_by keeps who actually entered it)
  if not (public.is_supplier(p_business_id)
          or (v_uid = p_rep_id and public.is_rep(p_business_id, v_uid))) then
    raise exception 'مش مسموح تسجل حركة هنا'
      using errcode = '42501', hint = 'not_authorized';
  end if;

  v_quantity := case when p_movement_type = 'collection' then 0 else p_quantity end;

  -- idempotent retry: same client_op_id + same core payload returns the row
  select m.* into v_existing
  from public.movements m where m.client_op_id = btrim(p_client_op_id);
  if found then
    if v_existing.business_id = p_business_id
       and v_existing.rep_id = p_rep_id
       and v_existing.type = p_movement_type
       and v_existing.product_id is not distinct from p_product_id
       and v_existing.quantity = v_quantity then
      return v_existing;
    end if;
    raise exception 'client_op_id مستخدم في حركة مختلفة'
      using errcode = '23505', hint = 'client_op_id_conflict';
  end if;

  if p_movement_type is null or p_movement_type not in (
       'sale', 'customer_return', 'supplier_return', 'damaged',
       'collection', 'adjustment') then
    raise exception 'نوع حركة غير صحيح (العكس من reverse_movement)'
      using errcode = '22023', hint = 'invalid_movement_type';
  end if;
  if not public.is_rep(p_business_id, p_rep_id) then
    raise exception 'المندوب مش عضو نشط في النشاط'
      using errcode = '42501', hint = 'rep_not_active';
  end if;
  if p_payment_type is not null and p_payment_type not in ('cash', 'credit') then
    raise exception 'طريقة دفع غير صحيحة' using errcode = '22023', hint = 'invalid_payment_type';
  end if;
  if (p_unit_price is not null and p_unit_price < 0)
     or (p_total_amount is not null and p_total_amount < 0) then
    raise exception 'السعر/الإجمالي لا يمكن يكون سالب'
      using errcode = '22023', hint = 'invalid_amount';
  end if;

  if p_movement_type = 'collection' then
    if p_total_amount is null or p_total_amount <= 0 then
      raise exception 'مبلغ التحصيل مطلوب وأكبر من صفر'
        using errcode = '22023', hint = 'collection_amount_required';
    end if;
  elsif p_movement_type = 'adjustment' then
    if p_quantity is null or p_quantity = 0 then
      raise exception 'كمية التسوية لازم تكون غير صفر (موجبة أو سالبة)'
        using errcode = '22023', hint = 'invalid_quantity';
    end if;
  else
    if p_quantity is null or p_quantity <= 0 then
      raise exception 'الكمية لازم تكون أكبر من صفر'
        using errcode = '22023', hint = 'invalid_quantity';
    end if;
  end if;

  if p_product_id is not null then
    select p.* into v_product
    from public.products p
    where p.id = p_product_id and p.business_id = p_business_id;
    if not found then
      raise exception 'المنتج مش موجود في النشاط ده'
        using errcode = 'P0002', hint = 'product_not_found';
    end if;
  elsif p_movement_type <> 'collection' then
    raise exception 'المنتج مطلوب لنوع الحركة ده'
      using errcode = '22023', hint = 'product_required';
  end if;

  if p_movement_type = 'collection' then
    v_unit_price := p_unit_price;
    v_total := p_total_amount;
  else
    v_unit_price := coalesce(p_unit_price, v_product.sale_price);
    v_total := coalesce(p_total_amount,
                        case when v_unit_price is not null
                             then abs(v_quantity) * v_unit_price end);
  end if;

  -- serialize stock-affecting writes per rep/product so two concurrent
  -- sales cannot both pass the balance check
  if p_product_id is not null then
    perform pg_advisory_xact_lock(
      hashtextextended(p_business_id::text || ':' || p_rep_id::text
                       || ':' || p_product_id::text, 0));
  end if;

  if p_movement_type in ('sale', 'supplier_return', 'damaged')
     or (p_movement_type = 'adjustment' and p_quantity < 0) then
    v_needed := case when p_movement_type = 'adjustment'
                     then -p_quantity else p_quantity end;
    v_available := public.rep_product_balance(p_business_id, p_rep_id, p_product_id);
    if v_needed > v_available then
      raise exception 'الكمية أكبر من الرصيد المتاح في العربية'
        using errcode = 'P0001',
              hint = 'insufficient_stock: available=' || v_available::text
                     || ' requested=' || v_needed::text;
    end if;
  end if;

  begin
    insert into public.movements (
      business_id, rep_id, product_id, type, quantity,
      unit_price, total_amount, payment_type, customer_name, note,
      client_op_id, created_by)
    values (
      p_business_id, p_rep_id, p_product_id, p_movement_type, v_quantity,
      v_unit_price, v_total, p_payment_type,
      nullif(btrim(coalesce(p_customer_name, '')), ''),
      nullif(btrim(coalesce(p_note, '')), ''),
      btrim(p_client_op_id), v_uid)
    returning * into v_movement;
  exception when unique_violation then
    -- concurrent retry with the same client_op_id won the race
    select m.* into v_existing
    from public.movements m where m.client_op_id = btrim(p_client_op_id);
    if found and v_existing.business_id = p_business_id
       and v_existing.rep_id = p_rep_id
       and v_existing.type = p_movement_type then
      return v_existing;
    end if;
    raise;
  end;
  return v_movement;
end;
$$;

create or replace function public.reverse_movement(
  p_movement_id uuid, p_note text default null)
returns public.movements
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid       uuid := auth.uid();
  v_orig      public.movements;
  v_existing  public.movements;
  v_reversal  public.movements;
  v_delta     numeric;
  v_rev_qty   numeric;
  v_available numeric;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;

  select m.* into v_orig
  from public.movements m where m.id = p_movement_id
  for update;
  if not found
     or not (public.is_supplier(v_orig.business_id)
             or (v_orig.rep_id = v_uid and public.is_member(v_orig.business_id))) then
    raise exception 'الحركة مش موجودة' using errcode = 'P0002', hint = 'movement_not_found';
  end if;
  if v_orig.type = 'reversal' then
    raise exception 'حركة العكس نفسها لا يمكن عكسها'
      using errcode = 'P0001', hint = 'cannot_reverse_reversal';
  end if;

  select m.* into v_existing
  from public.movements m where m.reverses_id = v_orig.id;
  if found then
    return v_existing; -- already reversed: idempotent
  end if;

  v_delta := case v_orig.type
               when 'sale'            then -v_orig.quantity
               when 'customer_return' then  v_orig.quantity
               when 'supplier_return' then -v_orig.quantity
               when 'damaged'         then -v_orig.quantity
               when 'collection'      then  0
               when 'adjustment'      then  v_orig.quantity
               else 0 end;
  v_rev_qty := -v_delta;

  if v_orig.product_id is not null then
    perform pg_advisory_xact_lock(
      hashtextextended(v_orig.business_id::text || ':' || v_orig.rep_id::text
                       || ':' || v_orig.product_id::text, 0));
    if v_rev_qty < 0 then
      v_available := public.rep_product_balance(
        v_orig.business_id, v_orig.rep_id, v_orig.product_id);
      if v_available + v_rev_qty < 0 then
        raise exception 'العكس هيخلي رصيد العربية بالسالب'
          using errcode = 'P0001',
                hint = 'insufficient_stock_to_reverse: available='
                       || v_available::text;
      end if;
    end if;
  end if;

  begin
    insert into public.movements (
      business_id, rep_id, product_id, type, quantity,
      unit_price, total_amount, payment_type, customer_name, note,
      client_op_id, reverses_id, created_by)
    values (
      v_orig.business_id, v_orig.rep_id, v_orig.product_id, 'reversal',
      v_rev_qty, v_orig.unit_price,
      case when v_orig.total_amount is null then null else -v_orig.total_amount end,
      v_orig.payment_type, v_orig.customer_name,
      coalesce(nullif(btrim(coalesce(p_note, '')), ''), 'عكس حركة'),
      'reversal:' || v_orig.id::text, v_orig.id, v_uid)
    returning * into v_reversal;
  exception when unique_violation then
    select m.* into v_existing
    from public.movements m where m.reverses_id = v_orig.id;
    if found then
      return v_existing;
    end if;
    raise;
  end;
  return v_reversal;
end;
$$;

create or replace function public.submit_day_closing(
  p_business_id  uuid,
  p_closing_date date,
  p_totals       jsonb default '{}'::jsonb,
  p_note         text default null
)
returns public.day_closings
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_closing public.day_closings;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if not public.is_rep(p_business_id, v_uid) then
    raise exception 'مش مسموح تقفل يوم هنا'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  if p_closing_date is null or p_closing_date > current_date + 1
     or p_closing_date < date '2020-01-01' then
    raise exception 'تاريخ الإقفال غير صحيح'
      using errcode = '22023', hint = 'invalid_closing_date';
  end if;
  if p_totals is not null and jsonb_typeof(p_totals) <> 'object' then
    raise exception 'الإجماليات لازم تكون object'
      using errcode = '22023', hint = 'invalid_totals';
  end if;

  insert into public.day_closings (
    business_id, rep_id, closing_date, status, totals, note, submitted_at)
  values (
    p_business_id, v_uid, p_closing_date, 'submitted',
    coalesce(p_totals, '{}'::jsonb),
    nullif(btrim(coalesce(p_note, '')), ''), now())
  on conflict (business_id, rep_id, closing_date) do update
    set totals = excluded.totals,
        note = excluded.note,
        status = 'submitted',
        submitted_at = now(),
        reviewed_at = null,
        updated_at = now()
    where day_closings.status <> 'approved'
  returning * into v_closing;

  if v_closing.id is null then
    raise exception 'إقفال اليوم ده اتعتمد خلاص ومينفعش يتعدل'
      using errcode = 'P0001', hint = 'closing_already_approved';
  end if;
  return v_closing;
end;
$$;

create or replace function public.review_day_closing(
  p_closing_id uuid, p_approve boolean, p_note text default null)
returns public.day_closings
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_closing public.day_closings;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_approve is null then
    raise exception 'حدد اعتماد أو إرجاع' using errcode = '22023', hint = 'invalid_decision';
  end if;

  select dc.* into v_closing
  from public.day_closings dc where dc.id = p_closing_id
  for update;
  if not found or not public.is_supplier(v_closing.business_id) then
    raise exception 'الإقفال مش موجود' using errcode = 'P0002', hint = 'closing_not_found';
  end if;

  if v_closing.status = 'approved' and p_approve then
    return v_closing; -- idempotent repeat
  end if;
  if v_closing.status = 'returned' and not p_approve then
    return v_closing; -- idempotent repeat
  end if;
  if v_closing.status <> 'submitted' then
    raise exception 'الإقفال ده مش مستني مراجعة (المندوب يعيد الإرسال الأول)'
      using errcode = 'P0001', hint = 'closing_not_submitted';
  end if;

  update public.day_closings
     set status = case when p_approve then 'approved' else 'returned' end,
         review_note = nullif(btrim(coalesce(p_note, '')), ''),
         reviewed_at = now(),
         updated_at = now()
   where id = p_closing_id
   returning * into v_closing;
  return v_closing;
end;
$$;

-- Car balance for one rep (default: caller). A rep can only ask for himself;
-- a supplier can ask for any rep in his business.
create or replace function public.get_car_balance(
  p_business_id uuid, p_rep_id uuid default null)
returns table (
  product_id   uuid,
  product_name text,
  unit         text,
  sale_price   numeric,
  active       boolean,
  balance      numeric
)
language plpgsql
stable
security definer
set search_path = ''
as $$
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
      and bm.role = 'rep'
  ) then
    raise exception 'المندوب مش موجود في النشاط ده'
      using errcode = 'P0002', hint = 'rep_not_found';
  end if;

  return query
    select p.id, p.name, p.unit, p.sale_price, p.active,
           public.rep_product_balance(p_business_id, v_rep, p.id)
    from public.products p
    where p.business_id = p_business_id
    order by p.active desc, p.name;
end;
$$;

-- ----------------------------------------------------------------------------
-- Balance view (security_invoker: the caller's RLS applies, and the WHERE
-- clause keeps a rep to his own rows while a supplier sees every rep)
-- ----------------------------------------------------------------------------

create or replace view public.rep_stock_balances
with (security_invoker = true) as
select
  bm.business_id,
  bm.user_id       as rep_id,
  bm.display_name  as rep_name,
  p.id             as product_id,
  p.name           as product_name,
  p.unit,
  p.sale_price,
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
-- Realtime (idempotent: only add tables not already in the publication)
-- ----------------------------------------------------------------------------

alter table public.business_members replica identity full;
alter table public.products         replica identity full;
alter table public.loads            replica identity full;
alter table public.day_closings      replica identity full;

do $$
declare
  t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array[
      'businesses', 'business_members', 'products', 'loads',
      'load_items', 'movements', 'day_closings'
    ] loop
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime'
          and schemaname = 'public'
          and tablename = t
      ) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- Grants (RLS above is the real gate; anon gets nothing)
-- ----------------------------------------------------------------------------

revoke all on public.profiles, public.businesses, public.business_members,
              public.products, public.loads, public.load_items,
              public.movements, public.day_closings,
              public.rep_stock_balances
  from public, anon;

grant select, insert, update on public.profiles to authenticated;
grant select, update on public.businesses to authenticated;
grant select, insert, update, delete on public.business_members to authenticated;
grant select, insert, update, delete on public.products to authenticated;
grant select, insert, update on public.loads to authenticated;
grant select, insert, update, delete on public.load_items to authenticated;
grant select on public.movements to authenticated;
grant select on public.day_closings to authenticated;
grant select on public.rep_stock_balances to authenticated;

revoke execute on function
  public.is_member(uuid),
  public.is_supplier(uuid),
  public.is_rep(uuid, uuid),
  public.rep_product_balance(uuid, uuid, uuid),
  public.create_business(text, text),
  public.join_business(text, text),
  public.confirm_load(uuid),
  public.record_movement(uuid, uuid, uuid, text, numeric, numeric, numeric,
                         text, text, text, text),
  public.reverse_movement(uuid, text),
  public.submit_day_closing(uuid, date, jsonb, text),
  public.review_day_closing(uuid, boolean, text),
  public.get_car_balance(uuid, uuid),
  public.handle_new_user(),
  public.set_updated_at(),
  public.guard_business_update(),
  public.guard_member_change(),
  public.guard_load_update(),
  public.guard_load_item(),
  public.guard_movement_immutable()
from public, anon;

grant execute on function
  public.is_member(uuid),
  public.is_supplier(uuid),
  public.is_rep(uuid, uuid),
  public.create_business(text, text),
  public.join_business(text, text),
  public.confirm_load(uuid),
  public.record_movement(uuid, uuid, uuid, text, numeric, numeric, numeric,
                         text, text, text, text),
  public.reverse_movement(uuid, text),
  public.submit_day_closing(uuid, date, jsonb, text),
  public.review_day_closing(uuid, boolean, text),
  public.get_car_balance(uuid, uuid)
to authenticated;
-- rep_product_balance / trigger functions stay ungranted on purpose:
-- definer RPCs run as the owner and can still call them internally.

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant all on public.profiles, public.businesses,
             public.business_members, public.products, public.loads,
             public.load_items, public.movements, public.day_closings,
             public.rep_stock_balances to service_role';
  end if;
end;
$$;

comment on table public.movements is
  'Immutable ledger. Corrections only via reverse_movement(). client_op_id makes offline retries idempotent.';
comment on view public.rep_stock_balances is
  'Car balance per rep/product: confirmed loads - sale + customer_return - supplier_return - damaged + adjustment + reversal.';
comment on function public.record_movement(uuid, uuid, uuid, text, numeric, numeric, numeric, text, text, text, text) is
  'Records a movement after checking available car stock for sale/supplier_return/damaged/negative adjustment. Idempotent by client_op_id.';
-- ===== 20261224010000_ohda_permissions.sql =====
-- ============================================================================
-- عهدة (Ohda) — permission hierarchy: Super Admin / Manager / Rep
-- Runs AFTER 20261224000000_ohda_init.sql. Idempotent: safe to run twice.
-- WARNING: re-running the init migration alone would restore the old
-- helpers/guards/policies and silently drop this hierarchy — always run
-- the two files in filename order, init first, this one second.
-- (create table/index if not exists, add column if not exists,
-- drop policy if exists before create, create or replace functions).
-- No secrets, no passwords. Run in the Supabase SQL editor or `supabase db push`.
--
-- Roles (see docs/ARCHITECTURE.md for the full permission table):
--   Super Admin : platform-wide. Promotes/demotes managers, suspends
--                 members/businesses, grants/revokes super admins, reads
--                 admin_overview() + audit_log. CANNOT touch movements:
--                 no policy/RPC here opens operational tables to him;
--                 his only window is admin_overview()/admin_audit_log().
--   Manager     : business_members.role = 'supplier' (the init migration's
--                 name for the manager/supplier). Manages his reps'
--                 active flag via manager_set_rep_active() only.
--   Rep         : business_members.role = 'rep'.
--
-- RPC signatures (call these from the app):
--   is_super_admin()                                            -> boolean
--   admin_promote_manager(p_user_id uuid, p_business_id uuid)   -> jsonb
--   admin_demote_manager(p_user_id uuid, p_business_id uuid)    -> jsonb
--   admin_set_member_active(p_user_id uuid, p_business_id uuid,
--                           p_active boolean)                   -> jsonb
--   admin_set_business_active(p_business_id uuid,
--                             p_active boolean)                 -> jsonb
--   admin_set_super_admin(p_user_id uuid, p_grant boolean)      -> jsonb
--   admin_overview()                                            -> jsonb
--   admin_audit_log(p_limit integer default 100)
--                                                 -> setof public.audit_log
--   bootstrap_super_admin(p_email text)                         -> jsonb
--   manager_set_rep_active(p_user_id uuid, p_active boolean)    -> jsonb
--
-- Every mutating admin/manager RPC writes one audit_log row (actor, action,
-- target, business, before/after flags in details). Reads are not audited.
-- Audit details never contain emails, names, or secrets — ids and flags only.
--
-- Suspension semantics: is_member/is_supplier/is_rep now also require
-- businesses.active (member.active was already required by the init
-- migration — verified). A suspended member or a suspended business
-- therefore loses ALL operational access through the existing RLS policies
-- and RPCs (loads, movements, closings, products, roster) without touching
-- those policies. Consequence: a suspended business disappears from its
-- members' view entirely; only the super admin sees it (admin_overview).
-- Data is never deleted by suspension; reactivating restores access.
--
-- Breaking change vs the init migration (deliberate): direct INSERT/UPDATE/
-- DELETE on business_members by authenticated users is closed. Roster
-- changes now go only through RPCs (join_business, admin_promote_manager,
-- admin_demote_manager, admin_set_member_active, manager_set_rep_active),
-- otherwise a manager could promote/deactivate anyone directly via the API
-- with no audit row and the hierarchy would be decorative. The current app
-- only SELECTs business_members directly, so it is unaffected.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1) Suspension columns
-- businesses.active is new. business_members.active already exists in the
-- init migration (boolean not null default true); the statements below are
-- defensive so this file also repairs a partially-applied schema.
-- ----------------------------------------------------------------------------

alter table public.businesses
  add column if not exists active boolean not null default true;
update public.businesses set active = true where active is null;
alter table public.businesses alter column active set default true;
alter table public.businesses alter column active set not null;

alter table public.business_members
  add column if not exists active boolean not null default true;
update public.business_members set active = true where active is null;
alter table public.business_members alter column active set default true;
alter table public.business_members alter column active set not null;

create index if not exists idx_businesses_active
  on public.businesses (active);

-- ----------------------------------------------------------------------------
-- 2) Platform admins + audit log
-- ----------------------------------------------------------------------------

create table if not exists public.platform_admins (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  created_by uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.audit_log (
  id          uuid primary key default gen_random_uuid(),
  actor_id    uuid references auth.users (id) on delete set null,
  action      text not null check (char_length(btrim(action)) between 1 and 80),
  target_type text check (target_type is null
                          or char_length(btrim(target_type)) between 1 and 40),
  target_id   text check (target_id is null or char_length(target_id) <= 128),
  business_id uuid references public.businesses (id) on delete set null,
  details     jsonb not null default '{}'::jsonb
              check (jsonb_typeof(details) = 'object'),
  created_at  timestamptz not null default now()
);

create index if not exists idx_audit_log_created
  on public.audit_log (created_at desc);
create index if not exists idx_audit_log_business_created
  on public.audit_log (business_id, created_at desc);
create index if not exists idx_audit_log_actor_created
  on public.audit_log (actor_id, created_at desc);

-- ----------------------------------------------------------------------------
-- 3) Super-admin check + internal helpers
-- Internal helpers (ohda_*) are NOT granted to authenticated: only the
-- security-definer RPCs below (running as the function owner) call them,
-- same pattern as rep_product_balance() in the init migration.
-- ----------------------------------------------------------------------------

create or replace function public.is_super_admin()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    return false;
  end if;
  return exists (
    select 1 from public.platform_admins pa
    where pa.user_id = auth.uid()
  );
end;
$$;

-- Raises an Arabic error unless the caller is a super admin; returns his uid.
create or replace function public.ohda_require_super_admin()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if not public.is_super_admin() then
    raise exception 'العملية دي للسوبر أدمن بس'
      using errcode = '42501', hint = 'super_admin_only';
  end if;
  return v_uid;
end;
$$;

-- One audit row per administrative intervention. Actor is always the caller.
create or replace function public.ohda_write_audit(
  p_action      text,
  p_target_type text,
  p_target_id   text,
  p_business_id uuid,
  p_details     jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.audit_log (actor_id, action, target_type, target_id,
                                business_id, details)
  values (auth.uid(), p_action, p_target_type, p_target_id,
          p_business_id, coalesce(p_details, '{}'::jsonb));
end;
$$;

-- Transaction-local flag that lets an audited admin RPC pass the
-- owner-protection / business-active guards below. It is set ONLY inside
-- those RPCs after the super-admin check, and PostgREST clients have no way
-- to set it themselves (no RPC exposes set_config), so direct table writes
-- can never use it to skip the guards or the audit row.
create or replace function public.ohda_set_admin_override()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform set_config('ohda.admin_override', '1', true);
end;
$$;

-- ----------------------------------------------------------------------------
-- 4) Membership helpers: same signatures as the init migration, now also
-- requiring the business itself to be active. Every existing RLS policy and
-- operational RPC (confirm_load, record_movement, reverse_movement,
-- submit/review_day_closing, get_car_balance, loads/products/members
-- policies) picks this up unchanged — that is the suspension switch.
-- ----------------------------------------------------------------------------

create or replace function public.is_member(p_business_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or p_business_id is null then
    return false;
  end if;
  return exists (
    select 1
    from public.business_members bm
    join public.businesses b on b.id = bm.business_id
    where bm.business_id = p_business_id
      and bm.user_id = auth.uid()
      and bm.active
      and b.active
  );
end;
$$;

create or replace function public.is_supplier(p_business_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or p_business_id is null then
    return false;
  end if;
  return exists (
    select 1
    from public.business_members bm
    join public.businesses b on b.id = bm.business_id
    where bm.business_id = p_business_id
      and bm.user_id = auth.uid()
      and bm.role = 'supplier'
      and bm.active
      and b.active
  );
end;
$$;

-- Is p_user_id (default: caller) an active rep of an active business?
create or replace function public.is_rep(p_business_id uuid, p_user_id uuid default null)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := coalesce(p_user_id, auth.uid());
begin
  if v_user_id is null or p_business_id is null then
    return false;
  end if;
  return exists (
    select 1
    from public.business_members bm
    join public.businesses b on b.id = bm.business_id
    where bm.business_id = p_business_id
      and bm.user_id = v_user_id
      and bm.role = 'rep'
      and bm.active
      and b.active
  );
end;
$$;

-- ----------------------------------------------------------------------------
-- 5) Guards (replace the init versions)
-- ----------------------------------------------------------------------------

-- Business identity/owner stay immutable. The active flag may change only
-- through admin_set_business_active() (override flag) or from a context with
-- no user JWT (SQL editor / service_role — already fully trusted, and the
-- manual repair path). A manager can still edit name / invite_code directly,
-- but cannot suspend his own business (he could never reactivate it:
-- is_supplier() requires businesses.active) nor reactivate a suspended one.
create or replace function public.guard_business_update()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id <> old.id or new.owner_id <> old.owner_id then
    raise exception 'business id/owner cannot be changed'
      using errcode = '42501', hint = 'immutable_business_owner';
  end if;
  if new.active is distinct from old.active
     and coalesce(current_setting('ohda.admin_override', true), '') <> '1'
     and auth.uid() is not null then
    raise exception 'تفعيل أو إيقاف النشاط من السوبر أدمن بس'
      using errcode = '42501', hint = 'business_active_admin_only';
  end if;
  return new;
end;
$$;

-- Membership identity stays immutable; the owner still cannot be DELETED.
-- Demoting/deactivating the owner is allowed ONLY inside an audited super
-- admin RPC (override flag) — ownership (businesses.owner_id) itself does
-- not move. The last-active-supplier rule applies even to the super admin:
-- a business must never be left with zero active managers, suspended or
-- not, so it can always be operated again after reactivation.
create or replace function public.guard_member_change()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_is_owner  boolean;
  v_suppliers integer;
  v_override  boolean :=
    coalesce(current_setting('ohda.admin_override', true), '') = '1';
begin
  select exists (
    select 1 from public.businesses b
    where b.id = old.business_id and b.owner_id = old.user_id
  ) into v_is_owner;

  if tg_op = 'DELETE' then
    if v_is_owner then
      raise exception 'the business owner cannot be removed'
        using errcode = '42501', hint = 'owner_cannot_be_removed';
    end if;
    return old;
  end if;

  if new.business_id <> old.business_id or new.user_id <> old.user_id then
    raise exception 'membership identity cannot be changed'
      using errcode = '42501', hint = 'immutable_membership';
  end if;

  if v_is_owner and (new.role <> 'supplier' or not new.active)
     and not v_override then
    raise exception 'the business owner must stay an active supplier'
      using errcode = '42501', hint = 'owner_must_stay_supplier';
  end if;

  if old.role = 'supplier' and old.active
     and (new.role <> 'supplier' or not new.active) then
    select count(*) into v_suppliers
    from public.business_members bm
    where bm.business_id = old.business_id
      and bm.role = 'supplier' and bm.active;
    if v_suppliers <= 1 then
      raise exception 'a business must keep at least one active supplier'
        using errcode = '42501', hint = 'last_supplier';
    end if;
  end if;
  return new;
end;
$$;

-- ----------------------------------------------------------------------------
-- 6) join_business: identical to the init migration except a suspended
-- business accepts no joins (its invite code must not mint memberships
-- that silently activate when the business is reactivated).
-- ----------------------------------------------------------------------------

create or replace function public.join_business(p_invite_code text, p_display_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid      uuid := auth.uid();
  v_code     text;
  v_business public.businesses;
  v_member   public.business_members;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_display_name is null or char_length(btrim(p_display_name)) not between 1 and 80 then
    raise exception 'اسمك مطلوب' using errcode = '22023', hint = 'invalid_display_name';
  end if;

  -- accept codes typed with spaces/dashes/lowercase
  v_code := upper(regexp_replace(coalesce(p_invite_code, ''), '[^A-Za-z0-9]', '', 'g'));
  if char_length(v_code) < 8 then
    raise exception 'كود الدعوة غير صحيح' using errcode = '22023', hint = 'invalid_invite_code';
  end if;

  select b.* into v_business
  from public.businesses b where b.invite_code = v_code;
  if not found then
    raise exception 'كود الدعوة غير صحيح' using errcode = '22023', hint = 'invalid_invite_code';
  end if;
  if not v_business.active then
    raise exception 'النشاط ده موقوف حاليًا، كلم الإدارة'
      using errcode = '42501', hint = 'business_inactive';
  end if;

  select bm.* into v_member
  from public.business_members bm
  where bm.business_id = v_business.id and bm.user_id = v_uid;
  if found then
    if not v_member.active then
      -- a deactivated member cannot sneak back in with the code
      raise exception 'عضويتك موقوفة، كلم المورد'
        using errcode = '42501', hint = 'membership_inactive';
    end if;
    return jsonb_build_object(
      'business_id', v_business.id, 'name', v_business.name,
      'role', v_member.role, 'already_member', true);
  end if;

  begin
    insert into public.business_members (business_id, user_id, role, display_name, active)
    values (v_business.id, v_uid, 'rep', btrim(p_display_name), true);
  exception when unique_violation then
    -- concurrent join of the same user: treat as already a member
    select bm.* into v_member
    from public.business_members bm
    where bm.business_id = v_business.id and bm.user_id = v_uid;
    return jsonb_build_object(
      'business_id', v_business.id, 'name', v_business.name,
      'role', v_member.role, 'already_member', true);
  end;

  insert into public.profiles (id, display_name)
  values (v_uid, btrim(p_display_name))
  on conflict (id) do update
    set display_name = excluded.display_name, updated_at = now();

  return jsonb_build_object(
    'business_id', v_business.id, 'name', v_business.name,
    'role', 'rep', 'already_member', false);
end;
$$;

-- ----------------------------------------------------------------------------
-- 7) RLS for the new tables + closing direct roster writes
-- platform_admins: a user may see his own row; a super admin may see all.
-- audit_log: super admin reads; NOBODY writes directly (no insert/update/
-- delete policy and no such grant — only definer RPCs insert).
-- No policy anywhere in this file grants the super admin access to
-- movements/loads/day_closings/products: his read window is the two
-- admin_* read RPCs, and movements stay immutable for everyone.
-- ----------------------------------------------------------------------------

alter table public.platform_admins enable row level security;
alter table public.audit_log       enable row level security;

drop policy if exists ohda_platform_admins_select on public.platform_admins;
create policy ohda_platform_admins_select on public.platform_admins
  for select to authenticated
  using (user_id = auth.uid() or public.is_super_admin());

drop policy if exists ohda_audit_log_select on public.audit_log;
create policy ohda_audit_log_select on public.audit_log
  for select to authenticated
  using (public.is_super_admin());

-- Roster writes only via RPCs (see header). Select policy stays as-is.
drop policy if exists ohda_members_insert on public.business_members;
drop policy if exists ohda_members_update on public.business_members;
drop policy if exists ohda_members_delete on public.business_members;

-- ----------------------------------------------------------------------------
-- 8) Super-admin RPCs
-- Each one: require super admin -> validate -> advisory-lock the business
-- (so two concurrent interventions cannot both pass the last-manager check)
-- -> change -> audit -> jsonb summary. No-op calls (already in the desired
-- state) still audit, with details.changed = false.
-- ----------------------------------------------------------------------------

-- Make a user a manager (supplier) of a business: promotes an existing
-- member (and reactivates him), or creates an active supplier membership
-- for a user who is not a member yet (display_name copied from profiles).
create or replace function public.admin_promote_manager(
  p_user_id uuid, p_business_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member   public.business_members;
  v_created  boolean := false;
  v_prev_role   text;
  v_prev_active boolean;
begin
  perform public.ohda_require_super_admin();
  if p_user_id is null or p_business_id is null then
    raise exception 'حدد المستخدم والنشاط'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if not exists (select 1 from auth.users u where u.id = p_user_id) then
    raise exception 'المستخدم مش موجود'
      using errcode = 'P0002', hint = 'user_not_found';
  end if;
  if not exists (select 1 from public.businesses b where b.id = p_business_id) then
    raise exception 'النشاط مش موجود'
      using errcode = 'P0002', hint = 'business_not_found';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:business:' || p_business_id::text, 0));

  select bm.* into v_member
  from public.business_members bm
  where bm.business_id = p_business_id and bm.user_id = p_user_id
  for update;

  if found then
    v_prev_role := v_member.role;
    v_prev_active := v_member.active;
    update public.business_members
       set role = 'supplier', active = true, updated_at = now()
     where business_id = p_business_id and user_id = p_user_id
     returning * into v_member;
  else
    v_created := true;
    insert into public.business_members
      (business_id, user_id, role, display_name, active)
    values (
      p_business_id, p_user_id, 'supplier',
      (select p.display_name from public.profiles p where p.id = p_user_id),
      true)
    returning * into v_member;
  end if;

  perform public.ohda_write_audit(
    'admin_promote_manager', 'user', p_user_id::text, p_business_id,
    jsonb_build_object(
      'previous_role', v_prev_role,
      'previous_active', v_prev_active,
      'created_membership', v_created,
      'changed', v_created or v_prev_role <> 'supplier' or not v_prev_active));

  return jsonb_build_object(
    'user_id', p_user_id, 'business_id', p_business_id,
    'role', 'supplier', 'active', true,
    'created_membership', v_created);
end;
$$;

-- Demote a manager to rep. The business owner may be demoted by the super
-- admin (audited, was_owner = true; businesses.owner_id does not move),
-- but never if he is the last active manager of the business.
create or replace function public.admin_demote_manager(
  p_user_id uuid, p_business_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member       public.business_members;
  v_is_owner     boolean;
  v_other_active integer;
  v_prev_role    text;
begin
  perform public.ohda_require_super_admin();
  if p_user_id is null or p_business_id is null then
    raise exception 'حدد المستخدم والنشاط'
      using errcode = '22023', hint = 'invalid_params';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:business:' || p_business_id::text, 0));

  select bm.* into v_member
  from public.business_members bm
  where bm.business_id = p_business_id and bm.user_id = p_user_id
  for update;
  if not found then
    raise exception 'المستخدم مش عضو في النشاط ده'
      using errcode = 'P0002', hint = 'member_not_found';
  end if;
  v_prev_role := v_member.role;

  select exists (
    select 1 from public.businesses b
    where b.id = p_business_id and b.owner_id = p_user_id
  ) into v_is_owner;

  if v_member.role = 'supplier' and v_member.active then
    select count(*) into v_other_active
    from public.business_members bm
    where bm.business_id = p_business_id
      and bm.role = 'supplier' and bm.active
      and bm.user_id <> p_user_id;
    if v_other_active = 0 then
      raise exception 'مش هينفع تنزّل آخر مدير نشط في النشاط، رقّي مدير تاني الأول'
        using errcode = 'P0001', hint = 'last_active_manager';
    end if;
  end if;

  perform public.ohda_set_admin_override();
  update public.business_members
     set role = 'rep', updated_at = now()
   where business_id = p_business_id and user_id = p_user_id
   returning * into v_member;

  perform public.ohda_write_audit(
    'admin_demote_manager', 'user', p_user_id::text, p_business_id,
    jsonb_build_object(
      'previous_role', v_prev_role,
      'active', v_member.active,
      'was_owner', v_is_owner,
      'changed', v_prev_role <> 'rep'));

  return jsonb_build_object(
    'user_id', p_user_id, 'business_id', p_business_id,
    'role', 'rep', 'active', v_member.active, 'was_owner', v_is_owner);
end;
$$;

-- Suspend/reactivate one member. Deactivating the last active manager is
-- refused (promote another manager first); deactivating the owner is
-- allowed for the super admin under the same condition, and is audited.
create or replace function public.admin_set_member_active(
  p_user_id uuid, p_business_id uuid, p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member       public.business_members;
  v_is_owner     boolean;
  v_other_active integer;
  v_prev_active  boolean;
begin
  perform public.ohda_require_super_admin();
  if p_user_id is null or p_business_id is null or p_active is null then
    raise exception 'حدد المستخدم والنشاط والحالة'
      using errcode = '22023', hint = 'invalid_params';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:business:' || p_business_id::text, 0));

  select bm.* into v_member
  from public.business_members bm
  where bm.business_id = p_business_id and bm.user_id = p_user_id
  for update;
  if not found then
    raise exception 'المستخدم مش عضو في النشاط ده'
      using errcode = 'P0002', hint = 'member_not_found';
  end if;
  v_prev_active := v_member.active;

  select exists (
    select 1 from public.businesses b
    where b.id = p_business_id and b.owner_id = p_user_id
  ) into v_is_owner;

  if not p_active and v_member.role = 'supplier' and v_member.active then
    select count(*) into v_other_active
    from public.business_members bm
    where bm.business_id = p_business_id
      and bm.role = 'supplier' and bm.active
      and bm.user_id <> p_user_id;
    if v_other_active = 0 then
      raise exception 'مش هينفع توقف آخر مدير نشط في النشاط، رقّي مدير تاني الأول'
        using errcode = 'P0001', hint = 'last_active_manager';
    end if;
  end if;

  perform public.ohda_set_admin_override();
  update public.business_members
     set active = p_active, updated_at = now()
   where business_id = p_business_id and user_id = p_user_id
   returning * into v_member;

  perform public.ohda_write_audit(
    'admin_set_member_active', 'user', p_user_id::text, p_business_id,
    jsonb_build_object(
      'role', v_member.role,
      'previous_active', v_prev_active,
      'active', p_active,
      'was_owner', v_is_owner,
      'changed', v_prev_active is distinct from p_active));

  return jsonb_build_object(
    'user_id', p_user_id, 'business_id', p_business_id,
    'role', v_member.role, 'active', v_member.active);
end;
$$;

-- Suspend/reactivate a whole business. Suspension freezes operations for
-- every member (see header) but deletes nothing.
create or replace function public.admin_set_business_active(
  p_business_id uuid, p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_business    public.businesses;
  v_prev_active boolean;
begin
  perform public.ohda_require_super_admin();
  if p_business_id is null or p_active is null then
    raise exception 'حدد النشاط والحالة'
      using errcode = '22023', hint = 'invalid_params';
  end if;

  select b.* into v_business
  from public.businesses b where b.id = p_business_id
  for update;
  if not found then
    raise exception 'النشاط مش موجود'
      using errcode = 'P0002', hint = 'business_not_found';
  end if;
  v_prev_active := v_business.active;

  perform public.ohda_set_admin_override();
  update public.businesses
     set active = p_active, updated_at = now()
   where id = p_business_id
   returning * into v_business;

  perform public.ohda_write_audit(
    'admin_set_business_active', 'business', p_business_id::text,
    p_business_id,
    jsonb_build_object(
      'previous_active', v_prev_active,
      'active', p_active,
      'changed', v_prev_active is distinct from p_active));

  return jsonb_build_object(
    'business_id', p_business_id, 'name', v_business.name,
    'active', v_business.active);
end;
$$;

-- Grant/revoke super admin. Revoking the last super admin is refused —
-- which also covers revoking yourself while you are the only one. A super
-- admin may revoke himself when another super admin remains (audited).
create or replace function public.admin_set_super_admin(
  p_user_id uuid, p_grant boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := auth.uid();
  v_is_admin boolean;
  v_total    integer;
  v_changed  boolean := false;
begin
  perform public.ohda_require_super_admin();
  if p_user_id is null or p_grant is null then
    raise exception 'حدد المستخدم والعملية'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if not exists (select 1 from auth.users u where u.id = p_user_id) then
    raise exception 'المستخدم مش موجود'
      using errcode = 'P0002', hint = 'user_not_found';
  end if;

  -- serialize grant/revoke so two admins cannot revoke each other into zero
  perform pg_advisory_xact_lock(
    hashtextextended('ohda:platform_admins', 0));

  select exists (
    select 1 from public.platform_admins pa where pa.user_id = p_user_id
  ) into v_is_admin;

  if p_grant then
    if not v_is_admin then
      insert into public.platform_admins (user_id, created_by)
      values (p_user_id, v_uid)
      on conflict (user_id) do nothing;
      v_changed := true;
    end if;
  else
    if v_is_admin then
      select count(*) into v_total from public.platform_admins;
      if v_total <= 1 then
        raise exception 'مش هينفع تسحب آخر سوبر أدمن، عيّن واحد تاني الأول'
          using errcode = 'P0001', hint = 'last_super_admin';
      end if;
      delete from public.platform_admins where user_id = p_user_id;
      v_changed := true;
    end if;
  end if;

  perform public.ohda_write_audit(
    'admin_set_super_admin', 'user', p_user_id::text, null,
    jsonb_build_object('grant', p_grant, 'changed', v_changed));

  return jsonb_build_object(
    'user_id', p_user_id, 'is_super_admin', p_grant, 'changed', v_changed);
end;
$$;

-- Platform overview for the super-admin panel. This (plus the audit log) is
-- the super admin's ONLY cross-business read window: it exposes counts,
-- business identity/state, and user identity/memberships — never movements,
-- balances, invite codes, passwords, or tokens. Email comes from auth.users
-- inside this definer function, after the super-admin check.
-- managers_count/reps_count count DISTINCT users with at least one ACTIVE
-- membership of that role. Each user also carries role/active/business_id
-- of his first membership (by business creation) for simple clients, plus
-- the full memberships array. No pagination yet: revisit before thousands
-- of users/businesses.
create or replace function public.admin_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  perform public.ohda_require_super_admin();

  select jsonb_build_object(
    'businesses_count',
      (select count(*) from public.businesses),
    'active_businesses_count',
      (select count(*) from public.businesses b where b.active),
    'managers_count',
      (select count(distinct bm.user_id) from public.business_members bm
        where bm.role = 'supplier' and bm.active),
    'reps_count',
      (select count(distinct bm.user_id) from public.business_members bm
        where bm.role = 'rep' and bm.active),
    'users_count',
      (select count(*) from auth.users),
    'super_admins_count',
      (select count(*) from public.platform_admins),
    'businesses', coalesce((
      select jsonb_agg(
               jsonb_build_object(
                 'id', b.id,
                 'name', b.name,
                 'active', b.active,
                 'owner_id', b.owner_id,
                 'owner_name',
                   (select p.display_name from public.profiles p
                     where p.id = b.owner_id),
                 'members_count',
                   (select count(*) from public.business_members bm
                     where bm.business_id = b.id),
                 'managers_count',
                   (select count(*) from public.business_members bm
                     where bm.business_id = b.id
                       and bm.role = 'supplier' and bm.active),
                 'reps_count',
                   (select count(*) from public.business_members bm
                     where bm.business_id = b.id
                       and bm.role = 'rep' and bm.active),
                 'created_at', b.created_at)
               order by b.created_at)
      from public.businesses b
    ), '[]'::jsonb),
    'users', coalesce((
      select jsonb_agg(
               jsonb_build_object(
                 'id', u.id,
                 'display_name', p.display_name,
                 'email', u.email,
                 'is_super_admin', pa.user_id is not null,
                 'role', first_m.role,
                 'active', first_m.active,
                 'business_id', first_m.business_id,
                 'memberships', coalesce(m.memberships, '[]'::jsonb),
                 'created_at', u.created_at)
               order by u.created_at)
      from auth.users u
      left join public.profiles p on p.id = u.id
      left join public.platform_admins pa on pa.user_id = u.id
      left join lateral (
        select bm.role, bm.active, bm.business_id
        from public.business_members bm
        join public.businesses b on b.id = bm.business_id
        where bm.user_id = u.id
        order by b.created_at
        limit 1
      ) first_m on true
      left join lateral (
        select jsonb_agg(
                 jsonb_build_object(
                   'business_id', bm.business_id,
                   'business_name', b.name,
                   'business_active', b.active,
                   'role', bm.role,
                   'active', bm.active)
                 order by b.created_at) as memberships
        from public.business_members bm
        join public.businesses b on b.id = bm.business_id
        where bm.user_id = u.id
      ) m on true
    ), '[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$$;

-- Latest audit rows, newest first. p_limit is clamped to 1..500.
create or replace function public.admin_audit_log(p_limit integer default 100)
returns setof public.audit_log
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform public.ohda_require_super_admin();
  return query
    select al.*
    from public.audit_log al
    order by al.created_at desc
    limit least(greatest(coalesce(p_limit, 100), 1), 500);
end;
$$;

-- First-run bootstrap: works ONLY while platform_admins is completely
-- empty, and only for the signed-in owner of p_email (auth.uid() must be
-- that account). The moment any super admin exists this is permanently
-- closed. WARNING: until the first super admin is set, ANY newly signed-up
-- user could claim it — bootstrap immediately after deploying, before
-- sharing the app, or use the commented SQL template at the end of this
-- file instead (SQL editor, no app exposure at all).
create or replace function public.bootstrap_super_admin(p_email text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_email is null or char_length(btrim(p_email)) = 0 then
    raise exception 'الإيميل مطلوب'
      using errcode = '22023', hint = 'invalid_email';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:platform_admins', 0));

  if exists (select 1 from public.platform_admins) then
    raise exception 'فيه سوبر أدمن موجود أصلًا، التفعيل الأولي اتقفل'
      using errcode = '42501', hint = 'bootstrap_closed';
  end if;

  if not exists (
    select 1 from auth.users u
    where u.id = v_uid
      and lower(u.email) = lower(btrim(p_email))
  ) then
    raise exception 'الإيميل مش مطابق للحساب اللي مسجل بيه'
      using errcode = '42501', hint = 'bootstrap_email_mismatch';
  end if;

  insert into public.platform_admins (user_id, created_by)
  values (v_uid, v_uid);

  perform public.ohda_write_audit(
    'bootstrap_super_admin', 'user', v_uid::text, null,
    jsonb_build_object('changed', true));

  return jsonb_build_object('user_id', v_uid, 'is_super_admin', true);
end;
$$;

-- ----------------------------------------------------------------------------
-- 9) Manager RPC: a manager suspends/reactivates reps of HIS business only.
-- He cannot touch another manager, cannot touch himself, and cannot act in
-- a suspended business (is_supplier semantics: active membership + active
-- business). The signature carries no business_id (the app works with one
-- business); if the same rep is under this manager in more than one
-- business the call is refused as ambiguous instead of guessing.
-- ----------------------------------------------------------------------------

create or replace function public.manager_set_rep_active(
  p_user_id uuid, p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid          uuid := auth.uid();
  v_business_ids uuid[];
  v_business_id  uuid;
  v_member       public.business_members;
  v_prev_active  boolean;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول'
      using errcode = '42501', hint = 'not_authenticated';
  end if;
  if p_user_id is null or p_active is null then
    raise exception 'حدد المندوب والحالة'
      using errcode = '22023', hint = 'invalid_params';
  end if;
  if p_user_id = v_uid then
    raise exception 'مش هتقدر توقف أو تفعّل نفسك من هنا'
      using errcode = '42501', hint = 'cannot_manage_self';
  end if;

  select array_agg(bm_rep.business_id) into v_business_ids
  from public.business_members bm_me
  join public.businesses b
    on b.id = bm_me.business_id and b.active
  join public.business_members bm_rep
    on bm_rep.business_id = bm_me.business_id
   and bm_rep.user_id = p_user_id
   and bm_rep.role = 'rep'
  where bm_me.user_id = v_uid
    and bm_me.role = 'supplier'
    and bm_me.active;

  if v_business_ids is null or array_length(v_business_ids, 1) = 0 then
    if exists (
      select 1
      from public.business_members bm_me
      join public.business_members bm_other
        on bm_other.business_id = bm_me.business_id
       and bm_other.user_id = p_user_id
       and bm_other.role = 'supplier'
      where bm_me.user_id = v_uid
        and bm_me.role = 'supplier'
        and bm_me.active
    ) then
      raise exception 'مش هتقدر تدير مدير تاني، دي صلاحية السوبر أدمن'
        using errcode = '42501', hint = 'cannot_manage_manager';
    end if;
    if exists (
      select 1
      from public.business_members bm_me
      join public.business_members bm_rep
        on bm_rep.business_id = bm_me.business_id
       and bm_rep.user_id = p_user_id
       and bm_rep.role = 'rep'
      where bm_me.user_id = v_uid
        and bm_me.role = 'supplier'
    ) then
      -- he is your rep, but the business (or your membership) is suspended
      raise exception 'النشاط أو عضويتك موقوفة حاليًا، كلم السوبر أدمن'
        using errcode = '42501', hint = 'business_or_membership_inactive';
    end if;
    raise exception 'المندوب مش موجود في نشاطك'
      using errcode = 'P0002', hint = 'rep_not_found';
  end if;
  if array_length(v_business_ids, 1) > 1 then
    raise exception 'المندوب ده معاك في أكتر من نشاط، العملية دي محتاجة تحديد النشاط'
      using errcode = 'P0001', hint = 'ambiguous_business';
  end if;
  v_business_id := v_business_ids[1];

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:business:' || v_business_id::text, 0));

  -- re-check under the lock: role/state may have changed concurrently
  if not public.is_supplier(v_business_id) then
    raise exception 'مش مسموح تدير مناديب هنا'
      using errcode = '42501', hint = 'not_authorized';
  end if;
  select bm.* into v_member
  from public.business_members bm
  where bm.business_id = v_business_id and bm.user_id = p_user_id
  for update;
  if not found or v_member.role <> 'rep' then
    raise exception 'المندوب مش موجود في نشاطك'
      using errcode = 'P0002', hint = 'rep_not_found';
  end if;
  v_prev_active := v_member.active;

  update public.business_members
     set active = p_active, updated_at = now()
   where business_id = v_business_id and user_id = p_user_id
   returning * into v_member;

  perform public.ohda_write_audit(
    'manager_set_rep_active', 'user', p_user_id::text, v_business_id,
    jsonb_build_object(
      'previous_active', v_prev_active,
      'active', p_active,
      'changed', v_prev_active is distinct from p_active));

  return jsonb_build_object(
    'user_id', p_user_id, 'business_id', v_business_id,
    'role', 'rep', 'active', v_member.active);
end;
$$;

-- ----------------------------------------------------------------------------
-- 10) Grants (RLS + in-function checks are the real gate; anon gets nothing)
-- ----------------------------------------------------------------------------

revoke all on public.platform_admins, public.audit_log
  from public, anon, authenticated;
grant select on public.platform_admins to authenticated;
grant select on public.audit_log to authenticated;

-- roster writes closed for direct API use (RPCs only, see header)
revoke insert, update, delete on public.business_members from authenticated;

revoke execute on function
  public.is_super_admin(),
  public.ohda_require_super_admin(),
  public.ohda_write_audit(text, text, text, uuid, jsonb),
  public.ohda_set_admin_override(),
  public.admin_promote_manager(uuid, uuid),
  public.admin_demote_manager(uuid, uuid),
  public.admin_set_member_active(uuid, uuid, boolean),
  public.admin_set_business_active(uuid, boolean),
  public.admin_set_super_admin(uuid, boolean),
  public.admin_overview(),
  public.admin_audit_log(integer),
  public.bootstrap_super_admin(text),
  public.manager_set_rep_active(uuid, boolean)
from public, anon, authenticated;

grant execute on function
  public.is_super_admin(),
  public.admin_promote_manager(uuid, uuid),
  public.admin_demote_manager(uuid, uuid),
  public.admin_set_member_active(uuid, uuid, boolean),
  public.admin_set_business_active(uuid, boolean),
  public.admin_set_super_admin(uuid, boolean),
  public.admin_overview(),
  public.admin_audit_log(integer),
  public.bootstrap_super_admin(text),
  public.manager_set_rep_active(uuid, boolean)
to authenticated;
-- ohda_* internal helpers stay ungranted on purpose: definer RPCs run as
-- the owner and can still call them internally.

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant all on public.platform_admins, public.audit_log
             to service_role';
  end if;
end;
$$;

comment on table public.platform_admins is
  'Super admins. Written only by admin_set_super_admin()/bootstrap_super_admin() or the SQL editor; never by clients directly.';
comment on table public.audit_log is
  'Append-only record of administrative interventions (admin_* and manager_set_rep_active). Super admin reads; nobody writes directly.';
comment on column public.businesses.active is
  'False = business suspended by super admin: all members lose operational access via is_member/is_supplier/is_rep. Data is kept.';
comment on function public.admin_overview() is
  'Super-admin only platform overview (counts, businesses, users+memberships). The super admin''s only cross-business read window; no movements/balances/invite codes.';
comment on function public.bootstrap_super_admin(text) is
  'First-run only: grants super admin to the signed-in owner of p_email while platform_admins is empty. Permanently closed afterwards.';

-- ============================================================================
-- تعيين أول سوبر أدمن يدويًا (الطريقة الأكثر أمانًا — من SQL Editor)
-- ----------------------------------------------------------------------------
-- 1) سجّل حسابك في التطبيق بالإيميل بتاعك الأول (Sign up عادي).
-- 2) افتح Supabase Dashboard → SQL Editor، وشيل علامات التعليق من السطرين
--    اللي تحت، وبدّل الإيميل بإيميلك، وشغّلهم. مفيش باسورد في أي حتة:
--    التعيين بيتم بربط حسابك الموجود أصلًا، والباسورد بتاعك ما بيطلعش
--    بره Supabase Auth أبدًا.
-- 3) اتأكد: select * from public.platform_admins; لازم يظهر صف واحد بيك.
-- بعد كده أي سوبر أدمن إضافي يتعيّن من التطبيق بـ admin_set_super_admin،
-- ودالة bootstrap_super_admin بتتقفل لوحدها أول ما يبقى فيه سوبر أدمن.
--
-- insert into public.platform_admins (user_id, created_by)
-- select id, id from auth.users
-- where lower(email) = lower('you@example.com')
-- on conflict (user_id) do nothing;
-- ============================================================================
-- ===== 20261224020000_ohda_invoices.sql =====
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
-- ===== 20261224030000_ohda_auth_roles.sql =====
-- ============================================================================
-- عهدة — Google/email auth roles correction
-- Runs after init + permissions + invoices. Idempotent.
-- * youssefbadawy5002@gmail.com is always super admin (seeded in DB).
-- * No first-claim/bootstrap path.
-- * Super admin can add managers by email before they register.
-- * Manager can add distributors/reps by email before they register.
-- ============================================================================

alter table public.profiles
  add column if not exists is_super_admin boolean not null default false;
update public.profiles set is_super_admin = false where is_super_admin is null;
alter table public.profiles alter column is_super_admin set default false;
alter table public.profiles alter column is_super_admin set not null;

create table if not exists public.platform_admin_emails (
  email text primary key check (email = lower(btrim(email)) and position('@' in email) > 1),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.manager_grants (
  id uuid primary key default gen_random_uuid(),
  email text not null check (email = lower(btrim(email)) and position('@' in email) > 1),
  business_id uuid references public.businesses(id) on delete cascade,
  created_by uuid references auth.users(id) on delete set null,
  claimed_user_id uuid references auth.users(id) on delete set null,
  claimed_at timestamptz,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists uq_manager_grants_email_business
  on public.manager_grants(email, coalesce(business_id, '00000000-0000-0000-0000-000000000000'::uuid))
  where active;

create table if not exists public.rep_invites (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  email text not null check (email = lower(btrim(email)) and position('@' in email) > 1),
  created_by uuid references auth.users(id) on delete set null,
  claimed_user_id uuid references auth.users(id) on delete set null,
  claimed_at timestamptz,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (business_id, email)
);
create index if not exists idx_rep_invites_email on public.rep_invites(email) where active;
create index if not exists idx_manager_grants_email on public.manager_grants(email) where active;

insert into public.platform_admin_emails(email)
values ('youssefbadawy5002@gmail.com')
on conflict (email) do nothing;

alter table public.platform_admin_emails enable row level security;
alter table public.manager_grants enable row level security;
alter table public.rep_invites enable row level security;
revoke all on public.platform_admin_emails, public.manager_grants, public.rep_invites
  from public, anon, authenticated;

-- A client can never flip profiles.is_super_admin directly.
create or replace function public.guard_profile_super_admin()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.is_super_admin
       and coalesce(current_setting('ohda.admin_override', true), '') <> '1'
       and auth.uid() is not null then
      raise exception 'صلاحية السوبر أدمن لا تُمنح من التطبيق مباشرة'
        using errcode='42501', hint='super_admin_protected';
    end if;
  elsif new.is_super_admin is distinct from old.is_super_admin
       and coalesce(current_setting('ohda.admin_override', true), '') <> '1'
       and auth.uid() is not null then
    raise exception 'صلاحية السوبر أدمن لا تُغيّر مباشرة'
      using errcode='42501', hint='super_admin_protected';
  end if;
  return new;
end; $$;
drop trigger if exists trg_profiles_super_admin_guard on public.profiles;
create trigger trg_profiles_super_admin_guard
before insert or update on public.profiles
for each row execute function public.guard_profile_super_admin();

create or replace function public.ohda_normalize_email(p_email text)
returns text language plpgsql immutable set search_path='' as $$
declare v_email text := lower(btrim(coalesce(p_email,'')));
begin
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'اكتب إيميل صحيح' using errcode='22023', hint='invalid_email';
  end if;
  return v_email;
end; $$;

-- Apply every pending grant for one auth user. Internal only.
create or replace function public.ohda_sync_user_access(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_email text;
  v_name text;
  v_is_super boolean := false;
  v_can_manage boolean := false;
  r record;
begin
  select lower(u.email),
         nullif(btrim(coalesce(u.raw_user_meta_data->>'full_name',
                               u.raw_user_meta_data->>'display_name','')),'')
    into v_email, v_name
  from auth.users u where u.id = p_user_id;
  if v_email is null then
    return jsonb_build_object('is_super_admin', false, 'can_create_business', false);
  end if;

  perform public.ohda_set_admin_override();
  insert into public.profiles(id, display_name)
  values (p_user_id, v_name)
  on conflict (id) do update
    set display_name = coalesce(public.profiles.display_name, excluded.display_name),
        updated_at = now();

  if exists (select 1 from public.platform_admin_emails e where e.email=v_email) then
    insert into public.platform_admins(user_id, created_by)
    values (p_user_id, p_user_id) on conflict (user_id) do nothing;
  end if;
  v_is_super := exists (select 1 from public.platform_admins pa where pa.user_id=p_user_id);
  update public.profiles set is_super_admin=v_is_super, updated_at=now()
   where id=p_user_id and is_super_admin is distinct from v_is_super;

  -- Manager grants attached to a business become supplier memberships.
  for r in
    select g.* from public.manager_grants g
    where g.email=v_email and g.active and g.business_id is not null
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'supplier',v_name,true)
    on conflict (business_id,user_id) do update
      set role='supplier', active=true, updated_at=now();
    update public.manager_grants
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  -- Rep invites become rep memberships unless already a manager there.
  for r in
    select i.* from public.rep_invites i
    where i.email=v_email and i.active
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'rep',v_name,true)
    on conflict (business_id,user_id) do nothing;
    update public.rep_invites
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  v_can_manage := v_is_super
    or exists (select 1 from public.manager_grants g where g.email=v_email and g.active)
    or exists (select 1 from public.business_members bm
               where bm.user_id=p_user_id and bm.role='supplier' and bm.active);
  return jsonb_build_object(
    'user_id',p_user_id,'email',v_email,
    'is_super_admin',v_is_super,
    'can_create_business',v_can_manage);
end; $$;

create or replace function public.sync_my_access()
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  if auth.uid() is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  return public.ohda_sync_user_access(auth.uid());
end; $$;

create or replace function public.ohda_auth_user_sync()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  begin
    perform public.ohda_sync_user_access(new.id);
  exception when others then
    -- Auth creation must not fail because of app profile sync; app calls
    -- sync_my_access() after every sign-in as the repair path.
    null;
  end;
  return new;
end; $$;

do $$
begin
  if to_regclass('auth.users') is not null then
    begin
      execute 'drop trigger if exists ohda_on_auth_user_sync on auth.users';
      execute 'create trigger ohda_on_auth_user_sync
                 after insert or update of email on auth.users
                 for each row execute function public.ohda_auth_user_sync()';
    exception when insufficient_privilege then
      raise notice 'ohda: auth sync trigger not created; sync_my_access repairs on sign-in';
    end;
  end if;
end; $$;

-- Backfill every existing account, including Youssef if already registered.
do $$
declare r record;
begin
  for r in select id from auth.users loop
    perform public.ohda_sync_user_access(r.id);
  end loop;
end; $$;

-- Remove the old first-claim path completely.
drop function if exists public.bootstrap_super_admin(text);

-- Only super admin / granted manager can create a business. A rep cannot
-- bypass the hierarchy by creating his own activity.
create or replace function public.create_business(p_name text, p_display_name text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_uid uuid := auth.uid();
  v_business public.businesses;
  v_code text;
  v_attempt integer := 0;
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_access jsonb;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  v_access := public.ohda_sync_user_access(v_uid);
  if coalesce((v_access->>'can_create_business')::boolean,false) is not true then
    raise exception 'إنشاء نشاط للمديرين بس، اطلب من السوبر أدمن يضيفك مدير'
      using errcode='42501', hint='manager_only';
  end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 120 then
    raise exception 'اسم النشاط مطلوب' using errcode='22023', hint='invalid_name';
  end if;
  if p_display_name is null or char_length(btrim(p_display_name)) not between 1 and 80 then
    raise exception 'اسمك مطلوب' using errcode='22023', hint='invalid_display_name';
  end if;
  loop
    v_attempt := v_attempt + 1;
    select string_agg(substr(v_alphabet,
      (('x'||substr(md5(gen_random_uuid()::text),g*2-1,2))::bit(8)::integer % 31)+1,1),'')
      into v_code from generate_series(1,12) as g;
    begin
      insert into public.businesses(name,owner_id,invite_code)
      values (btrim(p_name),v_uid,v_code) returning * into v_business;
      exit;
    exception when unique_violation then
      if v_attempt >= 20 then
        raise exception 'تعذر إنشاء كود دعوة، حاول تاني'
          using errcode='P0001', hint='invite_code_generation_failed';
      end if;
    end;
  end loop;
  insert into public.business_members(business_id,user_id,role,display_name,active)
  values (v_business.id,v_uid,'supplier',btrim(p_display_name),true);
  perform public.ohda_set_admin_override();
  insert into public.profiles(id,display_name) values (v_uid,btrim(p_display_name))
  on conflict(id) do update set display_name=excluded.display_name,updated_at=now();
  return jsonb_build_object('business_id',v_business.id,'name',v_business.name,
    'invite_code',v_business.invite_code,'role','supplier');
end; $$;

-- Super admin adds a manager by email. Business is optional: without one,
-- the grant lets that person create his own activity as manager after signup.
create or replace function public.admin_add_manager(p_email text, p_business_id uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_actor uuid;
  v_email text;
  v_user_id uuid;
  v_grant public.manager_grants;
begin
  v_actor := public.ohda_require_super_admin();
  v_email := public.ohda_normalize_email(p_email);
  if p_business_id is not null and not exists
      (select 1 from public.businesses b where b.id=p_business_id) then
    raise exception 'النشاط مش موجود' using errcode='P0002', hint='business_not_found';
  end if;
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  insert into public.manager_grants(email,business_id,created_by,claimed_user_id,claimed_at,active)
  values (v_email,p_business_id,v_actor,v_user_id,
          case when v_user_id is null then null else now() end,true)
  on conflict (email, coalesce(business_id,'00000000-0000-0000-0000-000000000000'::uuid))
    where active
  do update set active=true, updated_at=now(),
                claimed_user_id=coalesce(public.manager_grants.claimed_user_id,excluded.claimed_user_id),
                claimed_at=coalesce(public.manager_grants.claimed_at,excluded.claimed_at)
  returning * into v_grant;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('admin_add_manager','manager_grant',v_grant.id::text,
    p_business_id,jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('id',v_grant.id,'email',v_email,
    'business_id',p_business_id,'pending',v_user_id is null,'user_id',v_user_id);
end; $$;

create or replace function public.admin_cancel_manager_grant(p_grant_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_grant public.manager_grants;
begin
  perform public.ohda_require_super_admin();
  update public.manager_grants set active=false,updated_at=now()
   where id=p_grant_id and active returning * into v_grant;
  if not found then
    raise exception 'دعوة المدير مش موجودة أو اتلغت' using errcode='P0002', hint='grant_not_found';
  end if;
  perform public.ohda_write_audit('admin_cancel_manager_grant','manager_grant',
    p_grant_id::text,v_grant.business_id,jsonb_build_object('changed',true));
  return jsonb_build_object('id',p_grant_id,'active',false);
end; $$;

create or replace function public.admin_add_super_admin_email(p_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_actor uuid; v_email text; v_user_id uuid;
begin
  v_actor := public.ohda_require_super_admin();
  v_email := public.ohda_normalize_email(p_email);
  insert into public.platform_admin_emails(email,created_by)
  values(v_email,v_actor) on conflict(email) do nothing;
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('admin_add_super_admin_email','user',
    coalesce(v_user_id::text,'pending'),null,
    jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('email',v_email,'pending',v_user_id is null,'user_id',v_user_id);
end; $$;

create or replace function public.admin_remove_super_admin_email(p_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_email text; v_user_id uuid;
begin
  perform public.ohda_require_super_admin();
  v_email := public.ohda_normalize_email(p_email);
  if v_email='youssefbadawy5002@gmail.com' then
    raise exception 'حساب مالك المنصة لا يمكن سحب السوبر أدمن منه'
      using errcode='42501', hint='owner_super_admin_protected';
  end if;
  delete from public.platform_admin_emails where email=v_email;
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  if v_user_id is not null then
    -- Explicit removal also removes a manually granted row, unless last admin.
    if (select count(*) from public.platform_admins) > 1 then
      delete from public.platform_admins where user_id=v_user_id;
    end if;
    perform public.ohda_sync_user_access(v_user_id);
  end if;
  perform public.ohda_write_audit('admin_remove_super_admin_email','user',
    coalesce(v_user_id::text,'pending'),null,jsonb_build_object('changed',true));
  return jsonb_build_object('email',v_email,'active',false);
end; $$;

-- Protect Youssef in the older grant/revoke RPC too, and keep profile in sync.
create or replace function public.admin_set_super_admin(p_user_id uuid, p_grant boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_uid uuid:=auth.uid(); v_is_admin boolean; v_total integer; v_changed boolean:=false; v_email text;
begin
  perform public.ohda_require_super_admin();
  if p_user_id is null or p_grant is null then
    raise exception 'حدد المستخدم والعملية' using errcode='22023', hint='invalid_params';
  end if;
  select lower(u.email) into v_email from auth.users u where u.id=p_user_id;
  if v_email is null then
    raise exception 'المستخدم مش موجود' using errcode='P0002', hint='user_not_found';
  end if;
  if not p_grant and v_email='youssefbadawy5002@gmail.com' then
    raise exception 'حساب مالك المنصة لا يمكن سحب السوبر أدمن منه'
      using errcode='42501', hint='owner_super_admin_protected';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('ohda:platform_admins',0));
  select exists(select 1 from public.platform_admins pa where pa.user_id=p_user_id) into v_is_admin;
  if p_grant and not v_is_admin then
    insert into public.platform_admins(user_id,created_by) values(p_user_id,v_uid)
    on conflict(user_id) do nothing; v_changed:=true;
  elsif not p_grant and v_is_admin then
    select count(*) into v_total from public.platform_admins;
    if v_total<=1 then
      raise exception 'مش هينفع تسحب آخر سوبر أدمن، عيّن واحد تاني الأول'
        using errcode='P0001', hint='last_super_admin';
    end if;
    delete from public.platform_admin_emails where email=v_email;
    delete from public.platform_admins where user_id=p_user_id; v_changed:=true;
  end if;
  perform public.ohda_sync_user_access(p_user_id);
  perform public.ohda_write_audit('admin_set_super_admin','user',p_user_id::text,null,
    jsonb_build_object('grant',p_grant,'changed',v_changed));
  return jsonb_build_object('user_id',p_user_id,'is_super_admin',p_grant,'changed',v_changed);
end; $$;

-- Manager adds distributor/rep by email to his own business.
create or replace function public.manager_add_rep(p_business_id uuid, p_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_uid uuid:=auth.uid(); v_email text; v_user_id uuid; v_invite public.rep_invites;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  if not public.is_supplier(p_business_id) then
    raise exception 'إضافة الموزعين للمدير صاحب النشاط بس'
      using errcode='42501', hint='manager_only';
  end if;
  v_email := public.ohda_normalize_email(p_email);
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  insert into public.rep_invites(business_id,email,created_by,claimed_user_id,claimed_at,active)
  values(p_business_id,v_email,v_uid,v_user_id,
         case when v_user_id is null then null else now() end,true)
  on conflict(business_id,email) do update
    set active=true,updated_at=now(),
        claimed_user_id=coalesce(public.rep_invites.claimed_user_id,excluded.claimed_user_id),
        claimed_at=coalesce(public.rep_invites.claimed_at,excluded.claimed_at)
  returning * into v_invite;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('manager_add_rep','rep_invite',v_invite.id::text,
    p_business_id,jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('id',v_invite.id,'email',v_email,
    'business_id',p_business_id,'pending',v_user_id is null,'user_id',v_user_id);
end; $$;

create or replace function public.manager_cancel_rep_invite(p_invite_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_invite public.rep_invites;
begin
  select i.* into v_invite from public.rep_invites i where i.id=p_invite_id;
  if not found or not public.is_supplier(v_invite.business_id) then
    raise exception 'دعوة الموزع مش موجودة في نشاطك' using errcode='P0002', hint='invite_not_found';
  end if;
  update public.rep_invites set active=false,updated_at=now() where id=p_invite_id;
  perform public.ohda_write_audit('manager_cancel_rep_invite','rep_invite',
    p_invite_id::text,v_invite.business_id,jsonb_build_object('changed',true));
  return jsonb_build_object('id',p_invite_id,'active',false);
end; $$;

create or replace function public.manager_pending_reps(p_business_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if not public.is_supplier(p_business_id) then
    raise exception 'القائمة دي لمدير النشاط بس' using errcode='42501', hint='manager_only';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id',i.id,'email',i.email,'pending',i.claimed_user_id is null,
      'created_at',i.created_at) order by i.created_at desc)
    from public.rep_invites i where i.business_id=p_business_id and i.active),'[]'::jsonb);
end; $$;

-- Extend overview with pending grants/invites while preserving old keys.
create or replace function public.admin_overview()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_result jsonb;
begin
  perform public.ohda_require_super_admin();
  select jsonb_build_object(
    'businesses_count',(select count(*) from public.businesses),
    'active_businesses_count',(select count(*) from public.businesses b where b.active),
    'managers_count',(select count(distinct bm.user_id) from public.business_members bm where bm.role='supplier' and bm.active),
    'reps_count',(select count(distinct bm.user_id) from public.business_members bm where bm.role='rep' and bm.active),
    'users_count',(select count(*) from auth.users),
    'super_admins_count',(select count(*) from public.platform_admins),
    'businesses',coalesce((select jsonb_agg(jsonb_build_object(
        'id',b.id,'name',b.name,'active',b.active,'owner_id',b.owner_id,
        'owner_name',(select p.display_name from public.profiles p where p.id=b.owner_id),
        'members_count',(select count(*) from public.business_members bm where bm.business_id=b.id),
        'managers_count',(select count(*) from public.business_members bm where bm.business_id=b.id and bm.role='supplier' and bm.active),
        'reps_count',(select count(*) from public.business_members bm where bm.business_id=b.id and bm.role='rep' and bm.active),
        'created_at',b.created_at) order by b.created_at) from public.businesses b),'[]'::jsonb),
    'users',coalesce((select jsonb_agg(jsonb_build_object(
        'id',u.id,'display_name',p.display_name,'email',u.email,
        'is_super_admin',pa.user_id is not null,'role',first_m.role,
        'active',first_m.active,'business_id',first_m.business_id,
        'memberships',coalesce(m.memberships,'[]'::jsonb),'created_at',u.created_at)
        order by u.created_at)
      from auth.users u
      left join public.profiles p on p.id=u.id
      left join public.platform_admins pa on pa.user_id=u.id
      left join lateral (select bm.role,bm.active,bm.business_id
        from public.business_members bm join public.businesses b on b.id=bm.business_id
        where bm.user_id=u.id order by b.created_at limit 1) first_m on true
      left join lateral (select jsonb_agg(jsonb_build_object(
          'business_id',bm.business_id,'business_name',b.name,
          'business_active',b.active,'role',bm.role,'active',bm.active)
          order by b.created_at) as memberships
        from public.business_members bm join public.businesses b on b.id=bm.business_id
        where bm.user_id=u.id) m on true),'[]'::jsonb),
    'pending_managers',coalesce((select jsonb_agg(jsonb_build_object(
        'id',g.id,'email',g.email,'business_id',g.business_id,
        'business_name',b.name,'pending',g.claimed_user_id is null,
        'created_at',g.created_at) order by g.created_at desc)
      from public.manager_grants g left join public.businesses b on b.id=g.business_id
      where g.active),'[]'::jsonb),
    'pending_reps',coalesce((select jsonb_agg(jsonb_build_object(
        'id',i.id,'email',i.email,'business_id',i.business_id,
        'business_name',b.name,'pending',i.claimed_user_id is null,
        'created_at',i.created_at) order by i.created_at desc)
      from public.rep_invites i join public.businesses b on b.id=i.business_id
      where i.active),'[]'::jsonb),
    'super_admin_emails',coalesce((select jsonb_agg(e.email order by e.created_at)
      from public.platform_admin_emails e),'[]'::jsonb)
  ) into v_result;
  return v_result;
end; $$;

revoke execute on function
  public.ohda_normalize_email(text),
  public.ohda_sync_user_access(uuid),
  public.ohda_auth_user_sync(),
  public.guard_profile_super_admin()
from public, anon, authenticated;
revoke execute on function
  public.sync_my_access(),
  public.admin_add_manager(text,uuid),
  public.admin_cancel_manager_grant(uuid),
  public.admin_add_super_admin_email(text),
  public.admin_remove_super_admin_email(text),
  public.manager_add_rep(uuid,text),
  public.manager_cancel_rep_invite(uuid),
  public.manager_pending_reps(uuid)
from public, anon, authenticated;
grant execute on function
  public.sync_my_access(),
  public.admin_add_manager(text,uuid),
  public.admin_cancel_manager_grant(uuid),
  public.admin_add_super_admin_email(text),
  public.admin_remove_super_admin_email(text),
  public.manager_add_rep(uuid,text),
  public.manager_cancel_rep_invite(uuid),
  public.manager_pending_reps(uuid)
to authenticated;

do $$ begin
  if exists(select 1 from pg_roles where rolname='service_role') then
    execute 'grant all on public.platform_admin_emails, public.manager_grants, public.rep_invites to service_role';
  end if;
end; $$;

comment on table public.platform_admin_emails is
  'Emails that are always super admin; seeded with platform owner. Written only by super-admin RPCs/SQL editor.';
comment on table public.manager_grants is
  'Manager grants by email, including before signup; optional business attachment.';
comment on table public.rep_invites is
  'Distributor/rep invites by email per business, including before signup.';
-- ===== 20261224040000_ohda_app_updates.sql =====
-- ============================================================================
-- عهدة — internal app updates
-- Runs after init + permissions + invoices + auth roles. Idempotent.
-- * app_releases is the trusted release metadata source.
-- * Anyone may read PUBLISHED releases only (needed before sign-in).
-- * Only a super admin may create/update/delete release metadata.
-- * Every write is audited. APK binaries live outside Supabase; the row
--   stores the public HTTPS URL plus SHA-256 verified by the app.
-- ============================================================================

create table if not exists public.app_releases (
  id uuid primary key default gen_random_uuid(),
  version text not null check (version ~ '^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$'),
  build_number integer not null check (build_number > 0),
  min_version text check (
    min_version is null
    or min_version ~ '^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$'
  ),
  min_build_number integer not null default 0 check (min_build_number >= 0),
  force_update boolean not null default false,
  download_url text not null check (download_url ~ '^https://[^[:space:]]+$'),
  sha256 text not null check (sha256 ~ '^[a-f0-9]{64}$'),
  size_bytes bigint check (size_bytes is null or size_bytes > 0),
  release_notes jsonb not null default '[]'::jsonb
    check (jsonb_typeof(release_notes) = 'array'),
  published boolean not null default false,
  published_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (version, build_number)
);

create index if not exists idx_app_releases_published_build
  on public.app_releases (published, build_number desc, published_at desc);

create or replace function public.ohda_validate_app_release()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_note jsonb;
  v_category text;
  v_text text;
begin
  new.version := btrim(new.version);
  new.min_version := nullif(btrim(coalesce(new.min_version, '')), '');
  new.download_url := btrim(new.download_url);
  new.sha256 := lower(btrim(new.sha256));

  if new.published
     and new.download_url like '%github.com/badawy-cloud/ohda/releases/%' then
    raise exception 'رابط الإصدار المنشور لازم يكون عامًا، مش من ريبو الكود الخاص'
      using errcode = '22023', hint = 'private_release_url';
  end if;

  for v_note in select value from jsonb_array_elements(new.release_notes)
  loop
    if jsonb_typeof(v_note) <> 'object' then
      raise exception 'كل ملاحظة إصدار لازم تكون object فيه category وtext'
        using errcode = '22023', hint = 'invalid_release_note';
    end if;
    v_category := lower(coalesce(v_note->>'category', ''));
    v_text := btrim(coalesce(v_note->>'text', ''));
    if v_category not in ('addition', 'update', 'fix', 'security')
       or char_length(v_text) not between 1 and 500 then
      raise exception 'ملاحظة إصدار غير صالحة: التصنيف لازم إضافة/تحديث/إصلاح/تحديث أمني والنص مطلوب'
        using errcode = '22023', hint = 'invalid_release_note';
    end if;
  end loop;

  if tg_op = 'INSERT' then
    new.created_by := coalesce(auth.uid(), new.created_by);
    new.created_at := coalesce(new.created_at, now());
  end if;
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  new.updated_at := now();
  if new.published and new.published_at is null then
    new.published_at := now();
  elsif not new.published then
    new.published_at := null;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_app_releases_validate on public.app_releases;
create trigger trg_app_releases_validate
before insert or update on public.app_releases
for each row execute function public.ohda_validate_app_release();

create or replace function public.ohda_audit_app_release()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.app_releases;
  v_action text;
begin
  if tg_op = 'DELETE' then
    v_row := old;
    v_action := 'app_release_deleted';
  elsif tg_op = 'INSERT' then
    v_row := new;
    v_action := 'app_release_created';
  else
    v_row := new;
    v_action := 'app_release_updated';
  end if;

  insert into public.audit_log (
    actor_id, action, target_type, target_id, business_id, details
  ) values (
    auth.uid(),
    v_action,
    'app_release',
    v_row.id::text,
    null,
    jsonb_build_object(
      'version', v_row.version,
      'build_number', v_row.build_number,
      'published', v_row.published,
      'force_update', v_row.force_update,
      'min_version', v_row.min_version,
      'min_build_number', v_row.min_build_number
    )
  );

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_app_releases_audit on public.app_releases;
create trigger trg_app_releases_audit
after insert or update or delete on public.app_releases
for each row execute function public.ohda_audit_app_release();

alter table public.app_releases enable row level security;

drop policy if exists ohda_app_releases_select on public.app_releases;
drop policy if exists ohda_app_releases_select_anon on public.app_releases;
create policy ohda_app_releases_select_anon on public.app_releases
  for select to anon
  using (published);

drop policy if exists ohda_app_releases_select_authenticated
  on public.app_releases;
create policy ohda_app_releases_select_authenticated on public.app_releases
  for select to authenticated
  using (published or public.is_super_admin());

drop policy if exists ohda_app_releases_insert on public.app_releases;
create policy ohda_app_releases_insert on public.app_releases
  for insert to authenticated
  with check (public.is_super_admin());

drop policy if exists ohda_app_releases_update on public.app_releases;
create policy ohda_app_releases_update on public.app_releases
  for update to authenticated
  using (public.is_super_admin())
  with check (public.is_super_admin());

drop policy if exists ohda_app_releases_delete on public.app_releases;
create policy ohda_app_releases_delete on public.app_releases
  for delete to authenticated
  using (public.is_super_admin());

revoke all on public.app_releases from public, anon, authenticated;
grant select on public.app_releases to anon, authenticated;
grant insert, update, delete on public.app_releases to authenticated;

revoke execute on function
  public.ohda_validate_app_release(),
  public.ohda_audit_app_release()
from public, anon, authenticated;

do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant all on public.app_releases to service_role';
  end if;
end; $$;

comment on table public.app_releases is
  'Trusted Ohda release metadata. Public read for published rows; super-admin-only writes; app verifies SHA-256 before installing the public APK.';
comment on column public.app_releases.download_url is
  'Public HTTPS APK URL. Must not point at the private source repository.';
comment on column public.app_releases.sha256 is
  'Lowercase SHA-256 of the APK, verified in-app before Android installer opens.';
-- ===== 20261224050000_ohda_field_sales.sql =====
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
                      'order_edited',
                      -- shop invoice types (20261231010000); listed here too so
                      -- re-running ohda-all.sql does not fail validating rows
                      -- that already carry them
                      'shop_invoice_assigned', 'shop_invoice_collected'));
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
  public.adjust_customer_debt(uuid, uuid, bigint, text, timestamptz,
                              uuid),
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
  public.adjust_customer_debt(uuid, uuid, bigint, text, timestamptz,
                              uuid),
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

-- 20261224060000_ohda_notification_outbox_claim.sql
-- عهدة: claim آمن لطابور إشعارات FCM.
-- Edge Function `send-push` تنادي claim_notification_events بـservice_role فقط،
-- ثم ترسل عبر FCM HTTP v1 وتحدّث status/attempts/sent_at/error/next_attempt_at.
-- لا أسرار هنا: FCM service account وسر الاستدعاء في Edge Function secrets فقط.

alter table public.notification_events
  add column if not exists claimed_at timestamptz,
  add column if not exists next_attempt_at timestamptz;

alter table public.notification_events
  drop constraint if exists notification_events_status_check;
alter table public.notification_events
  add constraint notification_events_status_check
  check (status in ('pending', 'processing', 'sent', 'failed'));

create index if not exists idx_notification_events_claimable
  on public.notification_events (status, next_attempt_at, created_at)
  where status in ('pending', 'processing', 'failed');

create or replace function public.claim_notification_events(
  p_limit integer default 50,
  p_lease_seconds integer default 300
)
returns setof public.notification_events
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_lease integer := least(greatest(coalesce(p_lease_seconds, 300), 30), 3600);
begin
  return query
  with picked as (
    select e.id
    from public.notification_events e
    where e.attempts < 8
      and (
        (e.status in ('pending', 'failed')
          and (e.next_attempt_at is null or e.next_attempt_at <= now()))
        or
        (e.status = 'processing'
          and (e.claimed_at is null
            or e.claimed_at <= now() - make_interval(secs => v_lease)))
      )
    order by e.created_at, e.id
    for update skip locked
    limit v_limit
  )
  update public.notification_events e
     set status = 'processing',
         claimed_at = now(),
         attempts = e.attempts + 1,
         updated_at = now(),
         error = null
    from picked
   where e.id = picked.id
  returning e.*;
end;
$$;

revoke all on function public.claim_notification_events(integer, integer)
  from public, anon, authenticated;
grant execute on function public.claim_notification_events(integer, integer)
  to service_role;

comment on function public.claim_notification_events(integer, integer) is
  'Atomic FCM outbox claim for the send-push Edge Function (service_role only).';

-- ===== 20261224070000_ohda_product_codes.sql =====
-- كود قصير فريد لكل صنف داخل النشاط: P-001, P-002, ...
-- Idempotent: آمن لإعادة التشغيل ضمن ohda-all.sql.

alter table public.products
  add column if not exists sku text;

-- تطبيع الأكواد الموجودة، وحل التكرار غير الحساس لحالة الأحرف
-- بإبقاء الأقدم وإعادة توليد الباقي.
update public.products
   set sku = upper(btrim(sku))
 where sku is not null
   and sku <> upper(btrim(sku));

with ranked as (
  select id,
         row_number() over (
           partition by business_id, upper(btrim(sku))
           order by created_at, id
         ) as rn
    from public.products
   where nullif(btrim(coalesce(sku, '')), '') is not null
)
update public.products p
   set sku = null
  from ranked r
 where p.id = r.id and r.rn > 1;

update public.products
   set sku = null
 where nullif(btrim(coalesce(sku, '')), '') is null
   and sku is not null;

-- توليد للأصناف الحالية بلا كود، مع تجنب أي P-### مستخدم.
do $$
declare
  r record;
  v_next integer;
  v_code text;
begin
  for r in
    select id, business_id
      from public.products
     where sku is null
     order by business_id, created_at, id
  loop
    perform pg_advisory_xact_lock(hashtext('ohda-product-code:' || r.business_id::text));
    select coalesce(max((substring(sku from '^P-([0-9]+)$'))::integer), 0) + 1
      into v_next
      from public.products
     where business_id = r.business_id
       and sku ~ '^P-[0-9]+$';
    loop
      v_code := 'P-' || lpad(v_next::text, 3, '0');
      exit when not exists (
        select 1 from public.products
         where business_id = r.business_id
           and upper(sku) = v_code
      );
      v_next := v_next + 1;
    end loop;
    update public.products set sku = v_code where id = r.id;
  end loop;
end;
$$;

create unique index if not exists uq_products_business_sku_ci
  on public.products (business_id, upper(btrim(sku)))
  where sku is not null;

create or replace function public.ohda_assign_product_code()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_next integer;
  v_code text;
begin
  new.sku := nullif(upper(btrim(coalesce(new.sku, ''))), '');
  if new.sku is not null then
    return new;
  end if;

  perform pg_advisory_xact_lock(
    hashtext('ohda-product-code:' || new.business_id::text));

  select coalesce(max((substring(sku from '^P-([0-9]+)$'))::integer), 0) + 1
    into v_next
    from public.products
   where business_id = new.business_id
     and sku ~ '^P-[0-9]+$';

  loop
    v_code := 'P-' || lpad(v_next::text, 3, '0');
    exit when not exists (
      select 1 from public.products
       where business_id = new.business_id
         and upper(sku) = v_code
    );
    v_next := v_next + 1;
  end loop;

  new.sku := v_code;
  return new;
end;
$$;

drop trigger if exists ohda_assign_product_code on public.products;
create trigger ohda_assign_product_code
  before insert or update of sku, business_id on public.products
  for each row execute function public.ohda_assign_product_code();

comment on column public.products.sku is
  'Short unique product code within the business, e.g. P-001. Auto-generated when empty.';

-- ===== 20261224080000_ohda_product_edit.sql =====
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

-- Grants/invites apply once. After claim, demotion/suspension must stick.
create or replace function public.ohda_sync_user_access(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_email text;
  v_name text;
  v_is_super boolean := false;
  v_can_manage boolean := false;
  r record;
begin
  select lower(u.email),
         nullif(btrim(coalesce(u.raw_user_meta_data->>'full_name',
                               u.raw_user_meta_data->>'display_name','')),'')
    into v_email, v_name
  from auth.users u where u.id = p_user_id;
  if v_email is null then
    return jsonb_build_object('is_super_admin', false, 'can_create_business', false);
  end if;

  perform public.ohda_set_admin_override();
  insert into public.profiles(id, display_name)
  values (p_user_id, v_name)
  on conflict (id) do update
    set display_name = coalesce(public.profiles.display_name, excluded.display_name),
        updated_at = now();

  if exists (select 1 from public.platform_admin_emails e where e.email=v_email) then
    insert into public.platform_admins(user_id, created_by)
    values (p_user_id, p_user_id) on conflict (user_id) do nothing;
  end if;
  v_is_super := exists (select 1 from public.platform_admins pa where pa.user_id=p_user_id);
  update public.profiles set is_super_admin=v_is_super, updated_at=now()
   where id=p_user_id and is_super_admin is distinct from v_is_super;

  -- Manager grants attached to a business become supplier memberships.
  for r in
    select g.* from public.manager_grants g
    where g.email=v_email and g.active and g.business_id is not null and g.claimed_at is null
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'supplier',v_name,true)
    on conflict (business_id,user_id) do update
      set role='supplier', active=true, updated_at=now();
    update public.manager_grants
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  -- Rep invites become rep memberships unless already a manager there.
  for r in
    select i.* from public.rep_invites i
    where i.email=v_email and i.active and i.claimed_at is null
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'rep',v_name,true)
    on conflict (business_id,user_id) do nothing;
    update public.rep_invites
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  v_can_manage := v_is_super
    or exists (select 1 from public.manager_grants g where g.email=v_email and g.active)
    or exists (select 1 from public.business_members bm
               where bm.user_id=p_user_id and bm.role='supplier' and bm.active);
  return jsonb_build_object(
    'user_id',p_user_id,'email',v_email,
    'is_super_admin',v_is_super,
    'can_create_business',v_can_manage);
end; $$;


-- ===== 20261224110000_ohda_delivery_order_price.sql =====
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

-- دليل أعضاء النشاط مع الإيميل لشاشة «الفريق والمناديب».
-- الإيميلات في auth.users ولا تُعرض إلا لمدير النشاط أو السوبر أدمن؛
-- المندوب يحصل على القائمة بلا إيميلات الآخرين (إيميله هو فقط).
create or replace function public.business_member_directory(p_business_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_can_see_emails boolean;
begin
  if auth.uid() is null
     or not public.is_member(p_business_id) then
    raise exception 'النشاط مش متاح لحسابك'
      using errcode = '42501', hint = 'business_not_member';
  end if;

  v_can_see_emails := public.ohda_is_manager_or_super(p_business_id);

  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'user_id', bm.user_id,
      'display_name', bm.display_name,
      'email', case
        when v_can_see_emails or bm.user_id = auth.uid() then u.email
        else null
      end,
      'role', bm.role,
      'active', bm.active
    ) order by bm.created_at)
    from public.business_members bm
    left join auth.users u on u.id = bm.user_id
    where bm.business_id = p_business_id
  ), '[]'::jsonb);
end;
$$;

revoke execute on function public.business_member_directory(uuid)
  from public, anon;
grant execute on function public.business_member_directory(uuid)
  to authenticated;

comment on function public.business_member_directory(uuid) is
  'Business roster for the team tab. Emails are visible to the business manager/super admin, and each member always sees their own email; reps never receive other members emails.';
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

revoke execute on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) from public, anon;
revoke execute on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) from public, anon;
grant execute on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) to authenticated;
grant execute on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) to authenticated;

comment on function public.submit_shop_invoice(uuid,date,uuid,text,text,bigint,jsonb,text,text,text,uuid,timestamptz) is
  'Manual shop invoice from shop goods, handwritten items or photo+value; never deducts car custody.';
comment on function public.settle_shop_invoice(uuid,bigint,text,text,timestamptz) is
  'One-time shop invoice settlement: cash/transfer/credit/partial; unpaid part increases customer debt once.';

-- تصليب صلاحيات: إيميل مؤكد، دعوات المسجلين، إلغاء فعلي، حركات المندوب.

create or replace function public.ohda_sync_user_access(p_user_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_email text;
  v_name text;
  v_is_super boolean := false;
  v_can_manage boolean := false;
  r record;
begin
  select lower(u.email),
         nullif(btrim(coalesce(u.raw_user_meta_data->>'full_name',
                               u.raw_user_meta_data->>'display_name','')),'')
    into v_email, v_name
  from auth.users u where u.id = p_user_id and u.email_confirmed_at is not null;
  if v_email is null then
    return jsonb_build_object('is_super_admin', false, 'can_create_business', false);
  end if;

  perform public.ohda_set_admin_override();
  insert into public.profiles(id, display_name)
  values (p_user_id, v_name)
  on conflict (id) do update
    set display_name = coalesce(public.profiles.display_name, excluded.display_name),
        updated_at = now();

  if exists (select 1 from public.platform_admin_emails e where e.email=v_email) then
    insert into public.platform_admins(user_id, created_by)
    values (p_user_id, p_user_id) on conflict (user_id) do nothing;
  end if;
  v_is_super := exists (select 1 from public.platform_admins pa where pa.user_id=p_user_id);
  update public.profiles set is_super_admin=v_is_super, updated_at=now()
   where id=p_user_id and is_super_admin is distinct from v_is_super;

  -- Manager grants attached to a business become supplier memberships.
  for r in
    select g.* from public.manager_grants g
    where g.email=v_email and g.active and g.business_id is not null and g.claimed_at is null
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'supplier',v_name,true)
    on conflict (business_id,user_id) do update
      set role='supplier', active=true, updated_at=now();
    update public.manager_grants
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  -- Rep invites become rep memberships unless already a manager there.
  for r in
    select i.* from public.rep_invites i
    where i.email=v_email and i.active and i.claimed_at is null
  loop
    insert into public.business_members(business_id,user_id,role,display_name,active)
    values (r.business_id,p_user_id,'rep',v_name,true)
    on conflict (business_id,user_id) do update
      set active=true, updated_at=now()
      where public.business_members.role='rep';
    update public.rep_invites
       set claimed_user_id=p_user_id, claimed_at=coalesce(claimed_at,now()), updated_at=now()
     where id=r.id;
  end loop;

  v_can_manage := v_is_super
    or exists (select 1 from public.manager_grants g
               where g.email=v_email and g.active
                 and g.business_id is null and g.claimed_at is null)
    or exists (select 1 from public.business_members bm
               join public.businesses b on b.id=bm.business_id
               where bm.user_id=p_user_id and bm.role='supplier'
                 and bm.active and b.active);
  return jsonb_build_object(
    'user_id',p_user_id,'email',v_email,
    'is_super_admin',v_is_super,
    'can_create_business',v_can_manage);
end; $$;

do $$
begin
  if to_regclass('auth.users') is not null then
    begin
      execute 'drop trigger if exists ohda_on_auth_user_sync on auth.users';
      execute 'create trigger ohda_on_auth_user_sync
                 after insert or update of email, email_confirmed_at on auth.users
                 for each row execute function public.ohda_auth_user_sync()';
    exception when insufficient_privilege then
      raise notice 'ohda: auth sync trigger not created';
    end;
  end if;
end; $$;

create or replace function public.create_business(p_name text, p_display_name text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_uid uuid := auth.uid();
  v_business public.businesses;
  v_code text;
  v_attempt integer := 0;
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_access jsonb;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  v_access := public.ohda_sync_user_access(v_uid);
  if coalesce((v_access->>'can_create_business')::boolean,false) is not true then
    raise exception 'إنشاء نشاط للمديرين بس، اطلب من السوبر أدمن يضيفك مدير'
      using errcode='42501', hint='manager_only';
  end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 120 then
    raise exception 'اسم النشاط مطلوب' using errcode='22023', hint='invalid_name';
  end if;
  if p_display_name is null or char_length(btrim(p_display_name)) not between 1 and 80 then
    raise exception 'اسمك مطلوب' using errcode='22023', hint='invalid_display_name';
  end if;
  loop
    v_attempt := v_attempt + 1;
    select string_agg(substr(v_alphabet,
      (('x'||substr(md5(gen_random_uuid()::text),g*2-1,2))::bit(8)::integer % 31)+1,1),'')
      into v_code from generate_series(1,12) as g;
    begin
      insert into public.businesses(name,owner_id,invite_code)
      values (btrim(p_name),v_uid,v_code) returning * into v_business;
      exit;
    exception when unique_violation then
      if v_attempt >= 20 then
        raise exception 'تعذر إنشاء كود دعوة، حاول تاني'
          using errcode='P0001', hint='invite_code_generation_failed';
      end if;
    end;
  end loop;
  insert into public.business_members(business_id,user_id,role,display_name,active)
  values (v_business.id,v_uid,'supplier',btrim(p_display_name),true);
  update public.manager_grants
     set active=false, claimed_user_id=v_uid, claimed_at=now(), updated_at=now()
   where email=lower(coalesce(v_access->>'email',''))
     and business_id is null and active and claimed_at is null;
  perform public.ohda_set_admin_override();
  insert into public.profiles(id,display_name) values (v_uid,btrim(p_display_name))
  on conflict(id) do update set display_name=excluded.display_name,updated_at=now();
  return jsonb_build_object('business_id',v_business.id,'name',v_business.name,
    'invite_code',v_business.invite_code,'role','supplier');
end; $$;

create or replace function public.admin_add_manager(p_email text, p_business_id uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_actor uuid;
  v_email text;
  v_user_id uuid;
  v_grant public.manager_grants;
begin
  v_actor := public.ohda_require_super_admin();
  v_email := public.ohda_normalize_email(p_email);
  if p_business_id is not null and not exists
      (select 1 from public.businesses b where b.id=p_business_id) then
    raise exception 'النشاط مش موجود' using errcode='P0002', hint='business_not_found';
  end if;
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  insert into public.manager_grants(email,business_id,created_by,claimed_user_id,claimed_at,active)
  values (v_email,p_business_id,v_actor,null,null,true)
  on conflict (email, coalesce(business_id,'00000000-0000-0000-0000-000000000000'::uuid))
    where active
  do update set active=true, updated_at=now(),
                claimed_user_id=null, claimed_at=null
  returning * into v_grant;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('admin_add_manager','manager_grant',v_grant.id::text,
    p_business_id,jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('id',v_grant.id,'email',v_email,
    'business_id',p_business_id,'pending',v_user_id is null,'user_id',v_user_id);
end; $$;

create or replace function public.admin_cancel_manager_grant(p_grant_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_grant public.manager_grants;
begin
  perform public.ohda_require_super_admin();
  update public.manager_grants set active=false,updated_at=now()
   where id=p_grant_id and active returning * into v_grant;
  if not found then
    raise exception 'دعوة المدير مش موجودة أو اتلغت' using errcode='P0002', hint='grant_not_found';
  end if;
  if v_grant.business_id is not null and v_grant.claimed_user_id is not null then
    perform public.ohda_set_admin_override();
    update public.business_members set role='rep', updated_at=now()
     where business_id=v_grant.business_id
       and user_id=v_grant.claimed_user_id and role='supplier';
  end if;
  perform public.ohda_write_audit('admin_cancel_manager_grant','manager_grant',
    p_grant_id::text,v_grant.business_id,jsonb_build_object('changed',true));
  return jsonb_build_object('id',p_grant_id,'active',false);
end; $$;

create or replace function public.manager_add_rep(p_business_id uuid, p_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_uid uuid:=auth.uid(); v_email text; v_user_id uuid; v_invite public.rep_invites;
begin
  if v_uid is null then
    raise exception 'لازم تسجل دخول الأول' using errcode='42501', hint='not_authenticated';
  end if;
  if not public.is_supplier(p_business_id) then
    raise exception 'إضافة الموزعين للمدير صاحب النشاط بس'
      using errcode='42501', hint='manager_only';
  end if;
  v_email := public.ohda_normalize_email(p_email);
  select u.id into v_user_id from auth.users u where lower(u.email)=v_email;
  insert into public.rep_invites(business_id,email,created_by,claimed_user_id,claimed_at,active)
  values(p_business_id,v_email,v_uid,null,null,true)
  on conflict(business_id,email) do update
    set active=true,updated_at=now(),
        claimed_user_id=null, claimed_at=null
  returning * into v_invite;
  if v_user_id is not null then perform public.ohda_sync_user_access(v_user_id); end if;
  perform public.ohda_write_audit('manager_add_rep','rep_invite',v_invite.id::text,
    p_business_id,jsonb_build_object('pending',v_user_id is null,'changed',true));
  return jsonb_build_object('id',v_invite.id,'email',v_email,
    'business_id',p_business_id,'pending',true);
end; $$;

create or replace function public.manager_cancel_rep_invite(p_invite_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_invite public.rep_invites;
begin
  select i.* into v_invite from public.rep_invites i where i.id=p_invite_id;
  if not found or not public.is_supplier(v_invite.business_id) then
    raise exception 'دعوة الموزع مش موجودة في نشاطك' using errcode='P0002', hint='invite_not_found';
  end if;
  update public.rep_invites set active=false,updated_at=now() where id=p_invite_id;
  if v_invite.claimed_user_id is not null then
    perform public.ohda_set_admin_override();
    update public.business_members set active=false, updated_at=now()
     where business_id=v_invite.business_id
       and user_id=v_invite.claimed_user_id and role='rep';
  end if;
  perform public.ohda_write_audit('manager_cancel_rep_invite','rep_invite',
    p_invite_id::text,v_invite.business_id,jsonb_build_object('changed',true));
  return jsonb_build_object('id',p_invite_id,'active',false);
end; $$;

create or replace function public.admin_demote_manager(
  p_user_id uuid, p_business_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_member       public.business_members;
  v_is_owner     boolean;
  v_other_active integer;
  v_prev_role    text;
begin
  perform public.ohda_require_super_admin();
  if p_user_id is null or p_business_id is null then
    raise exception 'حدد المستخدم والنشاط'
      using errcode = '22023', hint = 'invalid_params';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('ohda:business:' || p_business_id::text, 0));

  select bm.* into v_member
  from public.business_members bm
  where bm.business_id = p_business_id and bm.user_id = p_user_id
  for update;
  if not found then
    raise exception 'المستخدم مش عضو في النشاط ده'
      using errcode = 'P0002', hint = 'member_not_found';
  end if;
  v_prev_role := v_member.role;

  select exists (
    select 1 from public.businesses b
    where b.id = p_business_id and b.owner_id = p_user_id
  ) into v_is_owner;

  if v_member.role = 'supplier' and v_member.active then
    select count(*) into v_other_active
    from public.business_members bm
    where bm.business_id = p_business_id
      and bm.role = 'supplier' and bm.active
      and bm.user_id <> p_user_id;
    if v_other_active = 0 then
      raise exception 'مش هينفع تنزّل آخر مدير نشط في النشاط، رقّي مدير تاني الأول'
        using errcode = 'P0001', hint = 'last_active_manager';
    end if;
  end if;

  perform public.ohda_set_admin_override();
  update public.manager_grants g set active=false, updated_at=now()
   where g.business_id=p_business_id and g.active
     and (g.claimed_user_id=p_user_id
          or g.email=(select lower(u.email) from auth.users u where u.id=p_user_id));
  update public.business_members
     set role = 'rep', updated_at = now()
   where business_id = p_business_id and user_id = p_user_id
   returning * into v_member;

  perform public.ohda_write_audit(
    'admin_demote_manager', 'user', p_user_id::text, p_business_id,
    jsonb_build_object(
      'previous_role', v_prev_role,
      'active', v_member.active,
      'was_owner', v_is_owner,
      'changed', v_prev_role <> 'rep'));

  return jsonb_build_object(
    'user_id', p_user_id, 'business_id', p_business_id,
    'role', 'rep', 'active', v_member.active, 'was_owner', v_is_owner);
end;
$$;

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
    perform public.ohda_assert_day_open(
      old.business_id, old.rep_id, new.expense_date);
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
    perform public.ohda_assert_day_open(
      old.business_id, old.rep_id, old.expense_date);
    return new;
  end if;
  raise exception 'مش مسموح تعدل المصروف ده'
    using errcode = '42501', hint = 'not_authorized';
end;
$$;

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

  v_unit_price := (select u.price_piasters from public.product_units u
      where u.product_id = p_product_id and u.unit_kind = 'piece');
  if p_unit_price_piasters is not null and v_unit_price is not null
     and p_unit_price_piasters <> v_unit_price then
    raise exception 'سعر الحركة من وحدات البيع المعتمدة'
      using errcode = '22023', hint = 'movement_price_mismatch';
  end if;
  v_total := case when v_unit_price is not null
         then abs(p_quantity_pieces)::bigint * v_unit_price end;
  if p_total_amount_piasters is not null and v_total is not null
     and p_total_amount_piasters <> v_total then
    raise exception 'إجمالي الحركة بيتحسب من السعر المعتمد'
      using errcode = '22023', hint = 'movement_total_mismatch';
  end if;
  if p_movement_type = 'customer_return'
     and not public.is_supplier(p_business_id) then
    select coalesce(sum(case when m.type='sale' then m.quantity
                             when m.type='customer_return' then -m.quantity
                             else 0 end),0)::bigint
      into v_available
    from public.movements m
    where m.business_id=p_business_id and m.rep_id=p_rep_id
      and m.product_id=p_product_id and m.type in ('sale','customer_return');
    if p_quantity_pieces::bigint > greatest(v_available,0) then
      raise exception 'مرتجع العميل أكبر من اللي اتباع من الصنف ده'
        using errcode = 'P0001', hint = 'return_exceeds_sales';
    end if;
  end if;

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
                 and v_orig.created_by = v_uid
                 and v_orig.type <> 'adjustment'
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

update public.manager_grants g
   set claimed_user_id=null, claimed_at=null, updated_at=now()
 where g.active and g.business_id is not null and g.claimed_at is not null
   and not exists (select 1 from public.business_members bm
                   join auth.users u on u.id=bm.user_id
                   where bm.business_id=g.business_id
                     and lower(u.email)=g.email and bm.role='supplier');
update public.rep_invites i
   set claimed_user_id=null, claimed_at=null, updated_at=now()
 where i.active and i.claimed_at is not null
   and not exists (select 1 from public.business_members bm
                   join auth.users u on u.id=bm.user_id
                   where bm.business_id=i.business_id
                     and lower(u.email)=i.email);
-- حذف العملاء وتصفير السوبر أدمن (طلب يوسف 2026-12-29)
-- المدير: مسح كل عملاء نشاطه. المندوب: عميل عميل (بتوعه بس).
-- السوبر: تصفير كل قسم بزر لوحده، مفيش زر كله مع بعضه.

-- السماح للحذف المقصود بتجاوز حراس السجلات الثابتة داخل RPC بس.
create or replace function public.guard_field_immutable()
returns trigger language plpgsql set search_path = '' as $$
begin
  if coalesce(current_setting('ohda.reset', true), '') = '1' then
    return old;
  end if;
  raise exception '% سجل ثابت لا يُعدّل ولا يُحذف', tg_table_name
    using errcode = '42501', hint = 'field_record_immutable';
end;
$$;

create or replace function public.guard_order_item_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if coalesce(current_setting('ohda.reset', true), '') = '1' then
    return old;
  end if;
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

create or replace function public.is_business_manager(p_business_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.business_members bm
    where bm.business_id = p_business_id and bm.user_id = auth.uid()
      and bm.role = 'supplier' and bm.active
  );
$$;

-- مسح عميل واحد وكل سجلاته. المندوب بتوعه بس، المدير/السوبر أي عميل في النشاط.
create or replace function public.delete_customer(p_business_id uuid, p_customer_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_assigned uuid;
begin
  select assigned_rep_id into v_assigned from public.customers
   where business_id = p_business_id and id = p_customer_id;
  if not found then raise exception 'العميل مش موجود'; end if;
  if not (public.is_super_admin() or public.is_business_manager(p_business_id)
          or (public.is_rep(p_business_id) and v_assigned = auth.uid())) then
    raise exception 'مفيش صلاحية تمسح العميل ده' using errcode = '42501';
  end if;
  perform set_config('ohda.reset', '1', true);
  delete from public.customer_ledger where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.order_items where order_id in (select id from public.orders where business_id = p_business_id and customer_id = p_customer_id);
  delete from public.order_revisions where order_id in (select id from public.orders where business_id = p_business_id and customer_id = p_customer_id);
  delete from public.orders where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.delivery_order_items where delivery_order_id in (select id from public.delivery_orders where business_id = p_business_id and customer_id = p_customer_id);
  delete from public.delivery_orders where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.invoices where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.route_visits where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.customers where business_id = p_business_id and id = p_customer_id;
  return jsonb_build_object('deleted', 1);
end;
$$;

-- المدير بس: مسح كل عملاء نشاطه مع بعض.
create or replace function public.manager_delete_all_customers(p_business_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_count int;
begin
  if not public.is_business_manager(p_business_id) then
    raise exception 'مسح كل العملاء للمدير بس' using errcode = '42501';
  end if;
  select count(*) into v_count from public.customers where business_id = p_business_id;
  perform set_config('ohda.reset', '1', true);
  delete from public.customer_ledger where business_id = p_business_id;
  delete from public.order_items where order_id in (select id from public.orders where business_id = p_business_id);
  delete from public.order_revisions where order_id in (select id from public.orders where business_id = p_business_id);
  delete from public.orders where business_id = p_business_id;
  delete from public.delivery_order_items where delivery_order_id in (select id from public.delivery_orders where business_id = p_business_id);
  delete from public.delivery_orders where business_id = p_business_id;
  delete from public.invoices where business_id = p_business_id;
  delete from public.route_visits where business_id = p_business_id;
  delete from public.customers where business_id = p_business_id;
  return jsonb_build_object('deleted', v_count);
end;
$$;

-- السوبر بس: تصفير قسم واحد كل مرة.
create or replace function public.super_reset_category(p_business_id uuid, p_category text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_count int := 0;
begin
  if not public.is_super_admin() then
    raise exception 'التصفير للسوبر أدمن بس' using errcode = '42501';
  end if;
  perform set_config('ohda.reset', '1', true);
  if p_category = 'customers' then
    select count(*) into v_count from public.customers where business_id = p_business_id;
    delete from public.customer_ledger where business_id = p_business_id;
    delete from public.order_items where order_id in (select id from public.orders where business_id = p_business_id);
    delete from public.order_revisions where order_id in (select id from public.orders where business_id = p_business_id);
    delete from public.orders where business_id = p_business_id;
    delete from public.delivery_order_items where delivery_order_id in (select id from public.delivery_orders where business_id = p_business_id);
    delete from public.delivery_orders where business_id = p_business_id;
    delete from public.invoices where business_id = p_business_id;
    delete from public.route_visits where business_id = p_business_id;
    delete from public.customers where business_id = p_business_id;
  elsif p_category = 'records' then
    select count(*) into v_count from public.orders where business_id = p_business_id;
    delete from public.order_items where order_id in (select id from public.orders where business_id = p_business_id);
    delete from public.order_revisions where order_id in (select id from public.orders where business_id = p_business_id);
    delete from public.orders where business_id = p_business_id;
    delete from public.delivery_order_items where delivery_order_id in (select id from public.delivery_orders where business_id = p_business_id);
    delete from public.delivery_orders where business_id = p_business_id;
    delete from public.invoices where business_id = p_business_id;
    delete from public.route_visits where business_id = p_business_id;
    delete from public.day_closings where business_id = p_business_id;
    delete from public.movements where business_id = p_business_id;
  elsif p_category = 'custody' then
    select count(*) into v_count from public.loads where business_id = p_business_id;
    delete from public.load_items where load_id in (select id from public.loads where business_id = p_business_id);
    delete from public.loads where business_id = p_business_id;
    delete from public.stock_alerts where business_id = p_business_id;
  elsif p_category = 'debts' then
    select count(*) into v_count from public.customer_ledger where business_id = p_business_id;
    delete from public.customer_ledger where business_id = p_business_id;
    update public.customers set current_debt_piasters = 0, opening_balance_piasters = 0
     where business_id = p_business_id;
  elsif p_category = 'expenses' then
    select count(*) into v_count from public.expenses where business_id = p_business_id;
    delete from public.expenses where business_id = p_business_id;
  else
    raise exception 'قسم تصفير مش معروف: %', p_category;
  end if;
  return jsonb_build_object('category', p_category, 'deleted', v_count);
end;
$$;

revoke all on function public.delete_customer(uuid, uuid) from public, anon;
revoke all on function public.manager_delete_all_customers(uuid) from public, anon;
revoke all on function public.super_reset_category(uuid, text) from public, anon;
grant execute on function public.delete_customer(uuid, uuid) to authenticated;
grant execute on function public.manager_delete_all_customers(uuid) to authenticated;
grant execute on function public.super_reset_category(uuid, text) to authenticated;

-- ============================================================================
-- 20261231010000_ohda_shop_invoice_manager_assign.sql
-- ============================================================================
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
