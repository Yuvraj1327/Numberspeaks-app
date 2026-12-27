-- =============================================================================
-- Numberspeaks — RM Report: Bonus Approval rule
-- =============================================================================
-- Run in the Supabase SQL Editor AFTER rm_exemptions_schema.sql, and BEFORE deploying the matching backend.
--
-- ADDITIVE ONLY and safe to re-run. No tick, snapshot, result or transfer record is changed, and the rule is
-- NOT switched on: rm_approval_starts_on stays NULL until the admin sets it (after reviewing the preview).
--
-- The approval itself is the tick that already exists: a row in user_table_selections (one per user per week).
--
--   1. bonus_settings.rm_approval_starts_on   weeks starting on / after this date add the Default Bonus to the
--                                             surplus only for approved users (NULL = rule off)
--   2. rm_exemptions.bonus_exempt_since       since when the user is Bonus Exempt, so that an exemption never
--                                             rewrites the surplus of weeks that ended before it
begin;

alter table public.bonus_settings add column if not exists rm_approval_starts_on date;

alter table public.rm_exemptions add column if not exists bonus_exempt_since timestamptz;
update public.rm_exemptions set bonus_exempt_since = created_at
 where bonus_exempt_since is null and exemption_type in ('bonus', 'both');

commit;
