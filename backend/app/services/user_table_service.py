"""
The User-wise Report Table of one weekly report (columns as in RM REPORT.pdf).

Read-only. Nothing here writes, recalculates or feeds back into the bonus engine: it takes the rows the
Results screen already shows for this report (same annotate_* post-processing, same owner scoping) and lays
them out as a table.

Column -> source (only what the app already defines; nothing is guessed)
-----------------------------------------------------------------------
Username          the user's name in this report
Client Activity   NOT DEFINED in the app            -> left blank
Surplus Bonus     Carry Forward Bonus from the SURPLUS PDF linked to this week (never 0 when missing)
Weekly P/L        this week's win/loss (weekly_change, i.e. current total - previous total)
Actual Bonus      NOT DEFINED in the app            -> left blank
Default Bonus     NOT DEFINED in the app            -> left blank
Checkbox          the admin's saved tick-mark for this user in THIS report (user_table_selections); only a
                  tick-mark - never a payment/transfer status. "Yes" in the export when ticked, else blank
Transferred Bonus coins the admin recorded as actually transferred (LR ledger); null = not recorded

The three undefined columns are kept so the layout matches RM REPORT.pdf; they are filled once the business
rule for them is decided, not before.
"""

from typing import List

from supabase import Client

from app.schemas.user_table import UserTable, UserTableColumn, UserTableRow, UserTableTotals
from app.services import carry_forward_service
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
        source="Carry Forward Bonus from the SURPLUS PDF linked to this week",
    ),
    UserTableColumn(key="weekly_pl", label="Weekly P/L", available=True, source="This week's win/loss"),
    UserTableColumn(key="actual_bonus", label="Actual Bonus", available=False, source=_UNDEFINED),
    UserTableColumn(key="default_bonus", label="Default Bonus", available=False, source=_UNDEFINED),
    UserTableColumn(key="checkbox", label="Checkbox", available=True, source="Your saved tick-mark for this week (not a payment status)"),
    UserTableColumn(
        key="transferred_bonus", label="Transferred Bonus", available=True,
        source="Coins recorded as transferred for this week (blank = not recorded)",
    ),
]


def build_user_table(db: Client, owner_id: str, report: dict) -> UserTable:
    report_id = report["id"]
    results = [to_bonus_result(raw) for raw in get_bonus_results_for_report(db, owner_id, report_id)]
    results = annotate_lr(db, owner_id, report_id, annotate_results(db, owner_id, report_id, results))
    results = annotate_carry_forward(db, owner_id, report_id, results)  # display only, as on Results

    rows = [
        UserTableRow(
            user_id=r.user_id,
            username=r.user_name,
            client_id=r.client_id,
            level=r.level,
            surplus_bonus=r.carry_forward_bonus_amount,
            surplus_status=r.carry_forward_bonus_status,
            weekly_pl=r.weekly_change,
            transferred_bonus=r.actual_transferred,
        )
        for r in results
    ]
    rows.sort(key=lambda row: (row.username.casefold(), row.user_id))

    def total(values):
        present = [v for v in values if v is not None]
        return round(sum(present), 2), len(present)

    surplus, surplus_n = total(r.surplus_bonus for r in rows)
    pl, pl_n = total(r.weekly_pl for r in rows)
    sent, sent_n = total(r.transferred_bonus for r in rows)
    active = carry_forward_service.active_import(db, owner_id, report_id)
    return UserTable(
        report_id=report_id,
        week_label=week_label(report) or None,
        period_start=report.get("period_start"),
        period_end=report.get("period_end"),
        file_name=report.get("file_name") or "",
        status=report.get("status") or "",
        carry_forward_file_name=active["file_name"] if active else None,
        columns=COLUMNS,
        rows=rows,
        selected_user_ids=selection.get_selected(db, owner_id, report_id, {r.user_id for r in rows}),
        totals=UserTableTotals(
            users=len(rows), surplus_total=surplus, surplus_count=surplus_n, weekly_pl_total=pl,
            weekly_pl_count=pl_n, transferred_total=sent, transferred_count=sent_n,
        ),
    )


def user_table_csv(table: UserTable) -> str:
    """The same eight columns, in the same order, for the whole report. Missing stays blank (never 0)."""

    def blank(value):
        return "" if value is None else value

    ticked = set(table.selected_user_ids)
    return _csv(
        [c.label for c in COLUMNS],
        [
            [
                _text(r.username), "", blank(r.surplus_bonus), blank(r.weekly_pl), "", "", "Yes" if r.user_id in ticked else "",
                blank(r.transferred_bonus),
            ]
            for r in table.rows
        ],
    )
