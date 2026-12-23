"""
READ-ONLY preview of the RM ledger start: nothing is written to the database or to storage.

    venv/bin/python -m scripts.rm_start_preview --master-pdf "/path/SURPLUS.pdf" --starts-on 2026-11-30

It reads the admin's calculated weeks (SELECT only), reads the master SURPLUS PDF from disk, and replays the
EXACT production chain (rm_surplus_service.compute_chain) in memory with the ledger starting at --starts-on:

  * which weeks fall before the start (kept untouched, no opening / closing),
  * the first RM week's opening (= the master amounts) and closing, per the unchanged formula
        Closing = Opening + MAX(Default - Actual, 0),
  * that every following week opens at the previous week's closing, for every user,
  * who would still have no opening surplus (a user missing from the master is never treated as zero).

Importing the master and setting the start date are separate, explicit steps (POST /rm-surplus/master with
starts_on, or PUT /rm-surplus/master/start); this script does neither.
"""

import argparse
import sys
from collections import Counter
from decimal import Decimal
from pathlib import Path
from typing import Dict, List, Optional

from app.db.supabase_client import get_supabase
from app.services import rm_surplus_service as rm
from app.services.rm_surplus_calculator import money
from app.services.reports_service import list_reports


def _owner(db, wanted: Optional[str]) -> str:
    owners = sorted({r["owner_id"] for r in db.table("reports").select("owner_id").execute().data if r.get("owner_id")})
    if wanted:
        return wanted
    if len(owners) != 1:
        sys.exit(f"{len(owners)} admins have reports; pass --owner <id>.")
    return owners[0]


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--master-pdf", required=True, type=Path)
    ap.add_argument("--starts-on", default="2026-11-30")
    ap.add_argument("--owner")
    args = ap.parse_args(argv)

    db = get_supabase()
    owner = _owner(db, args.owner)
    starts_on = rm._check_starts_on(args.starts_on)
    preview, rows = rm.build_master_preview(db, owner, args.master_pdf.name, args.master_pdf.read_bytes())

    print(f"Master PDF: {preview.file_name}  sha256 {preview.file_hash[:16]}...  pages {preview.pages_processed}")
    print(f"  rows {preview.total_rows}  matched {preview.matched_count}  unmatched {preview.unmatched_count}  "
          f"duplicate {preview.duplicate_count}  invalid {preview.invalid_amount_count}  "
          f"app users without a master row {preview.users_without_entry_count}")
    print(f"  matched total (opening surplus through the day before {starts_on}): Rs {money(preview.total_amount):,}")
    if preview.already_imported:
        print("  NOTE: a master is already imported for this admin; the real import would be refused.")
    master: Dict[str, Decimal] = {r.user_id: money(r.amount) for r in rows if r.status == "matched"}

    reports = rm.completed_reports(db, owner)
    chain = [(r, rm._calculated_rows(db, owner, r["id"])) for r in reports]
    existing = {(s["report_id"], s["user_id"]): s for s in rm._snapshots(db, owner)}
    lines = rm.compute_chain(chain, master, rm._stored_defaults(existing.values()), starts_on)

    print(f"\nWeeks (ledger starts {starts_on}):")
    previous: Optional[Dict[str, Decimal]] = None
    for report, _rows in chain:
        mine = [l for (rid, _u), l in lines.items() if rid == report["id"]]
        status = Counter(l.status for l in mine)
        label = f"{report.get('period_start')}..{report.get('period_end')}  {report.get('file_name')}"
        if status.get(rm.S_BEFORE_START) == len(mine):
            print(f"  {label}\n      before the start: {len(mine)} users kept as they are, no opening/closing")
            continue
        ok = [l for l in mine if l.closing is not None]
        opening = sum((l.opening for l in ok), Decimal(0))
        add = sum((l.addition for l in ok), Decimal(0))
        closing = sum((l.closing for l in ok), Decimal(0))
        src = Counter(l.opening_source for l in ok)
        print(f"  {label}\n      users {len(mine)}  {dict(status)}  opening from {dict(src)}")
        print(f"      sum opening Rs {opening:,}  + additions Rs {add:,}  = sum closing Rs {closing:,}")
        if previous is not None:
            bad = [l.user_id for l in ok if l.user_id in previous and l.opening != previous[l.user_id]]
            print(f"      opening == previous closing for every user that has both: {'YES' if not bad else f'NO ({len(bad)} differ)'}")
        previous = {l.user_id: l.closing for l in ok}
    needs = Counter(l.status for l in lines.values())
    print(f"\nUsers with no opening surplus (needs_master / blocked): {needs.get('needs_master', 0)} / {needs.get('blocked', 0)}"
          " - each is flagged for review, never counted as 0.")
    print("Nothing was written.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
