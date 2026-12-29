-- لما جهاز يسجل توكنه، أحداثه اللي فشلت لعدم وجود توكن ترجع للطابور.
create or replace function public.ohda_revive_failed_notifications()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.notification_events
     set status='pending', attempts=0, error=null,
         next_attempt_at=null, claimed_at=null, updated_at=now()
   where recipient_user_id = new.user_id
     and status='failed' and error='no_active_device_token';
  return new;
end; $$;
drop trigger if exists trg_device_token_revive on public.device_tokens;
create trigger trg_device_token_revive
  after insert or update of active on public.device_tokens
  for each row when (new.active)
  execute function public.ohda_revive_failed_notifications();
