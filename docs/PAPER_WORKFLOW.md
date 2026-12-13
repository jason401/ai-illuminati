# Paper projects (paper plan P0, 2026-12-09)

A paper is its own Git folder made from `tools/paper/template`: in the app with `create_project` kind `paper` (2026-12-11,
below), or by hand with `zsh tools/paper/new_paper.sh <folder>`. The AIs work in it through the usual file tools,
`project_run` and the paper skills.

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
Python for analysis: `~/.venvs/paper` (numpy, scipy, matplotlib, pandas, python-docx/pptx, h5py 3.16 built against brew hdf5).

App support from the pilot (P1): an outside MCP tool's base64 file (Drive `download_file_content`, e.g. a Slides deck
exported as PDF or PPTX) is kept in the chat folder's `downloads/mcp/` and named in the result (`MCPFiles`), so
`read_document` can read its pages and pictures. Only text answers that name a `mimeType` (or resource blobs) are
converted, and a symlinked `downloads` or `mcp` folder is refused.

## App features, stage 1 (2026-12-11, chat folder PAPER_PLAN.md §10)

1. **Paper project kind.** `create_project` kind `paper`: the bundled template (`Resources/paper`, a copy of `tools/paper`
   made by `build_app.sh`) and the three scripts become the first commit, then the code steps (private GitHub repository,
   push, a linked chat). An existing folder at location/name: a Git folder with origin is linked as it is (any folder name;
   without PAPER.md and manuscript/ the card says it becomes a plain project and paper_check does not run);
   any other folder gets only the template files it lacks and is committed, except ignored raw data (`*.mat`, `*.h5`,
   `data/raw/` …); a file over 50 MB or 500 MB in all stops before the card. The IEEE CSL is fetched once (best effort).
2. **paper_check after every answer.** In a paper project (PAPER.md + manuscript/), an answer that changed manuscript/,
   results/, figures/, sources/citations.tsv or data/MANIFEST.tsv makes the app run its own copy of paper_check (offline,
   `python3 -I`, never the folder's copy: the app runs outside the AI's sandbox). Errors go back to the same AI once, before
   the push; the counts (errors, [TBD], [해석], [ref?], citations without a quote) show under the answer, orange with
   "errors remain, so the work is not done" when errors are left. The next answer gets the errors of the last checked
   answer (answers in between keep no check), checked again first so a hand fix is not sent. A local model's work is
   checked and shown but not sent back to fix; a fix reply's `<needs-you>` becomes the turn's request.
3. **Citation evidence.** `tools/cite_evidence.py` (command `evidence`) lists cited papers without a page and quote and asks
   OpenAlex (by DOI, no key) for a free PDF: `sources/evidence.tsv` with quoted / oa_pdf / no_oa (근거 미확인) / no_doi /
   not_found. For oa_pdf the AI goes mendeley_pdf_check → mendeley_save_pdf → mendeley_pdf_search → citations.tsv (the app
   fetches the PDF, `PaperFetch`); no_oa stays listed until the author gives the PDF.
4. **Raw data manifest.** `tools/data_manifest.py <folders>` (command `manifest` reads `data/SOURCES.txt`) adds data files
   to `data/MANIFEST.tsv` with size, sha256 and what is inside (.mat v7.3 through h5py, older through scipy, .h5 datasets,
   .csv/.tsv columns and rows, .npy); without h5py/scipy it re-runs with `~/.venvs/paper/bin/python`. Known rows are never
   rewritten; `--rehash` reports a changed raw file and exits 1.
5. **Review meeting preset.** `convene_meeting` with `preset: "paper_review"`: the brief gets the three views (physics,
   experiment, skeptic) and the paper-review rules; the result tells the AI to save `reviews/<date>.md`, add a TODO per
   major finding and log it in PAPER.md.

## App features, stage 2 (2026-12-12, chat folder PAPER_PLAN.md §10 ⑥–⑨)

6. **PAPER.md in every answer.** A paper project's answer gets PAPER.md's `Status:` paragraph, `## Current stage` and
   `## Next steps` (cut short) after the project rules, so a new chat starts where the paper is. The template has a Current
   stage section and AGENTS.md asks the AI to keep the three current. A PAPER.md that is a link, or over 512 KB, is not read.
7. **Paper status in Project info.** The info tab of a paper project shows the current stage, next steps, the app's
   paper_check counts (errors, [TBD], [해석], rejected [해석], [ref?], citations without a quote), each claim of the Claims table
   with its evidence (orange "no evidence" when empty) and status, the Figures table, and how many [해석] sentences wait in
   the inbox; read off the main thread, again with Check again.
8. **[해석] approval cards.** `paper_check --interpretations` lists open marks in prose with the sentence each one ends
   (abbreviations like Fig. and Eq. do not end a sentence). The inbox has one row per paper with its first open sentence,
   on the Mac and on the iPhone (an Apply/Reject card there): Approve writes `[해석✓]`, Reject `[해석✗]`, which paper_check
   reports as an error ("rewrite or remove") so the next answer's fix round rewrites it. Only the mark changes and only when
   the sentence is still where it was listed (else the list is read again); the file is committed alone when it had no
   other change, otherwise left for the next answer's commit; nothing is pushed by the card; refused while an answer works
   in that paper. Listed again after an answer that changed the paper, at app start and after each decision.
9. **Word styles and refs.bib.** `tools/ieee_reference.py` (command `reference-docx`) turns pandoc's own reference.docx into
   IEEE journal styles: US letter, Times 10 pt, justified, two 3.5 in columns, small-caps centered section heads, italic
   subsection heads, bold 9 pt abstract, 8 pt captions and references (`--layout review`: one column, double spaced).
   `build_docx.sh` makes it on its first run when the folder has none, and never replaces one (`--force` to remake).
   Roman section numbers, a one-column title block and author footnotes are finished in Word after the freeze.
   `mendeley_bibtex` with `save: true` writes the export to the paper's `sources/mendeley.bib` (or the chat folder when no
   single paper project is writable), and `tools/bib_sync.py` (command `bib-sync`, `--write`) matches refs.bib entries by
   DOI or title + year: keys stay, Mendeley's bibliographic fields and `x-source = {mendeley}` are written, cited keys
   missing from refs.bib are added from the export, nothing is removed, and entries the library lacks are listed.

Small fixes with it: the IEEE CSL fetched for a new paper is written only before the first commit (a late download is
dropped instead of appearing afterwards), and a paper_review meeting keeps its preset on the meeting itself (a result
never read leaves nothing behind).
