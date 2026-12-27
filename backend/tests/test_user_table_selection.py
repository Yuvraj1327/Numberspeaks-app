"""
Saved checkbox selection of the User Table (user_table_selections): per owner + report + user.

A tick is only a saved tick-mark: it must survive reopening / logging in again (a fresh GET reads it back from the
database), stay separate per weekly report and per admin, and never change a calculated figure, a transfer
record or any other stored row.
"""

import csv
import io

from tests.test_user_table import by_name, snapshot, table


def sel_url(rid):
    return f"/reports/{rid}/user-table/selection"


def ids_of(a, rid, *names):
    t = by_name(table(a, rid))
    return [t[n]["user_id"] for n in names]


def tick(a, rid, *names, selected=True):
    r = a.put(sel_url(rid), json={"user_ids": ids_of(a, rid, *names), "selected": selected})
    assert r.status_code == 200, r.text
    return r.json()


def test_nothing_is_ticked_until_the_admin_ticks(a):
    rid, _ = a.run_week([("U1", -1000), ("U2", 500)], "w.pdf")
    assert table(a, rid)["selected_user_ids"] == []
    assert a.get(sel_url(rid)).json() == {"report_id": rid, "user_ids": []}


def test_a_tick_is_saved_and_comes_back_when_the_report_is_reopened(a, fake_db):
    rid, _ = a.run_week([("U1", -1000), ("U2", 500), ("U3", 0)], "w.pdf")
    saved = tick(a, rid, "U1", "U3")
    u1, u3 = ids_of(a, rid, "U1", "U3")
    assert sorted(saved["user_ids"]) == sorted([u1, u3])
    # it is really in the database ("force-close the app / log in again" = a brand-new request)
    stored = fake_db.tables["user_table_selections"]
    assert {(r["report_id"], r["user_id"]) for r in stored} == {(rid, u1), (rid, u3)}
    assert all(r["owner_id"] == a.user_id for r in stored)
    for _ in range(2):  # reopen twice
        assert sorted(table(a, rid)["selected_user_ids"]) == sorted([u1, u3])
        assert sorted(a.get(sel_url(rid)).json()["user_ids"]) == sorted([u1, u3])


def test_ticking_twice_is_idempotent_and_unticking_removes_only_that_user(a, fake_db):
    rid, _ = a.run_week([("U1", -1000), ("U2", 500)], "w.pdf")
    tick(a, rid, "U1")
    tick(a, rid, "U1", "U2")  # U1 again: no duplicate, no error
    assert len(fake_db.tables["user_table_selections"]) == 2
    after = tick(a, rid, "U1", selected=False)
    assert after["user_ids"] == ids_of(a, rid, "U2")
    assert tick(a, rid, "U1", selected=False)["user_ids"] == ids_of(a, rid, "U2")  # unticking again is fine


def test_two_devices_merge_instead_of_overwriting_each_other(a):
    rid, _ = a.run_week([("U1", -1000), ("U2", 500), ("U3", 0)], "w.pdf")
    tick(a, rid, "U1")  # phone
    tick(a, rid, "U2")  # tablet, which never saw U1's tick
    assert sorted(a.get(sel_url(rid)).json()["user_ids"]) == sorted(ids_of(a, rid, "U1", "U2"))


def test_deselect_all_clears_only_this_report(a):
    r1, _ = a.run_week([("U1", -1000), ("U2", 500)], "w1.pdf")
    r2, _ = a.run_week([("U1", -2000), ("U2", 100)], "w2.pdf")
    tick(a, r1, "U1", "U2")
    tick(a, r2, "U2")
    assert a.delete(sel_url(r1)).json() == {"report_id": r1, "user_ids": []}
    assert table(a, r1)["selected_user_ids"] == []
    assert table(a, r2)["selected_user_ids"] == ids_of(a, r2, "U2")


def test_each_weekly_report_keeps_its_own_selection(a):
    r1, _ = a.run_week([("U1", -1000), ("U2", 500)], "w1.pdf")
    r2, _ = a.run_week([("U1", -2000), ("U2", 100)], "w2.pdf")
    tick(a, r1, "U1")
    tick(a, r2, "U2")
    assert table(a, r1)["selected_user_ids"] == ids_of(a, r1, "U1")
    assert table(a, r2)["selected_user_ids"] == ids_of(a, r2, "U2")


def test_a_user_that_is_not_in_the_report_is_refused_and_nothing_is_saved(a, fake_db):
    r1, _ = a.run_week([("U1", -1000)], "w1.pdf")
    r2, _ = a.run_week([("U1", -1000), ("ONLY2", 5)], "w2.pdf")
    only2 = ids_of(a, r2, "ONLY2")[0]
    u1 = ids_of(a, r1, "U1")[0]
    bad = a.put(sel_url(r1), json={"user_ids": [u1, only2], "selected": True})
    assert bad.status_code == 422
    garbage = a.put(sel_url(r1), json={"user_ids": ["not-a-uuid"], "selected": True})
    assert garbage.status_code == 422
    assert fake_db.tables.get("user_table_selections", []) == []  # all-or-nothing


def test_request_shape_is_validated(a):
    rid, _ = a.run_week([("U1", -1000)], "w.pdf")
    assert a.put(sel_url(rid), json={"user_ids": [], "selected": True}).status_code == 422
    assert a.put(sel_url(rid), json={"user_ids": ids_of(a, rid, "U1")}).status_code == 422
    # the owner is never taken from the request
    assert a.put(sel_url(rid), json={"user_ids": ids_of(a, rid, "U1"), "selected": True, "owner_id": "x"}).status_code == 422


def test_another_admin_cannot_read_or_change_my_selection(a, b, client, fake_db):
    rid, _ = a.run_week([("U1", -1000), ("U2", 500)], "w.pdf")
    tick(a, rid, "U1")
    u1 = ids_of(a, rid, "U1")[0]
    assert b.get(sel_url(rid)).status_code == 404
    assert b.put(sel_url(rid), json={"user_ids": [u1], "selected": False}).status_code == 404
    assert b.delete(sel_url(rid)).status_code == 404
    assert client.get("/api/v1" + sel_url(rid)).status_code in (401, 403)
    assert table(a, rid)["selected_user_ids"] == [u1]
    # B's own week with the same user names has its own, separate (empty) selection
    rb, _ = b.run_week([("U1", -1000), ("U2", 500)], "w.pdf")
    assert table(b, rb)["selected_user_ids"] == []


def test_ticking_changes_no_calculation_transfer_or_stored_result(a, fake_db):
    rid, _ = a.run_week([("U1", -10000), ("U2", 4000)], "w.pdf")
    ignored = ("user_table_selections", "rm_audit_log")  # the approval itself and its audit trail
    before = {t: rows for t, rows in snapshot(fake_db).items() if t not in ignored}
    results_before = a.results(rid)
    tick(a, rid, "U1", "U2")
    tick(a, rid, "U1", selected=False)
    a.delete(sel_url(rid))
    after = {t: rows for t, rows in snapshot(fake_db).items() if t not in ignored}
    assert after == before
    assert a.results(rid) == results_before
    # ticking is not a transfer: the Transferred Bonus stays "not recorded"
    assert all(r["transferred_bonus"] is None for r in table(a, rid)["rows"])


def test_a_recalculation_keeps_the_ticks(a):
    rid, _ = a.run_week([("U1", -1000), ("U2", 500)], "w.pdf")
    tick(a, rid, "U2")
    again = a.post(f"/reports/{rid}/calculate-bonus")
    assert again.status_code in (200, 409)
    assert table(a, rid)["selected_user_ids"] == ids_of(a, rid, "U2")


def test_csv_checkbox_column_is_yes_for_ticked_users_only(a):
    rid, _ = a.run_week([("U1", -1000), ("U2", 500), ("U3", 0)], "w.pdf")
    tick(a, rid, "U2")
    lines = list(csv.reader(io.StringIO(a.get(f"/reports/{rid}/user-table.csv").text)))
    assert lines[0][6] == "Checkbox"
    boxes = {line[0]: line[6] for line in lines[1:]}
    assert boxes == {"U1": "", "U2": "Yes", "U3": ""}


def test_deleting_the_report_removes_its_ticks_but_not_other_weeks(a, fake_db):
    r1, _ = a.run_week([("U1", -1000)], "w1.pdf")
    r2, _ = a.run_week([("U1", -2000)], "w2.pdf")
    tick(a, r1, "U1")
    tick(a, r2, "U1")
    assert a.delete(f"/reports/{r2}").status_code in (200, 204)
    assert {r["report_id"] for r in fake_db.tables["user_table_selections"]} == {r1}


def test_replacing_a_weeks_report_keeps_its_ticks(a, fake_db):
    period = {"period_start": "2026-03-02", "period_end": "2026-03-08"}
    rid, _ = a.run_week([("U1", -1000), ("U2", 500)], "w.pdf", period=period)
    tick(a, rid, "U2")
    up = a.upload([("U1", -1500), ("U2", 700)], "w-fixed.pdf", period={**period, "replace": "true"})
    assert up.status_code == 200, up.text
    new_id = up.json()["report_id"]
    assert new_id != rid
    assert table(a, new_id)["selected_user_ids"] == ids_of(a, new_id, "U2")


def test_backup_includes_the_ticks_and_restores_them(a, fake_db):
    rid, _ = a.run_week([("U1", -1000), ("U2", 500)], "w.pdf")
    tick(a, rid, "U1")
    backup = a.get("/backup").json()
    assert [r["user_id"] for r in backup["tables"]["user_table_selections"]] == ids_of(a, rid, "U1")
    for t in ("user_table_selections", "bonus_results", "reports", "users"):
        fake_db.tables[t] = []
    assert a.post("/restore", json=backup).status_code == 200
    assert table(a, rid)["selected_user_ids"] == ids_of(a, rid, "U1")


# --- real RM REPORT data (348 usernames) ---------------------------------------------------------------------

from tests.test_user_table import needs_real, real_week  # noqa: E402,F401  (fixture re-used)


@needs_real
def test_real_report_select_all_then_reopen_then_deselect_some(a, real_week):
    rid, _ = real_week
    every = [r["user_id"] for r in table(a, rid)["rows"]]
    assert len(every) == 348
    assert len(tick_ids(a, rid, every)["user_ids"]) == 348  # "Select all" in one request
    reopened = table(a, rid)
    assert len(reopened["selected_user_ids"]) == 348 and reopened["totals"]["users"] == 348
    lines = list(csv.reader(io.StringIO(a.get(f"/reports/{rid}/user-table.csv").text)))
    assert [l[6] for l in lines[1:]].count("Yes") == 348
    assert len(tick_ids(a, rid, every[:48], selected=False)["user_ids"]) == 300
    assert len(table(a, rid)["selected_user_ids"]) == 300


def tick_ids(a, rid, ids, selected=True):
    r = a.put(sel_url(rid), json={"user_ids": ids, "selected": selected})
    assert r.status_code == 200, r.text
    return r.json()
