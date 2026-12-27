"""
Global Default Bonus and the individual (one user, one week) override.

The global value is frozen per report week (`rm_week_defaults`) the first time the week gets figures, so changing
the setting only ever reaches later weeks.
"""

import pytest

from app.services import rm_surplus_service as rm
from tests.test_report_period import wk
from tests.test_rm_surplus import FIGURES, figures, ledger, master_import, set_default, snap, weekly
from tests.test_date_correction import W

URL = "/rm-surplus/default-bonus"


def current(a):
    r = a.get(URL)
    assert r.status_code == 200, r.text
    return r.json()["default_bonus"]


def fix(a, value, **kw):
    return a.put(URL, json={"default_bonus": value, **kw})


def defaults(a, rid):
    return {n: (r["default_bonus"], r["default_bonus_edited"]) for n, r in ledger(a, rid).items()}


def week(a, n):
    """Week n: three users each lose another 2000 (cumulative totals), so each has a T.B of 60."""
    return weekly(a, [("UA", -2000 * (n + 1)), ("UB", -2000 * (n + 1)), ("UC", -2000 * (n + 1))], wk(W[n]))


def events(db, name):
    return [e for e in db.tables.get("rm_audit_log", []) if e["event"] == name]


def test_the_initial_global_default_is_100_and_new_weeks_use_it(a, fake_db):
    assert a.get(URL).json() == {"default_bonus": 100, "minimum": 100}
    r1 = week(a, 0)
    assert set(defaults(a, r1).values()) == {(100, False)}
    assert [r["default_bonus"] for r in fake_db.tables["rm_week_defaults"]] == [100]


def test_changing_the_global_default_applies_to_new_weeks_only_and_is_audited(a, fake_db):
    r1 = week(a, 0)
    master_import(a, [("UA", 0), ("UB", 0), ("UC", 0)])
    before = dict(ledger(a, r1))
    before_figures = figures(a, r1)

    r = fix(a, 300, reason="client instruction")
    assert r.status_code == 200, r.text
    assert r.json()["default_bonus"] == 300 and current(a) == 300
    assert ledger(a, r1) == before and figures(a, r1) == before_figures

    r2 = week(a, 1)
    assert set(defaults(a, r2).values()) == {(300, False)}
    row = ledger(a, r2)["UA"]  # opening 40, default 300, actual 60
    assert (row["opening_surplus"], row["surplus_addition"], row["closing_surplus"]) == (40, 240, 280)
    assert ledger(a, r1) == before

    a.post_raw("/rm-surplus/resync")
    assert ledger(a, r1) == before

    [event] = events(fake_db, "global_default_bonus_changed")
    assert event["owner_id"] == a.user_id and event["created_at"]
    assert event["details"] == {"old": 100, "new": 300, "admin_id": a.user_id, "reason": "client instruction"}


@pytest.mark.parametrize("value", [200, 500, 150.5])
def test_variable_amounts_can_be_saved_and_updated(a, value):
    assert fix(a, value).status_code == 200 and current(a) == value
    assert fix(a, 100).status_code == 200 and current(a) == 100


def test_saving_the_current_value_changes_and_audits_nothing(a, fake_db):
    assert fix(a, 100).status_code == 200
    assert not events(fake_db, "global_default_bonus_changed") and not fake_db.tables.get("bonus_settings")


@pytest.mark.parametrize("body", [
    {"default_bonus": 0}, {"default_bonus": -100}, {"default_bonus": 99.99}, {"default_bonus": "abc"},
    {"default_bonus": None}, {"default_bonus": 10_000_001}, {"default_bonus": "nan"}, {"default_bonus": "inf"},
    {}, {"default_bonus": 200, "owner_id": "x"},
])
def test_invalid_amounts_are_refused(a, fake_db, body):
    assert a.put(URL, json=body).status_code == 422
    assert current(a) == 100 and not events(fake_db, "global_default_bonus_changed")


def test_the_global_default_needs_a_login_and_belongs_to_one_admin(a, b, client, fake_db):
    from app.api.deps import get_current_user
    from app.main import app

    test_user = app.dependency_overrides.pop(get_current_user)  # the real token check
    try:
        assert client.put("/api/v1" + URL, json={"default_bonus": 500}).status_code == 401
        assert client.get("/api/v1" + URL).status_code == 401
        assert client.put("/api/v1/reports/x/rm-surplus/y/default-bonus", json={"default_bonus": 500}).status_code == 401
    finally:
        app.dependency_overrides[get_current_user] = test_user
    assert fix(a, 250).status_code == 200
    assert current(a) == 250 and current(b) == 100
    assert fix(b, 700).status_code == 200 and current(a) == 250


def test_the_global_default_and_the_bonus_rates_do_not_overwrite_each_other(a):
    assert a.put("/settings", json={"personal_rate": 0.05, "referral_rate": 0.2}).status_code == 200
    assert fix(a, 400).status_code == 200
    s = a.get("/settings").json()
    assert (s["personal_rate"], s["referral_rate"], current(a)) == (0.05, 0.2, 400)
    assert a.put("/settings", json={"personal_rate": 0.03}).status_code == 200
    assert current(a) == 400


def test_setting_the_global_default_first_keeps_the_standard_bonus_rates(a):
    before = a.get("/settings").json()
    fix(a, 200)
    after = a.get("/settings").json()
    assert (after["personal_rate"], after["referral_rate"]) == (before["personal_rate"], before["referral_rate"])


def test_an_override_is_one_user_and_one_week_and_persists(a, fake_db):
    r1 = week(a, 0)
    master_import(a, [("UA", 0), ("UB", 0), ("UC", 0)])
    before_figures = figures(a, r1)

    assert set_default(a, r1, "UB", 300, reason="special").status_code == 200
    assert defaults(a, r1) == {"UA": (100, False), "UB": (300, True), "UC": (100, False)}
    assert current(a) == 100
    r2 = week(a, 1)
    assert set(defaults(a, r2).values()) == {(100, False)}  # not copied into the next week

    # "reopening the app": everything is read again from the database, after a full re-derive
    a.post_raw("/rm-surplus/resync")
    assert defaults(a, r1)["UB"] == (300, True)
    table = {r["username"]: r for r in a.get(f"/reports/{r1}/user-table").json()["rows"]}
    assert (table["UB"]["default_bonus"], table["UB"]["default_bonus_edited"]) == (300, True)
    assert figures(a, r1) == before_figures
    [event] = events(fake_db, "default_bonus_edited")
    assert event["details"]["reason"] == "special"


def test_a_global_change_never_overwrites_an_override(a):
    r1 = week(a, 0)
    set_default(a, r1, "UB", 300)
    fix(a, 500)
    a.post_raw("/rm-surplus/resync")
    assert defaults(a, r1) == {"UA": (100, False), "UB": (300, True), "UC": (100, False)}
    r2 = week(a, 1)
    assert set(defaults(a, r2).values()) == {(500, False)}
    set_default(a, r2, "UB", 100)  # an override below the global value is allowed
    assert defaults(a, r2) == {"UA": (500, False), "UB": (100, True), "UC": (500, False)}


def test_a_user_added_to_an_old_week_later_gets_that_weeks_default(a, fake_db):
    r1 = week(a, 0)
    fix(a, 500)
    gone = next(s for s in fake_db.tables["rm_weekly_surplus"] if s["report_id"] == r1)
    fake_db.tables["rm_weekly_surplus"].remove(gone)
    a.post_raw("/rm-surplus/resync")
    assert set(defaults(a, r1).values()) == {(100, False)}


def test_a_week_from_before_this_feature_stays_at_100(a, fake_db):
    r1 = week(a, 0)
    fake_db.tables["rm_week_defaults"] = []  # snapshots exist, no week record
    fix(a, 500)
    assert [(r["report_id"], r["default_bonus"]) for r in fake_db.tables["rm_week_defaults"]] == [(r1, 100)]


def test_a_calculated_week_without_figures_is_pinned_before_the_change(a, fake_db):
    r1 = week(a, 0)
    fake_db.tables["rm_weekly_surplus"], fake_db.tables["rm_week_defaults"] = [], []  # the sync never ran
    fix(a, 500)
    assert set(defaults(a, r1).values()) == {(100, False)}


def test_changing_the_global_default_writes_no_snapshot_and_no_bonus_table(a, fake_db):
    r1 = week(a, 0)
    tables = ("rm_weekly_surplus", "bonus_results", "calculation_history", "referral_entries", "lr_bonus_ledger")
    before = snap(fake_db, tables)
    fix(a, 900)
    assert snap(fake_db, tables) == before and figures(a, r1)


def test_bonus_results_are_identical_whatever_the_global_default(a, b):
    out = []
    for admin, value in ((a, 100), (b, 900)):
        fix(admin, value)
        r1 = week(admin, 0)
        r2 = week(admin, 1)
        out.append([{n: {f: row[f] for f in FIGURES} for n, row in figures(admin, r).items()} for r in (r1, r2)])
    assert out[0] == out[1]


def test_deleting_a_week_removes_its_record_and_a_new_upload_uses_the_current_value(a, fake_db):
    r1 = week(a, 0)
    assert a.c.delete(f"/api/v1/reports/{r1}", headers=a.h).status_code in (200, 204)
    assert not fake_db.tables["rm_week_defaults"]
    fix(a, 200)
    assert set(defaults(a, week(a, 0)).values()) == {(200, False)}


def test_replacing_a_week_keeps_its_frozen_default(a, fake_db):
    r1 = week(a, 0)
    fix(a, 500)
    rm.reattach_to_report(fake_db, a.user_id, r1, "new-report")
    assert [r["report_id"] for r in fake_db.tables["rm_week_defaults"]] == ["new-report"]


def test_backup_and_restore_keep_the_global_default_and_week_records(a, fake_db):
    r1 = week(a, 0)
    fix(a, 300)
    backup = a.get("/backup").json()
    assert backup["settings"]["rm_default_bonus"] == 300
    assert [r["report_id"] for r in backup["tables"]["rm_week_defaults"]] == [r1]
    fix(a, 700)
    assert a.post("/restore", json=backup).status_code == 200
    assert current(a) == 300 and set(defaults(a, r1).values()) == {(100, False)}
