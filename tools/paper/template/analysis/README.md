# Analysis

Scripts here read raw data (paths from data/MANIFEST.tsv) or theory inputs and write results/<name>.json.
Every number in the manuscript comes from results/*.json, written as [[shown text|<name>.<key>]].
A value: a number, or {"value": x, "unit": "mm", "tol": 0.01, "how": "..."} (tol = allowed |text − value|;
without it the text must round to the value). Keys starting with "_" are notes, not values.
Slow steps (FEM export parsing, big scans) cache their output under build/cache and are not committed.
