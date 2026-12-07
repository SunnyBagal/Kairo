#!/usr/bin/env python3
"""Kiln, an original slate-clay drake. Pixel grid is 96x96.

CONTRACTS.md section 7 asks for 256x256 RGBA PNGs with the feet on y=232.
Each frame is drawn on the 96 grid (Sunny's art brief), scaled 2x with
nearest-neighbor, and placed on a transparent 256 canvas so the sole row
lands on y=232. No downloaded art, no smoothing.

Run: scripts/art/.venv/bin/python scripts/art/make_sprites.py
"""

from __future__ import annotations

import sys
from pathlib import Path

try:
    from PIL import Image, ImageDraw
except ImportError:
    sys.exit("Pillow is missing. See scripts/art/README.md")

GRID = 96
CANVAS = 256
SCALE = 2
FOOT = 83  # sole row on the 96 grid. Bottom of that pixel maps to y=232.

OUTLINE = (23, 25, 37, 255)
SHADOW = (35, 58, 68, 255)
BODY = (57, 104, 105, 255)
LIGHT = (99, 149, 139, 255)
GLAZE = (152, 187, 168, 255)
BELLY = (202, 155, 118, 255)
BELLY_LIGHT = (230, 194, 149, 255)
BELLY_LINE = (139, 96, 86, 255)
COPPER = (177, 94, 75, 255)
COPPER_DK = (114, 59, 61, 255)
COPPER_LIGHT = (223, 143, 105, 255)
WING = (115, 68, 103, 255)
WING_DK = (63, 44, 71, 255)
WING_LIGHT = (161, 102, 128, 255)
EYE = (246, 220, 166, 255)
MOUTH = (64, 36, 53, 255)
SPARK = (245, 182, 123, 255)

OX = 3


def empty() -> list[list[tuple[int, int, int, int] | None]]:
    return [[None] * GRID for _ in range(GRID)]


def plot(buf, x: int, y: int, color) -> None:
    if color is None:
        return
    if 0 <= x < GRID and 0 <= y < GRID:
        buf[x][y] = color


def rect(buf, x0, y0, x1, y1, color) -> None:
    if x1 < x0:
        x0, x1 = x1, x0
    if y1 < y0:
        y0, y1 = y1, y0
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            plot(buf, x, y, color)


def facet(buf, origin, points, color) -> None:
    """Rasterize an opaque plane without antialiasing on the native grid."""
    ox, oy = origin
    mask = Image.new("1", (GRID, GRID))
    ImageDraw.Draw(mask).polygon([(ox + x, oy + y) for x, y in points], fill=1)
    bounds = mask.getbbox()
    if bounds is None:
        return
    left, top, right, bottom = bounds
    pixels = mask.load()
    for x in range(left, right):
        for y in range(top, bottom):
            if pixels[x, y]:
                buf[x][y] = color


def outline(buf) -> None:
    marks = []
    for y in range(GRID):
        for x in range(GRID):
            if buf[x][y] is not None:
                continue
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                nx, ny = x + dx, y + dy
                if 0 <= nx < GRID and 0 <= ny < GRID and buf[nx][ny] is not None:
                    marks.append((x, y))
                    break
    for x, y in marks:
        buf[x][y] = OUTLINE


def draw(pose: dict) -> list:
    """Side view, facing left. Feet stay on FOOT unless `lift` raises the whole body."""
    buf = empty()
    lift = pose.get("lift", 0)
    body_dy = pose.get("body", 0) - lift
    head_dy = pose.get("head", 0) - lift
    jaw = pose.get("jaw", 0)
    crest = pose.get("crest_up", 0)
    tail_dx, tail_dy = pose.get("tail", (0, 0))
    wing = pose.get("wing", 0)
    puff = pose.get("puff", 0)
    stretch = pose.get("stretch", 0)
    chest = pose.get("chest", 0)
    eye = pose.get("eye", "open")

    ground = FOOT - lift

    # Tail: the root follows the body while the copper spade lags behind.
    bcx, bcy = 51 + OX, 60 + body_dy
    tail = (bcx + 12, bcy + 1)
    tx, ty = 20 + tail_dx, 5 + tail_dy
    facet(buf, tail, [(0, -5), (8, -5), (tx - 5, ty - 3), (tx, ty - 2),
                      (tx + 1, ty + 1), (tx - 5, ty + 2), (8, 4), (0, 6)], SHADOW)
    facet(buf, tail, [(2, -5), (8, -5), (tx - 5, ty - 3), (tx, ty - 2),
                      (tx - 3, ty), (8, 1), (2, 1)], BODY)
    facet(buf, (tail[0] + tx, tail[1] + ty), [(-3, -2), (2, -5), (6, -2), (5, 2), (1, 3)], COPPER_DK)
    facet(buf, (tail[0] + tx, tail[1] + ty), [(-2, -2), (2, -5), (6, -2), (1, 0)], COPPER)
    plot(buf, tail[0] + tx + 2, tail[1] + ty - 4, COPPER_LIGHT)

    # Two pairs of planted legs, with the far pair shaded behind the body.
    for x, toe in ((40 + stretch // 2, 1), (68, 1)):
        leg = (x + OX, ground - 1)
        facet(buf, leg, [(-2, -15), (4, -14), (3, -4), (4, -1),
                         (toe - 3, -1), (-2, -4)], SHADOW)
        plot(buf, leg[0] + toe - 2, leg[1] - 1, COPPER_DK)

    body = (bcx, bcy)
    facet(buf, body, [(-21 - chest, -4), (-15, -11), (-5, -14), (9, -13),
                      (17, -8), (20, -1), (16, 8), (9, 12), (-9, 13), (-17 - chest, 8)], SHADOW)
    facet(buf, body, [(-20 - chest, -5), (-14, -12), (-5, -14), (9, -13), (17, -8),
                      (17, -2), (8, 6), (-7, 8), (-17 - chest, 5)], BODY)
    facet(buf, body, [(-15, -10), (-6, -13), (7, -12), (10, -9), (2, -7), (-9, -6), (-16, -7)], LIGHT)
    facet(buf, body, [(-11, -10), (-6, -12), (1, -12), (-4, -10)], GLAZE)
    facet(buf, body, [(-19 - chest, 2), (-12, 1), (-8, 3), (3, 1), (11, 5),
                      (8, 10), (-2, 12), (-10, 11), (-17 - chest, 7)], BELLY_LINE)
    facet(buf, body, [(-18 - chest, 2), (-12, 1), (-8, 3), (3, 1), (9, 5),
                      (6, 8), (-3, 10), (-11, 9), (-16 - chest, 6)], BELLY)
    for points in ([(-16, 3), (-11, 3), (-8, 5), (-12, 5)],
                   [(-10, 6), (-5, 6), (-3, 8), (-8, 8)],
                   [(-3, 3), (2, 2), (5, 4), (1, 5)]):
        facet(buf, body, points, BELLY_LIGHT)

    # Short overlapping ceramic plates and a plum wing folded across the back.
    for x, y in ((-9, -13), (-3, -15), (4, -14)):
        facet(buf, body, [(x, y + 1), (x + 1, y - 3), (x + 5, y - 3), (x + 6, y + 2)], COPPER)
        rect(buf, bcx + x + 1, bcy + y - 3, bcx + x + 4, bcy + y - 3, COPPER_LIGHT)
    membrane = (bcx + 6, bcy - 4)
    facet(buf, membrane, [(-8, 2), (-7, -5), (-1, -12 - wing), (5, -14 - wing),
                          (12, -10 - wing), (11, -2), (7, -4), (3, 3), (0, 0)], WING_DK)
    facet(buf, membrane, [(-6, 0), (-4, -6), (4, -12 - wing), (9, -11 - wing),
                          (10, -5), (7, -6), (3, 1), (0, -2)], WING)
    facet(buf, membrane, [(-4, -2), (-2, -7), (5, -12 - wing), (7, -11 - wing), (1, -5)], WING_LIGHT)
    facet(buf, membrane, [(3, -2), (7, -7), (8, -9 - wing), (8, -5)], WING_LIGHT)

    # The neck follows a separate arc so the head can settle or rear back.
    hcx, hcy = 29 + OX, 46 + head_dy
    facet(buf, body, [(-20 - chest, 5), (hcx - bcx - 3, hcy - bcy + 3),
                      (hcx - bcx + 7, hcy - bcy - 3), (-9, -6), (-9, 1), (-13, 7)], SHADOW)
    facet(buf, body, [(-19 - chest, 0), (hcx - bcx - 2, hcy - bcy + 4),
                      (hcx - bcx + 6, hcy - bcy - 2), (-12, -6), (-14, 2)], BODY)

    skull = (hcx, hcy)
    if pose.get("crest_mode") == "droop":
        plates = ((-4, 4), (2, 6), (8, 4))
        crest_base = -4
    else:
        plates = ((-8, 7 + crest), (-2, 11 + crest), (4, 8 + crest))
        crest_base = -7
    for x, height in plates:
        top = crest_base - height
        facet(buf, skull, [(x, crest_base), (x + 2, top + 1), (x + 5, top),
                           (x + 7, top + 2), (x + 6, crest_base + 2)], COPPER_DK)
        facet(buf, skull, [(x + 1, crest_base - 1), (x + 2, top + 1), (x + 5, top),
                           (x + 5, crest_base)], COPPER)
        plot(buf, hcx + x + 4, hcy + top + 1, COPPER_LIGHT)

    # A broad muzzle and copper cheek flange distinguish the drake's profile.
    facet(buf, skull, [(-17, 1), (-14, -4), (-9, -5), (-6, -10), (4, -11),
                       (11, -7), (14, -3), (13, 4), (8, 8), (-4, 7), (-11, 6), (-16, 5)], SHADOW)
    facet(buf, skull, [(-17, 1), (-13, -4), (-9, -5), (-6, -10), (4, -11),
                       (11, -7), (12, -2), (7, 3), (-2, 4), (-7, 3), (-14, 5), (-16, 4)], BODY)
    facet(buf, skull, [(-13, -3), (-9, -5), (-6, -9), (2, -10), (7, -8),
                       (4, -6), (-5, -6), (-9, -2), (-15, 0)], LIGHT)
    rect(buf, hcx - 5, hcy - 8, hcx - 1, hcy - 8, GLAZE)
    facet(buf, skull, [(3, -3), (10, -5), (12, -2), (9, 1), (4, 2), (1, 0)], COPPER_DK)
    facet(buf, skull, [(4, -3), (9, -4), (10, -3), (7, -1), (3, 0)], COPPER)
    plot(buf, hcx + 8, hcy - 3, COPPER_LIGHT)

    if jaw:
        facet(buf, skull, [(-15, 4), (-6, 3), (2, 5), (-2, 7 + jaw),
                           (-11, 7 + jaw), (-15, 6 + jaw)], MOUTH)
    facet(buf, skull, [(-15, 5 + jaw), (-8, 5 + jaw), (-3, 7 + jaw),
                       (-6, 9 + jaw), (-11, 9 + jaw), (-15, 7 + jaw)], SHADOW)
    rect(buf, hcx - 13, hcy + 6 + jaw, hcx - 7, hcy + 6 + jaw, LIGHT)
    rect(buf, hcx - 15, hcy + 1, hcx - 13, hcy + 1, SHADOW)

    # A small rectangular eye stays legible when the window downsizes the PNG.
    ex, ey = hcx - 5, hcy - 1
    if eye == "blink":
        rect(buf, ex - 2, ey + 1, ex + 3, ey + 1, OUTLINE)
    elif eye == "closed":
        rect(buf, ex - 2, ey + 1, ex + 3, ey + 1, OUTLINE)
        plot(buf, ex + 3, ey + 2, OUTLINE)
    elif eye == "slit":
        rect(buf, ex - 2, ey, ex + 3, ey + 1, EYE)
        rect(buf, ex - 1, ey, ex, ey + 1, OUTLINE)
    elif eye == "happy":
        rect(buf, ex - 2, ey + 1, ex + 3, ey + 1, OUTLINE)
        plot(buf, ex - 2, ey, OUTLINE)
        plot(buf, ex + 3, ey, OUTLINE)
    else:
        tall = 5 if eye == "wide" else 4
        wide = 6 if eye == "wide" else 5
        rect(buf, ex - 4, ey - 3, ex - 3 + wide, ey - 2 + tall, SHADOW)
        rect(buf, ex - 3, ey - 2, ex - 3 + wide, ey - 2 + tall, EYE)
        rect(buf, ex - 2, ey - 1, ex, ey + 1, OUTLINE)
        plot(buf, ex - 2, ey - 1, GLAZE)

    # Kiln stamp, followed by the nearer legs and their worn copper toes.
    stamp = (bcx - 8, bcy - 1)
    facet(buf, stamp, [(-1, -2), (4, -3), (7, -1), (6, 5), (0, 5)], COPPER_DK)
    facet(buf, stamp, [(0, -2), (4, -3), (6, -1), (5, 3), (1, 3)], COPPER)
    rect(buf, stamp[0] + 2, stamp[1] - 1, stamp[0] + 3, stamp[1] + 1, SHADOW)
    plot(buf, stamp[0] + 1, stamp[1] - 2, COPPER_LIGHT)
    for x, shoulder in ((37 + stretch, -15), (59, -15)):
        leg = (x + OX, ground - 1)
        facet(buf, leg, [(-3, shoulder), (5, shoulder - 1), (4, -5),
                         (3, 0), (-5, 0), (-5, -2), (-3, -4)], SHADOW)
        facet(buf, leg, [(-3, shoulder), (2, shoulder - 1), (2, -4),
                         (0, -2), (-4, -2), (-2, -4)], BODY)
        rect(buf, leg[0] - 2, leg[1] - 12, leg[0] - 2, leg[1] - 7, LIGHT)
        rect(buf, leg[0] - 4, leg[1], leg[0] - 2, leg[1], COPPER)
        plot(buf, leg[0], leg[1], COPPER_LIGHT)

    outline(buf)
    # Small kiln sparks travel away from the mouth then fall out of the frame.
    for i in range(puff):
        travel = pose.get("travel", 0)
        px = hcx - 17 - i * 5 - travel
        py = hcy + 4 - i * 3 - travel // 2
        if i < 2:
            rect(buf, px - 1, py, px + 1, py, COPPER_LIGHT)
            rect(buf, px, py - 1, px, py + 1, SPARK)
        else:
            plot(buf, px, py, COPPER)
    for x in range(GRID):
        for y in range(ground + 1, GRID):
            buf[x][y] = None
    return buf


POSES: dict[str, list[dict]] = {
    "idle": [
        {"eye": "open"},
        {"body": -1, "tail": (0, 1)},
        {"body": -2, "head": -1, "tail": (0, 1), "wing": 1},
        {"body": -2, "head": -2, "tail": (0, -1), "wing": 1},
        {"body": -1, "head": -2, "tail": (1, -2), "wing": 2},
        {"head": -1, "tail": (1, -1), "wing": 1, "eye": "blink"},
        {"head": 1, "tail": (0, -1), "eye": "slit"},
        {"head": 1, "eye": "open"},
    ],
    "alert": [
        {"head": -3, "crest_up": 1, "tail": (0, 1), "eye": "open"},
        {"head": -7, "crest_up": 3, "body": -2, "tail": (0, -2), "wing": 3, "eye": "wide"},
        {"head": -6, "crest_up": 2, "body": -1, "tail": (1, -3), "wing": 2, "eye": "wide"},
        {"head": -3, "crest_up": 1, "tail": (0, -1), "wing": 1, "eye": "wide"},
    ],
    "roar": [
        {"body": 2, "chest": 1, "head": 2, "tail": (-1, 2), "eye": "slit"},
        {"body": -2, "head": -4, "jaw": 3, "crest_up": 2, "chest": 2, "wing": 3, "eye": "wide"},
        {"body": -3, "head": -7, "jaw": 7, "crest_up": 3, "wing": 4, "puff": 1, "eye": "wide"},
        {"body": -2, "head": -6, "jaw": 8, "crest_up": 3, "wing": 3, "puff": 3, "travel": 3, "eye": "wide"},
        {"head": -4, "jaw": 5, "crest_up": 2, "wing": 2, "puff": 2, "travel": 7, "eye": "wide"},
        {"head": -1, "jaw": 2, "puff": 1, "travel": 12, "eye": "open"},
    ],
    "celebrate": [
        {"body": 2, "head": 2, "eye": "happy"},
        {"lift": 6, "eye": "happy", "wing": 2, "crest_up": 1},
        {"lift": 10, "wing": 4, "crest_up": 2, "eye": "happy"},
        {"lift": 3, "eye": "happy", "wing": 1},
        {"tail": (3, -2), "eye": "happy", "wing": 2},
        {"tail": (-2, 2), "eye": "open"},
    ],
    "sleep": [
        {"head": 6, "body": 2, "crest_mode": "droop", "eye": "closed", "tail": (0, 2)},
        {"head": 6, "body": 3, "chest": 1, "crest_mode": "droop", "eye": "closed", "tail": (1, 3)},
    ],
    "wake": [
        {"head": 4, "body": 1, "crest_mode": "droop", "eye": "slit"},
        {"head": 1, "crest_up": 1, "eye": "open"},
        {"head": -2, "stretch": -5, "crest_up": 2, "eye": "open", "wing": 2},
    ],
}


def to_canvas(buf) -> Image.Image:
    small = Image.new("RGBA", (GRID, GRID), (0, 0, 0, 0))
    px = small.load()
    for x in range(GRID):
        for y in range(GRID):
            if buf[x][y] is not None:
                px[x, y] = buf[x][y]
    scaled = small.resize((GRID * SCALE, GRID * SCALE), Image.Resampling.NEAREST)
    canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    offset_y = 232 - (FOOT * SCALE + SCALE - 1)
    offset_x = (CANVAS - GRID * SCALE) // 2
    canvas.paste(scaled, (offset_x, offset_y), scaled)
    return canvas


def main() -> None:
    root = Path(__file__).resolve().parents[2]
    out_root = root / "Sources" / "KairoApp" / "Resources" / "sprites"
    expected = {"idle": 8, "alert": 4, "roar": 6, "celebrate": 6, "sleep": 2, "wake": 3}
    if list(POSES) != list(expected) or any(len(POSES[k]) != n for k, n in expected.items()):
        sys.exit("frame table does not match the brief")

    for state, poses in POSES.items():
        folder = out_root / state
        folder.mkdir(parents=True, exist_ok=True)
        for i, pose in enumerate(poses):
            image = to_canvas(draw(pose))
            if image.size != (CANVAS, CANVAS) or image.mode != "RGBA":
                sys.exit(f"{state} {i} is {image.size} {image.mode}")
            path = folder / f"{i:02d}.png"
            image.save(path, "PNG")
            print(path.relative_to(root))
        for old in folder.glob("[0-9][0-9].png"):
            if int(old.stem) >= len(poses):
                old.unlink()

    print(f"sprites in {out_root}")


if __name__ == "__main__":
    main()
