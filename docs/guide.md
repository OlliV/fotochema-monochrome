# Fotochema Monochrome Help

Fotochema Monochrome edits, prints, and exports pictures on film that were scanned with a camera, and digital pictures straight from one. Both can be in monochrome or in color, and film can be negative or positive. A picture starts as what its file was made to be: digital if it comes from a camera, film if it comes from a film scanner, and in color if the file has colors. For film scanned with a camera, choose *Film* above the tools. Edits are saved next to the pictures, and the pictures themselves are never changed.

**Getting started**

- [Cameras and scanners](#cameras-and-scanners)
- [Finding your way](#finding-your-way)
  - [Side panel](#side-panel)
  - [File browser](#file-browser)
  - [Searching all rolls](#searching-all-rolls)
  - [Right-click menus](#right-click-menus)
  - [Rating and culling](#rating-and-culling)
  - [Before and after](#before-and-after)
  - [Full screen](#full-screen)
  - [Clipped shadows and highlights](#clipped-shadows-and-highlights)
  - [Measuring an area](#measuring-an-area)
- [Four kinds of pictures](#four-kinds-of-pictures)
  - [Film or digital](#film-or-digital)
  - [Monochrome or color](#monochrome-or-color)
  - [Which tools there are](#which-tools-there-are)
  - [Switching between kinds](#switching-between-kinds)
  - [Making pictures start as film](#making-pictures-start-as-film)

**Tools that several kinds of pictures have**

- [Tools for every picture](#tools-for-every-picture)
  - [Flat field](#flat-field)
  - [Lens profiles](#lens-profiles)
  - [Frame and crop](#frame-and-crop)
  - [Perspective](#perspective)
  - [Demosaicing and cleaner edges](#demosaicing-and-cleaner-edges)
  - [Grade](#grade)
  - [Test strip](#test-strip)
  - [Point curve](#point-curve)
  - [Presence and detail](#presence-and-detail)
  - [Smart looks](#smart-looks)
  - [Masks](#masks)
  - [Limiting a mask to tones](#limiting-a-mask-to-tones)
  - [Vignette](#vignette)
  - [HDR](#hdr)
  - [Healing dust and scratches](#healing-dust-and-scratches)
  - [Lighter and darker patches](#lighter-and-darker-patches)
- [Tools for film](#tools-for-film)
  - [Negatives and positives](#negatives-and-positives)
  - [Cropping to the film](#cropping-to-the-film)
  - [Correcting two lenses](#correcting-two-lenses)
  - [Finding the distortion of a lens](#finding-the-distortion-of-a-lens)
  - [Measuring a roll](#measuring-a-roll)
- [Tools for digital pictures](#tools-for-digital-pictures)
  - [White point](#white-point)
  - [Shifted lenses](#shifted-lenses)
- [Tools for monochrome](#tools-for-monochrome)
  - [Paper grades](#paper-grades)
    - [A test strip of grades](#a-test-strip-of-grades)
  - [Toning](#toning)
  - [Zones](#zones)
- [Tools for color](#tools-for-color)
  - [Color wheels](#color-wheels)
  - [Saturation and hue](#saturation-and-hue)
  - [Roll-off of highlights](#roll-off-of-highlights)
  - [Curves for single colors](#curves-for-single-colors)
  - [Film look](#film-look)
  - [Color slices](#color-slices)
  - [Presence and detail in color](#presence-and-detail-in-color)
  - [Masks in color](#masks-in-color)
  - [Limiting a mask to colors](#limiting-a-mask-to-colors)
  - [Scopes for color](#scopes-for-color)

**Tools that only one kind has**

- [Tools for monochrome film](#tools-for-monochrome-film)
  - [RAW to monochrome](#raw-to-monochrome)
  - [Fog and bands at the edges](#fog-and-bands-at-the-edges)
  - [Drying marks](#drying-marks)
  - [Spills](#spills)
  - [Mottle from backing paper](#mottle-from-backing-paper)
  - [Exposure and development](#exposure-and-development)
- [Tools for color film](#tools-for-color-film)
  - [Color film step by step](#color-film-step-by-step)
  - [Color head](#color-head)
  - [Setting black and white points by hand](#setting-black-and-white-points-by-hand)
  - [Measuring a roll in color](#measuring-a-roll-in-color)
  - [HDR for color film](#hdr-for-color-film)
- [Tools for monochrome digital pictures](#tools-for-monochrome-digital-pictures)
  - [Mixing colors to monochrome](#mixing-colors-to-monochrome)
- [Tools for color digital pictures](#tools-for-color-digital-pictures)
  - [Digital color step by step](#digital-color-step-by-step)
  - [White balance](#white-balance)
  - [Process and camera profiles](#process-and-camera-profiles)
    - [Matching a color chart](#matching-a-color-chart)
    - [Make your own process](#make-your-own-process)
  - [Noise reduction](#noise-reduction)
  - [HDR for digital color](#hdr-for-digital-color)
  - [Moiré](#moiré)
  - [Healing with AI](#healing-with-ai)

**Working with your pictures**

- [Working on many pictures](#working-on-many-pictures)
  - [Saved edits](#saved-edits)
  - [Copy and paste](#copy-and-paste)
  - [Whole rolls of film](#whole-rolls-of-film)
  - [Presets](#presets)
  - [Versions](#versions)
  - [Stitching panoramas](#stitching-panoramas)
  - [Focus stacking](#focus-stacking)
  - [Importing from Lightroom Classic](#importing-from-lightroom-classic)
  - [Importing from Capture One](#importing-from-capture-one)
- [Proofing for paper](#proofing-for-paper)
- [Metadata and export](#metadata-and-export)
  - [Metadata](#metadata)
  - [What is written in the RAW](#what-is-written-in-the-raw)
  - [Export folders and file names](#export-folders-and-file-names)
  - [Export](#export)
  - [Copying a preview](#copying-a-preview)
- [Printing](#printing)
  - [Contact sheets](#contact-sheets)
  - [Single prints](#single-prints)

**The app itself**

- [Settings, devices, and assistants](#settings-devices-and-assistants)
  - [Settings](#settings)
  - [Folders for profiles](#folders-for-profiles)
  - [A video monitor](#a-video-monitor)
  - [A color panel](#a-color-panel)
  - [Working with an assistant](#working-with-an-assistant)
- [Keys](#keys)

## Cameras and scanners

The scans have to be RAW files, from a camera whose sensor is either of these:

- **Bayer**: red, green, and blue filters in a pattern that repeats every two photosites. This is what nearly all cameras have.
- **Monochrome**, with no color filters at all, such as the Leica Monochroms and the Pentax K-3 Mark III Monochrome.

Raw files from film scanners open too: the DNGs that VueScan and SilverFast write, and the NEFs of Nikon Scan. A scan starts as *Film*, and in *Color* if it was made in color. For black-and-white film that was scanned in color, choose *Monochrome* above the tools, which averages the colors. If the scanner also saved an infrared channel, to find dust by, the app leaves it out. Scanners turn the picture the right way round themselves, so a scan isn't mirrored when it is opened, unlike a negative copied with a camera. Where SilverFast or Nikon Scan say whether the film is a negative or a positive, a scan starts as that, also when the default says otherwise; other scans of slides need *Positive* in *Film*. A scanner evens out its own light and has no lens profile, so *Flat field* and *Scanning lens* aren't shown for scans, and are never pasted or applied between a scan and a picture from a camera.

**DNGs that have already been demosaiced**, which are also called linear, open as well. Lightroom writes them for panoramas, and some converters for any picture. They start as *Digital* and in *Color*, and have the white balance and the colors of the camera like any other RAW. They differ in a few ways:

- In *Monochrome* the three colors are averaged, as in a scan.
- Noise reduction works, but only the standard way, as the AI needs a file that wasn't demosaiced.
- Where the file says that the lens was corrected already, as in a panorama, no lens profile is used unless you turn it on.
- The parts of a panorama that no picture covered are black.
- A very large one is made smaller, as described below.

**TIFF files** open as well, whether another program, a scanner, or this app wrote them, in color or greyscale. They are finished pictures, so they differ a little from RAW files:

- A TIFF starts as *Digital*, and in *Color* if it has any, looking as it does elsewhere. Its color profile is respected, and one without a profile is taken for sRGB.
- The TIFFs of scanner programs are most often finished positives, so they start as *Digital* too. If the film is still a negative in the file, choose *Film*. Scans saved as RAW DNGs hold more, and are measured better, as a TIFF has usually had its tones changed already.
- In *Monochrome* its colors are mixed in fixed shares, mostly from green. To choose how, work in *Color* first.
- *Flat field* isn't shown, and no lens profile is used unless you turn it on, as the lens was most likely corrected before. Neither is pasted between TIFFs and RAW files.
- What was cut off at black or white when the TIFF was made can't be brought back.

Some early digital cameras, such as the Canon EOS D2000, named their RAW files `.tif`. The app looks inside and opens those as the RAW files they are.

Exports never replace an original. If a TIFF would get the name of the picture it is made from, of any picture that has edits or a rating, or of a camera's RAW, it gets a number instead, also when the export is set to replace files.

Not supported for now:

- Fujifilm's **X-Trans** sensors, which are in most of its X cameras. Fujifilm's GFX cameras and a few of its older X cameras have Bayer sensors, and their files open.
- Sigma's **Foveon** sensors.
- Reduced-size RAWs such as Canon's sRAW.
- JPEG files.
- DNGs compressed as JPEG XL that haven't been demosaiced, and those compressed as ordinary JPEG with some loss, as older versions of Lightroom wrote.
- RAW files more than 16384 pixels wide or high that haven't been demosaiced. Other pictures of that size are made smaller, see below.

RAW files of those kinds are listed in the browser, but say why when you open them.

**Very large pictures**, such as panoramas, are made smaller when they open if they are more than 16384 pixels wide or high: the longer side becomes 16384 pixels, and the shape stays the same. The app says so, and shows the size in the file at the top. Exports and prints are made from the smaller picture. The file itself isn't changed. This is the same on every Mac, so that edits fit wherever the picture is opened.

A file that was cut short, such as by a copy or download that didn't finish, often still opens. The app then says that it is incomplete, and what there is of the picture can be edited and exported. The missing part shows as if no light had come through the film, and *Auto* takes no notice of it. Now and then too little is left for a file to open at all. If you can, copy it again from where it came from.

Most formats are read, from Hasselblad's `.3fr` and Phase One's `.iiq` to Canon, Nikon, Sony, Pentax, Leica, and DNG. A brand-new camera may need a newer version of the app before its files open.

Other things that help:

- **The lens named in the file.** A lens profile is then found by itself. Adapted and manual lenses can still be corrected by choosing a profile by hand.
- **Unclipped highlights.** Expose so that the clearest part of the film, or the bare light for a flat field, stays below saturation.

## Finding your way

### Side panel

In the side panel, click a section’s heading to collapse it and drag the heading to move it. A red dot marks a collapsed section you have changed. Click the eye to see the picture without that tool, or hold it to do so for a moment. This is only for looking: exports, thumbnails, and saved edits are not affected, and using a hidden tool or opening another picture brings it back. Hiding *Frame* keeps the picture the right way up. Each mask in the list has an eye of its own that works the same way. The arrow next to a section's eye sets the whole tool back: *Frame* to the whole scan, but still the right way up, and *Heal* and *Masks* to none at all. It is faint while there is nothing to set back, and <kbd>Cmd</kbd>+<kbd>Z</kbd> undoes it. *View › Reset Panel Layout* restores the original arrangement.

Rest the pointer on a control or a section’s name in the side panel to read what it does, and which keys go with it. Press <kbd>?</kbd> for an overview of all keys. If you use a [color panel](#a-color-panel), its keys and knobs are on a second page there: click *Color panel* or press <kbd>→</kbd>.

On sliders, drag anywhere on the row, hold <kbd>Shift</kbd> for fine control, and double-click to reset.

### File browser

The panel on the left shows one folder: its subfolders, then its RAW files in number order. It follows whatever file you open, and *Open…* (<kbd>Cmd</kbd>+<kbd>O</kbd>) also takes a folder, without choosing a file in it. It notices files being added, and returns to the last folder at the next launch. Thumbnails come from the preview inside the RAW, inverted and cropped, so their tones are approximate until you have opened the file. A red dot by a name means there are saved edits. Files that are only in the cloud are marked and not downloaded until you open them.

### Searching all rolls

The field above the grid (<kbd>Option</kbd>+<kbd>Cmd</kbd>+<kbd>F</kbd>) finds pictures in many folders at once, by any words in their metadata and in the names of the files and folders: `hp5 rodinal 2024`, say, or `apx100`. Press <kbd>Return</kbd> to search. All words have to be there, in any order. Small and capital letters, spaces, and punctuation make no difference, so `apx100` also finds *APX 100*. The stars filter what was found.

The first time, choose a folder to search in, such as the one that all your rolls are in. The folders inside it are included. *Folders* adds more or takes one away, which leaves the files as they are.

Only pictures you have edited, rated, or rejected are found. If one has several versions, the metadata of the version in use counts. What was found can be rated, edited, exported, and printed like the pictures of one folder, and each has the name of its folder after its own. It stays there until the next search, even if you change it so that it no longer fits. *Clear* goes back to the folder.

There is no catalog to look after. The app reads the saved edits next to your pictures and only remembers what they said, to be quicker the next time. Saved edits that are only in the cloud are downloaded for this, which is little, but the pictures themselves are not.

### Right-click menus

Right-click a picture in the panel or the grid to show it in the Finder, copy its file name, rate or reject it, copy or paste settings, fill in its metadata, export it, or delete it or its edits. In the panel this works without opening the picture. In the grid, right-clicking one of several selected pictures applies to all of them. Folders can be shown in the Finder too.

### Rating and culling

*Grid* shows the whole folder, *Loupe* one picture at a time. The grid starts with the previews inside the RAWs and soon replaces them with the pictures as edited. Ratings of 0 to 5 stars are kept in the sidecar. The stars above the thumbnails filter by rating, in every view. Select several pictures to rate, delete, or export them together. Deleting always asks first and goes to the Trash: either the RAW with its sidecar, or only the sidecar, which holds the edits and the rating. For pictures in a cloud folder that may be the Trash of that service.

<kbd>X</kbd> rejects a picture, or all that are selected, and pressing it again keeps them. Rejected pictures are darkened and crossed but stay where they are, so you can go through a whole roll without anything moving. When you are done, *File › Delete Rejected Pictures…* moves all of them to the Trash at once, after asking. Those hidden by the rating filter are left alone. The mark is kept in the sidecar, apart from the rating.

![The grid: five scans of a roll in a row of thumbnails, one of them selected, with the folder on the left](images/grid.jpg)

### Before and after

*Compare* (<kbd>Y</kbd>) divides the picture by a line you can drag: before editing on the left, after on the right. Both have the same frame, polarity, flat field, and lens profile. Before has none of the rest: grade, film look, toning, vignette, repairs, and masks are off, and the film base and range are as first measured. In color it also has the white balance or color head, and the process, that the picture started with. It stays on while you edit or open other pictures, and is out of the way while cropping. While a tool is in use, drag the line by its knob.

![A statue in an arched niche, divided down the middle: the scan before editing on the left, the edited picture on the right](images/compare.jpg)

### Full screen

<kbd>Cmd</kbd>+<kbd>F</kbd> shows only the picture over the whole screen, and <kbd>Cmd</kbd>+<kbd>F</kbd> or <kbd>Esc</kbd> closes it. The window of the program stays as it was behind it, and other programs come in front as usual.

If you have several screens, *View › Full Screen Picture On* chooses which one the picture goes on. On another screen than the program it stays beside it: the controls are in the one window, and the picture alone in the other. Every tool works in both, so you can paint a mask on a pen display and set its grade on the main screen. Each window has its own zoom, and the pointer is shown at the same spot in both. The choice is kept, and while that screen is not connected the picture goes on the one with the program.

### Clipped shadows and highlights

*View › Show Clipping* (<kbd>J</kbd>) marks what is pure black in blue and pure white in red, the same parts that light the dots on the histogram. In color, red also marks where only one or two of red, green, and blue are full, as anything brighter is cut off there, and blue only what has no color left at all. The marks go by the same colors as the [scopes](#scopes-for-color), usually those of exports.

Clipping shows the picture's own tones, also while proofing, and on both sides of *Compare*. It is only for looking, like *Proof*: exports, thumbnails, and saved edits are not affected. In monochrome, [*Show Zones*](#zones) shows each zone as well.

### Measuring an area

The button with the eyedropper, *Measure area* (<kbd>S</kbd>), lets you drag a box on the picture, and all scopes then show only what is inside it: the histogram with its dots for clipping, the waveform, and in color the parade and the vectorscope. Their left and right edges are those of the box. Use it to see whether a face is neutral, or how much room a sky has left, without the rest of the picture in the way. The button is on the histogram in monochrome, and next to *Vectorscope* in color.

Drag the box to move it, or drag outside it for another one. <kbd>Enter</kbd> or <kbd>Esc</kbd> puts the tool away but keeps the box, so you can grade with other tools while watching that area. A click outside the box takes it away, and so does the button or <kbd>S</kbd> while the tool is in use. If you have put the tool away, press twice.

The box is only for looking: it isn't saved, and exports stay the same. It stays on the same part of the picture when you turn or flip it, and goes when you open another picture. Only what is inside the crop is measured. *Auto* in *Film* takes no notice of it.

## Four kinds of pictures

Each picture is either film or digital, and either monochrome or color. The two choices above the tools say which, and decide which tools there are.

### Film or digital

*Film* and *Digital*, above the tools, say what the camera took the picture of. *Film* is for negatives and slides, and is what files from film scanners start as. *Digital* is for pictures taken with the camera itself, and is what files from cameras start as. The app can't tell when a camera was used to copy film, so choose *Film* for those yourself, or [have them all start with it](#making-pictures-start-as-film).

### Monochrome or color

*Monochrome* and *Color*, beside them, say whether the picture keeps its colors. It starts in *Color* if the file has any. Scans from a film scanner can be in color as well, if the scanner saved all three colors. Files from monochrome sensors and scans in greyscale are always *Monochrome*.

### Which tools there are

| Tool | Film, monochrome | Film, color | Digital, monochrome | Digital, color |
|---|:---:|:---:|:---:|:---:|
| [*Flat field*](#flat-field) | ✓ | ✓ | ✓ | ✓ |
| [Lens profiles](#lens-profiles) | ✓ | ✓ | ✓ | ✓ |
| [*Frame*](#frame-and-crop), [*Perspective*](#perspective) | ✓ | ✓ | ✓ | ✓ |
| [*Grade*](#grade), [*Test strip*](#test-strip), [*Point curve*](#point-curve) | ✓ | ✓ | ✓ | ✓ |
| [*Presence*, *Detail*](#presence-and-detail) | ✓ | ✓ | ✓ | ✓ |
| [*Smart looks*](#smart-looks) | ✓ | ✓ | ✓ | ✓ |
| [*Masks*](#masks), also [limited to tones](#limiting-a-mask-to-tones) | ✓ | ✓ | ✓ | ✓ |
| [*Vignette*](#vignette) | ✓ | ✓ | ✓ | ✓ |
| [*HDR*](#hdr) | ✓ | ✓ | ✓ | ✓ |
| [*Dust*](#healing-dust-and-scratches) and [*Patches*](#lighter-and-darker-patches) in *Heal* | ✓ | ✓ | ✓ | ✓ |
| [Negative and positive](#negatives-and-positives), [*Crop to film*](#cropping-to-the-film) | ✓ | ✓ | | |
| [Two lenses](#correcting-two-lenses) | ✓ | ✓ | | |
| [Measuring a roll](#measuring-a-roll) | ✓ | ✓ | | |
| [*White point* in place of *Film*](#white-point) | | | ✓ | ✓ |
| [Shifted lenses](#shifted-lenses) | | | ✓ | ✓ |
| [Paper grades](#paper-grades) | ✓ | | ✓ | |
| [*Toning*](#toning) | ✓ | | ✓ | |
| [Zones](#zones) | ✓ | | ✓ | |
| [Color wheels](#color-wheels), [*Saturation*](#saturation-and-hue), [*Roll-off*](#roll-off-of-highlights) | | ✓ | | ✓ |
| [Curves for single colors](#curves-for-single-colors), [*Film look*](#film-look), [*Color slices*](#color-slices) | | ✓ | | ✓ |
| [*Limit to colors*](#limiting-a-mask-to-colors) in masks | | ✓ | | ✓ |
| [Parade and vectorscope](#scopes-for-color) | | ✓ | | ✓ |
| *RAW to monochrome* | [✓](#raw-to-monochrome) | | [✓](#mixing-colors-to-monochrome) | |
| [*Find fog and bands*](#fog-and-bands-at-the-edges) in *Masks* | ✓ | | | |
| [*Drying marks*](#drying-marks) and [*Spills*](#spills) in *Heal* | ✓ | | | |
| [*Film defects*](#mottle-from-backing-paper) | ✓ | | | |
| [Exposure and development](#exposure-and-development) | ✓ | | | |
| [*Color head*](#color-head) | | ✓ | | |
| [*White balance*](#white-balance) and [*Process*](#process-and-camera-profiles) | | | | ✓ |
| [*Noise reduction*](#noise-reduction) | | | | ✓ |
| [*Moiré*](#moiré) and [*AI*](#healing-with-ai) in *Heal* | | | | ✓ |

### Switching between kinds

Switching keeps the rest of the edit. Between *Film* and *Digital* it sets the conversion, polarity, and white point or film base to where the other kind starts. What was set in tools that the other kind doesn't have is kept without effect, and is back when you switch back. Repairs of drying marks and spills stay in the picture, and can be removed in any kind. The choice is saved with each version. Files from film scanners are always *Film*.

### Making pictures start as film

If you scan film with a camera, there are two ways to save yourself from choosing *Film* for each picture:

- For one roll, choose *Film*, and *Monochrome* or *Color*, in one picture. Then copy *Mode* from it and paste it to the others in the grid.
- For all pictures, do the same in one picture, choose *Save as Default…* in the *Presets* menu, and tick *Mode*. Every picture without saved edits then starts that way, files straight from a camera too. Where a file has no colors, it starts in monochrome.

Pictures you have already edited stay as they are.

## Tools for every picture

These are there for film and digital pictures, in monochrome and in color. Where one of them can do more for some pictures, it says where to read on.

### Flat field

Evens out the light panel and the falloff of the lens with a picture of the light alone: the empty film holder, taken with the same lens, aperture, focus, and distance as the scans, and bright but not overexposed. Choose it once, then *Copy* and *Paste* to the rest of the roll. It also removes the shadows of dust on the sensor or panel, and adds no grain. Clear film works too, but then its own dust is in the picture, so *Remove shadows of dust* starts switched off. Film with a picture on it is refused. It replaces the vignetting part of a lens profile, and is saved with the edit (up to a few hundred kilobytes), so the picture of the light can be moved or deleted afterwards.

DNGs that Lightroom has corrected with its *Flat-Field Correction* bring their own correction, of falloff and color cast, so the picture of the light isn't needed any more. New pictures start with it on, and *From the DNG* stands where the name of the picture of the light would be. Pictures you edited before stay as they were: tick *Even out the light* to use it. To use another picture of the light, choose one from the menu below it, where *From the DNG* brings the first one back. Lightroom's correction doesn't include dust. Pasted to other pictures, it works like any other flat field, but a DNG that has its own keeps that. Panoramas that Lightroom made of such DNGs are even already.

### Lens profiles

Reads Adobe's `.lcp` files: the ones installed with Lightroom or Camera Raw, your own in `~/Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0` or in `~/Library/Application Support/Fotochema Monochrome/Lens Profiles`, which *Show My Profiles in Finder* in the lens tool’s menu opens, and those in folders you add under [*Settings › Paths*](#folders-for-profiles), which *Profile Folders…* in the same menu opens. The lens named in the RAW is matched automatically; any other is picked by hand. That includes lenses that Nikon cameras name only as, say, *85mm f/1.4G*, but not where several lenses are called that, such as the two *35mm f/1.8G*. Correction is on from the start when a profile matches. Pictures that already have saved edits stay as they were saved. The correction is stored with the edit, so it looks the same if the profile later disappears. Fisheye profiles, and those made for JPEGs, are left out.

Film has [two lenses](#correcting-two-lenses) to correct, and the tool for the one on the camera that copied it is called *Scanning lens*. The focus distance starts at the closest the profile was measured at, since negatives are copied close up. Digital pictures have only *Taking lens*, whose focus distance starts at the farthest, and which can also be [shifted](#shifted-lenses).

### Frame and crop

Turning, straightening, and cropping can be changed at any time without losing quality. *Straighten* turns the picture by an angle. With *Straighten by line* you draw along something that should be level or upright, such as a horizon or a wall, and the picture turns when you let go. While cropping, holding <kbd>Cmd</kbd> and dragging does the same. *Punch in* crops closer around the middle without changing the shape, and going back to 1× brings back the crop as it was. To punch in on another spot, turn on *Crop* and drag inside the frame.

On film, [*Crop to film*](#cropping-to-the-film) does both by itself.

### Perspective

Corrects converging lines, from a camera that was tilted when the film was exposed or wasn't parallel to it when it was copied. It works like turning the camera, so proportions stay right. *Auto* straightens uprights but not all the way, *Level* only turns the picture, *Vertical* makes uprights parallel, and *Full* does the same for horizontals. They go by the straight lines in the picture and leave it alone when there are too few. With *Guided* you draw along two to four lines that ought to be upright or level; <kbd>Delete</kbd> removes the last one. The result ends up in the sliders, to adjust by hand. If *Metadata…* has the focal length of the taking lens it is used; otherwise a normal lens is assumed. The crop shrinks as needed to leave no empty corners.

| Before | After |
|---|---|
| ![A square building with rows of arches, photographed from below, its sides leaning in towards the top](images/perspective-before.jpg) | ![The same building with its sides nearly upright](images/perspective-after.jpg) |

*After one click on* Auto. *It stops short of making the sides quite parallel, which would look stretched with the camera pointed this far up.*

### Demosaicing and cleaner edges

Each photosite of a camera sees only red, green, or blue, and the other two have to be worked out from those around it. The app follows edges when it does that (the method is called LMMSE), so fine bright lines don't break up into dots, and there is little false color. It is used in color, and in monochrome wherever colors are mixed.

Older versions of the app had a simpler way, and pictures you edited with them stay as they were. To change one, press *Update demosaic* under *Color head*, *White balance*, or *RAW to monochrome*. New versions, and pictures without edits, have it from the start. While you drag the white balance or the mix, you may see the simpler way until you let go.

For digital pictures in color you can also choose the way yourself, with [a process of your own](#make-your-own-process).

### Grade

*Exposure*, *Contrast* around *Pivot*, *Lift*, *Gamma*, *Gain*, *Shadows*, *Highlights*, and *Toe* are there for every picture. In monochrome there are also [paper grades](#paper-grades), and *Shoulder* for the light end. In color, *Lift*, *Gamma*, and *Gain* are [color wheels](#color-wheels), and there are [*Saturation*](#saturation-and-hue) and [*Roll-off*](#roll-off-of-highlights).

### Test strip

*Test strip* in *Grade* (<kbd>T</kbd>) shows the picture in bands a step of exposure apart, as a test strip under an enlarger does: 5, 7, or 9 of them, ⅓, ½, or 1 stop apart, around the exposure you have. *Settings* chooses which it starts with. In monochrome, the bands can also be [paper grades](#a-test-strip-of-grades). The bands stand upright side by side, as under an enlarger, or with *Horizontal* lie one above the other, darkest at the top, for pictures whose tones change from top to bottom; <kbd>T</kbd> goes from off to vertical, to horizontal, and off again. Each band is labelled with the *Exposure* it would give. Drag across the picture to lay the strip anew, from the darkest band to the lightest and at any angle; the labels follow the line you drew. Click a band to use its exposure, which can be undone, and the strip moves round it, so that a second strip with smaller steps narrows it down. The status bar shows the tone under the pointer as the band has it. Until you click, nothing changes: exports, thumbnails, and saved edits are as before. *Copy Preview* includes the bands, without their labels.

![A plaster head lit from the side, in seven upright bands that get lighter from left to right](images/strip.jpg)

*Seven bands half a stop apart, from 1½ stops darker on the left to 1½ stops lighter on the right. The middle band is the exposure the picture had.*

### Point curve

A curve over the finished tones, after everything in *Grade*. Click to add a point, drag it out of the graph, or double-click it to remove it. The scale is in paper zones, 0 to X with middle grey at V, and the status bar shows the zone under the pointer.

In color, red, green, and blue also have [curves of their own](#curves-for-single-colors).

### Presence and detail

*Texture* brings out or softens fine structure, *Clarity* broader contrast within the picture, and *Dehaze* removes or adds a veil. *Sharpening* has a radius and a masking that spares even areas, and with them the grain. *Blur* softens, and with *Keep edges* smooths grain without losing contours. They work on density, and each is also available in masks, where it adds to the main setting.

In color, some of them [also change colors](#presence-and-detail-in-color).

### Smart looks

Ready-made looks for the sky and for people, which the app finds by itself. They come on top of everything else and change none of your settings, so you can turn them down or take them off at any time.

*+ Add look* opens a menu, in which the looks are grouped by what they are for. What you choose there is added to the list below it. Under *Sky* there are:

- *Deeper*: darker, with richer color.
- *Dramatic*: darker, with clouds that stand out.
- *Warm*: late sunlight. Only in color.

And under *Portrait*:

- *Darker background*: makes everything but the people darker, which calms a busy background. In color, *Fade color* sets how much of its color it loses as well.
- *Brighter people*: lifts the people, clothes and all.
- *Light on faces*: a soft light on each face. Faces that are nearly white already, as from a flash, get less of it. That is measured when you add the look, so if you change the brightness of the picture a lot afterwards, take the look off and add it again.
- *Smooth skin*: evens out blotches, lines, and shine on faces. Pores, stubble, and beards stay.
- *Brighter eyes*: lifts the eyes and brings out their detail.
- *Whiter teeth*: lighter, and in color less yellow. Lips stay as they are.
- *Darker eyebrows*: gives light eyebrows more weight.
- *Defined hair*: brings out strands and shine, and in color a little more of the color.
- *Darker beard*: gives a light or patchy beard more weight. Short stubble is often left alone, and a hard shadow on a shaved chin may be taken for a beard.

From *Smooth skin* on, they look closely at each face and try to leave out what can't be seen: closed eyes and mouths, eyes behind sunglasses, and the far eye of somebody who is turned away. If an eye is found where there is none, use *Choose faces* to leave that person out. Very small faces are left alone, and so are those in profile, except by *Defined hair*. Thick frames of glasses may be taken for eyebrows, and a tattoo on a shaved head for hair.

Several can be on together, each once. In the list they have their full names, such as *Deeper sky*. Click one to select it. *Amount* is how strong it is, × takes it off, and the eye hides it to compare. As with all eyes, exports still use it, and it comes back when you change the look.

Finding the sky needs a model, which the app downloads once, 176 MB: add a look and press *Download*, or use *Settings › AI Models*. A look you add before that does nothing until the model is there.

*Defined hair* and *Darker beard* need another one, 16 MB, in the same way. Once you have it, *Smooth skin*, *Brighter eyes*, and *Darker eyebrows* use it too: the skin reaches the hairline and the ears, and glasses and sunglasses are told apart from the face better. Looks you added before stay as they were; take one off and add it again to have it found anew. This model is less sure without color, so check hair and beards in monochrome with *Show mask*, and by the tests of its maker it is also somewhat less accurate for the darkest skin.

People and faces are found by macOS itself, without a download; *Settings › AI Models* lists that as *Apple Vision*, with your version of macOS. Either way it works without a connection, and pictures are never sent anywhere.

If there are several people, *Choose people* or *Choose faces* lets you say who the selected look is for. Everyone who was found has a dot, which is filled if they are chosen. Click somebody to leave them out, and again to put them back. In a crowd, begin with *No one* and click the few you want. Press *Done* or `Esc` when you are finished. For *Darker background* those you choose stay as they are, and everybody else gets darker with the background. Each look has its own choice, and after pasting to another picture it is for everyone there.

*Show mask* shows in red where the selected look is; it also lights up for a moment when something was just found. Check it, as the app can be wrong: it may take a pale wall for sky, miss sky seen through a window, or leave out people who are far away or half hidden. Where the sky is pure white there is nothing to bring out, and it only turns grey or, with *Warm*, cream.

*Turn into mask* makes an ordinary [mask](#masks) of the selected look, with all its settings to change. There you can also paint to add to it or take away from it.

If it says that nothing was found, or that the picture is too dark, the look does nothing. Turn the picture upright first if it lies on its side. *Look again* may help after you changed the exposure or, on film, framed the picture.

What was found is kept with the edit, along with what found it: the version of the model, or of macOS. So finished pictures stay as they are when there is a newer version, and don’t need the model any more.

### Masks

Up to sixteen, each with its own exposure, contrast, lift, gamma, gain, shadows, highlights, texture, clarity, dehaze, sharpness, and blur on top of the main grade. A mask is a *Gradient* (drag from full effect to none), a *Radial* (drag from the middle), or a *Brush*; gradients and radials can be painted on and erased from too. Every mask is graded from the scan rather than from the finished tones, so burning in a highlight brings back what the main grade clips. With the pen of a tablet, the pressure sets how much a stroke covers, up to *Opacity*: a light touch adds a little, and going over it again in a new stroke adds more. The eraser of the pen, or a button set to that, erases. Where masks overlap, their effects add up. Masks stay on the subject when the picture is cropped, turned, or straightened. Double-click a mask in the list to rename it, or drag it to another place; the order makes no difference to the picture. A selected mask shows in red until it has a grade, and whenever *Show in red* is on.

![A statue in a niche with a red band down the left edge, and the side panel showing the mask's brush, its grade and Show in red](images/masks.jpg)

*A* Thin edges *mask that* Find fog and bands *found, selected and shown in red with* <kbd>O</kbd>.

What a mask does is in the frame below its shape, in sections like those of the side panel: *Grade*, *Presence*, and *Detail*. They come in the order you have given the same sections outside, and work the same way: click a heading to collapse it, which all masks then share, the arrow to set that tool back in this mask, or the eye to see the picture without it. *Reset grade* sets all of them back.

Some pictures have more in their masks: a [paper grade](#paper-grades) in monochrome, *Fog* for [monochrome negatives](#fog-and-bands-at-the-edges), and [wheels, *Color slices*, and a limit to some colors](#masks-in-color) in color.

### Limiting a mask to tones

*Limit to tones* keeps any mask to a range of tones, so that a gradient over the sky stops at the skyline. Set the range with *Darkest* and *Lightest*, and with *Fade* how gradually it ends; or choose *Pick tone* and click something in the picture. The strip above the sliders shows every tone as it looks now, with a red line under those in the mask. *+ Tones* adds a mask for the whole picture and lets you pick a tone right away; take out what doesn’t belong with *Erase*, as anything else of the same tone is in it too. The range is counted before grading, so the mask stays on the same things while you change the grade, but not when you change the film base or range. It goes by shapes rather than single grains, so the grain stays as it is.

### Vignette

Burns in or lightens the edges of the finished picture, as under an enlarger. It follows the crop. *Edges* is the strength in stops at the corners, *Midpoint* how far out half of it is reached, *Roundness* goes from an oval with the proportions of the crop to a circle, and *Feather* sets how gradual it is. Uneven light in the scan itself is corrected with *Vignetting* in *Scanning lens*, or *Taking lens* for digital pictures, by hand and with or without a profile; plus makes the edges lighter. Vignettes set before there were two kinds are found there, and look as they did.

### HDR

*Enable HDR* (<kbd>Shift</kbd>+<kbd>P</kbd>) lets skies, lamps, and reflections shine brighter than white, on screens that can show it, such as those of a MacBook Pro. It comes after everything else: finish the picture as usual, then turn it on. Everything below the highlights stays as it is unless you dim the shadows, and with it off the picture is the same as before.

It goes by how dense the film is, and dense film often holds differences that hardly show once they are printed as white. Highlights that you made darker with a mask or the vignette stay dark.

- *Above white* is how many stops brighter highlights may get.
- *Start* is the tone from which on they get brighter. Lower takes in more of the picture.
- *Smooth grain* goes by shapes rather than single grains, so that grain in a bright sky stands out less. It starts at 50%. With more, skies can look too smooth and sparkles dull, above all in monochrome. Dust still stands out more than in the normal picture.
- *Dim shadows* makes the deepest shadows up to 2 stops darker, for more contrast with the highlights. It does less in lighter shadows and nothing from the middle tones on. Pure black is as dark as the screen gets already.

[Color film](#hdr-for-color-film) has one more slider. [Digital pictures in color](#hdr-for-digital-color) go by the grade instead, and have only *Above white* and *Dim shadows*.

Below them is how much the screen has room for. It has more when its brightness is turned down. If there is less than you chose, highlights are only shown that bright, but your setting is kept.

HDR is saved with each version, and can be copied and put in presets like the rest. JPEG files get it too, and JPEG XL files if you ask for it, see [Export](#export). TIFF files, prints, thumbnails, copied previews, the histogram, and the waveform show the normal picture. It is not shown while proofing, or with clipping or zones on.

### Healing dust and scratches

Click a speck, or paint along a hair or scratch, and it is replaced with film from nearby that has similar surroundings and no dust of its own. The copy keeps its own grain and only its density is shifted to fit. In color, the app looks for a place with the same colors around it, and shifts red, green, and blue each. Click a repair to select it, then drag the dashed outline to copy from elsewhere, or press <kbd>N</kbd> to let the app try other film. With the outlines hidden, clicking always makes a new repair. *Find* (<kbd>A</kbd>) looks for specks, hairs, scratches, and pinholes by itself and outlines them in red. Click one to leave it alone, move *Sensitivity* to see fewer or more, and press <kbd>Enter</kbd> to repair the rest in one undoable step. Long scratches along the film are followed from end to end, even where they are fainter than the grain. Rails, rows of lights, and other long lines in the picture can be taken for such scratches too; if *Settings* says which way the film runs in your holder, only lines that way are followed, and those across it are left alone. It compares every small mark with the grain and with what surrounds it, so leaves and grass are mostly left alone, but look through the outlines: a lone highlight looks just like dust. Broad faint shadows may be missed. Repairs are saved as edits, so the scan is not touched.

This is *Dust*, the first tool of *Heal*. Beside it is [*Patches*](#lighter-and-darker-patches) for every picture, [*Drying marks*](#drying-marks) and [*Spills*](#spills) for monochrome film, and [*Moiré*](#moiré) and [*AI*](#healing-with-ai) for digital color.

| Before | After |
|---|---|
| ![A wide landscape under a pale sky, with three long white scratches running down the picture and a few specks in the sky](images/dust-before.jpg) | ![The same picture without the scratches and specks](images/dust-after.jpg) |

*Find* found the three scratches and five specks here by itself. Only the pale smudge at the upper right was painted over by hand.

### Lighter and darker patches

A whole area may have come out lighter or darker, for example where the window in the back of a roll film camera was, with the picture still visible inside. Copying other film over it would destroy what is there, such as the stripes of a crossing. Choose *Patches* under *Heal* (or press <kbd>L</kbd> until it is chosen), and then its shape. For *Round*, drag from the middle of the disc to its edge. The middle may be outside the picture if the disc is cut off. The circle needn't be exact: the app looks for the edge near it, which may be slightly oval, and shows what it found. It then measures how much lighter or darker the film is inside, following the lines of the picture across the edge, and evens that out. Smudges and lines right along the edge are evened out too, by following the lines of the picture across it. Picture and grain stay as they are.

*Rectangle* works at any angle. Drag along one side, from corner to corner, then move to the opposite side and click. The line you drag sets the angle, so there is nothing to turn afterwards. Hold <kbd>Shift</kbd> while you click for a square, or press <kbd>Esc</kbd> to start over. Begin with the side that is easiest to see. Pictures have straight lines of their own, so the app only looks close to where you drew, and leaves a side that hardly shows where you put it: zoom in to draw more exactly.

A disc that is nearly solid white or black, such as a bright spot from a window left open, has no picture left inside to bring back, and the app says so. Use *Dust* for it: make the brush a little larger than the disc and click its middle. In an even sky that is all it takes.

| Before | After |
|---|---|
| ![A castle under a cloudy sky, with people waiting at a crossing; a large white disc like a moon hangs in the sky, and a faint darker disc lies over the stripes at the bottom](images/patch-before.jpg) | ![The same picture with an even sky and an even crossing](images/patch-after.jpg) |
| ![The crossing from close up: the top of a round, darker patch lies over the stripes](images/crossing-before.jpg) | ![The same stripes without the patch](images/crossing-after.jpg) |

The disc on the crossing was evened out with *Patches*, and the stripes under it are still the ones on the film. The moon has nothing under it, so one click with *Dust* covered it with sky from nearby. *Dust* also took three specks along the edge of the patch and a small, faint disc in the sky.

If no edge stands out, nothing is changed and the status bar says so. Click the outline to select a patch, and *Remove* it if it isn't right. Everything inside is changed by about the same density, so where strong light has filled in the shadows but hardly touched the highlights, some of it will remain. Specks that are left along the edge are for *Dust*, with a small brush. Hide the outlines first (<kbd>O</kbd>), as a click on the outline selects the patch.

## Tools for film

For negatives and slides, in monochrome and in color, on top of the [tools for every picture](#tools-for-every-picture).

### Negatives and positives

Choose *Negative* or *Positive* in *Film*; slides are positive. A negative is inverted first, from its density above the film base, and every control after that works on the positive. In color, its orange mask is taken away as well.

Black and white are measured in the scan once, and *Auto* measures them anew. To set them yourself, use *Pick base* (<kbd>B</kbd>) on clear film, such as the border of a frame, and *Pick highlight* (<kbd>W</kbd>) on its densest part. *Film base* moves black and white together, and *Range* says how far apart they are: less gives more contrast. A monochrome positive needs only its *White point*, which *Pick white* (<kbd>B</kbd>) sets. Color film has a black and white [for each color](#setting-black-and-white-points-by-hand).

### Cropping to the film

*Crop to film* in *Frame* straightens the picture by the edges of the film holder, which may be out of focus, then finds the film inside it, leaving out the faint shadow of a holder that the scan cuts off, and trims it to the nearest of the listed ratios, or leaves the shape alone if none is close. The angle stays as it was if fewer than two edges of the holder can be seen. With *Positive*, it goes by the opening of the slide mount instead, if there is one in the scan: a bright area with something opaque all around it. Like in an enlarger, this levels the carrier, not the horizon; *Straighten* does the rest.

*Emulsion side faces the camera* mirrors the picture, for film that was copied from that side.

### Correcting two lenses

A copied negative went through a lens twice, so there are two corrections, undone in reverse order. *Scanning lens* is for the one that copied the film, with a [lens profile](#lens-profiles), centred on the sensor. *Taking lens* is for the one in the camera that exposed the film, centred on the film: turning it on looks for the exposed frame, by the opening of the holder and then the clear border if one shows. *Centre X* and *Y* move the centre by hand, in millimetres on the film, for a lens that was shifted or a frame that is partly covered; a cross and the outline of the frame show while you do. *Find Frame* looks again. Use a profile, with focal length and aperture from *Metadata…*, or *Distortion* and *Vignetting* by hand, as most lenses for film have no profile. *Find Distortion* sets *Distortion* for you, by making the long lines in the picture straight. It needs a picture with several of them away from the middle, such as a building, shelves, or tiles, and leaves the slider alone if there are too few. Lines on the ground can mislead it, as roads are seldom flat. One picture seldom has enough, but a lens bends lines about the same in all of them, so it is better to [measure several together](#finding-the-distortion-of-a-lens). The film format says how much of the lens was used, and is guessed from the shape of the frame. Vignetting is in stops of light in the camera, and allows for the contrast of film. It is off until you turn it on, and each scan gets its own centre when pasted or used in a preset.

### Finding the distortion of a lens

For a lens without a profile, select pictures taken with it in the grid, right-click, and choose *Find Distortion from … Pictures* (also in the *Image* menu, as *Find Distortion of Taking Lens*). The long lines in all of them are measured together, and every picture gets the same *Distortion* in *Taking lens*, also those without any lines. Buildings and rooms help most; portraits and landscapes do no harm. The app says how far off the result may be, judging by how much the pictures disagree, and changes nothing if that is too much. That happens with a lens whose distortion is not the same kind in the middle as at the edges, as with some wide angles: one slider can't correct it. Select only pictures from one lens, as the app can't tell. The distortion adds to that of a profile, so if some have another profile than most, they are left alone. <kbd>Cmd</kbd>+<kbd>Z</kbd> in the grid takes it back.

### Measuring a roll

Select the frames of one roll in the grid, right-click, and choose *Measure as One Roll…* (also in the *Image* menu). This is for negatives, and in color it also [balances their colors](#measuring-a-roll-in-color). So if they were scanned with a camera, [switch them to *Film*](#making-pictures-start-as-film) first. The clearest film among them becomes the film base of all, so frames cropped to the picture get the base too. The range can be shared as well, that of a typical frame: the roll then prints as at one time and grade under an enlarger, with thin negatives darker and dense ones lighter, and *Exposure* evens them out where wanted. It suits frames that are seen together, such as a studio session or a series, more than a roll of many places and kinds of light, which prints better frame by frame. The app asks which each time unless *Settings* says. Scans made at different camera settings are allowed for by what the camera recorded, so keep the RAWs' shutter speed, aperture, and ISO. Positives, frames without film, and frames whose exposure isn't known when the others' is, are left alone. <kbd>Cmd</kbd>+<kbd>Z</kbd> in the grid takes it back.

## Tools for digital pictures

For pictures taken with the camera itself, in monochrome and in color, on top of the [tools for every picture](#tools-for-every-picture). Nothing is inverted or mirrored.

### White point

*White point* takes the place of *Film*. It says how light the picture is, and starts where the sensor is full. *Auto* there makes the lightest part of the picture white, and *Pick white* (<kbd>B</kbd>) what you click.

Below the picture, the light under the pointer is given in stops below the *White point*, before grading, rather than as density. In color it goes by the fullest of the three colors.

### Shifted lenses

There is only one lens, so *Scanning lens* becomes *Taking lens*. Its [profile](#lens-profiles) is found by the lens named in the RAW. It replaces the one chosen for *Scanning lens*, unless there is none for the lens in the RAW.

For a technical camera, *Centre X* and *Centre Y* of the *Taking lens* say how far the lens was shifted, in millimetres on the sensor, as on the scales of the camera. The profile, the color fringes, and *Vignetting* then go around that point, and a cross shows it while you drag. The sliders are there once a profile or *Vignetting* is in use. The picture on the sensor is upside down, so a lens raised by 10 mm has its centre 10 mm below the middle of the picture, and one moved to the right, as seen from behind the camera, has it to the left. A back that was moved goes the other way: lowering it is like raising the lens. In a stitched panorama every frame has a centre of its own.

- A shifted lens shows parts of its picture that the profile may never have been measured for. Vignetting and fringes are corrected there as at the edge of what is known, and distortion is estimated. Use *Vignetting* for what is left.
- The size of the sensor is known for full frame, Hasselblad's X and H systems and most of its CFV backs, and most Leaf backs, among others. Where it isn't, it is taken for 36 × 24 mm, and a line below the sliders says so. For another size, enter the shift multiplied by 43.3 and divided by the diagonal of the sensor in millimetres.
- Tilt and swing move the plane of focus, which can't be changed afterwards. Set the centre to where the lens pointed and that takes care of most of the rest; for a tilted back use *Perspective* as well. Uneven color or light from strong movements is best evened out by a *Flat field* taken with the same movements.

## Tools for monochrome

For film and digital pictures in monochrome, on top of the [tools for every picture](#tools-for-every-picture).

### Paper grades

*Grade* prints the picture as on variable-contrast paper. With *One grade*, *Paper grade* goes from 00, the softest, to 5, the hardest, in half grades, and 2 leaves the picture as it is. As with filters that need the same printing time, a light grey stays where it is and the other tones move apart from it, so a harder grade may need less *Exposure* to keep the shadows open. *Split grade* prints in two exposures, through the softest filter and through the hardest, each in stops from the time of a print through one filter: the balance between them sets the contrast, and both together how dark the print is. Switching to it starts with the two times closest to the grade you had, so the picture changes little. A mask can be printed on a grade of its own, as when burning in a sky through another filter; *As picture* keeps the main one. The grades are saved with the edit and are in every export.

*One grade* and *Contrast* do much the same: both make the tones steeper or flatter around one of them. A grade turns around a light grey, as if *Pivot* were at 70%, and goes in the steps of paper; *Contrast* turns around *Pivot*, by any amount. With *Pivot* at 70%, and *Lift*, *Gamma*, and *Gain* at 0, each grade looks exactly like a setting of *Contrast*:

| Paper grade | Steeper than grade 2 | *Contrast* that looks the same |
|---|---|---|
| 00 | ×0.61 | −47 |
| 0 | ×0.69 | −36 |
| 1 | ×0.85 | −16 |
| 2 | ×1 | 0 |
| 3 | ×1.22 | +19 |
| 4 | ×1.57 | +43 |
| 5 | ×2.2 | +76 |

The grade comes before *Lift*, *Gamma*, and *Gain*, and *Contrast* after them, so with those changed the two part a little. A mask's own grade turns around the same light grey, while a mask's *Contrast* turns around the main *Pivot*.

*Split grade* works like the paper, which mixes emulsions of the same contrast. Light through *Filter 5* darkens them all together, and light through *Filter 00* one after the other. More of *Filter 5* darkens the shadows most and makes the print harder; more of *Filter 00* darkens the highlights too and makes it softer. Move both by the same amount to change only the exposure. The print is never harder than grade 5, and tones run gently into white and black.

As in the darkroom, a split grade over the whole picture looks much like a single grade in between, with the highlights a little softer and the shadows a little deeper. Its strength is in setting highlights and shadows one at a time, and in masks: burn in a sky with more of *Filter 00*, or deepen a shadow with more of *Filter 5*.

![The Grade section with Split grade chosen: Filter 00 and Filter 5 in place of Paper grade](images/split-grade.jpg)

#### A test strip of grades

*Grades*, in the [test strip](#test-strip), shows each band on one grade of paper, from soft to hard, with the exposure you have. *1 grade* apart, seven bands show them all, from 00 to 5, and there are never more; *1/2 grade* apart they are the ones around the grade you have. Click a band to use its *Paper grade*. If you had a *Split grade*, that switches to *One grade*. Masks printed on a grade of their own keep it in every band. As under an enlarger, find the exposure first and then the grade, and look at the exposure again if the grade changed much.

### Toning

Tints the shadows and the highlights of the finished picture separately. That is *Split toning*. *Tritone* adds a third tint for the midtones, on top of the other two; switching back leaves it out but remembers it. *Balance* sets where the tints meet, and *Blending* how far those of the shadows and highlights reach into each other. At 50 they mix in the middle tones. Towards 0 each keeps to its own tones, for a strong split. Towards 100 the shadows fade out all the way to white and the highlights all the way to black, as Lift and Gain do in DaVinci Resolve. *Mid blending* does the same for the midtones. It starts at 100, where their tint reaches nearly all tones as Gamma does, strongest a little below middle grey; lower it to keep the tint to the middle tones. With both at 0 the picture has three separate colors. Each tint has a color wheel: drag the dot towards a color, and further from the middle for more of it. Hold <kbd>Shift</kbd> for fine steps, and double-click the wheel or click ↺ to take the tint off. The numbers below are its hue and amount, and can be dragged sideways. *Selenium*, *Sepia*, *Gold*, *Copper*, *Iron blue*, and *Split* are starting points; click one again to remove it. Toning comes after all other tones and only adds color: lightness, pure black, and pure white stay as they were, so the histogram and waveform apply with or without it. Everything before it is greyscale.

| Untoned | Selenium | Sepia | Split |
|---|---|---|---|
| ![A statue with raised hands in a tall stone arch, in neutral greys](images/toning-none.jpg) | ![The same picture with plum-colored shadows and almost neutral stone](images/toning-selenium.jpg) | ![The same picture in warm yellowish brown](images/toning-sepia.jpg) | ![The same picture with cream-colored stone and plum-brown shadows](images/toning-split.jpg) |

| Gold | Iron blue | Copper | Sepia and blue |
|---|---|---|---|
| ![The same picture in slightly bluish greys](images/toning-gold.jpg) | ![The same picture in strong blue, deepest in the shadows](images/toning-iron-blue.jpg) | ![The same picture in reddish brown](images/toning-copper.jpg) | ![The same picture with cream-colored stone and dark blue shadows](images/toning-sepia-blue.jpg) |

*One picture with each of the buttons, and nothing else changed. The last one has no button: it is set by hand, as if toned in sepia first and then in blue, with* Shadows *at 250° and* Highlights *at 76°, both with an* Amount *of 40, and* Balance *at +10.*

On paper the color depends as much on the paper, its developer, and the time in the bath as on the toner. Selenium hardly shows on many neutral papers and turns warm ones purplish brown, and sepia goes from yellow to a cold brown. Go by a print you like, and set the *Amount* and hue to match. Toners change the density a little too, which these don’t: selenium and blue deepen the blacks and sepia lightens the print, so change the *Exposure* or grade if you want that as well.

### Zones

*View › Show Zones* (<kbd>Shift</kbd>+<kbd>J</kbd>) shows each zone, from 0 to X, as a flat grey of its own, and the zone under the pointer in red. Like [*Show Clipping*](#clipped-shadows-and-highlights), it is only for looking.

![Statues under an arcade shown in flat greys, one for each zone, with the clouds under the pointer in red and Zone VII in the status bar](images/zones.jpg)

*Show Zones with the pointer on the clouds: everything else in Zone VII is red too.*

## Tools for color

For film and digital pictures in color, on top of the [tools for every picture](#tools-for-every-picture). To begin with, see the steps for [color film](#color-film-step-by-step) or for [digital pictures](#digital-color-step-by-step).

![The editor with a digital picture in color: a vectorscope and a parade above the color wheels on the right, and colored balls in the picture](images/color.jpg)

*The pictures of color tools here show a generated scene.*

Pictures in color are shown in sRGB, or in Display P3 if you choose it under *Settings › General*. Display P3 has stronger reds, oranges, and greens, if your screen can show them. [Exports](#export) have a choice of their own, so choose the same for both to see what the file will look like.

### Color wheels

*Lift*, *Gamma*, and *Gain* in *Grade* are color wheels, as in DaVinci Resolve. Drag on a wheel towards a color to push the dark parts, the middle tones, or the light parts that way. The ridged ring under it, and the number below that, turn all three colors up or down together, and the three small numbers are red, green, and blue alone. Hold <kbd>Shift</kbd> for fine steps, and double-click to reset. They count in stops, as film and the eye do, so *Lift* is gentler on black than in monochrome. All of them go to 200, twice as far as in monochrome.

![The wheels of Lift, Gamma, and Gain with their rings and numbers: Lift is pushed towards blue and Gain towards orange, and under them are Saturation, Color boost, Shadows, Highlights, Toe, and Roll-off](images/color-wheels.jpg)

*Lift towards blue and Gain towards orange: cool shadows and warm light.*

The rest of *Grade* works on red, green, and blue alike, so greys stay grey. More contrast also makes colors stronger. On film, *Exposure* works like *Density* in the *Color head*, but in stops: black and white stay where they are. With digital pictures it can bring back highlights above the *White point*. *Toe* starts at 0.

### Saturation and hue

*Saturation* makes all colors stronger or weaker, down to greys at −100. *Color boost* does it mostly to weak colors, so it can liven up a dull picture without making strong ones garish. Both leave how light a color is. *Hue shift* turns all hues around the circle, to the right from red towards yellow and to the left from red towards magenta. To change only some colors, use [*Color slices*](#color-slices).

### Roll-off of highlights

*Roll-off* is there instead of *Shoulder*. When the *White point*, *Exposure*, *Contrast*, or the wheels put something above white, it eases that back, as the shoulder of film does, so bright parts keep their detail and bright colors run gently into white. Higher values begin at darker tones, and 0 cuts everything above white off. It also slows *Lift* down above 100, so that some of the picture is left even at 200. Otherwise it changes nothing as long as nothing is above white.

### Curves for single colors

The circles above the graph of [*Point curve*](#point-curve) choose what the curve is for: white for red, green, and blue together, or one of them alone. Raise the curve of red for more red and lower it for more cyan; with green the other color is magenta, and with blue it is yellow. In the left part of the graph that tints the dark tones, in the right part the light ones. The curves of the single colors come after the white one. Those that do something have a dot in their circle and show faintly behind the one you work on. Double-click a circle to make its curve straight again.

### Film look

Gives a picture the colors of a film, and three things that film does to light: grain, halation, and bloom. Each has a box of its own and works on its own, so you can have grain without a stock or a stock without grain. Everything is off to begin with.

Grade the picture first, as the look goes on top of that. Then choose a *Stock*:

| Stock | What it does |
|---|---|
| *Balanced* | Close to how the picture was, with slightly warm whites. A good one to start with |
| *Rich* | Deeper, stronger colors and slightly darker midtones |
| *Cool* | Leans towards blue in the midtones, and is a little darker |
| *Bright* | Lighter midtones and whites |
| *Faded* | Darker whites and less contrast, leaning towards green, as in an old print |
| *Clear* | Clean and slightly cool midtones, with bright whites |
| *Tungsten* | Daylight on film made for lamps: navy shadows, indigo skies, violet midtones, and peach highlights, with more contrast |

- *Amount* is how much of the stock there is. It leaves bleach, grain, halation, and bloom alone.
- *Bleach* is the step of development that takes the silver out of color film, and at 100% all of it is gone, as usual. Less leaves some in, as a picture in greys on top of the one in color, and 0 is a full *bleach bypass*. Shadows get deeper, lights harder, and colors muted, while middle grey stays as light as it is. It works with any stock, and with *None*.
- *Grain* is strongest in the midtones, weaker in the highlights, and not there in black. *Grain size* goes from fine to coarse. The grain belongs to the picture, so it stays where it is when you crop, and goes by the size of the whole picture, so it looks the same from any camera. A change of size grows it from the middle of the uncropped picture. *Grain style* goes from sand to color: to the left the grain is in brightness only, strong in the shadows, and has bright specks there, and to the right it is colorful and blotchy. Judge grain at 100%: when the whole picture is on the screen, much of it is too fine to be seen.
- *Halation* is the red glow around lamps and bright edges, from light that went through the film and was reflected back into it. *Radius* is how far it reaches. Even areas don't change.
- *Bloom* is a soft glow around everything light, in its own color, as from a diffusion filter on the lens. It makes the picture a little brighter.

[*Saturation*, *Color boost*, *Hue shift*](#saturation-and-hue), and [*Color slices*](#color-slices) come after the film look, so you can use them to adjust its colors. With [HDR](#hdr), highlights above white get the same look.

*Test strip* leaves out halation and bloom while it is on.

### Color slices

Changes some colors on their own, much as *ColorSlice* in DaVinci Resolve: a deeper blue for a sky, greens that are less yellow, or warmer skin. The circles choose what the sliders are for: red, skin, yellow, green, cyan, blue, or magenta. Those that do something have a dot in them. Double-click a circle to set its slice back.

- *Hue* turns the colors of the slice towards those on either side: for green to the left towards yellow and to the right towards cyan. At 100 they have become that color.
- *Saturation* makes them stronger or weaker, down to greys at −100.
- *Density* makes them darker, as more dye in film does, by up to two stops for the strongest. To the left it makes them lighter, by up to one. The weaker a color is, the less it changes, and greys stay as they are.
- *Center* moves the slice towards one of its neighbours, for something that lies between two. Most leaves and grass, for example, lie between yellow and green.

The red line under the strip of hues shows which ones the slice changes. Each fades into its neighbours, so there are no edges, and setting all seven alike changes all colors alike. The slices go by the colors after everything in *Grade* but *Saturation*, *Color boost* and *Hue shift*, and after the curves, masks, and [*Film look*](#film-look).

[Masks](#masks) have slices of their own, which change colors inside the mask only. They come on top of those of the picture and go by the colors that those have left: if the picture has turned its greens yellow, they are in the yellow slice of the mask. Where masks overlap, each goes by what the ones above it in the list have made. To treat just one color, a mask [limited to colors](#limiting-a-mask-to-colors) can be simpler.

### Presence and detail in color

*Texture*, *Clarity* and *Sharpening* go by how light things are and leave their colors alone, so contours get no colored fringes. *Blur* softens the colors too, and with them colored noise. *Dehaze* takes away the grey that haze puts over everything, so colors get stronger as well; if they become too strong, lower *Saturation*.

### Masks in color

[Masks](#masks) have the same wheels, *Saturation*, *Color boost*, *Hue shift*, and [*Color slices*](#color-slices) on top of the main ones, so a sky can be cooler than the rest, or everything but a face grey.

### Limiting a mask to colors

*Limit to colors* keeps any mask to some hues and saturations, as the qualifier of DaVinci Resolve does. *+ Colors* adds a mask for the whole picture and lets you pick a color right away; *Pick color* does the same for the mask you have. Click something in the picture, or drag over an area to take in all colors in it. How light it is makes no difference: for that, use *Limit to tones* as well. The mask is then only where its shape, the tones and the colors all agree, so a gradient can take just the blue of the sky, or a brush just the skin.

*Hue* is the middle of the hues, and *Hue range* how many there are around it; *Weakest* and *Strongest* do the same for how saturated they are. *Hue fade* and *Color fade* set how gradually that ends. The red lines under the two strips show what is in the mask. Greys have no hue, so they are only in it while *Hue range* is 360°.

Colors are counted before grading, so the mask stays on the same things while you change the grade, but not when you change the white balance, the filters of the color head, or the process. It goes by shapes rather than single grains, so its edges can be a little soft in fine branches. Colors that are nearly black count as weaker than they are, as they are mostly noise. In monochrome such a mask does nothing until you turn *Limit to colors* off.

### Scopes for color

The buttons under the scopes choose what they show, as in DaVinci Resolve. The choice is kept.

- *Parade* shows the tones of red, green, and blue next to each other, each from the left to the right of the picture, with black at 0 and white at 1023. Where all three are alike, the picture is grey, so a color cast shows as one that is higher or lower than the others.
- *RGB* shows the same three on top of one another. They are white where the picture is grey.
- *Waveform* is the one from monochrome, which shows only how light the colors are.
- *Vectorscope* shows the hues, in place of the histogram. The direction from the middle is the hue, and the further out, the stronger the color; grey is in the middle. The small boxes are where color bars of 75% are, for red (*R*), magenta (*Mg*), blue (*B*), cyan (*Cy*), green (*G*), and yellow (*Yl*). Skin of any color lies near the slanted line. *2×* shows the middle at twice the size, for colors that aren't strong. Press *Vectorscope* again for the histogram, which shows only how light the colors are.

| *Parade* and *Vectorscope* | *RGB* and the histogram |
|---|---|
| ![A vectorscope with an arm for each color of ball, above a parade of red, green, and blue](images/scopes-parade.jpg) | ![A histogram in grey, above a waveform of red, green, and blue on top of one another](images/scopes-rgb.jpg) |

*Intensity*, behind the small arrow at the end of the buttons, makes what they draw brighter or darker, but not the picture. More shows what there is little of, and less shows where most of it is. *Waveform* and the histogram don't change with it.

They measure the cropped picture, or [an area](#measuring-an-area) of it, in the *Color space* that was last chosen in the [export](#export) window, and change with it. So they show what will be in the file, whatever the screen shows. *Settings › General › Scopes and clipping for* can make them go by something else: *Generic* is how the app shows colors on your own screen, and *Monitoring (UltraStudio)* what a [video monitor](#a-video-monitor) gets, which is sRGB, or Display P3 with HDR. [*Show Clipping*](#clipped-shadows-and-highlights) goes by the same. Its name, *sRGB* or *Display P3*, is shown in yellow on the vectorscope or the histogram. The histogram and *Waveform* go by it too. With exports in greyscale, it is sRGB.

The status bar shows the color under the pointer as well, such as *R64 G61 B55 (sRGB)*: red, green, and blue from 0 to 100, in the *Color space* of exports, whatever the scopes go by. They are equal where the picture is grey. *Tone* is how light the color is.

## Tools for monochrome film

Only black-and-white film, or film made monochrome, has these. It also has the tools for [every picture](#tools-for-every-picture), for [film](#tools-for-film), and for [monochrome](#tools-for-monochrome).

### RAW to monochrome

Silver film on a light panel has no color, so red, green, and blue photosites all measure the same density apart from a channel gain. *Every photosite* measures those gains from the scan and uses each photosite directly: no demosaic, and no white balance to set. *Channel mix* does a demosaic with white balance and a mixer, for stained or tinted film. With a monochrome camera there is nothing to convert, so neither is offered.

### Fog and bands at the edges

*Find fog and bands*, under *Masks*, looks for two faults that come in from the edges of a negative and adds a mask for each it finds, already set up. You can go on editing meanwhile, or press <kbd>Esc</kbd> to stop it:

- *Light leak*: light that got into the camera or holder and fogged the film. Shadows suffer most, highlights hardly, and the mask’s *Fog* takes it away in the same proportion.
- *Dense edges* and *Thin edges*: bands that uneven development or fixing left along an edge. They differ by the same density in all tones, so *Exposure* evens them out.

| Before | After |
|---|---|
| ![A building under a cloudy sky, with a dark band down the left edge of the picture](images/bands-before.jpg) | ![The same picture with the band gone and the sky even up to the edge](images/bands-after.jpg) |

*The band on the left was probably left by uneven fixing. One click on* Find fog and bands *added a* Thin edges *mask; nothing else differs.*

Crop to the picture first, and set the film base, as fog is measured from it. The masks are like any other: change the strength, paint, or erase, or remove one that corrects something that belongs to the picture. Searching again replaces them. Weak or unusual fog may not be found; put a gradient or brush over it and raise *Fog* yourself. What was lost beneath strong fog doesn’t come back, and grain shows more there.

### Drying marks

Where drops or runs of the last bath dried on the film, they leave faint outlines, best seen in an even sky. They are fainter than the grain, so they need a tool of their own: choose *Drying marks* under *Heal* (or press <kbd>L</kbd>). *Find* (<kbd>A</kbd>) then looks for such lines, and for faint round spots, and outlines them in red. Go through them as with dust and press <kbd>Enter</kbd> to repair the rest. It is made for even areas; elsewhere a fold, a fence, or a soft highlight can look the same, so click those to leave them alone, or lower *Sensitivity*.

What was missed can be painted: along the line, or with a click on a spot. The app looks for the line or spot under the brush and takes away only the density it adds, so grain stays as it is, and so does whatever crosses it, such as a wire. You needn't follow the line exactly: use a brush three or four times as wide as the line, and keep the line inside it. Paint longer stretches of a line, as a short dab is taken for a click on a spot, and each outline on its own where two run side by side. If nothing stands out, nothing is changed and the status bar says so. A higher contrast for a moment makes the marks easier to see.

| Before | After |
|---|---|
| ![A large glowing moon under a bridge at night, with people sitting and standing in front; faint pale lines and spots in the dark sky](images/drying-before.jpg) | ![The same picture with an even sky](images/drying-after.jpg) |
| ![The sky above the bridge from close up: thin pale lines run down it, one of them bent like an arch, with a few round spots between them](images/drying-sky-before.jpg) | ![The same sky without the lines and spots; the lamp, the wires, and the grain are unchanged](images/drying-sky-after.jpg) |

*Find* found 14 of these marks by itself, and the last 8 were painted by hand. The two close-ups have about four times the contrast, as the marks hardly show without it. The wires that cross them are still there. So are a few short, bright scratches, which are for *Dust*.

### Spills

Developer, water, or fixer that splashed on the film before its time leaves drops, runs, and smears that are lighter or darker than the rest, with the picture still visible inside. Choose *Spills* under *Heal* (or press <kbd>L</kbd> until it is chosen), then *Whole*, and paint over them. The app finds the outlines by itself, measures how much lighter or darker the film is inside, and evens that out. Clouds, grain, and whatever else is under a spill stay as they are.

- *Many small ones:* use a large brush and paint over all of them at once, such as a whole sky. Anything that isn't changed by the same density all around is taken for part of the picture and left alone.
- *A single one,* above all a large one or one that crosses the edge of a cloud: make the brush somewhat wider than the spill, and paint along its middle from end to end. All of it has to be inside the brush, with some clean film around it.

Do the large ones first, then paint over the rest. What remains after that can be painted once more, one at a time. Some large drops have a thin, bright rim, which stays as a faint line: that is one for [Drying marks](#drying-marks). One stroke evens out either lighter or darker spills, whichever there are more of. If nothing stands out, nothing is changed and the status bar says so. A small, sharp-edged dark or light spot of the picture itself, such as a bird or a distant window, can look just like a drop, so keep the brush to the sky and other even areas. Click the outline of a stroke to select it, and *Remove* it if it isn't right.

A wave of developer that stopped for a moment can leave something too large to paint over: a line or an arc across the picture, with the film a little lighter on one side. Choose *Edge* and paint along it, from end to end, or on past the edge of the picture if it goes on there. The app looks for the edge under the brush and takes away the step. What is left of the difference fades out so slowly on both sides that it can't be seen. You needn't follow the edge exactly, but keep it inside the brush, and use a wider brush for a soft edge than for a sharp one. Around a sharp corner, paint one side after the other.

Paint over the drops first, as they get in the way of an edge. The outline of a cloud or a roof is an edge too, so only paint along those that don't belong to the picture. Where a cloud ends right along the edge, the two can't be told apart exactly, and a faint trace may stay. A higher contrast for a moment makes edges easier to see.

*Find* (<kbd>A</kbd>) looks for both kinds by itself, whichever of *Whole* and *Edge* is chosen, and outlines them in red. Go through them as with dust and press <kbd>Enter</kbd> to repair the rest in one undoable step. It takes about ten seconds, and you can go on meanwhile: look around, change tones, or paint over spills yourself; what is gone by then isn't outlined. Where outlines lie over each other, a click goes to the smallest. The line at the bottom shows how far it has got. <kbd>Esc</kbd> or *Stop* ends it, and so does choosing another tool, or changing something that alters the scan itself, such as a lens correction or *Mottle*. There may be hundreds of small drops. Only drops that came out darker than their surroundings in the picture are looked for, as lighter ones can't be told from small clouds. Very faint drops are only outlined near clearer ones, as thin cloud looks the same; paint over any that are on their own. Large splashes are found even where they cross a cloud. If one isn't outlined as a whole, press <kbd>Esc</kbd>, paint over it yourself, and search again, as what is left of a splash that was repaired in part is hard to repair. Runs down the film are followed from end to end. Short or partly hidden edges may be missed; paint along those afterwards with *Edge*. A faint run that is missed is best painted over with a narrow brush, along all of it, before you repair the rest, as hardly any of it can be told apart afterwards. It is made for skies and other even areas; the outline of a cloud can look the same as an edge, so click those to leave them alone, or lower *Sensitivity*.

![The sky over a city with what was found outlined: hundreds of small red rings around drops, larger ones around splashes, and long ones along faint edges](images/spill-found.jpg)

| Before | After |
|---|---|
| ![A city seen from a hill with dry grass; dark drops, smears, and a finger-shaped splash cover the cloudy sky, and a wide faint arc runs across it](images/spill-before.jpg) | ![The same picture with only clouds in the sky](images/spill-after.jpg) |
| ![The sky from close up: dark drops and long runs lie over the clouds, with a large splash at the right](images/spill-sky-before.jpg) | ![The same clouds without the drops and the splash; a few faint traces are left](images/spill-sky-after.jpg) |

*Find* outlined 338 places here, and all of them were repaired as they were, with nothing painted by hand. The two close-ups have about twice the contrast. A few faint traces are left, mostly where drops lay over the bright clouds.

### Mottle from backing paper

Roll film that is past its date, or was kept warm or damp, can pick up a pattern from its backing paper: small, soft, dark flecks all over the picture, best seen in skies and shadows. Raise *Mottle* under *Film defects* to even them out. At 100 everything that was found is taken away, and at 0 nothing. There is nothing to paint or to measure, as the app goes by how uneven the calm parts of the scan are. Only the density of the flecks is taken away, so the picture under them and the grain stay, and lines and edges are left alone. It is usually the whole roll that has it, so *Mottle* is among the settings that are copied and pasted unless you leave it out; see [Copy and paste](#copy-and-paste).

| Before | After |
|---|---|
| ![A round castle between two statues under a pale, cloudy sky, which is covered in faint dark flecks](images/mottle-before.jpg) | ![The same picture with a clean sky](images/mottle-after.jpg) |
| ![Part of the sky from close up: soft dark flecks between the clouds, and a few thin scratches](images/mottle-sky-before.jpg) | ![The same clouds and scratches without the flecks](images/mottle-sky-after.jpg) |

This is *Mottle* at 100. The two close-ups have about five times the contrast, to show the flecks better. The clouds are still there, and so are the scratches, which are for *Dust*.

Small, soft, dark spots that belong to the picture can look just like flecks, such as eyes in a face that is out of focus. Click the eye of *Film defects* to compare, and lower the slider if they get too light. A few flecks may stay in detailed parts of the picture, and numbers or symbols from the backing paper are too large to be found. Sharp specks and scratches are for *Dust*.

Round spots that are in the same place in every scan are not on the film, but shadows of dust on the camera's sensor. They can be repaired like this too, but cleaning the sensor, or a *Flat field* with *Remove shadows of dust*, takes care of the whole roll.

### Exposure and development

*Judge Exposure and Development…*, in the *Image* menu and when you right-click, tells how a roll was exposed and developed, as the zone system judges a negative, so that the next roll can be better. It changes nothing. Select the frames of the roll in the grid, or use it on the open picture.

- *Exposure* goes by the deep shadows: the clearest hundredth of the picture. Zone I, the first tone with any detail, is 0.10 above the film base. Much thinner, and the shadows hold little detail, so the film wants more exposure, or a slower rating. Much denser, and it had more than it needs.
- *Development* goes by the range from the deep shadows to the bright highlights, the densest hundredth. A normal negative spans about 1.20 from Zone I to Zone VIII. A roll with more is developed too long for its scenes, and the report says by how many zones, as N−1 or N−2 for shorter development, or N+1 for longer. Only frames whose shadows had enough exposure count, because in thin ones the film had little contrast.

Frames with thin or dense shadows are named. Crop the frames to the picture first, as the shadows and highlights are measured inside the crop; the film base is measured on the whole scan, so it counts for this when the edge of the film shows there. Scenes of low or high contrast, such as fog or night, move the numbers too, so a whole roll tells more than a frame, and it's a guide for your own film and developer rather than a rule. Flare in the scanning lens can make the densest highlights measure a little thinner than they are. For single spots, the status bar shows the density under the pointer, above the film base the picture has in *Film*.

## Tools for color film

Only negatives and slides in color have these. They also have the tools for [every picture](#tools-for-every-picture), for [film](#tools-for-film), and for [color](#tools-for-color).

![The tools Color head with cyan, magenta, yellow and density, Flat field, and Film with Negative and Positive](images/color-film-tools.jpg)

### Color film step by step

1. Choose *Film* and *Color*, and for a slide *Positive* in *Film*.
2. Crop to the picture in *Frame*, then press *Auto* in *Film*, so that only the picture is measured. For several frames of one roll, [measure them together](#measuring-a-roll-in-color) instead, so that their colors match.
3. Set how light it is with *Density* in *Color head*, then take away what is left of a color cast with *Magenta* and *Yellow*. In the *Parade*, something grey is equally high in all three colors.
4. Grade it with the wheels, *Contrast*, and *Saturation*, then go on to *Masks* and *Heal*.

To do the same to more pictures, [copy and paste](#copy-and-paste) the settings, or save them as a [preset](#presets).

### Color head

*Color head* has the dials of an enlarger for film: *Cyan*, *Magenta*, *Yellow*, and *Density*, in hundredths of density. They work as in the darkroom. For a negative, adding a filter takes its own color away from the picture, and adding density makes it lighter; for a slide it is the other way round. They start at what the film was measured to need, on the scale of real enlargers: about 50 magenta and 50 yellow for film with an orange mask, and more for film without one. No paper or enlarger is quite like another, so take the numbers as a guide. *Density* is lower for thick negatives, which need more light. If you copy the *Color head* to another picture, it gets the same numbers. Change magenta and yellow first, and leave cyan at 0.

### Setting black and white points by hand

Black, white, and the balance of the colors are measured in the scan once. Crop to the picture and press *Auto* in *Film* to measure them better, as the light around the film counts as well otherwise. A slide in its mount is measured without the mount and the light around it, but cropping to the picture first is still surer.

If *Auto* in *Film* doesn't get black and white right, set them yourself. Each color of the film has its own, and the numbers are the mean of the three:

- *Pick base* (<kbd>B</kbd>): click clear film, such as the border of a frame, and it becomes black. *Pick highlight* (<kbd>W</kbd>): click the densest part, and it becomes white. For a slide the buttons are *Pick white* (<kbd>B</kbd>) and *Pick black* (<kbd>W</kbd>). What you click loses its color, so choose something that was white or black, and not a red sunset.
- *Film base*, or *White point* for a slide, moves black and white together. *Range* says how far apart they are: less gives more contrast. Both move all three colors along, so they stay balanced.

The balance of the middle tones and the numbers of the *Color head* stay as they are. What you have set stays when you change the flat field or switch between *Negative* and *Positive*. *Auto* measures it anew.

### Measuring a roll in color

On their own, color negatives are each balanced by what is in them, so the colors can change from one frame to the next. [Measured as one roll](#measuring-a-roll), they all get the same balance, found in all frames together, and the same film base in red, green, and blue each. A frame full of leaves or of sky then no longer shifts the colors.

- With the range as well, all frames are developed exactly alike, and differ only as the negatives do.
- With the film base only, each frame still goes from black to white by itself, but in the colors of the roll.

The filters of the *Color head* are set to what the roll needs, and what you had changed there is added to them again. Use *Color head* or *Grade* for frames taken in another light. Crop the frames to the picture first, and scan the roll with one camera: frames from another camera than most are left alone. If monochrome and color negatives are selected together, each kind is measured as a roll of its own. [Black and white set by hand](#setting-black-and-white-points-by-hand) are replaced, as with *Auto*. *Auto* in *Film* measures a frame by itself again.

### HDR for color film

[HDR](#hdr) has one more slider for color film. *Highlight color* says how far each color goes its own way. At 100% each color gets brighter by its own density, which brings out the most color and tones in a sky. At 0% all colors get brighter alike and keep the look of the normal picture, which suits fireworks and flames, as they could turn greenish otherwise. Negatives start at 50% and slides at 0%, as white water or the edge of the sun easily gets a tint in them. Each kind keeps its own value if you switch between *Negative* and *Positive*.

*Smooth grain* leaves fine detail such as sparks or falling water alone.

A color slide has little left between its light tones and clear film, so HDR makes more of those differences than there was in the scene. That suits the sun, lamps, and reflections best. In a plain white sky there may be nothing to bring out but grain; raise *Start* or lower *Above white* there.

## Tools for monochrome digital pictures

Only digital pictures in monochrome have this. They also have the tools for [every picture](#tools-for-every-picture), for [digital pictures](#tools-for-digital-pictures), and for [monochrome](#tools-for-monochrome).

### Mixing colors to monochrome

*RAW to monochrome* always mixes the picture from red, green, and blue, with the white balance of the camera. *Red mix*, *Green mix*, and *Blue mix* say how much of each: more red darkens a blue sky, as a red filter does. *Pick neutral* and *As shot* set the white balance before that. With a monochrome camera there is nothing to mix.

## Tools for color digital pictures

Only digital pictures in color have these. They also have the tools for [every picture](#tools-for-every-picture), for [digital pictures](#tools-for-digital-pictures), and for [color](#tools-for-color).

![The tools White balance with Process, Match color chart, Temp and Tint, then Flat field and White point](images/color-digital-tools.jpg)

### Digital color step by step

1. Choose *Digital* and *Color*.
2. Choose a [*Process*](#process-and-camera-profiles) if you have a profile for the camera, or stay with *Embedded*.
3. Set the white balance with *Temp* and *Tint*, or pick something grey in the picture.
4. Set *White point*, or press *Auto* there, then grade with the wheels, *Contrast*, and *Saturation*. *Roll-off* eases bright parts into white.

To do the same to more pictures, [copy and paste](#copy-and-paste) the settings, or save them as a [preset](#presets).

### White balance

*White balance* has *Temp* in kelvin and *Tint*. A higher temperature makes the picture warmer, and a higher tint more magenta. Other programs may give slightly different numbers for the same light. *As shot* goes back to what the camera has written into the file. The Leaf Aptus-II 5 writes the same there whatever the light, so its pictures start in daylight, and the button is called *Daylight*.

### Process and camera profiles

Every camera sees colors in its own way, and *Process* is how they are turned into real ones. It is in *White balance*.

- *Embedded* goes by the color data that comes with the RAW file. It is there for every camera, and what pictures start with.
- *Film* is only offered for select cameras.
- *Match color chart* makes one for your camera and your light, with a picture of a chart.
- *New Process…* makes one of your own, where you choose [the demosaic and the matrix](#make-your-own-process).
- *Import…* adds a camera profile (`.dcp`), a 3D LUT (`.cube`), or a Lightroom profile (`.xmp`) and uses it. A camera profile takes the place of *Embedded*. The other two work on top of it, after *White point*, and highlights brighter than white pass through them as they are.

The app keeps a copy of what you import in `~/Library/Application Support/Fotochema Monochrome/Processes`, so the original can go. *Show in Finder* opens the folder: delete a file there to remove it, or put more in, also without *Import…*. They are in the menu the next time you open it, also from folders inside. To use profiles where they are, without a copy, add their folder under [*Settings › Paths*](#folders-for-profiles), which *Profile Folders…* in the menu opens. What is made for another camera than the one that took the picture isn't in the menu: camera profiles, color charts, and Lightroom profiles that are limited to a camera. If a picture has one all the same, for example pasted from another, the app says so and uses *Embedded*. A picture only remembers the name of the file. If it is gone, the picture is shown with *Embedded* and says so.

- A camera profile, as Lightroom and Camera Raw use them, is made for one camera. Lightroom keeps its own in `/Library/Application Support/Adobe/CameraRaw/CameraProfiles`. Those in *Camera* imitate the picture styles of the camera.
- *Tone curve* is offered if the camera profile has one, and adds the contrast it was made to have. It is off to begin with, so that you only get the colors. It comes before the whole grade, so set the brightness with *White point* first: the profile changes dark and light colors differently. *Adobe Standard* has no curve in its file, as Lightroom adds its own.
- A `.cube` file doesn't say what it is made for, so choose it under *Process*: *Gamma 2.4*, as video is graded for, or *Rec. 709*, the curve of video cameras. Both take the colors to be those of Rec. 709, in and out. The choice is saved with the picture. Tables that expect log footage come out wrong.
- Of a Lightroom profile (`.xmp`) only the table of colors is used. Sliders and curves in it are left out, and a profile without a table can't be imported.

#### Matching a color chart

For pictures taken in a studio, or anywhere the light stays the same. You need a chart with 24 patches: a Calibrite or X-Rite ColorChecker, or a Datacolor SpyderCheckr 24.

1. Take a picture of the chart where your subject will be, evenly lit, without glare, and with no patch overexposed.
2. Open it, choose *Digital* and *Color*, and press *Match color chart* in *White balance*.
3. Drag from one corner patch of the chart to the opposite one, then drag the corners until each square lies inside its patch. It doesn't matter which way up the chart is. Drag inside to move it all.
4. Press *Match* or `Enter`.

The app sets the white balance by the grey patches, finds the colors by the others, and saves both as a process named after the picture. It says how far the patches are still off in CIEDE2000, where 1 is a difference you can just see side by side. About 2 to 4 is usual. If it is much more, look for glare, uneven light, or a square that isn't inside its patch.

In the other pictures from the studio, choose it under *Process*. That sets the white balance too, and you can still change it. For many pictures at once, copy the process and the white balance from one and paste them to the others. Exposure isn't matched.

It only works for pictures from the same camera. With another one the picture is shown with *Embedded*, and the app says so. Take a new picture of the chart when the light changes.

#### Make your own process

*New Process…* in the menu asks for a name and two choices, and starts with what the picture has now:

- *Demosaic* is how the colors that each photosite didn't see are [worked out](#demosaicing-and-cleaner-edges): *LMMSE*, or *Malvar-He-Cutler*, the simpler one of older versions. It makes no difference for pictures that are demosaiced already.
- *Matrix* is where the colors come from. A line below it says what that means for the open picture.

For *Matrix* there are these:

- *Embedded* takes the matrix in the RAW file, or LibRaw's if there is none, as without a process. LibRaw is what the app reads RAW files with, and it knows many cameras.
- *RAW file* only takes the one in the file. Most DNGs have one, but many cameras don't write any.
- *LibRaw* takes the one LibRaw has for the camera, even if the file has another.
- *Film* is there for the same cameras as in the menu of *Process*.
- Camera profiles, color charts, and tables that you have are listed too, and *Import…* adds another.

*Create* saves the process and uses it. From then on it is in the menu for other pictures as well, unless they don't have the matrix it asks for. *Temp* and *Tint* show the same numbers whatever the matrix. A process can't be changed later, so that pictures that use it stay as they are. Make a new one instead: if you give it the same name, it gets a number. Processes are only for digital pictures in color.

### Noise reduction

Pictures taken with little light, or brightened a lot, are grainy and have colored specks. *Noise reduction* takes that away.

Press *Enable*. The app measures how much noise the camera has made in this picture and how much of it can be seen, and chooses the settings by that. A clean picture is left nearly as it is. Finding the noise takes a few seconds, more for large pictures; you can go on working meanwhile, and the status bar shows how far it is. At first the picture is shown as it was. *Enable* again turns it off, and the next time your settings are still there.

- *Luminance* is how much of the noise in light and dark goes away. *Auto* leaves a little of it, as surfaces without any look like plastic.
- *Color* is how much of the colored specks and blotches goes away. Usually all of them can.
- *Standard* and *AI* are two ways of finding the noise; see below.
- *Detail*, which is only there for *Standard*, keeps more of the finest texture when it is higher, along with some noise, and makes everything smoother when it is lower. The noise has to be found again for it, which takes a few seconds each time.
- *Auto* chooses *Luminance* and *Color* again. Use it after making the picture much lighter or darker, as that changes how much noise can be seen.

While you drag *Luminance* or *Color*, the picture changes when you let go. Look at it at 1:1 (<kbd>Z</kbd>), as most noise can't be seen when the whole picture is in the window, and use [before and after](#before-and-after) to compare. Broken photosites, which are bright colored dots in the same place in every picture, go away as well.

It works best on RAW files. A TIFF has been through another program, which has changed the noise, so there less of it is found.

*AI* finds the noise with a neural network, which has learned what pictures look like. It is better at telling fine detail from strong noise, so use it for pictures with very little light or that were brightened a lot. With less noise there is little difference, and *Standard* is quicker. *AI* needs a model, which the app downloads once, 117 MB, when you press *Download* in *Settings › AI Models*. After that it works without a connection: pictures are never sent anywhere. It only works on RAW files.

Each edit remembers which version of the model it was made with, and the panel names it. So when there is a newer one, pictures you have finished stay as they are; to use the newer one, press *Change to*. *Settings › AI Models* lists every version the app knows, the older ones too, for this and for [Smart looks](#smart-looks), with its size and whether it is downloaded. The icon at the end of a line downloads or removes that version, and ⓘ explains what the app uses it for, who made it, and its license. You can remove one and download it again at any time. If you open a picture whose version isn’t on this Mac, the app asks whether to download it. Until it is there, the picture is shown and exported with *Standard*, and the edit stays as it was.

Here are three pictures at 1:1. In each, the left is without noise reduction, the middle, marked *ours*, is *Standard*, and the right, marked *ai_neg*, is the model for *AI*.

![A dark panel with white letters under a metal edge, three times: full of colored specks on the left, clean with faint blotches in the middle, and clean on the right](images/arc_cmp.png)

A Hasselblad X1D II at ISO 12800, brightened a lot. *AI* leaves the dark panel more even.

![Ribbed metal beside a red ring, three times: grainy on the left, and smooth with all the ribs in the middle and on the right](images/job_cmp.png)

The same camera at ISO 25600, with more light. Both ways are nearly alike.

![Somebody holding a camera in front of a brick wall, three times: grainy on the left, and cleaner in the middle and on the right](images/canon_cmp.png)

A Canon EOS 10D from 2003 at ISO 800. *AI* is a little cleaner, with about as much detail.

*Blur* with *Keep edges*, in [*Detail*](#presence-and-detail), is for film grain.

### HDR for digital color

Here [HDR](#hdr) goes by your grade instead of the density of film. What the grade pushes above white runs into white in the normal picture, where it loses its color. In HDR it goes on above white, so the sky around a low sun keeps its color and glows. It begins where *Roll-off* does, so there is no *Start*, *Highlight color*, or *Smooth grain*. Where the sensor was full, as in the sun itself, the picture is white whatever the grade.

There has to be something above white for this: raise *Exposure* or *Gain* until the rest of the picture looks right. If there is nothing, it says so below the sliders.

### Moiré

Cloth, roofs, and other patterns about as fine as the photosites can get colored bands that aren't there in life. Cameras without a low-pass filter in front of the sensor, such as many of medium format, show this the most. *Moiré*, the third tool of [*Heal*](#healing-dust-and-scratches), takes the false color away.

- Paint over the bands, in one or several strokes. The brush can be much larger than for dust, and the edge of a stroke fades out.
- *Amount* is how much of the color goes away. After painting it changes that stroke, and the next one starts with the same. Click the outline of an earlier one to change it again.
- Large strokes take a second or so. The line above the status bar shows how far it has got, and you can go on meanwhile.

| Before | After |
|---|---|
| ![A dark robe up close, with curved blue and brown bands across its fine weave](images/moire-before.jpg) | ![The same cloth in an even dark color, with its weave still sharp](images/moire-after.jpg) |

A black robe from a Hasselblad X1D II, which has no low-pass filter, at 1:1. The colors are made three times as strong here, to show the bands better.

Light and dark stay as they are, so the weave keeps its detail. But if the pattern also made false stripes of light and dark, those stay too: they can't be told from real ones.

Paint only where the bands are. Thin colored threads and other small things may lose some of their own color; lower *Amount* there, or leave them out. Repairs are made in the order you add them, so take the moiré away first and do the dust after that.

### Healing with AI

*AI*, the last tool of [*Heal*](#healing-dust-and-scratches), fills what you paint over with a neural network, which makes up what could be there by what is around it: lines, edges, railings, and bricks go on behind what you take away. Use it where there is nothing alike nearby to copy, and for small objects. For specks, and in skies and other even areas, *Dust* does as well.

It needs a model, which the app downloads once, 208 MB, when you press *Download* under the tool or in *Settings › AI Models*. After that it works without a connection: pictures are never sent anywhere.

- Paint over *all* of what should go, with its shadow and a little around it. What is left at the edge of the stroke is taken for part of the picture and carried on.
- Keep the stroke off things that should stay, as their colors can spread into the repair.
- The smaller the repair, the sharper it gets. Large objects leave an area that looks right from afar but soft from close up.
- What was behind an object is a guess. Look at it at 1:1.
- *Find* is only there for *Dust*, and always copies. If one of its repairs doesn't look right, remove it and paint over the place with *AI*.

Each repair remembers which version of the model it was made with, as [noise reduction](#noise-reduction) does, so it stays as it is when there is a newer one. Without that model, the app asks whether to download it, and until it is there the repair is copied from nearby.

## Working on many pictures

### Saved edits

Edits save automatically to a JSON sidecar next to the RAW (`B0002669.3FR.fcm`) and come back when you reopen it. The RAW is never written to. A sidecar that can't be read is kept as `.fcm.bak`. Undo history is not saved.

### Copy and paste

*Copy…* lists the tools of the picture and their parts; tick what to take along. Red dots mark what was changed in the picture, and *Changed* ticks exactly those. The choice is remembered. *Paste* applies it to the open picture, or to everything selected in the grid. What belongs to one picture starts unticked: film base and range, orientation, straighten, crop, repairs, *Smart looks*, and masks. Pasted *Smart looks* find the sky, people, and faces of the other picture. Pasted repairs and masks replace the ones already there. A crop lands on the same part of the scan, and a lens profile is worked out again for the other picture's aperture. Ratings are never copied. Between a color and a monochrome camera, *RAW to monochrome* and *Flat field* are left out, as they only suit the sensor they were made for; the same goes for presets. Between film and digital pictures, the conversion, *Film*, and both lenses are left out, unless *Film or digital* is ticked and the picture becomes the same kind. <kbd>Cmd</kbd>+<kbd>Z</kbd> in the grid takes back the last paste, leaving out pictures edited since. Pictures whose sidecar can't be read are skipped.

### Whole rolls of film

The frames of a roll can be [measured together](#measuring-a-roll), in monochrome and [in color](#measuring-a-roll-in-color). Together they also show the [distortion of a lens](#finding-the-distortion-of-a-lens) without a profile, and, in monochrome, how the roll was [exposed and developed](#exposure-and-development).

### Presets

The *Presets* menu, above the tools and in the grid's toolbar, saves chosen parts of the current edit under a name and applies them to the open picture or to everything selected in the grid. Applying copies the settings, so later edits don't touch the preset, and changing or deleting a preset doesn't touch pictures. *Save as Default…* sets what every picture without saved edits starts with; nothing is written next to those until you edit them. *Reset Default to Factory Settings…* removes it again. Applying *Default* gives a picture that look back, but keeps what belongs to the film, as a new version from a preset does; see the table under [Versions](#versions). Presets are files in `~/Library/Application Support/Fotochema Monochrome/Presets`.

### Versions

A picture can have several numbered versions, each a complete edit of its own with its own undo history. The *Version* menu switches between them, and starts a new one from the version in use or from a preset. One started from a preset begins as a picture without edits does, with the default look, and keeps from the version in use what belongs to the film rather than to the look. Then the preset is applied, and what it has always wins:

| Section | Kept from the version in use |
|---|:---:|
| Film or digital, monochrome or color | ✓ |
| *RAW to monochrome* | |
| *Flat field* | ✓ |
| *Film*: film base and range | ✓ |
| *Film*: negative or positive | |
| *Scanning lens* | |
| *Taking lens* | ✓ |
| *Frame*: orientation, straightening, and crop | ✓ |
| *Perspective* | ✓ |
| *Grade*, *Point curve*, *Film look*, *Color slices*, *Toning*, *Presence*, *Detail*, *Vignette* | |
| *Noise reduction* | ✓ |
| *Film defects*: mottle | ✓ |
| *Heal*: repairs of dust, drying marks, spills, and patches | ✓ |
| *Masks*, also those found for fog and bands | |
| Metadata | ✓ |

In the grid, <kbd>Cmd</kbd>+<kbd>'</kbd> starts a new version of every selected picture, to which a preset can then be applied. The grid, pasting, and exports use the version chosen last; thumbnails and exported files say which one if there are several. The rating belongs to the picture. All versions are in the sidecar. Versions of the app from before this feature can't read a sidecar with several.

### Stitching panoramas

Pictures that overlap can be joined into one large picture, if they were taken in one of two ways: by turning the camera, or with a technical camera by moving the back behind a lens that stays where it is. The app finds out which it was. Select them in the grid, and choose *Image › Stitch Pictures…* or *Stitch* in the right-click menu. The order doesn't matter, nor how many rows there are, but each has to overlap others by about a fifth or more, with something to recognise there.

The app finds where each picture belongs, hides the seams where the pictures agree best, and evens out differences in exposure. It asks what to keep: *Rectangle* is the largest one inside the outline, and *Everything* the whole outline with black around it. The result is a new DNG next to the pictures, named after the first one with *-Stitched* at the end. It is edited like a RAW: white balance, highlights, and the range of the sensor are all there. The pictures themselves aren't changed. *Stop* in the toolbar ends it without writing anything.

- **Turning the camera** needs the focal length, which most lenses tell the camera, and a camera whose sensor size is known. The result is as if projected on a cylinder: the horizon is level and straight, and upright lines stay so, but other long straight lines are bent. Keep the focal length and focus the same. If something is close, turn the camera around the middle of the lens rather than around the tripod screw, or near things don't fit.
- **Lens correction** is used for a turned camera: the [profile](#lens-profiles) and *Vignetting* of the first picture are applied to all of them, and they fit together better with one. If no profile was found by itself, choose one for the first picture before stitching. Where only the back moved no lens is corrected, as its middle is in another place in each picture.
- **What else is used of their edits** is the [*Flat field*](#flat-field) of each picture, as falloff and color cast are different at each position of the back. Set it before stitching, since it can't be done afterwards. DNGs that Lightroom has corrected with its *Flat-Field Correction* bring their own. Everything else, such as exposure, crop, and repairs, is left out, so do that on the result.
- **Size.** Results more than 16384 pixels wide or high are made smaller to fit, see [Cameras and scanners](#cameras-and-scanners).
- **Things that moved**, such as clouds, branches, and people, are taken from one picture each where possible. Look along the edges of them at 1:1.
- **Exposure** may differ a little between the pictures. It is best to keep it, and the focus and aperture, the same.
- **How well they fit** is said in pixels when it is done, and how the app thinks they were taken. Around one or less is good; a few are usual where something close was photographed with a turned camera. Pictures taken while walking along something don't fit, and the app refuses those that it finds no place for.

### Focus stacking

Close up, no single picture is sharp from front to back. Take several, each focused a little further away, and the app makes one of them that is sharp wherever any of them is. Select them in the grid, and choose *Image › Focus Stack Pictures* or *Focus Stack* in the right-click menu. The order doesn't matter, and there is nothing to set.

The pictures are laid on each other first, as focusing changes how large things are and the camera may have moved a little. Then each detail is taken from the picture that shows it best. The result is a new DNG next to the pictures, named after the first one with *-Stacked* at the end. It is edited like a RAW: white balance, highlights, and the range of the sensor are all there. The pictures themselves aren't changed. *Stop* in the toolbar ends it without writing anything.

- **Taking them.** Use a tripod, and keep the aperture, the exposure, and the light the same. Take steps small enough that what is sharp in one picture overlaps with what is sharp in the next: nothing can make sharp what no picture shows sharp. A moving subject appears in several places.
- **Framing.** The result shows what the picture with the narrowest view shows. It is as large as one picture.
- **Edits.** Of the edits of the pictures only the color fringes of the [lens profile](#lens-profiles) are corrected before stacking, if they have one, as that can't be done afterwards. Distortion and *Vignetting* are corrected in the result, like in any RAW. A [*Flat field*](#flat-field) goes over to the result. Everything else, such as exposure, crop, and repairs, is left out, so do that on the result.
- **Pictures that don't fit** to the others are left out, and named when it is done. It also says how closely the others fit, in pixels: around one or less is good.
- **Kinds of pictures.** All have to be from the same camera, and all in color or all monochrome. Finished pictures, such as JPEG and ordinary TIFF files, can't be stacked.
- **Glass and contours.** Where something sharp is seen through or right next to something that is out of focus, both can show up on top of each other. Look at such places at 1:1.

### Importing from Lightroom Classic

*File › Import from Lightroom Classic…* takes over some of what you did there. Quit Lightroom first, then choose its catalog, the file that ends in `.lrcat`. The app asks whether to import the pictures of the folder you are in, with the folders inside it, or all of the catalog, and shows the grid while it works. The catalog and your pictures are not changed.

The question has boxes for what can be left out, and its numbers follow them:

- **Match the look** makes digital pictures roughly as bright and colorful as they were there. Without it you get the crop, white balance, and so on, with the tones to start from yourself.
- **Plugins › Negative Lab Pro** turns film that was converted with it into a picture here as well. Without it, scans of film come in as they are, cropped and turned. It is only there if the catalog has such pictures.

Decide before importing: a picture that has been imported isn’t changed by importing again. To choose differently, take the import back first.

| From Lightroom | What it becomes |
|---|---|
| Stars | The rating, unless you have rated the picture here |
| Crop, angle, rotation, and flips | *Frame*, in a version called *Lightroom* |
| White balance, if you changed it | *White balance*, in the same version, for RAWs that are digital and in color |
| Exposure, contrast, highlights, shadows, whites, blacks, and the curve, together with what the camera profile does to any picture | *Exposure* and a *Curve*, in the same version |
| Saturation and vibrance | *Saturation* and *Color boost*, in the same version |
| Black and white | Monochrome |
| Film converted with Negative Lab Pro | *Film*, as a negative or a slide, in color or monochrome, with the tones as a *Curve*, in the same version |
| Virtual copies | A version each, called *Lightroom* and the name of the copy |
| Captions | The caption in the metadata, where there is none |

The look is roughly as it was, not exactly, and the curve can be edited like any other. Lightroom adapts *Highlights* and *Shadows* to each picture, which one curve can’t do, so strong settings of them differ the most. The camera profiles of Hasselblad and Leaf were matched, and all others are taken to be like Adobe Standard. Clarity, texture, dehaze, the color mixer and color grading, masks, repairs, keywords, flags, and color labels are not imported. Pictures without edits in Lightroom look as they always do here. The white balance has the same temperature and tint as in Lightroom, but may look a little different, as each app describes cameras in its own way. For DNGs from Leaf backs it is the other way around: they look alike, and the numbers differ.

Film from Negative Lab Pro looks roughly as it did, not exactly. The app measures the film itself, and then follows the curves that the conversion left in the catalog, so you can go on with all tools from there. Looks such as *Frontier* are left out. Scans that don't use the camera profile of Negative Lab can come out darker. *Auto* in *Film* measures anew, but keeps the curves.

Nothing that you did here is replaced. If a picture has edits, what comes from Lightroom is added as another version, and the one you were using stays in use. Importing again only adds what is new: a picture that has a version called *Lightroom* keeps it as it is, and gets stars if it has none.

If some pictures are only in the cloud, tick *Download RAWs that are only in the cloud* to have them downloaded as they are needed. Otherwise that part is grey. Bars below it show how much of the disk is used, how much there is to download, and what is left afterwards. A bar is red if it doesn’t all fit: downloading stops when 5 GB are left on the disk. The files stay on the Mac afterwards; to get the room back, use the command of your cloud service for that. Pictures that were imported before are not downloaded again.

**Pictures that were moved** to other folders since are found by their name and size, and the question says how many. The app looks in the folder that holds nearly all pictures of the catalog, and beside it if some are still missing, but never through a whole disk or your whole home folder. The size has to be the same, as cameras use the same names again. So a DNG that was moved and has had its metadata changed isn't found: move it with Lightroom, or put it back, and import again.

Some things are left out:

- **Pictures that are only in the cloud**, unless you tick *Download RAWs that are only in the cloud*. They get their stars, and the rest when you import again with that, or after downloading them yourself.
- **Crops of pictures with corrected perspective** in Lightroom, as they would show another part of the picture.
- **White balance of MOS files from Leaf backs**, as Lightroom counts it in a way that isn't in the file. DNGs of them are fine.
- **Pictures that are gone**, or that were both moved and changed.
- **White balance of pictures converted with Negative Lab Pro**, as it belongs to that conversion. It is in the curves already.

In the grid, <kbd>Cmd</kbd>+<kbd>Z</kbd> takes back the whole import. *Stop* at the top ends it early, and keeps what was done so far.

### Importing from Capture One

*File › Import from Capture One…* does the same with a catalog or a session. Quit Capture One first, then choose the file that ends in `.cocatalogdb` or `.cosessiondb`. That of a catalog is inside the folder that ends in `.cocatalog`; where Capture One is installed, that folder looks like a file, and you can choose it itself.

| From Capture One | What it becomes |
|---|---|
| Stars | The rating, unless you have rated the picture here. If variants have different ones, the most |
| Crop and rotation | *Frame*, in a version called *Capture One* |
| White balance, if you changed it | *White balance*, in the same version, for RAWs that are digital and in color |
| Exposure, contrast, shadows, levels, and the curve, together with how bright Capture One shows any picture | *Exposure* and a *Curve*, in the same version |
| Saturation | *Saturation*, in the same version |
| Black and white | Monochrome |
| Other variants | A version each, called *Capture One 2* and so on |
| Descriptions | The caption in the metadata, where there is none |

The look is roughly as it was, not exactly, and the curve can be edited like any other. It was matched with pictures from a Sony FX30, so those of other cameras can differ more, and black and white pictures can come out flatter. *Highlight*, *White*, *Black*, *Brightness*, the color tools, layers, keywords, and color tags are not imported. Pictures without edits there look as they always do here. Crops of pictures with corrected keystone or that were flipped are left out as well, as are JPEGs and what is in the trash of Capture One. *Match the look* can be turned off here too. All else is as with Lightroom: nothing you did here is replaced, pictures that were moved are found, those in the cloud can be downloaded, and <kbd>Cmd</kbd>+<kbd>Z</kbd> in the grid takes it back.

## Proofing for paper

*Proof* (<kbd>P</kbd>) shows the picture as it would look in print, surrounded by the white of the paper. It is only for looking: exports, thumbnails, and saved edits stay as they are. All tools keep working, so you can edit for the paper, and the histogram and waveform go on showing the picture itself. Cropping shows the picture without it.

![The picture on the white of matte paper, with the choice of paper, Paper white, and Warnings at the top of the side panel](images/proof.jpg)

While it is on, the paper is chosen above the *Version* menu in the side panel. The list has the printer profiles installed on the Mac, and *Choose a Profile…* takes any other `.icc` or `.icm` file for a printer and paper. *Matte*, *Glossy*, and *Baryta* are for when you have no profile. They are typical papers, not yours, so take them as a rough guide. For a profile, choose *Perceptual* or *Relative* as you will when printing; *Relative* is with black point compensation.

*Paper white* shows how dark and tinted the paper is. The picture looks dull at first, until your eyes get used to it. *Warnings* marks shadows in red that differ in the picture but will look the same as black in print. What is pure black already isn't marked. In color, and with a profile, it also marks colors that the printer has no ink for and that will look clearly different, such as strong blues and greens. The approximate papers only know how light and dark a print gets, so they mark shadows alone. With the pointer on the picture, the status bar also shows how light that spot will be in print.

With *Compare* on as well, the line divides the edited picture on the left from the print on the right.

*New version for this paper* starts a version named after the paper to make changes in, so that the other versions stay as they are. Whenever you go back to it, it is proofed on that paper. Choosing another paper there is only for looking, and is forgotten when you leave.

## Metadata and export

### Metadata

*Metadata…* (<kbd>Cmd</kbd>+<kbd>Shift</kbd>+<kbd>I</kbd>) opens a small window for what a scan can't know: camera, lens, film, ISO, frame, exposure, date, GPS location, developer and development, caption, creator, and copyright. Exported files contain what is in this window and nothing about the camera that copied the negative. If the RAW is the original, *Copy from RAW* takes over what it says. *Copy from Taking lens* fills in the lens from the profile chosen there, with its maker and focal length if they are known; a zoom leaves the focal length to you. Makers of cameras and lenses are suggested, old ones too, and the models of the camera maker filled in, or of all of them if there is none. Lenses are suggested from the lens profiles, and everything typed before is suggested again, as is what your default settings and presets fill in, but any text will do. *Shutter speed* and *Aperture* have lists of the usual values to pick from, and any other can be typed. Nothing changes until *OK*, and *Cancel* (<kbd>Esc</kbd>) gives up all of it; until then the picture can be zoomed but not edited. A red dot marks each field you have changed. Click it to keep that field as it was. Dates can be partial (`1998-10`), and locations can be pasted from a map as decimals or degrees, or picked with *Map…*. All of it belongs to the edit: it can be undone, copied, pasted, and saved in presets. *Save as Default…* with only *Creator and copyright* ticked puts your copyright on every picture without saved edits. The export dialog has checkboxes to leave out the camera and caption, the location, or the copyright. Every exported file also says that Fotochema Monochrome made it, and which version, under *Software*. The film is also written as a keyword, so that Lightroom and others can search for it. The frame, developer, and development are written where the program AnalogExif looks for them; most others don't show them.

To fill in several pictures at once, such as the film and camera of a whole roll, select them in the grid and choose *Metadata of … Pictures…* from the right-click menu, or press <kbd>Cmd</kbd>+<kbd>Shift</kbd>+<kbd>I</kbd>. A field shows what they have in common, or *Several values* where they differ. Only the fields with a red dot are saved, and they become the same in all of them; everything else stays as each picture has it. Click a dot to leave that field alone after all, which also brings back *Several values*. To empty a field with *Several values*, type something into it, press <kbd>Tab</kbd>, and delete it again. *Frame* can count: `1+` numbers the pictures 1, 2, 3, and so on, in the order of their file names, `36-` goes down from 36 for film that was scanned from its end, and `12A+` goes on to 13A. It goes into the version in use, and a picture without saved edits has them from then on. *Copy from RAW* and *Copy from Taking lens* are for the open picture only. <kbd>Cmd</kbd>+<kbd>Z</kbd> in the grid takes it all back, leaving out pictures edited since.

*Map…* next to the location opens a map. Search for a place or an address, or move the map, then click where the picture was taken; the pin can be dragged. *Use Place* fills in the location. The map starts at the location the picture has, or else where you last picked one. It comes from Apple and needs an internet connection: Apple receives what you search for and which part of the map you look at, but nothing of your pictures. Nothing is sent before you open the map, and without a connection locations can still be typed or pasted.

![The Metadata window, with fields for the camera, lens, film, exposure, description, and copyright](images/metadata.jpg)

### What is written in the RAW

*Image > Show RAW Metadata* (<kbd>Option</kbd>+<kbd>Cmd</kbd>+<kbd>I</kbd>) opens a window with everything the original file says about itself: the camera and its settings, the exposure, the maker notes, and the XMP. It is there to be read only. What you fill in under [Metadata](#metadata) isn't in it, and neither are your edits. It is also in the right-click menu of a picture in the panel or the grid, and can stay open: it follows the picture you open or select. Files that are only in the cloud are not downloaded for it; open the picture first.

Type in the field at the top to find a tag or a value, such as `lens`. Point at a value that is cut off to see all of it. <kbd>Cmd</kbd>+<kbd>C</kbd> copies the value of the selected tag, or tags and values if several are selected. Tags have the names of the TIFF, Exif, and DNG standards, and the number in the file stands in brackets after what it means. The makers of cameras don't publish what is in their maker notes, so those tags only have a number. Of long values only the start or the size is shown. *Directories* are the parts of the file, such as the picture itself and its previews.

### Export folders and file names

One picture or many, exporting starts with the same window. *Export to* is a folder chosen afterwards, the folder of each RAW, or one folder kept with the settings. *Put in subfolder* adds a folder inside it, made if it isn't there, such as `Exports` next to each roll. *File name* is a pattern: text of your own, with names in braces that stand for something of the picture.

| Pattern | Becomes |
|---|---|
| `{name}` | File name of the RAW, `B0002669` |
| `{folder}` | Name of the RAW's folder, such as the roll |
| `{seq}`, `{seq:3}` | Its number in this export, `7` or `007` |
| `{version}` | Number of the version |
| `{date}`, `{year}` | Date taken, from *Metadata…* |
| `{film}`, `{camera}`, `{title}` | The same, from *Metadata…* |
| `{frame}`, `{developer}` | Frame on the film and developer, from *Metadata…* |

*Insert* adds them for you, and the line below shows what the first picture will be called. `{folder}_{seq:3} {film}` gives `Roll 12_007 HP5 Plus.jpg`. When a name has nothing to put in, the space or dash after it goes too, and a name that comes out empty is the RAW's. A picture with several versions gets `-v2` and so on unless the pattern has `{version}`. *If it exists* says what happens when a file of that name is there: a number is added to the new one, it is replaced, the picture is skipped, or, with *Ask each time*, the export waits and asks you which. When exporting several, the answer can count for the rest of them too. Pictures of one export never replace each other.

![The export window: where files go, the file name, and what the first one will be called, then format, quality, color, size, sharpening, and metadata](images/export.jpg)

### Export

16-bit TIFF, 16-bit JPEG XL (lossy or lossless), and 8-bit JPEG. *Size* sets the long or short edge, megapixels, or percent, and never enlarges unless told to. *Sharpen for* a screen, matte, or glossy paper comes last, at the final size, and is separate from the sharpening in the edit. The *Preset* menu in the window keeps all of its choices under a name, *Where files go* as well as *Files*; the four presets that come with the app set only *Files*, and the line under the menu says which kind is chosen. After changing a preset's settings, *Update* saves them into it. *Save as Preset…* needs a name no preset has. Presets are files in the same folder as the other presets. Files are greyscale, with a single channel and the sRGB tone curve. Only a picture with toning becomes an RGB file, in sRGB; *Color: Always greyscale* leaves the toning out instead.

[Pictures in color](#tools-for-color) are RGB files, and *Color space* says in which colors. *sRGB* looks right everywhere, but has no very strong reds, oranges, and greens. *Display P3* keeps more of them, for phones and screens that show them. The file says which it is, but a program that doesn’t read that shows Display P3 too dull. Pictures in monochrome are always in sRGB, toned ones as well.

JPEG files of pictures with [HDR](#hdr) on hold the normal picture and a gain map (ISO 21496-1, also readable as Ultra HDR), which says how much brighter or darker each part of it gets in HDR. Preview and other programs that know gain maps show HDR where the screen can, up to all of *Above white*, whatever your own screen had room for. Everything else shows the normal picture. These files are always RGB, even without toning, and somewhat larger. Digital pictures in color have it in either *Color space*, but not if *Color* is *Always greyscale*. Turn off *HDR* in the export options for files without the map.

For JPEG XL, *HDR* offers three choices for pictures that have it on:

- *None*: the normal picture.
- *Gain map*: the normal picture and a gain map by the same standard as in JPEG files. Everything shows the normal picture, but only programs that know the gain maps of JPEG XL show HDR, and macOS isn’t one of them yet.
- *In HDR only*: the picture in HDR, without the normal one, with the PQ curve and white at 203 nits. Preview shows it in HDR. On screens and in programs without HDR it looks darker than your normal picture, so keep another file for those.

With either of the last two the files are always RGB.

At full size, without straightening, perspective, or distortion correction, pixels are copied without interpolation.

### Copying a preview

*Edit > Copy Preview* puts the picture on the clipboard as you see it, ready to paste into a message or document, without exporting a file. It is always the whole crop, at up to 2048 pixels on the long side, whatever the zoom, and without outlines. Tools hidden with the eye are left out, as on the screen. *Compare*, *Proof* and its warnings, clipping and zones, and masks shown in red are all in the copy when they are on; the zone under the pointer is not. It carries no metadata.

## Printing

The *Print* page, next to *Edit* at the top, prints contact sheets or single pictures. *File › Print…* (<kbd>Cmd</kbd>+<kbd>P</kbd>) goes there too, and opens the print dialog as soon as the pictures are ready. The side pane shows the pictures of the folder, to choose what to print: click one to print it alone, <kbd>Cmd</kbd> or <kbd>Shift</kbd> click for more, and click beside them to choose none, which puts all of them on a contact sheet. It is the same selection as in the grid. Each picture is rendered at full quality, as for an export, at the size it is printed; this takes a second or so for each, and the progress shows at the bottom. Meanwhile the page shows the thumbnails from the grid, except on a *Straight* sheet, where they would show the edits. Later changes only render again the pictures that changed.

The paper is A4, A3, Letter, Tabloid, 8 × 10, or 11 × 14 inches, upright or on its side. *Sharpen for* matte or glossy paper sharpens at the printed size, as exporting does. *Save as PDF…* writes every page, with the pictures at 300 pixels per inch. *Print…* opens the print dialog; choose the same paper size there, and let the printer manage color, as the PDF says what its greys and colors are. <kbd>←</kbd> and <kbd>→</kbd> turn the pages.

### Contact sheets

Contact sheets lay out the pictures chosen, or all that pass the rating filter if none are. *As edited* shows each picture as you edited it. *Straight* shows all of them at one exposure and contrast, as on a contact print: the frame, polarity, flat field, and lens corrections are kept, and so are the film base and range, but not the grade, toning, masks, or repairs. That shows which negatives are thin or dense, and which are worth the work. Measure the frames as one roll first, so that they share a film base.

![The Print page: a contact sheet of five pictures in three columns on A4, with their names under them and the roll, film, and camera at the top](images/print.jpg)

*Columns* sets how many pictures go side by side; the rows follow from the shape most pictures have, and pictures of another shape are fitted into the same space. *Margins* and *Between* are in millimetres. Under each picture can go its file name and its rating, with its *Frame* from the metadata before the name if you want, and at the top of each page the folder, film, camera, and date, from the metadata of the first pictures that have them.

### Single prints

*Single* prints each picture chosen on a page of its own, or the current one if none are, always as edited. It fills the page inside the margins, or has the *Long edge* you set, and the size it comes to on the paper shows under the sliders. It sits in the middle, or *a little higher*, with more white below, which looks centred, as on a mounted print. A thin black line around it, as a filed negative carrier leaves, is drawn just outside the picture, so none of it is covered.

## Settings, devices, and assistants

### Settings

*Fotochema Monochrome › Settings…* (<kbd>Cmd</kbd>+<kbd>,</kbd>) holds what applies to the whole app rather than to one picture. *General* has whether measuring a roll asks each time, shares the film base and range, or only the film base, which way the film runs in the holder, along the long or the short side of the scan, for *Find* under *Heal*, whether pictures in color are shown in sRGB or Display P3, whether their scopes and clipping go by the export, the screen, or a video monitor, and how many steps the test strip starts with and how far apart. *Paths* has the [folders for profiles](#folders-for-profiles). *Export* has what the export window starts with, including where files go and how they are named; each export also keeps what it used for the next one. *Monitoring* is about [a video monitor](#a-video-monitor), *Panels* about [a color panel](#a-color-panel), *AI Models* downloads and removes the models for [noise reduction](#noise-reduction) with AI, and *Assistant* about [working with an assistant](#working-with-an-assistant).

While this window is in front, shortcuts and menu commands that would change a picture or a file are off, so <kbd>Cmd</kbd>+<kbd>C</kbd> and <kbd>Cmd</kbd>+<kbd>V</kbd> there copy and paste text, not the settings of a picture. Those that only change the view, such as zooming, still work.

### Folders for profiles

*Settings › Paths* lists the folders where the app looks for lens profiles and for camera profiles, in the order it looks in them. Its own come first, then the ones you add with *Add…*, in the order you added them, and last those of Adobe's software, which are only for lenses. If two folders have a profile for the same lens, the upper one is matched automatically, but both are in the menu. If two have a camera profile with the same file name, only the upper one is used.

- Folders inside them are included, so you can sort profiles into folders as you like. For camera profiles of the same name inside one folder, the one least deep inside is used.
- *Remove* only takes a folder off the list. Nothing in it is deleted. Pictures keep their lens correction, but those with a camera profile from there are shown with *Embedded* until the folder is back.
- A folder that can't be found, such as one on a disk that isn't connected, is shown in orange. Connect the disk and choose *Reload Profiles* in the lens tool's menu.
- *Show App's Folder in Finder* opens the folder with the app's own, *Lens Profiles* and *Processes*. What you put there is found without adding anything.

### A video monitor

With a Blackmagic UltraStudio, such as the UltraStudio Monitor 3G, or a DeckLink card, the picture can also be shown on a reference monitor or television connected to it. Install *Desktop Video*, the driver software from Blackmagic Design, connect the device, and turn on *Show the picture on an UltraStudio* in *Settings › Monitoring*. The page is greyed out while there is no driver software or no device, or if your copy of the app was built without support for it; it says which.

The monitor shows the whole cropped picture on black, however far you have zoomed in, and follows every change. *Before*, the test strip, proofing, clipping, and zones show there too, but not the window or its controls. In the grid it keeps showing the open picture.

- *Resolution* and *Frame rate* list what your device can do, from 1080p to 4K. The UltraStudio Monitor 3G goes up to 1080p and 2K. The frame rate only matters for what the monitor accepts, and for how soon it follows.
- *Signal*: *10-bit YCbCr 4:2:2* works with nearly every monitor. *10-bit RGB 4:4:4* keeps the full detail of color, which only toned pictures and those in color have, and some devices offer it only at lower frame rates.
- *Range*: *Standard, Rec. 709* for the normal picture. *HDR, PQ in Rec. 2020* also shows the highlights of pictures with [HDR](#hdr) on brighter than white, on monitors that can, even if your own screen can't. White is at 203 nits. Pictures in color also show stronger colors in this range, those of P3, while the standard range has those of Rec. 709, which are the same as in sRGB. What you chose for your own screen makes no difference here.
- *Monitor gamma*, for the standard range, and *Peak brightness*, for HDR: set these to what the monitor is set to, or the tones come out too light or too dark.

Only one program can use the device at a time. If another has it, such as DaVinci Resolve, the page says so; quit that program and come back. To give the device to another program, turn the monitor off or quit this app. If the device is unplugged, the picture returns once it is connected again.

### A color panel

The app can use the DaVinci Resolve Micro Color Panel from Blackmagic Design. Its knobs and the rings around the trackballs change the sliders on the *Edit* page. Many of its keys work there too. The trackballs [tone](#toning) the picture, or move the color wheels of a picture in color, and, with *Shift Up* held, move and shape a mask together with the rings.

Connect the panel with a USB cable, or press the Bluetooth button on its back and pick *Micro Color Panel* in the Bluetooth settings of macOS. Then turn on *Use the panel* in *Settings › Panels*. The app finds the panel by itself, whichever way it is connected and also if that happens later, and the page says how it is connected. *Battery* shows how full its battery is while the panel is on. If it is connected both ways, USB is used.

Turn a knob to change what is printed on it, and press it to go back to where it started. Fast turns go further than slow ones. The status bar names what you change and its value.

| Knob or ring | Changes | With *Shift Up* held |
|---|---|---|
| *Y Lift*, *Y Gamma*, *Y Gain*, and the left, middle, and right ring | *Lift*, *Gamma*, *Gain* | |
| *Contrast* | *Contrast* | *Paper grade* |
| *Pivot* | *Pivot* | |
| *Mid Detail* | *Clarity*; *Sharpening* with *Shift Down* | *Texture* |
| *Color Boost* | *Balance* of the [toning](#toning); *Mid blending* with *Shift Down*, in *Tritone* | *Blending* |
| *Shadows* | *Shadows* | *Toe* |
| *Highlights* | *Highlights* | *Shoulder*, or *Roll-off* in color |
| *Saturation* | How strong the toning is, in the shadows and highlights together, and with *Tritone* in the midtones if they have a tint | |
| *Hue* | The color of the toning, in all of them together | |
| *Lum Mix* | *Exposure* | |

In [color](#tools-for-color), *Y Lift*, *Y Gamma*, and *Y Gain* are *Cyan*, *Magenta*, and *Yellow* of the *Color head* for film. The rings are *Lift*, *Gamma*, and *Gain* as ever, and the other knobs for *Grade* work too. The trackballs move the dots on the wheels of *Lift*, *Gamma*, and *Gain*, and the *Reset* key above each resets its wheel. *Color Boost* and *Saturation* are the sliders of the same names, and *Hue* is *Hue shift*. *Mid Detail* works as in monochrome.

In monochrome, the trackballs tone the picture: the left one to the shadows, the right one to the highlights, and the middle one to both, or with *Tritone* to the midtones. Roll towards a color on the wheels of *Toning* to push the tint that way; they come into view when you begin. The further you roll, the stronger the tint, and rolling back takes it away. A light touch does nothing to a picture without toning.

While you work on a [mask](#masks), the panel changes that mask, and the status bar begins with its name. *Previous Node* and *Next Node* step from the whole picture through its masks, in the order of the list. <kbd>Esc</kbd> also goes back to the whole picture.

Hold *Shift Up* to move and shape a radial mask or a gradient:

| With *Shift Up* held | Radial mask | Gradient |
|---|---|---|
| Right trackball | Moves it | Moves it |
| Middle trackball | Width and height | |
| Left ring | *Feather* | How far it fades |
| Middle ring | Turns it | Turns it |
| Right ring | Size | How far it fades |

The mask follows your hand on the trackball. If you prefer it the other way round, turn on *Reverse them when adjusting masks* in *Settings › Panels*.

Hold *Shift Down* to frame the picture:

| With *Shift Down* held | Does |
|---|---|
| Middle ring | *Straighten* |
| Right ring | *Punch in* |
| Right trackball | Moves the picture in its frame, once it is cropped or punched in. In the crop tool it moves the frame |
| Middle trackball | [Perspective](#perspective): vertical and horizontal |

*Offset*, lit green while on, gives the rings another meaning: the left one is *Film base*, the middle one *Range*, and the right one *Exposure*. The right trackball then tones the shadows and highlights together.

*Cursor*, also lit green, puts a pointer on the picture. The right trackball moves it, and *Select* clicks: once to pick a tone or a band of the test strip, twice for 1:1. Hold *Select* and roll to drag or paint. The status bar shows the tone under the pointer.

| Key | Does | With *Shift Up* | With *Shift Down* |
|---|---|---|---|
| *Reset Lift*, *Gamma*, *Gain* | Reset what the ring and the trackball below change | Only the toning, or the color of the wheel | Only *Lift*, *Gamma*, or *Gain* |
| *Undo*, *Redo* | As in the menu. One turn is one step | | |
| *Auto Color* | Measures film base and range, as *Auto* in *Film* | | |
| *Copy* | Copies the settings ticked last under *Copy…*, without asking | | |
| *Paste* | Pastes them | Opens the *Presets* menu | |
| *Reset* | Resets *Grade*, or the grade of the mask | Resets the tool used last | Resets everything but film, frame, and repairs |
| *Bypass* | Shows the whole picture as on the left of [*Compare*](#before-and-after), lit red meanwhile. Changing something brings the edits back | | |
| *Disable* | Hides *Grade*, or the mask, lit red meanwhile | | |
| *Loop* | [Test strip](#test-strip): vertical, horizontal, off | Shows masks in red | |
| *Play Still* | *Compare*, lit green meanwhile | | To the grid and back |
| *User* | [*Proof*](#proofing-for-paper): the picture as it would look on paper, lit green meanwhile | | |
| *Grab Still* | [Copies the preview](#copying-a-preview), to paste into a message or document | | |
| *Wipe Still* | While held, shows *Compare*, and the right ring moves the line. *Compare* stays on if you moved it | | |
| *Offset*, *Cursor*, *Select* | See above | | |
| *H/Lite* | Marks pure black and white, or shows the mask in red, lit green meanwhile | Shows the zones | |
| *Viewer* | Only the picture, in [full screen](#full-screen) | Shows or hides the pictures on the left | To the grid and back |
| *Previous*, *Next Clip* | Picture before, after | [Version](#versions) before, after | First, last picture |
| *Previous*, *Next Frame* | Picture before, after | | First, last picture |
| *Add Keyframe* | New version from the one in use | | |
| *Previous*, *Next Keyframe* | Version before, after | | |
| *Previous*, *Next Node* | The whole picture or mask before, after | | The whole picture, last mask |
| *Add Node* | New mask by tones; click the tone in the picture | New brush mask, to paint | |
| *Add Window* | New radial mask in the middle | New gradient in the middle | |
| *Delete* | Deletes the mask you work on | | Deletes the version in use, after asking |
| ◀, ▶, ⏹ | One star less, one more, none | | |

*Previous Still* and *Next Still* don't do anything, and the status bar says so. The panel only works while the window is in front and no dialog or menu is open.

*Key lights* sets how bright the white lights of the keys are, from 5% to 100%. They go out when the panel is turned off in *Settings* or when you quit the app.

### Working with an assistant

An AI assistant such as Claude can edit with you, in the window you have open. Ask it for things like *“make this print a little softer, but keep the blacks”* or *“do a first pass on this roll and tell me which frames need my eye”*. It sees the pictures, measures them, and uses the same controls as you do.

To set it up, open *Settings › Assistant* and click *Add to Claude…*. The Claude app opens and asks whether to install the extension. For another assistant that takes MCP servers, *Copy Setup* puts what it needs on the clipboard, to paste into its settings. Either button also turns on *Let assistants use the app*. Turn that off to keep all of them out; nothing can connect then.

- **You stay in charge.** The title bar says when an assistant is working. It waits while you drag something, type, or have a question open, and <kbd>Cmd</kbd>+<kbd>Z</kbd> undoes what it did, a step at a time.
- **Your edits stay as they are.** If a picture has edits already, the assistant starts a new version called *Assistant* for its own, and yours is still under *Version*. When it changes several pictures at once and any of them has edits, all of them get a new version. Stars are the same for all versions, so those it does change.
- **Deleting is up to you.** The app asks as always, and only you can answer.
- **Pictures leave your Mac.** What the assistant looks at is sent to the company that runs it. Without one, the app sends nothing.

If the app isn't open, it opens when the assistant first needs it.

## Keys

| Key | Action |
|---|---|
| <kbd>?</kbd> | All keys, starting with those for the tool in use |
| <kbd>G</kbd>, <kbd>E</kbd>, <kbd>D</kbd> | Grid, loupe, edit |
| <kbd>0</kbd> to <kbd>5</kbd> | Rate |
| <kbd>X</kbd> | Reject, or keep again |
| <kbd>Space</kbd> (grid) | Look closer; <kbd>Esc</kbd> goes back |
| <kbd>Cmd</kbd>+<kbd>A</kbd>, <kbd>Shift</kbd>, or <kbd>Cmd</kbd> click, <kbd>Shift</kbd> arrows (grid) | Select several |
| <kbd>Delete</kbd> (grid, loupe), <kbd>Cmd</kbd>+<kbd>Delete</kbd> | Move to Trash |
| <kbd>C</kbd> | Crop (<kbd>Enter</kbd> when done) |
| <kbd>Cmd</kbd> drag (cropping) | Straighten by a line that should be level or upright |
| <kbd>H</kbd> | Heal dust and scratches (<kbd>Enter</kbd> when done) |
| <kbd>N</kbd>, <kbd>Delete</kbd> (repair selected) | Copy from other film, remove the repair |
| <kbd>A</kbd> (healing) | Find dust, drying marks, or spills (<kbd>Enter</kbd> to repair them, <kbd>Esc</kbd> to drop them) |
| <kbd>L</kbd> (healing) | Switch between dust, drying marks, spills, patches, moiré, and AI |
| <kbd>O</kbd> (healing) | Show or hide the outlines of repairs |
| <kbd>M</kbd>, <kbd>Shift</kbd>+<kbd>M</kbd>, <kbd>K</kbd> | New gradient, radial, or brush mask |
| <kbd>O</kbd> | Show the selected mask in red |
| <kbd>,</kbd> <kbd>.</kbd> or <kbd>[</kbd> <kbd>]</kbd> | Smaller or larger brush |
| <kbd>Option</kbd> (painting) | Erase instead of paint, and the other way round |
| <kbd>Delete</kbd> (mask selected) | Remove the mask |
| <kbd>I</kbd> | Negative / positive |
| <kbd>B</kbd>, <kbd>W</kbd> | Pick film base, pick highlight |
| <kbd>Z</kbd>, <kbd>F</kbd> | Toggle 1:1, fit |
| <kbd>←</kbd> <kbd>→</kbd> <kbd>↑</kbd> <kbd>↓</kbd> | Open the neighbouring picture in the browser |
| <kbd>Cmd</kbd>+<kbd>B</kbd> | Show or hide the file browser |
| <kbd>Cmd</kbd>+<kbd>O</kbd> | Open a file or folder |
| <kbd>Option</kbd>+<kbd>Cmd</kbd>+<kbd>F</kbd> | [Search all rolls](#searching-all-rolls) |
| <kbd>Cmd</kbd>+<kbd>F</kbd> | Only the picture, in [full screen](#full-screen) (<kbd>Esc</kbd> to return) |
| <kbd>Cmd</kbd>+<kbd>C</kbd>, <kbd>Cmd</kbd>+<kbd>V</kbd> | Copy settings, paste them |
| <kbd>Cmd</kbd>+<kbd>'</kbd> | New version from the one in use, for all selected in the grid |
| <kbd>Cmd</kbd>+<kbd>Shift</kbd>+<kbd>N</kbd> | Save a preset |
| <kbd>Cmd</kbd>+<kbd>Shift</kbd>+<kbd>I</kbd> | Metadata, for all selected in the grid |
| <kbd>Option</kbd>+<kbd>Cmd</kbd>+<kbd>I</kbd> | [What is written in the RAW](#what-is-written-in-the-raw) |
| <kbd>Cmd</kbd>+<kbd>E</kbd> | Export |
| <kbd>Cmd</kbd>+<kbd>P</kbd> | Print |
| <kbd>←</kbd> <kbd>→</kbd> (Print page) | Turn the pages |
| <kbd>Cmd</kbd>+<kbd>,</kbd> | Settings |
| <kbd>Y</kbd> | Before and after, side by side |
| <kbd>P</kbd> | As printed on paper |
| <kbd>Shift</kbd>+<kbd>P</kbd> | Enable HDR, on or off |
| <kbd>J</kbd>, <kbd>Shift</kbd>+<kbd>J</kbd> | Mark pure black and white, show the zones |
| <kbd>S</kbd> | [Measure an area](#measuring-an-area) with the scopes, and the whole picture again |
| <kbd>T</kbd> | Test strip of exposures or paper grades: vertical, horizontal, off (click a band to use it) |
| <kbd>&#92;</kbd> (hold) | Show the untouched scan |
| <kbd>Space</kbd> (hold) | Pan with any tool |
