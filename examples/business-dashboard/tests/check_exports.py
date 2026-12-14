"""Read files from the native scenarios independently of the Roc writers."""

import csv
from decimal import Decimal
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET
from zipfile import ZipFile
import zlib


EXPECTED = ["freight", "Freight", "64143", "63243", "900"]


def sheet(book, number):
    xml = ET.fromstring(book.read(f"xl/worksheets/sheet{number}.xml"))
    return [["".join(cell.itertext()) for cell in row] for row in xml.findall(".//{*}row")]


def check_workbook(book, names):
    assert book.testzip() is None
    xml = ET.fromstring(book.read("xl/workbook.xml"))
    assert [s.get("name") for s in xml.findall(".//{*}sheet")] == names


def check_comparison(book):
    check_workbook(book, ["Review", "Context", "Sources"])
    assert sheet(book, 1)[1:] == [EXPECTED]
    context = {key: value for key, _, value in sheet(book, 2)}
    assert context["revision"] == "3" and context["filter.0"] == "freight"
    assert context["assumption.0"] == "Freight recovery $900"
    _, plan, forecast, first, second = sheet(book, 3)
    assert all(row[2] == "freight" for row in [plan, forecast, first, second])
    assert forecast[7:9] == ["63243", "Estimated"] and "F04" in forecast[11]
    assert [first[10], second[10]] == ["freight.plan", "freight.forecast"]
    assert first[7] == second[7] == "900"


def check_chart(book, last_row):
    table = ET.fromstring(book.read("xl/worksheets/sheet1.xml"))
    styles = ET.fromstring(book.read("xl/styles.xml"))
    formats = {fmt.get("numFmtId"): fmt.get("formatCode") for fmt in styles.find("{*}numFmts")}
    for row in table.findall(".//{*}row")[1:]:
        for cell in list(row)[2:]:
            assert cell.get("t", "n") == "n"
            style = styles.find("{*}cellXfs")[int(cell.get("s", "0"))]
            assert style.get("numFmtId") in ("0", "1") or formats[style.get("numFmtId")] == "0"
    chart = ET.fromstring(book.read("xl/charts/chart1.xml"))
    series = chart.findall(".//{*}barChart/{*}ser")
    assert len(series) == 3
    rows = sheet(book, 1)[1:]
    for index, (item, col) in enumerate(zip(series, "CDE"), start=2):
        def reference(column):
            end = f":${column}${last_row}" if last_row > 2 else ""
            return f"Review!${column}$2{end}"

        assert item.findtext("{*}cat/{*}strRef/{*}f") == reference("B")
        values = item.find("{*}val/{*}numRef")
        assert values.findtext("{*}f") == reference(col)
        points = {int(pt.get("idx")): pt.findtext("{*}v") for pt in values.findall(".//{*}pt")}
        assert points == {i: row[index] for i, row in enumerate(rows) if len(row) > index}


def check_missing(saved):
    with ZipFile(saved / "missing.xlsx") as book:
        check_workbook(book, ["Review", "Context", "Sources", "Availability"])
        check_chart(book, 5)
        assert sheet(book, 1)[-1] == ["freight", "Freight", "64143"]
        assert [row[3] for row in sheet(book, 3) if row[2] == "freight"] == ["plan"]
        assert sheet(book, 4)[1:] == [
            ["Review", "freight", key, "Missing", "Invoice"] for key in ("forecast", "impact")
        ]
    print(f"Verified missing invoice and chart gaps in {saved}")


def check_drawings(saved):
    with ZipFile(saved / "diagram.xlsx") as book:
        check_comparison(book)
        drawing = ET.fromstring(book.read("xl/drawings/drawing1.xml"))
        cards = drawing.findall(".//{*}sp/{*}nvSpPr/{*}cNvPr")
        assert [card.get("name") for card in cards] == ["review", "freight"]
        link, = drawing.findall(".//{*}cxnSp")
        assert link.find(".//{*}stCxn").get("id") == cards[0].get("id")
        assert link.find(".//{*}endCxn").get("id") == cards[1].get("id")
    with ZipFile(saved / "preview.xlsx") as book:
        check_comparison(book)
        drawing = ET.fromstring(book.read("xl/drawings/drawing1.xml"))
        picture, = drawing.findall(".//{*}pic")
        assert picture.find(".//{*}cNvPr").get("descr") == "Plan and forecast"
        assert picture.find(".//{*}svgBlip") is not None
        assert book.read("xl/media/preview1.svg") == (saved / "review.svg").read_bytes()
        png = book.read("xl/media/preview1.png")
        assert png.startswith(b"\x89PNG\r\n\x1a\n") and int.from_bytes(png[16:20], "big") > 200


def pdf_body(pdf):
    """Decode the pinned writer's regular text runs using its embedded Unicode map."""
    assert pdf.startswith(b"%PDF-") and pdf.rstrip().endswith(b"%%EOF")
    streams = {}
    for number, info, data in re.findall(rb"(\d+) 0 obj\n(.*?)\nstream\n(.*?)\nendstream", pdf, re.S):
        if b"/FlateDecode" in info:
            streams[number] = zlib.decompress(data)
    objects, = [s for s in streams.values() if b"/Inter-Regular" in s or b"+Inter-Regular" in s]
    assert objects.count(b"/S /Table") == 2
    assert b"/Scope /Column" in objects and b"/Scope /Row" in objects
    ref = re.search(rb"Inter-Regular /DescendantFonts [^>]+/ToUnicode (\d+) 0 R", objects)[1]
    glyphs = {}
    for entry in re.findall(rb"(?m)^<[\dA-F]{4}> <[\dA-F]{4}>(?: <[\dA-F]{4}>)?$", streams[ref]):
        start, *rest = [int(code, 16) for code in re.findall(rb"<([\dA-F]+)>", entry)]
        end = rest[0] if len(rest) == 2 else start
        for code in range(start, end + 1):
            glyphs[code] = chr(rest[-1] + code - start)
    parts = []
    for stream in streams.values():
        if stream.startswith(b"/P "):
            for line in re.findall(rb"/F1_0 .*? Tf\n(.*?)\nET", stream):
                runs = b"".join(re.findall(rb"<([\dA-F]+)>", line))
                parts.append("".join(glyphs[int(code, 16)] for code in re.findall(rb".{4}", runs)))
    return " ".join(parts)


def check_exports(saved):
    with (saved / "review.csv").open(encoding="utf-8-sig", newline="") as stream:
        header, row = csv.reader(stream)
        assert header[-1] == "Profit impact (USD)" and row == EXPECTED
    with ZipFile(saved / "review.xlsx") as book:
        check_comparison(book)
        check_chart(book, 2)
    check_drawings(saved)
    with ZipFile(saved / "review.docx") as document:
        assert document.testzip() is None
        body = ET.fromstring(document.read("word/document.xml"))
        assert len(body.findall(".//{*}tbl")) == len(body.findall(".//{*}tblHeader")) == 2
        word = " ".join(body.itertext())
    for text in [word, pdf_body((saved / "review.pdf").read_bytes())]:
        assert " ".join(EXPECTED) in text and "Freight recovery $900" in text
        assert "Revision 3" in text and "Spoilage" not in text
        assert "F04" in text and "freight.forecast" in text
    svg = ET.parse(saved / "review.svg")
    row, = svg.findall(".//{urn:roc:chart-table:1}row")
    assert row.get("key") == "freight"
    plan, forecast, change = [Decimal(cell.text.replace(",", "")) for cell in row]
    # A positive expense change reduces profit.
    assert plan == Decimal(EXPECTED[2]) and forecast == Decimal(EXPECTED[3])
    assert change == forecast - plan == -Decimal(EXPECTED[4])
    print(f"Verified all five formats and three Excel drawings in {saved}")


if __name__ == "__main__":
    specs = Path(__file__).resolve().parents[1] / "build" / "specs"
    if len(sys.argv) > 1:
        check_exports(Path(sys.argv[1]))
        if len(sys.argv) > 2:
            check_missing(Path(sys.argv[2]))
    else:
        check_exports(max(specs.glob("finance-*/saved"), key=lambda p: p.stat().st_mtime))
        check_missing(max(specs.glob("validation-*/saved"), key=lambda p: p.stat().st_mtime))
