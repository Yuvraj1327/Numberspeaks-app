-- =============================================================================
-- Numberspeaks — User Table: saved checkbox selection (per owner, per weekly report)
-- =============================================================================
-- Run in the Supabase SQL Editor (after report_period_edits_schema.sql), BEFORE
-- deploying the matching backend. ADDITIVE ONLY and safe to re-run.
--
-- ONE row = "this user is ticked in this weekly report's User Table". Un-ticking
-- deletes the row. It is only a saved tick-mark: it is never read by the bonus
-- calculation and says nothing about payment or transfer (that is
-- lr_bonus_ledger.actual_transferred).
begin;

create table if not exists public.user_table_selections (
    id          uuid primary key default gen_random_uuid(),
    owner_id    uuid not null references auth.users(id) on delete cascade,
    report_id   uuid not null references public.reports(id) on delete cascade,
    user_id     uuid not null references public.users(id) on delete cascade,
    created_at  timestamptz not null default now(),
    -- A user is ticked at most once per week; also makes every save idempotent.
    constraint user_table_selections_one_per_week unique (owner_id, report_id, user_id)
);

create index if not exists idx_user_table_selections_owner_report
    on public.user_table_selections(owner_id, report_id);

alter table public.user_table_selections enable row level security;

drop policy if exists user_table_selections_owner on public.user_table_selections;
create policy user_table_selections_owner on public.user_table_selections
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());

commit;
