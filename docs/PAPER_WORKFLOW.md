# Paper projects (paper plan P0, 2026-12-09)

A paper is its own Git folder made from `tools/paper/template` with `zsh tools/paper/new_paper.sh <folder>`. Nothing in the
app depends on it yet; the AIs work in it through the usual file tools, `project_run` and the paper skills.

| file | what it holds |
|---|---|
| `PAPER.md` | target, story, claims C1…Cn with evidence, figures, decisions, open questions, change log (the author approves it) |
| `AGENTS.md`, `CLAUDE.md` | rules for every AI in the paper folder |
| `sources/*.md`, `sources/citations.tsv` | one card per deck, draft, paper or note; the page and quote behind each citation |
| `data/MANIFEST.tsv` | raw data path, size, sha256 (raw data stays outside Git, read only) |
| `analysis/` → `results/*.json` | the only source of numbers in the text: `[[0.74 mm|theory.T250.d3db_mm]]` |
| `figures/*.py` + `_style.py` | read results only; `save()` writes PDF/PNG and the provenance JSON |
| `illustrations/` | schematics as code (SVG), rendered with rsvg-convert |
| `manuscript/main.md`, `refs.bib`, `ieee.csl` | Markdown master until the first full draft; `tools/build_docx.sh` makes the Word file once (strict check; `--draft` for a marked reading copy; never overwrites a .docx) |
| `AI_USE.md`, `reviews/` | AI-use log for the journal's disclosure; reviewer-style reviews |

`tools/paper_check.py` (stdlib only; `.ai-illuminati.json` registers it as `test`): numbers against results (rounding or `tol`,
units), unknown result ids, numbers with units and no id (warning; error with `--strict`; `−3 dB`-style thresholds and
`<!-- untraced-ok -->` lines skipped), citation keys against refs.bib, missing quotes in citations.tsv, figure captions,
references and first-mention order, missing image files, figures drawn from changed inputs, raw data size (`--data`: sha256),
open `[해석]` and `[TBD]`/`[ref?]` marks, and with `--online` DOI and title lookups on Crossref and OpenAlex (no key; a miss
is "unverified", a Crossref 404 an error). `--export` writes the manuscript without the marks for pandoc. Tests:
`tools/tests/test_paper_check.py` (run_mode2 stage 6).

Skills (global, in the app's skills folder): paper-setup, paper-figure, paper-citation, paper-review.
Python for analysis: `~/.venvs/paper` (numpy, scipy, matplotlib, pandas, python-docx/pptx; no h5py on Python 3.15 yet).

App support from the pilot (P1): an outside MCP tool's base64 file (Drive `download_file_content`, e.g. a Slides deck
exported as PDF or PPTX) is kept in the chat folder's `downloads/mcp/` and named in the result (`MCPFiles`), so
`read_document` can read its pages and pictures. Only text answers that name a `mimeType` (or resource blobs) are
converted, and a symlinked `downloads` or `mcp` folder is refused.
