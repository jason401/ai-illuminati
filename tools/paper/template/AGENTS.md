# Rules for AI agents in this paper project

This folder is one paper. `PAPER.md` is the state of the paper: read it first, every session.

## Sources of truth
- `PAPER.md`: target, claims C1…Cn with their evidence, decisions, open questions. The author approves it.
  Do not change Claims, Story or Decisions without the author's words in this chat; propose changes instead.
- `results/*.json`: the only source of numbers in the manuscript. Write numbers as `[[shown|file.key]]`.
- `sources/*.md`: one card per earlier paper, deck, draft or note. A `do-not-cite` card's numbers never enter the text.
- `sources/citations.tsv`: for each citation, the page and quote that support it.
- Raw data is read only and stays outside Git; `data/MANIFEST.tsv` records it.

## Work rules
- Python for analysis and figures: `~/.venvs/paper/bin/python` (numpy, scipy, matplotlib, pandas, h5py for MATLAB v7.3,
  python-docx, python-pptx). MATLAB code runs through the MATLAB MCP.
- Raw data: find it in the readable folders, then `python3 tools/data_manifest.py <folder>` (or list the folders in
  `data/SOURCES.txt` and use the `manifest` command) adds path, size, sha256 and the variables inside to `data/MANIFEST.tsv`.
- Analysis scripts in `analysis/` write `results/`; figure scripts in `figures/` read only `results/` and save
  through `figures/_style.py` (`save(fig, name, inputs=[...])`), which records provenance.
- Look at every rendered PNG before reporting it (labels, overlaps, units, colorbar ranges, width).
- Mark every interpretation sentence `[해석]`; only the author turns it into `[해석✓]`.
- Cite only papers that are in the author's Mendeley library or whose DOI you checked; never from memory.
  Evidence: `python3 tools/cite_evidence.py` (command `evidence`) writes `sources/evidence.tsv`. For each `oa_pdf` row:
  mendeley_pdf_check with the DOI → mendeley_save_pdf → mendeley_pdf_search for the sentence → add key, page, quote,
  claim to `sources/citations.tsv`. `no_oa` rows stay "근거 미확인" (unverified) until the author gives the PDF.
  Missing reference: write `[ref?]` and list it in PAPER.md open questions.
- Separate established fact, theory prediction, assumption and speculation in the text and in replies.
- Log AI work in `AI_USE.md` (date, part, tool, what it did).
- Before reporting a round: run `python3 tools/paper_check.py` (registered as `test`) and fix its errors. The app also runs
  its own copy after every answer that changes manuscript/, results/, figures/ or the citation and data lists, and sends
  remaining errors back; work with errors left is not done.
- Reviews: convene_meeting with preset `paper_review` (physics, experiment, skeptic); save the result in `reviews/`.
- Manuscript master is Markdown until the first full draft is frozen with `tools/build_docx.sh`;
  after that the Word file is the master and changes go in as tracked changes. Never convert back.
- Skills for each step: paper-setup, paper-figure, paper-citation, paper-review.
