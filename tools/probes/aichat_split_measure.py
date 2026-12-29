#!/usr/bin/env python3
# Probe (not a guard): may a bundle of AIChat files become its own module below AIChat? AICHAT_INTERNAL_PLAN.md 8 (E6a),
# written up in docs/aichat-split-measure.md "재측정 (E6, ...)". Changes nothing: builds the modules into a temporary
# folder, dumps the typed AST of AIChat and the App and counts the names between the bundle and the rest.
#
#   python3 tools/probes/aichat_split_measure.py --bundle knowledge                 # report on stdout
#   python3 tools/probes/aichat_split_measure.py --bundle knowledge --with UsageShare
#   python3 tools/probes/aichat_split_measure.py --bundle knowledge --modules DIR   # reuse a build_modules.sh folder
#
# Method: three_part_measure.py's (docs/aichat-split-measure.md "Method"): every `decl=`/`bind=` reference to an app
# declaration gives (file and line that use it, declaration, file and line that declare it). A "name" is one
# declaration; "public" = listed in docs/api/AIChat.txt. Internal top-level types of one side are also matched as words
# in the other side's code (comments and strings removed), for type names the AST does not print. three_part_measure.py
# drops a module's references to its own names unless the module is in its KEEP; this probe sets KEEP to AIChat for its
# own run only (three_part_measure.py and its output stay as they are).
# Two rows: "core" (the bundle without its entry types: those that take a Discussion stay on AIChat's side, and what
# they use counts as AIChat → bundle) and "with entries" (the whole bundle). Output is sorted and has no times.
import argparse, collections, re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import three_part_measure as tpm  # noqa: E402
from three_part_measure import code_only, read, sources, stem, segments, folded, module_of, APP  # noqa: E402

MODULE = "AIChat"
BUNDLES = {
    "knowledge": ["KnowledgeApproval", "KnowledgeCandidates", "KnowledgeMerge", "KnowledgeReview", "KnowledgeSync",
                  "Memory", "Skills", "ProjectMemoryCleanup", "ProjectMemoryLink"],
}
# Entry types: take a Discussion and run the bundle's work from a chat (AICHAT_INTERNAL_PLAN.md 8 "묶음 경계").
ENTRIES = {"knowledge": ["KnowledgeReviewLink", "ProjectMemoryCleanupLink"]}
# Chat data the bundle would receive as a value snapshot (K5).
CHAT_TYPES = ["Conversation", "ChatTurn"]
LOWER = ["AIAccounts", "AILocalization", "AIModels", "AIRuntime", "AIWorkspace", "AIProjects", "AIChatRecords"]
IMPORT = re.compile(r'^\s*(?:@\w+\s+)?import\s+(\w+)', re.M)
EXTENSION = re.compile(r'^[ \t]*(?:(?:public|internal|private|fileprivate)\s+)?extension\s+([A-Za-z_][\w.]*)', re.M)
DISCUSSION = re.compile(r'\bDiscussion\b')
p = tpm.p


def path_of(name):
    return f"app/modules/{MODULE}/{name}.swift"


def lines(f):
    return read(f).count("\n")


class Bundle:
    """Which side a file and line belong to: core, entry, rest (of AIChat), app or None (other modules)."""

    def __init__(self, names, entries):
        self.files = [path_of(n) for n in names]
        self.entry_names = entries
        self.ranges = collections.defaultdict(list)  # file -> [(first, last, type)]
        for f in self.files:
            code = code_only(read(f))
            for m in re.finditer(r'^[ \t]*(?:@\w+\s+)*(?:(?:public|internal|private|fileprivate|final)\s+)*'
                                 r'(?:enum|struct|class|extension)\s+(' + "|".join(entries) + r')\b', code, re.M):
                start = code.count("\n", 0, m.start()) + 1
                first, last = tpm.block(code, start)
                self.ranges[f].append((first, last, m.group(1)))
        self.extra = [f for f in sources(f"app/modules/{MODULE}") if f not in self.files]
        for f in self.extra:  # an entry type extended outside the bundle is not handled here
            if re.search(r'\bextension\s+(' + "|".join(entries) + r')\b', code_only(read(f))):
                sys.exit(f"{f} extends an entry type: count it by hand")

    def side(self, f, line):
        if f in self.files:
            return "entry" if any(a <= line <= b for a, b, _ in self.ranges[f]) else "core"
        m = module_of(f)
        return "rest" if m == MODULE else ("app" if m == APP else None)

    def entry_lines(self, f):
        return sum(b - a + 1 for a, b, _ in self.ranges[f])

    def code(self, f, part):
        """Code without comments and strings of one side (core or entry) of a bundle file; other lines blank."""
        out = []
        for number, text in enumerate(code_only(read(f)).split("\n"), 1):
            out.append(text if self.side(f, number) == part else "")
        return "\n".join(out)

    def top_types(self, f):
        """Top-level types declared in `f`: [(name, line)]."""
        code = code_only(read(f))
        return [(m.group(1), code.count("\n", 0, m.start()) + 1) for m in tpm.TOP_TYPE.finditer(code)]


def classify(row, bundle, inside):
    """(use side, declaration side) of a reference, mapping core/entry to bundle/rest for the row's `inside` set."""
    uf, ul, uc, mod, path, df, dl = row
    u = bundle.side(uf, ul)
    d = bundle.side(df, dl) if (mod == MODULE and df) else None
    fold = lambda s: "bundle" if s in inside else ("rest" if s in ("core", "entry") else s)
    return fold(u), fold(d)


def word_hits(names, text, refs, have):
    got = set()
    for name in sorted(names):
        if refs.is_public(MODULE, name) or (MODULE, name) in have:  # the type itself, as three_part_measure.word_hits
            continue
        if re.search(r'\b' + re.escape(name) + r'\b', text):
            got.add(name)
    return got


def per(counter):
    return ", ".join(f"{k} {v}" for k, v in sorted(counter.items(), key=lambda kv: (-kv[1], kv[0]))) or "–"


def names_list(found, refs, public):
    out = []
    for (mod, path), users in sorted(found.items()):
        if refs.is_public(mod, path) == public:
            out.append(f"{path} ← {'/'.join(sorted({stem(u) for u in users}))}")
    return out


def measure(title, inside, bundle, refs, rows):
    """One row: `inside` = sides that form the bundle ({'core'} or {'core', 'entry'})."""
    a = collections.defaultdict(set)  # bundle uses rest of AIChat: (mod, path) -> use files
    b = collections.defaultdict(set)  # rest of AIChat + App uses bundle
    a_decl, b_decl = {}, {}
    for row in rows:
        u, d = classify(row, bundle, inside)
        key = (row[3], row[4])
        if u == "bundle" and d == "rest":
            a[key].add(row[0]); a_decl[key] = row[5]
        elif u in ("rest", "app") and d == "bundle":
            b[key].add(row[0]); b_decl[key] = row[5]
    parts = sorted(inside)
    bundle_text = "\n".join(bundle.code(f, part) for f in bundle.files for part in parts)
    rest_text = "\n".join([code_only(read(f)) for f in bundle.extra + sources("app/macos")] +
                          [bundle.code(f, part) for f in bundle.files for part in ("core", "entry") if part not in inside])
    rest_types = {n for f in bundle.extra for n, _ in bundle.top_types(f)}
    bundle_types = {n for f in bundle.files for n, ln in bundle.top_types(f) if bundle.side(f, ln) in inside}
    a_words, b_words = word_hits(rest_types, bundle_text, refs, a), word_hits(bundle_types, rest_text, refs, b)
    a_int = {k for k in a if not refs.is_public(*k)}
    b_int = {k for k in b if not refs.is_public(*k)}
    res = dict(a=a, b=b, a_int=a_int, b_int=b_int, a_words=a_words, b_words=b_words, a_decl=a_decl, b_decl=b_decl)

    # (c) extensions across the boundary (bundle extends a rest type, or the rest/App extends a bundle type)
    where = {}
    for f in bundle.files + bundle.extra:
        for n, ln in bundle.top_types(f):
            s = bundle.side(f, ln)
            where[n] = "bundle" if s in inside else "rest"
    ext, ext_other = [], []
    for f in bundle.files + bundle.extra + sources("app/macos"):
        code = code_only(read(f))
        for m in EXTENSION.finditer(code):
            ln = code.count("\n", 0, m.start()) + 1
            s = bundle.side(f, ln)
            side = "bundle" if s in inside else ("rest" if s in ("core", "entry", "rest") else "app")
            target = m.group(1).split(".")[0]
            if target in where and (side == "bundle") != (where[target] == "bundle"):
                ext.append(f"{stem(f)}:{ln} extension {m.group(1)} ({side} → {where[target]})")
            elif side == "bundle" and target not in where:
                ext_other.append(f"{stem(f)}:{ln} extension {m.group(1)}")
    res["ext"], res["ext_other"] = sorted(ext), sorted(ext_other)

    # (d) the word Discussion in the bundle's code
    disc = collections.Counter()
    for f in bundle.files:
        for part in parts:
            c = len(DISCUSSION.findall(bundle.code(f, part)))
            if c:
                disc[stem(f) + ("" if part == "core" else " (entry)")] += c
    res["disc"] = disc

    # (e) modules the bundle imports and the modules whose names its code uses
    imports, used = collections.defaultdict(set), collections.defaultdict(set)
    for f in bundle.files:
        if all(bundle.side(f, ln) not in inside for ln in range(1, lines(f) + 2)):
            continue
        for m in IMPORT.finditer(code_only(read(f))):
            imports[m.group(1)].add(stem(f))
    for row in rows:
        if classify(row, bundle, inside)[0] == "bundle" and row[3] != MODULE:
            used[row[3]].add(stem(row[0]))
    res["imports"], res["used"] = imports, used
    res["chat"] = sorted(path for (mod, path) in a if segments(path)[0] in CHAT_TYPES)

    section(f"{title}")
    files = [f for f in bundle.files if any(bundle.side(f, ln) in inside for ln in range(1, lines(f) + 2))]
    total = sum(lines(f) - (0 if "entry" in inside else bundle.entry_lines(f)) for f in files)
    p(f"- files: {len(files)}, lines {total}")
    p(f"- (a) bundle → rest of AIChat: {len(a)} names, internal {len(a_int)}, public {len(a) - len(a_int)}; "
      f"internal types by word only {len(a_words)}")
    p(f"  - by declaring file (internal): {per(collections.Counter(stem(a_decl[k]) for k in a_int))}")
    p(f"  - by using bundle file (internal): {per(collections.Counter(stem(u) for k in a_int for u in a[k]))}")
    types = collections.Counter(folded(path) if folded(path) != path else segments(path)[0] for (_, path) in a_int)
    p(f"  - internal by outermost type: {per(types)}")
    for line in names_list(a, refs, False):
        p(f"  - {line}")
    for n in sorted(a_words):
        p(f"  - {n} (word)")
    p(f"  - public names used: " + ("; ".join(names_list(a, refs, True)) or "–"))
    p(f"- (b) rest of AIChat + App → bundle: {len(b)} names, newly public (not in docs/api/AIChat.txt) {len(b_int)}, "
      f"already public {len(b) - len(b_int)}; internal types by word only {len(b_words)}")
    p(f"  - by using file (newly public): {per(collections.Counter(stem(u) + ('' if module_of(u) == MODULE else ' (App)') for k in b_int for u in b[k]))}")
    p(f"  - by declaring bundle file (newly public): {per(collections.Counter(stem(b_decl[k]) for k in b_int))}")
    for line in names_list(b, refs, False):
        p(f"  - {line}")
    for n in sorted(b_words):
        p(f"  - {n} (word)")
    p(f"- (c) extensions across: {len(ext)}" + ("".join(f"\n  - {e}" for e in ext)))
    p(f"  - bundle extensions of other modules' types (G4 today, unchanged by a split): " + (", ".join(ext_other) or "–"))
    p(f"- (d) word `Discussion` in bundle code: {sum(disc.values())}: {per(disc)}")
    p(f"- (e) imports: " + ", ".join(f"{m} ({'/'.join(sorted(v))})" for m, v in sorted(imports.items())))
    p(f"  - app modules whose names the bundle uses: " + ", ".join(f"{m} ({len(v)} files)" for m, v in sorted(used.items())))
    need = sorted(m for m in used if m not in LOWER and m != MODULE)
    p(f"  - would also need: {'AIChat' if a else ''}{', ' if a and need else ''}{', '.join(need)}" if (a or need) else "  - would also need: –")
    p(f"  - chat types ({', '.join(CHAT_TYPES)}) used: {len(res['chat'])}: " + (", ".join(res["chat"]) or "–"))
    p(f"  - their members (fields a value snapshot would carry): {sum(1 for x in res['chat'] if '.' in x)}")
    return res


def section(title):
    print()
    print("## " + title)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bundle", choices=sorted(BUNDLES), required=True)
    ap.add_argument("--with", dest="extra", action="append", default=[], help="another AIChat file (stem) that goes along")
    ap.add_argument("--modules", help="tools/build_modules.sh output folder to reuse")
    args = ap.parse_args()
    names = BUNDLES[args.bundle] + [n for n in args.extra if n not in BUNDLES[args.bundle]]
    for n in names:
        if not (ROOT / path_of(n)).is_file():
            sys.exit(f"no {path_of(n)}")
    head = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    dirty = subprocess.run(["git", "status", "--porcelain", "--", "app"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    tpm.KEEP = {MODULE, APP}  # this run only: keep AIChat's references to its own names
    with tempfile.TemporaryDirectory(prefix="aichat-split.") as tmp:
        mods, cache = args.modules or f"{tmp}/modules", f"{tmp}/cache"
        if not args.modules:
            built = subprocess.run(["zsh", "tools/build_modules.sh", mods, "-module-cache-path", cache], cwd=ROOT,
                                   capture_output=True, text=True)
            if built.returncode:
                sys.exit(built.stdout + built.stderr + "\nbuild_modules.sh failed")
        rows = []
        for module in (MODULE, APP):
            rows.extend(tpm.dump(module, mods, cache))
    rows = sorted(set(tpm.named(rows)))
    refs = tpm.Refs(rows)
    bundle = Bundle(names, ENTRIES[args.bundle])

    p(f"# aichat_split_measure HEAD {head} --bundle {args.bundle}" + "".join(f" --with {n}" for n in args.extra) +
      (" (app/ has uncommitted changes)" if dirty else ""))
    chat_rows = [r for r in rows if r[3] == MODULE]
    unplaced = [r for r in chat_rows if not r[5]]
    bundle_types = {n for f in bundle.files for n, _ in bundle.top_types(f)}
    lost = sorted({r[4] for r in unplaced if segments(r[4])[0] in bundle_types})
    synthesized = [n for n in lost if ".CodingKeys." in n or segments(n)[-1] in ("rawValue", "init(rawValue:)", "allCases")]
    other = [n for n in lost if n not in synthesized]
    p(f"references to AIChat names read (AIChat + App): {len(chat_rows)}; without a declaration place (not grouped): "
      f"{len(unplaced)}, naming a bundle type: {len(lost)} (synthesized Codable/RawRepresentable members {len(synthesized)}"
      + (f"; other: {', '.join(other)}" if other else "") + ")")
    section("Bundle")
    for f in bundle.files:
        e = bundle.entry_lines(f)
        p(f"- {stem(f)}: {lines(f)} lines" + (f", entry {e}" if e else ""))
    p(f"- total {sum(lines(f) for f in bundle.files)} lines, entry {sum(bundle.entry_lines(f) for f in bundle.files)}")
    p("- entry types (AIChat side): " + ", ".join(f"{t} ({stem(f)}:{a}-{b})" for f in bundle.files for a, b, t in bundle.ranges[f]))
    p("- core types:")
    for f in bundle.files:
        core = [n for n, ln in bundle.top_types(f) if bundle.side(f, ln) == "core"]
        if core:
            p(f"  - {stem(f)}: {', '.join(core)}")

    results = {}
    results["core"] = measure("Row 1: core (entry types on AIChat's side)", {"core"}, bundle, refs, rows)
    results["all"] = measure("Row 2: with entries", {"core", "entry"}, bundle, refs, rows)

    section("Summary")
    p("Internal counts add the internal top-level types found only as words (the type must open too).")
    p()
    p("| row | (a) internal (AST + words) / public | (b) newly public (AST + words) / already public | (c) | (d) | "
      "(e) needs AIChat | chat fields |")
    p("|---|---:|---:|---:|---:|---|---:|")
    for key, label in (("core", "core"), ("all", "with entries")):
        r = results[key]
        a_n, b_n = len(r["a_int"]) + len(r["a_words"]), len(r["b_int"]) + len(r["b_words"])
        p(f"| {label} | {a_n} ({len(r['a_int'])} + {len(r['a_words'])}) / {len(r['a']) - len(r['a_int'])} | "
          f"{b_n} ({len(r['b_int'])} + {len(r['b_words'])}) / {len(r['b']) - len(r['b_int'])} | {len(r['ext'])} | "
          f"{sum(r['disc'].values())} | {'yes' if r['a'] or r['a_words'] else 'no'} | {sum(1 for x in r['chat'] if '.' in x)} |")


if __name__ == "__main__":
    main()
