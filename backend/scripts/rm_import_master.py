"""
Import the verified master SURPLUS exactly once, with its pre-checks, post-verification and an execution log.

    venv/bin/python -m scripts.rm_import_master --pdf tests/fixtures/SURPLUS.pdf --starts-on 2026-11-30            # checks only
    venv/bin/python -m scripts.rm_import_master --pdf ... --starts-on 2026-11-30 --confirm IMPORT-MASTER-ONCE      # imports

Uses the same service function as POST /rm-surplus/master (rm_surplus_service.import_master). Before writing it checks
that no master exists, that the file is the expected one (SHA-256) and that the preview can be confirmed; afterwards it
proves the bonus tables and the legacy carry-forward tables are byte-identical to before, that the imported record
count / total / matching are right and that the weekly ledger chains. Every production change is appended to
backups/EXECUTION_LOG.md (git-ignored).
"""

import argparse
import hashlib
import sys
from datetime import datetime
from decimal import Decimal
from pathlib import Path
from typing import List, Optional

from app.db.supabase_client import get_supabase
from app.services import rm_surplus_service as rm
from scripts.archive_reports import BACKUPS, FINGERPRINTED, _owner, fingerprint

CONFIRM = "IMPORT-MASTER-ONCE"
EXPECTED_SHA256 = "677fdcb217de5539cea46715561fe8b1a11e06df81b926fd84961be16fcd30ae"
LEGACY = ("carry_forward_imports", "carry_forward_entries")
UNTOUCHED = tuple(t for t in FINGERPRINTED if not t.startswith("rm_"))  # everything except the RM ledger itself


def log(line: str) -> None:
    BACKUPS.mkdir(exist_ok=True)
    stamp = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    with open(BACKUPS / "EXECUTION_LOG.md", "a") as f:
        f.write(f"- {stamp} {line}\n")
    print(line)


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--pdf", required=True, type=Path)
    ap.add_argument("--starts-on", required=True)
    ap.add_argument("--sha256", default=EXPECTED_SHA256)
    ap.add_argument("--owner")
    ap.add_argument("--confirm")
    args = ap.parse_args(argv)

    db = get_supabase()
    owner = _owner(db, args.owner)
    data = args.pdf.read_bytes()
    sha = hashlib.sha256(data).hexdigest()
    if sha != args.sha256:
        sys.exit(f"STOP: file SHA-256 {sha} is not the verified {args.sha256}. Nothing was changed.")
    existing = rm.active_master(db, owner)
    if existing is not None:
        sys.exit(f"STOP: a master SURPLUS is already imported ('{existing['file_name']}'). It is imported once. Nothing was changed.")
    preview, rows = rm.build_master_preview(db, owner, "SURPLUS.pdf", data)
    if not preview.can_confirm or preview.unmatched_count or preview.duplicate_count or preview.invalid_amount_count:
        sys.exit(f"STOP: preview is not clean: {preview.blocking_reasons} unmatched={preview.unmatched_count} "
                 f"duplicate={preview.duplicate_count} invalid={preview.invalid_amount_count}")
    before = fingerprint(db, owner)
    print(f"PRE-CHECKS PASSED: sha256 ok, no master yet, {preview.matched_count}/{preview.total_rows} rows matched, "
          f"total Rs {preview.total_amount:,.2f}, start {args.starts_on}.")
    if args.confirm != CONFIRM:
        print(f"Dry run only. Pass --confirm {CONFIRM} to import. Nothing was written.")
        return 0

    log(f"IMPORT master SURPLUS sha256={sha[:16]}... starts_on={args.starts_on} owner={owner[:8]} (rm.import_master, once)")
    result = rm.import_master(db, owner, "SURPLUS.pdf", data, expected_file_hash=sha, acknowledge_skipped=True,
                              starts_on=args.starts_on)
    log(f"IMPORTED: matched={result.imported.matched_count} total=Rs {result.imported.total_amount:,.2f} starts_on={result.imported.starts_on}")
    return 0 if verify(db, owner, before, preview, args.starts_on) else 1


def verify(db, owner: str, before: dict, preview, starts_on: str) -> bool:
    ok = True

    def check(label: str, good: bool, detail: str = "") -> None:
        nonlocal ok
        ok &= bool(good)
        print(f'  [{"PASS" if good else "FAIL"}] {label}{(" - " + detail) if detail else ""}')

    print("POST-IMPORT VERIFICATION:")
    after = fingerprint(db, owner)
    for t in UNTOUCHED:
        check(f"{t} unchanged (incl. legacy carry-forward)" if t in LEGACY else f"{t} unchanged", after[t] == before[t], f'{after[t]["rows"]} rows')
    imp = rm.active_master(db, owner)
    entries = [e for e in rm._entry_rows(db, owner) if e.get("user_id")]
    check("exactly one master import, start date set", imp is not None and imp.get("starts_on") == starts_on, str(imp and imp.get("starts_on")))
    check("imported record count", len(entries) == preview.matched_count, f"{len(entries)} entries")
    total = sum((Decimal(str(e["amount"])) for e in entries), Decimal(0))
    check("total opening surplus", total == Decimal(str(preview.total_amount)).quantize(Decimal("0.01")), f"Rs {total:,.2f}")
    check("every PDF row matched exactly one user (no duplicates)", len({e["user_id"] for e in entries}) == len(entries))
    reports = rm.completed_reports(db, owner)
    snaps = rm._snapshots(db, owner)
    by = {}
    for s in snaps:
        by.setdefault(s["report_id"], []).append(s)
    previous = None
    for r in reports:
        rows = by.get(r["id"], [])
        if (r.get("period_start") or "") < starts_on:
            check(f'{r["period_start"]} {r["file_name"]}: before the start, no figures made up',
                  all(s["status"] == "before_start" and s["closing_surplus"] is None for s in rows), f"{len(rows)} rows")
            continue
        ok_rows = [s for s in rows if s["closing_surplus"] is not None]
        o = sum((Decimal(str(s["opening_surplus"])) for s in ok_rows), Decimal(0))
        a = sum((Decimal(str(s["surplus_addition"])) for s in ok_rows), Decimal(0))
        c = sum((Decimal(str(s["closing_surplus"])) for s in ok_rows), Decimal(0))
        print(f'  [INFO] {r["period_start"]} {r["file_name"]}: users {len(ok_rows)} opening Rs {o:,.2f} + addition Rs {a:,.2f} = closing Rs {c:,.2f}; '
              f'status {dict(__import__("collections").Counter(s["status"] for s in rows))}')
        if previous is not None:
            bad = [s["user_id"] for s in ok_rows if s["user_id"] in previous and Decimal(str(s["opening_surplus"])) != previous[s["user_id"]]]
            check(f'{r["period_start"]}: opening equals the previous closing for every user', not bad, f"{len(bad)} differ")
        previous = {s["user_id"]: Decimal(str(s["closing_surplus"])) for s in ok_rows}
        check(f'{r["period_start"]}: addition = MAX(default - |T.B|, 0) and closing = opening + addition',
              all(Decimal(str(s["surplus_addition"])) == max(Decimal(str(s["default_bonus"])) - abs(Decimal(str(s["actual_bonus"]))), Decimal(0))
                  and Decimal(str(s["closing_surplus"])) == Decimal(str(s["opening_surplus"])) + Decimal(str(s["surplus_addition"])) for s in ok_rows))
    new_users = [s for s in snaps if "new_user_zero_opening" in (s.get("flags") or [])]
    check("new users open at 0 and are flagged", all(Decimal(str(s["opening_surplus"])) == 0 for s in new_users), f"{len(new_users)} rows / {len({s['user_id'] for s in new_users})} users")
    unresolved = rm.master_status(db, owner).unresolved
    print(f"  [INFO] still needs review: {[(u.username, u.reason) for u in unresolved]}")
    again = rm.sync(db, owner)
    check("the ledger is stable (a second sync writes nothing)", again.created == 0 and again.updated == 0, f"created {again.created}, updated {again.updated}")
    print("RESULT:", "ALL CHECKS PASSED" if ok else "SOMETHING DIFFERS - STOP AND INVESTIGATE")
    log(f"VERIFY after import: {'ALL CHECKS PASSED' if ok else 'FAILED'}")
    return ok


if __name__ == "__main__":
    raise SystemExit(main())
