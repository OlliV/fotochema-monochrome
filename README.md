# Fotochema Monochrome

A photo editor for black-and-white negatives scanned with a camera. For macOS.

![The editor with a scanned negative of a plaster head: file browser on the left, scopes and grading controls on the right](docs/images/screenshot.jpg)

Edits are saved next to the scans, and the scans themselves are never changed.

## Cameras and scanners

Scans have to be RAW files: from nearly any camera with a Bayer sensor, from monochrome cameras, or from film scanners through VueScan, SilverFast or Nikon Scan. Fujifilm X-Trans, Sigma Foveon, JPEG and TIFF are not supported for now. [Cameras and scanners](docs/guide/cameras.md) has the details.

## Installing

There is no download yet, so the app is built on your Mac. That needs macOS 15, [mise](https://mise.jdx.dev) and the Xcode command line tools. The first build takes a couple of minutes.

```bash
mise install
```

```bash
mise run install
```

This puts *Fotochema Monochrome* in Applications.

## User guide

The [user guide](docs/guide/README.md) explains every tool. The same pages are in the app, under *Help › Fotochema Monochrome Help*.

## Development

[docs/development.md](docs/development.md) is for working on the app itself: building, testing and where things are.

## Licence

Copyright (C) 2026 Olli Vanhoja

GNU General Public License, version 3; see [LICENSE.txt](LICENSE.txt).

LibRaw is used under the LGPL 2.1, libjxl, Highway and skcms under BSD licences, and Brotli under the MIT licence.
