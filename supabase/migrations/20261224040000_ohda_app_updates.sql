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
