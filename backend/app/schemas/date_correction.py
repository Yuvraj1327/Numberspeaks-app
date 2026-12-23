"""Pydantic models for the Smart Date Correction workflow (preview -> confirm -> recalculate)."""

from typing import List, Optional

from pydantic import BaseModel, Field

from app.schemas.rm_surplus import RmSurplusChange


class CorrectionBlocker(BaseModel):
    code: str
    message: str


class ReferralChange(BaseModel):
    link_id: str
    referrer_user_id: str
    referrer_name: Optional[str] = None
    referred_user_id: str
    referred_name: Optional[str] = None
    rate: Optional[float] = None
    effect: str = Field(description="'removed' = the referral stops counting for this week; 'added' = it starts to.")


class FirstReportChoice(BaseModel):
    required: bool
    report_label: Optional[str] = None
    user_count: int = 0
    names: List[str] = []


class AffectedReport(BaseModel):
    report_id: str
    label: str
    is_moved: bool
    old_total_payable: float
    new_total_payable: Optional[float] = None
    users_changed: int = 0
    transferred_users_affected: int = 0


class UserChange(BaseModel):
    report_id: str
    week_label: str
    user_id: str
    user_name: str
    old_weekly_change: Optional[float] = None
    new_weekly_change: Optional[float] = None
    old_previous_balance: Optional[float] = None
    new_previous_balance: Optional[float] = None
    old_referral_adjustment: Optional[float] = None
    new_referral_adjustment: Optional[float] = None
    old_payable_bonus: Optional[float] = None
    new_payable_bonus: Optional[float] = None
    old_total_bonus: Optional[float] = None
    new_total_bonus: Optional[float] = None
    actual_transferred: Optional[float] = Field(None, description="Coins already transferred (never edited).")
    adjustment_required: Optional[float] = Field(
        None, description="new T.B - old T.B for a user with a transfer on record; else null."
    )


class CorrectionPreview(BaseModel):
    report_id: str
    old_period_start: Optional[str] = None
    old_period_end: Optional[str] = None
    new_period_start: str
    new_period_end: str
    blocked: bool = False
    blockers: List[CorrectionBlocker] = []
    needs_confirmation: bool = Field(
        False, description="True when the change affects order, referrals or other weeks' figures."
    )
    order_changed: bool = False
    moved_past: List[str] = Field([], description="Weeks this week would move across.")
    referral_changes: List[ReferralChange] = []
    first_report_choice: Optional[FirstReportChoice] = None
    affected_reports: List[AffectedReport] = []
    user_changes: List[UserChange] = []
    user_changes_total: int = 0
    user_changes_truncated: bool = False
    transferred_users_affected: int = 0
    rm_surplus_changes: List[RmSurplusChange] = Field(
        [], description="RM running surplus ledger: old vs new opening / addition / closing per user and week."
    )
    rm_surplus_changes_total: int = 0
    rm_surplus_changes_truncated: bool = False
    preview_token: Optional[str] = Field(None, description="Send back with the confirmation.")


class CorrectionApply(BaseModel):
    model_config = {"extra": "forbid"}

    period_start: str
    period_end: str
    confirm: bool = False
    preview_token: Optional[str] = None
    first_report_mode: Optional[str] = None


class AdjustmentOut(BaseModel):
    report_id: str
    week_label: str
    user_id: str
    user_name: str
    actual_transferred: float
    old_total_bonus: float
    new_total_bonus: float
    adjustment_required: float


class CorrectionResult(BaseModel):
    correction_id: Optional[str] = None
    status: str
    report_id: str
    new_period_start: str
    new_period_end: str
    recalculated_reports: List[AffectedReport] = []
    adjustments: List[AdjustmentOut] = []
    message: Optional[str] = None


class CorrectionHistoryItem(BaseModel):
    correction_id: str
    created_at: Optional[str] = None
    old_period_start: Optional[str] = None
    old_period_end: Optional[str] = None
    new_period_start: str
    new_period_end: str
    order_changed: bool
    referral_changes: List[dict] = []
    affected_reports: List[dict] = []
    status: str
    error: Optional[str] = None
    adjustments: List[AdjustmentOut] = []


class CorrectionRequest(BaseModel):
    model_config = {"extra": "forbid"}

    period_start: str
    period_end: str
    first_report_mode: Optional[str] = Field(
        None, description="'baseline' | 'calculate': only when clients end up with no earlier report."
    )
