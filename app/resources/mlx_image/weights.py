"""The converted model on disk: one safetensors file per part, manifest.json written last.

A folder without manifest.json is an unfinished conversion and is never loaded. A manifest of a newer format or of a
family this engine does not know asks for an app update instead of drawing noise.
"""
import hashlib
import json
import os

FORMAT = 1
MANIFEST = "manifest.json"


class Unsupported(Exception):
    pass


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 22), b""):
            h.update(chunk)
    return h.hexdigest()


def read_manifest(folder, families=("z-image", "qwen-image-2.1")):
    path = os.path.join(folder, MANIFEST)
    if not os.path.exists(path):
        raise Unsupported("not converted yet: %s has no %s" % (folder, MANIFEST))
    with open(path) as f:
        m = json.load(f)
    if m.get("format", 0) > FORMAT or m.get("family") not in families:
        raise Unsupported("this model needs a newer app: format %s, family %s" % (m.get("format"), m.get("family")))
    for rel, info in m["files"].items():
        p = os.path.join(folder, rel)
        if not os.path.exists(p) or os.path.getsize(p) != info["bytes"]:
            raise Unsupported("a file of the model is missing or cut short: %s" % rel)
    return m


def verify(folder):
    """Full hash check (slow: reads every byte). Returns the files that differ."""
    m = read_manifest(folder, families=(read_family(folder),))
    return [rel for rel, info in m["files"].items() if sha256(os.path.join(folder, rel)) != info["sha256"]]


def read_family(folder):
    with open(os.path.join(folder, MANIFEST)) as f:
        return json.load(f).get("family")


def write_manifest(folder, manifest):
    files = {}
    for root, _, names in os.walk(folder):
        for n in sorted(names):
            if n == MANIFEST or n.startswith("."):
                continue
            p = os.path.join(root, n)
            files[os.path.relpath(p, folder)] = {"bytes": os.path.getsize(p), "sha256": sha256(p)}
    manifest = dict(manifest, format=FORMAT, files=files, bytes=sum(f["bytes"] for f in files.values()))
    tmp = os.path.join(folder, MANIFEST + ".tmp")
    with open(tmp, "w") as f:
        json.dump(manifest, f, indent=1, sort_keys=True)
    os.replace(tmp, os.path.join(folder, MANIFEST))
    return manifest


def load(module, folder, rel, manifest):
    """Loads one part into its module. A linear layer is quantized here exactly when the file has its scales."""
    import mlx.core as mx
    import mlx.nn as nn
    w = mx.load(os.path.join(folder, rel))
    quantized = {k[:-len(".scales")] for k in w if k.endswith(".scales")}
    if quantized:
        q = manifest["quant"]
        nn.quantize(module, group_size=q["group_size"], bits=q["bits"], class_predicate=lambda p, m: p in quantized)
    module.load_weights(list(w.items()), strict=True)
    module.eval()
    mx.eval(module.parameters())
    return module
