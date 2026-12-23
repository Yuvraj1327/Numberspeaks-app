-- =============================================================================
-- Numberspeaks — RM Report: master SURPLUS, running Surplus Ledger, Default Bonus,
-- Transferable Bonus PDF exports
-- =============================================================================
-- Run in the Supabase SQL Editor AFTER smart_date_correction_schema.sql, and BEFORE
-- deploying the matching backend.
--
-- ADDITIVE ONLY and safe to re-run: no existing (non-RM) table is altered, dropped or rewritten.
-- Upgrading an install that already ran an EARLIER version of this file is also safe: see the
-- "Upgrade steps" block below (Default Bonus minimum, audit-log protection).
-- bonus_results, calculation_history, lr_bonus_ledger, carry_forward_* and
-- user_table_selections are NOT touched: the RM surplus is a separate ledger that is
-- never added to or deducted from Final Payable, Personal / Referral bonus or the
-- Win/Loss carry-forward.
--
--   1. rm_master_surplus_imports   the master SURPLUS.pdf (imported ONCE per admin)
--   2. rm_master_surplus_entries   each user's initial surplus (stable user_id), incl. unmatched
--                                  PDF rows waiting for their user, and admin-resolved values
--   3. rm_weekly_surplus           ONE snapshot per user per weekly report:
--                                  opening, default bonus, actual bonus, addition, closing
--   4. rm_audit_log                append-only log of every import / resolution / edit / export
--   5. rm_transferable_exports     every generated Transferable Bonus PDF (source of the file)
--
-- The tick-mark of the RM Report table keeps living in user_table_selections (existing).
-- Actual "Transferred Bonus" keeps living in lr_bonus_ledger.actual_transferred (existing).
-- Neither is written by anything in this file.
begin;

-- 1. Master SURPLUS imports ---------------------------------------------------------
create table if not exists public.rm_master_surplus_imports (
    id                  uuid primary key default gen_random_uuid(),
    owner_id            uuid not null references auth.users(id) on delete cascade,
    status              text not null default 'active'
                        constraint rm_master_status_check check (status in ('active')),
    -- First reporting week the ledger covers (NULL = from the earliest calculated week).
    starts_on           date,
    file_name           text not null,
    file_hash           text not null,                -- SHA-256 of the uploaded file
    content_hash        text,                         -- SHA-256 of the parsed rows
    file_path           text,                         -- original PDF in the private 'reports' bucket
    pages_processed     integer not null default 0,
    parsed_count        integer not null default 0,
    matched_count       integer not null default 0,
    unmatched_count     integer not null default 0,   -- kept as pending entries, never lost
    skipped_count       integer not null default 0,   -- duplicate / invalid rows, kept here for audit
    total_amount        numeric not null default 0,
    skipped_rows        jsonb not null default '[]'::jsonb,
    submitted_at        timestamptz not null default now(),   -- set by the backend in Asia/Kolkata
    submitted_timezone  text not null default 'Asia/Kolkata',
    created_at          timestamptz not null default now()
);

-- The master SURPLUS is imported once: at most one import per admin.
create unique index if not exists rm_master_one_per_owner
    on public.rm_master_surplus_imports(owner_id);

-- 2. Initial surplus per user -----------------------------------------------------------
create table if not exists public.rm_master_surplus_entries (
    id                  uuid primary key default gen_random_uuid(),
    owner_id            uuid not null references auth.users(id) on delete cascade,
    import_id           uuid references public.rm_master_surplus_imports(id) on delete set null,
    -- NULL while the PDF's username has no matching user yet ('unmatched').
    user_id             uuid references public.users(id) on delete restrict,
    source_username     text,                         -- as read from the PDF
    normalized_username text,                         -- the matching key
    source_page         integer,
    status              text not null default 'matched'
                        constraint rm_master_entry_status check (status in ('matched', 'unmatched')),
    -- 'pdf' = exactly the PDF value; 'manual' = an admin-resolved / corrected value (audited).
    source              text not null default 'pdf'
                        constraint rm_master_entry_source check (source in ('pdf', 'manual')),
    amount              numeric not null constraint rm_master_amount_nonneg check (amount >= 0),
    pdf_amount          numeric,                      -- what the PDF said, when an admin overrode it
    note                text,
    created_at          timestamptz not null default now(),
    updated_at          timestamptz not null default now(),
    constraint rm_master_entry_matched_has_user check (status <> 'matched' or user_id is not null)
);

create unique index if not exists rm_master_entry_one_per_user
    on public.rm_master_surplus_entries(owner_id, user_id) where user_id is not null;
create unique index if not exists rm_master_entry_one_per_name
    on public.rm_master_surplus_entries(owner_id, normalized_username)
    where user_id is null and normalized_username is not null;
create index if not exists idx_rm_master_entries_owner on public.rm_master_surplus_entries(owner_id);

-- 3. Weekly snapshot per user ---------------------------------------------------------------
create table if not exists public.rm_weekly_surplus (
    id                  uuid primary key default gen_random_uuid(),
    owner_id            uuid not null references auth.users(id) on delete cascade,
    report_id           uuid not null references public.reports(id) on delete cascade,
    user_id             uuid not null references public.users(id) on delete restrict,
    -- Explicit week dates, copied from the report so the snapshot reads on its own.
    period_start        date,
    period_end          date,
    -- NULL opening / closing = "needs admin review"; a missing value is never read as 0.
    opening_surplus     numeric,
    opening_source      text constraint rm_weekly_opening_source
                        check (opening_source is null or opening_source in ('master', 'previous_week')),
    default_bonus       numeric not null default 100 constraint rm_weekly_default_min check (default_bonus >= 100),
    default_bonus_edited boolean not null default false,
    actual_bonus        numeric,                      -- the existing T.B, copied as-is (can be negative)
    surplus_addition    numeric,
    closing_surplus     numeric,
    status              text not null default 'ok'
                        constraint rm_weekly_status_check
                        check (status in ('ok', 'needs_master', 'needs_actual', 'blocked', 'before_start')),
    flags               jsonb not null default '[]'::jsonb,
    submitted_at        timestamptz not null default now(),   -- when this snapshot was first saved (Asia/Kolkata)
    submitted_timezone  text not null default 'Asia/Kolkata',
    updated_at          timestamptz not null default now(),
    constraint rm_weekly_one_per_week unique (owner_id, report_id, user_id)
);

create index if not exists idx_rm_weekly_owner_report on public.rm_weekly_surplus(owner_id, report_id);
create index if not exists idx_rm_weekly_owner_user on public.rm_weekly_surplus(owner_id, user_id);

-- 4. Append-only audit log ------------------------------------------------------------------
-- owner_id / report_id / user_id are plain ids (NO foreign keys): deleting or deactivating an account, a user or
-- a report must never delete or rewrite its audit trail.
create table if not exists public.rm_audit_log (
    id          uuid primary key default gen_random_uuid(),
    owner_id    uuid not null,
    event       text not null,
    report_id   uuid,
    user_id     uuid,
    details     jsonb not null default '{}'::jsonb,
    created_at  timestamptz not null default now(),
    created_timezone text not null default 'Asia/Kolkata'
);

create index if not exists idx_rm_audit_owner on public.rm_audit_log(owner_id, created_at desc);
create index if not exists idx_rm_audit_owner_report on public.rm_audit_log(owner_id, report_id);

-- 5. Transferable Bonus PDF exports -----------------------------------------------------------
-- A record of a PDF that was generated. It is NOT a transfer: nothing here is read as "transferred".
-- report_id has no foreign key so the generated document's record outlives its report.
create table if not exists public.rm_transferable_exports (
    id                  uuid primary key default gen_random_uuid(),
    owner_id            uuid not null references auth.users(id) on delete cascade,
    report_id           uuid not null,
    export_number       integer not null check (export_number >= 1),     -- 1, 2, ... per report
    period_start        date,
    period_end          date,
    week_label          text,
    file_name           text not null,
    file_path           text,                          -- the generated PDF in the private 'reports' bucket
    content_hash        text not null,                 -- SHA-256 of the selection (users + amounts + dates)
    user_count          integer not null,
    total_amount        numeric not null,
    lines               jsonb not null,                -- [{user_id, username, default_bonus}, ...] as exported
    regenerated_count   integer not null default 0,    -- identical re-exports of this record
    generated_at        timestamptz not null default now(),
    generated_timezone  text not null default 'Asia/Kolkata',
    constraint rm_export_number_unique unique (owner_id, report_id, export_number)
);

create index if not exists idx_rm_exports_owner_report on public.rm_transferable_exports(owner_id, report_id);

-- Upgrade steps for installs that already ran an earlier version of this file ------------------
-- (all idempotent: on a fresh install they do nothing)

-- (a) The audit log of an earlier version referenced auth.users with ON DELETE CASCADE, which would have
--     deleted the audit trail together with an account. Drop that link; the owner id stays as a plain id.
alter table public.rm_audit_log drop constraint if exists rm_audit_log_owner_id_fkey;

-- (b) Default Bonus is never below Rs 100 per user per week. An earlier version allowed any amount >= 0.
--     Any existing row below 100 is raised to 100 (the rule's minimum) and every such change is written to the
--     audit log with the old value. The derived surplus figures of those weeks are stale until the ledger is
--     re-derived: call POST /rm-surplus/resync for the affected admin(s) (see RM_STAGING_CHECKLIST.md).
do $$
declare raised integer;
begin
    alter table public.rm_weekly_surplus drop constraint if exists rm_weekly_default_nonneg;
    if not exists (
        select 1 from pg_constraint
        where conname = 'rm_weekly_default_min' and conrelid = 'public.rm_weekly_surplus'::regclass
    ) then
        insert into public.rm_audit_log (owner_id, event, report_id, user_id, details)
        select owner_id, 'default_bonus_raised_to_minimum', report_id, user_id,
               jsonb_build_object('old', default_bonus, 'new', 100,
                                  'reason', 'migration: the minimum Default Bonus is Rs 100')
        from public.rm_weekly_surplus
        where default_bonus < 100;
        get diagnostics raised = row_count;
        update public.rm_weekly_surplus set default_bonus = 100, updated_at = now() where default_bonus < 100;
        alter table public.rm_weekly_surplus
            add constraint rm_weekly_default_min check (default_bonus >= 100);
        if raised > 0 then
            raise notice 'rm_surplus_schema: % Default Bonus value(s) below 100 were raised to 100 (see rm_audit_log, event default_bonus_raised_to_minimum). Now call POST /rm-surplus/resync for each affected admin.', raised;
        end if;
    end if;
end $$;

-- Immutability -------------------------------------------------------------------------------
-- The master import and the audit log are evidence: they are never edited after the fact.
create or replace function public.rm_master_imports_guard() returns trigger
language plpgsql as $$
begin
    if new.submitted_at       is distinct from old.submitted_at
       or new.submitted_timezone is distinct from old.submitted_timezone
       or new.owner_id        is distinct from old.owner_id
       or new.file_name       is distinct from old.file_name
       or new.file_hash       is distinct from old.file_hash
       or new.content_hash    is distinct from old.content_hash
       or new.parsed_count    is distinct from old.parsed_count
       or new.matched_count   is distinct from old.matched_count
       or new.total_amount    is distinct from old.total_amount then
        raise exception 'rm_master_surplus_imports: the submission record is immutable';
    end if;
    return new;
end $$;

drop trigger if exists rm_master_imports_guard_trg on public.rm_master_surplus_imports;
create trigger rm_master_imports_guard_trg
    before update on public.rm_master_surplus_imports
    for each row execute function public.rm_master_imports_guard();

create or replace function public.rm_audit_guard() returns trigger
language plpgsql as $$
begin
    raise exception 'rm_audit_log is append-only: % is not allowed', tg_op;
end $$;

-- No edit, no delete and no truncate - for every role, including the service role the backend uses.
drop trigger if exists rm_audit_guard_trg on public.rm_audit_log;
create trigger rm_audit_guard_trg
    before update or delete on public.rm_audit_log
    for each row execute function public.rm_audit_guard();

drop trigger if exists rm_audit_guard_truncate_trg on public.rm_audit_log;
create trigger rm_audit_guard_truncate_trg
    before truncate on public.rm_audit_log
    for each statement execute function public.rm_audit_guard();

-- A generated export's content and timestamps never change (only regenerated_count / file_path).
create or replace function public.rm_exports_guard() returns trigger
language plpgsql as $$
begin
    if new.lines          is distinct from old.lines
       or new.total_amount is distinct from old.total_amount
       or new.content_hash is distinct from old.content_hash
       or new.generated_at is distinct from old.generated_at
       or new.owner_id     is distinct from old.owner_id then
        raise exception 'rm_transferable_exports: a generated export is immutable';
    end if;
    return new;
end $$;

drop trigger if exists rm_exports_guard_trg on public.rm_transferable_exports;
create trigger rm_exports_guard_trg
    before update on public.rm_transferable_exports
    for each row execute function public.rm_exports_guard();

-- Row Level Security: every table is owner-isolated. (The backend uses the service-role key, which
-- bypasses RLS; these policies protect any direct client access.)
alter table public.rm_master_surplus_imports enable row level security;
alter table public.rm_master_surplus_entries enable row level security;
alter table public.rm_weekly_surplus         enable row level security;
alter table public.rm_audit_log              enable row level security;
alter table public.rm_transferable_exports   enable row level security;

drop policy if exists rm_master_imports_owner on public.rm_master_surplus_imports;
create policy rm_master_imports_owner on public.rm_master_surplus_imports
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());

drop policy if exists rm_master_entries_owner on public.rm_master_surplus_entries;
create policy rm_master_entries_owner on public.rm_master_surplus_entries
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());

drop policy if exists rm_weekly_owner on public.rm_weekly_surplus;
create policy rm_weekly_owner on public.rm_weekly_surplus
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());

-- The audit log: read and add your own rows, never change or remove them.
drop policy if exists rm_audit_owner_read on public.rm_audit_log;
create policy rm_audit_owner_read on public.rm_audit_log
    for select using (owner_id = auth.uid());
drop policy if exists rm_audit_owner_insert on public.rm_audit_log;
create policy rm_audit_owner_insert on public.rm_audit_log
    for insert with check (owner_id = auth.uid());

drop policy if exists rm_exports_owner on public.rm_transferable_exports;
create policy rm_exports_owner on public.rm_transferable_exports
    for all using (owner_id = auth.uid()) with check (owner_id = auth.uid());

commit;
