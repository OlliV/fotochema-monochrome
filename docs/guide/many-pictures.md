# Working on many pictures

**Saved edits.** Edits save automatically to a JSON sidecar next to the RAW (`B0002669.3FR.fcm`) and come back when you reopen it. The RAW is never written to. A sidecar that can't be read is kept as `.fcm.bak`. Undo history is not saved.

**Copy and paste.** *Copy…* lists every tool and its parts; tick what to take along. Red dots mark what was changed in the picture, and *Changed* ticks exactly those. The choice is remembered. *Paste* applies it to the open picture, or to everything selected in the grid. What belongs to one picture starts unticked: film base and range, orientation, straighten, crop, repairs and masks. Pasted repairs and masks replace the ones already there. A crop lands on the same part of the scan, and a lens profile is worked out again for the other picture's aperture. Ratings are never copied. Between a colour and a monochrome camera, *RAW to monochrome* and *Flat field* are left out, as they only suit the sensor they were made for; the same goes for presets. <kbd>Cmd</kbd>+<kbd>Z</kbd> in the grid takes back the last paste, leaving out pictures edited since. Pictures whose sidecar can't be read are skipped.

**Measuring a roll.** Select the frames of one roll in the grid, right-click and choose *Measure as One Roll…* (also in the *Image* menu). The clearest film among them becomes the film base of all, so frames cropped to the picture get the base too. The range can be shared as well, that of a typical frame: the roll then prints as at one time and grade under an enlarger, with thin negatives darker and dense ones lighter, and *Exposure* evens them out where wanted. It suits frames that are seen together, such as a studio session or a series, more than a roll of many places and kinds of light, which prints better frame by frame. The app asks which each time unless *Settings* says. Scans made at different camera settings are allowed for by what the camera recorded, so keep the RAWs' shutter speed, aperture and ISO. Positives, frames without film, and frames whose exposure isn't known when the others' is, are left alone. <kbd>Cmd</kbd>+<kbd>Z</kbd> in the grid takes it back.

**Distortion of the taking lens.** For a lens without a profile, select pictures taken with it in the grid, right-click and choose *Find Distortion from … Pictures* (also in the *Image* menu, as *Find Distortion of Taking Lens*). The long lines in all of them are measured together, and every picture gets the same *Distortion* in *Taking lens*, also those without any lines. Buildings and rooms help most; portraits and landscapes do no harm. The app says how far off the result may be, judging by how much the pictures disagree, and changes nothing if that is too much. That happens with a lens whose distortion is not the same kind in the middle as at the edges, as with some wide angles: one slider can't correct it. Select only pictures from one lens, as the app can't tell. The distortion adds to that of a profile, so if some have another profile than most, they are left alone. <kbd>Cmd</kbd>+<kbd>Z</kbd> in the grid takes it back.

**Exposure and development.** *Judge Exposure and Development…*, in the *Image* menu and when you right-click, tells how a roll was exposed and developed, as the zone system judges a negative, so that the next roll can be better. It changes nothing. Select the frames of the roll in the grid, or use it on the open picture.

- *Exposure* goes by the deep shadows: the clearest hundredth of the picture. Zone I, the first tone with any detail, is 0.10 above the film base. Much thinner, and the shadows hold little detail, so the film wants more exposure, or a slower rating. Much denser, and it had more than it needs.
- *Development* goes by the range from the deep shadows to the bright highlights, the densest hundredth. A normal negative spans about 1.20 from Zone I to Zone VIII. A roll with more is developed too long for its scenes, and the report says by how many zones, as N−1 or N−2 for shorter development, or N+1 for longer. Only frames whose shadows had enough exposure count, because in thin ones the film had little contrast.

Frames with thin or dense shadows are named. Crop the frames to the picture first, as the shadows and highlights are measured inside the crop; the film base is measured on the whole scan, so it counts for this when the edge of the film shows there. Scenes of low or high contrast, such as fog or night, move the numbers too, so a whole roll tells more than a frame, and it's a guide for your own film and developer rather than a rule. Flare in the scanning lens can make the densest highlights measure a little thinner than they are. For single spots, the status bar shows the density under the pointer, above the film base the picture has in *Film*.

**Presets.** The *Presets* menu, above the tools and in the grid's toolbar, saves chosen parts of the current edit under a name and applies them to the open picture or to everything selected in the grid. Applying copies the settings, so later edits don't touch the preset, and changing or deleting a preset doesn't touch pictures. *Save as Default…* sets what every picture without saved edits starts with; nothing is written next to those until you edit them. *Reset Default to Factory Settings…* removes it again. Applying *Default* gives a picture that look back, but keeps what belongs to the film, as a new version from a preset does; see the table under *Versions*. Presets are files in `~/Library/Application Support/Fotochema Monochrome/Presets`.

**Versions.** A picture can have several numbered versions, each a complete edit of its own with its own undo history. The *Version* menu switches between them, and starts a new one from the version in use or from a preset. One started from a preset begins as a picture without edits does, with the default look, and keeps from the version in use what belongs to the film rather than to the look. Then the preset is applied, and what it has always wins:

| Section | Kept from the version in use |
|---|:---:|
| *RAW to monochrome* | |
| *Flat field* | ✓ |
| *Film*: film base and range | ✓ |
| *Film*: negative or positive | |
| *Scanning lens* | |
| *Taking lens* | ✓ |
| *Frame*: orientation, straightening and crop | ✓ |
| *Perspective* | ✓ |
| *Grade*, *Point curve*, *Toning*, *Presence*, *Detail*, *Vignette* | |
| *Film defects*: mottle | ✓ |
| *Heal*: repairs of dust, drying marks and patches | ✓ |
| *Masks*, also those found for fog and bands | |
| Metadata | ✓ |

In the grid, <kbd>Cmd</kbd>+<kbd>'</kbd> starts a new version of every selected picture, to which a preset can then be applied. The grid, pasting and exports use the version chosen last; thumbnails and exported files say which one if there are several. The rating belongs to the picture. All versions are in the sidecar. Versions of the app from before this feature can't read a sidecar with several.
