"""
READ-ONLY old-versus-new preview of the Bonus Approval rule. Nothing is written to the database or to storage:
every write method of the client is blocked. It needs no migration (only tables that exist before Step 1).

    venv/bin/python -m scripts.rm_approval_preview                  # rule from the first ledger week
    venv/bin/python -m scripts.rm_approval_preview --starts-on 2026-12-28 --csv backups/approval_preview.csv

Old = today's formula. New = the rule from --starts-on, counting the ticks that are saved today as approvals.
Exempted IDs are not considered. Usernames go only to the --csv file, never to the screen.
"""

import argparse
import csv
from decimal import Decimal
from pathlib import Path
from typing import List, Optional

from app.db.supabase_client import get_supabase
from app.services import rm_surplus_service as rm
from scripts.rm_start_preview import _owner


class _ReadOnly:
    """Lets only SELECT queries through."""

    BLOCKED = ("insert", "update", "upsert", "delete")

    def __init__(self, target):
        self._target = target

    def __getattr__(self, name):
        if name in self.BLOCKED or name in ("rpc", "storage"):
            raise RuntimeError(f"read-only preview: '{name}' is blocked")
        value = getattr(self._target, name)
        if not callable(value):
            return value

        def call(*args, **kwargs):
            result = value(*args, **kwargs)
            return result if name == "execute" else _ReadOnly(result)

        return call


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--starts-on")
    ap.add_argument("--owner")
    ap.add_argument("--csv", type=Path)
    args = ap.parse_args(argv)

    db = _ReadOnly(get_supabase())
    owner = _owner(db, args.owner)
    ledger_from = (rm.active_master(db, owner) or {}).get("starts_on")
    reports = rm.completed_reports(db, owner)
    starts_on = rm._check_starts_on(args.starts_on) or ledger_from or (rm.week_start_of(reports[0]) if reports else None)
    chain = [(r, rm._calculated_rows(db, owner, r["id"])) for r in reports]
    defaults = rm._stored_defaults(rm._snapshots(db, owner))
    master = rm.master_amounts(db, owner)
    ticks = rm.fetch_all(
        lambda a, b: db.table("user_table_selections").select("report_id, user_id").eq("owner_id", owner)
        .order("id").range(a, b).execute()
    )
    approvals = rm.Approvals(starts_on, frozenset((t["report_id"], t["user_id"]) for t in ticks))
    old = rm.compute_chain(chain, master, defaults, ledger_from)
    new = rm.compute_chain(chain, master, defaults, ledger_from, approvals=approvals)
    names = rm._names(db, owner) if args.csv else {}

    def total(lines, keys, attr):
        return sum((getattr(lines[k], attr) or Decimal(0) for k in keys), Decimal(0))

    print(f"Ledger starts: {ledger_from or 'earliest week'}   Rule simulated from: {starts_on}")
    print(f"Saved ticks today: {len(ticks)}\n")
    print(f"{'week':<24}{'users':>7}{'ticked':>8}{'rule':>6}{'old add':>12}{'new add':>12}{'old closing':>14}{'new closing':>14}{'differ':>8}")
    detail = []
    for report, rows in chain:
        keys = [(report["id"], r["user_id"]) for r in rows]
        differ = [k for k in keys if old[k].closing != new[k].closing]
        week = f"{report.get('period_start')}..{str(report.get('period_end'))[5:]}"
        print(f"{week:<24}{len(keys):>7}{sum(1 for k in keys if k in approvals.ticked):>8}"
              f"{'yes' if approvals.applies(report) else 'no':>6}{total(old, keys, 'addition'):>12}"
              f"{total(new, keys, 'addition'):>12}{total(old, keys, 'closing'):>14}{total(new, keys, 'closing'):>14}{len(differ):>8}")
        for k in differ:
            detail.append([report.get("period_start"), report.get("period_end"), names.get(k[1], ""),
                           "yes" if k in approvals.ticked else "no", old[k].addition, new[k].addition,
                           old[k].closing, new[k].closing])
    if args.csv:
        args.csv.parent.mkdir(parents=True, exist_ok=True)
        with args.csv.open("w", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(["period_start", "period_end", "username", "ticked", "old_addition", "new_addition",
                             "old_closing", "new_closing"])
            writer.writerows(detail)
        print(f"\nPer-user differences: {args.csv} ({len(detail)} rows)")
    print("\nNothing was written.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
