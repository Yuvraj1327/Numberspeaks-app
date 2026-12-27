"""
The Bonus Approval checkbox of the RM Report: which users' Default Bonus the admin approved in ONE weekly report.

One row in user_table_selections = "approved". Un-ticking deletes the row. Every call is scoped by the
authenticated owner AND the report; the owner is never taken from the request. An approval puts the user into the
Transferable Bonus and, in weeks under the Bonus Approval rule, adds the shortfall to the surplus. The bonus
engine never reads it, and it is NOT a payment / transfer status (that is the LR ledger's actual_transferred).

Changes are idempotent set operations (tick these / untick these), so two devices saving at the same time
merge instead of overwriting each other, and a repeated request changes nothing.
"""

import logging
from typing import Iterable, List, Set

from fastapi import HTTPException, status
from supabase import Client

from app.services import rm_surplus_service as rm
from app.services.reports_service import chunked, fetch_all, is_valid_uuid
from app.services.rm_exemption_service import bonus_exempt_ids, exempt_user_ids

logger = logging.getLogger("numberspeaks")

TABLE = "user_table_selections"


def report_user_ids(db: Client, owner_id: str, report_id: str) -> Set[str]:
    """The users of this report who can be approved (its bonus_results rows, without Bonus Exempt IDs)."""
    rows = fetch_all(
        lambda a, b: db.table("bonus_results")
        .select("user_id")
        .eq("owner_id", owner_id)
        .eq("report_id", report_id)
        .order("id")
        .range(a, b)
        .execute()
    )
    return {r["user_id"] for r in rows} - bonus_exempt_ids(db, owner_id)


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
    with rm._owner_lock(owner_id):  # noqa: SLF001 - an approval and a ledger re-derive never interleave
        before = set(get_selected(db, owner_id, report_id))
        changed = [u for u in wanted if (u in before) != selected]  # repeating a request changes nothing
        _write(db, owner_id, report_id, changed, selected)
    return get_selected(db, owner_id, report_id, members)


def clear_selected(db: Client, owner_id: str, report_id: str) -> None:
    """Remove all approvals of this report's table. The approval of a user hidden from it is kept."""
    with rm._owner_lock(owner_id):  # noqa: SLF001
        shown = sorted(set(get_selected(db, owner_id, report_id)) - exempt_user_ids(db, owner_id))
        _write(db, owner_id, report_id, shown, False)


def _write(db: Client, owner_id: str, report_id: str, user_ids: List[str], approved: bool) -> None:
    """Stores a real change of approval, audits it and re-derives the surplus it affects."""
    if not user_ids:
        return
    for chunk in chunked(user_ids, 200):
        if approved:
            db.table(TABLE).upsert(
                [{"owner_id": owner_id, "report_id": report_id, "user_id": u} for u in chunk],
                on_conflict="owner_id,report_id,user_id",
            ).execute()
        else:
            db.table(TABLE).delete().eq("owner_id", owner_id).eq("report_id", report_id).in_("user_id", chunk).execute()
    old, new = ("unapproved", "approved") if approved else ("approved", "unapproved")
    rm.audit_many(db, owner_id, "bonus_approval_changed", report_id,
                  [(u, {"old": old, "new": new, "admin_id": owner_id}) for u in user_ids])
    rm.sync_if_approval_rule(db, owner_id)


def reattach_to_report(db: Client, owner_id: str, old_report_id: str, new_report_id: str) -> None:
    """When a week's main report is deliberately replaced, its ticks move with the week (users keep their ids)."""
    db.table(TABLE).update({"report_id": new_report_id}).eq("owner_id", owner_id).eq("report_id", old_report_id).execute()
