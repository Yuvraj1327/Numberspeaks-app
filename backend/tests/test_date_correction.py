"""
Smart Date Correction: preview -> confirm -> recalculate every dependent week.

The central guarantee: the PREVIEW (a dry run of the real engine on an in-memory replay of the chain) shows exactly
what the confirmed correction then produces, nothing is written before the admin confirms, weeks before the change
are untouched, every recalculation keeps the previous runs, and coins already transferred are never edited (the
difference is recorded as an adjustment instead).
"""

from datetime import date, timedelta

import pytest

from tests.test_report_period import CALC_FIELDS, wk

W = [date(2026, 3, 2) + timedelta(days=7 * i) for i in range(6)]
W1 = [("Boss", 0), ("U1", -10000), ("U2", -4000), ("U3", 2000)]
W2 = [("Boss", 0), ("U1", -15000), ("U2", -3000), ("U3", -1000)]
W3 = [("Boss", 0), ("U1", -16000), ("U2", -9000), ("U3", 3000)]
W4 = [("Boss", 0), ("U1", -20000), ("U2", -9500), ("U3", 1000)]


def three_weeks(a):
    r1, _ = a.run_week(W1, "w1.pdf", period=wk(W[0]))
    r2, _ = a.run_week(W2, "w2.pdf", period=wk(W[1]))
    r3, _ = a.run_week(W3, "w3.pdf", period=wk(W[2]))
    return r1, r2, r3


def preview(a, rid, start, end=None, mode=None):
    end = end or (date.fromisoformat(start) + timedelta(days=6)).isoformat()
    body = {"period_start": start, "period_end": end}
    if mode:
        body["first_report_mode"] = mode
    r = a.post(f"/reports/{rid}/period/preview", json=body)
    assert r.status_code == 200, r.text
    return r.json()


def apply(a, rid, start, end=None, token=None, confirm=True, mode=None):
    end = end or (date.fromisoformat(start) + timedelta(days=6)).isoformat()
    body = {"period_start": start, "period_end": end, "confirm": confirm, "preview_token": token}
    if mode:
        body["first_report_mode"] = mode
    return a.post(f"/reports/{rid}/period/apply", json=body)


def full(a, rid):
    return {n: {f: r.get(f) for f in CALC_FIELDS} for n, r in a.results(rid).items()}


def snap(db, *tables):
    return {t: [dict(r) for r in db.tables.get(t, [])] for t in tables}


def runs(fake_db, rid):
    return {h["run_id"] for h in fake_db.tables["calculation_history"] if h["report_id"] == rid}


def assert_preview_equals_result(prev, before, after, names):
    """Every figure the preview announced is what the recalculation produced; every other user is unchanged."""
    announced = {(c["report_id"], c["user_name"]): c for c in prev["user_changes"]}
    assert not prev["user_changes_truncated"]
    for rid in before:
        for name in names:
            old, new = before[rid].get(name), after[rid].get(name)
            c = announced.get((rid, name))
            if c is None:
                assert old == new, (rid, name)
                continue
            for field in ("weekly_change", "previous_balance", "referral_adjustment", "payable_bonus", "total_bonus"):
                assert c[f"old_{field}"] == pytest.approx(old[field]), (rid, name, field)
                assert c[f"new_{field}"] == pytest.approx(new[field]), (rid, name, field)


def chain_is_consistent(a, rids_in_order):
    """Each week's previous total / balance is the previous week's (in the NEW order) - carry-forward holds."""
    for before_id, after_id in zip(rids_in_order, rids_in_order[1:]):
        prev, cur = a.results(before_id), a.results(after_id)
        for name, row in cur.items():
            if name in prev:
                assert row["previous_report_total"] == pytest.approx(prev[name]["profit_loss"]), name
                assert row["previous_balance"] == pytest.approx(prev[name]["carry_forward_balance"]), name


# --- a label-only change needs no recalculation ---------------------------------------------------------------


def test_a_change_that_keeps_order_and_referrals_is_a_plain_save(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    before = {r: full(a, r) for r in (r1, r2, r3)}
    p = preview(a, r2, "2026-03-10")
    assert p["blocked"] is False and p["needs_confirmation"] is False and p["affected_reports"] == []
    res = apply(a, r2, "2026-03-10", confirm=False)
    assert res.status_code == 200, res.text
    assert a.get(f"/reports/{r2}").json()["period_start"] == "2026-03-10"
    assert {r: full(a, r) for r in (r1, r2, r3)} == before
    assert fake_db.tables.get("report_date_corrections", []) == []


# --- preview writes nothing -----------------------------------------------------------------------------------


def test_preview_writes_nothing(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    tables = ("reports", "bonus_results", "calculation_history", "lr_bonus_ledger", "lr_bonus_history",
              "referral_entries", "report_period_edits")
    before = snap(fake_db, *tables)
    p = preview(a, r2, W[3].isoformat())  # week 2 moved after week 3
    assert p["needs_confirmation"] and p["order_changed"] and len(p["affected_reports"]) == 2
    assert snap(fake_db, *tables) == before
    assert a.get(f"/reports/{r1}").json()["period_start"] == W[0].isoformat()


# --- reordering ------------------------------------------------------------------------------------------------


def test_reordering_recalculates_the_chain_and_matches_the_preview(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    before = {r: full(a, r) for r in (r1, r2, r3)}
    uploaded = {r: a.get(f"/reports/{r}").json()["uploaded_at"] for r in (r1, r2, r3)}
    old_runs = {r: runs(fake_db, r) for r in (r1, r2, r3)}

    p = preview(a, r2, W[3].isoformat())
    assert p["moved_past"] == ["16-22 Mar 2026"] and [x["report_id"] for x in p["affected_reports"]] == [r3, r2]  # new order
    assert p["user_changes_total"] > 0 and p["preview_token"]

    res = apply(a, r2, W[3].isoformat(), token=p["preview_token"])
    assert res.status_code == 200, res.text
    assert res.json()["status"] == "applied" and len(res.json()["recalculated_reports"]) == 2

    after = {r: full(a, r) for r in (r1, r2, r3)}
    assert_preview_equals_result(p, before, after, ["Boss", "U1", "U2", "U3"])
    assert after[r2] != before[r2] and after[r3] != before[r3]
    assert after[r1] == before[r1] and runs(fake_db, r1) == old_runs[r1]  # the week before the change is untouched
    chain_is_consistent(a, [r1, r3, r2])  # carry-forward follows the NEW order
    for r in (r1, r2, r3):
        rep = a.get(f"/reports/{r}").json()
        assert rep["uploaded_at"] == uploaded[r] and rep["status"] == "completed"
    for r in (r2, r3):
        assert old_runs[r] < runs(fake_db, r)  # a new calculation run was added; the old runs are kept
    assert a.get(f"/reports/{r2}").json()["period_start"] == W[3].isoformat()


def test_weeks_before_the_change_are_not_touched(a, fake_db):
    r0, _ = a.run_week(W1, "w0.pdf", period=wk(W[0]))
    r2, _ = a.run_week(W2, "w2.pdf", period=wk(W[1]))
    r3, _ = a.run_week(W3, "w3.pdf", period=wk(W[2]))
    r4, _ = a.run_week(W4, "w4.pdf", period=wk(W[3]))
    old = {r: (full(a, r), runs(fake_db, r)) for r in (r0, r2)}
    p = preview(a, r3, W[4].isoformat())  # week 3 after week 4: only weeks 3 and 4 are affected
    assert [x["report_id"] for x in p["affected_reports"]] == [r4, r3]
    assert apply(a, r3, W[4].isoformat(), token=p["preview_token"]).status_code == 200
    assert {r: (full(a, r), runs(fake_db, r)) for r in (r0, r2)} == old
    chain_is_consistent(a, [r0, r2, r4, r3])


def test_confirmation_and_a_current_token_are_required(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    before = snap(fake_db, "reports", "bonus_results")
    p = preview(a, r2, W[3].isoformat())
    no = apply(a, r2, W[3].isoformat(), token=p["preview_token"], confirm=False)
    assert no.status_code == 422 and no.headers["x-error-code"] == "confirmation_required"
    bad = apply(a, r2, W[3].isoformat(), token="nope")
    assert bad.status_code == 409 and bad.headers["x-error-code"] == "preview_stale"
    assert snap(fake_db, "reports", "bonus_results") == before  # nothing written by a refusal


def test_a_preview_that_went_stale_is_refused(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    p = preview(a, r2, W[3].isoformat())
    assert a.put("/settings", json={"personal_rate": 0.05}).status_code == 200  # the figures would now differ
    stale = apply(a, r2, W[3].isoformat(), token=p["preview_token"])
    assert stale.status_code == 409 and stale.headers["x-error-code"] == "preview_stale"
    assert a.get(f"/reports/{r2}").json()["period_start"] == W[1].isoformat()


# --- referrals -------------------------------------------------------------------------------------------------


def make_link(a, referrer, referred, from_report):
    r = a.post("/referral-links", json={"referrer_user_id": referrer, "referred_user_id": referred,
                                         "from_report_id": from_report})
    assert r.status_code == 201, r.text
    return r.json()["link_id"]


def test_moving_a_week_out_of_a_referral_removes_it_and_recalculates(a, fake_db):
    r1, _ = a.run_week(W1, "w1.pdf", period=wk(W[0]))
    r2, _ = a.run_week(W2, "w2.pdf", period=wk(W[1]))
    up = a.upload(W3, "w3.pdf", period=wk(W[2]))
    r3 = up.json()["report_id"]
    ids = {n: v["user_id"] for n, v in a.results(r3).items()}
    make_link(a, ids["Boss"], ids["U1"], r3)  # the referral starts with week 3
    assert a.calculate(r3).status_code == 200
    assert len(a.get(f"/reports/{r3}/referrals").json()) == 1
    before = {r: full(a, r) for r in (r1, r2, r3)}

    start = (W[2] - timedelta(days=2)).isoformat()  # still after week 2, but before the referral's first week
    p = preview(a, r3, start)
    assert p["order_changed"] is False
    assert [(c["effect"], c["referrer_name"], c["referred_name"]) for c in p["referral_changes"]] == [("removed", "Boss", "U1")]
    assert [x["report_id"] for x in p["affected_reports"]] == [r3]
    boss = next(c for c in p["user_changes"] if c["user_name"] == "Boss")
    assert boss["old_referral_adjustment"] != 0 and boss["new_referral_adjustment"] == 0

    assert apply(a, r3, start, token=p["preview_token"]).status_code == 200
    assert a.get(f"/reports/{r3}/referrals").json() == []  # the link-made entry is gone
    assert a.get("/referral-links").json()[0]["is_active"] is True  # the standing link itself is untouched
    after = {r: full(a, r) for r in (r1, r2, r3)}
    assert_preview_equals_result(p, before, after, ["Boss", "U1", "U2", "U3"])
    assert after[r1] == before[r1] and after[r2] == before[r2]
    assert after[r3]["Boss"]["referral_adjustment"] == 0


def test_moving_a_week_into_a_referral_adds_it_and_a_reorder_follows(a, fake_db):
    r1, _ = a.run_week(W1, "w1.pdf", period=wk(W[0]))
    up2 = a.upload(W2, "w2.pdf", period=wk(W[1]))
    r2 = up2.json()["report_id"]
    r3, _ = None, None
    up3 = a.upload(W3, "w3.pdf", period=wk(W[2]))
    r3 = up3.json()["report_id"]
    assert a.calculate(r2).status_code == 200
    ids = {n: v["user_id"] for n, v in a.results(r3).items()}
    make_link(a, ids["Boss"], ids["U1"], r3)  # starts with week 3
    assert a.calculate(r3).status_code == 200
    assert a.get(f"/reports/{r2}/referrals").json() == []
    before = {r: full(a, r) for r in (r1, r2, r3)}

    start = (W[2] + timedelta(days=1)).isoformat()  # week 2 now sits AFTER week 3 and inside the referral
    p = preview(a, r2, start)
    assert p["order_changed"] and [c["effect"] for c in p["referral_changes"]] == ["added"]
    assert apply(a, r2, start, token=p["preview_token"]).status_code == 200
    assert len(a.get(f"/reports/{r2}/referrals").json()) == 1
    after = {r: full(a, r) for r in (r1, r2, r3)}
    assert_preview_equals_result(p, before, after, ["Boss", "U1", "U2", "U3"])
    chain_is_consistent(a, [r1, r3, r2])


# --- transferred bonuses ---------------------------------------------------------------------------------------


def test_transferred_bonuses_are_never_edited_the_difference_is_recorded(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    uid = {n: v["user_id"] for n, v in a.results(r2).items()}
    for rid, who, coins in ((r2, "U1", 150), (r3, "U2", 90), (r3, "U3", 20)):
        assert a.patch(f"/reports/{rid}/lr-ledger/{uid[who]}", json={"actual_transferred": coins}).status_code == 200
    ledger_before = {(l["report_id"], l["user_id"]): l.get("actual_transferred") for l in fake_db.tables["lr_bonus_ledger"]}
    totals_before = {(r["report_id"], r["user_id"]): r["total_bonus"] for r in fake_db.tables["bonus_results"]}

    p = preview(a, r2, W[3].isoformat())
    assert p["transferred_users_affected"] >= 1
    flagged = [c for c in p["user_changes"] if c["adjustment_required"] is not None]
    assert flagged and all(c["actual_transferred"] is not None for c in flagged)

    res = apply(a, r2, W[3].isoformat(), token=p["preview_token"])
    assert res.status_code == 200, res.text
    ledger_after = {(l["report_id"], l["user_id"]): l.get("actual_transferred") for l in fake_db.tables["lr_bonus_ledger"]}
    assert ledger_after == ledger_before  # the transferred coins are exactly as the admin recorded them

    adj = fake_db.tables["date_correction_adjustments"]
    assert adj and len(adj) == len(res.json()["adjustments"]) == len(flagged)
    totals_after = {(r["report_id"], r["user_id"]): r["total_bonus"] for r in fake_db.tables["bonus_results"]}
    for row in adj:
        key = (row["report_id"], row["user_id"])
        assert row["actual_transferred"] == ledger_before[key] > 0
        assert row["old_total_bonus"] == totals_before[key] and row["new_total_bonus"] == totals_after[key]
        assert row["adjustment_required"] == pytest.approx(totals_after[key] - totals_before[key])
        assert row["adjustment_required"] != 0
    # users with no coins on record get no adjustment, even if their bonus changed
    assert all(row["actual_transferred"] > 0 for row in adj)
    assert {(r["report_id"], r["user_id"]) for r in adj} <= {k for k, v in ledger_before.items() if v}


def test_the_correction_is_logged_with_before_and_after_and_listed_in_history(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    p = preview(a, r2, W[3].isoformat())
    assert apply(a, r2, W[3].isoformat(), token=p["preview_token"]).status_code == 200
    (corr,) = fake_db.tables["report_date_corrections"]
    assert corr["status"] == "applied" and corr["order_changed"] is True and corr["owner_id"] == a.user_id
    assert (corr["old_period_start"], corr["new_period_start"]) == (W[1].isoformat(), W[3].isoformat())
    assert len(corr["affected_reports"]) == 2
    lines = fake_db.tables["report_date_correction_lines"]
    assert len(lines) == p["user_changes_total"] and all(l["correction_id"] == corr["id"] for l in lines)
    assert len(fake_db.tables["report_period_edits"]) == 1  # the existing date audit row is written too
    hist = a.get(f"/reports/{r2}/date-corrections").json()
    assert len(hist) == 1 and hist[0]["status"] == "applied" and hist[0]["new_period_start"] == W[3].isoformat()


# --- what is still refused -------------------------------------------------------------------------------------


def test_an_exact_duplicate_period_is_still_refused(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    p = preview(a, r3, W[0].isoformat())
    assert p["blocked"] and p["blockers"][0]["code"] == "period_exists" and p["preview_token"] is None
    res = apply(a, r3, W[0].isoformat(), confirm=True)
    assert res.status_code == 409 and res.headers["x-error-code"] == "period_exists"
    assert a.get(f"/reports/{r3}").json()["period_start"] == W[2].isoformat()


def test_an_uncalculated_week_in_the_new_chain_blocks_the_change(a, fake_db):
    r1, _ = a.run_week(W1, "w1.pdf", period=wk(W[0]))
    r3, _ = a.run_week(W3, "w3.pdf", period=wk(W[2]))
    mid = a.upload(W2, "w2.pdf", period=wk(W[1])).json()["report_id"]  # added later, never calculated
    p = preview(a, r1, W[3].isoformat())  # week 1 to the end: the uncalculated week would sit before week 3
    assert p["blocked"] and p["blockers"][0]["code"] == "previous_report_not_calculated"
    res = apply(a, r1, W[3].isoformat(), confirm=True)
    assert res.status_code == 409 and res.headers["x-error-code"] == "previous_report_not_calculated"
    assert a.get(f"/reports/{r1}").json()["period_start"] == W[0].isoformat()


def test_an_uncalculated_week_cannot_jump_before_a_calculated_one(a):
    r1, _ = a.run_week(W1, "w1.pdf", period=wk(W[0]))
    r2, _ = a.run_week(W2, "w2.pdf", period=wk(W[1]))
    new = a.upload(W3, "w3.pdf", period=wk(W[2])).json()["report_id"]
    p = preview(a, new, (W[0] - timedelta(days=14)).isoformat())
    assert p["blocked"] and p["blockers"][0]["code"] == "period_order_locked"


def test_overlapping_weeks_remain_allowed_when_nothing_depends_on_it(a):
    r1, r2, r3 = three_weeks(a)
    p = preview(a, r3, (W[1] + timedelta(days=3)).isoformat())  # overlaps week 2, order unchanged
    assert p["blocked"] is False and p["needs_confirmation"] is False


# --- first-report users ----------------------------------------------------------------------------------------


def test_clients_left_without_an_earlier_report_need_an_explicit_choice(a, fake_db):
    r1, _ = a.run_week(W1, "w1.pdf", period=wk(W[0]))
    r2, _ = a.run_week(W2, "w2.pdf", period=wk(W[1]))
    start = (W[0] - timedelta(days=7)).isoformat()  # week 2 becomes the first week
    p = preview(a, r2, start)
    assert p["first_report_choice"]["required"] is True and p["preview_token"] is None
    res = apply(a, r2, start, confirm=True)
    assert res.status_code == 422 and res.headers["x-error-code"] == "first_report_choice_required"
    assert a.get(f"/reports/{r2}").json()["period_start"] == W[1].isoformat()

    p2 = preview(a, r2, start, mode="baseline")
    assert p2["first_report_choice"] is None and p2["preview_token"]
    assert apply(a, r2, start, token=p2["preview_token"], mode="baseline").status_code == 200
    assert {r["calc_basis"] for r in a.results(r2).values()} == {"baseline"}


# --- failure, isolation, lifecycle -----------------------------------------------------------------------------


def test_a_failed_recalculation_is_logged_and_leaves_the_rest_reopened(a, fake_db, monkeypatch):
    from app.api.v1.endpoints import date_corrections as ep

    r1, r2, r3 = three_weeks(a)
    p = preview(a, r2, W[3].isoformat())
    real = ep._calculate
    calls = []

    def flaky(db, owner, rid, mode):
        calls.append(rid)
        if len(calls) == 2:
            from fastapi import HTTPException
            raise HTTPException(409, "boom")
        return real(db, owner, rid, mode)

    monkeypatch.setattr(ep, "_calculate", flaky)
    res = apply(a, r2, W[3].isoformat(), token=p["preview_token"])
    assert res.status_code == 409 and res.headers["x-error-code"] == "recalculation_incomplete"
    (corr,) = fake_db.tables["report_date_corrections"]
    assert corr["status"] == "partial" and "boom" in corr["error"]
    statuses = {r: a.get(f"/reports/{r}").json()["status"] for r in (r1, r2, r3)}
    assert statuses[r3] == "completed" and statuses[r2] == "validated" and statuses[r1] == "completed"
    assert a.get(f"/reports/{r2}").json()["period_start"] == W[3].isoformat()  # the dates were saved, as stated


def test_another_admin_gets_nothing(a, b, client):
    r1, r2, r3 = three_weeks(a)
    body = {"period_start": W[3].isoformat(), "period_end": (W[3] + timedelta(days=6)).isoformat()}
    assert b.post(f"/reports/{r1}/period/preview", json=body).status_code == 404
    assert b.post(f"/reports/{r1}/period/apply", json={**body, "confirm": True}).status_code == 404
    assert b.get(f"/reports/{r1}/date-corrections").status_code == 404
    assert client.post(f"/api/v1/reports/{r1}/period/preview", json=body).status_code in (401, 403)


def test_bad_input_is_rejected(a):
    r1, r2, r3 = three_weeks(a)
    assert a.post(f"/reports/{r1}/period/preview", json={"period_start": "2026-03-09", "period_end": "2026-03-01"}).status_code == 422
    assert a.post(f"/reports/{r1}/period/preview", json={"period_start": W[3].isoformat(), "period_end": (W[3] + timedelta(days=6)).isoformat(), "owner_id": "x"}).status_code == 422
    assert preview(a, r1, W[3].isoformat(), mode="calculate")["order_changed"] is True
    assert a.post(f"/reports/{r1}/period/preview", json={"period_start": W[3].isoformat(), "period_end": (W[3] + timedelta(days=6)).isoformat(), "first_report_mode": "x"}).status_code == 422
    same = a.post(f"/reports/{r1}/period/preview", json={"period_start": W[0].isoformat(), "period_end": (W[0] + timedelta(days=6)).isoformat()})
    assert same.status_code == 422


def test_the_old_patch_still_refuses_what_needs_a_recalculation(a):
    r1, r2, r3 = three_weeks(a)
    res = a.patch(f"/reports/{r1}/period", json={"period_start": W[3].isoformat(), "period_end": (W[3] + timedelta(days=6)).isoformat()})
    assert res.status_code == 409 and res.headers["x-error-code"] == "period_order_locked"
    assert "Review changes" in res.json()["detail"]


def test_deleting_a_report_removes_its_correction_records_and_backup_has_them(a, fake_db):
    r1, r2, r3 = three_weeks(a)
    p = preview(a, r2, W[3].isoformat())
    assert apply(a, r2, W[3].isoformat(), token=p["preview_token"]).status_code == 200
    backup = a.get("/backup").json()["tables"]
    assert len(backup["report_date_corrections"]) == 1 and backup["report_date_correction_lines"]
    assert a.delete(f"/reports/{r2}").status_code in (200, 204)  # r2 is the latest week now
    assert fake_db.tables["report_date_corrections"] == []
    assert all(l["report_id"] != r2 for l in fake_db.tables["report_date_correction_lines"])
