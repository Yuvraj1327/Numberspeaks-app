"""
PATCH /reports/{id}/period — Edit Week Dates.

Covers validation, the exact-duplicate period (overlaps are allowed), the audit row, the preserved upload time, the
Carry Forward PDF staying on the same week, and — above all — historical integrity: a change that would
make a saved calculation wrong (week order, referral boundaries) is refused and writes nothing.
"""

from datetime import date, timedelta

import pytest

from tests.test_carry_forward import build_surplus_pdf, confirm_cf

CALC_FIELDS = (
    "profit_loss", "bonus_amount", "calculation_status", "calc_basis", "previous_report_total", "current_report_total",
    "weekly_change", "bonus_basis", "personal_adjustment", "referral_adjustment", "previous_balance",
    "final_balance", "payable_bonus", "carry_forward_balance", "own_lb", "total_rb", "total_bonus",
)
ROWS = [("U100", -10000), ("U200", -1000), ("U300", 5000)]


def wk(start: date, days: int = 6) -> dict:
    return {"period_start": start.isoformat(), "period_end": (start + timedelta(days=days)).isoformat()}


def edit(api, rid, start, end=None):
    end = end or (date.fromisoformat(start) + timedelta(days=6)).isoformat()
    return api.patch(f"/reports/{rid}/period", json={"period_start": start, "period_end": end})


def figures(api, rid):
    return {n: {f: r.get(f) for f in CALC_FIELDS} for n, r in api.results(rid).items()}


def table_snapshot(db, *tables):
    return {t: [dict(r) for r in db.tables.get(t, [])] for t in tables}


# --- editing ----------------------------------------------------------------------------------------


def test_dates_change_everywhere_and_the_upload_time_does_not(a):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    before = a.get(f"/reports/{rid}").json()
    r = edit(a, rid, "2026-03-03")
    assert r.status_code == 200, r.text
    body = r.json()
    assert (body["period_start"], body["period_end"]) == ("2026-03-03", "2026-03-09")
    assert body["uploaded_at"] == before["uploaded_at"] and body["status"] == "completed"
    # reports list, single report, user weekly history all show the new week
    assert [x["period_start"] for x in a.get("/reports").json()] == ["2026-03-03"]
    assert a.get(f"/reports/{rid}").json()["period_start"] == "2026-03-03"
    user = a.results(rid)["U100"]["user_id"]
    week = a.get(f"/users/{user}/weeks").json()["weeks"][0]
    assert (week["period_start"], week["period_end"]) == ("2026-03-03", "2026-03-09")


def test_editing_never_changes_a_calculated_figure(a):
    rid, _ = a.run_week(ROWS, "w1.pdf", period=wk(date(2026, 3, 2)))
    rid2, _ = a.run_week([("U100", -12000), ("U200", 500), ("U300", 7000)], "w2.pdf", period=wk(date(2026, 3, 9)))
    before = (figures(a, rid), figures(a, rid2))
    # both weeks are calculated; nudging each inside the gap that keeps the order is safe
    assert edit(a, rid, "2026-03-01", "2026-03-07").status_code == 200
    assert edit(a, rid2, "2026-03-10", "2026-03-16").status_code == 200
    assert (figures(a, rid), figures(a, rid2)) == before


def test_other_data_is_untouched(a, fake_db):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    snap = table_snapshot(fake_db, "bonus_results", "users", "calculation_history", "referral_entries")
    assert edit(a, rid, "2026-03-04").status_code == 200
    assert table_snapshot(fake_db, "bonus_results", "users", "calculation_history", "referral_entries") == snap
    rep = fake_db.tables["reports"][0]
    assert rep["id"] == rid and rep["status"] == "completed"


# --- validation ---------------------------------------------------------------------------------------


@pytest.mark.parametrize(
    "start,end",
    [
        ("2026-03-10", "2026-03-09"),   # end before start
        ("2026-03-01", "2026-04-15"),   # longer than a month
        ("2026-13-01", "2026-13-07"),   # not a date
        ("03/03/2026", "09/03/2026"),   # wrong format
        ("", ""),
    ],
)
def test_invalid_dates_are_rejected_and_nothing_changes(a, fake_db, start, end):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    r = a.patch(f"/reports/{rid}/period", json={"period_start": start, "period_end": end})
    assert r.status_code == 422
    assert a.get(f"/reports/{rid}").json()["period_start"] == "2026-03-02"
    assert fake_db.tables.get("report_period_edits", []) == []


def test_unchanged_dates_are_not_an_edit(a, fake_db):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    assert edit(a, rid, "2026-03-02").status_code == 422
    assert fake_db.tables.get("report_period_edits", []) == []


def test_only_the_two_dates_are_accepted_no_owner_no_upload_time(a, b, fake_db):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    r = a.patch(f"/reports/{rid}/period", json={
        "period_start": "2026-03-03", "period_end": "2026-03-09", "uploaded_at": "2001-01-01T00:00:00Z",
        "owner_id": b.user_id})
    assert r.status_code == 422
    assert fake_db.tables["reports"][0]["owner_id"] == a.user_id


# --- duplicates and overlaps --------------------------------------------------------------------------


def test_overlapping_dates_are_allowed_but_the_exact_same_period_is_not(a, fake_db):
    r1, _ = a.run_week(ROWS, "w1.pdf", period=wk(date(2026, 3, 2)))
    r2, _ = a.run_week(ROWS, "w2.pdf", period=wk(date(2026, 3, 16)))
    same = edit(a, r2, "2026-03-02")
    assert same.status_code == 409 and same.headers["x-error-code"] == "period_exists"
    assert a.get(f"/reports/{r2}").json()["period_start"] == "2026-03-16"  # nothing was written
    for start in ("2026-03-08", "2026-03-04"):      # touches / sits inside the other week: now allowed
        ok = edit(a, r2, start)
        assert ok.status_code == 200, (start, ok.text)
        assert ok.json()["period_start"] == start
    assert a.get(f"/reports/{r1}").json()["period_start"] == "2026-03-02"  # the other week is untouched
    assert edit(a, r2, "2026-03-02", "2026-03-09").status_code == 200  # same start, a different end: fine


def test_an_overlap_changes_no_figure_and_is_audited(a, fake_db):
    r1, _ = a.run_week(ROWS, "w1.pdf", period=wk(date(2026, 3, 2)))
    r2, _ = a.run_week(ROWS, "w2.pdf", period=wk(date(2026, 3, 9)))
    before = {rid: a.results(rid) for rid in (r1, r2)}
    assert edit(a, r2, "2026-03-05", "2026-03-11").status_code == 200  # overlaps week 1, order unchanged
    assert {rid: a.results(rid) for rid in (r1, r2)} == before
    assert len(fake_db.tables["report_period_edits"]) == 1


def test_a_week_does_not_overlap_itself(a):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    assert edit(a, rid, "2026-03-04", "2026-03-06").status_code == 200   # shrink inside its own old dates


# --- historical integrity -----------------------------------------------------------------------------


def test_moving_past_a_calculated_week_is_refused_with_a_clear_reason(a, fake_db):
    r1, _ = a.run_week(ROWS, "w1.pdf", period=wk(date(2026, 3, 2)))
    r2, _ = a.run_week(ROWS, "w2.pdf", period=wk(date(2026, 3, 9)))
    snap = table_snapshot(fake_db, "reports", "bonus_results", "report_period_edits")
    r = edit(a, r2, "2026-02-23")     # would now come BEFORE week 1
    assert r.status_code == 409 and r.headers["x-error-code"] == "period_order_locked"
    assert "order" in r.json()["detail"] and "calculated" in r.json()["detail"]
    r = edit(a, r1, "2026-03-16")     # the earlier week jumping after week 2
    assert r.status_code == 409 and r.headers["x-error-code"] == "period_order_locked"
    assert table_snapshot(fake_db, "reports", "bonus_results", "report_period_edits") == snap


def test_a_calculated_week_cannot_cross_even_an_uncalculated_one(a):
    r1, _ = a.run_week(ROWS, "w1.pdf", period=wk(date(2026, 3, 2)))
    up = a.upload(ROWS, "w2.pdf", period=wk(date(2026, 3, 16)))
    assert up.status_code == 200
    r = edit(a, r1, "2026-03-23")      # calculated week 1 would move after pending week 2
    assert r.status_code == 409 and r.headers["x-error-code"] == "period_order_locked"


def test_an_uncalculated_week_can_move_across_other_uncalculated_weeks(a):
    a1 = a.upload(ROWS, "w1.pdf", period=wk(date(2026, 3, 2))).json()["report_id"]
    a2 = a.upload(ROWS, "w2.pdf", period=wk(date(2026, 3, 9))).json()["report_id"]
    assert edit(a, a2, "2026-02-23").status_code == 200
    order = [x["report_id"] for x in a.get("/reports").json()]
    assert order == [a1, a2]           # newest week first


def test_an_uncalculated_week_cannot_jump_over_a_calculated_one(a):
    done, _ = a.run_week(ROWS, "w1.pdf", period=wk(date(2026, 3, 9)))
    pending = a.upload(ROWS, "w2.pdf", period=wk(date(2026, 3, 16))).json()["report_id"]
    # moving it BEFORE the calculated week would make that week's carry-forward stale
    assert edit(a, pending, "2026-03-02").status_code == 409
    # but moving it later, away from the calculated week, keeps the order
    assert edit(a, pending, "2026-03-23").status_code == 200


def test_crossing_a_referral_date_is_refused(a, fake_db):
    a1 = a.upload(ROWS, "w1.pdf", period=wk(date(2026, 3, 2))).json()["report_id"]
    a2 = a.upload(ROWS, "w2.pdf", period=wk(date(2026, 3, 16))).json()["report_id"]
    users = a.results(a2)
    link = a.post("/referral-links", json={
        "referrer_user_id": users["U100"]["user_id"], "referred_user_id": users["U200"]["user_id"],
        "from_report_id": a2})
    assert link.status_code in (200, 201), link.text
    snap = table_snapshot(fake_db, "reports", "referral_entries")
    r = edit(a, a2, "2026-03-11")      # starts before the referral's first week
    assert r.status_code == 409 and r.headers["x-error-code"] == "period_referral_locked"
    assert table_snapshot(fake_db, "reports", "referral_entries") == snap
    assert edit(a, a2, "2026-03-17").status_code == 200   # still on/after it: unchanged applicability


# --- Carry Forward stays on the same week ---------------------------------------------------------------


def test_carry_forward_pdf_stays_linked_and_its_submission_time_is_preserved(a, fake_db):
    rid, _ = a.run_week(ROWS, "main.pdf", period=wk(date(2026, 3, 2)))
    assert confirm_cf(a, rid, build_surplus_pdf([("U100", 735), ("U200", 0)])).status_code == 201
    imp_before = dict(fake_db.tables["carry_forward_imports"][0])
    entries_before = [dict(e) for e in fake_db.tables["carry_forward_entries"]]
    uploaded_before = a.get(f"/reports/{rid}").json()["uploaded_at"]

    assert edit(a, rid, "2026-03-05").status_code == 200

    imp = fake_db.tables["carry_forward_imports"][0]
    assert imp["report_id"] == rid and imp["status"] == "active"
    assert (imp["period_start"], imp["period_end"]) == ("2026-03-05", "2026-03-11")
    for key in ("submitted_at", "submitted_timezone", "file_name", "file_hash", "version", "total_amount"):
        assert imp[key] == imp_before[key], key
    assert fake_db.tables["carry_forward_entries"] == entries_before
    status = a.get(f"/reports/{rid}/carry-forward").json()
    assert status["has_carry_forward"] and status["active"]["period_start"] == "2026-03-05"
    rep = a.get(f"/reports/{rid}").json()
    assert rep["uploaded_at"] == uploaded_before and rep["carry_forward_file_name"] == "surplus.pdf"
    assert a.results(rid)["U100"]["carry_forward_bonus_amount"] == 735


def test_all_versions_of_the_carry_forward_pdf_follow_the_week(a, fake_db):
    rid, _ = a.run_week(ROWS, "main.pdf", period=wk(date(2026, 3, 2)))
    assert confirm_cf(a, rid, build_surplus_pdf([("U100", 1)])).status_code == 201
    assert confirm_cf(a, rid, build_surplus_pdf([("U100", 2)]), name="fix.pdf", replace="true",
                      replace_reason="corrected export").status_code == 201
    assert edit(a, rid, "2026-03-03").status_code == 200
    assert {i["period_start"] for i in fake_db.tables["carry_forward_imports"]} == {"2026-03-03"}


# --- audit, failures, isolation -------------------------------------------------------------------------


def test_every_change_is_audited_in_india_time(a, fake_db):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    assert edit(a, rid, "2026-03-03").status_code == 200
    assert edit(a, rid, "2026-03-04").status_code == 200
    rows = fake_db.tables["report_period_edits"]
    assert [(r["old_period_start"], r["new_period_start"]) for r in rows] == [
        ("2026-03-02", "2026-03-03"), ("2026-03-03", "2026-03-04")]
    assert all(r["owner_id"] == a.user_id and r["report_id"] == rid for r in rows)
    assert all(r["changed_at"].endswith("+05:30") and r["changed_timezone"] == "Asia/Kolkata" for r in rows)


def test_if_the_audit_cannot_be_written_the_dates_are_put_back(a, fake_db):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    fake_db.fail_on = lambda table, mode: table == "report_period_edits" and mode == "insert"
    r = edit(a, rid, "2026-03-03")
    fake_db.fail_on = None
    assert r.status_code == 503
    assert a.get(f"/reports/{rid}").json()["period_start"] == "2026-03-02"


def test_other_admins_report_is_a_404_and_unauthenticated_is_401(a, b, client, fake_db):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    assert edit(b, rid, "2026-03-03").status_code == 404
    assert edit(a, "not-a-uuid", "2026-03-03").status_code == 404
    assert client.patch(f"/api/v1/reports/{rid}/period", json={"period_start": "2026-03-03", "period_end": "2026-03-09"}).status_code == 401
    assert a.get(f"/reports/{rid}").json()["period_start"] == "2026-03-02"


def test_another_admins_weeks_do_not_count_as_overlap(a, b):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    b.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 9)))
    assert edit(a, rid, "2026-03-09").status_code == 200


def test_backup_includes_the_audit_trail(a):
    rid, _ = a.run_week(ROWS, "w.pdf", period=wk(date(2026, 3, 2)))
    assert edit(a, rid, "2026-03-03").status_code == 200
    resp = a.get("/backup")
    assert resp.status_code == 200
    edits = resp.json()["tables"]["report_period_edits"]
    assert len(edits) == 1 and edits[0]["new_period_start"] == "2026-03-03"
