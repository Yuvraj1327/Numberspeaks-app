-- =====================================================================================================
-- Reports: ARCHIVE (hide from the Reports list) - run once in the Supabase SQL Editor. Idempotent.
--
-- Archiving only sets a flag. The report, its bonus_results, calculation_history, carry-forward chain,
-- referral entries, RM ledger snapshots and stored PDF stay exactly where they are, and every calculation
-- (weekly difference / previous balance, Smart Date Correction, RM running ledger) keeps reading them.
-- Only the Reports list and the app's pickers stop showing the report by default.
--
-- Nothing is updated or deleted: two nullable columns are added and every existing row keeps NULL
-- ("not archived"). RLS is unchanged (the columns belong to the existing reports policies).
-- Run this BEFORE deploying the backend that offers POST /reports/{id}/archive.
-- =====================================================================================================

alter table public.reports add column if not exists archived_at     timestamptz;
alter table public.reports add column if not exists archived_reason text;

comment on column public.reports.archived_at is
    'Set = hidden from the Reports list. Display flag only: the report still takes part in every calculation.';

create index if not exists idx_reports_owner_archived on public.reports(owner_id, archived_at);
