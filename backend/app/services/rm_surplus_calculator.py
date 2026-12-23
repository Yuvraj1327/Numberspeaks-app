"""
RM Running Surplus Ledger — the arithmetic, and ONLY the arithmetic.

Pure functions: no Supabase, no HTTP, no import of the bonus engine. The bonus engine never imports this module
either. That is what keeps the two systems apart: the Personal 3% bonus, the Referral bonus, the Win/Loss
carry-forward and Final Payable are computed without it, and nothing here feeds back into them.

Weekly rule, per user:

    Opening Surplus   = the previous week's Closing Surplus (the first week: the master SURPLUS value)
    Default Bonus     = 100 unless the admin edited it for this user and week
    Actual Bonus      = the week's existing bonus result (Total Bonus, T.B), read as-is
    Surplus Addition  = MAX(Default Bonus - Actual Bonus, 0)
    Closing Surplus   = Opening Surplus + Surplus Addition

    Actual < Default  -> the shortfall is added to the surplus
    Actual = Default  -> nothing is added
    Actual > Default  -> nothing is added and nothing is deducted (the surplus never goes down)

One reading that the brief leaves open, made explicit here in ONE place: T.B can be negative (a user who won
that week has bonus deducted). A negative bonus is read as 0 for this formula, because a user can be short of
their default by at most the whole default - never by more. The raw T.B is still stored and shown unchanged,
and the week is flagged `negative_actual_floored`. Change `ACTUAL_FLOOR` to None to use the literal formula.

Money is Decimal, rounded half-up to 2 places, exactly like the bonus engine's own `money()`.
"""

from dataclasses import dataclass, field
from decimal import ROUND_HALF_UP, Decimal
from typing import List, Optional, Union

Number = Union[int, float, str, Decimal]

CENT = Decimal("0.01")
ZERO = Decimal("0.00")
DEFAULT_BONUS = Decimal("100.00")  # the initial Default Bonus of every user and week
MIN_DEFAULT_BONUS = Decimal("100.00")  # business rule: a Default Bonus is never below Rs 100 per user per week
ACTUAL_FLOOR: Optional[Decimal] = ZERO  # see the module docstring; None = no floor

FLAG_NEGATIVE_FLOORED = "negative_actual_floored"
FLAG_BASELINE_WEEK = "baseline_week"


def dec(value: Number) -> Decimal:
    return value if isinstance(value, Decimal) else Decimal(str(value))


def money(value: Number) -> Decimal:
    """2 dp, half-up, never negative zero."""
    rounded = dec(value).quantize(CENT, rounding=ROUND_HALF_UP)
    return ZERO if rounded == 0 else rounded


def surplus_addition(default_bonus: Number, actual_bonus: Number) -> Decimal:
    """MAX(Default Bonus - Actual Bonus, 0)."""
    actual = dec(actual_bonus)
    if ACTUAL_FLOOR is not None and actual < ACTUAL_FLOOR:
        actual = ACTUAL_FLOOR
    shortfall = money(dec(default_bonus) - actual)
    return shortfall if shortfall > 0 else ZERO


@dataclass(frozen=True)
class WeekFigures:
    opening: Decimal
    default_bonus: Decimal
    actual_bonus: Decimal  # as stored (can be negative); the formula reads it through ACTUAL_FLOOR
    addition: Decimal
    closing: Decimal
    flags: List[str] = field(default_factory=list)


def compute_week(opening: Number, default_bonus: Number, actual_bonus: Number) -> WeekFigures:
    opening_d, default_d, actual_d = money(opening), money(default_bonus), money(actual_bonus)
    addition = surplus_addition(default_d, actual_d)
    flags = [FLAG_NEGATIVE_FLOORED] if (ACTUAL_FLOOR is not None and actual_d < ACTUAL_FLOOR) else []
    return WeekFigures(
        opening=opening_d,
        default_bonus=default_d,
        actual_bonus=actual_d,
        addition=addition,
        closing=money(opening_d + addition),
        flags=flags,
    )
