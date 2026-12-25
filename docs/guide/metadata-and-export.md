# Metadata and export

**Metadata.** *Metadata…* (<kbd>Cmd</kbd>+<kbd>Shift</kbd>+<kbd>I</kbd>) opens a small window for what a scan can't know: camera, lens, film, ISO, exposure, date, GPS location, caption, creator and copyright. Exported files contain what is in this window and nothing about the camera that copied the negative. If the RAW is the original, *Copy from RAW* takes over what it says. *Copy from Taking lens* fills in the lens from the profile chosen there, with its maker and focal length if they are known; a zoom leaves the focal length to you. Lenses are suggested from the lens profiles, and everything typed before is suggested again, as is what your default settings and presets fill in, but any text will do. Nothing changes until *OK*, and *Cancel* (<kbd>Esc</kbd>) gives up all of it; until then the picture can be zoomed but not edited. Dates can be partial (`1998-10`), and locations can be pasted from a map as decimals or degrees. All of it belongs to the edit: it can be undone, copied, pasted and saved in presets. *Save as Default…* with only *Creator and copyright* ticked puts your copyright on every picture without saved edits. The export dialog has checkboxes to leave out the camera and caption, the location or the copyright. The film is also written as a keyword, so that Lightroom and others can search for it.

![The Metadata window, with fields for the camera, lens, film, exposure, description and copyright](../images/metadata.jpg)

**Where exports go.** One picture or many, exporting starts with the same window. *Export to* is a folder chosen afterwards, the folder of each RAW, or one folder kept with the settings. *Put in subfolder* adds a folder inside it, made if it isn't there, such as `Exports` next to each roll. *File name* is a pattern: text of your own, with names in braces that stand for something of the picture.

| Pattern | Becomes |
|---|---|
| `{name}` | File name of the RAW, `B0002669` |
| `{folder}` | Name of the RAW's folder, such as the roll |
| `{seq}`, `{seq:3}` | Its number in this export, `7` or `007` |
| `{version}` | Number of the version |
| `{date}`, `{year}` | Date taken, from *Metadata…* |
| `{film}`, `{camera}`, `{title}` | The same, from *Metadata…* |

*Insert* adds them for you, and the line below shows what the first picture will be called. `{folder}_{seq:3} {film}` gives `Roll 12_007 HP5 Plus.jpg`. When a name has nothing to put in, the space or dash after it goes too, and a name that comes out empty is the RAW's. A picture with several versions gets `-v2` and so on unless the pattern has `{version}`. *If it exists* says what happens when a file of that name is there: a number is added to the new one, it is replaced, or the picture is skipped. Pictures of one export never replace each other.

![The export window: where files go, the file name and what the first one will be called, then format, quality, colour, size, sharpening and metadata](../images/export.jpg)

**Export.** 16-bit TIFF, 16-bit JPEG XL (lossy or lossless) and 8-bit JPEG. *Size* sets the long or short edge, megapixels or percent, and never enlarges unless told to. *Sharpen for* a screen, matte or glossy paper comes last, at the final size, and is separate from the sharpening in the edit. The *Preset* menu in the window keeps all of its choices under a name, *Where files go* as well as *Files*; the three presets that come with the app set only *Files*, and the line under the menu says which kind is chosen. After changing a preset's settings, *Update* saves them into it. *Save as Preset…* needs a name no preset has. Presets are files in the same folder as the other presets. Files are greyscale, with a single channel and the sRGB tone curve. Only a picture with toning becomes an RGB file, in sRGB; *Colour: Always greyscale* leaves the toning out instead. At full size, without straightening, perspective or distortion correction, pixels are copied without interpolation.

**Settings.** *Fotochema Monochrome › Settings…* (<kbd>Cmd</kbd>+<kbd>,</kbd>) holds what applies to the whole app rather than to one picture. *General* has the extra folder of lens profiles, and whether measuring a roll asks each time, shares the film base and range, or only the film base, which way the film runs in the holder, along the long or the short side of the scan, for *Find* under *Heal*, and how many steps the test strip starts with and how far apart. *Export* has what the export window starts with, including where files go and how they are named; each export also keeps what it used for the next one.

**Copying a preview.** *Edit > Copy Preview* puts the picture on the clipboard as you see it, ready to paste into a message or document, without exporting a file. It is always the whole crop, at up to 2048 pixels on the long side, whatever the zoom, and without outlines. Tools hidden with the eye are left out, as on the screen. *Compare*, *Proof* and its warnings, clipping and zones, and masks shown in red are all in the copy when they are on; the zone under the pointer is not. It carries no metadata.
