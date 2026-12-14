"""Flow matching Euler schedule (FlowMatchEulerDiscreteScheduler with a fixed shift), in plain Python.

`steps` counts DiT forwards: steps=8 gives 8 sigmas from 1 down plus the final 0.
"""


def sigmas(steps, shift=3.0):
    if steps < 1:
        raise ValueError("steps must be at least 1")
    out = []
    for i in range(steps):
        s = 1.0 - i / steps                      # np.linspace(1000, 0, steps + 1)[:-1] / 1000
        out.append(shift * s / (1 + (shift - 1) * s))
    return out + [0.0]


SIZES = {"1:1": (1, 1), "4:3": (4, 3), "3:4": (3, 4), "16:9": (16, 9), "9:16": (9, 16), "3:2": (3, 2), "2:3": (2, 3)}


def size_for(ratio, edge, multiple=16):
    """(width, height) near edge² pixels for a ratio like "4:3", both multiples of `multiple`."""
    w, h = SIZES.get(ratio, (1, 1))
    scale = (edge * edge / (w * h)) ** 0.5
    return (max(multiple, int(round(w * scale / multiple)) * multiple),
            max(multiple, int(round(h * scale / multiple)) * multiple))


def parse_size(text, limit=2048, multiple=16):
    """'1024x768' -> (1024, 768); refuses sizes the DiT cannot take or that would not fit in memory."""
    try:
        w, h = (int(v) for v in str(text).lower().split("x"))
    except ValueError:
        raise ValueError("size must look like 1024x768")
    if w % multiple or h % multiple or not (256 <= w <= limit and 256 <= h <= limit):
        raise ValueError("width and height must be multiples of %d between 256 and %d" % (multiple, limit))
    return w, h
