#!/usr/bin/env python3
"""Krijon ikonën e aplikacionit Rrjedha Cam (1024x1024 PNG, RGB pa alfa).

Vetëm me libraritë standarde të Python-it (zlib + struct), pa Pillow.
Përdorimi:  python tools/make_icon.py
Shkruan:    RrjedhaCam/Assets.xcassets/AppIcon.appiconset/AppIcon.png

Dizajni: sfond i pjerrët blu-e-errët -> gurkali, unazë e bardhë si lente kamere,
brenda saj tre valë që "rrjedhin" (emri i aplikacionit) dhe një pikë e kuqe "live".
"""
import math
import os
import struct
import zlib

SIZE = 1024
CX = CY = SIZE / 2

NAVY = (11, 27, 58)
TEAL = (14, 124, 123)
WHITE = (244, 251, 251)
LENS_DARK = (9, 20, 44)
LENS_LIGHT = (16, 42, 74)
WAVES = [
    # (zhvendosja vertikale, amplituda, gjatësia e valës, faza, trashësia, ngjyra)
    (-78, 30, 300, 0.0, 30, (127, 230, 220)),
    (0, 36, 300, 0.9, 34, (26, 204, 189)),
    (80, 30, 300, 1.8, 30, (18, 150, 160)),
]
LIVE_RED = (255, 77, 94)

R_RING_OUT = 336
R_RING_IN = 276
R_WAVE_CLIP = 254
DOT_CENTER = (CX + 232, CY - 232)
DOT_RADIUS = 64
DOT_GAP = 18


def mix(a, b, t):
    return tuple(a[i] + (b[i] - a[i]) * t for i in range(3))


def coverage(signed_distance):
    """Mbulimi i pikselit (anti-aliasing) nga distanca e shenjuar (negative = brenda)."""
    v = 0.5 - signed_distance
    return 0.0 if v <= 0 else (1.0 if v >= 1 else v)


def blend(base, color, alpha):
    if alpha <= 0:
        return base
    if alpha >= 1:
        return color
    return mix(base, color, alpha)


def wave_distance(x, y, offset, amplitude, wavelength, phase, thickness):
    k = 2 * math.pi / wavelength
    yc = CY + offset + amplitude * math.sin(k * (x - CX) + phase)
    slope = amplitude * k * math.cos(k * (x - CX) + phase)
    return abs(y - yc) / math.sqrt(1 + slope * slope) - thickness / 2


def pixel(x, y):
    # Sfondi: gradient diagonal + pak shkëlqim në qendër
    t = (x + y) / (2 * (SIZE - 1))
    color = mix(NAVY, TEAL, t * t * (3 - 2 * t))
    dx, dy = x - CX, y - CY
    r = math.hypot(dx, dy)
    glow = max(0.0, 1 - r / 620) * 0.18
    color = mix(color, (40, 190, 180), glow)

    # Disku i lentes
    lens_t = max(0.0, min(1.0, (dy + R_RING_IN) / (2 * R_RING_IN)))
    lens = mix(LENS_LIGHT, LENS_DARK, lens_t)
    color = blend(color, lens, coverage(r - R_RING_IN - 1))

    # Valët brenda lentes
    clip = coverage(r - R_WAVE_CLIP)
    if clip > 0:
        for offset, amplitude, wavelength, phase, thickness, wave_color in WAVES:
            d = wave_distance(x, y, offset, amplitude, wavelength, phase, thickness)
            if d < 1:
                color = blend(color, wave_color, coverage(d) * clip)

    # Unaza e bardhë
    ring_d = max(r - R_RING_OUT, R_RING_IN - r)
    color = blend(color, WHITE, coverage(ring_d))

    # Pika "live" me një hapësirë të errët rreth saj
    ddx, ddy = x - DOT_CENTER[0], y - DOT_CENTER[1]
    dr = math.hypot(ddx, ddy)
    color = blend(color, LENS_DARK, coverage(dr - DOT_RADIUS - DOT_GAP))
    color = blend(color, LIVE_RED, coverage(dr - DOT_RADIUS))
    # Pak dritë mbi pikë
    hl = math.hypot(ddx + 20, ddy + 22)
    color = blend(color, (255, 160, 168), coverage(hl - 18) * 0.55)
    return color


def write_png(path, width, height, rows):
    def chunk(tag, data):
        return (struct.pack(">I", len(data)) + tag + data
                + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

    raw = bytearray()
    for row in rows:
        raw.append(0)  # filtri "None"
        raw.extend(row)
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(root, "RrjedhaCam", "Assets.xcassets", "AppIcon.appiconset")
    os.makedirs(out_dir, exist_ok=True)
    rows = []
    for y in range(SIZE):
        row = bytearray()
        for x in range(SIZE):
            c = pixel(x + 0.5, y + 0.5)
            row.extend(int(max(0, min(255, round(v)))) for v in c)
        rows.append(row)
    path = os.path.join(out_dir, "AppIcon.png")
    write_png(path, SIZE, SIZE, rows)
    print("U shkrua:", path)


if __name__ == "__main__":
    main()
