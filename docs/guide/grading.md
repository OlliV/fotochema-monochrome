# Grading

**Test strip.** *Test strip* in *Grade* (<kbd>T</kbd>) shows the picture in bands a step of exposure apart, as a test strip under an enlarger does: 5, 7 or 9 of them, ⅓, ½ or 1 stop apart, around the exposure you have. *Settings* chooses which it starts with. The bands stand upright side by side, as under an enlarger, or with *Horizontal* lie one above the other, darkest at the top, for pictures whose tones change from top to bottom; <kbd>T</kbd> goes from off to vertical, to horizontal and off again. Each band is labelled with the *Exposure* it would give. Drag across the picture to lay the strip anew, from the darkest band to the lightest and at any angle; the labels follow the line you drew. Click a band to use its exposure, which can be undone, and the strip moves round it, so that a second strip with smaller steps narrows it down. The status bar shows the tone under the pointer as the band has it. Until you click, nothing changes: exports, thumbnails and saved edits are as before. *Copy Preview* includes the bands, without their labels.

![A plaster head lit from the side, in seven upright bands that get lighter from left to right](../images/strip.jpg)

*Seven bands half a stop apart, from 1½ stops darker on the left to 1½ stops lighter on the right. The middle band is the exposure the picture had.*

**Paper grades.** *Grade* prints the picture as on variable-contrast paper. With *One grade*, *Paper grade* goes from 00, the softest, to 5, the hardest, in half grades, and 2 leaves the picture as it is. As with filters that need the same printing time, a light grey stays where it is and the other tones move apart from it, so a harder grade may need less *Exposure* to keep the shadows open. *Split grade* prints in two exposures, through the softest filter and through the hardest, each in stops from the time of a print through one filter: the balance between them sets the contrast, and both together how dark the print is. Switching to it starts with the two times closest to the grade you had, so the picture changes little. A mask can be printed on a grade of its own, as when burning in a sky through another filter; *As picture* keeps the main one. The grades are saved with the edit and are in every export.

*One grade* and *Contrast* do much the same: both make the tones steeper or flatter around one of them. A grade turns around a light grey, as if *Pivot* were at 70%, and goes in the steps of paper; *Contrast* turns around *Pivot*, by any amount. With *Pivot* at 70%, and *Lift*, *Gamma* and *Gain* at 0, each grade looks exactly like a setting of *Contrast*:

| Paper grade | Steeper than grade 2 | *Contrast* that looks the same |
|---|---|---|
| 00 | ×0.61 | −47 |
| 0 | ×0.69 | −36 |
| 1 | ×0.85 | −16 |
| 2 | ×1 | 0 |
| 3 | ×1.22 | +19 |
| 4 | ×1.57 | +43 |
| 5 | ×2.2 | +76 |

The grade comes before *Lift*, *Gamma* and *Gain*, and *Contrast* after them, so with those changed the two part a little. A mask's own grade turns around the same light grey, while a mask's *Contrast* turns around the main *Pivot*.

*Split grade* works like the paper, which mixes emulsions of the same contrast. Light through *Filter 5* darkens them all together, and light through *Filter 00* one after the other. More of *Filter 5* darkens the shadows most and makes the print harder; more of *Filter 00* darkens the highlights too and makes it softer. Move both by the same amount to change only the exposure. The print is never harder than grade 5, and tones run gently into white and black.

As in the darkroom, a split grade over the whole picture looks much like a single grade in between, with the highlights a little softer and the shadows a little deeper. Its strength is in setting highlights and shadows one at a time, and in masks: burn in a sky with more of *Filter 00*, or deepen a shadow with more of *Filter 5*.

![The Grade section with Split grade chosen: Filter 00 and Filter 5 in place of Paper grade](../images/split-grade.jpg)

**Point curve.** A curve over the finished tones, after everything in *Grade*. Click to add a point, drag it out of the graph or double-click it to remove it. The scale is in paper zones, 0 to X with middle grey at V, and the status bar shows the zone under the pointer.

**Presence and detail.** *Texture* brings out or softens fine structure, *Clarity* broader contrast within the picture, and *Dehaze* removes or adds a veil. *Sharpening* has a radius and a masking that spares even areas, and with them the grain. *Blur* softens, and with *Keep edges* smooths grain without losing contours. They work on density, and each is also available in masks, where it adds to the main setting.

**Masks.** Up to sixteen, each with its own exposure, paper grade, fog, contrast, lift, gamma, gain, shadows, highlights, texture, clarity, dehaze, sharpness and blur on top of the main grade. A mask is a *Gradient* (drag from full effect to none), a *Radial* (drag from the middle) or a *Brush*; gradients and radials can be painted on and erased from too. Every mask is graded from the scan rather than from the finished tones, so burning in a highlight brings back what the main grade clips. Where masks overlap, their effects add up. Masks stay on the subject when the picture is cropped, turned or straightened. Double-click a mask in the list to rename it, or drag it to another place; the order makes no difference to the picture. A selected mask shows in red until it has a grade, and whenever *Show in red* is on.

![A statue in a niche with a red band down the left edge, and the side panel showing the mask's brush, its grade and Show in red](../images/masks.jpg)

*A* Thin edges *mask that* Find fog and bands *found, selected and shown in red with* <kbd>O</kbd>.

**Masks for some tones.** *Limit to tones* keeps any mask to a range of tones, so that a gradient over the sky stops at the skyline. Set the range with *Darkest* and *Lightest*, and with *Fade* how gradually it ends; or choose *Pick tone* and click something in the picture. The strip above the sliders shows every tone as it looks now, with a red line under those in the mask. *+ Tones* adds a mask for the whole picture and lets you pick a tone right away; take out what doesn’t belong with *Erase*, as anything else of the same tone is in it too. The range is counted before grading, so the mask stays on the same things while you change the grade, but not when you change the film base or range. It goes by shapes rather than single grains, so the grain stays as it is.

**Fog and bands at the edges.** *Find fog and bands*, under *Masks*, looks for two faults that come in from the edges of a negative and adds a mask for each it finds, already set up:

- *Light leak*: light that got into the camera or holder and fogged the film. Shadows suffer most, highlights hardly, and the mask’s *Fog* takes it away in the same proportion.
- *Dense edges* and *Thin edges*: bands that uneven development or fixing left along an edge. They differ by the same density in all tones, so *Exposure* evens them out.

| Before | After |
|---|---|
| ![A building under a cloudy sky, with a dark band down the left edge of the picture](../images/bands-before.jpg) | ![The same picture with the band gone and the sky even up to the edge](../images/bands-after.jpg) |

*The band on the left was probably left by uneven fixing. One click on* Find fog and bands *added a* Thin edges *mask; nothing else differs.*

Crop to the picture first, and set the film base, as fog is measured from it. The masks are like any other: change the strength, paint or erase, or remove one that corrects something that belongs to the picture. Searching again replaces them. Weak or unusual fog may not be found; put a gradient or brush over it and raise *Fog* yourself. What was lost beneath strong fog doesn’t come back, and grain shows more there.

**Vignette.** Burns in or lightens the edges of the finished picture, as under an enlarger. It follows the crop. *Edges* is the strength in stops at the corners, *Midpoint* how far out half of it is reached, *Roundness* goes from an oval with the proportions of the crop to a circle, and *Feather* sets how gradual it is. Uneven light in the scan itself is corrected with *Vignetting* in *Scanning lens*, by hand and with or without a profile; plus makes the edges lighter. Vignettes set before there were two kinds are found there, and look as they did.

**Toning.** Tints the shadows and the highlights of the finished picture separately, with *Balance* setting where they meet. *Selenium*, *Sepia*, *Gold*, *Copper*, *Iron blue* and *Split* are starting points; click one again to remove it. Toning is the very last step and only adds colour: lightness, pure black and pure white stay as they were, so the histogram and waveform apply with or without it. Everything before it is greyscale.
