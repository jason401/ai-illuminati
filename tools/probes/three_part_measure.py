#!/usr/bin/env python3
# Probe: the starting numbers of the three-part plan (docs/THREE_PART_PLAN.md P0-1, docs/MODEL_HUB_PLAN.md M7),
# written up in docs/three-part-measure.md. Changes nothing: builds the modules into a temporary folder, dumps the
# typed AST (`swiftc -dump-ast`) of AIRuntime, the modules that import it and the App, and counts from that.
#
#   python3 tools/probes/three_part_measure.py                 # report on stdout (about 5 minutes)
#   python3 tools/probes/three_part_measure.py --modules DIR   # reuse a tools/build_modules.sh output folder
#
# Method (docs/aichat-split-measure.md "Method", S2): every `decl=`/`bind=` reference to an app declaration gives
# (file and line that use it, declaration, file that declares it). Only references across groups count; a name
# declared in an extension counts for the file the extension is in. A "name" is one declaration; "types" folds a
# nested type and everything in it into its outermost type (M7: `Answerer.Failure` counts as `Answerer`).
# "public" = listed in docs/api/<Module>.txt; App names are all internal. Internal top-level types of one side are
# also matched as words in the other side's code (comments and strings removed), for names the AST does not print.
# Word counts (THREE_PART_PLAN 1.2) use code without comments and strings; the raw count is in brackets.
# Output is sorted and has no times, so the same HEAD prints the same report.
import argparse, collections, os, re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools"))
from check_module_dependencies import code_only  # noqa: E402

AST_MODULES = ["AIRuntime", "AIWorkspace", "AIProjects", "AIChatRecords", "AIChat", "AIIntegrations", "AIAssistant", "AIEye"]
APP = "main"  # module name swiftc gives the App sources
KEEP = {"AIRuntime", "AIIntegrations", APP}  # whose references to their own names are kept

# M7 groups of AIRuntime files, as THREE_PART_PLAN D2 (AILocal), D3 (AICloud) and D4 (the window) list them.
# Besides these, every `Local*` file is local and every `ModelHub*` file is common.
CLOUD = {"CLIAdapter", "ClaudeCLI", "CodexCLI", "GeminiCLI", "CloudModels", "CloudModelCatalog", "CloudPick",
         "CloudResolver", "CodexAppServer", "NativeSessions", "Steering"}
LOCAL = {"MLXCluster", "ImageEngine", "EyeEngine", "EyeCheck", "PictureSettings", "ModelSources", "Illuminati", "Zstd"}
COMMON = {"Answerer", "Cancellation", "Usage", "TokenUsage", "TokenSync"}

# Eye bundle candidate (THREE_PART_PLAN C1/C4/C5).
EYE_APP = {"app/macos/EyeApp.swift", "app/macos/EyeModelSettings.swift", "app/macos/EyeOverlay.swift"}
EYE_MAC = {"app/modules/AIIntegrations/MacControl.swift", "app/modules/AIIntegrations/MacElements.swift"}
EYECLOUD = "app/modules/AIRuntime/EyeCloud.swift"
SETTINGS = "app/macos/Settings.swift"
# EyeCloud members that become EyePrompt (C1); `Reached` goes with `reached`. EyeBench is the bench variant.
EYE_PROMPT = {"prompt", "parseAll", "parse", "lines", "object", "answer", "web", "checkPrompt", "reached", "Reached",
              "LineFeed", "shrunk", "marks", "most", "alone", "last", "longest", "timeout", "checkTimeout"}
EYE_BENCH = {"bench", "measured", "tag", "Tag", "benchNote"}

TABLE_TYPES = ["Answerer", "Illuminati.", "ImageEngine", "PictureSettings", "LocalModel", "CloudModels", "CloudEffort",
               "MLXCluster", "LocalGauge", "LocalWatch", "LocalHands", "LocalChat", "LocalStats", "NativeSessions",
               "CloudPick", "EyeCloud", "EyeEngine", "AIUsage", "DebateCancellation", "RunConditions"]
PROVIDER_CODE = re.compile(r'(?<![\w"/~])\.(claude|codex|gemini|ollama)\b|\bProvider\.(claude|codex|gemini|ollama)\b')
PROVIDER_RAW = re.compile(r'\.(claude|codex|gemini|ollama)\b')
TOP_TYPE = re.compile(r'^(?:@\w+(?:\([^)\n]*\))?\s+)*(?:(?:public|internal|private|fileprivate|final|open|indirect)\s+)*'
                      r'(?:struct|class|enum|protocol|actor|typealias)\s+([A-Za-z_]\w*)', re.M)
MEMBER = re.compile(r'^    (?:@\w+\s+)*(?:(?:public|private|fileprivate|internal|static|final|nonisolated|lazy)\s+)*'
                    r'(?:func|let|var|struct|enum|class|init)\s*([A-Za-z_]\w*)?')

# A generic use ends with " [with (substitution_map ...)]" inside the quotes.
REF = re.compile(r'\b(?:decl|bind)="([A-Za-z_]\w*)\.\(file\)\.([^"@ ]+)(?:@([^"]+?):(\d+):(\d+))?(?: \[with [^"]*)?"')
WHERE = re.compile(r'(?:location=|range=\[)([^\s:\]]+\.swift):(\d+):(\d+)')
SOURCE = re.compile(r'^\s*\(source_file "([^"]+)"')


def rel(path):
    path = path.replace(str(ROOT) + "/", "")
    return path


def module_of(path):
    if not path:
        return None
    parts = path.split("/")
    if path.startswith("app/modules/"):
        return parts[2]
    return APP if path.startswith("app/macos/") else None


def stem(path):
    return Path(path).stem


def segments(path):
    """Split `A.b(_:c:).D` at dots outside brackets."""
    out, depth, cur = [], 0, ""
    for ch in path:
        if ch in "(<[":
            depth += 1
        elif ch in ")>]":
            depth -= 1
        if ch == "." and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += ch
    out.append(cur)
    return out


def base(segment):
    return segment.split("(")[0]


def clean(path):
    """None for locals, parameters, implicit names; else the declaration path."""
    if " " in path or "<anonymous>" in path or "$" in path.rsplit(".", 1)[0] or "$interpolation" in path:
        return None
    segs = segments(path)
    if any("(" in s for s in segs[:-1]):  # something declared inside a function
        return None
    last = re.sub(r'^\$__lazy_storage_\$_', "", segs[-1])  # a lazy var's storage: the var itself
    segs[-1] = last
    if last[:1] in "_$" and last[1:2].isalpha():  # a property wrapper's storage or projection: the property itself
        segs[-1] = last[1:]
    return ".".join(segs)


def bare(path):
    return ".".join(base(s) for s in segments(path))


def named(rows):
    """One name per declaration: references to imported functions print no argument labels, so a declaration is
    known by where it is declared and shown with the longest (labelled) path seen."""
    best = {}
    for r in rows:
        key = (r[3], r[5], r[6], r[7]) if r[5] else (r[3], r[4])
        if key not in best or (r[4].count("("), len(r[4]), r[4]) > (best[key].count("("), len(best[key]), best[key]):
            best[key] = r[4]
    return [r[:4] + (best[(r[3], r[5], r[6], r[7]) if r[5] else (r[3], r[4])],) + r[5:7] for r in rows]


def folded(path):
    segs = segments(path)
    if any(base(s)[:1].isupper() for s in segs[1:]):
        return segs[0]
    return path


def api(module):
    file = ROOT / "docs/api" / f"{module}.txt"
    if not file.is_file():
        return set()
    return {line.split(" | ")[0] for line in file.read_text().splitlines() if " | " in line}


def sources(folder):
    return sorted(rel(str(p)) for p in (ROOT / folder).glob("*.swift"))


def read(path):
    return (ROOT / path).read_text()


def dump(module, mods, cache):
    """Yields (use_file, use_line, use_col, decl_module, decl_path, decl_file, decl_line) for app declarations."""
    if module == APP:
        files, flags = sources("app/macos"), ["-I", mods]
    else:
        files = sources(f"app/modules/{module}")
        # All built modules (with their .swiftsourceinfo) are visible, so imported names keep where they are declared;
        # the module's own imports are checked by the build, not here.
        flags = ["-parse-as-library", "-module-name", module, "-I", mods]
    command = ["xcrun", "swiftc", "-swift-version", "5", "-dump-ast", "-module-cache-path", cache] + flags + files
    proc = subprocess.Popen(command, cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                            errors="replace", bufsize=1 << 20)
    cur, line_no, col = None, 0, 0
    seen = set()
    for line in proc.stderr:
        if line.startswith("(source_file") or line.lstrip().startswith("(source_file"):
            m = SOURCE.match(line)
            if m:
                cur, line_no, col = rel(m.group(1)), 0, 0
                continue
        if cur is None or 'decl="' not in line and 'bind="' not in line and "location=" not in line and "range=[" not in line:
            continue
        where = WHERE.search(line)
        if where and rel(where.group(1)) == cur:
            line_no, col = int(where.group(2)), int(where.group(3))
        for m in REF.finditer(line):
            mod, path = m.group(1), clean(m.group(2))
            dfile, dline, dcol = (rel(m.group(3)), int(m.group(4)), int(m.group(5))) if m.group(3) else (None, 0, 0)
            if path is None or not (mod.startswith("AI") or mod == APP):
                continue
            if mod not in KEEP and module_of(cur) == mod:  # a module's own names are not measured here
                continue
            key = (cur, line_no, col if "location=" in line else -1, mod, path)
            if key in seen:
                continue
            seen.add(key)
            yield (cur, line_no, key[2], mod, path, dfile, dline, dcol)
    proc.wait()
    if proc.returncode:
        sys.exit(f"swiftc -dump-ast failed for {module}")


def block(code, start):
    """Line range (1-based, inclusive) of the brace block that opens on or after line `start`."""
    lines = code.split("\n")
    depth, opened = 0, False
    for i in range(start - 1, len(lines)):
        for ch in lines[i]:
            if ch == "{":
                depth, opened = depth + 1, True
            elif ch == "}":
                depth -= 1
                if opened and depth == 0:
                    return start, i + 1
    return start, len(lines)


def eyecloud_members():
    """{member name: [(first line, last line)]} for EyeCloud's direct members."""
    code = code_only(read(EYECLOUD))
    lines = code.split("\n")
    start = next(i + 1 for i, l in enumerate(lines) if re.match(r'public enum EyeCloud\b', l))
    _, end = block(code, start)
    heads = []
    for i in range(start, end - 1):
        m = MEMBER.match(lines[i])
        if m and m.group(1):
            heads.append((i + 1, m.group(1)))
        elif m and lines[i].lstrip().startswith("init"):
            heads.append((i + 1, "init"))
    out = collections.defaultdict(list)
    for n, (line, name) in enumerate(heads):
        last = heads[n + 1][0] - 1 if n + 1 < len(heads) else end - 1
        out[name].append((line, last))
    return out


def in_ranges(line, ranges):
    return any(a <= line <= b for a, b in ranges)


class Refs:
    def __init__(self, rows):
        self.rows = rows
        self.public = {m: api(m) for m in AST_MODULES + ["AIAccounts", "AILocalization", "AIModels", "AISpaces"]}
        self.bare = {m: {bare(n) for n in names} for m, names in self.public.items()}

    def is_public(self, mod, path):
        if mod == APP:
            return False
        names = self.public.get(mod, set())
        return path in names or ("(" not in path and path in self.bare.get(mod, set()))

    def across(self, use_group, decl_group, a, b):
        """Declarations of group b used from group a: {(mod, path): set(use files)}."""
        out = collections.defaultdict(set)
        for (uf, ul, uc, mod, path, df, dl) in self.rows:
            if use_group(uf, ul) == a and decl_group(mod, path, df, dl) == b:
                out[(mod, path)].add(uf)
        return out


def summary(found, refs, words=()):
    """(names, internal names, public names, internal types, internal type list) of `found` plus word matches."""
    internal = {k for k in found if not refs.is_public(*k)}
    types = collections.defaultdict(set)
    for mod, path in internal:
        types[(mod, folded(path))].add(path)
    for mod, name in words:
        types.setdefault((mod, name), set()).add(name + " (word)")
    return len(found), len(internal), len(found) - len(internal), types


def show_types(types, limit=None):
    items = sorted(types.items())
    out = []
    for (mod, key), paths in items[:limit]:
        inner = sorted(p for p in paths if p != key)
        out.append(f"{key}" + (f" [{', '.join(inner)}]" if inner else ""))
    return out


def word_types(files):
    names = set()
    for f in files:
        names |= set(TOP_TYPE.findall(code_only(read(f))))
    return names


def word_hits(names, files, mod, refs, have):
    """Internal top-level types of `names` that appear as words in `files` but not in `have`."""
    text = "\n".join(code_only(read(f)) for f in files)
    got = set()
    for name in sorted(names):
        if refs.is_public(mod, name) or (mod, name) in have:
            continue
        if re.search(r'\b' + re.escape(name) + r'\b', text):
            got.add((mod, name))
    return got


def p(*args):
    print(*args)


def section(title):
    print()
    print("## " + title)


def m7(refs):
    runtime = sources("app/modules/AIRuntime")

    def group(path):
        if module_of(path) != "AIRuntime":
            return None
        s = stem(path)
        if s == "EyeCloud":
            return "eyecloud"
        if s in CLOUD:
            return "cloud"
        if s in LOCAL or s.startswith("Local"):
            return "local"
        if s in COMMON or s.startswith("ModelHub"):
            return "common"
        return "unassigned"

    use = lambda f, l: group(f)
    decl = lambda mod, path, f, l: group(f) if mod == "AIRuntime" else None
    section("M7: AIRuntime cloud / local / common / EyeCloud")
    groups = ["cloud", "local", "common", "eyecloud"]
    files = {g: [f for f in runtime if group(f) == g] for g in groups + ["unassigned"]}
    for g in groups + ["unassigned"]:
        lines = sum(read(f).count("\n") for f in files[g])
        p(f"- {g}: {len(files[g])} files, {lines} lines: {', '.join(stem(f) for f in files[g])}")
    p()
    p("| uses → declared in | names | internal | public | internal, nested types folded |")
    p("|---|---:|---:|---:|---:|")
    detail = []
    for a in groups:
        for b in groups:
            if a == b:
                continue
            found = refs.across(use, decl, a, b)
            words = word_hits(word_types(files[b]), files[a], "AIRuntime", refs, found)
            n, i, pub, types = summary(found, refs, words)
            p(f"| {a} → {b} | {n} | {i} | {pub} | {len(types)} |")
            detail.append((a, b, found, types))
    for a, b, found, types in detail:
        if not found and not types:
            continue
        p()
        p(f"### {a} uses {b}: internal, nested types folded {len(types)}")
        users = {path: sorted({stem(u) for u in us}) for (mod, path), us in found.items()}
        for line in show_types(types):
            key = line.split(" [")[0]
            who = sorted({u for path, us in users.items() if path == key or segments(path)[0] == key and folded(path) == key for u in us})
            p(f"- {line}" + (f" ← {', '.join(who)}" if who else ""))
        pubs = sorted(path for (mod, path) in found if refs.is_public(mod, path))
        if pubs:
            p("- public names used: " + ", ".join(x + " ← " + "/".join(users[x]) for x in pubs))
        by_file = collections.Counter()
        for (mod, path), users in found.items():
            for u in users:
                by_file[stem(u)] += 1
        p(f"- using files (names): {', '.join(f'{k} {v}' for k, v in sorted(by_file.items()))}")


def eye(refs, with_bench=False, with_tab=False, with_app=True):
    members = eyecloud_members()
    moved = EYE_PROMPT | (EYE_BENCH if with_bench else set())
    ranges = [r for name in moved for r in members.get(name, [])]
    app = EYE_APP if with_app else set()
    eye_files = set(f for f in sources("app/modules/AIIntegrations") if stem(f).startswith("Eye")) | EYE_MAC | app
    tab = []  # Settings' Eye tab (the variant that moves it with the Eye files)
    if with_tab:
        code = code_only(read(SETTINGS))
        start = next(i + 1 for i, l in enumerate(code.split("\n")) if re.search(r'\bstruct EyeSettingsTab\b', l))
        tab = [block(code, start)]

    def use(f, l):
        if f in eye_files:
            return "eye"
        if f == EYECLOUD:
            return "eye" if in_ranges(l, ranges) else "rest"
        if f == SETTINGS and in_ranges(l, tab):
            return "eye"
        return "rest" if module_of(f) else None

    def decl(mod, path, f, l):
        if f in eye_files:
            return "eye"
        if f == EYECLOUD:
            segs = segments(path)
            return "eye" if len(segs) > 1 and base(segs[1]) in moved else "rest"
        if f == SETTINGS and in_ranges(l, tab):
            return "eye"
        return "rest" if module_of(f) else None

    title = ("Eye bundle" if with_app else "C4 Eye bundle (App Eye files stay in the App)") + \
        (" + EyeBench part" if with_bench else "") + (" + Settings' EyeSettingsTab" if with_tab else "")
    section(title + " vs the rest")
    core = sorted(f for f in eye_files if f.startswith("app/modules/AIIntegrations/Eye"))
    lines = sum(read(f).count("\n") for f in eye_files) + sum(b - a + 1 for a, b in ranges + tab)
    p(f"- files: {len(core)} AIIntegrations Eye*.swift + {len(EYE_MAC)} Mac + {len(app)} App + EyeCloud members "
      f"{', '.join(sorted(n for n in moved if n in members))}" + (f" + {SETTINGS}:{tab[0][0]}-{tab[0][1]}" if tab else "")
      + f"; {lines} lines")
    missing = sorted(moved - set(members))
    if missing:
        p(f"- EyeCloud members not found: {', '.join(missing)}")
    for a, b, what in (("rest", "eye", "rest uses Eye bundle"), ("eye", "rest", "Eye bundle uses rest")):
        found = refs.across(use, decl, a, b)
        by_mod = collections.defaultdict(dict)
        for (mod, path), users in found.items():
            for user in sorted({module_of(u) for u in users}):
                by_mod[f"{mod} ← {user}"][(mod, path)] = {u for u in users if module_of(u) == user}
        p()
        p(f"### {what}: {len(found)} names")
        p("| declared in ← used from | names | internal | public | internal, nested types folded |")
        p("|---|---:|---:|---:|---:|")
        for key in sorted(by_mod):
            n, i, pub, types = summary(by_mod[key], refs)
            p(f"| {key} | {n} | {i} | {pub} | {len(types)} |")
        words = set()
        for mod in sorted({module_of(f) for f in eye_files}):
            mine = sorted(f for f in eye_files if module_of(f) == mod)
            others = [f for f in (sources("app/macos") if mod == APP else sources(f"app/modules/{mod}")) if f not in eye_files]
            sides = {"eye": mine, "rest": others}
            words |= word_hits(word_types(sides[b]), sides[a], mod, refs, set(found))
        n, i, pub, types = summary(found, refs, words)
        p(f"| total (+ word matches) | {n} | {i} | {pub} | {len(types)} |")
        p("- word matches not in the AST: " + (", ".join(f"{name} [{mod}]" for mod, name in sorted(words)) or "none"))
        for key in sorted(by_mod):
            _, _, _, types = summary(by_mod[key], refs)
            files = collections.Counter(stem(u) for us in by_mod[key].values() for u in us)
            p(f"- {key} using files (names): " + ", ".join(f"{k} {v}" for k, v in sorted(files.items())))
            if types:
                users = collections.defaultdict(set)
                for (mod, path), us in by_mod[key].items():
                    users[(mod, folded(path))] |= {stem(u) for u in us}
                p(f"- {key} internal: " + "; ".join(line + " ← " + "/".join(sorted(users[k]))
                                                    for k, line in zip(sorted(types), show_types(types))))
            pubs = sorted({path for (mod, path) in by_mod[key] if refs.is_public(mod, path)})
            if pubs:
                tops = sorted({folded(x) if folded(x) != x else segments(x)[0] for x in pubs})
                p(f"- {key} public ({len(pubs)} names, types): {', '.join(tops)}")


def controller(refs):
    section("C3: what EyeController reads from the App")
    ranges = []
    for f in sources("app/macos"):
        code = code_only(read(f))
        for i, l in enumerate(code.split("\n")):
            if re.match(r'(?:@\w+\s+)*(?:(?:public|final|private)\s+)*(?:class|extension)\s+EyeController\b', l):
                ranges.append((f, block(code, i + 1)))
    for f, (a, b) in ranges:
        p(f"- EyeController block: {f}:{a}-{b}")
    inside = lambda f, l: any(f == rf and a <= l <= b for rf, (a, b) in ranges)
    direct = collections.defaultdict(int)
    for (uf, ul, uc, mod, path, df, dl) in refs.rows:
        if inside(uf, ul) and mod == APP and df not in EYE_APP:
            direct[path] += 1
    p(f"- App names declared outside the Eye files that EyeController names itself: {len(direct)}"
      + (": " + ", ".join(f"{k} ({v})" for k, v in sorted(direct.items())) if direct else ""))
    # What the App hands in: EyeController's closure properties and the App code that sets them.
    hooks = []
    for f, (a, b) in ranges:
        lines = code_only(read(f)).split("\n")
        for i in range(a - 1, b):
            m = re.match(r'\s*(?:@\w+\s+)*var (\w+): \(.*->', lines[i])
            if m:
                hooks.append(m.group(1))
    p(f"- closures the App sets: {len(hooks)}: {', '.join(hooks)}")
    sites = []
    for f in sources("app/macos"):
        if f in EYE_APP:
            continue
        code = code_only(read(f))
        for i, l in enumerate(code.split("\n")):
            m = re.search(r'EyeController\.shared\.(\w+)\s*=(?!=)', l)
            if m and m.group(1) in hooks:
                sites.append((m.group(1), f, block(code, i + 1) if "{" in l else (i + 1, i + 1)))
    reads = collections.defaultdict(set)
    for hook, f, (a, b) in sorted(sites):
        names = sorted({(mod, path) for (uf, ul, uc, mod, path, df, dl) in refs.rows if uf == f and a <= ul <= b
                        and not (mod == APP and df in EYE_APP) and segments(path)[0] != "EyeController"})
        for n in names:
            reads[n].add(hook)
        p(f"  - {hook} ({f}:{a}-{b}): " + (", ".join(f"{path} [{mod}]" for mod, path in names) or "–"))
    p(f"- names the closures read (seam): {len(reads)}")
    app_model = sorted(path for mod, path in reads if mod == APP and segments(path)[0] == "AppModel")
    p(f"- of them AppModel: {len(app_model)}: {', '.join(app_model) or '–'}")


def provider_and_words():
    section("1.2: AIRuntime public types used, word match (code only [raw])")
    areas = collections.OrderedDict()
    areas["AIChat"] = sources("app/modules/AIChat")
    areas["App Eye files"] = sorted(f for f in EYE_APP if (ROOT / f).is_file())
    areas["App rest"] = [f for f in sources("app/macos") if f not in EYE_APP]
    areas["Eye core"] = [f for f in sources("app/modules/AIIntegrations") if stem(f).startswith("Eye")] + \
        sources("app/modules/AIEye")  # AIEye since C4/C5
    others = ["AIWorkspace", "AIProjects", "AIChatRecords", "AIAssistant", "AIIntegrations"]
    for m in others:
        fs = sources(f"app/modules/{m}")
        if m == "AIIntegrations":
            fs = [f for f in fs if not stem(f).startswith("Eye")]
            m = "AIIntegrations rest"
        areas[m] = fs
    code = {a: "\n".join(code_only(read(f)) for f in fs) for a, fs in areas.items()}
    raw = {a: "\n".join(read(f) for f in fs) for a, fs in areas.items()}
    public_types = sorted({n for n in api("AIRuntime") if "." not in n})
    names = TABLE_TYPES + [t for t in public_types if t not in TABLE_TYPES and t != "Illuminati"]
    p("| AIRuntime type | " + " | ".join(areas) + " |")
    p("|---|" + "---:|" * len(areas))
    for name in names:
        pattern = re.compile(r'\b' + re.escape(name) if name.endswith(".") else r'\b' + re.escape(name) + r'\b')
        cells = []
        for a in areas:
            c, r = len(pattern.findall(code[a])), len(pattern.findall(raw[a]))
            cells.append("–" if not c and not r else (f"{c}" if c == r else f"{c} [{r}]"))
        p(f"| `{name}` | " + " | ".join(cells) + " |")
    section("1.2: provider constants (.claude .codex .gemini .ollama, code only [raw .name])")
    for a, fs in areas.items():
        per = {}
        for f in fs:
            c = len(PROVIDER_CODE.findall(code_only(read(f))))
            if c:
                per[stem(f)] = c
        total, total_raw = sum(per.values()), len(PROVIDER_RAW.findall(raw[a]))
        top = ", ".join(f"{k} {v}" for k, v in sorted(per.items(), key=lambda kv: (-kv[1], kv[0])))
        p(f"- {a}: {total} [{total_raw}]" + (f": {top}" if top else ""))
    for f in ["app/modules/AIRuntime"]:
        c = sum(len(PROVIDER_CODE.findall(code_only(read(s)))) for s in sources(f))
        p(f"- AIRuntime (for comparison): {c}")


def uses_of(refs, test, title):
    hits = collections.defaultdict(set)
    for (uf, ul, uc, mod, path, df, dl) in refs.rows:
        if test(mod, path):
            hits[path].add((uf, ul, uc))
    places = sorted({x for v in hits.values() for x in v})
    by_file = collections.Counter(stem(f) + f" ({module_of(f)})" for f, _, _ in places)
    p(f"- {title}: {len(places)} places")
    for path in sorted(hits):
        p(f"  - {path}: {len(hits[path])}")
    if by_file:
        p("  - by file: " + ", ".join(f"{k} {v}" for k, v in sorted(by_file.items())))


def misc(refs):
    section("Workspace, cancellation, permission values, ToolHome")
    work = [r for r in refs.rows if module_of(r[0]) == "AIWorkspace"]
    used = collections.defaultdict(set)
    for (uf, ul, uc, mod, path, df, dl) in work:
        if mod == "AIRuntime":
            used[folded(path) if folded(path) != path else segments(path)[0]].add((uf, ul, uc))
    p("- AIWorkspace uses from AIRuntime (types, places): " +
      ", ".join(f"{k} {len(v)}" for k, v in sorted(used.items())))
    sub = Refs([r for r in work])
    uses_of(sub, lambda mod, path: mod == "AIRuntime" and path.startswith("LocalAgent.Output"), "AIWorkspace LocalAgent.Output (AST)")
    uses_of(sub, lambda mod, path: mod == "AIRuntime" and path.startswith("Answerer.chromeTools"), "AIWorkspace Answerer.chromeTools (AST)")
    text = "\n".join(code_only(read(f)) for f in sources("app/modules/AIWorkspace"))
    output, chrome = (len(re.findall(r'\b' + re.escape(w) + r'\b', text)) for w in ("LocalAgent.Output", "Answerer.chromeTools"))
    p(f"- AIWorkspace words: `LocalAgent.Output` {output}, `Answerer.chromeTools` {chrome}")
    uses_of(refs, lambda mod, path: mod == "AIRuntime" and bare(path) == "DebateCancellation.attach", "DebateCancellation.attach calls")
    uses_of(refs, lambda mod, path: mod == "AIRuntime" and segments(path)[0] == "ToolHome", "ToolHome uses")
    for name, file in (("NativePermission", "Steering"), ("NativeVerdict", "Steering")):
        src = code_only(read(f"app/modules/AIRuntime/{file}.swift"))
        lines = src.split("\n")
        start = next(i + 1 for i, l in enumerate(lines) if re.search(r'\b(struct|enum|class)\s+' + name + r'\b', l))
        a, b = block(src, start)
        body = "\n".join(lines[a - 1:b])
        kind = re.search(r'\b(struct|enum|class)\s+' + name, body).group(1)
        stored = re.findall(r'^\s*public (?:let|var) (\w+): ([^=\n]+?)\s*$', body, re.M)
        cases = re.findall(r'\bcase\s+([^\n{}]+)', body)
        funcs = re.findall(r'\bfunc\s+(\w+)', body)
        closures = [n for n, t in stored if "->" in t]
        p(f"- {name}: {kind} ({file}.swift:{a}-{b}); fields {', '.join(f'{n}: {t.strip()}' for n, t in stored) or '–'}; "
          f"cases {', '.join(c.strip() for c in cases) or '–'}; funcs {', '.join(funcs) or '–'}; closure fields {', '.join(closures) or '–'}")
        uses_of(Refs([r for r in refs.rows if module_of(r[0]) == "AIProjects"]),
                lambda mod, path, n=name: mod == "AIRuntime" and segments(path)[0] == n, f"AIProjects uses of {name}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--modules", help="tools/build_modules.sh output folder to reuse")
    args = ap.parse_args()
    head = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    dirty = subprocess.run(["git", "status", "--porcelain", "--", "app"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    with tempfile.TemporaryDirectory() as tmp:
        mods, cache = args.modules or f"{tmp}/modules", f"{tmp}/cache"
        if not args.modules:
            built = subprocess.run(["zsh", "tools/build_modules.sh", mods, "-module-cache-path", cache], cwd=ROOT,
                                   capture_output=True, text=True)
            if built.returncode:
                sys.exit(built.stdout + built.stderr + "\nbuild_modules.sh failed")
        rows = []
        for module in AST_MODULES + [APP]:
            rows.extend(dump(module, mods, cache))
    rows = sorted(set(named(rows)))
    refs = Refs(rows)
    p(f"# three_part_measure HEAD {head}" + (" (app/ has uncommitted changes)" if dirty else ""))
    p(f"references read: {len(rows)}; without a declaration place (not grouped): {sum(1 for r in rows if not r[5])}")
    provider_and_words()
    m7(refs)
    if all((ROOT / f).is_file() for f in EYE_APP | EYE_MAC):  # before C5 moved the Eye files to AIEye
        eye(refs, with_bench=True, with_app=False)
        eye(refs)
        eye(refs, with_bench=True)
        eye(refs, with_bench=True, with_tab=True)
        controller(refs)
    misc(refs)


if __name__ == "__main__":
    main()
