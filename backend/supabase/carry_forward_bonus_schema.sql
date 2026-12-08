-- =============================================================================
-- Numberspeaks — Carry Forward Bonus (SURPLUS PDF) import
-- =============================================================================
-- Run in the Supabase SQL Editor AFTER lr_bonus_schema.sql, and BEFORE deploying
-- the matching backend.
--
-- ADDITIVE ONLY and safe to re-run: no existing table or column is altered,
-- dropped, renamed or rewritten. bonus_results (and with it Personal Bonus,
-- Referral Bonus, Previous Balance, Final Payable and the Win/Loss carry-forward)
-- is NOT touched. The Carry Forward Bonus is imported, read-only reference data
-- that is displayed next to those figures and never feeds into them.
--
-- What it adds:
--   1. carry_forward_imports   one row per SURPLUS PDF per weekly report. Versioned:
--                              a corrected PDF becomes version n+1 and the earlier
--                              version is marked 'superseded' (never deleted).
--   2. carry_forward_entries   one row per user per import: carry_forward_bonus_amount,
--                              copied straight from the PDF. Immutable.
--   3. triggers                the submission timestamp, the source file and every
--                              imported amount cannot be changed after the fact.
begin;

-- 1. Imports (one per uploaded SURPLUS PDF) ---------------------------------------
create table if not exists public.carry_forward_imports (
    id                  uuid primary key default gen_random_uuid(),
    owner_id            uuid not null references auth.users(id) on delete cascade,
    report_id           uuid not null references public.reports(id) on delete cascade,
    version             integer not null check (version >= 1),
    status              text not null default 'pending'
                        constraint cf_import_status_check
                        check (status in ('pending', 'active', 'superseded')),
    -- The weekly report's own dates at import time (the link is report_id).
    period_start        date,
    period_end          date,
    -- Source PDF.
    file_name           text not null,
    file_hash           text not null,                -- SHA-256 of the uploaded file
    content_hash        text,                         -- SHA-256 of the parsed rows: same content re-exported = duplicate
    file_path           text,                         -- path in the private 'reports' bucket
    pages_processed     integer not null default 0,
    -- Validation summary as confirmed by the admin.
    parsed_count        integer not null default 0,
    matched_count       integer not null default 0,
    skipped_count       integer not null default 0,
    total_amount        numeric not null default 0,
    skipped_rows        jsonb not null default '[]'::jsonb,   -- unmatched / invalid / duplicate rows, kept for audit
    -- Audit. submitted_at is set by the backend in Asia/Kolkata and is immutable.
    submitted_at        timestamptz not null default now(),
    submitted_timezone  text not null default 'Asia/Kolkata',
    replaces_import_id  uuid references public.carry_forward_imports(id) on delete set null,
    replace_reason      text,
    superseded_at       timestamptz,
    created_at          timestamptz not null default now(),
    constraint cf_import_one_version unique (report_id, version)
);

-- At most ONE active import per weekly report.
create unique index if not exists cf_import_one_active
    on public.carry_forward_imports(report_id)
    where status = 'active';
create index if not exists idx_cf_imports_owner_report
    on public.carry_forward_imports(owner_id, report_id);
create index if not exists idx_cf_imports_owner_hash
    on public.carry_forward_imports(owner_id, report_id, file_hash);
-- (Safe re-run on a database that already has the table without content_hash.)
alter table public.carry_forward_imports add column if not exists content_hash text;

-- 2. Entries (one amount per user per import) ----------------------------------------
create table if not exists public.carry_forward_entries (
    id                          uuid primary key default gen_random_uuid(),
    owner_id                    uuid not null references auth.users(id) on delete cascade,
    report_id                   uuid not null references public.reports(id) on delete cascade,
    import_id                   uuid not null references public.carry_forward_imports(id) on delete cascade,
    user_id                     uuid not null references public.users(id) on delete restrict,
    -- The SURPLUS column of the PDF, exactly as printed (explicit 0 stays 0).
    carry_forward_bonus_amount  numeric not null
                                constraint cf_amount_nonneg check (carry_forward_bonus_amount >= 0),
    source_username             text not null,        -- the username as read from the PDF
    source_page                 integer,
    created_at                  timestamptz not null default now(),
    constraint cf_entry_one_per_import unique (import_id, user_id)
);

create index if not exists idx_cf_entries_owner_report
    on public.carry_forward_entries(owner_id, report_id);
create index if not exists idx_cf_entries_owner_user
    on public.carry_forward_entries(owner_id, user_id);

-- 3. Immutability ---------------------------------------------------------------------
-- A SURPLUS import is evidence. Only the lifecycle columns of an import
-- (status, superseded_at, file_path, report_id when the weekly report itself is
-- re-imported) may change; the amounts and the submission record may not.
-- (replaces_import_id is deliberately NOT guarded: its ON DELETE SET NULL action runs as an
-- UPDATE when a weekly report - and with it every version - is deleted, and must not be blocked.)
create or replace function public.cf_imports_guard() returns trigger
language plpgsql as $$
begin
    if new.submitted_at        is distinct from old.submitted_at
       or new.submitted_timezone is distinct from old.submitted_timezone
       or new.owner_id         is distinct from old.owner_id
       or new.version          is distinct from old.version
       or new.file_name        is distinct from old.file_name
       or new.file_hash        is distinct from old.file_hash
       or new.content_hash     is distinct from old.content_hash
       or new.parsed_count     is distinct from old.parsed_count
       or new.matched_count    is distinct from old.matched_count
       or new.total_amount     is distinct from old.total_amount
       or new.replace_reason   is distinct from old.replace_reason then
        raise exception 'carry_forward_imports: the submission record is immutable';
    end if;
    return new;
end $$;

drop trigger if exists cf_imports_guard_trg on public.carry_forward_imports;
create trigger cf_imports_guard_trg
    before update on public.carry_forward_imports
    for each row execute function public.cf_imports_guard();

create or replace function public.cf_entries_guard() returns trigger
language plpgsql as $$
begin
    if new.carry_forward_bonus_amount is distinct from old.carry_forward_bonus_amount
       or new.user_id   is distinct from old.user_id
       or new.import_id is distinct from old.import_id
       or new.owner_id  is distinct from old.owner_id
       or new.source_username is distinct from old.source_username then
        raise exception 'carry_forward_entries: imported amounts are immutable (upload a corrected PDF instead)';
    end if;
    return new;
end $$;

drop trigger if exists cf_entries_guard_trg on public.carry_forward_entries;
create trigger cf_entries_guard_trg
    before update on public.carry_forward_entries
    for each row execute function public.cf_entries_guard();

-- Same trust model as every other table: only the backend's service-role key
-- reads/writes; no policy is created for anon / authenticated users.
alter table public.carry_forward_imports enable row level security;
alter table public.carry_forward_entries enable row level security;

commit;
