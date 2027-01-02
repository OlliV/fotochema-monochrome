# The pipeline in color

How a RAW file becomes a picture in color, what runs where, and which color space the picture is in at each step. It is for both modes in color: film, negative or positive, and digital. [Monochrome](pipeline_monochrome.md) has a pipeline of its own.

The CPU makes the *scan*: three planes with the red, green, and blue of the camera. That is slow, and only done again when the light, the flat field, a lens, noise reduction, or a repair changes. Everything from there to the finished picture is the *finish*. It is a few matrices and tables, which the CPU makes from the edit and the GPU applies to every pixel each time it draws. So moving a slider of the grade only makes new tables. Exports do the same on the CPU alone, with the same tables.

## From the camera to the screen

These are the steps of the finish, `Finish` in `src/pipeline/color/finish.zig`, in order. "Light" is linear, and "tones" have the curve of sRGB.

| Step | What it does | The picture is then in |
|---|---|---|
| The scan | Demosaiced, unless it comes from a film scanner, an ordinary TIFF, or a DNG that was demosaiced already, with noise reduced in digital pictures, and with white balance, flat field, and lenses corrected, and with repairs | Light, in the camera's own colors, or in Rec. 2020 for a TIFF |
| Presence and detail | Texture, clarity, dehaze, sharpening, and blur, with masks | The same |
| Cut at full | No channel counts as more than where the first of them is full, or blown highlights would get a color | The same |
| Matrix | From the camera to the wide space. It has the *White point* in it too, or for film the gain that was measured | Light in FWG |
| Process, digital only | The table of a `.cube` or Lightroom profile, or the maps of a `.dcp` | Light in FWG |
| Film, film only | Each channel is stretched and bent, then the filters of the *Color head* | Tones in FWG's primaries |
| Exposure, grade, and curves | Each channel on its own, see [below](#the-grade) | Light in FWG, 0 to 1 |
| Masks | What each adds to the grade, by how much it covers | The same |
| *Film look*: its colors | A table, mixed in by *Amount*, then *Bleach* | Light in FWG, maybe outside 0 to 1 from here on |
| *Film look*: halation, bloom, and grain | The first two add light that was spread in the 1/8 copy, the last a pattern that goes by the place in the scan | The same |
| *Saturation*, *Color boost*, *Hue shift*, and *Color slices* | Scale the distance from grey in Oklab, and turn around it; the density of the slices scales the light. Between the process and the fitting, only this and *Film look* mix the channels | The same |
| Fitting | A matrix to sRGB or Display P3, then colors outside it are eased in | Light in sRGB or Display P3 |
| Curve of sRGB | Both spaces have this one | Finished tones |

The vignette comes after that, on the finished tones. With *HDR*, all from the grade on is done [twice](#hdr).

### The wide space

Color is worked out in Fotochema Wide Gamut (FWG): linear light relative to a white of D65, with primaries wide enough to hold sRGB, Display P3, Adobe RGB, Rec. 2020, ProPhoto RGB, and ACEScg without negative numbers. [Its specification](fwg/spec.html) has the numbers and the reasons, and `src/core/color_science/fwg.zig` the code. Three things of it are used here:

- **The primaries**, so that strong colors of a camera survive until the end. Nothing is fitted into a smaller space before the last step.
- **FWG Log**, in which lift, gamma, gain, and contrast work. Each stop is 1/16 there and middle grey is at 0.375, but it goes straight through black, so there is no lowest stop to cut off.
- **The gamut compressor**, for the fitting. It looks at how far each channel is below the strongest one. Up to 80% of the way to the edge of the space nothing changes, and what is further is eased in, so two strong reds stay apart instead of both being cut off. The strongest channel stays as it is.

Two steps leave FWG and come back. *Saturation*, *Color boost*, *Hue shift*, and *Color slices* go by Oklab, together in one step. The table or profile of a process is made for a space of its own, such as Rec. 709 for `.cube` files and ProPhoto RGB for `.dcp`, so the picture is taken there for it. Tables only see what is between black and white, and the rest is added back, so highlights above white can still be brought back with *Exposure*.

### Digital pictures

*Temp* and *Tint* are turned into strengths of red and blue by the colors the camera sees (`src/core/color_science/white_balance.zig`), and those are what the scan is multiplied by. The matrix to FWG goes by them as well, as cameras often have one matrix for warm light and one for cool, which are blended. Which matrices those are is up to the [process](guide.md#process-and-camera-profiles): those in the file or of LibRaw, those measured for the camera, those of a `.dcp`, or one found with a color chart. Greys stay grey with all of them.

The *White point* only scales, and 1 is where the first channel is full if it is at 0. *Exposure* scales again after the process. What ends above 1 is not lost yet: the tables reach four stops above white, and *Roll-off* eases it back.

### Demosaic

`src/resources/sensor/lmmse.zig` finds the colors a photosite didn't measure by LMMSE (Zhang and Wu, 2005), after the version in RawTherapee. Green minus red or blue is estimated along the row and along the column, and the two are joined by how sure each is; a median then takes out single false colors. It works in white balance, in tiles of 256 by 160 with 14 pixels around them, which is as far as anything reaches, so tiles leave no trace. What a photosite measured is kept as it is.

`source.demosaic` says which way an edit uses. Edits without it have `linear`, the one of Malvar, He, and Cutler, which doesn't follow edges. New ones start with `lmmse`, and *Update demosaic* changes old ones. In digital pictures a process that the user has made says it instead (`Edit.demosaic`). Since the colors depend on the white balance, another one needs it again: while a slider is dragged in color the planes are only scaled, and in monochrome `App.quickest` takes `linear` until it is let go. The monochrome copy in color, for masks that go by tones, is always `linear` (`Edit.rendered`).

### Noise

Noise is taken from the RAW before anything else is done to it (`src/pipeline/color/noise/noise.zig`), because only there does each photosite have noise of its own, whose strength depends on nothing but the light and the camera. The demosaic would spread it into blotches, and the grade make it uneven.

- **Measuring.** The variance of noise is a line: so much per light, and a little that is always there. `Model.measure` fits that line for each color in the file itself, from the calmest blocks of 8 by 8 at each brightness. They are chosen by their coarse contrast and measured by their fine one, which for noise have nothing to do with each other. So no table of cameras or ISO is needed.
- **Evening out.** `Curve` bends the values so that noise is 1 everywhere (Anscombe's transform for that line). Its way back allows for what the bending does to averages, or shadows would get darker.
- **Finding.** Each two by two photosites become one cell, with how light it is and three differences in color. The four see places half a cell apart, which would look like color at edges, so that is taken out first and put back afterwards. Blocks that look alike are put together and only what they share is kept (BM3D), once roughly and once more by the result. The same is done before in copies of 1/2, 1/4, and 1/8 size, as blotches are larger than a block. Hot photosites are evened out first.
- **Taking it away.** What is kept is the noise (`Found`), apart for light and color, in 16-bit floats: 8 bytes for each cell, so 100 MB for 51 megapixels. *Luminance* and *Color* only say how much of each to subtract, which takes milliseconds before the scan is made again. Only *Detail*, and changing between *Standard* and *AI*, need the noise found anew.

Finding takes about 5 seconds for 51 megapixels on an M2 Pro. In the app it goes on in the background, and the picture is shown with its noise until then (`Document.removable`). Exports find it themselves. Masks that go by tones read the monochrome copy, which keeps its noise, on the screen as in exports.

**With AI** (`src/pipeline/color/noise/denoiser.zig`), only the finding differs. The model, a NAFNet named Okeinla, makes three finished planes out of the mosaic. Of those only the color each photosite has is used, and what it differs by from the value in the file, bent by the same `Curve`, is the noise. So flat field, lenses, demosaic, *Luminance*, and *Color* work as before; in tests this also came closer to the truth than the demosaic of the model itself.

- The network is built by hand in MPSGraph from the numbers in the ONNX file (`src/platform/network.m`), in 32-bit floats. The file has to have the size and SHA-256 listed in `weights.m`, so nothing else is ever read. Names of steps in it are relied on.
- It works on tiles of 1024 by 1024 photosites that overlap by 256 and fade into one another over 128. The model gives each tile a brightness of its own, so each color of a tile is scaled to the mean of what went in, and, where that is nearly black, as in the brightest tile.
- Values below black go in as they are. Cut off at 0, as the description of the model has it, the shadows get too bright and turn green.
- Broken photosites are evened out before, as the model takes them for something in the picture.
- It takes about 10 seconds for 51 megapixels on an M2 Pro, 2 of them for making the network ready.
- Where it can't be done, `Found.stand_in` says why and the standard way is used: without the model, with one only a newer app knows, for files without a mosaic, or if the GPU fails.

**Versions.** The models the app knows, for noise, for [repairs](#repairs-with-ai), and for [the sky and the parts of people](#smart-looks), are listed in `src/platform/weights.m`, each with its use, and `src/platform/models.zig` finds them. Each edit has the `id` of its own (`noise.Settings.model`, `heal.Spot.model`). A new one goes at the end of the list, and `FC_MODELS` up by one; the others have to stay, or pictures edited with them would change. If it isn't built like the others for the same use, `network:` in `network.m`, `inpaint.m`, `skyseg.m`, or `parts.m` has to build it too. New edits get the last one for their use. `App.askForModel` offers one that is missing, once for each run of the app.

The models aren't in the app. `src/platform/model.m` downloads them, from Hugging Face at a fixed revision or from Google, to `~/Library/Application Support/Fotochema Monochrome/Models`, for the page *AI Models* in Settings.

## Repairs with AI

In digital color, a repair can be filled by a neural network instead of a copy (`src/pipeline/repair/inpaint.zig`). The network is LaMa, built by hand in MPSGraph in `src/platform/inpaint.m`. It works on the three planes of the scan, where `applyColors` makes the other repairs.

- **The square.** LaMa fills holes in pictures of 512 by 512. The square around a stroke is that many pixels wide if it can be, and otherwise made smaller first, which makes the filling less sharp. What was painted over like a thing goes into one square; along a hair there are several, each going by what the last one filled.
- **The look.** LaMa expects finished pictures. Each color is scaled by its middle value in the square and bent by a curve, and all get as much more contrast as there is room for, as the network is a little off everywhere, and that would show as blotches in even areas. None of this comes from the grade, or repairs would change with it.
- **Back.** How far the filling is off right around the hole is carried on smoothly across it. Grain is added from pieces of the square that are about as light and have little else, as much as the filling lacks. What is blown out around it stays even.
- **The same everywhere.** The same scan and stroke always give the same filling, so the edit only has the stroke and the `id` of the model, and exports make it again. `Spot.from` is found as well: the monochrome copy uses it, and so does the picture while the model is missing. When a model comes or goes, `Document.retryHeal` has the repairs made again.
- **Time.** About 0.15 seconds for each square on an M2 Pro, and one more the first time. The network stays open until a model comes or goes.

*Find* always repairs with copies, as hundreds of fillings would take a minute each time the scan is made again.

## Moiré

False color is taken away as a repair too, in `src/pipeline/color/demoire.zig`, by `applyColors` and with the others, in their order. It comes after the demosaic and before any grading, which would strengthen it.

- **What changes.** Only red and blue. Their ratios to green, in stops, are averaged over about 64 pixels each way in a copy a quarter as wide, which is a few waves of moiré. Green is never written, so the detail stays, and moiré in light and dark as well.
- **Where it stops.** Places of another color or light count less. The waves themselves are still in the color the first time, so the limits are wide; a second average goes by the result of the first, with narrow ones. A pixel whose color is far from the average is taken for a real one and kept, and so is one that is nearly full.
- **The same everywhere.** The copy is counted from the corner of the scan, and what is read goes as far around the stroke as anything can matter. So a place comes out the same whatever stroke it is in, on the screen and in exports.
- **In the background.** The whole frame of 50 megapixels takes about a second. For the window, `InColors.bring` stops before a large one and leaves a copy of that part in `waiting`; `App.seekMoire` has it worked out in another thread, and `App.pollMoire` hands the result to `InColors.take`. Repairs that come later wait with it. Everything else, such as exports and thumbnails, works it out on the spot.
- **Results are kept**, by a hash of the pixels and the stroke they were made of, up to 400 MB. *Amount* only blends between before and after, so it can follow the slider, and nothing is worked out again for it. If there are repairs with AI on top, they would have to be made again each time, so then it waits for the release.

*Auto* (`Document.measureNoise`) works out how strong the noise is in finished tones, by the measured line and by how steeply the finish turns light into tones, on the small copy. `Settings.suited` has what follows from that.

### Film

The matrix is that of LibRaw, as the matrices of cameras are made for scenes, and not for the dyes of film. Then `src/pipeline/color/film.zig` works on each channel alone, so no dyes are modelled:

1. The channel is stretched between the thinnest and the densest film in the picture, which were measured, or set by hand, and are saved with the edit. For a negative this also inverts. As each channel has its own ends, the orange mask is gone after it.
2. A curve takes out the different contrast of the layers, which would tint shadows and highlights in opposite ways, and for negatives also sets the middle tones and adds a little contrast.
3. The filters of the *Color head* and *Density* weigh light against dark in each channel. Black and white stay where they are.

*Exposure* does the same as *Density*, but in stops. So the brightest there can be is 1, and the tables need no room above it.

### The grade

`Finish.finished` is done to each channel on its own. Greys therefore stay grey unless a wheel, or the curve of a channel, moves the channels apart, and more contrast also makes colors stronger. In order:

1. *Exposure*.
2. In FWG Log, with black at 0 and white at 1: *Lift*, *Gamma*, and *Gain*, each with what its wheel adds for the channel, then *Contrast*, then *Roll-off*. *Roll-off* knows how far the brightest white has been pushed, for all three channels together, and brings exactly that back to 1.
3. In tones: *Shadows*, *Highlights*, *Toe*, and the *Point curve*, which are the same for all channels. Monochrome uses the same code, `shape` in `src/pipeline/tone/tone.zig`.
4. The curve of the channel.

Film and these four go into one table for each channel, `Curves`, of 4097 values by the root of the light, as dark tones need the finest steps. The shader knows nothing of what is in it.

Each mask has three tables more, as if it covered everything. They start from the same light as those of the picture, and hold tones: where a mask covers a pixel, the difference it makes is added in tones, by its coverage, and several masks add up. *Saturation*, *Color boost*, *Hue shift*, and *Color slices* can't be in the tables, as they mix the channels, so the shader gets those of each mask as numbers and adds them up before it applies them.

Masks for some colors go by hue and saturation before the grade, with film already developed (`Finish.ungraded`). Masks for some tones go by the monochrome picture, see below.

### Film look

All of it is off unless asked for, and then takes no time. The code is in `src/pipeline/color/film_look/`.

- **The colors** come from a `.cube` file for linear Rec. 709. When a look is first used, it is converted once to a table in FWG with 65 steps along each side, by the root of the light, so nothing leaves FWG for it. That also holds colors outside Rec. 709, which the file doesn't have: what is below 0 there goes through a matrix that was fitted to the file. What is above white is scaled down to the table and back up, so bright colors keep their hue. Black stays black.
- **Bleach** comes right after the table, and does nothing at 100%. It multiplies the three channels by the same number, which goes by how light the color is, and mixes some grey into them. Black, middle grey, and white keep their light, and what is above white goes on in proportion.
- **Halation and bloom** need the light around a pixel, so they can't be in the finish alone. `Finish.glowsOf` takes the 1/8 copy through the grade and the look, and blurs what glows: for halation the light of the bright parts, in the color it gets in the film, and for bloom all of it. The result is one small layer, and with HDR another for the brighter picture. The screen, the scopes, and exports all use that layer, so they agree. Halation also takes from each pixel what it gave, so an even area doesn't change.
- **Grain** is a smooth pattern of random numbers made from the place in the scan, so there is nothing to store, and it doesn't move when the picture is cropped. Its size is a share of the short side. *Grain style* changes how much of it each color has of its own, and towards sand also how strong it is at each tone, and skews it to bright specks in the shadows, by its square, which leaves the mean alone. Where a pixel of the screen covers several of the scan it is weakened as much as averaging them would do.

*Before and after* has none of it on the left. The bands of a test strip have no halation or bloom, as each band would need layers of its own.

### Smart looks

Each look in the list (`src/pipeline/smart_looks/looks.zig`) is one more mask, of the kind that fog gets (`found`), with a grade made from the look and its settings. *Darker background* is the mask of the people, inverted. `Edit.drawn()` adds them after the user's own when something is drawn, exported, or made a thumbnail of, and they are never in the list of masks that is saved. So everything that is said about masks goes for them, in monochrome as well.

What they are for is found in the background (`App.seekParts`, `src/pipeline/smart_looks/finder.zig`) when an edit has looks that don't know it: after the first for it is added, or after pasting. Exports of many pictures do it themselves (`finder.settle`).

**Finding the sky** (`src/pipeline/smart_looks/sky.zig`):

1. The picture is drawn small as it was before it was edited, but with its exposure, turned as the user has it but not straightened, and of film only the crop. On its side, hardly any sky is found. It is scaled to 320×320 for the model, a U²-Net, which is built by hand in MPSGraph like the one for noise (`src/platform/skyseg.m`).
2. Very dark pictures aren't tried. What is too small, or what the model is mostly unsure about, is no sky.
3. What comes out is coarse, so its edges are moved to those of the scan, at up to 1536 pixels along the long side, with a guided filter.
4. The result is in places on the scan, so it stays right when the picture is turned or cropped. It is compressed and saved with the edit, with the `id` of the model.

The network gives the same numbers as ONNX Runtime. It takes about 1.5 s the first time, and hardly any after that. The last model for the sky in the list is used for new searches, and older ones have to stay, as edits name them.

**Finding people and faces** (`src/pipeline/smart_looks/people.zig`) is done by Vision, which is part of macOS (`src/platform/people.m`):

1. It gets the picture upright at up to 1536 pixels. The light is that of the scan, stretched to fill the range as for the edges of the sky, so dark pictures work as well. The colors come from the small picture made for the sky. With greys alone, as in monochrome, it takes a few more things for people and misses some faces.
2. The mask of people is used as it comes, as its edges follow hair well.
3. For *Light on faces* each face gets an oval with a soft edge, from its place, size, and lean, and only where there are people. Eyes and mouths aren't used: they are wrong for faces from the side.
4. A face whose highlights are nearly white in the picture as it is now gets less light, down to 15%. That goes by how close to white they are, not by how dark the face is, so that skin makes no difference to how much light somebody gets.

To choose people (`src/pipeline/smart_looks/crowd.zig`), a second map says whose each place is. Vision has a map of who is who as well, which follows outlines well but has only four numbers, so that people further back share one. It also finds each body, but only as a box. So each place goes to the nearest body, as long as it has the number that most of that body has, and what is left over and large enough is one more person. Neighbours who share a number are then looked at again, two at a time in only their part of the picture, where they get numbers of their own. Faces are found one by one, so there each place goes to the strongest oval. Choosing makes a new map out of these two at once, and everything that draws knows only that one.

**Finding skin, eyes, teeth, eyebrows, hair, and beards** (`src/pipeline/smart_looks/features.zig`) starts with the same faces:

1. The picture is copied once more at up to 3072 pixels, in the finished colors of the picture before it was edited (`sky.Fine`). In monochrome it is the light of the scan.
2. Each face that is at least 48 of those pixels wide gets an upright close-up, made as bright as a good portrait. Vision finds points along its features there.
3. The points are only outlines, and always there, also for what is hidden. So past 38° of turn the far eye and eyebrow are left out, and past 62° the face is. Eyes and eyebrows are left out as well if the skin under an eye is less than 6% as light as the cheek, which is sunglasses or a deep shadow, and teeth if the mouth is closed by its inner outline.
4. What is inside is sorted by color and light, compared with the same face, so that it works for any skin: skin is what is like the cheeks, eyebrows are darker than those, and teeth are less red than the lips. Without color, teeth are what is lighter than the lips.
5. All faces go into one map, no larger than they need, with a value for every 4 pixels of the scan at most, as masks are no finer.

A model, MediaPipe Multiclass by Google (`src/platform/parts.m`), helps if it is there, and hair and beards need it. It gets each close-up at 256×256 and says how much every pixel is background, hair, body, face, clothes, or something else, such as glasses. It is a file of TensorFlow Lite, whose list of steps is built in MPSGraph one by one, and gives the same numbers as ONNX Runtime. If it doesn't take most of a face for one, as happens now and then without color, that face is done without it.

- Skin is its face, with edges moved to those of the picture, instead of an outline made from the points. Features, glasses, and a beard are taken out.
- An eye is behind sunglasses if the model sees something else than a face there; of clear glasses that is only the frame. Eyebrows leave out the frame.
- Hair is looked for twice, as in the close-up and with twice as much around it, for what is long. Only what hangs together with the head counts, and only as far as no other face is nearer. It needs no points, so profiles work too.
- To the model a beard is face, or hair if it is long. So it is what is darker, less red, or rougher than the cheeks below the nose, without the lips and the hair of the head. If that is too little around the mouth and chin, it is a shadow, and there is no beard.

What was found with it has both names as its model. `finder.isOutdated` tells what was found without it, which isn't used for new looks once it is there.

*Smooth skin* is less *Texture* and *Clarity*, whose sizes go by the picture and not by the face. So a small face in a large group gets smoother than a close-up.

Finding people takes about 0.1 s, and features a little more for each face. Apple may change what is behind a revision with an update of macOS, so the edit names both, and keeps what was found. `fc_vision_model` lists every model of Apple that the app uses, for *AI Models* in Settings; another one, or another revision, has to go there as well.

### HDR

**Digital pictures.** The grade runs a second time, `Finish.finishedAbove`, with tables of its own: *Roll-off* then goes to *Above white* instead of to 1, from the same knee, so what is below the knee is the same. Masks, *Saturation*, *Color boost*, and the fitting follow as above. Where the sensor is full in all channels, the light fades to white after that, or the grade would tint the sun. If the screen has less room than *Above white*, it shows something between both pictures, each channel by itself. *Dim shadows* comes last, after the vignette.

**Film.** The normal picture gets its light multiplied, after the grade and the masks and before *Saturation* and what follows. By how much goes by the density of the film, as in monochrome: `Finish.Shine` has the stops for each developed code of a channel. *Highlight color* goes from those of the densest channel for all to those of each. The density is that of the scan with its grain calmed, `Calm` in `src/pipeline/color/noise/calm.zig`: a copy of 1/4 size without grain, and how much of what is missing there is detail. Slides do the same with thin film instead of dense, but a stop is only 0.1 of density (`hdr.slide_stop`) rather than 0.18, or the 0.3 that light itself would say, as there is hardly half a stop of that above *Start*. They have a *Highlight color* of their own, `slide_color`.

It is left out while proofing or marking clipping, and the scopes know nothing of it. [Development](development.md#how-some-of-it-works) has the reasons.

## On the screen

Blue is the CPU, orange the GPU, grey is data.

```mermaid
flowchart TB
    raw[("RAW file")]
    edit[("Edit<br/>from the .fcm sidecar")]

    subgraph cpu1["CPU, whole scan, all cores"]
        decode["Decode<br/>LibRaw"]
        noise["Noise reduction<br/>digital only"]
        flat["Flat field"]
        ca["Lateral color error"]
        demosaic["Demosaic and<br/>white balance"]
        falloff["Vignetting of<br/>both lenses"]
        heal["Repairs<br/>in each plane"]
        decode --> noise --> flat --> ca --> demosaic --> falloff --> heal
    end

    mono[("Monochrome copy<br/>only to look for<br/>film, dust, and lines,<br/>and for masks")]
    scan[("Scan<br/>three planes, full size,<br/>16-bit float,<br/>camera's colors")]

    subgraph cpu2["CPU, prepared from it"]
        layers["Detail layers<br/>1/4 size"]
        raster["Masks drawn<br/>at 1/4 size,<br/>limited to their<br/>tones and colors"]
    end

    subgraph cpu3["CPU, prepared from the edit"]
        matrix["Matrix of<br/>the process"]
        look["Its table<br/>or profile,<br/>sent once"]
        stock["Table of the<br/>film look,<br/>sent once"]
        curves["Tables<br/>film, exposure,<br/>grade, curves;<br/>three for the picture<br/>and for each mask"]
        proof["Table of the paper<br/>only while proofing"]
    end

    subgraph small["CPU, on a copy of 1/8 size"]
        done["The same finish"]
        glow["What halation<br/>and bloom add"]
        scopes["Parade, vectorscope,<br/>histogram, waveform"]
        done --> scopes
    end

    subgraph gpu["GPU, every visible pixel, every frame"]
        sample["Find the place, and<br/>sample three textures"]
        detail["Presence and detail"]
        wide["Matrix to FWG"]
        process["Process"]
        tone["Tables, with masks"]
        film["Film look"]
        chroma["Saturation,<br/>color boost, hue,<br/>and slices"]
        fit["Fit into sRGB<br/>or Display P3"]
        edges["Vignette"]
        paper["As in print;<br/>clipping"]
        ui["Interface on top"]
        sample --> detail --> wide --> process --> tone --> film --> chroma --> fit --> edges --> paper --> ui
    end

    screen(["Screen"])

    raw --> cpu1
    decode -- "with flat field" --> mono
    heal --> scan
    scan --> layers & raster & done
    mono --> raster
    edit --> cpu3
    scan -- "upload" --> sample
    layers --> detail
    raster --> detail & tone & chroma
    matrix --> wide
    look --> process
    curves --> tone & done
    stock --> film & done
    done --> glow --> film
    proof --> paper
    scopes --> ui
    ui --> screen

    classDef cpu fill:#cfe2f7,stroke:#2f6da8,color:#0b2c4a
    classDef gpu fill:#fbdcb8,stroke:#b8671a,color:#4a2706
    classDef data fill:#e4e4e4,stroke:#777777,color:#222222
    class decode,noise,flat,ca,demosaic,falloff,heal,layers,raster,matrix,look,stock,curves,proof,done,glow,scopes cpu
    class sample,detail,wide,process,tone,film,chroma,fit,edges,paper,ui gpu
    class raw,edit,mono,scan,screen data
    classDef group fill:none,stroke:#888888,stroke-dasharray:4 3
    class cpu1,cpu2,cpu3,small,gpu group
```

**The monochrome copy.** `Document.pixels` are made in color too, as in monochrome and with the same repairs. What looks for the film, for dust, or for lines only knows that one, and masks for some tones read it. Where a repair copies from is chosen by the three planes instead (`Document.sourceFor`), as another color may be just as light. It isn't what is drawn.

**White balance** is in the scan, so a change would mean making it again. While it is dragged, the GPU scales the scan it has instead (`FcColorFinish.scale`), and the scan is made anew on release.

**The small copy** goes through the whole finish on the CPU at each step of a slider, for the scopes, and for the thumbnail on release. The scopes measure in the space that is set for them, which may be another than that of the window: they can go by the export, the window, or the video monitor. Clipping is marked in the same one.

**The window** is always sRGB to the system, with values below 0 and above 1 for what only Display P3 has. That conversion is the last one, after proofing. A video monitor gets light instead, in the primaries of Rec. 709, or of Rec. 2020 for HDR.

***Test strip*** has a set of tables for each band, those of masks too, with the exposure of the band.

***Before and after*** draws each side on its own. The left has its own numbers, tables, and process, but the same scan, whose white balance is scaled back. Only if there are repairs or less noise does it need a scan of its own: the picture's with the repairs taken back, or one made again with the noise in it.

***Proof*** is a table with three sides, 33 colors along each, from finished colors to those in print. There is one for sRGB and one for Display P3. Exports know nothing of it.

Toning, paper grades, mottle, fog, and zones are only there in monochrome.

## Exporting

All of it on the CPU, on a worker thread, again from the decoded RAW and at full size. As in monochrome, colors are finished before the picture is turned and straightened. From there on each color is a picture of its own, until they are put together at the end.

```mermaid
flowchart TB
    source[("Decoded RAW and Edit")]
    scan["Scan with repairs<br/>as for the screen<br/>16-bit float, camera's colors"]
    detail["Presence and detail<br/>with masks"]
    finish["Finish, with masks,<br/>in the color space<br/>of the export<br/>32-bit float"]
    frame["Crop, turn, straighten,<br/>perspective, distortion,<br/>then vignette<br/>16-bit integer, each color"]
    size["Resize,<br/>then sharpen for<br/>screen or paper"]
    grey{"Always<br/>greyscale?"}
    light["How light<br/>each color is"]
    encode["Encode, with ICC profile<br/>and metadata<br/>TIFF, JPEG: ImageIO<br/>JPEG XL: libjxl"]
    file(["File"])

    source --> scan --> detail --> finish --> frame --> grey
    grey -- "no" --> size
    grey -- "yes, from sRGB" --> light --> size
    size --> encode --> file

    classDef cpu fill:#cfe2f7,stroke:#2f6da8,color:#0b2c4a
    classDef data fill:#e4e4e4,stroke:#777777,color:#222222
    class scan,detail,finish,frame,size,light,encode cpu
    class source,file data
```

Files are in sRGB or Display P3, whatever the window shows. Choose the same for both to see what the file will look like. Prints go through the same steps in sRGB, and thumbnails are made from the small copy, also in sRGB.

With *HDR* on, for JPEG files, and JPEG XL files if asked for, `Finish.runAbove` makes the picture a second time as on a screen with all the room. `Compare` works out how many stops brighter each channel of it is than the normal one, after both are turned and straightened. Only that is resized, and it becomes the gain map, or is applied to the picture (`Map.apply` in `src/output/export/gain.zig`) if the file is to be in HDR itself.

## What a change costs

Opening a file and decoding others meanwhile is [as in monochrome](pipeline_monochrome.md#what-a-change-costs). "The finish" here is the tables and the small copy, and with it the scopes.

| Change | Done again on the CPU | Sent to the GPU |
|---|---|---|
| Zoom, pan | Nothing | A few numbers |
| Crop, rotation, perspective, distortion | Scopes | A few numbers |
| The box that the scopes measure | Scopes | Nothing |
| Vignette | Scopes | A few numbers |
| Grade, wheels, curves, *Roll-off*, *Saturation*, *Color boost*, *Hue shift*, *Color slices* | The finish | Tables of 4097 values, three for the picture and for each mask, and a few numbers |
| *Film look*: its colors, *Amount*, *Bleach*, and grain | The finish | A few numbers, and the table if it is another |
| Halation and bloom | The finish, and what they add; that again with any change to the finish while they are on | One small layer, or two with HDR |
| HDR | A second set of tables; for film the scan without grain, the first time | The tables, and a few numbers; that scan the first time |
| *White point*, film range, filters of the *Color head* | The finish; the layer for haze, if there is any; masks limited to some colors | The same, and that layer and those masks |
| Process | The finish; masks limited to some colors | The same, and the table or profile if it is another |
| White balance, while dragging | The monochrome copy, the finish | The same |
| White balance, on release | The scan with all repairs, and all that is made from it | Everything |
| Flat field, vignetting of either lens, lateral color error | Everything except decoding | Everything |
| *Luminance* and *Color* of *Noise reduction*, on release | The scan with all repairs, and all that is made from it, but not the monochrome copy | Everything |
| *Noise reduction* turned on, its *Detail*, or *Standard* or *AI* | The noise, in the background, and then the same | Everything |
| Repair | The film around it in each plane and in the monochrome copy, layers in use, the finish | That part of the scan, and the layers |
| Repair of moiré | Its part of the scan, in the background if it is large, and then as for any repair | The same |
| *Amount* of moiré | A blend in that part, the repairs made after it, layers in use, the finish | The same |
| Mask: its grade | The finish | Tables and a few numbers |
| One of the *Smart looks* | As for a mask | The same |
| Mask: its shape, strokes, tones, or colors | That mask, the finish | That mask, and the tables |
| Texture, clarity, dehaze | The finish; layers the first time | A few numbers, and the tables; layers the first time |
| Sharpening and blur | Layers the first time | A few numbers; the GPU makes the layers of single pixels itself |
| Proofing, its paper | Proof tables | Two tables of 35,937 colors |
| sRGB or Display P3 for the window | Nothing | A few numbers, and the tables |
| What scopes and clipping go by | The finish | A few numbers, and the tables |

## Where to find it

| Step | Code |
|---|---|
| The scan | `Source.flatten` and `Source.renderColors` in `src/resources/sensor/source.zig`, called by `scan` in `src/pipeline/color/color.zig`; kept in `Document.colors`, by `Document.scanColors` |
| Noise | `src/pipeline/color/noise/denoiser.zig`: `find`, which uses `src/pipeline/color/noise/noise.zig`: `find`, and `Found.without`, called by `Document.scanWithout`; in the background by `App.seekNoise` |
| Repairs | `applyColors` in `src/pipeline/repair/heal.zig` |
| Moiré | `Region.solve` and `Solved.blend` in `src/pipeline/color/demoire.zig`; in the background by `App.seekMoire` |
| Presence and detail | `applyDetail` in `src/pipeline/color/contrast.zig`, `InColors` in `src/pipeline/detail/in_colors.zig`, `color_detail` in the shader |
| White balance as kelvin and tint | `src/core/color_science/white_balance.zig` |
| Matrix, table, or profile of the process | `matrixFor` and `lookFor` in `src/resources/camera_profile/camera_profile.zig`, `Table` in `src/resources/camera_profile/table.zig`, `Profile` in `src/resources/camera_profile/dcp.zig`; `color_look` and `color_profile` in the shader |
| Measuring film | `measure` in `src/pipeline/color/color.zig`, `Measured.of` in `src/pipeline/color/film.zig` |
| Developing film | `Development` in `src/pipeline/color/film.zig` |
| Grade | `graded`, `balanced`, and `RollOff` in `src/pipeline/color/grade.zig`, `shape` in `src/pipeline/tone/tone.zig` |
| Tables | `Curves` in `src/pipeline/color/curves.zig` |
| Smart looks | `src/pipeline/smart_looks/looks.zig`, `src/pipeline/smart_looks/finder.zig`, `Edit.drawn` in `src/document/edits/edit.zig`; in the background by `App.seekParts` |
| *Film look* | `Effect` in `src/pipeline/color/film_look/film_look.zig`, `Finish.glowsOf`; `film_look` and `film_local` in the shader |
| Masks | `Finish.masked` in `src/pipeline/color/finish.zig`, `src/pipeline/masks/hues.zig` for those limited to some colors |
| *Saturation*, *Color boost*, and *Hue shift* | `Chroma` in `src/pipeline/color/wheels.zig`, `color_chroma` in the shader |
| *Color slices* | `Ring` in `src/pipeline/color/slices.zig`, and `Rings` with those of masks, applied by `Chroma`; `color_slice` and `color_sliced` in the shader |
| FWG, its log, and fitting | `src/core/color_science/fwg.zig`: `toLog`, `Gamut`, and `Compressor` |
| HDR | `Finish.pixelAbove` exactly, `Curves.bakeAbove` for the tables; `color_finished` in the shader. For film `Finish.Shine`, and `src/pipeline/color/noise/calm.zig` with `calming` in the shader |
| All of the finish | `Finish.pixel` exactly, for one pixel; `Finish.run` by tables; `color_finished` in the shader |
| Drawing | `color_fragment` in `src/platform/shaders.metal` |
| Small copy | `Document.drawColors` |
| Scopes | `Traces` in `src/pipeline/analysis/color_scopes.zig`, `Scopes` in `src/pipeline/analysis/scopes.zig` |
| Proofing | `InColors` in `src/output/print/proof.zig`, `on_paper` in the shader |
| Deciding what to do again | `refreshColors` in `src/app/refresh.zig`, by `Scan`, `Key`, and `Origin` in `src/pipeline/color/color.zig` |
| Export | `renderColors` and `runColors` in `src/output/export/export.zig`; for HDR `Compare` there, and `Colors` in `src/output/export/gain.zig` |

The finish exists for the GPU and for the CPU, and both have to agree; see [what has to stay in sync](development.md#what-has-to-stay-in-sync). [Development](development.md#how-some-of-it-works) tells more about why some of it is as it is.
