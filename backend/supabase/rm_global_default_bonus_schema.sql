-- =============================================================================
-- Numberspeaks — RM Report: Global Default Bonus
-- =============================================================================
-- Run in the Supabase SQL Editor AFTER rm_surplus_schema.sql (and multi_tenant_bonus_schema.sql), and BEFORE
-- deploying the matching backend.
--
-- ADDITIVE ONLY and safe to re-run. No snapshot, result or ledger row is changed.
--
--   1. bonus_settings.rm_default_bonus   this admin's Global Default Bonus (starts at Rs 100)
--   2. rm_week_defaults                  the Global Default Bonus in force for each report week, frozen when
--                                        the week is first calculated. Weeks that already exist are frozen at
--                                        Rs 100, the only default there has been until now.
--
-- The individual override of one user in one week stays where it already is:
-- rm_weekly_surplus.default_bonus with default_bonus_edited = true.
begin;

alter table public.bonus_settings
    add column if not exists rm_default_bonus numeric not null default 100;

alter table public.bonus_settings drop constraint if exists bonus_settings_rm_default_bonus_check;
alter table public.bonus_settings
    add constraint bonus_settings_rm_default_bonus_check
    check (rm_default_bonus >= 100 and rm_default_bonus <= 10000000);

do $$
declare fresh boolean := to_regclass('public.rm_week_defaults') is null;
begin
    create table if not exists public.rm_week_defaults (
        id              uuid primary key default gen_random_uuid(),
        owner_id        uuid not null references auth.users(id) on delete cascade,
        report_id       uuid not null references public.reports(id) on delete cascade,
        default_bonus   numeric not null constraint rm_week_default_min check (default_bonus >= 100),
        created_at      timestamptz not null default now(),
        constraint rm_week_default_one_per_week unique (owner_id, report_id)
    );

    -- Once, when the table is created: every week that already has RM figures or is already calculated.
    -- (Not repeated on a re-run: a later week must get the Global Default of its own time.)
    if fresh then
        insert into public.rm_week_defaults (owner_id, report_id, default_bonus)
        select owner_id, report_id, 100 from public.rm_weekly_surplus
        union
        select owner_id, id, 100 from public.reports where status = 'completed' and owner_id is not null
        on conflict (owner_id, report_id) do nothing;
    end if;
end $$;

-- Only the backend (service role) writes this table; an admin may read their own rows.
alter table public.rm_week_defaults enable row level security;
drop policy if exists rm_week_defaults_owner_read on public.rm_week_defaults;
create policy rm_week_defaults_owner_read on public.rm_week_defaults
    for select using (owner_id = auth.uid());

commit;
