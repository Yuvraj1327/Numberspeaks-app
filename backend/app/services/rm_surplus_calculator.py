"""
RM Running Surplus Ledger — the arithmetic, and ONLY the arithmetic.

Pure functions: no Supabase, no HTTP, no import of the bonus engine. The bonus engine never imports this module
either. That is what keeps the two systems apart: the Personal 3% bonus, the Referral bonus, the Win/Loss
carry-forward and Final Payable are computed without it, and nothing here feeds back into them.

Weekly rule, per user:

    Opening Surplus   = the previous week's Closing Surplus (the first week: the master SURPLUS value)
    Default Bonus     = the week's Global Default (Rs 100 until the admin changes it), unless the admin
                        overrode it for this user and week
    Actual Bonus      = the week's existing bonus result (Total Bonus, T.B), read as-is
    Surplus Addition  = MAX(Default Bonus - Actual Bonus, 0)
    Closing Surplus   = Opening Surplus + Surplus Addition

Bonus Approval rule (weeks from the admin's start date): the Surplus Addition is 0 unless the user's bonus of
that week is approved.

    Actual < Default  -> the shortfall is added to the surplus
    Actual = Default  -> nothing is added
    Actual > Default  -> nothing is added and nothing is deducted (the surplus never goes down)

Client rule for a negative T.B (confirmed by the client): a negative Total Bonus is "the bonus we give the user
when they won", i.e. a bonus PAYABLE to the user, not a loss. For the surplus formula the Actual Bonus is therefore
its ABSOLUTE value (T.B -1986 -> Actual 1986 -> MAX(100 - 1986, 0) = 0). The raw T.B is never overwritten: it is
stored and shown unchanged, and the week is flagged `negative_actual_as_bonus` so the reading is visible.

Money is Decimal, rounded half-up to 2 places, exactly like the bonus engine's own `money()`.
"""

from dataclasses import dataclass, field
from decimal import ROUND_HALF_UP, Decimal
from typing import List, Union

Number = Union[int, float, str, Decimal]

CENT = Decimal("0.01")
ZERO = Decimal("0.00")
DEFAULT_BONUS = Decimal("100.00")  # the initial Global Default Bonus
MIN_DEFAULT_BONUS = Decimal("100.00")  # business rule: a Default Bonus is never below Rs 100 per user per week

FLAG_NEGATIVE_AS_BONUS = "negative_actual_as_bonus"
FLAG_NEW_USER_ZERO_OPENING = "new_user_zero_opening"
FLAG_BASELINE_WEEK = "baseline_week"
FLAG_NOT_APPROVED = "not_approved"


def dec(value: Number) -> Decimal:
    return value if isinstance(value, Decimal) else Decimal(str(value))


def money(value: Number) -> Decimal:
    """2 dp, half-up, never negative zero."""
    rounded = dec(value).quantize(CENT, rounding=ROUND_HALF_UP)
    return ZERO if rounded == 0 else rounded


def surplus_addition(default_bonus: Number, actual_bonus: Number) -> Decimal:
    """MAX(Default Bonus - Actual Bonus, 0)."""
    actual = abs(dec(actual_bonus))  # a negative T.B is a bonus given to a winner: its amount counts
    shortfall = money(dec(default_bonus) - actual)
    return shortfall if shortfall > 0 else ZERO


@dataclass(frozen=True)
class WeekFigures:
    opening: Decimal
    default_bonus: Decimal
    actual_bonus: Decimal  # as stored (can be negative); the formula reads its absolute value
    addition: Decimal
    closing: Decimal
    flags: List[str] = field(default_factory=list)


def compute_week(opening: Number, default_bonus: Number, actual_bonus: Number, approved: bool = True) -> WeekFigures:
    """`approved` = False (a week under the Bonus Approval rule, bonus not approved): nothing is added, the
    opening surplus carries over unchanged."""
    opening_d, default_d, actual_d = money(opening), money(default_bonus), money(actual_bonus)
    addition = surplus_addition(default_d, actual_d) if approved else ZERO
    flags = [FLAG_NEGATIVE_AS_BONUS] if actual_d < 0 else []
    return WeekFigures(
        opening=opening_d,
        default_bonus=default_d,
        actual_bonus=actual_d,
        addition=addition,
        closing=money(opening_d + addition),
        flags=flags,
    )
