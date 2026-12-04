"""Pydantic models for the LR Bonus ledger (previous LR bonus, T.B, surplus, actual coins transferred)."""

from typing import List, Optional

from pydantic import BaseModel, Field


class LrLedgerEntry(BaseModel):
    ledger_id: str
    report_id: str
    user_id: str
    user_name: Optional[str] = None
    client_id: Optional[str] = None
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    previous_lr_bonus: float
    previous_lr_source: str = Field(..., description="'ledger', 'manual', 'none' or 'missing'.")
    total_bonus: float = Field(..., description="This week's T.B.")
    lr_surplus: float = Field(..., description="MAX(previous LR bonus - T.B, 0).")
    actual_transferred: Optional[float] = Field(None, description="Entered by the admin; None = not recorded yet.")
    transferred_updated_at: Optional[str] = None
    note: Optional[str] = None
    updated_at: Optional[str] = None


class LrLedgerUpdate(BaseModel):
    """Only the fields that are sent change. Sending `null` clears the field:
    actual_transferred -> "not recorded"; previous_lr_bonus -> go back to the
    previous week's T.B."""

    actual_transferred: Optional[float] = Field(None, ge=0, le=1_000_000_000)
    previous_lr_bonus: Optional[float] = Field(None, ge=0, le=1_000_000_000)
    note: Optional[str] = Field(None, max_length=300)


class LrHistoryEntry(BaseModel):
    history_id: str
    ledger_id: Optional[str] = None
    report_id: str
    period_start: Optional[str] = None
    period_end: Optional[str] = None
    event: str
    previous_lr_bonus: float
    total_bonus: float
    lr_surplus: float
    actual_transferred: Optional[float] = None
    created_at: str


class LrHistory(BaseModel):
    user_id: str
    history: List[LrHistoryEntry]
