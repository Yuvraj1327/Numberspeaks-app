"""
Carry Forward Bonus (SURPLUS PDF).

Covers: reading all 12 pages of the real SURPLUS.pdf, wrapped usernames, explicit zeros, exact
matching, duplicates, the preview -> confirm -> versioned-replacement flow, weekly history,
isolation between admins, backup/CSV, and — most importantly — that the imported value NEVER
changes a single existing bonus figure.
"""

import csv
import io
import os
import re
from decimal import Decimal

import pytest
from reportlab.pdfgen import canvas

from app.services.surplus_extractor import extract_surplus_rows, normalize_username, parse_amount, SurplusPdfError

REAL_PDF = os.path.join(os.path.dirname(__file__), "fixtures", "SURPLUS.pdf")
needs_real_pdf = pytest.mark.skipif(not os.path.exists(REAL_PDF), reason="tests/fixtures/SURPLUS.pdf not present")

# The calculated figures of a result. Carry Forward must leave every one of them untouched.
CALC_FIELDS = (
    "profit_loss", "bonus_amount", "calculation_status", "calc_basis", "previous_report_total", "current_report_total",
    "weekly_change", "bonus_basis", "personal_rate_used", "personal_adjustment", "referral_adjustment",
    "previous_balance", "final_balance", "payable_bonus", "carry_forward_balance", "own_lb", "total_rb", "total_bonus",
)


# --- helpers ------------------------------------------------------------------------------------


def build_surplus_pdf(records, per_page=25, wrap=8, header=True):
    """A SURPLUS-style PDF: usernames wrapped at `wrap` characters in a narrow left column, the
    amount right-aligned on the last line of each record (same geometry as the real file)."""
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=(612, 792))
    c.setFont("Helvetica", 8)
    y, on_page = 720, 0

    def new_page():
        nonlocal y, on_page
        c.showPage()
        c.setFont("Helvetica", 8)
        y, on_page = 720, 0

    if header:
        c.drawString(52.8, y, "USERNAMESSURPLUS")
        y -= 13
    for name, amount in records:
        if on_page >= per_page:
            new_page()
        parts = [name[i : i + wrap] for i in range(0, len(name), wrap)] or [""]
        for i, part in enumerate(parts):
            c.drawString(52.8, y, part)
            if i == len(parts) - 1 and amount is not None:
                c.drawRightString(149.8, y, str(amount))
            y -= 12.5
        on_page += 1
    c.save()
    return buf.getvalue()


def upload_cf(api, report_id, pdf, name="surplus.pdf", path="carry-forward", **form):
    return api.post_raw(
        f"/reports/{report_id}/{path}", files={"file": (name, pdf, "application/pdf")}, data={k: str(v) for k, v in form.items()}
    )


def confirm_cf(api, report_id, pdf, name="surplus.pdf", **form):
    form.setdefault("acknowledge_skipped", "true")
    return upload_cf(api, report_id, pdf, name, **form)


def preview_cf(api, report_id, pdf, name="surplus.pdf"):
    return upload_cf(api, report_id, pdf, name, path="carry-forward/preview")


# --- 1. the real 12-page SURPLUS.pdf --------------------------------------------------------------


@needs_real_pdf
def test_real_pdf_all_12_pages_are_read():
    ext = extract_surplus_rows(open(REAL_PDF, "rb").read())
    assert ext.pages_processed == 12
    assert len(ext.rows) == 349
    assert {r.page for r in ext.rows} == set(range(1, 13))  # rows came from every page, not just page 1
    assert [r.row_number for r in ext.rows] == list(range(1, 350))
    assert not [r for r in ext.rows if r.error]
    assert not ext.warnings


@needs_real_pdf
def test_real_pdf_wrapped_usernames_and_values():
    rows = {r.username: r for r in extract_surplus_rows(open(REAL_PDF, "rb").read()).rows}
    # usernames wrapped over two lines, numeric prefixes kept
    expected = {
        "01REVANTHSM999": 4118, "04PRASHANTHR999": 1100, "06SHAMANT999": 4860, "09KUMRA999": 8689,
        "27CHETHAN999": 165461, "25ARJUN999": 53750, "937NAGRAJRK": 19809, "892SUDI": 3922,
        "938MARUTHI4777": 1001, "1111BHAGAVANAHD": 0, "52MAHESHHADIMAN": 200,
    }
    for name, amount in expected.items():
        assert rows[name].amount == Decimal(amount), name
    # a name whose second line is only digits ("77", "9") is not mistaken for an amount
    assert rows["03SACHIN777"].amount == 0 and rows["05BASU999"].amount == 0
    assert "03SACHIN7" not in rows and "77" not in rows


@needs_real_pdf
def test_real_pdf_explicit_zeros_are_preserved_and_totals_match():
    ext = extract_surplus_rows(open(REAL_PDF, "rb").read())
    amounts = [r.amount for r in ext.rows]
    assert sum(1 for x in amounts if x == 0) == 87  # printed "0"s stay explicit zeros
    assert all(isinstance(x, Decimal) for x in amounts)
    assert sum(amounts) == Decimal(571781)
    names = [normalize_username(r.username) for r in ext.rows]
    assert len(names) == len(set(names))  # the supplied PDF has no repeated username


# --- 2. strict parsing ------------------------------------------------------------------------------


@pytest.mark.parametrize(
    "raw,expected",
    [("0", 0), ("4118", 4118), ("1,65,461", 165461), ("165,461", 165461), ("12.50", Decimal("12.50")),
     ("₹1,500", 1500), (" 800 ", 800)],
)
def test_parse_amount_accepts_plain_indian_and_western_formats(raw, expected):
    assert parse_amount(raw) == Decimal(expected)


@pytest.mark.parametrize("raw", ["", "abc", "-5", "1,6546", "12,34", "1.2.3", "#####", "N/A", "--", "1 2", "٣"])
def test_parse_amount_never_turns_garbage_into_zero(raw):
    assert parse_amount(raw) is None


def test_normalize_username_is_exact_not_fuzzy():
    assert normalize_username("  27chetHan999 ") == "27CHETHAN999"
    assert normalize_username("27CHE​THAN 999") == "27CHETHAN999"
    # numeric prefixes and near-misses are NOT folded together
    assert normalize_username("27CHETHAN999") != normalize_username("CHETHAN999")
    assert normalize_username("882MANANN777") != normalize_username("882MANANN77")
    assert normalize_username("938MARUTHI") != normalize_username("938MARUTHI4777")


# --- 3. layout reader on synthetic PDFs --------------------------------------------------------------


def test_synthetic_wrapped_names_zero_and_page_continuation():
    pdf = build_surplus_pdf(
        [("VERYLONGUSERNAME12345999", 1500), ("SHORT1", 0), ("A" * 17 + "777", 165461), ("LAST999", 7)], per_page=2
    )
    ext = extract_surplus_rows(pdf)
    got = [(r.username, r.amount) for r in ext.rows]
    assert got == [
        ("VERYLONGUSERNAME12345999", Decimal(1500)), ("SHORT1", Decimal(0)),
        ("A" * 17 + "777", Decimal(165461)), ("LAST999", Decimal(7)),
    ]
    assert ext.pages_processed == 2


def test_synthetic_username_continuing_over_a_page_break_is_reported_but_rebuilt():
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=(612, 792))
    c.setFont("Helvetica", 8)
    c.drawString(52.8, 50, "SPLITAC")  # bottom of page 1
    c.showPage()
    c.setFont("Helvetica", 8)
    c.drawString(52.8, 740, "ROSS999")
    c.drawRightString(149.8, 740, "321")
    c.save()
    ext = extract_surplus_rows(buf.getvalue())
    assert [(r.username, r.amount) for r in ext.rows] == [("SPLITACROSS999", Decimal(321))]
    assert any("continues from page 1 to page 2" in w for w in ext.warnings)


def test_synthetic_problems_are_reported_never_dropped_or_zeroed():
    pdf = build_surplus_pdf([("GOOD1", 10), ("BAD1", "12A"), ("NEG1", "-5"), ("NOAMOUNT1", None)])
    ext = extract_surplus_rows(pdf)
    by = {r.username: r for r in ext.rows}
    assert by["GOOD1"].amount == 10 and by["GOOD1"].error is None
    assert by["BAD1"].amount is None and by["BAD1"].error_kind == "invalid_amount"
    assert by["NEG1"].amount is None and by["NEG1"].error_kind == "invalid_amount"
    # trailing username with no amount -> a parse error row, not a silent 0
    assert by["NOAMOUNT1"].amount is None and by["NOAMOUNT1"].error_kind == "parse_error"


def test_not_a_pdf_and_empty_are_clean_errors():
    with pytest.raises(SurplusPdfError):
        extract_surplus_rows(b"")
    with pytest.raises(SurplusPdfError):
        extract_surplus_rows(b"not a pdf at all")


# --- 4. preview ------------------------------------------------------------------------------------


@pytest.fixture()
def week(a):
    """A calculated week with four users."""
    rid, res = a.run_week([("U100", -10000), ("U200", -1000), ("U300", 5000), ("U400", 0)], "main.pdf")
    return rid, res


def test_preview_matches_exact_usernames_and_saves_nothing(a, week, fake_db):
    rid, _ = week
    pdf = build_surplus_pdf(
        [("U100", 200), ("U200", 0), ("u300", 50), ("U999", 70), ("U100X", 5), ("DUP1", 5), ("BADAMT", "1x")]
    )
    r = preview_cf(a, rid, pdf)
    assert r.status_code == 200, r.text
    p = r.json()
    status = {row["username"]: row["status"] for row in p["rows"]}
    assert status == {
        "U100": "matched", "U200": "matched", "u300": "matched",  # case/whitespace-insensitive exact match
        "U999": "unmatched", "U100X": "unmatched",                # never fuzzy: U100X is not U100
        "DUP1": "unmatched", "BADAMT": "invalid_amount",
    }
    assert (p["matched_count"], p["unmatched_count"], p["invalid_amount_count"]) == (3, 3, 1)
    assert p["zero_count"] == 1 and p["positive_count"] == 2 and p["total_amount"] == 250
    assert p["users_without_entry"] == ["U400"]  # in the week but not in the PDF: no value, never 0
    assert p["can_confirm"] is True and p["skipped_count"] == 4
    assert fake_db.tables.get("carry_forward_imports", []) == []   # preview wrote nothing
    assert fake_db.tables.get("carry_forward_entries", []) == []


def test_preview_flags_duplicates_same_amount_once_conflicting_never(a, week):
    rid, _ = week
    pdf = build_surplus_pdf([("U100", 200), ("U100", 200), ("U200", 5), ("U200", 6), ("U300", 9)])
    p = preview_cf(a, rid, pdf).json()
    st = [(r["username"], r["amount"], r["status"]) for r in p["rows"]]
    assert st == [
        ("U100", 200, "matched"), ("U100", 200, "duplicate"),       # identical repeat: counted once
        ("U200", 5, "duplicate"), ("U200", 6, "duplicate"),         # conflicting: nothing imported
        ("U300", 9, "matched"),
    ]
    assert p["duplicate_count"] == 3 and p["matched_count"] == 2


def test_preview_with_no_matching_user_cannot_be_confirmed(a, week):
    rid, _ = week
    p = preview_cf(a, rid, build_surplus_pdf([("NOBODY1", 5)])).json()
    assert p["can_confirm"] is False and p["matched_count"] == 0 and p["blocking_reasons"]


def test_preview_rejects_non_pdf_and_unreadable(a, week):
    rid, _ = week
    r = a.post_raw(f"/reports/{rid}/carry-forward/preview", files={"file": ("x.txt", b"hi", "text/plain")})
    assert r.status_code == 400
    r = preview_cf(a, rid, b"%PDF-1.4 garbage")
    assert r.status_code == 422


def test_the_target_week_is_always_explicit(a, week):
    rid, _ = week
    # there is no route that attaches to "the latest report" on its own
    r = a.post_raw("/reports/carry-forward", files={"file": ("s.pdf", build_surplus_pdf([("U100", 1)]), "application/pdf")})
    assert r.status_code in (404, 405, 422)
    assert preview_cf(a, "00000000-0000-4000-8000-0000000000ff", build_surplus_pdf([("U100", 1)])).status_code == 404


# --- 5. import, display, history -------------------------------------------------------------------


def test_confirm_requires_acknowledging_skipped_rows(a, week, fake_db):
    rid, _ = week
    pdf = build_surplus_pdf([("U100", 200), ("STRANGER", 9)])
    r = upload_cf(a, rid, pdf)  # no acknowledgement
    assert r.status_code == 409 and r.headers["x-error-code"] == "carry_forward_acknowledge_required"
    assert fake_db.tables.get("carry_forward_imports", []) == []


def test_import_stores_amounts_separately_and_shows_them_on_results(a, week):
    rid, _ = week
    pdf = build_surplus_pdf([("U100", 200), ("U200", 0), ("STRANGER", 9)])
    pv = preview_cf(a, rid, pdf).json()
    r = confirm_cf(a, rid, pdf, "SURPLUS_wk1.pdf", expected_file_hash=pv["file_hash"])
    assert r.status_code == 201, r.text
    imp = r.json()["imported"]
    assert (imp["version"], imp["status"], imp["matched_count"], imp["skipped_count"]) == (1, "active", 2, 1)
    assert imp["file_name"] == "SURPLUS_wk1.pdf" and imp["total_amount"] == 200
    assert imp["skipped_rows"][0]["username"] == "STRANGER" and imp["skipped_rows"][0]["status"] == "unmatched"

    res = a.results(rid)
    assert res["U100"]["carry_forward_bonus_amount"] == 200 and res["U100"]["carry_forward_bonus_status"] == "imported"
    assert res["U200"]["carry_forward_bonus_amount"] == 0 and res["U200"]["carry_forward_bonus_status"] == "imported"  # explicit zero
    assert res["U300"]["carry_forward_bonus_amount"] is None and res["U300"]["carry_forward_bonus_status"] == "not_in_pdf"
    assert res["U100"]["carry_forward_bonus_source_file"] == "SURPLUS_wk1.pdf" and res["U100"]["carry_forward_bonus_version"] == 1
    # the single-user endpoint carries it too
    one = a.get(f"/reports/{rid}/results/{res['U100']['user_id']}").json()
    assert one["carry_forward_bonus_amount"] == 200


def test_week_without_a_pdf_shows_not_uploaded_never_zero(a, week):
    rid, _ = week
    res = a.results(rid)
    assert all(r["carry_forward_bonus_amount"] is None and r["carry_forward_bonus_status"] == "not_uploaded" for r in res.values())


def test_submission_timestamp_is_recorded_by_the_backend_in_asia_kolkata(a, week, fake_db):
    rid, _ = week
    # a client-supplied timestamp is ignored: there is no such field
    r = confirm_cf(a, rid, build_surplus_pdf([("U100", 1)]), submitted_at="2001-01-01T00:00:00Z")
    assert r.status_code == 201
    imp = r.json()["imported"]
    assert imp["submitted_at"].endswith("+05:30") and imp["submitted_timezone"] == "Asia/Kolkata"
    assert not imp["submitted_at"].startswith("2001")
    stored = fake_db.tables["carry_forward_imports"][0]
    assert stored["submitted_at"].endswith("+05:30")


def test_import_links_to_the_selected_reports_dates_and_shows_on_report_details(a, week):
    rid, _ = week
    rep = a.get(f"/reports/{rid}").json()
    assert rep["carry_forward_file_name"] is None
    confirm_cf(a, rid, build_surplus_pdf([("U100", 1)]), "wk.pdf")
    rep2 = a.get(f"/reports/{rid}").json()
    assert rep2["file_name"] == "main.pdf" and rep2["carry_forward_file_name"] == "wk.pdf"  # both filenames
    assert rep2["carry_forward_version"] == 1 and rep2["carry_forward_submitted_at"].endswith("+05:30")
    listed = {r["report_id"]: r for r in a.get("/reports").json()}
    assert listed[rid]["carry_forward_file_name"] == "wk.pdf"
    status = a.get(f"/reports/{rid}/carry-forward").json()
    assert status["has_carry_forward"] and status["active"]["period_start"] == rep["period_start"]
    assert status["active"]["period_end"] == rep["period_end"]


def test_weekly_history_has_a_separate_carry_forward_value_per_week(a):
    rid1, w1 = a.run_week([("Sam", -10000)], "w1.pdf")
    rid2, w2 = a.run_week([("Sam", -15000)], "w2.pdf")
    uid = w1["Sam"]["user_id"]
    confirm_cf(a, rid1, build_surplus_pdf([("Sam", 111)]), "s1.pdf")
    confirm_cf(a, rid2, build_surplus_pdf([("Sam", 222)]), "s2.pdf")
    weeks = a.get(f"/users/{uid}/weeks").json()["weeks"]
    by_report = {w["report_id"]: w for w in weeks}
    assert by_report[rid1]["carry_forward_bonus_amount"] == 111 and by_report[rid2]["carry_forward_bonus_amount"] == 222
    assert by_report[rid2]["carry_forward_bonus_source_file"] == "s2.pdf"
    assert by_report[rid1]["payable_bonus"] == 300 and by_report[rid2]["payable_bonus"] == 150


def test_weekly_history_marks_weeks_without_a_pdf(a):
    rid1, w1 = a.run_week([("Sam", -10000)], "w1.pdf")
    a.run_week([("Sam", -15000)], "w2.pdf")
    confirm_cf(a, rid1, build_surplus_pdf([("Sam", 111)]))
    weeks = a.get(f"/users/{w1['Sam']['user_id']}/weeks").json()["weeks"]
    assert sorted(w["carry_forward_bonus_status"] for w in weeks) == ["imported", "not_uploaded"]


# --- 6. duplicates and corrected re-uploads ------------------------------------------------------------


def test_same_file_cannot_be_imported_twice(a, week):
    rid, _ = week
    pdf = build_surplus_pdf([("U100", 200)])
    assert confirm_cf(a, rid, pdf).status_code == 201
    again = confirm_cf(a, rid, pdf, replace="true", replace_reason="oops same file")
    assert again.status_code == 409 and again.headers["x-error-code"] == "carry_forward_duplicate"
    assert preview_cf(a, rid, pdf).json()["identical_to_existing"] is True


def test_a_second_different_pdf_needs_an_explicit_reasoned_replacement(a, week):
    rid, _ = week
    assert confirm_cf(a, rid, build_surplus_pdf([("U100", 200)])).status_code == 201
    fixed = build_surplus_pdf([("U100", 250)])
    pv = preview_cf(a, rid, fixed).json()
    assert pv["requires_replace"] is True and pv["existing_import"]["version"] == 1

    no_flag = confirm_cf(a, rid, fixed)
    assert no_flag.status_code == 409 and no_flag.headers["x-error-code"] == "carry_forward_exists"
    no_reason = confirm_cf(a, rid, fixed, replace="true")
    assert no_reason.status_code == 422
    assert a.results(rid)["U100"]["carry_forward_bonus_amount"] == 200  # still version 1


def test_corrected_pdf_replaces_through_a_versioned_audited_flow(a, week, fake_db):
    rid, _ = week
    v1 = confirm_cf(a, rid, build_surplus_pdf([("U100", 200), ("U200", 5)]), "v1.pdf").json()["imported"]
    r = confirm_cf(a, rid, build_surplus_pdf([("U100", 250), ("U200", 5)]), "v2.pdf", replace="true", replace_reason="amount typo in v1")
    assert r.status_code == 201, r.text
    v2 = r.json()["imported"]
    assert (v2["version"], v2["status"], v2["replaces_import_id"], v2["replace_reason"]) == (2, "active", v1["import_id"], "amount typo in v1")
    assert r.json()["replaced_import_id"] == v1["import_id"]

    assert a.results(rid)["U100"]["carry_forward_bonus_amount"] == 250  # new version is in use
    hist = a.get(f"/reports/{rid}/carry-forward").json()
    assert [(v["version"], v["status"]) for v in hist["versions"]] == [(2, "active"), (1, "superseded")]
    assert hist["versions"][1]["superseded_at"] and hist["versions"][1]["submitted_at"] == v1["submitted_at"]  # v1 timestamp untouched
    # nothing was overwritten: v1's amounts and its stored PDF are still there
    old_entries = [e for e in fake_db.tables["carry_forward_entries"] if e["import_id"] == v1["import_id"]]
    assert sorted(e["carry_forward_bonus_amount"] for e in old_entries) == [5, 200]
    assert any("/carry-forward/v1-" in p for p in fake_db.files["reports"])
    assert any("/carry-forward/v2-" in p for p in fake_db.files["reports"])
    # a replaced file can't be brought back by re-uploading it as a "new" version
    again = confirm_cf(a, rid, build_surplus_pdf([("U100", 200), ("U200", 5)]), "v1.pdf", replace="true", replace_reason="back to v1")
    assert again.status_code == 409


def test_file_changed_since_preview_is_refused(a, week):
    rid, _ = week
    pv = preview_cf(a, rid, build_surplus_pdf([("U100", 1)])).json()
    r = confirm_cf(a, rid, build_surplus_pdf([("U100", 2)]), expected_file_hash=pv["file_hash"])
    assert r.status_code == 409 and r.headers["x-error-code"] == "carry_forward_file_changed"


def test_failed_import_leaves_the_previous_version_untouched(a, week, fake_db):
    rid, _ = week
    assert confirm_cf(a, rid, build_surplus_pdf([("U100", 200)]), "v1.pdf").status_code == 201
    fake_db.fail_on = lambda table, mode: table == "carry_forward_entries" and mode == "insert"
    failed = confirm_cf(a, rid, build_surplus_pdf([("U100", 999)]), "v2.pdf", replace="true", replace_reason="fix")
    fake_db.fail_on = None
    assert failed.status_code == 503
    versions = a.get(f"/reports/{rid}/carry-forward").json()["versions"]
    assert [(v["version"], v["status"]) for v in versions] == [(1, "active")]
    assert a.results(rid)["U100"]["carry_forward_bonus_amount"] == 200


def test_storage_failure_imports_nothing(a, week, fake_db):
    rid, _ = week
    fake_db.storage_fails = True
    r = confirm_cf(a, rid, build_surplus_pdf([("U100", 200)]))
    fake_db.storage_fails = False
    assert r.status_code == 502
    assert fake_db.tables.get("carry_forward_imports", []) == [] and fake_db.tables.get("carry_forward_entries", []) == []


# --- 7. the weekly report itself being replaced / deleted -----------------------------------------------


def test_replacing_the_main_report_keeps_the_weeks_carry_forward_history(a):
    period = a.next_period()
    up = a.upload([("U100", -10000), ("U200", -1000)], "main1.pdf", period=period)
    rid1 = up.json()["report_id"]
    confirm_cf(a, rid1, build_surplus_pdf([("U100", 200)]), "cf.pdf")
    up2 = a.upload([("U100", -10000), ("U200", -2000)], "main2.pdf", period={**period, "replace": "true"})
    assert up2.status_code == 200, up2.text
    rid2 = up2.json()["report_id"]
    assert rid2 != rid1
    st = a.get(f"/reports/{rid2}/carry-forward").json()
    assert st["has_carry_forward"] and st["active"]["file_name"] == "cf.pdf"
    assert a.results(rid2)["U100"]["carry_forward_bonus_amount"] == 200


def test_deleting_a_report_removes_its_carry_forward_rows_and_files(a, week, fake_db):
    rid, _ = week
    confirm_cf(a, rid, build_surplus_pdf([("U100", 200)]))
    assert any("/carry-forward/" in p for p in fake_db.files["reports"])
    assert a.delete(f"/reports/{rid}").status_code == 204
    assert fake_db.tables["carry_forward_imports"] == [] and fake_db.tables["carry_forward_entries"] == []
    assert not any("/carry-forward/" in p for p in fake_db.files["reports"])


# --- 8. ownership ---------------------------------------------------------------------------------------


def test_another_admin_cannot_touch_my_weeks_carry_forward(a, b, week):
    rid, _ = week
    pdf = build_surplus_pdf([("U100", 200)])
    confirm_cf(a, rid, pdf)
    assert preview_cf(b, rid, pdf).status_code == 404
    assert confirm_cf(b, rid, pdf).status_code == 404
    assert b.get(f"/reports/{rid}/carry-forward").status_code == 404


def test_owner_is_never_taken_from_the_request(a, b, week, fake_db):
    rid, _ = week
    r = confirm_cf(a, rid, build_surplus_pdf([("U100", 200)]), owner_id="00000000-0000-4000-8000-00000000000b")
    assert r.status_code == 201
    assert {row["owner_id"] for row in fake_db.tables["carry_forward_imports"]} == {a.user_id}
    assert {row["owner_id"] for row in fake_db.tables["carry_forward_entries"]} == {a.user_id}


def test_same_usernames_in_two_accounts_do_not_leak(a, b):
    ra, _ = a.run_week([("SHARED1", -1000)], "a.pdf")
    rb, _ = b.run_week([("SHARED1", -1000)], "b.pdf")
    confirm_cf(a, ra, build_surplus_pdf([("SHARED1", 77)]))
    assert b.results(rb)["SHARED1"]["carry_forward_bonus_amount"] is None
    assert a.results(ra)["SHARED1"]["carry_forward_bonus_amount"] == 77


def test_there_is_no_way_to_type_or_edit_an_amount(client):
    from app.main import app

    methods = {}
    for route in app.routes:
        path = getattr(route, "path", "")
        if "carry-forward" in path:
            methods.setdefault(path, set()).update(route.methods)
    assert methods  # the routes exist
    for path, ms in methods.items():
        assert ms <= {"GET", "POST"}, (path, ms)  # no PUT / PATCH / DELETE


# --- 9. backup and exports ----------------------------------------------------------------------------------


def test_csv_export_includes_the_carry_forward_columns_and_source(a, week):
    rid, _ = week
    before = a.get(f"/reports/{rid}/export.csv").text.splitlines()[0].split(",")
    confirm_cf(a, rid, build_surplus_pdf([("U100", 200), ("U200", 0)]), "wk1.pdf")
    rows = list(csv.DictReader(io.StringIO(a.get(f"/reports/{rid}/export.csv").text)))
    by = {r["name"]: r for r in rows}
    assert by["U100"]["carry_forward_bonus_amount"] == "200.0" and by["U100"]["carry_forward_bonus_status"] == "imported"
    assert by["U100"]["carry_forward_bonus_source_file"] == "wk1.pdf" and by["U100"]["carry_forward_bonus_version"] == "1"
    assert by["U100"]["carry_forward_bonus_submitted_at"].endswith("+05:30")
    assert by["U200"]["carry_forward_bonus_amount"] == "0.0"            # explicit zero exported as 0
    assert by["U300"]["carry_forward_bonus_amount"] == "" and by["U300"]["carry_forward_bonus_status"] == "not_in_pdf"
    # earlier columns keep their positions: the new ones are only appended
    after = a.get(f"/reports/{rid}/export.csv").text.splitlines()[0].split(",")
    assert after[: len(before)] == before


def test_backup_contains_every_version_and_restores(a, week, fake_db):
    rid, _ = week
    confirm_cf(a, rid, build_surplus_pdf([("U100", 200)]), "v1.pdf")
    confirm_cf(a, rid, build_surplus_pdf([("U100", 250)]), "v2.pdf", replace="true", replace_reason="typo")
    backup = a.get("/backup").json()
    assert [i["file_name"] for i in sorted(backup["tables"]["carry_forward_imports"], key=lambda i: i["version"])] == ["v1.pdf", "v2.pdf"]
    imports = {i["version"]: i for i in backup["tables"]["carry_forward_imports"]}
    assert imports[1]["status"] == "superseded" and imports[1]["file_hash"] and imports[2]["submitted_at"].endswith("+05:30")
    assert sorted(e["carry_forward_bonus_amount"] for e in backup["tables"]["carry_forward_entries"]) == [200, 250]

    fake_db.tables["carry_forward_entries"] = []
    fake_db.tables["carry_forward_imports"] = []
    assert a.results(rid)["U100"]["carry_forward_bonus_amount"] is None
    restored = a.post_raw("/restore", json=backup)
    assert restored.status_code == 200, restored.text
    assert restored.json()["restored"]["carry_forward_imports"] == 2
    assert a.results(rid)["U100"]["carry_forward_bonus_amount"] == 250


# --- 10. CRITICAL: the existing bonus figures never change ----------------------------------------------------


def _calc_view(result):
    return {k: result.get(k) for k in CALC_FIELDS}


def test_300_bonus_plus_200_carry_forward_final_payable_stays_300(a):
    rid, res = a.run_week([("Sam", -10000)], "w.pdf")
    before = _calc_view(res["Sam"])
    assert before["personal_adjustment"] == 300 and before["referral_adjustment"] == 0 and before["payable_bonus"] == 300

    assert confirm_cf(a, rid, build_surplus_pdf([("Sam", 200)])).status_code == 201
    after = a.results(rid)["Sam"]
    assert after["carry_forward_bonus_amount"] == 200
    assert after["payable_bonus"] == 300 and after["final_balance"] == 300 and after["bonus_amount"] == 300   # NOT 500, NOT 100
    assert after["payable_bonus"] not in (500, 100)
    assert _calc_view(after) == before


def test_every_existing_figure_is_identical_with_or_without_the_pdf(a, b):
    """Same data in two accounts; only account A gets a SURPLUS PDF. Three weeks, a referral and a
    negative carry-forward: every calculated figure must match field for field."""
    rows1 = [("R1", -10000), ("R2", 10000), ("R3", -3000), ("R4", 0)]
    rows2 = [("R1", -15000), ("R2", 12000), ("R3", -3000), ("R4", -500)]
    rows3 = [("R1", -16000), ("R2", 5000), ("R3", -4500), ("R4", -900)]
    out = {}
    for who, api in (("a", a), ("b", b)):
        r1, res1 = api.run_week(rows1, "w1.pdf")
        uids = {n: v["user_id"] for n, v in res1.items()}
        link = api.post("/referral-links", json={"referrer_user_id": uids["R1"], "referred_user_id": uids["R3"], "rate": 0.1, "from_report_id": r1})
        assert link.status_code == 201, link.text
        assert api.calculate(r1).status_code == 200  # a referral change reopens the week; calculate it again
        if who == "a":  # attach after week 1 ...
            confirm_cf(api, r1, build_surplus_pdf([("R1", 200), ("R2", 5000), ("R3", 0)]))
        r2, res2 = api.run_week(rows2, "w2.pdf")
        if who == "a":  # ... and after week 2, then recalculate the latest week with it attached
            confirm_cf(api, r2, build_surplus_pdf([("R1", 300), ("R4", 40)]))
        r3, res3 = api.run_week(rows3, "w3.pdf")
        if who == "a":
            confirm_cf(api, r3, build_surplus_pdf([("R1", 400), ("R2", 1), ("R3", 2), ("R4", 3)]))
            again = api.calculate(r3)
            assert again.status_code == 200
        final = {n: v for n, v in api.results(r3).items()}
        out[who] = {
            "w1": {n: _calc_view(v) for n, v in api.results(r1).items()},
            "w2": {n: _calc_view(v) for n, v in api.results(r2).items()},
            "w3": {n: _calc_view(v) for n, v in final.items()},
            "totals": [(r["total_payable"], r["payable_user_count"]) for r in api.get("/reports").json()],
            "csv_payable": {
                row["name"]: (row["personal_adjustment"], row["referral_adjustment"], row["previous_balance"],
                              row["final_balance"], row["payable_bonus"], row["carry_forward_balance"])
                for row in csv.DictReader(io.StringIO(api.get(f"/reports/{r3}/export.csv").text))
            },
        }
        if who == "a":
            assert final["R1"]["carry_forward_bonus_amount"] == 400   # the PDF really was attached
    assert out["a"] == out["b"]
    # the scenario really exercised the existing features (otherwise "identical" would prove nothing)
    every = [row for wk in ("w1", "w2", "w3") for row in out["a"][wk].values()]
    assert any(row["referral_adjustment"] not in (0, None) for row in every), "no referral bonus in the scenario"
    assert any((row["carry_forward_balance"] or 0) < 0 for row in every), "no Win/Loss carry-forward in the scenario"
    assert any((row["previous_balance"] or 0) < 0 for row in every), "no Previous Balance in the scenario"
    assert any((row["payable_bonus"] or 0) > 0 for row in every)


def test_importing_never_touches_report_status_or_calculation_tables(a, week, fake_db):
    rid, _ = week
    snapshot = {
        t: [dict(r) for r in fake_db.tables.get(t, [])]
        for t in ("bonus_results", "calculation_history", "referral_entries", "lr_bonus_ledger", "lr_bonus_history", "users")
    }
    status_before = a.get(f"/reports/{rid}").json()
    confirm_cf(a, rid, build_surplus_pdf([("U100", 200), ("U200", 5)]))
    confirm_cf(a, rid, build_surplus_pdf([("U100", 201)]), "v2.pdf", replace="true", replace_reason="fix")
    for table, rows in snapshot.items():
        assert fake_db.tables.get(table, []) == rows, f"{table} was modified by a Carry Forward import"
    status_after = a.get(f"/reports/{rid}").json()
    for key in ("status", "total_payable", "payable_user_count", "user_count", "calculated_at", "period_start", "period_end"):
        assert status_after[key] == status_before[key]


def test_the_bonus_engine_has_no_knowledge_of_carry_forward_bonus():
    """Structural guard: the calculation engine must never read the imported value."""
    base = os.path.join(os.path.dirname(os.path.dirname(__file__)), "app", "services")
    engine_files = ["bonus_calculator.py", "bonus_service.py", "referral_service.py", "lr_service.py", "corrections_service.py"]
    forbidden = re.compile(r"carry_forward_service|carry_forward_bonus|carry_forward_entries|carry_forward_imports|surplus_extractor")
    for name in engine_files:
        text = open(os.path.join(base, name)).read()
        assert not forbidden.search(text), f"{name} must not reference the Carry Forward Bonus import"


def test_carry_forward_service_never_writes_to_calculation_tables():
    base = os.path.join(os.path.dirname(os.path.dirname(__file__)), "app", "services")
    text = open(os.path.join(base, "carry_forward_service.py")).read()
    tables = set(re.findall(r'db\.table\("([a-z_]+)"\)', text))
    assert tables <= {"carry_forward_imports", "carry_forward_entries"}, tables


# --- 11. the real SURPLUS.pdf through the API --------------------------------------------------------------------


@needs_real_pdf
def test_real_pdf_through_the_api_matches_only_exact_usernames(a):
    """The real file is full of look-alike usernames (938MARUTHI / 938MARUTHI4777, 882MANANN777 /
    882MANANN77, 732AKARSHAM / 732AKARSHA ...). A weekly report that lists only SOME of them must get
    a value for exactly those and for no look-alike."""
    pdf = open(REAL_PDF, "rb").read()
    rid, _ = a.run_week(
        [("01REVANTHSM999", -1000), ("27CHETHAN999", -2000), ("03SACHIN777", -500), ("938MARUTHI", -100),
         ("882MANANN77", -300), ("732AKARSHAM", 0), ("NOT_IN_PDF_123", -50)],
        "main.pdf",
    )
    pv = upload_cf(a, rid, pdf, "SURPLUS.pdf", path="carry-forward/preview").json()
    assert pv["pages_processed"] == 12 and pv["total_rows"] == 349
    assert pv["parse_error_count"] == 0 and pv["invalid_amount_count"] == 0 and pv["duplicate_count"] == 0
    assert pv["matched_count"] == 6 and pv["unmatched_count"] == 343
    matched = {r["username"]: r["amount"] for r in pv["rows"] if r["status"] == "matched"}
    assert matched == {
        "01REVANTHSM999": 4118, "27CHETHAN999": 165461, "03SACHIN777": 0,   # explicit zero
        "938MARUTHI": 0, "882MANANN77": 0, "732AKARSHAM": 0,
    }
    near = {r["username"]: r["status"] for r in pv["rows"] if r["username"] in {"938MARUTHI4777", "882MANANN777", "732AKARSHA"}}
    assert near == {"938MARUTHI4777": "unmatched", "882MANANN777": "unmatched", "732AKARSHA": "unmatched"}
    assert pv["users_without_entry"] == ["NOT_IN_PDF_123"]

    done = confirm_cf(a, rid, pdf, "SURPLUS.pdf", expected_file_hash=pv["file_hash"])
    assert done.status_code == 201, done.text
    assert done.json()["imported"]["pages_processed"] == 12 and done.json()["imported"]["skipped_count"] == 343
    res = a.results(rid)
    assert res["27CHETHAN999"]["carry_forward_bonus_amount"] == 165461
    assert res["03SACHIN777"]["carry_forward_bonus_amount"] == 0
    assert res["NOT_IN_PDF_123"]["carry_forward_bonus_amount"] is None
    assert res["NOT_IN_PDF_123"]["carry_forward_bonus_status"] == "not_in_pdf"
    # and the payable figures are exactly what the 3% rule gives, with a 165,461 surplus attached
    assert res["27CHETHAN999"]["payable_bonus"] == 60 and res["01REVANTHSM999"]["payable_bonus"] == 30
