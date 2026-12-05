"""
Referral bonus end to end: standing assignment (referred user -> referrer), weekly-difference basis,
win/loss sign, referrer-only credit (Referral Bonus + T.B), multiple referrals, referral-wise breakdown,
recalculation, carry-forward, weekly history, ending a referral — plus the two reported discrepancies:
a Referral Bonus stuck at 0.00 and a previous total taken from the wrong (older) report.
"""

import pytest

from tests.conftest import build_pdf
from tests.party_fixtures import TARGET, party_pdf


def link(a, referrer, referred, **extra):
    return a.post("/referral-links", json={"referrer_user_id": referrer, "referred_user_id": referred, **extra})


def ids(a, rid):
    return {n: r["user_id"] for n, r in a.results(rid).items()}


def calc(a, rid, mode="calculate"):
    r = a.calculate(rid, mode)
    assert r.status_code == 200, r.text
    return {x["user_name"]: x for x in r.json()["results"]}


def week(a, rows, mode="calculate"):
    rid = a.upload(rows).json()["report_id"]
    return rid, calc(a, rid, mode)


# --- 1. the admin assigns a referred user to a referrer -------------------------------------


def test_admin_assigns_a_referred_user_and_it_is_recorded(a, fake_db):
    rid = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid)
    r = link(a, u["Boss"], u["R1"])
    assert r.status_code == 201, r.text
    body = r.json()
    assert (body["referrer_name"], body["referred_name"], body["effective_rate"], body["is_active"]) == ("Boss", "R1", 0.10, True)
    assert body["rate"] is None and body["ended_from"] is None
    # database records: the standing link + this week's entry created from it
    assert len(fake_db.tables["referral_links"]) == 1
    entries = a.get(f"/reports/{rid}/referrals").json()
    assert len(entries) == 1 and entries[0]["link_id"] == body["link_id"] and entries[0]["rate"] == 0.10
    assert a.get("/referral-links").json()[0]["link_id"] == body["link_id"]


def test_assignment_validation(a):
    rid = a.upload([("Boss", 0), ("Boss2", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid)
    assert link(a, u["Boss"], u["Boss"]).status_code == 422                               # self
    assert link(a, "not-a-uuid", u["R1"]).status_code == 422
    assert link(a, u["Boss"], "00000000-0000-4000-8000-000000000999").status_code == 404   # unknown user
    assert link(a, u["Boss"], u["R1"], rate=1.5).status_code == 422
    assert link(a, u["Boss"], u["R1"]).status_code == 201
    second = link(a, u["Boss2"], u["R1"])                                                   # a 2nd referrer would double count
    assert second.status_code == 409 and "double count" in second.json()["detail"]
    assert link(a, u["R1"], u["Boss"]).status_code == 409                                  # cannot go both ways
    assert link(a, u["Boss"], u["R1"]).status_code == 409                                  # same pair twice


def test_another_admin_cannot_see_or_touch_the_assignment(a, b):
    rid = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid)
    lid = link(a, u["Boss"], u["R1"]).json()["link_id"]
    assert b.get("/referral-links").json() == []
    assert link(b, u["Boss"], u["R1"]).status_code == 404
    assert b.delete(f"/referral-links/{lid}").status_code == 404
    assert b.patch(f"/referral-links/{lid}", json={"rate": 0.5}).status_code == 404
    assert len(a.get("/referral-links").json()) == 1


# --- 2/3/4. weekly difference, 10%, loss -> +, win -> - ------------------------------------------


def test_weekly_loss_of_100_gives_the_referrer_10_not_a_percentage_of_the_lifetime_total(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    w1 = calc(a, rid1)
    assert w1["Boss"]["referral_adjustment"] == 100.0       # first report: the whole total is the week

    _, w2 = week(a, [("Boss", 0), ("R1", -1100)])           # lifetime -1,100: lost another 100 this week
    assert w2["R1"]["weekly_change"] == -100.0
    assert w2["Boss"]["referral_adjustment"] == 10.0        # 10% of 100, not of 1,100


def test_weekly_win_gives_the_negative_ten_percent_adjustment(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    calc(a, rid1)
    _, w2 = week(a, [("Boss", 0), ("R1", -900)])            # recovered 100 -> a win of 100 this week
    assert w2["R1"]["weekly_change"] == 100.0
    assert w2["Boss"]["referral_adjustment"] == -10.0
    assert (w2["Boss"]["payable_bonus"], w2["Boss"]["carry_forward_balance"]) == (0.0, -10.0)


def test_unchanged_week_gives_zero(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    calc(a, rid1)
    _, w2 = week(a, [("Boss", 0), ("R1", -1000)])
    assert w2["Boss"]["referral_adjustment"] == 0.0


# --- 5. credited to the referrer's Referral Bonus and T.B, never to the referred user --------


def test_referral_goes_to_the_referrers_referral_bonus_and_tb_only(a):
    rid1 = a.upload([("Boss", -1000), ("R1", -4000)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    w1 = calc(a, rid1)
    boss, r1 = w1["Boss"], w1["R1"]
    assert (boss["personal_adjustment"], boss["referral_adjustment"]) == (30.0, 400.0)      # kept separate
    assert (boss["own_lb"], boss["total_rb"], boss["total_bonus"]) == (30.0, 400.0, 430.0)  # T.B = own L.B + total R.B
    assert boss["final_balance"] == 430.0 and boss["payable_bonus"] == 430.0
    # the referred user: own 3% only, nothing referral
    assert (r1["personal_adjustment"], r1["referral_adjustment"], r1["total_rb"]) == (120.0, 0.0, 0.0)
    assert (r1["own_lb"], r1["total_bonus"], r1["payable_bonus"]) == (120.0, 120.0, 120.0)


# --- 6/7. multiple referrals, referral-wise breakdown ------------------------------------------


def test_multiple_referrals_combine_and_each_line_is_shown(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000), ("R2", -2000), ("R3", 500), ("Boss2", 0), ("R4", -300)]).json()["report_id"]
    u = ids(a, rid1)
    for referred in ("R1", "R2", "R3"):
        assert link(a, u["Boss"], u[referred]).status_code == 201
    assert link(a, u["Boss2"], u["R4"], rate=0.5).status_code == 201
    calc(a, rid1)
    rid2 = a.upload([("Boss", 0), ("R1", -1300), ("R2", -1500), ("R3", 800), ("Boss2", 0), ("R4", -500)]).json()["report_id"]
    w2 = calc(a, rid2)
    # week 2 weekly differences: R1 -300 (loss), R2 +500 (win), R3 +300 (win), R4 -200 (loss)
    boss, boss2 = w2["Boss"], w2["Boss2"]
    assert boss["referral_adjustment"] == 30.0 - 50.0 - 30.0 == -50.0
    assert boss2["referral_adjustment"] == 100.0                                          # 50% of 200
    lines = {l["referred_name"]: l for l in boss["referral_lines"]}
    assert set(lines) == {"R1", "R2", "R3"}
    assert (lines["R1"]["referred_pl"], lines["R1"]["rate"], lines["R1"]["adjustment"], lines["R1"]["rb"]) == (-300.0, 0.10, 30.0, 30.0)
    assert (lines["R2"]["referred_pl"], lines["R2"]["adjustment"], lines["R2"]["rb"]) == (500.0, -50.0, -50.0)
    assert (lines["R3"]["referred_pl"], lines["R3"]["adjustment"]) == (300.0, -30.0)
    assert lines["R1"]["referred_user_id"] == u["R1"] and lines["R1"]["entry_id"]
    assert sum(l["adjustment"] for l in boss["referral_lines"]) == boss["referral_adjustment"]
    assert (boss["total_rb"], boss["total_bonus"]) == (-50.0, -50.0)
    # the same breakdown is served by the results endpoint
    again = {x["user_name"]: x for x in a.get(f"/reports/{rid2}/results").json()}["Boss"]
    assert [(l["referred_name"], l["referred_pl"], l["rate"], l["adjustment"]) for l in again["referral_lines"]] == [
        (l["referred_name"], l["referred_pl"], l["rate"], l["adjustment"]) for l in boss["referral_lines"]]


def test_total_rb_is_rounded_from_the_exact_sum(a):
    # 10% of 95 = 9.5 and 10% of 121,924 = 12,192.4 -> total R.B 12,202 (sheet rule), not 9 + 12,192
    rid1 = a.upload([("Boss", 0), ("R1", 0), ("R2", 0)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    link(a, u["Boss"], u["R2"])
    calc(a, rid1)
    _, w2 = week(a, [("Boss", 0), ("R1", -95), ("R2", -121924)])
    assert w2["Boss"]["referral_adjustment"] == 12201.9      # the 2-decimal figure that is carried forward
    assert (w2["Boss"]["total_rb"], w2["Boss"]["total_bonus"]) == (12202.0, 12202.0)


# --- 0.00 diagnosis: a referral must not have to be re-entered every week ----------------------


def test_standing_assignment_applies_every_week_without_re_entering_it(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    calc(a, rid1)
    totals = [-1000]
    expected = [100.0]
    for t in (-1200, -1500, -1400):
        totals.append(t)
        expected.append(round((totals[-2] - t) * 0.1, 2))
        rid = a.upload([("Boss", 0), ("R1", t)]).json()["report_id"]
        # the entry exists as soon as the PDF is uploaded — before anyone presses Calculate
        assert len(a.get(f"/reports/{rid}/referrals").json()) == 1
        assert calc(a, rid)["Boss"]["referral_adjustment"] == expected[-1]
    assert expected == [100.0, 20.0, 30.0, -10.0]


def test_without_a_standing_assignment_a_per_week_entry_only_covers_that_week(a):
    """The original behaviour that produced '0.00': a hand-added entry belongs to ONE week."""
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    a.post(f"/reports/{rid1}/referrals", json={"referrer_user_id": u["Boss"], "referred_user_id": u["R1"]})
    assert calc(a, rid1)["Boss"]["referral_adjustment"] == 100.0
    rid2 = a.upload([("Boss", 0), ("R1", -1100)]).json()["report_id"]
    assert a.get(f"/reports/{rid2}/referrals").json() == []
    assert calc(a, rid2)["Boss"]["referral_adjustment"] == 0.0


def test_a_referral_added_after_calculating_needs_a_recalculation_to_show(a):
    rid = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid)
    assert calc(a, rid)["Boss"]["referral_adjustment"] == 0.0           # nothing assigned yet: 0.00
    link(a, u["Boss"], u["R1"])                                           # reopens the latest week
    assert a.get(f"/reports/{rid}").json()["status"] == "processing"
    assert {x["user_name"]: x for x in a.get(f"/reports/{rid}/results").json()}["Boss"]["referral_adjustment"] == 0.0  # stale until recalculated
    assert calc(a, rid)["Boss"]["referral_adjustment"] == 100.0


# --- 8. recalculation, carry-forward, weekly history, DB records --------------------------------


def test_recalculation_never_double_counts_and_entries_stay_one(a, fake_db):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    calc(a, rid1)
    rid2 = a.upload([("Boss", 0), ("R1", -1300)]).json()["report_id"]
    for _ in range(4):
        w = calc(a, rid2)
        assert (w["Boss"]["referral_adjustment"], w["Boss"]["final_balance"], w["Boss"]["total_rb"]) == (30.0, 30.0, 30.0)
    assert len([e for e in fake_db.tables["referral_entries"] if e["report_id"] == rid2]) == 1
    assert len([e for e in fake_db.tables["referral_entries"] if e["report_id"] == rid1]) == 1
    e = [e for e in fake_db.tables["referral_entries"] if e["report_id"] == rid2][0]
    assert (e["amount"], e["adjustment"], e["rate"], e["rb_coins"], e["calculated_at"] is not None) == (-300.0, 30.0, 0.1, 30.0, True)


def test_referral_carry_forward_and_weekly_history(a):
    rid1 = a.upload([("Boss", 0), ("R1", 10000)]).json()["report_id"]     # first week: R1 won 10,000 -> -1,000
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    w1 = calc(a, rid1)["Boss"]
    assert (w1["referral_adjustment"], w1["payable_bonus"], w1["carry_forward_balance"]) == (-1000.0, 0.0, -1000.0)
    rid2 = a.upload([("Boss", 0), ("R1", 7000)]).json()["report_id"]      # R1 lost 3,000 this week -> +300
    w2 = calc(a, rid2)["Boss"]
    assert (w2["previous_balance"], w2["referral_adjustment"], w2["final_balance"], w2["carry_forward_balance"]) == (-1000.0, 300.0, -700.0, -700.0)
    rid3 = a.upload([("Boss", 0), ("R1", -3000)]).json()["report_id"]     # R1 lost 10,000 -> +1,000
    w3 = calc(a, rid3)["Boss"]
    assert (w3["previous_balance"], w3["final_balance"], w3["payable_bonus"], w3["carry_forward_balance"]) == (-700.0, 300.0, 300.0, 0.0)
    weeks = a.get(f"/users/{u['Boss']}/weeks").json()["weeks"]
    assert [(w["referral_adjustment"], w["previous_balance"], w["payable_bonus"], w["carry_forward_balance"]) for w in weeks] == [
        (1000.0, -700.0, 300.0, 0.0), (300.0, -1000.0, 0.0, -700.0), (-1000.0, 0.0, 0.0, -1000.0)]
    assert [w["total_rb"] for w in weeks] == [1000.0, 300.0, -1000.0]
    hist = a.get(f"/users/{u['Boss']}/history").json()["history"]
    assert sorted(h["referral_adjustment"] for h in hist) == [-1000.0, 300.0, 1000.0]
    # the referred user's own history never contains the referral
    assert {w["referral_adjustment"] for w in a.get(f"/users/{u['R1']}/weeks").json()["weeks"]} == {0.0}


def test_baseline_first_week_pays_no_referral_then_weeks_follow(a):
    rid1 = a.upload([("Boss", 0), ("R1", -871480)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    w1 = calc(a, rid1, "baseline")
    assert (w1["Boss"]["referral_adjustment"], w1["Boss"]["total_bonus"], w1["R1"]["personal_adjustment"]) == (0.0, 0.0, 0.0)
    _, w2 = week(a, [("Boss", 0), ("R1", -876980)])
    assert (w2["R1"]["weekly_change"], w2["R1"]["personal_adjustment"], w2["Boss"]["referral_adjustment"]) == (-5500.0, 165.0, 550.0)


# --- manual entries, rates, ending ----------------------------------------------------------


def test_a_manual_per_week_entry_wins_over_the_standing_assignment(a):
    rid1 = a.upload([("Boss", 0), ("Boss2", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    calc(a, rid1)
    rid2 = a.upload([("Boss", 0), ("Boss2", 0), ("R1", -1500)]).json()["report_id"]
    assert a.post(f"/reports/{rid2}/referrals", json={"referrer_user_id": u["Boss2"], "referred_user_id": u["R1"], "rate": 0.2}).status_code == 201
    link(a, u["Boss"], u["R1"], from_report_id=rid2)           # R1 already has a manual entry in this week
    w = calc(a, rid2)
    assert (w["Boss2"]["referral_adjustment"], w["Boss"]["referral_adjustment"]) == (100.0, 0.0)   # 20% of 500 -> Boss2 only


def test_changing_the_rate_follows_open_weeks_but_not_settled_ones(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    lid = link(a, u["Boss"], u["R1"]).json()["link_id"]
    calc(a, rid1)
    rid2 = a.upload([("Boss", 0), ("R1", -2000)]).json()["report_id"]          # not calculated yet
    r = a.patch(f"/referral-links/{lid}", json={"rate": 0.25})
    assert r.status_code == 200 and r.json()["rate"] == 0.25
    assert a.get(f"/reports/{rid1}/referrals").json()[0]["rate"] == 0.10      # settled week: paid at 10%
    assert a.get(f"/reports/{rid2}/referrals").json()[0]["rate"] == 0.25
    assert calc(a, rid2)["Boss"]["referral_adjustment"] == 250.0                # 25% of the 1,000 lost this week
    assert a.patch(f"/referral-links/{lid}", json={"clear_rate": True}).json()["rate"] is None
    assert a.patch(f"/referral-links/{lid}", json={"rate": 2}).status_code == 422


def test_ending_a_referral_keeps_history_and_stops_future_weeks(a, fake_db):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    lid = link(a, u["Boss"], u["R1"]).json()["link_id"]
    assert calc(a, rid1)["Boss"]["referral_adjustment"] == 100.0
    rid2 = a.upload([("Boss", 0), ("R1", -2000)]).json()["report_id"]
    assert calc(a, rid2)["Boss"]["referral_adjustment"] == 100.0
    rid3 = a.upload([("Boss", 0), ("R1", -3000)]).json()["report_id"]
    ended = a.delete(f"/referral-links/{lid}", params={"from_report_id": rid3})
    assert ended.status_code == 200 and ended.json()["is_active"] is False
    assert a.get(f"/reports/{rid3}/referrals").json() == []                    # the unsettled week lost its entry
    assert len(a.get(f"/reports/{rid1}/referrals").json()) == 1                # settled weeks keep theirs
    assert len(a.get(f"/reports/{rid2}/referrals").json()) == 1
    assert calc(a, rid3)["Boss"]["referral_adjustment"] == 0.0
    assert {x["user_name"]: x for x in a.get(f"/reports/{rid2}/results").json()}["Boss"]["referral_adjustment"] == 100.0
    assert len(fake_db.tables["referral_links"]) == 1                           # ended, not deleted
    # R1 can be assigned to someone else from that week on
    rid4 = a.upload([("Boss", 0), ("Boss2", 0), ("R1", -3500)]).json()["report_id"]
    assert link(a, ids(a, rid4)["Boss2"], u["R1"], from_report_id=rid4).status_code == 201
    assert calc(a, rid4)["Boss2"]["referral_adjustment"] == 50.0


def test_removing_the_auto_entry_ends_the_link_instead_of_coming_back(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    entry = a.get(f"/reports/{rid1}/referrals").json()[0]
    assert a.delete(f"/reports/{rid1}/referrals/{entry['entry_id']}").status_code == 204
    assert a.get(f"/reports/{rid1}/referrals").json() == []
    assert calc(a, rid1)["Boss"]["referral_adjustment"] == 0.0                  # not re-created at calculation
    assert a.get("/referral-links").json()[0]["is_active"] is False


def test_a_link_started_now_does_not_rewrite_settled_weeks(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    calc(a, rid1)
    rid2 = a.upload([("Boss", 0), ("R1", -1500)]).json()["report_id"]
    link(a, u["Boss"], u["R1"], from_report_id=rid2)
    assert a.get(f"/reports/{rid1}/referrals").json() == []
    assert a.get(f"/reports/{rid1}").json()["status"] == "completed"
    assert calc(a, rid2)["Boss"]["referral_adjustment"] == 50.0
    # and a week that is already locked by a newer calculated one cannot be the start
    assert link(a, u["R1"], u["Boss"], from_report_id=rid1).status_code == 409


def test_users_absent_from_a_week_are_skipped_without_breaking_it(a):
    rid1 = a.upload([("Boss", 0), ("R1", -1000), ("R2", -1000)]).json()["report_id"]
    u = ids(a, rid1)
    link(a, u["Boss"], u["R1"])
    link(a, u["Boss"], u["R2"])
    calc(a, rid1)
    rid2 = a.upload([("Boss", 0), ("R1", -1300)]).json()["report_id"]            # R2 missing this week
    assert len(a.get(f"/reports/{rid2}/referrals").json()) == 1
    c = a.calculate(rid2, "calculate").json()
    assert c["errors"] == [] and {x["user_name"]: x for x in c["results"]}["Boss"]["referral_adjustment"] == 30.0


def test_admin_rows_cannot_be_referral_sources(a):
    rid = a.upload([("Boss", 0), ("House", 5000)], levels={"House": "Admin"}).json()["report_id"]
    u = ids(a, rid)
    link(a, u["Boss"], u["House"])
    c = a.calculate(rid, "calculate").json()
    assert any("Admin rows are excluded" in i for e in c["errors"] for i in e["issues"])
    assert {x["user_name"]: x for x in c["results"]}["Boss"]["referral_adjustment"] == 0.0


def test_backup_contains_the_standing_links(a):
    rid = a.upload([("Boss", 0), ("R1", -1000)]).json()["report_id"]
    u = ids(a, rid)
    link(a, u["Boss"], u["R1"])
    backup = a.get("/backup").json()
    assert len(backup["tables"]["referral_links"]) == 1
    assert backup["tables"]["referral_entries"][0]["link_id"] == backup["tables"]["referral_links"][0]["id"]


# --- the reference users on the complete multi-page PDFs ---------------------------------------

W = [{"period_start": "2026-09-07", "period_end": "2026-09-13"},
     {"period_start": "2026-09-14", "period_end": "2026-09-20"},
     {"period_start": "2026-09-21", "period_end": "2026-09-27"}]


def put(a, wk):
    r = a.post("/reports/upload", files={"file": (f"Party Profit Loss ({wk}).pdf", party_pdf(wk), "application/pdf")}, data=W[wk - 13])
    assert r.status_code == 200, r.text
    return r.json()["report_id"]


def test_05BASU999_referred_by_a_player_on_the_complete_pdfs(a):
    r13 = put(a, 13)
    u = ids(a, r13)
    assert link(a, u["SYN030USER"], u[TARGET], from_report_id=r13).status_code == 201
    w13 = calc(a, r13, "baseline")
    r14 = put(a, 14)
    w14 = calc(a, r14)
    r15 = put(a, 15)
    w15 = calc(a, r15, "baseline")      # NEW015USER is a first report; baseline keeps it at zero
    # BASU's own bonus is untouched: +165 and +540 ...
    assert (w14[TARGET]["weekly_change"], w14[TARGET]["personal_adjustment"], w14[TARGET]["referral_adjustment"]) == (-5500.0, 165.0, 0.0)
    assert (w15[TARGET]["weekly_change"], w15[TARGET]["personal_adjustment"], w15[TARGET]["referral_adjustment"]) == (-18000.0, 540.0, 0.0)
    # ... and the referrer earns 10% of the same weekly losses: +550 and +1,800
    assert w13["SYN030USER"]["referral_adjustment"] == 0.0                                   # baseline week
    assert w14["SYN030USER"]["referral_adjustment"] == 550.0
    assert w15["SYN030USER"]["referral_adjustment"] == 1800.0
    line = w15["SYN030USER"]["referral_lines"][0]
    assert (line["referred_name"], line["referred_pl"], line["rate"], line["adjustment"]) == (TARGET, -18000.0, 0.10, 1800.0)
    boss15 = w15["SYN030USER"]
    assert boss15["total_rb"] == 1800.0 and boss15["total_bonus"] == boss15["own_lb"] + 1800.0
    assert boss15["previous_report_label"] == "14-20 Sep 2026" and w15[TARGET]["previous_report_label"] == "14-20 Sep 2026"


# --- the weekly-total discrepancy: -302,150 used instead of PDF 13's -871,480 -------------------


def make(a, total, n, name):
    p = {"period_start": f"2026-08-{3+7*n:02d}", "period_end": f"2026-08-{9+7*n:02d}"}
    r = a.post("/reports/upload", files={"file": (name, build_pdf([("Boss", 0), ("BASU", total)]), "application/pdf")}, data=p)
    assert r.status_code == 200, r.text
    return r.json()["report_id"]


def test_a_reopened_previous_week_blocks_the_next_instead_of_silently_using_an_older_total(a):
    r12 = make(a, -302150, 0, "w12.pdf")
    a.calculate(r12, "baseline")
    r13 = make(a, -871480, 1, "w13.pdf")
    a.calculate(r13)
    u = ids(a, r13)
    # adding a referral to the calculated week 13 reopens it ...
    a.post(f"/reports/{r13}/referrals", json={"referrer_user_id": u["Boss"], "referred_user_id": u["BASU"]})
    assert a.get(f"/reports/{r13}").json()["status"] == "processing"
    # ... so week 14 must NOT be measured against week 12's -302,150
    r14 = make(a, -876980, 2, "w14.pdf")
    a.post(f"/reports/{r14}/validate")
    pre = a.get(f"/reports/{r14}/calculation-preview").json()
    assert pre["blocked_by_report_label"] == "10-16 Aug 2026"
    blocked = a.post(f"/reports/{r14}/calculate-bonus", json={"first_report_mode": "calculate"})
    assert blocked.status_code == 409 and blocked.headers["X-Error-Code"] == "previous_report_not_calculated"
    assert "has not been calculated" in blocked.json()["detail"]
    assert all(r["calculation_status"] == "pending" for r in a.results(r14).values())     # nothing was written
    # recalculating week 13 first fixes it: the previous total is week 13's -871,480
    a.calculate(r13)
    w14 = {x["user_name"]: x for x in a.calculate(r14).json()["results"]}["BASU"]
    assert (w14["previous_report_total"], w14["weekly_change"], w14["personal_adjustment"]) == (-871480.0, -5500.0, 165.0)
    assert w14["previous_report_label"] == "10-16 Aug 2026"            # the audit trail names the source week


def test_the_previous_total_comes_from_the_report_dated_just_before_not_the_upload_order(a):
    # uploaded 14 first, then 13: calculating in date order still compares 14 with 13
    r14 = make(a, -876980, 2, "first-uploaded.pdf")
    r13 = make(a, -871480, 1, "second-uploaded.pdf")
    a.calculate(r13, "baseline")
    w14 = {x["user_name"]: x for x in a.calculate(r14).json()["results"]}["BASU"]
    assert (w14["previous_report_total"], w14["weekly_change"], w14["personal_adjustment"]) == (-871480.0, -5500.0, 165.0)


def test_deleting_the_unsettled_previous_report_clears_the_block(a):
    r1 = make(a, -1000, 0, "a.pdf")
    a.calculate(r1, "baseline")
    r2 = make(a, -1100, 1, "b.pdf")
    a.post(f"/reports/{r2}/validate")
    # b is 'validated', i.e. unsettled -> it blocks week 3; deleting it clears the chain
    r3 = make(a, -1300, 2, "c.pdf")
    a.post(f"/reports/{r3}/validate")
    assert a.post(f"/reports/{r3}/calculate-bonus", json={"first_report_mode": "calculate"}).status_code == 409
    assert a.delete(f"/reports/{r2}").status_code == 204
    w = {x["user_name"]: x for x in a.post(f"/reports/{r3}/calculate-bonus", json={"first_report_mode": "calculate"}).json()["results"]}["BASU"]
    assert (w["previous_report_total"], w["weekly_change"]) == (-1000.0, -300.0)
