# Builds assets/dev/muzzle_flash.png, particle_soft.png, and particle_wisp.png: white images whose
# alpha is the shape, so a sprite's colour tints them. Run with
#   python3 assets/dev/effect_textures.py

import math
import struct
import zlib
from pathlib import Path

FOLDER = Path(__file__).parent
SIZE = 128
FLASH_SPIKES = 7


def write_png(path, size, alpha_at):
    rows = bytearray()
    for y in range(size):
        rows.append(0)
        for x in range(size):
            u = (x + 0.5) / size * 2 - 1
            v = (y + 0.5) / size * 2 - 1
            alpha = max(0.0, min(1.0, alpha_at(u, v)))
            rows += bytes((255, 255, 255, round(alpha * 255)))

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    header = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(bytes(rows), 9))
        + chunk(b"IEND", b"")
    )


def soft(u, v):
    fade = 1 - min(1.0, math.hypot(u, v))
    return fade * fade * (3 - 2 * fade)


def lattice(x, y, seed):
    value = math.sin(x * 127.1 + y * 311.7 + seed * 74.7) * 43758.5453
    return value - math.floor(value)


def noise(x, y, seed):
    column, row = math.floor(x), math.floor(y)
    across, down = x - column, y - row
    across = across * across * (3 - 2 * across)
    down = down * down * (3 - 2 * down)
    top = lattice(column, row, seed) * (1 - across) + lattice(column + 1, row, seed) * across
    bottom = lattice(column, row + 1, seed) * (1 - across) + lattice(column + 1, row + 1, seed) * across
    return top * (1 - down) + bottom * down


def clouds(x, y, seed):
    return sum(noise(x * 2**i, y * 2**i, seed + i) / 2 ** (i + 1) for i in range(5)) / (1 - 2**-5)


def wisp(u, v):
    """A torn, streaky puff: many of them one over another do not look like circles."""
    bent_u = u + 0.7 * (clouds(u * 2 + 5, v * 2 + 9, 3) - 0.5)
    bent_v = v + 0.7 * (clouds(u * 2 + 21, v * 2 + 2, 11) - 0.5)
    torn = max(0.0, min(1.0, (clouds(bent_u * 1.8 + 7, bent_v * 4 + 3, 23) - 0.32) / 0.4))
    return soft(math.hypot(u, v) ** 1.3 * 1.02, 0) * (0.15 + 0.85 * torn)


def flash(u, v):
    radius = math.hypot(u, v)
    angle = math.atan2(v, u)
    spikes = abs(math.cos(angle * FLASH_SPIKES * 0.5)) ** 6
    reach = 0.3 + 0.7 * spikes
    core = max(0.0, 1 - radius / 0.35)
    arms = max(0.0, 1 - radius / reach)
    return core + arms * arms


write_png(FOLDER / "particle_soft.png", SIZE, soft)
write_png(FOLDER / "particle_wisp.png", SIZE, wisp)
write_png(FOLDER / "muzzle_flash.png", SIZE, flash)
