"""PNG from RGB or RGBA bytes with the standard library (zlib), so the engine needs no imaging package."""
import struct
import zlib


def chunk(kind, data):
    body = kind + data
    return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)


def encode(rgb, width, height, level=6, channels=3):
    """rgb: bytes of height*width*channels (rows top to bottom); channels 4 writes RGBA (a transparent picture)."""
    if len(rgb) != width * height * channels:
        raise ValueError("expected %d bytes, got %d" % (width * height * channels, len(rgb)))
    stride = width * channels
    raw = b"".join(b"\x00" + rgb[y * stride:(y + 1) * stride] for y in range(height))
    header = struct.pack(">IIBBBBB", width, height, 8, 6 if channels == 4 else 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw, level)) + chunk(b"IEND", b"")


def decode_size(data):
    """(width, height) of a PNG, for checks."""
    if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        raise ValueError("not a PNG")
    return struct.unpack(">II", data[16:24])
