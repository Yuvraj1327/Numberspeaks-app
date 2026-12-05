-- =============================================================================
-- Numberspeaks — first-report choice + Admin-row exclusion
-- =============================================================================
-- Run in the Supabase SQL Editor AFTER weekly_difference_schema.sql.
-- ADDITIVE and safe to re-run: no row is changed, dropped or renamed.
--
--   bonus_results.calc_basis  how the row's figures were produced:
--                               'weekly_difference' (current - previous report total)
--                               'baseline'          (first report: totals saved, zero bonus)
--                               'first_report'      (first report: 3% on the full total)
--                               'admin_excluded'    (Level = Admin: source data kept, nothing calculated)
--                             NULL = calculated before this change (legacy rows are never rewritten).
--   calculation_status        gains 'excluded' (Admin rows).
begin;

alter table public.bonus_results
    add column if not exists calc_basis text;

alter table public.calculation_history
    add column if not exists calc_basis text;

alter table public.bonus_results drop constraint if exists bonus_results_calculation_status_check;
alter table public.bonus_results
    add constraint bonus_results_calculation_status_check
    check (calculation_status in ('pending', 'calculated', 'invalid', 'excluded'));

comment on column public.bonus_results.calc_basis is
    'weekly_difference | baseline | first_report | admin_excluded; NULL for rows calculated before this column existed.';

commit;
