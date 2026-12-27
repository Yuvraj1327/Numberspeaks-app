"""
Exempted IDs: hidden from the RM Report (every type), customer report eligibility, audit, and nothing else moves.
"""

import csv
import io

import pytest

from app.services import rm_exemption_service
from tests.test_date_correction import W
from tests.test_report_period import wk
from tests.test_rm_surplus import figures, generate, ledger, master_import, set_default, snap, tick, uid, weekly

URL = "/rm-exemptions"
NAMES = ["938MARUTHI", "938MARUTHI4777", "UC", "UD"]
TABLES = ("bonus_results", "calculation_history", "referral_entries", "lr_bonus_ledger", "rm_weekly_surplus",
          "rm_master_surplus_entries", "user_table_selections", "users")


def week(a, n=0):
    return weekly(a, [(name, -2000 * (n + 1)) for name in NAMES], wk(W[n]))


def add(a, username, kind="bonus", **kw):
    return a.post_raw(URL, json={"username": username, "exemption_type": kind, **kw})


def listed(a, q=None):
    r = a.get(URL, params={"q": q} if q else None)
    assert r.status_code == 200, r.text
    return {e["username"]: e for e in r.json()}


def table(a, rid):
    r = a.get(f"/reports/{rid}/user-table")
    assert r.status_code == 200, r.text
    return r.json()


def shown(a, rid):
    return [r["username"] for r in table(a, rid)["rows"]]


def history(a, q=None):
    return a.get(URL + "/history", params={"q": q} if q else None).json()


def remove(a, user_id, **params):
    return a.c.delete(f"/api/v1{URL}/{user_id}", headers=a.h, params=params)


@pytest.mark.parametrize("kind,bonus,eligible", [
    ("bonus", True, True), ("customer_report", False, False), ("both", True, False),
])
def test_each_type_is_stored_and_hides_the_user_from_the_rm_report(a, fake_db, kind, bonus, eligible):
    rid = week(a)
    r = add(a, "UC", kind, reason="client list")
    assert r.status_code == 201, r.text
    e = listed(a)["UC"]
    assert (e["exemption_type"], e["bonus_exempt"], e["customer_report_eligible"], e["reason"]) == (
        kind, bonus, eligible, "client list")
    assert e["created_at"].endswith("+05:30")
    assert shown(a, rid) == ["938MARUTHI", "938MARUTHI4777", "UD"]
    assert "UC" not in ledger(a, rid)
    ineligible = rm_exemption_service.customer_report_ineligible(fake_db, a.user_id)
    assert (e["user_id"] in ineligible) is (not eligible)


def test_totals_counts_csv_and_the_review_list_leave_exempted_users_out(a):
    rid = week(a)
    master_import(a, [("938MARUTHI", 10)])  # the other three need review
    before = table(a, rid)
    assert before["totals"]["users"] == 4 and before["ledger_review_count"] == 3
    add(a, "UC")

    after = table(a, rid)
    assert after["totals"]["users"] == 3 and after["totals"]["default_total"] == 300
    assert after["totals"]["actual_total"] == before["totals"]["actual_total"] - 60
    assert after["ledger_review_count"] == 2
    rows = list(csv.reader(io.StringIO(a.get(f"/reports/{rid}/user-table.csv").text)))
    assert [r[0] for r in rows[1:]] == ["938MARUTHI", "938MARUTHI4777", "UD"]
    assert "UC" not in {u["username"] for u in a.get("/rm-surplus/master").json()["unresolved"]}


def test_past_and_new_weeks_both_hide_the_user(a):
    r1 = week(a, 0)
    add(a, "UC")
    r2 = week(a, 1)
    assert "UC" not in shown(a, r1) and "UC" not in shown(a, r2)


def test_ids_are_matched_exactly_and_similar_ones_stay_separate(a):
    rid = week(a)
    assert add(a, "938maruthi ").status_code == 201  # case and spaces only, as everywhere in the app
    assert list(listed(a)) == ["938MARUTHI"]
    assert shown(a, rid) == ["938MARUTHI4777", "UC", "UD"]
    for wrong in ("938MARUTH", "938MARUTHI47", "MARUTHI", "938MARUTHI-4777", "nobody"):
        assert add(a, wrong).status_code == 422, wrong
    assert len(listed(a)) == 1


def test_search_looks_inside_the_exempted_list(a):
    week(a)
    for name in NAMES[:3]:
        add(a, name)
    assert list(listed(a, "4777")) == ["938MARUTHI4777"]
    assert list(listed(a, "maruthi")) == ["938MARUTHI", "938MARUTHI4777"]
    assert listed(a, "UD") == {}
    assert {e["username"] for e in history(a, "uc")} == {"UC"}


def test_a_duplicate_entry_is_refused(a, fake_db):
    week(a)
    assert add(a, "UC", "bonus").status_code == 201
    assert add(a, "uc", "both").status_code == 409
    assert listed(a)["UC"]["exemption_type"] == "bonus" and len(fake_db.tables["rm_exemptions"]) == 1
    assert len(history(a)) == 1


def test_changing_and_removing_is_audited_and_restores_everything(a, fake_db):
    rid = week(a)
    master_import(a, [(n, 5) for n in NAMES])
    before_table, before_data = table(a, rid), snap(fake_db, TABLES)
    user = uid(a, rid, "UC")
    add(a, "UC", "bonus", reason="first")

    r = a.put(f"{URL}/{user}", json={"exemption_type": "both", "reason": "second"})
    assert r.status_code == 200 and r.json()["customer_report_eligible"] is False
    assert a.put(f"{URL}/{user}", json={"exemption_type": "both"}).status_code == 200  # no change, not recorded
    assert remove(a, user, reason="third").status_code == 204

    assert [(e["action"], e["old_type"], e["new_type"], e["reason"]) for e in history(a)] == [
        ("removed", "both", None, "third"), ("changed", "bonus", "both", "second"), ("added", None, "bonus", "first")]
    assert all(e["admin_id"] == a.user_id and e["at"] and e["user_id"] == user for e in history(a))
    assert listed(a) == {} and table(a, rid) == before_table and snap(fake_db, TABLES) == before_data
    assert remove(a, user).status_code == 404
    assert a.put(f"{URL}/{user}", json={"exemption_type": "bonus"}).status_code == 404


@pytest.mark.parametrize("body", [
    {"username": "UC", "exemption_type": "everything"}, {"username": "", "exemption_type": "bonus"},
    {"username": "UC"}, {"exemption_type": "bonus"},
    {"username": "UC", "exemption_type": "bonus", "owner_id": "x"},
])
def test_invalid_requests_are_refused(a, body):
    week(a)
    assert a.post_raw(URL, json=body).status_code == 422
    assert listed(a) == {}


def test_only_a_logged_in_admin_can_use_it_and_only_for_their_own_users(a, b, client):
    from app.api.deps import get_current_user
    from app.main import app

    rid = week(a)
    add(a, "UC")
    user = uid(a, rid, "UC")
    test_user = app.dependency_overrides.pop(get_current_user)  # the real token check
    try:
        base = "/api/v1" + URL
        assert client.get(base).status_code == 401
        assert client.get(base + "/history").status_code == 401
        assert client.post(base, json={"username": "UD", "exemption_type": "bonus"}).status_code == 401
        assert client.put(f"{base}/{user}", json={"exemption_type": "both"}).status_code == 401
        assert client.delete(f"{base}/{user}").status_code == 401
    finally:
        app.dependency_overrides[get_current_user] = test_user
    assert listed(b) == {} and history(b) == []
    assert add(b, "UC").status_code == 422
    assert b.put(f"{URL}/{user}", json={"exemption_type": "both"}).status_code == 404
    assert remove(b, user).status_code == 404
    assert listed(a)["UC"]["exemption_type"] == "bonus"


def test_figures_and_the_surplus_ledger_are_the_same_with_and_without_exemptions(a, b, fake_db):
    out = []
    for admin, exempt in ((a, False), (b, True)):
        r1 = week(admin, 0)
        master_import(admin, [(n, 100) for n in NAMES])
        if exempt:
            add(admin, "UC", "both")
        r2 = week(admin, 1)
        mine = sorted(
            (s["period_start"], s["opening_surplus"], s["default_bonus"], s["actual_bonus"], s["closing_surplus"])
            for s in fake_db.tables["rm_weekly_surplus"] if s["owner_id"] == admin.user_id)
        out.append((mine, {n: figures(admin, r) for n, r in (("w1", r1), ("w2", r2))}))
    assert out[0] == out[1]


def test_adding_an_exemption_writes_nothing_else(a, fake_db):
    rid = week(a)
    before = snap(fake_db, TABLES)
    payable = figures(a, rid)
    add(a, "UC", "both")
    assert snap(fake_db, TABLES) == before and figures(a, rid) == payable
    assert "UC" in a.results(rid)  # the bonus Results are not the RM Report


def test_a_customer_report_exempt_user_is_hidden_but_stays_transferable(a, fake_db):
    rid = week(a)
    tick(a, rid, "UC", "UD")
    hidden = uid(a, rid, "UC")
    add(a, "UC", "customer_report")

    assert table(a, rid)["selected_user_ids"] == [uid(a, rid, "UD")]
    preview = a.get(f"/reports/{rid}/transferable-bonus/preview").json()
    assert [l["username"] for l in preview["lines"]] == ["UC", "UD"] and preview["total_amount"] == 200
    assert [(u["username"], u["approved"]) for u in preview["hidden_users"]] == [("UC", True)]
    assert generate(a, rid).status_code == 200
    a.c.delete(f"/api/v1/reports/{rid}/user-table/selection", headers=a.h)  # deselect all
    assert [r["user_id"] for r in fake_db.tables["user_table_selections"]] == [hidden]

    remove(a, hidden)
    assert table(a, rid)["selected_user_ids"] == [hidden]


@pytest.mark.parametrize("kind", ["bonus", "both"])
def test_a_bonus_exempt_user_is_left_out_of_the_transfer_and_cannot_be_approved(a, kind):
    rid = week(a)
    tick(a, rid, "UC", "UD")
    hidden = uid(a, rid, "UC")
    add(a, "UC", kind)
    preview = a.get(f"/reports/{rid}/transferable-bonus/preview").json()
    assert [l["username"] for l in preview["lines"]] == ["UD"] and preview["hidden_users"] == []
    assert preview["total_amount"] == 100 and preview["skipped_unticked_count"] == 0
    r = a.put(f"/reports/{rid}/user-table/selection", json={"user_ids": [hidden], "selected": True})
    assert r.status_code == 422


def test_the_default_bonus_of_a_hidden_user_cannot_be_edited(a):
    rid = week(a)
    user = uid(a, rid, "UC")
    add(a, "UC")
    r = a.put(f"/reports/{rid}/rm-surplus/{user}/default-bonus", json={"default_bonus": 300})
    assert r.status_code == 409 and r.headers["X-Error-Code"] == "rm_user_exempt"
    remove(a, user)
    assert set_default(a, rid, "UC", 300).status_code == 200


def test_backup_and_restore_keep_the_exempted_list(a, fake_db):
    week(a)
    add(a, "UC", "both", reason="kept")
    backup = a.get("/backup").json()
    assert [r["exemption_type"] for r in backup["tables"]["rm_exemptions"]] == ["both"]
    fake_db.tables["rm_exemptions"] = []
    assert a.post("/restore", json=backup).status_code == 200
    assert listed(a)["UC"]["reason"] == "kept"
