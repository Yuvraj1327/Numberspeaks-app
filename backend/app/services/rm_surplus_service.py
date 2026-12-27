"""
RM Report: the master SURPLUS import and the running Surplus Ledger.

Isolation (read this first)
---------------------------
This module is a separate, READ-ONLY consumer of the bonus results. It reads `bonus_results.total_bonus` (the
existing T.B) and never writes to bonus_results, calculation_history, referral_entries, lr_bonus_ledger,
carry_forward_* or user_table_selections. The bonus engine never imports it. So Personal Bonus, Referral Bonus,
the Win/Loss Previous Balance / Carry Forward and Final Payable are identical with or without it, and the surplus
is never added to or deducted from any of them (tests/test_rm_surplus.py pins this).

What it keeps
-------------
* ONE master SURPLUS import per admin (the provided SURPLUS.pdf): each user's initial surplus, keyed by the stable
  user id. The original PDF and the full import record are kept. A PDF row that matches no user is kept as a
  pending entry (never dropped, never invented) and links to the user if/when one with exactly that name exists.
  A user with no initial surplus is NOT treated as 0: their weeks are flagged `needs_master` for the admin, who
  resolves them with an explicit value.
* The Global Default Bonus (per admin, `bonus_settings.rm_default_bonus`, Rs 100 until changed) and, per report
  week, the value of it that was in force (`rm_week_defaults`), frozen the first time the week gets figures.
  Changing the global setting therefore never changes a week that already exists.
* The Bonus Approval rule (`bonus_settings.rm_approval_starts_on`): in weeks starting on / after that date the
  Default Bonus is added only for users whose tick (`user_table_selections`) is set and who are not Bonus Exempt.
* ONE snapshot row per user per weekly report (`rm_weekly_surplus`): opening, default bonus, actual bonus,
  addition, closing, week dates, submission time (Asia/Kolkata). See rm_surplus_calculator.py for the formula.

The ledger is DERIVED, not typed: `sync()` replays every calculated week oldest to newest (week order = the
reports' period dates, exactly like the bonus engine's own carry-forward) and writes only the rows whose figures
differ. Hence "next week's opening = this week's closing" holds by construction, a repeated sync changes nothing,
and a date correction that reorders weeks is repaired by one more sync. The only thing the admin edits is a
snapshot's Default Bonus (and the initial surplus of a user); everything else follows.
"""

import hashlib
import logging
import threading
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Dict, Iterable, List, Optional, Tuple

from fastapi import HTTPException, status
from supabase import Client

from app.schemas.carry_forward import CarryForwardRow
from app.schemas.rm_surplus import (
    ApprovalRulePreview,
    ApprovalUserChange,
    ApprovalWeekPreview,
    LedgerRow,
    LedgerSummary,
    MasterImportInfo,
    MasterImportResult,
    MasterPreview,
    MasterStatus,
    MIN_REASON_LENGTH,
    PendingMasterEntry,
    RmSurplusChange,
    UnresolvedUser,
)
from app.services.bonus_calculator import is_admin_level
from app.services.rm_exemption_service import bonus_exempt_since, exempt_user_ids
from app.services.carry_forward_service import (
    TIMEZONE_NAME,
    classify_rows,
    content_fingerprint,
    ist_now,
    to_ist_iso,
)
from app.services.reports_service import (
    INSERT_CHUNK,
    REPORTS_BUCKET,
    chunked,
    fetch_all,
    is_valid_uuid,
    list_reports,
    report_sort_key,
    safe_error,
)
from app.services.rm_surplus_calculator import (
    DEFAULT_BONUS,
    MIN_DEFAULT_BONUS,
    FLAG_BASELINE_WEEK,
    FLAG_NEW_USER_ZERO_OPENING,
    FLAG_NEGATIVE_AS_BONUS,
    FLAG_NOT_APPROVED,
    compute_week,
    dec,
    money,
)
from app.services.settings_service import get_bonus_settings
from app.services.surplus_extractor import SurplusPdfError, extract_surplus_rows, normalize_username
from app.services.users_service import week_label

logger = logging.getLogger("numberspeaks")

UNMATCHED_LIST_LIMIT = 50
S_OK, S_NEEDS_MASTER, S_NEEDS_ACTUAL, S_BLOCKED = "ok", "needs_master", "needs_actual", "blocked"
# A calculated week that lies before the week the ledger starts at: it keeps its row (and any edited Default
# Bonus) but has no opening / closing and is not something the admin has to resolve.
S_BEFORE_START = "before_start"
NO_REVIEW = (S_OK, S_BEFORE_START)

# One sync at a time per admin: a sync reads the whole chain and writes the differences, so two interleaved
# runs could write each other's stale numbers. (Per process, like report_locks.)
_owner_locks: Dict[str, threading.RLock] = {}
_guard = threading.Lock()


def _owner_lock(owner_id: str) -> threading.RLock:
    with _guard:
        return _owner_locks.setdefault(owner_id, threading.RLock())


def _num(value: Optional[Decimal]):
    """JSON number for a numeric column: whole amounts stay whole (4118, not 4118.0)."""
    if value is None:
        return None
    return int(value) if value == value.to_integral_value() else float(value)


def _opt_dec(value) -> Optional[Decimal]:
    return None if value is None else dec(value)


def _opt_float(value: Optional[Decimal]) -> Optional[float]:
    return None if value is None else float(value)


# --- audit -------------------------------------------------------------------------------------------------


def audit(db: Client, owner_id: str, event: str, *, report_id: Optional[str] = None,
          user_id: Optional[str] = None, details: Optional[dict] = None) -> None:
    """Appends to the append-only log. A failure is logged, never raised: the audit must not break the action."""
    try:
        db.table("rm_audit_log").insert(
            {
                "owner_id": owner_id, "event": event, "report_id": report_id, "user_id": user_id,
                "details": details or {}, "created_at": ist_now().isoformat(), "created_timezone": TIMEZONE_NAME,
            }
        ).execute()
    except Exception as exc:  # noqa: BLE001
        logger.warning("Could not write the RM audit log (%s): %s", event, safe_error(exc))


def audit_many(db: Client, owner_id: str, event: str, report_id: str, entries: List[Tuple[str, dict]]) -> None:
    """One audit row per (user_id, details), written in batches. Like audit(), a failure is logged, not raised."""
    now = ist_now().isoformat()
    try:
        for chunk in chunked([
            {"owner_id": owner_id, "event": event, "report_id": report_id, "user_id": uid, "details": details,
             "created_at": now, "created_timezone": TIMEZONE_NAME}
            for uid, details in entries
        ], INSERT_CHUNK):
            db.table("rm_audit_log").insert(chunk).execute()
    except Exception as exc:  # noqa: BLE001
        logger.warning("Could not write the RM audit log (%s): %s", event, safe_error(exc))


# --- users ------------------------------------------------------------------------------------------------------


def _users(db: Client, owner_id: str) -> List[dict]:
    return fetch_all(
        lambda a, b: db.table("users").select("id, name, level, client_id").eq("owner_id", owner_id)
        .order("id").range(a, b).execute()
    )


def _names(db: Client, owner_id: str) -> Dict[str, str]:
    return {u["id"]: u.get("name") or "" for u in _users(db, owner_id)}


# --- master SURPLUS: reading -----------------------------------------------------------------------------------


def active_master(db: Client, owner_id: str) -> Optional[dict]:
    rows = db.table("rm_master_surplus_imports").select("*").eq("owner_id", owner_id).limit(1).execute().data or []
    return rows[0] if rows else None


def _entry_rows(db: Client, owner_id: str) -> List[dict]:
    return fetch_all(
        lambda a, b: db.table("rm_master_surplus_entries").select("*").eq("owner_id", owner_id)
        .order("id").range(a, b).execute()
    )


def master_amounts(db: Client, owner_id: str) -> Dict[str, Decimal]:
    """user_id -> initial surplus, for every user that HAS one. A user that is absent has none (not 0)."""
    return {e["user_id"]: dec(e["amount"]) for e in _entry_rows(db, owner_id) if e.get("user_id")}


def to_master_info(row: dict, with_skipped: bool = False) -> MasterImportInfo:
    skipped: List[CarryForwardRow] = []
    if with_skipped:
        for item in row.get("skipped_rows") or []:
            try:
                skipped.append(CarryForwardRow(**item))
            except Exception:  # noqa: BLE001 - an audit row that no longer fits the model must not break the page
                continue
    return MasterImportInfo(
        import_id=row["id"], file_name=row["file_name"], file_hash=row["file_hash"], content_hash=row.get("content_hash"),
        starts_on=row.get("starts_on"), pages_processed=row.get("pages_processed") or 0,
        parsed_count=row.get("parsed_count") or 0, matched_count=row.get("matched_count") or 0,
        unmatched_count=row.get("unmatched_count") or 0, skipped_count=row.get("skipped_count") or 0,
        total_amount=float(row.get("total_amount") or 0), submitted_at=to_ist_iso(row.get("submitted_at")) or "",
        submitted_timezone=row.get("submitted_timezone") or TIMEZONE_NAME, skipped_rows=skipped,
    )


def _read_pdf(file_bytes: bytes):
    try:
        return extract_surplus_rows(file_bytes)
    except SurplusPdfError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc)) from exc
    except Exception as exc:  # noqa: BLE001
        logger.exception("Unexpected failure while reading the master SURPLUS PDF")
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail="Unexpected error while reading the PDF."
        ) from exc


def _check_starts_on(value: Optional[str]) -> Optional[str]:
    if value in (None, ""):
        return None
    from datetime import date

    try:
        return date.fromisoformat(value).isoformat()
    except (TypeError, ValueError) as exc:
        raise HTTPException(status_code=422, detail="starts_on must be a date like 2026-01-05.") from exc


def build_master_preview(db: Client, owner_id: str, file_name: str, file_bytes: bytes) -> Tuple[MasterPreview, List[CarryForwardRow]]:
    """Reads and validates the PDF against the admin's users. Saves NOTHING."""
    file_hash = hashlib.sha256(file_bytes).hexdigest()
    extraction = _read_pdf(file_bytes)
    users = _users(db, owner_id)
    rows = classify_rows(extraction.rows, [{"user_id": u["id"], "users": {"name": u.get("name")}} for u in users])
    content_hash = content_fingerprint(extraction.rows)

    def count(kind: str) -> int:
        return sum(1 for r in rows if r.status == kind)

    matched = [r for r in rows if r.status == "matched"]
    matched_ids = {r.user_id for r in matched}
    players = [u for u in users if not is_admin_level(u.get("level"))]
    missing = sorted(u.get("name") or "" for u in players if u["id"] not in matched_ids)
    existing = active_master(db, owner_id)

    blocking: List[str] = []
    if existing is not None:
        blocking.append(
            "The master SURPLUS PDF was already imported "
            f"('{existing['file_name']}'). It is imported once; correct a single user's initial surplus instead."
        )
    if not [r for r in rows if r.status in ("matched", "unmatched")]:
        blocking.append("No row of this PDF could be read as a username with a SURPLUS value.")

    preview = MasterPreview(
        file_name=file_name, file_hash=file_hash, content_hash=content_hash, pages_processed=extraction.pages_processed,
        total_rows=len(rows), matched_count=len(matched), unmatched_count=count("unmatched"),
        duplicate_count=count("duplicate"), invalid_amount_count=count("invalid_amount"),
        parse_error_count=count("parse_error"), skipped_count=len(rows) - len(matched),
        zero_count=sum(1 for r in matched if r.amount == 0), positive_count=sum(1 for r in matched if (r.amount or 0) > 0),
        total_amount=float(sum(dec(str(r.amount)) for r in matched)) if matched else 0.0,
        app_user_count=len(players), users_without_entry_count=len(missing),
        users_without_entry=missing[:UNMATCHED_LIST_LIMIT], rows=rows, warnings=list(extraction.warnings),
        can_confirm=not blocking, blocking_reasons=blocking, already_imported=existing is not None,
        existing_import=to_master_info(existing) if existing else None,
    )
    return preview, rows


# --- master SURPLUS: importing -----------------------------------------------------------------------------------


def import_master(db: Client, owner_id: str, file_name: str, file_bytes: bytes, *, expected_file_hash: Optional[str],
                  acknowledge_skipped: bool, starts_on: Optional[str]) -> MasterImportResult:
    starts_on = _check_starts_on(starts_on)
    with _owner_lock(owner_id):
        preview, rows = build_master_preview(db, owner_id, file_name, file_bytes)
        if expected_file_hash and expected_file_hash != preview.file_hash:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="The file differs from the one that was previewed. Preview it again before confirming.",
                headers={"X-Error-Code": "rm_master_file_changed"},
            )
        if preview.already_imported:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=preview.blocking_reasons[0],
                                headers={"X-Error-Code": "rm_master_exists"})
        if not preview.can_confirm:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=" ".join(preview.blocking_reasons))
        not_stored = [r for r in rows if r.status in ("duplicate", "invalid_amount", "parse_error")]
        if (not_stored or preview.unmatched_count or preview.users_without_entry_count) and not acknowledge_skipped:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail=(
                    f"{len(not_stored)} PDF row(s) cannot be imported (duplicate / unreadable), "
                    f"{preview.unmatched_count} have no user in the app yet (kept as pending) and "
                    f"{preview.users_without_entry_count} user(s) are not in the PDF (they stay flagged for review, "
                    "never 0). Review the preview and confirm that you accept this."
                ),
                headers={"X-Error-Code": "rm_master_acknowledge_required"},
            )

        matched = [r for r in rows if r.status == "matched"]
        pending = [r for r in rows if r.status == "unmatched" and r.amount is not None]
        submitted = ist_now()
        storage_path = f"rm-master-surplus/{owner_id}/{preview.file_hash[:16]}.pdf"

        try:
            created = db.table("rm_master_surplus_imports").insert(
                {
                    "owner_id": owner_id, "status": "active", "starts_on": starts_on, "file_name": file_name,
                    "file_hash": preview.file_hash, "content_hash": preview.content_hash,
                    "pages_processed": preview.pages_processed, "parsed_count": preview.total_rows,
                    "matched_count": len(matched), "unmatched_count": len(pending),
                    "skipped_count": preview.skipped_count, "total_amount": preview.total_amount,
                    "skipped_rows": [r.model_dump() for r in rows if r.status != "matched"],
                    "submitted_at": submitted.isoformat(), "submitted_timezone": TIMEZONE_NAME,
                }
            ).execute().data[0]
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not create the master SURPLUS import: %s", safe_error(exc))
            raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                                detail="Could not save the master SURPLUS import (is it already imported?).") from exc
        import_id = created["id"]

        stored = False
        try:
            db.storage.from_(REPORTS_BUCKET).upload(storage_path, file_bytes, {"content-type": "application/pdf"})
            stored = True
            db.table("rm_master_surplus_imports").update({"file_path": storage_path}).eq("owner_id", owner_id).eq(
                "id", import_id).execute()
            payload = [
                {
                    "owner_id": owner_id, "import_id": import_id, "user_id": r.user_id, "source_username": r.username,
                    "normalized_username": normalize_username(r.username), "source_page": r.page,
                    "status": "matched", "source": "pdf", "amount": _num(dec(str(r.amount))),
                    "updated_at": submitted.isoformat(),
                }
                for r in matched
            ] + [
                {
                    "owner_id": owner_id, "import_id": import_id, "user_id": None, "source_username": r.username,
                    "normalized_username": normalize_username(r.username), "source_page": r.page,
                    "status": "unmatched", "source": "pdf", "amount": _num(dec(str(r.amount))),
                    "updated_at": submitted.isoformat(),
                }
                for r in pending
            ]
            for chunk in chunked(payload, INSERT_CHUNK):
                db.table("rm_master_surplus_entries").insert(chunk).execute()
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not save the master SURPLUS entries: %s", safe_error(exc))
            _rollback_master(db, owner_id, import_id, storage_path if stored else None)
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail="The master SURPLUS could not be stored. Nothing was imported; you can try again.",
            ) from exc

        audit(db, owner_id, "master_imported", details={
            "import_id": import_id, "file_name": file_name, "file_hash": preview.file_hash,
            "matched": len(matched), "pending_unmatched": len(pending), "skipped": preview.skipped_count,
            "total_amount": preview.total_amount, "starts_on": starts_on,
        })
        sync(db, owner_id)
        created.update({"unmatched_count": len(pending), "skipped_count": preview.skipped_count})
        return MasterImportResult(imported=to_master_info(created, with_skipped=True), warnings=list(preview.warnings))


def _rollback_master(db: Client, owner_id: str, import_id: str, storage_path: Optional[str]) -> None:
    try:
        db.table("rm_master_surplus_entries").delete().eq("owner_id", owner_id).eq("import_id", import_id).execute()
        db.table("rm_master_surplus_imports").delete().eq("owner_id", owner_id).eq("id", import_id).execute()
    except Exception as exc:  # noqa: BLE001
        logger.warning("Could not roll back the master SURPLUS import: %s", safe_error(exc))
    if storage_path:
        try:
            db.storage.from_(REPORTS_BUCKET).remove([storage_path])
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not remove the master SURPLUS file after rollback: %s", safe_error(exc))


# --- master SURPLUS: admin resolution ------------------------------------------------------------------------------


def set_master_entry(db: Client, owner_id: str, user_id: str, amount: float, reason: str) -> dict:
    """The admin's explicit initial surplus for one user (also a correction of a PDF value).

    * A REASON is mandatory (3+ characters): it is kept on the entry and in the audit log.
    * The PDF's own value stays in `pdf_amount`; a later correction never overwrites it.
    * The ledger is re-derived (sync): every later week of this user re-chains from the new value. Snapshot rows
      are updated in place, never deleted, edited Default Bonus values are kept, and the audit entry records each
      week's closing surplus before and after, so the earlier figures stay on record.
    """
    reason = (reason or "").strip()
    if len(reason) < MIN_REASON_LENGTH:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail=f"A reason of at least {MIN_REASON_LENGTH} characters is required for a master surplus value.",
            headers={"X-Error-Code": "rm_reason_required"},
        )
    users = {u["id"]: u for u in _users(db, owner_id)}
    if not is_valid_uuid(user_id) or user_id not in users:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="No such user.")
    value = money(amount)
    note = reason
    with _owner_lock(owner_id):
        existing = next((e for e in _entry_rows(db, owner_id) if e.get("user_id") == user_id), None)
        before = _user_weeks(db, owner_id, user_id)
        now = ist_now().isoformat()
        if existing is None:
            db.table("rm_master_surplus_entries").insert(
                {
                    "owner_id": owner_id, "import_id": None, "user_id": user_id, "source_username": users[user_id].get("name"),
                    "normalized_username": normalize_username(users[user_id].get("name")), "status": "matched",
                    "source": "manual", "amount": _num(value), "pdf_amount": None, "note": note, "updated_at": now,
                }
            ).execute()
            old = None
        else:
            old = float(existing["amount"])
            pdf_amount = existing.get("pdf_amount")
            if pdf_amount is None and existing.get("source") == "pdf":
                pdf_amount = existing["amount"]
            db.table("rm_master_surplus_entries").update(
                {"amount": _num(value), "source": "manual", "pdf_amount": pdf_amount, "note": note, "updated_at": now}
            ).eq("owner_id", owner_id).eq("id", existing["id"]).execute()
        sync(db, owner_id)
        after = _user_weeks(db, owner_id, user_id)
        changed = [
            {"report_id": rid, "closing_before": before.get(rid), "closing_after": closing}
            for rid, closing in after.items() if before.get(rid) != closing
        ]
        audit(db, owner_id, "master_user_set", user_id=user_id, details={
            "username": users[user_id].get("name"), "old_amount": old, "new_amount": float(value), "reason": reason,
            "weeks_recalculated": len(changed), "closing_surplus_changes": changed[:AUDIT_MAX_WEEKS],
            "closing_surplus_changes_truncated": len(changed) > AUDIT_MAX_WEEKS,
        })
    return {"user_id": user_id, "username": users[user_id].get("name") or "", "amount": float(value),
            "source": "manual", "note": note}


AUDIT_MAX_WEEKS = 500  # a user has one snapshot per week: far more than a few years of weeks


def _user_weeks(db: Client, owner_id: str, user_id: str) -> Dict[str, Optional[float]]:
    """report_id -> this user's closing surplus (None = not computable) for every week that has a snapshot."""
    rows = fetch_all(
        lambda a, b: db.table("rm_weekly_surplus").select("report_id, closing_surplus").eq("owner_id", owner_id)
        .eq("user_id", user_id).order("id").range(a, b).execute()
    )
    return {r["report_id"]: (None if r.get("closing_surplus") is None else float(r["closing_surplus"])) for r in rows}


def set_master_start(db: Client, owner_id: str, starts_on: Optional[str]) -> MasterImportInfo:
    value = _check_starts_on(starts_on)
    with _owner_lock(owner_id):
        imp = active_master(db, owner_id)
        if imp is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="The master SURPLUS has not been imported yet.")
        db.table("rm_master_surplus_imports").update({"starts_on": value}).eq("owner_id", owner_id).eq("id", imp["id"]).execute()
        audit(db, owner_id, "master_start_changed", details={"old": imp.get("starts_on"), "new": value})
        sync(db, owner_id)
        return to_master_info({**imp, "starts_on": value})


def _link_pending(db: Client, owner_id: str) -> int:
    """A pending PDF row (no user yet) is linked to the user whose normalised name equals it - exactly one,
    and only if that user has no initial surplus yet. Returns how many were linked."""
    entries = _entry_rows(db, owner_id)
    pending = [e for e in entries if e.get("user_id") is None]
    if not pending:
        return 0
    by_name: Dict[str, List[str]] = {}
    for u in _users(db, owner_id):
        by_name.setdefault(normalize_username(u.get("name")), []).append(u["id"])
    have = {e["user_id"] for e in entries if e.get("user_id")}
    linked = 0
    for e in pending:
        ids = by_name.get(e.get("normalized_username") or "", [])
        if len(ids) != 1 or ids[0] in have:
            continue
        db.table("rm_master_surplus_entries").update(
            {"user_id": ids[0], "status": "matched", "updated_at": ist_now().isoformat()}
        ).eq("owner_id", owner_id).eq("id", e["id"]).execute()
        have.add(ids[0])
        linked += 1
        audit(db, owner_id, "master_entry_linked", user_id=ids[0], details={
            "username": e.get("source_username"), "amount": float(e["amount"])})
    return linked


# --- the Global Default Bonus -----------------------------------------------------------------------------------


def global_default(db: Client, owner_id: str) -> Decimal:
    """This admin's configured Global Default Bonus; Rs 100 if it was never changed."""
    rows = db.table("bonus_settings").select("*").eq("owner_id", owner_id).limit(1).execute().data or []
    value = rows[0].get("rm_default_bonus") if rows else None
    return money(DEFAULT_BONUS if value is None else value)


def week_defaults(db: Client, owner_id: str) -> Dict[str, Decimal]:
    """report_id -> the Global Default Bonus frozen for that week."""
    rows = fetch_all(
        lambda a, b: db.table("rm_week_defaults").select("report_id, default_bonus").eq("owner_id", owner_id)
        .order("id").range(a, b).execute()
    )
    return {r["report_id"]: dec(r["default_bonus"]) for r in rows}


def _freeze_week_defaults(db: Client, owner_id: str, report_ids: Iterable[str],
                          with_snapshots: set) -> Dict[str, Decimal]:
    """Records the Global Default of every given week that has none yet, and returns all of them. A week that
    already has figures but no record predates the setting, so its default was Rs 100. A recorded week is never
    rewritten."""
    frozen = week_defaults(db, owner_id)
    missing = [rid for rid in dict.fromkeys(report_ids) if rid not in frozen]
    if not missing:
        return frozen
    current = global_default(db, owner_id)
    rows = [{"owner_id": owner_id, "report_id": rid,
             "default_bonus": _num(DEFAULT_BONUS if rid in with_snapshots else current)} for rid in missing]
    for chunk in chunked(rows, INSERT_CHUNK):
        db.table("rm_week_defaults").upsert(chunk, on_conflict="owner_id,report_id", ignore_duplicates=True).execute()
    frozen.update({r["report_id"]: dec(r["default_bonus"]) for r in rows})
    return frozen


def _save_setting(db: Client, owner_id: str, values: dict) -> None:
    """Writes RM columns of this admin's settings row without touching the bonus rates."""
    row = {"owner_id": owner_id, **values}
    if not db.table("bonus_settings").select("owner_id").eq("owner_id", owner_id).limit(1).execute().data:
        rates = get_bonus_settings(db, owner_id)  # a new settings row keeps the configured bonus rates
        row.update({"personal_rate": rates.personal_rate, "referral_rate": rates.referral_rate})
    db.table("bonus_settings").upsert(row, on_conflict="owner_id").execute()


def set_global_default(db: Client, owner_id: str, value: float, reason: Optional[str]) -> Decimal:
    """Changes the Global Default Bonus for weeks that get their first figures from now on. No snapshot is
    touched: existing weeks and individual overrides keep their values. Saving the current value does nothing."""
    new_value = money(value)
    if new_value < MIN_DEFAULT_BONUS:
        raise HTTPException(status_code=422, detail="The Default Bonus cannot be below Rs 100.")
    with _owner_lock(owner_id):
        old_value = global_default(db, owner_id)
        if new_value == old_value:
            return old_value
        # First pin every existing week to what it has now, so the new value cannot reach back to it.
        with_snapshots = {s["report_id"] for s in _snapshots(db, owner_id)}
        existing = [r["id"] for r in completed_reports(db, owner_id)]
        _freeze_week_defaults(db, owner_id, existing + sorted(with_snapshots), with_snapshots)

        _save_setting(db, owner_id, {"rm_default_bonus": _num(new_value)})
        audit(db, owner_id, "global_default_bonus_changed", details={
            "old": float(old_value), "new": float(new_value), "admin_id": owner_id,
            "reason": (reason or "").strip() or None,
        })
        return new_value


# --- the Bonus Approval rule -------------------------------------------------------------------------------------


@dataclass(frozen=True)
class Approvals:
    """What the chain needs to know about the Bonus Approval rule."""

    starts_on: Optional[str] = None  # None = the rule is off
    ticked: frozenset = frozenset()  # (report_id, user_id) with a saved approval
    exempt_since: Dict[str, str] = field(default_factory=dict)  # Bonus Exempt user_id -> from which date

    def applies(self, report: dict) -> bool:
        return bool(self.starts_on) and week_start_of(report) >= self.starts_on

    def approved(self, report: dict, user_id: str) -> bool:
        if (report["id"], user_id) not in self.ticked:
            return False
        since = self.exempt_since.get(user_id)
        # an exemption never reaches back into a week that had ended before it
        return not since or (report.get("period_end") or week_start_of(report))[:10] < since


def approval_starts_on(db: Client, owner_id: str) -> Optional[str]:
    rows = db.table("bonus_settings").select("*").eq("owner_id", owner_id).limit(1).execute().data or []
    value = rows[0].get("rm_approval_starts_on") if rows else None
    return str(value)[:10] if value else None


def load_approvals(db: Client, owner_id: str, starts_on: Optional[str]) -> Approvals:
    if not starts_on:
        return Approvals()
    ticked = fetch_all(
        lambda a, b: db.table("user_table_selections").select("report_id, user_id").eq("owner_id", owner_id)
        .order("id").range(a, b).execute()
    )
    return Approvals(starts_on, frozenset((t["report_id"], t["user_id"]) for t in ticked),
                     bonus_exempt_since(db, owner_id))


def current_approvals(db: Client, owner_id: str) -> Approvals:
    return load_approvals(db, owner_id, approval_starts_on(db, owner_id))


def sync_if_approval_rule(db: Client, owner_id: str) -> None:
    """After an action that can change who is approved."""
    if approval_starts_on(db, owner_id):
        safe_sync(db, owner_id)


def approval_rule_preview(db: Client, owner_id: str, starts_on: Optional[str]) -> ApprovalRulePreview:
    """Old versus new figures if the rule started on `starts_on`. Writes NOTHING."""
    starts_on = _check_starts_on(starts_on)
    snapshots = _snapshots(db, owner_id)
    defaults, frozen = _stored_defaults(snapshots), week_defaults(db, owner_id)
    master, ledger_from = master_amounts(db, owner_id), (active_master(db, owner_id) or {}).get("starts_on")
    chain = [(r, _calculated_rows(db, owner_id, r["id"])) for r in completed_reports(db, owner_id)]
    current = approval_starts_on(db, owner_id)
    new_rule = load_approvals(db, owner_id, starts_on)
    old = compute_chain(chain, master, defaults, ledger_from, frozen, load_approvals(db, owner_id, current))
    new = compute_chain(chain, master, defaults, ledger_from, frozen, new_rule)
    names = _names(db, owner_id)

    weeks = []
    for report, rows in chain:
        keys = [(report["id"], r["user_id"]) for r in rows]
        changed = [
            ApprovalUserChange(username=names.get(k[1], ""), old_closing=_opt_float(old[k].closing),
                               new_closing=_opt_float(new[k].closing))
            for k in keys if old[k].closing != new[k].closing
        ]
        under = new_rule.applies(report)
        if not under and not changed:
            continue

        def total(lines, attr):
            return float(sum((getattr(lines[k], attr) or Decimal(0) for k in keys), Decimal(0)))

        approved = sum(1 for k in keys if new_rule.approved(report, k[1])) if under else 0
        weeks.append(ApprovalWeekPreview(
            report_id=report["id"], week_label=week_label(report) or report.get("file_name") or "",
            under_rule=under, users=len(keys), approved=approved, not_approved=len(keys) - approved if under else 0,
            old_addition_total=total(old, "addition"), new_addition_total=total(new, "addition"),
            old_closing_total=total(old, "closing"), new_closing_total=total(new, "closing"),
            changed=sorted(changed, key=lambda c: c.username.casefold()),
        ))
    return ApprovalRulePreview(current_starts_on=current, starts_on=starts_on, weeks=weeks)


def set_approval_rule(db: Client, owner_id: str, starts_on: Optional[str]) -> Optional[str]:
    """Sets (or with None switches off) the week from which approval decides the surplus, and re-derives the ledger."""
    starts_on = _check_starts_on(starts_on)
    with _owner_lock(owner_id):
        old = approval_starts_on(db, owner_id)
        if old != starts_on:
            _save_setting(db, owner_id, {"rm_approval_starts_on": starts_on})
            audit(db, owner_id, "approval_rule_changed", details={"old": old, "new": starts_on, "admin_id": owner_id})
        sync(db, owner_id)
    return starts_on


# --- the ledger: pure chain ---------------------------------------------------------------------------------------------


@dataclass
class Line:
    report_id: str
    user_id: str
    period_start: Optional[str]
    period_end: Optional[str]
    opening: Optional[Decimal] = None
    opening_source: Optional[str] = None
    default_bonus: Decimal = DEFAULT_BONUS
    actual: Optional[Decimal] = None
    addition: Optional[Decimal] = None
    closing: Optional[Decimal] = None
    status: str = S_OK
    flags: List[str] = field(default_factory=list)


def week_start_of(report: dict) -> str:
    return report_sort_key(report)[0]


def compute_chain(
    chain: List[Tuple[dict, List[dict]]],
    master: Dict[str, Decimal],
    defaults: Dict[Tuple[str, str], Decimal],
    starts_on: Optional[str],
    week_default: Optional[Dict[str, Decimal]] = None,
    approvals: Optional["Approvals"] = None,
) -> Dict[Tuple[str, str], Line]:
    """Replays the calculated weeks oldest to newest.

    `chain`: (report, rows) in chronological order; each row has user_id, total_bonus (None = unknown) and
    calc_basis. `master`: user_id -> initial surplus. `defaults`: (report_id, user_id) -> a stored Default Bonus.
    `week_default`: report_id -> that week's Global Default, used where no value is stored for the user yet.
    `approvals`: the Bonus Approval rule; None = off.
    Pure: no I/O, so the same function drives the real sync and the Smart Date Correction preview.

    New users (client rule): when the ledger has a start date, the master covers the weeks BEFORE it. A user the
    master does not list who has no calculated week before that date either was registered after the master was
    made, has won nothing yet, and so opens at 0 (flagged `new_user_zero_opening`). A user who DID appear before the
    start date but is missing from the master is a real gap: still needs_master, never guessed. Usernames are matched
    exactly (see normalize_username) - similar names are different users."""
    seen_before_start = {
        row["user_id"] for report, rows in chain if starts_on and week_start_of(report) < starts_on for row in rows
    }
    last: Dict[str, Optional[Decimal]] = {}
    out: Dict[Tuple[str, str], Line] = {}
    for report, rows in chain:
        before_start = bool(starts_on and week_start_of(report) < starts_on)
        for row in sorted(rows, key=lambda r: r["user_id"]):
            uid = row["user_id"]
            line = Line(
                report_id=report["id"], user_id=uid, period_start=report.get("period_start"),
                period_end=report.get("period_end"),
                default_bonus=defaults.get((report["id"], uid), (week_default or {}).get(report["id"], DEFAULT_BONUS)),
            )
            if before_start:
                line.status = S_BEFORE_START
                actual = _opt_dec(row.get("total_bonus"))
                line.actual = None if actual is None else money(actual)
                out[(report["id"], uid)] = line
                continue
            if uid in last:
                line.opening, line.opening_source = last[uid], "previous_week"
            else:
                line.opening, line.opening_source = master.get(uid), "master"
                if line.opening is None and starts_on and uid not in seen_before_start:
                    line.opening = Decimal("0.00")
                    line.flags.append(FLAG_NEW_USER_ZERO_OPENING)
            actual = _opt_dec(row.get("total_bonus"))
            line.actual = None if actual is None else money(actual)
            if row.get("calc_basis") == "baseline":
                line.flags.append(FLAG_BASELINE_WEEK)

            approved = not (approvals and approvals.applies(report)) or approvals.approved(report, uid)
            if not approved:
                line.flags.append(FLAG_NOT_APPROVED)
            if line.opening is None:
                line.status = S_NEEDS_MASTER if line.opening_source == "master" else S_BLOCKED
            elif line.actual is None and approved:  # an unapproved week adds nothing, whatever the Actual Bonus
                line.status = S_NEEDS_ACTUAL
            else:
                figures = compute_week(line.opening, line.default_bonus, line.actual or 0, approved)
                line.addition, line.closing = figures.addition, figures.closing
                line.flags += figures.flags
            last[uid] = line.closing
            out[(report["id"], uid)] = line
    return out


# --- the ledger: reading / syncing ----------------------------------------------------------------------------------


def _snapshots(db: Client, owner_id: str, report_id: Optional[str] = None) -> List[dict]:
    def build(a, b):
        q = db.table("rm_weekly_surplus").select("*").eq("owner_id", owner_id)
        if report_id is not None:
            q = q.eq("report_id", report_id)
        return q.order("id").range(a, b).execute()

    return fetch_all(build)


def _calculated_rows(db: Client, owner_id: str, report_id: str) -> List[dict]:
    return fetch_all(
        lambda a, b: db.table("bonus_results").select("user_id, total_bonus, calc_basis")
        .eq("owner_id", owner_id).eq("report_id", report_id).eq("calculation_status", "calculated")
        .order("id").range(a, b).execute()
    )


def completed_reports(db: Client, owner_id: str) -> List[dict]:
    reports = [r for r in list_reports(db, owner_id) if r.get("status") == "completed"]
    reports.sort(key=report_sort_key)
    return reports


def _stored_defaults(snapshots: Iterable[dict]) -> Dict[Tuple[str, str], Decimal]:
    return {(s["report_id"], s["user_id"]): dec(s["default_bonus"]) for s in snapshots}


def _db_fields(line: Line) -> dict:
    return {
        "period_start": line.period_start, "period_end": line.period_end,
        "opening_surplus": _num(line.opening), "opening_source": line.opening_source,
        "actual_bonus": _num(line.actual), "surplus_addition": _num(line.addition),
        "closing_surplus": _num(line.closing), "status": line.status, "flags": list(line.flags),
    }


def _same(old: dict, new: dict) -> bool:
    for key, value in new.items():
        before = old.get(key)
        if key in ("opening_surplus", "actual_bonus", "surplus_addition", "closing_surplus"):
            if (before is None) != (value is None) or (before is not None and dec(before) != dec(value)):
                return False
        elif key == "flags":
            if list(before or []) != list(value or []):
                return False
        elif before != value:
            return False
    return True


@dataclass
class SyncResult:
    created: int = 0
    updated: int = 0
    unchanged: int = 0
    linked_master_entries: int = 0


def sync(db: Client, owner_id: str) -> SyncResult:
    """Brings every snapshot in line with the chain. Idempotent; writes only the rows that differ; never
    deletes a snapshot (a week that is merely reopened keeps its row and its edited Default Bonus)."""
    with _owner_lock(owner_id):
        result = SyncResult()
        result.linked_master_entries = _link_pending(db, owner_id)
        master_row = active_master(db, owner_id)
        starts_on = (master_row or {}).get("starts_on")
        existing = {(s["report_id"], s["user_id"]): s for s in _snapshots(db, owner_id)}
        reports = completed_reports(db, owner_id)
        chain = [(r, _calculated_rows(db, owner_id, r["id"])) for r in reports]
        frozen = _freeze_week_defaults(db, owner_id, [r["id"] for r in reports], {rid for rid, _uid in existing})
        lines = compute_chain(chain, master_amounts(db, owner_id), _stored_defaults(existing.values()), starts_on, frozen,
                              current_approvals(db, owner_id))

        now = ist_now().isoformat()
        inserts: List[dict] = []
        updates: List[dict] = []
        changes_by_report: Dict[str, List[dict]] = {}
        for key, line in lines.items():
            fields = _db_fields(line)
            old = existing.get(key)
            if old is None:
                inserts.append({"owner_id": owner_id, "report_id": line.report_id, "user_id": line.user_id,
                                "default_bonus": _num(line.default_bonus), "default_bonus_edited": False,
                                "submitted_at": now, "submitted_timezone": TIMEZONE_NAME, "updated_at": now, **fields})
                continue
            if _same(old, fields):
                result.unchanged += 1
                continue
            updates.append({**old, **fields, "updated_at": now})
            result.updated += 1
            changes_by_report.setdefault(line.report_id, []).append(
                {"user_id": line.user_id,
                 "old": {k: old.get(k) for k in fields if k not in ("period_start", "period_end", "flags")},
                 "new": {k: fields[k] for k in fields if k not in ("period_start", "period_end", "flags")}}
            )
        for chunk in chunked(updates, INSERT_CHUNK):
            db.table("rm_weekly_surplus").upsert(chunk, on_conflict="id").execute()
        for chunk in chunked(inserts, INSERT_CHUNK):
            db.table("rm_weekly_surplus").insert(chunk).execute()
        result.created = len(inserts)

        created_by_report: Dict[str, int] = {}
        for row in inserts:
            created_by_report[row["report_id"]] = created_by_report.get(row["report_id"], 0) + 1
        for report_id, n in created_by_report.items():
            audit(db, owner_id, "ledger_created", report_id=report_id, details={"users": n})
        for report_id, changes in changes_by_report.items():
            audit(db, owner_id, "ledger_recalculated", report_id=report_id, details={"changes": changes})
        return result


def needs_sync(db: Client, owner_id: str, report: dict) -> bool:
    """Cheap staleness test for ONE completed week: its snapshot rows must match its calculated users and dates."""
    if report.get("status") != "completed":
        return False
    calculated = {r["user_id"] for r in _calculated_rows(db, owner_id, report["id"])}
    snaps = _snapshots(db, owner_id, report["id"])
    if {s["user_id"] for s in snaps} != calculated:
        return True
    if any(s.get("period_start") != report.get("period_start") or s.get("period_end") != report.get("period_end")
           for s in snaps):
        return True
    rule = current_approvals(db, owner_id)  # repairs a ledger whose re-derive failed after an approval change
    return any(
        (FLAG_NOT_APPROVED in (s.get("flags") or []))
        != (rule.applies(report) and not rule.approved(report, s["user_id"]))
        for s in snaps if (s.get("status") or S_OK) != S_BEFORE_START
    )


def ensure_synced(db: Client, owner_id: str, report: dict) -> None:
    if needs_sync(db, owner_id, report):
        sync(db, owner_id)


def safe_sync(db: Client, owner_id: str) -> None:
    """For use after an action that already succeeded (a calculation): the ledger is derived data, so a failure
    here is logged and repaired by the next sync instead of failing the admin's action."""
    try:
        sync(db, owner_id)
    except Exception as exc:  # noqa: BLE001
        logger.warning("RM surplus sync failed (it will be repaired on the next sync): %s", safe_error(exc))


# --- default bonus ------------------------------------------------------------------------------------------------------------


def to_ledger_row(snap: dict, names: Dict[str, str]) -> LedgerRow:
    return LedgerRow(
        user_id=snap["user_id"], username=names.get(snap["user_id"], ""), report_id=snap["report_id"],
        period_start=snap.get("period_start"), period_end=snap.get("period_end"),
        opening_surplus=_opt_float(_opt_dec(snap.get("opening_surplus"))), opening_source=snap.get("opening_source"),
        default_bonus=float(dec(snap["default_bonus"])), default_bonus_edited=bool(snap.get("default_bonus_edited")),
        actual_bonus=_opt_float(_opt_dec(snap.get("actual_bonus"))),
        surplus_addition=_opt_float(_opt_dec(snap.get("surplus_addition"))),
        closing_surplus=_opt_float(_opt_dec(snap.get("closing_surplus"))), status=snap.get("status") or S_OK,
        flags=list(snap.get("flags") or []), submitted_at=to_ist_iso(snap.get("submitted_at")),
    )


def set_default_bonus(db: Client, owner_id: str, report: dict, user_id: str, value: float, reason: Optional[str]) -> LedgerRow:
    """Edits ONE user's Default Bonus for ONE week. Touches nothing but that snapshot (and, through the chain,
    this and later weeks' surplus of the same user): never Actual Bonus, never a bonus calculation."""
    if report.get("status") != "completed":
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="This week has not been calculated yet, so it has no RM figures to edit.",
            headers={"X-Error-Code": "rm_report_not_calculated"},
        )
    new_value = money(value)
    if new_value < MIN_DEFAULT_BONUS:  # the schema checks this too; this keeps every caller of the service safe
        raise HTTPException(status_code=422, detail="The Default Bonus cannot be below Rs 100.")
    if user_id in exempt_user_ids(db, owner_id):
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="This user is in the Exempted IDs list, so is not part of the RM Report.",
            headers={"X-Error-Code": "rm_user_exempt"},
        )
    with _owner_lock(owner_id):
        ensure_synced(db, owner_id, report)
        snap = next((s for s in _snapshots(db, owner_id, report["id"]) if s["user_id"] == user_id), None)
        if snap is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="This user has no RM figures in this week.")
        old_value = dec(snap["default_bonus"])
        db.table("rm_weekly_surplus").update(
            {"default_bonus": _num(new_value), "default_bonus_edited": True, "updated_at": ist_now().isoformat()}
        ).eq("owner_id", owner_id).eq("id", snap["id"]).execute()
        audit(db, owner_id, "default_bonus_edited", report_id=report["id"], user_id=user_id, details={
            "old": float(old_value), "new": float(new_value), "reason": (reason or "").strip() or None,
            "week": week_label(report) or None,
        })
        sync(db, owner_id)
        fresh = next(s for s in _snapshots(db, owner_id, report["id"]) if s["user_id"] == user_id)
        return to_ledger_row(fresh, _names(db, owner_id))


def reattach_to_report(db: Client, owner_id: str, old_report_id: str, new_report_id: str) -> None:
    """When a week's main report is deliberately replaced, its ledger snapshots (and so the edited Default
    Bonus of each user) move with the week; the next calculation re-derives the figures."""
    db.table("rm_weekly_surplus").update({"report_id": new_report_id}).eq("owner_id", owner_id).eq(
        "report_id", old_report_id).execute()
    db.table("rm_week_defaults").update({"report_id": new_report_id}).eq("owner_id", owner_id).eq(
        "report_id", old_report_id).execute()
    audit(db, owner_id, "ledger_reattached", report_id=new_report_id, details={"from_report_id": old_report_id})


def ledger_summary(db: Client, owner_id: str, report: dict) -> LedgerSummary:
    completed = report.get("status") == "completed"  # a week that is not calculated has no RM figures to show
    ensure_synced(db, owner_id, report)
    names = _names(db, owner_id)
    exempt = exempt_user_ids(db, owner_id)
    rows = [to_ledger_row(s, names) for s in (_snapshots(db, owner_id, report["id"]) if completed else [])
            if s["user_id"] not in exempt]
    rows.sort(key=lambda r: (r.username.casefold(), r.user_id))
    return LedgerSummary(
        report_id=report["id"], period_start=report.get("period_start"), period_end=report.get("period_end"),
        master_imported=active_master(db, owner_id) is not None, rows=rows,
        ok_count=sum(1 for r in rows if r.status == S_OK), review_count=sum(1 for r in rows if r.status not in NO_REVIEW),
        default_total=round(sum(r.default_bonus for r in rows), 2),
        closing_total=round(sum(r.closing_surplus for r in rows if r.closing_surplus is not None), 2),
    )


def snapshots_by_user(db: Client, owner_id: str, report_id: str) -> Dict[str, dict]:
    return {s["user_id"]: s for s in _snapshots(db, owner_id, report_id)}


# --- master status ---------------------------------------------------------------------------------------------------------


def master_status(db: Client, owner_id: str) -> MasterStatus:
    imp = active_master(db, owner_id)
    entries = _entry_rows(db, owner_id)
    names = _names(db, owner_id)
    reports = {r["id"]: r for r in list_reports(db, owner_id)}
    first: Dict[str, Tuple[Tuple[str, str], str, str]] = {}
    count: Dict[str, int] = {}
    exempt = exempt_user_ids(db, owner_id)
    for s in _snapshots(db, owner_id):
        if (s.get("status") or S_OK) in NO_REVIEW or s["user_id"] in exempt:
            continue
        report = reports.get(s["report_id"])
        if report is None:
            continue
        uid = s["user_id"]
        count[uid] = count.get(uid, 0) + 1
        key = report_sort_key(report)
        if uid not in first or key < first[uid][0]:
            first[uid] = (key, s["status"], week_label(report) or report.get("file_name") or "")
    unresolved = [
        UnresolvedUser(user_id=uid, username=names.get(uid, ""), reason=reason, first_week=label or None,
                       weeks_affected=count[uid])
        for uid, (_k, reason, label) in first.items()
    ]
    unresolved.sort(key=lambda u: (u.username.casefold(), u.user_id))
    pending = [
        PendingMasterEntry(username=e.get("source_username") or "", amount=float(e["amount"]), source_page=e.get("source_page"))
        for e in entries if e.get("user_id") is None
    ]
    pending.sort(key=lambda p: p.username.casefold())
    return MasterStatus(
        imported=imp is not None, import_info=to_master_info(imp, with_skipped=True) if imp else None,
        entry_count=sum(1 for e in entries if e.get("user_id")),
        manual_count=sum(1 for e in entries if e.get("user_id") and e.get("source") == "manual"),
        pending_unmatched=pending, unresolved=unresolved,
    )


# --- Smart Date Correction: what would happen to the ledger ------------------------------------------------------------------


def preview_correction_impact(
    db: Client,
    owner_id: str,
    current_reports: List[dict],
    new_reports: List[dict],
    simulated_total_bonus: Dict[str, Dict[str, Optional[float]]],
) -> List[RmSurplusChange]:
    """Old vs new surplus per user and week if the dates were changed. Writes NOTHING: both sides are computed
    in memory with the same chain the real sync uses. `simulated_total_bonus`: report_id -> user_id -> the T.B
    the recalculation would produce (only for the weeks the correction recalculates)."""
    existing = _snapshots(db, owner_id)
    defaults = _stored_defaults(existing)
    master = master_amounts(db, owner_id)
    starts_on = (active_master(db, owner_id) or {}).get("starts_on")
    stored: Dict[str, List[dict]] = {}

    def stored_rows(report: dict) -> List[dict]:
        if report["id"] not in stored:
            stored[report["id"]] = _calculated_rows(db, owner_id, report["id"])
        return stored[report["id"]]

    def chain_of(reports: List[dict], simulated: bool) -> List[Tuple[dict, List[dict]]]:
        out = []
        for r in sorted((x for x in reports if x.get("status") == "completed"), key=report_sort_key):
            if simulated and r["id"] in simulated_total_bonus:
                base = {x["user_id"]: x for x in stored_rows(r)}
                rows = [{"user_id": uid, "total_bonus": tb, "calc_basis": (base.get(uid) or {}).get("calc_basis")}
                        for uid, tb in simulated_total_bonus[r["id"]].items()]
            else:
                rows = stored_rows(r)
            out.append((r, rows))
        return out

    frozen = week_defaults(db, owner_id)
    rule = current_approvals(db, owner_id)
    old = compute_chain(chain_of(current_reports, False), master, defaults, starts_on, frozen, rule)
    new = compute_chain(chain_of(new_reports, True), master, defaults, starts_on, frozen, rule)
    names = _names(db, owner_id)
    labels = {r["id"]: (week_label(r) or r.get("file_name") or "") for r in new_reports}
    changes: List[RmSurplusChange] = []
    for key in sorted(set(old) | set(new), key=lambda k: (labels.get(k[0], ""), k[1])):
        o, n = old.get(key), new.get(key)

        def fig(line: Optional[Line], attr: str) -> Optional[float]:
            return None if line is None else _opt_float(getattr(line, attr))

        same = all(fig(o, a) == fig(n, a) for a in ("opening", "addition", "closing"))
        if same and (o is None) == (n is None):
            continue
        changes.append(
            RmSurplusChange(
                report_id=key[0], week_label=labels.get(key[0], ""), user_id=key[1], user_name=names.get(key[1], ""),
                old_opening=fig(o, "opening"), new_opening=fig(n, "opening"), old_addition=fig(o, "addition"),
                new_addition=fig(n, "addition"), old_closing=fig(o, "closing"), new_closing=fig(n, "closing"),
            )
        )
    return changes
