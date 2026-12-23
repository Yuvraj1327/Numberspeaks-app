"""
Fonts for generated PDFs.

reportlab's built-in fonts (Helvetica) have no rupee sign (U+20B9), so a PDF written with them cannot show the
Indian rupee symbol. The bundled Roboto files have it. `get_fonts()` registers them once and says whether the
rupee glyph is really there; when it is not (files missing / replaced), the PDF falls back to Helvetica and
`currency` is the safe text label "INR" - it never prints a wrong character.
"""

import logging
from dataclasses import dataclass
from pathlib import Path
from threading import Lock

logger = logging.getLogger("numberspeaks")

FONT_DIR = Path(__file__).resolve().parent.parent / "assets" / "fonts"
RUPEE = "\u20b9"
_REGULAR, _BOLD = "NS-Roboto", "NS-Roboto-Bold"


@dataclass(frozen=True)
class PdfFonts:
    regular: str
    bold: str
    currency: str  # "₹" when the font really has the glyph, else "INR"

    @property
    def has_rupee(self) -> bool:
        return self.currency == RUPEE


_FALLBACK = PdfFonts(regular="Helvetica", bold="Helvetica-Bold", currency="INR")
_lock = Lock()
_cached = None


def get_fonts() -> PdfFonts:
    global _cached
    with _lock:
        if _cached is None:
            _cached = _load()
        return _cached


def _load() -> PdfFonts:
    try:
        from reportlab.pdfbase import pdfmetrics
        from reportlab.pdfbase.ttfonts import TTFont

        regular, bold = FONT_DIR / "Roboto-Regular.ttf", FONT_DIR / "Roboto-Bold.ttf"
        if not (regular.is_file() and bold.is_file()):
            logger.warning("pdf_fonts: bundled fonts missing; PDFs will label amounts INR")
            return _FALLBACK
        fonts = [TTFont(_REGULAR, str(regular)), TTFont(_BOLD, str(bold))]
        if not all(ord(RUPEE) in f.face.charToGlyph for f in fonts):
            logger.warning("pdf_fonts: bundled fonts have no rupee glyph; PDFs will label amounts INR")
            return _FALLBACK
        for f in fonts:
            pdfmetrics.registerFont(f)
        return PdfFonts(regular=_REGULAR, bold=_BOLD, currency=RUPEE)
    except Exception:  # noqa: BLE001 - a font problem must never stop a PDF from being produced
        logger.exception("pdf_fonts: could not load the bundled fonts; PDFs will label amounts INR")
        return _FALLBACK
