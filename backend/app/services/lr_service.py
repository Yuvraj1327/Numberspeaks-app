"""
The LR Bonus ledger — kept completely separate from the Win/Loss carry-forward.

One ledger row per client per weekly report:

    previous LR bonus   the client's T.B from the IMMEDIATELY previous calculated report
                        ('ledger'), or a value the admin typed ('manual'). A client with no entry
                        in an existing previous report gets 0 and source 'missing' (flagged) —
                        an older week's value is never reused silently. 'none' = the very first
                        report, nothing before it.
    total bonus (T.B)   own L.B + total R.B for the week (from bonus_results)
    LR bonus surplus    MAX(previous LR bonus - T.B, 0)
    actual transferred  entered / edited by the admin ONLY. Never derived from the surplus or the
                        payable bonus, and recalculating a week never touches it.

Every calculation and every admin edit is also appended to lr_bonus_history, so earlier figures
stay readable after a recalculation or a correction.

Recalculating a week updates ONLY that week's ledger row. Weeks are locked once a later week is
calculated (see assert_report_modifiable), so earlier weeks are never overwritten.
"""

import logging
from datetime import datetime, timezone
from decimal import Decimal
from typing import Dict, List, Optional, Tuple

from fastapi import HTTPException, status
from supabase import Client

from app.schemas.bonus import ReferralLine
from app.schemas.lr import LrHistoryEntry, LrLedgerEntry
from app.services.bonus_calculator import NO_COINS, lr_surplus, to_decimal
from app.services.referral_service import fetch_entry_rows
from app.services.reports_service import (
    INSERT_CHUNK,
    chunked,
    fetch_all,
    is_valid_uuid,
    list_reports,
    report_sort_key,
    safe_error,
)

logger = logging.getLogger("numberspeaks")


def _opt(value) -> Optional[float]:
    return None if value is None else float(value)


def fetch_ledger_rows(db: Client, owner_id: str, report_id: str) -> List[dict]:
    return fetch_all(
        lambda a, b: db.table("lr_bonus_ledger")
        .select("*")
        .eq("owner_id", owner_id)
        .eq("report_id", report_id)
        .order("id")
        .range(a, b)
        .execute()
    )


def previous_completed_report(db: Client, owner_id: str, report: dict) -> Optional[dict]:
    """The immediately previous completed report (by period), or None for the first one."""
    mine = report_sort_key(report)
    earlier = [
        r
        for r in list_reports(db, owner_id)
        if r.get("status") == "completed" and r["id"] != report["id"] and report_sort_key(r) < mine
    ]
    earlier.sort(key=report_sort_key, reverse=True)
    return earlier[0] if earlier else None


def derive_previous_lr(
    previous_report: Optional[dict], previous_ledger: Dict[str, dict], user_id: str
) -> Tuple[Decimal, str]:
    """(Previous LR Bonus, source) for one client — see the module docstring."""
    if previous_report is None:
        return NO_COINS, "none"
    row = previous_ledger.get(user_id)
    if row is None:
        return NO_COINS, "missing"
    return to_decimal(row["total_bonus"]), "ledger"


def save_ledger_rows(
    db: Client, owner_id: str, report_id: str, items: List[dict], existing: Dict[str, dict], now: str
) -> List[str]:
    """
    Inserts/updates this report's ledger rows and appends a 'calculated' history line for each.
    `items`: dicts with user_id, previous_lr_bonus, previous_lr_source, total_bonus, lr_surplus.
    An existing row keeps its actual_transferred and note. Returns error messages (best effort).
    """
    errors: List[str] = []
    ledger_ids: Dict[str, str] = {}

    new_items = [i for i in items if i["user_id"] not in existing]
    for chunk in chunked(new_items, INSERT_CHUNK):
        payload = [
            {
                "owner_id": owner_id,
                "report_id": report_id,
                "user_id": i["user_id"],
                "previous_lr_bonus": i["previous_lr_bonus"],
                "previous_lr_source": i["previous_lr_source"],
                "total_bonus": i["total_bonus"],
                "lr_surplus": i["lr_surplus"],
                "updated_at": now,
            }
            for i in chunk
        ]
        try:
            for row in db.table("lr_bonus_ledger").insert(payload).execute().data:
                ledger_ids[row["user_id"]] = row["id"]
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not save LR ledger rows: %s", safe_error(exc))
            errors.append("Bonuses were saved but part of the LR Bonus ledger could not be recorded. Calculate again.")

    for i in items:
        old = existing.get(i["user_id"])
        if old is None:
            continue
        try:
            db.table("lr_bonus_ledger").update(
                {
                    "previous_lr_bonus": i["previous_lr_bonus"],
                    "previous_lr_source": i["previous_lr_source"],
                    "total_bonus": i["total_bonus"],
                    "lr_surplus": i["lr_surplus"],
                    "updated_at": now,
                }
            ).eq("owner_id", owner_id).eq("id", old["id"]).execute()
            ledger_ids[i["user_id"]] = old["id"]
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not update an LR ledger row: %s", safe_error(exc))
            errors.append("Bonuses were saved but part of the LR Bonus ledger could not be updated. Calculate again.")

    history = [
        {
            "owner_id": owner_id,
            "ledger_id": ledger_ids[i["user_id"]],
            "report_id": report_id,
            "user_id": i["user_id"],
            "event": "calculated",
            "previous_lr_bonus": i["previous_lr_bonus"],
            "total_bonus": i["total_bonus"],
            "lr_surplus": i["lr_surplus"],
            "actual_transferred": (existing.get(i["user_id"]) or {}).get("actual_transferred"),
        }
        for i in items
        if i["user_id"] in ledger_ids
    ]
    for chunk in chunked(history, INSERT_CHUNK):
        try:
            db.table("lr_bonus_history").insert(chunk).execute()
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not save LR history: %s", safe_error(exc))
            errors.append("The LR Bonus ledger was saved but part of its history could not be recorded.")
    return errors


# --- reading ------------------------------------------------------------------------


def _directory(db: Client, owner_id: str) -> Dict[str, dict]:
    return {
        u["id"]: u
        for u in fetch_all(
            lambda a, b: db.table("users")
            .select("id, name, client_id")
            .eq("owner_id", owner_id)
            .order("id")
            .range(a, b)
            .execute()
        )
    }


def to_entry(row: dict, users: Dict[str, dict], report: Optional[dict]) -> LrLedgerEntry:
    user = users.get(row["user_id"]) or {}
    return LrLedgerEntry(
        ledger_id=row["id"],
        report_id=row["report_id"],
        user_id=row["user_id"],
        user_name=user.get("name"),
        client_id=user.get("client_id"),
        period_start=(report or {}).get("period_start"),
        period_end=(report or {}).get("period_end"),
        previous_lr_bonus=float(row["previous_lr_bonus"]),
        previous_lr_source=row["previous_lr_source"],
        total_bonus=float(row["total_bonus"]),
        lr_surplus=float(row["lr_surplus"]),
        actual_transferred=_opt(row.get("actual_transferred")),
        transferred_updated_at=row.get("transferred_updated_at"),
        note=row.get("note"),
        updated_at=row.get("updated_at"),
    )


def list_ledger(db: Client, owner_id: str, report: dict) -> List[LrLedgerEntry]:
    users = _directory(db, owner_id)
    entries = [to_entry(r, users, report) for r in fetch_ledger_rows(db, owner_id, report["id"])]
    entries.sort(key=lambda e: (e.user_name or "", e.user_id))
    return entries


def annotate_lr(db: Client, owner_id: str, report_id: str, results: list) -> list:
    """Adds the LR ledger figures and the referral-wise R.B lines to BonusResult objects."""
    ledger = {r["user_id"]: r for r in fetch_ledger_rows(db, owner_id, report_id)}
    entries = fetch_entry_rows(db, owner_id, report_id)
    users = _directory(db, owner_id) if entries else {}

    lines: Dict[str, List[ReferralLine]] = {}
    for e in entries:
        referred = users.get(e["referred_user_id"]) or {}
        manual = e.get("manual_amount")
        pl = manual if manual is not None else e.get("amount")
        lines.setdefault(e["referrer_user_id"], []).append(
            ReferralLine(
                entry_id=e["id"],
                referred_user_id=e["referred_user_id"],
                referred_name=referred.get("name"),
                referred_client_id=referred.get("client_id"),
                rate=float(e["rate"]),
                referred_pl=_opt(pl),
                amount_source="report" if manual is None else "manual",
                adjustment=_opt(e.get("adjustment")),
                rb=_opt(e.get("rb_coins")),
                source_rb=_opt(e.get("source_rb")),
                source_referred_pl=_opt(e.get("source_referred_pl")),
            )
        )

    for r in results:
        row = ledger.get(r.user_id)
        if row is not None:
            r.previous_lr_bonus = float(row["previous_lr_bonus"])
            r.previous_lr_source = row["previous_lr_source"]
            r.lr_surplus = float(row["lr_surplus"])
            r.actual_transferred = _opt(row.get("actual_transferred"))
        r.referral_lines = lines.get(r.user_id, [])
    return results


# --- admin edits ----------------------------------------------------------------------


def update_ledger(db: Client, owner_id: str, report: dict, user_id: str, changes: dict) -> LrLedgerEntry:
    """
    Applies the admin's edit to one client's ledger row for one week: the coins actually
    transferred, and/or a manual Previous LR Bonus (null = go back to the previous week's T.B).
    The surplus is recomputed from the stored T.B; the transferred coins are stored as typed.
    """
    if not is_valid_uuid(user_id):
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="No such client in this report.")
    rows = [r for r in fetch_ledger_rows(db, owner_id, report["id"]) if r["user_id"] == user_id]
    if not rows:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="No LR Bonus entry for this client in this report. Calculate the report first.",
        )
    row = rows[0]
    now = datetime.now(timezone.utc).isoformat()
    updates: dict = {}
    events: List[str] = []

    prev = to_decimal(row["previous_lr_bonus"])
    if "previous_lr_bonus" in changes:
        value = changes["previous_lr_bonus"]
        if value is None:
            previous_report = previous_completed_report(db, owner_id, report)
            previous_ledger = (
                {r["user_id"]: r for r in fetch_ledger_rows(db, owner_id, previous_report["id"])}
                if previous_report
                else {}
            )
            prev, source = derive_previous_lr(previous_report, previous_ledger, user_id)
        else:
            prev, source = to_decimal(value), "manual"
        updates["previous_lr_bonus"] = float(prev)
        updates["previous_lr_source"] = source
        updates["lr_surplus"] = float(lr_surplus(prev, row["total_bonus"]))
        events.append("previous_lr_updated")

    if "actual_transferred" in changes:
        value = changes["actual_transferred"]
        updates["actual_transferred"] = None if value is None else float(value)
        updates["transferred_updated_at"] = now
        events.append("transfer_updated")

    if "note" in changes:
        updates["note"] = (changes["note"] or "").strip() or None

    if updates:
        updates["updated_at"] = now
        db.table("lr_bonus_ledger").update(updates).eq("owner_id", owner_id).eq("id", row["id"]).execute()
        row = {**row, **updates}
        for event in events:
            try:
                db.table("lr_bonus_history").insert(
                    {
                        "owner_id": owner_id,
                        "ledger_id": row["id"],
                        "report_id": report["id"],
                        "user_id": user_id,
                        "event": event,
                        "previous_lr_bonus": row["previous_lr_bonus"],
                        "total_bonus": row["total_bonus"],
                        "lr_surplus": row["lr_surplus"],
                        "actual_transferred": row.get("actual_transferred"),
                    }
                ).execute()
            except Exception as exc:  # noqa: BLE001
                logger.warning("Could not save LR history: %s", safe_error(exc))

    return to_entry(row, _directory(db, owner_id), report)


def user_history(db: Client, owner_id: str, user_id: str) -> List[LrHistoryEntry]:
    """Every LR ledger event for one client (newest first): calculations and admin edits."""
    rows = fetch_all(
        lambda a, b: db.table("lr_bonus_history")
        .select("*")
        .eq("owner_id", owner_id)
        .eq("user_id", user_id)
        .order("created_at", desc=True)
        .order("id")
        .range(a, b)
        .execute()
    )
    reports = {r["id"]: r for r in list_reports(db, owner_id)}
    return [
        LrHistoryEntry(
            history_id=r["id"],
            ledger_id=r.get("ledger_id"),
            report_id=r["report_id"],
            period_start=(reports.get(r["report_id"]) or {}).get("period_start"),
            period_end=(reports.get(r["report_id"]) or {}).get("period_end"),
            event=r["event"],
            previous_lr_bonus=float(r["previous_lr_bonus"]),
            total_bonus=float(r["total_bonus"]),
            lr_surplus=float(r["lr_surplus"]),
            actual_transferred=_opt(r.get("actual_transferred")),
            created_at=r["created_at"],
        )
        for r in rows
    ]
