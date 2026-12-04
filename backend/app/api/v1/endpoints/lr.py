"""
LR Bonus ledger endpoints: read a week's ledger, record the coins actually transferred (and,
if needed, a manual Previous LR Bonus), and read a client's LR history.

Editing the ledger never changes the Win/Loss calculation, and it is allowed even after a later
week was calculated: the next week's Previous LR Bonus comes from the T.B, not from these values.
"""

from typing import List

from fastapi import APIRouter, Depends, HTTPException, status
from supabase import Client

from app.api.deps import CurrentUser, get_current_user, get_db, get_report_or_404
from app.schemas.lr import LrHistory, LrLedgerEntry, LrLedgerUpdate
from app.services import lr_service
from app.services.report_locks import report_busy_guard
from app.services.users_service import get_user

router = APIRouter(tags=["LR Bonus"])


@router.get(
    "/reports/{report_id}/lr-ledger",
    response_model=List[LrLedgerEntry],
    summary="The LR Bonus ledger of one week (previous LR bonus, T.B, surplus, coins transferred)",
)
def get_lr_ledger(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> List[LrLedgerEntry]:
    report = get_report_or_404(db, current_user.id, report_id)
    return lr_service.list_ledger(db, current_user.id, report)


@router.patch(
    "/reports/{report_id}/lr-ledger/{user_id}",
    response_model=LrLedgerEntry,
    summary="Record the coins actually transferred (and/or a manual Previous LR Bonus) for one client",
)
def update_lr_ledger(
    report_id: str,
    user_id: str,
    body: LrLedgerUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> LrLedgerEntry:
    with report_busy_guard(report_id, "LR ledger change"):
        report = get_report_or_404(db, current_user.id, report_id)
        return lr_service.update_ledger(db, current_user.id, report, user_id, body.model_dump(exclude_unset=True))


@router.get(
    "/users/{user_id}/lr-history",
    response_model=LrHistory,
    summary="Every LR ledger event of one client: calculations and the admin's edits, newest first",
)
def get_lr_history(
    user_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> LrHistory:
    if get_user(db, current_user.id, user_id) is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=f"No user found with id {user_id}")
    return LrHistory(user_id=user_id, history=lr_service.user_history(db, current_user.id, user_id))
