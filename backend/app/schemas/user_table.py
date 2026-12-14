"""
Pydantic models for the User-wise Report Table (the RM REPORT layout).

Read-only: every value is taken from data the app already holds for ONE weekly report. Columns for
which the app has no defined source are reported as `available = false` and carry no value.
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
    surplus_bonus: Optional[float] = Field(None, description="SURPLUS PDF value; null = none (never 0).")
    surplus_status: str = Field("not_uploaded", description="'imported', 'not_in_pdf' or 'not_uploaded'.")
    weekly_pl: Optional[float] = None
    actual_bonus: Optional[float] = None
    default_bonus: Optional[float] = None
    transferred_bonus: Optional[float] = Field(None, description="Coins transferred; null = not recorded.")


class UserTableTotals(BaseModel):
    users: int
    surplus_total: float
    surplus_count: int
    weekly_pl_total: float
    weekly_pl_count: int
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
