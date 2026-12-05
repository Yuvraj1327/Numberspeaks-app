"""
Fixtures that look like the client's "Party Profit Loss" export: a 5-page PDF (title + header on page 1,
header repeated on pages 2-5, 22 rows per page, 110 players), Indian digit grouping (1,90,438.94), the
house account "Down044" (Level = Admin) as row 1, Ptype "Partnership With No" and NO WhatsApp column.

Page 1 of weeks 13, 14 and 15 is the REAL data (transcribed from the client's PDFs, including user
05BASU999: -8,71,480 / -8,76,980 / -8,94,980). Pages 2-5 are SYNTHETIC rows (SYNnnnUSER): the real
files' later pages were not available. To check the real files, run scripts/verify_weekly_pdfs.py.
"""

import io
import random
from typing import Dict, List, Sequence, Tuple

from reportlab.lib import colors
from reportlab.lib.pagesizes import letter
from reportlab.lib.styles import getSampleStyleSheet
from reportlab.platypus import PageBreak, Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

HEADERS = ["No", "User Name", "Level", "Casino Pts", "Sport Pts", "Third Party Pts", "Profit/Loss", "Ptype"]
ROWS_PER_PAGE = 22
TARGET = "05BASU999"

# (name, level, casino, sport, third_party, profit_loss) exactly as printed on page 1.
Z = ("0", "0", "0", "0")
PAGE1_13 = [
 ("Down044","Admin","30,65,565.99","29,32,503.48","10,40,065.09","70,38,134.56"),
 ("00DEMO999","User",*Z),("01REVANTHSM999","User",*Z),
 ("02YOGI999","User","-20,630","-34,673.4","0","-55,303.4"),
 ("03SACHIN777","User","1,90,438.94","43,040.04","0","2,33,478.98"),
 ("04PRASHANTHR999","User","-4,860","-1,27,857.44","-525","-1,33,242.44"),
 ("05BASU999","User","-8,61,175","0","-10,305","-8,71,480"),
 ("06SHAMANT999","User","1,400","-1,000","0","400"),
 ("07ABHI999","User","-2,31,213.71","-25,224.44","-34,123.23","-2,90,561.38"),
 ("08AMBU999","User","-1,500","0","0","-1,500"),
 ("09KUMRA999","User",*Z),
 ("10BHARATH999","User","-1,97,948.37","853.7","0","-1,97,094.67"),
 ("11SHREYAS777","User",*Z),
 ("12GUNDA999","User","-23,471.66","-53,448.86","0","-76,920.52"),
 ("12MADHU999","User","-3,716","3,898.8","-475.35","-292.55"),
 ("13MADHU999","User","-19,630.34","-21,485","-20","-41,135.34"),
 ("14SOMA999","User","-94,883.14","-40,232.96","0","-1,35,116.1"),
 ("15SUDARSHAN777","User","50","0","0","50"),
 ("16GIRISH999","User","-1,11,209.56","-245","0","-1,11,454.56"),
 ("27CHETHAN999","User","-16,853.81","-38,423.19","0","-55,277"),
 ("20SANTOSH999","User","-1,58,121.15","-36,687.52","-13,658.25","-2,08,466.92"),
 ("26MANE777","User","-35,515.35","-7,810.64","-10,055","-53,380.99"),
]
PAGE1_14 = [
 ("Down044","Admin","30,34,617.88","29,56,428.67","10,98,018.11","70,89,064.66"),
 ("00DEMO999","User",*Z),("01REVANTHSM999","User",*Z),
 ("02YOGI999","User","-18,630","-34,673.4","0","-53,303.4"),
 ("03SACHIN777","User","1,90,438.94","43,040.04","0","2,33,478.98"),
 ("04PRASHANTHR999","User","-4,310","-1,25,826.01","-525","-1,30,661.01"),
 ("05BASU999","User","-8,66,675","0","-10,305","-8,76,980"),
 ("06SHAMANT999","User","1,400","-1,000","0","400"),
 ("07ABHI999","User","-2,22,795.71","-30,209.2","-34,123.23","-2,87,128.14"),
 ("08AMBU999","User","-1,500","0","0","-1,500"),
 ("09KUMRA999","User",*Z),
 ("10BHARATH999","User","-2,10,348.37","853.7","0","-2,09,494.67"),
 ("11SHREYAS777","User",*Z),
 ("12GUNDA999","User","-23,471.66","-53,448.86","0","-76,920.52"),
 ("12MADHU999","User","-3,716","3,798.8","-475.35","-392.55"),
 ("13MADHU999","User","-18,940.34","2,645","-18","-16,313.34"),
 ("14SOMA999","User","-96,891.14","-40,632.96","0","-1,37,524.1"),
 ("15SUDARSHAN777","User","50","0","0","50"),
 ("16GIRISH999","User","-1,11,079.56","-245","0","-1,11,324.56"),
 ("27CHETHAN999","User","-16,559.81","-38,423.19","0","-54,983"),
 ("20SANTOSH999","User","-1,62,696.15","-37,805.52","-20,148.25","-2,20,649.92"),
 ("26MANE777","User","-36,140.35","-9,329.09","-10,065","-55,534.44"),
]
PAGE1_15 = [
 ("Down044","Admin","32,70,856.44","31,38,861.8","11,35,834.58","75,45,552.82"),
 ("00DEMO999","User",*Z),("01REVANTHSM999","User",*Z),
 ("02YOGI999","User","-19,030","-34,508.4","0","-53,538.4"),
 ("03SACHIN777","User","1,90,438.94","43,040.04","0","2,33,478.98"),
 ("04PRASHANTHR999","User","-4,310","-1,29,565.2","-525","-1,34,400.2"),
 ("05BASU999","User","-8,84,675","0","-10,305","-8,94,980"),
 ("06SHAMANT999","User","1,400","-1,000","0","400"),
 ("07ABHI999","User","-2,26,684.71","-24,620.48","-34,123.23","-2,85,428.42"),
 ("08AMBU999","User","-1,500","0","0","-1,500"),
 ("09KUMRA999","User",*Z),
 ("10BHARATH999","User","-2,08,148.37","853.7","0","-2,07,294.67"),
 ("11SHREYAS777","User",*Z),
 ("12GUNDA999","User","-23,471.66","-53,448.86","0","-76,920.52"),
 ("12MADHU999","User","-3,716","3,798.8","-485.85","-403.05"),
 ("13MADHU999","User","-19,940.14","1,643","-18","-18,315.14"),
 ("14SOMA999","User","-1,00,691.14","-40,832.96","0","-1,41,524.1"),
 ("15SUDARSHAN777","User","50","0","0","50"),
 ("16GIRISH999","User","-1,15,279.56","-245","0","-1,15,524.56"),
 ("27CHETHAN999","User","-16,559.81","-38,423.19","0","-54,983"),
 ("20SANTOSH999","User","-1,65,646.15","-23,848.84","-23,193.25","-2,12,688.24"),
 ("26MANE777","User","-36,190.35","-9,879.09","-10,065","-56,134.44"),
]

PAGE1 = {13: PAGE1_13, 14: PAGE1_14, 15: PAGE1_15}


def indian(value: float) -> str:
    """12345678.9 -> '1,23,45,678.9' (the export's grouping; no trailing zeros)."""
    text = f"{abs(value):.2f}".rstrip("0").rstrip(".")
    whole, _, frac = text.partition(".")
    if len(whole) > 3:
        head, tail = whole[:-3], whole[-3:]
        parts = []
        while len(head) > 2:
            parts.insert(0, head[-2:])
            head = head[:-2]
        if head:
            parts.insert(0, head)
        whole = ",".join(parts + [tail])
    return ("-" if value < 0 else "") + whole + ("." + frac if frac else "")


def _synthetic(week: int) -> List[Tuple[str, str, str, str, str, str]]:
    """Players 23..110 (pages 2-5): deterministic, drifting week by week. SYN110 is absent in week 15
    and a brand-new NEW015USER appears instead (a user with no earlier report)."""
    out = []
    for n in range(23, 111):
        name = f"SYN{n:03d}USER"
        if week == 15 and n == 110:
            name = "NEW015USER"
        rng = random.Random(n)
        base_c, base_s = rng.randint(-200000, 150000), rng.randint(-60000, 60000)
        third = rng.choice([0, 0, 0, -rng.randint(1, 20000)])
        drift = random.Random(n * 100 + week)
        c = base_c + drift.randint(-9000, 9000) * (week - 13)
        s = base_s + drift.randint(-3000, 3000) * (week - 13)
        if n % 11 == 0:
            c = s = third = 0  # a few players with nothing at all
        out.append((name, "User", indian(c), indian(s), indian(third), indian(c + s + third)))
    return out


def rows_for(week: int) -> List[Tuple[str, str, str, str, str, str]]:
    return list(PAGE1[week]) + _synthetic(week)


def plain(text: str) -> float:
    return float(text.replace(",", ""))


def expected_pl(week: int) -> Dict[str, float]:
    return {r[0]: plain(r[5]) for r in rows_for(week)}


def build_party_pdf(rows: Sequence[Tuple[str, str, str, str, str, str]]) -> bytes:
    data = [[str(i + 1), r[0], r[1], r[2], r[3], r[4], r[5], "Partnership With No"] for i, r in enumerate(rows)]
    style = TableStyle(
        [
            ("BACKGROUND", (0, 0), (-1, 0), colors.HexColor("#3b7bb5")),
            ("TEXTCOLOR", (0, 0), (-1, 0), colors.white),
            ("GRID", (0, 0), (-1, -1), 0.4, colors.lightgrey),
            ("FONTSIZE", (0, 0), (-1, -1), 7),
        ]
    )
    buf = io.BytesIO()
    doc = SimpleDocTemplate(buf, pagesize=letter, leftMargin=20, rightMargin=20, topMargin=20, bottomMargin=20)
    story: list = [Paragraph("Party Profit Loss", getSampleStyleSheet()["Title"]), Spacer(1, 6)]
    chunks = [data[i : i + ROWS_PER_PAGE] for i in range(0, len(data), ROWS_PER_PAGE)]
    for idx, chunk in enumerate(chunks):
        table = Table([HEADERS] + chunk, repeatRows=1)
        table.setStyle(style)
        story.append(table)
        if idx < len(chunks) - 1:
            story.append(PageBreak())
    doc.build(story)
    return buf.getvalue()


def party_pdf(week: int) -> bytes:
    return build_party_pdf(rows_for(week))
