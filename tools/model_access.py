#!/usr/bin/env python3
"""Count direct model references by scope and Swift file (P0-2); rows marked `fail` are locked (B9)."""
import re
from pathlib import Path

from check_module_dependencies import code_only, module_swift_files

ROOT = Path(__file__).resolve().parents[1]


def model_rules(root=ROOT):
    """scope -> [(regex, locked)]: `scope<TAB>regex<TAB>reason[<TAB>fail]`."""
    scopes = {}
    for number, line in enumerate((root / "tools/model_access.txt").read_text().splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) not in (3, 4) or not all(field.strip() for field in fields) or fields[3:] not in ([], ["fail"]):
            raise ValueError(f"tools/model_access.txt:{number}: expected scope<TAB>regex<TAB>reason[<TAB>fail]")
        scope, pattern = fields[:2]
        try:
            regex = re.compile(pattern)
        except re.error as error:
            raise ValueError(f"tools/model_access.txt:{number}: {error}") from error
        scopes.setdefault(scope, []).append((regex, len(fields) == 4))
    return scopes


def model_matches(root=ROOT):
    """scope -> {file: (all references, references to locked rows)}."""
    for scope, rules in model_rules(root).items():
        base = root / scope
        is_dir = base.is_dir()
        files = module_swift_files(base) if is_dir else sorted(p for p in root.glob(scope) if p.is_file())
        counts = {}
        for path in files:
            code = code_only(path.read_text())
            found = [(locked, sum(1 for _ in regex.finditer(code))) for regex, locked in rules]
            key = path.relative_to(base).as_posix() if is_dir else path.name
            counts[key] = (sum(n for _, n in found), sum(n for locked, n in found if locked))
        yield scope, counts


def model_counts(root=ROOT):
    for scope, counts in model_matches(root):
        yield scope, {name: n for name, (n, _) in counts.items()}


def model_report(root=ROOT):
    """(warnings, failures): every scope's count, and the locked rows' references."""
    warnings, failures, total = [], [], 0
    for scope, counts in model_matches(root):
        if not counts:
            warnings.append(f"G8 {scope}: no Swift files")
            continue
        files = ", ".join(f"{name}={n}" for name, (n, _) in counts.items() if n)
        subtotal = sum(n for n, _ in counts.values())
        total += subtotal
        warnings.append(f"G8 {scope}: {subtotal}" + (f" ({files})" if files else ""))
        locked = ", ".join(f"{name}={n}" for name, (_, n) in counts.items() if n)
        if locked:
            failures.append(f"G8 {scope} is locked to ModelHub but reaches models directly: {locked} "
                            "(tools/model_access.txt; check with python3 tools/model_access.py)")
    warnings.append(f"G8 total: {total}")
    return warnings, failures


if __name__ == "__main__":
    warnings, failures = model_report()
    for line in warnings + failures:
        print(line)
