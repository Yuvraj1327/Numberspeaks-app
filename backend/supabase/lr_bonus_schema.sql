-- =============================================================================
-- Numberspeaks — Bonus-sheet import (Client ID, L.B / R.B / T.B) and the
-- LR Bonus ledger (previous LR bonus, surplus, actual coins transferred)
-- =============================================================================
-- Run in the Supabase SQL Editor AFTER weekly_difference_schema.sql, and BEFORE
-- deploying the matching backend (the backend now reads/writes these columns).
--
-- ADDITIVE ONLY and safe to re-run: nothing is dropped, renamed or rewritten.
-- Every existing row keeps its values; the new columns are NULL for weeks that
-- were calculated before this feature ("legacy").
--
-- What it adds:
--   1. users.client_id            stable Client ID from the new bonus-sheet PDF
--   2. reports.file_hash          SHA-256 of the uploaded file (duplicate guard)
--   3. bonus_results              sheet values as imported (source_*), the
--                                 calculated own L.B / total R.B / T.B, and flags
--   4. referral_entries           the sheet's own R.B / P/L per referral row and
--                                 the whole-coin R.B calculated for it
--   5. calculation_history        own L.B / total R.B / T.B per run
--   6. lr_bonus_ledger            ONE row per client per week: previous LR bonus,
--                                 T.B, LR surplus, actual coins transferred.
--                                 Separate from the Win/Loss carry-forward.
--   7. lr_bonus_history           append-only audit of every ledger change
begin;

-- 1. Client ID ------------------------------------------------------------------
alter table public.users
    add column if not exists client_id text;

-- A Client ID maps to exactly one user per admin (legacy rows without an owner
-- or without a client id are not constrained).
create unique index if not exists users_owner_client_uidx
    on public.users(owner_id, client_id)
    where owner_id is not null and client_id is not null;

-- 2. Duplicate-file guard ---------------------------------------------------------
alter table public.reports
    add column if not exists file_hash text;
create index if not exists idx_reports_owner_hash
    on public.reports(owner_id, file_hash)
    where file_hash is not null;

-- 3. Sheet values + calculated bonus on bonus_results ------------------------------
alter table public.bonus_results
    add column if not exists source_own_lb      numeric,  -- L.B exactly as printed on the sheet
    add column if not exists source_total_rb    numeric,  -- total R.B as printed
    add column if not exists source_total_bonus numeric,  -- T.B as printed
    add column if not exists import_flags       jsonb,    -- discrepancies found inside the sheet itself
    add column if not exists own_lb             numeric,  -- calculated: personal rate x weekly P/L, whole coins
    add column if not exists total_rb           numeric,  -- calculated: rounded sum of the exact referral bonuses
    add column if not exists total_bonus        numeric,  -- calculated T.B = own_lb + total_rb
    add column if not exists calc_flags         jsonb;    -- sheet-vs-calculated and missing-data warnings

-- 4. Referral rows ----------------------------------------------------------------
alter table public.referral_entries
    add column if not exists source_rb          numeric,  -- R.B printed beside this R.N on the sheet
    add column if not exists source_referred_pl numeric,  -- P/L printed for this R.N (NULL if unreadable, e.g. "#####")
    add column if not exists rb_coins           numeric;  -- calculated whole-coin R.B for this row

-- 5. History snapshot ---------------------------------------------------------------
alter table public.calculation_history
    add column if not exists own_lb      numeric,
    add column if not exists total_rb    numeric,
    add column if not exists total_bonus numeric;

-- 6. LR Bonus ledger ------------------------------------------------------------------
create table if not exists public.lr_bonus_ledger (
    id                    uuid primary key default gen_random_uuid(),
    owner_id              uuid not null references auth.users(id) on delete cascade,
    report_id             uuid not null references public.reports(id) on delete cascade,
    user_id               uuid not null references public.users(id) on delete restrict,
    -- Previous LR Bonus. 'ledger' = the client's T.B from the immediately previous
    -- calculated report; 'manual' = entered by the admin; 'none' = no earlier
    -- report exists; 'missing' = an earlier report exists but has no entry for
    -- this client (0 is used and the week is flagged - never an older week's value).
    previous_lr_bonus     numeric not null default 0
                          constraint lr_previous_nonneg check (previous_lr_bonus >= 0),
    previous_lr_source    text not null default 'none'
                          constraint lr_previous_source_check
                          check (previous_lr_source in ('ledger', 'manual', 'none', 'missing')),
    total_bonus           numeric not null,                      -- this week's T.B
    lr_surplus            numeric not null default 0
                          constraint lr_surplus_nonneg check (lr_surplus >= 0),  -- MAX(previous - T.B, 0)
    -- Entered/edited by the admin. NULL = not recorded yet. Never derived.
    actual_transferred    numeric
                          constraint lr_transferred_nonneg check (actual_transferred is null or actual_transferred >= 0),
    transferred_updated_at timestamptz,
    note                  text,
    created_at            timestamptz not null default now(),
    updated_at            timestamptz not null default now(),
    -- Duplicate guard: one ledger row per client per week.
    constraint lr_bonus_ledger_one_per_week unique (owner_id, report_id, user_id)
);

create index if not exists idx_lr_ledger_owner_report on public.lr_bonus_ledger(owner_id, report_id);
create index if not exists idx_lr_ledger_owner_user on public.lr_bonus_ledger(owner_id, user_id);

-- 7. Append-only audit trail ---------------------------------------------------------------
create table if not exists public.lr_bonus_history (
    id                 uuid primary key default gen_random_uuid(),
    owner_id           uuid not null references auth.users(id) on delete cascade,
    ledger_id          uuid references public.lr_bonus_ledger(id) on delete cascade,
    report_id          uuid not null references public.reports(id) on delete cascade,
    user_id            uuid not null references public.users(id) on delete restrict,
    event              text not null
                       constraint lr_history_event_check
                       check (event in ('calculated', 'transfer_updated', 'previous_lr_updated')),
    previous_lr_bonus  numeric not null,
    total_bonus        numeric not null,
    lr_surplus         numeric not null,
    actual_transferred numeric,
    created_at         timestamptz not null default now()
);

create index if not exists idx_lr_history_owner_user on public.lr_bonus_history(owner_id, user_id, created_at desc);
create index if not exists idx_lr_history_ledger on public.lr_bonus_history(ledger_id);

alter table public.lr_bonus_ledger  enable row level security;
alter table public.lr_bonus_history enable row level security;

commit;
