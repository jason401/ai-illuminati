#!/usr/bin/env python3
"""Raw data list: finds data files in the given folders and adds them to data/MANIFEST.tsv (path, bytes, sha256, note).

  python3 tools/data_manifest.py <folder or file> ...   scan these (read only; nothing is copied or moved)
  python3 tools/data_manifest.py                        scan the folders listed in data/SOURCES.txt
  --dry       only print what would be added        --rehash   also re-hash rows already listed and report changes

The note says what is inside: .mat variables (v7.3 through h5py, older through scipy), .h5 datasets, .csv/.tsv columns
and rows, .npy shape. Without h5py/scipy it re-runs itself with ~/.venvs/paper/bin/python when that exists; otherwise
the note says what to install. Existing rows are kept as they are (paper_check --data re-hashes them).
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import os
import sys

DATA = {".mat", ".h5", ".hdf5", ".csv", ".tsv", ".txt", ".dat", ".npy", ".npz", ".tdms", ".xlsx", ".bin", ".mph", ".json"}
SKIP_DIRS = {".git", "__pycache__", "node_modules", ".venv", "build", "figures", "manuscript", "results"}
MAX_FILES = 5000
VENV = os.path.expanduser("~/.venvs/paper/bin/python")


def have(module):
    try:
        __import__(module)
        return True
    except Exception:
        return False


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def short(items, limit=8):
    items = list(items)
    return ", ".join(items[:limit]) + (f", … (+{len(items) - limit})" if len(items) > limit else "")


def h5_summary(path):
    import h5py
    found = []

    def visit(name, obj):
        if isinstance(obj, h5py.Dataset) and not name.startswith("#"):
            found.append(f"{name}[{'x'.join(map(str, obj.shape))}] {obj.dtype}")
    with h5py.File(path, "r") as f:
        f.visititems(visit)
    return short(found)


def mat_summary(path):
    with open(path, "rb") as f:
        head = f.read(128)
    if b"MATLAB 7.3" in head or head[:8] == b"\x89HDF\r\n\x1a\n":
        return "mat v7.3: " + h5_summary(path) if have("h5py") else "mat v7.3 (needs h5py)"
    if have("scipy"):
        import scipy.io
        return "mat: " + short(f"{n}[{'x'.join(map(str, s))}] {c}" for n, s, c in scipy.io.whosmat(path))
    return "mat v5 (needs scipy)"


def table_summary(path, delimiter):
    with open(path, newline="", encoding="utf-8", errors="replace") as f:
        sample = f.read(4096)
        f.seek(0)
        if delimiter is None:
            try:
                delimiter = csv.Sniffer().sniff(sample, delimiters=",\t; ").delimiter
            except csv.Error:
                return ""
        reader = csv.reader(f, delimiter=delimiter)
        header = next(reader, [])
        rows = sum(1 for _ in reader)
    return f"{rows} rows × {len(header)} cols: {short(h.strip() for h in header)}"


def npy_summary(path):
    import numpy as np
    a = np.load(path, mmap_mode="r", allow_pickle=False)
    return f"npy [{'x'.join(map(str, a.shape))}] {a.dtype}"


def summary(path):
    ext = os.path.splitext(path)[1].lower()
    try:
        if ext == ".mat":
            return mat_summary(path)
        if ext in (".h5", ".hdf5"):
            return "h5: " + h5_summary(path) if have("h5py") else "h5 (needs h5py)"
        if ext in (".csv", ".tsv"):
            return table_summary(path, "\t" if ext == ".tsv" else ",")
        if ext in (".txt", ".dat") and os.path.getsize(path) < 200 << 20:
            return table_summary(path, None)
        if ext == ".npy" and have("numpy"):
            return npy_summary(path)
    except Exception as e:  # an unreadable file is still listed, with why
        return f"unreadable: {type(e).__name__}: {str(e)[:80]}"
    return ""


def candidates(targets):
    for target in targets:
        target = os.path.abspath(os.path.expanduser(target))
        if os.path.isfile(target):
            yield target
            continue
        for folder, dirs, files in os.walk(target):
            dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d not in SKIP_DIRS)
            for name in sorted(files):
                if not name.startswith(".") and not name.startswith("~$") and os.path.splitext(name)[1].lower() in DATA:
                    yield os.path.join(folder, name)


def read_manifest(path):
    rows = []
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as f:
            rows = f.read().splitlines()
    return rows


def shown_path(full, root):
    rel = os.path.relpath(full, root)
    return full if rel.startswith("..") else rel


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("targets", nargs="*")
    ap.add_argument("--root", default=".")
    ap.add_argument("--dry", action="store_true")
    ap.add_argument("--rehash", action="store_true")
    a = ap.parse_args(argv)
    if not (have("h5py") and have("scipy")) and os.path.exists(VENV) and os.path.realpath(sys.executable) != os.path.realpath(VENV) \
            and not os.environ.get("DATA_MANIFEST_NO_VENV"):
        os.environ["DATA_MANIFEST_NO_VENV"] = "1"
        os.execv(VENV, [VENV, os.path.abspath(__file__)] + (argv if argv is not None else sys.argv[1:]))
    root = os.path.abspath(a.root)
    manifest = os.path.join(root, "data", "MANIFEST.tsv")
    targets = a.targets
    if not targets:
        sources = os.path.join(root, "data", "SOURCES.txt")
        if os.path.isfile(sources):
            with open(sources, encoding="utf-8") as f:
                targets = [l.strip() for l in f if l.strip() and not l.startswith("#")]
    if not targets:
        print("data_manifest: give folders, or list them in data/SOURCES.txt (one per line)")
        return 2
    lines = read_manifest(manifest) or ["# Raw data: read only, outside Git. One line per file: path (absolute or relative)<TAB>bytes<TAB>sha256<TAB>what it is",
                                        "path\tbytes\tsha256\tnote"]
    known = {}
    for i, line in enumerate(lines):
        if line.strip() and not line.startswith("#") and not line.startswith("path\t"):
            known[line.split("\t")[0]] = i
    added = changed = 0
    for n, full in enumerate(candidates(targets)):
        if n >= MAX_FILES:
            print(f"stopped at {MAX_FILES} files: give narrower folders")
            break
        key = shown_path(full, root)
        if key in known and not a.rehash:
            continue
        size = os.path.getsize(full)
        row = "\t".join([key, str(size), "" if a.dry else sha256(full), summary(full).replace("\t", " ")])
        print(("would add " if a.dry else "") + row)
        if key in known:
            # Raw data is read only: a different size or hash is reported, never written over the record.
            old = lines[known[key]].split("\t")
            if not a.dry and old[1:3] != row.split("\t")[1:3]:
                print(f"CHANGED {key}: recorded {old[1] if len(old) > 1 else '?'} bytes, now {size}")
                changed += 1
        else:
            lines.append(row)
            known[key] = len(lines) - 1
            added += 1
    if not a.dry and added:
        os.makedirs(os.path.dirname(manifest), exist_ok=True)
        with open(manifest, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
    print(f"data_manifest: {added} added, {changed} changed" + (" (dry run)" if a.dry else f" → {os.path.relpath(manifest, root)}"))
    if not have("h5py"):
        print("note: h5py is not installed, so .mat v7.3 and .h5 contents are not summarized")
    return 1 if changed else 0


if __name__ == "__main__":
    sys.exit(main())
