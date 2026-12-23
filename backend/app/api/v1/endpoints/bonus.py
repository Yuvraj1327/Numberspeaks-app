"""
Bonus calculation and results endpoints.

Flow: a report must already be validated (status == "validated") before the
admin confirms the calculation. Calculation re-validates each row
defensively, applies the confirmed rules (app/services/bonus_calculator.py:
personal 3%, referral 10%, carry-forward — rates configurable), saves the
full breakdown, and updates the report's status. Results can then be listed
for the whole report or looked up for one user.

Every endpoint requires a logged-in admin and only ever touches that
admin's own data.
"""

import logging
from datetime import datetime, timezone
from typing import List, Optional

from fastapi import APIRouter, Body, Depends, HTTPException, status
from supabase import Client

from app.api.deps import CurrentUser, assert_report_modifiable, get_current_user, get_db, get_report_or_404
from app.schemas.bonus import BonusCalculationSummary, BonusResult, CalculateBonusRequest, CalculationPreview, PossibleRename
from app.services.report_locks import report_busy_guard
from app.services.bonus_service import (
    FirstReportChoiceRequired,
    find_first_report_users,
    find_possible_renames,
    run_bonus_calculation,
    split_players,
)
from app.services import referral_service, rm_surplus_service
from app.services.carry_forward_service import annotate_carry_forward
from app.services.lr_service import annotate_lr
from app.services.referral_service import annotate_results
from app.schemas.validation import InvalidRecord
from app.services.reports_service import (
    bonus_result_row_to_raw,
    default_row_reference,
    get_bonus_result_for_user,
    get_bonus_results_for_report,
    to_bonus_result,
    update_report_status,
    update_report_summary,
)
from app.services.users_service import annotate_previous_source, blocking_previous_report, previous_state_detail, week_label
from app.services.validation import validate_record

logger = logging.getLogger("numberspeaks")

router = APIRouter(prefix="/reports", tags=["Bonus"])


@router.post(
    "/{report_id}/calculate-bonus",
    response_model=BonusCalculationSummary,
    summary="Confirm: calculate and save the bonus for every user in a validated report",
)
def calculate_bonus_for_report(
    report_id: str,
    payload: Optional[CalculateBonusRequest] = Body(None),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> BonusCalculationSummary:
    with report_busy_guard(report_id, "calculation"):
        summary = _calculate(db, current_user.id, report_id, payload.first_report_mode if payload else None)
    # The RM running surplus is derived from the result above (read-only); it can't change that result.
    rm_surplus_service.safe_sync(db, current_user.id)
    return summary


@router.get(
    "/{report_id}/calculation-preview",
    response_model=CalculationPreview,
    summary="Before calculating: how many players have no earlier report (the admin must choose how to treat them)",
)
def calculation_preview(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> CalculationPreview:
    owner_id = current_user.id
    report = get_report_or_404(db, owner_id, report_id)
    rows = get_bonus_results_for_report(db, owner_id, report_id)
    valid_rows = []
    for row in rows:
        raw = bonus_result_row_to_raw(row)
        outcome = validate_record(raw, default_row_reference(raw, 0))
        if outcome is not None and not isinstance(outcome, InvalidRecord):
            valid_rows.append(row)
    players, admins = split_players(valid_rows)
    player_ids = {row["user_id"] for row in players}
    first_ids = find_first_report_users(db, owner_id, report, player_ids)
    _state, _sources, earlier = previous_state_detail(db, owner_id, before_report=report, needed_user_ids=player_ids)
    names = sorted((row.get("users") or {}).get("name", "") for row in players if row["user_id"] in first_ids)
    previous = earlier[0] if earlier else None
    blocked = blocking_previous_report(db, owner_id, report)
    hints = find_possible_renames(db, owner_id, report, first_ids, {row["user_id"] for row in rows})
    return CalculationPreview(
        report_id=report_id,
        player_count=len(players),
        admin_excluded_count=len(admins),
        first_report_user_count=len(first_ids),
        first_report_users=names[:10],
        needs_first_report_choice=bool(first_ids),
        possible_renames=[PossibleRename(user_name=n, previous_user_name=o) for n, o in sorted(hints.items())],
        previous_report_label=(week_label(previous) or previous.get("file_name")) if previous else None,
        blocked_by_report_label=(week_label(blocked) or blocked.get("file_name")) if blocked else None,
    )


def _calculate(db: Client, owner_id: str, report_id: str, first_report_mode: Optional[str] = None) -> BonusCalculationSummary:
    report = get_report_or_404(db, owner_id, report_id)

    if report.get("status") != "validated":
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=(
                f"Report must be validated before bonus calculation can run "
                f"(current status: {report.get('status')!r}). "
                f"Call POST /api/v1/reports/{report_id}/validate first."
            ),
        )

    # Refuse to calculate an older period once a newer one is already
    # calculated: its carried-forward balances would no longer line up.
    assert_report_modifiable(db, owner_id, report)

    # The previous total must come from the report dated immediately before this one. If that report is
    # not calculated (e.g. reopened by a referral change) the older figures would be silently wrong.
    pending = blocking_previous_report(db, owner_id, report)
    if pending is not None:
        label = week_label(pending) or pending.get("file_name") or "the previous report"
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=(
                f"The report before this one ({label}) has not been calculated (status: {pending.get('status')}). "
                "Calculate it first, or delete it if it should not count — otherwise this week would be "
                "compared with an older report and show a wrong weekly win/loss."
            ),
            headers={"X-Error-Code": "previous_report_not_calculated"},
        )

    # Standing referral assignments become this week's referral entries (idempotent; manual entries win).
    referral_service.apply_links(db, owner_id, report)

    rows = get_bonus_results_for_report(db, owner_id, report_id)

    try:
        calculated_count, results, errors = run_bonus_calculation(db, owner_id, report, rows, first_report_mode)
    except FirstReportChoiceRequired as exc:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=(
                f"{exc.user_count} user(s) in this report have no earlier report. Choose how to treat them: "
                "'baseline' (save the cumulative totals, zero bonus) or 'calculate' (apply the bonus rate to "
                "the full first-report total)."
            ),
            headers={"X-Error-Code": "first_report_choice_required"},
        ) from exc
    except Exception as exc:  # noqa: BLE001
        logger.exception("Unexpected error during bonus calculation for report %s", report_id)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Unexpected error during bonus calculation.",
        ) from exc

    new_status = "completed" if calculated_count > 0 else "failed"
    update_report_status(db, owner_id, report_id, new_status)

    total_payable = round(sum((r.payable_bonus or 0.0) for r in results), 2)
    payable_count = sum(1 for r in results if (r.payable_bonus or 0.0) > 0)
    if new_status == "completed":
        update_report_summary(
            db,
            owner_id,
            report_id,
            {
                "user_count": len(split_players(rows)[0]),
                "payable_user_count": payable_count,
                "total_payable": total_payable,
                "calculated_at": datetime.now(timezone.utc).isoformat(),
            },
        )

    return BonusCalculationSummary(
        report_id=report_id,
        status=new_status,
        total_input_records=len(rows),
        calculated_count=calculated_count,
        failed_count=len(errors),
        total_payable=total_payable,
        payable_user_count=payable_count,
        results=annotate_carry_forward(  # display only, applied AFTER the calculation above
            db,
            owner_id,
            report_id,
            annotate_previous_source(
                db, owner_id, annotate_lr(db, owner_id, report_id, annotate_results(db, owner_id, report_id, results))
            ),
        ),
        errors=errors,
    )


@router.get(
    "/{report_id}/results",
    response_model=List[BonusResult],
    summary="Get bonus results for a report (also the extracted rows, for review)",
)
def get_report_results(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> List[BonusResult]:
    get_report_or_404(db, current_user.id, report_id)
    rows = get_bonus_results_for_report(db, current_user.id, report_id)
    results = annotate_results(db, current_user.id, report_id, [to_bonus_result(row) for row in rows])
    return annotate_carry_forward(
        db,
        current_user.id,
        report_id,
        annotate_previous_source(db, current_user.id, annotate_lr(db, current_user.id, report_id, results)),
    )


@router.get(
    "/{report_id}/results/{user_id}",
    response_model=BonusResult,
    summary="Get one user's bonus result for a report",
)
def get_user_result(
    report_id: str,
    user_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> BonusResult:
    get_report_or_404(db, current_user.id, report_id)
    row = get_bonus_result_for_user(db, current_user.id, report_id, user_id)
    if row is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"No bonus result found for user {user_id} on report {report_id}",
        )
    results = annotate_results(db, current_user.id, report_id, [to_bonus_result(row)])
    return annotate_carry_forward(
        db,
        current_user.id,
        report_id,
        annotate_previous_source(db, current_user.id, annotate_lr(db, current_user.id, report_id, results)),
    )[0]
