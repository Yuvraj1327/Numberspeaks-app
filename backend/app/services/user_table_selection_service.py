"""
Saved checkbox selection of the User Table: which users the admin ticked in ONE weekly report.

One row in user_table_selections = "ticked". Un-ticking deletes the row. Every call is scoped by the
authenticated owner AND the report; the owner is never taken from the request. This is only a tick-mark:
nothing here is read by the bonus calculation, and it is NOT a payment / transfer status (that is the LR
ledger's actual_transferred).

Changes are idempotent set operations (tick these / untick these), so two devices saving at the same time
merge instead of overwriting each other, and a repeated request changes nothing.
"""

import logging
from typing import Iterable, List, Set

from fastapi import HTTPException, status
from supabase import Client

from app.services.reports_service import chunked, fetch_all, is_valid_uuid

logger = logging.getLogger("numberspeaks")

TABLE = "user_table_selections"


def report_user_ids(db: Client, owner_id: str, report_id: str) -> Set[str]:
    """The users that belong to this report (its bonus_results rows)."""
    rows = fetch_all(
        lambda a, b: db.table("bonus_results")
        .select("user_id")
        .eq("owner_id", owner_id)
        .eq("report_id", report_id)
        .order("id")
        .range(a, b)
        .execute()
    )
    return {r["user_id"] for r in rows}


def get_selected(db: Client, owner_id: str, report_id: str, only_of: Iterable[str] = None) -> List[str]:
    """Ticked user ids of this report. `only_of` drops ids of users no longer in the report."""
    rows = fetch_all(
        lambda a, b: db.table(TABLE)
        .select("user_id")
        .eq("owner_id", owner_id)
        .eq("report_id", report_id)
        .order("id")
        .range(a, b)
        .execute()
    )
    ids = {r["user_id"] for r in rows}
    if only_of is not None:
        ids &= set(only_of)
    return sorted(ids)


def set_selected(db: Client, owner_id: str, report_id: str, user_ids: List[str], selected: bool) -> List[str]:
    """Tick or untick `user_ids` in this report. Every id must belong to this report (422 otherwise);
    nothing is saved if any is wrong. Returns the report's full saved selection."""
    wanted = list(dict.fromkeys(user_ids))  # de-duplicated, order kept
    bad = [u for u in wanted if not is_valid_uuid(u)]
    members = report_user_ids(db, owner_id, report_id)
    foreign = [u for u in wanted if u not in members]
    if bad or foreign:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail=f"{len(bad) + len(set(foreign) - set(bad))} of the given users are not in this report. Nothing was saved.",
        )
    if selected:
        for chunk in chunked(wanted, 200):
            db.table(TABLE).upsert(
                [{"owner_id": owner_id, "report_id": report_id, "user_id": u} for u in chunk],
                on_conflict="owner_id,report_id,user_id",
            ).execute()
    else:
        for chunk in chunked(wanted, 200):
            db.table(TABLE).delete().eq("owner_id", owner_id).eq("report_id", report_id).in_("user_id", chunk).execute()
    return get_selected(db, owner_id, report_id, members)


def clear_selected(db: Client, owner_id: str, report_id: str) -> None:
    """Deselect all: removes this report's ticks only."""
    db.table(TABLE).delete().eq("owner_id", owner_id).eq("report_id", report_id).execute()


def reattach_to_report(db: Client, owner_id: str, old_report_id: str, new_report_id: str) -> None:
    """When a week's main report is deliberately replaced, its ticks move with the week (users keep their ids)."""
    db.table(TABLE).update({"report_id": new_report_id}).eq("owner_id", owner_id).eq("report_id", old_report_id).execute()
