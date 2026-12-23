"""Smart Date Correction endpoints: preview the effect of new week dates, then confirm and recalculate."""

from typing import List

from fastapi import APIRouter, Depends
from supabase import Client

from app.api.deps import CurrentUser, get_current_user, get_db, get_report_or_404
from app.api.v1.endpoints.bonus import _calculate
from app.api.v1.endpoints.reports import _parse_period
from app.schemas.date_correction import (
    CorrectionApply,
    CorrectionHistoryItem,
    CorrectionPreview,
    CorrectionRequest,
    CorrectionResult,
)
from app.services import date_correction_service, rm_surplus_service

router = APIRouter(prefix="/reports", tags=["Date correction"])


@router.post(
    "/{report_id}/period/preview",
    response_model=CorrectionPreview,
    summary="Old vs new figures if this week's dates were changed (writes nothing)",
)
def preview_period_change(
    report_id: str,
    body: CorrectionRequest,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> CorrectionPreview:
    start, end = _parse_period(body.period_start, body.period_end)
    report = get_report_or_404(db, current_user.id, report_id)
    return date_correction_service.build_preview(db, current_user.id, report, start, end, body.first_report_mode)[0]


@router.post(
    "/{report_id}/period/apply",
    response_model=CorrectionResult,
    summary="Confirm a reviewed date change: save the dates and recalculate every affected week",
)
def apply_period_change(
    report_id: str,
    body: CorrectionApply,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> CorrectionResult:
    start, end = _parse_period(body.period_start, body.period_end)
    report = get_report_or_404(db, current_user.id, report_id)
    try:
        return date_correction_service.apply_correction(
            db, current_user.id, report, start, end,
            confirm=body.confirm, preview_token=body.preview_token, first_report_mode=body.first_report_mode,
            calculate_fn=_calculate,
        )
    finally:
        # Replays the surplus ledger over the recalculated weeks in their NEW order (also after a partial
        # correction, so what is shown always matches the figures that were actually saved).
        rm_surplus_service.safe_sync(db, current_user.id)


@router.get(
    "/{report_id}/date-corrections",
    response_model=List[CorrectionHistoryItem],
    summary="History of the confirmed date corrections of one week, with the transfer adjustments they caused",
)
def list_date_corrections(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> List[CorrectionHistoryItem]:
    get_report_or_404(db, current_user.id, report_id)
    return date_correction_service.correction_history(db, current_user.id, report_id)
