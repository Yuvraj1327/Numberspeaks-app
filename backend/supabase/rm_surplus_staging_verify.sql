-- =============================================================================
-- Numberspeaks — RM Surplus: post-migration check, PART A (READ-ONLY)
-- =============================================================================
-- Paste the WHOLE file into the Supabase SQL Editor and press Run. Plain SQL only (no psql commands).
-- It only READS the catalog: it writes nothing, creates nothing, and is safe on any project.
-- Result: one row per check. Every row must say PASS. Any FAIL = do not go further.
-- (Run rm_surplus_schema.sql first.)
-- =============================================================================
select check_name, case when ok then 'PASS' else 'FAIL' end as result, detail
from (
    select 1 as n, '5 RM tables exist' as check_name,
           (select count(*) from pg_tables where schemaname = 'public' and tablename in
              ('rm_master_surplus_imports','rm_master_surplus_entries','rm_weekly_surplus','rm_audit_log','rm_transferable_exports')) = 5 as ok,
           'expected 5, found ' || (select count(*) from pg_tables where schemaname = 'public' and tablename like 'rm\_%') as detail
    union all
    select 2, 'row level security is ON for all 5 tables',
           (select count(*) from pg_class c join pg_namespace s on s.oid = c.relnamespace
             where s.nspname = 'public' and c.relname in ('rm_master_surplus_imports','rm_master_surplus_entries','rm_weekly_surplus','rm_audit_log','rm_transferable_exports')
               and c.relrowsecurity) = 5,
           'tables with RLS: ' || (select count(*) from pg_class c join pg_namespace s on s.oid = c.relnamespace
             where s.nspname = 'public' and c.relname like 'rm\_%' and c.relkind = 'r' and c.relrowsecurity)
    union all
    select 3, 'every table has an RLS policy',
           (select count(distinct tablename) from pg_policies where schemaname = 'public' and tablename like 'rm\_%') = 5,
           'tables with a policy: ' || (select count(distinct tablename) from pg_policies where schemaname = 'public' and tablename like 'rm\_%')
    union all
    select 4, 'every policy is keyed on auth.uid() (owner isolation)',
           not exists (select 1 from pg_policies where schemaname = 'public' and tablename like 'rm\_%'
                       and (coalesce(qual, '') || coalesce(with_check, '')) not like '%auth.uid()%'),
           'policies: ' || (select count(*) from pg_policies where schemaname = 'public' and tablename like 'rm\_%')
    union all
    select 5, 'no policy for the anon role',
           not exists (select 1 from pg_policies where schemaname = 'public' and tablename like 'rm\_%' and 'anon' = any (roles)),
           ''
    union all
    select 6, 'Default Bonus minimum 100 is enforced by the database',
           exists (select 1 from pg_constraint where conname = 'rm_weekly_default_min' and conrelid = 'public.rm_weekly_surplus'::regclass
                   and pg_get_constraintdef(oid) ~ 'default_bonus >= \(?100')
           and not exists (select 1 from pg_constraint where conname = 'rm_weekly_default_nonneg'),
           'rm_weekly_default_min present, old >=0 rule gone'
    union all
    select 7, 'no stored Default Bonus is below 100',
           not exists (select 1 from public.rm_weekly_surplus where default_bonus < 100),
           'rows below 100: ' || (select count(*) from public.rm_weekly_surplus where default_bonus < 100)
    union all
    select 8, 'audit log has NO foreign key (survives deleting an account / user / report)',
           not exists (select 1 from pg_constraint where conrelid = 'public.rm_audit_log'::regclass and contype = 'f'),
           'foreign keys on rm_audit_log: ' || (select count(*) from pg_constraint where conrelid = 'public.rm_audit_log'::regclass and contype = 'f')
    union all
    select 9, 'audit log refuses UPDATE and DELETE (every role)',
           exists (select 1 from pg_trigger where tgrelid = 'public.rm_audit_log'::regclass and tgname = 'rm_audit_guard_trg'
                   and (tgtype & 8) = 8 and (tgtype & 16) = 16),
           ''
    union all
    select 10, 'audit log refuses TRUNCATE',
           exists (select 1 from pg_trigger where tgrelid = 'public.rm_audit_log'::regclass and tgname = 'rm_audit_guard_truncate_trg'),
           ''
    union all
    select 11, 'master SURPLUS can be imported only once per admin',
           exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'rm_master_one_per_owner'),
           ''
    union all
    select 12, 'one snapshot per user per week',
           exists (select 1 from pg_constraint where conname = 'rm_weekly_one_per_week'),
           ''
    union all
    select 13, 'anon has no privileges on the RM tables',
           not exists (select 1 from information_schema.role_table_grants
                       where table_schema = 'public' and table_name like 'rm\_%' and grantee = 'anon'),
           ''
    union all
    select 14, 'storage bucket "reports" exists and is private',
           exists (select 1 from storage.buckets where id = 'reports' and public = false),
           coalesce((select 'public = ' || public::text from storage.buckets where id = 'reports'), 'bucket missing')
) c
order by n;
