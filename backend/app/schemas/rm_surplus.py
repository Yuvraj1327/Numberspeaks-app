"""
Pydantic models for the RM Report additions: the master SURPLUS import, the running Surplus Ledger, the
Default Bonus edit and the Transferable Bonus PDF.

All of it is separate from the bonus engine's figures: nothing here is part of Final Payable.
"""

from typing import List, Optional

from pydantic import BaseModel, Field, field_validator

from app.schemas.carry_forward import CarryForwardRow

MIN_REASON_LENGTH = 3  # a correction needs a real reason, not a blank or a single character

# --- master SURPLUS --------------------------------------------------------------------------------------


class MasterImportInfo(BaseModel):
    import_id: str
    file_name: str
    file_hash: str
    content_hash: Optional[str] = None
    starts_on: Optional[str] = Field(None, description="First week the ledger covers (YYYY-MM-DD); null = the earliest.")
    pages_processed: int = 0
    parsed_count: int = 0
    matched_count: int = 0
    unmatched_count: int = 0
    skipped_count: int = 0
    total_amount: float = 0.0
    submitted_at: str = Field(..., description="ISO-8601 with the Asia/Kolkata (+05:30) offset.")
    submitted_timezone: str = "Asia/Kolkata"
    skipped_rows: List[CarryForwardRow] = Field(default_factory=list)


class MasterPreview(BaseModel):
    """What importing the master SURPLUS PDF would do. Nothing is saved."""

    file_name: str
    file_hash: str
    content_hash: Optional[str] = None
    pages_processed: int
    total_rows: int
    matched_count: int
    unmatched_count: int = Field(0, description="PDF users with no user in the app yet: kept pending, never dropped.")
    duplicate_count: int
    invalid_amount_count: int
    parse_error_count: int
    skipped_count: int
    zero_count: int = 0
    positive_count: int = 0
    total_amount: float = 0.0
    app_user_count: int = Field(0, description="Players (not Admin rows) the app knows.")
    users_without_entry_count: int = Field(0, description="Players absent from the PDF: flagged for admin review, never 0.")
    users_without_entry: List[str] = Field(default_factory=list, description="Up to 50 of their names.")
    rows: List[CarryForwardRow]
    warnings: List[str] = Field(default_factory=list)
    can_confirm: bool
    blocking_reasons: List[str] = Field(default_factory=list)
    already_imported: bool = False
    existing_import: Optional[MasterImportInfo] = None


class MasterImportResult(BaseModel):
    imported: MasterImportInfo
    warnings: List[str] = Field(default_factory=list)


class UnresolvedUser(BaseModel):
    user_id: str
    username: str
    reason: str = Field(description="'needs_master' (no initial surplus), 'needs_actual' or 'blocked'.")
    first_week: Optional[str] = None
    weeks_affected: int = 0


class PendingMasterEntry(BaseModel):
    username: str
    amount: float
    source_page: Optional[int] = None


class MasterStatus(BaseModel):
    imported: bool
    import_info: Optional[MasterImportInfo] = None
    entry_count: int = 0
    manual_count: int = 0
    pending_unmatched: List[PendingMasterEntry] = Field(
        default_factory=list, description="PDF rows whose username has no user in the app (yet)."
    )
    unresolved: List[UnresolvedUser] = Field(default_factory=list, description="Users the ledger cannot compute: admin review.")


class MasterEntryUpdate(BaseModel):
    model_config = {"extra": "forbid"}

    amount: float = Field(ge=0, le=100_000_000, description="The user's initial surplus (an explicit 0 is a decision).")
    reason: str = Field(
        min_length=1, max_length=500,
        description="WHY this value is set or corrected (required, kept in the audit log; at least 3 characters).",
    )

    @field_validator("reason")
    @classmethod
    def _reason_is_real(cls, value: str) -> str:
        value = value.strip()
        if len(value) < MIN_REASON_LENGTH:
            raise ValueError(f"A reason of at least {MIN_REASON_LENGTH} characters is required.")
        return value


class ResyncOut(BaseModel):
    created: int = 0
    updated: int = 0
    unchanged: int = 0
    linked_master_entries: int = 0


class MasterStartUpdate(BaseModel):
    model_config = {"extra": "forbid"}

    starts_on: Optional[str] = Field(None, description="YYYY-MM-DD, or null to start from the earliest week.")


class MasterEntryOut(BaseModel):
    user_id: str
    username: str
    amount: float
    source: str
    pdf_amount: Optional[float] = None
    note: Optional[str] = None


# --- weekly ledger --------------------------------------------------------------------------------------------


class LedgerRow(BaseModel):
    user_id: str
    username: str
    report_id: str
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    opening_surplus: Optional[float] = None
    opening_source: Optional[str] = Field(None, description="'master' (first week) or 'previous_week'.")
    default_bonus: float
    default_bonus_edited: bool = False
    actual_bonus: Optional[float] = None
    surplus_addition: Optional[float] = None
    closing_surplus: Optional[float] = None
    status: str = Field(description="'ok', 'needs_master', 'needs_actual', 'blocked' or 'before_start'.")
    flags: List[str] = Field(default_factory=list)
    submitted_at: Optional[str] = Field(None, description="When this snapshot was first saved (Asia/Kolkata).")


class DefaultBonusUpdate(BaseModel):
    model_config = {"extra": "forbid"}

    default_bonus: float = Field(
        ge=100, le=10_000_000, description="This user's Default Bonus for this week (minimum Rs 100)."
    )
    reason: Optional[str] = Field(None, max_length=500)


class GlobalDefaultBonus(BaseModel):
    default_bonus: float = Field(description="Used for report weeks calculated from now on.")
    minimum: float = 100


class GlobalDefaultBonusUpdate(BaseModel):
    model_config = {"extra": "forbid"}

    default_bonus: float = Field(ge=100, le=10_000_000, allow_inf_nan=False,
                                 description="The Global Default Bonus (minimum Rs 100).")
    reason: Optional[str] = Field(None, max_length=500)


class ApprovalRule(BaseModel):
    starts_on: Optional[str] = Field(None, description="Weeks from this date need approval; null = rule off.")


class ApprovalRuleUpdate(BaseModel):
    model_config = {"extra": "forbid"}

    starts_on: Optional[str] = Field(..., description="YYYY-MM-DD, or null to switch the rule off.")


class ApprovalUserChange(BaseModel):
    username: str
    old_closing: Optional[float] = None
    new_closing: Optional[float] = None


class ApprovalWeekPreview(BaseModel):
    report_id: str
    week_label: str
    under_rule: bool
    users: int
    approved: int
    not_approved: int
    old_addition_total: float
    new_addition_total: float
    old_closing_total: float
    new_closing_total: float
    changed: List[ApprovalUserChange] = Field(default_factory=list)


class ApprovalRulePreview(BaseModel):
    current_starts_on: Optional[str] = None
    starts_on: Optional[str] = None
    weeks: List[ApprovalWeekPreview] = Field(default_factory=list)


class LedgerSummary(BaseModel):
    report_id: str
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    master_imported: bool
    rows: List[LedgerRow]
    ok_count: int = 0
    review_count: int = 0
    default_total: float = 0.0
    closing_total: float = 0.0


# --- Smart Date Correction: surplus impact ----------------------------------------------------------------------


class RmSurplusChange(BaseModel):
    report_id: str
    week_label: str
    user_id: str
    user_name: str
    old_opening: Optional[float] = None
    new_opening: Optional[float] = None
    old_addition: Optional[float] = None
    new_addition: Optional[float] = None
    old_closing: Optional[float] = None
    new_closing: Optional[float] = None


# --- Transferable Bonus PDF -------------------------------------------------------------------------------------


class TransferableLine(BaseModel):
    user_id: str
    username: str
    default_bonus: float


class TransferablePreviewLine(TransferableLine):
    actual_transferred: Optional[float] = Field(None, description="Recorded transfer of this week; null = none.")


class HiddenApprovable(TransferableLine):
    """A Customer Report Exempt (not Bonus Exempt) user: hidden from the table, still eligible for the bonus."""

    approved: bool = False


class TransferablePreview(BaseModel):
    """What the PDF would contain right now. Nothing is generated or saved, and nothing is marked transferred."""

    report_id: str
    week_label: Optional[str] = None
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    lines: List[TransferablePreviewLine]
    hidden_users: List[HiddenApprovable] = Field(default_factory=list)
    user_count: int
    total_amount: float
    skipped_unticked_count: int = Field(0, description="Ticked users no longer in the report (not included).")
    previous_export_number: Optional[int] = Field(None, description="Number of the latest export of this week, if any.")
    identical_to_previous: bool = Field(False, description="The latest export has exactly this content.")
    marks_as_transferred: bool = Field(False, description="Always false: a PDF never records a transfer.")


class TransferableExportInfo(BaseModel):
    export_id: str
    report_id: str
    export_number: int
    week_label: Optional[str] = None
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    file_name: str
    user_count: int
    total_amount: float
    regenerated_count: int = 0
    generated_at: str = Field(..., description="ISO-8601 with the Asia/Kolkata (+05:30) offset.")
    generated_timezone: str = "Asia/Kolkata"
    lines: List[TransferableLine] = Field(default_factory=list)
