"""
Bonus calculation orchestration.

This is the glue between validation (Step 4), the pure rules
(bonus_calculator.py) and Supabase — it contains no business rule itself.

For one report it:
  1. validates every row (a bad row is recorded as an error and skipped; it
     never stops the rest of the report);
  2. adds up each referrer's referral adjustment from the report's referral
     entries, separately from personal bonuses;
  3. looks up each user's carried-forward balance and cumulative report total
     from their most recent earlier calculated period; the report's figures are
     CUMULATIVE, so this week's actual win/loss = current total - previous total
     (previous = 0 when the user has no earlier report) and every percentage is
     applied to that difference, never to the lifetime total;
  4. settles each user:  final = previous + personal + referral
        final > 0  -> payable bonus
        final <= 0 -> payable 0, a negative final carries forward;
  5. saves the full breakdown on the row, fills in each referral entry's
     amount/adjustment, and appends one calculation_history line per user.

  6. (bonus sheets) works out the whole-coin figures — own L.B, referral-wise R.B, total R.B and
     T.B = own L.B + total R.B — beside the 2-decimal ones above, compares them with the values
     printed on the imported sheet (flagging, never overwriting, a difference), and records the
     LR Bonus ledger row (previous LR bonus, T.B, surplus). All of it is additive: the Win/Loss
     carry-forward figures above are computed exactly as before.

  7. FIRST REPORT: a user with no earlier report has no weekly difference to take. The admin chooses,
     per calculation, between "baseline" (the cumulative total is saved, the bonus is zero) and
     "calculate" (the percentage is applied to the whole first-report total). The calculation refuses
     to guess: with such users present and no choice made, it raises FirstReportChoiceRequired.
  8. ADMIN ROWS (Level = Admin) are the house account, not players: their source data is kept as
     imported, but they are marked 'excluded' and never get a bonus, a payable amount, a carry-forward,
     a referral effect or an LR ledger row.

Recalculating the same report gives the same numbers (it only reads EARLIER
reports for previous balances) and adds a new history run each time.
"""

import logging
import re
from datetime import datetime, timezone
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal
from typing import Dict, List, Optional, Set, Tuple
from uuid import uuid4

from supabase import Client

from app.schemas.bonus import BonusCalculationError, BonusResult
from app.schemas.report import ExtractedRecord
from app.schemas.validation import InvalidRecord
from app.services.bonus_calculator import (
    BASIS_ADMIN,
    BASIS_BASELINE,
    BASIS_FIRST_REPORT,
    BASIS_WEEKLY,
    FIRST_REPORT_BASELINE,
    FIRST_REPORT_MODES,
    NO_COINS,
    ZERO,
    coins,
    exact_adjustment,
    is_admin_level,
    lr_surplus,
    money,
    personal_adjustment,
    referral_adjustment,
    settle_balance,
    to_decimal,
)
from app.services.lr_service import derive_previous_lr, fetch_ledger_rows, save_ledger_rows
from app.services.referral_service import fetch_entry_rows
from app.services.reports_service import (
    INSERT_CHUNK,
    bonus_result_row_to_raw,
    chunked,
    default_row_reference,
    fetch_all,
    safe_error,
    to_bonus_result,
    update_calculation_status,
)
from app.services.settings_service import get_bonus_settings
from app.services.users_service import previous_state_detail, week_label
from app.services.validation import validate_record

logger = logging.getLogger("numberspeaks")

SAVE_WORKERS = 8  # parallel row-save requests during a calculation

# Figures cleared on an excluded (Admin) row so it can never count towards a payable total.
_EXCLUDED_NULLS = (
    "bonus_amount", "payable_bonus", "previous_report_total", "current_report_total", "weekly_change",
    "bonus_basis", "personal_rate_used", "personal_adjustment", "referral_adjustment", "previous_balance",
    "final_balance", "carry_forward_balance", "own_lb", "total_rb", "total_bonus",
)
ADMIN_EXCLUDED_FLAG = "Admin row: kept as imported but excluded from bonus, payable and carry-forward calculations."


class FirstReportChoiceRequired(Exception):
    """Some users have no earlier report and the admin has not yet chosen how to treat them."""

    def __init__(self, user_count: int, names: List[str]):
        super().__init__(f"{user_count} user(s) have no earlier report")
        self.user_count = user_count
        self.names = names


def split_players(rows: List[dict]) -> Tuple[List[dict], List[dict]]:
    """(players, admin_rows) — admin rows are identified by the user's Level."""
    players: List[dict] = []
    admins: List[dict] = []
    for row in rows:
        (admins if is_admin_level((row.get("users") or {}).get("level")) else players).append(row)
    return players, admins


def find_first_report_users(db: Client, owner_id: str, report: dict, player_ids: Set[str]) -> Set[str]:
    """Player user ids that have NO earlier calculated report to take a difference from."""
    if not player_ids:
        return set()
    previous, _sources, _earlier = previous_state_detail(db, owner_id, before_report=report, needed_user_ids=player_ids)
    return player_ids - set(previous)


_ID_NUMBER = re.compile(r"^\d{3,}")


def find_possible_renames(
    db: Client, owner_id: str, report: dict, first_ids: Set[str], report_user_ids: Set[str]
) -> Dict[str, str]:
    """
    {new user name: earlier user name} for a user with no earlier report whose ID starts with the same
    number as exactly ONE earlier user that is missing from this report — e.g. 744SHAKSHAIGAME vs the
    earlier 744MANU. It is a HINT for the admin (the same account may have been renamed in the PDF):
    nothing is linked or guessed automatically.
    """
    if not first_ids:
        return {}
    earlier_state, _sources, _earlier = previous_state_detail(db, owner_id, before_report=report)
    missing = set(earlier_state) - report_user_ids
    if not missing:
        return {}
    names = {
        u["id"]: u["name"]
        for u in fetch_all(
            lambda a, b: db.table("users").select("id, name").eq("owner_id", owner_id).order("id").range(a, b).execute()
        )
    }
    by_number: Dict[str, List[str]] = {}
    for uid in missing:
        match = _ID_NUMBER.match(names.get(uid, ""))
        if match:
            by_number.setdefault(match.group(), []).append(names[uid])
    hints: Dict[str, str] = {}
    for uid in first_ids:
        name = names.get(uid, "")
        match = _ID_NUMBER.match(name)
        if match and len(by_number.get(match.group(), [])) == 1:
            hints[name] = by_number[match.group()][0]
    return hints


def run_bonus_calculation(
    db: Client,
    owner_id: str,
    report: dict,
    rows: List[dict],
    first_report_mode: Optional[str] = None,
    *,
    dry_run: bool = False,
    previous_provider=None,
    entries_override: Optional[List[dict]] = None,
) -> Tuple[int, List[BonusResult], List[BonusCalculationError]]:
    """
    Validates, calculates and saves a bonus breakdown for each row of
    `report`. Returns (calculated_count, results, errors).

    `first_report_mode` ('baseline' | 'calculate') is how users with no earlier report are treated;
    it is required whenever there are such users (FirstReportChoiceRequired otherwise).

    The three keyword-only arguments exist for the Smart Date Correction PREVIEW and change nothing otherwise:
    `dry_run` computes exactly the same figures but writes nothing (no row, entry, history or ledger save);
    `previous_provider(needed_user_ids)` supplies the previous state (as previous_state_detail returns it) from
    an in-memory replay of the chain; `entries_override` replaces this report's stored referral entries.
    """
    if first_report_mode is not None and first_report_mode not in FIRST_REPORT_MODES:
        raise ValueError(f"first_report_mode must be one of {FIRST_REPORT_MODES}")
    report_id = report["id"]
    results: List[BonusResult] = []
    errors: List[BonusCalculationError] = []

    # --- 1. validate every row ------------------------------------------------
    valid: List[Tuple[dict, ExtractedRecord]] = []
    invalid_ids: List[str] = []  # persisted only after the first-report choice is known (no side effects before it)
    for row in rows:
        user = row.get("users") or {}
        user_name = user.get("name")
        bonus_result_id = row.get("id")

        raw = bonus_result_row_to_raw(row)
        outcome = validate_record(raw, default_row_reference(raw, 0))

        if outcome is None:
            continue  # blank/leftover-header row — ignored, consistent with Step 4

        if isinstance(outcome, InvalidRecord):
            errors.append(
                BonusCalculationError(bonus_result_id=bonus_result_id, user_name=user_name, issues=outcome.issues)
            )
            if bonus_result_id:
                invalid_ids.append(bonus_result_id)
            continue

        valid.append((row, outcome))

    # Admin rows are the house account: kept as imported, never calculated.
    admin_rows = [(row, rec) for row, rec in valid if is_admin_level((row.get("users") or {}).get("level"))]
    valid = [(row, rec) for row, rec in valid if not is_admin_level((row.get("users") or {}).get("level"))]
    now_ts = datetime.now(timezone.utc).isoformat()

    def persist_pre_calc_statuses() -> None:
        if dry_run:
            return
        for bonus_result_id in invalid_ids:
            try:
                update_calculation_status(db, owner_id, bonus_result_id, "invalid")
            except Exception as exc:  # noqa: BLE001
                logger.warning("Could not persist 'invalid' status for row %s: %s", bonus_result_id, safe_error(exc))
        for row, _rec in admin_rows:
            try:
                db.table("bonus_results").update(
                    {
                        **{col: None for col in _EXCLUDED_NULLS},
                        "calculation_status": "excluded",
                        "calc_basis": BASIS_ADMIN,
                        "calc_flags": [ADMIN_EXCLUDED_FLAG],
                        "calculated_at": now_ts,
                    }
                ).eq("owner_id", owner_id).eq("id", row["id"]).execute()
            except Exception as exc:  # noqa: BLE001
                logger.warning("Could not mark admin row %s as excluded: %s", row["id"], safe_error(exc))
                errors.append(
                    BonusCalculationError(
                        bonus_result_id=row["id"],
                        user_name=(row.get("users") or {}).get("name"),
                        issues=["Admin row could not be marked as excluded. Please calculate again."],
                    )
                )

    if not valid:
        persist_pre_calc_statuses()
        return 0, results, errors

    # --- 2. rates, referrals, previous balances --------------------------------
    settings = get_bonus_settings(db, owner_id)
    personal_rate = to_decimal(settings.personal_rate)

    current_total_by_user: Dict[str, Decimal] = {
        row["user_id"]: to_decimal(record.profit_loss) for row, record in valid
    }
    if previous_provider is not None:
        previous, previous_sources, earlier_reports = previous_provider(set(current_total_by_user))
    else:
        previous, previous_sources, earlier_reports = previous_state_detail(
            db,
            owner_id,
            before_report=report,
            needed_user_ids=set(current_total_by_user),
        )
    previous_report = earlier_reports[0] if earlier_reports else None

    # Users with no earlier report: the admin must say how to treat them (never guessed).
    first_time_users = {uid for uid in current_total_by_user if uid not in previous}
    names_by_user: Dict[str, str] = {
        row["user_id"]: (row.get("users") or {}).get("name", "") for row, _ in valid
    }
    if first_time_users and first_report_mode is None:
        raise FirstReportChoiceRequired(
            len(first_time_users), sorted(names_by_user[u] for u in first_time_users)[:10]
        )
    persist_pre_calc_statuses()
    baseline_users = first_time_users if first_report_mode == FIRST_REPORT_BASELINE else set()
    previous_ledger = (
        {r["user_id"]: r for r in fetch_ledger_rows(db, owner_id, previous_report["id"])} if previous_report else {}
    )
    existing_ledger = {r["user_id"]: r for r in fetch_ledger_rows(db, owner_id, report_id)}
    reports_by_id = {r["id"]: r for r in earlier_reports}
    # This week's actual win/loss: current cumulative total minus the previous one.
    # A baseline user has nothing to take a difference from: their week is 0 (the total is only saved).
    profit_loss_by_user: Dict[str, Decimal] = {
        uid: ZERO if uid in baseline_users else money(total - previous.get(uid, (ZERO, ZERO))[1])
        for uid, total in current_total_by_user.items()
    }

    referral_by_referrer: Dict[str, Decimal] = {}
    exact_rb_by_referrer: Dict[str, Decimal] = {}
    entry_updates: List[Tuple[str, Decimal, Decimal, Decimal]] = []
    for entry in entries_override if entries_override is not None else fetch_entry_rows(db, owner_id, report_id):
        referrer_id = entry["referrer_user_id"]
        referred_id = entry["referred_user_id"]
        manual = entry.get("manual_amount")
        if referrer_id not in profit_loss_by_user or (manual is None and referred_id not in profit_loss_by_user):
            errors.append(
                BonusCalculationError(
                    bonus_result_id=None,
                    user_name=names_by_user.get(referrer_id),
                    issues=[
                        "A referral entry was skipped because the referrer or the referred user "
                        "does not have a valid player row in this report (Admin rows are excluded)."
                    ],
                )
            )
            continue
        referred_pl = to_decimal(manual) if manual is not None else profit_loss_by_user[referred_id]
        adjustment = referral_adjustment(referred_pl, entry["rate"])
        referral_by_referrer[referrer_id] = money(referral_by_referrer.get(referrer_id, ZERO) + adjustment)
        # Whole-coin R.B for this referral; the TOTAL is rounded from the exact amounts (as the sheets do).
        exact = exact_adjustment(referred_pl, entry["rate"])
        exact_rb_by_referrer[referrer_id] = exact_rb_by_referrer.get(referrer_id, NO_COINS) + exact
        entry_updates.append((entry["id"], referred_pl, adjustment, coins(exact)))

    # --- 3. settle + save each user ----------------------------------------------
    run_id = str(uuid4())
    now = now_ts
    history_rows: List[dict] = []
    calculated = 0

    # Compute every row's figures first (pure, no I/O), then save them with a
    # few parallel requests: one sequential round trip per user is what made a
    # large report exceed the app's request timeout.
    planned: List[Tuple[dict, ExtractedRecord, dict, object, dict]] = []
    for row, record in valid:
        user_id = row["user_id"]

        previous_total = previous.get(user_id, (ZERO, ZERO))[1]
        weekly_change = profit_loss_by_user[user_id]
        if user_id in baseline_users:
            basis = BASIS_BASELINE
        elif user_id in first_time_users:
            basis = BASIS_FIRST_REPORT
        else:
            basis = BASIS_WEEKLY
        personal = personal_adjustment(weekly_change, personal_rate)
        settlement = settle_balance(
            previous.get(user_id, (ZERO, ZERO))[0],
            personal,
            referral_by_referrer.get(user_id, ZERO),
        )

        # --- bonus-sheet figures (whole coins) --------------------------------------------
        own_lb = coins(exact_adjustment(weekly_change, personal_rate))
        total_rb = coins(exact_rb_by_referrer.get(user_id, NO_COINS))
        total_bonus = own_lb + total_rb
        flags: List[str] = []
        for label, key, computed in (
            ("L.B", "source_own_lb", own_lb),
            ("R.B", "source_total_rb", total_rb),
            ("T.B", "source_total_bonus", total_bonus),
        ):
            printed = row.get(key)
            if printed is not None and to_decimal(printed) != computed:
                flags.append(
                    f"{label} on the sheet is {_coins_text(printed)} but the calculated {label} is "
                    f"{_coins_text(computed)}. The sheet value is kept as imported."
                )
        if basis == BASIS_BASELINE:
            flags.append(
                "Baseline report: there is no earlier report for this client, so the cumulative total was "
                "saved and no bonus was generated. Bonuses start from the next report."
            )
        source_report_id = previous_sources.get(user_id)
        if previous_report is not None and source_report_id and source_report_id != previous_report["id"]:
            older = reports_by_id.get(source_report_id) or {}
            flags.append(
                "No calculated row in the previous report for this client, so the previous P/L and balance "
                f"come from an older report ({week_label(older) or older.get('file_name') or 'earlier week'})."
            )

        existing = existing_ledger.get(user_id)
        if existing is not None and existing.get("previous_lr_source") == "manual":
            previous_lr, previous_lr_source = to_decimal(existing["previous_lr_bonus"]), "manual"
        else:
            previous_lr, previous_lr_source = derive_previous_lr(previous_report, previous_ledger, user_id)
        if previous_lr_source == "missing":
            flags.append(
                "No LR Bonus entry for this client in the previous report, so Previous LR Bonus is 0. "
                "Enter it manually if it should be something else."
            )
        lr = {
            "user_id": user_id,
            "previous_lr_bonus": float(previous_lr),
            "previous_lr_source": previous_lr_source,
            "total_bonus": float(total_bonus),
            "lr_surplus": float(lr_surplus(previous_lr, total_bonus)),
        }

        update = {
            # bonus_amount is what the rest of the system already reads: it
            # now means "the final PAYABLE bonus" (never negative).
            "bonus_amount": float(settlement.payable_bonus),
            "payable_bonus": float(settlement.payable_bonus),
            # a baseline row has no previous total at all (None); a first report calculated on its
            # full total keeps the original behaviour: previous total 0
            "previous_report_total": None if user_id in baseline_users else float(previous_total),
            "calc_basis": basis,
            # audit: the report the previous total came from (None for a first report)
            "previous_report_id": None if user_id in first_time_users else previous_sources.get(user_id),
            "current_report_total": float(current_total_by_user[user_id]),
            "weekly_change": float(weekly_change),
            "bonus_basis": float(weekly_change),
            "personal_rate_used": float(personal_rate),
            "personal_adjustment": float(settlement.personal_adjustment),
            "referral_adjustment": float(settlement.referral_adjustment),
            "previous_balance": float(settlement.previous_balance),
            "final_balance": float(settlement.final_balance),
            "carry_forward_balance": float(settlement.carry_forward_balance),
            "own_lb": float(own_lb),
            "total_rb": float(total_rb),
            "total_bonus": float(total_bonus),
            "calc_flags": flags,
            "calculation_status": "calculated",
            "calculated_at": now,
        }
        planned.append((row, record, update, settlement, lr))

    if dry_run:
        # Same figures, nothing saved: the rows are only used to build the answer.
        for row, _record, update, _settlement, _lr in planned:
            row.update(update)
            results.append(to_bonus_result(row))
        return len(planned), results, errors

    def save_row(item: Tuple[dict, ExtractedRecord, dict, object, dict]) -> Optional[Exception]:
        row, _record, update, _settlement, _lr = item
        try:
            db.table("bonus_results").update(update).eq("owner_id", owner_id).eq("id", row["id"]).execute()
            return None
        except Exception as exc:  # noqa: BLE001
            return exc

    with ThreadPoolExecutor(max_workers=SAVE_WORKERS) as pool:
        save_errors = list(pool.map(save_row, planned))

    ledger_items: List[dict] = []
    basis_by_row = {item[0]["id"]: item[2]["calc_basis"] for item in planned}
    for (row, record, update, settlement, lr), save_error in zip(planned, save_errors):
        user_id = row["user_id"]
        bonus_result_id = row["id"]
        user_name = (row.get("users") or {}).get("name")

        if save_error is not None:
            logger.warning("Could not save bonus for row %s: %s", bonus_result_id, safe_error(save_error))
            errors.append(
                BonusCalculationError(
                    bonus_result_id=bonus_result_id,
                    user_name=user_name,
                    issues=["Calculated but could not be saved. Please calculate again."],
                )
            )
            continue

        calculated += 1
        ledger_items.append(lr)
        row.update(update)
        results.append(to_bonus_result(row))
        history_rows.append(
            {
                "owner_id": owner_id,
                "run_id": run_id,
                "report_id": report_id,
                "bonus_result_id": bonus_result_id,
                "user_id": user_id,
                "profit_loss": float(to_decimal(record.profit_loss)),
                "previous_report_total": update["previous_report_total"],
                "calc_basis": basis_by_row[bonus_result_id],
                "weekly_change": update["weekly_change"],
                "personal_rate": float(personal_rate),
                "personal_adjustment": float(settlement.personal_adjustment),
                "referral_adjustment": float(settlement.referral_adjustment),
                "previous_balance": float(settlement.previous_balance),
                "final_balance": float(settlement.final_balance),
                "payable_bonus": float(settlement.payable_bonus),
                "carry_forward_balance": float(settlement.carry_forward_balance),
                "own_lb": update["own_lb"],
                "total_rb": update["total_rb"],
                "total_bonus": update["total_bonus"],
                "calculated_at": now,
            }
        )

    # --- 4. referral entries + history (best effort, reported if they fail) ----------
    for entry_id, amount, adjustment, rb_coins in entry_updates:
        try:
            db.table("referral_entries").update(
                {
                    "amount": float(amount),
                    "adjustment": float(adjustment),
                    "rb_coins": float(rb_coins),
                    "calculated_at": now,
                }
            ).eq("owner_id", owner_id).eq("id", entry_id).execute()
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not save referral entry %s: %s", entry_id, safe_error(exc))
            errors.append(
                BonusCalculationError(
                    bonus_result_id=None,
                    user_name=None,
                    issues=["A referral entry was applied but its amount could not be saved. Please calculate again."],
                )
            )

    for chunk in chunked(history_rows, INSERT_CHUNK):
        try:
            db.table("calculation_history").insert(chunk).execute()
        except Exception as exc:  # noqa: BLE001
            logger.warning("Could not save calculation history: %s", safe_error(exc))
            errors.append(
                BonusCalculationError(
                    bonus_result_id=None,
                    user_name=None,
                    issues=["Bonuses were saved but part of the calculation history could not be recorded."],
                )
            )

    # --- 5. LR Bonus ledger (separate from the carry-forward above) ---------------------
    for message in save_ledger_rows(db, owner_id, report_id, ledger_items, existing_ledger, now):
        errors.append(BonusCalculationError(bonus_result_id=None, user_name=None, issues=[message]))

    return calculated, results, errors


def _coins_text(value) -> str:
    """A whole-coin amount for a message: 12322, not 12322.0."""
    return format(to_decimal(value).normalize(), "f")
