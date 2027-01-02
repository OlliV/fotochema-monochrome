# The sidecar format

Edits and ratings are kept in a JSON file next to the RAW, named after it: `B0002669.3FR` has `B0002669.3FR.fcm`. The code is in `src/document/sidecar.zig`. This page describes the file, and what to do about its version number when settings are added or changed.

“Version” means two things here: the **format version** is the number at the top of the file, and the **versions of a picture** are the edits the user switches between.

## The file

There are two layouts. A picture with a single, unnamed version number 1, or only a rating, is saved as format version 1:

```json
{
  "app": "Fotochema Monochrome",
  "version": 1,
  "rating": 3,
  "edit": { … }
}
```

Anything else is saved as format version 2:

```json
{
  "app": "Fotochema Monochrome",
  "version": 2,
  "rating": 3,
  "current": 2,
  "versions": [
    { "number": 1, "name": "", "edit": { … } },
    { "number": 2, "name": "Hard", "edit": { … } }
  ]
}
```

| Field | Meaning |
|---|---|
| `app` | Always the same. Not checked when reading. |
| `version` | Format version. The only field that has to be there. |
| `rating` | 0 to 5 stars, for the whole picture. |
| `rejected` | `true` if the picture is marked to be deleted. Missing otherwise. Older apps ignore it, and lose it when they save. |
| `edit` | The edit. Missing if the picture has only been rated or rejected. |
| `current` | `number` of the version in use, which has to exist. |
| `number` | What the user knows the version by: at least 1, and different for each. |
| `name` | The preset or paper it was started with, or empty. |
| `paper` | The paper it was made for, as `Paper` in `src/output/print/paper.zig`. Missing if there is none. |

### An edit

An `edit` is the `Edit` struct of `src/document/edits/edit.zig` written out field by field, so the structs and their comments are the reference for each setting. All settings are written, including those at their defaults.

| Field | What it holds | Defined in |
|---|---|---|
| `medium` | `film`, or `digital` for a picture that isn't of film. `film` if missing, as in all files from before there was a choice. With `digital`, `original` and `mottle` have no effect. Older apps ignore it and show the picture almost the same, but lose it when they save. `color_film` and `color_digital` are the same in color, where the settings of tools that color doesn't have are kept without effect; apps that know `medium` but not these refuse the file | `src/document/edits/edit.zig` |
| `source` | RAW to monochrome. `sensor` is a fact about the RAW, not a setting: `color`, `mono`, `scan`, or `finished` for an ordinary TIFF, and `color` if missing. DNGs from cameras that were demosaiced already are `color`, but `mono` in files from when they could only be monochrome; what is saved is only used until the RAW has been read. Older apps refuse files with `scan` or `finished` | `src/resources/sensor/source.zig` |
| `camera_profile` | The process: what turns the camera's colors into real ones. `kind` is `embedded`, also if missing, `film`, or `file`, with the name of a file in `file`, which is looked for in the app's folder and then in those of *Settings › Paths*. The file may also be a `.fcchart`, what a picture of a color chart told; the white balance that goes with it is saved in `source` like any other. Or a `.dcp`, a camera profile, whose tone curve is used if `tone_curve` is true; if missing it is false. Or a `.fcprocess`, a process the user has made, whose demosaic then counts instead of the one in `source`; if its file is gone, that one counts again. `gamma` is what a `.cube` file is made for: `g2_4`, also if missing, or `rec709`. Only used with `color_digital`. Where the camera has no `film` or the file is missing, the picture is shown as with `embedded`. Older apps ignore it, and lose it when they save | `src/resources/camera_profile/camera_profile.zig` |
| `flat` | Flat field, with the measured light itself. `from_file` is `true` if the light is what the DNG itself has, and not if it was pasted from another picture; it only changes what the app says about it, how it is pasted, and thumbnails made from the preview in the file. Older apps ignore it and show the picture the same, but lose it when they save | `src/resources/flat_field/flat.zig` |
| `tone` | Film base and range, grade with the paper grade in `printing`, point curve. In color, `lift`, `gamma`, `gain` and `contrast` work in FWG Log, `printing` has no effect, nor has `shoulder`, `toe` starts at 0, and `range` has no effect, nor has `base` with `color_film` | `src/pipeline/tone/tone.zig` |
| `colors` | What was measured in color film: how light the scan is, the levels of each channel, the balance, and the `filters` that an enlarger would need for it. `by_hand` is `true` if the user has set the levels, so that they aren't measured again along with something else; older apps ignore it and show the picture the same. Only used with `color_film` | `src/pipeline/color/film_levels.zig` |
| `filtration` | How far the dials of the color head are from `filters` in `colors`: `cyan`, `magenta`, `yellow` and `density`, in hundredths of density. Only used with `color_film`, where the white balance in `source` stays as shot. With `color_digital` that is shown as kelvin and tint, but saved as ever | `src/pipeline/color/film.zig` |
| `channel_curves` | Point curves for `red`, `green` and `blue`, each as the `curve` of `tone`, and applied after that one. Straight if missing. Only used in color. Older apps ignore them, and lose them when they save | `src/pipeline/tone/curve.zig` |
| `wheels` | What the color wheels add to `lift`, `gamma` and `gain` of `tone`: `red`, `green` and `blue` for each, in the same units. All go from -2 to 2 in color, here and in `tone`. Only used in color | `src/pipeline/color/wheels.zig` |
| `chroma` | How strong the colors are: `saturation` and `boost`, -1 to 1, 0 for no change, and `hue`, how far all hues turn in Oklab, -180 to 180 degrees. Only used in color. Older apps ignore `hue`, and lose it when they save | `src/pipeline/color/wheels.zig` |
| `film_look` | The look of a film: `stock` is `none`, `balanced`, `rich`, `cool`, `bright`, `faded`, `clear` or `tungsten`, and `amount` how much of it. `grain`, `halation` and `bloom` are 0 for none, and `bleach` is 1 for none of its effect and 0 for a full bleach bypass; all work without a stock too. `grain_size` goes from fine to coarse, `grain_style` from like sand to colorful, with 0.5 if missing, and `halation_radius` is how far that reaches. All numbers are 0 to 1. Only used in color, and off if missing. Older apps ignore it, and lose it when they save. The names and what they look like have to stay, as edits go by them: a better version of a stock needs a new name | `src/pipeline/color/film_look/film_look.zig` |
| `slices` | Changes to some hues: `red`, `skin`, `yellow`, `green`, `cyan`, `blue` and `magenta`, each with `center`, `hue`, `saturation` and `density`, -1 to 1, 0 for no change. Only used in color. Older apps ignore them, and lose them when they save | `src/pipeline/color/slices.zig` |
| `roll_off` | How gently what the grade pushes above white runs into it, and lift above 1 slows down, 0 to 1. Only used in color, where `shoulder` of `tone` has no effect | `src/pipeline/color/color.zig` |
| `geometry` | Size of the RAW, orientation, perspective, straightening, crop. `crop` is the final one, with `punch` applied; `punch` only says how to get back | `src/core/geometry/geometry.zig` |
| `lens` | Scanning lens, or the taking lens of a digital picture, with the coefficients from its profile. `offset` is how far it was shifted in mm, and `sensor` the diagonal that goes by; only used in digital pictures | `src/resources/lens/correction.zig` |
| `original` | Taking lens, and where the exposed frame is | `src/resources/lens/original.zig` |
| `vignette`, `toning` | Finishing | `src/pipeline/tone/vignette.zig`, `src/pipeline/monochrome/toning.zig` |
| `hdr` | Highlights brighter than white, and dimmed shadows. Off if missing. `color`, how far each color goes by its own density, is only used in negatives with `color_film`, and `slide_color`, which is 0 if missing, is the same for slides there. Older apps lose both when they save. In `color_digital` only `enabled`, `stops` and `dim` have an effect. Older apps ignore all of them in color, and some only in slides. `smooth` is 1 if missing, but pictures start with 0.5. Where `hdr` is as it was at the start before that, which is off and all at the defaults, it is read as it starts now. Of the exports, JPEG has it, and JPEG XL if asked for | `src/pipeline/tone/hdr.zig` |
| `presence`, `detail` | Texture, clarity, dehaze; sharpening and blur | `src/pipeline/detail/detail.zig` |
| `smart` | *Smart looks*: an array in the order they were added, see [below](#smart-looks). None if missing. Older apps ignore it, and lose it when they save. |
| `masks` | Up to 16 masks, each with a shape, brush strokes, the tones it keeps to (`tones`), the colors it keeps to (`colors`: `hue`, `width` and `hue_soft` in degrees, a `width` of 360 being all hues, and `from`, `to` and `soft` from 0 to 1 by saturation), and a grade, which may have a paper grade of its own. In color, `lift`, `gamma` and `gain` go from -2 to 2, `wheels`, `chroma` and `slices` are as those of the picture and come on top of them, and `printing` and `fog` have no effect. In monochrome, `wheels`, `chroma` and `slices` have none, and a mask whose `colors` are `on` covers nothing | `src/pipeline/masks/masks.zig` |
| `mottle` | How much of the mottle is taken away, 0 to 1; what is taken away is worked out anew | `src/pipeline/monochrome/mottle.zig` |
| `noise` | Noise reduction: `enabled`, how much of the noise in light and dark (`luminance`) and in color (`color`) goes away, and `detail`, all 0 to 1, and whether a neural network finds it (`ai`, false if missing), and which one (`model`, an `id` from `src/platform/weights.m` such as `okeinla-1.2`; empty for the first there was). Off if missing. Ids never change, and models stay in the list when there are newer ones. Where the model isn't there, or only a newer app knows it, the standard way stands in, and the setting stays. `model` is kept while `ai` is off. The noise itself is found anew. Only used with `color_digital`. Older apps ignore it, and lose it when they save | `src/pipeline/color/noise/noise.zig`, `src/pipeline/color/noise/denoiser.zig` |
| `heal` | Repairs, in the order they are made. Those of the kind `film` have a `model` if a neural network fills them, an `id` from `src/platform/weights.m` such as `lama-big`; empty or missing for a copy. What it makes isn’t saved, as the same scan and stroke always give the same. Where the model isn’t there, and in the monochrome copy, `from` says what is copied instead, as in apps that don’t know `model`, which lose it when they save. `amount`, 0 to 1, is only for the kind `moire`, and 1 if missing | `src/pipeline/repair/heal.zig`, `src/pipeline/repair/inpaint.zig`, `src/pipeline/color/demoire.zig` |
| `info` | Metadata | `src/resources/metadata/metadata.zig` |

Some are not written the way the struct looks:

- Points of strokes and repairs are one string of whole source pixels: `"5,-6 700,8"`.
- The `pressure` of a stroke is a string of two hexadecimal digits for each of its points, which `opacity` is multiplied by, `ff` for all of it. Empty if it was not painted with a pen. Apps from before there was pressure paint the whole stroke at its `opacity`.
- A repair with the `kind` `patch` has no use for `from` either. Its `points` are the middle and then the outline, evenly by angle from the direction of x, and its `radius` is how soft the edge is, in pixels. A repair with the `kind` `rectangle` is the same with straight sides: its `points` are 16 for each side in turn, evenly along it and starting with a corner, and there is no middle. Apps from before there were patches or rectangles refuse files with one.
- Repairs with the `kind` `spill` or `edge` are strokes like those of `drying`, over a spill or along its edge, and `from` stays `[0, 0]` as well. Apps from before there were spills or edges refuse files with one.
- A repair with the `kind` `moire` is a stroke as well, over false color, and `from` stays `[0, 0]`. It does nothing but in `color_digital` and `color_film`, and only the first offers it. Apps from before there was such a kind refuse files with one.
- The point curve is a list of `[x, y]`, `masks` a plain list, and names and paths are strings.
- A repair with the `kind` `drying` has no use for `from`, which stays `[0, 0]`. Apps from before there were kinds copy the film onto itself then, which changes nothing.
- The shape of a mask is an object with one field, which says what it is: `{ "linear": { … } }`, `radial`, `brush`, or `found`. The last holds what the search for fog and bands saw, as `box`, the part of the scan it covers, and `map`.
- `flat.light` is base64 with a layout and a version number of its own; see `Field.encode`. So is the `map` of a found mask; see `Map` in `src/pipeline/masks/found.zig`. Fog has version 1, and what Smart looks are for version 2, which is compressed, as it is much finer. Apps from before *Smart looks* can’t read a file with a mask of version 2, which *Turn into mask* makes, and keep it as `.fcm.bak`.
- What a model found has the `id` of that model as `model`, next to `box` and `map`. It is empty for fog and bands, which need none. What macOS found names that instead, see [Smart looks](#smart-looks).
- JSON has no infinity, so a focus distance of 0 stands for it.

What an edit depends on is stored in it, not looked up again: the lens coefficients, the measured light, and the fog that was found, not just the paths of the files they came from. The picture stays the same if those files change or go away. New settings should do likewise. `paper` is an exception: it holds only the path of the profile, as it is for looking and changes nothing in the picture.

### Smart looks

`smart` is an array of objects, one for each look. `look` says which one it is, and beside it are the settings of that look, so each can have what it needs:

```json
"smart": [
    { "look": "dramatic_sky", "amount": 0.6, "found": { "box": { … }, "map": "…", "model": "skyseg-1" } },
    { "look": "darker_background", "amount": 0.5, "fade": 0.4, "found": { … } }
]
```

| `look` | Settings |
|---|---|
| all | `amount`, from 0 to 1; `found`, where it is |
| `deeper_sky`, `dramatic_sky`, `warm_sky` | No others |
| `brighter_people`, `light_on_faces`, `smooth_skin`, `brighter_eyes`, `whiter_teeth`, `darker_eyebrows`, `defined_hair`, `darker_beard` | `who`, the people it is for |
| `darker_background` | `who`; `fade`, how much of its color goes, from 0 to 1. Its `found` are the people who stay as they are, and it is everywhere else |

- A setting that is missing is as in a look that was just added, so one can be given more settings later. An entry with an unknown `look` is left out, and so is a setting that look doesn't have.
- Each look is there at most once.
- `found` is as in a found mask. Its `model` is the `id` from `src/platform/weights.m` of the model that found the sky, or for people and faces the request of Vision with its revision and the version of macOS, such as `vision-people-1-macos-27.2.1`. Skin, eyes, teeth, eyebrows, and beards are from `vision-landmarks-3`, and hair from `vision-faces-3`. If a model of ours helped, its `id` follows after a `+`, as in `vision-landmarks-3-macos-27.2.1+mediapipe-multiclass-1`. For `light_on_faces` the map also has how much light each has room for.
- `who` is there only if more than one person was found, or for a feature of faces, if more than one face has it that can be seen. Its `people` have the place of their head in source pixels, as `x` and `y`, and `off` if the look isn't for them. `parts` is a map as large as the one in `found`, with the number of whose each place is: 1 for the first, and 0 for nobody. While somebody is off, `all` is the map for everyone, and `found` the one for those who are left, which is what is drawn.
- Without `found`, as after pasting, it is looked for when the picture is opened or exported.
- Looks for the same thing each have a copy of it. That takes some room, but each stays whole on its own.

For a day, before any release, `smart` was an object with `looks` (`deeper`, `dramatic`, `warm`) and one `sky` for all. That is still read.

## Reading and writing

- **Missing** settings get the default in the struct. **Unknown** ones are ignored.
- The file is refused as a whole if its format version is unknown, if a value has the wrong type or is a choice this app doesn't know, if a list is too long, or if `src_w` and `src_h` are not the size of the RAW.
- One exception: a `flat.light` that can't be decoded counts as none, and the rest of the file is used. A damaged `map` does refuse the file.
- A refused file is never overwritten. The picture opens with fresh settings, and on the first change the file is renamed to `.fcm.bak`, replacing an earlier one. A picture that isn't open can't be rated until then.
- A file is written to a temporary one first and then moved into place.
- Rating a picture from the browser changes `rating`, and rejecting it `rejected`, and leaves everything else in the file as it was, including unknown fields and the format version. Any other save writes the whole file anew from what the app knows.

The last point matters: **if an older app opens a newer file with a format version it knows, it ignores the new settings and loses them at the next save.** A higher format version prevents that, as the older app then refuses the file and keeps it as `.bak`. The price is that it doesn't show the edit at all.

## When to raise the format version

Raise it when an older app would *misread* the file. Don't when it would only *miss* something new.

| Change | Raise it? | What to do |
|---|---|---|
| New setting | No | Give it a default that leaves the picture as it was without the setting. |
| New choice in an enum, new shape of mask, longer list allowed | No | Nothing: older apps refuse files that use it, and read the others. |
| Setting removed | No | Nothing, if it had no effect. Otherwise convert it to what replaces it. Never use its name again. |
| Setting renamed or moved | Yes | Convert the old one. Better not to rename at all: the name in the file is seen by nobody. |
| Same name, other meaning, unit, scale, or type | Yes | Convert the old value. Or use a new name, and treat the old one as removed. |
| New layout of the file, or of `flat.light` or `map` | Yes | Read the old layouts as well. |
| Same settings, but the picture is calculated differently | No | Add a setting that says which way, see below. |

**Defaults.** The default in the struct means “what a file without this setting looked like”, and must never change afterwards. What new pictures should start with is something else, and belongs where they get their starting settings (`Document.open` and `src/document/edits/start.zig`). The lens profile is an example: off in the struct, on for new pictures. So is the flat field of a DNG that has its own. So is `medium`: `film` in the struct, but new pictures start as what suits the file (`first` in `src/document/modes.zig`).

**Better algorithms.** If an improvement would visibly change pictures that are already edited, keep the old way, and add an enum to the settings of that step with the old way as its default. New pictures start with the new one. The format version can't do this job: a file is written anew at every save, so the number says nothing about how the picture was meant to look. `source.demosaic` is such an enum: `linear` if it is missing, and `lmmse` for new pictures.

**The size of the RAW.** `src_w` and `src_h` come from LibRaw. If an update of LibRaw crops some camera's files differently, all sidecars for that camera are refused. Check this when updating it. For pictures more than 16384 pixels wide or high they are the size it was made smaller to, so raising that limit would have the same effect; see *Large pictures* in [development.md](development.md#how-some-of-it-works).

## How to raise it

The next format version is 3.

1. In `src/document/sidecar.zig`, write the new number in both layouts. Presets have a number of their own in `src/document/edits/presets.zig`; raise it too, since they hold an `Edit` as well.
2. Keep reading every earlier number. Files are only converted when they are saved, so there will always be old ones around.
3. Convert while reading, in `parse`, and in `read` in `src/document/edits/presets.zig`, so that the rest of the app only knows the current settings. The old value is no longer in `Edit`; read it from the JSON with a small struct of its own, as `Old` does. Convert only if the number in the file is lower than the new one, and one step at a time: 1 and 2 to 3, then 3 to 4.
4. A preset also lists which parts it sets. If a setting moved to another part, add that part to the list.
5. If all this makes thumbnails come out differently, raise `version` in `src/app/browser/thumbnail.zig`.
6. Add a test with an old file, written out as text rather than made with the current structs, and one that the next higher number is refused.
7. Edit a picture with the app before the change, export it with both, and compare: the exports should be identical.
8. Add a line to the history below.

## History

| Format version | What changed |
|---|---|
| 1 | The first one. |
| 2 | Several versions of a picture. Version 1 is still written when there is only one. |

One change was made without a new number. `vignette` used to be the light fall-off of the scanning lens, with `amount` and `midpoint`; that is now `lens.manual`, and `vignette` is an effect with `edges`, `midpoint`, `roundness`, and `feather`. `Old` recognises the old kind by its `amount`, so `vignette` must never get a field of that name. An app from before the change loses both kinds when it saves such a file. By the rules above this would have been version 3.
