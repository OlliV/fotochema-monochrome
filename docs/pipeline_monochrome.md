# The pipeline in monochrome

How a scan becomes a picture, and what runs where. Blue is the CPU, orange the GPU, grey is data.

The slow, rarely changing work is done on the CPU, over the whole scan. What the controls change most of the time is only a few numbers and small tables, which the GPU applies to every pixel each time it draws. Exports go through the same steps on the CPU alone, with the same tables.

It is for both modes in monochrome, film and digital. [Color](pipeline_color.md) has a pipeline of its own.

## On the screen

```mermaid
flowchart TB
    raw[("RAW file")]
    edit[("Edit<br/>from the .fcm sidecar")]

    subgraph cpu1["CPU, whole scan, all cores"]
        decode["Decode<br/>LibRaw"]
        light["Flat field, color error,<br/>to monochrome,<br/>vignetting"]
        mottle["Even out mottle"]
        heal["Repairs"]
        dust["Find dust or drying marks<br/>only when asked"]
        decode --> light --> mottle --> heal
        heal -.-> dust
        dust -. "marks you keep" .-> heal
    end

    trans[("Light through the film<br/>full size, 16-bit float")]

    subgraph cpu2["CPU, prepared from it"]
        layers["Detail layers<br/>full and 1/4 size"]
        guide["Tones without grain<br/>1/4 size, only if<br/>a mask or HDR<br/>goes by them"]
        proxy["Small copy<br/>1/8 size"]
    end

    subgraph cpu3["CPU, prepared from the edit"]
        curves["Tone tables<br/>inversion, paper grade,<br/>grade, curve,<br/>one for each mask"]
        raster["Masks drawn<br/>at 1/4 size,<br/>limited to<br/>their tones"]
        tint["Toning table,<br/>and one as in print"]
        view["Frame, zoom, vignette<br/>as a few numbers"]
    end

    subgraph gpu["GPU, every visible pixel, every frame"]
        place["Find the place<br/>in the scan"]
        sample["Sample the light<br/>from texture and mipmaps"]
        detail["Sharpen, blur, texture,<br/>clarity, dehaze"]
        fog["Remove fogging"]
        tone["Tone, with masks"]
        edges["Vignette"]
        toning["Toning,<br/>or as in print;<br/>clipping or zones;<br/>HDR"]
        ui["Interface on top"]
        place --> sample --> detail --> fog --> tone --> edges --> toning --> ui
    end

    scopes["Histogram<br/>and waveform"]
    screen(["Screen"])

    raw --> cpu1
    heal --> trans
    trans --> cpu2
    guide --> raster
    guide -- "HDR" --> toning
    edit --> cpu3
    trans -- "upload" --> sample
    view --> place & edges
    layers --> detail
    raster --> detail & fog & tone
    curves --> tone
    tint --> toning
    proxy & curves --> scopes
    scopes --> ui
    ui --> screen

    classDef cpu fill:#cfe2f7,stroke:#2f6da8,color:#0b2c4a
    classDef gpu fill:#fbdcb8,stroke:#b8671a,color:#4a2706
    classDef data fill:#e4e4e4,stroke:#777777,color:#222222
    class decode,light,mottle,heal,dust,layers,guide,proxy,curves,raster,tint,view,scopes cpu
    class place,sample,detail,fog,tone,edges,toning,ui gpu
    class raw,edit,trans,screen data
    classDef group fill:none,stroke:#888888,stroke-dasharray:4 3
    class cpu1,cpu2,cpu3,gpu group
```

The histogram and waveform go through the same tone, with masks, detail, and vignette, but on the small copy. The test strip only shifts the light before *Tone, with masks* in each of its bands, or for paper grades has tone tables of its own for each, made on the CPU while it is shown; both only on the screen: the scopes, exports, and thumbnails never see it. The interface is laid out on the CPU as a list of simple shapes.

*Find* looks at the light with the repairs so far, at 1/2 to 1/16 size, and only lists marks. Nothing changes until you repair them; then they are repairs like any other, made one after the other, as each may copy from the ones before. Exports only see the repairs. It goes on in a thread of its own, on a copy of the light, as for spills it takes many seconds; repairs made meanwhile don't matter to it, but any other change to the light stops it.

Opening a file happens on a worker thread. While editing, the CPU steps run on the main thread, with the large ones split over all cores.

*Before and after* has a second set: a tone table of its own, and a texture of its own if the light differs. It gets no detail, masks, vignette, or toning.

*Proof* replaces the toning table by one that has the paper in it too, made from the toning and the profile. With *Before and after* on as well, both sides are the edited picture, the left without the paper. Exports know nothing of it.

*HDR* comes last and brightens what is denser than the light tones, by the density without grain. It is left out while proofing. Scopes know nothing of it. For JPEG exports, `Shine` in `src/pipeline/monochrome/develop.zig` works out the brightening by density for each place of the scan, and `Brighten` in `src/output/export/reframe.zig` makes a second picture in HDR from the finished one after cropping. Both are resized, and their difference becomes the gain map. JPEG XL files have none of this unless asked for: either the gain map, or the finished picture with it applied (`Map.apply` in `src/output/export/gain.zig`), so that the file is in HDR itself.

## Exporting

All of it on the CPU, on a worker thread, with the large steps split over all cores and done several pixels at a time. It starts again from the decoded RAW, at full size, and develops only the part of it that the crop reads from. The order differs from the viewer in one way: tones are finished before the picture is turned and straightened, because interpolating light instead leaves halos in dense film.

```mermaid
flowchart TB
    source[("Decoded RAW and Edit")]
    light["Light through the film<br/>as for the screen<br/>16-bit float"]
    tones["Detail, fog, and tone<br/>with masks<br/>32-bit float"]
    frame["Crop, turn, straighten,<br/>perspective, distortion,<br/>then vignette<br/>16-bit integer, grey"]
    size["Resize"]
    sharpen["Sharpen for<br/>screen or paper"]
    toned{"Toned?"}
    rgb["Toning<br/>16-bit integer, RGB"]
    encode["Encode and add metadata<br/>TIFF, JPEG: ImageIO<br/>JPEG XL: libjxl"]
    file(["File"])

    source --> light --> tones --> frame --> size --> sharpen --> toned
    toned -- "yes, unless always greyscale" --> rgb --> encode
    toned -- "no: stays one channel" --> encode
    encode --> file

    classDef cpu fill:#cfe2f7,stroke:#2f6da8,color:#0b2c4a
    classDef data fill:#e4e4e4,stroke:#777777,color:#222222
    class light,tones,frame,size,sharpen,toned,rgb,encode cpu
    class source,file data
```

Printing, of contact sheets and single pictures, takes each picture through the same steps, up to toning, at the size of its box on the paper and 300 pixels per inch. Instead of a file, the pixels go into a PDF made with Core Graphics, and a copy at most 512 pixels across goes to the GPU to show the sheet on the screen.

Thumbnails are made on the CPU too: from the 1/8 copy, or to begin with from the preview inside the RAW, which is quicker. They stay grey, and the GPU applies the toning when it draws them.

## What a change costs

Opening a file goes on in a thread that tells how far it has got through `document.Opening`: most of it is LibRaw going through the file, which is read into memory first, then come the repairs. A file that is still in the cloud is downloaded by the first read, so until then there is only what macOS tells about the download (`fc_download_share`), or nothing.

Other files may be decoded meanwhile: for thumbnails, exports, prints, pasting, and the flat field, each on a thread of its own. So nothing in LibRaw may be shared between files, which is why it is never built with `LIBRAW_NOTHREADS`.

LibRaw knows DNGs compressed as JPEG XL but leaves decoding them to others. Those with red, green, and blue at every pixel, such as the panoramas of Lightroom, are decoded by `read_jxl` with libjxl, a tile on each thread. They were compressed with a curve, which the file has as a `MapPolynomial` in `OpcodeList2`. That is undone at once, so everything after it sees light at 16 bits. The transparency mask, which says what part of a panorama has a picture, is not read.

Pictures more than 16384 pixels wide or high are made smaller at the end of `fc_raw_open`, before anything else sees them; see [Large pictures](development.md#how-some-of-it-works).

An ordinary TIFF is read by ImageIO instead and converted by its color profile to linear light in Rec. 2020 at 16 bits, or to one channel if it is grey. `fc_tiff_kind` tells it from a camera's RAW in a `.tif` by the directories in the file, as LibRaw would take some finished pictures for RAWs. In monochrome its colors are mixed when it is opened.

Repairs that take longer than a tenth of a second are made between redraws, with their progress at the bottom of the window: `Document.renderSome` when they are made again, `mendSome` when what was found is repaired. Until the last one is made, the screen keeps the picture from before.

| Change | Done again on the CPU | Sent to the GPU |
|---|---|---|
| Zoom, pan | Nothing | A few numbers |
| Toning | Toning table, and proof table while proofing | 256 colors, or twice that |
| Proofing, its paper | Proof table | 256 colors |
| Crop, rotation, perspective, distortion | Scopes | A few numbers |
| The box that the scopes measure | Scopes | Nothing |
| HDR | Nothing; tones without grain the first time | A few numbers; those tones the first time |
| Vignette | Tone tables, scopes | A few numbers, and the tables |
| Grade, point curve, film base, and range | Tone tables, scopes | Tables of 4096 values |
| Mask: its grade | Tone tables, scopes | The same |
| One of the Smart looks, which are masks; see [the pipeline in color](pipeline_color.md#smart-looks) | Tone tables, scopes | The same, and the first time that mask |
| Mask: its shape, strokes, or tones | That mask, scopes; tones without grain the first time | That mask |
| Film base and range, with masks limited to some tones | Also those masks | Also those masks |
| Texture, clarity, dehaze, sharpening, and blur amounts | Tone tables, scopes; layers the first time | A few numbers; layers the first time |
| Sharpening or blur radius | Nothing | That layer, which the GPU makes itself |
| Mottle, while dragging its slider | Finding it, the first time | A few numbers; the mottle, as a small texture, the first time |
| Mottle, on release | All repairs, small copy, layers in use, scopes; tones without grain and the masks that go by them | Everything |
| Repair | The film around it, small copy, layers in use, scopes; tones without grain and the masks that go by them | That part of the scan, the layers, and those masks |
| Hiding repairs, showing them again, undo, and redo of them | Copying film back; the rest as for a repair | As for a repair |
| Find fog and bands | The search; then as for new masks | Those masks, tables |
| Find dust or drying marks, its sensitivity, leaving a mark alone | The search, only for the first of these | The outlines |
| Channel mix, white balance, flat field, vignetting of either lens, lateral color error | Everything except decoding | Everything |

## Where to find it

| Step | Code |
|---|---|
| Decode | `src/resources/raw/libraw_shim.cpp`, with `src/resources/raw/jxl_tile.cpp` for DNGs in JPEG XL, `src/resources/raw/shrink.cpp` for large pictures, and `src/resources/raw/tiff.m` for ordinary TIFFs |
| Light through the film | `Source.render` and `Source.flatten` in `src/resources/sensor/source.zig`, called by `Document.renderAs` |
| Evening out mottle | `find` and `apply` in `src/pipeline/monochrome/mottle.zig`, called by `Document.evenOut` and by `render` in `src/output/export/export.zig` |
| Repairs | `apply` in `src/pipeline/repair/heal.zig`, in `src/pipeline/repair/drying.zig` for drying marks, `src/pipeline/repair/spill.zig` and `src/pipeline/repair/edge.zig` for spills, and `src/pipeline/repair/patch.zig` for patches |
| Finding dust, drying marks, or spills | `find` in `src/pipeline/repair/dust.zig`, `src/pipeline/repair/residue.zig`, or `src/pipeline/repair/stains.zig`, `Document.addHeals` to repair it |
| Smart looks | `src/pipeline/smart_looks/looks.zig`, `src/pipeline/smart_looks/finder.zig`, `Edit.drawn` in `src/document/edits/edit.zig` |
| Finding fog and bands, taking fog away | `find` and `clear` in `src/pipeline/monochrome/fog.zig` |
| Small copy | `Proxy` in `src/resources/sensor/proxy.zig` |
| Detail layers | `Layers` in `src/pipeline/detail/layers.zig`; `fc_make_layer` in `src/platform/gpu.m` makes the full-size ones for the screen |
| Tones without grain | `Guide` in `src/pipeline/detail/detail.zig`, read by `Reading` in `src/pipeline/masks/masks.zig` |
| Tone tables, masks | `Curves` in `src/pipeline/monochrome/curves.zig`, `Raster` in `src/pipeline/masks/raster.zig`, `Lut` in `src/pipeline/tone/tone.zig` |
| Vignette | `Field` in `src/pipeline/tone/vignette.zig` |
| Toning | `Table` in `src/pipeline/monochrome/toning.zig`, in the wide space of `src/core/color_science/fwg.zig` and fitted into sRGB |
| Proofing | `Table` in `src/output/print/proof.zig`, `fc_proof` in `src/platform/papers.m` |
| HDR | `src/pipeline/tone/hdr.zig`, `brightened` in `src/platform/shaders.metal` |
| Deciding what to do again | `App.refresh` in `src/app/refresh.zig` |
| Video monitor | `video_yuv` and `video_rgb` in `src/platform/shaders.metal`, `sendVideo` in `src/platform/gpu.m` |
| GPU | `image_fragment` in `src/platform/shaders.metal`; uploads in `src/platform/gpu.m` |
| Scopes | `Scopes` in `src/pipeline/analysis/scopes.zig` |
| Thumbnails | `src/app/browser/thumbnail.zig` |
| Export | `run` in `src/output/export/export.zig` |

Some steps exist twice, for the GPU and for the CPU, and have to agree; see [what has to stay in sync](development.md#what-has-to-stay-in-sync).
