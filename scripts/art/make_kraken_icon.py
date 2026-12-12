#!/usr/bin/env python3
"""Build Kairo's app icon from the traced kraken outline (Pillow only, plus macOS iconutil).

    scripts/art/.venv/bin/python scripts/art/make_kraken_icon.py

Reads `scripts/art/icons/kraken-outline.json` (from trace_silhouette.py) and writes, in scripts/art/icons/:
  kraken.svg               the silhouette on its flat background, in the source's frame
  kairo-kraken-icon.svg    the app icon: the kraken on a yellow macOS tile (824 of 1024, radius 185)
  kairo-kraken-icon.png    the same, rasterized at 1024 with transparent corners
  Kairo.icns               every size iconutil wants; scripts/make-app copies it into the app
The SVG and the raster are drawn from the same curves: Catmull-Rom through the outline points, as cubic Beziers,
with real corners (a hard turn over a few points) kept sharp.
"""
import json
import math
import shutil
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ICONS = Path(__file__).resolve().parent / "icons"
CANVAS, TILE, INSET, RADIUS = 1024, 824, 100, 185
TOP, INK = (0xFF, 0xD4, 0x3A), (0x11, 0x11, 0x11)


def turn(p0, p1, p2):
    a = math.atan2(p1[1] - p0[1], p1[0] - p0[0])
    b = math.atan2(p2[1] - p1[1], p2[0] - p1[0])
    d = abs(b - a)
    return min(d, 2 * math.pi - d)


def beziers(p, k=3, limit=math.radians(70), tension=1 / 6):
    """(start, c1, c2, end) for each point of a closed loop."""
    n = len(p)
    ang = [turn(p[i - k], p[i], p[(i + k) % n]) for i in range(n)]
    corner = [ang[i] > limit and ang[i] == max(ang[(i + j) % n] for j in range(-k, k + 1)) for i in range(n)]
    for i in range(n):
        p0, p1, p2, p3 = p[i - 1], p[i], p[(i + 1) % n], p[(i + 2) % n]
        c1 = p1 if corner[i] else (p1[0] + (p2[0] - p0[0]) * tension, p1[1] + (p2[1] - p0[1]) * tension)
        c2 = p2 if corner[(i + 1) % n] else (p2[0] - (p3[0] - p1[0]) * tension, p2[1] - (p3[1] - p1[1]) * tension)
        yield p1, c1, c2, p2


def path_d(loops, scale, dx, dy):
    f = lambda q: f"{q[0] * scale + dx:.1f},{q[1] * scale + dy:.1f}"
    parts = []
    for loop in loops:
        segs = list(beziers(loop))
        parts.append(f"M{f(segs[0][0])}" + "".join(f"C{f(c1)} {f(c2)} {f(e)}" for _, c1, c2, e in segs) + "Z")
    return " ".join(parts)


def polygon(loop, scale, dx, dy, steps=6):
    out = []
    for s, c1, c2, e in beziers(loop):
        for j in range(steps):
            t = j / steps
            u = 1 - t
            x = u**3 * s[0] + 3 * u * u * t * c1[0] + 3 * u * t * t * c2[0] + t**3 * e[0]
            y = u**3 * s[1] + 3 * u * u * t * c1[1] + 3 * u * t * t * c2[1] + t**3 * e[1]
            out.append((x * scale + dx, y * scale + dy))
    return out


def placement(loops):
    xs = [q[0] for l in loops for q in l]
    ys = [q[1] for l in loops for q in l]
    x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
    scale = min(TILE * 0.80 / (x1 - x0), TILE * 0.74 / (y1 - y0))
    return scale, CANVAS / 2 - (x0 + x1) / 2 * scale, CANVAS / 2 - (y0 + y1) / 2 * scale + 10


def hexrgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))


def write_svgs(data):
    loops, (w, h), bg = data["loops"], data["size"], data["background"]
    (ICONS / "kraken.svg").write_text(f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}">
  <rect width="{w}" height="{h}" fill="{bg}"/>
  <path fill="#000" fill-rule="evenodd" d="{path_d(loops, 1, 0, 0)}"/>
</svg>
''')
    scale, dx, dy = placement(loops)
    top = "#%02X%02X%02X" % TOP
    (ICONS / "kairo-kraken-icon.svg").write_text(f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <!-- Kairo app icon: black kraken on a yellow macOS tile. Built by scripts/art/make_kraken_icon.py. -->
  <defs>
    <linearGradient id="tileFill" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="{top}"/><stop offset="1" stop-color="{bg}"/>
    </linearGradient>
    <filter id="drop" x="-10%" y="-10%" width="120%" height="130%">
      <feDropShadow dx="0" dy="12" stdDeviation="16" flood-color="#000" flood-opacity="0.35"/>
    </filter>
  </defs>
  <rect x="{INSET}" y="{INSET}" width="{TILE}" height="{TILE}" rx="{RADIUS}" fill="url(#tileFill)" filter="url(#drop)"/>
  <path fill="#111111" fill-rule="evenodd" d="{path_d(loops, scale, dx, dy)}"/>
  <rect x="{INSET}" y="{INSET}" width="{TILE}" height="{TILE}" rx="{RADIUS}" fill="none" stroke="#000" stroke-opacity="0.08" stroke-width="3"/>
</svg>
''')


def render(data, ss=4):
    """The icon at 1024, drawn at ss x and downsampled; transparent outside the tile and its shadow."""
    S = CANVAS * ss
    loops, bottom = data["loops"], hexrgb(data["background"])
    tile = Image.new("L", (S, S), 0)
    ImageDraw.Draw(tile).rounded_rectangle([INSET * ss, INSET * ss, (INSET + TILE) * ss, (INSET + TILE) * ss],
                                           radius=RADIUS * ss, fill=255)
    shadow = Image.new("L", (S, S), 0)
    shadow.paste(tile, (0, 12 * ss))
    shadow = shadow.filter(ImageFilter.GaussianBlur(16 * ss)).point(lambda v: int(v * 0.35))
    icon = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    icon.putalpha(shadow)
    gradient = Image.new("RGB", (1, S))
    for y in range(S):
        t = min(1, max(0, (y - INSET * ss) / (TILE * ss)))
        gradient.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(TOP, bottom)))
    icon.paste(gradient.resize((S, S)), (0, 0), tile)
    scale, dx, dy = placement(loops)
    ink = Image.new("1", (S, S), 0)
    for loop in loops:  # even-odd: each loop toggles what it covers
        m = Image.new("1", (S, S), 0)
        ImageDraw.Draw(m).polygon(polygon(loop, scale * ss, dx * ss, dy * ss), fill=1)
        ink = ImageChops.logical_xor(ink, m)
    icon.paste(Image.new("RGB", (S, S), INK), (0, 0), ink.convert("L"))
    return icon.resize((CANVAS, CANVAS), Image.LANCZOS)


def write_icns(icon):
    with tempfile.TemporaryDirectory() as tmp:
        iconset = Path(tmp) / "Kairo.iconset"
        iconset.mkdir()
        for size in (16, 32, 128, 256, 512):
            for mult, suffix in ((1, ""), (2, "@2x")):
                icon.resize((size * mult, size * mult), Image.LANCZOS).save(iconset / f"icon_{size}x{size}{suffix}.png")
        subprocess.run(["iconutil", "-c", "icns", "-o", str(ICONS / "Kairo.icns"), str(iconset)], check=True)


def main():
    data = json.loads((ICONS / "kraken-outline.json").read_text())
    write_svgs(data)
    icon = render(data)
    icon.save(ICONS / "kairo-kraken-icon.png")
    write_icns(icon)
    for name in ("kraken.svg", "kairo-kraken-icon.svg", "kairo-kraken-icon.png", "Kairo.icns"):
        print((ICONS / name).relative_to(ICONS.parent.parent.parent))


if __name__ == "__main__":
    shutil.which("iconutil") or exit("iconutil not found (macOS only)")
    main()
