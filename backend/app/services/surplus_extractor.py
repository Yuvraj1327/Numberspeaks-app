"""
Reader for the "SURPLUS" PDF (Carry Forward Bonus).

The PDF is a two-column list, USERNAME | SURPLUS, whose USERNAME column is so narrow
that long usernames wrap onto two or three lines:

    01REVANT
    HSM999        4118          ->  ("01REVANTHSM999", 4118)
    03SACHIN7
    77               0          ->  ("03SACHIN777", 0)

So the reader works on word POSITIONS, not on the text flow. Text alone is ambiguous
("77" and "0" are both just digits), but the layout is not: username fragments are
left-aligned at the table's left edge, amounts are right-aligned in the SURPLUS column far
to the right of any fragment. An amount closes the record: every fragment collected since
the previous amount belongs to its username. Records may continue across a page break.

Nothing is guessed:
  * the digits of a username are part of the username ("27CHETHAN999" stays as is);
  * an amount is parsed strictly (Indian "1,65,461", western "165,461" and plain digits are
    accepted; anything else is reported as an invalid amount, never turned into 0);
  * fragments that never get an amount, or an amount with no username, are reported as
    parsing errors, never dropped silently.

This module only READS the PDF. It knows nothing about the database or the bonus engine.
"""

import io
import re
import unicodedata
from dataclasses import dataclass, field
from decimal import Decimal, InvalidOperation
from typing import List, Optional

import pdfplumber

# A word whose left edge is at least this far right of the table's left edge is in the SURPLUS
# column. Username fragments are at most ~47pt wide in this layout, the amount column starts
# ~64pt in, so anything in between would be a layout this reader has never seen.
AMOUNT_COLUMN_OFFSET = 55.0
# Words whose tops differ by less than this are one text line (line pitch is ~12.5pt).
LINE_TOLERANCE = 3.0

_ZERO_WIDTH = dict.fromkeys(map(ord, "​‌‍⁠﻿"), None)
_USERNAME_OK = re.compile(r"^[A-Za-z0-9_.\-@]+$")
# Plain digits, Indian grouping (1,65,461), western grouping (165,461), optional decimals.
# ASCII digits only: \d alone would also accept other scripts' digits ("٣" -> 3).
_AMOUNT_OK = re.compile(r"^([0-9]+|[0-9]{1,2}(,[0-9]{2})*,[0-9]{3}|[0-9]{1,3}(,[0-9]{3})+)(\.[0-9]+)?$")


class SurplusPdfError(Exception):
    """The file can't be read as a SURPLUS PDF at all (not a PDF, no pages, no rows)."""


@dataclass
class SurplusRow:
    """One USERNAME/SURPLUS record as read from the PDF (before any matching)."""

    row_number: int  # 1-based position in the PDF, over all pages
    page: int  # page the record ended on (where its amount is)
    username: str  # reassembled username, exactly as printed (no case change)
    raw_amount: str  # the SURPLUS cell text, exactly as printed
    amount: Optional[Decimal] = None  # None when error is set
    error: Optional[str] = None  # set => 'invalid_amount' or 'parse_error' (see error_kind)
    error_kind: Optional[str] = None


@dataclass
class SurplusExtraction:
    rows: List[SurplusRow] = field(default_factory=list)
    pages_processed: int = 0
    warnings: List[str] = field(default_factory=list)


def normalize_username(value: Optional[str]) -> str:
    """The ONE normalisation used for matching: Unicode NFKC, invisible characters and all
    whitespace removed, upper-cased. Nothing else — no prefix stripping, no look-alike
    folding, no similarity — so two names match only when they are the same name."""
    text = unicodedata.normalize("NFKC", value or "").translate(_ZERO_WIDTH)
    return re.sub(r"\s+", "", text).upper()


def parse_amount(raw: str) -> Optional[Decimal]:
    """Strict SURPLUS amount parser. Returns None when the text is not a plain non-negative
    number (the caller reports it; it is never coerced to 0)."""
    text = (raw or "").strip().replace("₹", "").strip()
    if not _AMOUNT_OK.match(text):
        return None
    try:
        return Decimal(text.replace(",", ""))
    except InvalidOperation:
        return None


def _is_header(line_text: str) -> bool:
    letters = re.sub(r"[^A-Za-z]", "", line_text).upper()
    return letters.startswith("USERNAME") and letters.endswith("SURPLUS") and len(letters) <= 24


def _group_lines(words: List[dict]) -> List[List[dict]]:
    lines: List[List[dict]] = []
    for word in sorted(words, key=lambda w: (w["top"], w["x0"])):
        if lines and abs(word["top"] - lines[-1][0]["top"]) < LINE_TOLERANCE:
            lines[-1].append(word)
        else:
            lines.append([word])
    for line in lines:
        line.sort(key=lambda w: w["x0"])
    return lines


def extract_surplus_rows(file_bytes: bytes) -> SurplusExtraction:
    """Reads EVERY page of the SURPLUS PDF and returns its records in order.

    Raises SurplusPdfError if the file isn't a readable PDF or yields no records at all."""
    if not file_bytes:
        raise SurplusPdfError("The uploaded file is empty.")
    try:
        pdf = pdfplumber.open(io.BytesIO(file_bytes))
    except Exception as exc:  # noqa: BLE001
        raise SurplusPdfError(f"Could not open file as a PDF: {exc}") from exc

    result = SurplusExtraction()
    try:
        with pdf:
            if len(pdf.pages) == 0:
                raise SurplusPdfError("The PDF has no pages.")

            pages_words: List[List[dict]] = []
            for page in pdf.pages:
                pages_words.append(page.extract_words())
                page.flush_cache()
            all_words = [w for words in pages_words for w in words]
            if not all_words:
                raise SurplusPdfError("The PDF has no readable text (is it a scanned image?).")
            left_edge = min(w["x0"] for w in all_words)

            fragments: List[str] = []
            fragment_page: Optional[int] = None

            for page_number, words in enumerate(pages_words, start=1):
                result.pages_processed += 1
                for line in _group_lines(words):
                    if _is_header(" ".join(w["text"] for w in line)):
                        continue
                    name_words = [w for w in line if w["x0"] < left_edge + AMOUNT_COLUMN_OFFSET]
                    amount_words = [w for w in line if w["x0"] >= left_edge + AMOUNT_COLUMN_OFFSET]

                    if len(name_words) > 1:
                        result.warnings.append(
                            f"Page {page_number}: a line has several words in the USERNAME column "
                            f"({' '.join(w['text'] for w in name_words)!r}); they were joined without spaces."
                        )
                    if name_words:
                        if not fragments:
                            fragment_page = page_number
                        fragments.extend(w["text"] for w in name_words)

                    if not amount_words:
                        continue  # still inside a wrapped username
                    number = len(result.rows) + 1
                    raw_amount = " ".join(w["text"] for w in amount_words)

                    if not fragments:
                        result.rows.append(
                            SurplusRow(
                                number, page_number, "", raw_amount,
                                error=f"Page {page_number}: amount {raw_amount!r} has no username before it.",
                                error_kind="parse_error",
                            )
                        )
                        continue

                    username = "".join(fragments)
                    row = SurplusRow(number, page_number, username, raw_amount)
                    if fragment_page != page_number:
                        result.warnings.append(
                            f"Record {number} ({username}) continues from page {fragment_page} to page {page_number}."
                        )
                    fragments, fragment_page = [], None

                    if len(amount_words) > 1:
                        row.error, row.error_kind = (
                            f"Several values in the SURPLUS column ({raw_amount!r}).",
                            "parse_error",
                        )
                    elif not _USERNAME_OK.match(username):
                        row.error, row.error_kind = (
                            f"Username {username!r} contains characters a username never has.",
                            "parse_error",
                        )
                    else:
                        amount = parse_amount(raw_amount)
                        if amount is None:
                            row.error, row.error_kind = (
                                f"SURPLUS value {raw_amount!r} is not a valid non-negative number.",
                                "invalid_amount",
                            )
                        else:
                            row.amount = amount
                    result.rows.append(row)

            if fragments:
                result.rows.append(
                    SurplusRow(
                        len(result.rows) + 1, fragment_page or result.pages_processed, "".join(fragments), "",
                        error=f"Username fragment {''.join(fragments)!r} at the end of the PDF has no SURPLUS value.",
                        error_kind="parse_error",
                    )
                )
    except SurplusPdfError:
        raise
    except Exception as exc:  # noqa: BLE001
        raise SurplusPdfError(f"Failed while reading PDF content: {exc}") from exc

    if not result.rows:
        raise SurplusPdfError("No USERNAME / SURPLUS rows could be read from this PDF.")
    return result
