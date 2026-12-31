#!/usr/bin/env python3
"""Generate clean zero-dependency PNG app icons for AiOS.app."""
import math
import struct
import sys
import zlib


def make_png(size: int) -> bytes:
    rows = []
    cx, cy = size / 2.0, size / 2.0
    for y in range(size):
        row = bytearray([0])  # filter type 0
        for x in range(size):
            nx = (x - cx) / (size / 2.0)
            ny = (y - cy) / (size / 2.0)
            dist = math.hypot(nx, ny)

            # Deep obsidian-indigo radial gradient background
            t = min(1.0, (x + y) / (2.0 * size))
            r = int(12 + 16 * t)
            g = int(18 + 26 * t)
            b = int(38 + 48 * t)

            # Glowing orbit ring
            ring = abs(dist - 0.56)
            if ring < 0.085:
                glow = max(0.0, 1.0 - ring / 0.085)
                r = min(255, int(r + 36 * glow))
                g = min(255, int(g + 198 * glow))
                b = min(255, int(b + 235 * glow))

            # Central anti-gravity node core
            if dist < 0.24:
                core = max(0.0, 1.0 - dist / 0.24)
                r = min(255, int(r + 120 * core + 80 * (core ** 2)))
                g = min(255, int(g + 225 * core))
                b = min(255, int(b + 255 * core))

            # Orbiting satellite dot (top-right)
            sat_dist = math.hypot(nx - 0.40, ny + 0.40)
            if sat_dist < 0.11:
                sat = max(0.0, 1.0 - sat_dist / 0.11)
                r = min(255, int(r + 160 * sat))
                g = min(255, int(g + 245 * sat))
                b = min(255, int(b + 255 * sat))

            row.extend((r, g, b, 255))
        rows.append(bytes(row))

    raw = b"".join(rows)

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )


def main() -> None:
    if len(sys.argv) < 3:
        sys.exit("Usage: gen_icon.py <120px_out> <180px_out>")
    with open(sys.argv[1], "wb") as f:
        f.write(make_png(120))
    with open(sys.argv[2], "wb") as f:
        f.write(make_png(180))


if __name__ == "__main__":
    main()
