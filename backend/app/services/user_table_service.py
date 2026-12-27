"""
The User-wise Report Table of one weekly report (columns as in RM REPORT.pdf).

Exempted IDs (rm_exemption_service) are left out, so totals and the CSV leave them out too.

Nothing here writes or feeds back into the bonus engine. It takes the rows the Results screen already shows for
this report (same annotate_* post-processing, same owner scoping) and lays them out as a table, next to the
week's RM ledger snapshot (rm_weekly_surplus). Opening the table can bring a stale ledger up to date (derived,
idempotent) but never changes a bonus figure.

Column -> source (only what the app defines; nothing is guessed)
-----------------------------------------------------------------
Username          the user's name in this report
Client Activity   NOT DEFINED in the app            -> left blank
Surplus Bonus     the Closing Surplus of the RM running surplus ledger (null + a status when it cannot be computed,
                  never 0). The per-week SURPLUS PDF (Carry Forward Bonus) is still returned as carry_forward_bonus.
Weekly P/L        this week's win/loss (weekly_change, i.e. current total - previous total)
Actual Bonus      the week's existing bonus result (T.B = own L.B + total R.B), read as stored
Default Bonus     the week's snapshot: 100 unless the admin edited it for this user and week
Checkbox          the admin's saved tick-mark for this user in THIS report (user_table_selections); only a
                  tick-mark - never a payment/transfer status. "Yes" in the export when ticked, else blank
Transferred Bonus coins the admin recorded as actually transferred (LR ledger); null = not recorded

Opening Surplus, Surplus Addition and Closing Surplus are returned per row as the breakdown of the Surplus Bonus.
"""

from typing import List, Optional

from supabase import Client

from app.schemas.user_table import UserTable, UserTableColumn, UserTableRow, UserTableTotals
from app.services import carry_forward_service, rm_exemption_service, rm_surplus_service
from app.services import user_table_selection_service as selection
from app.services.backup_service import _csv, _text
from app.services.carry_forward_service import annotate_carry_forward
from app.services.lr_service import annotate_lr
from app.services.referral_service import annotate_results
from app.services.reports_service import get_bonus_results_for_report, to_bonus_result
from app.services.users_service import week_label

_UNDEFINED = "Not defined in the app yet - left blank instead of guessing."

COLUMNS: List[UserTableColumn] = [
    UserTableColumn(key="username", label="Username", available=True, source="User name in this report"),
    UserTableColumn(key="client_activity", label="Client Activity", available=False, source=_UNDEFINED),
    UserTableColumn(
        key="surplus_bonus", label="Surplus Bonus", available=True,
        source="Closing Surplus of the RM running surplus ledger (opening + MAX(default - actual, 0))",
    ),
    UserTableColumn(key="weekly_pl", label="Weekly P/L", available=True, source="This week's win/loss"),
    UserTableColumn(key="actual_bonus", label="Actual Bonus", available=True, source="This week's existing bonus result (T.B)"),
    UserTableColumn(
        key="default_bonus", label="Default Bonus", available=True,
        source="This week's Default Bonus (100 unless edited for this user and week)",
    ),
    UserTableColumn(key="checkbox", label="Checkbox", available=True, source="Your bonus approval for this week (not a payment status)"),
    UserTableColumn(
        key="transferred_bonus", label="Transferred Bonus", available=True,
        source="Coins recorded as transferred for this week (blank = not recorded)",
    ),
]


def _f(value) -> Optional[float]:
    return None if value is None else float(value)


def build_user_table(db: Client, owner_id: str, report: dict) -> UserTable:
    report_id = report["id"]
    rm_surplus_service.ensure_synced(db, owner_id, report)  # derived + idempotent; never touches a bonus figure
    snaps = rm_surplus_service.snapshots_by_user(db, owner_id, report_id) if report.get("status") == "completed" else {}
    results = [to_bonus_result(raw) for raw in get_bonus_results_for_report(db, owner_id, report_id)]
    results = annotate_lr(db, owner_id, report_id, annotate_results(db, owner_id, report_id, results))
    results = annotate_carry_forward(db, owner_id, report_id, results)  # display only, as on Results

    exempt = rm_exemption_service.exempt_user_ids(db, owner_id)  # not shown here; their data is untouched
    rows = []
    for r in results:
        if r.user_id in exempt:
            continue
        snap = snaps.get(r.user_id)
        rows.append(
            UserTableRow(
                user_id=r.user_id,
                username=r.user_name,
                client_id=r.client_id,
                level=r.level,
                surplus_bonus=_f(snap.get("closing_surplus")) if snap else None,
                surplus_status=(snap.get("status") or "ok") if snap else "not_calculated",
                opening_surplus=_f(snap.get("opening_surplus")) if snap else None,
                surplus_addition=_f(snap.get("surplus_addition")) if snap else None,
                closing_surplus=_f(snap.get("closing_surplus")) if snap else None,
                ledger_flags=list(snap.get("flags") or []) if snap else [],
                weekly_pl=r.weekly_change,
                actual_bonus=_f(snap.get("actual_bonus")) if snap else None,
                default_bonus=_f(snap.get("default_bonus")) if snap else None,
                default_bonus_edited=bool(snap.get("default_bonus_edited")) if snap else False,
                carry_forward_bonus=r.carry_forward_bonus_amount,
                carry_forward_status=r.carry_forward_bonus_status,
                transferred_bonus=r.actual_transferred,
            )
        )
    rows.sort(key=lambda row: (row.username.casefold(), row.user_id))

    def total(values):
        present = [v for v in values if v is not None]
        return round(sum(present), 2), len(present)

    surplus, surplus_n = total(r.surplus_bonus for r in rows)
    pl, pl_n = total(r.weekly_pl for r in rows)
    sent, sent_n = total(r.transferred_bonus for r in rows)
    actual, actual_n = total(r.actual_bonus for r in rows)
    default, default_n = total(r.default_bonus for r in rows)
    active = carry_forward_service.active_import(db, owner_id, report_id)
    return UserTable(
        report_id=report_id,
        week_label=week_label(report) or None,
        period_start=report.get("period_start"),
        period_end=report.get("period_end"),
        file_name=report.get("file_name") or "",
        status=report.get("status") or "",
        carry_forward_file_name=active["file_name"] if active else None,
        master_imported=rm_surplus_service.active_master(db, owner_id) is not None,
        approval_rule_applies=rm_surplus_service.current_approvals(db, owner_id).applies(report),
        ledger_review_count=sum(1 for r in rows if r.surplus_status not in ("ok", "not_calculated", "before_start")),
        columns=COLUMNS,
        rows=rows,
        selected_user_ids=selection.get_selected(db, owner_id, report_id, {r.user_id for r in rows}),
        totals=UserTableTotals(
            users=len(rows), surplus_total=surplus, surplus_count=surplus_n, weekly_pl_total=pl,
            weekly_pl_count=pl_n, actual_total=actual, actual_count=actual_n, default_total=default,
            default_count=default_n, transferred_total=sent, transferred_count=sent_n,
        ),
    )


EXTRA_CSV_HEADER = ["Opening Surplus", "Surplus Addition", "Closing Surplus", "Ledger Status", "Carry Forward Bonus (SURPLUS PDF)"]


def user_table_csv(table: UserTable) -> str:
    """The eight RM REPORT columns, in the same order, for the whole report, then the surplus breakdown and the
    legacy per-week Carry Forward value. Missing stays blank (never 0)."""

    def blank(value):
        return "" if value is None else value

    ticked = set(table.selected_user_ids)
    return _csv(
        [c.label for c in COLUMNS] + EXTRA_CSV_HEADER,
        [
            [
                _text(r.username), "", blank(r.surplus_bonus), blank(r.weekly_pl), blank(r.actual_bonus),
                blank(r.default_bonus), "Yes" if r.user_id in ticked else "", blank(r.transferred_bonus),
                blank(r.opening_surplus), blank(r.surplus_addition), blank(r.closing_surplus), r.surplus_status,
                blank(r.carry_forward_bonus),
            ]
            for r in table.rows
        ],
    )
