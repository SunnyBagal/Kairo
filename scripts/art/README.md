# Kiln, the bundled fallback skin

Kiln is an original four-legged clay drake with a copper crest, a plum wing, and a square kiln stamp. Layered clusters of pixels model the glaze, clay plates, and wing membrane.

## Colors

| Part | Hex | Why |
|---|---|---|
| Outline | `#171925` | Deep blue-black, one pixel outside the silhouette |
| Glaze | `#233A44`, `#396869`, `#63958B`, `#98BBA8` | Cool shadows and stepped teal highlights |
| Belly plates | `#CA9B76` with `#E6C295` highlights | Warm, overlapping clay plates |
| Crest, toes, tail spade, kiln stamp | `#B15E4B` / `#723B3D` | Fired copper with warm edges |
| Wing | `#734467` / `#A16680` | Ribbed plum membrane |
| Eye | `#F6DCA6` | A square eye set toward the snout |
| Mouth | `#402435` | Deep plum inside the dropped jaw |

## Silhouette

Kiln faces left with a blunt muzzle, three swept crest plates, a short folded wing, and a thick tail ending in a flat copper spade. The far legs and underside use cooler shades to show depth.

## Frames

Drawn on a 96×96 grid, then nearest-neighbor scaled 2× onto a 256×256 transparent PNG. The sole row of the grid is y=83. After the scale, the bottom of that row is y=232, which is the ground line in CONTRACTS.md. Hops lift the whole body off that line. Sleep keeps the feet planted and drops the head.

| State | Frames | Motion |
|---|---|---|
| `idle` | 8 | Breath rises through the body, followed by the head and tail. Includes a blink. Loops |
| `alert` | 4 | Head snaps up and the wing and tail follow |
| `roar` | 6 | Chest winds up, jaw drops, and copper sparks travel away from the snout |
| `celebrate` | 6 | Crouch, hop, land, tail wag |
| `sleep` | 2 | Head down, crest plates shortened, eyes shut, belly swells. Feet stay planted. Loops |
| `wake` | 3 | One eye opens, head rises, front foot stretches, back to idle |

Playback is 8 fps. `idle` and `sleep` loop. The other states play once.

## Files

- `make_sprites.py` writes `Sources/KairoApp/Resources/sprites/<state>/NN.png`
- The alert sound is a macOS system sound chosen in the app. There is no `roar.wav`.

## Run

```sh
python3 -m venv scripts/art/.venv
scripts/art/.venv/bin/pip install -r scripts/art/requirements.txt
scripts/art/.venv/bin/python scripts/art/make_sprites.py
```

The venv stays in `scripts/art/.venv` and is gitignored.

## Icon

`make_icon.py` builds the app icon and the menu-bar template from the first idle frame of this same dragon. It crops to the drawn pixels, scales with nearest-neighbor, and writes:

- `scripts/art/icons/AppIcon.icns` (every size `iconutil` requires)
- `scripts/art/icons/MenuBarIconTemplate.png` (16×16, black and transparent)
- `scripts/art/icons/MenuBarIconTemplate@2x.png` (32×32, black and transparent)

It does not rewrite the sprites. `iconutil` comes with macOS.

```sh
scripts/art/.venv/bin/python scripts/art/make_icon.py
```

## App icon (kraken)

The app icon is a black kraken on a yellow macOS tile, traced from a reference image Sunny chose (2026-12-09).
`scripts/make-app` copies `scripts/art/icons/Kairo.icns` into the app and sets `CFBundleIconFile`. The dragon's
`AppIcon.icns` above is not used by the app.

- `trace_silhouette.py SOURCE.png scripts/art/icons/kraken-outline.json` traces the silhouette into smooth
  outlines. It upscales the source 4x, blurs it a little, and runs sub-pixel marching squares. The source image is
  not in the repo.
- `make_kraken_icon.py` turns the outline into:
  - `icons/kraken.svg`: the silhouette, in the source's frame;
  - `icons/kairo-kraken-icon.svg`: the icon, 1024 with the tile at 824, radius 185;
  - `icons/kairo-kraken-icon.png`: the icon at 1024, transparent outside the tile;
  - `icons/Kairo.icns`.
  Both the SVG and the raster are drawn from the same Bezier curves.

```sh
scripts/art/.venv/bin/python scripts/art/make_kraken_icon.py
```

## Personal skins

Create `sprite-atlas.json` in `~/Library/Application Support/Kairo/` and restart the app. `KAIRO_HOME` overrides that folder. `AGENTPET_HOME` still does, for one release. `image` accepts an absolute path, a `~` path, or a path relative to the descriptor. Grid rows and columns are zero-based, starting at the top left. Each state's `frames` lists the columns to play in order. A valid atlas takes priority over the bundled art.

Avatar packs, the folder format later avatars will use, are specified in `docs/avatars.md`. The app does not load them yet. The reference pack is `avatars/dragon/`. `sprite-atlas.json` is unchanged.

```json
{
  "name": "My desktop pet",
  "image": "~/Pictures/pet-atlas.png",
  "columns": 4,
  "rows": 6,
  "animations": {
    "idle": {"row": 0, "frames": [0, 1, 2, 3]},
    "alert": {"row": 1, "frames": [0, 1]},
    "roar": {"row": 2, "frames": [0, 1, 2]},
    "celebrate": {"row": 3, "frames": [0, 1, 2]},
    "sleep": {"row": 4, "frames": [0, 1]},
    "wake": {"row": 5, "frames": [0, 1, 2]}
  }
}
```
