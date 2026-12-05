"""
Bonus calculation — the client's rules live here, and ONLY here.

This module is pure arithmetic: no Supabase, no HTTP, no I/O. Everything
else (extraction, validation, storage, the API) lives elsewhere, which is
what makes these rules easy to test exhaustively.

CLIENT RULES (confirmed in the "Complete Bonus Management" brief):

  Personal adjustment (rate: 3% by default, configurable)
      profit_loss < 0   ->  +  rate * |profit_loss|     (a loss earns a bonus)
      profit_loss > 0   ->  -  rate * profit_loss       (a win is deducted)
      profit_loss == 0  ->  0
    e.g. loss 1,000 -> +30 | loss 10,000 -> +300 | win 10,000 -> -300

  Referral adjustment (rate: 10% by default, configurable) — same shape,
  applied to the REFERRED user's profit/loss and credited to the referrer:
      referred user lost 10,000 -> +1,000 | won 10,000 -> -1,000

  Settlement (personal and referral are kept separate until here):
      final_balance = previous_carried_balance + personal + referral
      final > 0   -> payable bonus = final,  carry-forward = 0
      final < 0   -> payable bonus = 0,      carry-forward = final (negative)
      final == 0  -> payable bonus = 0,      carry-forward = 0

No other business rule is applied. Money is handled with Decimal and rounded
HALF-UP to 2 decimal places (₹ and paise) so e.g. 3% of 33.35 is 1.00, not a
binary-float surprise.
"""

from dataclasses import dataclass
from decimal import ROUND_HALF_DOWN, ROUND_HALF_UP, Decimal
from typing import Union

Number = Union[int, float, str, Decimal]

CENT = Decimal("0.01")
ZERO = Decimal("0.00")

# Starting values only; each admin can change them (bonus_settings table).
DEFAULT_PERSONAL_RATE = Decimal("0.03")
DEFAULT_REFERRAL_RATE = Decimal("0.10")


# What to do for a user who has NO earlier report (decided by the admin, per calculation).
FIRST_REPORT_BASELINE = "baseline"    # save the cumulative totals, generate zero bonus
FIRST_REPORT_CALCULATE = "calculate"  # apply the personal % to the full first-report P/L
FIRST_REPORT_MODES = (FIRST_REPORT_BASELINE, FIRST_REPORT_CALCULATE)

# How a row's figures were produced (bonus_results.calc_basis).
BASIS_WEEKLY = "weekly_difference"
BASIS_BASELINE = "baseline"
BASIS_FIRST_REPORT = "first_report"
BASIS_ADMIN = "admin_excluded"


def is_admin_level(level: object) -> bool:
    """True for a report row whose Level is 'Admin' (any case/spacing): that row is the
    house/admin account, not a player, so it never earns a bonus or a payable amount."""
    return str(level or "").strip().lower() == "admin"


def to_decimal(value: Number) -> Decimal:
    """Converts via str() so a float like 0.1 becomes Decimal('0.1'), not its
    binary expansion."""
    if isinstance(value, Decimal):
        return value
    return Decimal(str(value))


def money(value: Number) -> Decimal:
    """Rounds to 2 decimal places, half-up, and never returns negative zero."""
    rounded = to_decimal(value).quantize(CENT, rounding=ROUND_HALF_UP)
    return ZERO if rounded == 0 else rounded


def validate_rate(rate: Number) -> Decimal:
    """A rate is a fraction between 0 and 1 inclusive (0.03 = 3%)."""
    value = to_decimal(rate)
    if value < 0 or value > 1:
        raise ValueError("A rate must be between 0 and 1 (for example 0.03 for 3%).")
    return value


def _adjustment(profit_loss: Number, rate: Number) -> Decimal:
    """Loss -> positive, win -> negative, zero -> 0 (see module docstring)."""
    pl = to_decimal(profit_loss)
    r = validate_rate(rate)
    if pl < 0:
        return money(-pl * r)
    if pl > 0:
        return money(-(pl * r))
    return ZERO


def personal_adjustment(profit_loss: Number, rate: Number = DEFAULT_PERSONAL_RATE) -> Decimal:
    """The user's own weekly bonus (+) or deduction (-)."""
    return _adjustment(profit_loss, rate)


def referral_adjustment(referred_profit_loss: Number, rate: Number = DEFAULT_REFERRAL_RATE) -> Decimal:
    """One referred user's contribution to their referrer: + if they lost,
    - if they won."""
    return _adjustment(referred_profit_loss, rate)


@dataclass(frozen=True)
class Settlement:
    """The full, separately-visible breakdown for one user in one period."""

    previous_balance: Decimal
    personal_adjustment: Decimal
    referral_adjustment: Decimal
    final_balance: Decimal
    payable_bonus: Decimal
    carry_forward_balance: Decimal


def settle_balance(
    previous_balance: Number,
    personal: Number,
    referral: Number,
) -> Settlement:
    """final = previous + personal + referral; positive -> payable,
    negative -> carried forward, zero -> nothing."""
    prev = money(previous_balance)
    pers = money(personal)
    ref = money(referral)
    final = money(prev + pers + ref)

    if final > 0:
        payable, carry = final, ZERO
    elif final < 0:
        payable, carry = ZERO, final
    else:
        payable, carry = ZERO, ZERO

    return Settlement(
        previous_balance=prev,
        personal_adjustment=pers,
        referral_adjustment=ref,
        final_balance=final,
        payable_bonus=payable,
        carry_forward_balance=carry,
    )


# --- Bonus-sheet figures: whole coins, L.B / R.B / T.B, LR surplus -----------------
#
# The bonus sheets show whole coins. Reference sheets (see tests/test_lr_bonus.py):
#     3% of 121,924 = 3,657.72 -> sheet L.B 3,658   (nearest coin)
#     3% of   4,003 =   120.09 -> sheet L.B   120
#     10% of     95 =     9.50 -> sheet R.B     9   (a tie goes DOWN)
#     total R.B = round(9.5 + 12,192.4) = 12,202    (the TOTAL is the rounded sum of the
#                                                    EXACT referral bonuses, not the sum of
#                                                    the rounded lines: 9 + 12,192 = 12,201)
# so coins() rounds to the nearest whole coin with ties going toward zero, and totals are
# taken over exact (unrounded) amounts. These functions are separate from the 2-decimal
# money() rules above, which keep driving the Win/Loss carry-forward unchanged.

COIN = Decimal("1")
NO_COINS = Decimal("0")


def coins(value: Number) -> Decimal:
    """Nearest whole coin, ties toward zero, never negative zero."""
    rounded = to_decimal(value).quantize(COIN, rounding=ROUND_HALF_DOWN)
    return NO_COINS if rounded == 0 else rounded


def exact_adjustment(profit_loss: Number, rate: Number) -> Decimal:
    """The same sign rule as _adjustment (loss -> +, win -> -) but UNROUNDED."""
    pl = to_decimal(profit_loss)
    r = validate_rate(rate)
    return -(pl * r) if pl != 0 else NO_COINS


def lr_surplus(previous_lr_bonus: Number, total_bonus: Number) -> Decimal:
    """LR Bonus Surplus = MAX(Previous LR Bonus - Current T.B, 0)."""
    surplus = to_decimal(previous_lr_bonus) - to_decimal(total_bonus)
    return surplus if surplus > 0 else NO_COINS
