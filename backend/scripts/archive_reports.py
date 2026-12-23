"""
Archive (hide, never delete) historical reports - preview, execute, verify.

    venv/bin/python -m scripts.archive_reports preview            # READ-ONLY; saves a baseline fingerprint file
    venv/bin/python -m scripts.archive_reports verify  --baseline FILE   # READ-ONLY
    venv/bin/python -m scripts.archive_reports execute --baseline FILE --confirm ARCHIVE-2-REPORTS --reason "..."

The reports are found by their exact week (default 9-15 Nov and 16-22 Nov 2026), never by file name; each must match
exactly ONE report or nothing happens. Archiving uses the same service functions as POST /reports/{id}/archive
(reports_service.archive_report_audited): it sets archived_at / archived_reason and writes one audit row, and touches
nothing else. Nothing is deleted, no previous_report_id changes, nothing is recalculated.

`execute` refuses to run unless the data still fingerprints exactly like the preview (so you approved what is there),
and it runs `verify` afterwards. The baseline contains real business data: it is written to backend/backups/ (git-ignored).
"""

import argparse
import hashlib
import json
import sys
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional, Tuple

from app.db.supabase_client import get_supabase
from app.services.reports_service import (
    archive_report_audited,
    fetch_all,
    is_archived,
    list_reports,
    report_sort_key,
)

DEFAULT_TARGETS = "2026-11-09:2026-11-15,2026-11-16:2026-11-22"
CONFIRM = "ARCHIVE-2-REPORTS"
BACKUPS = Path(__file__).resolve().parent.parent / "backups"

# Everything an archive must leave exactly as it is (rm_audit_log is checked separately: it only ever grows).
FINGERPRINTED = (
    "users", "reports", "bonus_results", "calculation_history", "referrers", "referral_links", "referral_entries",
    "lr_bonus_ledger", "lr_bonus_history", "carry_forward_imports", "carry_forward_entries", "report_date_corrections",
    "report_period_edits", "user_table_selections", "rm_master_surplus_imports", "rm_master_surplus_entries",
    "rm_weekly_surplus", "rm_transferable_exports", "bonus_settings",
)
CHILD_TABLES = (
    "bonus_results", "calculation_history", "referral_entries", "lr_bonus_ledger", "lr_bonus_history",
    "carry_forward_imports", "carry_forward_entries", "report_date_corrections", "report_period_edits",
    "user_table_selections", "rm_weekly_surplus", "rm_transferable_exports",
)
# Columns that legitimately change when a report is archived (the flag itself and its row timestamp).
IGNORED = {"reports": {"archived_at", "archived_reason", "updated_at"}}


def _rows(db, table: str, owner: str) -> Optional[List[dict]]:
    try:
        return fetch_all(lambda a, b: db.table(table).select("*").eq("owner_id", owner).order("id").range(a, b).execute())
    except Exception:  # noqa: BLE001 - a table this install does not have
        return None


def fingerprint(db, owner: str) -> Dict[str, dict]:
    out: Dict[str, dict] = {}
    for table in FINGERPRINTED:
        rows = _rows(db, table, owner)
        if rows is None:
            out[table] = {"rows": None, "sha256": None}
            continue
        ignored = IGNORED.get(table, set())
        canon = sorted((json.dumps({k: v for k, v in r.items() if k not in ignored}, sort_keys=True, default=str)
                        for r in rows))
        out[table] = {"rows": len(rows), "sha256": hashlib.sha256("\n".join(canon).encode()).hexdigest()}
    return out


def _owner(db, wanted: Optional[str]) -> str:
    if wanted:
        return wanted
    owners = sorted({r["owner_id"] for r in db.table("reports").select("owner_id").execute().data if r.get("owner_id")})
    if len(owners) != 1:
        sys.exit(f"{len(owners)} admins have reports; pass --owner <id>.")
    return owners[0]


def pick_targets(reports: List[dict], spec: str) -> List[dict]:
    chosen = []
    for part in spec.split(","):
        start, end = part.strip().split(":")
        hits = [r for r in reports if r.get("period_start") == start and r.get("period_end") == end]
        if len(hits) != 1:
            sys.exit(f"STOP: {len(hits)} reports have exactly the week {start}..{end} (expected 1). Nothing was changed.")
        chosen.append(hits[0])
    return chosen


def _count(db, table: str, owner: str, report_id: str) -> Optional[int]:
    try:
        return len(fetch_all(lambda a, b: db.table(table).select("id").eq("owner_id", owner).eq("report_id", report_id)
                             .range(a, b).execute()))
    except Exception:  # noqa: BLE001
        return None


def snapshot(db, owner: str, targets: List[dict]) -> dict:
    reports = list_reports(db, owner)  # internal view: archived included
    bonus = fetch_all(lambda a, b: db.table("bonus_results").select("report_id,previous_report_id,payable_bonus")
                      .eq("owner_id", owner).order("id").range(a, b).execute())
    per_report = {}
    for r in reports:
        mine = [x for x in bonus if x["report_id"] == r["id"]]
        per_report[r["id"]] = {
            "file_name": r.get("file_name"), "period": f'{r.get("period_start")}..{r.get("period_end")}',
            "status": r.get("status"), "rows": len(mine),
            "total_payable_sum": round(sum(float(x.get("payable_bonus") or 0) for x in mine), 2),
            "previous_report_ids": sorted({x["previous_report_id"] for x in mine if x.get("previous_report_id")}),
            "archived": is_archived(r),
        }
    audit = _rows(db, "rm_audit_log", owner) or []
    return {
        "owner": owner, "taken_at": datetime.now().isoformat(timespec="seconds"),
        "targets": [t["id"] for t in targets], "per_report": per_report,
        "fingerprints": fingerprint(db, owner), "audit_ids": sorted(a["id"] for a in audit),
    }


def report_preview(db, owner: str, targets: List[dict], snap: dict) -> None:
    ids = {t["id"] for t in targets}
    all_reports = sorted(list_reports(db, owner), key=report_sort_key)
    print("REPORTS TO BE ARCHIVED (found by exact week):")
    for t in targets:
        info = snap["per_report"][t["id"]]
        print(f'  {t["id"]}  {t.get("period_start")}..{t.get("period_end")}  status={t.get("status")}  file="{t.get("file_name")}"')
        print(f'      bonus rows {info["rows"]}, payable sum Rs {info["total_payable_sum"]:,}, archived now: {info["archived"]}')
        print("      linked records: " + ", ".join(f"{c}={_count(db, c, owner, t['id'])}" for c in CHILD_TABLES))
        try:
            files = db.storage.from_("reports").list(t["id"])
            print("      stored files: " + (", ".join(f"{f['name']} ({(f.get('metadata') or {}).get('size')} B)" for f in files) or "none"))
        except Exception:  # noqa: BLE001
            print("      stored files: (could not list)")
    print("\nDEPENDENCIES (bonus_results.previous_report_id; these links are NOT touched):")
    for r in all_reports:
        refs = snap["per_report"][r["id"]]["previous_report_ids"]
        hits = [i for i in refs if i in ids]
        if hits:
            print(f'  {r.get("period_start")}..{r.get("period_end")} "{r.get("file_name")}" points at '
                  + ", ".join(snap["per_report"][i]["period"] for i in hits))
    print("\nEVERY REPORT: status / bonus rows / payable sum (must be identical after the archive)")
    for r in all_reports:
        i = snap["per_report"][r["id"]]
        mark = "ARCHIVE" if r["id"] in ids else "keep   "
        print(f'  [{mark}] {i["period"]:<24} {i["status"]:<10} rows={i["rows"]:<4} payable=Rs {i["total_payable_sum"]:>12,.2f}  {i["file_name"]}')
    visible_now = [r for r in all_reports if not is_archived(r)]
    print(f"\nVISIBILITY: default Reports list shows {len(visible_now)} now -> {len([r for r in visible_now if r['id'] not in ids])} after; "
          f"the internal chain (carry-forward, Smart Date Correction, RM ledger, duplicate-week check) keeps all {len(all_reports)}.")
    print("The two reports stay reachable with 'Show archived' (?include_archived=true) and by id, and can be restored.")


def verify(db, owner: str, base: dict, expect_archived: List[str]) -> bool:
    now = snapshot(db, owner, [])
    ok = True

    def check(label: str, good: bool, detail: str = "") -> None:
        nonlocal ok
        ok &= good
        print(f'  [{"PASS" if good else "FAIL"}] {label}{(" - " + detail) if detail else ""}')

    print("VERIFY against the baseline taken before the archive:")
    for table, was in base["fingerprints"].items():
        cur = now["fingerprints"][table]
        check(f"{table}: rows and content unchanged", cur == was, f'rows {was["rows"]} -> {cur["rows"]}' if cur != was else f'{was["rows"]} rows')
    check("report ids and count unchanged", set(now["per_report"]) == set(base["per_report"]))
    for rid, was in base["per_report"].items():
        cur = now["per_report"].get(rid, {})
        same = all(cur.get(k) == was[k] for k in ("status", "rows", "total_payable_sum", "previous_report_ids", "period"))
        check(f'{was["period"]} {was["file_name"]}: status / rows / payable / previous_report_id links unchanged', same)
    default_visible = {r["id"] for r in list_reports(db, owner, include_archived=False)}
    everything = {r["id"] for r in list_reports(db, owner)}
    flagged = {rid for rid, i in now["per_report"].items() if i["archived"]}
    check("archived set is exactly the expected reports", flagged == set(expect_archived), f"{len(flagged)} archived")
    check("default list hides them", not (default_visible & set(expect_archived)) or not expect_archived)
    check("internal view (include_archived) still has them", set(expect_archived) <= everything)
    audit_now = set(now["audit_ids"])
    check("audit log: every earlier row still present", set(base["audit_ids"]) <= audit_now)
    new = audit_now - set(base["audit_ids"])
    audit_rows = {a["id"]: a for a in (_rows(db, "rm_audit_log", owner) or [])}
    kinds = sorted(audit_rows[i]["event"] for i in new)
    check("audit log: new rows are only report_archived entries", all(k == "report_archived" for k in kinds), f"{len(kinds)} new")
    print("\nRESULT:", "ALL CHECKS PASSED" if ok else "SOMETHING DIFFERS - STOP AND INVESTIGATE")
    return ok


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("mode", choices=("preview", "verify", "execute"))
    ap.add_argument("--targets", default=DEFAULT_TARGETS)
    ap.add_argument("--owner")
    ap.add_argument("--baseline", type=Path)
    ap.add_argument("--confirm")
    ap.add_argument("--reason", default="")
    args = ap.parse_args(argv)

    db = get_supabase()
    owner = _owner(db, args.owner)
    targets = pick_targets(list_reports(db, owner), args.targets)

    if args.mode == "preview":
        snap = snapshot(db, owner, targets)
        report_preview(db, owner, targets, snap)
        BACKUPS.mkdir(exist_ok=True)
        path = BACKUPS / f"archive_baseline_{datetime.now().strftime('%Y%m%d_%H%M%S')}.json"
        path.write_text(json.dumps(snap, indent=1))
        print(f"\nBaseline fingerprint saved to {path}\nNothing was written to the database.")
        return 0

    if not args.baseline or not args.baseline.exists():
        sys.exit("--baseline FILE (from `preview`) is required.")
    base = json.loads(args.baseline.read_text())
    if base["owner"] != owner or sorted(base["targets"]) != sorted(t["id"] for t in targets):
        sys.exit("The baseline is for different reports / another admin. Run preview again.")

    if args.mode == "verify":
        fresh = {r["id"]: r for r in list_reports(db, owner)}
        return 0 if verify(db, owner, base, [i for i in base["targets"] if is_archived(fresh[i])]) else 1

    # execute
    if args.confirm != CONFIRM:
        sys.exit(f"Refusing to write: pass --confirm {CONFIRM}")
    reason = args.reason.strip()
    if len(reason) < 3:
        sys.exit("--reason is required (at least 3 characters).")
    drift = {t: (c, base["fingerprints"][t]) for t, c in fingerprint(db, owner).items() if c != base["fingerprints"][t]}
    if drift:
        sys.exit(f"STOP: data changed since the preview ({', '.join(drift)}). Run preview again; nothing was changed.")
    done = []
    for t in targets:
        _row, changed = archive_report_audited(db, owner, t, reason)
        print(f'{"archived " if changed else "already archived (no change)"}: {t["id"]} {t.get("period_start")}..{t.get("period_end")}')
        done.append(t["id"])
    return 0 if verify(db, owner, base, done) else 1


if __name__ == "__main__":
    raise SystemExit(main())
