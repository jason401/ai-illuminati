#!/usr/bin/env python3
"""Checks a paper project made from tools/paper/template (docs/PAPER_WORKFLOW.md).

Every number in the manuscript must come from results/*.json, every citation from refs.bib with evidence,
and every figure must be referenced and drawn from the current results. Standard library only (Python 3.9+),
so it runs with the system Python and inside the paper's own folder.

  python3 tools/paper_check.py [root]              offline checks
  python3 tools/paper_check.py --online            also look up DOIs and titles (Crossref, OpenAlex; no key)
  python3 tools/paper_check.py --data              also re-hash the files in data/MANIFEST.tsv
  python3 tools/paper_check.py --strict            untraced numbers, open [해석]/[TBD] marks become errors
  python3 tools/paper_check.py --export build/main.md   write the manuscript with the marks removed (for pandoc)
  python3 tools/paper_check.py --confined          read nothing outside the paper folder (links, absolute paths; the app's run)
  python3 tools/paper_check.py --interpretations   list the open [해석] sentences as JSON (the app's approval cards)
Exit 1 when there are errors.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import urllib.parse
import urllib.request

NUM = r"[-−+]?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?"
TAG = re.compile(r"\[\[([^|\]\n]+)\|([A-Za-z0-9_.\-]+)\]\]")
UNITS = r"(?:mm|µm|um|nm|cm|m/s|kHz|MHz|GHz|Hz|kPa|MPa|Pa|dB|Vpp|mV|V|nm/V|kPa/V|ms|µs|us|°C|°|%|W|mW|K)"
UNTRACED = re.compile(r"(?<![\w.\[|])(" + NUM + r")\s?" + UNITS + r"(?![\w])")
CITE = re.compile(r"(?<![\w.])@([A-Za-z][\w:\-]*[\w])")
CROSSREF_PREFIXES = ("fig:", "tbl:", "eq:", "sec:")
FIG_REF = re.compile(r"\bFig(?:ure)?s?\.?\s*(\d+)")
CAPTION = re.compile(r"^\s*(?:!\[)?[*_]*\s*Fig(?:ure)?\.?\s*(\d+)\.")
IMAGE = re.compile(r"!\[[^\]]*\]\(([^)\s]+)")
INTERP_OPEN = re.compile(r"\[(?:해석|interp)\]")
INTERP_DONE = re.compile(r"[ \t]*\[(?:해석|interp)✓\]")
INTERP_REJECTED = re.compile(r"\[(?:해석|interp)✗\]")   # the author's Reject on the app's card: rewrite or remove
SENTENCE_END = re.compile(r"(?:[.!?]|\[(?:해석|interp)[✓✗]?\])[\"')\]]*\s+")
ABBREVIATION = re.compile(r"(?:\b(?:Figs?|Eqs?|Refs?|Secs?|Tabs?|No|al|vs|cf|approx|ca|e\.g|i\.e)|\b[A-Z])\.[\"')\]]*\s+$")
PLACEHOLDER = re.compile(r"\[(?:(?:TBD|ref\??)(?:\s*:[^\]]*)?|확인[^\]]*|x)\]|\bTODO\b", re.IGNORECASE)   # [TBD: what is missing] too
SKIP_LINE = "<!-- untraced-ok -->"
THRESHOLDS = re.compile(r"^[-−]\s?(?:3|6|10|20)\s?dB$")   # "−3 dB width" names a threshold, not a result


CONFINE = None   # --confined: the paper folder's real path; nothing outside it is read, hashed or looked at


def outside(path):
    if CONFINE is None:
        return False
    real = os.path.realpath(path)
    return real != CONFINE and not real.startswith(CONFINE + os.sep)


def read(path):
    if outside(path):
        return ""
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


class Report:
    def __init__(self):
        self.items = []

    def add(self, level, where, msg):
        self.items.append({"level": level, "where": where, "msg": msg})

    def error(self, where, msg): self.add("ERROR", where, msg)
    def warn(self, where, msg): self.add("WARN", where, msg)
    def info(self, where, msg): self.add("INFO", where, msg)

    @property
    def errors(self): return [i for i in self.items if i["level"] == "ERROR"]

    def text(self):
        out = [f"{i['level']:5} {i['where']}: {i['msg']}" for i in self.items]
        n = {k: sum(1 for i in self.items if i["level"] == k) for k in ("ERROR", "WARN", "INFO")}
        out.append(f"paper_check: {n['ERROR']} errors, {n['WARN']} warnings, {n['INFO']} notes")
        return "\n".join(out)


def to_float(text):
    m = re.search(NUM, text)
    return (float(m.group(0).replace("−", "-")), m.group(0)) if m else (None, None)


def load_results(root, report):
    """results/<stem>.json → {"stem.a.b": {"value": x, "tol": t?, "unit": u?}}."""
    found = {}
    folder = os.path.join(root, "results")
    if not os.path.isdir(folder):
        return found

    def walk(prefix, node, where):
        if isinstance(node, bool):
            return
        if isinstance(node, (int, float)):
            found[prefix] = {"value": float(node)}
        elif isinstance(node, dict) and isinstance(node.get("value"), (int, float)) and not isinstance(node.get("value"), bool):
            found[prefix] = {"value": float(node["value"]), "tol": node.get("tol"), "unit": node.get("unit")}
        elif isinstance(node, dict):
            for k, v in node.items():
                if not k.startswith("_"):
                    walk(prefix + "." + k, v, where)

    for name in sorted(os.listdir(folder)):
        if not name.endswith(".json"):
            continue
        path = os.path.join(folder, name)
        if outside(path):
            report.error("results/" + name, "links outside the paper folder: not read")
            continue
        try:
            with open(path, encoding="utf-8") as f:
                walk(name[:-5], json.load(f), path)
        except (OSError, ValueError) as e:
            report.error("results/" + name, f"cannot read: {e}")
    return found


def manuscript_files(root):
    folder = os.path.join(root, "manuscript")
    if not os.path.isdir(folder):
        return []
    return [os.path.join(folder, n) for n in sorted(os.listdir(folder)) if n.endswith(".md")]


def prose_lines(text, mask=False):
    """(line number, line) outside fenced code, HTML comments and display math; inline code and math blanked.
    mask: every left-out part becomes spaces of the same length, so positions match the file's line."""
    out, fence, comment, math = [], False, False, False
    gone = (lambda m: " " * len(m.group(0))) if mask else ""
    for n, line in enumerate(text.splitlines(), 1):
        s = line.strip()
        if s.startswith("```") or s.startswith("~~~"):
            fence = not fence
            continue
        if fence:
            continue
        if comment:
            if "-->" in line:
                comment = False
                head, line = line.split("-->", 1)
                line = " " * (len(head) + 3) + line if mask else line
            else:
                continue
        if s.startswith("$$"):
            math = not (math or s.endswith("$$") and len(s) > 2)
            continue
        if math:
            continue
        keep = SKIP_LINE in line
        line = re.sub(r"<!--.*?-->", gone, line)
        if "<!--" in line:
            head, comment = line.split("<!--", 1)[0], True
            line = head.ljust(len(line)) if mask else head
        line = re.sub(r"`[^`]*`", gone or " ", line)
        line = re.sub(r"\$[^$]+\$", gone or " ", line)
        out.append((n, line, keep))
    return out


def check_numbers(rel, lines, results, report, strict):
    used = set()
    for n, line, keep in lines:
        for m in TAG.finditer(line):
            shown, rid = m.group(1).strip(), m.group(2)
            used.add(rid)
            where = f"{rel}:{n}"
            if rid not in results:
                report.error(where, f"[[{shown}|{rid}]]: no such result id in results/*.json")
                continue
            val, literal = to_float(shown)
            if val is None:
                report.error(where, f"[[{shown}|{rid}]]: no number in the shown text")
                continue
            r = results[rid]
            tol = r.get("tol")
            if tol is None:   # half of the last shown digit's place: 0.74 → 0.005, 1.2e-3 → 0.00005
                mantissa, _, exponent = literal.lower().partition("e")
                decimals = len(mantissa.split(".")[1]) if "." in mantissa else 0
                tol = 0.5 * 10 ** (int(exponent or 0) - decimals)
            if abs(val - r["value"]) > float(tol) * (1 + 1e-9) + 1e-12:
                report.error(where, f"[[{shown}|{rid}]]: text says {literal}, results say {r['value']:.6g} (tol {tol:g})")
            unit = r.get("unit")
            rest = shown[shown.find(literal) + len(literal):].strip()
            if unit and rest and rest != unit:
                report.error(where, f"[[{shown}|{rid}]]: unit '{rest}' but results unit is '{unit}'")
        if keep:
            continue
        bare = TAG.sub(" ", line)
        for m in UNTRACED.finditer(bare):
            if THRESHOLDS.match(m.group(0).strip()):
                continue
            msg = f"number without a result id: '{m.group(0).strip()}' (write [[{m.group(0).strip()}|file.key]] or mark the line {SKIP_LINE})"
            (report.error if strict else report.warn)(f"{rel}:{n}", msg)
    return used


def parse_bib(path):
    entries = {}
    if not os.path.isfile(path):
        return entries
    text = read(path)
    starts = [(m.start(), m.group(1).lower(), m.group(2).strip()) for m in re.finditer(r"@(\w+)\s*\{\s*([^,\s]+)\s*,", text)]
    for i, (pos, kind, key) in enumerate(starts):
        body = text[pos:starts[i + 1][0] if i + 1 < len(starts) else len(text)]
        if kind in ("comment", "string", "preamble"):
            continue

        def field(name):
            m = re.search(r"\b" + name + r"\s*=\s*[{\"](.+?)[}\"]\s*,?\s*\n", body, re.IGNORECASE | re.DOTALL)
            return re.sub(r"[{}]", "", m.group(1)).strip() if m else None

        entries[key] = {"doi": field("doi"), "title": field("title"), "year": field("year")}
    return entries


def read_evidence(root):
    path = os.path.join(root, "sources", "citations.tsv")
    rows = {}
    if os.path.isfile(path):
        for line in read(path).splitlines():
            if not line.strip() or line.startswith("#") or line.startswith("key\t"):
                continue
            parts = line.split("\t")
            if len(parts) >= 3 and parts[0].strip() and parts[2].strip():
                rows.setdefault(parts[0].strip(), []).append(parts)
    return rows


def check_citations(root, cited, report, online, fetch):
    bib = parse_bib(os.path.join(root, "manuscript", "refs.bib"))
    evidence = read_evidence(root)
    for key, places in sorted(cited.items()):
        if key not in bib:
            report.error(places[0], f"@{key}: not in manuscript/refs.bib")
        elif key not in evidence:
            report.warn(places[0], f"@{key}: no supporting quote in sources/citations.tsv (key, page, quote, claim)")
    if online:
        for key in sorted(k for k in cited if k in bib):
            verify_reference(key, bib[key], report, fetch)


def similar(a, b):
    ta = set(re.findall(r"[a-z0-9]+", (a or "").lower()))
    tb = set(re.findall(r"[a-z0-9]+", (b or "").lower()))
    return len(ta & tb) / max(1, len(ta | tb))


def http_json(url):
    req = urllib.request.Request(url, headers={"User-Agent": "paper_check/1 (local research tool)"})
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.load(r)


def verify_reference(key, entry, report, fetch):
    """Existence only: a found paper still needs its quote and page in citations.tsv to support the claim."""
    where = f"refs.bib @{key}"
    try:
        if entry.get("doi"):
            data = fetch("https://api.crossref.org/works/" + urllib.parse.quote(entry["doi"], safe="/"))
            titles = (data.get("message") or {}).get("title") or [""]
            score = similar(titles[0], entry.get("title"))
            if entry.get("title") and score < 0.6:
                report.warn(where, f"DOI exists but its title differs: '{titles[0][:80]}'")
            else:
                report.info(where, "DOI found on Crossref")
        elif entry.get("title"):
            q = urllib.parse.quote(entry["title"])
            data = fetch(f"https://api.openalex.org/works?search={q}&per-page=1")
            hits = data.get("results") or []
            if hits and similar(hits[0].get("display_name"), entry["title"]) >= 0.8:
                report.info(where, f"found on OpenAlex (add doi: {hits[0].get('doi') or 'none listed'})")
            else:
                report.warn(where, "unverified: no DOI and no matching OpenAlex title (not proof that it is fake)")
        else:
            report.warn(where, "unverified: no DOI and no title")
    except Exception as e:  # network, HTTP 404 and bad JSON all leave the reference unverified
        code = getattr(e, "code", None)
        if code == 404:
            report.error(where, f"DOI {entry.get('doi')} not found on Crossref")
        else:
            report.warn(where, f"unverified: lookup failed ({type(e).__name__})")


def check_figures(root, docs, report):
    refs, captions, order = {}, {}, []
    for rel, lines in docs:
        for n, line, _ in lines:
            cap = CAPTION.match(line)
            if cap:
                captions.setdefault(int(cap.group(1)), f"{rel}:{n}")
            for m in IMAGE.finditer(line):
                target = m.group(1)
                if not re.match(r"[a-z]+://", target):
                    path = os.path.normpath(os.path.join(root, "manuscript", target))
                    if outside(path):
                        report.warn(f"{rel}:{n}", f"image outside the paper folder: {target}")
                    elif not os.path.exists(path):
                        report.error(f"{rel}:{n}", f"image file missing: {target}")
            body = line[cap.end():] if cap else line
            for m in re.finditer(r"\bFig(?:ure)?s?\.?\s*((?:\d+(?:\([a-z]\))?(?:\s*(?:,|and|–|-)\s*)?)+)", body):
                for num in re.findall(r"\d+", m.group(1)):
                    k = int(num)
                    refs.setdefault(k, f"{rel}:{n}")
                    if k not in order:
                        order.append(k)
    for k, where in sorted(refs.items()):
        if k not in captions:
            report.error(where, f"Fig. {k} is referenced but has no caption ('Fig. {k}. ...')")
    for k, where in sorted(captions.items()):
        if k not in refs:
            report.warn(where, f"Fig. {k} has a caption but the text never refers to it")
    if order != sorted(order):
        report.warn("manuscript", f"figures are first mentioned in the order {order}; IEEE numbers them in order of first mention")


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def check_figure_provenance(root, report):
    folder = os.path.join(root, "figures", "out")
    if not os.path.isdir(folder):
        return
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".json"):
            continue
        rel = "figures/out/" + name
        try:
            prov = json.loads(read(os.path.join(folder, name)))
        except (OSError, ValueError) as e:
            report.error(rel, f"cannot read: {e}")
            continue
        for path, digest in sorted(dict(prov.get("inputs") or {}, **({prov["script"]: prov.get("script_sha256")} if prov.get("script") else {})).items()):
            full = os.path.join(root, path)
            if outside(full):
                report.warn(rel, f"input {path} is outside the paper folder: not checked here")
            elif not os.path.isfile(full):
                report.error(rel, f"input {path} no longer exists")
            elif digest and sha256(full) != digest:
                report.warn(rel, f"{path} changed after the figure was drawn: rerun {prov.get('script', 'its script')}")


def check_manifest(root, report, rehash):
    path = os.path.join(root, "data", "MANIFEST.tsv")
    if not os.path.isfile(path):
        return
    for n, line in enumerate(read(path).splitlines(), 1):
        if not line.strip() or line.startswith("#") or line.startswith("path\t"):
            continue
        parts = line.rstrip("\n").split("\t")
        where = f"data/MANIFEST.tsv:{n}"
        if len(parts) < 3:
            report.error(where, "need path, bytes, sha256")
            continue
        full = os.path.expanduser(parts[0]) if os.path.isabs(os.path.expanduser(parts[0])) else os.path.join(root, parts[0])
        if outside(full) or outside(path):
            continue   # raw data outside the folder: the paper's own run (python3 tools/paper_check.py) checks it
        if not os.path.exists(full):
            report.warn(where, f"raw data not on this Mac: {parts[0]}")
            continue
        if os.path.isfile(full) and parts[1].strip().isdigit() and os.path.getsize(full) != int(parts[1]):
            report.error(where, f"{parts[0]} changed size since it was recorded (raw data must stay read-only)")
        elif rehash and os.path.isfile(full) and parts[2].strip() and sha256(full) != parts[2].strip():
            report.error(where, f"{parts[0]} changed since it was recorded (sha256 differs)")


def check(root, online=False, rehash=False, strict=False, fetch=http_json):
    report = Report()
    results = load_results(root, report)
    files = manuscript_files(root)
    if not files:
        report.warn("manuscript", "no manuscript/*.md yet")
    docs, cited, used = [], {}, set()
    for path in files:
        rel = os.path.relpath(path, root)
        lines = prose_lines(read(path))
        docs.append((rel, lines))
        used |= check_numbers(rel, lines, results, report, strict)
        for n, line, _ in lines:
            clean = TAG.sub(" ", line)
            for m in CITE.finditer(clean):
                if not m.group(1).startswith(CROSSREF_PREFIXES):
                    cited.setdefault(m.group(1), []).append(f"{rel}:{n}")
            for m in INTERP_OPEN.finditer(line):
                (report.error if strict else report.warn)(f"{rel}:{n}", "interpretation not yet approved by the author ([해석] → [해석✓])")
            for m in INTERP_REJECTED.finditer(line):
                report.error(f"{rel}:{n}", "interpretation rejected by the author ([해석✗]): rewrite the sentence and mark it [해석] again, or remove it")
            for m in PLACEHOLDER.finditer(TAG.sub(" ", line)):
                (report.error if strict else report.warn)(f"{rel}:{n}", f"open placeholder {m.group(0)}")
    check_citations(root, cited, report, online, fetch)
    check_figures(root, docs, report)
    check_figure_provenance(root, report)
    check_manifest(root, report, rehash)
    if results:
        report.info("results", f"{len(used & set(results))} of {len(results)} result values are used in the text")
    return report


def interpretations(root):
    """Open [해석] marks in prose: file, line, the sentence the mark ends (as written in the file) and which mark of that line it is."""
    out = []
    for path in manuscript_files(root):
        rel = os.path.relpath(path, root)
        raw = read(path).splitlines()
        # Marks found on the masked line (same positions): one inside inline code, math or a comment is not a card.
        for n, line, _ in prose_lines(read(path), mask=True):
            text = raw[n - 1]
            for k, m in enumerate(INTERP_OPEN.finditer(line)):
                # Sentence ends found on the masked line too; the sentence itself as written (the app matches it), shown without comments.
                start, head = 0, line[:m.start()].rstrip()
                for b in SENTENCE_END.finditer(head):
                    if b.end() < len(head) and not ABBREVIATION.search(head[:b.end()]):
                        start = b.end()
                sentence = text[start:m.start()].strip()
                shown = " ".join(re.sub(r"<!--.*?-->", " ", TAG.sub(lambda t: t.group(1), sentence)).split())
                out.append({"file": rel, "line": n, "index": k, "sentence": sentence, "shown": shown})
    return out


def export(root, out):
    """Manuscript with [[shown|id]] → shown and approved [해석✓] marks removed, one file for pandoc."""
    parts = []
    for path in manuscript_files(root):
        text = TAG.sub(lambda m: m.group(1), read(path))
        text = INTERP_DONE.sub("", text).replace(SKIP_LINE, "")
        parts.append(text.rstrip() + "\n")
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(parts))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("root", nargs="?", default=".")
    ap.add_argument("--online", action="store_true")
    ap.add_argument("--data", action="store_true")
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--export")
    ap.add_argument("--confined", action="store_true")
    ap.add_argument("--interpretations", action="store_true")
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root)
    global CONFINE
    CONFINE = os.path.realpath(root) if a.confined else None
    if a.interpretations:
        print(json.dumps(interpretations(root), ensure_ascii=False))
        return 0
    report = check(root, a.online, a.data, a.strict)
    print(json.dumps(report.items, ensure_ascii=False, indent=1) if a.json else report.text())
    if a.export:
        if report.errors:
            print("not exported: fix the errors first", file=sys.stderr)
            return 1
        export(root, os.path.join(root, a.export) if not os.path.isabs(a.export) else a.export)
        print("exported", a.export)
    return 1 if report.errors else 0


if __name__ == "__main__":
    sys.exit(main())
