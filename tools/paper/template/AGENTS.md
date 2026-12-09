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
- Python for analysis and figures: `~/.venvs/paper/bin/python` (numpy, scipy, matplotlib, pandas, python-docx, python-pptx;
  no h5py yet, so read MATLAB v7.3 files through the MATLAB MCP). MATLAB code runs through the MATLAB MCP.
- Analysis scripts in `analysis/` write `results/`; figure scripts in `figures/` read only `results/` and save
  through `figures/_style.py` (`save(fig, name, inputs=[...])`), which records provenance.
- Look at every rendered PNG before reporting it (labels, overlaps, units, colorbar ranges, width).
- Mark every interpretation sentence `[해석]`; only the author turns it into `[해석✓]`.
- Cite only papers that are in the author's Mendeley library or whose DOI you checked; never from memory.
  Missing reference: write `[ref?]` and list it in PAPER.md open questions.
- Separate established fact, theory prediction, assumption and speculation in the text and in replies.
- Log AI work in `AI_USE.md` (date, part, tool, what it did).
- Before reporting a round: run `python3 tools/paper_check.py` (registered as `test`) and fix its errors.
- Manuscript master is Markdown until the first full draft is frozen with `tools/build_docx.sh`;
  after that the Word file is the master and changes go in as tracked changes. Never convert back.
- Skills for each step: paper-setup, paper-figure, paper-citation, paper-review.
