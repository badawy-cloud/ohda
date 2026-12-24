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
