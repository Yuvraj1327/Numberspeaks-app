"""
Pydantic models for the report upload / extraction API.

These mirror the client PDF's exact columns — nothing added, nothing
renamed to something friendlier, so the API output stays traceable back to
the source report.
"""

from typing import List, Optional

from pydantic import BaseModel, Field, field_validator


class SheetReferralRow(BaseModel):
    """One referral line (R.N / P/L / R.B) of a bonus-sheet block, as printed."""

    rn: str = Field(..., description="The referred client's id (R.N)")
    referred_pl: Optional[float] = Field(
        None, description="P/L printed for the R.N. None when unreadable (e.g. the sheet shows '#####')."
    )
    rb: Optional[float] = Field(None, description="R.B printed beside it")


class ExtractedRecord(BaseModel):
    """One row from the 'Party Profit Loss' table, as extracted from the PDF
    (or one client block of the bonus-sheet format)."""

    no: Optional[int] = Field(None, description="Row number from the 'No' column")
    user_name: str = Field(..., description="From the 'User Name' column")
    whatsapp_number: Optional[str] = Field(
        None, description="From the 'WhatsApp Number' column"
    )
    level: Optional[str] = Field(None, description="From the 'Level' column")
    casino_pts: float = Field(..., description="From the 'Casino Pts' column")
    sport_pts: float = Field(..., description="From the 'Sport Pts' column")
    third_party_pts: float = Field(..., description="From the 'Third Party Pts' column")
    profit_loss: float = Field(..., description="From the 'Profit/Loss' column")
    ptype: Optional[str] = Field(None, description="From the 'Ptype' column")

    # Which PDF page this row came from — useful for tracing extraction issues.
    source_page: Optional[int] = None

    # --- Bonus-sheet format only (all None/empty for the classic table) ---------
    client_id: Optional[str] = Field(None, description="CLIENT column: the stable user identifier")
    source_own_lb: Optional[float] = Field(None, description="L.B exactly as printed")
    source_total_rb: Optional[float] = Field(None, description="Total R.B exactly as printed")
    source_total_bonus: Optional[float] = Field(None, description="T.B exactly as printed")
    referral_rows: List[SheetReferralRow] = Field(default_factory=list)
    import_flags: List[str] = Field(
        default_factory=list, description="Inconsistencies found inside the sheet itself; the printed values are kept."
    )


class UploadReportResponse(BaseModel):
    report_id: str
    file_name: str
    status: str
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    replaced_report_id: Optional[str] = None
    pages_processed: int
    total_records: int
    records: List[ExtractedRecord]
    warnings: List[str] = Field(
        default_factory=list,
        description="Rows or pages that were skipped during extraction/saving, and why.",
    )


class ReportPeriodUpdate(BaseModel):
    """New dates for an existing weekly report (YYYY-MM-DD). Only the dates are accepted: the owner
    always comes from the login, and the upload time can never be set from here."""

    model_config = {"extra": "forbid"}

    period_start: str
    period_end: str


class ReportSummary(BaseModel):
    """One line of the report-history list."""

    report_id: str
    file_name: str
    status: str
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    uploaded_at: Optional[str] = None
    calculated_at: Optional[str] = None
    user_count: Optional[int] = None
    payable_user_count: Optional[int] = None
    total_payable: Optional[float] = None
    # The SURPLUS (Carry Forward Bonus) PDF attached to this week, if any. Display only.
    carry_forward_file_name: Optional[str] = None
    carry_forward_version: Optional[int] = None
    carry_forward_submitted_at: Optional[str] = None
    carry_forward_matched_count: Optional[int] = None
    # Archived = hidden from the Reports list only; the report still takes part in every calculation.
    archived: bool = False
    archived_at: Optional[str] = None
    archive_reason: Optional[str] = None


class ReportArchiveRequest(BaseModel):
    """Why a report is being hidden (kept on the report and in the audit log)."""

    reason: str = Field(..., min_length=3, max_length=500)

    @field_validator("reason")
    @classmethod
    def _strip(cls, v: str) -> str:
        v = v.strip()
        if len(v) < 3:
            raise ValueError("A reason is required (at least 3 characters).")
        return v
