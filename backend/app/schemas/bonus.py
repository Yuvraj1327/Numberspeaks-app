"""
Pydantic models for bonus calculation and results.

BonusResult mirrors a bonus_results row (joined with the user's
name/level/WhatsApp number) — the input values that went into the
calculation are returned alongside the result, never hidden or replaced.

`bonus_amount` is the FINAL PAYABLE bonus (never negative). It is kept
under that name so every existing consumer keeps working; `payable_bonus`
carries the same number explicitly. The rest of the breakdown (personal
adjustment, referral adjustment, previous balance, final balance, carry
forward) is returned separately so personal and referral figures are never
blended together.
"""

from typing import List, Optional

from pydantic import BaseModel, Field


class ReferralLine(BaseModel):
    """One referral (R.N) behind a user's R.B in one week."""

    entry_id: str
    referred_user_id: str
    referred_name: Optional[str] = None
    referred_client_id: Optional[str] = None
    rate: float
    referred_pl: Optional[float] = Field(None, description="The P/L the R.B was calculated on (weekly difference, or manual).")
    adjustment: Optional[float] = Field(None, description="Earned referral bonus for this line, 2 dp: + if the referred user lost, - if they won.")
    amount_source: str = "report"
    rb: Optional[float] = Field(None, description="Calculated whole-coin R.B for this referral.")
    source_rb: Optional[float] = Field(None, description="R.B printed on the sheet for this referral, if imported.")
    source_referred_pl: Optional[float] = None


class BonusResult(BaseModel):
    bonus_result_id: str
    report_id: str
    user_id: str
    user_name: str
    whatsapp_number: Optional[str] = None
    level: Optional[str] = None
    casino_pts: float
    sport_pts: float
    third_party_pts: float
    profit_loss: float
    ptype: Optional[str] = None

    bonus_amount: Optional[float] = Field(
        None,
        description="The final PAYABLE bonus (>= 0). Null until calculated — never a guessed value.",
    )
    calculation_status: str = Field(
        "pending",
        description="'pending' (not yet calculated), 'calculated', 'invalid' "
        "(row failed validation and was not calculated) or 'excluded' (an Admin row: kept, never calculated).",
    )

    calc_basis: Optional[str] = Field(
        None,
        description="How the figures were produced: 'weekly_difference', 'baseline' (first report, totals saved, "
        "zero bonus), 'first_report' (first report, bonus on the full total) or 'admin_excluded' (Level = Admin). "
        "Null = calculated before this field existed.",
    )

    previous_report_id: Optional[str] = Field(None, description="The report the previous total was taken from.")
    previous_report_label: Optional[str] = Field(None, description="Its week, e.g. '7-13 Sep 2026'.")

    # --- Calculation breakdown (all null until calculated) ---------------
    previous_report_total: Optional[float] = Field(
        None, description="This user's cumulative total in the previous report (0 if they had none)."
    )
    current_report_total: Optional[float] = Field(
        None, description="This report's cumulative total (same as profit_loss)."
    )
    weekly_change: Optional[float] = Field(
        None,
        description="This week's actual win/loss = current - previous cumulative total "
        "(positive = win, negative = loss).",
    )
    bonus_basis: Optional[float] = Field(
        None, description="The amount the personal bonus % was applied to (the weekly change)."
    )
    personal_rate_used: Optional[float] = Field(None, description="The personal rate applied, e.g. 0.03.")
    personal_adjustment: Optional[float] = Field(
        None, description="+3% of a loss, -3% of a win, 0 for zero (rate configurable)."
    )
    referral_adjustment: Optional[float] = Field(
        None, description="Sum of this user's referral entries for the period (kept separate from personal)."
    )
    previous_balance: Optional[float] = Field(None, description="Carried-forward balance from the previous period.")
    final_balance: Optional[float] = Field(None, description="previous + personal + referral.")
    payable_bonus: Optional[float] = Field(None, description="final_balance if positive, else 0.")
    carry_forward_balance: Optional[float] = Field(
        None, description="final_balance if negative (carried to the next period), else 0."
    )
    calculated_at: Optional[str] = None

    # --- Bonus sheet: Client ID, L.B / R.B / T.B ----------------------------------
    client_id: Optional[str] = None
    own_lb: Optional[float] = Field(None, description="Own L.B: personal rate x weekly P/L, whole coins (loss +, win -).")
    total_rb: Optional[float] = Field(None, description="Total R.B: rounded sum of the exact referral bonuses.")
    total_bonus: Optional[float] = Field(None, description="Total Bonus T.B = own L.B + total R.B.")
    source_own_lb: Optional[float] = Field(None, description="L.B as printed on the imported sheet (never overwritten).")
    source_total_rb: Optional[float] = None
    source_total_bonus: Optional[float] = None
    import_flags: List[str] = Field(default_factory=list)
    calc_flags: List[str] = Field(
        default_factory=list, description="Calculated-vs-sheet differences and missing-data warnings."
    )
    referral_lines: List[ReferralLine] = Field(default_factory=list)

    # --- LR Bonus ledger (separate from the Win/Loss carry-forward) -------------------
    previous_lr_bonus: Optional[float] = None
    previous_lr_source: Optional[str] = Field(None, description="'ledger', 'manual', 'none' or 'missing'.")
    lr_surplus: Optional[float] = Field(None, description="MAX(previous LR bonus - T.B, 0).")
    actual_transferred: Optional[float] = Field(
        None, description="Coins actually transferred, entered by the admin. None = not recorded."
    )

    # --- Carry Forward Bonus (SURPLUS PDF) -----------------------------------------------
    # Imported, read-only reference data shown next to the figures above. It is NEVER part of
    # personal / referral / previous balance / final payable. None = no value (not 0).
    carry_forward_bonus_amount: Optional[float] = Field(
        None, description="SURPLUS value from the imported PDF. Null when none was imported for this user."
    )
    carry_forward_bonus_status: str = Field(
        "not_uploaded",
        description="'imported', 'not_in_pdf' (a PDF is attached but this user is not in it) or 'not_uploaded'.",
    )
    carry_forward_bonus_version: Optional[int] = None
    carry_forward_bonus_source_file: Optional[str] = None
    carry_forward_bonus_submitted_at: Optional[str] = Field(None, description="ISO-8601, Asia/Kolkata offset.")

    # --- WhatsApp sending via No1API (latest attempt) ---------------------
    send_status: str = Field(
        "pending",
        description="'pending' (never attempted), 'sending', 'sent' (provider confirmed) or 'failed' (retryable).",
    )
    send_error: Optional[str] = None
    sent_at: Optional[str] = None

    # --- Referral link for this period (who referred this user / how many they referred)
    referrer_user_id: Optional[str] = None
    referrer_name: Optional[str] = None
    referred_count: int = 0

    created_at: Optional[str] = None


class BonusCalculationError(BaseModel):
    bonus_result_id: Optional[str] = None
    user_name: Optional[str] = None
    issues: List[str]


class BonusCalculationSummary(BaseModel):
    report_id: str
    status: str
    total_input_records: int
    calculated_count: int
    failed_count: int
    total_payable: float = 0.0
    payable_user_count: int = 0
    results: List[BonusResult]
    errors: List[BonusCalculationError]


class RowCorrection(BaseModel):
    """Admin corrections to one extracted row, applied before the bonus is
    (re)calculated. Every field is optional; only the ones sent are changed.
    Numeric fields accept numbers only (no text) so a typo can't slip in."""

    user_name: Optional[str] = Field(None, description="User ID / Name as it should read.")
    level: Optional[str] = None
    casino_pts: Optional[float] = None
    sport_pts: Optional[float] = None
    third_party_pts: Optional[float] = None
    profit_loss: Optional[float] = None
    ptype: Optional[str] = None
    whatsapp_number: Optional[str] = None


class CalculateBonusRequest(BaseModel):
    """Optional body of POST /reports/{id}/calculate-bonus."""

    first_report_mode: Optional[str] = Field(
        None,
        description="How to treat users with NO earlier report: 'baseline' (save the cumulative total, zero bonus) "
        "or 'calculate' (apply the personal rate to the full first-report total). Required when such users exist.",
        pattern="^(baseline|calculate)$",
    )


class PossibleRename(BaseModel):
    """A new user whose ID starts with the same number as ONE earlier user missing from this report."""

    user_name: str
    previous_user_name: str


class CalculationPreview(BaseModel):
    """What the admin must know before confirming a calculation."""

    report_id: str
    player_count: int = Field(..., description="Rows that will be calculated (valid, not Admin).")
    admin_excluded_count: int = Field(0, description="Rows with Level = Admin: kept, never calculated.")
    first_report_user_count: int = Field(0, description="Players with no earlier report.")
    first_report_users: List[str] = Field(default_factory=list, description="Up to 10 of their names.")
    needs_first_report_choice: bool = False
    possible_renames: List[PossibleRename] = Field(
        default_factory=list, description="Hints only: a new user that may be an earlier user under a new name."
    )
    previous_report_label: Optional[str] = Field(None, description="The report differences are taken from, if any.")
    blocked_by_report_label: Optional[str] = Field(
        None, description="Set when the report dated just before this one is not calculated: calculate or delete it first."
    )
