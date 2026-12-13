#!/usr/bin/env python3
"""Makes manuscript/reference.docx in the IEEE journal style for pandoc (tools/build_docx.sh uses it).

Starts from pandoc's own reference.docx and sets its styles and page to the IEEE two-column journal look: US letter,
Times New Roman 10 pt, justified text, 3.5 in columns, centered small-caps section heads, italic subsection heads,
bold 9 pt abstract, 8 pt captions and references. --layout review: one column, double spaced, for a review copy.
Pandoc maps Markdown to these styles; the IEEE Word template's own details (roman section numbers, a one-column title
block over two columns, author footnotes) are finished in Word once the file is frozen. Standard library only.

  python3 tools/ieee_reference.py [root]            write manuscript/reference.docx (never over an existing one)
  python3 tools/ieee_reference.py --force           replace it
  python3 tools/ieee_reference.py --layout review   one column, double spaced
  python3 tools/ieee_reference.py --from <IEEE template.docx>   use the official template the author downloaded
                                                  (IEEE Template Selector) as it is: its own styles and page
Exit 1 when pandoc is missing or the file exists.
"""
from __future__ import annotations

import argparse
import io
import os
import re
import shutil
import subprocess
import sys
import zipfile

FONT = '<w:rFonts w:ascii="Times New Roman" w:hAnsi="Times New Roman" w:cs="Times New Roman" w:eastAsia="Times New Roman"/>'


def size(points):
    half = int(round(points * 2))
    return f'<w:sz w:val="{half}"/><w:szCs w:val="{half}"/>'


def rpr(points, *marks):
    return "<w:rPr>" + FONT + "".join(f"<w:{m}/>" for m in marks) + '<w:color w:val="000000"/>' + size(points) + "</w:rPr>"


def ppr(jc=None, before=0, after=0, line=None, first=None, left=None, hanging=None, keep=False):
    parts = ["<w:keepNext/><w:keepLines/>" if keep else ""]
    spacing = f'<w:spacing w:before="{before}" w:after="{after}"' + (f' w:line="{line}" w:lineRule="auto"' if line else "") + "/>"
    parts.append(spacing)
    ind = ""
    if first is not None or left is not None or hanging is not None:
        ind = "<w:ind" + (f' w:left="{left}"' if left is not None else "") + (f' w:firstLine="{first}"' if first is not None else "") \
            + (f' w:hanging="{hanging}"' if hanging is not None else "") + "/>"
    parts.append(ind)
    if jc:
        parts.append(f'<w:jc w:val="{jc}"/>')
    return "<w:pPr>" + "".join(parts) + "</w:pPr>"


def styles_for(layout):
    line = 480 if layout == "review" else None   # double spacing for a review copy
    body = ppr("both", line=line, first=202)
    return {
        "Normal": (ppr(line=line), rpr(10)),
        "BodyText": (body, rpr(10)),
        "FirstParagraph": (body, rpr(10)),
        "Compact": (ppr(), rpr(8)),
        "Title": (ppr("center", after=240), rpr(24)),
        "Subtitle": (ppr("center", after=120), rpr(11)),
        "Author": (ppr("center", after=120), rpr(11)),
        "Date": (ppr("center", after=120), rpr(10)),
        "AbstractTitle": (ppr("left", before=120), rpr(9, "b", "i")),
        "Abstract": (ppr("both", after=240, line=line), rpr(9, "b")),
        "Heading1": (ppr("center", before=240, after=120, keep=True), rpr(10, "smallCaps")),
        "Heading2": (ppr("left", before=120, after=60, keep=True), rpr(10, "i")),
        "Heading3": (ppr("left", before=60, first=202, keep=True), rpr(10, "i")),
        "Heading4": (ppr("left", first=202, keep=True), rpr(10, "i")),
        "Caption": (ppr("both", after=120), rpr(8)),
        "ImageCaption": (ppr("both", after=120), rpr(8)),
        "TableCaption": (ppr("center", before=120, after=60), rpr(8, "smallCaps")),
        "Bibliography": (ppr("both", left=360, hanging=360, line=line), rpr(8)),
        "FootnoteText": (ppr("both"), rpr(8)),
        "BlockText": (ppr("both", left=360, line=line), rpr(9)),
    }


def set_style(xml, style_id, para, run):
    pattern = re.compile(r'(<w:style\b[^>]*w:styleId="' + re.escape(style_id) + r'"[^>]*>)(.*?)(</w:style>)', re.S)
    m = pattern.search(xml)
    if not m:
        return xml
    inner = re.sub(r"<w:pPr\s*/>|<w:pPr>.*?</w:pPr>|<w:rPr\s*/>|<w:rPr>.*?</w:rPr>", "", m.group(2), flags=re.S)
    return xml[:m.start()] + m.group(1) + inner + para + run + m.group(3) + xml[m.end():]


def section(layout):
    # US letter; two 3.5 in columns 0.25 in apart (0.625 in side margins), or one column with 1 in margins for review.
    if layout == "review":
        return ('<w:sectPr><w:footnotePr><w:numRestart w:val="eachSect"/></w:footnotePr><w:pgSz w:w="12240" w:h="15840"/>'
                '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>'
                '<w:cols w:space="720"/></w:sectPr>')
    return ('<w:sectPr><w:footnotePr><w:numRestart w:val="eachSect"/></w:footnotePr><w:pgSz w:w="12240" w:h="15840"/>'
            '<w:pgMar w:top="1080" w:right="900" w:bottom="1440" w:left="900" w:header="720" w:footer="720" w:gutter="0"/>'
            '<w:cols w:num="2" w:space="360"/></w:sectPr>')


def pandoc():
    for path in (shutil.which("pandoc"), "/opt/homebrew/bin/pandoc", "/usr/local/bin/pandoc"):
        if path and os.access(path, os.X_OK):
            return path
    return None


def build(base, layout):
    """pandoc's reference.docx (bytes) → the IEEE one (bytes)."""
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(base)) as src, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
        for info in src.infolist():
            data = src.read(info.filename)
            if info.filename == "word/styles.xml":
                xml = data.decode("utf-8")
                xml = re.sub(r"(<w:rPrDefault>\s*<w:rPr>).*?(</w:rPr>)", lambda m: m.group(1) + FONT + size(10) + '<w:lang w:val="en-US"/>' + m.group(2), xml, count=1, flags=re.S)
                xml = re.sub(r"<w:pPrDefault>.*?</w:pPrDefault>", '<w:pPrDefault><w:pPr><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr></w:pPrDefault>', xml, count=1, flags=re.S)
                for style_id, (para, run) in styles_for(layout).items():
                    xml = set_style(xml, style_id, para, run)
                data = xml.encode("utf-8")
            elif info.filename == "word/document.xml":
                xml = data.decode("utf-8")
                xml = re.sub(r"<w:sectPr>.*?</w:sectPr>(?=\s*</w:body>)", section(layout), xml, count=1, flags=re.S)
                data = xml.encode("utf-8")
            dst.writestr(info, data)
    return out.getvalue()


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("root", nargs="?", default=".")
    ap.add_argument("--out", default="manuscript/reference.docx")
    ap.add_argument("--layout", choices=["two-column", "review"], default="two-column")
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--from", dest="source", help="a .docx (the official IEEE template) to use as the reference as it is")
    a = ap.parse_args(argv)
    out = a.out if os.path.isabs(a.out) else os.path.join(os.path.abspath(a.root), a.out)
    if os.path.exists(out) and not a.force:
        print(f"exists: {a.out} (it may have the author's own changes; --force replaces it)", file=sys.stderr)
        return 1
    if a.source:
        # Pandoc takes the template's styles and page as they are; its own body text is ignored.
        if not zipfile.is_zipfile(a.source) or "word/styles.xml" not in zipfile.ZipFile(a.source).namelist():
            print(f"not a Word .docx: {a.source}", file=sys.stderr)
            return 1
        os.makedirs(os.path.dirname(out), exist_ok=True)
        shutil.copyfile(a.source, out)
        print(f"wrote {a.out} (from {os.path.basename(a.source)})")
        return 0
    tool = pandoc()
    if not tool:
        print("pandoc not found (brew install pandoc)", file=sys.stderr)
        return 1
    base = subprocess.run([tool, "--print-default-data-file", "reference.docx"], capture_output=True, check=True).stdout
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "wb") as f:
        f.write(build(base, a.layout))
    print(f"wrote {a.out} (IEEE {a.layout})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
