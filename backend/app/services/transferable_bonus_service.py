"""
Transferable Bonus report: the ticked users of one weekly RM Report, with their Default Bonus, as a PDF.

What this is and is not
-----------------------
* The ticks are the existing, saved Checkbox of the RM Report table (user_table_selections). Nothing here ticks,
  unticks or changes them.
* The amount of each line is that user's Default Bonus for this week, from the week's RM snapshot.
* Previewing and generating a PDF record that a document was produced (rm_transferable_exports) - they never mark
  a bonus as transferred. The actual Transferred Bonus stays in lr_bonus_ledger.actual_transferred, which only
  the admin writes; this module never writes it (tests pin that).

Duplicate exports
-----------------
The content of an export = the week's dates + the selected users and their Default Bonus. Generating again with
exactly the same content does not create a second document: it returns the SAME export (same number, same
timestamp, byte-identical PDF) and only counts the re-issue. Any change of selection, amount or dates is a new
export with the next number. Earlier exports are kept untouched.
"""

import hashlib
import io
import json
import logging
from decimal import Decimal
from typing import List, Optional, Tuple

from fastapi import HTTPException, status
from supabase import Client

from app.schemas.rm_surplus import (
    HiddenApprovable,
    TransferableExportInfo,
    TransferableLine,
    TransferablePreview,
    TransferablePreviewLine,
)
from app.services import rm_exemption_service, rm_surplus_service, user_table_selection_service as selection
from app.services.carry_forward_service import TIMEZONE_NAME, ist_now, to_ist_iso
from app.services.pdf_fonts import get_fonts
from app.services.reports_service import REPORTS_BUCKET, fetch_all, safe_error
from app.services.rm_surplus_calculator import dec, money
from app.services.users_service import week_label

logger = logging.getLogger("numberspeaks")


def _require_completed(report: dict) -> None:
    if report.get("status") != "completed":
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="This week has not been calculated yet, so there is no Default Bonus to export.",
            headers={"X-Error-Code": "rm_report_not_calculated"},
        )


def selected_lines(db: Client, owner_id: str, report: dict) -> Tuple[List[TransferableLine], int]:
    """(lines, number of approved users left out). Only approved, not Bonus Exempt users; one without an RM
    snapshot in this week is left out."""
    rm_surplus_service.ensure_synced(db, owner_id, report)
    snaps = rm_surplus_service.snapshots_by_user(db, owner_id, report["id"])
    members = selection.report_user_ids(db, owner_id, report["id"])  # already without Bonus Exempt IDs
    ticked = selection.get_selected(db, owner_id, report["id"], members)
    names = rm_surplus_service._names(db, owner_id)  # noqa: SLF001 - same directory the ledger uses
    lines = [
        TransferableLine(user_id=uid, username=names.get(uid, ""), default_bonus=float(money(snaps[uid]["default_bonus"])))
        for uid in ticked if uid in snaps
    ]
    lines.sort(key=lambda line: (line.username.casefold(), line.user_id))
    return lines, len(ticked) - len(lines)


def content_hash(report: dict, lines: List[TransferableLine]) -> str:
    body = {
        "report": report["id"], "start": report.get("period_start"), "end": report.get("period_end"),
        "lines": [(line.user_id, f"{dec(str(line.default_bonus)):.2f}") for line in lines],
    }
    return hashlib.sha256(json.dumps(body, sort_keys=True).encode()).hexdigest()


def total_of(lines: List[TransferableLine]) -> float:
    return float(sum((money(line.default_bonus) for line in lines), Decimal("0.00")))


def _exports(db: Client, owner_id: str, report_id: str) -> List[dict]:
    rows = fetch_all(
        lambda a, b: db.table("rm_transferable_exports").select("*").eq("owner_id", owner_id)
        .eq("report_id", report_id).order("id").range(a, b).execute()
    )
    return sorted(rows, key=lambda r: r["export_number"])


def to_info(row: dict, with_lines: bool = False) -> TransferableExportInfo:
    return TransferableExportInfo(
        export_id=row["id"], report_id=row["report_id"], export_number=row["export_number"],
        week_label=row.get("week_label"), period_start=row.get("period_start"), period_end=row.get("period_end"),
        file_name=row["file_name"], user_count=row["user_count"], total_amount=float(row["total_amount"]),
        regenerated_count=row.get("regenerated_count") or 0, generated_at=to_ist_iso(row.get("generated_at")) or "",
        generated_timezone=row.get("generated_timezone") or TIMEZONE_NAME,
        lines=[TransferableLine(**line) for line in (row.get("lines") or [])] if with_lines else [],
    )


def _hidden_approvable(db: Client, owner_id: str, report: dict) -> List[HiddenApprovable]:
    """Users hidden from the table who can still be approved (Customer Report Exempt only)."""
    members = selection.report_user_ids(db, owner_id, report["id"])
    hidden = members & rm_exemption_service.exempt_user_ids(db, owner_id)
    if not hidden:
        return []
    snaps = rm_surplus_service.snapshots_by_user(db, owner_id, report["id"])
    ticked = set(selection.get_selected(db, owner_id, report["id"], hidden))
    names = rm_surplus_service._names(db, owner_id)  # noqa: SLF001
    out = [
        HiddenApprovable(user_id=uid, username=names.get(uid, ""), approved=uid in ticked,
                         default_bonus=float(money(snaps[uid]["default_bonus"])))
        for uid in hidden if uid in snaps
    ]
    return sorted(out, key=lambda u: (u.username.casefold(), u.user_id))


def preview(db: Client, owner_id: str, report: dict) -> TransferablePreview:
    """What the PDF would hold right now. Writes nothing."""
    _require_completed(report)
    lines, left_out = selected_lines(db, owner_id, report)
    past = _exports(db, owner_id, report["id"])
    latest = past[-1] if past else None
    sent = {
        r["user_id"]: float(r["actual_transferred"])
        for r in fetch_all(
            lambda a, b: db.table("lr_bonus_ledger").select("user_id, actual_transferred").eq("owner_id", owner_id)
            .eq("report_id", report["id"]).order("id").range(a, b).execute()
        )
        if r.get("actual_transferred") is not None
    }
    return TransferablePreview(
        hidden_users=_hidden_approvable(db, owner_id, report),
        report_id=report["id"], week_label=week_label(report) or None, period_start=report.get("period_start"),
        period_end=report.get("period_end"), user_count=len(lines), total_amount=total_of(lines),
        lines=[TransferablePreviewLine(**line.model_dump(), actual_transferred=sent.get(line.user_id)) for line in lines],
        skipped_unticked_count=left_out, previous_export_number=latest["export_number"] if latest else None,
        identical_to_previous=bool(latest and lines and latest["content_hash"] == content_hash(report, lines)),
    )


def list_exports(db: Client, owner_id: str, report_id: str) -> List[TransferableExportInfo]:
    return [to_info(r, with_lines=True) for r in reversed(_exports(db, owner_id, report_id))]


def file_name_for(report: dict, number: int) -> str:
    start, end = report.get("period_start"), report.get("period_end")
    dates = f"_{start}_{end}" if start and end else ""
    return f"transferable-bonus{dates}_{number}.pdf"


def generate(db: Client, owner_id: str, report: dict) -> Tuple[bytes, TransferableExportInfo, bool]:
    """Returns (pdf bytes, export record, reissued). `reissued` = identical to the latest export."""
    _require_completed(report)
    with rm_surplus_service._owner_lock(owner_id):  # noqa: SLF001 - serialises numbering of exports
        lines, _left_out = selected_lines(db, owner_id, report)
        if not lines:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="No bonus is approved in this week's RM Report, so there is nothing to export.",
                headers={"X-Error-Code": "rm_nothing_selected"},
            )
        digest = content_hash(report, lines)
        past = _exports(db, owner_id, report["id"])
        latest = past[-1] if past else None

        if latest is not None and latest["content_hash"] == digest:
            updated = db.table("rm_transferable_exports").update(
                {"regenerated_count": (latest.get("regenerated_count") or 0) + 1}
            ).eq("owner_id", owner_id).eq("id", latest["id"]).execute().data[0]
            rm_surplus_service.audit(db, owner_id, "transferable_pdf_reissued", report_id=report["id"], details={
                "export_number": latest["export_number"], "users": latest["user_count"], "total": float(latest["total_amount"])})
            return render_pdf(updated), to_info(updated, with_lines=True), True

        number = (latest["export_number"] if latest else 0) + 1
        generated_at = ist_now()
        record = {
            "owner_id": owner_id, "report_id": report["id"], "export_number": number,
            "period_start": report.get("period_start"), "period_end": report.get("period_end"),
            "week_label": week_label(report) or None, "file_name": file_name_for(report, number),
            "content_hash": digest, "user_count": len(lines), "total_amount": total_of(lines),
            "lines": [line.model_dump() for line in lines], "regenerated_count": 0,
            "generated_at": generated_at.isoformat(), "generated_timezone": TIMEZONE_NAME,
        }
        pdf = render_pdf(record)
        path = f"{report['id']}/transferable-bonus/{number}-{digest[:12]}.pdf"
        try:
            db.storage.from_(REPORTS_BUCKET).upload(path, pdf, {"content-type": "application/pdf"})
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not store the Transferable Bonus PDF: %s", safe_error(exc))
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="The PDF could not be stored (is the 'reports' Storage bucket there?). Nothing was exported.",
            ) from exc
        try:
            saved = db.table("rm_transferable_exports").insert({**record, "file_path": path}).execute().data[0]
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not save the Transferable Bonus export record: %s", safe_error(exc))
            try:
                db.storage.from_(REPORTS_BUCKET).remove([path])
            except Exception:  # noqa: BLE001
                pass
            raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                                detail="Could not save the export. Nothing was exported.") from exc
        rm_surplus_service.audit(db, owner_id, "transferable_pdf_generated", report_id=report["id"], details={
            "export_number": number, "users": len(lines), "total": total_of(lines), "content_hash": digest})
        return pdf, to_info(saved, with_lines=True), False


# --- the PDF -------------------------------------------------------------------------------------------------------


def _indian(amount: float) -> str:
    """12,34,567.00 - the grouping the rest of the app shows."""
    whole, _, frac = f"{abs(amount):.2f}".partition(".")
    head, tail = whole[:-3], whole[-3:]
    groups = []
    while len(head) > 2:
        groups.insert(0, head[-2:])
        head = head[:-2]
    if head:
        groups.insert(0, head)
    return ("-" if amount < 0 else "") + ",".join([*groups, tail]) + "." + frac


def _pretty_date(value: Optional[str]) -> str:
    if not value:
        return "-"
    from datetime import date

    try:
        d = date.fromisoformat(value)
    except ValueError:
        return value
    return f"{d.day} {d.strftime('%b %Y')}"


def render_pdf(record: dict) -> bytes:
    """A deterministic, professional PDF of one export record (the same record renders the same bytes)."""
    from reportlab.lib import colors
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import mm
    from reportlab.platypus import Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

    fonts = get_fonts()
    cur = fonts.currency  # "₹" (bundled font) - or the safe label "INR" if the font is unavailable
    lines = record.get("lines") or []
    generated = to_ist_iso(record.get("generated_at")) or ""
    stamp = generated[:19].replace("T", " ")
    navy, muted = colors.HexColor("#14213D"), colors.HexColor("#6B7280")
    base = getSampleStyleSheet()
    title = ParagraphStyle("t", parent=base["Title"], fontName=fonts.bold, fontSize=20, textColor=navy, alignment=0, spaceAfter=2)
    sub = ParagraphStyle("s", parent=base["Normal"], fontName=fonts.regular, fontSize=10, textColor=muted, leading=14)
    strong = ParagraphStyle("b", parent=sub, textColor=navy, fontName=fonts.bold, fontSize=11)
    note = ParagraphStyle("n", parent=sub, fontSize=8.5, leading=12)

    buf = io.BytesIO()
    doc = SimpleDocTemplate(
        buf, pagesize=A4, leftMargin=18 * mm, rightMargin=18 * mm, topMargin=16 * mm, bottomMargin=18 * mm,
        title="Transferable Bonus Report", author="Numberspeaks", invariant=1,
    )

    def footer(canvas, document):
        canvas.saveState()
        canvas.setFont(fonts.regular, 8)
        canvas.setFillColor(muted)
        canvas.drawString(18 * mm, 10 * mm, f"Numberspeaks  |  Transferable Bonus  |  Export #{record['export_number']}")
        canvas.drawRightString(A4[0] - 18 * mm, 10 * mm, f"Page {document.page}")
        canvas.restoreState()

    start, end = record.get("period_start"), record.get("period_end")
    period = f"{_pretty_date(start)} - {_pretty_date(end)}"
    story = [
        Paragraph("Transferable Bonus Report", title),
        Paragraph("Numberspeaks RM Report", sub),
        Spacer(1, 6 * mm),
    ]
    meta = Table(
        [
            [Paragraph("Reporting period", sub), Paragraph(period, strong), Paragraph("Export number", sub), Paragraph(f"#{record['export_number']}", strong)],
            [Paragraph("Week", sub), Paragraph(record.get("week_label") or "-", strong), Paragraph("Generated (Asia/Kolkata)", sub), Paragraph(stamp or "-", strong)],
            [Paragraph("Approved users", sub), Paragraph(str(len(lines)), strong), Paragraph(f"Total Transferable ({cur})", sub),
             Paragraph(f"{cur} {_indian(float(record['total_amount']))}", strong)],
        ],
        colWidths=[34 * mm, 54 * mm, 44 * mm, 42 * mm],
    )
    meta.setStyle(TableStyle([
        ("BACKGROUND", (0, 0), (-1, -1), colors.HexColor("#F3F5F9")), ("BOX", (0, 0), (-1, -1), 0.5, colors.HexColor("#D5DAE3")),
        ("VALIGN", (0, 0), (-1, -1), "MIDDLE"), ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 5),
        ("LEFTPADDING", (0, 0), (-1, -1), 8),
    ]))
    story += [meta, Spacer(1, 7 * mm)]

    data = [["No.", "Username", f"Approved Default Bonus ({cur})"]]
    for i, line in enumerate(lines, start=1):
        data.append([str(i), line["username"], f"{cur} {_indian(float(line['default_bonus']))}"])
    data.append(["", "GRAND TOTAL", f"{cur} {_indian(float(record['total_amount']))}"])
    table = Table(data, colWidths=[16 * mm, 96 * mm, 62 * mm], repeatRows=1)
    table.setStyle(TableStyle([
        ("BACKGROUND", (0, 0), (-1, 0), navy), ("TEXTCOLOR", (0, 0), (-1, 0), colors.white),
        ("FONTNAME", (0, 0), (-1, 0), fonts.bold), ("FONTSIZE", (0, 0), (-1, 0), 9),
        ("FONTNAME", (0, 1), (-1, -2), fonts.regular), ("FONTSIZE", (0, 1), (-1, -1), 9.5),
        ("ALIGN", (2, 0), (2, -1), "RIGHT"), ("ALIGN", (0, 0), (0, -1), "CENTER"),
        ("ROWBACKGROUNDS", (0, 1), (-1, -2), [colors.white, colors.HexColor("#F7F8FB")]),
        ("LINEBELOW", (0, 1), (-1, -2), 0.25, colors.HexColor("#E3E6ED")),
        ("BACKGROUND", (0, -1), (-1, -1), colors.HexColor("#E8ECF5")), ("FONTNAME", (0, -1), (-1, -1), fonts.bold),
        ("LINEABOVE", (0, -1), (-1, -1), 1, navy), ("TOPPADDING", (0, 0), (-1, -1), 5), ("BOTTOMPADDING", (0, 0), (-1, -1), 5),
    ]))
    story += [
        table, Spacer(1, 8 * mm),
        Paragraph(
            "This document lists the users whose Default Bonus is approved in the RM Report for the period above. "
            "It is a payment reference only: generating it does not mean any bonus has been transferred. "
            "Transferred bonuses are recorded separately.", note,
        ),
    ]
    doc.build(story, onFirstPage=footer, onLaterPages=footer)
    return buf.getvalue()
