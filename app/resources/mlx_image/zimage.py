"""Z-Image (Tongyi-MAI/Z-Image-Turbo) in MLX: the text encoder, the DiT in parts, the VAE decoder.

Written from the reference code of the Z-Image repository (Apache-2.0) and the diffusers checkpoint layout. Names of
the modules follow the checkpoint, so convert.py loads the original tensors into these classes without a mapping table.
The DiT is kept in parts (time, pre, block-NN, head) so that a stage can load only the blocks it runs: one Mac today,
two Macs later (pipeline). The hidden state between stages is a dict, so a family with two streams fits the same loop.
"""
import math

import mlx.core as mx
import mlx.nn as nn

SEQ_MULTI = 32          # the DiT pads image and text tokens to a multiple of this
ADALN = 256             # size of the timestep embedding


def rope_tables(pos, axes_dims, theta):
    """cos and sin (L, sum(axes_dims)/2) for integer positions (L, 3), one table per axis like the reference."""
    cos, sin = [], []
    for axis, d in enumerate(axes_dims):
        freqs = 1.0 / (theta ** (mx.arange(0, d, 2, dtype=mx.float32) / d))
        angles = pos[:, axis:axis + 1].astype(mx.float32) * freqs[None, :]
        cos.append(mx.cos(angles))
        sin.append(mx.sin(angles))
    return mx.concatenate(cos, axis=-1), mx.concatenate(sin, axis=-1)


def apply_rope(x, cos, sin):
    """Adjacent pairs as complex numbers (torch.view_as_complex in the reference); x is (B, L, H, D)."""
    dtype = x.dtype
    x = x.astype(mx.float32).reshape(*x.shape[:-1], -1, 2)
    a, b = x[..., 0], x[..., 1]
    c, s = cos[None, :, None, :], sin[None, :, None, :]
    out = mx.stack([a * c - b * s, a * s + b * c], axis=-1)
    return out.reshape(*out.shape[:-2], -1).astype(dtype)


class Attention(nn.Module):
    def __init__(self, dim, heads, eps):
        super().__init__()
        self.heads = heads
        head_dim = dim // heads
        self.scale = head_dim ** -0.5
        self.to_q = nn.Linear(dim, dim, bias=False)
        self.to_k = nn.Linear(dim, dim, bias=False)
        self.to_v = nn.Linear(dim, dim, bias=False)
        self.to_out = [nn.Linear(dim, dim, bias=False)]
        self.norm_q = nn.RMSNorm(head_dim, eps=eps)
        self.norm_k = nn.RMSNorm(head_dim, eps=eps)

    def __call__(self, x, rope):
        B, L, _ = x.shape
        q = self.norm_q(self.to_q(x).reshape(B, L, self.heads, -1))
        k = self.norm_k(self.to_k(x).reshape(B, L, self.heads, -1))
        v = self.to_v(x).reshape(B, L, self.heads, -1)
        q, k = apply_rope(q, *rope), apply_rope(k, *rope)
        o = mx.fast.scaled_dot_product_attention(q.transpose(0, 2, 1, 3), k.transpose(0, 2, 1, 3),
                                                 v.transpose(0, 2, 1, 3), scale=self.scale)
        return self.to_out[0](o.transpose(0, 2, 1, 3).reshape(B, L, -1))


class FeedForward(nn.Module):
    def __init__(self, dim, hidden):
        super().__init__()
        self.w1 = nn.Linear(dim, hidden, bias=False)
        self.w2 = nn.Linear(hidden, dim, bias=False)
        self.w3 = nn.Linear(dim, hidden, bias=False)

    def __call__(self, x):
        return self.w2(nn.silu(self.w1(x)) * self.w3(x))


class Block(nn.Module):
    """One DiT block. Without modulation it is a context refiner block (text only, no timestep)."""

    def __init__(self, dim, heads, eps, modulation=True):
        super().__init__()
        self.modulation = modulation
        self.attention = Attention(dim, heads, eps)
        self.feed_forward = FeedForward(dim, int(dim / 3 * 8))
        self.attention_norm1 = nn.RMSNorm(dim, eps=eps)
        self.ffn_norm1 = nn.RMSNorm(dim, eps=eps)
        self.attention_norm2 = nn.RMSNorm(dim, eps=eps)
        self.ffn_norm2 = nn.RMSNorm(dim, eps=eps)
        if modulation:
            self.adaLN_modulation = [nn.Linear(min(dim, ADALN), 4 * dim)]

    def __call__(self, x, rope, temb=None):
        if not self.modulation:
            x = x + self.attention_norm2(self.attention(self.attention_norm1(x), rope))
            return x + self.ffn_norm2(self.feed_forward(self.ffn_norm1(x)))
        scale_msa, gate_msa, scale_mlp, gate_mlp = mx.split(self.adaLN_modulation[0](temb)[:, None, :], 4, axis=-1)
        x = x + mx.tanh(gate_msa) * self.attention_norm2(self.attention(self.attention_norm1(x) * (1 + scale_msa), rope))
        return x + mx.tanh(gate_mlp) * self.ffn_norm2(self.feed_forward(self.ffn_norm1(x) * (1 + scale_mlp)))


class TimeEmbed(nn.Module):
    """Every stage has its own copy (a few MB), so only the timestep crosses between Macs."""

    def __init__(self, out, mid=1024, freq=256):
        super().__init__()
        self.freq = freq
        self.mlp = [nn.Linear(freq, mid), nn.SiLU(), nn.Linear(mid, out)]

    def __call__(self, t):
        half = self.freq // 2
        freqs = mx.exp(-math.log(10000.0) * mx.arange(half, dtype=mx.float32) / half)
        args = t[:, None].astype(mx.float32) * freqs[None]
        x = mx.concatenate([mx.cos(args), mx.sin(args)], axis=-1).astype(self.mlp[0].weight.dtype)
        for layer in self.mlp:
            x = layer(x)
        return x


class Pre(nn.Module):
    """Patch embedding, the two noise refiner blocks (image) and the two context refiner blocks (text)."""

    def __init__(self, cfg):
        super().__init__()
        dim, heads, eps = cfg["dim"], cfg["n_heads"], cfg["norm_eps"]
        p = cfg["all_patch_size"][0]
        self.x_embedder = nn.Linear(p * p * cfg["in_channels"], dim)
        self.cap_embedder = [nn.RMSNorm(cfg["cap_feat_dim"], eps=eps), nn.Linear(cfg["cap_feat_dim"], dim)]
        self.x_pad_token = mx.zeros((1, dim))
        self.cap_pad_token = mx.zeros((1, dim))
        self.noise_refiner = [Block(dim, heads, eps) for _ in range(cfg["n_refiner_layers"])]
        self.context_refiner = [Block(dim, heads, eps, modulation=False) for _ in range(cfg["n_refiner_layers"])]


class Head(nn.Module):
    def __init__(self, cfg):
        super().__init__()
        dim, p = cfg["dim"], cfg["all_patch_size"][0]
        self.linear = nn.Linear(dim, p * p * cfg["in_channels"])
        self.adaLN_modulation = [nn.SiLU(), nn.Linear(min(dim, ADALN), dim)]

    def __call__(self, x, temb):
        scale = 1 + self.adaLN_modulation[1](self.adaLN_modulation[0](temb))
        x = mx.fast.layer_norm(x, None, None, 1e-6) * scale[:, None, :]
        return self.linear(x)


# Text encoder: Qwen3 layers up to the second last (the reference takes hidden_states[-2]); no final norm, no lm_head.

class TextAttention(nn.Module):
    def __init__(self, c):
        super().__init__()
        self.heads, self.kv_heads, head_dim = c["num_attention_heads"], c["num_key_value_heads"], c["head_dim"]
        self.scale = head_dim ** -0.5
        dim = c["hidden_size"]
        self.q_proj = nn.Linear(dim, self.heads * head_dim, bias=False)
        self.k_proj = nn.Linear(dim, self.kv_heads * head_dim, bias=False)
        self.v_proj = nn.Linear(dim, self.kv_heads * head_dim, bias=False)
        self.o_proj = nn.Linear(self.heads * head_dim, dim, bias=False)
        self.q_norm = nn.RMSNorm(head_dim, eps=c["rms_norm_eps"])
        self.k_norm = nn.RMSNorm(head_dim, eps=c["rms_norm_eps"])
        self.rope = nn.RoPE(head_dim, traditional=False, base=c["rope_theta"])

    def __call__(self, x):
        B, L, _ = x.shape
        q = self.q_norm(self.q_proj(x).reshape(B, L, self.heads, -1)).transpose(0, 2, 1, 3)
        k = self.k_norm(self.k_proj(x).reshape(B, L, self.kv_heads, -1)).transpose(0, 2, 1, 3)
        v = self.v_proj(x).reshape(B, L, self.kv_heads, -1).transpose(0, 2, 1, 3)
        o = mx.fast.scaled_dot_product_attention(self.rope(q), self.rope(k), v, scale=self.scale, mask="causal")
        return self.o_proj(o.transpose(0, 2, 1, 3).reshape(B, L, -1))


class TextMLP(nn.Module):
    def __init__(self, dim, hidden):
        super().__init__()
        self.gate_proj = nn.Linear(dim, hidden, bias=False)
        self.up_proj = nn.Linear(dim, hidden, bias=False)
        self.down_proj = nn.Linear(hidden, dim, bias=False)

    def __call__(self, x):
        return self.down_proj(nn.silu(self.gate_proj(x)) * self.up_proj(x))


class TextLayer(nn.Module):
    def __init__(self, c):
        super().__init__()
        self.self_attn = TextAttention(c)
        self.mlp = TextMLP(c["hidden_size"], c["intermediate_size"])
        self.input_layernorm = nn.RMSNorm(c["hidden_size"], eps=c["rms_norm_eps"])
        self.post_attention_layernorm = nn.RMSNorm(c["hidden_size"], eps=c["rms_norm_eps"])

    def __call__(self, x):
        x = x + self.self_attn(self.input_layernorm(x))
        return x + self.mlp(self.post_attention_layernorm(x))


class TextEncoder(nn.Module):
    def __init__(self, c, layers):
        super().__init__()
        self.embed_tokens = nn.Embedding(c["vocab_size"], c["hidden_size"])
        self.layers = [TextLayer(c) for _ in range(layers)]

    def __call__(self, ids):
        h = self.embed_tokens(ids)
        for layer in self.layers:
            h = layer(h)
        return h


# VAE decoder (the FLUX autoencoder; Z-Image uses it unchanged). Channels last, as MLX convolutions want.

def group_norm(c):
    return nn.GroupNorm(32, c, eps=1e-6, pytorch_compatible=True)


BAND_BYTES = 192 << 20      # a 3x3 convolution of a large feature map runs in row bands of about this much work memory


def conv(c, x):
    """c(x) for a 3x3, padding 1 convolution, in row bands with a one-row halo: the same numbers, but without one
    huge work buffer (a 768x768 decode peaked at 11.9 GB in one piece)."""
    B, H, W, C = x.shape
    rows = max(1, BAND_BYTES // (W * 9 * C * x.dtype.size))
    if c.weight.shape[1] != 3 or rows >= H:
        return c(x)
    xp = mx.pad(x, [(0, 0), (1, 1), (1, 1), (0, 0)])
    out = []
    for a in range(0, H, rows):
        y = mx.conv2d(xp[:, a:min(H, a + rows) + 2], c.weight) + c.bias
        mx.eval(y)
        out.append(y)
    return mx.concatenate(out, axis=1)


class Resnet(nn.Module):
    def __init__(self, cin, cout):
        super().__init__()
        self.norm1 = group_norm(cin)
        self.conv1 = nn.Conv2d(cin, cout, 3, padding=1)
        self.norm2 = group_norm(cout)
        self.conv2 = nn.Conv2d(cout, cout, 3, padding=1)
        if cin != cout:
            self.conv_shortcut = nn.Conv2d(cin, cout, 1)

    def __call__(self, x):
        h = conv(self.conv2, nn.silu(self.norm2(conv(self.conv1, nn.silu(self.norm1(x))))))
        return (self.conv_shortcut(x) if "conv_shortcut" in self else x) + h


class VAEAttention(nn.Module):
    CHUNK = 2048    # query rows per chunk: 1024² has 16384 tokens here, a full score matrix would be 1 GB

    def __init__(self, c):
        super().__init__()
        self.group_norm = group_norm(c)
        self.to_q = nn.Linear(c, c)
        self.to_k = nn.Linear(c, c)
        self.to_v = nn.Linear(c, c)
        self.to_out = [nn.Linear(c, c)]

    def __call__(self, x):
        B, H, W, C = x.shape
        h = self.group_norm(x).reshape(B, H * W, C)
        q, k, v = self.to_q(h), self.to_k(h), self.to_v(h)
        scale = C ** -0.5
        out = []
        for i in range(0, H * W, self.CHUNK):
            s = (q[:, i:i + self.CHUNK] @ k.transpose(0, 2, 1)) * scale
            out.append(mx.softmax(s, axis=-1, precise=True) @ v)
        return x + self.to_out[0](mx.concatenate(out, axis=1)).reshape(B, H, W, C)


class Mid(nn.Module):
    def __init__(self, c):
        super().__init__()
        self.resnets = [Resnet(c, c), Resnet(c, c)]
        self.attentions = [VAEAttention(c)]

    def __call__(self, x):
        return self.resnets[1](self.attentions[0](self.resnets[0](x)))


class Upsample(nn.Module):
    def __init__(self, c):
        super().__init__()
        self.conv = nn.Conv2d(c, c, 3, padding=1)

    def __call__(self, x):
        return conv(self.conv, mx.repeat(mx.repeat(x, 2, axis=1), 2, axis=2))


class Up(nn.Module):
    def __init__(self, cin, cout, layers, upsample):
        super().__init__()
        self.resnets = [Resnet(cin if i == 0 else cout, cout) for i in range(layers)]
        if upsample:
            self.upsamplers = [Upsample(cout)]

    def __call__(self, x):
        for r in self.resnets:
            x = r(x)
        return self.upsamplers[0](x) if "upsamplers" in self else x


class Decoder(nn.Module):
    def __init__(self, cfg):
        super().__init__()
        ch = list(reversed(cfg["block_out_channels"]))
        self.conv_in = nn.Conv2d(cfg["latent_channels"], ch[0], 3, padding=1)
        self.mid_block = Mid(ch[0])
        self.up_blocks = [Up(ch[max(i - 1, 0)], c, cfg["layers_per_block"] + 1, i < len(ch) - 1) for i, c in enumerate(ch)]
        self.conv_norm_out = group_norm(ch[-1])
        self.conv_out = nn.Conv2d(ch[-1], cfg["out_channels"], 3, padding=1)

    def __call__(self, z):
        x = self.mid_block(self.conv_in(z))
        for block in self.up_blocks:
            x = block(x)
            mx.eval(x)          # one up block at a time keeps the peak near the largest feature map
        return conv(self.conv_out, nn.silu(self.conv_norm_out(x)))


class Downsample(nn.Module):
    """The reference pads one row and column at the bottom right only, then a stride-2 convolution without padding."""

    def __init__(self, c):
        super().__init__()
        self.conv = nn.Conv2d(c, c, 3, stride=2)

    def __call__(self, x):
        return self.conv(mx.pad(x, [(0, 0), (0, 1), (0, 1), (0, 0)]))


class Down(nn.Module):
    def __init__(self, cin, cout, layers, downsample):
        super().__init__()
        self.resnets = [Resnet(cin if i == 0 else cout, cout) for i in range(layers)]
        if downsample:
            self.downsamplers = [Downsample(cout)]

    def __call__(self, x):
        for r in self.resnets:
            x = r(x)
        return self.downsamplers[0](x) if "downsamplers" in self else x


class Encoder(nn.Module):
    """A picture -> the mean of its latent distribution (the reference samples it; the mean keeps a seed repeatable)."""

    def __init__(self, cfg):
        super().__init__()
        ch, self.latent = cfg["block_out_channels"], cfg["latent_channels"]
        self.conv_in = nn.Conv2d(cfg.get("in_channels", 3), ch[0], 3, padding=1)
        self.down_blocks = [Down(ch[max(i - 1, 0)], c, cfg["layers_per_block"], i < len(ch) - 1) for i, c in enumerate(ch)]
        self.mid_block = Mid(ch[-1])
        self.conv_norm_out = group_norm(ch[-1])
        self.conv_out = nn.Conv2d(ch[-1], 2 * self.latent, 3, padding=1)

    def __call__(self, x):
        x = conv(self.conv_in, x)
        for block in self.down_blocks:
            x = block(x)
            mx.eval(x)
        return conv(self.conv_out, nn.silu(self.conv_norm_out(self.mid_block(x))))[..., :self.latent]


class ZImage:
    """The Family of Z-Image: what a stage needs to load and run. Only the parts asked for are loaded."""

    name = "z-image"

    def __init__(self, folder, manifest, text=True, pre=True, blocks=None, head=True, vae=True):
        from . import weights
        cfg = manifest["config"]
        self.cfg, self.vae_cfg = cfg["transformer"], cfg["vae"]
        self.dtype = mx.bfloat16
        parts = manifest["parts"]
        n = self.cfg["n_layers"]
        self.time = weights.load(TimeEmbed(min(self.cfg["dim"], ADALN)), folder, parts["time"], manifest)
        self.pre_ = weights.load(Pre(self.cfg), folder, parts["pre"], manifest) if pre else None
        self.blocks = {}
        for i in (range(n) if blocks is None else blocks):
            self.blocks[i] = weights.load(Block(self.cfg["dim"], self.cfg["n_heads"], self.cfg["norm_eps"]),
                                          folder, parts["blocks"][i], manifest)
        self.head_ = weights.load(Head(self.cfg), folder, parts["head"], manifest) if head else None
        self.text = self.tokenizer = None
        if text:
            from tokenizers import Tokenizer
            self.text = weights.load(TextEncoder(cfg["text"], cfg["text_layers"]), folder, parts["text"], manifest)
            self.tokenizer = Tokenizer.from_file(f"{folder}/{parts['tokenizer']}")
            self.max_tokens = cfg.get("max_tokens", 512)
        self.folder, self.manifest, self.encoder = folder, manifest, None
        self.vae = None
        if vae:
            self.vae = weights.load(Decoder(self.vae_cfg), folder, parts["vae"], manifest)
            # The reference decodes in float32; bf16 measured at 1024x1024: 4 s instead of 20 s, 2.1 GB less memory,
            # pixels differ by 0.24 of 255 levels on average.
            self.vae.set_dtype(mx.bfloat16)

    def encode_image(self, rgb):
        """uint8 (H, W, 3) -> the picture's latent (C, H/8, W/8), scaled as decode expects. The encoder (made by
        convert, or added later by --add-encoder) loads on first use: drawing from text alone never needs it."""
        if self.encoder is None:
            from . import weights
            rel = self.manifest["parts"].get("vae_encoder")
            if not rel:
                raise weights.Unsupported("this model has no picture encoder yet")
            self.encoder = weights.load(Encoder(self.vae_cfg), self.folder, rel, self.manifest)
        x = mx.array(rgb).astype(mx.float32)[None] / 127.5 - 1
        z = self.encoder(x)[0].astype(mx.float32)
        latent = ((z - (self.vae_cfg.get("shift_factor") or 0.0)) * self.vae_cfg["scaling_factor"]).transpose(2, 0, 1)
        mx.eval(latent)
        return latent

    def drop_text(self):
        """After the prompt is encoded, when memory is short: the next request loads it again."""
        self.text = None

    # One request

    def encode(self, prompt):
        """(L, cap_feat_dim): the prompt in the Qwen3 chat template, as the reference passes it."""
        text = "<|im_start|>user\n%s<|im_end|>\n<|im_start|>assistant\n" % prompt
        ids = self.tokenizer.encode(text, add_special_tokens=False).ids[:self.max_tokens]
        cond = self.text(mx.array(ids)[None])[0]
        mx.eval(cond)
        return cond

    def prepare(self, cap_len, width, height):
        """What every stage needs for one request, from plain numbers only (a remote stage gets the same three)."""
        p = self.cfg["all_patch_size"][0] * 8
        if width % p or height % p:
            raise ValueError("width and height must be multiples of %d" % p)
        gh, gw = height // p, width // p
        cap_pad, img_len = (-cap_len) % SEQ_MULTI, gh * gw
        img_pad = (-img_len) % SEQ_MULTI
        cap_total = cap_len + cap_pad
        cap_pos = mx.stack([mx.arange(1, cap_total + 1), mx.zeros(cap_total, mx.int32), mx.zeros(cap_total, mx.int32)], 1)
        hh, ww = mx.meshgrid(mx.arange(gh), mx.arange(gw), indexing="ij")
        img_pos = mx.stack([mx.full((img_len,), cap_total + 1, mx.int32), hh.reshape(-1), ww.reshape(-1)], 1)
        if img_pad:
            img_pos = mx.concatenate([img_pos, mx.zeros((img_pad, 3), mx.int32)])
        axes, theta = self.cfg["axes_dims"], self.cfg["rope_theta"]
        rope_img, rope_cap = rope_tables(img_pos, axes, theta), rope_tables(cap_pos, axes, theta)
        rope_all = tuple(mx.concatenate([a, b]) for a, b in zip(rope_img, rope_cap))
        return {"cap_len": cap_len, "cap_pad": cap_pad, "grid": (gh, gw), "img_len": img_len, "img_pad": img_pad,
                "rope_img": rope_img, "rope_cap": rope_cap, "rope_all": rope_all}

    def condition(self, cond, ctx):
        """The text side of the DiT does not depend on the timestep: once per request, not once per step."""
        pre = self.pre_
        c = cond.astype(self.dtype)
        if ctx["cap_pad"]:
            c = mx.concatenate([c, mx.repeat(c[-1:], ctx["cap_pad"], axis=0)])
        c = pre.cap_embedder[1](pre.cap_embedder[0](c))
        if ctx["cap_pad"]:
            c = mx.concatenate([c[:ctx["cap_len"]], mx.repeat(pre.cap_pad_token.astype(c.dtype), ctx["cap_pad"], axis=0)])
        c = c[None]
        for blk in pre.context_refiner:
            c = blk(c, ctx["rope_cap"])
        mx.eval(c)
        ctx["cap"] = c

    def temb(self, sigma):
        return self.time(mx.array([(1.0 - sigma) * self.cfg["t_scale"]], dtype=mx.float32))

    def pre(self, latent, temb, ctx):
        pre, (gh, gw) = self.pre_, ctx["grid"]
        C = latent.shape[0]
        x = latent.reshape(C, gh, 2, gw, 2).transpose(1, 3, 2, 4, 0).reshape(gh * gw, 4 * C).astype(self.dtype)
        x = pre.x_embedder(x)
        if ctx["img_pad"]:
            x = mx.concatenate([x, mx.repeat(pre.x_pad_token.astype(x.dtype), ctx["img_pad"], axis=0)])
        x = x[None]
        for blk in pre.noise_refiner:
            x = blk(x, ctx["rope_img"], temb)
        return {"x": mx.concatenate([x, ctx["cap"]], axis=1)}

    def block(self, i, hidden, temb, ctx):
        return {"x": self.blocks[i](hidden["x"], ctx["rope_all"], temb)}

    def head(self, hidden, temb, ctx):
        """The velocity in latent space, float32, with the sign the scheduler wants (the reference negates)."""
        (gh, gw), C = ctx["grid"], self.cfg["in_channels"]
        out = self.head_(hidden["x"], temb)[0, :ctx["img_len"]]
        out = out.reshape(gh, gw, 2, 2, C).transpose(4, 0, 2, 1, 3).reshape(C, gh * 2, gw * 2)
        return -out.astype(mx.float32)

    def latent_shape(self, width, height):
        return (self.cfg["in_channels"], height // 8, width // 8)

    def decode(self, latent):
        """uint8 (H, W, 3)."""
        z = latent / self.vae_cfg["scaling_factor"] + (self.vae_cfg.get("shift_factor") or 0.0)
        img = self.vae(z.transpose(1, 2, 0)[None].astype(mx.bfloat16))[0].astype(mx.float32)
        img = mx.round(mx.clip(img / 2 + 0.5, 0, 1) * 255).astype(mx.uint8)
        mx.eval(img)
        return img
