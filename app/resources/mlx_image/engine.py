"""The sampling loop over stages. One Mac: one LocalStage with every block and the head.

Two Macs later add a RemoteStage that sends {request id, step, hidden, sigma} to the other Mac's rank and gets back
its result; the loop below does not change. Between stages only the hidden dict and sigma cross; the timestep
embedding and RoPE tables are made again by each stage from plain numbers (prepare).
"""
import time

import mlx.core as mx

from . import schedule


class Cancelled(Exception):
    pass


class LocalStage:
    def __init__(self, family, start, stop, head):
        self.family, self.start, self.stop, self.head = family, start, stop, head

    def __call__(self, hidden, temb, ctx):
        for i in range(self.start, self.stop):
            hidden = self.family.block(i, hidden, temb, ctx)
        return self.family.head(hidden, temb, ctx) if self.head else hidden


def stages_for(family, splits=()):
    """Local stages over all blocks; splits=(15,) gives two stages [0,15) and [15,30)+head (the same result)."""
    n = family.cfg["n_layers"]
    edges = [0] + list(splits) + [n]
    return [LocalStage(family, a, b, b == n) for a, b in zip(edges, edges[1:])]


def noise(family, width, height, seed):
    return mx.random.normal(family.latent_shape(width, height), dtype=mx.float32, key=mx.random.key(seed))


def generate(family, stages, prompt, width, height, seed=0, steps=8, shift=3.0, latent=None,
             progress=None, cancelled=None, keep_text=True, image=None, strength=None):
    """uint8 (H, W, 3) and timings. progress(step, of) after each step; cancelled() is asked between steps.

    image (uint8 (height, width, 3)) with strength: img2img as diffusers does it. The picture's latent is mixed with
    the seed's noise at sigma[start] and only the steps from start on run (schedule.start_step)."""
    t0 = time.time()
    cond = family.encode(prompt)
    if not keep_text:
        family.drop_text()
    ctx = family.prepare(cond.shape[0], width, height)
    family.condition(cond, ctx)
    latent = noise(family, width, height, seed) if latent is None else latent
    sig = schedule.sigmas(steps, shift)
    start = 0
    if image is not None:
        start = schedule.start_step(steps, 1.0 if strength is None else strength)
        latent = sig[start] * latent + (1 - sig[start]) * family.encode_image(image)     # scheduler.scale_noise
        mx.eval(latent)
    t_text = time.time() - t0
    for i in range(start, steps):
        if cancelled and cancelled():
            raise Cancelled()
        temb = family.temb(sig[i])
        hidden = family.pre(latent, temb, ctx)
        for stage in stages:
            hidden = stage(hidden, temb, ctx)
        latent = latent + (sig[i + 1] - sig[i]) * hidden
        mx.eval(latent)
        if progress:
            progress(i + 1 - start, steps - start)
    if cancelled and cancelled():
        raise Cancelled()
    t1 = time.time()
    image = family.decode(latent)
    return image, {"start": start, "text_s": round(t_text, 2), "steps_s": round(t1 - t0 - t_text, 2),
                   "decode_s": round(time.time() - t1, 2), "peak_gb": round(mx.get_peak_memory() / 2 ** 30, 2)}
