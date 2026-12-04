"""
Parser for the "bonus sheet" PDF format: one block per client, laid out as

    SL.NO | CLIENT | P/L    | L.B | BONUS DETAIL
    181   | 996    | -4003  | 120 | LB  120            <- the client and its own L.B
    SL.NO | R.N    | P/L    | R.B | RB  12202          <- referral header; total R.B
    1     | 809    | -95    | 9   | TB  12322          <- referral rows (R.N, P/L, R.B); T.B
    2     | 893    | #####  | 12192                      <- "#####" = the sheet could not show the number
    3..30 |        |        | 0
    TOTAL |        | #####  | 12202

It works on the page TEXT (so it needs a text layer, not a scanned image) and is
deliberately tolerant about how the text layer spells the headers ("T.B", "T B", "TB").

Rules (same spirit as pdf_extractor): never guess. A client whose own P/L cannot be read is
skipped with a warning. Referral P/L that cannot be read stays None. Every printed bonus value
is kept exactly as printed (source_*), and any inconsistency inside the sheet is recorded as a
flag instead of being corrected.
"""

import re
from typing import List, Optional, Tuple

from app.schemas.report import ExtractedRecord, SheetReferralRow

_NUM = r"-?\d[\d,]*(?:\.\d+)?"
_TRAILING = re.compile(rf"\b(LB|RB|TB)\s+({_NUM})\s*$", re.IGNORECASE)


def normalise_line(line: str) -> str:
    """Collapses the spellings of the sheet's column names to LB / RB / TB / RN."""
    text = (line or "").replace(" ", " ").strip()
    text = re.sub(r"\b([LRT])\s*\.?\s*B\b", lambda m: m.group(1).upper() + "B", text, flags=re.IGNORECASE)
    text = re.sub(r"\bR\s*\.?\s*N\b", "RN", text, flags=re.IGNORECASE)
    return re.sub(r"\s+", " ", text)


def parse_sheet_number(token: str) -> Optional[float]:
    """A printed number, or None for '#####' / blanks / anything unreadable."""
    text = (token or "").strip().replace(",", "")
    if re.fullmatch(r"-?\d+(\.\d+)?", text):
        return float(text)
    return None


def looks_like_bonus_sheet(text: str) -> bool:
    """True when the page text has the sheet's CLIENT header and its R.N / R.B header."""
    lines = [normalise_line(ln) for ln in (text or "").splitlines()]
    has_client = any(re.search(r"\bCLIEN", ln, re.IGNORECASE) for ln in lines)
    has_referral_header = any(re.search(r"\bRN\b", ln) and re.search(r"\bRB\b", ln) for ln in lines)
    return has_client and has_referral_header


def _strip_trailing_detail(line: str) -> Tuple[str, dict]:
    """Removes the 'LB n' / 'RB n' / 'TB n' detail cells printed at the end of a line."""
    found: dict = {}
    while True:
        match = _TRAILING.search(line)
        if not match:
            return line.strip(), found
        found.setdefault(match.group(1).upper(), parse_sheet_number(match.group(2)))
        line = line[: match.start()]


def _fmt(value: float) -> str:
    return f"{value:,.2f}".rstrip("0").rstrip(".")


def _parse_block(lines: List[str], page_number: int, warnings: List[str]) -> Optional[ExtractedRecord]:
    """`lines` = the lines after one CLIEN header line, up to the next block."""
    if not lines:
        return None

    # --- client line: SL.NO CLIENT P/L L.B [LB n] -------------------------------------
    client_text, detail = _strip_trailing_detail(lines[0])
    tokens = client_text.split()
    if len(tokens) < 4:
        warnings.append(f"Page {page_number}: bonus sheet skipped — could not read the client line {lines[0]!r}.")
        return None
    client_id = tokens[1].strip()
    pl = parse_sheet_number(tokens[2])
    printed_lb = parse_sheet_number(tokens[3])
    if not client_id:
        warnings.append(f"Page {page_number}: bonus sheet skipped — no client id.")
        return None
    if pl is None:
        warnings.append(
            f"Page {page_number}: client {client_id} skipped — its P/L {tokens[2]!r} could not be read "
            "(the sheet may show '#####'). Fix the column width in the source and export again."
        )
        return None

    flags: List[str] = []
    source_lb = printed_lb
    detail_lb = detail.get("LB")
    if source_lb is None:
        source_lb = detail_lb
    elif detail_lb is not None and detail_lb != source_lb:
        flags.append(f"The sheet shows L.B {_fmt(source_lb)} in the table but {_fmt(detail_lb)} in the bonus detail.")

    # --- the rest: referral header, referral rows, TOTAL, TB ----------------------------
    detail_rb: Optional[float] = None
    detail_tb: Optional[float] = None
    total_line_rb: Optional[float] = None
    rows: List[SheetReferralRow] = []

    for raw in lines[1:]:
        text, found = _strip_trailing_detail(raw)
        if "RB" in found and found["RB"] is not None and detail_rb is None:
            detail_rb = found["RB"]
        if "TB" in found and found["TB"] is not None and detail_tb is None:
            detail_tb = found["TB"]
        if "LB" in found and found["LB"] is not None and detail_lb is None:
            detail_lb = found["LB"]

        parts = text.split()
        if not parts:
            continue
        if parts[0].upper() == "TOTAL":
            numbers = [parse_sheet_number(p) for p in parts[1:]]
            readable = [n for n in numbers if n is not None]
            total_line_rb = readable[-1] if readable else None
            continue
        if re.search(r"\bRN\b", text) and re.search(r"\bRB\b", text):
            continue  # the referral header line
        if not re.fullmatch(r"\d+", parts[0]):
            continue
        rest = parts[1:]
        if len(rest) < 2:
            continue  # an empty slot: only its serial number (and a 0 that was already stripped)
        if len(rest) == 2:
            # "SL R.N R.B" (P/L cell empty) or "SL ##### R.B"
            rn, pl_token, rb_token = rest[0], "", rest[1]
        else:
            rn, pl_token, rb_token = rest[0], rest[1], rest[2]
        if parse_sheet_number(rn) is None and not re.fullmatch(r"[A-Za-z0-9_\-]+", rn):
            continue
        if rn.strip("#") == "":
            continue
        rows.append(
            SheetReferralRow(rn=rn, referred_pl=parse_sheet_number(pl_token), rb=parse_sheet_number(rb_token))
        )

    source_rb = detail_rb if detail_rb is not None else total_line_rb
    if source_rb is None and rows:
        source_rb = float(sum(r.rb or 0 for r in rows))

    # --- consistency checks inside the sheet (flag only, never change a printed value) ---------
    if rows and source_rb is not None:
        shown = sum(r.rb or 0 for r in rows)
        # Each printed line is rounded separately, so the lines may differ from the total by up to
        # a coin each (the sheet totals the exact amounts). Anything bigger is a real discrepancy.
        if abs(shown - source_rb) > max(1, len(rows)):
            flags.append(f"The referral R.B lines add up to {_fmt(shown)} but the sheet's total R.B is {_fmt(source_rb)}.")
    if detail_rb is not None and total_line_rb is not None and detail_rb != total_line_rb:
        flags.append(f"The sheet shows total R.B {_fmt(detail_rb)} in the bonus detail but {_fmt(total_line_rb)} in the TOTAL row.")
    if source_lb is not None and source_rb is not None and detail_tb is not None:
        if abs((source_lb + source_rb) - detail_tb) > 0:
            flags.append(
                f"The sheet's T.B {_fmt(detail_tb)} does not equal its L.B {_fmt(source_lb)} + R.B {_fmt(source_rb)}."
            )

    return ExtractedRecord(
        no=int(tokens[0]) if re.fullmatch(r"\d+", tokens[0]) else None,
        user_name=client_id,
        client_id=client_id,
        casino_pts=0.0,
        sport_pts=0.0,
        third_party_pts=0.0,
        profit_loss=pl,
        source_page=page_number,
        source_own_lb=source_lb,
        source_total_rb=source_rb,
        source_total_bonus=detail_tb,
        referral_rows=rows,
        import_flags=flags,
    )


def parse_bonus_sheet_page(text: str, page_number: int, warnings: List[str]) -> List[ExtractedRecord]:
    """Every client block found in one page's text."""
    lines = [normalise_line(ln) for ln in (text or "").splitlines()]
    lines = [ln for ln in lines if ln]
    starts = [i for i, ln in enumerate(lines) if re.search(r"\bCLIEN", ln, re.IGNORECASE)]
    records: List[ExtractedRecord] = []
    for n, start in enumerate(starts):
        end = starts[n + 1] if n + 1 < len(starts) else len(lines)
        record = _parse_block(lines[start + 1 : end], page_number, warnings)
        if record is not None:
            records.append(record)
    return records
