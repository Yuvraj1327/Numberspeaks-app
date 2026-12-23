Roboto Regular / Bold (Apache License 2.0, see Roboto_LICENSE.txt).
Bundled so generated PDFs can show the Indian rupee sign (U+20B9), which the built-in PDF fonts lack.
Used only by app/services/pdf_fonts.py. If these files are missing or lack the glyph, the PDF falls back
to Helvetica and labels amounts "INR" instead of showing a wrong character.
