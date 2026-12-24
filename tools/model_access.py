#!/usr/bin/env python3
"""Count direct model references by scope and Swift file (P0-2)."""
import re
from pathlib import Path

from check_module_dependencies import code_only

ROOT = Path(__file__).resolve().parents[1]


def model_counts(root=ROOT):
    scopes = {}
    for number, line in enumerate((root / "tools/model_access.txt").read_text().splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 3 or not all(field.strip() for field in fields):
            raise ValueError(f"tools/model_access.txt:{number}: expected scope<TAB>regex<TAB>reason")
        scope, pattern, _ = fields
        scopes.setdefault(scope, []).append(re.compile(pattern))

    for scope, patterns in scopes.items():
        files = (root / scope).glob("*.swift") if (root / scope).is_dir() else root.glob(scope)
        counts = {}
        for path in sorted(files):
            code = code_only(path.read_text())
            counts[path.name] = sum(1 for pattern in patterns for _ in pattern.finditer(code))
        yield scope, counts


def model_report(root=ROOT):
    for scope, counts in model_counts(root):
        if not counts:
            yield f"G8 {scope}: no Swift files"
            continue
        files = ", ".join(f"{name}={n}" for name, n in counts.items() if n)
        yield f"G8 {scope}: {sum(counts.values())}" + (f" ({files})" if files else "")


if __name__ == "__main__":
    for line in model_report():
        print(line)
