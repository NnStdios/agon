# Builds assets/dev/muzzle_flash.png and particle_soft.png: white images whose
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


def flash(u, v):
    radius = math.hypot(u, v)
    angle = math.atan2(v, u)
    spikes = abs(math.cos(angle * FLASH_SPIKES * 0.5)) ** 6
    reach = 0.3 + 0.7 * spikes
    core = max(0.0, 1 - radius / 0.35)
    arms = max(0.0, 1 - radius / reach)
    return core + arms * arms


write_png(FOLDER / "particle_soft.png", SIZE, soft)
write_png(FOLDER / "muzzle_flash.png", SIZE, flash)
