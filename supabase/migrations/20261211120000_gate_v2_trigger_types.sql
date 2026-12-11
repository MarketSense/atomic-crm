-- Trigger Gate v2 (approved by Tom Nov 30, 2026; OK for Trigger Desk given Dec 11, 2026).
--
-- Adds the three event triggers next to the leader-change triggers, so Trigger Desk can record
-- what Notion already records:
--   capacity_move     new plant, expansion or production line
--   new_owner         private-equity buyout, acquisition, family handover
--   competitor_break  a competitor's closure, bankruptcy, product-line exit or same-product recall
--
-- Also adds:
--   trigger_events.event_date   Notion "Event Date": when the project was first announced,
--                               the deal closed, or the competitor's break was confirmed
--   contacts.lead_source        'trigger_event' (Notion "Trigger (event)")
--
-- And teaches trigger_events_live the per-type windows from the Trigger Gate v2 page
-- (counted from Event Date, or Detected Date when no Event Date is set):
--   leader types      unchanged: Hold under 15 days in the role; Write to day 60; Expiring 61-75
--   capacity_move     no hold; Write until 12 months after the event; the last 60 days Expiring
--   new_owner         Hold under day 30; Write 30-180; Expiring 181-240
--   competitor_break  no hold; Write to day 60; Expiring 61-90
-- Not modelled: a capacity move's stated opening date ("whichever comes first"); as in Notion,
-- the Gate Note states it when it is earlier than 12 months.
--
-- No existing data changes: all 47 rows are leader types and keep the same window.

begin;

-- ---------------------------------------------------------------- allowed values
alter table public.trigger_events drop constraint trigger_events_trigger_type_check;
alter table public.trigger_events add constraint trigger_events_trigger_type_check
  check (trigger_type in ('new_sales_leader','new_marketing_leader','new_ceo_or_president',
                          'capacity_move','new_owner','competitor_break','none_house_list'));

alter table public.contacts drop constraint contacts_lead_source_check;
alter table public.contacts add constraint contacts_lead_source_check
  check (lead_source in ('trigger_new_leader','trigger_event','linkedin_sendpilot','linkedin_organic',
                         'referral','inbound','event','other'));

alter table public.trigger_events add column event_date date;
comment on column public.trigger_events.event_date is
  'Event triggers only: date first announced (capacity move), deal closed (new owner) or break confirmed (competitor break). Gate v2 windows count from it.';

-- ---------------------------------------------------------------- views (rebuilt: trigger_today depends on trigger_events_live)
drop view public.trigger_today;
drop view public.trigger_events_live;

create view public.trigger_events_live with (security_invoker = on) as
select
  te.*,
  case
    when te.trigger_type in ('capacity_move','new_owner','competitor_break')
      then current_date - coalesce(te.event_date, te.detected_date)
    else current_date - greatest(te.start_month, te.detected_date)
  end                                                                    as day_count,
  case
    -- Capacity move: no hold; Write until 12 months after the event, the last 60 days Expiring
    when te.trigger_type = 'capacity_move' then
      case
        when coalesce(te.event_date, te.detected_date) is null then null
        when current_date > (coalesce(te.event_date, te.detected_date) + interval '12 months')::date then 'expired'
        when current_date > (coalesce(te.event_date, te.detected_date) + interval '12 months')::date - 60 then 'expiring'
        else 'write'
      end
    -- New owner: Hold 30 days after close; Write to day 180; Expiring 181-240
    when te.trigger_type = 'new_owner' then
      case
        when coalesce(te.event_date, te.detected_date) is null then null
        when current_date - coalesce(te.event_date, te.detected_date) < 30  then 'hold'
        when current_date - coalesce(te.event_date, te.detected_date) <= 180 then 'write'
        when current_date - coalesce(te.event_date, te.detected_date) <= 240 then 'expiring'
        else 'expired'
      end
    -- Competitor break: no hold; Write to day 60; Expiring 61-90
    when te.trigger_type = 'competitor_break' then
      case
        when coalesce(te.event_date, te.detected_date) is null then null
        when current_date - coalesce(te.event_date, te.detected_date) <= 60 then 'write'
        when current_date - coalesce(te.event_date, te.detected_date) <= 90 then 'expiring'
        else 'expired'
      end
    -- Leader changes (unchanged since Nov 13, 2026)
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

-- trigger_today: unchanged from 20261124120000_trigger_desk_screens.sql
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

-- ---------------------------------------------------------------- grants
-- The app only reads these views. Signed-in users read; no anon (anon read 0 rows before, via RLS).
revoke all on table public.trigger_events_live from anon, authenticated;
revoke all on table public.trigger_today from anon, authenticated;
grant select on table public.trigger_events_live to authenticated;
grant select on table public.trigger_today to authenticated;
grant all on table public.trigger_events_live to service_role;
grant all on table public.trigger_today to service_role;

notify pgrst, 'reload schema';

commit;
