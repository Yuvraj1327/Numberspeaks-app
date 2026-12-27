-- =============================================================================
-- Numberspeaks — Exempted IDs
-- =============================================================================
-- Run in the Supabase SQL Editor AFTER rm_surplus_schema.sql, and BEFORE deploying the matching backend.
--
-- ADDITIVE ONLY and safe to re-run: one new table, no existing row or table is changed.
--
-- One row = one user who is exempt NOW. Removing an exemption deletes the row; who was added, changed or
-- removed, when and why stays in the append-only rm_audit_log.
begin;

create table if not exists public.rm_exemptions (
    id              uuid primary key default gen_random_uuid(),
    owner_id        uuid not null references auth.users(id) on delete cascade,
    user_id         uuid not null references public.users(id) on delete cascade,
    exemption_type  text not null
                    constraint rm_exemption_type_check check (exemption_type in ('bonus', 'customer_report', 'both')),
    reason          text,
    created_at      timestamptz not null default now(),
    updated_at      timestamptz not null default now(),
    constraint rm_exemption_one_per_user unique (owner_id, user_id)
);

-- Only the backend (service role) writes this table; an admin may read their own rows.
alter table public.rm_exemptions enable row level security;
drop policy if exists rm_exemptions_owner_read on public.rm_exemptions;
create policy rm_exemptions_owner_read on public.rm_exemptions
    for select using (owner_id = auth.uid());

commit;
