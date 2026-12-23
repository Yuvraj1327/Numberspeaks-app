"""
Report upload, extraction, review/correction and validation endpoints.

Upload: accept the PDF, extract its table data into structured records,
store the file and results. The admin can then REVIEW the extracted rows
(GET /reports/{id}/results), CORRECT any misread value (PATCH
/reports/{id}/rows/{row_id}), validate, and finally confirm the bonus
calculation (see bonus.py). Nothing is calculated until the admin confirms.

Every endpoint requires a logged-in admin; every query is scoped to that
admin (see app/core/auth.py and app/services/reports_service.py).

Order of operations on upload is deliberate: the file is validated and
extracted BEFORE anything touches Supabase, so a bad upload (wrong type,
unreadable PDF) fails fast with a clear 4xx and never creates a database
row.
"""

import hashlib
import logging
from datetime import date, timedelta
from typing import List, Optional

from fastapi.concurrency import run_in_threadpool
from fastapi import APIRouter, Depends, File, Form, HTTPException, Response, UploadFile, status
from supabase import Client

from app.api.deps import CurrentUser, assert_report_modifiable, get_current_user, get_db, get_report_or_404
from app.schemas.bonus import BonusResult, RowCorrection
from app.schemas.report import ReportArchiveRequest, ReportPeriodUpdate, ReportSummary, UploadReportResponse
from app.schemas.validation import ValidationSummary
from app.services.corrections_service import apply_row_correction
from app.services.report_locks import report_busy_guard
from app.services import carry_forward_service, referral_service, report_period_service, rm_surplus_service, user_table_selection_service
from app.services.referral_service import restore_referrals, snapshot_referrals
from app.services.pdf_extractor import PdfExtractionError, extract_records_from_pdf
from app.services.sheet_import_service import import_sheet_referrals
from app.services.reports_service import (
    bonus_result_row_to_raw,
    create_report,
    default_row_reference,
    delete_report,
    find_period_conflicts,
    find_report_by_hash,
    first_later_completed_report,
    get_bonus_results_for_report,
    list_reports,
    save_extracted_records,
    set_archived,
    to_bonus_result,
    to_report_summary,
    update_report_file_path,
    update_report_status,
    update_report_summary,
    upload_pdf_to_storage,
)
from app.services.validation import validate_records

logger = logging.getLogger("numberspeaks")

router = APIRouter(prefix="/reports", tags=["Reports"])

MAX_FILE_SIZE_BYTES = 20 * 1024 * 1024  # 20 MB.


def _with_carry_forward(summary: ReportSummary, active: Optional[dict]) -> ReportSummary:
    """Shows the attached SURPLUS PDF next to the main report's file name (display only)."""
    if active is not None:
        summary.carry_forward_file_name = active["file_name"]
        summary.carry_forward_version = active["version"]
        summary.carry_forward_submitted_at = carry_forward_service.to_ist_iso(active.get("submitted_at"))
        summary.carry_forward_matched_count = active.get("matched_count")
    return summary


@router.get("", response_model=List[ReportSummary], summary="List this admin's reports (history), newest first")
def list_my_reports(
    include_archived: bool = False,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> List[ReportSummary]:
    """Archived reports are hidden unless include_archived=true. Hiding is display only: they still take part in
    every calculation (see list_reports)."""
    carry = carry_forward_service.active_imports_by_report(db, current_user.id)  # one query for all weeks
    return [
        _with_carry_forward(to_report_summary(row), carry.get(row["id"]))
        for row in list_reports(db, current_user.id, include_archived=include_archived)
    ]


@router.post(
    "/{report_id}/archive",
    response_model=ReportSummary,
    summary="Hide a report from the Reports list. Nothing is deleted or recalculated.",
)
def archive_one_report(
    report_id: str,
    body: ReportArchiveRequest,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ReportSummary:
    with report_busy_guard(report_id, "archiving"):
        report = get_report_or_404(db, current_user.id, report_id)
        row = set_archived(db, current_user.id, report, body.reason)
        rm_surplus_service.audit(db, current_user.id, "report_archived", report_id=report_id,
                                 details={"reason": body.reason, "file_name": report.get("file_name")})
    return to_report_summary({**report, **row})


@router.post(
    "/{report_id}/unarchive",
    response_model=ReportSummary,
    summary="Show an archived report in the Reports list again",
)
def unarchive_one_report(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ReportSummary:
    with report_busy_guard(report_id, "restoring"):
        report = get_report_or_404(db, current_user.id, report_id)
        row = set_archived(db, current_user.id, report, None)
        rm_surplus_service.audit(db, current_user.id, "report_unarchived", report_id=report_id,
                                 details={"file_name": report.get("file_name")})
    return to_report_summary({**report, **row})


@router.get("/{report_id}", response_model=ReportSummary, summary="Get one report")
def get_one_report(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ReportSummary:
    report = get_report_or_404(db, current_user.id, report_id)
    return _with_carry_forward(
        to_report_summary(report), carry_forward_service.active_import(db, current_user.id, report_id)
    )


@router.patch(
    "/{report_id}/period",
    response_model=ReportSummary,
    summary="Edit a report's week dates (refused when it would make saved calculations wrong)",
)
def edit_report_period(
    report_id: str,
    body: ReportPeriodUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ReportSummary:
    # Same rules as an upload: both dates, end not before start, at most 31 days, not absurdly far ahead.
    start, end = _parse_period(body.period_start, body.period_end)
    with report_busy_guard(report_id, "date change"):
        report = get_report_or_404(db, current_user.id, report_id)
        updated = report_period_service.change_period(db, current_user.id, report, start, end)
    rm_surplus_service.safe_sync(db, current_user.id)  # the ledger snapshots carry the week's dates
    return _with_carry_forward(
        to_report_summary(updated), carry_forward_service.active_import(db, current_user.id, report_id)
    )


@router.delete(
    "/{report_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="Delete one of this admin's reports with its results, records and stored PDF",
)
def delete_one_report(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> Response:
    with report_busy_guard(report_id, "deletion"):
        # 404 for a missing report AND for another admin's: existence is never revealed.
        report = get_report_or_404(db, current_user.id, report_id)
        if report.get("status") == "completed":
            # A later period's carried-forward balances were computed from this
            # one, so it can only go once no newer report is calculated.
            newer = first_later_completed_report(db, current_user.id, report)
            if newer is not None:
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail=(
                        "This report can't be deleted yet: a newer report "
                        f"('{newer.get('file_name') or 'Report'}') has already been calculated using this "
                        "report's carried-forward balances. Delete the newer report first."
                    ),
                )
        delete_report(db, current_user.id, report)
    rm_surplus_service.safe_sync(db, current_user.id)  # later weeks' opening surplus follows the remaining chain
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post("/upload", response_model=UploadReportResponse, summary="Upload and extract a report PDF")
async def upload_report(
    file: UploadFile = File(..., description="The 'Party Profit Loss' PDF report"),
    period_start: Optional[str] = Form(None, description="REQUIRED. First day of the reporting week, YYYY-MM-DD"),
    period_end: Optional[str] = Form(None, description="REQUIRED. Last day of the reporting week, YYYY-MM-DD"),
    replace: bool = Form(False, description="Deliberately replace the report already imported for this period"),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> UploadReportResponse:
    owner_id = current_user.id
    start, end = _parse_period(period_start, period_end)

    # --- 1. Validate the upload is a PDF -----------------------------------
    filename = file.filename or "upload.pdf"
    is_pdf_extension = filename.lower().endswith(".pdf")
    is_pdf_content_type = (file.content_type or "").lower() == "application/pdf"

    if not is_pdf_extension or not is_pdf_content_type:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Only PDF files are accepted (expected a .pdf file with content-type application/pdf).",
        )

    file_bytes = await file.read()

    if not file_bytes:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="The uploaded file is empty.")

    if len(file_bytes) > MAX_FILE_SIZE_BYTES:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"File too large. Maximum allowed size is {MAX_FILE_SIZE_BYTES // (1024 * 1024)} MB.",
        )

    # Extraction (CPU) and every Supabase call below are blocking, so they run
    # in the threadpool — never on the event loop, which would stall every
    # other request (status checks, row saves) for the whole upload.
    return await run_in_threadpool(_extract_and_store, db, owner_id, filename, file_bytes, start, end, replace)


MAX_PERIOD_DAYS = 31
MAX_DAYS_AHEAD = 366


def _parse_period(period_start: Optional[str], period_end: Optional[str]):
    """The reporting period is REQUIRED. Week order (and so every previous-total / carry-forward
    lookup) comes from these dates only — never from the file name or the upload time."""
    if not period_start or not period_end:
        raise HTTPException(
            status_code=422,
            detail="The reporting period is required: send both period_start and period_end (YYYY-MM-DD).",
        )
    try:
        start, end = date.fromisoformat(period_start), date.fromisoformat(period_end)
    except ValueError as exc:
        raise HTTPException(status_code=422, detail="Period dates must be YYYY-MM-DD.") from exc
    if end < start:
        raise HTTPException(status_code=422, detail="The period end date is before its start date.")
    if (end - start).days >= MAX_PERIOD_DAYS:
        raise HTTPException(status_code=422, detail=f"A period can span at most {MAX_PERIOD_DAYS} days.")
    # Weeks follow each other automatically (the app fills in the week after the latest report), so a
    # week dated a little ahead of today is normal; only an obvious typo is refused.
    if start > date.today() + timedelta(days=MAX_DAYS_AHEAD):
        raise HTTPException(status_code=422, detail="The period start date is more than a year ahead.")
    return start.isoformat(), end.isoformat()


def _check_period(db: Client, owner_id: str, start: Optional[str], end: Optional[str], replace: bool) -> Optional[dict]:
    """Rejects a duplicate/overlapping period. Returns the report to replace
    (only when the admin explicitly asked to replace an identical period)."""
    if not start:
        return None
    same, overlap = find_period_conflicts(db, owner_id, start, end)
    if same is None and overlap is not None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=(
                f"This period overlaps an existing report ({overlap['period_start']} to {overlap['period_end']}). "
                "Each week can only be imported once."
            ),
        )
    if same is None:
        return None
    if not replace:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=f"A report for {start} to {end} already exists. Confirm to replace it, or pick another week.",
            headers={"X-Error-Code": "period_exists"},
        )
    if same.get("status") == "completed":
        newer = first_later_completed_report(db, owner_id, same)
        if newer is not None:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail=(
                    "This week can't be replaced: a later week has already been calculated using its "
                    "carried-forward balances. Delete the later week(s) first."
                ),
            )
    return same


def _extract_and_store(
    db: Client,
    owner_id: str,
    filename: str,
    file_bytes: bytes,
    period_start: Optional[str] = None,
    period_end: Optional[str] = None,
    replace: bool = False,
) -> UploadReportResponse:
    old_report = _check_period(db, owner_id, period_start, period_end, replace)

    # The very same file must not be processed twice (e.g. the same export uploaded under another
    # week). The one exception is deliberately replacing that week with its own file.
    file_hash = hashlib.sha256(file_bytes).hexdigest()
    duplicate = find_report_by_hash(db, owner_id, file_hash)
    if duplicate is not None and (old_report is None or duplicate["id"] != old_report["id"]):
        when = (
            f"{duplicate['period_start']} to {duplicate['period_end']}"
            if duplicate.get("period_start")
            else f"'{duplicate.get('file_name') or 'an earlier upload'}'"
        )
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=f"This exact file was already imported ({when}). Each report can only be processed once.",
            headers={"X-Error-Code": "file_exists"},
        )

    # --- 2. Extract table data from every page (no DB involved yet) ---------
    try:
        extraction = extract_records_from_pdf(file_bytes)
    except PdfExtractionError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc)) from exc
    except Exception as exc:  # noqa: BLE001
        logger.exception("Unexpected extraction failure for %s", filename)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Unexpected error while extracting the PDF.",
        ) from exc

    # --- 3. Create the report record, then store the file ----------------------
    try:
        # When replacing, the new report is created WITHOUT its period first so
        # the old week stays intact until the new one is fully saved.
        report = create_report(
            db, owner_id, filename, None if old_report else period_start, None if old_report else period_end, file_hash
        )
        report_id = report["id"]
    except Exception as exc:  # noqa: BLE001
        logger.exception("Failed to create report record")
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Could not save the report to the database.",
        ) from exc

    try:
        storage_path = upload_pdf_to_storage(db, report_id, filename, file_bytes)
        update_report_file_path(db, owner_id, report_id, storage_path)
    except Exception as exc:  # noqa: BLE001
        logger.exception("Failed to upload PDF to storage for report %s", report_id)
        update_report_status(db, owner_id, report_id, "failed")
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail=(
                "The report was registered but the file could not be stored. Make sure the "
                "'reports' Storage bucket exists (see supabase/storage_setup.sql)."
            ),
        ) from exc

    # --- 4. Save the extracted rows ---------------------------------------------
    saved_count, save_warnings = save_extracted_records(db, owner_id, report_id, extraction.records)
    save_warnings = [*save_warnings, *import_sheet_referrals(db, owner_id, report_id, extraction.records)]

    # "processing" = extracted and stored, awaiting the admin's review.
    update_report_status(db, owner_id, report_id, "processing")
    update_report_summary(db, owner_id, report_id, {"user_count": saved_count})

    if old_report is not None:
        kept = snapshot_referrals(db, owner_id, old_report["id"])
        with report_busy_guard(old_report["id"], "replacement"):
            # The week's Carry Forward (SURPLUS) history moves to the replacing report instead of
            # being deleted with the old row.
            carry_forward_service.reattach_to_report(db, owner_id, old_report["id"], report_id)
            user_table_selection_service.reattach_to_report(db, owner_id, old_report["id"], report_id)
            rm_surplus_service.reattach_to_report(db, owner_id, old_report["id"], report_id)
            delete_report(db, owner_id, old_report)
        update_report_summary(db, owner_id, report_id, {"period_start": period_start, "period_end": period_end})
        restore_referrals(db, owner_id, report_id, kept)

    # Standing referral assignments apply to the new week straight away (visible before calculating).
    referral_service.apply_links(db, owner_id, {**report, "period_start": period_start, "period_end": period_end})

    return UploadReportResponse(
        report_id=report_id,
        file_name=filename,
        period_start=period_start,
        period_end=period_end,
        replaced_report_id=old_report["id"] if old_report else None,
        status="processing",
        pages_processed=extraction.pages_processed,
        total_records=saved_count,
        records=extraction.records,
        warnings=[*extraction.warnings, *save_warnings],
    )


@router.patch(
    "/{report_id}/rows/{bonus_result_id}",
    response_model=BonusResult,
    summary="Correct a misread value in one extracted row (before confirming the calculation)",
)
def correct_row(
    report_id: str,
    bonus_result_id: str,
    correction: RowCorrection,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> BonusResult:
    with report_busy_guard(report_id, "row save"):
        report = get_report_or_404(db, current_user.id, report_id)
        assert_report_modifiable(db, current_user.id, report)
        row = apply_row_correction(db, current_user.id, report, bonus_result_id, correction)
        return to_bonus_result(row)


@router.post(
    "/{report_id}/validate",
    response_model=ValidationSummary,
    summary="Validate a report's extracted rows before bonus calculation",
)
def validate_report(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ValidationSummary:
    with report_busy_guard(report_id, "validation"):
        return _validate(db, current_user.id, report_id)


def _validate(db: Client, owner_id: str, report_id: str) -> ValidationSummary:
    report = get_report_or_404(db, owner_id, report_id)
    if report.get("status") == "completed":
        # Validating a completed report reopens it, which is only safe while
        # no newer report depends on its carry-forward balances.
        assert_report_modifiable(db, owner_id, report)

    rows = get_bonus_results_for_report(db, owner_id, report_id)
    raw_rows = [bonus_result_row_to_raw(row) for row in rows]
    result = validate_records(raw_rows, default_row_reference)

    if not raw_rows or not result.valid_records:
        new_status = "failed"
    else:
        new_status = "validated"

    update_report_status(db, owner_id, report_id, new_status)

    return ValidationSummary(
        report_id=report_id,
        status=new_status,
        total_input_records=len(raw_rows),
        valid_count=len(result.valid_records),
        invalid_count=len(result.invalid_records),
        valid_records=result.valid_records,
        invalid_records=result.invalid_records,
    )
