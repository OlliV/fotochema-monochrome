# Fotochema Monochrome

A photo editor for film and digital pictures, in monochrome and in color. For macOS.

It began as an editor for black-and-white negatives scanned with a camera, and now works with all of these:

| | Monochrome | Color |
|---|---|---|
| **Film**, scanned with a camera | Negatives and positives | Negatives and slides |
| **Digital**, straight from the camera | Black and white mixed from red, green, and blue | Full color |

Each has [tools of its own](docs/guide.md#which-tools-there-are): paper grades and toning for monochrome, the color head of an enlarger for color film, and kelvin and tint for digital color.

![The editor with a scanned negative of a plaster head: file browser on the left, scopes and grading controls on the right](docs/images/screenshot.jpg)

Edits are saved next to the pictures, and the pictures themselves are never changed.

![The editor with a digital picture in color: vectorscope, parade, and the wheels for lift, gamma, and gain on the right](docs/images/color.jpg)

*In color, the scopes and the grading controls change too. This one shows a generated scene.*

## Key features

- Digital photo and film scan support
- **[Negatives and positives](docs/guide.md#negatives-and-positives)**: film base and range are measured for you. For color negatives the orange mask is taken away and the colors are balanced, ready to be fine-tuned with cyan, magenta, and yellow as in the darkroom.
- **[From RAW to monochrome](docs/guide.md#raw-to-monochrome)** without demosaicing for black-and-white film, so every photosite counts.
- **[Whole rolls](docs/guide.md#working-on-many-pictures)**: rate and compare in a grid, and use presets and versions. Monochrome negatives can be measured together, and their exposure and development judged.
- **Import from [Lightroom Classic](docs/guide.md#importing-from-lightroom-classic) and [Capture One](docs/guide.md#importing-from-capture-one)**: bring over stars, crops, white balance, and roughly the look of your edits. Film converted with Negative Lab Pro comes along from Lightroom too.
- **[Darkroom-style grading](docs/guide.md#tools-for-monochrome)** in monochrome: test strips, paper grades, and split grade, a curve in zones, and toning.
- **[Color grading](docs/guide.md#tools-for-color)**: wheels for lift, gamma, and gain, saturation and color boost, a roll-off for highlights like that of film, and a curve for each channel, with a [parade and a vectorscope](docs/guide.md#scopes-for-color). Colors are worked out in [Fotochema Wide Gamut](docs/pipeline_color.md#the-wide-space) (FWG).
- **[Traditional and AI Noise reduction](docs/guide.md#noise-reduction)** for digital pictures in color. It measures the noise in the RAW file and picks its settings by itself.
- **[Masks](docs/guide.md#masks)** with a grade of their own, which can be limited to some tones or, in color, to some hues and saturations.
- **[Adobe's profiles](docs/guide.md#process-and-camera-profiles)**: camera profiles (`.dcp`) and the color tables of Lightroom profiles (`.xmp`) for digital color, and [lens profiles](docs/guide.md#lens-profiles) (`.lcp`) for every kind of picture. 3D LUTs (`.cube`) work too, and a [color chart](docs/guide.md#matching-a-color-chart) makes a profile for your own camera and light.
- **[Repairs](docs/guide.md#healing-dust-and-scratches)** that find dust and scratches for you, and even out patches. In digital color, they also take away the colored bands of moiré, and AI can fill in what you paint over. On monochrome film they also take care of drying marks, chemical spills, and mottle from backing paper.
- **[Corrections for both lenses](docs/guide.md#correcting-two-lenses)**, the one that scanned the film and the one that took the picture, with lens profiles or by hand. [Flat fields](docs/guide.md#flat-field) even out the light panel.
- **[Stitching](docs/guide.md#stitching-panoramas) and [focus stacking](docs/guide.md#focus-stacking)**: join overlapping pictures into a panorama, or pictures with different focus into one that is sharp from front to back. The result is a new DNG, edited like a RAW.
- **[Proofing](docs/guide.md#proofing-for-paper) and [printing](docs/guide.md#printing)**: see a picture as it will look on paper, also with the profile of a printer, and print contact sheets or single prints.
- **[Export](docs/guide.md#export)** to 16-bit TIFF, JPEG XL, and JPEG, in greyscale, sRGB, or Display P3, with [metadata](docs/guide.md#metadata) for the film, camera, and lens that took the picture.
- **[Works with AI assistants](docs/guide.md#working-with-an-assistant)** over MCP: Claude, or another assistant that takes MCP servers, can see, measure, and edit pictures in the window you have open. It is off until you turn it on, and your own edits are kept.

## Cameras and scanners

Pictures are RAW files: from nearly any camera with a Bayer sensor, from monochrome cameras, or from film scanners through VueScan, SilverFast, or Nikon Scan. TIFF files open too. Color needs a camera with a Bayer sensor, or a scan or TIFF in color. Fujifilm X-Trans, Sigma Foveon, and JPEG are not supported for now. [Cameras and scanners](docs/guide.md#cameras-and-scanners) has the details.

## Other hardware

None of this is needed, but the app can use it:

- **[Color panel](docs/guide.md#a-color-panel)**: the DaVinci Resolve Micro Color Panel from Blackmagic Design, over USB or Bluetooth. Its knobs, rings, trackballs, and keys work on the *Edit* page.
- **Pen tablets and pen displays**, such as the Wacom One: paint [masks](docs/guide.md#masks) with the pressure of the pen, and erase with its eraser.
- **[A second screen](docs/guide.md#full-screen)**: the picture alone on one, a pen display for example, and the controls on the other.
- **HDR screens**, such as those of a MacBook Pro, show highlights brighter than white in pictures with [HDR](docs/guide.md#hdr) on: in monochrome, and in color from negatives, slides, and digital cameras.
- **[Video monitors](docs/guide.md#a-video-monitor)**: a reference monitor or television, also in HDR, through a Blackmagic UltraStudio or DeckLink device. The app has to be [built with their SDK](docs/development.md#with-video-output) for this.

## Installing

There is no ready-made download yet, so your Mac builds the app itself. You don't need to know anything about programming: copy a few lines into Terminal and wait. You need macOS 15 or later and an internet connection.

Open **Terminal** (press ⌘Space, type `Terminal`, press Return). Then do the steps in order: paste the line, press Return, and wait for it to finish before going on.

**1. Install Apple's command line tools.** A window opens; click *Install* and wait until it says it is done. If Terminal says they are already installed, go on to the next step.

```bash
xcode-select --install
```

**2. Install [mise](https://mise.jdx.dev)**, a small tool that fetches what the build needs. You can ignore what it says about activating it.

```bash
curl https://mise.run | sh
```

**3. Download Fotochema Monochrome** into a folder in your home folder.

```bash
git clone https://github.com/OlliV/fotochema-monochrome.git ~/fotochema-monochrome
```

**4. Build and install it.** If it asks whether you trust the folder's `mise.toml`, answer yes. The first time takes a few minutes.

```bash
cd ~/fotochema-monochrome && ~/.local/bin/mise install && ~/.local/bin/mise run install
```

*Fotochema Monochrome* is now in your Applications folder, and opens like any other app.

### Updating

Quit the app, then paste this into Terminal:

```bash
cd ~/fotochema-monochrome && git pull && ~/.local/bin/mise install && ~/.local/bin/mise run install
```

### Removing

Move *Fotochema Monochrome* from Applications to the Trash, and the `fotochema-monochrome` folder in your home folder too. Your pictures and the edits saved next to them stay where they are. If you set up Claude to work with the app, remove the extension in Claude’s settings as well.

## User guide

The [user guide](docs/guide.md) explains every tool. It is in the app too, under *Help › Fotochema Monochrome Help*.

## Development

To show pictures on a video monitor through a Blackmagic UltraStudio or DeckLink device, the app has to be built with their SDK, which you supply as the folder `DeckLink_SDK`: see [With video output](docs/development.md#with-video-output).

[docs/development.md](docs/development.md) is for working on the app itself: building, testing, and where things are.

## Licence

Copyright (C) 2026-2027 Olli Vanhoja

GNU General Public License, version 3; see [LICENSE.txt](LICENSE.txt).

LibRaw is used under the LGPL 2.1, libjxl, Highway, and skcms under BSD licences, and Brotli under the MIT licence.
