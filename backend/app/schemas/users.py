"""Pydantic models for casino-user management and calculation history."""

from typing import List, Optional

from pydantic import BaseModel


class UserProfile(BaseModel):
    user_id: str
    name: str
    client_id: Optional[str] = None
    level: Optional[str] = None
    whatsapp_number: Optional[str] = None
    carry_forward_balance: Optional[float] = None  # latest balance owed/carried, if ever calculated
    created_at: Optional[str] = None


class UserUpdate(BaseModel):
    """Fields the admin can edit. Only fields that are sent change.
    An empty WhatsApp number clears it."""

    whatsapp_number: Optional[str] = None
    name: Optional[str] = None
    level: Optional[str] = None
    client_id: Optional[str] = None  # link this user to a Client ID; empty clears it


class HistoryEntry(BaseModel):
    history_id: str
    run_id: str
    report_id: str
    report_file_name: Optional[str] = None
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    calculated_at: str
    profit_loss: float
    previous_report_total: Optional[float] = None
    weekly_change: Optional[float] = None
    personal_rate: float
    personal_adjustment: float
    referral_adjustment: float
    previous_balance: float
    final_balance: float
    payable_bonus: float
    carry_forward_balance: float
    own_lb: Optional[float] = None
    total_rb: Optional[float] = None
    total_bonus: Optional[float] = None
    calc_basis: Optional[str] = None


class UserHistory(BaseModel):
    user: UserProfile
    history: List[HistoryEntry]


class WeekEntry(BaseModel):
    """One user's settled result for ONE weekly report (one row per week, so
    recalculations are never counted twice). `is_current` marks the latest week."""

    report_id: str
    bonus_result_id: str
    report_file_name: Optional[str] = None
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    week_label: str
    is_current: bool = False
    calculated_at: Optional[str] = None
    profit_loss: float
    current_report_total: float = 0.0
    previous_report_total: Optional[float] = None  # None = calculated before weekly differences existed
    weekly_change: Optional[float] = None
    bonus_basis: Optional[float] = None
    calc_basis: Optional[str] = None  # 'weekly_difference' | 'baseline' | 'first_report' | None (legacy)
    previous_report_label: Optional[str] = None  # the week the previous total was taken from
    personal_adjustment: float
    referral_adjustment: float
    previous_balance: float
    final_balance: float
    payable_bonus: float
    carry_forward_balance: float
    send_status: str = "pending"
    # Bonus sheet + LR ledger (None for weeks calculated before this feature)
    own_lb: Optional[float] = None
    total_rb: Optional[float] = None
    total_bonus: Optional[float] = None
    previous_lr_bonus: Optional[float] = None
    previous_lr_source: Optional[str] = None
    lr_surplus: Optional[float] = None
    actual_transferred: Optional[float] = None
    # Carry Forward Bonus (SURPLUS PDF): display/history only, never part of the figures above.
    carry_forward_bonus_amount: Optional[float] = None
    carry_forward_bonus_status: str = "not_uploaded"  # 'imported' | 'not_in_pdf' | 'not_uploaded'
    carry_forward_bonus_version: Optional[int] = None
    carry_forward_bonus_source_file: Optional[str] = None
    carry_forward_bonus_submitted_at: Optional[str] = None
    flags: List[str] = []


class UserWeeks(BaseModel):
    user: UserProfile
    weeks: List[WeekEntry]
