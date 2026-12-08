"""
Carry Forward Bonus (SURPLUS PDF) endpoints.

The admin picks the target weekly report explicitly (it is part of every URL; nothing is ever
attached to "the latest report" on its own), previews the PDF, then confirms:

    POST /reports/{report_id}/carry-forward/preview   read + validate, saves nothing
    POST /reports/{report_id}/carry-forward           confirm the import (versioned; replacing is explicit)
    GET  /reports/{report_id}/carry-forward           the active PDF and every earlier version

There is no endpoint to type or edit an amount: values only ever come from the PDF. The owner
is always the authenticated admin (never a request field), and importing never changes the
report's status or any calculated figure, so it is allowed at any time.
"""

import logging
from typing import Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile, status
from fastapi.concurrency import run_in_threadpool
from supabase import Client

from app.api.deps import CurrentUser, get_current_user, get_db, get_report_or_404
from app.schemas.carry_forward import CarryForwardImportResult, CarryForwardPreview, CarryForwardReportStatus
from app.services import carry_forward_service
from app.services.report_locks import report_busy_guard

logger = logging.getLogger("numberspeaks")

router = APIRouter(prefix="/reports", tags=["Carry Forward Bonus"])

MAX_FILE_SIZE_BYTES = 20 * 1024 * 1024  # 20 MB, same as the main report.


async def _read_pdf_upload(file: UploadFile) -> bytes:
    filename = file.filename or "upload.pdf"
    if not filename.lower().endswith(".pdf") or (file.content_type or "").lower() != "application/pdf":
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Only PDF files are accepted (expected a .pdf file with content-type application/pdf).",
        )
    data = await file.read()
    if not data:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="The uploaded file is empty.")
    if len(data) > MAX_FILE_SIZE_BYTES:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"File too large. Maximum allowed size is {MAX_FILE_SIZE_BYTES // (1024 * 1024)} MB.",
        )
    return data


@router.post(
    "/{report_id}/carry-forward/preview",
    response_model=CarryForwardPreview,
    summary="Read a SURPLUS PDF and show what an import would do (nothing is saved)",
)
async def preview_carry_forward(
    report_id: str,
    file: UploadFile = File(..., description="The SURPLUS PDF (USERNAME / SURPLUS)"),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> CarryForwardPreview:
    report = get_report_or_404(db, current_user.id, report_id)
    data = await _read_pdf_upload(file)
    preview, _rows = await run_in_threadpool(
        carry_forward_service.build_preview, db, current_user.id, report, file.filename or "upload.pdf", data
    )
    return preview


@router.post(
    "/{report_id}/carry-forward",
    response_model=CarryForwardImportResult,
    status_code=status.HTTP_201_CREATED,
    summary="Confirm the import of a SURPLUS PDF into the selected weekly report",
)
async def import_carry_forward(
    report_id: str,
    file: UploadFile = File(..., description="The same SURPLUS PDF that was previewed"),
    expected_file_hash: Optional[str] = Form(None, description="file_hash from the preview; a different file is refused"),
    acknowledge_skipped: bool = Form(False, description="The admin has reviewed the rows that will NOT be imported"),
    replace: bool = Form(False, description="Deliberately replace the active PDF of this week with a corrected one"),
    replace_reason: Optional[str] = Form(None, description="Why it is being replaced (audit trail); required with replace"),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> CarryForwardImportResult:
    report = get_report_or_404(db, current_user.id, report_id)
    data = await _read_pdf_upload(file)

    def work() -> CarryForwardImportResult:
        with report_busy_guard(report_id, "Carry Forward import"):
            return carry_forward_service.import_carry_forward(
                db,
                current_user.id,
                report,
                file.filename or "upload.pdf",
                data,
                expected_file_hash,
                acknowledge_skipped,
                replace,
                replace_reason,
            )

    return await run_in_threadpool(work)


@router.get(
    "/{report_id}/carry-forward",
    response_model=CarryForwardReportStatus,
    summary="The Carry Forward PDF attached to a weekly report (active version and history)",
)
def get_carry_forward(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> CarryForwardReportStatus:
    get_report_or_404(db, current_user.id, report_id)
    return carry_forward_service.report_status(db, current_user.id, report_id)
