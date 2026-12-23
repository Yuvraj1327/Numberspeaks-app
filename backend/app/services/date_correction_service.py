"""
Smart Date Correction: change a weekly report's dates AND keep every calculation that depends on them right.

Why it exists
-------------
A week's dates are not only a label. Two things are derived from them:

* WEEK ORDER - each week's "previous balance" and "previous total" come from the week dated before it, so moving a
  week past another changes the weekly win/loss and the carried-forward balance of every week from there on.
* REFERRAL ELIGIBILITY - a standing referral applies from / until a week, so a new date can switch it on or off
  for this week.

The old PATCH /period therefore refused such changes. This module turns the refusal into a reviewed workflow:

1. plan()      what the change would touch: crossed weeks, referrals that flip, the weeks that must be
               recalculated (this one and every later calculated week, in the NEW chronological order), and
               anything that makes it impossible (a duplicate period, an uncalculated week in the chain, ...).
2. simulate()  the old-vs-new figures for every affected week and user. It runs the REAL calculation engine in
               dry-run mode on an in-memory replay of the chain, so the preview cannot disagree with the result.
               Nothing is written.
3. apply()     on confirmation: writes the dates (+ the existing audit row), removes the link-made referral
               entries that no longer apply, reopens the affected weeks and recalculates them oldest to newest with
               the normal calculation. Every recalculation appends a new calculation_history run, so the previous
               versions stay. A correction log, the per-user before/after and the transfer adjustments are saved.

Transferred bonuses
-------------------
lr_bonus_ledger.actual_transferred is what the admin recorded as already sent. It is never edited here. For a user
who has coins on record and whose total bonus (T.B) changed, the difference (new - old) is written to
date_correction_adjustments instead: positive = still owed, negative = over-paid.

The upload time (reports.uploaded_at) is never written.
"""

import copy
import hashlib
import json
import logging
from dataclasses import dataclass, field
from typing import Callable, Dict, List, Optional, Tuple

from fastapi import HTTPException, status
from supabase import Client

from app.schemas.date_correction import (
    AdjustmentOut,
    AffectedReport,
    CorrectionBlocker,
    CorrectionHistoryItem,
    CorrectionPreview,
    CorrectionResult,
    FirstReportChoice,
    ReferralChange,
    UserChange,
)
from app.services import referral_service, report_period_service, rm_surplus_service
from app.services.bonus_calculator import BASIS_BASELINE, BASIS_FIRST_REPORT, FIRST_REPORT_MODES
from app.services.bonus_service import FirstReportChoiceRequired, run_bonus_calculation
from app.services.carry_forward_service import ist_now, TIMEZONE_NAME
from app.services.lr_service import fetch_ledger_rows
from app.services.report_locks import report_busy_guard
from app.services.reports_service import (
    INSERT_CHUNK,
    chunked,
    fetch_all,
    get_bonus_results_for_report,
    list_reports,
    report_sort_key,
    safe_error,
    update_report_status,
)
from app.services.users_service import blocking_previous_report, previous_state_detail, week_label

logger = logging.getLogger("numberspeaks")

MAX_PREVIEW_ROWS = 300
TRACKED = ("weekly_change", "previous_balance", "referral_adjustment", "payable_bonus", "total_bonus")
EPS = 0.005


def _num(value) -> Optional[float]:
    return None if value is None else round(float(value), 2)


def _differs(a, b) -> bool:
    if a is None or b is None:
        return (a is None) != (b is None)
    return abs(float(a) - float(b)) >= EPS


def _label(report: dict) -> str:
    return week_label(report) or f"'{report.get('file_name') or 'a report'}'"


def _conflict(code: str, detail: str) -> HTTPException:
    return HTTPException(status_code=status.HTTP_409_CONFLICT, detail=detail, headers={"X-Error-Code": code})


# --- 1. plan --------------------------------------------------------------------------------------------------


@dataclass
class Plan:
    report: dict
    moved: dict
    start: str
    end: str
    order_changed: bool = False
    crossed: List[dict] = field(default_factory=list)
    flips: List[dict] = field(default_factory=list)  # standing referrals whose eligibility changes for this week
    affected: List[dict] = field(default_factory=list)  # calculated weeks to recalculate, oldest first (new order)
    blockers: List[CorrectionBlocker] = field(default_factory=list)
    new_reports: List[dict] = field(default_factory=list)

    @property
    def removed_links(self) -> List[dict]:
        return [f for f in self.flips if f["effect"] == "removed"]

    @property
    def needs_confirmation(self) -> bool:
        return bool(self.order_changed or self.flips or self.affected)


def make_plan(db: Client, owner_id: str, report: dict, start: str, end: str) -> Plan:
    if report.get("period_start") == start and report.get("period_end") == end:
        raise HTTPException(status_code=422, detail="These are already this report's dates; nothing to change.")
    reports = list_reports(db, owner_id)
    moved = {**report, "period_start": start, "period_end": end}
    plan = Plan(report=report, moved=moved, start=start, end=end)
    plan.new_reports = [moved if r["id"] == report["id"] else r for r in reports]

    twin = next(
        (r for r in reports if r["id"] != report["id"] and r.get("period_start") == start and r.get("period_end") == end),
        None,
    )
    if twin is not None:
        plan.blockers.append(
            CorrectionBlocker(
                code="period_exists",
                message=f"A report for {_label(twin)} already exists with exactly these dates. "
                "Change the start or the end by at least a day.",
            )
        )

    plan.crossed = report_period_service.crossed_reports(reports, report, moved)
    plan.order_changed = bool(plan.crossed)
    completed_moved = report.get("status") == "completed"

    if plan.order_changed and not completed_moved:
        who = next((r for r in plan.crossed if r.get("status") == "completed"), None)
        if who is not None:
            plan.blockers.append(
                CorrectionBlocker(
                    code="period_order_locked",
                    message=(
                        f"This week has not been calculated, and these dates would put it before {_label(who)}, which "
                        "has been. It could not be calculated there without making that week's saved figures "
                        "wrong. Calculate this week first, or keep it after that week."
                    ),
                )
            )

    names = referral_service.all_user_names(db, owner_id)
    for link in referral_service.fetch_link_rows(db, owner_id):
        before = referral_service.link_applies(link, report)
        after = referral_service.link_applies(link, moved)
        if before != after:
            rate = link.get("rate")
            plan.flips.append(
                {
                    "link_id": link["id"],
                    "referrer_user_id": link["referrer_user_id"],
                    "referrer_name": names.get(link["referrer_user_id"]),
                    "referred_user_id": link["referred_user_id"],
                    "referred_name": names.get(link["referred_user_id"]),
                    "rate": None if rate is None else float(rate),
                    "effect": "removed" if before else "added",
                }
            )

    asc_old = sorted(reports, key=report_sort_key)
    asc_new = sorted(plan.new_reports, key=report_sort_key)
    old_idx = next(i for i, r in enumerate(asc_old) if r["id"] == report["id"])
    new_idx = next(i for i, r in enumerate(asc_new) if r["id"] == report["id"])
    if completed_moved and (plan.order_changed or plan.flips):
        lo = min(old_idx, new_idx) if plan.order_changed else new_idx
        plan.affected = [r for r in asc_new[lo:] if r.get("status") == "completed"]
        for r in plan.affected:
            pending = blocking_previous_report(db, owner_id, r, reports=plan.new_reports)
            if pending is not None:
                plan.blockers.append(
                    CorrectionBlocker(
                        code="previous_report_not_calculated",
                        message=(
                            f"With these dates {_label(pending)} (not calculated) would sit before {_label(r)}, so "
                            f"{_label(r)} could not be recalculated correctly. Calculate or delete {_label(pending)} first."
                        ),
                    )
                )
                break
    return plan


# --- 2. simulate (dry run of the real engine on an in-memory replay of the chain) ------------------------------


@dataclass
class Simulated:
    report: dict
    old: Dict[str, dict]  # user_id -> stored figures BEFORE
    new: Dict[str, dict]  # user_id -> figures AFTER
    names: Dict[str, str]
    transferred: Dict[str, float]
    mode: Optional[str]


@dataclass
class Simulation:
    reports: List[Simulated] = field(default_factory=list)
    choice: Optional[FirstReportChoice] = None


def _inferred_mode(rows: List[dict]) -> Optional[str]:
    """How the first-report users of this week were treated when it was calculated (never re-guessed)."""
    bases = {r.get("calc_basis") for r in rows}
    if BASIS_BASELINE in bases:
        return "baseline"
    if BASIS_FIRST_REPORT in bases:
        return "calculate"
    return None


def _figures(row) -> dict:
    get = row.get if isinstance(row, dict) else lambda k: getattr(row, k, None)
    return {k: _num(get(k)) for k in TRACKED}


def _simulated_entries(db: Client, owner_id: str, plan: Plan, report: dict, present: set) -> Optional[List[dict]]:
    """The moved week's referral entries as they will be after the correction (None = unchanged)."""
    if report["id"] != plan.report["id"] or not plan.flips:
        return None
    entries = referral_service.fetch_entry_rows(db, owner_id, report["id"])
    gone = {f["link_id"] for f in plan.removed_links}
    entries = [e for e in entries if e.get("link_id") not in gone]
    have = {e["referred_user_id"] for e in entries}
    links = {l["id"]: l for l in referral_service.fetch_link_rows(db, owner_id)}
    for flip in plan.flips:
        if flip["effect"] != "added":
            continue
        link = links[flip["link_id"]]
        referrer, referred = link["referrer_user_id"], link["referred_user_id"]
        if referred in have or referrer not in present or referred not in present:
            continue
        rate = link.get("rate")
        if rate is None:
            rate = referral_service._default_rate(db, owner_id, referrer)  # noqa: SLF001 - same default as apply_links
        entries.append(
            {"id": f"sim-{link['id']}", "referrer_user_id": referrer, "referred_user_id": referred,
             "rate": float(rate), "manual_amount": None, "link_id": link["id"]}
        )
        have.add(referred)
    return entries


def simulate(db: Client, owner_id: str, plan: Plan, first_report_mode: Optional[str]) -> Simulation:
    sim = Simulation()
    replayed: Dict[str, List[dict]] = {}

    def rows_for(report: dict) -> List[dict]:
        if report["id"] in replayed:
            return replayed[report["id"]]
        return fetch_all(
            lambda a, b, rid=report["id"]: db.table("bonus_results")
            .select("user_id, carry_forward_balance, profit_loss")
            .eq("owner_id", owner_id)
            .eq("report_id", rid)
            .eq("calculation_status", "calculated")
            .order("id")
            .range(a, b)
            .execute()
        )

    for report in plan.affected:
        rows = get_bonus_results_for_report(db, owner_id, report["id"])
        old = {r["user_id"]: _figures(r) for r in rows if r.get("calculation_status") == "calculated"}
        names = {r["user_id"]: (r.get("users") or {}).get("name", "") for r in rows}
        ledger = {r["user_id"]: r for r in fetch_ledger_rows(db, owner_id, report["id"])}
        transferred = {
            u: float(r["actual_transferred"]) for u, r in ledger.items() if r.get("actual_transferred") is not None
        }
        mode = _inferred_mode(rows) or first_report_mode
        entries = _simulated_entries(db, owner_id, plan, report, {r["user_id"] for r in rows})

        def provider(ids, report=report):
            return previous_state_detail(
                db, owner_id, before_report=report, needed_user_ids=ids, reports=plan.new_reports, rows_for=rows_for
            )

        try:
            _count, results, _errors = run_bonus_calculation(
                db, owner_id, copy.deepcopy(report), copy.deepcopy(rows), mode,
                dry_run=True, previous_provider=provider, entries_override=entries,
            )
        except FirstReportChoiceRequired as exc:
            sim.choice = FirstReportChoice(
                required=True, report_label=_label(report), user_count=exc.user_count, names=exc.names
            )
            return sim
        replayed[report["id"]] = [
            {"user_id": r.user_id, "carry_forward_balance": r.carry_forward_balance, "profit_loss": r.profit_loss}
            for r in results
        ]
        new = {r.user_id: _figures(r) for r in results}
        sim.reports.append(Simulated(report, old, new, names, transferred, mode))
    return sim


# --- preview ---------------------------------------------------------------------------------------------------


def _changes_of(sim: Simulation) -> List[UserChange]:
    out: List[UserChange] = []
    for item in sim.reports:
        label = _label(item.report)
        for uid in sorted(set(item.old) | set(item.new)):
            old, new = item.old.get(uid), item.new.get(uid)
            if old is not None and new is not None and not any(_differs(old[k], new[k]) for k in TRACKED):
                continue
            moved_t = item.transferred.get(uid)
            o_tb = (old or {}).get("total_bonus")
            n_tb = (new or {}).get("total_bonus")
            adj = None
            if moved_t is not None and moved_t > 0 and o_tb is not None and n_tb is not None and _differs(o_tb, n_tb):
                adj = round(n_tb - o_tb, 2)
            out.append(
                UserChange(
                    report_id=item.report["id"], week_label=label, user_id=uid, user_name=item.names.get(uid, ""),
                    **{f"old_{k}": (old or {}).get(k) for k in TRACKED},
                    **{f"new_{k}": (new or {}).get(k) for k in TRACKED},
                    actual_transferred=moved_t, adjustment_required=adj,
                )
            )
    return out


def _token(plan: Plan, changes: List[UserChange], rm_changes=()) -> str:
    body = {
        "rm": [c.model_dump() for c in rm_changes],
        "report": plan.report["id"], "start": plan.start, "end": plan.end,
        "affected": [r["id"] for r in plan.affected],
        "flips": sorted((f["link_id"], f["effect"]) for f in plan.flips),
        "changes": [c.model_dump() for c in changes],
    }
    return hashlib.sha256(json.dumps(body, sort_keys=True, default=str).encode()).hexdigest()[:32]


def build_preview(db: Client, owner_id: str, report: dict, start: str, end: str, first_report_mode: Optional[str]) -> Tuple[CorrectionPreview, Plan, Simulation]:
    if first_report_mode is not None and first_report_mode not in FIRST_REPORT_MODES:
        raise HTTPException(status_code=422, detail=f"first_report_mode must be one of {list(FIRST_REPORT_MODES)}")
    plan = make_plan(db, owner_id, report, start, end)
    preview = CorrectionPreview(
        report_id=report["id"], old_period_start=report.get("period_start"), old_period_end=report.get("period_end"),
        new_period_start=start, new_period_end=end, blocked=bool(plan.blockers), blockers=plan.blockers,
        needs_confirmation=plan.needs_confirmation, order_changed=plan.order_changed,
        moved_past=[_label(r) for r in sorted(plan.crossed, key=report_sort_key)],
        referral_changes=[ReferralChange(**f) for f in plan.flips],
    )
    sim = Simulation()
    if plan.blockers or not plan.affected:
        if not plan.blockers:
            preview.preview_token = _token(plan, [])
        return preview, plan, sim

    sim = simulate(db, owner_id, plan, first_report_mode)
    if sim.choice is not None:
        preview.first_report_choice = sim.choice
        return preview, plan, sim

    changes = _changes_of(sim)
    by_report: Dict[str, List[UserChange]] = {}
    for c in changes:
        by_report.setdefault(c.report_id, []).append(c)
    affected = []
    for item in sim.reports:
        mine = by_report.get(item.report["id"], [])
        old_total = round(sum(f["payable_bonus"] or 0 for f in item.old.values()), 2)
        new_total = round(sum(f["payable_bonus"] or 0 for f in item.new.values()), 2)
        affected.append(
            AffectedReport(
                report_id=item.report["id"], label=_label(item.report), is_moved=item.report["id"] == report["id"],
                old_total_payable=old_total, new_total_payable=new_total, users_changed=len(mine),
                transferred_users_affected=sum(1 for c in mine if c.adjustment_required is not None),
            )
        )
    preview.affected_reports = affected
    preview.user_changes_total = len(changes)
    preview.transferred_users_affected = sum(1 for c in changes if c.adjustment_required is not None)
    ranked = sorted(
        changes,
        key=lambda c: (c.adjustment_required is None, -abs((c.new_payable_bonus or 0) - (c.old_payable_bonus or 0))
                       - abs((c.new_total_bonus or 0) - (c.old_total_bonus or 0))),
    )
    preview.user_changes = ranked[:MAX_PREVIEW_ROWS]
    preview.user_changes_truncated = len(changes) > MAX_PREVIEW_ROWS

    # RM running surplus: the same recalculated T.B, replayed through the ledger in the NEW week order (read-only).
    rm_changes = rm_surplus_service.preview_correction_impact(
        db, owner_id, list_reports(db, owner_id), plan.new_reports,
        {item.report["id"]: {uid: f.get("total_bonus") for uid, f in item.new.items()} for item in sim.reports},
    )
    preview.rm_surplus_changes = rm_changes[:MAX_PREVIEW_ROWS]
    preview.rm_surplus_changes_total = len(rm_changes)
    preview.rm_surplus_changes_truncated = len(rm_changes) > MAX_PREVIEW_ROWS
    preview.preview_token = _token(plan, changes, rm_changes)
    return preview, plan, sim


# --- 3. apply --------------------------------------------------------------------------------------------------


def apply_correction(
    db: Client,
    owner_id: str,
    report: dict,
    start: str,
    end: str,
    *,
    confirm: bool,
    preview_token: Optional[str],
    first_report_mode: Optional[str],
    calculate_fn: Callable[[Client, str, str, Optional[str]], object],
) -> CorrectionResult:
    with report_busy_guard(f"correction:{owner_id}", "date correction"):
        preview, plan, sim = build_preview(db, owner_id, report, start, end, first_report_mode)
        if plan.blockers:
            first = plan.blockers[0]
            raise _conflict(first.code, first.message)

        if not plan.needs_confirmation:  # a plain label correction: nothing else depends on it
            updated = report_period_service.change_period(db, owner_id, report, start, end, allow_recalculation=True)
            return CorrectionResult(status="applied", report_id=report["id"], new_period_start=start, new_period_end=end,
                                    message="Dates updated. No figure depends on them, so nothing was recalculated.")

        if sim.choice is not None:
            raise HTTPException(
                status_code=422, detail="Choose how to treat the clients that have no earlier report.",
                headers={"X-Error-Code": "first_report_choice_required"},
            )
        if not confirm:
            raise HTTPException(status_code=422, detail="Review the changes and confirm to save and recalculate.",
                                headers={"X-Error-Code": "confirmation_required"})
        if preview_token != preview.preview_token:
            raise _conflict("preview_stale", "The figures changed since you reviewed them. Review the changes again.")

        changes_before = {(item.report["id"]): item for item in sim.reports}

        # 1. the dates (+ the existing audit row; the upload time is never touched)
        report_period_service.change_period(db, owner_id, report, start, end, allow_recalculation=True)

        # 2. referral entries that came from a standing link that no longer applies to this week
        if plan.removed_links:
            gone = {f["link_id"] for f in plan.removed_links}
            for entry in referral_service.fetch_entry_rows(db, owner_id, report["id"]):
                if entry.get("link_id") in gone:
                    db.table("referral_entries").delete().eq("owner_id", owner_id).eq("id", entry["id"]).execute()

        correction_id = _insert_correction(db, owner_id, report, start, end, plan, first_report_mode)

        # 3. reopen every affected week, then recalculate oldest to newest with the normal calculation
        for r in plan.affected:
            update_report_status(db, owner_id, r["id"], "validated")
        done: List[dict] = []
        error: Optional[str] = None
        for item in sim.reports:
            rid = item.report["id"]
            try:
                with report_busy_guard(rid, "recalculation"):
                    calculate_fn(db, owner_id, rid, item.mode)
                done.append(item.report)
            except HTTPException as exc:
                error = f"{_label(item.report)}: {exc.detail}"
                break
            except Exception as exc:  # noqa: BLE001
                logger.exception("Date correction: recalculation of %s failed", rid)
                error = f"{_label(item.report)}: {safe_error(exc)}"
                break

        lines, adjustments, affected_out = _record_results(db, owner_id, correction_id, changes_before, done)
        status_text = "applied" if error is None else "partial"
        db.table("report_date_corrections").update(
            {"status": status_text, "error": error, "affected_reports": [a.model_dump() for a in affected_out]}
        ).eq("owner_id", owner_id).eq("id", correction_id).execute()

        if error is not None:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail=(
                    f"The dates were saved but the recalculation stopped at {error} The weeks that were not "
                    "recalculated are reopened: calculate them (oldest first) to finish."
                ),
                headers={"X-Error-Code": "recalculation_incomplete"},
            )
        return CorrectionResult(
            correction_id=correction_id, status=status_text, report_id=report["id"], new_period_start=start,
            new_period_end=end, recalculated_reports=affected_out, adjustments=adjustments,
            message=(
                f"Dates saved and {len(affected_out)} week(s) recalculated."
                + (f" {len(adjustments)} user(s) with transfers need an adjustment." if adjustments else "")
            ),
        )


def _insert_correction(db, owner_id, report, start, end, plan: Plan, mode) -> str:
    row = (
        db.table("report_date_corrections")
        .insert(
            {
                "owner_id": owner_id, "report_id": report["id"],
                "old_period_start": report.get("period_start"), "old_period_end": report.get("period_end"),
                "new_period_start": start, "new_period_end": end, "order_changed": plan.order_changed,
                "referral_changes": plan.flips, "affected_reports": [],
                "first_report_mode": mode, "status": "partial",  # becomes 'applied' only when everything finished
                "created_at": ist_now().isoformat(), "created_timezone": TIMEZONE_NAME,
            }
        )
        .execute()
        .data[0]
    )
    return row["id"]


def _record_results(db, owner_id, correction_id, before: Dict[str, Simulated], done: List[dict]):
    """Saves the REAL before/after (read back from the recalculated rows), the adjustments and the summary."""
    lines, adjustments, affected = [], [], []
    for report in done:
        item = before[report["id"]]
        rows = get_bonus_results_for_report(db, owner_id, report["id"])
        new = {r["user_id"]: _figures(r) for r in rows if r.get("calculation_status") == "calculated"}
        label = _label(report)
        users_changed = 0
        for uid in sorted(set(item.old) | set(new)):
            old_f, new_f = item.old.get(uid), new.get(uid)
            if old_f is not None and new_f is not None and not any(_differs(old_f[k], new_f[k]) for k in TRACKED):
                continue
            users_changed += 1
            lines.append(
                {
                    "owner_id": owner_id, "correction_id": correction_id, "report_id": report["id"], "user_id": uid,
                    **{f"old_{k}": (old_f or {}).get(k) for k in TRACKED},
                    **{f"new_{k}": (new_f or {}).get(k) for k in TRACKED},
                }
            )
            sent = item.transferred.get(uid)
            o_tb, n_tb = (old_f or {}).get("total_bonus"), (new_f or {}).get("total_bonus")
            if sent is not None and sent > 0 and o_tb is not None and n_tb is not None and _differs(o_tb, n_tb):
                adjustments.append(
                    {
                        "owner_id": owner_id, "correction_id": correction_id, "report_id": report["id"], "user_id": uid,
                        "actual_transferred": sent, "old_total_bonus": o_tb, "new_total_bonus": n_tb,
                        "adjustment_required": round(n_tb - o_tb, 2),
                        "_name": item.names.get(uid, ""), "_label": label,
                    }
                )
        affected.append(
            AffectedReport(
                report_id=report["id"], label=label, is_moved=False,
                old_total_payable=round(sum(f["payable_bonus"] or 0 for f in item.old.values()), 2),
                new_total_payable=round(sum(f["payable_bonus"] or 0 for f in new.values()), 2),
                users_changed=users_changed,
                transferred_users_affected=sum(1 for a in adjustments if a["report_id"] == report["id"]),
            )
        )
    for chunk in chunked(lines, INSERT_CHUNK):
        db.table("report_date_correction_lines").insert(chunk).execute()
    stored = [{k: v for k, v in a.items() if not k.startswith("_")} for a in adjustments]
    for chunk in chunked(stored, INSERT_CHUNK):
        db.table("date_correction_adjustments").insert(chunk).execute()
    out = [
        AdjustmentOut(
            report_id=a["report_id"], week_label=a["_label"], user_id=a["user_id"], user_name=a["_name"],
            actual_transferred=a["actual_transferred"], old_total_bonus=a["old_total_bonus"],
            new_total_bonus=a["new_total_bonus"], adjustment_required=a["adjustment_required"],
        )
        for a in adjustments
    ]
    return lines, out, affected


# --- history ---------------------------------------------------------------------------------------------------


def correction_history(db: Client, owner_id: str, report_id: str) -> List[CorrectionHistoryItem]:
    rows = (
        db.table("report_date_corrections").select("*").eq("owner_id", owner_id).eq("report_id", report_id)
        .order("created_at").execute().data or []
    )
    if not rows:
        return []
    ids = [r["id"] for r in rows]
    adj_rows = [a for a in (db.table("date_correction_adjustments").select("*").eq("owner_id", owner_id)
                            .in_("correction_id", ids).execute().data or [])]
    reports = {r["id"]: r for r in list_reports(db, owner_id)}
    users = {u["id"]: u.get("name", "") for u in fetch_all(
        lambda a, b: db.table("users").select("id, name").eq("owner_id", owner_id).order("id").range(a, b).execute())}
    by_corr: Dict[str, List[AdjustmentOut]] = {}
    for a in adj_rows:
        by_corr.setdefault(a["correction_id"], []).append(
            AdjustmentOut(
                report_id=a["report_id"], week_label=_label(reports.get(a["report_id"], {})), user_id=a["user_id"],
                user_name=users.get(a["user_id"], ""), actual_transferred=float(a["actual_transferred"]),
                old_total_bonus=float(a["old_total_bonus"]), new_total_bonus=float(a["new_total_bonus"]),
                adjustment_required=float(a["adjustment_required"]),
            )
        )
    return [
        CorrectionHistoryItem(
            correction_id=r["id"], created_at=r.get("created_at"), old_period_start=r.get("old_period_start"),
            old_period_end=r.get("old_period_end"), new_period_start=r["new_period_start"],
            new_period_end=r["new_period_end"], order_changed=bool(r.get("order_changed")),
            referral_changes=r.get("referral_changes") or [], affected_reports=r.get("affected_reports") or [],
            status=r.get("status") or "applied", error=r.get("error"), adjustments=by_corr.get(r["id"], []),
        )
        for r in rows
    ]
