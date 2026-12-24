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
