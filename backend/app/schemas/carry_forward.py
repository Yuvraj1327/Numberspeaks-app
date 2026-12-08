"""
Pydantic models for the Carry Forward Bonus (SURPLUS PDF) import.

Everything here is DISPLAY / HISTORY data. None of these fields is read by the bonus engine.
"""

from typing import List, Optional

from pydantic import BaseModel, Field

ROW_STATUSES = "'matched', 'unmatched', 'duplicate', 'invalid_amount' or 'parse_error'"


class CarryForwardRow(BaseModel):
    """One USERNAME/SURPLUS record of the PDF and what became of it."""

    row_number: int
    page: int
    username: str = Field(..., description="Reassembled from the PDF, exactly as printed.")
    raw_amount: str = Field("", description="The SURPLUS cell as printed.")
    amount: Optional[float] = Field(None, description="Parsed amount; null when it could not be read (never 0).")
    status: str = Field(..., description=f"{ROW_STATUSES}. Only 'matched' rows are imported.")
    message: Optional[str] = None
    user_id: Optional[str] = Field(None, description="The report's user it was matched to (exact normalised name).")


class CarryForwardImportInfo(BaseModel):
    """One stored import (one version of the SURPLUS PDF of a weekly report)."""

    import_id: str
    report_id: str
    version: int
    status: str = Field(..., description="'active' (the one in use) or 'superseded' (replaced by a corrected PDF).")
    file_name: str
    file_hash: str
    content_hash: Optional[str] = None
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    pages_processed: int = 0
    parsed_count: int = 0
    matched_count: int = 0
    skipped_count: int = 0
    total_amount: float = 0.0
    submitted_at: str = Field(..., description="When the PDF was submitted, ISO-8601 with the Asia/Kolkata (+05:30) offset.")
    submitted_timezone: str = "Asia/Kolkata"
    replaces_import_id: Optional[str] = None
    replace_reason: Optional[str] = None
    superseded_at: Optional[str] = None
    skipped_rows: List[CarryForwardRow] = Field(default_factory=list)


class CarryForwardPreview(BaseModel):
    """Validation summary shown BEFORE anything is saved."""

    report_id: str
    week_label: Optional[str] = None
    file_name: str
    file_hash: str
    content_hash: Optional[str] = None
    pages_processed: int
    total_rows: int
    matched_count: int
    unmatched_count: int
    duplicate_count: int
    invalid_amount_count: int
    parse_error_count: int
    zero_count: int = Field(0, description="Matched rows whose SURPLUS is an explicit 0.")
    positive_count: int = 0
    total_amount: float = Field(0.0, description="Sum of the matched rows' SURPLUS.")
    report_user_count: int = Field(0, description="Users in the selected weekly report.")
    users_without_entry_count: int = Field(
        0, description="Report users absent from the PDF. They get NO value (shown as '—'), never 0."
    )
    users_without_entry: List[str] = Field(default_factory=list, description="Up to 50 of their names.")
    rows: List[CarryForwardRow]
    warnings: List[str] = Field(default_factory=list)
    skipped_count: int = 0
    can_confirm: bool
    blocking_reasons: List[str] = Field(default_factory=list)
    existing_import: Optional[CarryForwardImportInfo] = Field(
        None, description="The active import this report already has, if any."
    )
    requires_replace: bool = Field(False, description="True when confirming means replacing the active import.")
    identical_to_existing: bool = Field(False, description="The very same file was already imported for this report.")


class CarryForwardImportResult(BaseModel):
    imported: CarryForwardImportInfo
    replaced_import_id: Optional[str] = None
    warnings: List[str] = Field(default_factory=list)


class CarryForwardReportStatus(BaseModel):
    """Attached to the report details: the Carry Forward PDF next to the main report's file."""

    has_carry_forward: bool = False
    active: Optional[CarryForwardImportInfo] = None
    versions: List[CarryForwardImportInfo] = Field(default_factory=list, description="All versions, newest first.")
