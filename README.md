# Fotochema Monochrome

A photo editor for black-and-white negatives scanned with a camera. For macOS.

![The editor with a scanned negative of a plaster head: file browser on the left, scopes and grading controls on the right](docs/images/screenshot.jpg)

Edits are saved next to the scans, and the scans themselves are never changed.

## Key features

- **[From RAW to monochrome](docs/guide.md#raw-to-monochrome)** without demosaicing, so every photosite counts.
- **[Darkroom-style grading](docs/guide.md#grading)**: test strips, paper grades, and split grade, a curve in zones, masks, and toning.
- **[Repairs](docs/guide.md#dust-and-scratches)** that find dust, scratches, and drying marks for you, and even out chemical spills, patches, and mottle from backing paper.
- **[Corrections for both lenses](docs/guide.md#two-lenses)**, the one that scanned the film and the one that took the picture, with Adobe lens profiles or by hand. [Flat fields](docs/guide.md#flat-field) even out the light panel.
- **[Whole rolls](docs/guide.md#working-on-many-pictures)**: rate and compare in a grid, measure the frames together, judge exposure and development, and use presets and versions.
- **[Proofing](docs/guide.md#proofing-for-paper) and [printing](docs/guide.md#printing)**: see a picture as it will look on paper, and print contact sheets or single prints.
- **[Export](docs/guide.md#export)** to 16-bit TIFF, JPEG XL, and JPEG, with [metadata](docs/guide.md#metadata) for the film, camera, and lens that took the picture.
- **[Works with AI assistants](docs/guide.md#working-with-an-assistant)** over MCP: Claude, or another assistant that takes MCP servers, can see, measure, and edit pictures in the window you have open. It is off until you turn it on, and your own edits are kept.

## Cameras and scanners

Scans have to be RAW files: from nearly any camera with a Bayer sensor, from monochrome cameras, or from film scanners through VueScan, SilverFast, or Nikon Scan. Fujifilm X-Trans, Sigma Foveon, JPEG, and TIFF are not supported for now. [Cameras and scanners](docs/guide.md#cameras-and-scanners) has the details.

## Other hardware

None of this is needed, but the app can use it:

- **[Color panel](docs/guide.md#a-color-panel)**: the DaVinci Resolve Micro Color Panel from Blackmagic Design, over USB or Bluetooth. Its knobs, rings, trackballs, and keys work on the *Edit* page.
- **Pen tablets and pen displays**, such as the Wacom One: paint [masks](docs/guide.md#masks) with the pressure of the pen, and erase with its eraser.
- **[A second screen](docs/guide.md#full-screen)**: the picture alone on one, a pen display for example, and the controls on the other.
- **HDR screens**, such as those of a MacBook Pro, show pictures with [HDR](docs/guide.md#hdr) on brighter than white.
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

Move *Fotochema Monochrome* from Applications to the Trash, and the `fotochema-monochrome` folder in your home folder too. Your scans and the edits saved next to them stay where they are. If you set up Claude to work with the app, remove the extension in Claude’s settings as well.

## User guide

The [user guide](docs/guide.md) explains every tool. It is in the app too, under *Help › Fotochema Monochrome Help*.

## Development

To show pictures on a video monitor through a Blackmagic UltraStudio or DeckLink device, the app has to be built with their SDK, which you supply as the folder `DeckLink_SDK`: see [With video output](docs/development.md#with-video-output).

[docs/development.md](docs/development.md) is for working on the app itself: building, testing, and where things are.

## Licence

Copyright (C) 2026 Olli Vanhoja

GNU General Public License, version 3; see [LICENSE.txt](LICENSE.txt).

LibRaw is used under the LGPL 2.1, libjxl, Highway, and skcms under BSD licences, and Brotli under the MIT licence.
