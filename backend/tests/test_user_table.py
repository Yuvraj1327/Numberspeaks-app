"""
User-wise Report Table (RM REPORT layout): GET /reports/{id}/user-table and /user-table.csv.

Uses the real RM REPORT.pdf (its 348 usernames) as the week's users and the real SURPLUS.pdf as the linked
Carry Forward PDF, plus small synthetic weeks for the edge cases. The table is read-only: it must never change a
stored row or a calculated figure.
"""

import csv
import io
import os
from datetime import date, timedelta

import pdfplumber
import pytest

from app.services.surplus_extractor import extract_surplus_rows, normalize_username
from tests.test_carry_forward import build_surplus_pdf, confirm_cf

HERE = os.path.dirname(__file__)
RM_PDF = os.path.join(HERE, "fixtures", "RM_REPORT.pdf")
SURPLUS_PDF = os.path.join(HERE, "fixtures", "SURPLUS.pdf")
needs_real = pytest.mark.skipif(
    not (os.path.exists(RM_PDF) and os.path.exists(SURPLUS_PDF)), reason="real RM REPORT / SURPLUS fixtures not present"
)

LABELS = ["Username", "Client Activity", "Surplus Bonus", "Weekly P/L", "Actual Bonus", "Default Bonus", "Checkbox",
          "Transferred Bonus"]
# appended after the eight RM REPORT columns (the first eight keep their positions)
EXTRA = ["Opening Surplus", "Surplus Addition", "Closing Surplus", "Ledger Status", "Carry Forward Bonus (SURPLUS PDF)"]


def rm_usernames():
    names = []
    with pdfplumber.open(RM_PDF) as pdf:
        for number, page in enumerate(pdf.pages):
            lines = {}
            for w in page.extract_words():
                if w["x0"] < 150:
                    lines.setdefault(round(w["top"]), []).append(w)
            for top in sorted(lines):
                text = "".join(w["text"] for w in sorted(lines[top], key=lambda w: w["x0"]))
                if number == 0 and text in ("USERNAMES", "ACTIVITY"):
                    continue
                names.append(text)
    return names


def table(api, rid):
    r = api.get(f"/reports/{rid}/user-table")
    assert r.status_code == 200, r.text
    return r.json()


def by_name(t):
    return {row["username"]: row for row in t["rows"]}


def snapshot(db):
    return {k: [dict(r) for r in v] for k, v in db.tables.items() if v}  # reading an empty table creates it in the fake


# --- real data ------------------------------------------------------------------------------------------


@pytest.fixture()
def real_week(a):
    names = rm_usernames()
    assert len(names) == 348
    rows = [(n, -1000 * (i % 7) + (500 if i % 5 == 0 else 0)) for i, n in enumerate(names)]
    rid, _ = a.run_week(rows, "rm-week.pdf", period={"period_start": "2026-12-14", "period_end": "2026-12-20"})
    return rid, dict(rows)


@needs_real
def test_real_rm_report_users_and_the_real_surplus_pdf(a, real_week):
    rid, pl = real_week
    pdf = extract_surplus_rows(open(SURPLUS_PDF, "rb").read())
    surplus = {normalize_username(r.username): r.amount for r in pdf.rows if getattr(r, "error_kind", None) is None}
    imp = confirm_cf(a, rid, open(SURPLUS_PDF, "rb").read(), "SURPLUS.pdf")
    assert imp.status_code == 201, imp.text
    # the PDF has one user (04PRASHANTHR999) that is not in the RM report: it is reported, never attached anywhere
    assert imp.json()["imported"]["matched_count"] == 348 and imp.json()["imported"]["skipped_count"] == 1

    t = table(a, rid)
    rows = by_name(t)
    assert len(t["rows"]) == 348 == t["totals"]["users"]
    assert "04PRASHANTHR999" not in rows
    for name, row in rows.items():
        # the per-week SURPLUS PDF (Carry Forward Bonus) keeps its own fields, unchanged
        assert row["carry_forward_status"] == "imported"
        assert row["carry_forward_bonus"] == surplus[normalize_username(name)], name
        # the master SURPLUS was not imported: the RM ledger is flagged for review, never read as 0
        assert row["surplus_bonus"] is None and row["surplus_status"] == "needs_master"
        assert row["weekly_pl"] is not None and row["transferred_bonus"] is None  # nothing recorded yet: blank, not 0
    zeros = [n for n, r in rows.items() if r["carry_forward_bonus"] == 0]
    assert len(zeros) >= 80 and all(rows[n]["carry_forward_status"] == "imported" for n in zeros)  # explicit zeros stay 0
    assert rows["01REVANTHSM999"]["carry_forward_bonus"] == 4118 and rows["03SACHIN777"]["carry_forward_bonus"] == 0
    assert t["totals"]["surplus_count"] == 0 and t["totals"]["transferred_count"] == 0
    assert t["ledger_review_count"] == 348 and t["master_imported"] is False
    assert t["carry_forward_file_name"] == "SURPLUS.pdf" and t["period_start"] == "2026-12-14"


@needs_real
def test_real_report_csv_has_the_rm_layout_and_every_user(a, real_week):
    rid, _ = real_week
    confirm_cf(a, rid, open(SURPLUS_PDF, "rb").read(), "SURPLUS.pdf")
    r = a.get(f"/reports/{rid}/user-table.csv")
    assert r.status_code == 200 and r.headers["content-type"].startswith("text/csv")
    assert 'filename="user-table-2026-12-14_2026-12-20.csv"' in r.headers["content-disposition"]
    rows = list(csv.reader(io.StringIO(r.text)))
    assert rows[0] == LABELS + EXTRA and len(rows) == 349
    t = by_name(table(a, rid))
    for line in rows[1:]:
        assert len(line) == 13
        name, activity, surplus, pl, actual, default, box, sent, opening, addition, closing, ledger, cf = line
        assert (activity, surplus, box, sent, opening, addition, closing) == ("", "", "", "", "", "", "")
        assert ledger == "needs_master" and float(cf) == t[name]["carry_forward_bonus"] and float(pl) == t[name]["weekly_pl"]
        assert float(actual) == t[name]["actual_bonus"] and float(default) == 100


# --- columns: only what is defined -------------------------------------------------------------------------


def test_columns_follow_rm_report_and_undefined_ones_are_marked(a):
    rid, _ = a.run_week([("U1", -1000)], "w.pdf")
    cols = table(a, rid)["columns"]
    assert [c["label"] for c in cols] == LABELS
    assert {c["label"] for c in cols if not c["available"]} == {"Client Activity"}
    row = table(a, rid)["rows"][0]
    assert row["client_activity"] is None
    assert row["actual_bonus"] == a.results(rid)["U1"]["total_bonus"] and row["default_bonus"] == 100


def test_weekly_pl_and_payable_figures_are_the_existing_results(a):
    rid, res = a.run_week([("U1", -10000), ("U2", 4000)], "w.pdf")
    rows = by_name(table(a, rid))
    for name in ("U1", "U2"):
        assert rows[name]["weekly_pl"] == a.results(rid)[name]["weekly_change"]


def test_without_a_surplus_pdf_the_value_is_missing_not_zero(a):
    rid, _ = a.run_week([("U1", -1000), ("U2", 0)], "w.pdf")
    t = table(a, rid)
    assert all(r["carry_forward_bonus"] is None and r["carry_forward_status"] == "not_uploaded" for r in t["rows"])
    assert all(r["surplus_bonus"] is None for r in t["rows"])  # no master imported: not 0
    assert t["totals"]["surplus_total"] == 0 and t["totals"]["surplus_count"] == 0
    assert all(line[2] == "" and line[12] == "" for line in list(csv.reader(io.StringIO(a.get(f"/reports/{rid}/user-table.csv").text)))[1:])


def test_user_missing_from_the_pdf_is_not_in_pdf_and_explicit_zero_is_kept(a):
    rid, _ = a.run_week([("U1", -1000), ("U2", -500), ("U3", 100)], "w.pdf")
    assert confirm_cf(a, rid, build_surplus_pdf([("U1", 0), ("U2", 250)])).status_code == 201
    rows = by_name(table(a, rid))
    assert (rows["U1"]["carry_forward_bonus"], rows["U1"]["carry_forward_status"]) == (0, "imported")
    assert (rows["U2"]["carry_forward_bonus"], rows["U2"]["carry_forward_status"]) == (250, "imported")
    assert (rows["U3"]["carry_forward_bonus"], rows["U3"]["carry_forward_status"]) == (None, "not_in_pdf")


def test_transferred_bonus_is_only_what_the_admin_recorded(a):
    rid, res = a.run_week([("U1", -100000), ("U2", -50000), ("U3", 100)], "w.pdf")
    uid = lambda n: a.results(rid)[n]["user_id"]
    assert a.patch(f"/reports/{rid}/lr-ledger/{uid('U1')}", json={"actual_transferred": 150}).status_code == 200
    assert a.patch(f"/reports/{rid}/lr-ledger/{uid('U2')}", json={"actual_transferred": 0}).status_code == 200
    t = table(a, rid)
    rows = by_name(t)
    assert (rows["U1"]["transferred_bonus"], rows["U2"]["transferred_bonus"], rows["U3"]["transferred_bonus"]) == (150, 0, None)
    assert (t["totals"]["transferred_total"], t["totals"]["transferred_count"]) == (150, 2)


# --- separation, safety ----------------------------------------------------------------------------------------


def test_each_report_has_only_its_own_users_and_values(a):
    r1, _ = a.run_week([("U1", -1000), ("U2", -2000)], "w1.pdf")
    r2, _ = a.run_week([("U1", -1500), ("U3", -3000)], "w2.pdf")
    confirm_cf(a, r1, build_surplus_pdf([("U1", 111), ("U2", 222)]))
    confirm_cf(a, r2, build_surplus_pdf([("U1", 999), ("U3", 333)]))
    t1, t2 = by_name(table(a, r1)), by_name(table(a, r2))
    assert set(t1) == {"U1", "U2"} and set(t2) == {"U1", "U3"}
    assert (t1["U1"]["carry_forward_bonus"], t2["U1"]["carry_forward_bonus"]) == (111, 999)
    assert t1["U1"]["weekly_pl"] != t2["U1"]["weekly_pl"]


def test_reading_the_table_changes_nothing(a, fake_db):
    rid, _ = a.run_week([("U1", -10000), ("U2", 5000)], "w.pdf")
    confirm_cf(a, rid, build_surplus_pdf([("U1", 735)]))
    before_results, before_db = a.results(rid), snapshot(fake_db)
    table(a, rid)
    a.get(f"/reports/{rid}/user-table.csv")
    assert snapshot(fake_db) == before_db and a.results(rid) == before_results


def test_the_300_plus_200_example_still_pays_300_and_the_table_shows_both(a):
    rid, res = a.run_week([("U1", -10000)], "w.pdf")
    assert res["U1"]["payable_bonus"] == 300
    confirm_cf(a, rid, build_surplus_pdf([("U1", 200)]))
    assert by_name(table(a, rid))["U1"]["carry_forward_bonus"] == 200
    assert a.results(rid)["U1"]["payable_bonus"] == 300


def test_csv_neutralises_spreadsheet_formulas_in_names(a):
    rid, _ = a.run_week([("=SUM(1)", -1000), ("+cmd", 0)], "w.pdf")
    text = a.get(f"/reports/{rid}/user-table.csv").text
    assert "'=SUM(1)" in text and "'+cmd" in text


def test_other_admin_and_anonymous_get_nothing(a, b, client):
    rid, _ = a.run_week([("U1", -1000)], "w.pdf")
    for suffix in ("user-table", "user-table.csv"):
        assert b.get(f"/reports/{rid}/{suffix}").status_code == 404
        assert a.get(f"/reports/not-a-uuid/{suffix}").status_code == 404
        assert client.get(f"/api/v1/reports/{rid}/{suffix}").status_code == 401


def test_an_uncalculated_report_still_lists_its_users(a):
    up = a.upload([("U1", -1000), ("U2", 5)], "w.pdf")
    t = table(a, up.json()["report_id"])
    assert [r["username"] for r in t["rows"]] == ["U1", "U2"] and t["status"] == "processing"
    assert all(r["weekly_pl"] is None for r in t["rows"])
