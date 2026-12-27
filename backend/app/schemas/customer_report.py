"""Models for customer reports: preview, edit, send. No request can carry a financial figure."""

from typing import List, Literal, Optional

from pydantic import BaseModel, Field

Channel = Literal["text", "document"]


class Figure(BaseModel):
    key: str
    label: str
    value: str = Field(description="Formatted by the server from the existing calculation; never editable.")
    shown: bool


class SendRecord(BaseModel):
    id: str
    user_id: Optional[str] = None
    username: str
    week_label: str
    channel: str
    destination: str = Field(description="Masked.")
    status: str
    error: Optional[str] = None
    provider_message_id: Optional[str] = None
    provider_status: Optional[str] = None
    batch_id: Optional[str] = None
    at: Optional[str] = None


class CustomerRow(BaseModel):
    user_id: str
    username: str
    destination: str = Field("", description="Masked.")
    eligible: bool
    exempt: bool = False
    reason: Optional[str] = None
    edited: bool = False
    status: str = Field(description="'ready', 'draft', 'not_eligible' or the status of the latest attempt.")
    error: Optional[str] = None
    last_attempt_at: Optional[str] = None


class SendingSetup(BaseModel):
    provider_available: bool
    text_bulk_unlocked: bool = Field(description="A test message was accepted (required for bulk text).")
    document_unlocked: bool = Field(description="The admin confirmed that a test PDF arrived.")
    document_test_pending: bool = False


class CustomerReportList(BaseModel):
    report_id: str
    week_label: str
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    setup: SendingSetup
    rows: List[CustomerRow]


class CustomerReport(BaseModel):
    report_id: str
    user_id: str
    username: str
    week_label: str
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    destination: str = Field("", description="Full number: shown only for the one customer being sent to.")
    eligible: bool
    reason: Optional[str] = None
    title: str
    message: str
    note: str
    figures: List[Figure]
    text: str = Field(description="Exactly what the text channel (and manual sharing) sends.")
    caption: str = Field(description="Exactly the message that accompanies the PDF.")
    preview_hash: str
    edited: bool
    edited_at: Optional[str] = None
    status: str
    history: List[SendRecord] = []


class ReportEdit(BaseModel):
    model_config = {"extra": "forbid"}  # a figure sent by a client is refused, not ignored

    title: str = Field(min_length=1, max_length=80)
    message: str = Field(min_length=1, max_length=600)
    note: str = Field("", max_length=300)
    shown_rows: List[str] = Field(max_length=20, description="Keys of the figure lines to include.")


class SendRequest(BaseModel):
    model_config = {"extra": "forbid"}  # the destination always comes from the saved number

    channel: Channel
    preview_hash: str
    confirmed: bool
    resend: bool = Field(False, description="Send again although this week's report was already accepted.")
    acknowledge_unknown: bool = False


class OpenedRequest(BaseModel):
    preview_hash: str


class Selection(BaseModel):
    user_ids: List[str] = Field(min_length=1, max_length=5000)
    channel: Channel


class Recipient(BaseModel):
    user_id: str
    username: str
    destination: str = ""
    preview_hash: str = ""
    message: str = ""
    reason: Optional[str] = None


class BulkSummary(BaseModel):
    week_label: str
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    channel: str
    selected: int
    eligible: List[Recipient]
    exempt: List[Recipient]
    invalid_contact: List[Recipient]
    other: List[Recipient] = Field(description="Already sent, unknown outcome, not in this report, not calculated.")


class BulkRecipient(BaseModel):
    user_id: str
    preview_hash: str


class BulkRequest(BaseModel):
    channel: Channel
    confirmed: bool
    items: List[BulkRecipient] = Field(min_length=1)


class BulkProblem(BaseModel):
    username: str
    status: str
    reason: str


class BulkProgress(BaseModel):
    batch_id: str
    status: str
    total: int
    queued: int = 0
    sent: int = 0
    failed: int = 0
    unknown: int = 0
    skipped: int = 0
    pending: int = 0
    problems: List[BulkProblem] = []


class DocumentTestRequest(BaseModel):
    whatsapp_number: str
    authorized: bool
