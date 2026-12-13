#!/bin/zsh
# Make a paper project from tools/paper/template: zsh tools/paper/new_paper.sh <folder> (docs/PAPER_WORKFLOW.md).
# Copies the template and the paper scripts, fetches the IEEE citation style, and makes the first Git commit.
set -e
(( $# == 1 )) || { echo "use: zsh tools/paper/new_paper.sh <new folder>" >&2; exit 2 }
HERE=${0:A:h}; DEST=${1:A}
[[ -e $DEST && -n $(ls -A "$DEST" 2>/dev/null) ]] && { echo "not empty: $DEST" >&2; exit 1 }
mkdir -p "$DEST"
cp -R "$HERE/template/." "$DEST/"
cp "$HERE/paper_check.py" "$HERE/cite_evidence.py" "$HERE/data_manifest.py" "$HERE/ieee_reference.py" "$HERE/bib_sync.py" "$DEST/tools/"
# CSL style (CC BY-SA 3.0, citation-style-language/styles); without it pandoc uses its default style.
curl -fsSL -o "$DEST/manuscript/ieee.csl" https://raw.githubusercontent.com/citation-style-language/styles/master/ieee.csl \
  || echo "note: ieee.csl not downloaded; add it to manuscript/ later" >&2
cd "$DEST"
if [[ ! -d .git ]]; then git init -q -b main; fi
git add -A && git commit -qm "Paper project from AI Illuminati template" && echo "made $DEST"
