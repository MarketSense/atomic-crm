-- Trigger Desk switch, step 3 (Dec 22, 2026): the columns the gap list found missing.
-- Spec: plans/trigger-desk-gap-list.md in the trigger repo (SmartAgentsAI/trigger).
--
--   G1  trigger_events.email_1_subject   Email 1 subject, word for word. The Friday scorecard counts
--                                        replies and list requests per subject line.
--   G2  trigger_events.list_requested    They asked for the full list (email, LinkedIn or phone). A KPI.
--   A   trigger_events.replied_on        Outcome fields, option A (Tom, Dec 22, 2026): keep the
--       trigger_events.list_requested_on  checkboxes and add the date each one happened, so the
--       trigger_events.meeting_on        scorecard counts by week and "meetings at 90 days" is exact.
--   G5  companies.list_source            Which list a company came from: 'pnw', 'ring1', later rings.
--                                        Lowercase slug, so a new ring needs no migration.
--   G6  companies.watch_bucket           prospect (default) / client / competitor: the three buckets
--                                        planned Nov 11 (Client watch = gate step 1D; competitor map).
--
-- Dates follow the checkboxes: ticking a box with no date stamps today; unticking clears the date.
-- A date can still be set by hand (or by the Notion re-sync) to the real day it happened.
--
-- G3 (envelope = a 'card_mailed' touch) needs no schema change: the value exists since
-- 20261124120000. G4 (planned dates logged as sent) and G9 (asset_url) are fixed in resync.py.
--
-- Safe to re-run: IF NOT EXISTS / DROP ... IF EXISTS throughout. No existing data changes except
-- that every company gets watch_bucket = 'prospect' (the default).
--
-- Rollback (if ever needed, run as one transaction):
--   drop trigger if exists trigger_events_outcome_dates on public.trigger_events;
--   drop function if exists public.trigger_events_outcome_dates();
--   -- then re-run the view section of 20261211120000_gate_v2_trigger_types.sql (both views + grants)
--   -- and the companies_summary section of 20261124120000_trigger_desk_screens.sql
--   alter table public.trigger_events drop column if exists email_1_subject, drop column if exists list_requested,
--     drop column if exists replied_on, drop column if exists list_requested_on, drop column if exists meeting_on;
--   alter table public.companies drop column if exists list_source, drop column if exists watch_bucket;

begin;

-- ---------------------------------------------------------------- trigger_events: G1, G2, option A
alter table public.trigger_events
  add column if not exists email_1_subject   text,
  add column if not exists list_requested    boolean not null default false,
  add column if not exists replied_on        date,
  add column if not exists list_requested_on date,
  add column if not exists meeting_on        date;

comment on column public.trigger_events.email_1_subject is
  'Subject line of email 1, word for word. The Friday scorecard counts replies and list requests by it (gap G1).';
comment on column public.trigger_events.list_requested is
  'They asked for the full list (email, LinkedIn or phone). KPI, counted per subject line (gap G2).';
comment on column public.trigger_events.replied_on is
  'Day the first reply came in. Set automatically when Replied is ticked with no date (option A, Dec 22, 2026).';
comment on column public.trigger_events.list_requested_on is
  'Day they asked for the list. Set automatically when List requested is ticked with no date.';
comment on column public.trigger_events.meeting_on is
  'Day the meeting was booked (starts the 90-day count). Set automatically when Meeting is ticked with no date.';

-- A date only makes sense when its box is ticked.
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'trigger_events_replied_on_check') then
    alter table public.trigger_events add constraint trigger_events_replied_on_check
      check (replied_on is null or replied);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'trigger_events_list_requested_on_check') then
    alter table public.trigger_events add constraint trigger_events_list_requested_on_check
      check (list_requested_on is null or list_requested);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'trigger_events_meeting_on_check') then
    alter table public.trigger_events add constraint trigger_events_meeting_on_check
      check (meeting_on is null or meeting);
  end if;
end $$;

-- Ticking a box with no date stamps today; unticking clears the date. Runs before the check above.
create or replace function public.trigger_events_outcome_dates() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.replied then
    new.replied_on := coalesce(new.replied_on, current_date);
  else
    new.replied_on := null;
  end if;
  if new.list_requested then
    new.list_requested_on := coalesce(new.list_requested_on, current_date);
  else
    new.list_requested_on := null;
  end if;
  if new.meeting then
    new.meeting_on := coalesce(new.meeting_on, current_date);
  else
    new.meeting_on := null;
  end if;
  return new;
end;
$$;

drop trigger if exists trigger_events_outcome_dates on public.trigger_events;
create trigger trigger_events_outcome_dates before insert or update on public.trigger_events
  for each row execute function public.trigger_events_outcome_dates();

-- Rows already ticked (none on MarketSense rows as of Dec 22, 2026) keep a null date until they
-- are next saved: we don't know the real day, so this migration doesn't guess one.

create index if not exists trigger_events_replied_on_idx on public.trigger_events (replied_on) where replied_on is not null;
create index if not exists trigger_events_meeting_on_idx on public.trigger_events (meeting_on) where meeting_on is not null;

-- ---------------------------------------------------------------- companies: G5, G6
alter table public.companies
  add column if not exists list_source  text,
  add column if not exists watch_bucket text not null default 'prospect';

comment on column public.companies.list_source is
  'Which list the company came from: pnw (the original Notion watchlist), ring1, ring2, ... (gap G5). Lowercase slug.';
comment on column public.companies.watch_bucket is
  'prospect (default), client (Client watch, gate step 1D) or competitor (competitor map) (gap G6).';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'companies_list_source_check') then
    alter table public.companies add constraint companies_list_source_check
      check (list_source ~ '^[a-z0-9_]+$');
  end if;
  if not exists (select 1 from pg_constraint where conname = 'companies_watch_bucket_check') then
    alter table public.companies add constraint companies_watch_bucket_check
      check (watch_bucket in ('prospect','client','competitor'));
  end if;
end $$;

create index if not exists companies_list_bucket_idx on public.companies (client_id, watch_bucket, list_source);

-- ---------------------------------------------------------------- views
-- trigger_events_live is built on te.*, which Postgres expands when the view is created, so the
-- new columns only show after a rebuild. trigger_today depends on it, so both are rebuilt.
-- Logic is unchanged from 20261211120000_gate_v2_trigger_types.sql.
drop view if exists public.trigger_today;
drop view if exists public.trigger_events_live;

create view public.trigger_events_live with (security_invoker = on) as
select
  te.*,
  case
    when te.trigger_type in ('capacity_move','new_owner','competitor_break')
      then current_date - coalesce(te.event_date, te.detected_date)
    else current_date - greatest(te.start_month, te.detected_date)
  end                                                                    as day_count,
  case
    when te.trigger_type = 'capacity_move' then
      case
        when coalesce(te.event_date, te.detected_date) is null then null
        when current_date > (coalesce(te.event_date, te.detected_date) + interval '12 months')::date then 'expired'
        when current_date > (coalesce(te.event_date, te.detected_date) + interval '12 months')::date - 60 then 'expiring'
        else 'write'
      end
    when te.trigger_type = 'new_owner' then
      case
        when coalesce(te.event_date, te.detected_date) is null then null
        when current_date - coalesce(te.event_date, te.detected_date) < 30  then 'hold'
        when current_date - coalesce(te.event_date, te.detected_date) <= 180 then 'write'
        when current_date - coalesce(te.event_date, te.detected_date) <= 240 then 'expiring'
        else 'expired'
      end
    when te.trigger_type = 'competitor_break' then
      case
        when coalesce(te.event_date, te.detected_date) is null then null
        when current_date - coalesce(te.event_date, te.detected_date) <= 60 then 'write'
        when current_date - coalesce(te.event_date, te.detected_date) <= 90 then 'expiring'
        else 'expired'
      end
    else
      case
        when coalesce(te.start_month, te.detected_date) is null             then null
        when current_date - coalesce(te.start_month, te.detected_date) < 15 then 'hold'
        when current_date - greatest(te.start_month, te.detected_date) <= 60 then 'write'
        when current_date - greatest(te.start_month, te.detected_date) <= 75 then 'expiring'
        else 'expired'
      end
  end                                                                    as window_status,
  lc.last_contact,
  (current_date - lc.last_contact)                                       as days_since_contact
from public.trigger_events te
left join lateral (
  select max(ot.touched_on) as last_contact
  from public.outreach_touches ot
  where ot.contact_id = te.contact_id
) lc on true;

create view public.trigger_today with (security_invoker = on) as
with ev as (
  select
    te.id               as trigger_event_id,
    te.contact_id,
    te.company_id,
    te.stage,
    te.send_order,
    te.next_action,
    te.next_action_date,
    te.window_status,
    te.day_count,
    trim(coalesce(c.first_name, '') || ' ' || coalesce(c.last_name, '')) as contact_name,
    co.name             as company_name,
    t.email_1, t.email_2, t.email_3, t.card_mailed, t.call, t.linkedin_note
  from public.trigger_events_live te
  left join public.contacts  c  on c.id  = te.contact_id
  left join public.companies co on co.id = te.company_id
  left join lateral (
    select
      min(ot.touched_on) filter (where ot.touch = 'email_1')       as email_1,
      min(ot.touched_on) filter (where ot.touch = 'email_2')       as email_2,
      min(ot.touched_on) filter (where ot.touch = 'email_3')       as email_3,
      min(ot.touched_on) filter (where ot.touch = 'card_mailed')   as card_mailed,
      min(ot.touched_on) filter (where ot.touch = 'call')          as call,
      min(ot.touched_on) filter (where ot.touch = 'linkedin_note') as linkedin_note
    from public.outreach_touches ot
    where ot.trigger_event_id = te.id
       or (ot.trigger_event_id is null and ot.contact_id = te.contact_id)
  ) t on true
),
actions as (
  select ev.*, 'send_email_1'::text as kind, 'Send email 1 + LinkedIn connect'::text as label,
         current_date as due_date, 10 as sort_rank
  from ev where ev.stage = 'ready_to_send' and ev.email_1 is null
  union all
  select ev.*, 'email_2', 'Send email 2', ev.email_1 + 2, 20
  from ev where ev.email_1 is not null and ev.email_2 is null and ev.stage in ('ready_to_send','in_sequence')
  union all
  select ev.*, 'card_mailed', 'Mail the 5x7 card', ev.email_1 + 3, 30
  from ev where ev.email_1 is not null and ev.card_mailed is null and ev.stage in ('ready_to_send','in_sequence')
  union all
  select ev.*, 'email_3', 'Send email 3', ev.email_1 + 5, 40
  from ev where ev.email_1 is not null and ev.email_3 is null and ev.stage in ('ready_to_send','in_sequence')
  union all
  select ev.*, 'call', 'Make the call', ev.email_1 + 7, 50
  from ev where ev.email_1 is not null and ev.call is null and ev.stage in ('ready_to_send','in_sequence')
  union all
  select ev.*, 'linkedin_note', 'LinkedIn closing note', ev.email_1 + 14, 60
  from ev where ev.email_1 is not null and ev.linkedin_note is null and ev.stage in ('ready_to_send','in_sequence')
  union all
  select ev.*, 'reply', 'Answer the reply today', current_date, 0
  from ev where ev.stage = 'replied'
  union all
  select ev.*, 'expiring', 'Write window expiring (day ' || ev.day_count || ')', current_date, 70
  from ev where ev.window_status = 'expiring' and ev.stage not in ('closed_out','replied','meeting_set','opportunity')
  union all
  select ev.*, 'next_action', coalesce(nullif(left(ev.next_action, 140), ''), 'Next action'), ev.next_action_date, 80
  from ev where ev.next_action_date is not null and ev.next_action_date <= current_date + 7
               and ev.stage <> 'closed_out'
               and not (ev.stage = 'ready_to_send' and ev.email_1 is null)
)
select
  a.trigger_event_id || ':' || a.kind as id,
  a.trigger_event_id,
  a.contact_id,
  a.company_id,
  a.contact_name,
  a.company_name,
  a.stage,
  a.send_order,
  a.window_status,
  a.day_count,
  a.kind,
  a.label,
  a.due_date,
  (a.due_date < current_date) as overdue,
  a.sort_rank
from actions a;

-- companies_summary: add the two new columns at the end (CREATE OR REPLACE keeps the rest).
create or replace view public.companies_summary with (security_invoker = on) as
select
    c.id,
    c.created_at,
    c.name,
    c.sector,
    c.size,
    c.linkedin_url,
    c.website,
    c.phone_number,
    c.address,
    c.zipcode,
    c.city,
    c.state_abbr,
    c.sales_id,
    c.context_links,
    c.country,
    c.description,
    c.revenue,
    c.tax_identifier,
    c.logo,
    count(distinct d.id) as nb_deals,
    count(distinct co.id) as nb_contacts,
    c.client_id,
    c.segment,
    c.sub_sector,
    c.size_band,
    c.employees,
    c.ownership,
    c.watch_status,
    c.list_source,
    c.watch_bucket
from public.companies c
    left join public.deals d on c.id = d.company_id
    left join public.contacts co on c.id = co.company_id
group by c.id;

-- ---------------------------------------------------------------- grants (same as gate v2)
revoke all on table public.trigger_events_live from anon, authenticated;
revoke all on table public.trigger_today from anon, authenticated;
grant select on table public.trigger_events_live to authenticated;
grant select on table public.trigger_today to authenticated;
grant all on table public.trigger_events_live to service_role;
grant all on table public.trigger_today to service_role;

notify pgrst, 'reload schema';

commit;
