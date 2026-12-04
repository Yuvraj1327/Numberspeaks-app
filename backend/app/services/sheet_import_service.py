"""
Turns the referral rows of an imported bonus sheet (R.N / P/L / R.B) into referral entries.

Runs right after the report's rows were saved. For every referral row it:
  * finds the referred client by Client ID (or adopts a user already named like it) and only
    creates a user when none exists — never a duplicate;
  * creates ONE referral entry (referrer -> referred) at the referrer's default rate;
  * keeps the sheet's own numbers on the entry (source_rb / source_referred_pl). They are never
    overwritten by the calculation, which writes its own rb_coins beside them.

The referred client's P/L for the bonus is the WEEKLY DIFFERENCE from the report when that client
has a row in this report. A referred client that is not in this report has no cumulative figure
to subtract from, so the sheet's printed P/L is used as the period amount (the existing "manual
amount" behaviour). If that P/L is unreadable ('#####') too, nothing is guessed: the entry is
kept without an amount and reported, so the admin can enter it by hand.
"""

import logging
from typing import Dict, List

from supabase import Client

from app.schemas.report import ExtractedRecord
from app.services.referral_service import _default_rate as default_referral_rate
from app.services.referral_service import fetch_entry_rows
from app.services.reports_service import (
    fetch_all,
    get_bonus_results_for_report,
    resolve_existing_user,
    safe_error,
)

logger = logging.getLogger("numberspeaks")


def import_sheet_referrals(db: Client, owner_id: str, report_id: str, records: List[ExtractedRecord]) -> List[str]:
    """Returns warnings (never raises for a bad row)."""
    sheet_records = [r for r in records if r.client_id and r.referral_rows]
    if not sheet_records:
        return []

    warnings: List[str] = []
    users = fetch_all(
        lambda a, b: db.table("users")
        .select("id, name, level, whatsapp_number, client_id")
        .eq("owner_id", owner_id)
        .order("id")
        .range(a, b)
        .execute()
    )
    by_name: Dict[str, dict] = {u["name"]: u for u in users}
    by_client: Dict[str, dict] = {u["client_id"]: u for u in users if u.get("client_id")}
    in_report = {row["user_id"] for row in get_bonus_results_for_report(db, owner_id, report_id)}
    linked = {e["referred_user_id"]: e["referrer_user_id"] for e in fetch_entry_rows(db, owner_id, report_id)}

    def referred_user(rn: str):
        user, conflict = resolve_existing_user(by_name, by_client, rn, rn)
        if conflict:
            return None, conflict
        if user is None:
            try:
                created = db.table("users").insert({"owner_id": owner_id, "name": rn, "client_id": rn}).execute().data[0]
            except Exception as exc:  # noqa: BLE001
                logger.warning("Could not create referred client: %s", safe_error(exc))
                return None, "the user could not be created"
            by_name[rn] = created
            by_client[rn] = created
            return created, None
        if not user.get("client_id"):
            try:
                db.table("users").update({"client_id": rn}).eq("owner_id", owner_id).eq("id", user["id"]).execute()
                user["client_id"] = rn
                by_client[rn] = user
            except Exception as exc:  # noqa: BLE001
                logger.warning("Could not link referred client: %s", safe_error(exc))
        return user, None

    for record in sheet_records:
        referrer = by_client.get(record.client_id)
        if referrer is None:
            continue
        rate = None
        for row in record.referral_rows:
            referred, problem = referred_user(row.rn)
            if referred is None:
                warnings.append(f"Client {record.client_id}: referral R.N {row.rn} skipped — {problem}.")
                continue
            if referred["id"] == referrer["id"]:
                warnings.append(f"Client {record.client_id}: referral R.N {row.rn} is the client itself — skipped.")
                continue
            if referred["id"] in linked:
                other = "this client" if linked[referred["id"]] == referrer["id"] else "another referrer"
                warnings.append(
                    f"Client {record.client_id}: R.N {row.rn} is already linked to {other} in this report — "
                    "skipped so its result is not counted twice."
                )
                continue

            manual = None
            if referred["id"] not in in_report:
                manual = row.referred_pl
                if manual is None:
                    warnings.append(
                        f"Client {record.client_id}: the P/L for R.N {row.rn} could not be read ('#####') and that "
                        "client is not in this report, so its R.B was not calculated. The sheet's R.B "
                        f"({row.rb}) was kept; enter the P/L manually in the referral ledger."
                    )
            if rate is None:
                rate = default_referral_rate(db, owner_id, referrer["id"])
            try:
                db.table("referral_entries").insert(
                    {
                        "owner_id": owner_id,
                        "report_id": report_id,
                        "referrer_user_id": referrer["id"],
                        "referred_user_id": referred["id"],
                        "rate": rate,
                        "manual_amount": manual,
                        "note": "Imported from the bonus sheet",
                        "source_rb": row.rb,
                        "source_referred_pl": row.referred_pl,
                    }
                ).execute()
                linked[referred["id"]] = referrer["id"]
            except Exception as exc:  # noqa: BLE001
                logger.warning("Could not save an imported referral: %s", safe_error(exc))
                warnings.append(f"Client {record.client_id}: referral R.N {row.rn} could not be saved.")
    return warnings
