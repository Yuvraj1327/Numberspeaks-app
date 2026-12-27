"""Pydantic models for Exempted IDs."""

from typing import Literal, Optional

from pydantic import BaseModel, Field

ExemptionType = Literal["bonus", "customer_report", "both"]


class ExemptionCreate(BaseModel):
    model_config = {"extra": "forbid"}

    username: str = Field(min_length=1, max_length=200, description="The user ID, matched exactly.")
    exemption_type: ExemptionType
    reason: Optional[str] = Field(None, max_length=500)


class ExemptionUpdate(BaseModel):
    model_config = {"extra": "forbid"}

    exemption_type: ExemptionType
    reason: Optional[str] = Field(None, max_length=500)


class Exemption(BaseModel):
    user_id: str
    username: str
    exemption_type: ExemptionType
    bonus_exempt: bool
    customer_report_eligible: bool
    reason: Optional[str] = None
    created_at: Optional[str] = Field(None, description="When the user was added (Asia/Kolkata).")
    updated_at: Optional[str] = Field(None, description="When the entry was last changed (Asia/Kolkata).")


class ExemptionEvent(BaseModel):
    action: Literal["added", "changed", "removed"]
    user_id: str
    username: str
    old_type: Optional[ExemptionType] = None
    new_type: Optional[ExemptionType] = None
    reason: Optional[str] = None
    admin_id: str
    at: Optional[str] = None
