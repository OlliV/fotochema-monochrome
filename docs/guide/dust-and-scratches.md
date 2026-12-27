# Dust and scratches

**Heal.** Click a speck, or paint along a hair or scratch, and it is replaced with film from nearby that has similar surroundings and no dust of its own. The copy keeps its own grain and only its density is shifted to fit. Click a repair to select it, then drag the dashed outline to copy from elsewhere, or press <kbd>N</kbd> to let the app try other film. With the outlines hidden, clicking always makes a new repair. *Find* (<kbd>A</kbd>) looks for specks, hairs, scratches and pinholes by itself and outlines them in red. Click one to leave it alone, move *Sensitivity* to see fewer or more, and press <kbd>Enter</kbd> to repair the rest in one undoable step. Long scratches along the film are followed from end to end, even where they are fainter than the grain. Rails, rows of lights and other long lines in the picture can be taken for such scratches too; if *Settings* says which way the film runs in your holder, only lines that way are followed, and those across it are left alone. It compares every small mark with the grain and with what surrounds it, so leaves and grass are mostly left alone, but look through the outlines: a lone highlight looks just like dust. Broad faint shadows may be missed. Repairs are saved as edits, so the scan is not touched.

| Before | After |
|---|---|
| ![A wide landscape under a pale sky, with three long white scratches running down the picture and a few specks in the sky](../images/dust-before.jpg) | ![The same picture without the scratches and specks](../images/dust-after.jpg) |

*Find* found the three scratches and five specks here by itself. Only the pale smudge at the upper right was painted over by hand.

**Drying marks.** Where drops or runs of the last bath dried on the film, they leave faint outlines, best seen in an even sky. They are fainter than the grain, so they need a tool of their own: choose *Drying marks* under *Heal* (or press <kbd>L</kbd>). *Find* (<kbd>A</kbd>) then looks for such lines, and for faint round spots, and outlines them in red. Go through them as with dust and press <kbd>Enter</kbd> to repair the rest. It is made for even areas; elsewhere a fold, a fence or a soft highlight can look the same, so click those to leave them alone, or lower *Sensitivity*.

What was missed can be painted: along the line, or with a click on a spot. The app looks for the line or spot under the brush and takes away only the density it adds, so grain stays as it is, and so does whatever crosses it, such as a wire. You needn't follow the line exactly: use a brush three or four times as wide as the line, and keep the line inside it. Paint longer stretches of a line, as a short dab is taken for a click on a spot, and each outline on its own where two run side by side. If nothing stands out, nothing is changed and the status bar says so. A higher contrast for a moment makes the marks easier to see.

**Patches.** A whole area may have come out lighter or darker, for example where the window in the back of a roll film camera was, with the picture still visible inside. Copying other film over it would destroy what is there, such as the stripes of a crossing. Choose *Patches* under *Heal* (or press <kbd>L</kbd> until it is chosen), and then its shape. For *Round*, drag from the middle of the disc to its edge. The middle may be outside the picture if the disc is cut off. The circle needn't be exact: the app looks for the edge near it, which may be slightly oval, and shows what it found. It then measures how much lighter or darker the film is inside, following the lines of the picture across the edge, and evens that out. Smudges and lines right along the edge are evened out too, by following the lines of the picture across it. Picture and grain stay as they are.

*Rectangle* works at any angle. Drag along one side, from corner to corner, then move to the opposite side and click. The line you drag sets the angle, so there is nothing to turn afterwards. Hold <kbd>Shift</kbd> while you click for a square, or press <kbd>Esc</kbd> to start over. Begin with the side that is easiest to see. Pictures have straight lines of their own, so the app only looks close to where you drew, and leaves a side that hardly shows where you put it: zoom in to draw more exactly.

A disc that is nearly solid white or black, such as a bright spot from a window left open, has no picture left inside to bring back, and the app says so. Use *Dust* for it: make the brush a little larger than the disc and click its middle. In an even sky that is all it takes.

| Before | After |
|---|---|
| ![A castle under a cloudy sky, with people waiting at a crossing; a large white disc like a moon hangs in the sky, and a faint darker disc lies over the stripes at the bottom](../images/patch-before.jpg) | ![The same picture with an even sky and an even crossing](../images/patch-after.jpg) |
| ![The crossing from close up: the top of a round, darker patch lies over the stripes](../images/crossing-before.jpg) | ![The same stripes without the patch](../images/crossing-after.jpg) |

The disc on the crossing was evened out with *Patches*, and the stripes under it are still the ones on the film. The moon has nothing under it, so one click with *Dust* covered it with sky from nearby. *Dust* also took three specks along the edge of the patch and a small, faint disc in the sky.

If no edge stands out, nothing is changed and the status bar says so. Click the outline to select a patch, and *Remove* it if it isn't right. Everything inside is changed by about the same density, so where strong light has filled in the shadows but hardly touched the highlights, some of it will remain. Specks that are left along the edge are for *Dust*, with a small brush. Hide the outlines first (<kbd>O</kbd>), as a click on the outline selects the patch.

**Mottle.** Roll film that is past its date, or was kept warm or damp, can pick up a pattern from its backing paper: small, soft, dark flecks all over the picture, best seen in skies and shadows. Raise *Mottle* under *Film defects* to even them out. At 100 everything that was found is taken away, and at 0 nothing. There is nothing to paint or to measure, as the app goes by how uneven the calm parts of the scan are. Only the density of the flecks is taken away, so the picture under them and the grain stay, and lines and edges are left alone. It is usually the whole roll that has it, so *Mottle* is among the settings that are copied and pasted unless you leave it out; see [Many pictures](many-pictures.md).

| Before | After |
|---|---|
| ![A round castle between two statues under a pale, cloudy sky, which is covered in faint dark flecks](../images/mottle-before.jpg) | ![The same picture with a clean sky](../images/mottle-after.jpg) |
| ![Part of the sky from close up: soft dark flecks between the clouds, and a few thin scratches](../images/mottle-sky-before.jpg) | ![The same clouds and scratches without the flecks](../images/mottle-sky-after.jpg) |

This is *Mottle* at 100. The two close-ups have about five times the contrast, to show the flecks better. The clouds are still there, and so are the scratches, which are for *Dust*.

Small, soft, dark spots that belong to the picture can look just like flecks, such as eyes in a face that is out of focus. Click the eye of *Film defects* to compare, and lower the slider if they get too light. A few flecks may stay in detailed parts of the picture, and numbers or symbols from the backing paper are too large to be found. Sharp specks and scratches are for *Dust*.

Round spots that are in the same place in every scan are not on the film, but shadows of dust on the camera's sensor. They can be repaired like this too, but cleaning the sensor, or a *Flat field* with *Remove shadows of dust*, takes care of the whole roll.
