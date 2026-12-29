#!/usr/bin/env python3
"""Module guards (docs/MODULES.md "Rules"). Run through tools/check_modules.sh.

fast                 G2-G9 and S3 sizes from the files alone (no compiler); G1 is check_module_dependencies.py.
slow MODULES TMP [CACHE]  S1 public API snapshots, S2 boundary files on modules built by build_modules.sh, and S3 again;
                     CACHE is the compiler module cache (default TMP/guard-cache; run_mode2 passes its shared one).
sizes [--lower]      S3's file sizes against tools/size_limits.txt (module shares shown only); --lower lowers its ceilings after code shrinks.
snapshot MODULES     writes docs/api/<Module>.txt from built modules (after a reviewed public change).
guard                prints the lines of tools/module_guard.sha256 for the current files.
"""
import difflib
import glob
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from check_module_dependencies import code_only, module_swift_files  # noqa: E402
from model_access import model_report  # noqa: E402
from affected_tests import check as test_map_problems  # noqa: E402

MODULES = ROOT / "app/modules"
GUARD = ROOT / "tools/module_guard.sha256"
# The guard devices themselves (G7): changing one shows up as a hash change in the same commit.
GUARDED = ["tools/check_modules.sh", "tools/check_modules.py", "tools/check_module_dependencies.py",
           "tools/model_access.py", "tools/model_access.txt", "tools/tests/test_model_access.py",
           "tools/tests/test_module_dependencies.py", "tools/module_graph.txt", "tools/module_extensions.txt",
           "tools/build_modules.sh", "tools/setup_dev.sh", ".githooks/pre-commit", ".githooks/pre-push",
           "tools/affected_tests.py", "tools/size_limits.txt", "tools/tests/test_size_limits.py",
           "tools/tests/test_own_extensions.py", "tools/parts_discussion.txt",
           "tools/tests/test_parts_discussion.py"]
MODE2 = "tools/tests/run_mode2.sh"
BLOCK = re.compile(r"^# >>> module checks.*?^# <<< module checks[^\n]*$", re.M | re.S)
MODE2_BLOCKS = 2
warnings, failures = [], []


def modules():
    return sorted(p.name for p in MODULES.iterdir() if p.is_dir())


def contract(name):
    return ROOT / "tools/tests" / (name.removeprefix("AI").lower() + "_contract.swift")


def rows(path):
    return [line for line in path.read_text().splitlines() if line.strip() and not line.lstrip().startswith("#")]


def section(text, heading):
    """The text under a `## heading` line, up to the next `## `."""
    match = re.search(r"^## " + re.escape(heading) + r"[^\n]*\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    return match.group(1) if match else None


def g2_required_files():
    for name in modules():
        folder = MODULES / name
        if not (folder / "dependencies").is_file():
            failures.append(f"G2 {name}: no dependencies file (an empty one means none)")
        if not contract(name).is_file():
            failures.append(f"G2 {name}: no contract test {contract(name).relative_to(ROOT)}")
        boundary = folder / "boundary"
        if not boundary.is_file():
            failures.append(f"G2 {name}: no boundary file")
        elif not rows(boundary) and "# none:" not in boundary.read_text():
            failures.append(f"G2 {name}: boundary has no check and no `# none: <reason>` line")
        if not (ROOT / "docs/api" / f"{name}.txt").is_file():
            failures.append(f"G2 {name}: no API snapshot docs/api/{name}.txt")
    for path in sorted(glob.glob(str(ROOT / "tools/tests/*_contract.swift"))):
        stem = Path(path).stem.removesuffix("_contract")
        if not any(contract(name).stem.removesuffix("_contract") == stem for name in modules()):
            failures.append(f"G2 {Path(path).name}: a contract test with no module")


def g3_app_files():
    listed = {}
    for line in rows(ROOT / "tools/app_files.txt"):
        file, _, reason = line.partition(" ")
        if not reason.strip():
            failures.append(f"G3 tools/app_files.txt: {file} has no reason")
        listed[file] = reason
    found = {Path(p).name for p in glob.glob(str(ROOT / "app/macos/*.swift"))}
    for file in sorted(found - set(listed)):
        failures.append(f"G3 app/macos/{file}: not in tools/app_files.txt (does it belong in a module? AGENTS.md \"Module rules\")")
    for file in sorted(set(listed) - found):
        failures.append(f"G3 tools/app_files.txt: {file} is listed but missing")


OWNED = re.compile(r"^(?:@\w+(?:\([^)]*\))?[ \t]+)*(?:public|open)[ \t]+(?:(?:final|indirect)[ \t]+)*"
                   r"(?:class|struct|enum|protocol|actor|typealias)[ \t]+([A-Z]\w*)", re.M)
EXTENSION = re.compile(r"^[ \t]*(?:@\w+[ \t]+)*(?:(?:public|private|fileprivate|internal)[ \t]+)?extension[ \t]+([A-Z]\w*(?:\.[A-Z]\w*)*)", re.M)
OWN_GUARDED = {("AIChat", "Discussion")}


def own_extension_problems(root):
    """Ratchet for extensions of a module's own type (tools/module_extensions.txt `own` rows). Every violation fails."""
    failed, own_allowed, targets = [], set(), set()
    for line in rows(root / "tools/module_extensions.txt"):
        parts = line.split("\t")
        if parts[0] != "own":
            continue
        if len(parts) != 4 or not parts[1].strip() or not parts[2].strip() or not parts[3].strip():
            failed.append(f"G4 tools/module_extensions.txt: `{line}` needs own<TAB>file<TAB>type<TAB>reason")
            continue
        rel, typ = parts[1].strip(), parts[2].strip()
        segs = rel.split("/")
        if (not rel.startswith("app/modules/") or len(segs) < 4 or not rel.endswith(".swift")
                or any(s in ("", ".", "..") for s in segs)):
            failed.append(f"G4 tools/module_extensions.txt: `{rel}` is not a module Swift file")
            continue
        if (rel, typ) in own_allowed:
            failed.append(f"G4 tools/module_extensions.txt: own {rel} {typ} is listed twice")
            continue
        own_allowed.add((rel, typ))
        targets.add((segs[2], typ))
    for mod, typ in OWN_GUARDED:
        if (root / "app/modules" / mod).is_dir():
            targets.add((mod, typ))
    for mod, typ in sorted(targets):
        pattern = re.compile(
            r"(?<![.`A-Za-z0-9_])extension\s+(?:" + re.escape(mod) + r"\s*\.\s*)?" + re.escape(typ) + r"\b(?!\s*\.)"
        )
        allowed_here = {rel for rel, t in own_allowed if t == typ and rel.split("/")[2] == mod}
        found_files = set()
        mod_dir = root / "app/modules" / mod
        for path in module_swift_files(mod_dir):
            rel = str(path.relative_to(root))
            text = code_only(path.read_text())
            matches = list(pattern.finditer(text))
            if not matches:
                continue
            found_files.add(rel)
            if rel not in allowed_here:
                for match in matches:
                    line = text.count("\n", 0, match.start()) + 1
                    failed.append(
                        f"G4 {rel}:{line}: extension {typ} in {mod} is outside the own allowlist in "
                        "tools/module_extensions.txt; put new logic in its own type instead of extending it"
                    )
        for rel in sorted(allowed_here - found_files):
            if not (root / rel).is_file():
                failed.append(f"G4 tools/module_extensions.txt: own {rel} ({typ}) is listed but missing; remove its line")
            else:
                failed.append(f"G4 tools/module_extensions.txt: own {rel} no longer has extension {typ}; remove its line")
    return failed


def g4_extensions():
    """Another module's type extended outside it (warning), plus own-module extension ratchets (failure)."""
    owner = {}
    for name in modules():
        for file in module_swift_files(MODULES / name):
            for typ in OWNED.findall(code_only(file.read_text())):
                owner.setdefault(typ, set()).add(name)
    allowed = set()
    for line in rows(ROOT / "tools/module_extensions.txt"):
        parts = line.split("\t")
        if parts[0] == "own":
            continue
        if len(parts) < 3 or not parts[2].strip():
            failures.append(f"G4 tools/module_extensions.txt: `{line}` needs file<TAB>type<TAB>reason")
        allowed.add(tuple(parts[:2]))
    app_dir = ROOT / "app/macos"
    files = sorted(
        ([p for p in app_dir.glob("*.swift") if p.is_file()] if app_dir.is_dir() else [])
        + [p for name in modules() for p in module_swift_files(MODULES / name)]
    )
    for path in files:
        rel = str(Path(path).relative_to(ROOT))
        mine = rel.split("/")[2] if rel.startswith("app/modules/") else None
        text = code_only(Path(path).read_text())
        for match in EXTENSION.finditer(text):
            # `extension AIChat.Discussion` names the module first: the type is the next part.
            parts = match.group(1).split(".")
            typ = parts[1] if len(parts) > 1 and parts[0] in modules() else parts[0]
            if typ in owner and mine not in owner[typ] and (rel, typ) not in allowed:
                line = text.count("\n", 0, match.start()) + 1
                warnings.append(f"G4 {rel}:{line}: extension of {typ} ({'/'.join(sorted(owner[typ]))}) outside its module; "
                                "put the logic in its module, or list it with a reason in tools/module_extensions.txt")
    failures.extend(own_extension_problems(ROOT))


def g5_testable():
    files = glob.glob(str(ROOT / "app/macos/*.swift")) + glob.glob(str(ROOT / "tools/tests/*_contract.swift"))
    for path in sorted(files):
        if re.search(r"@testable\b", code_only(Path(path).read_text())):
            failures.append(f"G5 {Path(path).relative_to(ROOT)}: @testable import (app files and contracts see public names only)")


def g6_documents():
    found = set(modules())
    agents = section((ROOT / "AGENTS.md").read_text(), "Module rules")
    if agents is None:
        failures.append("G6 AGENTS.md: no \"## Module rules\" section")
    else:
        named = set(re.findall(r"`(AI[A-Z]\w*)`", agents))
        if named != found:
            failures.append(f"G6 AGENTS.md \"Module rules\" names {sorted(named)}, the folders are {sorted(found)}")
        if len(agents) > 2000:
            failures.append(f"G6 AGENTS.md \"Module rules\" is {len(agents)} characters (at most 2000)")
    # CLAUDE.md is kept out of Git here (.git/info/exclude), so a fresh clone may have none.
    size = sum(len((ROOT / f).read_text()) for f in ["AGENTS.md", "CLAUDE.md"] if (ROOT / f).exists())
    if size > 25000:
        failures.append(f"G6 AGENTS.md + CLAUDE.md are {size} characters (at most 25000 of the 30000 the app passes on)")
    mapped = section((ROOT / "docs/MODULES.md").read_text(), "Module map")
    if mapped is None:
        failures.append("G6 docs/MODULES.md: no \"## Module map\" section")
    else:
        named = set(re.findall(r"^### (AI[A-Z]\w*)", mapped, re.M))
        if named != found:
            failures.append(f"G6 docs/MODULES.md \"Module map\" has sections for {sorted(named)}, the folders are {sorted(found)}")
    # tools/test_map.txt (run_mode2.sh --affected) names every test its module's rows here name, and only real tests.
    failures.extend(f"G6 {problem}" for problem in test_map_problems())


def guard_lines():
    lines = []
    for rel in GUARDED:
        path = ROOT / rel
        digest = hashlib.sha256(path.read_bytes()).hexdigest() if path.exists() else "missing"
        lines.append(f"{digest}  {rel}")
    blocks = BLOCK.findall((ROOT / MODE2).read_text())
    digest = hashlib.sha256("\n".join(blocks).encode()).hexdigest() if len(blocks) == MODE2_BLOCKS else f"{len(blocks)}-blocks"
    lines.append(f"{digest}  {MODE2}#module-checks")
    return lines


def g7_guard():
    want = GUARD.read_text().splitlines() if GUARD.exists() else []
    want = [line for line in want if line and not line.startswith("#")]
    changed = [line.split("  ", 1)[1] for line in guard_lines() if line not in want]
    if changed:
        failures.append(f"G7 guard devices changed: {', '.join(changed)}. A guard change needs the user's approval; then "
                        "`zsh tools/check_modules.sh guard > tools/module_guard.sha256` in the same commit")


def g8_model_access():
    """Track migration to ModelHub: counts warn, rows marked `fail` (scopes already at 0) fail."""
    try:
        counted, locked = model_report(ROOT)
    except (ValueError, OSError) as error:
        failures.append(f"G8 {error}")
        return
    warnings.extend(counted)
    failures.extend(locked)


PARTS_LIST = "tools/parts_discussion.txt"
PARTS_DIR = "app/modules/AIChat/Parts"
DISCUSSION_WORD = re.compile(r"\bDiscussion\b")
# ChatParts.swift rule (d): any import form, e.g. `@preconcurrency import SwiftUI`, `import struct SwiftUI.Color`.
PARTS_SWIFTUI = re.compile(r"\bimport\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?`?SwiftUI`?(?!\w)")


def parts_discussion_problems(root):
    """Ratchet for `Discussion` word counts in AIChat part files (tools/parts_discussion.txt) and no SwiftUI import
    there. Every violation fails."""
    list_path = root / PARTS_LIST
    if not list_path.is_file():
        return [f"G9 {PARTS_LIST}: missing"]
    failed, expected = [], {}
    for line in rows(list_path):
        parts = line.split("\t")
        if len(parts) != 3 or not parts[0].strip() or not parts[1].strip() or not parts[2].strip():
            failed.append(f"G9 {PARTS_LIST}: `{line}` needs file<TAB>count<TAB>memo")
            continue
        rel, count_str = parts[0].strip(), parts[1].strip()
        segs = rel.split("/")
        if (not rel.startswith(PARTS_DIR + "/") or len(segs) < 5 or not rel.endswith(".swift")
                or any(s in ("", ".", "..") for s in segs)):
            failed.append(f"G9 {PARTS_LIST}: `{rel}` is not a Swift file under {PARTS_DIR}/")
            continue
        if not re.fullmatch(r"\d+", count_str):
            failed.append(f"G9 {PARTS_LIST}: `{line}`: {count_str} is not a non-negative integer")
            continue
        if rel in expected:
            failed.append(f"G9 {PARTS_LIST}: {rel} is listed twice")
            continue
        expected[rel] = int(count_str)
    found = set()
    parts_dir = root / PARTS_DIR
    for path in module_swift_files(parts_dir):
        rel = str(path.relative_to(root))
        found.add(rel)
        code = code_only(path.read_text())
        if PARTS_SWIFTUI.search(code):
            failed.append(f"G9 {rel}: imports SwiftUI; parts in layers 1-3 must not (ChatParts.swift rule (d))")
        count = len(DISCUSSION_WORD.findall(code))
        if rel not in expected:
            failed.append(f"G9 {rel}: unlisted part file ({count} Discussion); add it to {PARTS_LIST}")
        elif count > expected[rel]:
            failed.append(
                f"G9 {rel}: {count} Discussion references, over allowed {expected[rel]} ({PARTS_LIST}); "
                "reduce Discussion coupling"
            )
        elif count < expected[rel]:
            failed.append(
                f"G9 {rel}: {count} Discussion references, under allowed {expected[rel]} ({PARTS_LIST}); "
                f"lower the number to {count} (ratchet)"
            )
    for rel in sorted(set(expected) - found):
        failed.append(f"G9 {PARTS_LIST}: {rel} is listed but missing; remove its line")
    return failed


def g9_parts_discussion():
    """Ratchet for Discussion references inside app/modules/AIChat/Parts/ (tools/parts_discussion.txt); no SwiftUI."""
    failures.extend(parts_discussion_problems(ROOT))


# Slow checks: on modules built by build_modules.sh.
def api(built, name, tmp, cache):
    out = Path(tmp) / "symbols" / name
    out.mkdir(parents=True, exist_ok=True)
    triple = json.loads(subprocess.run(["xcrun", "swiftc", "-print-target-info"], capture_output=True, text=True,
                                       check=True).stdout)["target"]["triple"]
    sdk = subprocess.run(["xcrun", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
    run = subprocess.run(["xcrun", "swift-symbolgraph-extract", "-module-name", name, "-I", f"{built}/.see/{name}",
                          "-I", built, "-target", triple, "-sdk", sdk, "-minimum-access-level", "public",
                          "-skip-synthesized-members", "-module-cache-path", cache, "-output-dir", str(out)],
                         capture_output=True, text=True)
    if run.returncode:
        raise SystemExit(f"FAIL: S1 swift-symbolgraph-extract {name}:\n{run.stderr}")
    lines = set()
    for file in sorted(out.glob(f"{name}.symbols.json")) + sorted(out.glob(f"{name}@*.symbols.json")):
        extended = file.name[:-len(".symbols.json")].partition("@")[2]
        for symbol in json.loads(file.read_text())["symbols"]:
            if symbol.get("accessLevel") not in ("public", "open"):
                continue
            declaration = " ".join("".join(f["spelling"] for f in symbol.get("declarationFragments", [])).split())
            lines.add((f"extension {extended}: " if extended else "") + ".".join(symbol["pathComponents"]) + " | " + declaration)
    return "".join(line + "\n" for line in sorted(lines))


def s1_snapshots(built, tmp, cache):
    for name in modules():
        path = ROOT / "docs/api" / f"{name}.txt"
        want = path.read_text() if path.exists() else ""
        have = api(built, name, tmp, cache)
        if have != want:
            diff = "".join(difflib.unified_diff(want.splitlines(True), have.splitlines(True), f"docs/api/{name}.txt", "built"))
            failures.append(f"S1 {name}: public API differs from docs/api/{name}.txt:\n{diff}"
                            "  Give each new public name its reason in docs/MODULES.md, then update the snapshot in the same "
                            "commit: zsh tools/check_modules.sh snapshot")


def s2_boundaries(built, tmp, cache):
    for name in modules():
        checks = [line.split("\t") for line in rows(MODULES / name / "boundary")]
        if not checks:
            continue
        expected = []
        for parts in checks:
            if len(parts) not in (2, 3) or (len(parts) == 3 and parts[2] != "hidden"):
                failures.append(f"S2 {name}/boundary: `{chr(9).join(parts)}` is not code<TAB>name[<TAB>hidden]")
                continue
            if len(parts) == 3:
                # A hidden name must exist inside, or a typo would pass as "cannot find".
                source = "".join(code_only(f.read_text()) for f in module_swift_files(MODULES / name))
                if not re.search(r"\b(?:class|struct|enum|protocol|actor|typealias)\s+" + re.escape(parts[1]) + r"\b", source):
                    failures.append(f"S2 {name}/boundary: hidden {parts[1]} is not a type of {name}")
                expected.append(f"cannot find '{parts[1]}' in scope")
            else:
                expected.append(f"'{parts[1]}' is inaccessible due to 'internal' protection level")
        folder = Path(tmp) / f"boundary-{name}"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "main.swift").write_text(f"import {name}\n" + "".join(parts[0] + "\n" for parts in checks))
        run = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-typecheck", "-module-cache-path", cache,
                              "-I", built, str(folder / "main.swift")], capture_output=True, text=True)
        errors = [line for line in run.stderr.splitlines() if ": error: " in line]
        missing = [e for e in expected if not any(e in line for line in errors)]
        other = [line for line in errors if not any(e in line for e in expected)]
        if run.returncode == 0 or missing or other:
            failures.append(f"S2 {name}: code outside reached an internal name, or failed for another reason\n"
                            + "".join(f"  missing: {e}\n" for e in missing) + "".join(f"  other: {e}\n" for e in other))


# S3 sizes (no compiler: runs in fast and slow). tools/size_limits.txt: caps, and ceilings that only go down.
LIMITS = "tools/size_limits.txt"


def read_limits(root):
    caps, ceilings, problems = {}, {}, []
    for line in rows(root / LIMITS):
        parts = line.split("\t")
        if len(parts) != 4 or parts[0] not in ("cap", "file") or not parts[3].strip():
            problems.append(f"S3 {LIMITS}: `{line}` needs cap|file<TAB>name<TAB>number<TAB>reason")
            continue
        try:
            number = float(parts[2])
        except ValueError:
            problems.append(f"S3 {LIMITS}: `{line}`: {parts[2]} is not a number")
            continue
        table = caps if parts[0] == "cap" else ceilings
        key = parts[1] if parts[0] == "cap" else (parts[0], parts[1])
        if key in table:
            problems.append(f"S3 {LIMITS}: {parts[1]} is listed twice")
        table[key] = number
    if "file-lines" not in caps:
        problems.append(f"S3 {LIMITS}: no `cap<TAB>file-lines` line")
    return caps, ceilings, problems


def measure_sizes(root):
    """Lines per file, and each module's share of all module lines (reported only; no module cap)."""
    app_dir, mod_root = root / "app/macos", root / "app/modules"
    app_files = [p for p in app_dir.glob("*.swift") if p.is_file()] if app_dir.is_dir() else []
    mod_files = ([p for d in sorted(mod_root.iterdir()) if d.is_dir() for p in module_swift_files(d)]
                 if mod_root.is_dir() else [])
    files = {str(p.relative_to(root)): len(p.read_text().splitlines()) for p in sorted(app_files + mod_files)}
    lines = {}
    for rel, count in files.items():
        if rel.startswith("app/modules/"):
            lines[rel.split("/")[2]] = lines.get(rel.split("/")[2], 0) + count
    total = sum(lines.values()) or 1
    return files, {name: 100 * count / total for name, count in lines.items()}


def size_problems(root):
    """(failures, warnings) of S3 for the tree at root."""
    caps, ceilings, failed = read_limits(root)
    if failed:
        return failed, []
    files, _ = measure_sizes(root)
    warned = []
    lower = "python3 tools/check_modules.py sizes --lower"
    cap = caps["file-lines"]
    for (_, name), ceiling in sorted(ceilings.items()):
        have = files.get(name)
        if have is None:
            failed.append(f"S3 {LIMITS}: {name} is listed but missing (drop it: {lower})")
        elif ceiling <= cap:
            failed.append(f"S3 {LIMITS}: {name}'s ceiling {ceiling:g} is not over the cap {cap:g}; drop the line")
        elif have < ceiling:
            warned.append(f"S3 {name}: {have} lines, under its ceiling {ceiling:g}; lower the ceiling: {lower}")
    for rel, have in sorted(files.items()):
        limit = ceilings.get(("file", rel), cap)
        if have > limit:
            failed.append(f"S3 {rel}: {have} lines, over its {'ceiling' if ('file', rel) in ceilings else 'cap'} "
                          f"{limit:g} ({LIMITS}): split the file")
    return failed, warned


def lowered_limits(root):
    """size_limits.txt with every ceiling at most the current size; exceptions back under their cap or gone are dropped."""
    caps, _, problems = read_limits(root)
    if problems:
        raise SystemExit("\n".join(problems))
    files, _ = measure_sizes(root)
    out = []
    for line in (root / LIMITS).read_text().splitlines(True):
        parts = line.rstrip("\n").split("\t")
        if line.lstrip().startswith("#") or not line.strip() or parts[0] == "cap":
            out.append(line)
            continue
        name, ceiling = parts[1], float(parts[2])
        have = files.get(name)
        if have is None or have <= caps["file-lines"]:
            continue
        if have < ceiling:
            parts[2] = f"{have:g}"
        out.append("\t".join(parts) + "\n")
    return "".join(out)


def s3_sizes():
    failed, warned = size_problems(ROOT)
    failures.extend(failed); warnings.extend(warned)
    files, _ = measure_sizes(ROOT)
    return sum(count for rel, count in files.items() if rel.startswith("app/macos/"))


def lower_sizes():
    """sizes --lower: only lowers, so it may rewrite size_limits.txt's own line in the guard hashes."""
    rel = LIMITS
    recorded = [line for line in GUARD.read_text().splitlines() if line.endswith("  " + rel)]
    current = hashlib.sha256((ROOT / rel).read_bytes()).hexdigest()
    if not recorded or recorded[0].split("  ")[0] != current:
        raise SystemExit(f"{rel} differs from its line in {GUARD.relative_to(ROOT)}: that change needs the user's approval "
                         "first (a guard change); --lower only lowers an approved file")
    text = lowered_limits(ROOT)
    (ROOT / rel).write_text(text)
    digest = hashlib.sha256(text.encode()).hexdigest()
    GUARD.write_text(GUARD.read_text().replace(recorded[0], f"{digest}  {rel}"))
    print(f"lowered {rel} and its line in {GUARD.relative_to(ROOT)}")


def report(label):
    for warning in warnings:
        print("WARN: " + warning, file=sys.stderr)
    for failure in failures:
        print("FAIL: " + failure, file=sys.stderr)
    if failures:
        print("A failing check means the code changes, not the check (AGENTS.md \"Module rules\").", file=sys.stderr)
        sys.exit(1)
    print(f"PASS: {label}")


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else "fast"
    if command == "fast":
        g2_required_files(); g3_app_files(); g4_extensions(); g5_testable(); g6_documents(); g7_guard(); g8_model_access(); g9_parts_discussion(); s3_sizes()
        report("module guards G2-G9 (required files, App files, extensions, @testable, documents, guard hashes, model access, part Discussion ratchet), S3 sizes")
    elif command == "slow":
        built, tmp = sys.argv[2], sys.argv[3]
        cache = sys.argv[4] if len(sys.argv) > 4 else f"{tmp}/guard-cache"
        s1_snapshots(built, tmp, cache); s2_boundaries(built, tmp, cache); lines = s3_sizes()
        report(f"public API snapshots, boundary files, sizes (App {lines} lines)")
    elif command == "sizes":
        if sys.argv[2:] == ["--lower"]:
            lower_sizes()
        files, shares = measure_sizes(ROOT)
        caps, ceilings, _ = read_limits(ROOT)
        for rel, have in sorted(files.items(), key=lambda item: -item[1])[:15]:
            print(f"{have:6d}  {rel}  (limit {ceilings.get(('file', rel), caps.get('file-lines', 0)):g})")
        for name, have in sorted(shares.items(), key=lambda item: -item[1]):
            print(f"{have:6.2f}% {name}")
        s3_sizes(); report("S3 sizes")
    elif command == "snapshot":
        built, tmp = sys.argv[2], sys.argv[3]
        (ROOT / "docs/api").mkdir(exist_ok=True)
        for name in modules():
            (ROOT / "docs/api" / f"{name}.txt").write_text(api(built, name, tmp, f"{tmp}/guard-cache"))
            print(f"wrote docs/api/{name}.txt")
    elif command == "guard":
        print("# sha256 of the module guard devices (G7). Update only with the user's approval: zsh tools/check_modules.sh guard")
        print("\n".join(guard_lines()))
    else:
        sys.exit(__doc__)
