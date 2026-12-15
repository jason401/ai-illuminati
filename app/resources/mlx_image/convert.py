"""Hugging Face picture model snapshot -> the engine's folder (4-bit by default), one part at a time.

    python -m mlx_image.convert SNAPSHOT OUT [--bits 4|8|16] [--repo R --revision SHA]
    python -m mlx_image.convert --add-encoder SNAPSHOT OUT     a folder converted before the encoder was kept: only
                                                               SNAPSHOT/vae is read (about 170 MB to download)

Peak memory stays near one block (the original transformer is float32: a block is about 0.8 GB before it is cast).
Progress is one JSON object per line: {"convert": done, "of": total, "part": name}. manifest.json comes last, so a cut
conversion leaves a folder that nothing loads; running again starts that folder over.
Qwen-Image 2.1 (qwen21.convert) converts what the snapshot has of its three groups and keeps finished groups across
runs; until the last group it prints {"partial": [...], "missing": [...]} instead of {"done": ...}.
"""
import argparse
import json
import os
import shutil
import sys

from . import weights

FAMILIES = {"ZImagePipeline": "z-image", "QwenImage21Pipeline": "qwen-image-2.1"}


def read(path):
    with open(path) as f:
        return json.load(f)


def family_of(src):
    """The family for a snapshot from its model_index.json, or Unsupported (checked again before any download)."""
    cls = read(os.path.join(src, "model_index.json")).get("_class_name")
    if cls not in FAMILIES:
        raise weights.Unsupported("this picture model is not supported yet: %s" % cls)
    return FAMILIES[cls]


def lazy_tensors(folder):
    """Every tensor of a (sharded) safetensors folder; MLX reads the bytes only when a tensor is used."""
    import mlx.core as mx
    out = {}
    for name in sorted(os.listdir(folder)):
        if name.endswith(".safetensors"):
            out.update(mx.load(os.path.join(folder, name)))
    return out


def vae_part(vae, prefix):
    """One half of the VAE, convolutions in MLX's channels-last layout."""
    return [(k[len(prefix):], v.transpose(0, 2, 3, 1) if v.ndim == 4 else v) for k, v in vae.items() if k.startswith(prefix)]


def save_encoder(vae, cfg_vae, out):
    """The VAE encoder unquantized (about 70 MB): it turns a picture into the starting latent of img2img."""
    import mlx.core as mx
    from mlx.utils import tree_flatten
    from . import zimage
    m = zimage.Encoder(cfg_vae)
    m.load_weights(vae_part(vae, "encoder."), strict=True)
    rel = "vae/encoder.safetensors"
    flat = dict(tree_flatten(m.parameters()))
    mx.eval(flat)
    mx.save_safetensors(os.path.join(out, rel), flat, metadata={"format": "mlx"})
    return rel


def add_encoder(src, out, emit=None):
    """Adds the encoder to a folder converted without it; manifest.json is written again last (an add cut on the way
    leaves the old manifest, which still loads)."""
    emit = emit or (lambda **kw: print(json.dumps(kw), flush=True))
    m = weights.read_manifest(out)
    if m["parts"].get("vae_encoder"):
        return m
    cfg_vae = read(os.path.join(src, "vae", "config.json"))
    if any(cfg_vae.get(k) != v for k, v in m["config"]["vae"].items()):
        raise weights.Unsupported("the downloaded VAE does not match this model")
    emit(convert=0, of=1, part="vae encoder")
    rel = save_encoder(lazy_tensors(os.path.join(src, "vae")), cfg_vae, out)
    m = {k: v for k, v in m.items() if k not in ("files", "bytes", "format")}
    m["parts"] = dict(m["parts"], vae_encoder=rel)
    m = weights.write_manifest(out, m)
    emit(convert=1, of=1, part="vae encoder")
    return m


def convert(src, out, bits=4, group_size=64, repo=None, revision=None, emit=None):
    import mlx.core as mx
    import mlx.nn as nn
    from mlx.utils import tree_flatten
    from . import zimage

    emit = emit or (lambda **kw: print(json.dumps(kw), flush=True))
    family = family_of(src)
    if family == "qwen-image-2.1":
        from . import qwen21
        return qwen21.convert(src, out, bits, group_size, repo, revision, emit)
    if os.path.exists(os.path.join(out, weights.MANIFEST)):
        raise FileExistsError("already converted: %s" % out)
    if os.path.isdir(out):
        shutil.rmtree(out)                 # an unfinished conversion
    for sub in ("dit", "text", "vae"):
        os.makedirs(os.path.join(out, sub))

    cfg_t = read(os.path.join(src, "transformer", "config.json"))
    cfg_text = read(os.path.join(src, "text_encoder", "config.json"))
    cfg_vae = read(os.path.join(src, "vae", "config.json"))
    sched = read(os.path.join(src, "scheduler", "scheduler_config.json"))
    if sched.get("use_dynamic_shifting"):
        raise weights.Unsupported("dynamic shifting is not supported yet")
    text_layers = cfg_text["num_hidden_layers"] - 1          # the reference uses hidden_states[-2]
    n = cfg_t["n_layers"]
    quant = bits < 16
    total, done = n + 6, 0
    parts = {"blocks": []}

    def save(module, rel, predicate=None, prefix=""):
        if quant and predicate:
            nn.quantize(module, group_size=group_size, bits=bits, class_predicate=predicate)
        flat = {prefix + k: v for k, v in tree_flatten(module.parameters())}
        mx.eval(flat)
        return flat if rel is None else mx.save_safetensors(os.path.join(out, rel), flat, metadata={"format": "mlx"})

    def step(name):
        nonlocal done
        done += 1
        emit(convert=done, of=total, part=name)

    def rename(k):
        return k.replace("all_x_embedder.2-1.", "x_embedder.").replace("all_final_layer.2-1.", "final_layer.")

    dit = {rename(k): v for k, v in lazy_tensors(os.path.join(src, "transformer")).items()}

    def take(prefix, strip=True):
        return [(k[len(prefix):] if strip else k, v.astype(mx.bfloat16)) for k, v in dit.items() if k.startswith(prefix)]

    linear = lambda p, m: isinstance(m, nn.Linear)
    dim = min(cfg_t["dim"], zimage.ADALN)

    m = zimage.TimeEmbed(dim)
    m.load_weights(take("t_embedder."), strict=True)
    parts["time"] = "dit/time.safetensors"
    save(m, parts["time"])
    step("time")

    m = zimage.Pre(cfg_t)
    m.load_weights([w for p in ("x_embedder.", "cap_embedder.", "x_pad_token", "cap_pad_token", "noise_refiner.",
                                "context_refiner.") for w in take(p, strip=False)], strict=True)
    parts["pre"] = "dit/pre.safetensors"
    save(m, parts["pre"], lambda p, m: isinstance(m, nn.Linear) and "refiner" in p)
    step("pre")

    for i in range(n):
        m = zimage.Block(cfg_t["dim"], cfg_t["n_heads"], cfg_t["norm_eps"])
        m.load_weights(take("layers.%d." % i), strict=True)
        rel = "dit/block-%02d.safetensors" % i
        save(m, rel, linear)
        parts["blocks"].append(rel)
        step("block %d" % i)

    m = zimage.Head(cfg_t)
    m.load_weights(take("final_layer."), strict=True)
    parts["head"] = "dit/head.safetensors"
    save(m, parts["head"])
    step("head")
    del dit

    text = lazy_tensors(os.path.join(src, "text_encoder"))
    flat = {}
    emb = nn.Module()                     # nn.quantize skips a root module, so the embedding sits under one
    emb.embed_tokens = nn.Embedding(cfg_text["vocab_size"], cfg_text["hidden_size"])
    emb.load_weights([("embed_tokens.weight", text["model.embed_tokens.weight"])], strict=True)
    flat.update(save(emb, None, lambda p, m: hasattr(m, "to_quantized")))
    for i in range(text_layers):
        m = zimage.TextLayer(cfg_text)
        pre = "model.layers.%d." % i
        m.load_weights([(k[len(pre):], v) for k, v in text.items() if k.startswith(pre)], strict=True)
        flat.update(save(m, None, linear, "layers.%d." % i))
    parts["text"] = "text/model.safetensors"
    mx.save_safetensors(os.path.join(out, parts["text"]), flat, metadata={"format": "mlx"})
    del flat, text
    parts["tokenizer"] = "text/tokenizer.json"
    shutil.copyfile(os.path.join(src, "tokenizer", "tokenizer.json"), os.path.join(out, parts["tokenizer"]))
    step("text encoder")

    vae = lazy_tensors(os.path.join(src, "vae"))
    m = zimage.Decoder(cfg_vae)
    m.load_weights(vae_part(vae, "decoder."), strict=True)
    parts["vae"] = "vae/decoder.safetensors"
    save(m, parts["vae"])
    step("vae")
    parts["vae_encoder"] = save_encoder(vae, cfg_vae, out)
    step("vae encoder")

    keep = ("num_attention_heads", "num_key_value_heads", "head_dim", "hidden_size", "intermediate_size",
            "rms_norm_eps", "rope_theta", "vocab_size", "num_hidden_layers")
    manifest = {
        "family": family, "name": os.path.basename(os.path.normpath(out)),
        "source": {"repo": repo, "revision": revision, "class": "ZImagePipeline"},
        "quant": {"bits": bits, "group_size": group_size, "mode": "affine"} if quant else {"bits": 16},
        "config": {"transformer": cfg_t, "text": {k: cfg_text[k] for k in keep}, "text_layers": text_layers,
                   "vae": {k: cfg_vae[k] for k in ("block_out_channels", "latent_channels", "layers_per_block",
                                                    "out_channels", "scaling_factor", "shift_factor")},
                   "scheduler": {"shift": sched.get("shift", 1.0)}, "max_tokens": 512},
        "defaults": {"steps": 8, "size": "768x768"},
        "parts": parts,
    }
    return weights.write_manifest(out, manifest)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--add-encoder", action="store_true")
    ap.add_argument("src")
    ap.add_argument("out")
    ap.add_argument("--bits", type=int, default=4, choices=(4, 8, 16))
    ap.add_argument("--repo")
    ap.add_argument("--revision")
    a = ap.parse_args(argv)
    try:
        m = add_encoder(a.src, a.out) if a.add_encoder else convert(a.src, a.out, a.bits, repo=a.repo, revision=a.revision)
    except (weights.Unsupported, FileExistsError) as e:
        print(json.dumps({"error": str(e)}), flush=True)
        return 2
    if "partial" in m:          # a model converted in groups: the next download brings the rest
        print(json.dumps({"partial": m["partial"], "missing": m["missing"]}), flush=True)
        return 0
    print(json.dumps({"done": True, "bytes": m["bytes"]}), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
