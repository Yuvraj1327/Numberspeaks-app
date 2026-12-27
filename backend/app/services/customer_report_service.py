"""
Customer reports: one customer's own figures for one week, previewed, optionally reworded, and sent.

* Figures are read from the existing calculation (and the RM ledger snapshot). Nothing here writes a bonus,
  surplus, transfer or approval, and no request carries a figure.
* The only editable parts are the title, the message, a note and which figure lines are included.
* Eligibility (own report, calculated, not Customer Report Exempt, valid saved number) is checked again
  immediately before every send, and the content must still be what the admin previewed (preview_hash).
* Provider acceptance is 'queued' - never 'sent' or 'delivered'. Opening WhatsApp is only 'opened'.
  Nothing is retried automatically.
"""

import hashlib
import io
import json
import logging
import re
import threading
from datetime import datetime, timedelta, timezone
from typing import Dict, List, Optional
from uuid import uuid4

from fastapi import HTTPException, status
from supabase import Client

from app.core.config import get_settings
from app.schemas import customer_report as m
from app.services import no1api_client, rm_exemption_service, rm_surplus_service, whatsapp_service
from app.services.carry_forward_service import to_ist_iso
from app.services.lr_service import annotate_lr
from app.services.no1api_client import ProviderNotConfigured, ProviderOutcomeUnknown, ProviderSendError
from app.services.referral_service import annotate_results
from app.services.reports_service import (
    fetch_all, get_bonus_results_for_report, is_unique_violation, is_valid_uuid, safe_error, to_bonus_result,
)
from app.services.users_service import normalize_whatsapp_number, to_international, week_label

logger = logging.getLogger("numberspeaks")

REPORTS, SENDS, BATCHES = "customer_reports", "customer_report_sends", "whatsapp_batches"
ACCEPTED = ("queued", "sent", "delivered")
DEFAULT_TITLE = "Weekly Report"
DEFAULT_MESSAGE = "Hi {username}, here is your report for {week}."
# key, label, value of a BonusResult / ledger snapshot, included unless the admin changes it.
# The RM figures are internal: they are left out unless the admin includes them.
FIGURES = (
    ("weekly_change", "This week's win/loss", True),
    ("personal_adjustment", "Personal Bonus", True),
    ("referral_adjustment", "Referral Bonus", True),
    ("previous_balance", "Balance from last week", True),
    ("payable_bonus", "Final Payable", True),
    ("carry_forward_balance", "Carried to next week", True),
    ("actual_transferred", "Bonus transferred", False),
    ("actual_bonus", "Actual Bonus", False),
    ("default_bonus", "Default Bonus", False),
    ("closing_surplus", "Closing Surplus", False),
)
RM_KEYS = ("actual_bonus", "default_bonus", "closing_surplus")
_locks: Dict[str, threading.Lock] = {}


def _lock(owner_id: str) -> threading.Lock:
    return _locks.setdefault(owner_id, threading.Lock())


def _now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _money(value) -> str:
    number = float(value)
    return f"{'-' if number < 0 else ''}₹{abs(number):,.2f}"


def mask(number: str) -> str:
    return f"{number[:2]}{'•' * (len(number) - 6)}{number[-4:]}" if len(number) > 6 else "•" * len(number)


def _number(raw: Optional[str]):
    """(international number, None) or (None, why it cannot be used)."""
    if not (raw or "").strip():
        return None, "No WhatsApp number saved."
    try:
        number = normalize_whatsapp_number(raw)
    except HTTPException:
        number = None
    if not number:
        return None, "The saved WhatsApp number is not valid."
    return to_international(number, get_settings().DEFAULT_COUNTRY_CODE), None


def _fail(code: int, detail: str) -> HTTPException:
    return HTTPException(status_code=code, detail=detail)


class _Week:
    """Everything needed to build any customer's report of ONE week, read once."""

    def __init__(self, db: Client, owner_id: str, report: dict):
        if report.get("status") != "completed":
            raise _fail(409, "This week is not calculated yet, so there are no customer reports.")
        self.db, self.owner_id, self.report, self.report_id = db, owner_id, report, report["id"]
        results = [to_bonus_result(r) for r in get_bonus_results_for_report(db, owner_id, self.report_id)]
        results = annotate_lr(db, owner_id, self.report_id, annotate_results(db, owner_id, self.report_id, results))
        self.results = {r.user_id: r for r in results}
        self.snapshots = rm_surplus_service.snapshots_by_user(db, owner_id, self.report_id)
        self.no_report = rm_exemption_service.customer_report_ineligible(db, owner_id)
        self.no_bonus = rm_exemption_service.bonus_exempt_ids(db, owner_id)
        self.label = week_label(report) or f"{report.get('period_start') or ''} – {report.get('period_end') or ''}"
        self.drafts = {d["user_id"]: d for d in self._all(REPORTS)}
        self.sends = sorted(self._all(SENDS), key=lambda s: s.get("created_at") or "", reverse=True)

    def _all(self, table: str) -> List[dict]:
        return fetch_all(
            lambda a, b: self.db.table(table).select("*").eq("owner_id", self.owner_id)
            .eq("report_id", self.report_id).order("id").range(a, b).execute()
        )

    def reason(self, user_id: str) -> Optional[str]:
        """Why this user cannot be sent a report, or None."""
        r = self.results.get(user_id)
        if r is None:
            return "Not part of this report."
        if user_id in self.no_report:
            return "Customer Report Exempt: no report is sent."
        if r.calculation_status != "calculated":
            return "This user has no calculated result this week."
        return _number(r.whatsapp_number)[1]

    def latest(self, user_id: str) -> Optional[dict]:
        """The latest real attempt; a later 'skipped' entry does not hide that a report went out."""
        mine = [s for s in self.sends if s.get("user_id") == user_id]
        return next((s for s in mine if s["status"] != "skipped"), mine[0] if mine else None)

    def status(self, user_id: str) -> str:
        last = self.latest(user_id)
        if last:
            return last["status"]
        if self.reason(user_id):
            return "not_eligible"
        return "draft" if user_id in self.drafts else "ready"

    def values(self, user_id: str) -> Dict[str, float]:
        r, snap = self.results[user_id], self.snapshots.get(user_id) or {}
        out = {}
        for key, _label, _on in FIGURES:
            if key in RM_KEYS:
                value = None if user_id in self.no_bonus else snap.get(key)
            else:
                value = getattr(r, key, None)
            if value is None or (key == "carry_forward_balance" and float(value) == 0):
                continue
            out[key] = float(value)
        return out

    def build(self, user_id: str, draft: Optional[dict] = None) -> m.CustomerReport:
        r = self.results.get(user_id)
        if r is None:
            raise _fail(404, "This user is not part of this report.")
        if user_id in self.no_report:
            raise _fail(409, "Customer Report Exempt: no report is prepared or sent for this user.")
        if r.calculation_status != "calculated":
            raise _fail(409, "This user has no calculated result this week.")
        draft = draft if draft is not None else self.drafts.get(user_id)
        title = draft["title"] if draft else DEFAULT_TITLE
        message = draft["message"] if draft else DEFAULT_MESSAGE.format(username=r.user_name, week=self.label)
        note = (draft.get("note") or "") if draft else ""
        shown = set(draft["shown_rows"]) if draft else {k for k, _l, on in FIGURES if on}
        values = self.values(user_id)
        figures = [m.Figure(key=k, label=label, value=_money(values[k]), shown=k in shown)
                   for k, label, _on in FIGURES if k in values]
        number = _number(r.whatsapp_number)[0] or ""
        lines = [f"{f.label}: {f.value}" for f in figures if f.shown]
        text = "\n".join([message, "", title, f"ID: {r.user_name}", f"Week: {self.label}", *lines, *(["", note] if note else [])])
        fingerprint = json.dumps([r.user_name, self.label, number, title, message, note, lines], ensure_ascii=False)
        history = [_record(s) for s in self.sends if s.get("user_id") == user_id]
        return m.CustomerReport(
            report_id=self.report_id, user_id=user_id, username=r.user_name, week_label=self.label,
            period_start=self.report.get("period_start"), period_end=self.report.get("period_end"),
            destination=number, eligible=self.reason(user_id) is None, reason=self.reason(user_id),
            title=title, message=message, note=note, figures=figures, text=text, caption=message,
            preview_hash=hashlib.sha256(fingerprint.encode()).hexdigest(), edited=bool(draft),
            edited_at=to_ist_iso(draft.get("updated_at")) if draft else None, status=self.status(user_id),
            history=history,
        )


def _record(s: dict) -> m.SendRecord:
    return m.SendRecord(
        id=s["id"], user_id=s.get("user_id"), username=s.get("username") or "", week_label=s.get("week_label") or "",
        channel=s["channel"], destination=mask(s.get("destination") or ""), status=s["status"],
        error=s.get("error_message"), provider_message_id=s.get("provider_message_id"),
        provider_status=s.get("provider_status"), batch_id=s.get("batch_id"), at=to_ist_iso(s.get("created_at")),
    )


# --- list, preview, edit, PDF ---------------------------------------------------------


def setup(db: Client, owner_id: str) -> m.SendingSetup:
    tests = fetch_all(
        lambda a, b: db.table(SENDS).select("status, confirmed_at").eq("owner_id", owner_id).eq("is_test", True)
        .order("id").range(a, b).execute()
    )
    confirmed = any(t.get("confirmed_at") for t in tests)
    return m.SendingSetup(
        provider_available=no1api_client.is_available(),
        text_bulk_unlocked=whatsapp_service.test_status(db, owner_id).tested,
        document_unlocked=confirmed,
        document_test_pending=not confirmed and any(t["status"] in ACCEPTED for t in tests),
    )


def list_customers(db: Client, owner_id: str, report: dict) -> m.CustomerReportList:
    week = _Week(db, owner_id, report)
    for user_id in week.results:
        _expire_stale(week, user_id)
    rows = []
    for user_id, r in week.results.items():
        if r.calculation_status == "excluded":  # Admin accounts are not customers
            continue
        last, reason = week.latest(user_id), week.reason(user_id)
        rows.append(m.CustomerRow(
            user_id=user_id, username=r.user_name, destination=mask(_number(r.whatsapp_number)[0] or ""),
            eligible=reason is None, exempt=user_id in week.no_report, reason=reason, edited=user_id in week.drafts,
            status=week.status(user_id), error=last.get("error_message") if last else None,
            last_attempt_at=to_ist_iso(last.get("created_at")) if last else None,
        ))
    rows.sort(key=lambda row: (row.username.casefold(), row.user_id))
    return m.CustomerReportList(
        report_id=week.report_id, week_label=week.label, period_start=report.get("period_start"),
        period_end=report.get("period_end"), setup=setup(db, owner_id), rows=rows,
    )


def preview(db: Client, owner_id: str, report: dict, user_id: str) -> m.CustomerReport:
    week = _Week(db, owner_id, report)
    _expire_stale(week, user_id)
    return week.build(user_id)


def _content(report: m.CustomerReport) -> dict:
    return {"title": report.title, "message": report.message, "note": report.note,
            "figures": [{"label": f.label, "value": f.value} for f in report.figures if f.shown]}


def save_edit(db: Client, owner_id: str, report: dict, user_id: str, edit: m.ReportEdit) -> m.CustomerReport:
    week = _Week(db, owner_id, report)
    before = week.build(user_id)
    unknown = set(edit.shown_rows) - {k for k, _l, _o in FIGURES}
    if unknown:
        raise _fail(422, f"Unknown report line(s): {', '.join(sorted(unknown))}.")
    values = {
        "title": edit.title.strip(), "message": edit.message.strip(), "note": edit.note.strip(),
        "shown_rows": [k for k, _l, _o in FIGURES if k in set(edit.shown_rows)],
    }
    if not values["title"] or not values["message"]:
        raise _fail(422, "The title and the message cannot be empty.")
    old = week.drafts.get(user_id)
    current = {
        "title": before.title, "message": before.message, "note": before.note,
        "shown_rows": old["shown_rows"] if old else [k for k, _l, on in FIGURES if on],
    }
    changes = {k: {"old": current[k], "new": v} for k, v in values.items() if current[k] != v}
    if not changes:
        return before
    if old:
        db.table(REPORTS).update({**values, "edited_by": owner_id, "updated_at": _now()}).eq("owner_id", owner_id).eq(
            "id", old["id"]).execute()
    else:
        db.table(REPORTS).insert({
            **values, "owner_id": owner_id, "report_id": week.report_id, "user_id": user_id,
            "original": _content(before), "edited_by": owner_id, "created_at": _now(), "updated_at": _now(),
        }).execute()
    rm_surplus_service.audit(db, owner_id, "customer_report_edited", report_id=week.report_id, user_id=user_id,
                             details={"admin_id": owner_id, "changes": changes})
    return preview(db, owner_id, report, user_id)


def reset_edit(db: Client, owner_id: str, report: dict, user_id: str) -> m.CustomerReport:
    week = _Week(db, owner_id, report)
    week.build(user_id)
    old = week.drafts.get(user_id)
    if old:
        db.table(REPORTS).delete().eq("owner_id", owner_id).eq("id", old["id"]).execute()
        rm_surplus_service.audit(db, owner_id, "customer_report_reset", report_id=week.report_id, user_id=user_id,
                                 details={"admin_id": owner_id, "removed": {k: old.get(k) for k in
                                          ("title", "message", "note", "shown_rows")}})
    return preview(db, owner_id, report, user_id)


def render_pdf(report: m.CustomerReport) -> bytes:
    """One customer's report. Takes only that customer's model, so no other customer's data can reach it."""
    from xml.sax.saxutils import escape

    from reportlab.lib import colors
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import mm
    from reportlab.platypus import Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

    from app.services.pdf_fonts import get_fonts

    fonts = get_fonts()
    base = getSampleStyleSheet()
    body = ParagraphStyle("b", parent=base["Normal"], fontName=fonts.regular, fontSize=11, leading=16)
    heading = ParagraphStyle("h", parent=base["Title"], fontName=fonts.bold, fontSize=18, alignment=0)

    def p(text, style=body):
        return Paragraph(escape(text).replace("\n", "<br/>"), style)

    buf = io.BytesIO()
    doc = SimpleDocTemplate(buf, pagesize=A4, leftMargin=20 * mm, rightMargin=20 * mm, topMargin=18 * mm,
                            bottomMargin=18 * mm, title=report.title, author="Numberspeaks", invariant=1)
    story = [p(report.title, heading), p(f"ID: {report.username}"), p(f"Week: {report.week_label}")]
    if report.period_start and report.period_end:
        story.append(p(f"Period: {report.period_start} to {report.period_end}"))
    story.append(Spacer(1, 6 * mm))
    rows = [[p(f.label), p(f.value.replace("₹", "INR " if not fonts.has_rupee else "₹"))] for f in report.figures if f.shown]
    if rows:
        table = Table(rows, colWidths=[100 * mm, 70 * mm])
        table.setStyle(TableStyle([("GRID", (0, 0), (-1, -1), 0.5, colors.HexColor("#cccccc")),
                                   ("VALIGN", (0, 0), (-1, -1), "MIDDLE")]))
        story.append(table)
    if report.note:
        story += [Spacer(1, 6 * mm), p(report.note)]
    doc.build(story)
    return buf.getvalue()


def file_name(report: m.CustomerReport) -> str:
    safe = re.sub(r"[^A-Za-z0-9._-]+", "_", report.username)[:60] or "customer"
    return f"report-{safe}-{report.period_start or 'week'}.pdf"


# --- sending --------------------------------------------------------------------------


def _expire_stale(week: _Week, user_id: str) -> None:
    """An attempt left 'sending' (the server died mid-call) becomes 'unknown'."""
    cutoff = datetime.now(timezone.utc) - timedelta(seconds=whatsapp_service.STALE_SENDING_SECONDS)
    for s in week.sends:
        created = whatsapp_service._parse(s.get("created_at"))
        if s.get("user_id") == user_id and s["status"] == "sending" and created and created < cutoff:
            s.update(status="unknown", error_message=whatsapp_service.UNKNOWN_OUTCOME)
            week.db.table(SENDS).update(
                {"status": "unknown", "error_message": whatsapp_service.UNKNOWN_OUTCOME, "updated_at": _now()}
            ).eq("id", s["id"]).execute()


def _blocked_by_history(week: _Week, user_id: str, resend: bool, acknowledge_unknown: bool) -> Optional[str]:
    attempts = [s for s in week.sends if s.get("user_id") == user_id and s["status"] not in ("skipped", "opened")]
    if any(s["status"] == "sending" for s in attempts):
        return "A report for this user is already being sent."
    if attempts and attempts[0]["status"] == "unknown" and not acknowledge_unknown:
        return "The last attempt's outcome is unknown. Check WhatsApp, then confirm that you want to send it again."
    if not resend and any(s["status"] in ACCEPTED for s in attempts):
        return "This week's report was already accepted for sending to this user."
    return None


def _call_provider(channel: str, number: str, report: m.CustomerReport):
    """(status, error, provider_id, provider_status)"""
    try:
        if channel == "document":
            outcome = no1api_client.send_document(number, render_pdf(report), file_name(report), report.caption)
        else:
            outcome = no1api_client.send_text(number, report.text)
        return outcome.status, None, outcome.provider_message_id, outcome.provider_status
    except ProviderOutcomeUnknown as exc:
        return "unknown", str(exc) or whatsapp_service.UNKNOWN_OUTCOME, None, None
    except (ProviderSendError, ProviderNotConfigured) as exc:
        return "failed", str(exc) or "The provider rejected the message.", None, None
    except Exception as exc:  # noqa: BLE001 - not provably unsent
        logger.error("Customer report send failed unexpectedly (%s)", safe_error(exc))
        return "unknown", f"Unexpected error ({type(exc).__name__}). {whatsapp_service.UNKNOWN_OUTCOME}", None, None


def _require_channel(db: Client, owner_id: str, channel: str) -> None:
    whatsapp_service._require_provider()
    if channel == "document" and not setup(db, owner_id).document_unlocked:
        raise _fail(409, "Sending PDFs is locked until you send a test PDF and confirm that it arrived. Nothing was sent.")


def _row(owner_id: str, report_id: str, user_id: str, username: str, label: str, channel: str, **extra) -> dict:
    return {"owner_id": owner_id, "report_id": report_id, "user_id": user_id, "username": username,
            "week_label": label, "channel": channel, "initiated_by": owner_id, "destination": "",
            "message_body": "", "created_at": _now(), "updated_at": _now(), **extra}


def send(db: Client, owner_id: str, report: dict, user_id: str, request: m.SendRequest,
         batch_id: Optional[str] = None) -> m.SendRecord:
    """Re-reads everything, checks eligibility, records the attempt, calls the provider once."""
    if not request.confirmed:
        raise _fail(422, "Sending must be confirmed.")
    _require_channel(db, owner_id, request.channel)
    with _lock(owner_id):
        week = _Week(db, owner_id, report)
        current = week.build(user_id)
        if not current.eligible:
            raise _fail(422, current.reason)
        if current.preview_hash != request.preview_hash:
            raise _fail(409, "The report or the number changed since you previewed it. Preview it again.")
        _expire_stale(week, user_id)
        blocked = _blocked_by_history(week, user_id, request.resend, request.acknowledge_unknown)
        if blocked:
            raise _fail(409, blocked)
        body = current.caption if request.channel == "document" else current.text
        try:
            attempt = db.table(SENDS).insert(_row(
                owner_id, week.report_id, user_id, current.username, week.label, request.channel,
                destination=current.destination, message_body=body, content=_content(current),
                batch_id=batch_id, status="sending")).execute().data[0]
        except Exception as exc:  # noqa: BLE001
            if is_unique_violation(exc):
                raise _fail(409, "A report for this user is already being sent.") from exc
            raise
    final, error, provider_id, provider_status = _call_provider(request.channel, current.destination, current)
    values = {"status": final, "error_message": error, "provider_message_id": provider_id,
              "provider_status": provider_status, "updated_at": _now()}
    db.table(SENDS).update(values).eq("id", attempt["id"]).execute()
    rm_surplus_service.audit(db, owner_id, "customer_report_send", report_id=week.report_id, user_id=user_id,
                             details={"admin_id": owner_id, "channel": request.channel, "status": final,
                                      "batch_id": batch_id, "attempt_id": attempt["id"]})
    return _record({**attempt, **values})


def record_opened(db: Client, owner_id: str, report: dict, user_id: str, preview_hash: str) -> m.SendRecord:
    """Manual sharing: the admin opened WhatsApp. That is not proof of sending, and is recorded as only that."""
    week = _Week(db, owner_id, report)
    current = week.build(user_id)
    if not current.eligible:
        raise _fail(422, current.reason)
    if current.preview_hash != preview_hash:
        raise _fail(409, "The report or the number changed since you previewed it. Preview it again.")
    row = db.table(SENDS).insert(_row(
        owner_id, week.report_id, user_id, current.username, week.label, "manual", destination=current.destination,
        message_body=current.text, content=_content(current), status="opened")).execute().data[0]
    rm_surplus_service.audit(db, owner_id, "customer_report_opened", report_id=week.report_id, user_id=user_id,
                             details={"admin_id": owner_id})
    return _record(row)


def history(db: Client, owner_id: str, report: dict) -> List[m.SendRecord]:
    return [_record(s) for s in _Week(db, owner_id, report).sends]


# --- bulk -----------------------------------------------------------------------------


def bulk_summary(db: Client, owner_id: str, report: dict, selection: m.Selection) -> m.BulkSummary:
    """Who would receive what. Writes and sends nothing."""
    week = _Week(db, owner_id, report)
    groups = {"eligible": [], "exempt": [], "invalid_contact": [], "other": []}
    unique = list(dict.fromkeys(selection.user_ids))
    for user_id in unique:
        r = week.results.get(user_id)
        name = r.user_name if r else ""
        reason = week.reason(user_id)
        if reason is None:
            _expire_stale(week, user_id)
            reason = _blocked_by_history(week, user_id, resend=False, acknowledge_unknown=False)
            if reason is None:
                built = week.build(user_id)
                groups["eligible"].append(m.Recipient(
                    user_id=user_id, username=name, destination=mask(built.destination), preview_hash=built.preview_hash,
                    message=built.caption if selection.channel == "document" else built.text))
                continue
            key = "other"
        elif user_id in week.no_report and r is not None:
            key = "exempt"
        elif r is not None and r.calculation_status == "calculated":
            key = "invalid_contact"
        else:
            key = "other"
        groups[key].append(m.Recipient(user_id=user_id, username=name, reason=reason))
    return m.BulkSummary(week_label=week.label, period_start=report.get("period_start"),
                         period_end=report.get("period_end"), channel=selection.channel, selected=len(unique), **groups)


def start_bulk(db: Client, owner_id: str, report: dict, request: m.BulkRequest):
    """Records the batch; returns (batch_id, queue) for run_bulk."""
    if not request.confirmed:
        raise _fail(422, "Bulk sending must be confirmed.")
    if len(request.items) > get_settings().WHATSAPP_BULK_MAX:
        raise _fail(422, f"At most {get_settings().WHATSAPP_BULK_MAX} reports can be sent in one run.")
    _require_channel(db, owner_id, request.channel)
    if request.channel == "text" and not whatsapp_service.test_status(db, owner_id).tested:
        raise _fail(409, "Send a test message to an authorized test number first. Nothing was sent.")
    with _lock(owner_id):
        for b in db.table(BATCHES).select("updated_at").eq("owner_id", owner_id).eq("status", "running").execute().data or []:
            updated = whatsapp_service._parse(b.get("updated_at"))
            if updated and datetime.now(timezone.utc) - updated <= timedelta(seconds=whatsapp_service.STALE_SENDING_SECONDS):
                raise _fail(409, "Another bulk send is still running. Wait for it to finish.")
        summary = bulk_summary(db, owner_id, report, m.Selection(
            user_ids=[i.user_id for i in request.items], channel=request.channel))
        hashes = {i.user_id: i.preview_hash for i in request.items}
        queue, skipped = [], [*summary.exempt, *summary.invalid_contact, *summary.other]
        for r in summary.eligible:
            if r.preview_hash != hashes[r.user_id]:
                r.reason = "The report or the number changed since the summary. Review it again."
                skipped.append(r)
            else:
                queue.append((r.user_id, r.username, r.preview_hash))
        batch_id = str(uuid4())
        db.table(BATCHES).insert({
            "id": batch_id, "owner_id": owner_id, "report_id": report["id"], "status": "running" if queue else "completed",
            "total_queued": len(queue), "skipped": [r.user_id for r in skipped], "updated_at": _now(), "finished_at": None if queue else _now(),
        }).execute()
    for r in skipped:
        _record_skip(db, owner_id, report, summary.week_label, batch_id, request.channel, r.user_id, r.username, r.reason)
    rm_surplus_service.audit(db, owner_id, "customer_report_bulk", report_id=report["id"], details={
        "admin_id": owner_id, "batch_id": batch_id, "channel": request.channel, "queued": len(queue),
        "skipped": len(skipped)})
    return batch_id, queue


def _record_skip(db, owner_id, report, label, batch_id, channel, user_id, username, reason) -> None:
    known = bool(username) and is_valid_uuid(user_id)
    db.table(SENDS).insert(_row(owner_id, report["id"], user_id if known else None, username, label, channel,
                                batch_id=batch_id, status="skipped", error_message=reason)).execute()


def run_bulk(db: Client, owner_id: str, report: dict, batch_id: str, channel: str, queue: list) -> None:
    """Background worker: one customer at a time; each is re-checked immediately before its own send."""
    interval = max(0.0, get_settings().NO1API_MIN_INTERVAL_SECONDS)
    label = week_label(report) or ""
    try:
        for index, (user_id, username, preview_hash) in enumerate(queue):
            if index:
                whatsapp_service._sleep(interval)
            try:
                send(db, owner_id, report, user_id, m.SendRequest(
                    channel=channel, preview_hash=preview_hash, confirmed=True), batch_id=batch_id)
            except HTTPException as exc:
                _record_skip(db, owner_id, report, label, batch_id, channel, user_id, username, str(exc.detail))
            except Exception as exc:  # noqa: BLE001
                logger.error("Bulk customer report failed (%s)", safe_error(exc))
                _record_skip(db, owner_id, report, label, batch_id, channel, user_id, username, "Unexpected error.")
            whatsapp_service._heartbeat(db, owner_id, batch_id)
    finally:
        db.table(BATCHES).update({"status": "completed", "finished_at": _now(), "updated_at": _now()}).eq(
            "id", batch_id).execute()


def bulk_progress(db: Client, owner_id: str, report_id: str, batch_id: str) -> m.BulkProgress:
    found = (db.table(BATCHES).select("*").eq("owner_id", owner_id).eq("report_id", report_id).eq("id", batch_id)
             .limit(1).execute().data) if is_valid_uuid(batch_id) else []
    if not found:
        raise _fail(404, "No such bulk run.")
    batch = found[0]
    attempts = fetch_all(lambda a, b: db.table(SENDS).select("*").eq("owner_id", owner_id).eq("batch_id", batch_id)
                         .order("id").range(a, b).execute())
    count = {k: sum(1 for x in attempts if x["status"] == k) for k in ("queued", "sent", "failed", "unknown", "skipped")}
    state = batch["status"]
    updated = whatsapp_service._parse(batch.get("updated_at"))
    if state == "running" and updated and datetime.now(timezone.utc) - updated > timedelta(
            seconds=whatsapp_service.STALE_SENDING_SECONDS):
        state = "interrupted"
    # batch.skipped lists who was left out BEFORE the run; the rest of total_queued is handled one by one.
    queued, left_out = int(batch.get("total_queued") or 0), len(batch.get("skipped") or [])
    handled = sum(count.values()) - left_out
    return m.BulkProgress(
        batch_id=batch_id, status=state, total=queued + left_out, queued=count["queued"], sent=count["sent"],
        failed=count["failed"], unknown=count["unknown"], skipped=count["skipped"], pending=max(0, queued - handled),
        problems=[m.BulkProblem(username=x.get("username") or "", status=x["status"], reason=x.get("error_message") or "")
                  for x in attempts if x["status"] in ("failed", "unknown", "skipped")],
    )


# --- the PDF test that unlocks the document channel --------------------------------------


def send_document_test(db: Client, owner_id: str, request: m.DocumentTestRequest) -> m.SendRecord:
    if not request.authorized:
        raise _fail(422, "Confirm that you are authorized to message this test number.")
    number = normalize_whatsapp_number(request.whatsapp_number)
    if number is None:
        raise _fail(422, "A test number is required.")
    number = to_international(number, get_settings().DEFAULT_COUNTRY_CODE)
    whatsapp_service._require_provider()
    sample = m.CustomerReport(
        report_id="test", user_id="test", username="TEST", week_label="Test", eligible=True, title="Test PDF",
        message="Test PDF from Numberspeaks. No action needed.", note="This file contains no customer data.",
        figures=[], text="", caption="Test PDF from Numberspeaks. No action needed.", preview_hash="", edited=False,
        status="ready")
    final, error, provider_id, provider_status = _call_provider("document", number, sample)
    row = db.table(SENDS).insert(_row(
        owner_id, None, None, "Test PDF", "", "document", destination=number, message_body=sample.caption,
        status=final, is_test=True, error_message=error, provider_message_id=provider_id,
        provider_status=provider_status)).execute().data[0]
    return _record(row)


def confirm_document_test(db: Client, owner_id: str) -> m.SendingSetup:
    """The admin saw the test PDF on the phone: 'queued' alone would not show that."""
    if not setup(db, owner_id).document_test_pending:
        raise _fail(409, "Send a test PDF first.")
    db.table(SENDS).update({"confirmed_at": _now()}).eq("owner_id", owner_id).eq("is_test", True).in_(
        "status", list(ACCEPTED)).execute()
    rm_surplus_service.audit(db, owner_id, "customer_report_pdf_confirmed", details={"admin_id": owner_id})
    return setup(db, owner_id)
