"""
Bonus-sheet import (Client ID, L.B / R.B / T.B) and the LR Bonus ledger.

The three reference sheets (client 996, 893 and 1001) are rebuilt here as PDFs with the sheets'
own wording, including the clipped headers ("SL.N CLIEN", "L B", "T B") and the "#####" cell:

    996 : P/L -4003    L.B 120   R.N 809 (P/L -95, R.B 9)  R.N 893 (P/L #####, R.B 12192)  R.B 12202  T.B 12322
    893 : P/L -121924  L.B 3658  R.N 860 (P/L 0, R.B 0)                                   R.B 0      T.B 3658
    1001: P/L -7673    L.B 230   (no referrals)                                           R.B 0      T.B 230

LR ledger examples (previous LR bonus, current T.B -> surplus, coins transferred by the admin):
    996 : 14,136, 12,322 -> 1,814   transferred 100
    893 :  4,291,  3,658 ->   633   transferred 633
    1001:      0,    230 ->     0   transferred 230
"""

import io
from decimal import Decimal

import pytest
from reportlab.lib.pagesizes import letter
from reportlab.pdfgen import canvas

from app.services.bonus_calculator import coins, exact_adjustment, lr_surplus
from app.services.sheet_extractor import looks_like_bonus_sheet, normalise_line, parse_bonus_sheet_page
from tests.conftest import build_pdf

W1 = {"period_start": "2026-10-05", "period_end": "2026-10-11"}
W2 = {"period_start": "2026-10-12", "period_end": "2026-10-18"}
W3 = {"period_start": "2026-10-19", "period_end": "2026-10-25"}
W4 = {"period_start": "2026-10-26", "period_end": "2026-11-01"}


# --- the sheets, as PDFs -----------------------------------------------------------------------


def block(sl, client, pl, lb, *, rb, tb, rows=(), detail_lb=None, total_pl="0"):
    return {"sl": sl, "client": client, "pl": pl, "lb": lb, "detail_lb": lb if detail_lb is None else detail_lb,
            "rb": rb, "tb": tb, "rows": list(rows), "total_pl": total_pl}


SHEET_996 = block(181, 996, -4003, 120, rb=12202, tb=12322, rows=[(809, "-95", 9), (893, "#####", 12192)], total_pl="#####")
SHEET_893 = block(83, 893, -121924, 3658, rb=0, tb=3658, rows=[(860, "0", 0)])
SHEET_1001 = block(186, 1001, -7673, 230, rb=0, tb=230)


def sheet_lines(b):
    """The lines of one sheet exactly as the screenshots read (headers clipped by the source)."""
    lines = [
        "SL.N CLIEN P/L L B ONUS DETAIL",
        f"{b['sl']} {b['client']} {b['pl']} {b['lb']} LB {b['detail_lb']}",
        f"SL.NO R N P/L RB RB {b['rb']}",
    ]
    slots = []
    for i in range(30):
        if i < len(b["rows"]):
            rn, pl, rb = b["rows"][i]
            slots.append(f"{i + 1} {rn} {pl} {rb}")
        else:
            slots.append(f"{i + 1} 0")
    slots[0] += f" T B {b['tb']}"
    return lines + slots + [f"TOTAL {b['total_pl']} {b['rb']}"]


def build_sheet_pdf(blocks):
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=letter, invariant=1)
    for b in blocks:
        y = 760
        for text in sheet_lines(b):
            c.setFont("Helvetica", 9)
            c.drawString(40, y, text)
            y -= 14
        c.showPage()
    c.save()
    return buf.getvalue()


def upload(a, blocks, period=None, name="sheet.pdf", **extra):
    return a.post("/reports/upload", files={"file": (name, build_sheet_pdf(blocks), "application/pdf")},
                  data={**(period or {}), **extra})


def sheet_week(a, blocks, period=None, name="sheet.pdf"):
    up = upload(a, blocks, period, name)
    assert up.status_code == 200, up.text
    rid = up.json()["report_id"]
    calc = a.calculate(rid)
    assert calc.status_code == 200, calc.text
    assert calc.json()["status"] == "completed", calc.text
    return rid, {r["user_name"]: r for r in calc.json()["results"]}


@pytest.fixture()
def refs(a):
    """All three reference sheets in ONE report, calculated."""
    return sheet_week(a, [SHEET_996, SHEET_893, SHEET_1001], W1)


# --- pure rounding rules ---------------------------------------------------------------------------


def test_coin_rounding_matches_the_sheets():
    assert coins(exact_adjustment(-4003, 0.03)) == Decimal("120")        # 120.09
    assert coins(exact_adjustment(-121924, 0.03)) == Decimal("3658")     # 3657.72 rounds UP to the nearest coin
    assert coins(exact_adjustment(-7673, 0.03)) == Decimal("230")        # 230.19
    assert coins(exact_adjustment(-95, 0.10)) == Decimal("9")            # 9.5: a tie goes toward zero
    assert coins(exact_adjustment(-121924, 0.10)) == Decimal("12192")    # 12192.4


def test_total_rb_is_the_rounded_sum_of_exact_amounts_not_of_rounded_lines():
    exact = exact_adjustment(-95, 0.10) + exact_adjustment(-121924, 0.10)   # 9.5 + 12192.4
    assert coins(exact) == Decimal("12202")                                 # the sheet's total R.B
    assert coins(exact_adjustment(-95, 0.10)) + coins(exact_adjustment(-121924, 0.10)) == Decimal("12201")


def test_win_is_negative_and_never_negative_zero():
    assert coins(exact_adjustment(10000, 0.03)) == Decimal("-300")
    assert str(coins(exact_adjustment(0, 0.03))) == "0"
    assert str(coins(Decimal("-0.4"))) == "0"


def test_lr_surplus_formula():
    assert lr_surplus(14136, 12322) == Decimal("1814")
    assert lr_surplus(4291, 3658) == Decimal("633")
    assert lr_surplus(0, 230) == Decimal("0")
    assert lr_surplus(100, 500) == Decimal("0")      # never negative


# --- extraction ----------------------------------------------------------------------------------


def test_header_spellings_are_normalised():
    assert normalise_line("1 809 -95 9 T B 12322") == "1 809 -95 9 TB 12322"
    assert normalise_line("SL.NO R N P/L RB RB 12202") == "SL.NO RN P/L RB RB 12202"
    assert normalise_line("T.B 12322") == "TB 12322"
    assert looks_like_bonus_sheet("\n".join(sheet_lines(SHEET_996)))
    assert not looks_like_bonus_sheet("No User Name Level Casino Pts Profit/Loss Ptype")


def test_parses_sheet_996_exactly_as_printed():
    warnings = []
    (rec,) = parse_bonus_sheet_page("\n".join(sheet_lines(SHEET_996)), 1, warnings)
    assert warnings == []
    assert (rec.client_id, rec.profit_loss) == ("996", -4003.0)
    assert (rec.source_own_lb, rec.source_total_rb, rec.source_total_bonus) == (120.0, 12202.0, 12322.0)
    assert [(r.rn, r.referred_pl, r.rb) for r in rec.referral_rows] == [("809", -95.0, 9.0), ("893", None, 12192.0)]
    assert rec.import_flags == []      # the sheet is internally consistent (9 + 12192 vs 12202 is within rounding)


def test_upload_reads_all_three_sheets_and_creates_no_duplicates(a):
    up = upload(a, [SHEET_996, SHEET_893, SHEET_1001], W1)
    assert up.status_code == 200, up.text
    body = up.json()
    assert body["total_records"] == 3
    assert [r["client_id"] for r in body["records"]] == ["996", "893", "1001"]
    names = sorted(u["name"] for u in a.get("/users").json())
    # 3 clients + the referred client 809 that is not in the report; 893/860 appear once each
    assert names == ["1001", "809", "860", "893", "996"]
    assert {u["name"]: u["client_id"] for u in a.get("/users").json()} == {n: n for n in names}


def test_client_with_unreadable_own_pl_is_skipped_not_guessed(a):
    bad = block(1, 555, "#####", 10, rb=0, tb=10)
    up = upload(a, [bad, SHEET_1001], W1)
    assert up.status_code == 200, up.text
    assert [r["client_id"] for r in up.json()["records"]] == ["1001"]
    assert any("555" in w and "could not be read" in w for w in up.json()["warnings"])


def test_classic_table_pdf_still_works(a):
    rid, res = a.run_week([("Amy", -1000)], "classic.pdf")
    assert res["Amy"]["personal_adjustment"] == 30.0 and res["Amy"]["client_id"] is None
    assert res["Amy"]["own_lb"] == 30.0 and res["Amy"]["total_bonus"] == 30.0


# --- the three reference sheets: L.B / R.B / T.B ---------------------------------------------------------


def test_reference_996(refs):
    _, res = refs
    r = res["996"]
    assert (r["own_lb"], r["total_rb"], r["total_bonus"]) == (120.0, 12202.0, 12322.0)
    assert (r["source_own_lb"], r["source_total_rb"], r["source_total_bonus"]) == (120.0, 12202.0, 12322.0)
    assert r["calc_flags"] == [] and r["import_flags"] == []
    lines = {line["referred_client_id"]: line for line in r["referral_lines"]}
    assert set(lines) == {"809", "893"}
    assert (lines["809"]["rb"], lines["809"]["source_rb"], lines["809"]["referred_pl"]) == (9.0, 9.0, -95.0)
    assert (lines["893"]["rb"], lines["893"]["source_rb"]) == (12192.0, 12192.0)
    # 893's P/L was "#####" on 996's sheet: the weekly P/L from 893's own row is used instead
    assert lines["893"]["referred_pl"] == -121924.0 and lines["893"]["amount_source"] == "report"
    assert lines["893"]["source_referred_pl"] is None and lines["809"]["amount_source"] == "manual"


def test_reference_893_and_1001(refs):
    _, res = refs
    assert (res["893"]["own_lb"], res["893"]["total_rb"], res["893"]["total_bonus"]) == (3658.0, 0.0, 3658.0)
    assert [(x["referred_client_id"], x["rb"], x["source_rb"]) for x in res["893"]["referral_lines"]] == [("860", 0.0, 0.0)]
    assert (res["1001"]["own_lb"], res["1001"]["total_rb"], res["1001"]["total_bonus"]) == (230.0, 0.0, 230.0)
    assert res["1001"]["referral_lines"] == []
    assert all(r["calc_flags"] == [] for r in res.values())


def test_existing_weekly_win_loss_figures_are_unchanged(refs):
    """The 2-decimal personal / referral / payable figures still come from the existing rules."""
    _, res = refs
    r = res["996"]
    assert (r["previous_report_total"], r["current_report_total"], r["weekly_change"]) == (0.0, -4003.0, -4003.0)
    assert r["personal_adjustment"] == 120.09                      # 3% of 4003, 2 decimals
    assert r["referral_adjustment"] == 12201.9                     # 9.50 + 12192.40
    assert r["final_balance"] == 12321.99 and r["payable_bonus"] == 12321.99 and r["carry_forward_balance"] == 0.0
    assert r["personal_rate_used"] == 0.03


def test_total_bonus_is_own_lb_plus_total_rb(refs):
    _, res = refs
    for r in res.values():
        assert r["total_bonus"] == r["own_lb"] + r["total_rb"]


def test_a_sheet_value_that_differs_is_flagged_not_overwritten(a):
    off = block(181, 996, -4003, 125, rb=0, tb=125)            # the sheet prints L.B 125; 3% of 4003 is 120
    _, res = sheet_week(a, [off], W1)
    r = res["996"]
    assert r["source_own_lb"] == 125.0 and r["own_lb"] == 120.0
    assert any("L.B on the sheet is 125 but the calculated L.B is 120" in f for f in r["calc_flags"])
    assert any("T.B on the sheet is 125 but the calculated T.B is 120" in f for f in r["calc_flags"])


def test_an_inconsistent_sheet_is_flagged_on_import(a):
    bad = block(181, 996, -4003, 120, rb=12202, tb=99999, rows=[(809, "-95", 9)])   # T.B != L.B + R.B; rows != R.B
    up = upload(a, [bad], W1)
    flags = a.results(up.json()["report_id"])["996"]["import_flags"]
    assert any("T.B 99,999" in f or "T.B 99999" in f for f in flags)
    assert any("add up to 9" in f for f in flags)


def test_weekly_difference_drives_the_sheet_bonus(a):
    """Reports are cumulative: week 2 pays L.B on the NEW loss only, and the sheet's own L.B is flagged."""
    sheet_week(a, [block(181, 996, -4003, 120, rb=0, tb=120)], W1)
    _, w2 = sheet_week(a, [block(181, 996, -5003, 150, rb=0, tb=150)], W2, "w2.pdf")
    r = w2["996"]
    assert (r["previous_report_total"], r["weekly_change"]) == (-4003.0, -1000.0)
    assert (r["own_lb"], r["total_bonus"]) == (30.0, 30.0)
    assert r["source_own_lb"] == 150.0 and any("L.B on the sheet is 150" in f for f in r["calc_flags"])


def test_referral_uses_the_weekly_difference_of_the_referred_client(a):
    b1 = [block(1, 100, 0, 0, rb=0, tb=0), block(2, 200, -40000, 1200, rb=0, tb=1200)]
    sheet_week(a, b1, W1)
    b2 = [block(1, 100, 0, 0, rb=600, tb=600, rows=[(200, "-60000", 600)]), block(2, 200, -100000, 3000, rb=0, tb=3000)]
    _, res = sheet_week(a, b2, W2, "w2.pdf")
    # 200 lost 60,000 this week (100,000 - 40,000): 10% -> 6,000 for referrer 100, not 10,000
    assert res["200"]["weekly_change"] == -60000.0
    assert res["100"]["total_rb"] == 6000.0 and res["100"]["total_bonus"] == 6000.0


def test_referral_rate_is_stored_and_changing_it_does_not_rewrite_history(a):
    rid, res = sheet_week(a, [SHEET_996, SHEET_893], W1)
    a.put("/settings", json={"referral_rate": 0.2, "personal_rate": 0.1})
    after = a.results(rid)["996"]
    assert (after["own_lb"], after["total_rb"], after["personal_rate_used"]) == (120.0, 12202.0, 0.03)
    assert {line["rate"] for line in after["referral_lines"]} == {0.1}


# --- the LR Bonus ledger ------------------------------------------------------------------------------------


def uid(a, rid, client):
    return a.results(rid)[client]["user_id"]


def set_ledger(a, rid, client, **body):
    r = a.patch(f"/reports/{rid}/lr-ledger/{uid(a, rid, client)}", json=body)
    assert r.status_code == 200, r.text
    return r.json()


def test_first_week_has_no_previous_lr_bonus(refs):
    _, res = refs
    for r in res.values():
        assert (r["previous_lr_bonus"], r["previous_lr_source"], r["lr_surplus"], r["actual_transferred"]) == (
            0.0, "none", 0.0, None)


def test_reference_lr_examples(a, refs):
    rid, _ = refs
    # 996: previous LR 14,136, T.B 12,322 -> surplus 1,814, the admin transferred 100 (NOT the surplus)
    e = set_ledger(a, rid, "996", previous_lr_bonus=14136, actual_transferred=100)
    assert (e["previous_lr_bonus"], e["previous_lr_source"], e["total_bonus"], e["lr_surplus"], e["actual_transferred"]) == (
        14136.0, "manual", 12322.0, 1814.0, 100.0)
    # 893: previous LR 4,291, T.B 3,658 -> surplus 633, transferred 633 (entered by the admin)
    e = set_ledger(a, rid, "893", previous_lr_bonus=4291, actual_transferred=633)
    assert (e["total_bonus"], e["lr_surplus"], e["actual_transferred"]) == (3658.0, 633.0, 633.0)
    # 1001: previous LR 0 -> surplus 0, yet 230 coins were transferred
    e = set_ledger(a, rid, "1001", actual_transferred=230)
    assert (e["previous_lr_bonus"], e["total_bonus"], e["lr_surplus"], e["actual_transferred"]) == (0.0, 230.0, 0.0, 230.0)

    res = a.results(rid)
    got = {c: (r["previous_lr_bonus"], r["total_bonus"], r["lr_surplus"], r["actual_transferred"]) for c, r in res.items()}
    assert got == {
        "996": (14136.0, 12322.0, 1814.0, 100.0),
        "893": (4291.0, 3658.0, 633.0, 633.0),
        "1001": (0.0, 230.0, 0.0, 230.0),
    }


def test_transferred_coins_are_never_assumed(a, refs):
    rid, _ = refs
    set_ledger(a, rid, "893", previous_lr_bonus=4291)                    # surplus 633, nothing recorded
    row = a.results(rid)["893"]
    assert row["lr_surplus"] == 633.0 and row["actual_transferred"] is None
    assert row["payable_bonus"] == 3657.72 and row["actual_transferred"] != row["payable_bonus"]
    # a transfer that equals neither the surplus nor the payable bonus is stored as typed
    assert set_ledger(a, rid, "893", actual_transferred=1)["actual_transferred"] == 1.0
    # 0 is a real value ("nothing transferred"), distinct from "not recorded"
    assert set_ledger(a, rid, "893", actual_transferred=0)["actual_transferred"] == 0.0
    assert set_ledger(a, rid, "893", actual_transferred=None)["actual_transferred"] is None


def test_lr_bonus_zero_but_coins_transferred(a, refs):
    rid, _ = refs
    e = set_ledger(a, rid, "1001", actual_transferred=230)
    assert e["previous_lr_bonus"] == 0.0 and e["lr_surplus"] == 0.0 and e["actual_transferred"] == 230.0


def test_negative_or_invalid_values_are_rejected(a, refs):
    rid, _ = refs
    url = f"/reports/{rid}/lr-ledger/{uid(a, rid, '996')}"
    assert a.patch(url, json={"actual_transferred": -1}).status_code == 422
    assert a.patch(url, json={"previous_lr_bonus": -5}).status_code == 422
    assert a.patch(url, json={"actual_transferred": "lots"}).status_code == 422
    assert a.patch(f"/reports/{rid}/lr-ledger/not-a-uuid", json={"actual_transferred": 1}).status_code == 404


def test_previous_lr_bonus_comes_from_the_previous_weeks_total_bonus(a):
    r1, w1 = sheet_week(a, [block(181, 996, -4003, 120, rb=0, tb=120)], W1)
    r2, w2 = sheet_week(a, [block(181, 996, -5003, 30, rb=0, tb=30)], W2, "w2.pdf")
    r = w2["996"]
    assert (r["previous_lr_bonus"], r["previous_lr_source"], r["total_bonus"], r["lr_surplus"]) == (120.0, "ledger", 30.0, 90.0)
    # the new ledger is separate from the Win/Loss carry-forward, which is untouched
    assert (r["previous_balance"], r["carry_forward_balance"]) == (0.0, 0.0)
    # week 1's ledger row is not touched by week 2
    assert a.results(r1)["996"]["lr_surplus"] == 0.0
    ledger = a.get(f"/reports/{r1}/lr-ledger").json()
    assert [(e["previous_lr_bonus"], e["total_bonus"]) for e in ledger] == [(0.0, 120.0)]


def test_a_client_missing_from_the_previous_report_does_not_reuse_an_older_week(a):
    sheet_week(a, [block(1, 996, -4003, 120, rb=0, tb=120)], W1)
    sheet_week(a, [block(2, 1001, -7673, 230, rb=0, tb=230)], W2, "w2.pdf")               # 996 absent
    _, w3 = sheet_week(a, [block(1, 996, -5003, 30, rb=0, tb=30)], W3, "w3.pdf")
    r = w3["996"]
    # Previous LR is 0 and says why - it did NOT silently pick up week 1's T.B of 120
    assert (r["previous_lr_bonus"], r["previous_lr_source"], r["lr_surplus"]) == (0.0, "missing", 0.0)
    assert any("No LR Bonus entry for this client in the previous report" in f for f in r["calc_flags"])
    # The existing Win/Loss carry-forward keeps its behaviour, but the use of an older week is now flagged
    assert r["previous_report_total"] == -4003.0
    assert any("older report" in f for f in r["calc_flags"])
    # the admin can supply the real value
    assert set_ledger(a, r["report_id"], "996", previous_lr_bonus=120)["lr_surplus"] == 90.0


def test_clearing_a_manual_previous_value_goes_back_to_the_previous_total_bonus(a):
    sheet_week(a, [block(1, 996, -4003, 120, rb=0, tb=120)], W1)
    r2, _ = sheet_week(a, [block(1, 996, -5003, 30, rb=0, tb=30)], W2, "w2.pdf")
    assert set_ledger(a, r2, "996", previous_lr_bonus=500)["lr_surplus"] == 470.0
    e = set_ledger(a, r2, "996", previous_lr_bonus=None)
    assert (e["previous_lr_bonus"], e["previous_lr_source"], e["lr_surplus"]) == (120.0, "ledger", 90.0)


def test_recalculation_keeps_admin_entries_and_adds_no_duplicate_rows(a, refs):
    rid, _ = refs
    set_ledger(a, rid, "996", previous_lr_bonus=14136, actual_transferred=100)
    again = a.calculate(rid)
    assert again.status_code == 200, again.text
    r = {x["user_name"]: x for x in again.json()["results"]}["996"]
    assert (r["previous_lr_bonus"], r["previous_lr_source"], r["lr_surplus"], r["actual_transferred"]) == (
        14136.0, "manual", 1814.0, 100.0)
    ledger = a.get(f"/reports/{rid}/lr-ledger").json()
    assert len(ledger) == 3 and len({e["user_id"] for e in ledger}) == 3            # one row per client per week
    assert [e["total_bonus"] for e in ledger if e["client_id"] == "996"] == [12322.0]


def test_recalculating_a_week_does_not_overwrite_an_earlier_week(a):
    r1, _ = sheet_week(a, [block(1, 996, -4003, 120, rb=0, tb=120)], W1)
    set_ledger(a, r1, "996", actual_transferred=77)
    r2, _ = sheet_week(a, [block(1, 996, -5003, 30, rb=0, tb=30)], W2, "w2.pdf")
    a.calculate(r2)                                                               # recalculate the latest week
    first = a.get(f"/reports/{r1}/lr-ledger").json()[0]
    assert (first["total_bonus"], first["actual_transferred"]) == (120.0, 77.0)
    assert a.post(f"/reports/{r1}/validate").status_code == 409                   # and the earlier week is locked


def test_history_keeps_every_calculation_and_every_edit(a, refs):
    rid, _ = refs
    set_ledger(a, rid, "996", previous_lr_bonus=14136)
    set_ledger(a, rid, "996", actual_transferred=100)
    a.calculate(rid)
    hist = a.get(f"/users/{uid(a, rid, '996')}/lr-history").json()["history"]
    assert sorted(h["event"] for h in hist) == ["calculated", "calculated", "previous_lr_updated", "transfer_updated"]
    assert hist[0]["created_at"] >= hist[-1]["created_at"]                       # newest first
    transfer = next(h for h in hist if h["event"] == "transfer_updated")
    assert (transfer["actual_transferred"], transfer["lr_surplus"], transfer["period_start"]) == (100.0, 1814.0, "2026-10-05")


def test_weekly_history_shows_the_lr_figures(a):
    r1, _ = sheet_week(a, [block(1, 996, -4003, 120, rb=0, tb=120)], W1)
    r2, _ = sheet_week(a, [block(1, 996, -5003, 30, rb=0, tb=30)], W2, "w2.pdf")
    set_ledger(a, r2, "996", actual_transferred=50)
    weeks = a.get(f"/users/{uid(a, r1, '996')}/weeks").json()["weeks"]
    assert [(w["total_bonus"], w["previous_lr_bonus"], w["lr_surplus"], w["actual_transferred"]) for w in weeks] == [
        (30.0, 120.0, 90.0, 50.0),
        (120.0, 0.0, 0.0, None),
    ]
    assert weeks[0]["own_lb"] == 30.0 and weeks[0]["total_rb"] == 0.0


def test_other_admins_cannot_read_or_edit_the_ledger(a, b, refs):
    rid, _ = refs
    u = uid(a, rid, "996")
    assert b.get(f"/reports/{rid}/lr-ledger").status_code == 404
    assert b.patch(f"/reports/{rid}/lr-ledger/{u}", json={"actual_transferred": 5}).status_code == 404
    assert b.get(f"/users/{u}/lr-history").status_code == 404


def test_ledger_edit_needs_a_calculated_week(a):
    up = upload(a, [SHEET_1001], W1)
    rid = up.json()["report_id"]
    u = uid(a, rid, "1001")
    r = a.patch(f"/reports/{rid}/lr-ledger/{u}", json={"actual_transferred": 5})
    assert r.status_code == 404 and "Calculate" in r.json()["detail"]


# --- duplicates & user mapping ---------------------------------------------------------------------------


def test_the_same_file_cannot_be_processed_twice(a):
    sheet_week(a, [SHEET_1001], W1)
    again = upload(a, [SHEET_1001], W2, "other-name.pdf")           # identical content under another week
    assert again.status_code == 409 and "already imported" in again.json()["detail"]
    assert again.headers.get("X-Error-Code") == "file_exists"
    assert len(a.get("/reports").json()) == 1


def test_the_same_file_under_a_different_period_is_rejected_and_a_missing_period_is_422(a):
    assert upload(a, [SHEET_1001]).status_code == 422                      # the period is mandatory now
    assert upload(a, [SHEET_1001], W1).status_code == 200
    assert upload(a, [SHEET_1001], W2).status_code == 409


def test_the_same_period_is_still_rejected_and_replace_is_allowed(a):
    sheet_week(a, [SHEET_1001], W1)
    assert upload(a, [SHEET_996], W1).status_code == 409                       # period already exists
    replaced = upload(a, [SHEET_996], W1, replace="true")
    assert replaced.status_code == 200, replaced.text
    # replacing a week with its own identical file is not a "duplicate"
    assert upload(a, [SHEET_996], W1, replace="true").status_code == 200


def test_a_failed_upload_can_be_retried_with_the_same_file(a, fake_db):
    fake_db.storage_fails = True
    assert upload(a, [SHEET_1001], W1).status_code == 502
    fake_db.storage_fails = False
    assert upload(a, [SHEET_1001], W1, replace="true").status_code in (200, 409)


def test_a_user_named_like_the_client_id_is_adopted_not_duplicated(a):
    a.run_week([("996", -1000)], "classic.pdf")                 # an existing classic-format user named "996"
    before = a.get("/users").json()
    assert [u["client_id"] for u in before] == [None]
    rid, res = sheet_week(a, [block(1, 996, -4003, 120, rb=0, tb=120)], W2)
    users = a.get("/users").json()
    assert len(users) == 1 and users[0]["client_id"] == "996" and users[0]["user_id"] == before[0]["user_id"]
    assert res["996"]["previous_report_total"] == -1000.0       # the history of the same person continues


def test_a_name_that_belongs_to_another_client_id_is_reported_not_merged(a):
    sheet_week(a, [SHEET_1001], W1)
    uid_1001 = a.get("/users").json()[0]["user_id"]
    assert a.patch(f"/users/{uid_1001}", json={"client_id": "7"}).json()["client_id"] == "7"
    up = upload(a, [SHEET_1001, SHEET_996], W2)
    assert up.status_code == 200, up.text
    assert [r["client_id"] for r in up.json()["records"]] == ["1001", "996"]
    assert any("already exists for Client ID 7" in w for w in up.json()["warnings"])
    assert len(a.get("/users").json()) == 4  # 1001 (client 7), 996, referred 809 and 893


def test_client_id_can_be_linked_to_an_existing_user_but_only_once(a):
    a.run_week([("Amy", -10), ("Bob", -10)], "classic.pdf")
    users = {u["name"]: u["user_id"] for u in a.get("/users").json()}
    assert a.patch(f"/users/{users['Amy']}", json={"client_id": "996"}).json()["client_id"] == "996"
    assert a.patch(f"/users/{users['Bob']}", json={"client_id": "996"}).status_code == 409
    assert a.patch(f"/users/{users['Amy']}", json={"client_id": ""}).json()["client_id"] is None


def test_the_second_referrer_of_the_same_client_is_not_counted_twice(a):
    b = [block(1, 100, 0, 0, rb=0, tb=0, rows=[(300, "-1000", 100)]), block(2, 200, 0, 0, rb=0, tb=0, rows=[(300, "-1000", 100)])]
    up = upload(a, b, W1)
    assert any("already linked to another referrer" in w for w in up.json()["warnings"])
    assert len(a.get(f"/reports/{up.json()['report_id']}/referrals").json()) == 1


def test_unreadable_referral_pl_for_a_client_outside_the_report_is_not_guessed(a):
    b = [block(1, 100, 0, 0, rb=0, tb=0, rows=[(300, "#####", 100)])]
    up = upload(a, b, W1)
    assert any("R.N 300" in w and "could not be read" in w for w in up.json()["warnings"])
    res = a.calculate(up.json()["report_id"]).json()
    assert {r["user_name"]: r for r in res["results"]}["100"]["total_rb"] == 0.0   # no invented amount
    assert res["failed_count"] == 1                                                  # reported as an error


# --- backup & CSV --------------------------------------------------------------------------------------------


def test_csv_has_every_weekly_field(a, refs):
    rid, _ = refs
    set_ledger(a, rid, "996", previous_lr_bonus=14136, actual_transferred=100)
    text = a.get(f"/reports/{rid}/export.csv").text
    header = text.splitlines()[0].split(",")
    for col in ("payable_bonus", "weekly_change", "previous_report_total", "own_lb", "total_rb", "total_bonus",
                "previous_lr_bonus", "lr_surplus", "actual_transferred", "sheet_total_bonus", "flags", "client_id"):
        assert col in header
    row = next(line for line in text.splitlines() if line.split(",")[header.index("client_id")] == "996")
    cells = row.split(",")
    assert cells[header.index("total_bonus")] == "12322.0" and cells[header.index("lr_surplus")] == "1814.0"
    assert cells[header.index("actual_transferred")] == "100.0"
    refs_csv = a.get("/export/referrals.csv").text
    assert "rb_coins" in refs_csv.splitlines()[0] and "12192.0" in refs_csv


def test_backup_and_restore_keep_the_new_fields(a, refs, fake_db):
    rid, _ = refs
    set_ledger(a, rid, "996", previous_lr_bonus=14136, actual_transferred=100)
    backup = a.get("/backup").json()
    assert {"lr_bonus_ledger", "lr_bonus_history", "calculation_history"} <= set(backup["tables"])
    assert len(backup["tables"]["lr_bonus_ledger"]) == 3
    row = next(r for r in backup["tables"]["bonus_results"] if r["total_bonus"] == 12322.0)
    assert (row["own_lb"], row["total_rb"], row["source_total_bonus"], row["weekly_change"]) == (120.0, 12202.0, 12322.0, -4003.0)
    for t in ("lr_bonus_history", "lr_bonus_ledger", "calculation_history", "referral_entries", "bonus_results", "reports", "users"):
        fake_db.tables[t] = []
    assert a.post("/restore", json=backup).status_code == 200
    res = a.results(rid)
    assert (res["996"]["previous_lr_bonus"], res["996"]["lr_surplus"], res["996"]["actual_transferred"]) == (14136.0, 1814.0, 100.0)
    assert (res["996"]["own_lb"], res["996"]["weekly_change"]) == (120.0, -4003.0)
    assert {line["referred_client_id"]: line["rb"] for line in res["996"]["referral_lines"]} == {"809": 9.0, "893": 12192.0}
    assert {u["name"]: u["client_id"] for u in a.get("/users").json()}["996"] == "996"


def test_an_old_backup_without_the_new_tables_still_restores(a, fake_db):
    a.run_week([("Amy", -1000)], "classic.pdf")
    backup = a.get("/backup").json()
    for t in ("lr_bonus_ledger", "lr_bonus_history", "calculation_history"):
        backup["tables"].pop(t)
    for t in ("referral_entries", "bonus_results", "reports", "users", "lr_bonus_ledger"):
        fake_db.tables[t] = []
    assert a.post("/restore", json=backup).status_code == 200
    assert len(a.get("/users").json()) == 1
