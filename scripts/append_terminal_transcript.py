#!/usr/bin/env python3
"""Append searchable, lossless command/output transcript pages to a report."""
from pathlib import Path
import argparse, io, re
from reportlab.pdfgen import canvas
from reportlab.lib.pagesizes import A4
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from pypdf import PdfReader, PdfWriter

parser = argparse.ArgumentParser()
parser.add_argument("report", type=Path)
parser.add_argument("logs", nargs="+", type=Path)
args = parser.parse_args()
font = Path("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf")
pdfmetrics.registerFont(TTFont("Transcript", str(font)))
width, height = A4
margin = 32
size, leading = 9.5, 13
buffer = io.BytesIO()
c = canvas.Canvas(buffer, pagesize=A4)
c.setTitle("Команды и фактический вывод")
page = 0

def new_page(title):
    global page, y
    if page:
        c.showPage()
    page += 1
    c.setFont("Transcript", 11)
    c.drawString(margin, height - margin, "ПОЛНЫЕ КОМАНДЫ И ВЫВОД")
    c.setFont("Transcript", 8.5)
    c.drawString(margin, height - margin - 18, f"{title} | лист приложения {page}")
    c.line(margin, height - margin - 25, width - margin, height - margin - 25)
    y = height - margin - 42
    c.setFont("Transcript", size)

def wrap_line(line):
    # Display continuation lines only; never abbreviate or drop characters.
    max_chars = int((width - 2*margin) / pdfmetrics.stringWidth("M", "Transcript", size))
    if not line:
        yield ""
        return
    for start in range(0, len(line), max_chars):
        yield line[start:start+max_chars]

for path in args.logs:
    new_page(path.name)
    data = path.read_text(encoding="utf-8", errors="strict")
    for line in data.splitlines():
        # Control chars must not produce invisible or invalid terminal glyphs.
        line = line.expandtabs(4)
        line = re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", lambda m: f"\\x{ord(m.group()):02x}", line)
        for part in wrap_line(line):
            if y < margin:
                new_page(path.name)
            c.drawString(margin, y, part)
            y -= leading
c.save()
buffer.seek(0)
writer = PdfWriter()
writer.append(PdfReader(args.report))
writer.append(PdfReader(buffer))
temp = args.report.with_suffix(".tmp.pdf")
with temp.open("wb") as file:
    writer.write(file)
temp.replace(args.report)
