"""Customer reports: preview, wording edits, single and bulk sending, exemptions, privacy and duplicates."""

import io

import pdfplumber
import pytest

from app.services import no1api_client, whatsapp_service
from app.services.no1api_client import ProviderOutcomeUnknown, ProviderSendError, SendOutcome

FINANCIAL_TABLES = ("bonus_results", "rm_weekly_surplus", "user_table_selections", "lr_bonus_ledger",
                    "referral_entries", "rm_week_defaults")


@pytest.fixture()
def provider(monkeypatch):
    state = {"texts": [], "docs": [], "before": lambda n: None,
             "behaviour": lambda n: SendOutcome(provider_message_id="pm-" + n[-4:], status="queued", provider_status="queued")}

    def send_text(number, message):
        state["before"](number)
        state["texts"].append((number, message))
        return state["behaviour"](number)

    def send_document(number, pdf, filename, caption):
        state["docs"].append((number, pdf, filename, caption))
        return state["behaviour"](number)

    monkeypatch.setattr(no1api_client, "is_available", lambda: True)
    monkeypatch.setattr(no1api_client, "send_text", send_text)
    monkeypatch.setattr(no1api_client, "send_document", send_document)
    monkeypatch.setattr(whatsapp_service, "_sleep", lambda s: None)
    return state


@pytest.fixture()
def week(a):
    rid, res = a.run_week([("Amy", -1000), ("Bo", -2000), ("Cy", -3000), ("Di", -4000), ("Ed", 5000)])
    for name, number in [("Amy", "919000000001"), ("Bo", "919000000002"), ("Cy", "919000000003"), ("Ed", "919000000005")]:
        a.patch(f"/users/{res[name]['user_id']}", json={"whatsapp_number": number})
    return rid, {n: r["user_id"] for n, r in res.items()}


def base(rid):
    return f"/reports/{rid}/customer-reports"


def view(api, rid, uid):
    r = api.get(f"{base(rid)}/{uid}")
    assert r.status_code == 200, r.text
    return r.json()


def send(api, rid, uid, channel="text", **extra):
    body = {"channel": channel, "preview_hash": view(api, rid, uid)["preview_hash"], "confirmed": True, **extra}
    return api.post(f"{base(rid)}/{uid}/send", json=body)


def summary(api, rid, ids, channel="text"):
    r = api.post(f"{base(rid)}/bulk-summary", json={"user_ids": ids, "channel": channel})
    assert r.status_code == 200, r.text
    return r.json()


def bulk(api, rid, recipients, channel="text"):
    r = api.post(f"{base(rid)}/bulk", json={"channel": channel, "confirmed": True, "items": [
        {"user_id": x["user_id"], "preview_hash": x["preview_hash"]} for x in recipients]})
    assert r.status_code == 200, r.text
    return api.get(f"{base(rid)}/bulk/{r.json()['batch_id']}").json()


def unlock_bulk(api):
    r = api.post("/whatsapp/test-send", json={"whatsapp_number": "919000099999", "message": "t", "authorized": True})
    assert r.status_code == 200, r.text


def unlock_pdf(api):
    r = api.post("/customer-reports/document-test", json={"whatsapp_number": "919000099999", "authorized": True})
    assert r.json()["status"] == "queued", r.text
    assert api.post("/customer-reports/document-test/confirm").json()["document_unlocked"] is True


def exempt(api, name, kind):
    r = api.post("/rm-exemptions", json={"username": name, "exemption_type": kind})
    assert r.status_code in (200, 201), r.text


def snapshot(fake_db):
    return {t: [dict(r) for r in fake_db.tables.get(t, [])] for t in FINANCIAL_TABLES}


def pdf_text(content):
    with pdfplumber.open(io.BytesIO(content)) as pdf:
        return "\n".join(p.extract_text() or "" for p in pdf.pages)


def test_preview_is_the_customers_own_report_and_sends_nothing(a, week, provider, fake_db):
    rid, ids = week
    amy = view(a, rid, ids["Amy"])
    assert amy["username"] == "Amy" and amy["destination"] == "919000000001" and amy["eligible"]
    figures = {f["key"]: f for f in amy["figures"]}
    stored = a.results(rid)["Amy"]
    assert figures["payable_bonus"]["value"] == f"₹{stored['payable_bonus']:,.2f}"
    assert figures["payable_bonus"]["shown"] and not figures.get("closing_surplus", {"shown": False})["shown"]
    for other in ("Bo", "Cy", "Di", "Ed"):
        assert f"ID: {other}" not in amy["text"]
    assert "ID: Amy" in amy["text"] and "Surplus" not in amy["text"]
    assert provider["texts"] == [] and not fake_db.tables.get("customer_report_sends")

    pdf = a.get(f"{base(rid)}/{ids['Amy']}/pdf")
    assert pdf.status_code == 200 and pdf.headers["cache-control"] == "no-store"
    text = pdf_text(pdf.content)
    assert "Amy" in text and figures["payable_bonus"]["value"] in text
    assert not any(n in text for n in ("Bo\n", "ID: Bo", "Cy", "919000000001"))


def test_editing_changes_wording_only_keeps_the_original_and_is_audited(a, week, provider, fake_db):
    rid, ids = week
    before = view(a, rid, ids["Amy"])
    financial = snapshot(fake_db)
    body = {"title": "Your week", "message": "Dear Amy, thank you.", "note": "See you soon.", "shown_rows": ["payable_bonus"]}
    after = a.put(f"{base(rid)}/{ids['Amy']}", json=body).json()
    assert after["edited"] and after["title"] == "Your week" and after["preview_hash"] != before["preview_hash"]
    assert "Dear Amy, thank you." in after["text"] and "See you soon." in after["text"] and "Personal" not in after["text"]
    assert [f["value"] for f in after["figures"]] == [f["value"] for f in before["figures"]]
    assert snapshot(fake_db) == financial
    draft = fake_db.tables["customer_reports"][0]
    assert draft["original"]["title"] == "Weekly Report" and draft["original"]["message"] == before["message"]
    log = [r for r in fake_db.tables["rm_audit_log"] if r["event"] == "customer_report_edited"]
    assert log[0]["details"]["admin_id"] == a.user_id and log[0]["details"]["changes"]["title"]["new"] == "Your week"
    assert log[0]["created_at"]

    # a figure cannot be sent in, whatever it is called
    for extra in ({"payable_bonus": 9999}, {"figures": []}):
        assert a.put(f"{base(rid)}/{ids['Amy']}", json={**body, **extra}).status_code == 422
    assert a.put(f"{base(rid)}/{ids['Amy']}", json={**body, "shown_rows": ["nope"]}).status_code == 422
    assert a.put(f"{base(rid)}/{ids['Amy']}", json={**body, "message": "  "}).status_code == 422
    assert a.delete(f"{base(rid)}/{ids['Amy']}").json()["preview_hash"] == before["preview_hash"]
    assert snapshot(fake_db) == financial


def test_single_send_goes_to_the_saved_number_and_is_recorded_as_queued(a, week, provider, fake_db):
    rid, ids = week
    financial = snapshot(fake_db)
    shown = view(a, rid, ids["Amy"])
    r = send(a, rid, ids["Amy"])
    assert r.status_code == 200, r.text
    assert provider["texts"] == [("919000000001", shown["text"])]
    record = r.json()
    assert record["status"] == "queued" and record["provider_message_id"] == "pm-0001"
    assert "900000" not in record["destination"]
    assert snapshot(fake_db) == financial
    history = a.get(f"{base(rid)}/history").json()
    assert [h["status"] for h in history] == ["queued"] and history[0]["at"]
    assert fake_db.tables["customer_report_sends"][0]["initiated_by"] == a.user_id
    assert any(x["event"] == "customer_report_send" for x in fake_db.tables["rm_audit_log"])


def test_send_needs_confirmation_a_current_preview_and_no_client_number(a, week, provider):
    rid, ids = week
    url = f"{base(rid)}/{ids['Amy']}/send"
    good = view(a, rid, ids["Amy"])["preview_hash"]
    assert a.post(url, json={"channel": "text", "preview_hash": good, "confirmed": False}).status_code == 422
    assert a.post(url, json={"channel": "text", "preview_hash": good, "confirmed": True,
                             "destination": "911111111111"}).status_code == 422
    a.patch(f"/users/{ids['Amy']}", json={"whatsapp_number": "919000000077"})
    assert a.post(url, json={"channel": "text", "preview_hash": good, "confirmed": True}).status_code == 409
    assert provider["texts"] == []


def test_duplicates_are_refused_and_a_resend_is_deliberate(a, week, provider):
    rid, ids = week
    assert send(a, rid, ids["Amy"]).status_code == 200
    assert send(a, rid, ids["Amy"]).status_code == 409
    again = summary(a, rid, [ids["Amy"]])
    assert again["eligible"] == [] and "already accepted" in again["other"][0]["reason"]
    assert send(a, rid, ids["Amy"], resend=True).status_code == 200
    assert len(provider["texts"]) == 2


def test_a_second_request_while_one_is_in_flight_never_reaches_the_provider(a, week, provider):
    rid, ids = week
    seen = []
    provider["before"] = lambda n: seen.append(send(a, rid, ids["Amy"], resend=True).status_code) if not seen else None
    assert send(a, rid, ids["Amy"]).status_code == 200
    assert seen == [409] and len(provider["texts"]) == 1


def test_failed_can_be_retried_and_unknown_needs_an_acknowledgement(a, week, provider):
    rid, ids = week
    ok = provider["behaviour"]
    provider["behaviour"] = lambda n: (_ for _ in ()).throw(ProviderSendError("Outside the 24 hour window."))
    r = send(a, rid, ids["Amy"]).json()
    assert r["status"] == "failed" and r["error"] == "Outside the 24 hour window."
    provider["behaviour"] = lambda n: (_ for _ in ()).throw(ProviderOutcomeUnknown("No answer."))
    assert send(a, rid, ids["Amy"]).json()["status"] == "unknown"
    provider["behaviour"] = ok
    assert send(a, rid, ids["Amy"]).status_code == 409
    assert send(a, rid, ids["Amy"], acknowledge_unknown=True).json()["status"] == "queued"
    assert [h["status"] for h in a.get(f"{base(rid)}/history").json()] == ["queued", "unknown", "failed"]


def test_exemptions_block_customer_reports_but_bonus_exempt_does_not(a, week, provider):
    rid, ids = week
    hash_before = view(a, rid, ids["Bo"])["preview_hash"]
    exempt(a, "Amy", "bonus")
    exempt(a, "Bo", "customer_report")
    exempt(a, "Cy", "both")
    rows = {r["username"]: r for r in a.get(base(rid)).json()["rows"]}
    assert rows["Amy"]["eligible"] and not rows["Amy"]["exempt"]
    assert rows["Bo"]["exempt"] and rows["Cy"]["exempt"] and not rows["Bo"]["eligible"]
    assert send(a, rid, ids["Amy"]).status_code == 200
    for name in ("Bo", "Cy"):
        assert a.get(f"{base(rid)}/{ids[name]}").status_code == 409
        assert a.get(f"{base(rid)}/{ids[name]}/pdf").status_code == 409
        r = a.post(f"{base(rid)}/{ids[name]}/send", json={"channel": "text", "preview_hash": hash_before, "confirmed": True})
        assert r.status_code == 409
        assert a.post(f"{base(rid)}/{ids[name]}/opened", json={"preview_hash": hash_before}).status_code == 409
    assert [n for n, _ in provider["texts"]] == ["919000000001"]


def test_bulk_summary_explains_everyone_and_each_gets_only_their_own(a, week, provider, fake_db):
    rid, ids = week
    exempt(a, "Cy", "customer_report")
    financial = snapshot(fake_db)
    s = summary(a, rid, [ids[n] for n in ("Amy", "Bo", "Cy", "Di", "Ed")] + [ids["Amy"]])
    assert s["selected"] == 5 and s["period_start"]
    assert [x["username"] for x in s["eligible"]] == ["Amy", "Bo", "Ed"]
    assert [x["username"] for x in s["exempt"]] == ["Cy"]
    assert [x["username"] for x in s["invalid_contact"]] == ["Di"] and "No WhatsApp" in s["invalid_contact"][0]["reason"]
    assert provider["texts"] == [] and not fake_db.tables.get("customer_report_sends")

    refused = a.post(f"{base(rid)}/bulk", json={"channel": "text", "confirmed": True, "items": [
        {"user_id": ids["Amy"], "preview_hash": s["eligible"][0]["preview_hash"]}]})
    assert refused.status_code == 409 and provider["texts"] == []  # test-number gate
    unlock_bulk(a)
    provider["texts"].clear()
    everyone = s["eligible"] + [{"user_id": ids["Cy"], "preview_hash": "x"}, {"user_id": ids["Di"], "preview_hash": "x"}]
    done = bulk(a, rid, everyone)
    assert (done["status"], done["total"], done["queued"], done["skipped"], done["pending"]) == ("completed", 5, 3, 2, 0)
    assert [n for n, _ in provider["texts"]] == ["919000000001", "919000000002", "919000000005"]
    for (_, text), name in zip(provider["texts"], ("Amy", "Bo", "Ed")):
        assert f"ID: {name}" in text
        assert not any(f"ID: {o}" in text for o in ("Amy", "Bo", "Cy", "Ed") if o != name)
    assert {p["username"] for p in done["problems"]} == {"Cy", "Di"}
    statuses = sorted(h["status"] for h in a.get(f"{base(rid)}/history").json())
    assert statuses == ["queued", "queued", "queued", "skipped", "skipped"]
    assert snapshot(fake_db) == financial


def test_bulk_rechecks_each_customer_immediately_before_sending(a, week, provider):
    rid, ids = week
    unlock_bulk(a)
    provider["texts"].clear()
    s = summary(a, rid, [ids["Amy"], ids["Bo"], ids["Ed"]])

    def while_sending_amy(number):  # exemption and number change after the run started
        if number.endswith("0001"):
            exempt(a, "Bo", "both")
            a.patch(f"/users/{ids['Ed']}", json={"whatsapp_number": "919000000088"})

    provider["before"] = while_sending_amy
    done = bulk(a, rid, s["eligible"])
    assert [n for n, _ in provider["texts"]] == ["919000000001"]
    assert done["queued"] == 1 and done["skipped"] == 2 and done["pending"] == 0
    assert any("Exempt" in p["reason"] for p in done["problems"])


def test_a_partial_failure_keeps_successes_and_only_the_failed_are_retried(a, week, provider):
    rid, ids = week
    unlock_bulk(a)
    provider["texts"].clear()
    ok = provider["behaviour"]
    provider["behaviour"] = lambda n: ok(n) if not n.endswith("0002") else (_ for _ in ()).throw(ProviderSendError("No."))
    chosen = [ids["Amy"], ids["Bo"]]
    done = bulk(a, rid, summary(a, rid, chosen)["eligible"])
    assert (done["queued"], done["failed"]) == (1, 1)
    provider["behaviour"] = ok
    retry = summary(a, rid, chosen)
    assert [x["username"] for x in retry["eligible"]] == ["Bo"]
    bulk(a, rid, retry["eligible"])
    assert [n[-4:] for n, _ in provider["texts"]] == ["0001", "0002", "0002"]
    rows = {r["username"]: r["status"] for r in a.get(base(rid)).json()["rows"]}
    assert rows["Amy"] == "queued" and rows["Bo"] == "queued"


def test_pdf_sending_is_locked_until_a_test_pdf_is_confirmed_then_each_gets_their_own(a, week, provider):
    rid, ids = week
    assert send(a, rid, ids["Amy"], "document").status_code == 409
    assert a.post("/customer-reports/document-test/confirm").status_code == 409
    r = a.post("/customer-reports/document-test", json={"whatsapp_number": "919000099999", "authorized": False})
    assert r.status_code == 422 and provider["docs"] == []
    unlock_pdf(a)
    unlock_bulk(a)
    provider["docs"].clear()
    bulk(a, rid, summary(a, rid, [ids["Amy"], ids["Bo"]], "document")["eligible"], "document")
    assert [(d[0][-4:], d[2].split("-")[1]) for d in provider["docs"]] == [("0001", "Amy"), ("0002", "Bo")]
    amy, bo = (pdf_text(d[1]) for d in provider["docs"])
    assert "Amy" in amy and "ID: Bo" not in amy and "ID: Bo" in bo and "Amy" not in bo


def test_manual_sharing_is_only_recorded_as_opened(a, week, provider):
    rid, ids = week
    r = a.post(f"{base(rid)}/{ids['Amy']}/opened", json={"preview_hash": view(a, rid, ids["Amy"])["preview_hash"]})
    assert r.json()["status"] == "opened" and provider["texts"] == []
    assert send(a, rid, ids["Amy"]).status_code == 200  # opening is not proof of sending, so it blocks nothing


def test_another_admin_sees_nothing_and_cannot_send(a, b, week, provider):
    rid, ids = week
    for r in (b.get(base(rid)), b.get(f"{base(rid)}/{ids['Amy']}"), b.get(f"{base(rid)}/{ids['Amy']}/pdf"),
              b.get(f"{base(rid)}/history"),
              b.post(f"{base(rid)}/{ids['Amy']}/send", json={"channel": "text", "preview_hash": "x", "confirmed": True}),
              b.post(f"{base(rid)}/bulk-summary", json={"user_ids": [ids["Amy"]], "channel": "text"})):
        assert r.status_code == 404, r.text
    other, _ = b.run_week([("Zed", -100)])
    assert b.get(f"{base(other)}/{ids['Amy']}").status_code == 404
    assert provider["texts"] == []
    assert a.c.get("/api/v1" + base(rid)).status_code == 401


def test_nothing_is_recorded_when_the_provider_is_not_configured(a, week, fake_db):
    rid, ids = week
    assert send(a, rid, ids["Amy"]).status_code == 503
    assert not fake_db.tables.get("customer_report_sends")
