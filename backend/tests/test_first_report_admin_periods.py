"""
First-report choice (Baseline Only / Calculate First Report), Admin-row exclusion, mandatory reporting
periods and chronological matching — on complete 5-page, 110-player "Party Profit Loss" PDFs
(see tests/party_fixtures.py), including the three 05BASU999 examples.
"""

from datetime import date, timedelta
from decimal import ROUND_HALF_UP, Decimal

import pytest

from tests.conftest import build_pdf
from tests.party_fixtures import TARGET, expected_pl, party_pdf

W13 = {"period_start": "2026-09-07", "period_end": "2026-09-13"}
W14 = {"period_start": "2026-09-14", "period_end": "2026-09-20"}
W15 = {"period_start": "2026-09-21", "period_end": "2026-09-27"}
PERIODS = {13: W13, 14: W14, 15: W15}
FIRST_REPORT_HEADER = "X-Error-Code"


def put(a, week, period=None, name=None):
    r = a.post(
        "/reports/upload",
        files={"file": (name or f"Party Profit Loss ({week}).pdf", party_pdf(week), "application/pdf")},
        data=period or PERIODS[week],
    )
    assert r.status_code == 200, r.text
    return r.json()["report_id"], r.json()


def validate(a, rid):
    v = a.post(f"/reports/{rid}/validate")
    assert v.status_code == 200 and v.json()["status"] == "validated", v.text


def calc(a, rid, mode=None):
    validate(a, rid)
    return a.post(f"/reports/{rid}/calculate-bonus", json={"first_report_mode": mode} if mode else {})


def results(a, rid):
    return {r["user_name"]: r for r in a.get(f"/reports/{rid}/results").json()}


def pct3(delta: float) -> float:
    """Reference rule: loss -> +3%, win -> -3% (half-up to 2 dp), zero -> 0."""
    d = Decimal(str(delta))
    if d == 0:
        return 0.0
    return float((-d * Decimal("0.03")).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP))


def run_three(a, mode):
    out = {}
    for wk in (13, 14, 15):
        rid, _ = put(a, wk)
        c = calc(a, rid, mode)
        assert c.status_code == 200, c.text
        out[wk] = rid
    return out


# --- the PDFs themselves --------------------------------------------------------------------


def test_the_multi_page_pdfs_extract_completely(a):
    for wk in (13, 14, 15):
        rid, body = put(a, wk)
        assert body["pages_processed"] == 5 and body["total_records"] == 110 and body["warnings"] == []
        got = {r["user_name"]: r["profit_loss"] for r in body["records"]}
        assert got == expected_pl(wk)
        assert got[TARGET] == {13: -871480.0, 14: -876980.0, 15: -894980.0}[wk]
        assert [r["level"] for r in body["records"] if r["user_name"] == "Down044"] == ["Admin"]


# --- 1. first report: the admin must choose ---------------------------------------------------


def test_calculation_refuses_to_guess_and_changes_nothing(a, fake_db):
    rid, _ = put(a, 13)
    validate(a, rid)
    r = a.post_raw(f"/reports/{rid}/calculate-bonus")
    assert r.status_code == 409 and r.headers[FIRST_REPORT_HEADER] == "first_report_choice_required"
    assert "baseline" in r.json()["detail"] and "calculate" in r.json()["detail"]
    assert a.get(f"/reports/{rid}").json()["status"] == "validated"
    assert all(row["calculation_status"] == "pending" for row in fake_db.tables["bonus_results"])
    assert fake_db.tables.get("calculation_history", []) == []


def test_invalid_mode_is_rejected(a):
    rid, _ = put(a, 13)
    validate(a, rid)
    assert a.post_raw(f"/reports/{rid}/calculate-bonus", json={"first_report_mode": "maybe"}).status_code == 422


def test_preview_tells_the_admin_who_has_no_previous_report(a):
    r13, _ = put(a, 13)
    p = a.get(f"/reports/{r13}/calculation-preview").json()
    assert (p["player_count"], p["admin_excluded_count"], p["first_report_user_count"]) == (109, 1, 109)
    assert p["needs_first_report_choice"] is True and p["previous_report_label"] is None
    assert calc(a, r13, "baseline").status_code == 200
    r14, _ = put(a, 14)
    p = a.get(f"/reports/{r14}/calculation-preview").json()
    assert p["needs_first_report_choice"] is False and p["first_report_user_count"] == 0
    assert p["previous_report_label"] == "7-13 Sep 2026"
    # week 15 has one brand-new player (NEW015USER): only that player needs the choice
    assert calc(a, r14).status_code == 200
    r15, _ = put(a, 15)
    p = a.get(f"/reports/{r15}/calculation-preview").json()
    assert p["needs_first_report_choice"] is True and p["first_report_users"] == ["NEW015USER"]
    assert a.post_raw(f"/reports/{r15}/calculate-bonus").status_code == 409


def test_baseline_only_saves_totals_and_pays_nothing_then_differences_follow(a):
    rids = run_three(a, "baseline")
    w13, w14, w15 = (results(a, rids[w])[TARGET] for w in (13, 14, 15))

    # PDF 13: baseline — cumulative total saved, zero bonus, no previous total
    assert w13["calc_basis"] == "baseline" and w13["calculation_status"] == "calculated"
    assert (w13["current_report_total"], w13["profit_loss"]) == (-871480.0, -871480.0)
    assert w13["previous_report_total"] is None
    assert (w13["weekly_change"], w13["bonus_basis"], w13["personal_adjustment"]) == (0.0, 0.0, 0.0)
    assert (w13["payable_bonus"], w13["bonus_amount"], w13["carry_forward_balance"]) == (0.0, 0.0, 0.0)
    assert (w13["own_lb"], w13["total_bonus"]) == (0.0, 0.0)
    assert any("Baseline report" in f for f in w13["calc_flags"])

    # PDF 14 / 15 are the exact reference examples
    assert (w14["previous_report_total"], w14["current_report_total"]) == (-871480.0, -876980.0)
    assert (w14["weekly_change"], w14["personal_adjustment"], w14["payable_bonus"]) == (-5500.0, 165.0, 165.0)
    assert (w15["previous_report_total"], w15["current_report_total"]) == (-876980.0, -894980.0)
    assert (w15["weekly_change"], w15["personal_adjustment"], w15["payable_bonus"]) == (-18000.0, 540.0, 540.0)
    assert w14["calc_basis"] == w15["calc_basis"] == "weekly_difference"

    # report totals: week 13 pays nobody
    assert a.get(f"/reports/{rids[13]}").json()["total_payable"] == 0.0
    assert a.get(f"/reports/{rids[13]}").json()["payable_user_count"] == 0


def test_calculate_first_report_applies_the_percentage_to_the_full_total(a):
    rids = run_three(a, "calculate")
    w13, w14, w15 = (results(a, rids[w])[TARGET] for w in (13, 14, 15))
    assert w13["calc_basis"] == "first_report"
    assert (w13["previous_report_total"], w13["current_report_total"]) == (0.0, -871480.0)
    assert (w13["weekly_change"], w13["personal_adjustment"], w13["payable_bonus"]) == (-871480.0, 26144.4, 26144.4)
    # NEVER the lifetime total again after the first report
    assert (w14["weekly_change"], w14["personal_adjustment"]) == (-5500.0, 165.0)
    assert (w15["weekly_change"], w15["personal_adjustment"]) == (-18000.0, 540.0)
    assert w14["calc_basis"] == w15["calc_basis"] == "weekly_difference"


@pytest.mark.parametrize("mode", ["baseline", "calculate"])
def test_every_player_in_every_week_follows_current_minus_previous(a, mode):
    rids = run_three(a, mode)
    pl = {wk: expected_pl(wk) for wk in (13, 14, 15)}
    for wk, prev_wk in ((14, 13), (15, 14)):
        res = results(a, rids[wk])
        for name, row in res.items():
            if name == "Down044":
                continue
            if name not in pl[prev_wk]:
                continue  # brand-new in this week (checked separately)
            delta = round(pl[wk][name] - pl[prev_wk][name], 2)
            assert row["previous_report_total"] == pl[prev_wk][name], (wk, name)
            assert row["weekly_change"] == delta, (wk, name)
            assert row["personal_adjustment"] == pct3(delta), (wk, name)


@pytest.mark.parametrize("mode", ["baseline", "calculate"])
def test_a_player_new_in_a_later_week_is_a_first_report_too(a, mode):
    rids = run_three(a, mode)
    new = results(a, rids[15])["NEW015USER"]
    total = expected_pl(15)["NEW015USER"]
    if mode == "baseline":
        assert (new["calc_basis"], new["weekly_change"], new["personal_adjustment"], new["payable_bonus"]) == (
            "baseline", 0.0, 0.0, 0.0)
    else:
        assert new["calc_basis"] == "first_report" and new["weekly_change"] == total
        assert new["personal_adjustment"] == pct3(total)
    assert new["current_report_total"] == total
    # SYN110 was absent in week 15: nothing is invented for them
    assert "SYN110USER" not in results(a, rids[15])


def test_baseline_then_win_recovery_and_zero_weeks(a):
    # baseline -871,480; recovery to -860,000 (11,480 win -> -344.40); 10,000 more lost (+300); unchanged (0)
    def week(total, period, wk, mode):
        rows = [("Down044", "Admin", "1", "0", "0", "1"), (TARGET, "User", "0", "0", "0", f"{total}")]
        from tests.party_fixtures import build_party_pdf
        r = a.post("/reports/upload", files={"file": (f"{wk}.pdf", build_party_pdf(rows), "application/pdf")}, data=period)
        assert r.status_code == 200, r.text
        rid = r.json()["report_id"]
        c = calc(a, rid, mode)
        assert c.status_code == 200, c.text
        return results(a, rid)[TARGET]

    w1 = week(-871480, W13, "a", "baseline")
    w2 = week(-860000, W14, "b", None)
    assert (w1["personal_adjustment"], w2["weekly_change"], w2["personal_adjustment"]) == (0.0, 11480.0, -344.4)
    assert (w2["payable_bonus"], w2["carry_forward_balance"]) == (0.0, -344.4)
    w3 = week(-870000, W15, "c", None)
    assert (w3["weekly_change"], w3["personal_adjustment"], w3["previous_balance"]) == (-10000.0, 300.0, -344.4)
    assert (w3["final_balance"], w3["payable_bonus"], w3["carry_forward_balance"]) == (-44.4, 0.0, -44.4)
    w4 = week(-870000, {"period_start": "2026-09-28", "period_end": "2026-10-04"}, "d", None)
    assert (w4["weekly_change"], w4["personal_adjustment"], w4["carry_forward_balance"]) == (0.0, 0.0, -44.4)


def test_baseline_referral_has_no_effect_but_later_weeks_do(a):
    r13, _ = put(a, 13)
    names = results(a, r13)
    boss, ref = names["SYN030USER"]["user_id"], names[TARGET]["user_id"]
    assert a.post(f"/reports/{r13}/referrals", json={"referrer_user_id": boss, "referred_user_id": ref}).status_code in (200, 201)
    c = calc(a, r13, "baseline").json()
    got = {r["user_name"]: r for r in c["results"]}
    assert got["SYN030USER"]["referral_adjustment"] == 0.0 and got["SYN030USER"]["payable_bonus"] == 0.0
    r14, _ = put(a, 14)
    a.post(f"/reports/{r14}/referrals", json={"referrer_user_id": boss, "referred_user_id": ref})
    got = {r["user_name"]: r for r in calc(a, r14).json()["results"]}
    assert got["SYN030USER"]["referral_adjustment"] == 550.0   # 10% of the 5,500 BASU lost this week


def test_recalculating_the_latest_week_keeps_the_choice_semantics(a):
    r13, _ = put(a, 13)
    assert calc(a, r13, "baseline").status_code == 200
    again = calc(a, r13, "baseline").json()
    assert {r["user_name"]: r for r in again["results"]}[TARGET]["calc_basis"] == "baseline"
    validate(a, r13)
    assert a.post_raw(f"/reports/{r13}/calculate-bonus").status_code == 409   # asked again, never assumed
    assert calc(a, r13, "baseline").status_code == 200
    history = a.get(f"/users/{results(a, r13)[TARGET]['user_id']}/weeks").json()["weeks"]
    assert len(history) == 1 and history[0]["calc_basis"] == "baseline"


def test_weeks_history_shows_the_basis_of_every_week(a):
    rids = run_three(a, "baseline")
    uid = results(a, rids[15])[TARGET]["user_id"]
    weeks = a.get(f"/users/{uid}/weeks").json()["weeks"]
    assert [(w["calc_basis"], w["previous_report_total"], w["current_report_total"], w["weekly_change"],
             w["personal_adjustment"]) for w in weeks] == [
        ("weekly_difference", -876980.0, -894980.0, -18000.0, 540.0),
        ("weekly_difference", -871480.0, -876980.0, -5500.0, 165.0),
        ("baseline", None, -871480.0, 0.0, 0.0),
    ]
    hist = a.get(f"/users/{uid}/history").json()["history"]
    assert sorted(h["calc_basis"] for h in hist) == ["baseline", "weekly_difference", "weekly_difference"]


# --- 2. Admin rows --------------------------------------------------------------------------


@pytest.mark.parametrize("mode", ["baseline", "calculate"])
def test_admin_rows_keep_source_data_but_never_get_a_bonus(a, fake_db, mode):
    rids = run_three(a, mode)
    for wk in (13, 14, 15):
        admin = results(a, rids[wk])["Down044"]
        assert admin["level"] == "Admin"
        assert admin["calculation_status"] == "excluded" and admin["calc_basis"] == "admin_excluded"
        # source data untouched
        assert admin["profit_loss"] == expected_pl(wk)["Down044"]
        assert (admin["casino_pts"], admin["sport_pts"], admin["third_party_pts"]) != (0, 0, 0)
        # no player figures at all
        for key in ("bonus_amount", "payable_bonus", "personal_adjustment", "referral_adjustment", "weekly_change",
                    "previous_balance", "final_balance", "carry_forward_balance", "own_lb", "total_bonus"):
            assert admin[key] is None, key
        assert admin["calc_flags"] and "Admin" in admin["calc_flags"][0]
    uid = results(a, rids[15])["Down044"]["user_id"]
    assert a.get(f"/users/{uid}/weeks").json()["weeks"] == []
    assert a.get(f"/users/{uid}/history").json()["history"] == []
    assert not [h for h in fake_db.tables["calculation_history"] if h["user_id"] == uid]
    assert not [r for r in fake_db.tables.get("lr_bonus_ledger", []) if r["user_id"] == uid]


def test_admin_is_not_counted_in_report_totals(a):
    rids = run_three(a, "calculate")
    rep = a.get(f"/reports/{rids[14]}").json()
    res = results(a, rids[14])
    payable = round(sum(r["payable_bonus"] or 0 for r in res.values()), 2)
    assert rep["total_payable"] == payable and rep["user_count"] == 109
    assert rep["payable_user_count"] == sum(1 for r in res.values() if (r["payable_bonus"] or 0) > 0)


def test_admin_level_matching_ignores_case_and_spacing(a):
    from tests.party_fixtures import build_party_pdf
    rows = [("HOUSE1", " ADMIN ", "5", "0", "0", "5"), ("HOUSE2", "admin", "5", "0", "0", "5"), ("P1", "User", "0", "0", "0", "-100")]
    r = a.post("/reports/upload", files={"file": ("x.pdf", build_party_pdf(rows), "application/pdf")}, data=W13)
    rid = r.json()["report_id"]
    res = {x["user_name"]: x for x in calc(a, rid, "calculate").json()["results"]}
    assert set(res) == {"P1"} and res["P1"]["personal_adjustment"] == 3.0
    got = results(a, rid)
    assert got["HOUSE1"]["calculation_status"] == got["HOUSE2"]["calculation_status"] == "excluded"


def test_admin_only_report_calculates_nothing(a):
    from tests.party_fixtures import build_party_pdf
    rid = a.post("/reports/upload", files={"file": ("x.pdf", build_party_pdf([("HOUSE", "Admin", "5", "0", "0", "5")]), "application/pdf")},
                 data=W13).json()["report_id"]
    c = calc(a, rid, "calculate").json()
    assert c["calculated_count"] == 0 and c["status"] == "failed"


def test_referral_to_an_admin_row_is_skipped_with_a_message(a):
    r13, _ = put(a, 13)
    names = results(a, r13)
    a.post(f"/reports/{r13}/referrals", json={"referrer_user_id": names["SYN030USER"]["user_id"],
                                              "referred_user_id": names["Down044"]["user_id"]})
    c = calc(a, r13, "calculate").json()
    assert any("Admin rows are excluded" in i for e in c["errors"] for i in e["issues"])
    assert {r["user_name"]: r for r in c["results"]}["SYN030USER"]["referral_adjustment"] == 0.0


def test_admin_rows_never_get_whatsapp_messages(a):
    rids = run_three(a, "calculate")
    admin = results(a, rids[15])["Down044"]
    r = a.post(f"/reports/{rids[15]}/results/{admin['bonus_result_id']}/whatsapp-send")
    assert r.status_code >= 400


# --- 3. reporting period is mandatory; order comes from the dates only ------------------------


def test_the_week_after_the_latest_report_may_start_after_today(a):
    # weeks chain automatically, so the next week can be dated a few days ahead of today
    nxt = date.today() + timedelta(days=2)
    r = a.post("/reports/upload", files={"file": ("w.pdf", party_pdf(13), "application/pdf")},
               data={"period_start": nxt.isoformat(), "period_end": (nxt + timedelta(days=6)).isoformat()})
    assert r.status_code == 200, r.text


def test_upload_requires_both_period_dates(a, fake_db):
    f = {"file": ("w.pdf", party_pdf(13), "application/pdf")}
    for data in ({}, {"period_start": "2026-09-07"}, {"period_end": "2026-09-13"}, {"period_start": "", "period_end": ""}):
        r = a.post("/reports/upload", files=f, data=data)
        assert r.status_code == 422 and "required" in r.json()["detail"], data
    assert fake_db.tables.get("reports", []) == []


@pytest.mark.parametrize(
    "data",
    [
        {"period_start": "2026-09-13", "period_end": "2026-09-07"},   # ends before it starts
        {"period_start": "07/09/2026", "period_end": "13/09/2026"},   # not ISO
        {"period_start": "2026-09-01", "period_end": "2026-10-31"},   # longer than a month
        {"period_start": (date.today() + timedelta(days=400)).isoformat(),
         "period_end": (date.today() + timedelta(days=406)).isoformat()},   # more than a year ahead (typo)
    ],
)
def test_inaccurate_periods_are_rejected(a, data):
    r = a.post("/reports/upload", files={"file": ("w.pdf", party_pdf(13), "application/pdf")}, data=data)
    assert r.status_code == 422


def test_week_order_comes_from_the_dates_never_the_file_name_or_upload_order(a):
    # Uploaded newest-first, with file names that suggest the opposite order.
    r15, _ = put(a, 15, name="Party Profit Loss (1).pdf")
    r13, _ = put(a, 13, name="Party Profit Loss (9).pdf")
    r14, _ = put(a, 14, name="Party Profit Loss (5).pdf")
    assert [r["report_id"] for r in a.get("/reports").json()] == [r15, r14, r13]   # newest period first
    # Calculated in date order: each week is matched to the report dated immediately before it.
    assert calc(a, r13, "baseline").status_code == 200
    assert calc(a, r14).status_code == 200
    c = calc(a, r15, "baseline")        # week 15 has one brand-new player, who needs the choice
    assert c.status_code == 200 and c.json()["status"] == "completed", c.text
    basu = {w: results(a, rid)[TARGET] for w, rid in ((13, r13), (14, r14), (15, r15))}
    assert (basu[14]["previous_report_total"], basu[14]["weekly_change"], basu[14]["personal_adjustment"]) == (-871480.0, -5500.0, 165.0)
    assert (basu[15]["previous_report_total"], basu[15]["weekly_change"], basu[15]["personal_adjustment"]) == (-876980.0, -18000.0, 540.0)


def test_an_older_week_cannot_be_calculated_after_a_newer_one(a):
    r15, _ = put(a, 15, name="Party Profit Loss (1).pdf")
    r13, _ = put(a, 13, name="Party Profit Loss (9).pdf")
    # the newer week refuses to calculate while the week dated before it is still uncalculated ...
    early = calc(a, r15, "calculate")
    assert early.status_code == 409 and early.headers["X-Error-Code"] == "previous_report_not_calculated"
    # ... and once both are calculated in date order, the older one is locked.
    assert calc(a, r13, "baseline").status_code == 200
    assert calc(a, r15, "baseline").status_code == 200
    blocked = a.post(f"/reports/{r13}/validate")
    assert blocked.status_code == 409 and "newer report" in blocked.json()["detail"]


def test_overlapping_or_duplicate_periods_are_still_rejected(a):
    put(a, 13)
    r = a.post("/reports/upload", files={"file": ("n.pdf", party_pdf(14), "application/pdf")},
               data={"period_start": "2026-09-10", "period_end": "2026-09-16"})
    assert r.status_code == 409
    r = a.post("/reports/upload", files={"file": ("n.pdf", party_pdf(14), "application/pdf")}, data=W13)
    assert r.status_code == 409 and r.headers.get("X-Error-Code") == "period_exists"


# --- "no previous report": tell the admin WHY (new user vs the same account under a new name) ---------
def test_preview_hints_when_a_new_user_may_be_an_earlier_one_renamed(a):
    a.run_week([("744MANU", -1000), ("111OTHER", -500), ("222KEEP", -300)], mode="baseline")
    # next week: 744MANU is gone and 744SHAKSHAIGAME (same number) appears; 758NEW is simply new
    rid = a.upload([("744SHAKSHAIGAME", -1200), ("758NEW", -100), ("111OTHER", -600), ("222KEEP", -400)]).json()["report_id"]
    p = a.get(f"/reports/{rid}/calculation-preview").json()
    assert p["first_report_users"] == ["744SHAKSHAIGAME", "758NEW"]
    assert p["possible_renames"] == [{"user_name": "744SHAKSHAIGAME", "previous_user_name": "744MANU"}]
    # a hint only: nothing is linked automatically, the admin still has to choose
    assert a.post_raw(f"/reports/{rid}/calculate-bonus").status_code == 409


def test_no_hint_when_the_earlier_user_is_still_in_the_report_or_numbers_clash(a):
    a.run_week([("744MANU", -1000), ("745AAA", -1), ("745BBB", -1)], mode="baseline")
    # 744MANU still present -> 744NEWGUY is a different person; 745 has two earlier candidates -> no guess
    rid = a.upload([("744MANU", -1100), ("744NEWGUY", -5), ("745NEWCOMER", -5)]).json()["report_id"]
    p = a.get(f"/reports/{rid}/calculation-preview").json()
    assert sorted(p["first_report_users"]) == ["744NEWGUY", "745NEWCOMER"]
    assert p["possible_renames"] == []
