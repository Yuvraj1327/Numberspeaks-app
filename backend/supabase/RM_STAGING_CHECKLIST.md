# RM Surplus — Supabase STAGING deployment checklist

Scope: `supabase/rm_surplus_schema.sql`, the matching backend and frontend. **Do all of this on a staging project that is
separate from production** (own URL, own keys). Nothing here is to be run against production until every gate in section 9
is signed off. Tick each box and keep the output of each SQL step as evidence.

> What has and has not been tested already is in section 10. In short: the SQL was tested on a local PostgreSQL 16 with
> stand-ins for Supabase's `auth` schema and roles. It has **not** yet run on a real Supabase project — that is what this
> checklist is for.

## 0. Before you start

- [ ] A Supabase project dedicated to staging, ideally a restore of a recent production backup (so real-sized data is used).
- [ ] You know which key the backend uses. `SUPABASE_KEY` in the backend environment must be the **service_role** key
      (server only; never in the Flutter app). The Flutter app uses the anon key + the signed-in user's JWT only.
- [ ] Backend image/artifact contains `app/assets/fonts/` (Roboto-Regular.ttf, Roboto-Bold.ttf, Roboto_LICENSE.txt) and
      `reportlab==5.0.1` (`pip install -r requirements.txt`). Without the font the PDF still works but prints "INR".
- [ ] Migration order is known: `...schema.sql` files already applied, then `smart_date_correction_schema.sql`,
      then **`rm_surplus_schema.sql`**. Staging already contains the earlier files (it mirrors production).

## 1. Backups first (staging AND, later, production)

- [ ] Dashboard → Database → Backups: confirm a backup / PITR point exists from the last 24 h. Note its timestamp: ______
- [ ] Manual logical backup of the public schema (needs the DB connection string, run from a trusted machine):
      `pg_dump "$STAGING_DB_URL" --schema=public --no-owner -Fc -f staging_before_rm.dump`
      Keep it; check it is non-empty and `pg_restore --list staging_before_rm.dump | head` works.
- [ ] Storage: the private `reports` bucket holds the original PDFs. Copy it (Dashboard → Storage → `reports`, or
      `supabase storage cp -r ss:///reports ./reports_backup --experimental`). Record the object count: ______
- [ ] Application-level backup per admin: `GET /api/v1/backup` (JSON) for each staging admin. Store the files.
- [ ] Record row counts that must not change: `bonus_results`, `lr_bonus_ledger`, `carry_forward_entries`,
      `user_table_selections`, `reports`, `users`:
      `select 'bonus_results', count(*) from bonus_results union all select 'lr_bonus_ledger', count(*) from lr_bonus_ledger ...`

## 2. Apply the migration

- [ ] SQL Editor, role `postgres`: run `rm_surplus_schema.sql` (whole file; it is one transaction — it either fully applies
      or not at all).
- [ ] Expected: no error. If the project already ran an **earlier** version of this file, a NOTICE may say
      `N Default Bonus value(s) below 100 were raised to 100`. Those changes are written to `rm_audit_log` with event
      `default_bonus_raised_to_minimum` and the old value. Then do step 2.3.
- [ ] **Run it a second time.** Expected: no error, no new audit rows. (Safe to repeat.)
- [ ] (If the NOTICE appeared) for every affected admin: `POST /api/v1/rm-surplus/resync` with that admin's token. It re-derives
      the closing surplus from the stored data, never deletes a snapshot. Expected response: `updated > 0` once, then
      `updated = 0` on the second call.
- [ ] Re-count the rows from section 1: the non-RM tables must be unchanged.

## 3. Run the verification scripts (Supabase SQL Editor — paste the whole file, plain SQL)

- [ ] **Part A** — `rm_surplus_staging_verify.sql`: read-only, 14 rows. Expected: every row `PASS`. Any `FAIL` stops the rollout.
- [ ] **Part B** (staging only) — `rm_surplus_staging_verify_behaviour.sql`: one DO block that creates two throw-away accounts,
      proves RLS / audit guard / immutability, then **ends with an intentional error that rolls everything back**.
      Expected message: `RM_VERIFY_OK: all behaviour checks passed. This error is intentional ...`.
      Any message starting `FAIL:` is a real failure. If your project refuses to insert into `auth.users`, skip Part B and
      do section 4 by hand.
- Neither script uses psql commands (`\set`, `\o`), so they run in the dashboard editor as is.

## 4. auth.uid() and RLS from a real client (anon key + user JWT)

Use two staging admin accounts A and B. `ANON` = project anon key, `JWT_A` / `JWT_B` = their access tokens
(sign in through the app or `/auth/v1/token?grant_type=password`).

- [ ] A sees only A: `curl -s "$URL/rest/v1/rm_audit_log?select=owner_id" -H "apikey: $ANON" -H "Authorization: Bearer $JWT_A"`
      → every `owner_id` equals A's user id (empty list is fine if A has no events yet).
- [ ] No token: same call with only `apikey: $ANON` → `[]` or `401` — never rows.
- [ ] A cannot write as B: `POST /rest/v1/rm_audit_log` with `{"owner_id":"<B id>","event":"forged"}` using `JWT_A` → `403`
      (`42501`, row-level security).
- [ ] A cannot change or remove its own audit rows: `PATCH` / `DELETE /rest/v1/rm_audit_log?id=eq.<id>` with `JWT_A` →
      0 rows affected / error. Same for `rm_weekly_surplus` rows of B (0 rows).
- [ ] Repeat the read check for `rm_master_surplus_imports`, `rm_master_surplus_entries`, `rm_weekly_surplus`,
      `rm_transferable_exports`.
- [ ] (SQL) `select polname, polcmd, pg_get_expr(polqual, polrelid) from pg_policy where polrelid::regclass::text like 'public.rm_%';`
      every expression contains `owner_id = auth.uid()`.

## 5. Service-role operations through the backend (the real code path)

Backend must be pointed at staging and deployed from this branch. Sign in as admin A in the app (or call the API):

- [ ] Master SURPLUS: preview (`POST /rm-surplus/master/preview`) then import once; a **second** import → `409 rm_master_exists`.
- [ ] Original PDF stored: the `rm_master_surplus_imports.file_path` object exists in bucket `reports`.
- [ ] A user without a master value shows a dash and `needs_master` (not 0).
- [ ] `PUT /rm-surplus/master/users/{id}` **without** `reason` → `422`; with a 3+ character reason → `200`.
      The audit event `master_user_set` contains `reason`, `old_amount`, `new_amount`, `closing_surplus_changes`.
- [ ] Default Bonus: `PUT …/default-bonus` with `99` → `422`; with `150` → `200`.
- [ ] Calculate a week; compare **Final Payable** of every user before/after enabling the RM feature (they must be identical).
- [ ] Transferable PDF: tick users, preview, generate. PDF shows `₹` (not `INR`), correct total, only ticked users.
      Generating again unchanged → same export number, `X-Export-Reissued: true`. `lr_bonus_ledger.actual_transferred` unchanged.
- [ ] Smart Date Correction: preview shows `rm_surplus_changes`; apply; ledger re-chains; snapshots (ids) still there.
- [ ] Service role cannot tamper with the audit log: in the SQL editor
      `begin; insert into rm_audit_log(owner_id,event) values (gen_random_uuid(),'x'); delete from rm_audit_log where event='x'; rollback;`
      → the DELETE fails with `rm_audit_log is append-only`.
- [ ] Delete a test report and a test user in the app: their `rm_audit_log` rows remain.
- [ ] `POST /rm-surplus/resync` twice: second call `updated: 0`.

## 6. Storage bucket access

- [ ] `select id, public from storage.buckets where id = 'reports';` → `public = false`.
- [ ] No storage policy grants `anon` access to this bucket:
      `select policyname, roles, cmd from pg_policies where schemaname='storage' and tablename='objects';`
- [ ] A public URL of an uploaded object (`/storage/v1/object/public/reports/<path>`) → `400/404`, not the file.
- [ ] Object paths created by this feature: `rm-master-surplus/<owner_id>/<hash16>.pdf` (master PDF) and
      `<report_id>/transferable-bonus/<n>-<hash>.pdf` (generated exports). Both visible in the dashboard after section 5.
- [ ] The backend (service role) can upload and the app can download a generated PDF; the Flutter client has no direct
      storage access.

## 7. Backup / restore drill (staging only)

- [ ] Take the app JSON backup (`GET /backup`) of admin A. Restore it into the same account (`POST /restore`): counts
      unchanged, **audit rows not rewritten** (restore is insert-only for `rm_audit_log`).
- [ ] Logical drill: `pg_dump --data-only -t public.rm_audit_log -t public.rm_master_surplus_imports -t public.rm_transferable_exports`;
      note the audit table cannot be truncated (by design). To rebuild from a dump: drop the five RM tables and three
      `rm_*_guard` functions (the rollback SQL in section 8), re-run `rm_surplus_schema.sql`, load the dump, run
      `rm_surplus_staging_verify.sql`. (Tested locally with an identical checksum.)
- [ ] Time the drill: ______ minutes.

## 8. Rollback plan

| Situation | Action |
|---|---|
| Backend problem only | Redeploy the previous backend. The RM tables are additive; the old backend ignores them. |
| Frontend problem only | Redeploy the previous Flutter build. |
| Migration must be undone (**destroys all RM data incl. the audit log — needs written approval**; take a `pg_dump` first) | `begin; drop table public.rm_transferable_exports, public.rm_audit_log, public.rm_weekly_surplus, public.rm_master_surplus_entries, public.rm_master_surplus_imports cascade; drop function public.rm_master_imports_guard(), public.rm_audit_guard(), public.rm_exports_guard(); commit;` Existing tables are untouched. |
| Wrong data after a correction | Do **not** edit snapshots. Make a new, reasoned master correction; the audit log keeps every earlier figure. |

## 9. Go / no-go gates (all must be ticked, in order)

- [ ] Sections 1–7 completed on staging with evidence attached.
- [ ] Client has approved the assumptions in `RM_BUSINESS_RULE_ASSUMPTIONS.md` (especially items 1–3).
- [ ] Final Payable figures identical before/after on a copy of real data.
- [ ] A named person confirms the production backup point (section 1) immediately before the production run.
- [ ] Production run order: backup → `rm_surplus_schema.sql` → `rm_surplus_staging_verify.sql` → backend → frontend → `/rm-surplus/resync` if the NOTICE appeared.

## 10. What has been verified so far, and what has not

Verified (local PostgreSQL 16 + the automated test suites): fresh install and repeated runs; upgrade from the earlier
version (old `>= 0` constraint, cascading audit foreign key, update-only audit guard) including audit records for raised
values; Default Bonus minimum in the database; audit log refuses UPDATE/DELETE/TRUNCATE for every role and survives
account deletion; RLS owner isolation with `auth.uid()`; once-only master import; immutability guards; atomic failure
(an error leaves no tables); drop-and-restore with an identical checksum.

**Not verified until you run this checklist:** a real Supabase project (managed roles `anon` / `authenticated` /
`service_role`, the real `auth.users` columns, PostgREST/JWT handling), real storage policies and bucket behaviour,
the production data volume, and the deployed backend/frontend against staging.
