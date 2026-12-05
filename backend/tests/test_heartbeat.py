"""The Supabase keep-alive heartbeat: read-only, quiet, correct exit codes."""

import re

import pytest

from app.core.config import get_settings
from app.jobs import heartbeat

SECRET = "super-secret-service-role-key"
URL = "https://example-project.supabase.co"


class _Query:
    def __init__(self, calls, fail):
        self.calls, self.fail = calls, fail

    def select(self, cols):
        self.calls.append(("select", cols))
        return self

    def limit(self, n):
        self.calls.append(("limit", n))
        return self

    def execute(self):
        self.calls.append(("execute",))
        if self.fail:
            raise ConnectionError(f"boom talking to {URL} with {SECRET}")
        return object()

    # Any write method would be a bug in the heartbeat.
    def insert(self, *a, **k):
        raise AssertionError("heartbeat must not write")

    update = upsert = delete = insert


class _Closable:
    def __init__(self):
        self.closed = False

    def close(self):
        self.closed = True


class _FakeClient:
    def __init__(self, fail=False):
        self.calls, self.fail = [], fail
        self.postgrest = type("P", (), {"session": _Closable()})()
        self.auth = _Closable()
        self.tables = []

    def table(self, name):
        self.tables.append(name)
        return _Query(self.calls, self.fail)

    def closed(self):
        return self.postgrest.session.closed and self.auth.closed


@pytest.fixture(autouse=True)
def _env(monkeypatch):
    monkeypatch.setenv("SUPABASE_URL", URL)
    monkeypatch.setenv("SUPABASE_KEY", SECRET)
    get_settings.cache_clear()
    yield
    get_settings.cache_clear()


def test_success_is_read_only_logged_and_closed(capsys):
    fake = _FakeClient()
    assert heartbeat.run_heartbeat(lambda url, key: fake) == 0
    assert fake.tables == ["users"]
    assert fake.calls == [("select", "id"), ("limit", 1), ("execute",)]
    assert fake.closed()
    out = capsys.readouterr().out.strip()
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ heartbeat SUCCESS", out)


def test_failure_exits_1_closes_and_leaks_nothing(capsys):
    fake = _FakeClient(fail=True)
    assert heartbeat.run_heartbeat(lambda url, key: fake) == 1
    assert fake.closed()
    out = capsys.readouterr().out
    assert "heartbeat FAILURE (ConnectionError)" in out
    assert SECRET not in out and URL not in out


def test_client_creation_failure_is_a_clean_failure(capsys):
    def boom(url, key):
        raise ValueError(f"bad key {SECRET}")

    assert heartbeat.run_heartbeat(boom) == 1
    out = capsys.readouterr().out
    assert "FAILURE (ValueError)" in out and SECRET not in out


def test_missing_config_fails_without_connecting(monkeypatch, capsys):
    monkeypatch.setenv("SUPABASE_URL", "")
    monkeypatch.setenv("SUPABASE_KEY", "")
    get_settings.cache_clear()

    def never(url, key):
        raise AssertionError("must not connect without config")

    assert heartbeat.run_heartbeat(never) == 1
    assert "heartbeat FAILURE" in capsys.readouterr().out


def test_close_errors_are_swallowed():
    class Bad:
        def close(self):
            raise RuntimeError("x")

    fake = _FakeClient()
    fake.postgrest.session, fake.auth = Bad(), Bad()
    assert heartbeat.run_heartbeat(lambda url, key: fake) == 0
