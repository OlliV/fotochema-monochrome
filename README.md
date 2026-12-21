# Fotochema Monochrome

A photo editor for black-and-white negatives scanned with a camera. macOS, written in Zig.

![The editor with a scanned negative of a plaster head: file browser on the left, scopes and grading controls on the right](docs/screenshot.jpg)

## Running

Needs [mise](https://mise.jdx.dev) and the Xcode command line tools. LibRaw and libjxl are fetched and compiled by the build; the first one takes a couple of minutes.

```bash
mise install
mise run install
```

This puts *Fotochema Monochrome* in Applications. `mise run build` only builds it into `zig-out/`, `mise run run path/to/scan.3FR` starts it straight from the source, and `mise run test` runs the unit tests.

The app needs macOS 15 and is signed for the Mac that built it. To give it to others, build with `zig build -Doptimize=ReleaseFast -Dsign="Developer ID Application: …"` and have Apple notarise the result.

## How it works

**RAW to monochrome.** Silver film on a light panel has no colour, so red, green and blue photosites all measure the same density apart from a channel gain. *Every photosite* measures those gains from the scan (as a coarse grid, to absorb lens and panel colour cast) and uses each photosite directly: no demosaic, and no white balance to set. *Channel mix* does a normal demosaic with white balance and a mixer, for stained or tinted film.

**Flat field.** Evens out the light panel and the falloff of the lens with a picture of the light alone: the empty film holder, taken with the same lens, aperture, focus and distance as the scans, and bright but not overexposed. Choose it once, then *Copy* and *Paste* to the rest of the roll. The picture isn't just blurred and divided by, as that lets the dark holder bleed into the edges and leaves shadows of dust where they were. Instead, the slow changes are fitted for red, green and blue separately, only where there is light, and smaller shadows are kept where they stand out from the noise. So dust on the sensor or panel goes, and no grain is added. Clear film works too, but then its own dust is in the picture, so *Remove shadows of dust* starts switched off. Film with a picture on it is refused. The correction happens on the RAW data before anything else, replaces the vignetting part of a lens profile, and is saved with the edit (up to a few hundred kilobytes), so the picture of the light can be moved or deleted afterwards.

**Lens profiles.** Reads Adobe's `.lcp` files: the ones installed with Lightroom or Camera Raw, your own in `~/Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0`, and those in one extra folder (app menu › *Lens Profile Folder…*). The lens named in the RAW is matched automatically; any other is picked by hand. Correction is on from the start when a profile matches. Pictures that already have saved edits stay as they were saved. Vignetting and colour fringing are corrected on the photosites and distortion when drawing. The focus distance starts at the closest the profile was measured at, since negatives are copied close up. The computed values are stored with the edit, so it looks the same if the profile later disappears. Fisheye profiles, and those made for JPEGs, are left out.

**Two lenses.** A copied negative went through a lens twice, so there are two corrections, undone in reverse order. *Scanning lens* is the one above, centred on the sensor. *Taking lens* is for the one in the camera that exposed the film, centred on the film: turning it on looks for the exposed frame, by the opening of the holder and then the clear border if one shows. *Centre X* and *Y* move the centre by hand, in millimetres on the film, for a lens that was shifted or a frame that is partly covered; a cross and the outline of the frame show while you do. *Find Frame* looks again. Use a profile, with focal length and aperture from *Metadata…*, or *Distortion* and *Vignetting* by hand, as most lenses for film have no profile. The film format says how much of the lens was used, and is guessed from the shape of the frame. Vignetting is in stops of light in the camera, and takes into account that film recorded it at a lower contrast (0.6 for negatives, 1.5 for positives, whatever the real development was). It is off until you turn it on, and each scan gets its own centre when pasted or used in a preset.

**Vignette.** Burns in or lightens the edges of the finished picture, as under an enlarger. It follows the crop. *Edges* is the strength in stops at the corners, *Midpoint* how far out half of it is reached, *Roundness* goes from an oval with the proportions of the crop to a circle, and *Feather* sets how gradual it is. Uneven light in the scan itself is corrected with *Vignetting* in *Scanning lens*, by hand and with or without a profile; plus makes the edges lighter. Vignettes set before there were two kinds are found there, and look as they did.

**Tone.** The scan is converted to density above film base and inverted first. Every control after that works on the positive. The whole chain is one 1D curve (`src/tone.zig`), baked into a table that both the GPU viewer and the scopes read.

**Frame.** Orientation, straightening and crop are a single transform applied when drawing. Pixels are resampled at most once. *Crop to film* straightens the picture by the edges of the film holder, which may be out of focus, then finds the film inside it and trims it to the nearest of the listed ratios, or leaves the shape alone if none is close. The angle stays as it was if fewer than two edges of the holder can be seen. Like in an enlarger, this levels the carrier, not the horizon; *Straighten* does the rest.

**Perspective.** Corrects converging lines, from a camera that was tilted when the film was exposed or wasn't parallel to it when it was copied. It works like turning the camera, so proportions stay right. *Auto* straightens uprights but not all the way, *Level* only turns the picture, *Vertical* makes uprights parallel and *Full* does the same for horizontals. They go by the straight lines in the picture and leave it alone when there are too few. With *Guided* you draw along two to four lines that ought to be upright or level; `Delete` removes the last one. The result ends up in the sliders, to adjust by hand. If *Metadata…* has the focal length of the taking lens it is used; otherwise a normal lens is assumed. The crop shrinks as needed to leave no empty corners.

**Point curve.** A curve over the finished tones, after everything in *Grade*. Click to add a point, drag it out of the graph or double-click it to remove it. The scale is in paper zones, 0 to X with middle grey at V, and the status bar shows the zone under the pointer.

**Toning.** Tints the shadows and the highlights of the finished picture separately, with *Balance* setting where they meet. *Selenium*, *Sepia*, *Gold*, *Copper*, *Iron blue* and *Split* are starting points; click one again to remove it. Toning is the very last step and only adds colour: lightness, pure black and pure white stay as they were, so the histogram and waveform apply with or without it. Everything before it is greyscale.

**Presence and detail.** *Texture* brings out or softens fine structure, *Clarity* broader contrast within the picture, and *Dehaze* removes or adds a veil. *Sharpening* has a radius and a masking that spares even areas, and with them the grain. *Blur* softens, and with *Keep edges* smooths grain without losing contours. They work on density, and each is also available in masks, where it adds to the main setting.

**Saved edits.** Edits save automatically to a JSON sidecar next to the RAW (`B0002669.3FR.fcm`) and come back when you reopen it. The RAW is never written to. A sidecar that can't be read is kept as `.fcm.bak`. Undo history is not saved.

**File browser.** The panel on the left shows one folder: its subfolders, then its RAW files in number order. It follows whatever file you open, notices files being added, and returns to the last folder at the next launch. Thumbnails come from the preview inside the RAW, inverted and cropped, so their tones are approximate until you have opened the file. A red dot by a name means there are saved edits. Files that are only in the cloud are marked and not downloaded until you open them.

**Heal.** Click a speck, or paint along a hair or scratch, and it is replaced with film from nearby that has similar surroundings and no dust of its own. The copy keeps its own grain and only its density is shifted to fit. Click a repair to select it, then drag the dashed outline to copy from elsewhere, or press `N` to let the app try other film. With the outlines hidden, clicking always makes a new repair. *Find dust* (`A`) looks for specks, hairs, scratches and pinholes by itself and outlines them in red. Click one to leave it alone, move *Sensitivity* to see fewer or more, and press `Enter` to repair the rest in one undoable step. Long scratches along the film are followed from end to end, even where they are fainter than the grain. It compares every small mark with the grain and with what surrounds it, so leaves and grass are mostly left alone, but look through the outlines: a lone highlight looks just like dust. Broad faint shadows may be missed. Repairs are made on the light values before any grading and are saved as edits, so the scan is not touched.

**Masks.** Up to eight, each with its own exposure, contrast, lift, gamma, gain, shadows, highlights, texture, clarity, dehaze, sharpness and blur on top of the main grade. A mask is a *Gradient* (drag from full effect to none), a *Radial* (drag from the middle) or a *Brush*; gradients and radials can be painted on and erased from too. Every mask is graded from the scan rather than from the finished tones, so burning in a highlight brings back what the main grade clips. Where masks overlap, their effects add up. Masks stay on the subject when the picture is cropped, turned or straightened. Double-click a mask in the list to rename it. A selected mask shows in red until it has a grade, and whenever *Show in red* is on.

**Culling.** *Grid* shows the whole folder, *Loupe* one picture at a time. Both are drawn by the same code as *Edit*: the grid starts with the previews inside the RAWs and replaces them, a fraction of a second each, with renderings of the RAW with its edits. Ratings of 0 to 5 stars are kept in the sidecar. The stars above the thumbnails filter by rating, in every view. Select several pictures to rate, delete or export them together. Deleting always goes to the Trash: either the RAW with its sidecar, or only the sidecar, which holds the edits and the rating. Exporting several never replaces a file; a number is added to the name instead.

**Copy and paste.** *Copy…* lists every tool and its parts; tick what to take along. Red dots mark what was changed in the picture, and *Changed* ticks exactly those. The choice is remembered. *Paste* applies it to the open picture, or to everything selected in the grid. What belongs to one picture starts unticked: film base and range, orientation, straighten, crop, repairs and masks. Pasted repairs and masks replace the ones already there. A crop lands on the same part of the scan, and a lens profile is worked out again for the other picture's aperture. Ratings are never copied. `Cmd Z` in the grid takes back the last paste, leaving out pictures edited since. Pictures whose sidecar can't be read are skipped.

**Presets.** The *Presets* menu, above the tools and in the grid's toolbar, saves chosen parts of the current edit under a name and applies them to the open picture or to everything selected in the grid. Applying copies the settings, so later edits don't touch the preset, and changing or deleting a preset doesn't touch pictures. *Save as Default…* sets what every picture without saved edits starts with; nothing is written next to those until you edit them. *Reset Default to Factory Settings…* removes it again. Applying *Default* gives a picture that look back, but keeps its film base and range, frame and repairs. Presets are files in `~/Library/Application Support/Fotochema Monochrome/Presets`.

**Versions.** A picture can have several numbered versions, each a complete edit of its own with its own undo history. The *Version* menu switches between them, and starts a new one from the version in use or from a preset. One started from a preset begins with the default look and keeps the film base and range, frame and repairs. In the grid, `Cmd '` starts a new version of every selected picture, to which a preset can then be applied. The grid, pasting and exports use the version chosen last; thumbnails and exported files say which one if there are several. The rating belongs to the picture. All versions are in the sidecar. Versions of the app from before this feature can't read a sidecar with several.

**Before and after.** *Compare* (`Y`) divides the picture by a line you can drag: before editing on the left, after on the right. Both have the same frame, polarity, flat field and lens profile. Before has none of the rest: grade, toning, vignette, repairs and masks are off, and the film base and range are as first measured. It stays on while you edit or open other pictures, and is out of the way while cropping. While a tool is in use, drag the line by its knob.

**Metadata.** *Metadata…* (`Cmd Shift I`) opens a small window for what a scan can't know: camera, lens, film, ISO, exposure, date, GPS location, caption, creator and copyright. Exported files contain what is in this window and nothing about the camera that copied the negative. If the RAW is the original, *Copy from RAW* takes over what it says. *Copy from Taking lens* fills in the lens from the profile chosen there, with its maker and focal length if they are known; a zoom leaves the focal length to you. Lenses are suggested from the lens profiles, and everything typed before is suggested again, but any text will do. Nothing changes until *OK*, and *Cancel* (`Esc`) gives up all of it; until then the picture can be zoomed but not edited. Dates can be partial (`1998-10`), and locations can be pasted from a map as decimals or degrees. All of it belongs to the edit: it can be undone, copied, pasted and saved in presets. *Save as Default…* with only *Creator and copyright* ticked puts your copyright on every picture without saved edits. The export dialog has checkboxes to leave out the camera and caption, the location or the copyright.

The metadata is written as EXIF and XMP. EXIF has no field for the film, so it goes into `AnalogExif:Film`, as the AnalogExif program does it, and into the keywords, where Lightroom and others can search for it. Partial dates are only in XMP.

**Export.** 16-bit TIFF, 16-bit JPEG XL (lossy or lossless) and 8-bit JPEG, through the same steps as the viewer. *Size* sets the long or short edge, megapixels or percent, and never enlarges unless told to. *Sharpen for* a screen, matte or glossy paper comes last, at the final size, and is separate from the sharpening in the edit. The *Preset* menu in the dialog keeps all of these choices under a name, also for exporting several; they are files in the same folder as the other presets. Files are greyscale, with a single channel and the sRGB tone curve. Only a picture with toning becomes an RGB file, in sRGB; *Colour: Always greyscale* leaves the toning out instead. At full size, without straightening, perspective or distortion correction, pixels are copied without interpolation.

[docs/pipeline.md](docs/pipeline.md) has diagrams of the whole pipeline: what runs on the CPU, what on the GPU, and what each change makes it do again.

| Path | Contents |
|---|---|
| `src/raw/` | C wrapper around LibRaw |
| `src/mono.zig` | Bayer data to linear transmittance |
| `src/flat.zig`, `src/flat_file.zig` | Flat field: measuring the light, and evening it out |
| `src/lens/` | Lens profile parser, index and matching, corrections |
| `src/tone.zig` | Inversion and grading curve |
| `src/toning.zig` | Tints for shadows and highlights |
| `src/curve.zig` | Point curve and paper zones |
| `src/detail.zig` | Sharpening, blur, texture, clarity, dehaze |
| `src/heal.zig` | Dust and scratch repairs |
| `src/dust.zig` | Finding dust, hairs and scratches |
| `src/masks.zig` | Masks: shapes, brush strokes, and their tone curves |
| `src/geometry.zig` | Orientation, straighten, crop, perspective transform |
| `src/perspective.zig` | Finding the perspective from lines |
| `src/analysis.zig` | Histogram, waveform, auto levels, film detection |
| `src/sidecar.zig` | Saved edits |
| `src/browser/` | File browser, culling grid, folder listing, thumbnails |
| `src/export/` | Full-resolution rendering, resizing, output sharpening, export presets, ICC profile, JPEG XL, EXIF and XMP |
| `src/document.zig` | Open file, current edit, undo history |
| `src/app.zig`, `src/ui.zig` | Editor and its widgets |
| `src/settings.zig` | The tools and their parts: which settings belong together |
| `src/clipboard.zig`, `src/paste.zig` | Copy dialog, and changing several pictures at once |
| `src/metadata.zig`, `src/recent.zig` | Camera, film, location and copyright, and what was typed before |
| `src/presets.zig`, `src/start.zig` | Saved presets, and what pictures without edits start with |
| `src/keys.zig` | Every key, for tooltips, the status bar and the overview |
| `src/tips.zig` | What the tooltips in the side panel say |
| `src/panels.zig` | Order and state of the side panel sections |
| `src/platform/` | AppKit window, Metal drawing, fonts, menus |
| `assets/`, `tools/` | Icon, Info.plist, and the scripts that draw the icon and assemble the app |

## Keys

| Key | Action |
|---|---|
| `?` | All keys, starting with those for the tool in use |
| `G`, `E`, `D` | Grid, loupe, edit |
| `0` to `5` | Rate |
| `Space` (grid) | Look closer; `Esc` goes back |
| `Cmd A`, `Shift` or `Cmd` click, `Shift` arrows (grid) | Select several |
| `Delete` (grid, loupe), `Cmd Delete` | Move to Trash |
| `C` | Crop (`Enter` when done) |
| `H` | Heal dust and scratches (`Enter` when done) |
| `N`, `Delete` (repair selected) | Copy from other film, remove the repair |
| `A` (healing) | Find dust (`Enter` to repair it, `Esc` to drop it) |
| `O` (healing) | Show or hide the outlines of repairs |
| `M`, `Shift M`, `K` | New gradient, radial or brush mask |
| `O` | Show the selected mask in red |
| `,` `.` or `[` `]` | Smaller or larger brush |
| `Option` (painting) | Erase instead of paint, and the other way round |
| `Delete` (mask selected) | Remove the mask |
| `I` | Negative / positive |
| `B`, `W` | Pick film base, pick highlight |
| `Z`, `F` | Toggle 1:1, fit |
| `←` `→` `↑` `↓` | Open the neighbouring picture in the browser |
| `Cmd B` | Show or hide the file browser |
| `Cmd Shift O` | Choose a folder to browse |
| `Cmd F` | Only the picture, in full screen (`Esc` to return) |
| `Cmd C`, `Cmd V` | Copy settings, paste them |
| `Cmd '` | New version from the one in use, for all selected in the grid |
| `Cmd Shift N` | Save a preset |
| `Cmd Shift I` | Metadata |
| `Cmd E` | Export |
| `Y` | Before and after, side by side |
| `\` (hold) | Show the untouched scan |
| `Space` (hold) | Pan with any tool |

In the side panel, click a section’s heading to collapse it and drag the heading to move it. A red dot marks a collapsed section you have changed. Click the eye to see the picture without that tool, or hold it to do so for a moment. This is only for looking: exports, thumbnails and saved edits are not affected, and using a hidden tool or opening another picture brings it back. Hiding *Frame* keeps the picture the right way up. Each mask in the list has an eye of its own that works the same way. *View › Reset Panel Layout* restores the original arrangement.

Rest the pointer on a control or a section’s name in the side panel to read what it does, and which keys go with it. Press `?` for an overview of all keys.

On sliders, drag anywhere on the row, hold Shift for fine control, and double-click to reset.

## Adding a setting

Add the field to `Edit` (`src/document.zig`) or one of the structs in it, with a default so that older sidecars still load. It won't compile until a part in `src/settings.zig` claims it; that also takes care of the eye, the red dot, and copy and paste. Give its control a tooltip in `src/tips.zig`; the script step `tips:1` prints controls that have none. A new tool is a new `Section` there, with a function in `src/app.zig` that draws its controls. If it adds a step to the pipeline, or moves one between CPU and GPU, change [docs/pipeline.md](docs/pipeline.md) as well.

## Checking the interface without a window

```bash
"zig-out/Fotochema Monochrome.app/Contents/MacOS/fotochema-monochrome" --script open:scan.3FR click:1187,631 shot:out.png
```

Steps: `wait:ms` (rest, such as for a tooltip), `tips:1` (print controls without one), `frame:0` (find the exposed frame and print it), `axis:1` (keep it in sight), `info:lens=Planar` (fill in metadata), `infoshot:out.png` (its window), `infodone:ok` or `infodone:cancel`, `open`, `openflat:light.3FR` (use it as the flat field), `size:w,h,scale`, `click`, `double`, `drag:x0,y0,x1,y1`, `hold:…` (a drag without letting go), `release:ms` (let go after that long), `move`, `scroll:x,y,dx,dy`, `key`, `cmd`, `browse:folder`, `cache:folder` (for thumbnails), `presets:folder` (where presets are kept; none otherwise), `menu:command,value` (a choice from a popup menu), `trash:folder` (where deleted files go instead of the Trash; set it first), `exportall:folder[,preset]`, `exportsave:format,resize,size,name` (save an export preset), `exportshot:out.png[,preset]` (the export options), `settle:0` (wait for background work), `shot`, `save`, `lenses:[folder]` (find profiles), `lens:auto` or `lens:profile.lcp`, `panels:[layout]`, `export:out.jxl,90` (or `,lossless`, or the name of an export preset; after it metadata bits, resize, size, sharpening, strength and colour as numbers). Edits are only saved when `save:` is given.

## Licence

Copyright (C) 2026 Olli Vanhoja

GNU General Public License, version 3; see [LICENSE.txt](LICENSE.txt).

LibRaw is used under the LGPL 2.1, libjxl, Highway and skcms under BSD licences, and Brotli under the MIT licence.
