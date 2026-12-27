"""
Pydantic models for the User-wise Report Table (the RM REPORT layout).

Every value is taken from data the app already holds for ONE weekly report. Columns for which the app has no
defined source are reported as `available = false` and carry no value.

The Surplus column is the Closing Surplus of the RM running surplus ledger. Actual Bonus is the week's existing
bonus result (T.B) and Default Bonus the week's snapshot value; neither is part of Final Payable.
"""

from typing import List, Optional

from pydantic import BaseModel, Field


class UserTableColumn(BaseModel):
    key: str
    label: str
    available: bool = Field(description="False when the app has no defined source for this column.")
    source: Optional[str] = Field(None, description="Where the value comes from, in plain words.")


class UserTableRow(BaseModel):
    user_id: str
    username: str
    client_id: Optional[str] = None
    level: Optional[str] = None
    client_activity: Optional[str] = None
    surplus_bonus: Optional[float] = Field(
        None, description="Closing Surplus of the RM running ledger; null = it cannot be computed yet (never 0)."
    )
    surplus_status: str = Field(
        "not_calculated",
        description="'ok', 'needs_master', 'needs_actual', 'blocked' (admin review), 'before_start' (before the ledger's "
        "first week) or 'not_calculated' (week not calculated).",
    )
    opening_surplus: Optional[float] = None
    surplus_addition: Optional[float] = None
    closing_surplus: Optional[float] = None
    ledger_flags: List[str] = Field(default_factory=list)
    weekly_pl: Optional[float] = None
    actual_bonus: Optional[float] = Field(None, description="The week's existing bonus result (T.B), as stored.")
    default_bonus: Optional[float] = Field(None, description="This week's Default Bonus snapshot (100 unless edited).")
    default_bonus_edited: bool = False
    carry_forward_bonus: Optional[float] = Field(
        None, description="The per-week SURPLUS PDF value (Carry Forward Bonus); display only, unchanged."
    )
    carry_forward_status: str = Field("not_uploaded", description="'imported', 'not_in_pdf' or 'not_uploaded'.")
    transferred_bonus: Optional[float] = Field(None, description="Coins transferred; null = not recorded.")


class UserTableTotals(BaseModel):
    users: int
    surplus_total: float
    surplus_count: int
    weekly_pl_total: float
    weekly_pl_count: int
    actual_total: float = 0.0
    actual_count: int = 0
    default_total: float = 0.0
    default_count: int = 0
    transferred_total: float
    transferred_count: int


class UserTable(BaseModel):
    report_id: str
    week_label: Optional[str] = None
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    file_name: str
    status: str
    carry_forward_file_name: Optional[str] = None
    master_imported: bool = Field(False, description="The master SURPLUS PDF has been imported.")
    approval_rule_applies: bool = Field(False, description="This week's surplus counts approved bonuses only.")
    ledger_review_count: int = Field(0, description="Users of this week the ledger cannot compute: admin review.")
    columns: List[UserTableColumn]
    rows: List[UserTableRow]
    totals: UserTableTotals
    selected_user_ids: List[str] = Field(
        default_factory=list,
        description="Users ticked in this report's Checkbox column (saved per owner + report). Not a payment status.",
    )


class SelectionUpdate(BaseModel):
    model_config = {"extra": "forbid"}

    user_ids: List[str] = Field(min_length=1, max_length=5000)
    selected: bool = Field(description="True = tick these users, False = untick them.")


class SelectionState(BaseModel):
    report_id: str
    user_ids: List[str]
