#!/usr/bin/env python3
"""Evidence worklist: which cited papers still need a quote and page, and which have a free PDF (OpenAlex, no key).

  python3 tools/cite_evidence.py [root]            look up each unquoted DOI on OpenAlex, write sources/evidence.tsv
  python3 tools/cite_evidence.py --offline         only list what lacks a quote (no network)

sources/evidence.tsv (rewritten each run): key, doi, status, pdf_url, title. status:
  quoted     sources/citations.tsv has its page and quote
  oa_pdf     OpenAlex names a free PDF: mendeley_pdf_check (doi) → mendeley_save_pdf → mendeley_pdf_search for the
             sentence → add key, page, quote, claim to sources/citations.tsv
  no_oa      근거 미확인 (unverified): no free PDF; needs the author's copy. Keep the citation marked, never invent a quote.
  no_doi     no DOI in refs.bib: add it (Mendeley or Crossref) and run again
  not_found  OpenAlex does not know the DOI: check it
Only papers cited in manuscript/*.md are listed. Exit 0; the list is the result.
"""
from __future__ import annotations

import argparse
import os
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import paper_check as pc  # noqa: E402  (same folder: tools/)

STATUSES = ("quoted", "oa_pdf", "no_oa", "no_doi", "not_found")


def cited_keys(root):
    keys = []
    for path in pc.manuscript_files(root):
        for _, line, _ in pc.prose_lines(pc.read(path)):
            for m in pc.CITE.finditer(pc.TAG.sub(" ", line)):
                key = m.group(1)
                if not key.startswith(pc.CROSSREF_PREFIXES) and key not in keys:
                    keys.append(key)
    return keys


def openalex(doi, fetch):
    """(status, pdf_url, title) for one DOI."""
    try:
        data = fetch("https://api.openalex.org/works/doi:" + urllib.parse.quote(doi.lower(), safe="/"))
    except Exception as e:  # 404 and network errors alike: the DOI is not confirmed
        return ("not_found", "", str(e)[:80])
    best = data.get("best_oa_location") or {}
    oa = data.get("open_access") or {}
    url = best.get("pdf_url") or ""
    if not url:
        for loc in data.get("locations") or []:
            if loc.get("is_oa") and loc.get("pdf_url"):
                url = loc["pdf_url"]
                break
    if not url and oa.get("is_oa") and (oa.get("oa_url") or "").lower().endswith(".pdf"):
        url = oa["oa_url"]
    return ("oa_pdf" if url else "no_oa", url, (data.get("title") or data.get("display_name") or "")[:200])


def worklist(root, online=True, fetch=pc.http_json):
    bib = pc.parse_bib(os.path.join(root, "manuscript", "refs.bib"))
    evidence = pc.read_evidence(root)
    rows = []
    for key in cited_keys(root):
        entry = bib.get(key) or {}
        doi = (entry.get("doi") or "").strip()
        title = entry.get("title") or ""
        if key in evidence and any(len(r) > 1 and r[1].strip() for r in evidence[key]):
            rows.append((key, doi, "quoted", "", title))
        elif not doi:
            rows.append((key, "", "no_doi", "", title))
        elif not online:
            rows.append((key, doi, "no_oa", "", title + " (not looked up: --offline)"))
        else:
            status, url, found = openalex(doi, fetch)
            rows.append((key, doi, status, url, title or found))
    return rows


def write(root, rows):
    path = os.path.join(root, "sources", "evidence.tsv")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    clean = lambda s: str(s).replace("\t", " ").replace("\n", " ")
    with open(path, "w", encoding="utf-8") as f:
        f.write("# Written by tools/cite_evidence.py; status: " + ", ".join(STATUSES) + "\n")
        f.write("key\tdoi\tstatus\tpdf_url\ttitle\n")
        for row in rows:
            f.write("\t".join(clean(x) for x in row) + "\n")
    return path


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("root", nargs="?", default=".")
    ap.add_argument("--offline", action="store_true")
    a = ap.parse_args(argv)
    root = os.path.abspath(a.root)
    rows = worklist(root, online=not a.offline)
    path = write(root, rows)
    count = {s: sum(1 for r in rows if r[2] == s) for s in STATUSES}
    for key, doi, status, url, _ in rows:
        if status != "quoted":
            print(f"{status:9} @{key} {doi} {url}".rstrip())
    print(f"cite_evidence: {len(rows)} cited · " + " · ".join(f"{s} {n}" for s, n in count.items()) + f" → {os.path.relpath(path, root)}")
    if count["no_oa"] or count["not_found"]:
        print("근거 미확인 (unverified): no_oa/not_found papers need the author's PDF; keep them listed, never invent a quote.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
