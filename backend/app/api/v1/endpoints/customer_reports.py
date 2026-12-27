"""
Customer reports of one week: list, preview, edit, PDF, send (one or many), history.

Every route is scoped to the signed-in admin's own report. The destination is always the number saved for the
user; no request carries a number (except the PDF test) or a financial figure.
"""

from typing import List

from fastapi import APIRouter, BackgroundTasks, Depends, Response
from supabase import Client

from app.api.deps import CurrentUser, get_current_user, get_db, get_report_or_404
from app.schemas import customer_report as m
from app.services import customer_report_service as svc

router = APIRouter(prefix="/reports/{report_id}/customer-reports", tags=["Customer reports"])
tools_router = APIRouter(prefix="/customer-reports", tags=["Customer reports"])


def get_report(report_id: str, current_user: CurrentUser = Depends(get_current_user), db: Client = Depends(get_db)) -> dict:
    return get_report_or_404(db, current_user.id, report_id)  # 404 for a missing OR another admin's report


@router.get("", response_model=m.CustomerReportList)
def list_customers(report: dict = Depends(get_report), user: CurrentUser = Depends(get_current_user),
                   db: Client = Depends(get_db)):
    return svc.list_customers(db, user.id, report)


@router.get("/history", response_model=List[m.SendRecord])
def history(report: dict = Depends(get_report), user: CurrentUser = Depends(get_current_user),
            db: Client = Depends(get_db)):
    return svc.history(db, user.id, report)


@router.post("/bulk-summary", response_model=m.BulkSummary, summary="Who would receive what; sends nothing")
def bulk_summary(body: m.Selection, report: dict = Depends(get_report), user: CurrentUser = Depends(get_current_user),
                 db: Client = Depends(get_db)):
    return svc.bulk_summary(db, user.id, report, body)


@router.post("/bulk", response_model=m.BulkProgress, summary="Confirmed background bulk send")
def bulk(body: m.BulkRequest, background: BackgroundTasks, report: dict = Depends(get_report),
         user: CurrentUser = Depends(get_current_user), db: Client = Depends(get_db)):
    batch_id, queue = svc.start_bulk(db, user.id, report, body)
    if queue:
        background.add_task(svc.run_bulk, db, user.id, report, batch_id, body.channel, queue)
    return svc.bulk_progress(db, user.id, report["id"], batch_id)


@router.get("/bulk/{batch_id}", response_model=m.BulkProgress)
def bulk_progress(batch_id: str, report: dict = Depends(get_report), user: CurrentUser = Depends(get_current_user),
                  db: Client = Depends(get_db)):
    return svc.bulk_progress(db, user.id, report["id"], batch_id)


@router.get("/{user_id}", response_model=m.CustomerReport, summary="Preview exactly what would be sent")
def preview(user_id: str, report: dict = Depends(get_report), user: CurrentUser = Depends(get_current_user),
            db: Client = Depends(get_db)):
    return svc.preview(db, user.id, report, user_id)


@router.put("/{user_id}", response_model=m.CustomerReport, summary="Save the edited wording (never a figure)")
def save(user_id: str, body: m.ReportEdit, report: dict = Depends(get_report),
         user: CurrentUser = Depends(get_current_user), db: Client = Depends(get_db)):
    return svc.save_edit(db, user.id, report, user_id, body)


@router.delete("/{user_id}", response_model=m.CustomerReport, summary="Back to the generated report")
def reset(user_id: str, report: dict = Depends(get_report), user: CurrentUser = Depends(get_current_user),
          db: Client = Depends(get_db)):
    return svc.reset_edit(db, user.id, report, user_id)


@router.get("/{user_id}/pdf", summary="This customer's report as a PDF")
def pdf(user_id: str, report: dict = Depends(get_report), user: CurrentUser = Depends(get_current_user),
        db: Client = Depends(get_db)):
    built = svc.preview(db, user.id, report, user_id)
    return Response(content=svc.render_pdf(built), media_type="application/pdf",
                    headers={"Content-Disposition": f'attachment; filename="{svc.file_name(built)}"',
                             "Cache-Control": "no-store"})


@router.post("/{user_id}/send", response_model=m.SendRecord)
def send(user_id: str, body: m.SendRequest, report: dict = Depends(get_report),
         user: CurrentUser = Depends(get_current_user), db: Client = Depends(get_db)):
    return svc.send(db, user.id, report, user_id, body)


@router.post("/{user_id}/opened", response_model=m.SendRecord, summary="WhatsApp was opened manually (not proof of sending)")
def opened(user_id: str, body: m.OpenedRequest, report: dict = Depends(get_report),
           user: CurrentUser = Depends(get_current_user), db: Client = Depends(get_db)):
    return svc.record_opened(db, user.id, report, user_id, body.preview_hash)


@tools_router.post("/document-test", response_model=m.SendRecord, summary="Send a test PDF (no customer data)")
def document_test(body: m.DocumentTestRequest, user: CurrentUser = Depends(get_current_user), db: Client = Depends(get_db)):
    return svc.send_document_test(db, user.id, body)


@tools_router.post("/document-test/confirm", response_model=m.SendingSetup, summary="The test PDF arrived")
def confirm_document_test(user: CurrentUser = Depends(get_current_user), db: Client = Depends(get_db)):
    return svc.confirm_document_test(db, user.id)
