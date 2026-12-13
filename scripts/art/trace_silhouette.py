#!/usr/bin/env python3
"""Trace a dark silhouette on a light, flat background into smooth closed outlines (Pillow only).

    scripts/art/.venv/bin/python scripts/art/trace_silhouette.py SOURCE.png scripts/art/icons/kraken-outline.json

The source is upscaled 4x (Lanczos) and lightly blurred, so the outline follows the shape rather than the source's
pixel noise. Sub-pixel marching squares then finds the dark/light edge midway between the two tones. Each loop is
smoothed and resampled every 1.25 source px. The JSON holds the loops (in source pixels), the source size and the
background colour. `make_kraken_icon.py` turns it into the SVGs and the app icon. The source image is not kept in
the repo.
"""
import json
import math
import sys

from PIL import Image, ImageFilter

UPSCALE, BLUR, PAD = 4, 3.0, 2


def grey(path):
    im = Image.open(path).convert("RGB")
    w, h = im.size
    big = im.resize((w * UPSCALE, h * UPSCALE), Image.LANCZOS).filter(ImageFilter.GaussianBlur(BLUR)).convert("L")
    W, H = big.size
    px = big.load()
    g = [[255.0] * (W + 2 * PAD) for _ in range(H + 2 * PAD)]
    for y in range(H):
        row = g[y + PAD]
        for x in range(W):
            row[x + PAD] = float(px[x, y])
    background = im.getpixel((2, 2))
    return g, (w, h), background


def contours(g, iso):
    """Closed iso-lines, each oriented with the dark side on the left."""
    H, W = len(g), len(g[0])
    point = {}

    def edge_point(key):
        if key not in point:
            kind, x, y = key
            x2, y2 = (x + 1, y) if kind == "h" else (x, y + 1)
            va, vb = g[y][x], g[y2][x2]
            t = (iso - va) / (vb - va)
            point[key] = (x + t * (x2 - x), y + t * (y2 - y))
        return point[key]

    table = {1: [("L", "B")], 2: [("B", "R")], 3: [("L", "R")], 4: [("R", "T")], 6: [("B", "T")], 7: [("L", "T")],
             8: [("T", "L")], 9: [("T", "B")], 11: [("T", "R")], 12: [("R", "L")], 13: [("R", "B")], 14: [("B", "L")]}
    nxt = {}
    for y in range(H - 1):
        row, below = g[y], g[y + 1]
        for x in range(W - 1):
            a, b, c, d = row[x], row[x + 1], below[x + 1], below[x]
            idx = ((a < iso) << 3) | ((b < iso) << 2) | ((c < iso) << 1) | (d < iso)
            if idx == 0 or idx == 15:
                continue
            edges = {"T": ("h", x, y), "R": ("v", x + 1, y), "B": ("h", x, y + 1), "L": ("v", x, y)}
            if idx in (5, 10):  # saddle: decide by the centre value
                dark_centre = (a + b + c + d) / 4 < iso
                if idx == 5:
                    segs = [("L", "T"), ("R", "B")] if dark_centre else [("R", "T"), ("L", "B")]
                else:
                    segs = [("T", "R"), ("B", "L")] if dark_centre else [("T", "L"), ("B", "R")]
            else:
                segs = table[idx]
            for s, e in segs:
                nxt[edges[s]] = edges[e]
    loops, seen = [], set()
    for start in nxt:
        if start in seen:
            continue
        loop, k = [], start
        while k not in seen and k in nxt:
            seen.add(k)
            loop.append(edge_point(k))
            k = nxt[k]
        loops.append(loop)
    return loops


def area(p):
    return sum(p[i][0] * p[i - 1][1] - p[i - 1][0] * p[i][1] for i in range(len(p))) / 2


def smooth(p, passes):
    for _ in range(passes):
        n = len(p)
        p = [((p[i - 1][0] + 2 * p[i][0] + p[(i + 1) % n][0]) / 4, (p[i - 1][1] + 2 * p[i][1] + p[(i + 1) % n][1]) / 4)
             for i in range(n)]
    return p


def resample(p, step):
    out, carry = [p[0]], 0.0
    for i in range(len(p)):
        a, b = p[i], p[(i + 1) % len(p)]
        seg = math.hypot(b[0] - a[0], b[1] - a[1])
        d = step - carry
        while d <= seg:
            t = d / seg
            out.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
            d += step
        carry = seg - (d - step)
    return out[:-1]


def main(source, out):
    g, (w, h), background = grey(source)
    flat = sorted(v for row in g for v in row)
    iso = (flat[len(flat) // 50] + flat[-len(flat) // 50]) / 2
    loops = [l for l in contours(g, iso) if abs(area(l)) > 6 * UPSCALE * UPSCALE]
    shapes = []
    for loop in loops:
        pts = resample(smooth(resample(loop, 1.0), 4), 5.0)
        shapes.append([[round((x - PAD) / UPSCALE, 2), round((y - PAD) / UPSCALE, 2)] for x, y in pts])
    json.dump({"size": [w, h], "background": "#%02X%02X%02X" % background, "loops": shapes}, open(out, "w"))
    print(f"{out}: {len(shapes)} loops, {sum(map(len, shapes))} points")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
