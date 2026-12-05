"""Runs the client's REAL PDFs when NS_REAL_PDFS is set (skipped otherwise), e.g.

    NS_REAL_PDFS="/p/13.pdf=2026-09-07,/p/14.pdf=2026-09-14,/p/15.pdf=2026-09-21" pytest tests/test_real_pdfs.py
"""

import os

import pytest

from tests.real_pdf_check import run

SPEC = os.environ.get("NS_REAL_PDFS")
pytestmark = pytest.mark.skipif(not SPEC, reason="set NS_REAL_PDFS=path=start,path=start,path=start to run")


@pytest.mark.parametrize("mode", ["baseline", "calculate"])
def test_real_pdfs_05BASU999(mode):
    pairs = [tuple(item.rsplit("=", 1)) for item in SPEC.split(",")]
    out = run(pairs, "05BASU999", mode)
    assert all(e["warnings"] == [] and e["user_rows"] == 1 for e in out["extraction"])
    w13, w14, w15 = (w["row"] for w in out["weeks"])
    assert (w13["current_report_total"], w14["current_report_total"], w15["current_report_total"]) == (-871480.0, -876980.0, -894980.0)
    assert (w14["weekly_change"], w14["personal_adjustment"]) == (-5500.0, 165.0)
    assert (w15["weekly_change"], w15["personal_adjustment"]) == (-18000.0, 540.0)
    assert w13["personal_adjustment"] == (0.0 if mode == "baseline" else 26144.4)
    assert all(w["preview"]["admin_excluded_count"] >= 1 for w in out["weeks"])
