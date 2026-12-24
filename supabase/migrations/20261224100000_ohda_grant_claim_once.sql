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

