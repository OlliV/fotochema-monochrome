# Cameras and scanners

The scans have to be RAW files, from a camera whose sensor is either of these:

- **Bayer**: red, green and blue filters in a pattern that repeats every two photosites. This is what nearly all cameras have.
- **Monochrome**, with no colour filters at all, such as the Leica Monochroms and the Pentax K-3 Mark III Monochrome.

Raw files from film scanners open too: the DNGs that VueScan and SilverFast write, and the NEFs of Nikon Scan. A scan in colour is made greyscale by averaging its colours. Scanners turn the picture the right way round themselves, so a scan isn't mirrored when it is opened, unlike a negative copied with a camera. Where SilverFast or Nikon Scan say whether the film is a negative or a positive, a scan starts as that, also when the default says otherwise; other scans of slides need *Positive* in *Film*. A scanner evens out its own light and has no lens profile, so *Flat field* and *Scanning lens* aren't shown for scans, and are never pasted or applied between a scan and a picture from a camera. DNGs that have already been demosaiced, such as those written by some converters, are read the same way as a scan in colour.

Not supported for now:

- Fujifilm's **X-Trans** sensors, which are in most of its X cameras. Fujifilm's GFX cameras and a few of its older X cameras have Bayer sensors, and their files open.
- Sigma's **Foveon** sensors.
- Reduced-size RAWs such as Canon's sRAW.
- JPEG and TIFF files, which also rules out the TIFFs scanners write.
- Scans more than 16384 pixels wide or high.

RAW files of those kinds are listed in the browser, but say why when you open them.

Most formats are read, from Hasselblad's `.3fr` and Phase One's `.iiq` to Canon, Nikon, Sony, Pentax, Leica and DNG. A brand-new camera may need a newer version of the app before its files open.

Other things that help:

- **The lens named in the file.** A lens profile is then found by itself. Adapted and manual lenses can still be corrected by choosing a profile by hand.
- **Unclipped highlights.** Expose so that the clearest part of the film, or the bare light for a flat field, stays below saturation.
