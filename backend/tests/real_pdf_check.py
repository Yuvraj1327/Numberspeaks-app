"""Runs REAL weekly PDFs through the real extractor + API against an in-memory database (never Supabase)."""

import logging
import os
import sys
from typing import Dict, List, Optional, Tuple

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

from datetime import date, timedelta  # noqa: E402

from fastapi import Request  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from app.api.deps import get_current_user, get_db  # noqa: E402
from app.core.auth import CurrentUser  # noqa: E402
from app.main import app  # noqa: E402
from app.services.pdf_extractor import extract_records_from_pdf  # noqa: E402
from tests.fake_supabase import FakeSupabase  # noqa: E402

logging.disable(logging.CRITICAL)  # the app's debug logging would drown the report
ADMIN = "00000000-0000-4000-8000-0000000000ff"


def run(pdfs: List[Tuple[str, str]], user: str, mode: str = "baseline") -> Dict[str, object]:
    """`pdfs` = [(path, period_start 'YYYY-MM-DD'), ...] in any order. Each week is 7 days long.
    Weeks are calculated in DATE order. Returns extraction facts + the user's result per week."""
    db = FakeSupabase()

    def _user(request: Request) -> CurrentUser:
        return CurrentUser(id=ADMIN, email="check@example.com")

    app.dependency_overrides[get_db] = lambda: db
    app.dependency_overrides[get_current_user] = _user
    try:
        client = TestClient(app, raise_server_exceptions=True)
        h = {}
        report_ids: Dict[str, str] = {}
        extraction = []
        for path, start in pdfs:
            raw = open(path, "rb").read()
            ex = extract_records_from_pdf(raw)
            mine = [r for r in ex.records if r.user_name == user]
            extraction.append({
                "file": os.path.basename(path), "pages": ex.pages_processed, "rows": len(ex.records),
                "admin_rows": sum(1 for r in ex.records if (r.level or "").strip().lower() == "admin"),
                "warnings": list(ex.warnings), "user_rows": len(mine),
                "user_profit_loss": mine[0].profit_loss if mine else None,
            })
            s = date.fromisoformat(start)
            up = client.post("/api/v1/reports/upload", headers=h, files={"file": (os.path.basename(path), raw, "application/pdf")},
                             data={"period_start": s.isoformat(), "period_end": (s + timedelta(days=6)).isoformat()})
            assert up.status_code == 200, up.text
            report_ids[start] = up.json()["report_id"]
        weeks = []
        for start in sorted(report_ids):
            rid = report_ids[start]
            assert client.post(f"/api/v1/reports/{rid}/validate", headers=h).status_code == 200
            pre = client.get(f"/api/v1/reports/{rid}/calculation-preview", headers=h).json()
            body = {"first_report_mode": mode} if pre["needs_first_report_choice"] else {}
            c = client.post(f"/api/v1/reports/{rid}/calculate-bonus", headers=h, json=body)
            assert c.status_code == 200, c.text
            res = {r["user_name"]: r for r in client.get(f"/api/v1/reports/{rid}/results", headers=h).json()}
            weeks.append({"period_start": start, "preview": pre, "errors": c.json()["errors"], "row": res.get(user),
                          "admin_rows": [r for r in res.values() if r["calculation_status"] == "excluded"]})
        return {"extraction": extraction, "weeks": weeks}
    finally:
        app.dependency_overrides.clear()
