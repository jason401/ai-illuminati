#!/usr/bin/env python3
"""Brings manuscript/refs.bib in line with the author's Mendeley library (a mendeley_bibtex export).

  python3 tools/bib_sync.py [export.bib]           what would change (default export: sources/mendeley.bib)
  python3 tools/bib_sync.py [export.bib] --write   change refs.bib

The export comes from the app's mendeley_bibtex tool with save: true (a folder or one paper). Entries are matched by DOI,
else by title and year. A matched entry keeps its key (the manuscript cites it) and its other fields, and takes Mendeley's
bibliographic fields (authors, title, venue, year, volume, number, pages, DOI, publisher …) plus x-source = {mendeley}.
A key cited in manuscript/*.md that refs.bib lacks is added from the export when the export has it. Nothing is removed:
refs.bib entries the library does not have are listed as "not in Mendeley" (the paper-citation rule: cite only papers in
the library or checked by DOI). Standard library only.
"""
from __future__ import annotations

import argparse
import os
import re
import sys

FIELDS = ("author", "editor", "title", "journal", "booktitle", "year", "month", "volume", "number", "pages", "doi",
          "publisher", "address", "edition", "isbn", "school", "institution", "series", "chapter", "howpublished")
CITE = re.compile(r"(?<![\w.])@([A-Za-z][\w:\-]*[\w])")
SKIP = ("fig:", "tbl:", "eq:", "sec:")


class Entry:
    def __init__(self, kind, key, fields, start, end, partial=False):
        self.kind, self.key, self.fields, self.start, self.end = kind, key, fields, start, end   # fields: [(name, value)]
        self.partial = partial   # a field could not be read (a # concatenation, a macro): never rewritten

    def get(self, name):
        return next((v for n, v in self.fields if n.lower() == name), "")

    def text(self):
        return "@" + self.kind + "{" + self.key + ", " + ", ".join(f"{n} = {{{v}}}" for n, v in self.fields) + "}"


def braced(text, i):
    """text[i] is '{' or '"': the value inside and the index after it."""
    if text[i] == '"':
        j = i + 1
        while j < len(text) and text[j] != '"':
            j += 2 if text[j] == "\\" else 1
        return text[i + 1:j], j + 1
    depth, j = 0, i
    while j < len(text):
        if text[j] == "\\":
            j += 2
            continue
        depth += {"{": 1, "}": -1}.get(text[j], 0)
        if depth == 0:
            return text[i + 1:j], j + 1
        j += 1
    raise ValueError("unbalanced braces")


def parse(text):
    """BibTeX entries in order (comments, @string and @preamble are skipped and kept as written)."""
    out, i = [], 0
    for m in re.finditer(r"@(\w+)\s*[{(]", text):
        if m.start() < i or m.group(1).lower() in ("comment", "string", "preamble"):
            continue
        try:
            body, end = braced(text, m.end() - 1) if text[m.end() - 1] == "{" else (None, None)
        except ValueError:
            continue
        if body is None:
            continue
        key, _, rest = body.partition(",")
        fields, j = [], 0
        while j < len(rest):
            f = re.compile(r"\s*([\w\-:]+)\s*=\s*").match(rest, j)
            if not f:
                break
            j = f.end()
            if j < len(rest) and rest[j] in '{"':
                value, j = braced(rest, j)
            else:
                v = re.compile(r"[^,]*").match(rest, j)
                value, j = v.group(0).strip(), v.end()
            fields.append((f.group(1), value.strip()))
            c = re.compile(r"\s*,?").match(rest, j)
            j = c.end()
        out.append(Entry(m.group(1), key.strip(), fields, m.start(), end, partial=bool(rest[j:].strip())))
        i = end
    return out


def doi(value):
    value = value.strip().lower()
    for prefix in ("https://doi.org/", "http://doi.org/", "https://dx.doi.org/", "http://dx.doi.org/", "doi:"):
        if value.startswith(prefix):
            value = value[len(prefix):]
    return value.strip()


def title_key(entry):
    title = re.sub(r"[^a-z0-9]", "", re.sub(r"\\[a-zA-Z]+|[{}]", "", entry.get("title")).lower())
    return (title, entry.get("year").strip()) if title else None


def cited(root):
    folder = os.path.join(root, "manuscript")
    keys = set()
    if os.path.isdir(folder):
        for name in sorted(os.listdir(folder)):
            if name.endswith(".md"):
                with open(os.path.join(folder, name), encoding="utf-8", errors="replace") as f:
                    text = re.sub(r"<!--.*?-->", "", f.read(), flags=re.S)
                keys |= {m.group(1) for m in CITE.finditer(re.sub(r"\[\[[^\]]*\]\]", " ", text)) if not m.group(1).startswith(SKIP)}
    return keys


def sync(refs_text, export_text, cited_keys):
    """→ (new refs.bib text, report lines)."""
    refs, library = parse(refs_text), parse(export_text)
    by_doi = {doi(e.get("doi")): e for e in library if e.get("doi")}
    by_title = {title_key(e): e for e in library if title_key(e)}
    report, replace, seen = [], {}, set()
    for entry in refs:
        if entry.partial:
            report.append(f"left as written: {entry.key} (a field written with # or a macro could not be read; check it by hand)")
            continue
        found = by_doi.get(doi(entry.get("doi"))) if entry.get("doi") else None
        if not found and (same := by_title.get(title_key(entry))):
            # Same title and year but two different DOIs: two papers (or a wrong DOI), never merged.
            if entry.get("doi") and same.get("doi") and doi(entry.get("doi")) != doi(same.get("doi")):
                report.append(f"DOI differs: {entry.key} has {entry.get('doi')}, Mendeley's {same.key} has {same.get('doi')} — check which is right")
                continue
            found = same
        if not found:
            report.append(f"not in Mendeley: {entry.key}" + (f" (doi {entry.get('doi')})" if entry.get("doi") else "")
                          + " — add it to the library or keep it only if its DOI was checked")
            continue
        seen.add(id(found))
        fields, changed = list(entry.fields), []
        for name in FIELDS + ("x-source",):
            value = "mendeley" if name == "x-source" else found.get(name)
            if not value:
                continue
            i = next((k for k, (n, _) in enumerate(fields) if n.lower() == name), None)
            if name == "doi":
                value = doi(value)
                if i is not None and doi(fields[i][1]) == value:
                    continue
            if i is None:
                fields.append((name, value)); changed.append(name)
            elif fields[i][1] != value:
                fields[i] = (fields[i][0], value); changed.append(name)
        if changed:
            replace[entry.start] = (entry, Entry(entry.kind, entry.key, fields, entry.start, entry.end))
            report.append(f"updated {entry.key}: {', '.join(changed)}")
    have = {e.key for e in refs}
    added = []
    for key in sorted(cited_keys - have):
        source = next((e for e in library if e.key == key), None)
        if source is None:
            report.append(f"cited but in neither refs.bib nor the export: {key}")
            continue
        fields = [(n, doi(v) if n.lower() == "doi" else v) for n, v in source.fields if n.lower() in FIELDS] + [("x-source", "mendeley")]
        added.append(Entry(source.kind, key, fields, 0, 0).text())
        report.append(f"added {key} (cited in the manuscript, from Mendeley)")
    out, last = [], 0
    for start in sorted(replace):
        old, new = replace[start]
        out.append(refs_text[last:old.start]); out.append(new.text()); last = old.end
    out.append(refs_text[last:])
    text = "".join(out)
    if added:
        text = text.rstrip("\n") + ("\n" if text.strip() else "") + "\n".join(added) + "\n"
    return text, report


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("export", nargs="?", default="sources/mendeley.bib")
    ap.add_argument("--root", default=".")
    ap.add_argument("--write", action="store_true")
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root)
    export = a.export if os.path.isabs(a.export) else os.path.join(root, a.export)
    refs_path = os.path.join(root, "manuscript", "refs.bib")
    if not os.path.isfile(export):
        print(f"no export at {a.export}: call mendeley_bibtex with save: true (a folder_id or document_id) first", file=sys.stderr)
        return 1
    with open(export, encoding="utf-8", errors="replace") as f:
        export_text = f.read()
    refs_text = ""
    if os.path.isfile(refs_path):
        with open(refs_path, encoding="utf-8", errors="replace") as f:
            refs_text = f.read()
    text, report = sync(refs_text, export_text, cited(root))
    for line in report:
        print(line)
    if text != refs_text and a.write:
        with open(refs_path, "w", encoding="utf-8") as f:
            f.write(text)
        print("wrote manuscript/refs.bib")
    elif text != refs_text:
        print("dry run: add --write to change manuscript/refs.bib")
    else:
        print("refs.bib already matches the export")
    return 0


if __name__ == "__main__":
    sys.exit(main())
