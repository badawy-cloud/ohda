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
