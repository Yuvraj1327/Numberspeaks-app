"""
Report ARCHIVE (hide from the Reports list) and the RM ledger start date.

The point of archiving is that the client can make weeks disappear from the Reports list WITHOUT breaking the
financial chain: the report, its calculations, its carry-forward links and its RM snapshots all stay, and every
later calculation (weekly difference, Smart Date Correction, RM running ledger) keeps reading them.

The "production shape" tests replay the real situation: six calculated weeks (the first three = PDF 13, 14, 15),
the first two archived, the master SURPLUS imported with the ledger starting at the fourth week (PDF 17). The same
weeks run for a second admin who archives nothing and has no RM data, as the control: every bonus figure, Final
Payable and carry-forward must be identical.
"""

from datetime import timedelta

import pytest

from tests.test_date_correction import W, apply, preview
from tests.test_report_period import wk
from tests.test_rm_surplus import figures, ledger, master_import, snap, weekly

WEEKS = [
    [("U1", -2000), ("U2", 8000), ("U3", -1000)],
    [("U1", -9000), ("U2", 9000), ("U3", -1500)],
    [("U1", -9500), ("U2", 3000), ("U3", 500)],
    [("U1", -12000), ("U2", 2500), ("U3", -300)],
    [("U1", -12500), ("U2", 1000), ("U3", -300)],
    [("U1", -14000), ("U2", 4000), ("U3", 900)],
]
FIG = ("payable_bonus", "final_balance", "carry_forward_balance", "previous_balance", "total_bonus", "own_lb",
       "total_rb", "bonus_basis", "weekly_change")
CHAIN_TABLES = ("bonus_results", "calculation_history", "referral_entries", "lr_bonus_ledger", "lr_bonus_history",
                "carry_forward_imports", "carry_forward_entries", "user_table_selections", "rm_weekly_surplus")


def run(api, count=6):
    return [weekly(api, WEEKS[i], wk(W[i])) for i in range(count)]


def listed(api, **params):
    r = api.get("/reports", params=params)
    assert r.status_code == 200, r.text
    return {x["report_id"]: x for x in r.json()}


def payables(api, rids):
    return [{n: {k: r.get(k) for k in FIG} for n, r in api.results(rid).items()} for rid in rids]


# --- the archive flag --------------------------------------------------------------------------------------------


def test_archiving_hides_a_report_from_the_list_and_restoring_shows_it_again(a, fake_db):
    rids = run(a, 3)
    assert set(listed(a)) == set(rids)
    r = a.post(f"/reports/{rids[0]}/archive", json={"reason": "Client asked to hide the old weeks"})
    assert r.status_code == 200, r.text
    assert r.json()["archived"] is True and r.json()["archive_reason"] == "Client asked to hide the old weeks"
    assert set(listed(a)) == set(rids[1:])  # hidden by default
    everything = listed(a, include_archived="true")
    assert set(everything) == set(rids) and everything[rids[0]]["archived"] is True
    assert a.get(f"/reports/{rids[0]}").json()["archived"] is True  # still reachable by id (history, PDF, results)
    assert a.post(f"/reports/{rids[0]}/unarchive").status_code == 200
    assert set(listed(a)) == set(rids) and listed(a)[rids[0]]["archived"] is False
    events = [e["event"] for e in fake_db.tables["rm_audit_log"]]
    assert "report_archived" in events and "report_unarchived" in events


def test_archiving_and_restoring_are_idempotent_and_audited_with_admin_time_and_reason(a, fake_db):
    rid = run(a, 1)[0]

    def events(kind):
        return [e for e in fake_db.tables["rm_audit_log"] if e["event"] == kind and e["report_id"] == rid]

    first = a.post(f"/reports/{rid}/archive", json={"reason": "Client asked to hide it"}).json()
    again = a.post(f"/reports/{rid}/archive", json={"reason": "A different reason, ignored"}).json()
    assert again["archived_at"] == first["archived_at"] and again["archive_reason"] == "Client asked to hide it"
    assert len(events("report_archived")) == 1  # the repeat wrote no second history entry
    entry = events("report_archived")[0]
    assert entry["owner_id"] == a.user_id and entry["created_at"] and entry["created_timezone"] == "Asia/Kolkata"
    assert entry["details"]["admin_id"] == a.user_id and entry["details"]["reason"] == "Client asked to hide it"
    assert entry["details"]["period_start"] == wk(W[0])["period_start"]

    assert a.post(f"/reports/{rid}/unarchive").status_code == 200
    assert a.post(f"/reports/{rid}/unarchive").status_code == 200  # restoring a visible report changes nothing
    assert len(events("report_unarchived")) == 1
    assert events("report_unarchived")[0]["details"]["previous_reason"] == "Client asked to hide it"
    # archive again after a restore is a new, separately audited decision
    a.post(f"/reports/{rid}/archive", json={"reason": "Hidden again"})
    assert len(events("report_archived")) == 2


def test_a_reason_is_required_and_other_admins_cannot_archive(a, b):
    rid = run(a, 1)[0]
    assert a.post(f"/reports/{rid}/archive", json={}).status_code == 422
    assert a.post(f"/reports/{rid}/archive", json={"reason": " x "}).status_code == 422
    assert b.post(f"/reports/{rid}/archive", json={"reason": "not mine to hide"}).status_code == 404
    assert b.post(f"/reports/{rid}/unarchive").status_code == 404
    assert listed(a)[rid]["archived"] is False


def test_archiving_changes_the_two_flag_columns_and_nothing_else(a, fake_db):
    rids = run(a, 3)
    assert master_import(a, [("U1", 549), ("U2", 100), ("U3", 0)]).status_code == 201
    before_tables = snap(fake_db, CHAIN_TABLES)
    before_report = dict(next(r for r in fake_db.tables["reports"] if r["id"] == rids[0]))
    assert a.post(f"/reports/{rids[0]}/archive", json={"reason": "Hide the first week"}).status_code == 200
    assert snap(fake_db, CHAIN_TABLES) == before_tables
    after_report = next(r for r in fake_db.tables["reports"] if r["id"] == rids[0])
    changed = {k for k in set(before_report) | set(after_report) if before_report.get(k) != after_report.get(k)}
    assert changed == {"archived_at", "archived_reason"}
    assert not [r for r in fake_db.tables["rm_audit_log"] if r["event"] == "report_archived" and r["report_id"] != rids[0]]


def test_an_archived_report_is_still_protected_and_still_counts_as_its_period(a):
    rids = run(a, 3)
    assert a.post(f"/reports/{rids[0]}/archive", json={"reason": "Hide the first week"}).status_code == 200
    assert a.post(f"/reports/{rids[1]}/archive", json={"reason": "Hide the second week"}).status_code == 200
    # the delete guard still sees the newer calculated weeks: the carry-forward chain is intact
    assert a.delete(f"/reports/{rids[0]}").status_code == 409
    assert a.delete(f"/reports/{rids[1]}").status_code == 409
    # uploading that week again is still a duplicate of the hidden one, never a second copy
    again = a.upload(WEEKS[0], "again.pdf", period=wk(W[0]))
    assert again.status_code != 200 and "already" in again.text.lower()


# --- the production-shaped scenario ------------------------------------------------------------------------------------


def production_shape(a, b):
    ids_a, ids_b = run(a), run(b)
    before = payables(a, ids_a)
    assert a.post(f"/reports/{ids_a[0]}/archive", json={"reason": "Reset requested by the client"}).status_code == 200
    assert a.post(f"/reports/{ids_a[1]}/archive", json={"reason": "Reset requested by the client"}).status_code == 200
    # master = opening surplus through the week before PDF 17; the ledger starts at PDF 17
    assert master_import(a, [("U1", 549), ("U2", 100), ("U3", 0)], starts_on=W[3].isoformat()).status_code == 201
    return ids_a, ids_b, before


def test_the_ledger_starts_at_the_chosen_week_with_the_master_as_its_opening(a, b):
    ids_a, ids_b, _ = production_shape(a, b)
    for rid in ids_a[:3]:  # the archived weeks and the one after them: kept, no opening/closing made up
        assert {r["status"] for r in ledger(a, rid).values()} == {"before_start"}
        assert all(r["opening_surplus"] is None and r["closing_surplus"] is None for r in ledger(a, rid).values())
    first = ledger(a, ids_a[3])
    assert {n: r["opening_surplus"] for n, r in first.items()} == {"U1": 549, "U2": 100, "U3": 0}
    assert {r["opening_source"] for r in first.values()} == {"master"}
    for name, row in first.items():  # Closing = Opening + MAX(Default - Actual, 0), the unchanged formula
        assert row["closing_surplus"] == row["opening_surplus"] + max(row["default_bonus"] - abs(row["actual_bonus"]), 0)
    for prev, cur in zip(ids_a[3:], ids_a[4:]):  # every later week opens at the previous closing
        for name, row in ledger(a, cur).items():
            assert row["opening_surplus"] == ledger(a, prev)[name]["closing_surplus"] and row["opening_source"] == "previous_week"
    assert a.get("/rm-surplus/master").json()["unresolved"] == []  # nobody is waiting for a master value


def test_all_bonus_figures_and_payables_are_identical_to_an_admin_who_changed_nothing(a, b):
    ids_a, ids_b, before = production_shape(a, b)
    assert payables(a, ids_a) == before == payables(b, ids_b)
    assert [figures(a, r) for r in ids_a] == [figures(b, r) for r in ids_b]
    for ra, rb in zip(ids_a, ids_b):
        assert a.get(f"/reports/{ra}").json()["total_payable"] == b.get(f"/reports/{rb}").json()["total_payable"]
    # the hidden weeks keep their original carry-forward relationships
    assert {n: r["bonus_basis"] for n, r in a.results(ids_a[1]).items()} == {n: r["bonus_basis"] for n, r in b.results(ids_b[1]).items()}


def test_the_next_weekly_calculation_after_the_change_is_correct_and_continues_the_ledger(a, b):
    ids_a, ids_b, _ = production_shape(a, b)
    extra = {"period_start": (W[5] + timedelta(days=7)).isoformat(), "period_end": (W[5] + timedelta(days=13)).isoformat()}
    rows = [("U1", -15000), ("U2", 5000), ("U3", 400)]
    new_a, _ = a.run_week(rows, "next.pdf", period=extra)
    new_b, _ = b.run_week(rows, "next.pdf", period=extra)
    assert payables(a, [new_a]) == payables(b, [new_b])  # weekly difference still reads the archived chain
    for name, row in ledger(a, new_a).items():
        assert row["opening_surplus"] == ledger(a, ids_a[5])[name]["closing_surplus"]


def test_smart_date_correction_still_works_with_archived_weeks_and_the_ledger_start(a, b):
    ids_a, ids_b, _ = production_shape(a, b)
    old_ledger = {r: ledger(a, r) for r in ids_a}
    start = W[5].isoformat()  # PDF 18 moves one week later (after PDF 19), exactly the same on the control admin
    pa, pb = preview(a, ids_a[4], (W[5] + timedelta(days=7)).isoformat()), preview(b, ids_b[4], (W[5] + timedelta(days=7)).isoformat())
    assert pa["preview_token"] and {c["report_id"] for c in pa["rm_surplus_changes"]} <= set(ids_a[4:])
    assert apply(a, ids_a[4], (W[5] + timedelta(days=7)).isoformat(), token=pa["preview_token"]).status_code == 200
    assert apply(b, ids_b[4], (W[5] + timedelta(days=7)).isoformat(), token=pb["preview_token"]).status_code == 200
    assert payables(a, ids_a) == payables(b, ids_b)  # the normal recalculation gives the control's numbers
    for rid in ids_a[:4]:  # weeks before the corrected one: untouched, including the before-start ones
        assert ledger(a, rid) == old_ledger[rid]
    order = [ids_a[3], ids_a[5], ids_a[4]]  # the new chronological order from the start week on
    for prev, cur in zip(order, order[1:]):
        for name, row in ledger(a, cur).items():
            assert row["opening_surplus"] == ledger(a, prev)[name]["closing_surplus"], name
    flags = listed(a, include_archived="true")
    assert flags[ids_a[0]]["archived"] and flags[ids_a[1]]["archived"] and not flags[ids_a[2]]["archived"]


def test_moving_the_ledger_start_back_and_forth_only_changes_ledger_rows(a, b, fake_db):
    ids_a, ids_b, before = production_shape(a, b)
    bonus_tables = ("bonus_results", "calculation_history", "lr_bonus_ledger", "lr_bonus_history", "referral_entries")
    frozen = snap(fake_db, bonus_tables)
    assert a.put("/rm-surplus/master/start", json={"starts_on": W[2].isoformat()}).status_code == 200
    assert ledger(a, ids_a[2])["U1"]["opening_surplus"] == 549  # PDF 15 is now the first ledger week
    assert a.put("/rm-surplus/master/start", json={"starts_on": W[3].isoformat()}).status_code == 200
    assert ledger(a, ids_a[2])["U1"]["status"] == "before_start"
    assert snap(fake_db, bonus_tables) == frozen and payables(a, ids_a) == before


# --- the read-only preview script ---------------------------------------------------------------------------------------


def test_the_start_preview_script_shows_the_chain_and_writes_nothing(a, fake_db, monkeypatch, tmp_path, capsys):
    from scripts import rm_start_preview
    from tests.test_carry_forward import build_surplus_pdf

    ids = run(a)
    master = tmp_path / "SURPLUS.pdf"
    master.write_bytes(build_surplus_pdf([("U1", 549), ("U2", 100), ("U3", 0)]))
    monkeypatch.setattr(rm_start_preview, "get_supabase", lambda: fake_db)
    every_table = {t: [dict(r) for r in rows] for t, rows in fake_db.tables.items()}

    assert rm_start_preview.main(["--master-pdf", str(master), "--starts-on", W[3].isoformat()]) == 0
    out = capsys.readouterr().out
    assert "Rs 649" in out  # the master total: 549 + 100 + 0
    assert out.count("before the start") == 3  # three weeks kept untouched
    assert out.count("opening == previous closing for every user that has both: YES") == 2
    assert "opening from {'master': 3}" in out and "Nothing was written." in out
    assert {t: [dict(r) for r in rows] for t, rows in fake_db.tables.items()} == every_table  # not one row changed
    assert ledger(a, ids[3])["U1"]["status"] in ("needs_master", "blocked")  # and the real ledger is still waiting for the import


# --- the production archive script: preview / execute / verify -------------------------------------------------------------


@pytest.fixture()
def archive_cli(a, fake_db, monkeypatch, tmp_path):
    from scripts import archive_reports

    monkeypatch.setattr(archive_reports, "get_supabase", lambda: fake_db)
    monkeypatch.setattr(archive_reports, "BACKUPS", tmp_path)
    monkeypatch.setattr(archive_reports, "DEFAULT_TARGETS", f"{wk(W[0])['period_start']}:{wk(W[0])['period_end']},"
                                                           f"{wk(W[1])['period_start']}:{wk(W[1])['period_end']}")

    def call(*argv):
        return archive_reports.main(["--targets", archive_reports.DEFAULT_TARGETS, *argv])

    return call, tmp_path


def test_the_archive_preview_is_read_only_and_names_the_reports_by_week(a, fake_db, archive_cli, capsys):
    call, tmp = archive_cli
    ids = run(a)
    def content():  # the fake creates an empty table on first read; only rows count
        return {t: [dict(r) for r in rows] for t, rows in fake_db.tables.items() if rows}

    every = content()
    assert call("preview") == 0
    out = capsys.readouterr().out
    assert content() == every  # not one row written
    assert f"{ids[0]}" in out and f"{ids[1]}" in out and out.count("[ARCHIVE]") == 2 and out.count("[keep   ]") == 4
    assert "points at" in out  # the previous_report_id dependencies are listed
    assert "shows 6 now -> 4 after" in out
    assert len(list(tmp.glob("archive_baseline_*.json"))) == 1


def test_execute_archives_only_the_two_weeks_and_every_other_record_is_byte_identical(a, fake_db, archive_cli, capsys):
    call, tmp = archive_cli
    ids = run(a)
    assert master_import(a, [("U1", 549), ("U2", 100), ("U3", 0)], starts_on=W[3].isoformat()).status_code == 201
    before_payables = payables(a, ids)
    call("preview")
    baseline = next(tmp.glob("archive_baseline_*.json"))
    with pytest.raises(SystemExit):  # no confirmation string: refuses
        call("execute", "--baseline", str(baseline), "--reason", "Client request")
    assert not any(r.get("archived_at") for r in fake_db.tables["reports"])
    assert call("execute", "--baseline", str(baseline), "--confirm", "ARCHIVE-2-REPORTS", "--reason", "Client request") == 0
    out = capsys.readouterr().out
    assert "ALL CHECKS PASSED" in out and "FAIL" not in out
    archived = {r["id"] for r in fake_db.tables["reports"] if r.get("archived_at")}
    assert archived == {ids[0], ids[1]}
    assert set(listed(a)) == set(ids[2:]) and set(listed(a, include_archived="true")) == set(ids)
    assert payables(a, ids) == before_payables  # PDF 15, 17 and later keep their calculations
    assert call("verify", "--baseline", str(baseline)) == 0  # verifying again changes nothing
    events = [e for e in fake_db.tables["rm_audit_log"] if e["event"] == "report_archived"]
    assert len(events) == 2 and {e["report_id"] for e in events} == {ids[0], ids[1]}
    # running execute a second time: idempotent, no new history entries
    assert call("execute", "--baseline", str(baseline), "--confirm", "ARCHIVE-2-REPORTS", "--reason", "Client request") == 0
    assert len([e for e in fake_db.tables["rm_audit_log"] if e["event"] == "report_archived"]) == 2
    assert a.post(f"/reports/{ids[0]}/unarchive").status_code == 200  # and both can still be restored


def test_execute_stops_when_the_data_changed_after_the_preview_or_a_week_is_ambiguous(a, fake_db, archive_cli):
    call, tmp = archive_cli
    ids = run(a)
    call("preview")
    baseline = next(tmp.glob("archive_baseline_*.json"))
    fake_db.tables["bonus_results"][0]["payable_bonus"] = 12345  # something moved since the preview
    with pytest.raises(SystemExit) as stop:
        call("execute", "--baseline", str(baseline), "--confirm", "ARCHIVE-2-REPORTS", "--reason", "Client request")
    assert "data changed since the preview" in str(stop.value)
    assert not any(r.get("archived_at") for r in fake_db.tables["reports"])
    from scripts import archive_reports

    with pytest.raises(SystemExit) as stop:  # a week that matches no report is never guessed
        archive_reports.main(["preview", "--targets", "2020-01-06:2020-01-12"])
    assert "expected 1" in str(stop.value)


# --- the guarded master import script ---------------------------------------------------------------------------------


def test_the_master_import_script_checks_imports_once_verifies_and_leaves_bonus_and_legacy_data_alone(a, fake_db, monkeypatch, tmp_path):
    import hashlib

    from scripts import archive_reports, rm_import_master
    from tests.test_carry_forward import build_surplus_pdf

    monkeypatch.setattr(rm_import_master, "get_supabase", lambda: fake_db)
    monkeypatch.setattr(rm_import_master, "BACKUPS", tmp_path)
    monkeypatch.setattr(archive_reports, "BACKUPS", tmp_path)
    ids = run(a)
    pdf = tmp_path / "SURPLUS.pdf"
    pdf.write_bytes(build_surplus_pdf([("U1", 549), ("U2", 100), ("U3", 0)]))
    sha = hashlib.sha256(pdf.read_bytes()).hexdigest()
    legacy = snap(fake_db, ("carry_forward_imports", "carry_forward_entries"))
    base = ["--pdf", str(pdf), "--starts-on", W[3].isoformat(), "--sha256", sha]

    with pytest.raises(SystemExit) as stop:  # a different file than the verified one is never imported
        rm_import_master.main(["--pdf", str(pdf), "--starts-on", W[3].isoformat(), "--sha256", "0" * 64])
    assert "is not the verified" in str(stop.value)
    assert rm_import_master.main(base) == 0  # no --confirm: checks only
    assert a.get("/rm-surplus/master").json()["imported"] is False
    assert rm_import_master.main([*base, "--confirm", "IMPORT-MASTER-ONCE"]) == 0
    assert a.get("/rm-surplus/master").json()["entry_count"] == 3
    assert ledger(a, ids[3])["U1"]["opening_surplus"] == 549 and ledger(a, ids[2])["U1"]["status"] == "before_start"
    assert snap(fake_db, ("carry_forward_imports", "carry_forward_entries")) == legacy  # the legacy records were not touched
    with pytest.raises(SystemExit) as stop:  # never twice
        rm_import_master.main([*base, "--confirm", "IMPORT-MASTER-ONCE"])
    assert "already imported" in str(stop.value)
    assert len(fake_db.tables["rm_master_surplus_imports"]) == 1
    assert "IMPORT master SURPLUS" in (tmp_path / "EXECUTION_LOG.md").read_text()
