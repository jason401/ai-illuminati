"""Engine check of app/resources/mlx_image with a tiny random Z-Image (needs mlx; run by tools/mlx_image_check.sh).

A fake Hugging Face snapshot in the original layout (names, float32 DiT, torch conv layout) goes through convert, then:
the manifest comes last and a cut conversion is not loaded; one stage and two stages give the same latent; a cancel
stops between steps and the next request works; the decoded image has the asked size; img2img runs only the steps its
strength leaves, and the encoder can be added later to a folder converted without it.
"""
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "app", "resources"))

import mlx.core as mx
import mlx.nn as nn
from mlx.utils import tree_flatten

from mlx_image import convert, engine, png, weights, zimage

T = {"all_f_patch_size": [1], "all_patch_size": [2], "axes_dims": [16, 16, 16], "axes_lens": [64, 32, 32],
     "cap_feat_dim": 64, "dim": 192, "in_channels": 16, "n_heads": 4, "n_kv_heads": 4, "n_layers": 4,
     "n_refiner_layers": 2, "norm_eps": 1e-5, "qk_norm": True, "rope_theta": 256.0, "t_scale": 1000.0}
TEXT = {"num_attention_heads": 4, "num_key_value_heads": 2, "head_dim": 16, "hidden_size": 64, "intermediate_size": 128,
        "rms_norm_eps": 1e-6, "rope_theta": 1e6, "vocab_size": 300, "num_hidden_layers": 3}
VAE = {"block_out_channels": [32, 32, 64, 64], "latent_channels": 16, "layers_per_block": 2, "out_channels": 3,
       "scaling_factor": 0.3611, "shift_factor": 0.1159}
failures = []


def check(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failures.append(what)


def dump(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f)


def fake_snapshot(src):
    mx.random.seed(1)
    dump(os.path.join(src, "model_index.json"), {"_class_name": "ZImagePipeline"})
    dump(os.path.join(src, "transformer", "config.json"), T)
    dump(os.path.join(src, "text_encoder", "config.json"), TEXT)
    dump(os.path.join(src, "vae", "config.json"), dict(VAE, down_block_types=[]))
    dump(os.path.join(src, "scheduler", "scheduler_config.json"), {"shift": 3.0, "use_dynamic_shifting": False})
    dit = {}
    scale = lambda v: v * 0.2 if v.ndim > 1 else v
    for prefix, m in (("t_embedder.", zimage.TimeEmbed(min(T["dim"], 256))), ("", zimage.Pre(T)), ("final_layer.", zimage.Head(T))):
        dit.update({prefix + k: scale(v) for k, v in tree_flatten(m.parameters())})
    for i in range(T["n_layers"]):
        dit.update({"layers.%d.%s" % (i, k): scale(v) for k, v in tree_flatten(zimage.Block(T["dim"], T["n_heads"], 1e-5).parameters())})
    dit = {k.replace("x_embedder.", "all_x_embedder.2-1.").replace("final_layer.", "all_final_layer.2-1."): v.astype(mx.float32)
           for k, v in dit.items()}
    half = sorted(dit)[: len(dit) // 2]          # two shards, like the real snapshot
    os.makedirs(os.path.join(src, "transformer"), exist_ok=True)
    mx.save_safetensors(os.path.join(src, "transformer", "a.safetensors"), {k: dit[k] for k in half})
    mx.save_safetensors(os.path.join(src, "transformer", "b.safetensors"), {k: v for k, v in dit.items() if k not in half})
    text = {"model.embed_tokens.weight": nn.Embedding(TEXT["vocab_size"], TEXT["hidden_size"]).weight}
    for i in range(TEXT["num_hidden_layers"]):
        text.update({"model.layers.%d.%s" % (i, k): v for k, v in tree_flatten(zimage.TextLayer(TEXT).parameters())})
    text["model.norm.weight"] = mx.ones((TEXT["hidden_size"],))
    os.makedirs(os.path.join(src, "text_encoder"), exist_ok=True)
    mx.save_safetensors(os.path.join(src, "text_encoder", "model.safetensors"), {k: v.astype(mx.bfloat16) for k, v in text.items()})
    vae = {"decoder." + k: (v.transpose(0, 3, 1, 2) if v.ndim == 4 else v) for k, v in tree_flatten(zimage.Decoder(VAE).parameters())}
    vae.update({"encoder." + k: (v.transpose(0, 3, 1, 2) if v.ndim == 4 else v) for k, v in tree_flatten(zimage.Encoder(VAE).parameters())})
    mx.save_safetensors(os.path.join(src, "vae", "diffusion_pytorch_model.safetensors"), {k: v.astype(mx.bfloat16) for k, v in vae.items()})
    from tokenizers import Tokenizer, models, pre_tokenizers
    vocab = {"<unk>": 0, "<|im_start|>": 1, "<|im_end|>": 2}
    for w in "user assistant a cat flying over the sea".split():
        vocab[w] = len(vocab)
    tok = Tokenizer(models.WordLevel(vocab, unk_token="<unk>"))
    tok.pre_tokenizer = pre_tokenizers.Whitespace()
    tok.add_special_tokens(["<|im_start|>", "<|im_end|>"])
    os.makedirs(os.path.join(src, "tokenizer"), exist_ok=True)
    tok.save(os.path.join(src, "tokenizer", "tokenizer.json"))


def main():
    root = tempfile.mkdtemp(prefix="mlx-image-check-")
    src, out = os.path.join(root, "snapshot"), os.path.join(root, "out")
    fake_snapshot(src)

    # A conversion cut in the middle leaves no manifest and is not loaded; the next run starts over.
    class Cut(Exception):
        pass

    def cut(**kw):
        if kw.get("convert") == 3:
            raise Cut()
    try:
        convert.convert(src, out, emit=cut)
    except Cut:
        pass
    check(not os.path.exists(os.path.join(out, "manifest.json")), "cut conversion has no manifest")
    try:
        weights.read_manifest(out)
        check(False, "cut conversion refused")
    except weights.Unsupported:
        check(True, "cut conversion refused")

    steps = []
    m = convert.convert(src, out, bits=4, group_size=32, repo="fake/z", revision="0" * 40, emit=lambda **kw: steps.append(kw))
    check(steps[-1]["convert"] == steps[-1]["of"] == T["n_layers"] + 6, "progress counts every part")
    check(os.path.exists(os.path.join(out, m["parts"]["vae_encoder"])), "the encoder is kept")
    check(m["family"] == "z-image" and m["quant"]["bits"] == 4, "manifest family and quant")
    check(len(m["parts"]["blocks"]) == T["n_layers"] and all(os.path.exists(os.path.join(out, p)) for p in m["parts"]["blocks"]),
          "one file per block")
    check(weights.verify(out) == [], "hashes match")
    check("embed_tokens.scales" in mx.load(os.path.join(out, m["parts"]["text"])), "text embedding quantized")
    check("x_embedder.weight" in mx.load(os.path.join(out, m["parts"]["pre"])), "patch embedding kept in bf16")
    try:
        convert.convert(src, out, emit=lambda **kw: None)
        check(False, "a finished folder is not overwritten")
    except FileExistsError:
        check(True, "a finished folder is not overwritten")

    manifest = weights.read_manifest(out)
    fam = zimage.ZImage(out, manifest)
    W, H = 256, 192
    x0 = engine.noise(fam, W, H, 7)
    seen = []
    img, info = engine.generate(fam, engine.stages_for(fam), "a cat flying over the sea", W, H, steps=3,
                                latent=x0, progress=lambda i, n: seen.append((i, n)))
    check(img.shape == (H, W, 3) and img.dtype == mx.uint8, "image size %s" % (img.shape,))
    check(seen == [(1, 3), (2, 3), (3, 3)], "progress per step")
    check("peak_gb" in info, "timings and peak memory")

    # The same request through two stages split after block 2 gives the same latent (what two Macs will do).
    def latent_of(stages):
        cond = fam.encode("a cat flying")
        ctx = fam.prepare(cond.shape[0], W, H)
        fam.condition(cond, ctx)
        temb = fam.temb(0.7)
        hidden = fam.pre(x0, temb, ctx)
        for s in stages:
            hidden = s(hidden, temb, ctx)
        return hidden
    a, b = latent_of(engine.stages_for(fam)), latent_of(engine.stages_for(fam, (2,)))
    check(mx.array_equal(a, b).item(), "one stage == two stages")

    # A stage that loads only its blocks gives the same result as the full family.
    part = zimage.ZImage(out, manifest, text=False, pre=False, blocks=[2, 3], head=True, vae=False)
    ctx = fam.prepare(5, W, H)
    fam.condition(fam.encode("a cat flying"), ctx)
    temb = fam.temb(0.5)
    hidden = fam.pre(x0, temb, ctx)
    hidden = engine.LocalStage(fam, 0, 2, False)(hidden, temb, ctx)
    ctx2 = part.prepare(ctx["cap_len"], W, H)
    full = engine.LocalStage(fam, 2, 4, True)(hidden, temb, ctx)
    remote = engine.LocalStage(part, 2, 4, True)(hidden, part.temb(0.5), ctx2)
    check(mx.array_equal(full, remote).item(), "a stage with only its own blocks matches")

    # Odd grids get padding tokens (7x9 = 63 image tokens) and still work.
    img, _ = engine.generate(fam, engine.stages_for(fam), "a", 112, 144, steps=1)
    check(img.shape == (144, 112, 3), "padded grid")

    # A cancel stops between steps; the next request still works.
    calls = []
    try:
        engine.generate(fam, engine.stages_for(fam), "a cat", W, H, steps=4, progress=lambda i, n: calls.append(i),
                        cancelled=lambda: len(calls) >= 2)
        check(False, "cancel stops")
    except engine.Cancelled:
        check(calls == [1, 2], "cancel stops between steps")
    img, _ = engine.generate(fam, engine.stages_for(fam), "a cat", W, H, steps=1)
    check(img.shape == (H, W, 3), "a request after a cancel works")

    # img2img: the picture's latent at the asked size, only the steps the strength leaves, 1.0 is drawing from words.
    import numpy as np
    photo = np.asarray(img)
    z = fam.encode_image(photo)
    check(z.shape == fam.latent_shape(W, H), "encoded latent shape %s" % (z.shape,))
    seen = []
    img2, info = engine.generate(fam, engine.stages_for(fam), "a cat", W, H, seed=3, steps=8, image=photo, strength=0.6,
                                 progress=lambda i, n: seen.append((i, n)))
    check(img2.shape == (H, W, 3) and info["start"] == 3 and seen == [(i, 5) for i in range(1, 6)], "strength 0.6 runs 5 of 8 steps")
    full, _ = engine.generate(fam, engine.stages_for(fam), "a cat", W, H, seed=3, steps=2)
    same, _ = engine.generate(fam, engine.stages_for(fam), "a cat", W, H, seed=3, steps=2, image=photo, strength=1.0)
    check(mx.array_equal(full, same).item(), "strength 1 draws as from words")
    # A folder converted before the encoder was kept gets it from the snapshot's vae/ alone.
    m3 = json.load(open(os.path.join(out, "manifest.json")))
    del m3["parts"]["vae_encoder"]
    os.remove(os.path.join(out, "vae", "encoder.safetensors"))
    m3 = weights.write_manifest(out, {k: v for k, v in m3.items() if k not in ("files", "bytes")})
    old = zimage.ZImage(out, weights.read_manifest(out))
    try:
        old.encode_image(photo)
        check(False, "no encoder: refused")
    except weights.Unsupported:
        check(True, "no encoder: refused")
    added = convert.add_encoder(src, out, emit=lambda **kw: None)
    check(added["parts"]["vae_encoder"] == "vae/encoder.safetensors" and weights.verify(out) == [], "encoder added, hashes match")
    again = zimage.ZImage(out, weights.read_manifest(out)).encode_image(photo)
    check(mx.allclose(again, z).item(), "the added encoder is the same")

    data = png.encode(bytes(memoryview(img)), W, H)
    check(png.decode_size(data) == (W, H), "png size")

    # A manifest from a newer app is refused instead of drawing noise.
    m2 = json.load(open(os.path.join(out, "manifest.json")))
    m2["format"] = weights.FORMAT + 1
    json.dump(m2, open(os.path.join(out, "manifest.json"), "w"))
    try:
        weights.read_manifest(out)
        check(False, "newer format refused")
    except weights.Unsupported:
        check(True, "newer format refused")

    print("%d failure(s)" % len(failures))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
