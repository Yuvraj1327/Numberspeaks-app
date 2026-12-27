-- =============================================================================
-- Numberspeaks — customer reports: edited copies and sending history
-- =============================================================================
-- Run once in the Supabase SQL Editor, AFTER the whatsapp_*.sql files and the
-- rm_*.sql files. Additive and safe to re-run. No existing table or row changes.
--
-- customer_reports:      the admin's edited customer-facing wording for one user and
--                        week. It holds NO editable figure: figures are always read
--                        from the existing calculation. `original` keeps the report
--                        as first generated, before any edit.
-- customer_report_sends: one row per attempt (and per skipped bulk recipient / PDF
--                        test), with the exact content that was sent.
-- =============================================================================

begin;

create table if not exists public.customer_reports (
    id          uuid primary key default gen_random_uuid(),
    owner_id    uuid not null references auth.users(id) on delete cascade,
    report_id   uuid not null references public.reports(id) on delete cascade,
    user_id     uuid not null references public.users(id) on delete cascade,
    original    jsonb not null,
    title       text not null,
    message     text not null,
    note        text not null default '',
    shown_rows  jsonb not null,
    edited_by   uuid not null,
    created_at  timestamptz not null default now(),
    updated_at  timestamptz not null default now(),
    unique (owner_id, report_id, user_id)
);

create table if not exists public.customer_report_sends (
    id                   uuid primary key default gen_random_uuid(),
    owner_id             uuid not null references auth.users(id) on delete cascade,
    report_id            uuid references public.reports(id) on delete set null,
    user_id              uuid references public.users(id) on delete set null,
    batch_id             uuid,
    username             text not null default '',
    week_label           text not null default '',
    channel              text not null check (channel in ('text', 'document', 'manual')),
    destination          text not null default '',
    message_body         text not null default '',
    content              jsonb,
    status               text not null check (status in
                             ('sending', 'queued', 'sent', 'delivered', 'failed', 'unknown', 'skipped', 'opened')),
    error_message        text,
    provider_message_id  text,
    provider_status      text,
    is_test              boolean not null default false,
    confirmed_at         timestamptz,
    initiated_by         uuid not null,
    created_at           timestamptz not null default now(),
    updated_at           timestamptz not null default now()
);

-- At most one attempt in flight per user and week: a double click cannot send twice.
create unique index if not exists uq_customer_report_sending
    on public.customer_report_sends(owner_id, report_id, user_id) where status = 'sending';
create index if not exists idx_customer_report_sends_report
    on public.customer_report_sends(owner_id, report_id, user_id, created_at desc);
create index if not exists idx_customer_report_sends_status
    on public.customer_report_sends(owner_id, status);
create index if not exists idx_customer_report_sends_batch
    on public.customer_report_sends(batch_id);

-- Service-role backend only: RLS on, no policies.
alter table public.customer_reports      enable row level security;
alter table public.customer_report_sends enable row level security;

commit;
