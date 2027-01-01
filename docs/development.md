# Development

The app is written in Zig, with a thin layer of Objective-C and Metal for the window and drawing. What it does is in the [user guide](guide.md). [pipeline.md](pipeline.md) has diagrams of the whole pipeline: what runs on the CPU, what on the GPU, and what each change makes it do again.

## Building

Needs [mise](https://mise.jdx.dev), which brings the right version of Zig, and the Xcode command line tools. LibRaw and libjxl are fetched and compiled by the build; the first one takes a couple of minutes.

| Command | Does |
|---|---|
| `mise run build` | Builds the app into `zig-out/` |
| `mise run run path/to/scan.3FR` | Starts it straight from the source |
| `mise run install` | Builds it and copies it to Applications |
| `mise run test` | Runs the unit tests |
| `mise run fmt` | Formats the Zig sources |

### With video output

Showing the picture on a Blackmagic UltraStudio or DeckLink device is optional, and only built in if you supply their SDK:

1. Download the *Desktop Video SDK* from [Blackmagic Design's support page](https://www.blackmagicdesign.com/support/) and unpack it. The app is developed with 16.6.
2. Put its folder at the top of the repository, beside `build.zig`, as `DeckLink_SDK`, so that there is a `DeckLink_SDK/Mac/include/DeckLinkAPI.h`. A symbolic link will do, which each git worktree needs for itself.
3. Build as usual. The build looks for that file each time, so there is nothing else to set.

Without it everything else is the same, and *Settings › Monitoring* is greyed out and says why. The SDK has a licence of its own: git ignores the folder, and it isn't to be committed. To run, the app also needs *Desktop Video*, their driver software; it loads that when it is there, and isn't linked against it.

### Signing

The app is signed for the Mac that built it. To give it to others, build with `zig build -Doptimize=ReleaseFast -Dsign="Developer ID Application: …"` and have Apple notarise the result. If it was built with the DeckLink SDK, `assets/DeckLink.entitlements` turns off library validation, as macOS would otherwise refuse to load Blackmagic's framework, which isn't signed by you.

## Where things are

| Path | Contents |
|---|---|
| `src/main.zig` | Start of the app, and the script mode below |
| `src/by_name.zig` | Pressing buttons and moving sliders by their names, for scripts and agents |
| `src/mcp/` | The app as an MCP server: the tools (`tools.zig`), without a window for coding agents (`headless.zig`), in the open window for assistants (`live.zig`, reached through `relay.zig`), changing an edit as JSON, and scratch copies |
| `src/raw/` | C wrapper around LibRaw, and a test that files can be decoded at the same time |
| `src/mono.zig` | Photosites to linear transmittance |
| `src/tools/` | The tools of the side panel: a file each, or a folder for the larger ones (`flat/`, `lens/`, `frame/`, `heal/`, `masks/`) |
| `src/tools/flat/flat.zig`, `src/tools/flat/flat_file.zig` | Flat field: measuring the light, and evening it out |
| `src/tools/lens/` | Lens profile parser, index, and matching, corrections |
| `src/tools/lens/bend.zig` | Finding the distortion of the taking lens from the picture |
| `src/tone.zig` | Inversion and grading curve |
| `src/tools/toning.zig` | Tints for shadows, midtones, and highlights |
| `src/fwg.zig`, `docs/fwg/` | Fotochema Wide Gamut, the space colour is worked out in, and its specification |
| `src/color_film.zig` | Colour negatives and slides: from the light of a scan to a finished picture in the wide space |
| `src/camera_profile.zig` | The process: matrices of cameras, tables from `.cube` files and Lightroom profiles, and what was found with colour charts |
| `src/white.zig` | White balance as kelvin and tint, by the colours of the camera |
| `src/color.zig` | The pipeline of the modes in colour, from the planes of the RAW to finished tones |
| `src/proof.zig` | Soft proofing: papers, and how they change each tone or colour |
| `src/hdr.zig` | Highlights brighter than white, on the screen and in JPEG files |
| `src/tools/vignette.zig` | Vignette of the finished picture |
| `src/strip.zig` | Test strip: which band a point is in, the light each band adds, and the paper grade of each |
| `src/tools/curve.zig` | Point curve and paper zones |
| `src/tools/detail.zig` | Sharpening, blur, texture, clarity, dehaze |
| `src/tools/heal/heal.zig` | Dust and scratch repairs |
| `src/tools/heal/drying.zig` | Taking away the lines and spots that drying leaves |
| `src/tools/heal/spill.zig` | Finding drops and smears of any shape under the brush, and evening out the density inside |
| `src/tools/heal/edge.zig` | Finding the edge of a large spill along a stroke, and taking its step away |
| `src/tools/heal/patch.zig` | Finding the edge of a round or rectangular patch, and evening out the density inside |
| `src/tools/chart.zig` | Finding the white balance and the matrix of a camera with a picture of a colour chart |
| `src/tools/mottle.zig` | Evening out mottle, for *Film defects* |
| `src/tools/heal/dust.zig` | Finding dust, hairs, and scratches |
| `src/tools/heal/residue.zig` | Finding drying marks |
| `src/tools/heal/stains.zig` | Finding spills and their edges |
| `src/tools/masks/masks.zig` | Masks: shapes, brush strokes, and their tone curves |
| `src/tools/masks/hues.zig` | Keeping masks to some hues and saturations |
| `src/tools/masks/fog.zig` | Fog and bands at the edges: finding them, and taking fog away |
| `src/tools/frame/geometry.zig` | Orientation, straighten, crop, perspective transform |
| `src/tools/frame/perspective.zig` | Finding the perspective from lines |
| `src/tools/frame/contours.zig` | Contours in the picture, for finding perspective and distortion |
| `src/analysis.zig` | Histogram, waveform, auto levels, film detection |
| `src/sidecar.zig` | Saved edits; see [sidecar.md](sidecar.md) |
| `src/browser/` | File browser, culling grid, folder listing, thumbnails, searching many folders (`library.zig`) |
| `src/export/` | Full-resolution rendering, resizing, output sharpening, export presets, where files go and their names (`naming.zig`), gain maps for HDR, ICC profile, JPEG XL, EXIF, and XMP |
| `src/document.zig` | Open file, current edit, undo history |
| `src/app.zig`, `src/ui.zig` | Editor and its widgets |
| `src/settings.zig` | The tools and their parts: which settings belong together |
| `src/modes.zig` | Film or digital, monochrome or colour: which tools each has, and what they are called |
| `src/edits/clipboard.zig`, `src/edits/paste.zig` | Copy dialog, and changing several pictures at once |
| `src/roll/roll.zig` | Measuring frames as one roll: film base and range, allowing for the exposure of each scan |
| `src/roll/development.zig` | Judging how a roll was exposed and developed, from the density of its deep shadows and its range, and the report in words |
| `src/print/sheet.zig`, `src/print/print.zig` | Contact sheets and single prints: where pictures go on the pages, and the Print page, which renders them on a worker thread and writes the PDF (`fc_write_pdf` in `src/platform/macos.m`) |
| `src/metadata.zig`, `src/recent.zig` | Camera, film, location, and copyright, and what was typed before |
| `src/cameras.zig` | Camera makers and their models, to suggest |
| `src/edits/presets.zig`, `src/edits/start.zig` | Saved presets, and what pictures without edits start with |
| `src/keys.zig` | Every key, for tooltips, the status bar, and the overview, and what the overview says about the color panel |
| `src/tips.zig` | What the tooltips in the side panel say |
| `src/panels.zig` | Order and state of the side panel sections |
| `src/color_panel.zig` | The DaVinci Resolve Micro Color Panel: finding it, its lights, and what is turned and pressed; see [color-panel.md](color-panel.md) |
| `src/dials.zig` | Which slider each knob, ring, and ball of the color panel changes, the limits of those sliders, and shaping masks with it |
| `src/bypass.zig` | Hiding tools and masks with the eye |
| `src/parallel.zig`, `src/simd.zig`, `src/files.zig`, `src/natural.zig`, `src/srgb.zig` | Splitting work over the cores, working on several pixels at once, safe writing of files, sorting by number, the sRGB curve |
| `src/platform/` | AppKit window, Metal drawing, fonts, menus; the metadata window in `fields.m`, its map in `map.m` (MapKit, the only thing in the app that uses the network), the Settings window in `settings.m`, setting up assistants in `assistant.m`, the video monitor in `monitoring.m` and `decklink.mm` (`decklink_none.m` without the SDK); `shaders.zig` checks what the shader shares with C and Zig |
| `src/preferences.zig` | Choices from the Settings window that the Zig side reads, such as `rollChoice()`, `filmRuns()`, `stripStart()`, `colorPanel()`, and `reversesBalls()`; `fc_app_preferences_changed` tells `src/main.zig` when one changes |
| `assets/`, `tools/` | Icon, Info.plist, and the scripts that draw the icon and assemble the app |
| `docs/guide.md`, `docs/images/` | The user guide, and its pictures; also the app's help, see below |
| `tools/help.zig`, `assets/help.css`, `assets/Help-Info.plist` | Turning the guide into the help book |

## How some of it works

**Monochrome.** For *Every photosite*, the gains of the channels are measured from the scan as a coarse grid, to absorb the colour cast of the lens and the panel. A monochrome sensor needs none of that: its photosites count as green and are used as they are. Files with red, green, and blue at every pixel, such as those of film scanners, are averaged into one plane in `src/raw/libraw_shim.cpp` and then count as monochrome. RAWs with any other pattern, such as X-Trans, are refused when loading. Whether a scanner made a file is guessed there from its software, maker, and model, but never for a file with colour filters. Scans are a sensor kind of their own, `scan`, for which the lens section is bound as well (`scan_bound`), and whose flat field and scanning lens aren't drawn. A new scan isn't mirrored, and starts with the polarity the scanner software recorded, if any: `General_NegativeMode` in SilverFast's XMP, or a padded `POSITIVE` or `NEGATIVE` in Nikon Scan's maker note, found by looking through the start of the file. `fc_raw_scanned` reads only that, for thumbnails. Parts of an edit that only mean something for one kind of sensor are listed as `sensor_bound` in `src/settings.zig`, and are never copied to the other.

**Modes.** `Edit.medium` says whether the picture is of film, and `src/modes.zig` what that means: which tools there are, what they are called, which repairs *Heal* offers, and a few traits such as whether there can be a negative. The table is known when compiling and has no defaults, so a new mode, tool, kind of repair, or trait doesn't compile until every mode says what it does with it. Ask `modes.of(medium)` for what a mode has, not for which one it is. The panel, the copy dialog, pasting, and tooltips go by it. A tool that is not there must not have an effect either: `Edit.optics`, `Edit.view`, and `Edit.flecks`, which the screen, exports, and thumbnails go through, see to that. Since the table is a constant, code that needs it can be compiled for each mode on its own, by an `inline else` over the medium outside its loops; so far nothing does, as the modes differ in what they do once per picture and not in the work on pixels.

The mode also picks where the edit starts: `Document.origin` is the untouched picture of the same kind, which resets, eyes, dots, and *before* all compare with, so use that rather than `initial`. `Document.setMedium` switches an edit over. Parts that mean something else in every mode are `medium_bound` in `src/settings.zig`, and are never copied between two.

**Flat field.** The picture of the light isn't just blurred and divided by, as that lets the dark holder bleed into the edges and leaves shadows of dust where they were. Instead, the slow changes are fitted for red, green, and blue separately, only where there is light, and smaller shadows are kept where they stand out from the noise. The correction happens on the RAW data before anything else.

**Lenses.** The lens named in a RAW is matched with the names in the profiles by `Library.match` in `src/tools/lens/library.zig`. Hasselblad's zooms add where they stood (`HC 50-110@50`), which is left out if the whole name isn't found. Vignetting and colour fringing are corrected on the photosites, distortion when drawing. Vignetting of the taking lens was recorded by film at another contrast than that of the light: 0.6 is assumed for negatives and 1.5 for positives, whatever the real development was.

**Finding distortion.** Straight things are straight in a picture from any side, so distortion is what leaves the long contours straight once it is undone. Contours are found in the 1/8 copy of the scan and pieces that continue each other are joined, as 1% of distortion bends a line of 100 pixels by only a few hundredths of one. For each distortion the slider can have, `src/tools/lens/bend.zig` undoes it with the same `Warp` as the picture is drawn with and measures how bowed each contour still is. The distortion most contours agree on wins, so round things are outvoted. It is only used if at least five agree and drawing the contours at random again gives nearly the same. For several pictures, `Paste.createBending` measures each on the worker thread and lets the contours of all vote together; whole pictures are then drawn at random, as the lines in one may share an error. On two rolls from lenses with a profile, that came within a percentage point of it. Bends that all lines share, such as those of a crowned road, can't be told from distortion.

**Tone.** The scan is converted to density above film base and inverted first. The whole chain after that is one 1D curve, baked into a table that both the GPU viewer and the scopes read.

**Colour.** The picture is grey until toning, which works in Fotochema Wide Gamut: linear light with very wide primaries, defined in [its specification](fwg/spec.html). `src/fwg.zig` derives its matrices while compiling, and is tested against `docs/fwg/fwg_reference.json`. `colour` in `src/tools/toning.zig` then brings each colour into sRGB for the toning table, always with the same light. Where there is more colour than fits, it takes away colour in Oklab, which keeps the hue. Where that would cost more than mixing with grey does, as in dark blue, it goes over to mixing with grey, which turns the hue a little. The gamut compressor of the specification isn't used, as it makes strong tints lighter. The compressor, FWG Log, and most of the other spaces are there and tested, but the app doesn't use them yet.

**The grade in colour.** `graded` in `src/color.zig` has a grade of its own for each channel. Lift, gamma, gain and contrast work in FWG Log, with black at 0 and the white of the paper at 1. Their formulas are those of Resolve 21.2.2, measured from the tables it exports, and a test holds them to that; 100 on our sliders, half of their range, is a lift of ±0.5, a gamma of ±1 and a gain of 0.8 to 1.2 there. Shadows, highlights, toe, shoulder and curve then go through `tone.shape`, which monochrome shares. Monochrome keeps its own `tone.grade`, on tones with the sRGB curve, so that old edits stay as they are. All of it ends up in the tables of `color.Curves`, so the shader knows nothing about it. After them `RollOff` eases what is above white back under it, still in FWG Log: `Finish.of` works out where the brightest white has gone, for all three colours together, and the curve brings exactly that to 1. Lift leaves white alone and brings black up to it instead, so it is eased itself, by `RollOff.ofLift`. It takes the place of the shoulder of `tone.zig`.

**Colour film.** `src/color_film.zig` is what `src/color.zig` uses for film. `Measured.of` finds the levels and the white balance in a small copy of the picture, the balance from what is nearly grey, starting from what negatives typically need, `Settings.of` has what a picture starts with, and `Development.of` makes a curve for each channel out of them, for `apply` to use on each pixel. It takes linear light in the wide space, so the matrix of the camera has to come first. It works on each channel of that alone, with the curve of sRGB, and gives back linear light in the wide space, already tone-mapped: 1 is the white of the output. It has no version for several pixels at once, and the shader has none of it. Where the film is depends on its kind: `analysis.measureFilm` takes what is very dense at the edge for the holder, which in a slide would be the shadows, so `analysis.slideFrame` looks for a picture enclosed by a mount instead. Monochrome does the same for the white point of positives if `analysis.Window.find` sees a mount, and is otherwise as it was. Neither has a part in digital colour, where *Auto* only looks for the brightest part of the crop.

**Camera colours.** What the app calls the process is `camera_profile` in the code. For digital pictures `matrixFor` gives the matrix from the camera, with white balance, to the wide space. `embedded` goes by the matrices in a DNG, blended for the light if there are two: `ForwardMatrix` if it has them, or else `ColorMatrix`, with the white of the light adapted to D50. MOS files of Leaf have a matrix as well, which is used like a `ForwardMatrix` (`leaf_colors`). Without any it takes the matrix LibRaw has for the camera. `own_colors` in the LibRaw wrapper picks those of a DNG, and Temp and Tint go by the same ones. The Leaf Aptus-II 5 is an exception, in `src/white.zig`: Adobe's matrices for it are far off, so its Temp and Tint go by a matrix set by a colour chart, and as it writes the same white balance into every file, `startOf` starts pictures in daylight. `Measured` blends matrices made for one camera by 1/T, with the kelvin of the white balance. To add a camera, add its matrices and a line in `measuredFor`. A `Table` comes after the white point, in the space and curve it was made for, and only sees what is between black and white; the rest is added back. `Library` keeps the files, and a table once read stays in memory, so `Key` can tell tables apart by address. The shader does the same in `color_look`, from what `Table.forShader` writes; the test of the shader in `src/color.zig` has a table as well. Colour film still goes by the matrix of LibRaw, in `toWide` of `src/color.zig`.

**Modes in colour.** They have a pipeline of their own, so that monochrome stays as it is. What they share with it is compiled for one or three channels, or works on one plane at a time: `Source.renderTo` in `src/mono.zig` takes the number of channels as a `comptime` argument, and light falloff, `reframe`, resizing and sharpening run once for each plane. `Document.colors` keeps the scan that comes of it, in the colours of the camera, and the GPU gets that. `Finish` in `src/color.zig` makes finished tones of it: a matrix into the wide space, the table of the process if there is one, a table for each channel with film, exposure, grade and curve in it (`Curves`), saturation and colour boost (`Chroma`, whose matrices the shader gets with the rest), and fitting that into what the picture is wanted in, a `fwg.Gamut`. The shader does it for the screen in `color_finished`, by the same tables, and `Finish.run` for exports, prints, thumbnails and scopes. So moving a slider of the grade only makes new tables. While the white balance is dragged the scan is only scaled, and made again once it is let go. In a test strip each band has tables of its own, for exposure as well. Repairs are made in `Document.pixels` and in the three planes (`heal.InColors`): what looks for dust, for the outline of a patch, or for film to copy only sees the monochrome picture, and `heal.applyColors` then makes the repair in each plane, matched to what surrounds it there. Drying marks, spills and edges find their outline each time they are made, which in three planes might leave coloured edges, so the green plane decides and the others are changed by as many stops. They aren't offered in colour yet, but may come from an edit in monochrome. `Document.pixels` stay monochrome, for what looks for the film or for lines. The rest of the app sees a colour picture as `color.plain`, an edit whose tone changes nothing, with `Document.seen`, how light the finished colours are. A tool that is to work in colour has to be let in in `src/modes.zig` and added to `Finish`, with what it depends on in `Key`, and to the shader if the tables can't have it.

**Layers of single pixels.** Sharpening and blur read layers as large as the scan, in `src/tools/detail.zig`. For exports `Layers.update` and `InColors.update` make them on the CPU. For the screen the GPU makes them itself, from the picture it already has (`fc_make_layer`, by `detail.recipe`), as that is much quicker: nothing is uploaded, and nothing waits for it, as what is drawn comes after it in the queue. So the app asks `update` only for the quarter-size layer, which comes from the CPU. A test in `src/tools/detail.zig` compares both.

**Presence and detail in colour.** They change the scan before `Finish` gets it: `applyDetail` in `src/color.zig` for exports, and `color_detail` in the shader. Their layers are `detail.InColors`. Texture, clarity and sharpening go by how light the scan is, and change all three channels by as many stops. Blur has a layer for each channel. No channel counts as more than where the first of them is full (`fullAt`), or a blur would spread a coloured glow around blown highlights. Haze is taken out of each channel in tones, from black to white in that channel (`Finish.tones`), so that it is grey for film with an orange mask as well. How much there is goes by the darkest of the three channels nearby, or a blue sky would pass for haze. That layer is made again when the film or the white point changes. In exports the masks are drawn before the scan is changed. `Document.colors.stamp` says when the layers are out of date. Scopes and thumbnails have small layers of their own, made by `Document.drawColors`, without sharpening and blur. The test of the shader in `src/color.zig` covers all of it but the layers.

**Speed in colour.** The GPU draws the picture itself, but on each step of a slider the CPU also finishes the small copy for the scopes. That runs eight pixels at a time, `Tables.pixels` in `src/color.zig`, as exports do; it must do what `Tables.pixel` does for one, which a test checks. The tables it goes by are kept in `Document.colors.curves` for the GPU, so that they are made once. The small layers are only made again with the scan, or for haze with its tones. Thumbnails wait until a slider or a knob is let go.

**Masks in colour.** `Finish.masked` in `src/color.zig` is the finish with what one mask adds to the grade, and `Curves.bakeOne` makes its tables. The tables of the picture hold light, and those of masks tones: what masks do adds up in tones, as in monochrome, because small errors in dark light would grow otherwise. *Saturation* and *Color boost* add up by coverage before they are applied. `Raster` is the one of monochrome, and so are the tones that masks go by: they come from `Document.pixels`, also in exports. `Document.colors` has a small raster of its own for the scopes and thumbnails. `color.plain` leaves masks out, as finished tones have them already.

**Proofing.** Each tone has one colour once it is toned, so the whole effect of a paper is a table like that of toning, and takes its place in the shader. ColorSync converts the 256 colours to the profile and back with the paper as white; the white of the paper comes from the `wtpt` tag afterwards. Black point compensation is done in `src/proof.zig`, since ColorSync's own gets white wrong on the way back to the screen. The warnings are just red entries in the table.

**Proofing in colour.** There each colour changes, so `proof.InColors` is a table with three sides, 33 colours along each, from finished colours to those in print. There is one for each `fwg.Gamut`, as the window and a video monitor may be finished in different ones; `tone_range[3]` of `FcColorFinish` says which to read. `on_paper` in the shader must match `InColors.apply`, which a test checks. The fourth value of each entry is above 0 where the paper falls short: closer than 1 to its black in CIE Lab, or, for a profile, more than 4 off by CIE94 when converted with the relative intent, whichever is chosen for the picture. The shader marks those, so *Warnings* needs no new table.

**HDR.** An optional last step, on the screen and in JPEG exports. The finished picture stays as it is, and the shader (`brightened`) multiplies its light afterwards. `src/hdr.zig` finds the light that gets the tone *Start* in the main tone table; from there on, each 0.18 of density is a stop, that of the scene at a film gamma of 0.6. The density comes from `Guide`, as for masks for some tones, so that grain isn't amplified, plus what detail and fog changed; `brightened` fades out by the finished tone of the pixel itself, which keeps twigs before a sky from getting halos. *Dim shadows* goes by the finished tone alone, and only where there is room for HDR, too. The limit is *Above white* or the room that `NSScreen` says there is, whichever is less, with a soft shoulder. Only the first is saved. The room changes with the brightness of the screen and grows slowly after HDR is turned on, so the view asks for it ten times a second while it is on. Anything but the window has no room, so copies and screenshots show the usual tones; in script runs, `dim:2` gives them room and makes them that much darker.

JPEG exports have the full *Above white*. The brightening goes into the file as a gain map, which `src/export/gain.zig` describes as ISO 21496-1 and as the older XMP of Adobe and Android. macOS reads the first. It ignores the map if the picture is greyscale, or if the segments about it come after the tables of the JPEG, so such files are RGB. JPEG XL files can have a gain map too, in a `jhgm` box (`jxl_hdr` is `map`), but macOS 27 doesn't read it. With `only`, the file is the HDR picture itself, as RGB with the PQ curve and white at 203 nits. macOS darkens that where there is no HDR, so neither is the default.

The standards behind it, all in `src/export/gain.zig` but for the box:

| What | Standard | Used in |
|---|---|---|
| Gain map, one channel, over the sRGB picture | ISO 21496-1:2025 | JPEG (APP2 segments), JPEG XL (`jhgm` box, written in `src/export/jxl_shim.cpp`) |
| The same map in XMP (`hdrgm`), and where it is in the file | Ultra HDR 1.1 by Google, from Adobe's gain map specification | JPEG |
| Where the second picture is in the file | CIPA DC-007, Multi-Picture Format | JPEG |
| PQ curve | SMPTE ST 2084 | JPEG XL in HDR only |
| White at 203 nits | ITU-R BT.2408 | JPEG XL in HDR only |

The colours are those of sRGB (BT.709) throughout, as toning fits them into it. HLG isn't used. Only pictures in colour can be in Display P3 instead, which JPEG XL has as an enumerated colour space and the others as the profile in `src/export/icc.zig`; they have no HDR.

**What pictures in colour are finished in.** `Finish.gamut` is sRGB unless something else is asked for: `Options.gamut` for exports, and the setting `screenColors` for the window, in `App.screen_colors`. Thumbnails, scopes, and prints stay in sRGB. The window always has the colour space sRGB, for the interface and monochrome. In Display P3 the shader finishes in that, like the CPU, and only then turns it into sRGB, where the colours sRGB lacks are below 0 or above 1. The layer then has the extended colour space (`fc_show_wide_color`), which keeps those, and macOS converts them for the screen. Screenshots, *Copy Preview* included, are saved in Display P3 then.

**Searching.** `src/browser/library.zig` walks the folders of the setting `library` on a thread and notes each RAW with a sidecar that has edits, a rating, or the reject mark, with the words it can be found by. The index is only a cache, `library.json` beside the thumbnails: a sidecar is read again if its size or time of change differs. Those only in the cloud are read in a second pass. If other things are to be searched, change `wordsOf` and raise `format`. What was found is a `Listing` with `found` set, whose items have their whole path as the name, since files in different folders may be called the same. So look a picture up with `Browser.indexOf`, not by the name of its file.

**Full screen.** The picture has a window of its own, `PictureWindow` in `src/platform/macos.m`, and never uses the full screen of macOS, which ignores requests while it is animating. Over the program (`App.solo`) it takes its place: the program's view isn't drawn meanwhile. On another screen (`App.second`) both are drawn, each with its own `App.Surface` of size, zoom, and position. `App.enter` changes to one of them for an event, a command, or a redraw, and `App.leave` changes back; what is under the pointer is carried over by its place in the picture. A redraw of the window that the pointer isn't in is `passive`: nothing held can act there.

**Video output.** `src/platform/monitoring.m` holds what is chosen under *Settings › Monitoring* against what the device can do and starts or stops it; `src/platform/decklink.mm` is all that knows the DeckLink SDK. After each redraw of the window, `sendVideo` in `src/platform/macos.m` draws the whole picture again at the size of the video, with the uniforms of `App.videoPicture`, unless nothing in it changed. A compute shader (`video_yuv`, `video_rgb`) then turns the values into what the monitor expects and packs them as v210 or r210: the chosen gamma in Rec. 709, or PQ in Rec. 2020 with white at 203 nits. In monochrome it gets tones in sRGB. Pictures in colour have a finish of their own for each range, whatever the window shows (`Output` in `src/color.zig`): in Rec. 709, or, for HDR, in P3, about what such monitors can show. They come as light with the primaries of the monitor (`FcVideo.light`), so only the curve of the monitor is left to apply. With the gamma of sRGB they come as tones, which are sent as they are. One frame is on its way at a time; showing one waits for the device, so that happens on a queue of its own. For HDR, `fc_hdr_room` gives the room of the monitor, its peak brightness over 203 nits, rather than that of the screen. The device is only used in a window, never in script runs. The step `video:` below writes a frame to a file instead.

**Color panel.** `src/color_panel.zig` looks for panels once *Settings › Panels* has been opened or the panel is turned on there, and talks to one on a thread of its own, since an answer over Bluetooth can take a while. The main thread leaves what it wants in one atomic and reads the state from another. Every 20 seconds the lights are set again, and a panel that another program had is tried again. `fc_app_quit` waits up to a second for the lights to go out. Script runs may look for a panel, for `settingsshot`, but never use it. What is turned and pressed goes the other way through a queue, and `fc_wake` has the main thread take it out. `App.panelEvent` drops it unless the window is in front and free (`fc_window_listens`). `src/dials.zig` holds which slider each knob belongs to, and the limits for both. A turn is one step to undo: `App.panel_turn` holds `commit` back until the control has rested for half a second or something else is done.

**Masks for some tones.** Where a mask applies is drawn on the CPU as one map, `Raster` in `src/tools/masks/masks.zig`, and its limit to some tones is worked into that. So the shader, scopes, thumbnails, and exports need to know nothing about it. The tones are read from a copy of the scan at 1/4 size, smoothed except along contours (`Guide` in `src/tools/detail.zig`). Going by single pixels would grade each grain on its own and change the contrast of the grain. They are counted before grading, from the film base and range alone.

**Masks for some colours.** These are worked into the same map. `hues.Guide` has Oklab's a and b over its l, from `Finish.ungraded`: film developed, but nothing graded. It is made from an average of the scan in colour and smoothed as the tones are. What it depends on is `color.Origin`; add to that whatever `ungraded` starts to use. The app and exports make it at 1/4 size, `Document.colors` from its small copy. In monochrome there is none, and such masks cover nothing.

**Geometry.** Orientation, straightening, and crop are a single transform applied when drawing. Pixels are resampled at most once.

**Repairs.** They are made on the light values, before any grading.

**Drying marks.** The line adds a few hundredths of a stop, against grain several times that, so it only shows over a long stretch. The film under the brush is laid out straight, the line is the path through it that stands out most from both sides, and what it adds is a robust average along that path. It is worked out anew from the stroke each time, on the CPU for the screen and exports alike; only the stroke is saved. A click, or a stroke too short to follow a line in, looks for a round spot instead and averages in rings around its middle.

They are found by averaging along short stretches in 24 directions, and over squares for spots, and comparing with how much that varies nearby. What sets marks apart from the picture is that everything around them is only grain, so both the area and the film right beside a mark are checked for more than that. Every candidate has to pass the same test as a stroke by hand, so what is outlined can be repaired.

**Spills.** A splash changes the density by a tenth or two of a stop, by nearly the same all around its outline, which is what tells it from clouds. `src/tools/heal/spill.zig` first tries for one spill that fills the brush: the closed line between the middle of the brush and its edge along which one step shows best, as a minimum cut. It may cross clouds of more contrast. If none is clear enough, it goes through every connected area that is thinner than its surroundings, at all levels, as a component tree. A pair of neighbouring cells counts for exactly the areas between their levels, so adding it at one and subtracting it at the other gives the sums along the outlines of all areas in one go. That is done for three sizes of cells and up to three times each, as spills overlap, but only for thinner or only for denser ones, or bright clouds would go with dark drops. An area that reaches the edge of the brush is left alone, as it would be cut off there. The step is measured along the outline and carried on smoothly across the inside. In a narrow band along the outline the film is made to run smoothly from one side to the other, apart from its grain. Only the stroke is saved. A stroke over a whole sky takes about a second each time the repairs are made again.

**Edges of spills.** What a wave of chemistry changed may be as large as the picture, so it has no inside to even out, but only its edge shows. `src/tools/heal/edge.zig` lays the film along the stroke out straight, with the code for drying marks, and looks for the path with the clearest step across it. The same step has to show nearly everywhere along it, which it doesn't along strokes at random. What is taken away jumps by the step at the edge, just as softly as the edge itself, and is smooth everywhere else: at each place it is the step times the angle at which the edge is seen from there, as a share of a full turn. Around a closed edge that is the whole step inside and nothing outside. It fades out over half the length of the stroke, at most 1200 pixels, so such a repair changes, and keeps a copy of, much more of the scan than the brush covers.

**Finding spills.** The search runs in the background (`Finding` in `src/app.zig`). `Progress` in `src/progress.zig` tells how far it has got and stops it; loops over many pieces have to ask it before each one, as the app waits for the search to end. `after` in `src/tools/heal/stains.zig` holds how long the stages take, for the progress line only. `src/tools/heal/stains.zig` runs the search for drops in overlapping parts of the whole scan with looser limits, then tries each that isn't tiny as if it had been painted over alone. Only thinner film is reported: small clouds are denser, have as even an outline as any drop, and would be flattened by the hundred. What counts against one is how much neighbouring pixels differ right around it, compared with the calmest parts of the scan, as foliage and houses are full of small areas with an outline. It begins with runs down the film (`runs`), if the longer drops agree on a direction and there are clearly more thinner ones than denser ones, which tells them from streaks of cloud. From each piece of a run a narrow stroke is grown along it for as long as `spill.judge` finds it about as clear. This has to come first: repaired in pieces, or evened out as part of something larger, a run leaves traces too faint to be found again. Then it looks for large splashes, which may cross clouds and so aren't an area of their own at any level. `spill.Wide` finds the closed outline that costs least around places all over the calm parts of the scan, with costs weighed by distance from the place, as otherwise the shortest outline would always win. Nearly all the time goes into the minimum cut (`Cut.find`), which follows one path after another, so it gains nothing from the GPU, and testing all neighbours at once with SIMD made it slower. `judge` in `spill.zig` and `edge.zig` stays in the calling thread, as many run side by side. Two halves of one are joined if they are about as clear in one piece, since repairing them one by one leaves a seam. Gaps between clouds look the same, so a place counts for less the more denser areas there are around it. Thin cloud leaves areas as faint as the faintest drops, and their outlines are as sharp, so those only count near deeper drops (`company`). For edges it repairs the clear drops in a copy first, as those have edges too, and shares the joining of places into lines with the search for drying marks. `edge.zig` judges what was joined. It only reports edges that are clearly sharp (`Judged.sharp`), though a stroke by hand may be along a softer one. All are listed in the order they are repaired in: splashes, large drops, small drops, edges.

**Patches.** A round patch adds or takes about a tenth of a stop, under a picture with ten times that contrast. The film around the drawn circle is laid out by angle and distance. How the lines of the picture lean there comes from how the changes along the edge and across it go together; the edge of the patch itself changes nothing along it, so it doesn't count. Inside and outside are then compared along those lines, so that stripes cancel out. Where lines run along the edge they can't, so those places have little weight. The outline is the oval along which one step explains the most of the differences, in absolute values, so that single large ones matter little; it may then move by a few pixels. The outline and the softness of its edge are saved, but the step, a level, and a few waves around the edge that fade towards the middle, is measured anew each time, so it follows changes to the flat field. Marks along the edge itself come last (`Rim`): lines of the picture are followed both ways out of a narrow band around the outline, and what differs there from the film at their ends is taken away, smoothed so that grain stays. Anything that differs by much more than the step is taken for part of the picture.

Rectangles go through the same steps, with the film laid out along each side (`Sides`) instead of around the middle. Pictures are full of straight lines, though seldom of arcs, so a side is easily mistaken for one: a jump many times the step counts for nothing (`likely`), the search goes no further than ten points on the screen from what was drawn, and a side that can't be told from the picture stays where it was drawn (`settle`).

**Mottle.** Flecks from backing paper change the density by up to a fifth of a stop over 15 to 50 pixels and leave the picture and grain in it, so `src/tools/mottle.zig` takes away density only. It works on a copy of the scan at about 2000 cells across, slightly blurred. Each cell is compared with the average of the film along a line through it, in twelve directions, and the smallest difference counts: a fleck is darker than its surroundings in every direction, but a line or an edge isn't darker than itself further along. Film of quite another density is left out of the averages, so that flecks beside an edge are found too. How different that is goes by how uneven the calmest quarter of the scan is, so there is nothing to set but the amount. Four passes are made, as dense flecks hide each other. Small, soft, and faint dark spots of the picture itself look the same and get lighter as well. Only the amount is saved; `Document` keeps the mottle it found and the light from before, so changing the amount doesn't search again. While the slider is dragged the pixels stay as they are, and the shader adds what is missing from the mottle in a small texture (`App.dragsMottle`, `mottle` in `FcImageView`). On release they are done properly, with all repairs, layers, and scopes. Until then a repaired spot can look slightly different, as its pixels were copied before the change.

**Rolls.** Transmittance is relative to what the sensor holds, so a scan exposed a stop longer measures the same film a stop clearer. Each frame is first brought to one exposure by its shutter speed, ISO, and aperture, and the base and range of the roll go back to each at its own. The base is the clearest film, apart from frames much clearer than most (light past the film) and frames clipped on the sensor; the range is the median. Measuring is a first pass of `Paste`, so writing, Stop, and undo are those of pasting.

**Exposure and development.** *Judge Exposure and Development…* measures each frame as `Paste` does for a roll, but changes nothing and ends with `fc_inform`, which prints the report in script runs. The film base is the clearest film on the whole scan, combined over the frames by `roll.combine`, so that frames cropped to the picture are measured against the real base; the deep shadows and bright highlights are the clearest and densest hundredth inside the crop. Development is judged only by frames whose shadows had enough exposure, as the toe of the film compresses the range of the others. The thresholds are constants at the top of `src/roll/development.zig`.

**Fog and bands.** Light that leaked in added *exposure*, so it is taken away from the exposure the film saw, assuming a contrast of 0.6. Uneven chemistry changed the *density* by the same amount in every tone, which is what a mask's exposure does. The search looks for a smooth surface of fog and a profile along each edge that together leave the picture with the fewest gradients. A band has to show up along nearly the whole edge, and fog has to be strongest at an edge and account for much of what the darkest tones nearby are, or it is taken for part of the picture.

**Grid and loupe.** Both are drawn by the same code as the editor. Rendering a RAW with its edits takes a fraction of a second each.

**Printing.** Contact sheets and single prints are the same machinery: a single print is a page with one box, placed by `Pages.picture`. Each picture is rendered by `export.render`, made the size of its box at 300 pixels per inch, and sharpened for the paper; the screen shows a copy of that, through the thumbnail atlas, so it can't differ from the PDF. *Straight* is `settings.proof`: `before` plus the conversion and the film base and range. Renderings are kept for as long as the app runs, by path, saved edits, and look, and only those that changed or are too small for the boxes are made again. The worker only adds to `Print.cache`, so its indices stay valid; frames are dropped only between jobs. The PDF has the pixels tagged with the same profiles as exported files, and leaves colour management to the printing system.

**Metadata.** The metadata is written as EXIF and XMP. EXIF has no field for the film, so it goes into `AnalogExif:Film`, as the AnalogExif program does it, and into the keywords, where Lightroom and others can search for it. The frame, developer, and development are in its `ExposureNumber`, `Developer`, and `DevelopProcess`; its `DevelopTime` isn't used, as ours is any text. Partial dates are only in XMP.

For pictures selected in the grid the window works on what they have in common (`Common` in `src/metadata.zig`), and only the fields that were filled in (`Filled`) go into the `Change` that `Paste` makes. For a picture with saved edits only the sidecar is read and written (`Paste.withoutRaw`), as decoding the RAW takes most of the time. Thumbnails are filed under `Summary.look`, which leaves out the metadata, so that they aren't drawn again for a change that doesn't show.

## Matching a colour chart

`src/tools/chart.zig` reads the middle of each patch from the scan, before exposure and grade. The grey patches give the white balance. Then it looks for the matrix to the wide space that brings all patches nearest to their published colours, with rows that add up to 1, so greys stay grey. Lightness counts for half, because a chart is hardly ever lit evenly. It tries each chart it knows each way up, and keeps the best. To add a chart with 24 patches, add its colours to `charts`.

The result is a `.fcchart` file in the folder for processes: JSON with the camera, the white balance, and the matrix. `matrixFor` uses that matrix in place of the camera's own.

The colours of a SpyderCheckr's greys are a little warm as published. They are taken as neutral, since that is what people expect of them.

## Measuring light: ideas

The notes come from comparing the app with [Open Light Master](https://github.com/OlliV/open-light-master) at `f0f525e`, an app for a light meter. It is under GPL 3 as well, so code can be shared, but its tint table and its spline are under the MIT licence, whose notices have to stay.

**What agrees.** *Tint* has the same scale and sign in both: 3000 to the unit of the CIE 1960 chart, plus for a greener light. `src/white.zig` uses Krystek's formula, and `lib/tint.ts` there the table that Adobe and GoPro use. From 2000 to 10,000 K they differ by up to 0.5 in tint and about 0.5% in kelvin, so that table would do for an independent test of ours.

**What could be better with a meter or its data**, the most useful first:

- **More lights for the Leaf Aptus-II 5.** Its *Temp* and *Tint* rest on one flash, which was taken to be 5800 K without a tint, not measured. A grey card under a steady lamp that is metered, best a warm one, would give a second matrix to blend with. The meter app has no mode for flash.
- **The light panel.** `Filters.needed` in `src/color_film.zig` gets the white of the scan against a panel of 5000 K without a tint (`againstPanel` in `src/white.zig`). For one of 6500 K the filters that colour film starts with are off by about 3 magenta and 11 yellow. Only the numbers on the dials are, not the picture. A setting for the kelvin and tint of the panel would do.

**To keep in mind**

- Daylight isn't at tint 0, but at about +10 between 5000 and 6500 K. `startOf` starts the Aptus at 5500 K and 0. If the flash it was set by is near +10 too, the two errors about cancel out, so don't change one without the other, nor before a light was measured.
- Equal steps in mired, a million divided by kelvin, look about equal. *Temp* moves in kelvin.
- That meter has six colour channels, and its spectra are drawn through those. They can't be trusted for lights of narrow bands, such as RGB panels.

## Adding a setting

Add the field to `Edit` (`src/document.zig`) or one of the structs in it, with a default so that older sidecars still load. It won't compile until a part in `src/settings.zig` claims it; that also takes care of the eye, the reset button, the red dot, and copy and paste. Give its control a tooltip in `src/tips.zig`; the script step `tips:1` prints controls that have none. A new tool is a new `Section` there, which every mode in `src/modes.zig` has to say something about, with a function in `src/app.zig` that draws its controls; what it does to the picture goes in `src/tools/`. See also what has to stay in sync, below.

## What has to stay in sync

The compiler and the tests catch a forgotten part in `src/settings.zig`, a key in `src/keys.zig` that is missing from the overview, and most of the structs and numbers shared with the shader (below). Nothing catches the rest.

**The GPU and the CPU.** The viewer calculates on the GPU; exports, thumbnails, the scopes, and the tone under the pointer do the same on the CPU. If one side is changed alone, the export no longer looks like the screen.

| Step | In `src/platform/shaders.metal` | On the CPU |
|---|---|---|
| Distortion of both lenses | `undistort` | `Warp` in `src/tools/frame/geometry.zig` |
| Sharpening, blur, texture, clarity, dehaze | `detail` | `apply` in `src/tools/detail.zig` |
| The same in colour | `color_detail` | `InColors.applyTo` in `src/tools/detail.zig` |
| The layers for them (checked) | `layer_across`, `layer_down`, `layer_reduce`, `layer_box`, `layer_enlarge` | `compare`, `reduce`, and `soften` in `src/tools/detail.zig` |
| Taking away fog | `unfogged` | `clear` in `src/tools/masks/fog.zig` |
| Tone table: its range and size (checked) | `lut_min`, `lut_max`, `lut_size` | `Lut` in `src/tone.zig` |
| Tone with masks | `tone`, and the sums in `image_fragment` | `Curves.eval` in `src/tools/masks/masks.zig` |
| Finished colours, in the modes in colour (checked: a test runs the shader) | `color_finished` | `Finish.pixel` and its tables in `src/color.zig`, `Compressor` in `src/fwg.zig` |
| Vignette | `vignette`, in `image_fragment` and `color_fragment` | `Field.apply` in `src/tools/vignette.zig` |
| Bands of the test strip | `strip_band`, and the lines with `v.strip` in `image_fragment` | `Strip.band` and `shift` in `src/strip.zig`, used by the status bar through `Curves.evalBand`, after detail and fog. For paper grades each band has its own tables, made in `App.uploadCurves` |
| Toning | `toned` | `Table` in `src/tools/toning.zig` |
| Paper, in colour (checked) | `on_paper` | `InColors.apply` in `src/proof.zig`, for the status bar |
| HDR | `brightened`, and the lines with `hdr` in `image_fragment` | `rise` and `change` in `src/hdr.zig`, used by `Shine` and `Brighten` in `src/export/export.zig` |

**Exports, several pixels at a time.** Exports go through the steps in the table above eight pixels at once, with functions ending in `Lanes` (`Curves.evalLanes`, `applyLanes` in `src/tools/detail.zig`, `clearLanes` in `src/tools/masks/fog.zig`, `Field.applyLanes`, `Mapping.applyLanes`, `Lut.atLanes`, and the others next to them), and `bicubicLanes` in `src/export/export.zig`. Each does the same arithmetic in the same order as the function for one pixel beside it, so exports come out the same to the bit; a change to one needs the same change to the other. The tests compare them bit for bit, as they do `log2` and `exp2` in `src/simd.zig` with Zig's own; after a new version of Zig, run those over every float with `FC_EXHAUSTIVE=1 zig build test -Doptimize=ReleaseFast`.

**A new step on the finished tones** is needed in every place that shows them: `image_fragment`, `Curves.finished` in `src/tools/masks/masks.zig`, which the scopes, the tone under the pointer in the status bar, and thumbnails go through, and `src/export/export.zig`. What only tints, like toning, stays out of `Curves.finished`; thumbnails keep the toning beside the tones. Proofing comes after everything and is only in `image_fragment` and the status bar; its table is made from that of toning, so a step after toning has to go into `Table.of` in `src/proof.zig` as well. Clipping and zones (`marked` in the shader) are only in `image_fragment`; the zones there must match `zone` and `toneOfZone` in `src/tools/curve.zig`, and clipping the ends of the histogram in `Scopes.update`. `App.refresh` has to notice when its settings change.

**A new step on finished colours** goes into `color_fragment` before the `if` with `finish.bend.w`, and into `Finish`, or `Reframe` or `runColors` in `src/export/export.zig`. Up to there the values are the same tones, in sRGB or Display P3, that exports have. After it they are those of the window, below 0 and above 1 for some colours, so a step there looks right in sRGB and wrong in Display P3. Only what is drawn over the picture, like the red of a mask, comes after it. Every `return` goes through `color_out`, which makes light of the tones for a video monitor. A test in `src/platform/shaders.zig` checks the returns, and that the vignette comes before; it can't know about a new step. So compare an export with the screen in Display P3 as well, with strong colours in the picture.

**Structs and numbers shared with Metal and C.** The shader has its own copies of these, with the same fields in the same order. The shader is only compiled when the app starts, so a mismatch isn't reported there; the picture is just wrong. The tests in `src/platform/shaders.zig` read the shader's source and check the ones marked (checked); a new struct or number shared with it belongs there too.

- `FcImageView` in `src/platform/platform.h` and `ImageView` in the shader: names, order, and offsets of the fields (checked).
- `FcColorFinish` and `ColorFinish`, and `Curves.size` in `src/color.zig` and `color_size` (checked).
- `InColors.size` and `InColors.black` in `src/proof.zig`, and `paper_size` and `paper_black` (checked).
- `FcVideo` and `Video`, and `FC_WHITE_NITS` and `white_nits` (checked).
- `FcInstance` and `Instance` (checked), and the `FC_KIND_` numbers and `Kind` in the shader (checked).
- `[[buffer(n)]]` and `[[texture(n)]]` in the shader and the indices in `src/platform/macos.m`. Only the textures of the layers, `FC_LAYER_`, are checked.
- How mottle is taken away: `apply` in `src/tools/mottle.zig` and the lines with `v.mottle` in `image_fragment`, which only stand in for it during a drag.
- The most bands of a test strip: `max` in `src/strip.zig`, `FC_BANDS` in `src/platform/platform.h`, and `max_bands` in the shader (checked).
- The number of masks: `max` in `src/tools/masks/masks.zig`, `FC_MASKS` in `src/platform/platform.h`, and `max_masks` in the shader (checked).
- The `FC_` choices of the export dialog, the lists there, and the enums in `src/export/`, including `Place` and `Existing` in `src/export/naming.zig`. Its *Insert* menu is made from `tokens` there.

**Keys and commands.** What a key does is in `App.key` or the menus in `src/platform/macos.m`; how it is shown is in `src/keys.zig`. What a key or knob of the color panel does is in `App.panelPress` and `src/dials.zig`; the overview in `src/keys.zig` and the tables in [the guide](guide.md#a-color-panel) are written by hand. The tests only notice a key missing from the overview. Menu titles that name a key (“key H”) and the table in [the guide](guide.md#keys) are written by hand.

**Files people already have.** Old pictures must look the same as before.

- Sidecars, presets, and the default preset hold an `Edit` as JSON. A new setting needs a default that changes nothing. Before renaming a setting or giving it another meaning, read [when to raise the format version](sidecar.md#when-to-raise-the-format-version).
- The names of `Part`, and of sections in the panel layout, are saved in presets and the app's settings.
- Export presets have a format of their own, in `src/export/presets.zig`.
- If thumbnails come out differently for the same edit, raise `version` in `Header` in `src/browser/thumbnail.zig`, or the cached ones stay. Keep it even: those in colour have one more.

**Words.** A new or renamed control needs its tooltip in `src/tips.zig`, found by the control's name, and its place in the [user guide](guide.md). A new step in the pipeline, or one that moves between CPU and GPU, belongs in [pipeline.md](pipeline.md), and a new source file in the table above and, if it has tests, in the list at the end of `src/main.zig`.

To check that the screen and an export agree, use `shot` and `export` from the script mode below on the same picture.

## The user guide and the help

The guide, `docs/guide.md`, is read in two places: on GitHub, and in the app under *Help › Fotochema Monochrome Help*. The build turns it into an Apple help book, `Fotochema Monochrome.help` in the app's Resources, which macOS shows and can search.

- `tools/help.zig` makes a page of HTML from each `##` heading, as Help Viewer's search finds pages rather than places in them. The page is named after the heading, and starts with links to its `###` sections. The tool knows only the Markdown the guide uses: headings, paragraphs, lists, tables, fenced code, `*` and `**`, code spans, links, pictures, and tags such as `<kbd>`. Anything else, such as quotes or `_emphasis_`, fails the build rather than come out wrong. So do stars that GitHub would show as they are, such as the second in `*on* Auto*.`, where a closing star comes after a word and before punctuation.
- What comes before the first `##` becomes the first page. Its list of links is the contents, and has to name every `##` heading, in order; the *Next* links follow it too.
- Links go to headings by the anchors GitHub gives them, such as `#paper-grades`, and pictures are `images/name.jpg`, so the same links work on GitHub. A heading that occurs twice gets `-1` after its second anchor. A link to a heading that isn't there fails the build. Links to the web are fine; links to anything else in the repository, such as `development.md`, are refused, as the app doesn't have it.
- `tools/bundle.sh` puts the pages in the bundle with `assets/Help-Info.plist`, and has `hiutil` index them for searching. `CFBundleHelpBookName` in `assets/Info.plist` is the help book's `CFBundleIdentifier`.

Help Viewer keeps its own copy of a help book. If an older version keeps showing after a change, quit it, then delete `~/Library/Caches/com.apple.helpd` and `~/Library/Group Containers/group.com.apple.helpviewer.content`, which macOS makes again.

## Checking the interface without a window

```bash
"zig-out/Fotochema Monochrome.app/Contents/MacOS/fotochema-monochrome" --script open:scan.3FR click:1187,631 shot:out.png
```

Steps: `processes:/folder` (where imported processes are kept, before opening anything; without it there are none) and `process:look.cube` (import one and use it), `library:/folder` (search in it too, for this run) and `search:words` (in the grid, without words for the folder again), `pen:x0,y0,x1,y1,from,to[,1]` (a line drawn with the pen of a tablet, with the pressure going from one to the other, 0 to 1; the last 1 is for its eraser), `window:second` (the mouse, keys, and shots after it are for the picture's window on another screen, until `window:main`; open it with `setting:pictureScreen=any cmd:fullscreen`), `video:out.v210,1920,1080[,gamma[,nits]]` (a frame as a video monitor gets it, `.r210` for RGB; gamma is `2.4`, `2.2`, or `0` for sRGB, and nits make it HDR up to that), `wait:ms` (rest, such as for a tooltip), `tips:1` (print controls without one), `frame:0` (find the exposed frame and print it), `bend:0` (find the distortion of the taking lens on top of its profile and print it; `bend:1` leaves the profile out), `axis:1` (keep it in sight), `info:lens=Planar` (fill in metadata), `infoback:lens` (click its dot, to keep it as it was), `infoshot:out.png` (its window), `infomenu:creator` (print what it suggests for a field), `infodone:ok` or `infodone:cancel`, `settingsshot:out.png[,tab]` (a tab of the Settings window, `General` unless named), `setting:film=long` (a choice of the Settings window, for this run only; the saved one is left alone), `open`, `openstart:scan.3FR` (go on while it is being opened, to look at the progress; `settle:0` waits for it), `openflat:light.3FR` (use it as the flat field), `size:w,h,scale`, `click`, `double`, `context:x,y` (a right click), `drag:x0,y0,x1,y1[,modifiers]` (1 Shift, 2 Cmd, 4 Option, added up), `hold:…` (a drag without letting go), `release:ms` (let go after that long), `move`, `scroll:x,y,dx,dy`, `key` (a capital letter is with Shift), `cmd:rotate_cw` (a command by the end of its `FC_CMD_` name, or its number), `controls:[section]` (print what can be pressed or slid), `press:Grade/Reset` (click what has that name; the section is only needed if there are several, and is opened if it is closed; `press:Reset#2` is the second), `slide:Grade/Contrast=20` (drag a slider to where it shows that), `browse:folder`, `cache:folder` (for thumbnails), `presets:folder` (where presets are kept; none otherwise), `menu:command,value` (a choice from a popup menu; menus print their items and commands when they open), `trash:folder` (where deleted files go instead of the Trash; set it first), `exportall:folder[,preset]` (the pictures selected in the grid; the folder is the one asked for afterwards), `exportto:folder[,preset]` (the open picture, where the preset sends it), `exportexample:preset` (print where the first picture would go), `exportsave:format,resize,size,name` (save an export preset), `exportshot:out.png[,preset]` (the export options), `exportanswer:replace[,all]` (what to answer when the preset says to ask about files that are there: `number`, `replace`, `skip`, or `stop`, which is also what happens without this), `exportaskshot:out.png[,batch]` (that question), `sheet:columns=4 look=straight …` or `sheet:kind=single size=long_edge long_edge=150 …` (the layout of the Print page, as in `Layout.decode`), `sheetpdf:out.pdf` (save the pages of the Print page, which `cmd:` with `FC_CMD_PRINT_PAGE` opens), `settle:0` (wait for background work, such as after `press:Find` for spills), `gradual:1` (make long repairs between redraws, look for dust, drying marks, fog, and bands in the background, and show progress, as in a window; otherwise each of these is done when the step ends), `shot`, `dim:2` (make screenshots that many stops darker from now on, to look at highlights in HDR), `clip:out.png` (the picture that was copied; script runs have a clipboard of their own), `save`, `lenses:[folder]` (find profiles), `lens:auto` or `lens:profile.lcp`, `panels:[layout]`, `panel:contrast=36000,10` (turn a knob or ring of the color panel by that much in each of 10 reports, named as in `Dial`; `panel:right_ball=36000,-36000,10` rolls a ball to the right and towards you; `panel:undo` presses a key, named as in `Button`, `panel:+shift_up` holds and `panel:-shift_up` lets go; `panel:lights` prints which coloured lights are on), `export:out.jxl,90` (or `,lossless`, or the name of an export preset; after it metadata bits, resize, size, sharpening, strength, colour, and HDR as numbers; HDR for JPEG XL is 1 with a gain map and 2 in HDR only). Edits are only saved when `save:` is given.

Prefer `press`, `slide`, and names of commands to places and numbers, which change with the layout. A control that shows no name, or one that changes, gets one with `Ui.called` or `Ui.explain`; one that isn't drawn by a widget of `src/ui.zig` has to call `Ui.note` to be found.

## Using the app from a coding agent

With `--mcp-headless` the app is an [MCP](https://modelcontextprotocol.io) server on stdin and stdout: the same as script mode, but it keeps the picture open between calls, and returns screenshots directly. `.mcp.json` registers it for Claude Code in this repository, from `zig-out/`, so run `mise run build` first. If the server wasn't built yet when the session began, reconnect it with `/mcp`.

| Tool | Does |
|---|---|
| `open` | Opens a RAW, or a folder in the grid |
| `run` | Carries out the steps above, waits for background work, and returns what was printed and the state of the app |
| `look` | Returns the window, the picture alone, a part of either, or the whole grid however long |
| `get_edit`, `set_edit` | Read and change settings as JSON, in the form of [sidecars](sidecar.md) |
| `pictures` | Lists the pictures of the folder, and selects them |
| `measure` | Percentiles, zones, and clipping of the open picture, and its film base and range |
| `guide` | Finds parts of the [user guide](guide.md), which is built in |

- **Copies.** `open` works on a clone of the RAW and its sidecar in a scratch folder, which is deleted when the server ends. With `copy: false` it opens the file itself. Then edits are saved when another picture or page is opened, as in the app, and deleting uses the real Trash. A folder on a disk that can't clone files has to be opened that way.
- **Questions** are printed with the step that says yes, unlike in script runs, which take the answer to be yes.
- **Settings, presets, processes, and lens profiles** of the user are not used, as in script runs. The steps `presets:`, `processes:`, and `lenses:` load them.
- **After a new build**, the next call starts the new app in place of the old one, with the same picture open. Edits to copies are kept; those to the user's own files are only kept if they were saved.

What the app prints is caught in a file and returned with the call, so `std.debug.print` works for debugging. A new step in `step` in `src/main.zig` is there for scripts and agents alike.

## Assistants in the open window

What the guide calls [working with an assistant](guide.md#working-with-an-assistant) has the same tools (`src/mcp/tools.zig`), described for people without the source in `src/mcp/live.json`.

- **`--mcp`** is what an assistant starts: a go-between (`src/mcp/relay.zig`) that answers all but tool calls itself. Those it passes on over a socket in `~/Library/Application Support/Fotochema Monochrome/Assistant/`, opening the app if need be. The app only listens while the setting `assistant` is `1`, and only to the same user.
- **In the app**, `src/mcp/live.zig` carries out a call on the main thread, one step each time the app is woken, so the window goes on. Steps that would wait in a loop have to use `wait` in `src/main.zig`, which doesn't in a window. Only the steps in `live_steps` are allowed.
- **Keeping the user's edits.** `Call.settleEdit` compares the edit before and after each step and moves a change to a version of its own; `settleRoll` does it beforehand for commands that change what is selected in the grid. **A new command that changes several pictures has to be added there**, and one that deletes something has to ask with `fc_confirm`.
- **The extension for the Claude app** is a zip of `assets/assistant/`, made by `tools/bundle.sh`. It holds no program, only a script that finds the app, so it doesn't need to be installed again when the app is updated.

To try it without touching the settings of the app you use, copy the built app, give the copy another `CFBundleIdentifier`, sign it again with `codesign --force --sign -`, and set `defaults write THAT.IDENTIFIER assistant 1`. Each identifier has its own settings and socket, but presets are shared.
