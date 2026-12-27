"""
Bonus Approval: in weeks under the rule, the Default Bonus reaches the surplus (and the Transferable Bonus) only for
approved users. Weeks before the start date behave exactly as before.

Week n: every user's cumulative total is -2000 * (n + 1), so each has an Actual Bonus (T.B) of 60.
"""

import pytest

from app.services import rm_surplus_calculator as calc
from tests.test_date_correction import W
from tests.test_report_period import wk
from tests.test_rm_surplus import FIGURES, figures, ledger, master_import, pdf_text, set_default, snap, tick, uid, weekly

RULE = "/rm-surplus/approval-rule"
START = wk(W[0])["period_start"]
NAMES = ["UA", "UB", "UC"]
BONUS_TABLES = ("bonus_results", "calculation_history", "referral_entries", "lr_bonus_ledger", "lr_bonus_history",
                "carry_forward_imports", "carry_forward_entries")


def week(a, n, total=None):
    return weekly(a, [(name, total or -2000 * (n + 1)) for name in NAMES], wk(W[n]))


def rule(a, starts_on=START):
    r = a.put(RULE, json={"starts_on": starts_on})
    assert r.status_code == 200, r.text


def closing(a, rid, name="UA"):
    row = ledger(a, rid)[name]
    return row["opening_surplus"], row["surplus_addition"], row["closing_surplus"]


def preview(a, rid):
    r = a.get(f"/reports/{rid}/transferable-bonus/preview")
    assert r.status_code == 200, r.text
    return r.json()


def approvals_log(db):
    return [e for e in db.tables["rm_audit_log"] if e["event"] == "bonus_approval_changed"]


@pytest.mark.parametrize("default,actual,approved,addition", [
    (100, 60, True, 40), (100, 150, True, 0), (100, 60, False, 0), (300, 100, True, 200), (300, 100, False, 0),
    (100, -60, True, 40), (100, -150, True, 0), (100, -60, False, 0),
])
def test_the_formula(default, actual, approved, addition):
    f = calc.compute_week(549, default, actual, approved)
    assert (f.opening, f.addition, f.closing, f.actual_bonus) == (549, addition, 549 + addition, actual)


@pytest.mark.parametrize("opening,default,actual,approved,addition,closing_", [
    (4118, 100, 0, True, 100, 4218), (1923, 100, 60, True, 40, 1963), (1923, 100, 150, True, 0, 1923),
    (1923, 100, 0, False, 0, 1923), (1923, 300, 100, True, 200, 2123), (1923, 300, 100, False, 0, 1923),
])
def test_the_client_examples(opening, default, actual, approved, addition, closing_):
    f = calc.compute_week(opening, default, actual, approved)
    assert (f.opening, f.addition, f.closing) == (opening, addition, closing_)


def test_ticked_adds_the_shortfall_unticked_keeps_the_opening_and_the_balance_carries_forward(a, fake_db):
    master_import(a, [("UA", 549), ("UB", 549), ("UC", 0)])
    rule(a)
    r1 = week(a, 0)
    assert closing(a, r1) == (549, 0, 549)
    assert "not_approved" in ledger(a, r1)["UA"]["flags"]
    r2 = week(a, 1)

    tick(a, r1, "UA")
    assert closing(a, r1) == (549, 40, 589) and closing(a, r1, "UB") == (549, 0, 549)
    assert closing(a, r2) == (589, 0, 589)  # next week opens at it; its own approval is separate
    tick(a, r2, "UB")
    assert closing(a, r2, "UB") == (549, 40, 589) and closing(a, r1, "UB") == (549, 0, 549)

    tick(a, r1, "UA", on=False)
    assert closing(a, r1) == (549, 0, 549) and closing(a, r2) == (549, 0, 549)
    assert ledger(a, r1)["UA"]["actual_bonus"] == 60 and ledger(a, r1)["UA"]["default_bonus"] == 100


def test_the_global_default_and_an_individual_override_are_what_is_approved(a):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    a.put("/rm-surplus/default-bonus", json={"default_bonus": 200})
    rid = week(a, 0)
    set_default(a, rid, "UB", 300)
    tick(a, rid, "UA", "UB")
    assert closing(a, rid, "UA")[1] == 140 and closing(a, rid, "UB")[1] == 240 and closing(a, rid, "UC")[1] == 0
    p = preview(a, rid)
    assert [(l["username"], l["default_bonus"]) for l in p["lines"]] == [("UA", 200), ("UB", 300)]
    assert (p["user_count"], p["total_amount"]) == (2, 500)


def test_a_negative_tb_counts_by_its_amount(a):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    rid = week(a, 0, total=2000)  # a win: T.B -60
    tick(a, rid, "UA")
    assert ledger(a, rid)["UA"]["actual_bonus"] == -60 and closing(a, rid) == (0, 40, 40)
    assert closing(a, rid, "UB") == (0, 0, 0)


def test_weeks_before_the_start_date_are_exactly_as_before(a, fake_db):
    master_import(a, [(n, 0) for n in NAMES])
    r1, r2 = week(a, 0), week(a, 1)
    tick(a, r1, "UA")
    before = ledger(a, r1)
    assert closing(a, r1, "UB") == (0, 40, 40)  # rule off: ticked or not, the Default Bonus counts

    rule(a, wk(W[1])["period_start"])
    assert ledger(a, r1) == before
    assert closing(a, r2) == (40, 0, 40) and closing(a, r2, "UB") == (40, 0, 40)
    rule(a, None)
    assert closing(a, r2) == (40, 40, 80) and ledger(a, r2)["UA"]["flags"] == []


def test_the_preview_shows_old_and_new_and_writes_nothing(a, fake_db):
    master_import(a, [(n, 0) for n in NAMES])
    r1, r2 = week(a, 0), week(a, 1)
    tick(a, r1, "UA")
    before = snap(fake_db, tuple(fake_db.tables))
    p = a.get(RULE + "/preview", params={"starts_on": START}).json()
    assert snap(fake_db, tuple(fake_db.tables)) == before

    first, second = p["weeks"]
    assert (p["current_starts_on"], first["report_id"], first["users"], first["approved"]) == (None, r1, 3, 1)
    assert (first["old_closing_total"], first["new_closing_total"]) == (120, 40)
    assert (second["old_closing_total"], second["new_closing_total"], second["approved"]) == (240, 40, 0)
    assert [(c["username"], c["old_closing"], c["new_closing"]) for c in first["changed"]] == [("UB", 40, 0), ("UC", 40, 0)]

    rule(a)  # what was previewed is what happens
    assert sum(r["closing_surplus"] for r in ledger(a, r2).values()) == 40


def test_approval_is_per_user_and_week_persists_and_is_audited_once(a, fake_db):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    r1, r2 = week(a, 0), week(a, 1)
    tick(a, r1, "UA")
    tick(a, r1, "UA")  # repeated: no duplicate row, no second audit entry
    user = uid(a, r1, "UA")
    assert [(s["report_id"], s["user_id"]) for s in fake_db.tables["user_table_selections"]] == [(r1, user)]
    assert a.get(f"/reports/{r1}/user-table").json()["selected_user_ids"] == [user]
    assert a.get(f"/reports/{r2}/user-table").json()["selected_user_ids"] == []
    tick(a, r1, "UA", on=False)
    log = approvals_log(fake_db)
    assert [(e["details"]["old"], e["details"]["new"]) for e in log] == [
        ("unapproved", "approved"), ("approved", "unapproved")]
    assert all(e["details"]["admin_id"] == a.user_id and e["report_id"] == r1 and e["user_id"] == user
               and e["created_at"] for e in log)


def test_a_failed_re_derive_is_repaired_when_the_week_is_opened(a, fake_db):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    rid = week(a, 0)
    fake_db.table("user_table_selections").insert(
        {"owner_id": a.user_id, "report_id": rid, "user_id": uid(a, rid, "UA")}).execute()
    assert closing(a, rid) == (0, 40, 40)


def test_only_the_logged_in_owner_can_approve_or_set_the_rule(a, b, client):
    from app.api.deps import get_current_user
    from app.main import app

    rid = week(a, 0)
    user = uid(a, rid, "UA")
    test_user = app.dependency_overrides.pop(get_current_user)  # the real token check
    try:
        assert client.put("/api/v1" + RULE, json={"starts_on": START}).status_code == 401
        assert client.get("/api/v1" + RULE + "/preview").status_code == 401
        assert client.put(f"/api/v1/reports/{rid}/user-table/selection",
                          json={"user_ids": [user], "selected": True}).status_code == 401
    finally:
        app.dependency_overrides[get_current_user] = test_user
    r = b.put(f"/reports/{rid}/user-table/selection", json={"user_ids": [user], "selected": True})
    assert r.status_code == 404
    rule(b)
    assert a.get(RULE).json() == {"starts_on": None}


@pytest.mark.parametrize("body", [{}, {"starts_on": "soon"}, {"starts_on": START, "x": 1}])
def test_an_invalid_start_date_is_refused(a, body):
    assert a.put(RULE, json=body).status_code == 422
    assert a.get(RULE).json() == {"starts_on": None}


def test_bonus_exempt_adds_nothing_from_now_on_but_never_rewrites_a_past_week(a, fake_db):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    r1, r2 = week(a, 0), week(a, 1)
    tick(a, r1, "UA")
    tick(a, r2, "UA")
    assert closing(a, r2) == (40, 40, 80)
    assert a.post_raw("/rm-exemptions", json={"username": "UA", "exemption_type": "bonus"}).status_code == 201
    stored = lambda rid: next(s for s in fake_db.tables["rm_weekly_surplus"]
                              if s["report_id"] == rid and s["user_id"] == uid(a, rid, "UA"))["closing_surplus"]
    assert (stored(r1), stored(r2)) == (40, 80)  # both weeks had ended before today's exemption

    fake_db.tables["rm_exemptions"][0]["bonus_exempt_since"] = wk(W[1])["period_start"] + "T00:00:00+05:30"
    a.post_raw("/rm-surplus/resync")
    assert (stored(r1), stored(r2)) == (40, 40)


def test_customer_report_exempt_keeps_the_approval_and_is_approvable_from_the_transfer(a):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    rid = week(a, 0)
    a.post_raw("/rm-exemptions", json={"username": "UC", "exemption_type": "customer_report"})
    p = preview(a, rid)
    [hidden] = p["hidden_users"]
    assert (hidden["username"], hidden["approved"], p["lines"]) == ("UC", False, [])
    r = a.put(f"/reports/{rid}/user-table/selection", json={"user_ids": [hidden["user_id"]], "selected": True})
    assert r.status_code == 200, r.text
    assert [l["username"] for l in preview(a, rid)["lines"]] == ["UC"]
    stored = a.get("/backup").json()["tables"]["rm_weekly_surplus"]
    assert next(s for s in stored if s["user_id"] == hidden["user_id"])["closing_surplus"] == 40


def test_the_pdf_matches_the_tab_and_changes_no_approval_transfer_or_surplus(a, fake_db):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    rid = week(a, 0)
    set_default(a, rid, "UB", 300)
    tick(a, rid, "UA", "UB")
    p = preview(a, rid)
    tables = ("user_table_selections", "rm_weekly_surplus", *BONUS_TABLES)
    before = snap(fake_db, tables)
    pdf = a.post_raw(f"/reports/{rid}/transferable-bonus/pdf")
    assert pdf.status_code == 200, pdf.text
    assert snap(fake_db, tables) == before
    text = pdf_text(pdf.content)
    for wanted in ("Approved users", "Total Transferable", "Approved Default Bonus", "UA", "UB", "400.00"):
        assert wanted in text, wanted
    assert "UC" not in text
    assert float(pdf.headers["X-Export-Total"]) == p["total_amount"] == sum(l["default_bonus"] for l in p["lines"])
    assert int(pdf.headers["X-Export-Users"]) == p["user_count"] == len({l["user_id"] for l in p["lines"]}) == 2


def test_the_tab_shows_a_recorded_transfer_without_changing_it(a, fake_db):
    rid = week(a, 0)
    tick(a, rid, "UA", "UB")
    row = next(r for r in fake_db.tables.get("lr_bonus_ledger", []) if r["user_id"] == uid(a, rid, "UA"))
    row["actual_transferred"] = 25
    sent = {l["username"]: l["actual_transferred"] for l in preview(a, rid)["lines"]}
    assert sent == {"UA": 25, "UB": None}


def test_a_recorded_payment_belongs_to_its_own_user_and_week_only(a, fake_db):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    r1, r2 = week(a, 0), week(a, 1)
    tick(a, r1, "UA", "UB")
    tick(a, r2, "UA")
    r = a.patch(f"/reports/{r1}/lr-ledger/{uid(a, r1, 'UA')}", json={"actual_transferred": 100})
    assert r.status_code == 200, r.text
    before = snap(fake_db, ("lr_bonus_ledger", "lr_bonus_history"))

    def paid(rid):
        table = a.get(f"/reports/{rid}/user-table").json()
        return {row["username"]: row["transferred_bonus"] for row in table["rows"]}

    assert paid(r1) == {"UA": 100, "UB": None, "UC": None}
    assert paid(r2) == {"UA": None, "UB": None, "UC": None}
    assert preview(a, r2)["total_amount"] == 100
    assert snap(fake_db, ("lr_bonus_ledger", "lr_bonus_history")) == before  # reading records no payment


def test_approval_never_changes_a_bonus_figure(a):
    master_import(a, [(n, 0) for n in NAMES])
    rid = week(a, 0)
    before = figures(a, rid)
    rule(a)
    tick(a, rid, "UA")
    tick(a, rid, "UA", on=False)
    rule(a, None)
    assert figures(a, rid) == before and set(before["UA"]) == set(FIGURES)


def test_backup_restores_the_rule_and_approvals(a, fake_db):
    master_import(a, [(n, 0) for n in NAMES])
    rule(a)
    rid = week(a, 0)
    tick(a, rid, "UA")
    backup = a.get("/backup").json()
    rule(a, None)
    fake_db.tables["user_table_selections"] = []
    assert a.post("/restore", json=backup).status_code == 200
    assert a.get(RULE).json() == {"starts_on": START}
    assert closing(a, rid) == (0, 40, 40) and closing(a, rid, "UB") == (0, 0, 0)
