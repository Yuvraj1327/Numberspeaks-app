"""
Check real weekly "Party Profit Loss" PDFs end to end WITHOUT touching Supabase or any real data
(everything runs against an in-memory database).

    cd backend
    venv/bin/python scripts/verify_weekly_pdfs.py --user 05BASU999 --mode baseline \
        "/path/Party Profit Loss (13).pdf=2026-09-07" \
        "/path/Party Profit Loss (14).pdf=2026-09-14" \
        "/path/Party Profit Loss (15).pdf=2026-09-21"

Each argument is  PATH=PERIOD_START  (the Monday/first day of that report's week, YYYY-MM-DD); the order
of the arguments does not matter — weeks are calculated by date. --mode is how users with no earlier
report are treated: baseline (zero bonus) or calculate (3% of the full total).
"""

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from tests.real_pdf_check import run  # noqa: E402


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("pdfs", nargs="+", metavar="PATH=PERIOD_START")
    ap.add_argument("--user", required=True, help="User Name / Client ID to print, e.g. 05BASU999")
    ap.add_argument("--mode", choices=["baseline", "calculate"], default="baseline")
    args = ap.parse_args()
    pairs = []
    for item in args.pdfs:
        path, _, start = item.rpartition("=")
        pairs.append((path, start))
    out = run(pairs, args.user, args.mode)
    print("EXTRACTION")
    for e in out["extraction"]:
        print(f"  {e['file']}: pages={e['pages']} rows={e['rows']} admin_rows={e['admin_rows']} "
              f"{args.user}_rows={e['user_rows']} {args.user}_P/L={e['user_profit_loss']} warnings={len(e['warnings'])}")
        for w in e["warnings"][:5]:
            print("     !", w)
    print(f"\nRESULTS FOR {args.user} (mode for first reports: {args.mode})")
    for w in out["weeks"]:
        r = w["row"]
        print(f"  week {w['period_start']}: first-report users={w['preview']['first_report_user_count']} "
              f"admin rows excluded={w['preview']['admin_excluded_count']}")
        if r is None:
            print("     user not found in this report")
            continue
        print("     ", {k: r.get(k) for k in ("calc_basis", "previous_report_total", "current_report_total",
                                              "weekly_change", "personal_adjustment", "payable_bonus",
                                              "carry_forward_balance")})


if __name__ == "__main__":
    main()
