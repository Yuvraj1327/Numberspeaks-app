-- =============================================================================
-- Numberspeaks — Edit Week Dates: audit trail
-- =============================================================================
-- Run in the Supabase SQL Editor (after carry_forward_bonus_schema.sql), BEFORE
-- deploying the matching backend.
--
-- ADDITIVE ONLY and safe to re-run. It adds ONE table that records every change of
-- a weekly report's dates (who/when/old/new). Nothing existing is altered:
-- reports.uploaded_at (the upload time) is never touched by a date change, and the
-- reports row keeps its id, so its results, referrals, history and Carry Forward
-- PDF stay attached to it.
begin;

create table if not exists public.report_period_edits (
    id                 uuid primary key default gen_random_uuid(),
    owner_id           uuid not null references auth.users(id) on delete cascade,
    report_id          uuid not null references public.reports(id) on delete cascade,
    old_period_start   date,
    old_period_end     date,
    new_period_start   date not null,
    new_period_end     date not null,
    -- Set by the backend in Asia/Kolkata; immutable below.
    changed_at         timestamptz not null default now(),
    changed_timezone   text not null default 'Asia/Kolkata',
    constraint report_period_edits_order check (new_period_end >= new_period_start)
);

create index if not exists idx_report_period_edits_owner_report
    on public.report_period_edits(owner_id, report_id, changed_at);

-- Append-only: an audit row can be read and deleted with its report, never rewritten.
create or replace function public.report_period_edits_guard() returns trigger
language plpgsql as $$
begin
    raise exception 'report_period_edits rows are append-only';
end;
$$;

drop trigger if exists report_period_edits_no_update on public.report_period_edits;
create trigger report_period_edits_no_update
    before update on public.report_period_edits
    for each row execute function public.report_period_edits_guard();

alter table public.report_period_edits enable row level security;

drop policy if exists report_period_edits_owner on public.report_period_edits;
create policy report_period_edits_owner on public.report_period_edits
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());

commit;
