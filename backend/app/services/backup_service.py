"""
CSV exports and JSON backup/restore for one admin's data.

Everything is scoped by `owner_id`. Restore NEVER trusts the file for
ownership: every row is stamped with the caller's id, only whitelisted
columns are written, and a row whose id already exists under another
account is refused (so a crafted file cannot overwrite someone else's data).
Restore is a merge (upsert by id): it adds missing rows and brings existing
ones back to the backed-up values; it never deletes anything.
"""

import csv
import io
import logging
from datetime import datetime, timezone
from typing import Dict, List, Tuple

from fastapi import HTTPException, status
from supabase import Client

from app.services import referral_service
from app.services.reports_service import chunked, fetch_all, is_valid_uuid, safe_error

logger = logging.getLogger("numberspeaks")

BACKUP_VERSION = 1

# Restore order matters (foreign keys): parents before children.
COLUMNS: Dict[str, Tuple[str, ...]] = {
    "users": ("id", "name", "client_id", "level", "whatsapp_number", "is_active", "created_at"),
    "reports": (
        "id", "file_name", "file_path", "status", "uploaded_at", "period_start", "period_end",
        "user_count", "payable_user_count", "total_payable", "calculated_at", "file_hash",
    ),
    "bonus_results": (
        "id", "report_id", "user_id", "casino_pts", "sport_pts", "third_party_pts", "profit_loss", "ptype",
        "bonus_amount", "calculation_status", "created_at", "personal_rate_used", "personal_adjustment",
        "referral_adjustment", "previous_balance", "final_balance", "payable_bonus", "carry_forward_balance",
        "calculated_at", "whatsapp_send_status", "whatsapp_send_error", "whatsapp_sent_at",
        # weekly difference (cumulative totals) and the bonus-sheet figures
        "previous_report_total", "current_report_total", "weekly_change", "bonus_basis",
        "source_own_lb", "source_total_rb", "source_total_bonus", "import_flags",
        "own_lb", "total_rb", "total_bonus", "calc_flags", "calc_basis", "previous_report_id",
    ),
    "referrers": ("id", "user_id", "display_name", "notes", "default_rate", "is_active", "created_at"),
    "referral_links": (
        "id", "referrer_user_id", "referred_user_id", "rate", "note", "effective_from", "ended_from", "created_at",
    ),
    "referral_entries": (
        "id", "report_id", "referrer_user_id", "referred_user_id", "rate", "manual_amount", "note",
        "amount", "adjustment", "calculated_at", "created_at", "source_rb", "source_referred_pl", "rb_coins", "link_id",
    ),
    # Append-only audit rows and the LR ledger (parents first: ledger before its history).
    "calculation_history": (
        "id", "run_id", "report_id", "bonus_result_id", "user_id", "profit_loss", "previous_report_total",
        "weekly_change", "personal_rate", "personal_adjustment", "referral_adjustment", "previous_balance",
        "final_balance", "payable_bonus", "carry_forward_balance", "own_lb", "total_rb", "total_bonus",
        "calculated_at", "calc_basis",
    ),
    "lr_bonus_ledger": (
        "id", "report_id", "user_id", "previous_lr_bonus", "previous_lr_source", "total_bonus", "lr_surplus",
        "actual_transferred", "transferred_updated_at", "note", "created_at", "updated_at",
    ),
    "lr_bonus_history": (
        "id", "ledger_id", "report_id", "user_id", "event", "previous_lr_bonus", "total_bonus", "lr_surplus",
        "actual_transferred", "created_at",
    ),
    # Carry Forward Bonus (SURPLUS PDF): every version with its source file info, then the imported
    # amounts. Parent (imports) before child (entries). Display/history data only.
    "carry_forward_imports": (
        "id", "report_id", "version", "status", "period_start", "period_end", "file_name", "file_hash", "content_hash", "file_path",
        "pages_processed", "parsed_count", "matched_count", "skipped_count", "total_amount", "skipped_rows",
        "submitted_at", "submitted_timezone", "replaces_import_id", "replace_reason", "superseded_at", "created_at",
    ),
    "carry_forward_entries": (
        "id", "report_id", "import_id", "user_id", "carry_forward_bonus_amount", "source_username", "source_page",
        "created_at",
    ),
    # Every change of a week's dates (append-only audit).
    # The ticked users of each week's User Table (a saved tick-mark only).
    "user_table_selections": ("id", "report_id", "user_id", "created_at"),
    # Smart Date Correction: the log, the per-user before/after, and the transfer adjustments (history).
    "report_date_corrections": (
        "id", "report_id", "old_period_start", "old_period_end", "new_period_start", "new_period_end",
        "order_changed", "referral_changes", "affected_reports", "first_report_mode", "status", "error",
        "created_at", "created_timezone",
    ),
    "report_date_correction_lines": (
        "id", "correction_id", "report_id", "user_id", "old_weekly_change", "new_weekly_change",
        "old_previous_balance", "new_previous_balance", "old_referral_adjustment", "new_referral_adjustment",
        "old_payable_bonus", "new_payable_bonus", "old_total_bonus", "new_total_bonus",
    ),
    "date_correction_adjustments": (
        "id", "correction_id", "report_id", "user_id", "actual_transferred", "old_total_bonus", "new_total_bonus",
        "adjustment_required", "created_at",
    ),
    "report_period_edits": (
        "id", "report_id", "old_period_start", "old_period_end", "new_period_start", "new_period_end",
        "changed_at", "changed_timezone",
    ),
    # RM Report: the master SURPLUS (import record + each user's initial surplus), the running surplus ledger
    # (one snapshot per user per week), its append-only audit log and the Transferable Bonus PDF records.
    # Parents first. None of it is part of any payable figure.
    "rm_master_surplus_imports": (
        "id", "status", "starts_on", "file_name", "file_hash", "content_hash", "file_path", "pages_processed",
        "parsed_count", "matched_count", "unmatched_count", "skipped_count", "total_amount", "skipped_rows",
        "submitted_at", "submitted_timezone", "created_at",
    ),
    "rm_master_surplus_entries": (
        "id", "import_id", "user_id", "source_username", "normalized_username", "source_page", "status", "source",
        "amount", "pdf_amount", "note", "created_at", "updated_at",
    ),
    "rm_exemptions": ("id", "user_id", "exemption_type", "reason", "bonus_exempt_since", "created_at", "updated_at"),
    "rm_week_defaults": ("id", "report_id", "default_bonus", "created_at"),
    "rm_weekly_surplus": (
        "id", "report_id", "user_id", "period_start", "period_end", "opening_surplus", "opening_source",
        "default_bonus", "default_bonus_edited", "actual_bonus", "surplus_addition", "closing_surplus", "status",
        "flags", "submitted_at", "submitted_timezone", "updated_at",
    ),
    "rm_audit_log": ("id", "event", "report_id", "user_id", "details", "created_at", "created_timezone"),
    "rm_transferable_exports": (
        "id", "report_id", "export_number", "period_start", "period_end", "week_label", "file_name", "file_path",
        "content_hash", "user_count", "total_amount", "lines", "regenerated_count", "generated_at",
        "generated_timezone",
    ),
}
APPEND_ONLY_TABLES = {"rm_audit_log"}
SETTINGS_COLUMNS = ("personal_rate", "referral_rate", "whatsapp_template")
MAX_RESTORE_ROWS = 200_000


def _all(db: Client, table: str, owner_id: str) -> List[dict]:
    return fetch_all(
        lambda a, b: db.table(table).select("*").eq("owner_id", owner_id).order("id").range(a, b).execute()
    )


def build_backup(db: Client, owner_id: str) -> dict:
    data = {t: [{c: r.get(c) for c in cols} for r in _all(db, t, owner_id)] for t, cols in COLUMNS.items()}
    settings = db.table("bonus_settings").select("*").eq("owner_id", owner_id).limit(1).execute().data
    return {
        "app": "numberspeaks",
        "version": BACKUP_VERSION,
        "exported_at": datetime.now(timezone.utc).isoformat(),
        "tables": data,
        "settings": {c: settings[0].get(c) for c in (*SETTINGS_COLUMNS, "rm_default_bonus", "rm_approval_starts_on")} if settings else None,
    }


def restore_backup(db: Client, owner_id: str, backup: dict) -> Dict[str, int]:
    if backup.get("app") != "numberspeaks" or not isinstance(backup.get("tables"), dict):
        raise HTTPException(status_code=422, detail="This is not a Numberspeaks backup file.")
    if backup.get("version") != BACKUP_VERSION:
        raise HTTPException(status_code=422, detail=f"Unsupported backup version {backup.get('version')!r}.")
    tables = backup["tables"]
    if sum(len(v) for v in tables.values() if isinstance(v, list)) > MAX_RESTORE_ROWS:
        raise HTTPException(status_code=413, detail="Backup file is too large.")

    # --- validate everything first: nothing is written if the file is bad ----
    prepared: Dict[str, List[dict]] = {}
    for table, cols in COLUMNS.items():
        rows = tables.get(table, [])
        if not isinstance(rows, list):
            raise HTTPException(status_code=422, detail=f"'{table}' must be a list.")
        clean = []
        for row in rows:
            if not isinstance(row, dict) or not is_valid_uuid(row.get("id")):
                raise HTTPException(status_code=422, detail=f"A '{table}' row has a missing or invalid id.")
            item = {c: row[c] for c in cols if c in row}
            item["owner_id"] = owner_id
            clean.append(item)
        prepared[table] = clean

    for table, rows in prepared.items():
        ids = [r["id"] for r in rows]
        for chunk in chunked(ids, 200):
            found = db.table(table).select("id, owner_id").in_("id", chunk).execute().data or []
            if any(f.get("owner_id") not in (owner_id, None) for f in found):
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail=f"The backup contains {table} that belong to another account. Nothing was restored.",
                )

    restored: Dict[str, int] = {}
    for table, rows in prepared.items():
        count = 0
        # An append-only table is only ever added to: a row that already exists is left exactly as it is
        # (the database refuses to update it), so restoring a backup can never rewrite the audit trail.
        keep_existing = table in APPEND_ONLY_TABLES
        for chunk in chunked(rows, 200):
            try:
                db.table(table).upsert(chunk, on_conflict="id", ignore_duplicates=keep_existing).execute()
                count += len(chunk)
            except Exception as exc:  # noqa: BLE001
                logger.warning("Bulk restore of %s failed (%s); retrying row by row", table, safe_error(exc))
                for row in chunk:
                    try:
                        db.table(table).upsert(row, on_conflict="id", ignore_duplicates=keep_existing).execute()
                        count += 1
                    except Exception as row_exc:  # noqa: BLE001
                        logger.warning("Skipped one %s row: %s", table, safe_error(row_exc))
        restored[table] = count

    settings = backup.get("settings")
    if isinstance(settings, dict):
        item = {c: settings[c] for c in SETTINGS_COLUMNS if c in settings}
        item["owner_id"] = owner_id
        db.table("bonus_settings").upsert(item, on_conflict="owner_id").execute()
        restored["settings"] = 1
        # The Global Default Bonus goes through its own service: validated, audited, existing weeks pinned.
        default = settings.get("rm_default_bonus")
        if isinstance(default, (int, float)) and 100 <= default <= 10_000_000:
            from app.services import rm_surplus_service

            rm_surplus_service.set_global_default(db, owner_id, default, "restored from backup")
        if settings.get("rm_approval_starts_on"):
            from app.services import rm_surplus_service

            rm_surplus_service.set_approval_rule(db, owner_id, settings["rm_approval_starts_on"])
    return restored


# --- CSV ---------------------------------------------------------------------


def _text(value) -> str:
    """Names/notes are admin- or PDF-supplied: neutralise spreadsheet formulas."""
    text = "" if value is None else str(value)
    return "'" + text if text[:1] in ("=", "+", "-", "@", "\t", "\r") else text


def _csv(header: List[str], rows: List[list]) -> str:
    out = io.StringIO()
    writer = csv.writer(out)
    writer.writerow(header)
    writer.writerows(rows)
    return out.getvalue()


def users_csv(db: Client, owner_id: str) -> str:
    from app.services.users_service import list_users, previous_balances

    users = list_users(db, owner_id)
    balances = previous_balances(db, owner_id)
    return _csv(
        ["user_id", "name", "level", "whatsapp_number", "carried_balance", "client_id"],
        [
            [
                u["id"], _text(u.get("name")), _text(u.get("level")), _text(u.get("whatsapp_number")),
                balances.get(u["id"], ""), _text(u.get("client_id")),
            ]
            for u in users
        ],
    )


def referrals_csv(db: Client, owner_id: str) -> str:
    rows = []
    for e in referral_service.ledger(db, owner_id):
        rows.append(
            [
                e.period_start or "", e.period_end or "", e.referrer_user_id, _text(e.referrer_name),
                e.referred_user_id, _text(e.referred_name), e.amount if e.amount is not None else "",
                e.amount_source, e.rate, e.adjustment if e.adjustment is not None else "", _text(e.note),
                # appended: the whole-coin R.B and the sheet's own printed values
                e.rb_coins if e.rb_coins is not None else "", e.source_rb if e.source_rb is not None else "",
                e.source_referred_pl if e.source_referred_pl is not None else "",
            ]
        )
    return _csv(
        ["period_start", "period_end", "referrer_id", "referrer_name", "referred_id", "referred_name",
         "profit_loss", "amount_source", "rate", "adjustment", "note", "rb_coins", "sheet_rb", "sheet_referred_pl"],
        rows,
    )


def rm_master_surplus_csv(db: Client, owner_id: str) -> str:
    """The master SURPLUS as the app holds it: each user's initial surplus, and the PDF rows still waiting for a user."""
    from app.services import rm_surplus_service

    names = rm_surplus_service._names(db, owner_id)  # noqa: SLF001
    rows = []
    for e in sorted(rm_surplus_service._entry_rows(db, owner_id),  # noqa: SLF001
                    key=lambda e: ((names.get(e.get("user_id")) or e.get("source_username") or "").casefold(), e["id"])):
        rows.append(
            [
                e.get("user_id") or "", _text(names.get(e.get("user_id")) or e.get("source_username")), e["amount"],
                e.get("source") or "", "" if e.get("pdf_amount") is None else e["pdf_amount"],
                "matched" if e.get("user_id") else "pending_unmatched", _text(e.get("note")),
            ]
        )
    return _csv(["user_id", "username", "initial_surplus", "source", "pdf_amount", "status", "note"], rows)


def report_csv(db: Client, owner_id: str, report_id: str) -> str:
    from app.services.carry_forward_service import annotate_carry_forward
    from app.services.lr_service import annotate_lr
    from app.services.referral_service import annotate_results
    from app.services.reports_service import get_bonus_results_for_report, to_bonus_result

    results = [to_bonus_result(raw) for raw in get_bonus_results_for_report(db, owner_id, report_id)]
    results = annotate_lr(db, owner_id, report_id, annotate_results(db, owner_id, report_id, results))
    results = annotate_carry_forward(db, owner_id, report_id, results)
    from app.services import rm_surplus_service

    rm = rm_surplus_service.snapshots_by_user(db, owner_id, report_id)  # RM ledger: read-only, appended columns only

    def blank(value):
        return "" if value is None else value

    rows = []
    for r in results:
        referrals = "; ".join(
            f"{line.referred_client_id or line.referred_name}:{blank(line.rb)}" for line in r.referral_lines
        )
        rows.append(
            [
                r.user_id, _text(r.user_name), _text(r.level), _text(r.whatsapp_number), r.profit_loss,
                r.personal_adjustment, r.referral_adjustment, r.previous_balance, r.final_balance,
                r.payable_bonus, r.carry_forward_balance,
                # appended (existing columns above keep their positions)
                _text(r.client_id), blank(r.previous_report_total), blank(r.current_report_total),
                blank(r.weekly_change), blank(r.bonus_basis), blank(r.personal_rate_used),
                blank(r.own_lb), _text(referrals), blank(r.total_rb), blank(r.total_bonus),
                blank(r.source_own_lb), blank(r.source_total_rb), blank(r.source_total_bonus),
                blank(r.previous_lr_bonus), _text(r.previous_lr_source), blank(r.lr_surplus),
                blank(r.actual_transferred), _text(" | ".join([*r.import_flags, *r.calc_flags])),
                # appended: Carry Forward Bonus (SURPLUS PDF) - imported, never part of the payable figures
                blank(r.carry_forward_bonus_amount), r.carry_forward_bonus_status,
                blank(r.carry_forward_bonus_version), _text(r.carry_forward_bonus_source_file),
                blank(r.carry_forward_bonus_submitted_at),
                # appended: RM running surplus ledger (separate from every payable figure above)
                blank((rm.get(r.user_id) or {}).get("opening_surplus")), blank((rm.get(r.user_id) or {}).get("default_bonus")),
                blank((rm.get(r.user_id) or {}).get("actual_bonus")), blank((rm.get(r.user_id) or {}).get("surplus_addition")),
                blank((rm.get(r.user_id) or {}).get("closing_surplus")), (rm.get(r.user_id) or {}).get("status", ""),
            ]
        )
    return _csv(
        ["user_id", "name", "level", "whatsapp_number", "profit_loss", "personal_adjustment",
         "referral_adjustment", "previous_balance", "final_balance", "payable_bonus", "carry_forward_balance",
         "client_id", "previous_report_total", "current_report_total", "weekly_change", "bonus_basis",
         "personal_rate_used", "own_lb", "referral_rb", "total_rb", "total_bonus", "sheet_own_lb",
         "sheet_total_rb", "sheet_total_bonus", "previous_lr_bonus", "previous_lr_source", "lr_surplus",
         "actual_transferred", "flags", "carry_forward_bonus_amount", "carry_forward_bonus_status",
         "carry_forward_bonus_version", "carry_forward_bonus_source_file", "carry_forward_bonus_submitted_at",
         "rm_opening_surplus", "rm_default_bonus", "rm_actual_bonus", "rm_surplus_addition", "rm_closing_surplus",
         "rm_ledger_status"],
        rows,
    )
