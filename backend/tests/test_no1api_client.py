"""The No1API HTTP call, against a mocked transport (nothing leaves the machine)."""

import json

import httpx
import pytest

from app.core.config import get_settings
from app.services import no1api_client as c


@pytest.fixture(autouse=True)
def configured(monkeypatch):
    s = get_settings()
    monkeypatch.setattr(s, "NO1API_BASE_URL", "https://crm1.example.test//api/meta")
    monkeypatch.setattr(s, "NO1API_API_KEY", "secret-token")
    monkeypatch.setattr(s, "NO1API_API_VERSION", "v19.0")
    monkeypatch.setattr(s, "NO1API_PHONE_NUMBER_ID", "12345")


def mock(monkeypatch, handler):
    calls = []

    def post(url, json=None, headers=None, timeout=None):
        calls.append((url, json, headers))
        return handler()

    monkeypatch.setattr(c.httpx, "post", post)
    return calls


def resp(status, payload):
    return httpx.Response(status, json=payload)


REAL_QUEUED = {"messaging_channel": "whatsapp", "message": {"queue_id": "q-123", "message_status": "queued"}}


def test_the_real_no1api_queued_answer_is_queued_not_sent(monkeypatch):
    mock(monkeypatch, lambda: resp(200, REAL_QUEUED))
    out = c.send_text("919876543210", "x")
    assert out.status == "queued" and out.provider_message_id == "q-123" and out.provider_status == "queued"


def test_an_unhandled_message_status_is_unknown_not_success(monkeypatch):
    payload = {"message": {"queue_id": "q-1", "message_status": "weird"}}
    mock(monkeypatch, lambda: resp(200, payload))
    with pytest.raises(c.ProviderOutcomeUnknown, match="unhandled message_status"):
        c.send_text("919876543210", "x")


def test_token_is_read_from_whatsapp_api_key_first(monkeypatch):
    s = get_settings()
    monkeypatch.setattr(s, "WHATSAPP_API_KEY", "newer-token")
    calls = mock(monkeypatch, lambda: resp(200, REAL_QUEUED))
    c.send_text("919876543210", "x")
    assert calls[0][2] == {"Authorization": "Bearer newer-token"}
    assert s.no1api_token_source == "WHATSAPP_API_KEY"
    monkeypatch.setattr(s, "WHATSAPP_API_KEY", "")
    assert s.no1api_token_source == "NO1API_API_KEY"


def test_request_shape_and_success(monkeypatch):
    calls = mock(monkeypatch, lambda: resp(200, {"messages": [{"id": "wamid.1"}]}))
    out = c.send_text("+91 98765-43210", "hello")
    url, body, headers = calls[0]
    assert url == "https://crm1.example.test/api/meta/v19.0/12345/messages"  # '//' collapsed
    assert headers == {"Authorization": "Bearer secret-token"}
    assert body["to"] == "919876543210" and body["type"] == "text" and body["text"]["body"] == "hello"
    assert body["messaging_product"] == "whatsapp"
    assert out.provider_message_id == "wamid.1" and out.status == "queued"  # an id is not delivery


def test_rejection_is_failed_and_never_leaks_token(monkeypatch):
    mock(monkeypatch, lambda: resp(400, {"error": {"message": "bad param", "code": 100}}))
    with pytest.raises(c.ProviderSendError) as e:
        c.send_text("919876543210", "x")
    assert "bad param" in str(e.value) and "secret-token" not in str(e.value)


def test_outside_24h_window_has_a_clear_message(monkeypatch):
    mock(monkeypatch, lambda: resp(400, {"error": {"message": "x", "code": 131047}}))
    with pytest.raises(c.ProviderSendError, match="24 hours"):
        c.send_text("919876543210", "x")


def test_bad_credentials(monkeypatch):
    mock(monkeypatch, lambda: resp(401, {"error": {"message": "Invalid OAuth", "code": 190}}))
    with pytest.raises(c.ProviderSendError, match="token"):
        c.send_text("919876543210", "x")


@pytest.mark.parametrize("handler", [
    lambda: resp(500, {}),
    lambda: resp(200, {}),  # accepted-looking but no message id: not proven
    lambda: resp(200, {"messages": []}),
])
def test_unproven_outcomes_are_unknown(monkeypatch, handler):
    mock(monkeypatch, handler)
    with pytest.raises(c.ProviderOutcomeUnknown):
        c.send_text("919876543210", "x")


def test_unknown_outcome_says_what_the_provider_answered_without_the_token(monkeypatch):
    mock(monkeypatch, lambda: resp(200, {"status": "ok", "echo": "secret-token"}))
    with pytest.raises(c.ProviderOutcomeUnknown) as e:
        c.send_text("919876543210", "x")
    text = str(e.value)
    assert "HTTP 200" in text and '"status"' in text and "no queue id or message id" in text
    assert "secret-token" not in text and "[redacted]" in text


def test_timeout_is_unknown_but_connect_error_is_failed(monkeypatch):
    def timeout():
        raise httpx.ReadTimeout("t")

    mock(monkeypatch, timeout)
    with pytest.raises(c.ProviderOutcomeUnknown):
        c.send_text("919876543210", "x")

    def refused():
        raise httpx.ConnectError("no")

    mock(monkeypatch, refused)
    with pytest.raises(c.ProviderSendError, match="Nothing was sent"):
        c.send_text("919876543210", "x")


def test_unavailable_without_settings(monkeypatch):
    monkeypatch.setattr(get_settings(), "NO1API_PHONE_NUMBER_ID", "")
    assert c.is_available() is False
    with pytest.raises(c.ProviderNotConfigured):
        c.send_text("919876543210", "x")


def test_diagnostic_log_has_status_and_queue_id_but_no_secrets(monkeypatch, caplog):
    import logging

    mock(monkeypatch, lambda: resp(200, REAL_QUEUED))
    with caplog.at_level(logging.INFO, logger="numberspeaks"):
        c.send_text("919876543210", "private message text")
    text = caplog.text
    assert "http=200" in text and "message_status=queued" in text and "queue_id=q-123" in text
    for secret in ("secret-token", "919876543210", "private message text", "Bearer"):
        assert secret not in text


def test_a_document_is_uploaded_then_sent_by_id_and_an_upload_failure_sends_nothing(monkeypatch):
    """The Cloud API shape for a PDF. Not verified against No1API itself (see send_document)."""
    from app.core.config import get_settings

    s = get_settings()
    for name, value in [("NO1API_BASE_URL", "https://x.test/api/meta"), ("NO1API_API_KEY", "k"),
                        ("NO1API_PHONE_NUMBER_ID", "77"), ("NO1API_API_VERSION", "v19.0")]:
        monkeypatch.setattr(s, name, value)
    calls, upload = [], {"status": 200, "body": {"id": "media-1"}}

    def post(url, **kw):
        calls.append((url, kw))
        if url.endswith("/media"):
            return httpx.Response(upload["status"], json=upload["body"])
        return httpx.Response(200, json={"message": {"queue_id": "q1", "message_status": "queued"}})

    monkeypatch.setattr(c.httpx, "post", post)
    out = c.send_document("919000000001", b"%PDF-1.4", "r.pdf", "hello")
    assert out.status == "queued" and calls[0][0].endswith("/v19.0/77/media")
    assert calls[1][1]["json"]["document"] == {"id": "media-1", "filename": "r.pdf", "caption": "hello"}

    calls.clear()
    upload.update(status=404, body={})
    with pytest.raises(c.ProviderSendError, match="nothing was sent"):
        c.send_document("919000000001", b"%PDF-1.4", "r.pdf", "hello")
    assert len(calls) == 1
