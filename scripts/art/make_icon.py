#!/usr/bin/env python3
"""Build AppIcon.icns and the menu-bar template from the bundled original dragon.

The source is the first idle frame of Kiln
(Sources/KairoApp/Resources/sprites/idle/00.png). make_sprites.py draws that
frame on a 96×96 grid and nearest-neighbor scales it 2× onto a 256×256
canvas. This script samples those 2× cells back to the grid, crops to the
drawn pixels, and scales with nearest-neighbor. It does not redraw the
dragon and it does not write into Sources/.

Outputs:
  scripts/art/icons/AppIcon.icns
  scripts/art/icons/MenuBarIconTemplate.png      16×16, black and transparent
  scripts/art/icons/MenuBarIconTemplate@2x.png   32×32, black and transparent

Run: scripts/art/.venv/bin/python scripts/art/make_icon.py
"""

from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

try:
    from PIL import Image
except ImportError:
    sys.exit("Pillow is missing. See scripts/art/README.md")

# Same placement as to_canvas() in make_sprites.py. The sole row of the
# 96 grid is y=83; after the 2× scale its bottom pixel is y=232.
GRID = 96
SCALE = 2
CANVAS = 256
FOOT = 83
PASTE_X = (CANVAS - GRID * SCALE) // 2
PASTE_Y = 232 - (FOOT * SCALE + SCALE - 1)

# MenuBarGlyph.cropToOpaque uses alpha > 40. Match that so the template
# silhouette is the same crop the menu bar already draws in code.
ALPHA = 40

# iconutil's iconset names and the pixel size of each file.
ICONSET = (
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
)


def opaque_bounds(im: Image.Image) -> tuple[int, int, int, int]:
    """Inclusive bounds of pixels with alpha above ALPHA."""
    src = im.load()
    width, height = im.size
    min_x, min_y, max_x, max_y = width, height, -1, -1
    for y in range(height):
        for x in range(width):
            if src[x, y][3] > ALPHA:
                min_x = min(min_x, x)
                max_x = max(max_x, x)
                min_y = min(min_y, y)
                max_y = max(max_y, y)
    if max_x < 0:
        sys.exit("dragon frame has no opaque pixels")
    return min_x, min_y, max_x, max_y


def recover_art(im: Image.Image) -> Image.Image:
    """Crop to the drawn pixels and collapse each uniform 2× cell to one art pixel.

    to_canvas() pastes the 2× grid at an even x and an odd y. The bottom row of
    that paste is clipped by the 256 canvas, so this walks the opaque bounds on
    that lattice instead of the full grid.
    """
    if im.mode != "RGBA" or im.size != (CANVAS, CANVAS):
        sys.exit(f"idle frame is {im.mode} {im.size}, expected RGBA {CANVAS}×{CANVAS}")
    min_x, min_y, max_x, max_y = opaque_bounds(im)
    left = min_x if min_x % 2 == PASTE_X % 2 else min_x - 1
    top = min_y if min_y % 2 == PASTE_Y % 2 else min_y - 1
    right = max_x if max_x % 2 != PASTE_X % 2 else max_x + 1
    bottom = max_y if max_y % 2 != PASTE_Y % 2 else max_y + 1
    if left < 0 or top < 0 or right >= CANVAS or bottom >= CANVAS:
        sys.exit(f"art lattice {left},{top}-{right},{bottom} falls outside the canvas")
    src = im.load()
    width = (right - left + 1) // SCALE
    height = (bottom - top + 1) // SCALE
    small = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    dst = small.load()
    for gy, y in enumerate(range(top, bottom, SCALE)):
        for gx, x in enumerate(range(left, right, SCALE)):
            block = (src[x, y], src[x + 1, y], src[x, y + 1], src[x + 1, y + 1])
            if len(set(block)) != 1:
                sys.exit(f"block at canvas {x},{y} is not a uniform 2× cell")
            dst[gx, gy] = block[0]
    return small


def fit(im: Image.Image, side: int) -> Image.Image:
    """Nearest-neighbor into a square, keeping the aspect ratio.

    Scaling up uses a whole number of icon pixels per art pixel. A margin keeps
    the macOS squircle mask off the crest and the tail. Scaling down (16 and 32)
    is nearest-neighbor onto the area inside that margin.
    """
    margin = max(1, side // 16)
    avail = side - 2 * margin
    if im.width <= avail and im.height <= avail:
        factor = max(1, min(avail // im.width, avail // im.height))
        scaled = im.resize((im.width * factor, im.height * factor), Image.Resampling.NEAREST)
    else:
        scale = min(avail / im.width, avail / im.height)
        scaled = im.resize(
            (max(1, round(im.width * scale)), max(1, round(im.height * scale))),
            Image.Resampling.NEAREST,
        )
    canvas = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    canvas.paste(scaled, ((side - scaled.width) // 2, (side - scaled.height) // 2), scaled)
    return canvas


def to_template(im: Image.Image) -> Image.Image:
    """Black plus alpha. macOS tints a template image for the menu bar."""
    out = Image.new("RGBA", im.size, (0, 0, 0, 0))
    src = im.load()
    dst = out.load()
    for y in range(im.height):
        for x in range(im.width):
            alpha = 255 if src[x, y][3] > ALPHA else 0
            dst[x, y] = (0, 0, 0, alpha)
    return out


def pixels(im: Image.Image) -> list[tuple[int, int, int, int]]:
    raw = im.convert("RGBA").tobytes()
    return [tuple(raw[i : i + 4]) for i in range(0, len(raw), 4)]


def main() -> None:
    root = Path(__file__).resolve().parents[2]
    source = root / "Sources" / "KairoApp" / "Resources" / "sprites" / "idle" / "00.png"
    out_dir = root / "scripts" / "art" / "icons"
    if not source.is_file():
        sys.exit(f"missing source frame: {source}")

    art = recover_art(Image.open(source))
    print(f"art crop {art.size[0]}×{art.size[1]} on the 96 grid")

    by_side = {side: fit(art, side) for side in sorted({s for _, s in ICONSET})}
    templates = {
        "MenuBarIconTemplate.png": to_template(by_side[16]),
        "MenuBarIconTemplate@2x.png": to_template(by_side[32]),
    }
    for name, image in templates.items():
        colors = {p for p in pixels(image) if p != (0, 0, 0, 0)}
        if image.size != ({"MenuBarIconTemplate.png": (16, 16), "MenuBarIconTemplate@2x.png": (32, 32)}[name]):
            sys.exit(f"{name} is {image.size}")
        if colors - {(0, 0, 0, 255)}:
            sys.exit(f"{name} is not black plus alpha: {sorted(colors)[:4]}")

    out_dir.mkdir(parents=True, exist_ok=True)
    icns = out_dir / "AppIcon.icns"
    with tempfile.TemporaryDirectory(prefix="agentpet-icon") as tmp:
        iconset = Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for name, side in ICONSET:
            by_side[side].save(iconset / name, "PNG")
        subprocess.run(
            ["iconutil", "-c", "icns", "-o", str(icns), str(iconset)],
            check=True,
        )
        back = Path(tmp) / "back.iconset"
        subprocess.run(
            ["iconutil", "-c", "iconset", "-o", str(back), str(icns)],
            check=True,
        )
        for name, side in ICONSET:
            got = Image.open(back / name)
            if got.size != (side, side) or pixels(got) != pixels(by_side[side]):
                sys.exit(f"{name} did not round-trip through iconutil")

    for name, image in templates.items():
        image.save(out_dir / name, "PNG")
        print(out_dir.relative_to(root) / name)
    print(icns.relative_to(root))


if __name__ == "__main__":
    main()
