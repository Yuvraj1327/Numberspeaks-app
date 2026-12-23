# RM ledger start at 30 Nov 2026 + hiding PDF 13 / 14 (archive, not delete)

Nothing here deletes a report. PDF 13, 14 and 15 keep their calculation records, carry-forward links and payable
amounts; the RM ledger simply starts at the week of PDF 17 (30 Nov-6 Dec 2026).

## What was verified before this runbook (read-only)
- App, backend `.env` and both keys point at ONE Supabase project (ref `toyfhvmjvqnlmbcdnbzb`). Also compare it with the
  Railway service variable `SUPABASE_URL` of `numberspeaks-app-production` before step 3: it cannot be read from here.
- PDF 17 is already uploaded and `completed` (351 rows). It is NOT uploaded or calculated again.
- No RM master SURPLUS is imported yet (0 imports, 0 entries). The old carry-forward "SURPLUS.pdf" attached to PDF 17
  (349 users, Rs 5,71,781) is a different feature and is not the RM master.

## Steps (each one only after approval)
1. **Backup** the database (Supabase backup / `pg_dump`) and download the `reports` bucket folder. See RM_STAGING_CHECKLIST.md section 1.
2. **Run `reports_archive_schema.sql`** in the Supabase SQL Editor (adds two nullable columns; every existing row stays "not archived"; safe to run twice).
3. **Deploy** the backend, then the Flutter build. Step 2 must come first: listing works without the columns, but archiving answers 503 until they exist.
4. **Preview** (read-only, writes nothing):
   `cd backend && venv/bin/python -m scripts.rm_start_preview --master-pdf "<path>/SURPLUS.pdf" --starts-on 2026-11-30`
   Check: master total, PDF 13/14/15 shown as "before the start", PDF 17 opening = master per user, every later week opens at the previous closing, and the list of users without an opening surplus.
5. **Import the master once** with the start date: RM master screen (or `POST /rm-surplus/master` with `starts_on=2026-11-30`). It cannot be imported twice.
6. **Hide PDF 13 and 14**: Reports tab -> hide icon on each, with a reason. (`POST /reports/{id}/archive`.)
7. **Verify**: payable totals of every week equal the pre-change numbers; PDF 17 opening/closing as previewed; next calculated week opens at PDF 17/18's closing.

## Undo
- Hidden report: "Show archived" -> restore (`POST /reports/{id}/unarchive`). Both actions are in the append-only audit log.
- Ledger start: `PUT /rm-surplus/master/start` with another date (or null). Snapshots are re-derived; bonus tables are never touched.
- The master import itself is once-only and immutable by design; correct single users with a reason instead.
