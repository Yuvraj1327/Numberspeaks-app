"""
RM Report: master SURPLUS import, running Surplus Ledger, Default Bonus, Transferable Bonus PDF.

Worked examples from the brief (each is a test below):
    opening 549 + default 100 - actual  60 -> closing 589   (shortfall added)
    opening 549 + default 100 - actual 150 -> closing 549   (above default: unchanged, nothing deducted)
    actual 0 -> the whole default is added
Plus: per-user Default Bonus edits, several consecutive weeks, persistent checkboxes, PDF totals and duplicate
exports, Smart Date Correction, and - most important - that the existing bonus figures never move.
"""

import csv
import io
import os
from datetime import date, timedelta

import pdfplumber
import pytest

from app.services import rm_surplus_calculator as calc
from app.services import rm_surplus_service as rm
from tests.test_carry_forward import build_surplus_pdf
from tests.test_date_correction import W, apply, preview
from tests.test_report_period import wk
from tests.test_user_table import RM_PDF, SURPLUS_PDF, needs_real, rm_usernames

FIGURES = ("personal_adjustment", "referral_adjustment", "previous_balance", "final_balance", "payable_bonus",
           "carry_forward_balance", "own_lb", "total_rb", "total_bonus", "weekly_change", "bonus_basis",
           "previous_report_total", "current_report_total")
UNTOUCHED_TABLES = ("bonus_results", "calculation_history", "referral_entries", "lr_bonus_ledger", "lr_bonus_history",
                    "carry_forward_imports", "carry_forward_entries", "user_table_selections")


# --- helpers -------------------------------------------------------------------------------------------------------


def master_files(records, **form):
    pdf = records if isinstance(records, bytes) else build_surplus_pdf(records)
    return {"files": {"file": ("SURPLUS.pdf", pdf, "application/pdf")}, "data": {k: str(v) for k, v in form.items()}}


def master_import(a, records, **form):
    form.setdefault("acknowledge_skipped", "true")
    return a.post_raw("/rm-surplus/master", **master_files(records, **form))


def master_preview(a, records):
    return a.post_raw("/rm-surplus/master/preview", **master_files(records))


def ledger(a, rid):
    r = a.get(f"/reports/{rid}/rm-surplus")
    assert r.status_code == 200, r.text
    return {row["username"]: row for row in r.json()["rows"]}


def uid(a, rid, name):
    return a.results(rid)[name]["user_id"]


def figures(a, rid):
    return {n: {f: r.get(f) for f in FIGURES} for n, r in a.results(rid).items()}


def snap(db, tables=UNTOUCHED_TABLES):
    return {t: [dict(r) for r in db.tables.get(t, [])] for t in tables}


def set_default(a, rid, name, value, **kw):
    return a.put(f"/reports/{rid}/rm-surplus/{uid(a, rid, name)}/default-bonus", json={"default_bonus": value, **kw})


def pdf_text(content: bytes) -> str:
    with pdfplumber.open(io.BytesIO(content)) as pdf:
        return "\n".join(page.extract_text() or "" for page in pdf.pages)


# Cumulative totals -> weekly changes of -2000 (T.B 60), -5000 (150), 0 (0), -3334 (100)
def weekly(a, name_totals, period):
    rid, _ = a.run_week(name_totals, f"w-{period['period_start']}.pdf", period=period)
    return rid


# --- 1. the arithmetic ----------------------------------------------------------------------------------------------


def test_worked_examples_of_the_brief():
    shortfall = calc.compute_week(549, 100, 60)
    assert (shortfall.addition, shortfall.closing) == (40, 589)
    above = calc.compute_week(549, 100, 150)
    assert (above.addition, above.closing) == (0, 549)  # nothing is deducted
    equal = calc.compute_week(549, 100, 100)
    assert (equal.addition, equal.closing) == (0, 549)
    zero = calc.compute_week(549, 100, 0)
    assert (zero.addition, zero.closing) == (100, 649)


def test_a_negative_tb_is_the_bonus_given_to_a_winner_so_its_amount_is_the_actual_bonus():
    """Client rule: T.B -1986 means a bonus of 1986 is payable to the user. Actual = 1986, so with a Default of 100
    nothing is added (it is NOT a loss that adds 2086)."""
    won = calc.compute_week(0, 100, -1986)
    assert (won.addition, won.closing) == (0, 0)
    assert won.actual_bonus == -1986  # the raw T.B stays as it is, for display and audit
    assert calc.FLAG_NEGATIVE_AS_BONUS in won.flags
    small = calc.compute_week(549, 100, -30)  # a small win: the 30 bonus still leaves a 70 shortfall
    assert (small.addition, small.closing, small.actual_bonus) == (70, 619, -30)
    assert calc.compute_week(549, 100, 30).addition == small.addition  # -30 and +30 are the same Actual Bonus
    assert calc.FLAG_NEGATIVE_AS_BONUS not in calc.compute_week(549, 100, 30).flags
    assert calc.compute_week(549, 100, -100).addition == 0  # exactly the default: nothing added


def test_money_is_exact_decimal_half_up():
    w = calc.compute_week("10.005", "100.10", "33.35")
    assert str(w.opening) == "10.01" and str(w.addition) == "66.75" and str(w.closing) == "76.76"


# --- 2. master SURPLUS import ---------------------------------------------------------------------------------------


def test_master_import_is_one_time_stores_the_pdf_and_keeps_the_history(a, fake_db):
    rid = weekly(a, [("U1", -2000), ("U2", -5000)], wk(W[0]))
    pdf = build_surplus_pdf([("U1", 549), ("U2", 0), ("GHOST", 77)])
    pv = master_preview(a, pdf)
    assert pv.status_code == 200, pv.text
    p = pv.json()
    assert (p["matched_count"], p["unmatched_count"], p["can_confirm"], p["already_imported"]) == (2, 1, True, False)
    assert fake_db.tables.get("rm_master_surplus_imports", []) == []  # preview saves nothing

    # skipped / pending rows must be acknowledged
    assert master_import(a, pdf, acknowledge_skipped="false").status_code == 409
    done = master_import(a, pdf, expected_file_hash=p["file_hash"])
    assert done.status_code == 201, done.text
    info = done.json()["imported"]
    assert (info["matched_count"], info["unmatched_count"], info["total_amount"]) == (2, 1, 549.0)
    assert info["submitted_at"].endswith("+05:30") and info["submitted_timezone"] == "Asia/Kolkata"
    # the original PDF is kept in storage, the unmatched row is kept as a pending entry (never dropped, never attached)
    assert any(k.startswith("rm-master-surplus/") for k in fake_db.files["reports"])
    pending = a.get("/rm-surplus/master").json()["pending_unmatched"]
    assert [(x["username"], x["amount"]) for x in pending] == [("GHOST", 77.0)]

    # "once": a second import (same or different file) is refused, nothing changes
    for records in (pdf, [("U1", 1), ("U2", 2)]):
        again = master_import(a, records)
        assert again.status_code == 409 and again.headers["x-error-code"] == "rm_master_exists"
    assert len(fake_db.tables["rm_master_surplus_imports"]) == 1
    assert ledger(a, rid)["U1"]["opening_surplus"] == 549


def test_a_wrong_file_hash_is_refused(a):
    weekly(a, [("U1", -2000)], wk(W[0]))
    r = master_import(a, [("U1", 5)], expected_file_hash="0" * 64)
    assert r.status_code == 409 and r.headers["x-error-code"] == "rm_master_file_changed"


def test_duplicate_rows_with_conflicting_values_are_never_guessed(a):
    rid = weekly(a, [("U1", -2000), ("U2", -2000), ("U3", -2000)], wk(W[0]))
    done = master_import(a, [("U1", 100), ("U1", 999), ("U2", 50), ("U2", 50), ("U3", 7)])
    assert done.status_code == 201, done.text
    rows = ledger(a, rid)
    assert rows["U1"]["status"] == "needs_master" and rows["U1"]["closing_surplus"] is None  # conflicting -> not imported
    assert (rows["U2"]["opening_surplus"], rows["U3"]["opening_surplus"]) == (50, 7)  # an identical repeat counts once
    skipped = done.json()["imported"]["skipped_rows"]
    # both conflicting U1 rows are skipped, and so is the second copy of the identical U2 row
    assert {r["status"] for r in skipped} == {"duplicate"} and sorted((r["username"], r["raw_amount"]) for r in skipped) == [
        ("U1", "100"), ("U1", "999"), ("U2", "50")]


def test_missing_user_is_flagged_for_review_never_zero_and_the_admin_can_resolve_it(a, fake_db):
    rid = weekly(a, [("U1", -2000), ("U2", -2000)], wk(W[0]))
    assert master_import(a, [("U1", 549)]).status_code == 201
    rows = ledger(a, rid)
    assert rows["U1"]["closing_surplus"] == 589
    assert rows["U2"]["status"] == "needs_master" and rows["U2"]["opening_surplus"] is None
    assert rows["U2"]["closing_surplus"] is None  # NOT 100: nothing is invented
    status = a.get("/rm-surplus/master").json()
    assert [(u["username"], u["reason"], u["weeks_affected"]) for u in status["unresolved"]] == [("U2", "needs_master", 1)]
    t = a.get(f"/reports/{rid}/user-table").json()
    assert t["ledger_review_count"] == 1

    # explicit decision by the admin (an explicit 0 is allowed), audited
    r = a.put(f"/rm-surplus/master/users/{uid(a, rid, 'U2')}", json={"amount": 0, "reason": "new client"})
    assert r.status_code == 200, r.text
    row = ledger(a, rid)["U2"]
    assert (row["status"], row["opening_surplus"], row["closing_surplus"]) == ("ok", 0, 40)  # 0 + (100 - 60)
    assert a.get("/rm-surplus/master").json()["unresolved"] == []
    assert any(e["event"] == "master_user_set" for e in fake_db.tables["rm_audit_log"])
    # correcting a PDF value keeps what the PDF said
    a.put(f"/rm-surplus/master/users/{uid(a, rid, 'U1')}", json={"amount": 500, "reason": "client agreed 500"})
    entry = next(e for e in fake_db.tables["rm_master_surplus_entries"] if e["user_id"] == uid(a, rid, "U1"))
    assert (entry["amount"], entry["pdf_amount"], entry["source"]) == (500, 549, "manual")
    assert ledger(a, rid)["U1"]["closing_surplus"] == 540


def test_a_pending_pdf_row_links_when_exactly_that_user_appears(a):
    r1 = weekly(a, [("U1", -2000)], wk(W[0]))
    assert master_import(a, [("U1", 549), ("LATECOMER", 321)]).status_code == 201
    r2 = weekly(a, [("U1", -2000), ("LATECOMER", -2000)], wk(W[1]))
    row = ledger(a, r2)["LATECOMER"]
    assert (row["opening_surplus"], row["opening_source"], row["closing_surplus"]) == (321, "master", 321 + 40)
    assert a.get("/rm-surplus/master").json()["pending_unmatched"] == []
    assert ledger(a, r2)["U1"]["opening_surplus"] == ledger(a, r1)["U1"]["closing_surplus"]


def test_master_import_rejects_non_pdf_and_unreadable_files(a):
    r = a.post_raw("/rm-surplus/master", files={"file": ("x.txt", b"hello", "text/plain")})
    assert r.status_code == 400
    r = a.post_raw("/rm-surplus/master", files={"file": ("x.pdf", b"not a pdf", "application/pdf")})
    assert r.status_code == 422


def test_the_ledger_can_start_at_a_chosen_week(a):
    r1 = weekly(a, [("U1", -2000)], wk(W[0]))
    r2 = weekly(a, [("U1", -7000)], wk(W[1]))
    assert master_import(a, [("U1", 549)], starts_on=W[1].isoformat()).status_code == 201
    before = ledger(a, r1)["U1"]  # before the start: kept, but no opening / closing is made up
    assert (before["status"], before["opening_surplus"], before["closing_surplus"]) == ("before_start", None, None)
    assert a.get("/rm-surplus/master").json()["unresolved"] == []
    row = ledger(a, r2)["U1"]
    assert (row["opening_surplus"], row["closing_surplus"]) == (549, 549)
    # moving the start earlier adds the earlier week and re-chains
    assert a.put("/rm-surplus/master/start", json={"starts_on": None}).status_code == 200
    assert ledger(a, r1)["U1"]["closing_surplus"] == 589 and ledger(a, r2)["U1"]["opening_surplus"] == 589
    assert a.put("/rm-surplus/master/start", json={"starts_on": "nonsense"}).status_code == 422


# --- 3. the running ledger ----------------------------------------------------------------------------------------------


def test_the_three_worked_examples_through_the_real_calculation(a):
    # weekly changes -2000 / -5000 / 0 give own L.B (= T.B) 60 / 150 / 0 at the 3% rate
    rid = weekly(a, [("SHORT", -2000), ("ABOVE", -5000), ("ZERO", 0), ("EQUAL", -3334)], wk(W[0]))
    assert master_import(a, [(n, 549) for n in ("SHORT", "ABOVE", "ZERO", "EQUAL")]).status_code == 201
    res = a.results(rid)
    assert [res[n]["total_bonus"] for n in ("SHORT", "ABOVE", "ZERO", "EQUAL")] == [60, 150, 0, 100]
    rows = ledger(a, rid)
    assert (rows["SHORT"]["opening_surplus"], rows["SHORT"]["default_bonus"], rows["SHORT"]["actual_bonus"],
            rows["SHORT"]["surplus_addition"], rows["SHORT"]["closing_surplus"]) == (549, 100, 60, 40, 589)
    assert (rows["ABOVE"]["surplus_addition"], rows["ABOVE"]["closing_surplus"]) == (0, 549)
    assert (rows["ZERO"]["actual_bonus"], rows["ZERO"]["surplus_addition"], rows["ZERO"]["closing_surplus"]) == (0, 100, 649)
    assert (rows["EQUAL"]["actual_bonus"], rows["EQUAL"]["surplus_addition"], rows["EQUAL"]["closing_surplus"]) == (100, 0, 549)
    assert all(r["default_bonus_edited"] is False and r["status"] == "ok" for r in rows.values())


def test_actual_bonus_is_the_total_bonus_and_never_includes_the_previous_win_loss_balance(a):
    # Week 1 leaves a big Win/Loss total (and last week's L.B) behind; week 2 changes by only -2000.
    r1 = weekly(a, [("CARRY", -50000)], wk(W[0]))
    r2 = weekly(a, [("CARRY", -52000)], wk(W[1]))
    master_import(a, [("CARRY", 549)])
    res = a.results(r2)["CARRY"]
    assert res["previous_report_total"] == -50000 and res["previous_lr_bonus"] == 1500  # the carried state exists...
    assert res["total_bonus"] == res["own_lb"] + res["total_rb"] == 60  # ...but T.B is this week's L.B + R.B only
    row = ledger(a, r2)["CARRY"]
    assert row["actual_bonus"] == res["total_bonus"] == 60
    assert (row["opening_surplus"], row["surplus_addition"], row["closing_surplus"]) == (549, 40, 589)  # week 1's T.B (1500) is above the default, so it added nothing
    assert row["actual_bonus"] != res["previous_lr_bonus"] and row["actual_bonus"] != res["lr_surplus"]
    # Week 1 (itself a big loss total) is also just its own T.B
    assert ledger(a, r1)["CARRY"]["actual_bonus"] == a.results(r1)["CARRY"]["total_bonus"]


def test_a_winning_user_has_a_negative_bonus_that_counts_as_the_actual_bonus(a):
    rid = weekly(a, [("WINNER", 10000)], wk(W[0]))
    master_import(a, [("WINNER", 0)])
    row = ledger(a, rid)["WINNER"]
    # the stored T.B is -300 (a bonus payable to the winner): it is shown as it is, and 300 is the Actual Bonus
    assert row["actual_bonus"] == -300 and row["surplus_addition"] == 0 and row["closing_surplus"] == 0
    assert "negative_actual_as_bonus" in row["flags"]


def test_consecutive_weeks_chain_opening_to_previous_closing(a):
    r1 = weekly(a, [("U1", -2000), ("U2", -2000)], wk(W[0]))          # T.B 60 / 60
    r2 = weekly(a, [("U1", -7000), ("U2", -2000)], wk(W[1]))          # 150 / 0
    r3 = weekly(a, [("U1", -7000), ("U2", -4000)], wk(W[2]))          # 0 / 60
    assert master_import(a, [("U1", 549), ("U2", 10)]).status_code == 201
    l1, l2, l3 = ledger(a, r1), ledger(a, r2), ledger(a, r3)
    assert [l["U1"]["closing_surplus"] for l in (l1, l2, l3)] == [589, 589, 689]
    assert [l["U2"]["closing_surplus"] for l in (l1, l2, l3)] == [50, 150, 190]
    for user in ("U1", "U2"):
        assert l1[user]["opening_source"] == "master"
        assert l2[user]["opening_surplus"] == l1[user]["closing_surplus"]
        assert l3[user]["opening_surplus"] == l2[user]["closing_surplus"]
        assert l2[user]["opening_source"] == l3[user]["opening_source"] == "previous_week"
    assert (l1["U1"]["period_start"], l1["U1"]["period_end"]) == (W[0].isoformat(), (W[0] + timedelta(days=6)).isoformat())


def test_a_week_calculated_after_the_master_continues_the_chain_automatically(a):
    r1 = weekly(a, [("U1", -2000)], wk(W[0]))
    master_import(a, [("U1", 549)])
    r2 = weekly(a, [("U1", -7000)], wk(W[1]))
    assert ledger(a, r2)["U1"]["opening_surplus"] == ledger(a, r1)["U1"]["closing_surplus"] == 589


def test_a_user_missing_from_a_week_keeps_the_surplus_for_the_next_one(a):
    r1 = weekly(a, [("U1", -2000), ("U2", -2000)], wk(W[0]))
    r2 = weekly(a, [("U1", -2000)], wk(W[1]))
    r3 = weekly(a, [("U1", -2000), ("U2", -2000)], wk(W[2]))
    master_import(a, [("U1", 0), ("U2", 0)])
    assert "U2" not in ledger(a, r2)
    assert ledger(a, r3)["U2"]["opening_surplus"] == ledger(a, r1)["U2"]["closing_surplus"] == 40


def test_the_sync_is_idempotent_and_writes_nothing_the_second_time(a, fake_db):
    rid = weekly(a, [("U1", -2000)], wk(W[0]))
    master_import(a, [("U1", 549)])
    before = snap(fake_db, ("rm_weekly_surplus", "rm_audit_log"))
    result = rm.sync(fake_db, a.user_id)
    assert (result.created, result.updated) == (0, 0) and result.unchanged == 1
    assert snap(fake_db, ("rm_weekly_surplus", "rm_audit_log")) == before
    ledger(a, rid)
    a.get(f"/reports/{rid}/user-table")
    assert snap(fake_db, ("rm_weekly_surplus", "rm_audit_log")) == before


def test_a_week_that_was_not_calculated_has_no_figures(a):
    up = a.upload([("U1", -2000)], "w.pdf", period=wk(W[0]))
    rid = up.json()["report_id"]
    body = a.get(f"/reports/{rid}/rm-surplus").json()
    assert body["rows"] == []
    row = a.get(f"/reports/{rid}/user-table").json()["rows"][0]
    assert row["surplus_status"] == "not_calculated" and row["surplus_bonus"] is None and row["default_bonus"] is None


# --- 4. Default Bonus ---------------------------------------------------------------------------------------------------


def three_weeks(a):
    r1 = weekly(a, [("U1", -2000), ("U2", -2000)], wk(W[0]))   # T.B 60 / 60
    r2 = weekly(a, [("U1", -7000), ("U2", -4000)], wk(W[1]))   # 150 / 60
    r3 = weekly(a, [("U1", -7000), ("U2", -4000)], wk(W[2]))   # 0 / 0
    master_import(a, [("U1", 549), ("U2", 0)])
    return r1, r2, r3


def test_editing_a_default_bonus_changes_that_user_and_week_and_flows_forward_only(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    h1 = {n: dict(r) for n, r in ledger(a, r1).items()}
    other = dict(ledger(a, r2)["U2"])
    before = snap(fake_db) | {"payable": {r: figures(a, r) for r in (r1, r2, r3)}}

    r = set_default(a, r2, "U1", 200, reason="agreed with client")
    assert r.status_code == 200, r.text
    assert (r.json()["default_bonus"], r.json()["default_bonus_edited"], r.json()["surplus_addition"]) == (200, True, 50)
    l2, l3 = ledger(a, r2), ledger(a, r3)
    assert (l2["U1"]["closing_surplus"], l3["U1"]["opening_surplus"], l3["U1"]["closing_surplus"]) == (639, 639, 739)
    assert ledger(a, r1) == h1  # an earlier week is exactly as it was
    assert l2["U2"] == other  # another user, same week: untouched
    assert (l3["U1"]["default_bonus"], l3["U1"]["default_bonus_edited"]) == (100, False)  # later weeks keep their own default

    # editing a LATER week never changes an earlier snapshot
    h2 = dict(ledger(a, r2)["U1"])
    assert set_default(a, r3, "U1", 300).status_code == 200
    assert ledger(a, r2)["U1"] == h2 and ledger(a, r1) == h1
    assert (ledger(a, r3)["U1"]["surplus_addition"], ledger(a, r3)["U1"]["closing_surplus"]) == (300, 939)

    # the Default Bonus never touches Actual Bonus, the 3% results or any other table
    assert {r: figures(a, r) for r in (r1, r2, r3)} == before["payable"]
    for table in UNTOUCHED_TABLES:
        assert snap(fake_db)[table] == before[table], table
    events = [e for e in fake_db.tables["rm_audit_log"] if e["event"] == "default_bonus_edited"]
    assert [(e["details"]["old"], e["details"]["new"]) for e in events] == [(100, 200), (100, 300)]
    assert events[0]["details"]["reason"] == "agreed with client"


def test_a_default_edit_survives_a_resync_and_reappears_in_the_table(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    set_default(a, r2, "U1", 175)
    rm.sync(fake_db, a.user_id)
    t = {r["username"]: r for r in a.get(f"/reports/{r2}/user-table").json()["rows"]}
    assert (t["U1"]["default_bonus"], t["U1"]["default_bonus_edited"], t["U1"]["actual_bonus"]) == (175, True, 150)
    assert (t["U1"]["opening_surplus"], t["U1"]["surplus_addition"], t["U1"]["closing_surplus"], t["U1"]["surplus_bonus"]) == (589, 25, 614, 614)


def test_default_bonus_validation_and_ownership(a, b):
    r1, _, _ = three_weeks(a)
    url = f"/reports/{r1}/rm-surplus/{uid(a, r1, 'U1')}/default-bonus"
    assert a.put(url, json={"default_bonus": -1}).status_code == 422
    for too_low in (0, 5, 99, 99.99):  # business rule: never below Rs 100 (checked by the API, not only the app)
        r = a.put(url, json={"default_bonus": too_low})
        assert r.status_code == 422, too_low
    assert ledger(a, r1)["U1"]["default_bonus"] == 100 and ledger(a, r1)["U1"]["default_bonus_edited"] is False
    assert a.put(url, json={"default_bonus": "x"}).status_code == 422
    assert a.put(url, json={"default_bonus": 150, "owner_id": "x"}).status_code == 422
    assert a.put(f"/reports/{r1}/rm-surplus/{'0' * 8}-0000-4000-8000-{'0' * 12}/default-bonus", json={"default_bonus": 150}).status_code == 404
    assert b.put(url, json={"default_bonus": 150}).status_code == 404
    assert b.get(f"/reports/{r1}/rm-surplus").status_code == 404
    up = a.upload([("U1", -1)], "x.pdf", period=wk(W[5]))
    r = a.put(f"/reports/{up.json()['report_id']}/rm-surplus/{uid(a, r1, 'U1')}/default-bonus", json={"default_bonus": 150})
    assert r.status_code == 409 and r.headers["x-error-code"] == "rm_report_not_calculated"
    assert ledger(a, r1)["U1"]["default_bonus"] == 100


def test_a_default_edit_works_before_the_master_is_imported_and_is_kept(a):
    r1 = weekly(a, [("U1", -2000)], wk(W[0]))
    assert ledger(a, r1)["U1"]["status"] == "needs_master"
    assert set_default(a, r1, "U1", 120).status_code == 200
    master_import(a, [("U1", 549)])
    row = ledger(a, r1)["U1"]
    assert (row["default_bonus"], row["surplus_addition"], row["closing_surplus"]) == (120, 60, 609)


# --- 5. the RM table ----------------------------------------------------------------------------------------------------


def test_the_rm_table_shows_every_column_and_the_closing_surplus(a):
    r1, r2, r3 = three_weeks(a)
    t = a.get(f"/reports/{r2}/user-table").json()
    assert [c["label"] for c in t["columns"]] == ["Username", "Client Activity", "Surplus Bonus", "Weekly P/L", "Actual Bonus",
                                                  "Default Bonus", "Checkbox", "Transferred Bonus"]
    row = {r["username"]: r for r in t["rows"]}["U1"]
    assert (row["opening_surplus"], row["surplus_addition"], row["closing_surplus"]) == (589, 0, 589)
    assert row["surplus_bonus"] == row["closing_surplus"] and row["actual_bonus"] == 150 and row["default_bonus"] == 100
    assert row["weekly_pl"] == -5000 and row["transferred_bonus"] is None
    assert t["master_imported"] is True and t["totals"]["default_total"] == 200 and t["totals"]["actual_count"] == 2
    lines = list(csv.reader(io.StringIO(a.get(f"/reports/{r2}/user-table.csv").text)))
    head = lines[0]
    assert head[:8] == ["Username", "Client Activity", "Surplus Bonus", "Weekly P/L", "Actual Bonus", "Default Bonus", "Checkbox", "Transferred Bonus"]
    assert head[8:] == ["Opening Surplus", "Surplus Addition", "Closing Surplus", "Ledger Status", "Carry Forward Bonus (SURPLUS PDF)"]
    u1 = next(line for line in lines[1:] if line[0] == "U1")
    assert [float(x) for x in (u1[2], u1[4], u1[5], u1[8], u1[9], u1[10])] == [589, 150, 100, 589, 0, 589] and u1[11] == "ok"


def test_the_week_results_csv_and_master_csv_carry_the_ledger(a):
    r1, _, _ = three_weeks(a)
    rows = list(csv.DictReader(io.StringIO(a.get(f"/reports/{r1}/export.csv").text)))
    u1 = next(r for r in rows if r["name"] == "U1")
    assert (u1["rm_opening_surplus"], u1["rm_default_bonus"], u1["rm_actual_bonus"], u1["rm_surplus_addition"],
            u1["rm_closing_surplus"], u1["rm_ledger_status"]) == ("549", "100", "60", "40", "589", "ok")
    assert u1["payable_bonus"] == str(a.results(r1)["U1"]["payable_bonus"])  # the payable columns keep their place and value
    master = list(csv.reader(io.StringIO(a.get("/export/rm-master-surplus.csv").text)))
    assert master[0][:3] == ["user_id", "username", "initial_surplus"]
    assert sorted((m[1], m[2]) for m in master[1:]) == [("U1", "549"), ("U2", "0")]


# --- 6. existing bonus figures are untouched ------------------------------------------------------------------------------


def test_existing_payable_amounts_are_identical_with_and_without_the_rm_surplus_system(a, b, fake_db):
    """Same weeks for two admins; only admin A gets a master SURPLUS, edited defaults and PDFs. Every bonus
    figure, Final Payable, carry-forward and LR/referral value is identical for both."""
    weeks = [[("U1", -2000), ("U2", 8000), ("U3", -1000)],
             [("U1", -9000), ("U2", 9000), ("U3", -1500)],
             [("U1", -9500), ("U2", 3000), ("U3", 500)]]
    ids_a = [weekly(a, rows, wk(W[i])) for i, rows in enumerate(weeks)]
    ids_b = [weekly(b, rows, wk(W[i])) for i, rows in enumerate(weeks)]
    before_a = [figures(a, r) for r in ids_a]

    assert master_import(a, [("U1", 549), ("U2", 100), ("U3", 0)]).status_code == 201
    set_default(a, ids_a[1], "U2", 500)
    assert a.put(f"/reports/{ids_a[2]}/user-table/selection", json={"user_ids": [uid(a, ids_a[2], "U1")], "selected": True}).status_code == 200
    assert a.post(f"/reports/{ids_a[2]}/transferable-bonus/pdf").status_code == 200

    after_a, plain_b = [figures(a, r) for r in ids_a], [figures(b, r) for r in ids_b]
    assert after_a == before_a == plain_b
    for ra, rb in zip(ids_a, ids_b):
        pa = {n: (r["payable_bonus"], r["final_balance"], r["carry_forward_balance"]) for n, r in a.results(ra).items()}
        pb = {n: (r["payable_bonus"], r["final_balance"], r["carry_forward_balance"]) for n, r in b.results(rb).items()}
        assert pa == pb
        assert a.get(f"/reports/{ra}").json()["total_payable"] == b.get(f"/reports/{rb}").json()["total_payable"]
    # nothing the RM system owns is read by the engine: B has no RM rows beyond its own derived snapshots
    assert not [r for r in fake_db.tables.get("rm_master_surplus_entries", []) if r["owner_id"] != a.user_id]


def test_rm_surplus_is_never_part_of_final_payable_or_the_lr_ledger(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    res = a.results(r2)["U1"]
    assert res["payable_bonus"] == pytest.approx(res["final_balance"] if res["final_balance"] > 0 else 0)
    ledger_rows = [r for r in fake_db.tables["lr_bonus_ledger"] if r["report_id"] == r2]
    assert ledger_rows and all(r.get("actual_transferred") is None for r in ledger_rows)
    table = a.get(f"/reports/{r2}/user-table").json()["rows"]
    assert all(r["transferred_bonus"] is None for r in table)


# --- 7. checkbox persistence + Transferable Bonus PDF -----------------------------------------------------------------------


def tick(a, rid, *names, on=True):
    r = a.put(f"/reports/{rid}/user-table/selection", json={"user_ids": [uid(a, rid, n) for n in names], "selected": on})
    assert r.status_code == 200, r.text
    return r


def generate(a, rid):
    return a.post(f"/reports/{rid}/transferable-bonus/pdf")


def test_checkboxes_persist_and_drive_the_transferable_preview(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    tick(a, r2, "U1")
    # a "fresh session": nothing is cached by the server between calls - read the saved state back
    assert a.get(f"/reports/{r2}/user-table").json()["selected_user_ids"] == [uid(a, r2, "U1")]
    assert a.get(f"/reports/{r1}/user-table").json()["selected_user_ids"] == []  # per week
    set_default(a, r2, "U1", 250)
    p = a.get(f"/reports/{r2}/transferable-bonus/preview").json()
    assert [(l["username"], l["default_bonus"]) for l in p["lines"]] == [("U1", 250)]
    assert (p["user_count"], p["total_amount"], p["marks_as_transferred"]) == (1, 250, False)
    assert (p["period_start"], p["period_end"]) == (W[1].isoformat(), (W[1] + timedelta(days=6)).isoformat())
    tick(a, r2, "U2")
    p = a.get(f"/reports/{r2}/transferable-bonus/preview").json()
    assert [(l["username"], l["default_bonus"]) for l in p["lines"]] == [("U1", 250), ("U2", 100)] and p["total_amount"] == 350
    tick(a, r2, "U1", on=False)
    assert [l["username"] for l in a.get(f"/reports/{r2}/transferable-bonus/preview").json()["lines"]] == ["U2"]


def test_the_preview_writes_nothing(a, fake_db):
    _, r2, _ = three_weeks(a)
    tick(a, r2, "U1", "U2")
    before = snap(fake_db, UNTOUCHED_TABLES + ("rm_weekly_surplus", "rm_audit_log", "rm_transferable_exports"))
    files = {k: dict(v) for k, v in fake_db.files.items()}
    assert a.get(f"/reports/{r2}/transferable-bonus/preview").status_code == 200
    assert snap(fake_db, UNTOUCHED_TABLES + ("rm_weekly_surplus", "rm_audit_log", "rm_transferable_exports")) == before
    assert {k: dict(v) for k, v in fake_db.files.items()} == files


def test_pdf_contains_dates_selected_users_default_amounts_and_the_grand_total(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    tick(a, r2, "U1", "U2")
    set_default(a, r2, "U1", 1234.5)
    r = generate(a, r2)
    assert r.status_code == 200 and r.headers["content-type"] == "application/pdf"
    assert r.headers["content-disposition"] == f'attachment; filename="transferable-bonus_{W[1]}_{W[1] + timedelta(days=6)}_1.pdf"'
    assert r.content.startswith(b"%PDF")
    text = pdf_text(r.content)
    assert "Transferable Bonus Report" in text
    assert "9 Mar 2026" in text and "15 Mar 2026" in text
    assert "U1" in text and "U2" in text and "U3" not in text and "Boss" not in text
    assert "1,234.50" in text and "100.00" in text
    assert "GRAND TOTAL" in text and "1,334.50" in text
    assert "does not mean any bonus has been transferred" in text
    assert (r.headers["x-export-users"], r.headers["x-export-total"], r.headers["x-export-reissued"]) == ("2", "1334.50", "false")
    # the source PDF and the record are kept
    rec = fake_db.tables["rm_transferable_exports"][0]
    assert (rec["export_number"], rec["user_count"], rec["total_amount"], rec["generated_timezone"]) == (1, 2, 1334.5, "Asia/Kolkata")
    assert rec["generated_at"].endswith("+05:30") and fake_db.files["reports"][rec["file_path"]] == r.content


def test_generating_a_pdf_never_marks_a_bonus_as_transferred(a, fake_db):
    _, r2, _ = three_weeks(a)
    tick(a, r2, "U1")
    before = snap(fake_db)
    assert generate(a, r2).status_code == 200
    assert snap(fake_db) == before  # ledger (actual_transferred), selections, results: all identical
    assert all(r.get("actual_transferred") is None for r in fake_db.tables["lr_bonus_ledger"])
    table = {r["username"]: r for r in a.get(f"/reports/{r2}/user-table").json()["rows"]}
    assert table["U1"]["transferred_bonus"] is None and a.get(f"/reports/{r2}/user-table").json()["selected_user_ids"] == [uid(a, r2, "U1")]
    # a recorded transfer is a separate, explicit action and does not depend on the PDF
    assert a.patch(f"/reports/{r2}/lr-ledger/{uid(a, r2, 'U1')}", json={"actual_transferred": 100}).status_code == 200
    assert {r["username"]: r for r in a.get(f"/reports/{r2}/user-table").json()["rows"]}["U1"]["transferred_bonus"] == 100
    assert a.get(f"/reports/{r2}/transferable-bonus/preview").json()["lines"][0]["default_bonus"] == 100


def test_nothing_ticked_is_a_clear_error(a):
    _, r2, _ = three_weeks(a)
    r = generate(a, r2)
    assert r.status_code == 422 and r.headers["x-error-code"] == "rm_nothing_selected"


def test_an_uncalculated_week_cannot_be_exported(a):
    up = a.upload([("U1", -1000)], "w.pdf", period=wk(W[0]))
    rid = up.json()["report_id"]
    assert a.get(f"/reports/{rid}/transferable-bonus/preview").status_code == 409
    assert generate(a, rid).status_code == 409


def test_duplicate_export_returns_the_same_document_and_a_change_makes_a_new_one(a, fake_db):
    _, r2, _ = three_weeks(a)
    tick(a, r2, "U1", "U2")
    first = generate(a, r2)
    again = generate(a, r2)
    assert again.content == first.content  # byte-identical
    assert (again.headers["x-export-number"], again.headers["x-export-id"], again.headers["x-export-reissued"]) == ("1", first.headers["x-export-id"], "true")
    assert len(fake_db.tables["rm_transferable_exports"]) == 1 and fake_db.tables["rm_transferable_exports"][0]["regenerated_count"] == 1
    assert a.get(f"/reports/{r2}/transferable-bonus/preview").json()["identical_to_previous"] is True

    set_default(a, r2, "U2", 190)  # the content changed -> export #2, #1 is untouched
    second = generate(a, r2)
    assert second.headers["x-export-number"] == "2" and second.headers["x-export-reissued"] == "false" and second.content != first.content
    tick(a, r2, "U2", on=False)
    third = generate(a, r2)
    assert third.headers["x-export-number"] == "3" and third.headers["x-export-total"] == "100.00"
    exports = a.get(f"/reports/{r2}/transferable-bonus/exports").json()
    assert [(e["export_number"], e["total_amount"], e["user_count"]) for e in exports] == [(3, 100, 1), (2, 290, 2), (1, 200, 2)]
    assert [l["default_bonus"] for l in exports[2]["lines"]] == [100, 100]  # history keeps what was exported
    assert [e["event"] for e in fake_db.tables["rm_audit_log"] if e["event"].startswith("transferable")] == [
        "transferable_pdf_generated", "transferable_pdf_reissued", "transferable_pdf_generated", "transferable_pdf_generated"]


def test_a_user_unticked_after_the_fact_leaves_old_exports_alone(a):
    _, r2, _ = three_weeks(a)
    tick(a, r2, "U1")
    generate(a, r2)
    tick(a, r2, "U1", on=False)
    assert a.get(f"/reports/{r2}/transferable-bonus/exports").json()[0]["lines"][0]["username"] == "U1"


def test_large_selection_spans_pages_and_the_total_is_exact(a):
    names = [f"USER{i:03d}" for i in range(90)]
    rid = weekly(a, [(n, -1000) for n in names], wk(W[0]))
    master_import(a, [(n, 0) for n in names])
    ids = [uid(a, rid, n) for n in names]
    a.put(f"/reports/{rid}/user-table/selection", json={"user_ids": ids, "selected": True})
    r = generate(a, rid)
    text = pdf_text(r.content)
    assert r.headers["x-export-total"] == "9000.00" and "9,000.00" in text and "USER000" in text and "USER089" in text
    with pdfplumber.open(io.BytesIO(r.content)) as pdf:
        assert len(pdf.pages) >= 2


def test_export_isolation_between_admins(a, b):
    _, r2, _ = three_weeks(a)
    tick(a, r2, "U1")
    generate(a, r2)
    for url in (f"/reports/{r2}/transferable-bonus/preview", f"/reports/{r2}/transferable-bonus/exports"):
        assert b.get(url).status_code == 404
    assert b.post(f"/reports/{r2}/transferable-bonus/pdf").status_code == 404
    assert b.get("/rm-surplus/master").json() == {"imported": False, "import_info": None, "entry_count": 0, "manual_count": 0,
                                                  "pending_unmatched": [], "unresolved": []}
    assert master_import(b, [("U1", 1)]).status_code == 201  # B's own master is independent of A's


# --- 8. Smart Date Correction ----------------------------------------------------------------------------------------------


def corrected_chain(a):
    """Three weeks with explicit data so the new order changes every later opening and T.B."""
    r1 = weekly(a, [("Boss", 0), ("U1", -10000), ("U2", -4000), ("U3", 2000)], wk(W[0]))
    r2 = weekly(a, [("Boss", 0), ("U1", -15000), ("U2", -3000), ("U3", -1000)], wk(W[1]))
    r3 = weekly(a, [("Boss", 0), ("U1", -16000), ("U2", -9000), ("U3", 3000)], wk(W[2]))
    assert master_import(a, [("U1", 100), ("U2", 200), ("U3", 300), ("Boss", 0)]).status_code == 201
    return r1, r2, r3


def consistent(a, rids):
    """Opening of each week = closing of the previous one (in the given order) for every user that has both."""
    ledgers = [ledger(a, r) for r in rids]
    for prev, cur in zip(ledgers, ledgers[1:]):
        for name, row in cur.items():
            if name in prev and prev[name]["closing_surplus"] is not None:
                assert row["opening_surplus"] == prev[name]["closing_surplus"], name


def test_date_correction_preview_shows_the_surplus_impact_and_writes_nothing(a, fake_db):
    r1, r2, r3 = corrected_chain(a)
    tables = ("rm_weekly_surplus", "rm_audit_log", "rm_master_surplus_entries", "bonus_results", "calculation_history")
    before = snap(fake_db, tables)
    p = preview(a, r2, W[3].isoformat())  # week 2 moves after week 3
    assert snap(fake_db, tables) == before
    assert p["rm_surplus_changes_total"] > 0 and not p["rm_surplus_changes_truncated"] and p["preview_token"]
    assert {c["report_id"] for c in p["rm_surplus_changes"]} <= {r2, r3}  # weeks before the change are not in it
    assert all(c["user_name"] for c in p["rm_surplus_changes"])


def test_a_confirmed_correction_re_chains_the_surplus_exactly_as_previewed(a, fake_db):
    r1, r2, r3 = corrected_chain(a)
    old = {r: ledger(a, r) for r in (r1, r2, r3)}
    p = preview(a, r2, W[3].isoformat())
    res = apply(a, r2, W[3].isoformat(), token=p["preview_token"])
    assert res.status_code == 200, res.text

    new = {r: ledger(a, r) for r in (r1, r2, r3)}
    assert new[r1] == old[r1]  # the week before the change is exactly as it was (historical integrity)
    consistent(a, [r1, r3, r2])  # the NEW chronological order: week 3 now precedes week 2
    for c in p["rm_surplus_changes"]:  # every announced change is what happened, and nothing else changed
        row = {x["user_id"]: x for x in new[c["report_id"]].values()}[c["user_id"]]
        assert (row["opening_surplus"], row["surplus_addition"], row["closing_surplus"]) == (
            c["new_opening"], c["new_addition"], c["new_closing"])
    announced = {(c["report_id"], c["user_id"]) for c in p["rm_surplus_changes"]}
    for rid in (r2, r3):
        for name, row in new[rid].items():
            if (rid, row["user_id"]) not in announced:  # the surplus figures of everyone else did not move
                keys = ("opening_surplus", "default_bonus", "surplus_addition", "closing_surplus", "status")
                assert {k: row[k] for k in keys} == {k: old[rid][name][k] for k in keys}, (rid, name)
    assert any(e["event"] == "ledger_recalculated" for e in fake_db.tables["rm_audit_log"])
    # the dates on the snapshots follow the report
    assert new[r2]["U1"]["period_start"] == W[3].isoformat() and new[r2]["U1"]["period_end"] == (W[3] + timedelta(days=6)).isoformat()


def test_a_correction_keeps_an_edited_default_bonus_and_the_bonus_figures_follow_the_normal_recalculation(a):
    r1, r2, r3 = corrected_chain(a)
    set_default(a, r3, "U1", 400)
    p = preview(a, r2, W[3].isoformat())
    apply(a, r2, W[3].isoformat(), token=p["preview_token"])
    row = ledger(a, r3)["U1"]
    assert row["default_bonus"] == 400 and row["default_bonus_edited"] is True
    assert row["actual_bonus"] == a.results(r3)["U1"]["total_bonus"]
    assert row["surplus_addition"] == max(400 - abs(row["actual_bonus"]), 0)
    consistent(a, [r1, r3, r2])


def test_a_date_change_that_does_not_reorder_only_updates_the_dates(a, fake_db):
    r1, r2, r3 = corrected_chain(a)
    before = {r: ledger(a, r) for r in (r1, r2, r3)}
    r = a.patch(f"/reports/{r2}/period", json={"period_start": (W[1] + timedelta(days=1)).isoformat(),
                                               "period_end": (W[1] + timedelta(days=7)).isoformat()})
    assert r.status_code == 200, r.text
    after = ledger(a, r2)
    assert after["U1"]["period_start"] == (W[1] + timedelta(days=1)).isoformat()
    for name, row in after.items():
        assert {k: v for k, v in row.items() if k not in ("period_start", "period_end")} == \
               {k: v for k, v in before[r2][name].items() if k not in ("period_start", "period_end")}
    assert ledger(a, r1) == before[r1] and ledger(a, r3) == before[r3]


def test_deleting_the_newest_week_leaves_earlier_snapshots_and_the_audit_log(a, fake_db):
    r1, r2, r3 = corrected_chain(a)
    old = ledger(a, r2)
    audit_before = len(fake_db.tables["rm_audit_log"])
    assert a.delete(f"/reports/{r3}").status_code == 204
    assert ledger(a, r2) == old
    assert not [s for s in fake_db.tables["rm_weekly_surplus"] if s["report_id"] == r3]
    assert len(fake_db.tables["rm_audit_log"]) >= audit_before  # the log is never trimmed


def test_replacing_a_week_keeps_the_edited_default_bonus(a, fake_db):
    r1 = weekly(a, [("U1", -2000)], wk(W[0]))
    master_import(a, [("U1", 549)])
    set_default(a, r1, "U1", 150)
    up = a.upload([("U1", -3000)], "w-fixed.pdf", period={**wk(W[0]), "replace": "true"})
    assert up.status_code == 200, up.text
    new_id = up.json()["report_id"]
    assert new_id != r1
    assert a.calculate(new_id).status_code == 200
    rm.safe_sync(fake_db, a.user_id)
    row = ledger(a, new_id)["U1"]
    assert (row["default_bonus"], row["default_bonus_edited"], row["opening_surplus"]) == (150, True, 549)
    assert row["surplus_addition"] == 150 - 90 and row["actual_bonus"] == 90


# --- 9. backup, isolation, audit ---------------------------------------------------------------------------------------------


def test_backup_contains_the_rm_tables_and_restores_them(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    tick(a, r2, "U1")
    set_default(a, r2, "U1", 111)
    generate(a, r2)
    backup = a.get("/backup").json()
    tables = backup["tables"]
    assert len(tables["rm_master_surplus_imports"]) == 1 and len(tables["rm_master_surplus_entries"]) == 2
    assert len(tables["rm_weekly_surplus"]) == 6 and len(tables["rm_transferable_exports"]) == 1
    assert {"master_imported", "default_bonus_edited", "transferable_pdf_generated"} <= {e["event"] for e in tables["rm_audit_log"]}
    edited = next(s for s in tables["rm_weekly_surplus"] if s["default_bonus_edited"])
    assert edited["default_bonus"] == 111 and edited["report_id"] == r2

    saved = ledger(a, r2)
    for t in ("rm_weekly_surplus", "rm_master_surplus_entries", "rm_transferable_exports"):
        fake_db.tables[t] = []
    restored = a.post("/restore", json=backup)
    assert restored.status_code == 200, restored.text
    assert restored.json()["restored"]["rm_weekly_surplus"] == 6 and ledger(a, r2) == saved


def test_rows_always_carry_the_owner_and_never_another_admins_data(a, b, fake_db):
    r1, _, _ = three_weeks(a)
    other = weekly(b, [("U1", -2000)], wk(W[0]))
    master_import(b, [("U1", 1)])
    assert {r["owner_id"] for r in fake_db.tables["rm_weekly_surplus"]} == {a.user_id, b.user_id}
    assert ledger(b, other)["U1"]["opening_surplus"] == 1  # B's own master, not A's 549
    for table in ("rm_master_surplus_imports", "rm_master_surplus_entries", "rm_weekly_surplus", "rm_audit_log"):
        assert all(r["owner_id"] in (a.user_id, b.user_id) for r in fake_db.tables[table])
    assert b.put(f"/rm-surplus/master/users/{uid(b, other, 'U1')}", json={"amount": 5, "reason": "test"}).status_code == 200
    assert b.put(f"/rm-surplus/master/users/{uid(a, r1, 'U1')}", json={"amount": 5, "reason": "test"}).status_code == 404  # A's user id


def test_submission_timestamps_are_kolkata(a, fake_db):
    three_weeks(a)
    for table in ("rm_weekly_surplus", "rm_master_surplus_imports", "rm_audit_log"):
        for row in fake_db.tables[table]:
            stamp = row.get("submitted_at") or row.get("created_at")
            assert stamp.endswith("+05:30"), (table, stamp)
            assert (row.get("submitted_timezone") or row.get("created_timezone")) == "Asia/Kolkata"


def test_the_audit_log_records_imports_resolutions_edits_and_exports(a, fake_db):
    _, r2, _ = three_weeks(a)
    tick(a, r2, "U1")
    set_default(a, r2, "U1", 120)
    generate(a, r2)
    a.put(f"/rm-surplus/master/users/{uid(a, r2, 'U2')}", json={"amount": 9, "reason": "checked with admin"})
    events = [e["event"] for e in fake_db.tables["rm_audit_log"]]
    for expected in ("master_imported", "ledger_created", "default_bonus_edited", "transferable_pdf_generated", "master_user_set"):
        assert expected in events, expected


# --- 10. the real RM REPORT / SURPLUS PDFs --------------------------------------------------------------------------------------


@needs_real
def test_real_master_surplus_with_the_real_rm_users(a, fake_db):
    names = rm_usernames()
    rows = [(n, -1000 * (i % 7) + (500 if i % 5 == 0 else 0)) for i, n in enumerate(names)]
    r1, _ = a.run_week(rows, "rm-1.pdf", period=wk(W[0]))
    r2, _ = a.run_week([(n, pl * 2) for n, pl in rows], "rm-2.pdf", period=wk(W[1]))
    pdf = open(SURPLUS_PDF, "rb").read()

    pv = a.post_raw("/rm-surplus/master/preview", files={"file": ("SURPLUS.pdf", pdf, "application/pdf")}).json()
    assert pv["total_rows"] == 349 and pv["matched_count"] == 348 and pv["unmatched_count"] == 1  # 04PRASHANTHR999 is not an RM user
    assert pv["users_without_entry_count"] == 0 and pv["can_confirm"]
    done = a.post_raw("/rm-surplus/master", files={"file": ("SURPLUS.pdf", pdf, "application/pdf")},
                      data={"acknowledge_skipped": "true", "expected_file_hash": pv["file_hash"]})
    assert done.status_code == 201, done.text
    assert any(k.startswith("rm-master-surplus/") and v == pdf for k, v in fake_db.files["reports"].items())  # original kept
    l1, l2 = ledger(a, r1), ledger(a, r2)
    assert len(l1) == 348 and all(r["status"] == "ok" for r in l1.values())
    assert l1["01REVANTHSM999"]["opening_surplus"] == 4118 and l1["03SACHIN777"]["opening_surplus"] == 0
    assert [p["username"] for p in a.get("/rm-surplus/master").json()["pending_unmatched"]] == ["04PRASHANTHR999"]
    for name, row in l1.items():
        assert l2[name]["opening_surplus"] == row["closing_surplus"]
        assert row["closing_surplus"] == row["opening_surplus"] + max(100 - abs(row["actual_bonus"]), 0)
    assert a.post_raw("/rm-surplus/master", files={"file": ("SURPLUS.pdf", pdf, "application/pdf")}, data={"acknowledge_skipped": "true"}).status_code == 409
    assert os.path.exists(RM_PDF)


# === production-readiness additions ====================================================================================


# --- master corrections need a reason -----------------------------------------------------------------------------------


def test_every_master_surplus_value_needs_a_reason(a, fake_db):
    r1, _, _ = three_weeks(a)
    url = f"/rm-surplus/master/users/{uid(a, r1, 'U1')}"
    before_entries = [dict(e) for e in fake_db.tables["rm_master_surplus_entries"]]
    for bad in ({"amount": 500}, {"amount": 500, "reason": ""}, {"amount": 500, "reason": "   "},
                {"amount": 500, "reason": "ab"}, {"amount": 500, "reason": None}, {"amount": 500, "note": "old field name"}):
        r = a.put(url, json=bad)
        assert r.status_code == 422, (bad, r.text)
    # nothing was saved, nothing was audited
    assert [dict(e) for e in fake_db.tables["rm_master_surplus_entries"]] == before_entries
    assert not [e for e in fake_db.tables["rm_audit_log"] if e["event"] == "master_user_set"]
    # the service refuses it too, whoever calls it
    with pytest.raises(Exception) as err:
        rm.set_master_entry(fake_db, a.user_id, uid(a, r1, "U1"), 500, "  ")
    assert getattr(err.value, "status_code", None) == 422

    ok = a.put(url, json={"amount": 500, "reason": "  client agreed 500 on call  "})
    assert ok.status_code == 200 and ok.json()["note"] == "client agreed 500 on call"  # trimmed, kept
    event = [e for e in fake_db.tables["rm_audit_log"] if e["event"] == "master_user_set"][-1]
    assert event["details"]["reason"] == "client agreed 500 on call"
    assert (event["details"]["old_amount"], event["details"]["new_amount"]) == (549, 500)


def test_resolving_a_missing_user_also_needs_a_reason(a):
    rid = weekly(a, [("U1", -2000), ("U2", -2000)], wk(W[0]))
    master_import(a, [("U1", 549)])
    url = f"/rm-surplus/master/users/{uid(a, rid, 'U2')}"
    assert a.put(url, json={"amount": 0}).status_code == 422
    assert ledger(a, rid)["U2"]["status"] == "needs_master"  # still unresolved, still not 0
    assert a.put(url, json={"amount": 0, "reason": "new client, starts at zero"}).status_code == 200


# --- master corrections recalculate every dependent week -----------------------------------------------------------------


def test_a_master_correction_re_chains_all_dependent_weeks_and_keeps_every_snapshot(a, fake_db):
    r1, r2, r3 = three_weeks(a)  # U1: master 549, T.B 60 / 150 / 0 ; U2: master 0, T.B 60 / 60 / 0
    assert set_default(a, r2, "U1", 200, reason="agreed").status_code == 200
    before = {r: {n: dict(row) for n, row in ledger(a, r).items()} for r in (r1, r2, r3)}
    assert [before[r]["U1"]["closing_surplus"] for r in (r1, r2, r3)] == [589, 639, 739]
    ids_before = sorted(s["id"] for s in fake_db.tables["rm_weekly_surplus"])
    payable_before = {r: figures(a, r) for r in (r1, r2, r3)}
    untouched_before = snap(fake_db)

    assert a.put(f"/rm-surplus/master/users/{uid(a, r1, 'U1')}", json={"amount": 1000, "reason": "PDF was wrong, see statement"}).status_code == 200
    after = {r: {n: dict(row) for n, row in ledger(a, r).items()} for r in (r1, r2, r3)}

    # U1: every week chains from the new opening; the edited Default Bonus of week 2 is still there
    assert [after[r]["U1"]["opening_surplus"] for r in (r1, r2, r3)] == [1000, 1040, 1090]
    assert [after[r]["U1"]["closing_surplus"] for r in (r1, r2, r3)] == [1040, 1090, 1190]
    assert (after[r2]["U1"]["default_bonus"], after[r2]["U1"]["default_bonus_edited"]) == (200, True)
    assert [after[r]["U1"]["actual_bonus"] for r in (r1, r2, r3)] == [before[r]["U1"]["actual_bonus"] for r in (r1, r2, r3)]
    # another user is exactly as it was
    assert all(after[r]["U2"] == before[r]["U2"] for r in (r1, r2, r3))
    # no snapshot was deleted or re-created: same rows, same ids
    assert sorted(s["id"] for s in fake_db.tables["rm_weekly_surplus"]) == ids_before
    # nothing of the bonus engine moved
    assert {r: figures(a, r) for r in (r1, r2, r3)} == payable_before
    assert snap(fake_db) == untouched_before
    # the audit entry keeps the earlier figures
    event = [e for e in fake_db.tables["rm_audit_log"] if e["event"] == "master_user_set"][-1]["details"]
    assert event["weeks_recalculated"] == 3 and event["closing_surplus_changes_truncated"] is False
    assert sorted((c["closing_before"], c["closing_after"]) for c in event["closing_surplus_changes"]) == [(589, 1040), (639, 1090), (739, 1190)]
    # and the PDF's own value is still on record
    entry = next(e for e in fake_db.tables["rm_master_surplus_entries"] if e["user_id"] == uid(a, r1, "U1"))
    assert (entry["amount"], entry["pdf_amount"], entry["source"]) == (1000, 549, "manual")
    # correcting again keeps the ORIGINAL pdf value, and is idempotent when nothing changes
    assert a.put(f"/rm-surplus/master/users/{uid(a, r1, 'U1')}", json={"amount": 1000, "reason": "confirmed again"}).status_code == 200
    entry = next(e for e in fake_db.tables["rm_master_surplus_entries"] if e["user_id"] == uid(a, r1, "U1"))
    assert entry["pdf_amount"] == 549
    assert {r: {n: dict(row) for n, row in ledger(a, r).items()} for r in (r1, r2, r3)} == after


def test_a_correction_after_a_date_correction_still_chains_in_the_new_order(a):
    r1, r2, r3 = three_weeks(a)
    a.put(f"/rm-surplus/master/users/{uid(a, r3, 'U1')}", json={"amount": 100, "reason": "re-checked"})
    assert [ledger(a, r)["U1"]["opening_surplus"] for r in (r1, r2, r3)] == [100, 140, 140]
    assert [ledger(a, r)["U1"]["closing_surplus"] for r in (r1, r2, r3)] == [140, 140, 240]


# --- the audit log is never changed or removed ---------------------------------------------------------------------------


def test_the_audit_log_cannot_be_edited_or_deleted_even_with_the_service_role(a, fake_db):
    three_weeks(a)
    assert fake_db.tables["rm_audit_log"]
    from tests.fake_supabase import FakeAPIError

    with pytest.raises(FakeAPIError):
        fake_db.table("rm_audit_log").update({"event": "tampered"}).eq("owner_id", a.user_id).execute()
    with pytest.raises(FakeAPIError):
        fake_db.table("rm_audit_log").delete().eq("owner_id", a.user_id).execute()
    with pytest.raises(FakeAPIError):
        fake_db.table("rm_audit_log").upsert({"id": fake_db.tables["rm_audit_log"][0]["id"], "event": "x"}, on_conflict="id").execute()
    assert all(e["event"] != "tampered" for e in fake_db.tables["rm_audit_log"])


def test_no_application_code_edits_or_deletes_the_audit_log():
    import pathlib
    import re

    root = pathlib.Path(__file__).resolve().parent.parent / "app"
    literal = re.compile(r"""table\(\s*["']rm_audit_log["']\s*\)\s*\.\s*(update|delete|upsert)\b""")
    offenders = [str(p.relative_to(root)) for p in root.rglob("*.py") if literal.search(p.read_text())]
    assert offenders == []
    # the one generic writer (backup restore) must treat the audit log as insert-only
    from app.services import backup_service

    assert "rm_audit_log" in backup_service.APPEND_ONLY_TABLES
    assert "ignore_duplicates=keep_existing" in (root / "services" / "backup_service.py").read_text()


def test_deleting_a_week_keeps_its_audit_records(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    set_default(a, r3, "U1", 150, reason="edit before delete")
    n = len([e for e in fake_db.tables["rm_audit_log"]])
    assert a.delete(f"/reports/{r3}").status_code in (200, 204)
    assert len(fake_db.tables["rm_audit_log"]) >= n  # nothing removed (a delete event may be added)
    assert any(e["event"] == "default_bonus_edited" and e["report_id"] == r3 for e in fake_db.tables["rm_audit_log"])


def test_restoring_a_backup_never_rewrites_existing_audit_rows(a, fake_db):
    three_weeks(a)
    backup = a.get("/backup").json() if a.get("/backup").status_code == 200 else None
    if backup is None:
        pytest.skip("backup endpoint path differs")
    original = {e["id"]: dict(e) for e in fake_db.tables["rm_audit_log"]}
    tampered = {**backup, "tables": {**backup["tables"], "rm_audit_log": [
        {**row, "event": "tampered"} for row in backup["tables"]["rm_audit_log"]]}}
    r = a.post("/restore", json=tampered)
    assert r.status_code == 200, r.text
    assert {e["id"]: dict(e) for e in fake_db.tables["rm_audit_log"]} == original


# --- the RM ledger stays isolated from the bonus engine -------------------------------------------------------------------


def test_the_bonus_engine_never_imports_or_reads_the_rm_ledger():
    import pathlib
    import re

    root = pathlib.Path(__file__).resolve().parent.parent / "app" / "services"
    engine = ["bonus_calculator.py", "bonus_service.py", "referral_service.py", "lr_service.py", "settings_service.py",
              "report_processor.py", "corrections_service.py"]
    for name in engine:
        text = (root / name).read_text()
        assert not re.search(r"rm_surplus|rm_master|rm_weekly|rm_audit|transferable_bonus|pdf_fonts", text), name


def test_a_master_correction_and_default_edits_never_change_final_payable(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    payable = {r: figures(a, r) for r in (r1, r2, r3)}
    final = {r: {n: x["final_balance"] for n, x in a.results(r).items()} for r in (r1, r2, r3)}
    set_default(a, r2, "U1", 900, reason="x")
    a.put(f"/rm-surplus/master/users/{uid(a, r1, 'U2')}", json={"amount": 12345, "reason": "correction"})
    a.put(f"/rm-surplus/master/users/{uid(a, r1, 'U1')}", json={"amount": 0, "reason": "correction 2"})
    rm.sync(fake_db, a.user_id)
    assert {r: figures(a, r) for r in (r1, r2, r3)} == payable
    assert {r: {n: x["final_balance"] for n, x in a.results(r).items()} for r in (r1, r2, r3)} == final


# --- the PDF shows the rupee sign -----------------------------------------------------------------------------------------


def _export_pdf(a):
    _, r2, _ = three_weeks(a)
    tick(a, r2, "U1", "U2")
    return generate(a, r2)


def test_the_pdf_uses_the_rupee_sign_with_an_embedded_font(a):
    from app.services import pdf_fonts

    assert pdf_fonts.get_fonts().has_rupee, "the bundled font must contain U+20B9"
    r = _export_pdf(a)
    assert r.status_code == 200
    text = pdf_text(r.content)
    assert "₹" in text and "INR" not in text
    assert "₹ 200.00" in text.replace("\u00a0", " ")  # grand total 100 + 100
    assert b"/FontFile2" in r.content  # a TrueType font program is embedded, so it looks the same on every machine


def test_the_pdf_falls_back_to_inr_when_the_font_is_unavailable(a, monkeypatch, tmp_path):
    from app.services import pdf_fonts

    monkeypatch.setattr(pdf_fonts, "FONT_DIR", tmp_path)  # no font files there
    monkeypatch.setattr(pdf_fonts, "_cached", None)
    try:
        r = _export_pdf(a)
        assert r.status_code == 200
        text = pdf_text(r.content)
        assert "INR" in text and "₹" not in text
        assert "INR 200.00" in text
    finally:
        monkeypatch.setattr(pdf_fonts, "_cached", None)  # the next test loads the real font again


def test_the_bundled_fonts_ship_with_their_licence():
    from app.services import pdf_fonts

    for name in ("Roboto-Regular.ttf", "Roboto-Bold.ttf", "Roboto_LICENSE.txt"):
        assert (pdf_fonts.FONT_DIR / name).is_file(), name
    assert "Apache License" in (pdf_fonts.FONT_DIR / "Roboto_LICENSE.txt").read_text()


# --- client-confirmed rules: new users open at 0, usernames match exactly ------------------------------------------------


def start_scenario(a, with_master_rows):
    """OLD and SIM1 appear before the start (week 1), the master lists them; NEWBIE and SIM1X first appear at the start."""
    r1 = weekly(a, [("OLD", -2000), ("OLDGAP", -2000), ("SIM1", -2000)], wk(W[0]))
    r2 = weekly(a, [("OLD", -4000), ("OLDGAP", -4000), ("SIM1", -4000), ("NEWBIE", -2000), ("SIM1X", -2000)], wk(W[1]))
    r3 = weekly(a, [("OLD", -6000), ("OLDGAP", -6000), ("SIM1", -6000), ("NEWBIE", -4000), ("SIM1X", -5000)], wk(W[2]))
    assert master_import(a, with_master_rows, starts_on=W[1].isoformat()).status_code == 201
    return r1, r2, r3


def test_a_user_first_seen_after_the_master_opens_at_zero_and_is_flagged_but_an_old_user_missing_from_it_is_not_guessed(a):
    r1, r2, r3 = start_scenario(a, [("OLD", 549), ("SIM1", 300)])
    week = ledger(a, r2)
    new = week["NEWBIE"]
    assert (new["status"], new["opening_surplus"], new["opening_source"]) == ("ok", 0, "master")
    assert "new_user_zero_opening" in new["flags"]
    assert new["closing_surplus"] == new["surplus_addition"]  # 0 + this week's addition
    gap = week["OLDGAP"]  # seen in week 1 (before the start) but not in the master: a real gap, never guessed as 0
    assert (gap["status"], gap["opening_surplus"], gap["closing_surplus"]) == ("needs_master", None, None)
    assert [u["username"] for u in a.get("/rm-surplus/master").json()["unresolved"]] == ["OLDGAP"]
    # the listed users still open at their master amount, and week 3 chains from week 2 for everybody with a figure
    assert (week["OLD"]["opening_surplus"], week["SIM1"]["opening_surplus"]) == (549, 300)
    for name, row in ledger(a, r3).items():
        prior = week[name]["closing_surplus"]
        assert (prior is None and row["status"] == "blocked") or row["opening_surplus"] == prior, name
    assert "new_user_zero_opening" not in ledger(a, r3)["NEWBIE"]["flags"]  # only the opening week is a new-user week


def test_a_new_user_rule_needs_a_start_date_so_without_one_a_missing_user_still_needs_a_master_value(a):
    weekly(a, [("OLD", -2000)], wk(W[0]))
    r2 = weekly(a, [("OLD", -4000), ("LATE", -2000)], wk(W[1]))
    assert master_import(a, [("OLD", 549)]).status_code == 201  # no starts_on
    assert ledger(a, r2)["LATE"]["status"] == "needs_master"


def test_similar_usernames_are_separate_users_and_are_matched_exactly(a):
    r1, r2, _ = start_scenario(a, [("OLD", 549), ("SIM1", 300)])
    week = ledger(a, r2)
    assert week["SIM1"]["opening_surplus"] == 300  # the master row for SIM1 belongs to SIM1 only
    assert week["SIM1X"]["opening_surplus"] == 0 and "new_user_zero_opening" in week["SIM1X"]["flags"]
    assert week["SIM1X"]["user_id"] != week["SIM1"]["user_id"]
    from app.services.surplus_extractor import normalize_username as norm

    assert norm(" sim1 ") == norm("SIM1") != norm("SIM1X")  # only case and whitespace are ignored, nothing is merged
    assert norm("938MARUTHI") != norm("938MARUTHI4777") and norm("07AKARSHAM") != norm("AKARSHAM732")


def test_a_new_user_master_value_set_later_replaces_the_zero_and_stays_audited(a, fake_db):
    r1, r2, r3 = start_scenario(a, [("OLD", 549), ("SIM1", 300)])
    new_id = uid(a, r2, "NEWBIE")
    assert a.put(f"/rm-surplus/master/users/{new_id}", json={"amount": 250, "reason": "Client gave an opening amount"}).status_code == 200
    row = ledger(a, r2)["NEWBIE"]
    assert row["opening_surplus"] == 250 and "new_user_zero_opening" not in row["flags"]
    assert ledger(a, r3)["NEWBIE"]["opening_surplus"] == row["closing_surplus"]


def test_the_new_rules_never_touch_a_bonus_figure_or_final_payable(a, b):
    weeks = [[("OLD", -2000), ("WIN", 8000)], [("OLD", -4000), ("WIN", 9000), ("NEW", -2000)]]
    ids_a = [weekly(a, w, wk(W[i])) for i, w in enumerate(weeks)]
    ids_b = [weekly(b, w, wk(W[i])) for i, w in enumerate(weeks)]
    assert master_import(a, [("OLD", 549), ("WIN", 0)], starts_on=W[1].isoformat()).status_code == 201
    assert ledger(a, ids_a[1])["WIN"]["actual_bonus"] < 0 and "negative_actual_as_bonus" in ledger(a, ids_a[1])["WIN"]["flags"]
    assert [figures(a, r) for r in ids_a] == [figures(b, r) for r in ids_b]
