"""
RM Report endpoints: master SURPLUS, running Surplus Ledger, Default Bonus, Transferable Bonus PDF.

    GET  /rm-surplus/master                        status: import record, pending PDF rows, users needing review
    POST /rm-surplus/master/preview                read the master SURPLUS PDF, save nothing
    POST /rm-surplus/master                        confirm the (one-time) import
    PUT  /rm-surplus/master/users/{user_id}        the admin's explicit initial surplus for one user
    GET  /rm-surplus/default-bonus                 the Global Default Bonus
    PUT  /rm-surplus/default-bonus                 change it (new report weeks only; audited)
    GET  /rm-surplus/approval-rule[/preview]       from which week approval decides the surplus; old vs new
    PUT  /rm-surplus/approval-rule                 set or switch off (audited, re-derives the ledger)
    PUT  /rm-surplus/master/start                  first week the ledger covers
    POST /rm-surplus/resync                        re-derive this admin's ledger (idempotent; e.g. after a migration)

    GET  /reports/{id}/rm-surplus                  the week's ledger rows (opening / default / actual / addition / closing)
    PUT  /reports/{id}/rm-surplus/{user_id}/default-bonus
    GET  /reports/{id}/transferable-bonus/preview  what the PDF would contain (writes nothing)
    POST /reports/{id}/transferable-bonus/pdf      generate + download the PDF (never marks anything transferred)
    GET  /reports/{id}/transferable-bonus/exports  every PDF generated for this week

The owner is always the authenticated admin; another admin's report is a 404.
"""

import logging
from typing import List, Optional

from fastapi import APIRouter, Depends, File, Form, Response, UploadFile, status
from fastapi.concurrency import run_in_threadpool
from supabase import Client

from app.api.deps import CurrentUser, get_current_user, get_db, get_report_or_404
from app.api.v1.endpoints.carry_forward import _read_pdf_upload
from app.schemas.rm_surplus import (
    ResyncOut,
    ApprovalRule,
    ApprovalRulePreview,
    ApprovalRuleUpdate,
    DefaultBonusUpdate,
    GlobalDefaultBonus,
    GlobalDefaultBonusUpdate,
    LedgerRow,
    LedgerSummary,
    MasterEntryOut,
    MasterEntryUpdate,
    MasterImportInfo,
    MasterImportResult,
    MasterPreview,
    MasterStartUpdate,
    MasterStatus,
    TransferableExportInfo,
    TransferablePreview,
)
from app.services import rm_surplus_service, transferable_bonus_service

logger = logging.getLogger("numberspeaks")

router = APIRouter(tags=["RM Report"])


@router.get("/rm-surplus/master", response_model=MasterStatus, summary="Master SURPLUS: import record and what needs review")
def master_status(current_user: CurrentUser = Depends(get_current_user), db: Client = Depends(get_db)) -> MasterStatus:
    return rm_surplus_service.master_status(db, current_user.id)


@router.post("/rm-surplus/master/preview", response_model=MasterPreview, summary="Read the master SURPLUS PDF (nothing is saved)")
async def preview_master(
    file: UploadFile = File(..., description="The master SURPLUS PDF (USERNAME / SURPLUS)"),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> MasterPreview:
    data = await _read_pdf_upload(file)
    return await run_in_threadpool(
        lambda: rm_surplus_service.build_master_preview(db, current_user.id, file.filename or "SURPLUS.pdf", data)[0]
    )


@router.post("/rm-surplus/master", response_model=MasterImportResult, status_code=status.HTTP_201_CREATED,
             summary="Confirm the one-time import of the master SURPLUS PDF")
async def import_master(
    file: UploadFile = File(...),
    expected_file_hash: Optional[str] = Form(None, description="file_hash from the preview"),
    acknowledge_skipped: bool = Form(False, description="Accept rows that are not imported / users that stay flagged."),
    starts_on: Optional[str] = Form(None, description="First week the ledger covers (YYYY-MM-DD); default: the earliest."),
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> MasterImportResult:
    data = await _read_pdf_upload(file)
    return await run_in_threadpool(
        lambda: rm_surplus_service.import_master(
            db, current_user.id, file.filename or "SURPLUS.pdf", data, expected_file_hash=expected_file_hash,
            acknowledge_skipped=acknowledge_skipped, starts_on=starts_on,
        )
    )


@router.put("/rm-surplus/master/users/{user_id}", response_model=MasterEntryOut,
            summary="Set one user's initial surplus (resolves a flagged user; audited)")
def set_master_entry(
    user_id: str,
    body: MasterEntryUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> MasterEntryOut:
    return MasterEntryOut(**rm_surplus_service.set_master_entry(db, current_user.id, user_id, body.amount, body.reason))


@router.post("/rm-surplus/resync", response_model=ResyncOut,
             summary="Re-derive the whole ledger of this admin from the stored data (idempotent, never deletes a snapshot)")
async def resync(
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ResyncOut:
    result = await run_in_threadpool(lambda: rm_surplus_service.sync(db, current_user.id))
    return ResyncOut(created=result.created, updated=result.updated, unchanged=result.unchanged,
                     linked_master_entries=result.linked_master_entries)


@router.put("/rm-surplus/master/start", response_model=MasterImportInfo, summary="Change the first week the ledger covers")
def set_master_start(
    body: MasterStartUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> MasterImportInfo:
    return rm_surplus_service.set_master_start(db, current_user.id, body.starts_on)


@router.get("/rm-surplus/default-bonus", response_model=GlobalDefaultBonus, summary="The Global Default Bonus")
def get_global_default(
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> GlobalDefaultBonus:
    return GlobalDefaultBonus(default_bonus=float(rm_surplus_service.global_default(db, current_user.id)))


@router.put("/rm-surplus/default-bonus", response_model=GlobalDefaultBonus,
            summary="Change the Global Default Bonus (never changes existing weeks or individual overrides)")
def set_global_default(
    body: GlobalDefaultBonusUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> GlobalDefaultBonus:
    value = rm_surplus_service.set_global_default(db, current_user.id, body.default_bonus, body.reason)
    return GlobalDefaultBonus(default_bonus=float(value))


@router.get("/rm-surplus/approval-rule", response_model=ApprovalRule, summary="The Bonus Approval rule")
def get_approval_rule(
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ApprovalRule:
    return ApprovalRule(starts_on=rm_surplus_service.approval_starts_on(db, current_user.id))


@router.get("/rm-surplus/approval-rule/preview", response_model=ApprovalRulePreview,
            summary="Old versus new surplus if the rule started on this date (writes nothing)")
def preview_approval_rule(
    starts_on: Optional[str] = None,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ApprovalRulePreview:
    return rm_surplus_service.approval_rule_preview(db, current_user.id, starts_on)


@router.put("/rm-surplus/approval-rule", response_model=ApprovalRule, summary="Set or switch off the Bonus Approval rule")
def set_approval_rule(
    body: ApprovalRuleUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> ApprovalRule:
    return ApprovalRule(starts_on=rm_surplus_service.set_approval_rule(db, current_user.id, body.starts_on))


@router.get("/reports/{report_id}/rm-surplus", response_model=LedgerSummary, summary="The running surplus ledger of ONE week")
def get_ledger(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> LedgerSummary:
    report = get_report_or_404(db, current_user.id, report_id)
    return rm_surplus_service.ledger_summary(db, current_user.id, report)


@router.put("/reports/{report_id}/rm-surplus/{user_id}/default-bonus", response_model=LedgerRow,
            summary="Edit one user's Default Bonus for this week (never changes Actual Bonus)")
def set_default_bonus(
    report_id: str,
    user_id: str,
    body: DefaultBonusUpdate,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> LedgerRow:
    report = get_report_or_404(db, current_user.id, report_id)
    return rm_surplus_service.set_default_bonus(db, current_user.id, report, user_id, body.default_bonus, body.reason)


@router.get("/reports/{report_id}/transferable-bonus/preview", response_model=TransferablePreview,
            summary="Preview of the Transferable Bonus PDF (writes nothing)")
def transferable_preview(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> TransferablePreview:
    report = get_report_or_404(db, current_user.id, report_id)
    return transferable_bonus_service.preview(db, current_user.id, report)


@router.post("/reports/{report_id}/transferable-bonus/pdf",
             summary="Generate and download the Transferable Bonus PDF (does not mark anything as transferred)")
def transferable_pdf(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> Response:
    report = get_report_or_404(db, current_user.id, report_id)
    pdf, info, reissued = transferable_bonus_service.generate(db, current_user.id, report)
    return Response(
        content=pdf,
        media_type="application/pdf",
        headers={
            "Content-Disposition": f'attachment; filename="{info.file_name}"',
            "X-Export-Id": info.export_id,
            "X-Export-Number": str(info.export_number),
            "X-Export-Reissued": "true" if reissued else "false",
            "X-Export-Users": str(info.user_count),
            "X-Export-Total": f"{info.total_amount:.2f}",
            "Access-Control-Expose-Headers": "Content-Disposition, X-Export-Id, X-Export-Number, X-Export-Reissued, X-Export-Users, X-Export-Total",
        },
    )


@router.get("/reports/{report_id}/transferable-bonus/exports", response_model=List[TransferableExportInfo],
            summary="Every Transferable Bonus PDF generated for this week, newest first")
def transferable_exports(
    report_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    db: Client = Depends(get_db),
) -> List[TransferableExportInfo]:
    get_report_or_404(db, current_user.id, report_id)
    return transferable_bonus_service.list_exports(db, current_user.id, report_id)
