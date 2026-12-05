-- =============================================================================
-- Numberspeaks — standing referral assignments + "previous total taken from" audit
-- =============================================================================
-- Run in the Supabase SQL Editor AFTER first_report_admin_schema.sql.
-- ADDITIVE and safe to re-run: no existing row is changed, dropped or renamed.
--
--   referral_links     a standing "user B is referred by user A" assignment. It is applied to every
--                      weekly report from effective_from until ended_from (exclusive), by creating the
--                      per-week referral_entries row (the audit record that holds that week's rate,
--                      weekly P/L and adjustment). Entries of finished weeks are never rewritten.
--   referral_entries.link_id        which standing link created an entry (NULL = added by hand for one week).
--   bonus_results.previous_report_id  the report the "previous total" was taken from (audit trail).
begin;

create table if not exists public.referral_links (
    id               uuid primary key default gen_random_uuid(),
    owner_id         uuid not null references auth.users(id) on delete cascade,
    referrer_user_id uuid not null references public.users(id) on delete cascade,
    referred_user_id uuid not null references public.users(id) on delete cascade,
    rate             numeric
                     constraint referral_links_rate_check check (rate is null or (rate >= 0 and rate <= 1)),
    note             text,
    effective_from   date,                 -- first week (period_start) it applies to; NULL = every week
    ended_from       date,                 -- first week it no longer applies to; NULL = still running
    created_at       timestamptz not null default now(),
    constraint referral_links_not_self check (referrer_user_id <> referred_user_id)
);
create index if not exists idx_referral_links_owner on public.referral_links(owner_id);
create index if not exists idx_referral_links_referred on public.referral_links(owner_id, referred_user_id);
alter table public.referral_links enable row level security;

alter table public.referral_entries
    add column if not exists link_id uuid;

alter table public.bonus_results
    add column if not exists previous_report_id uuid;

commit;
