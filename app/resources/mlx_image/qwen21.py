"""Qwen-Image 2.1 (Qwen/Qwen-Image-2.1-Turbo) in MLX: the Qwen3-VL text encoder, the single-stream DiT in parts,
the RGBA VAE.

Written from the diffusers reference (transformer_qwenimage21.py, autoencoder_kl_qwenimage21.py,
pipeline_qwenimage21.py; Apache-2.0). Module names follow the checkpoint, so the original tensors load without a
mapping table. What differs from Z-Image, in the reference's own terms:
- one joint sequence: the prompt's tokens, then the picture's tokens (one per 16x16 pixels, latents unpatched);
- block-causal attention with `causal_condition`: the prompt's tokens see only earlier prompt tokens and are modulated
  from t = 0, so their keys and values are the same at every step. `condition` runs them once per request and keeps
  them (the reference's KV cache); a step runs only the picture's tokens;
- one modulation for all blocks (scale and gate, no shift), computed once per step in `temb`;
- the sampler's sigmas come from the model (model_index.json sample_sigmas), the timestep is sigma itself;
- the VAE is Wan's causal 3D one folded to a single frame (RGBA, 16x), with RMS norms and residual down/up blocks.
"""
import math

import mlx.core as mx
import mlx.nn as nn

from .zimage import TextEncoder, apply_rope, conv, rope_tables

SYSTEM = "Comprehend and analyze the provided prompt."
TEMPLATE = "<|im_start|>system\n%s<|im_end|>\n<|im_start|>user\n%%s<|im_end|>\n<|im_start|>assistant\n" % SYSTEM
DROP = "<|im_start|>system\n%s<|im_end|>\n" % SYSTEM       # the reference drops these leading tokens' states
SLOT = 4                # latent tokens per vision slot of the encoder (a 2x2 group): sizes are multiples of 32


def layer_norm(x, eps=1e-6):
    return mx.fast.layer_norm(x, None, None, eps)


class ZeroCenterRMSNorm(nn.Module):
    """The checkpoint stores scale - 1."""

    def __init__(self, dim, eps):
        super().__init__()
        self.weight = mx.zeros((dim,))
        self.eps = eps

    def __call__(self, x):
        return mx.fast.rms_norm(x.astype(mx.float32), self.weight.astype(mx.float32) + 1, self.eps).astype(x.dtype)


class TimestepEmbedder(nn.Module):
    def __init__(self, dim, freq=256):
        super().__init__()
        self.linear_1 = nn.Linear(freq, dim, bias=False)
        self.linear_2 = nn.Linear(dim, dim, bias=False)


class TimeTextEmbed(nn.Module):
    def __init__(self, dim):
        super().__init__()
        self.timestep_embedder = TimestepEmbedder(dim)


class TextProjection(nn.Module):
    def __init__(self, cin, dim, eps):
        super().__init__()
        self.text_norm = ZeroCenterRMSNorm(cin, eps)
        self.in_layer = nn.Linear(cin, dim, bias=False)
        self.out_layer = nn.Linear(dim, dim, bias=False)

    def __call__(self, x):
        return self.out_layer(nn.gelu_approx(self.in_layer(self.text_norm(x))))


class NormOut(nn.Module):
    def __init__(self, dim):
        super().__init__()
        self.linear = nn.Linear(dim, dim, bias=False)


class Embed(nn.Module):
    """Everything of the DiT outside its blocks (about 270 MB, kept in bf16): timestep, text and latent in, the shared
    modulation, the final norm and projection."""

    def __init__(self, cfg):
        super().__init__()
        dim = cfg["num_attention_heads"] * cfg["attention_head_dim"]
        self.time_text_embed = TimeTextEmbed(dim)
        self.txt_in = TextProjection(cfg["context_in_dim"], dim, cfg["eps"])
        self.img_in = nn.Linear(cfg["in_channels"], dim, bias=False)
        self.modulation = [nn.SiLU(), nn.Linear(dim, 4 * dim, bias=False)]
        self.norm_out = NormOut(dim)
        self.proj_out = nn.Linear(dim, cfg["out_channels"], bias=False)

    def time(self, t):
        """(len(t), dim) for timesteps in [0, 1]: cos first, then sin, of 1000 t."""
        half = 128
        freqs = mx.exp(-math.log(10000.0) * mx.arange(half, dtype=mx.float32) / half)
        args = (1000.0 * t.astype(mx.float32))[:, None] * freqs[None]
        x = mx.concatenate([mx.cos(args), mx.sin(args)], axis=-1).astype(mx.bfloat16)
        e = self.time_text_embed.timestep_embedder
        return e.linear_2(nn.silu(e.linear_1(x)))


class Attention(nn.Module):
    def __init__(self, dim, heads, eps):
        super().__init__()
        self.heads = heads
        self.scale = (dim // heads) ** -0.5
        self.to_q = nn.Linear(dim, dim, bias=False)
        self.to_k = nn.Linear(dim, dim, bias=False)
        self.to_v = nn.Linear(dim, dim, bias=False)
        self.to_out = [nn.Linear(dim, dim, bias=False)]
        self.norm_q = nn.RMSNorm(dim // heads, eps=eps)
        self.norm_k = nn.RMSNorm(dim // heads, eps=eps)

    def qkv(self, x, rope):
        B, L, _ = x.shape
        q = self.norm_q(self.to_q(x).reshape(B, L, self.heads, -1))
        k = self.norm_k(self.to_k(x).reshape(B, L, self.heads, -1))
        v = self.to_v(x).reshape(B, L, self.heads, -1)
        return apply_rope(q, *rope), apply_rope(k, *rope), v

    def attend(self, q, k, v, mask=None):
        B, L = q.shape[:2]
        o = mx.fast.scaled_dot_product_attention(q.transpose(0, 2, 1, 3), k.transpose(0, 2, 1, 3),
                                                 v.transpose(0, 2, 1, 3), scale=self.scale, mask=mask)
        return self.to_out[0](o.transpose(0, 2, 1, 3).reshape(B, L, -1))


class FeedForward(nn.Module):
    def __init__(self, dim, hidden):
        super().__init__()
        self.proj = nn.Linear(dim, hidden, bias=False)
        self.out = nn.Linear(hidden, dim, bias=False)
        self.gate_layer = nn.Linear(dim, hidden, bias=False)

    def __call__(self, x):
        return self.out(nn.silu(self.gate_layer(x)) * self.proj(x))


class Block(nn.Module):
    """One single-stream block; its scales and gates come from the shared modulation (mod: (rows, 4 dim))."""

    def __init__(self, dim, heads, mlp_ratio, eps):
        super().__init__()
        self.attn = Attention(dim, heads, eps)
        self.img_mlp = FeedForward(dim, dim * mlp_ratio)

    def __call__(self, x, mod, rope, prefix=None, mask=None, keep=False):
        """x (1, L, dim). prefix: the prompt's (k, v) for this block, put before this sequence's own. keep: also return
        this sequence's (k, v) (the prompt pass)."""
        s1, g1, s2, g2 = mx.split(mod, 4, axis=-1)
        q, k, v = self.attn.qkv(layer_norm(x) * (1 + s1), rope)
        kk, vv = (k, v) if prefix is None else (mx.concatenate([prefix[0], k], 1), mx.concatenate([prefix[1], v], 1))
        x = x + mx.tanh(g1) * self.attn.attend(q, kk, vv, mask)
        x = x + mx.tanh(g2) * self.img_mlp(layer_norm(x) * (1 + s2))
        return (x, (k, v)) if keep else x


# The positions of the joint sequence (QwenImage21Rope): prompt tokens advance one position on all three axes; a
# picture block sits on the frame position the text reached, on a height/width grid centred on zero, and moves the
# position on by max(h, w).

def positions(runs):
    """runs: [("text", n) or ("image", h, w)] in sequence order -> int32 (L, 3)."""
    out, pos = [], 0
    for r in runs:
        if r[0] == "text":
            out += [(p, p, p) for p in range(pos, pos + r[1])]
            pos += r[1]
        else:
            h, w = r[1], r[2]
            out += [(pos, y, x) for y in range(-(h - h // 2), h // 2) for x in range(-(w - w // 2), w // 2)]
            pos += max(h, w)
    return mx.array(out, dtype=mx.int32).reshape(-1, 3)


# Text encoder: Qwen3-VL's language model (Qwen3 layers). For text alone its interleaved M-RoPE is the plain RoPE
# (all three positions are equal), so zimage.TextEncoder runs it; all 36 layers, no final norm (the reference
# neutralizes it with a hook and reads hidden_states[-1]).


# Edits: the prompt and the pictures to edit are read together by Qwen3-VL. Its vision tower (27 ViT blocks with a 2D
# RoPE) turns each picture into one token per 32x32 pixels; those replace the <|image_pad|> tokens, three "deepstack"
# features are added after the first three language layers, and the language model's M-RoPE gives picture tokens
# (t, row, column) positions. Written from transformers' modeling_qwen3_vl.py and the Qwen2-VL image processor.

def gelu_erf(x):
    return 0.5 * x * (1 + mx.erf(x / math.sqrt(2)))


class VisionAttention(nn.Module):
    def __init__(self, dim, heads):
        super().__init__()
        self.heads = heads
        self.qkv = nn.Linear(dim, 3 * dim)
        self.proj = nn.Linear(dim, dim)

    def __call__(self, x, cos, sin):
        L, D = x.shape
        q, k, v = self.qkv(x).reshape(L, 3, self.heads, -1).transpose(1, 2, 0, 3)     # (3, heads, L, hd)
        q, k = rotate(q, cos, sin), rotate(k, cos, sin)
        o = mx.fast.scaled_dot_product_attention(q[None], k[None], v[None], scale=(D // self.heads) ** -0.5)
        return self.proj(o[0].transpose(1, 0, 2).reshape(L, D))


def rotate(x, cos, sin):
    """rotate_half RoPE in float32, as transformers applies it; cos/sin (L, d) broadcast over heads."""
    xf = x.astype(mx.float32)
    h = xf.shape[-1] // 2
    rot = mx.concatenate([-xf[..., h:], xf[..., :h]], axis=-1)
    return (xf * cos + rot * sin).astype(x.dtype)


class VisionMLP(nn.Module):
    def __init__(self, dim, hidden):
        super().__init__()
        self.linear_fc1 = nn.Linear(dim, hidden)
        self.linear_fc2 = nn.Linear(hidden, dim)

    def __call__(self, x):
        return self.linear_fc2(nn.gelu_approx(self.linear_fc1(x)))


class VisionBlock(nn.Module):
    def __init__(self, c):
        super().__init__()
        self.norm1 = nn.LayerNorm(c["hidden_size"], eps=1e-6)
        self.norm2 = nn.LayerNorm(c["hidden_size"], eps=1e-6)
        self.attn = VisionAttention(c["hidden_size"], c["num_heads"])
        self.mlp = VisionMLP(c["hidden_size"], c["intermediate_size"])

    def __call__(self, x, cos, sin):
        x = x + self.attn(self.norm1(x), cos, sin)
        return x + self.mlp(self.norm2(x))


class Merger(nn.Module):
    """Four neighbouring patches (a 2x2 block) -> one language token. `post`: the norm after joining them (deepstack)."""

    def __init__(self, c, post):
        super().__init__()
        self.big = c["hidden_size"] * c["spatial_merge_size"] ** 2
        self.post = post
        self.norm = nn.LayerNorm(self.big if post else c["hidden_size"], eps=1e-6)
        self.linear_fc1 = nn.Linear(self.big, self.big)
        self.linear_fc2 = nn.Linear(self.big, c["out_hidden_size"])

    def __call__(self, x):
        x = self.norm(x.reshape(-1, self.big)) if self.post else self.norm(x).reshape(-1, self.big)
        return self.linear_fc2(gelu_erf(self.linear_fc1(x)))


class PatchEmbed(nn.Module):
    def __init__(self, c):
        super().__init__()
        n = c["in_channels"] * c["temporal_patch_size"] * c["patch_size"] ** 2
        self.proj = nn.Linear(n, c["hidden_size"])


class Vision(nn.Module):
    def __init__(self, c):
        super().__init__()
        self.c = c
        self.patch_embed = PatchEmbed(c)
        self.pos_embed = nn.Embedding(c["num_position_embeddings"], c["hidden_size"])
        self.blocks = [VisionBlock(c) for _ in range(c["depth"])]
        self.merger = Merger(c, post=False)
        self.deepstack_merger_list = [Merger(c, post=True) for _ in c["deepstack_visual_indexes"]]

    @staticmethod
    def weights(raw):
        """vision.safetensors (the checkpoint's own tensors) for this module: the 3D patch convolution as a linear layer."""
        return [(k, v.reshape(v.shape[0], -1) if k == "patch_embed.proj.weight" else v) for k, v in raw.items()]

    def patches(self, rgb):
        """uint8 (H, W, 3), H and W multiples of 32 -> (N, 1536) in the processor's order (2x2 merge blocks together, a
        still picture repeated over the two frames of a temporal patch), and the patch grid (h, w)."""
        c = self.c
        p, m, tp = c["patch_size"], c["spatial_merge_size"], c["temporal_patch_size"]
        x = (mx.array(rgb).astype(mx.float32) / 255.0 - 0.5) / 0.5
        H, W, C = x.shape
        gh, gw = H // p, W // p
        x = x.transpose(2, 0, 1)                                        # (C, H, W)
        x = mx.broadcast_to(x[None], (tp, C, H, W))
        x = x.reshape(tp, C, gh // m, m, p, gw // m, m, p).transpose(2, 5, 3, 6, 1, 0, 4, 7)
        return x.reshape(gh * gw, C * tp * p * p), (gh, gw)

    def positions(self, gh, gw):
        """Each patch's (row, column), patches in 2x2 merge-block order."""
        m = self.c["spatial_merge_size"]
        out = [(br * m + r, bc * m + col) for br in range(gh // m) for bc in range(gw // m) for r in range(m) for col in range(m)]
        return out

    def pos_embed_for(self, rc, gh, gw):
        """The learned 48x48 position table resampled bilinearly (align_corners) to the patch grid."""
        side = int(self.c["num_position_embeddings"] ** 0.5)

        def taps(i, n):
            f = i * (side - 1) / (n - 1) if n > 1 else 0.0
            a = min(int(math.floor(f)), side - 1)
            return a, min(a + 1, side - 1), f - a
        idx, wts = [], []
        for r, col in rc:
            r0, r1, fr = taps(r, gh)
            c0, c1, fc = taps(col, gw)
            idx.append([r0 * side + c0, r0 * side + c1, r1 * side + c0, r1 * side + c1])
            wts.append([(1 - fr) * (1 - fc), (1 - fr) * fc, fr * (1 - fc), fr * fc])
        e = self.pos_embed(mx.array(idx))                                # (N, 4, D)
        return (e.astype(mx.float32) * mx.array(wts, dtype=mx.float32)[:, :, None]).sum(1)

    def __call__(self, rgb):
        """-> (tokens (N/4, 4096), [deepstack features], (h, w) of the language token grid)."""
        c = self.c
        x, (gh, gw) = self.patches(rgb)
        x = self.patch_embed.proj(x.astype(self.pos_embed.weight.dtype))
        rc = self.positions(gh, gw)
        x = x + self.pos_embed_for(rc, gh, gw).astype(x.dtype)
        hd = c["hidden_size"] // c["num_heads"]
        inv = 1.0 / (10000.0 ** (mx.arange(0, hd // 2, 2, dtype=mx.float32) / (hd // 2)))
        pos = mx.array(rc, dtype=mx.float32)
        f = (pos[:, :, None] * inv[None, None]).reshape(len(rc), -1)    # (N, hd/2): rows' then columns' angles
        f = mx.concatenate([f, f], axis=-1)
        cos, sin = mx.cos(f)[None], mx.sin(f)[None]
        deep = []
        for i, blk in enumerate(self.blocks):
            x = blk(x, cos, sin)
            if i in c["deepstack_visual_indexes"]:
                deep.append(self.deepstack_merger_list[c["deepstack_visual_indexes"].index(i)](x))
            mx.eval(x)
        m = c["spatial_merge_size"]
        return self.merger(x), deep, (gh // m, gw // m)


def mrope(pos, theta, head_dim, section):
    """Qwen3-VL's interleaved M-RoPE: cos and sin (L, head_dim) from (t, h, w) positions (L, 3). Frequency i uses the
    row position when i % 3 == 1, the column when i % 3 == 2 (below 3 * section), else the time position."""
    inv = 1.0 / (theta ** (mx.arange(0, head_dim, 2, dtype=mx.float32) / head_dim))
    f = pos.astype(mx.float32).T[:, :, None] * inv[None, None]          # (3, L, hd/2)
    i = mx.arange(head_dim // 2)
    axis = mx.where((i % 3 == 1) & (i < 3 * section[1]), 1, mx.where((i % 3 == 2) & (i < 3 * section[2]), 2, 0))
    f = mx.take_along_axis(f.transpose(1, 2, 0), mx.broadcast_to(axis[None, :, None], f.shape[1:] + (1,)), axis=-1)[..., 0]
    f = mx.concatenate([f, f], axis=-1)
    return mx.cos(f), mx.sin(f)


def text_with_vision(text, ids, embeds, deep, pos, mask, c):
    """The language model over ids with picture tokens: embeds replace the <|image_pad|> rows (mask), deepstack features
    are added after layers 0..2, M-RoPE positions `pos` (L, 3). All layers, no final norm."""
    h = text.embed_tokens(mx.array(ids)[None])
    rows = mx.array([i for i, m in enumerate(mask) if m])
    h[0, rows] = embeds.astype(h.dtype)
    cos, sin = mrope(pos, c["rope_theta"], c["head_dim"], [24, 20, 20])
    cos, sin = cos[None, None].astype(h.dtype), sin[None, None].astype(h.dtype)
    for n, layer in enumerate(text.layers):
        a = layer.self_attn
        x = layer.input_layernorm(h)
        B, L, _ = x.shape
        q = a.q_norm(a.q_proj(x).reshape(B, L, a.heads, -1)).transpose(0, 2, 1, 3)
        k = a.k_norm(a.k_proj(x).reshape(B, L, a.kv_heads, -1)).transpose(0, 2, 1, 3)
        v = a.v_proj(x).reshape(B, L, a.kv_heads, -1).transpose(0, 2, 1, 3)
        o = mx.fast.scaled_dot_product_attention(rotate(q, cos, sin), rotate(k, cos, sin), v, scale=a.scale, mask="causal")
        h = h + a.o_proj(o.transpose(0, 2, 1, 3).reshape(B, L, -1))
        h = h + layer.mlp(layer.post_attention_layernorm(h))
        if n < len(deep):
            h[0, rows] = h[0, rows] + deep[n].astype(h.dtype)
        mx.eval(h)
    return h[0]


# VAE: Wan's causal 3D VAE as the reference folds it to one frame. Channels last.

class RMSNormC(nn.Module):
    """F.normalize over channels times sqrt(C) and gamma (stored (C,1,1[,1]); convert flattens it)."""

    def __init__(self, c):
        super().__init__()
        self.gamma = mx.ones((c,))
        self.scale = c ** 0.5

    def __call__(self, x):
        xf = x.astype(mx.float32)
        n = mx.maximum(mx.sqrt(mx.sum(xf * xf, axis=-1, keepdims=True)), 1e-12)
        return (xf / n * self.scale * self.gamma.astype(mx.float32)).astype(x.dtype)


class Residual(nn.Module):
    def __init__(self, cin, cout):
        super().__init__()
        self.norm1 = RMSNormC(cin)
        self.conv1 = nn.Conv2d(cin, cout, 3, padding=1)
        self.norm2 = RMSNormC(cout)
        self.conv2 = nn.Conv2d(cout, cout, 3, padding=1)
        if cin != cout:
            self.conv_shortcut = nn.Conv2d(cin, cout, 1)

    def __call__(self, x):
        h = self.conv_shortcut(x) if "conv_shortcut" in self else x
        x = conv(self.conv1, nn.silu(self.norm1(x)))
        return conv(self.conv2, nn.silu(self.norm2(x))) + h


class VAEAttention(nn.Module):
    CHUNK = 2048

    def __init__(self, c):
        super().__init__()
        self.norm = RMSNormC(c)
        self.to_qkv = nn.Conv2d(c, 3 * c, 1)
        self.proj = nn.Conv2d(c, c, 1)

    def __call__(self, x):
        B, H, W, C = x.shape
        q, k, v = mx.split(self.to_qkv(self.norm(x)).reshape(B, H * W, 3 * C), 3, axis=-1)
        out = []
        for i in range(0, H * W, self.CHUNK):
            s = (q[:, i:i + self.CHUNK] @ k.transpose(0, 2, 1)) * C ** -0.5
            out.append(mx.softmax(s.astype(mx.float32), axis=-1).astype(v.dtype) @ v)
        return x + self.proj(mx.concatenate(out, axis=1).reshape(B, H, W, C))


class Mid(nn.Module):
    def __init__(self, c):
        super().__init__()
        self.resnets = [Residual(c, c), Residual(c, c)]
        self.attentions = [VAEAttention(c)]

    def __call__(self, x):
        return self.resnets[1](self.attentions[0](self.resnets[0](x)))


class Resample(nn.Module):
    """resample.1 is the convolution (resample.0 is the nearest 2x upsample or the bottom-right zero pad). Its
    time_conv never runs on a first frame, so convert leaves it out."""

    def __init__(self, cin, cout, up):
        super().__init__()
        self.up = up
        self.resample = [nn.Identity(), nn.Conv2d(cin, cout, 3, padding=1) if up else nn.Conv2d(cin, cout, 3, stride=2)]

    def __call__(self, x):
        if self.up:
            return conv(self.resample[1], mx.repeat(mx.repeat(x, 2, axis=1), 2, axis=2))
        return self.resample[1](mx.pad(x, [(0, 0), (0, 1), (0, 1), (0, 0)]))


def avg_down(x, cout, ft, fs):
    """QwenImage21AvgDown3D on one frame: a time factor of 2 pads a zero frame in front, which the mean includes."""
    B, H, W, C = x.shape
    if fs == 1 and ft == 1 and C == cout:
        return x
    x = x.reshape(B, H // fs, fs, W // fs, fs, C).transpose(0, 1, 3, 5, 2, 4)[:, :, :, :, None]   # (B,h,w,C,1,fy,fx)
    if ft == 2:
        x = mx.concatenate([mx.zeros_like(x), x], axis=4)
    group = C * ft * fs * fs // cout
    return x.reshape(B, H // fs, W // fs, cout, group).astype(mx.float32).mean(-1).astype(x.dtype)


def dup_up(x, cout, ft, fs=2):
    """QwenImage21DupUp3D on a first chunk: only the last of the ft frames is kept, so only its channels are taken."""
    B, H, W, C = x.shape
    factor = ft * fs * fs
    repeats = cout * factor // C
    idx = [(o * factor + (ft - 1) * fs * fs + j) // repeats for o in range(cout) for j in range(fs * fs)]
    x = mx.take(x, mx.array(idx), axis=-1).reshape(B, H, W, cout, fs, fs)
    return x.transpose(0, 1, 4, 2, 5, 3).reshape(B, H * fs, W * fs, cout)


class DownBlock(nn.Module):
    def __init__(self, cin, cout, layers, ft, down):
        super().__init__()
        self.cout, self.ft, self.fs = cout, 2 if ft else 1, 2 if down else 1
        self.resnets = [Residual(cin if i == 0 else cout, cout) for i in range(layers)]
        if down:
            self.downsampler = Resample(cout, cout, up=False)

    def __call__(self, x):
        h = x
        for r in self.resnets:
            x = r(x)
        if "downsampler" in self:
            x = self.downsampler(x)
        return x + avg_down(h, self.cout, self.ft, self.fs)


class UpBlock(nn.Module):
    def __init__(self, cin, cout, layers, ft, up):
        super().__init__()
        self.cout, self.ft, self.up = cout, 2 if ft else 1, up
        self.resnets = [Residual(cin if i == 0 else cout, cout) for i in range(layers + 1)]
        if up:
            self.upsampler = Resample(cout, cout, up=True)

    def __call__(self, x):
        h = x
        for r in self.resnets:
            x = r(x)
        if self.up:
            x = self.upsampler(x) + dup_up(h, self.cout, self.ft)
        return x


class VAEDecoder(nn.Module):
    """post_quant_conv + the decoder: a latent (B, h, w, z) -> RGBA in [-1, 1]."""

    def __init__(self, cfg):
        super().__init__()
        mult, base, z = cfg["dim_mult"], cfg["decoder_base_dim"], cfg["z_dim"]
        dims = [base * u for u in [mult[-1]] + mult[::-1]]
        tup = cfg["temperal_downsample"][::-1]
        self.post_quant_conv = nn.Conv2d(z, z, 1)
        self.conv_in = nn.Conv2d(z, dims[0], 3, padding=1)
        self.mid_block = Mid(dims[0])
        n = len(mult)
        self.up_blocks = [UpBlock(a, b, cfg["num_res_blocks"], i != n - 1 and tup[i], i != n - 1)
                          for i, (a, b) in enumerate(zip(dims[:-1], dims[1:]))]
        self.norm_out = RMSNormC(dims[-1])
        self.conv_out = nn.Conv2d(dims[-1], cfg["out_channels"], 3, padding=1)

    def __call__(self, z):
        x = self.mid_block(conv(self.conv_in, self.post_quant_conv(z)))
        for block in self.up_blocks:
            x = block(x)
            mx.eval(x)
        return mx.clip(conv(self.conv_out, nn.silu(self.norm_out(x))), -1, 1)


class VAEEncoder(nn.Module):
    """The encoder + quant_conv: RGBA in [-1, 1] -> the mean of the latent distribution (the reference takes argmax)."""

    def __init__(self, cfg):
        super().__init__()
        mult, base, self.z = cfg["dim_mult"], cfg["base_dim"], cfg["z_dim"]
        dims = [base * u for u in [1] + mult]
        tdown = cfg["temperal_downsample"]
        n = len(mult)
        self.conv_in = nn.Conv2d(cfg["in_channels"], dims[0], 3, padding=1)
        self.down_blocks = [DownBlock(a, b, cfg["num_res_blocks"], i != n - 1 and tdown[i], i != n - 1)
                            for i, (a, b) in enumerate(zip(dims[:-1], dims[1:]))]
        self.mid_block = Mid(dims[-1])
        self.norm_out = RMSNormC(dims[-1])
        self.conv_out = nn.Conv2d(dims[-1], 2 * self.z, 3, padding=1)
        self.quant_conv = nn.Conv2d(2 * self.z, 2 * self.z, 1)

    def __call__(self, x):
        x = conv(self.conv_in, x)
        for block in self.down_blocks:
            x = block(x)
            mx.eval(x)
        x = conv(self.conv_out, nn.silu(self.norm_out(self.mid_block(x))))
        return self.quant_conv(x)[..., :self.z]


class Qwen21:
    """The Family of Qwen-Image 2.1. The text encoder (8B) loads for each prompt and is dropped right after, so the
    16 GB Mac holds the DiT (7B) and the encoder together only while a prompt is read."""

    name = "qwen-image-2.1"
    keep_text = False

    def __init__(self, folder, manifest, text=True, pre=True, blocks=None, head=True, vae=True):
        from . import weights
        cfg = manifest["config"]
        self.cfg = dict(cfg["transformer"], n_layers=cfg["transformer"]["num_layers"])
        self.vae_cfg = cfg["vae"]
        self.folder, self.manifest = folder, manifest
        self.dtype = mx.bfloat16
        parts = manifest["parts"]
        c = self.cfg
        self.dim = c["num_attention_heads"] * c["attention_head_dim"]
        self.embed = weights.load(Embed(c), folder, parts["embed"], manifest)
        self.blocks = {}
        for i in (range(c["n_layers"]) if blocks is None else blocks):
            self.blocks[i] = weights.load(Block(self.dim, c["num_attention_heads"], c["mlp_ratio"], c["eps"]),
                                          folder, parts["blocks"][i], manifest)
        from tokenizers import Tokenizer
        self.tokenizer = Tokenizer.from_file(f"{folder}/{parts['tokenizer']}")
        self.drop = len(self.tokenizer.encode(DROP, add_special_tokens=False).ids)
        self.max_tokens = cfg.get("max_tokens", 1024)
        self.text = None
        if text:
            self.load_text()
        self.encoder = None
        self.vae = None
        if vae:
            self.vae = weights.load(VAEDecoder(self.vae_cfg), folder, parts["vae"], manifest)
            self.vae.set_dtype(mx.bfloat16)
        self.mean = mx.array(self.vae_cfg["latents_mean"], dtype=mx.float32)
        self.std = mx.array(self.vae_cfg["latents_std"], dtype=mx.float32)

    def load_text(self):
        from . import weights
        cfg = self.manifest["config"]
        self.text = weights.load(TextEncoder(cfg["text"], cfg["text_layers"]), self.folder, self.manifest["parts"]["text"],
                                 self.manifest)

    def drop_text(self):
        self.text = None
        mx.clear_cache()

    # One request

    def sigmas(self, steps, shift=None):
        """The model's own sigmas for its step count; another count follows the same curve (sampled at even spacing);
        shift, when given, bends it like the scheduler's fixed shift. Ends with the final 0."""
        base = self.manifest["config"]["scheduler"]["sigmas"]
        if steps == len(base):
            out = list(base)
        else:
            # The model's curve over u in [0, 1): its last sigma sits at u = (n-1)/n, then 0 at u = 1.
            pts = list(base) + [0.0]
            n = len(base)
            out = []
            for i in range(steps):
                u = i / steps * n
                j = min(int(u), n - 1)
                out.append(pts[j] + (pts[j + 1] - pts[j]) * (u - j))
        if shift is not None and shift != 1.0:
            out = [shift * s / (1 + (shift - 1) * s) for s in out]
        return out + [0.0]

    def encode(self, prompt, refs=None):
        """(L, 4096): the prompt in the reference's template, the system message's states dropped. With refs (uint8
        (H, W, 3) pictures, sides multiples of 32): an edit, see encode_edit."""
        if refs:
            return self.encode_edit(prompt, refs)
        if self.text is None:
            self.load_text()
        ids = self.tokenizer.encode(TEMPLATE % (prompt or " "), add_special_tokens=False).ids
        if len(ids) > self.max_tokens:
            ids = ids[:self.max_tokens - 5] + ids[-5:]          # keep the closing <|im_end|> and the assistant turn
        cond = self.text(mx.array(ids)[None])[0, self.drop:]
        mx.eval(cond)
        return cond

    def encode_edit(self, prompt, refs):
        """The prompt with the pictures to edit, read by Qwen3-VL as the reference's image template does: the vision
        tower first (then dropped), then the language model. -> {"states": (L, 4096), "runs": the sequence after the
        system message as ("text", n) and ("image", h, w) in language tokens, "refs": the pictures}."""
        from . import weights
        cfg = self.manifest["config"]
        vision = Vision(cfg["vision"])
        vision.load_weights(Vision.weights(mx.load(f"{self.folder}/{self.manifest['parts']['vision']}")), strict=True)
        vision.eval()
        seen = [vision(r) for r in refs]
        mx.eval(seen)
        del vision
        mx.clear_cache()
        pad = cfg["vision_tokens"]["image_token_id"]
        slots = "".join(("" if i == 0 else " ") + "<image%d><|vision_start|>%s<|vision_end|>" % (i + 1, "<|image_pad|>" * (g[0] * g[1]))
                        for i, (_, _, g) in enumerate(seen))
        text = "<|im_start|>system\n%s<|im_end|>\n<|im_start|>user\n%s%s<|im_end|>\n<|im_start|>assistant\n" % (SYSTEM, slots, prompt or " ")
        ids = self.tokenizer.encode(text, add_special_tokens=False).ids
        mask = [i == pad for i in ids]
        # M-RoPE positions: text advances one; a picture's tokens sit at (start, start + row, start + column)
        pos, runs, p, i, k = [], [], 0, 0, 0
        while i < len(ids):
            if mask[i]:
                gh, gw = seen[k][2]
                pos += [(p, p + r, p + c) for r in range(gh) for c in range(gw)]
                runs.append(("image", gh, gw))
                p += max(gh, gw)
                i += gh * gw
                k += 1
            else:
                j = i
                while j < len(ids) and not mask[j]:
                    j += 1
                pos += [(q, q, q) for q in range(p, p + j - i)]
                runs.append(("text", j - i))
                p += j - i
                i = j
        embeds = mx.concatenate([t for t, _, _ in seen])
        deep = [mx.concatenate([d[n] for _, d, _ in seen]) for n in range(len(seen[0][1]))]
        if self.text is None:
            self.load_text()
        h = text_with_vision(self.text, ids, embeds, deep, mx.array(pos, dtype=mx.int32), mask, cfg["text"])
        runs[0] = ("text", runs[0][1] - self.drop)          # the system message's tokens are dropped
        states = h[self.drop:]
        mx.eval(states)
        return {"states": states, "runs": runs, "refs": refs}

    def prepare(self, cond, width, height):
        """cond: the prompt's length, or encode_edit's dict (its pictures' blocks come before the new picture)."""
        p = 16 * 2
        if width % p or height % p:
            raise ValueError("width and height must be multiples of %d" % p)
        gh, gw = height // 16, width // 16
        if isinstance(cond, dict):
            runs = [r if r[0] == "text" else ("image", 2 * r[1], 2 * r[2]) for r in cond["runs"]]
        else:
            runs = [("text", cond)]
        cap_len = sum(r[1] if r[0] == "text" else r[1] * r[2] for r in runs)
        pos = positions(runs + [("image", gh, gw)])
        theta, axes = 10000, self.cfg["axes_dims_rope"]
        return {"cap_len": cap_len, "grid": (gh, gw), "runs": runs, "rope_cap": rope_tables(pos[:cap_len], axes, theta),
                "rope_img": rope_tables(pos[cap_len:], axes, theta)}

    def condition(self, cond, ctx):
        """The prompt (and the pictures to edit) through every block once, t = 0: their keys and values for every step.
        Text is causal; a picture's block sees itself whole and everything before it."""
        e = self.embed
        mask = "causal"
        if isinstance(cond, dict):
            txt = e.txt_in(cond["states"].astype(self.dtype))
            parts, block, at, k, n = [], [], 0, 0, 0
            for r in ctx["runs"]:
                if r[0] == "text":
                    parts.append(txt[at:at + r[1]])
                    block += [-1] * r[1]
                    at += r[1]
                else:
                    lat = self.encode_image(cond["refs"][k])
                    parts.append(e.img_in(lat.reshape(lat.shape[0], -1).T.astype(self.dtype)))
                    block += [k] * (r[1] * r[2])
                    at += r[1] * r[2] // SLOT
                    k += 1
            x = mx.concatenate(parts)[None]
            b = mx.array(block)
            q = mx.arange(len(block))
            allowed = (q[:, None] >= q[None, :]) | ((b[:, None] == b[None, :]) & (b[:, None] >= 0))
            mask = mx.where(allowed, 0.0, -mx.inf).astype(self.dtype)
        else:
            x = e.txt_in(cond.astype(self.dtype))[None]
        mod = e.modulation[1](nn.silu(e.time(mx.array([0.0]))))[:, None, :]
        kv = {}
        for i in sorted(self.blocks):
            x, kv[i] = self.blocks[i](x, mod, ctx["rope_cap"], mask=mask, keep=True)
            mx.eval(x, kv[i])
        ctx["kv"] = kv

    def temb(self, sigma):
        """The timestep embedding and the shared modulation for this step, as one dict (it crosses to every stage)."""
        e = self.embed
        t = e.time(mx.array([sigma], dtype=mx.float32))
        return {"t": t, "mod": e.modulation[1](nn.silu(t))[:, None, :]}

    def pre(self, latent, temb, ctx):
        C = latent.shape[0]
        x = latent.reshape(C, -1).T[None].astype(self.dtype)
        return {"x": self.embed.img_in(x)}

    def block(self, i, hidden, temb, ctx):
        return {"x": self.blocks[i](hidden["x"], temb["mod"], ctx["rope_img"], prefix=ctx["kv"][i])}

    def head(self, hidden, temb, ctx):
        """The velocity in latent space, float32, with the sign the scheduler wants."""
        e = self.embed
        scale = e.norm_out.linear(nn.silu(temb["t"]))[:, None, :]
        out = e.proj_out(layer_norm(hidden["x"]) * (1 + scale))[0]
        gh, gw = ctx["grid"]
        return out.T.reshape(-1, gh, gw).astype(mx.float32)

    def latent_shape(self, width, height):
        return (self.cfg["in_channels"], height // 16, width // 16)

    def decode(self, latent):
        """uint8 (H, W, 3), or (H, W, 4) when the picture has transparent pixels."""
        z = latent * self.std[:, None, None] + self.mean[:, None, None]
        img = self.vae(z.transpose(1, 2, 0)[None].astype(mx.bfloat16))[0].astype(mx.float32)
        img = mx.round(mx.clip(img / 2 + 0.5, 0, 1) * 255).astype(mx.uint8)
        mx.eval(img)
        # A few half-transparent pixels are the VAE's noise (35 of 1024² in an ordinary picture): only a picture with a
        # real transparent area (1% of it under half) keeps its alpha.
        if mx.mean((img[..., 3] < 128).astype(mx.float32)).item() < 0.01:
            img = img[..., :3]
        return img

    def encode_image(self, rgb):
        """uint8 (H, W, 3 or 4) -> the picture's latent (64, H/16, W/16), normalized as decode expects."""
        if self.encoder is None:
            from . import weights
            self.encoder = weights.load(VAEEncoder(self.vae_cfg), self.folder, self.manifest["parts"]["vae_encoder"],
                                        self.manifest)
            self.encoder.set_dtype(mx.bfloat16)
        x = mx.array(rgb).astype(mx.float32) / 127.5 - 1
        if x.shape[-1] == 3:
            x = mx.concatenate([x, mx.ones(x.shape[:-1] + (1,))], axis=-1)      # the reference converts to RGBA
        z = self.encoder(x[None].astype(mx.bfloat16))[0].astype(mx.float32)
        latent = ((z - self.mean) / self.std).transpose(2, 0, 1)
        mx.eval(latent)
        return latent


# Conversion: the original in three groups (DiT, VAE, text encoder with its vision tower), each one finished on its own,
# so the app can download one group, convert it and remove it before the next (the original is 32 GB, the disk often
# has less). Finished parts are listed in .parts.json; manifest.json comes when every part is there.

PARTS = {"dit": "transformer", "vae": "vae", "text": "text_encoder"}
TEXT_KEEP = ("num_attention_heads", "num_key_value_heads", "head_dim", "hidden_size", "intermediate_size",
             "rms_norm_eps", "rope_theta", "vocab_size", "num_hidden_layers")


def vae_weights(vae, prefixes):
    """The VAE's tensors for VAEDecoder (decoder., post_quant_conv.) or VAEEncoder (encoder., quant_conv.): channels
    last, gammas flat, the never-run time convolutions left out."""
    w = []
    for k, v in vae.items():
        p = next((p for p in prefixes if k.startswith(p)), None)
        if p is None or ".time_conv." in k:
            continue
        k = k[len(p):] if p in ("encoder.", "decoder.") else k
        if k.endswith(".gamma"):
            v = v.reshape(-1)
        elif v.ndim == 4:
            v = v.transpose(0, 2, 3, 1)
        w.append((k, v))
    return w


def convert(src, out, bits=4, group_size=64, repo=None, revision=None, emit=None):
    import json
    import os
    import shutil
    from mlx.utils import tree_flatten
    from . import weights
    from .convert import lazy_tensors, read

    emit = emit or (lambda **kw: print(json.dumps(kw), flush=True))
    if os.path.exists(os.path.join(out, weights.MANIFEST)):
        raise FileExistsError("already converted: %s" % out)
    state_path = os.path.join(out, ".parts.json")
    state = read(state_path) if os.path.exists(state_path) else {}
    if state.get("revision") != revision or state.get("bits") != bits:
        if os.path.isdir(out):
            shutil.rmtree(out)            # another revision's or setting's parts
        state = {"revision": revision, "bits": bits, "done": {}}
    for sub in ("dit", "text", "vae"):
        os.makedirs(os.path.join(out, sub), exist_ok=True)
    quant = bits < 16
    cfg_t = read(os.path.join(src, "transformer", "config.json"))
    cfg_text = read(os.path.join(src, "text_encoder", "config.json"))
    cfg_vae = read(os.path.join(src, "vae", "config.json"))
    sched = read(os.path.join(src, "scheduler", "scheduler_config.json"))
    sigmas = read(os.path.join(src, "model_index.json")).get("sample_sigmas")
    if sched.get("use_dynamic_shifting") or not sigmas or not cfg_t.get("causal_condition") or cfg_t.get("patch_size") != 1:
        raise weights.Unsupported("this Qwen-Image 2.1 variant is not supported yet")
    present = [p for p, d in PARTS.items() if p not in state["done"] and os.path.isdir(os.path.join(src, d))
               and any(f.endswith(".safetensors") for f in os.listdir(os.path.join(src, d)))]
    n = cfg_t["num_layers"]
    sizes = {"dit": n + 1, "vae": 2, "text": 3}
    total, done = sum(sizes[p] for p in present), 0

    def step(name):
        nonlocal done
        done += 1
        emit(convert=done, of=total, part=name)

    def save(module, rel, predicate=None, cast=None):
        if cast is not None:
            module.set_dtype(cast)
        if quant and predicate:
            nn.quantize(module, group_size=group_size, bits=bits, class_predicate=predicate)
        flat = dict(tree_flatten(module.parameters()))
        mx.eval(flat)
        mx.save_safetensors(os.path.join(out, rel), flat, metadata={"format": "mlx"})
        return rel

    linear = lambda p, m: isinstance(m, nn.Linear)
    for part in present:
        parts = {}
        if part == "dit":
            dit = lazy_tensors(os.path.join(src, "transformer"))
            bf = lambda prefix, strip=True: [(k[len(prefix):] if strip else k, v.astype(mx.bfloat16))
                                             for k, v in dit.items() if k.startswith(prefix)]
            m = Embed(cfg_t)
            m.load_weights([w for p in ("time_text_embed.", "txt_in.", "img_in.", "modulation.", "norm_out.",
                                        "proj_out.") for w in bf(p, strip=False)], strict=True)
            m.txt_in.text_norm.weight = dit["txt_in.text_norm.weight"].astype(mx.float32)
            parts["embed"] = save(m, "dit/embed.safetensors")
            step("embed")
            dim = cfg_t["num_attention_heads"] * cfg_t["attention_head_dim"]
            parts["blocks"] = []
            for i in range(n):
                m = Block(dim, cfg_t["num_attention_heads"], cfg_t["mlp_ratio"], cfg_t["eps"])
                m.load_weights(bf("transformer_blocks.%d." % i), strict=True)
                parts["blocks"].append(save(m, "dit/block-%02d.safetensors" % i, linear))
                step("block %d" % i)
            del dit
        elif part == "vae":
            vae = lazy_tensors(os.path.join(src, "vae"))
            m = VAEDecoder(cfg_vae)
            m.load_weights(vae_weights(vae, ("decoder.", "post_quant_conv.")), strict=True)
            parts["vae"] = save(m, "vae/decoder.safetensors", cast=mx.bfloat16)
            step("vae decoder")
            m = VAEEncoder(cfg_vae)
            m.load_weights(vae_weights(vae, ("encoder.", "quant_conv.")), strict=True)
            parts["vae_encoder"] = save(m, "vae/encoder.safetensors", cast=mx.bfloat16)
            step("vae encoder")
            del vae
        else:
            text = lazy_tensors(os.path.join(src, "text_encoder"))
            c = dict(cfg_text["text_config"])
            lay = c["num_hidden_layers"]
            flat = {}
            emb = nn.Module()                     # nn.quantize skips a root module, so the embedding sits under one
            emb.embed_tokens = nn.Embedding(c["vocab_size"], c["hidden_size"])
            emb.load_weights([("embed_tokens.weight", text["model.language_model.embed_tokens.weight"])], strict=True)
            if quant:
                nn.quantize(emb, group_size=group_size, bits=bits, class_predicate=lambda p, m: hasattr(m, "to_quantized"))
            flat.update(dict(tree_flatten(emb.parameters())))
            mx.eval(flat)
            step("text embedding")
            from .zimage import TextLayer
            for i in range(lay):
                m = TextLayer(c)
                pre = "model.language_model.layers.%d." % i
                m.load_weights([(k[len(pre):], v) for k, v in text.items() if k.startswith(pre)], strict=True)
                if quant:
                    nn.quantize(m, group_size=group_size, bits=bits, class_predicate=linear)
                layer = {"layers.%d.%s" % (i, k): v for k, v in tree_flatten(m.parameters())}
                mx.eval(layer)
                flat.update(layer)
            parts["text"] = "text/model.safetensors"
            mx.save_safetensors(os.path.join(out, parts["text"]), flat, metadata={"format": "mlx"})
            del flat
            step("text encoder")
            # The vision tower and its mergers as they are (bf16, about 1.2 GB): only an edit with a picture reads them.
            vision = {k[len("model.visual."):]: v for k, v in text.items() if k.startswith("model.visual.")}
            parts["vision"] = "text/vision.safetensors"
            mx.save_safetensors(os.path.join(out, parts["vision"]), vision, metadata={"format": "pt"})
            del vision, text
            for name in ("tokenizer.json", "tokenizer_config.json", "processor_config.json"):
                shutil.copyfile(os.path.join(src, "processor", name), os.path.join(out, "text", name))
            parts["tokenizer"] = "text/tokenizer.json"
            step("vision")
        state["done"][part] = parts
        with open(state_path + ".tmp", "w") as f:
            json.dump(state, f)
        os.replace(state_path + ".tmp", state_path)
    if any(p not in state["done"] for p in PARTS):
        return {"partial": sorted(state["done"]), "missing": sorted(p for p in PARTS if p not in state["done"])}
    parts = {}
    for p in PARTS:
        parts.update(state["done"][p])
    text_cfg = {k: cfg_text["text_config"][k] for k in TEXT_KEEP}
    manifest = {
        "family": "qwen-image-2.1", "name": os.path.basename(os.path.normpath(out)),
        "source": {"repo": repo, "revision": revision, "class": "QwenImage21Pipeline"},
        "quant": {"bits": bits, "group_size": group_size, "mode": "affine"} if quant else {"bits": 16},
        "config": {"transformer": cfg_t, "text": text_cfg, "text_layers": text_cfg["num_hidden_layers"],
                   "vision": cfg_text["vision_config"],
                   "vision_tokens": {k: cfg_text[k] for k in ("image_token_id", "vision_start_token_id",
                                                              "vision_end_token_id")},
                   "vae": {k: cfg_vae[k] for k in ("base_dim", "decoder_base_dim", "dim_mult", "num_res_blocks",
                                                    "temperal_downsample", "z_dim", "in_channels", "out_channels",
                                                    "latents_mean", "latents_std")},
                   "scheduler": {"shift": 1.0, "sigmas": sigmas}, "max_tokens": 1024},
        "defaults": {"steps": len(sigmas), "size": "1024x1024", "multiple": 32, "strength": 0.6},
        "can": ["draw", "img2img", "edit", "alpha"],
        "parts": parts,
    }
    os.remove(state_path)
    m = weights.write_manifest(out, manifest)
    sizes = {k: v["bytes"] for k, v in m["files"].items()}
    transient = sizes[parts["text"]]
    resident = sum(b for k, b in sizes.items() if k.startswith("dit/") or k == parts["vae"])
    m["memory"] = {"resident": resident, "transient": transient}
    return weights.write_manifest(out, {k: v for k, v in m.items() if k not in ("files", "bytes", "format")})
