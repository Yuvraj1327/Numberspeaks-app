"""
Edit the dates (week start / week end) of an existing weekly report.

What a date change touches, and what it never touches
-----------------------------------------------------
* It rewrites `reports.period_start / period_end` ONLY. The report keeps its id, so its results,
  referral entries, calculation history, WhatsApp records and its Carry Forward (SURPLUS) PDF stay
  attached to it. The upload time (`uploaded_at`) and the Carry Forward submission time are never written.
* No calculated number is recomputed or edited. The week's dates are shown everywhere by reading the report,
  so Reports, Results and the weekly history pick the new dates up by themselves.

Overlapping weeks ARE allowed here (the admin may set any dates). The only date this refuses outright is the
exact same start AND end as another week, because the database allows one report per exact period.

Why some changes are refused
----------------------------
A date is not only a label. Two things in the app are derived from it, and changing either one after the
fact would silently make saved numbers wrong, so such a change is refused with an explanation:

1. WEEK ORDER. Carry-forward balances flow from each week into the next one, in date order. Moving a week
   across another week changes which weeks come "before" it. That is refused when the moved week, or any week
   it would cross, has already been calculated.
2. REFERRAL DATES. A standing referral applies from / until a week. Moving this week across one of those
   dates would change whether the referral counts for it, so that is refused too.

Everything else (a correction that keeps the same neighbours and referral boundaries) cannot change any
figure and is allowed, even on a calculated week.
"""

import logging
from typing import List, Optional

from fastapi import HTTPException, status
from supabase import Client

from app.services import referral_service
from app.services.carry_forward_service import TIMEZONE_NAME, ist_now
from app.services.reports_service import (
    is_unique_violation,
    list_reports,
    report_sort_key,
    safe_error,
)
from app.services.users_service import week_label

logger = logging.getLogger("numberspeaks")


def _week(report: dict) -> str:
    return week_label(report) or f"'{report.get('file_name') or 'a report'}'"


def _conflict(detail: str, code: str) -> HTTPException:
    return HTTPException(status_code=status.HTTP_409_CONFLICT, detail=detail, headers={"X-Error-Code": code})


def crossed_reports(reports: List[dict], report: dict, new_report: dict) -> List[dict]:
    """The other reports whose position relative to this one flips when its dates change."""
    old_key, new_key = report_sort_key(report), report_sort_key(new_report)
    crossed = []
    for other in reports:
        if other["id"] == report["id"]:
            continue
        key = report_sort_key(other)
        if (old_key < key) != (new_key < key):
            crossed.append(other)
    return crossed


def check_period_change(
    db: Client, owner_id: str, report: dict, start: str, end: str, allow_recalculation: bool = False
) -> None:
    """Raises a 4xx explaining why the change is not allowed; returns None when it is safe.

    `allow_recalculation` is only passed by the Smart Date Correction workflow, which has already shown the
    admin the old-vs-new figures and recalculates every affected week itself: the week-order and referral
    refusals below are then replaced by that workflow, the duplicate-period refusal is not.
    """
    if report.get("period_start") == start and report.get("period_end") == end:
        raise HTTPException(status_code=422, detail="These are already this report's dates; nothing to change.")

    reports = list_reports(db, owner_id)
    # Overlapping another week is fine; only the EXACT same start and end is taken (one report per exact period).
    same = next(
        (r for r in reports if r["id"] != report["id"] and r.get("period_start") == start and r.get("period_end") == end),
        None,
    )
    if same is not None:
        raise _conflict(
            f"A report for {_week(same)} already exists with exactly these dates. "
            "Change the start or the end by at least a day.",
            "period_exists",
        )

    if allow_recalculation:
        return

    moved = {**report, "period_start": start, "period_end": end}
    crossed = crossed_reports(reports, report, moved)
    calculated = [r for r in crossed if r.get("status") == "completed"]
    if calculated or (crossed and report.get("status") == "completed"):
        who = calculated[0] if calculated else crossed[0]
        raise _conflict(
            (
                f"Not changed: these dates would move this week past {_week(who)}, which changes the order of "
                "the weeks. Carry-forward balances are worked out in week order and "
                + ("that week has" if calculated else "this week has")
                + " already been calculated, so its saved figures would no longer be correct. "
                "Use 'Review changes' in Edit week dates to see the old and new figures and recalculate the "
                "affected weeks safely."
            ),
            "period_order_locked",
        )

    for link in referral_service.fetch_link_rows(db, owner_id):
        if referral_service.link_applies(link, report) != referral_service.link_applies(link, moved):
            names = referral_service.all_user_names(db, owner_id)
            pair = f"{names.get(link['referrer_user_id'], 'a referrer')} → {names.get(link['referred_user_id'], 'a user')}"
            raise _conflict(
                (
                    f"Not changed: these dates cross the start or end of the referral {pair}, so the referral "
                    "would count (or stop counting) for this week and its bonus would change. "
                    "Use 'Review changes' in Edit week dates to see which bonuses change and recalculate safely."
                ),
                "period_referral_locked",
            )


def change_period(
    db: Client, owner_id: str, report: dict, start: str, end: str, allow_recalculation: bool = False
) -> dict:
    """Validates and applies the new dates, records the audit row, and returns the updated report."""
    check_period_change(db, owner_id, report, start, end, allow_recalculation)
    old = {"period_start": report.get("period_start"), "period_end": report.get("period_end")}
    new = {"period_start": start, "period_end": end}

    def write(values: dict) -> None:
        db.table("reports").update(values).eq("owner_id", owner_id).eq("id", report["id"]).execute()

    try:
        write(new)
    except Exception as exc:  # noqa: BLE001
        if is_unique_violation(exc):
            raise _conflict("A report for exactly these dates already exists.", "period_exists") from exc
        logger.warning("Date change failed for report %s: %s", report["id"], safe_error(exc))
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "Could not save the new dates.") from exc

    try:
        db.table("report_period_edits").insert(
            {
                "owner_id": owner_id,
                "report_id": report["id"],
                "old_period_start": old["period_start"],
                "old_period_end": old["period_end"],
                "new_period_start": start,
                "new_period_end": end,
                "changed_at": ist_now().isoformat(),
                "changed_timezone": TIMEZONE_NAME,
            }
        ).execute()
        # The Carry Forward PDF stays on the same report; its stored copy of the dates follows the report.
        db.table("carry_forward_imports").update(new).eq("owner_id", owner_id).eq("report_id", report["id"]).execute()
    except Exception as exc:  # noqa: BLE001
        # No unaudited change is left behind: put the dates back.
        logger.warning("Date change audit failed for report %s: %s", report["id"], safe_error(exc))
        try:
            write(old)
        except Exception as undo_exc:  # noqa: BLE001
            logger.error("Could not undo the date change of report %s: %s", report["id"], safe_error(undo_exc))
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE,
            "The dates were not changed because the change could not be recorded. Please try again.",
        ) from exc

    return {**report, **new}


def period_history(db: Client, owner_id: str, report_id: str) -> List[dict]:
    rows = (
        db.table("report_period_edits")
        .select("*")
        .eq("owner_id", owner_id)
        .eq("report_id", report_id)
        .order("changed_at")
        .execute()
        .data
        or []
    )
    return rows
