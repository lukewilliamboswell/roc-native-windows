"""Read the exports from the native scenario independently of the Roc writers."""

import csv
from decimal import Decimal
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET
from zipfile import ZipFile
import zlib


def check_exports(saved):
    expected = ["freight", "Freight", "6.0", "6.6", "-0.6"]
    with (saved / "review.csv").open(encoding="utf-8-sig", newline="") as stream:
        header, row = csv.reader(stream)
        assert header[-1] == "Profit impact (USD m)" and row == expected

    with ZipFile(saved / "review.xlsx") as workbook:
        assert workbook.testzip() is None
        sheet = ET.fromstring(workbook.read("xl/worksheets/sheet1.xml"))
        _, data = sheet.findall(".//{*}row")
        assert ["".join(cell.itertext()) for cell in data] == expected
        assert all(c.get("t", "n") == "n" for c in list(data)[2:])
        chart = ET.fromstring(workbook.read("xl/charts/chart1.xml"))
        assert [elem.text for elem in chart.findall(".//{*}val/{*}numRef/{*}f")] == [
            f"Review!${column}$2" for column in "CDE"
        ]
        settings = ET.fromstring(workbook.read("xl/worksheets/sheet2.xml"))
        assert "Freight recovery $0.9m" in " ".join(settings.itertext())

    with ZipFile(saved / "review.docx") as document:
        assert document.testzip() is None
        body = ET.fromstring(document.read("word/document.xml"))
        text = " ".join(body.itertext())
        assert " ".join(expected) in text and "Freight recovery $0.9m" in text
        assert "Revision 3" in text and "Cost of goods" not in text

    svg = ET.parse(saved / "review.svg")
    row, = svg.findall(".//{urn:roc:chart-table:1}row")
    assert row.get("key") == "freight"
    plan, forecast, change = [Decimal(cell.text) for cell in row]
    # A positive expense change reduces profit.
    assert plan == Decimal(expected[2]) and forecast == Decimal(expected[3])
    assert change == forecast - plan == -Decimal(expected[4])

    pdf = (saved / "review.pdf").read_bytes()
    assert pdf.startswith(b"%PDF-") and pdf.rstrip().endswith(b"%%EOF")
    streams = re.findall(rb"\nstream\n(.*?)\nendstream", pdf, re.S)
    assert any(b"BT" in zlib.decompress(stream) for stream in streams)
    print(f"Verified all five exports in {saved}")


if __name__ == "__main__":
    specs = Path(__file__).resolve().parents[1] / "build" / "specs"
    if len(sys.argv) > 1:
        check_exports(Path(sys.argv[1]))
    else:
        check_exports(max(specs.glob("review-*/saved"), key=lambda p: p.stat().st_mtime))
