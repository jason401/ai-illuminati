#!/bin/zsh
# Markdown master → build/<name>.docx, once, when the first full draft is frozen (after that Word is the master).
# Strict by default (no open [해석], [TBD], [ref?], untraced numbers). --draft: a marked draft for co-authors to read.
# Never overwrites a Word file: edits and tracked changes made in Word would be lost.
set -e
cd "${0:A:h}/.."
STRICT=(--strict); NAME=main
for a in "$@"; do if [[ $a == --draft ]]; then STRICT=(); else NAME=$a; fi; done
(( ${#STRICT} )) || NAME="${NAME}_DRAFT"
OUT="build/${NAME}.docx"
[[ -e $OUT ]] && { echo "exists: $OUT (rename or move it; this script never overwrites a Word file)" >&2; exit 1 }
/usr/bin/python3 -B tools/paper_check.py $STRICT --export build/main.md
# The IEEE journal styles (tools/ieee_reference.py) are made once when the folder has no reference.docx of its own.
[[ -f manuscript/reference.docx ]] || /usr/bin/python3 -B tools/ieee_reference.py >&2 || echo "note: no reference.docx; pandoc's default styles" >&2
REF=(); [[ -f manuscript/reference.docx ]] && REF=(--reference-doc manuscript/reference.docx)
CSL=(); [[ -f manuscript/ieee.csl ]] && CSL=(--csl manuscript/ieee.csl)
pandoc build/main.md --citeproc --bibliography manuscript/refs.bib $CSL $REF --resource-path manuscript -o "$OUT"
echo "$OUT"
