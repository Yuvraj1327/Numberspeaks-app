"""
Carry Forward Bonus (SURPLUS PDF): matching, preview, versioned import, and read-only annotation.

This is an INDEPENDENT, READ-ONLY imported-data component. It is deliberately isolated from the
bonus engine:

  * it never imports bonus_calculator / bonus_service / referral math, and they never import it;
  * it only READS bonus_results (to learn which users the weekly report has) and never writes
    to bonus_results, calculation_history, referral_entries or the LR ledger;
  * its figures are attached to API responses AFTER everything is calculated (see
    annotate_carry_forward), purely for display. Personal Bonus, Referral Bonus, Previous Balance,
    Final Payable and the Win/Loss carry-forward are computed without it, so they are identical
    whether or not a SURPLUS PDF is attached (tests/test_carry_forward.py pins this).

One import = one version of the SURPLUS PDF for ONE weekly report, chosen explicitly by the
admin. A corrected PDF becomes version n+1 through a deliberate, reasoned replacement: the old
version is marked 'superseded' and stays readable. Imported amounts and the submission timestamp
(set here, in Asia/Kolkata) are immutable (see supabase/carry_forward_bonus_schema.sql).
"""

import hashlib
import logging
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from typing import Dict, List, Optional, Tuple

from fastapi import HTTPException, status
from supabase import Client

from app.schemas.carry_forward import (
    CarryForwardImportInfo,
    CarryForwardImportResult,
    CarryForwardPreview,
    CarryForwardReportStatus,
    CarryForwardRow,
)
from app.services.reports_service import (
    INSERT_CHUNK,
    REPORTS_BUCKET,
    chunked,
    fetch_all,
    get_bonus_results_for_report,
    is_valid_uuid,
    safe_error,
)
from app.services.surplus_extractor import (
    SurplusPdfError,
    SurplusRow,
    extract_surplus_rows,
    normalize_username,
)
from app.services.users_service import week_label

logger = logging.getLogger("numberspeaks")

TIMEZONE_NAME = "Asia/Kolkata"
# India has no daylight saving, so a fixed +05:30 IS Asia/Kolkata; used when tzdata is unavailable.
_IST_FALLBACK = timezone(timedelta(hours=5, minutes=30), "IST")
MIN_REPLACE_REASON = 3
UNMATCHED_LIST_LIMIT = 50


def _ist():
    try:
        from zoneinfo import ZoneInfo

        return ZoneInfo(TIMEZONE_NAME)
    except Exception:  # noqa: BLE001
        return _IST_FALLBACK


def ist_now() -> datetime:
    """The submission instant, expressed in Asia/Kolkata. Always read on the backend."""
    return datetime.now(_ist())


def to_ist_iso(value: Optional[str]) -> Optional[str]:
    """A stored timestamp (any offset) rendered with the Asia/Kolkata offset."""
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return str(value)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(_ist()).isoformat()


def _amount_for_db(amount: Decimal):
    """JSON number for a numeric column: integers stay integers (4118, not 4118.0)."""
    return int(amount) if amount == amount.to_integral_value() else float(amount)


# --- matching & preview --------------------------------------------------------------------


def classify_rows(rows: List[SurplusRow], report_rows: List[dict]) -> List[CarryForwardRow]:
    """Decides what happens to every PDF record. A record is 'matched' only when its normalised
    username equals the normalised name of exactly ONE user of the selected weekly report.

    Duplicates inside the PDF: a repeat with the SAME amount is skipped (the first stays); a
    username printed with DIFFERENT amounts is skipped everywhere — it is never guessed.
    """
    users: Dict[str, set] = defaultdict(set)
    for row in report_rows:
        user = row.get("users") or {}
        key = normalize_username(user.get("name"))
        if key and row.get("user_id"):
            users[key].add(row["user_id"])

    by_name: Dict[str, List[SurplusRow]] = defaultdict(list)
    for r in rows:
        if r.username:
            by_name[normalize_username(r.username)].append(r)

    skipped_as_duplicate: Dict[int, str] = {}
    for key, group in by_name.items():
        if len(group) < 2:
            continue
        amounts = {r.amount for r in group}
        if None not in amounts and len(amounts) == 1:
            for r in group[1:]:
                skipped_as_duplicate[r.row_number] = (
                    f"Repeats row {group[0].row_number} (same username, same SURPLUS) — counted once."
                )
        else:
            where = ", ".join(f"row {r.row_number} (page {r.page}) = {r.raw_amount or '?'}" for r in group)
            for r in group:
                skipped_as_duplicate[r.row_number] = (
                    f"Username appears {len(group)} times with conflicting values: {where}. Not imported."
                )

    out: List[CarryForwardRow] = []
    for r in rows:
        base = dict(
            row_number=r.row_number,
            page=r.page,
            username=r.username,
            raw_amount=r.raw_amount,
            amount=float(r.amount) if r.amount is not None else None,
        )
        if r.error:
            out.append(CarryForwardRow(**base, status=r.error_kind or "parse_error", message=r.error))
        elif r.row_number in skipped_as_duplicate:
            out.append(CarryForwardRow(**base, status="duplicate", message=skipped_as_duplicate[r.row_number]))
        else:
            ids = users.get(normalize_username(r.username), set())
            if len(ids) == 1:
                out.append(CarryForwardRow(**base, status="matched", user_id=next(iter(ids))))
            elif not ids:
                out.append(
                    CarryForwardRow(
                        **base, status="unmatched", message="No user with this exact username in the selected weekly report."
                    )
                )
            else:
                out.append(
                    CarryForwardRow(
                        **base,
                        status="unmatched",
                        message=f"Ambiguous: {len(ids)} users in the weekly report share this normalised username.",
                    )
                )
    return out


def content_fingerprint(rows: List[SurplusRow]) -> str:
    """Hash of WHAT the PDF says (normalised username + printed amount, order-independent), so the
    same list re-exported as a new file — different bytes — is still recognised as a duplicate."""
    lines = sorted(f"{normalize_username(r.username)}|{r.raw_amount.strip()}" for r in rows)
    return hashlib.sha256("\n".join(lines).encode("utf-8")).hexdigest()


def _all_imports(db: Client, owner_id: str, report_id: str) -> List[dict]:
    if not is_valid_uuid(report_id):
        return []
    rows = fetch_all(
        lambda a, b: db.table("carry_forward_imports")
        .select("*")
        .eq("owner_id", owner_id)
        .eq("report_id", report_id)
        .order("version", desc=True)
        .order("id")
        .range(a, b)
        .execute()
    )
    return sorted(rows, key=lambda r: r["version"], reverse=True)


def active_import(db: Client, owner_id: str, report_id: str) -> Optional[dict]:
    for row in _all_imports(db, owner_id, report_id):
        if row.get("status") == "active":
            return row
    return None


def to_import_info(row: dict, with_skipped: bool = False) -> CarryForwardImportInfo:
    skipped = []
    if with_skipped:
        for item in row.get("skipped_rows") or []:
            try:
                skipped.append(CarryForwardRow(**item))
            except Exception:  # noqa: BLE001 - an audit row that no longer fits the model must not break the page
                continue
    return CarryForwardImportInfo(
        import_id=row["id"],
        report_id=row["report_id"],
        version=row["version"],
        status=row["status"],
        file_name=row["file_name"],
        file_hash=row["file_hash"],
        content_hash=row.get("content_hash"),
        period_start=row.get("period_start"),
        period_end=row.get("period_end"),
        pages_processed=row.get("pages_processed") or 0,
        parsed_count=row.get("parsed_count") or 0,
        matched_count=row.get("matched_count") or 0,
        skipped_count=row.get("skipped_count") or 0,
        total_amount=float(row.get("total_amount") or 0),
        submitted_at=to_ist_iso(row.get("submitted_at")) or "",
        submitted_timezone=row.get("submitted_timezone") or TIMEZONE_NAME,
        replaces_import_id=row.get("replaces_import_id"),
        replace_reason=row.get("replace_reason"),
        superseded_at=to_ist_iso(row.get("superseded_at")),
        skipped_rows=skipped,
    )


def _read_pdf(file_bytes: bytes):
    try:
        return extract_surplus_rows(file_bytes)
    except SurplusPdfError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc)) from exc
    except Exception as exc:  # noqa: BLE001
        logger.exception("Unexpected failure while reading a SURPLUS PDF")
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail="Unexpected error while reading the PDF."
        ) from exc


def build_preview(
    db: Client, owner_id: str, report: dict, file_name: str, file_bytes: bytes
) -> Tuple[CarryForwardPreview, List[CarryForwardRow]]:
    """Reads and validates the PDF against the selected weekly report. Saves NOTHING."""
    file_hash = hashlib.sha256(file_bytes).hexdigest()
    extraction = _read_pdf(file_bytes)
    report_rows = get_bonus_results_for_report(db, owner_id, report["id"])
    rows = classify_rows(extraction.rows, report_rows)
    content_hash = content_fingerprint(extraction.rows)

    def count(kind: str) -> int:
        return sum(1 for r in rows if r.status == kind)

    matched = [r for r in rows if r.status == "matched"]
    matched_ids = {r.user_id for r in matched}
    missing = sorted(
        (row.get("users") or {}).get("name", "")
        for row in report_rows
        if row.get("user_id") not in matched_ids
    )

    imports = _all_imports(db, owner_id, report["id"])
    active = next((i for i in imports if i["status"] == "active"), None)
    same = next((i for i in imports if i["file_hash"] == file_hash or i.get("content_hash") == content_hash), None)
    identical = same is not None

    blocking: List[str] = []
    if not matched:
        blocking.append("No row of this PDF matches a user of the selected weekly report, so there is nothing to import.")
    if identical:
        blocking.append(
            f"This PDF (same file or same content) was already imported for this week (version {same['version']}, "
            f"{'in use' if same['status'] == 'active' else 'replaced'}). Each PDF can only be imported once."
        )

    preview = CarryForwardPreview(
        report_id=report["id"],
        week_label=week_label(report) or None,
        file_name=file_name,
        file_hash=file_hash,
        content_hash=content_hash,
        pages_processed=extraction.pages_processed,
        total_rows=len(rows),
        matched_count=len(matched),
        unmatched_count=count("unmatched"),
        duplicate_count=count("duplicate"),
        invalid_amount_count=count("invalid_amount"),
        parse_error_count=count("parse_error"),
        zero_count=sum(1 for r in matched if r.amount == 0),
        positive_count=sum(1 for r in matched if (r.amount or 0) > 0),
        total_amount=float(sum(Decimal(str(r.amount)) for r in matched)) if matched else 0.0,
        report_user_count=len({row.get("user_id") for row in report_rows}),
        users_without_entry_count=len(missing),
        users_without_entry=missing[:UNMATCHED_LIST_LIMIT],
        rows=rows,
        warnings=list(extraction.warnings),
        skipped_count=len(rows) - len(matched),
        can_confirm=not blocking,
        blocking_reasons=blocking,
        existing_import=to_import_info(active) if active else None,
        requires_replace=active is not None and not identical,
        identical_to_existing=identical,
    )
    return preview, rows


# --- importing ------------------------------------------------------------------------------


def _rollback(db: Client, owner_id: str, import_id: str, storage_path: Optional[str]) -> None:
    """Undo a half-finished import. The previous active version is never touched before this point."""
    try:
        db.table("carry_forward_entries").delete().eq("owner_id", owner_id).eq("import_id", import_id).execute()
        db.table("carry_forward_imports").delete().eq("owner_id", owner_id).eq("id", import_id).execute()
    except Exception as exc:  # noqa: BLE001
        logger.warning("Could not roll back carry-forward import %s: %s", import_id, safe_error(exc))
    if storage_path:
        try:
            db.storage.from_(REPORTS_BUCKET).remove([storage_path])
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not remove carry-forward file after rollback: %s", safe_error(exc))


def import_carry_forward(
    db: Client,
    owner_id: str,
    report: dict,
    file_name: str,
    file_bytes: bytes,
    expected_file_hash: Optional[str],
    acknowledge_skipped: bool,
    replace: bool,
    replace_reason: Optional[str],
) -> CarryForwardImportResult:
    preview, rows = build_preview(db, owner_id, report, file_name, file_bytes)

    if expected_file_hash and expected_file_hash != preview.file_hash:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="The file differs from the one that was previewed. Preview it again before confirming.",
            headers={"X-Error-Code": "carry_forward_file_changed"},
        )
    if preview.identical_to_existing:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=preview.blocking_reasons[-1],
            headers={"X-Error-Code": "carry_forward_duplicate"},
        )
    if not preview.can_confirm:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=" ".join(preview.blocking_reasons))
    if preview.skipped_count and not acknowledge_skipped:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=(
                f"{preview.skipped_count} row(s) of the PDF will NOT be imported (unmatched, duplicate or unreadable). "
                "Review them in the preview and confirm that you accept this."
            ),
            headers={"X-Error-Code": "carry_forward_acknowledge_required"},
        )

    previous = active_import(db, owner_id, report["id"])
    reason = (replace_reason or "").strip()
    if previous is not None:
        if not replace:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail=(
                    f"This week already has a Carry Forward PDF (version {previous['version']}, "
                    f"'{previous['file_name']}'). Confirm a replacement to upload a corrected one; "
                    "the earlier version is kept in the history."
                ),
                headers={"X-Error-Code": "carry_forward_exists"},
            )
        if len(reason) < MIN_REPLACE_REASON:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="Say why the PDF is being replaced (at least a few characters) — it is kept in the audit trail.",
            )

    version = max((i["version"] for i in _all_imports(db, owner_id, report["id"])), default=0) + 1
    matched = [r for r in rows if r.status == "matched"]
    skipped = [r for r in rows if r.status != "matched"]
    submitted = ist_now()
    storage_path = f"{report['id']}/carry-forward/v{version}-{preview.file_hash[:12]}.pdf"

    # 1. The new version is written as 'pending' - the active one is untouched until it is complete.
    try:
        created = (
            db.table("carry_forward_imports")
            .insert(
                {
                    "owner_id": owner_id,
                    "report_id": report["id"],
                    "version": version,
                    "status": "pending",
                    "period_start": report.get("period_start"),
                    "period_end": report.get("period_end"),
                    "file_name": file_name,
                    "file_hash": preview.file_hash,
                    "content_hash": preview.content_hash,
                    "pages_processed": preview.pages_processed,
                    "parsed_count": preview.total_rows,
                    "matched_count": len(matched),
                    "skipped_count": len(skipped),
                    "total_amount": preview.total_amount,
                    "skipped_rows": [r.model_dump() for r in skipped],
                    "submitted_at": submitted.isoformat(),
                    "submitted_timezone": TIMEZONE_NAME,
                    "replaces_import_id": previous["id"] if previous else None,
                    "replace_reason": reason or None,
                }
            )
            .execute()
            .data[0]
        )
    except Exception as exc:  # noqa: BLE001
        logger.warning("Could not create carry-forward import: %s", safe_error(exc))
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail="Could not save the Carry Forward import."
        ) from exc
    import_id = created["id"]

    # 2. Source PDF, then the entries.
    stored_path: Optional[str] = None
    try:
        db.storage.from_(REPORTS_BUCKET).upload(storage_path, file_bytes, {"content-type": "application/pdf"})
        stored_path = storage_path
        db.table("carry_forward_imports").update({"file_path": storage_path}).eq("owner_id", owner_id).eq(
            "id", import_id
        ).execute()
    except Exception as exc:  # noqa: BLE001
        logger.warning("Could not store the Carry Forward PDF: %s", safe_error(exc))
        _rollback(db, owner_id, import_id, stored_path)
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="The PDF could not be stored (is the 'reports' Storage bucket there?). Nothing was imported.",
        ) from exc

    try:
        for chunk in chunked(matched, INSERT_CHUNK):
            db.table("carry_forward_entries").insert(
                [
                    {
                        "owner_id": owner_id,
                        "report_id": report["id"],
                        "import_id": import_id,
                        "user_id": r.user_id,
                        "carry_forward_bonus_amount": _amount_for_db(Decimal(str(r.amount))),
                        "source_username": r.username,
                        "source_page": r.page,
                    }
                    for r in chunk
                ]
            ).execute()
    except Exception as exc:  # noqa: BLE001
        logger.warning("Could not save Carry Forward entries: %s", safe_error(exc))
        _rollback(db, owner_id, import_id, stored_path)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Could not save the imported values. Nothing was imported; the previous version (if any) is unchanged.",
        ) from exc

    # 3. Switch over: the old version is superseded (kept), the new one becomes active.
    try:
        if previous is not None:
            db.table("carry_forward_imports").update(
                {"status": "superseded", "superseded_at": submitted.isoformat()}
            ).eq("owner_id", owner_id).eq("id", previous["id"]).execute()
        db.table("carry_forward_imports").update({"status": "active"}).eq("owner_id", owner_id).eq(
            "id", import_id
        ).execute()
    except Exception as exc:  # noqa: BLE001
        logger.warning("Could not activate carry-forward import: %s", safe_error(exc))
        if previous is not None:  # put the previous version back in use before giving up
            try:
                db.table("carry_forward_imports").update({"status": "active", "superseded_at": None}).eq(
                    "owner_id", owner_id
                ).eq("id", previous["id"]).execute()
            except Exception:  # noqa: BLE001
                pass
        _rollback(db, owner_id, import_id, stored_path)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Could not activate the new import. Nothing was changed.",
        ) from exc

    final = (
        db.table("carry_forward_imports").select("*").eq("owner_id", owner_id).eq("id", import_id).limit(1).execute().data[0]
    )
    return CarryForwardImportResult(
        imported=to_import_info(final, with_skipped=True),
        replaced_import_id=previous["id"] if previous else None,
        warnings=preview.warnings,
    )


# --- reading --------------------------------------------------------------------------------


def report_status(db: Client, owner_id: str, report_id: str) -> CarryForwardReportStatus:
    imports = _all_imports(db, owner_id, report_id)
    infos = [to_import_info(i, with_skipped=True) for i in imports]
    active = next((i for i in infos if i.status == "active"), None)
    return CarryForwardReportStatus(has_carry_forward=active is not None, active=active, versions=infos)


def active_imports_by_report(db: Client, owner_id: str) -> Dict[str, dict]:
    """report_id -> its active import row, for every report of this admin (one query)."""
    rows = fetch_all(
        lambda a, b: db.table("carry_forward_imports")
        .select("*")
        .eq("owner_id", owner_id)
        .eq("status", "active")
        .order("id")
        .range(a, b)
        .execute()
    )
    return {r["report_id"]: r for r in rows}


def entry_amounts(db: Client, owner_id: str, import_id: str) -> Dict[str, float]:
    rows = fetch_all(
        lambda a, b: db.table("carry_forward_entries")
        .select("user_id, carry_forward_bonus_amount")
        .eq("owner_id", owner_id)
        .eq("import_id", import_id)
        .order("id")
        .range(a, b)
        .execute()
    )
    return {r["user_id"]: float(r["carry_forward_bonus_amount"]) for r in rows}


def annotate_carry_forward(db: Client, owner_id: str, report_id: str, results: list) -> list:
    """Attaches the imported Carry Forward Bonus to BonusResult objects — DISPLAY ONLY.

    Called on the finished results; it only sets the carry_forward_bonus_* fields and never reads
    or changes personal / referral / previous balance / payable figures. A user missing from the
    PDF gets status 'not_in_pdf' and NO amount (None, not 0)."""
    active = active_import(db, owner_id, report_id)
    if active is None:
        return results  # every result keeps the schema default: status 'not_uploaded', amount None
    amounts = entry_amounts(db, owner_id, active["id"])
    submitted = to_ist_iso(active.get("submitted_at"))
    for r in results:
        r.carry_forward_bonus_version = active["version"]
        r.carry_forward_bonus_source_file = active["file_name"]
        r.carry_forward_bonus_submitted_at = submitted
        if r.user_id in amounts:
            r.carry_forward_bonus_amount = amounts[r.user_id]
            r.carry_forward_bonus_status = "imported"
        else:
            r.carry_forward_bonus_status = "not_in_pdf"
    return results


def user_week_amounts(db: Client, owner_id: str, user_id: str) -> Dict[str, dict]:
    """report_id -> {'amount': float|None, 'import': active import row} for one user's weekly history.

    A report with an active import but no entry for the user maps to amount None (not in PDF)."""
    imports = active_imports_by_report(db, owner_id)
    if not imports:
        return {}
    by_import = {i["id"]: rid for rid, i in imports.items()}
    entries = fetch_all(
        lambda a, b: db.table("carry_forward_entries")
        .select("import_id, carry_forward_bonus_amount")
        .eq("owner_id", owner_id)
        .eq("user_id", user_id)
        .order("id")
        .range(a, b)
        .execute()
    )
    amounts = {by_import[e["import_id"]]: float(e["carry_forward_bonus_amount"]) for e in entries if e["import_id"] in by_import}
    return {rid: {"amount": amounts.get(rid), "import": imp} for rid, imp in imports.items()}


# --- lifecycle hooks used by the report flows --------------------------------------------------


def reattach_to_report(db: Client, owner_id: str, old_report_id: str, new_report_id: str) -> None:
    """When a week's MAIN report is deliberately replaced, its Carry Forward history moves with the
    week instead of being deleted with the old report row. Users are matched by id, which the
    replacement keeps (users are reused by name)."""
    for table in ("carry_forward_imports", "carry_forward_entries"):
        db.table(table).update({"report_id": new_report_id}).eq("owner_id", owner_id).eq("report_id", old_report_id).execute()


def stored_file_paths(db: Client, owner_id: str, report_id: str) -> List[str]:
    return [
        i["file_path"]
        for i in _all_imports(db, owner_id, report_id)
        if i.get("file_path") and i["file_path"].startswith(f"{report_id}/")
    ]
