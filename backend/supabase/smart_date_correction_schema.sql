-- =============================================================================
-- Numberspeaks — Smart Date Correction: correction log, per-user before/after, transfer adjustments
-- =============================================================================
-- Run in the Supabase SQL Editor (after report_period_edits_schema.sql and user_table_selection_schema.sql),
-- BEFORE deploying the matching backend. ADDITIVE ONLY and safe to re-run: nothing existing is altered.
--
--  report_date_corrections        one row per confirmed date correction that recalculated weeks
--  report_date_correction_lines   the per-user figures BEFORE and AFTER, for every figure that changed
--  date_correction_adjustments    users who had coins transferred (lr_bonus_ledger.actual_transferred) whose
--                                 total bonus changed: the difference that is still owed / over-paid.
--                                 The transferred amount itself is NEVER edited.
-- The old calculation runs stay in calculation_history / lr_bonus_history (every recalculation appends a run).
begin;

create table if not exists public.report_date_corrections (
    id                 uuid primary key default gen_random_uuid(),
    owner_id           uuid not null references auth.users(id) on delete cascade,
    report_id          uuid not null references public.reports(id) on delete cascade,
    old_period_start   date,
    old_period_end     date,
    new_period_start   date not null,
    new_period_end     date not null,
    order_changed      boolean not null default false,
    referral_changes   jsonb not null default '[]'::jsonb,
    affected_reports   jsonb not null default '[]'::jsonb,
    first_report_mode  text,
    -- 'applied' = every affected week was recalculated; 'partial' = it stopped part-way (the rest stay reopened)
    status             text not null default 'applied' check (status in ('applied', 'partial')),
    error              text,
    created_at         timestamptz not null default now(),
    created_timezone   text not null default 'Asia/Kolkata'
);
create index if not exists idx_report_date_corrections_owner_report
    on public.report_date_corrections(owner_id, report_id, created_at);

create table if not exists public.report_date_correction_lines (
    id                       uuid primary key default gen_random_uuid(),
    owner_id                 uuid not null references auth.users(id) on delete cascade,
    correction_id            uuid not null references public.report_date_corrections(id) on delete cascade,
    report_id                uuid not null references public.reports(id) on delete cascade,
    user_id                  uuid not null references public.users(id) on delete cascade,
    old_weekly_change        numeric, new_weekly_change        numeric,
    old_previous_balance     numeric, new_previous_balance     numeric,
    old_referral_adjustment  numeric, new_referral_adjustment  numeric,
    old_payable_bonus        numeric, new_payable_bonus        numeric,
    old_total_bonus          numeric, new_total_bonus          numeric
);
create index if not exists idx_report_date_correction_lines_corr
    on public.report_date_correction_lines(owner_id, correction_id);

create table if not exists public.date_correction_adjustments (
    id                  uuid primary key default gen_random_uuid(),
    owner_id            uuid not null references auth.users(id) on delete cascade,
    correction_id       uuid not null references public.report_date_corrections(id) on delete cascade,
    report_id           uuid not null references public.reports(id) on delete cascade,
    user_id             uuid not null references public.users(id) on delete cascade,
    actual_transferred  numeric not null,   -- what the admin had already transferred (never edited here)
    old_total_bonus     numeric not null,
    new_total_bonus     numeric not null,
    -- new - old: positive = more is now owed, negative = the user was over-paid
    adjustment_required numeric not null,
    created_at          timestamptz not null default now(),
    constraint date_correction_adjustments_one unique (correction_id, report_id, user_id)
);
create index if not exists idx_date_correction_adjustments_owner
    on public.date_correction_adjustments(owner_id, report_id, user_id);

-- Lines and adjustments are history: they can be read and removed with their report, never rewritten.
create or replace function public.date_correction_history_guard() returns trigger
language plpgsql as $$
begin
    raise exception '% rows are append-only', tg_table_name;
end;
$$;

drop trigger if exists report_date_correction_lines_no_update on public.report_date_correction_lines;
create trigger report_date_correction_lines_no_update
    before update on public.report_date_correction_lines
    for each row execute function public.date_correction_history_guard();

drop trigger if exists date_correction_adjustments_no_update on public.date_correction_adjustments;
create trigger date_correction_adjustments_no_update
    before update on public.date_correction_adjustments
    for each row execute function public.date_correction_history_guard();

alter table public.report_date_corrections        enable row level security;
alter table public.report_date_correction_lines   enable row level security;
alter table public.date_correction_adjustments    enable row level security;

drop policy if exists report_date_corrections_owner on public.report_date_corrections;
create policy report_date_corrections_owner on public.report_date_corrections
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());
drop policy if exists report_date_correction_lines_owner on public.report_date_correction_lines;
create policy report_date_correction_lines_owner on public.report_date_correction_lines
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());
drop policy if exists date_correction_adjustments_owner on public.date_correction_adjustments;
create policy date_correction_adjustments_owner on public.date_correction_adjustments
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());

commit;
