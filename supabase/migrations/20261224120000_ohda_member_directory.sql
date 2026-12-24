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
