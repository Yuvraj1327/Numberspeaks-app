"""User-wise Report Table of one weekly report (JSON for the screen, CSV for export). Read-only."""

from fastapi import APIRouter, Depends, Response
from supabase import Client

from app.api.deps import CurrentUser, get_current_user, get_db, get_report_or_404
from app.schemas.user_table import SelectionState, SelectionUpdate, UserTable
from app.services import user_table_selection_service as selection, user_table_service

router = APIRouter(prefix="/reports", tags=["User table"])


@router.get("/{report_id}/user-table", response_model=UserTable, summary="Users of ONE report as a table")
def get_user_table(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> UserTable:
    report = get_report_or_404(db, current_user.id, report_id)  # 404 for a missing OR another admin's report
    return user_table_service.build_user_table(db, current_user.id, report)


@router.get("/{report_id}/user-table.csv", summary="The user table of ONE report as CSV")
def export_user_table(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> Response:
    report = get_report_or_404(db, current_user.id, report_id)
    table = user_table_service.build_user_table(db, current_user.id, report)
    start, end = table.period_start or "", table.period_end or ""
    name = f"user-table-{start}_{end}.csv" if start and end else "user-table.csv"
    return Response(
        content=user_table_service.user_table_csv(table),
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="{name}"'},
    )


@router.get("/{report_id}/user-table/selection", response_model=SelectionState, summary="Saved checkbox selection of ONE report")
def get_selection(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> SelectionState:
    get_report_or_404(db, current_user.id, report_id)
    members = selection.report_user_ids(db, current_user.id, report_id)
    return SelectionState(report_id=report_id, user_ids=selection.get_selected(db, current_user.id, report_id, members))


@router.put("/{report_id}/user-table/selection", response_model=SelectionState, summary="Tick or untick users of ONE report")
def update_selection(
    report_id: str,
    body: SelectionUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> SelectionState:
    get_report_or_404(db, current_user.id, report_id)
    ids = selection.set_selected(db, current_user.id, report_id, body.user_ids, body.selected)
    return SelectionState(report_id=report_id, user_ids=ids)


@router.delete("/{report_id}/user-table/selection", response_model=SelectionState, summary="Deselect all users of ONE report")
def clear_selection(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> SelectionState:
    get_report_or_404(db, current_user.id, report_id)
    selection.clear_selected(db, current_user.id, report_id)
    return SelectionState(report_id=report_id, user_ids=[])
