# Avatar packs

An avatar pack is a folder of frames for a later pet skin. The app does not read this folder yet, and there is no picker. The built-in dragon stays the skin the app draws. `sprite-atlas.json` (CONTRACTS.md §7) is a different format, one image sliced as a grid, and it is unchanged.

The support root is `KAIRO_HOME` when that variable is set. For one release, `AGENTPET_HOME` is used when `KAIRO_HOME` is not. Otherwise the root is `~/Library/Application Support/Kairo`. A pack lives at:

```
<support root>/avatars/<id>/
  manifest.json
  <state>/NN.png
```

`<id>` is the directory name: 1 to 32 characters, lowercase letters, digits, and hyphens, starting with a letter or digit. `dragon` is the id of the reference pack below.

## manifest.json

UTF-8 JSON. Required fields:

| Field | Type | Meaning |
|---|---|---|
| `name` | string | Display name. Not a path. Not empty. |
| `author` | string | Who made the pack. Not empty. |
| `frameSize` | number | Side of every frame, in pixels. A positive multiple of 32. The reference pack is 256. |
| `fps` | number | Playback rate. An integer from 1 to 30. The reference pack is 8, the bundled rate. |
| `states` | object | The states this pack includes. See below. |

Any other top-level field is ignored, so the file can grow later. A pack is ignored, and every state uses the built-in dragon, when `manifest.json` is missing, is not JSON, lacks one of these fields, or has a `frameSize` or `fps` outside the rules above.

## Frames

`states` maps a state name to the frame names in playback order. The names are two digits, they start at `00`, and they have no gaps. `["00", "01", "02"]` is the file list `00.png`, `01.png`, `02.png` in that directory.

The state names the pet plays are `idle`, `alert`, `roar`, `celebrate`, `sleep`, and `wake`. A name outside that set is ignored. Playback is fixed by the name, matching CONTRACTS.md §7: `idle` and `sleep` loop; `alert`, `roar`, `celebrate`, and `wake` play once and then return to `idle`.

Each frame is a PNG, RGBA, exactly `frameSize` × `frameSize`, on a transparent background. The bottom of the sole sits on row `frameSize * 232 / 256` (0-based). That is y=232 when `frameSize` is 256, the ground line in CONTRACTS.md §7. `frameSize` is a multiple of 32 so this row is a whole pixel and a swapped pack stands in the same place.

## Missing states

A state uses the built-in dragon when any of these are true:

- the state is absent from `states`
- its list is empty
- its directory is missing
- a listed frame is missing, or is not a readable PNG of `frameSize` × `frameSize` RGBA

The other states in the pack still play.

## Reference pack

`avatars/dragon/` in this repo is the built-in dragon in this format. `manifest.json` names it `dragon`, author `Kairo`, `frameSize` 256, `fps` 8. The six state directories are a byte copy of `Sources/KairoApp/Resources/sprites`. The artwork is Kiln, the original bundled dragon. Nothing copies this folder into Application Support.

```json
{
  "name": "dragon",
  "author": "Kairo",
  "frameSize": 256,
  "fps": 8,
  "states": {
    "idle": ["00", "01", "02", "03", "04", "05", "06", "07"],
    "alert": ["00", "01", "02", "03"],
    "roar": ["00", "01", "02", "03", "04", "05"],
    "celebrate": ["00", "01", "02", "03", "04", "05"],
    "sleep": ["00", "01"],
    "wake": ["00", "01", "02"]
  }
}
```
