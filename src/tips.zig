//! What the tooltips in the side panel say. A control is found by its name in
//! the list for its section, so an entry here is all that a new one needs.
const std = @import("std");
const ui = @import("ui.zig");
const Section = @import("settings.zig").Section;
const Medium = @import("document.zig").Medium;
const modes = @import("modes.zig");
const Tip = ui.Tip;
const cap = @import("keys.zig").cap;

/// For the heading of a section.
pub fn about(s: Section, medium: Medium) []const u8 {
    if (modes.of(medium).channels == .three) switch (s) {
        .source => return if (modes.of(medium).light == .filters) "Filters in the light of an enlarger. They work as they do there: to take a colour away from a negative, add filter of that colour." else "The colour of the light that the picture was taken in.",
        .film => if (modes.of(medium).levels == .each) return "Turns the film into a picture: takes away the orange mask of a negative, and sets black, white and balance by what is in it.",
        else => {},
    };
    if (!modes.of(medium).film) switch (s) {
        .film => return "Says how light the picture has to be to become white.",
        .lens => return "Corrects the lens the picture was taken with.",
        .heal => return "Replaces dust with what is nearby, and evens out patches. The RAW itself is not touched.",
        .flat => return "Evens out the falloff and colour cast of the lens and shadows of dust, by a picture of an even white surface.",
        else => {},
    };
    return switch (s) {
        .source => "How the colour photosites of the camera become one black-and-white picture.",
        .flat => "Evens out the light panel, the falloff of the lens and shadows of dust, by a picture of the light alone.",
        .film => "Turns the negative into a positive, and says which film densities become black and white.",
        .lens => "Corrects the lens the film was photographed with to make this scan.",
        .original => "Corrects the lens of the camera that exposed the film. It is centred on the film rather than on the scan.",
        .frame => "Which way round the picture is, and what part of it is used.",
        .perspective => "Straightens lines that converge because a camera was tilted.",
        .grade => "Brightness and contrast of the positive.",
        .curve => "A tone curve of your own on top of everything in Grade.",
        .toning => "Tints the finished picture as chemical toners do, without changing how light it is. Exported files are in colour only if this is used.",
        .presence => "Contrast between neighbouring parts of the picture, from fine texture to haze.",
        .detail => "Sharpening and blur at the scale of the grain.",
        .vignette => "Darkens or lightens the edges of the finished picture, to lead the eye. It follows the crop.",
        .hdr => "Lets highlights shine brighter than white on screens that can show it. The rest of the picture stays as it is. JPEG files get it as well, and JPEG XL files if you choose so when exporting.",
        .defects => "Evens out flaws that are all over the film. For single specks, lines and patches there is Heal.",
        .heal => "Replaces dust and scratches with film from nearby, and takes away drying marks, spills and patches. The scan itself is not touched.",
        .masks => "Up to sixteen parts of the picture, each with a grade of its own on top of the main one.",
        .info => "",
    };
}

pub const eye = "Click to see the picture without this, or hold for a moment. Exports still use it.";

/// The button next to the eye.
pub fn reset(s: Section, medium: Medium) Tip {
    return .{
        .name = "Reset",
        .text = switch (s) {
            .film => if (modes.of(medium).levels == .each) "Goes back to what was measured in the whole scan." else if (!modes.of(medium).film) "White is where the sensor is full again." else "Goes back to the film base and range measured when the picture was first opened.",
            .frame => if (!modes.of(medium).film) "Back to the whole picture, not straightened. It stays the right way up." else "Back to the whole scan, not straightened. It stays the right way up.",
            .perspective => "Removes the perspective correction.",
            .grade => "Sets everything in Grade back. Film base, range and point curve stay.",
            .curve => "Removes all points, in color those of red, green and blue as well.",
            .heal => "Removes all repairs.",
            .masks => "Removes all masks.",
            else => "Sets everything in this section back.",
        },
        .keys = if (s == .grade) cap(.reset_grade) else "",
    };
}

/// Above the sections.
pub const top = [_]Tip{
    .{ .name = "Histogram", .text = "How much of the picture has each tone, from black to white. A red dot means that over 0.1% is pure black or white. In color, white counts from where one channel is full.", .keys = cap(.clipping) ++ " show where   " ++ cap(.zones) ++ " show the zones" },
    .{ .name = "Waveform", .text = "The tones found at each place across the picture, from left to right. 0 is black, 100 is white." },
    .{ .name = "Parade", .text = "The waveforms of red, green, and blue next to each other, from black at 0 to white at 1023. Where all three are alike, the picture is grey." },
    .{ .name = "RGB", .text = "The waveforms of red, green, and blue on top of one another. They are white where the picture is grey." },
    .{ .name = "Vectorscope", .text = "The hues in the picture, stronger colours further from the middle. Skin lies near the slanted line; the boxes are for color bars of 75%. The button swaps this and the histogram." },
    .{ .name = "Intensity", .text = "How bright the colors are drawn in the scopes. More shows what there is little of, less shows where most of it is. The picture stays the same." },
    .{ .name = "2×", .text = "Shows the middle of the vectorscope at twice the size, for colours that aren't strong." },
    .{ .name = "Paper", .text = "What the picture is shown on. Papers called approximate are typical ones, for when there is no profile. Exports stay the same.", .keys = cap(.proof) ++ " proof on or off" },
    .{ .name = "Perceptual", .text = "Fits all tones into those of the paper as its profile suggests. Choose the same when printing." },
    .{ .name = "Relative", .text = "Moves black to that of the paper and keeps the rest as close as it gets. Choose the same when printing, with black point compensation." },
    .{ .name = "Paper white", .text = "Shows how dark and tinted the paper is. Without it, the paper is as white as the screen, but black stays that of the ink." },
    .{ .name = "Warnings", .text = "Marks shadows in red that differ in the picture but will look the same as black in print. In color, also what the printer of a profile has no ink for." },
    .{ .name = "New version for this paper", .text = "Starts a version named after the paper, to edit for it. It shows on this paper again whenever you go back to it." },
    .{ .name = "Version", .text = "Switch between versions of this picture, or start a new one. Each has its own edits and undo history." },
    .{ .name = "Film", .text = "For film that was copied with a camera: it is inverted, and the lens that made the copy and the one that exposed the film are corrected on their own." },
    .{ .name = "Digital", .text = "For pictures taken with the camera itself. Nothing is inverted, and the lens in the file is the one to correct." },
    .{ .name = "Monochrome", .text = "Makes a black-and-white picture of the RAW." },
    .{ .name = "Color", .text = "Keeps the colours. Most tools are only there in monochrome so far; what was set in them is kept." },
    .{ .name = "Presets ▾", .text = "Apply saved settings, or save the current ones under a name." },
    .{ .name = "Metadata…", .text = "Camera, lens, film, date, place and caption, for exported files.", .keys = cap(.metadata) },
};

const ratio = "Crop to this shape. Click again to turn it the other way round.";
const done = "Finish and put the tool away.";
const sizes = cap(.smaller) ++ " smaller   " ++ cap(.larger) ++ " larger";

/// On the Print page.
pub const sheet = [_]Tip{
    .{ .name = "Contact sheet", .text = "Many pictures to a page, to choose from or to keep with the negatives." },
    .{ .name = "Single", .text = "Each picture on a page of its own, as a print to keep or hang. The pictures chosen on the left, or the current one if none are." },
    .{ .name = "Fill the page", .text = "As large as the margins allow." },
    .{ .name = "Long edge", .text = "How long the longer side of the picture is on the paper. No longer than the margins allow." },
    .{ .name = "Middle", .text = "Halfway between the top and bottom margins." },
    .{ .name = "A little higher", .text = "With more white below than above, which looks centred, as on a mounted print." },
    .{ .name = "Thin black line around the picture", .text = "A keyline, as a filed negative carrier leaves. Just outside the picture, so nothing of it is covered." },
    .{ .name = "As edited", .text = "Each picture as it looks in the editor, as it would be exported." },
    .{ .name = "Straight", .text = "Every picture at the same exposure and contrast, without grade, toning, masks or repairs, as on a contact print. Shows which negatives are thin or dense. Measure the frames as one roll first, so that they share a film base." },
    .{ .name = "Paper", .text = "The size of the paper. Choose the same in the print dialog." },
    .{ .name = "Portrait", .text = "The paper upright." },
    .{ .name = "Landscape", .text = "The paper on its side." },
    .{ .name = "Columns", .text = "How many pictures go side by side. The rows follow from the shape most of them have." },
    .{ .name = "Margins", .text = "White around the pictures, at least. Most printers can't print the last few millimetres of the paper." },
    .{ .name = "Between", .text = "White between the pictures." },
    .{ .name = "Nothing", .text = "No name under the pictures." },
    .{ .name = "Name", .text = "The file name under each picture." },
    .{ .name = "Name, stars", .text = "The file name and the rating under each picture." },
    .{ .name = "Frame before the name", .text = "The number of each picture on the film, if its metadata has it." },
    .{ .name = "Folder, film, camera and date at the top", .text = "A line at the top of each page, with the film, camera and date of the first pictures that have them in their metadata." },
    .{ .name = "Matte paper", .text = "Sharpens for matte paper, at the size the pictures are printed. Ink spreads on it, so it takes more." },
    .{ .name = "Glossy paper", .text = "Sharpens for glossy paper, at the size the pictures are printed." },
    .{ .name = "Save as PDF…", .text = "Writes every page as a PDF, once all pictures are rendered." },
    .{ .name = "Print…", .text = "Opens the print dialog for every page. Choose the same paper size there.", .keys = "`⌘` `P`" },
};

pub fn of(s: Section, medium: Medium) []const Tip {
    const mode = modes.of(medium);
    switch (s) {
        .source => if (mode.light == .filters) return &.{
            .{ .name = "Cyan", .text = "Cyan filter. For a negative, more of it takes away cyan and makes the picture redder. Usually left at 0." },
            .{ .name = "Magenta", .text = "Magenta filter. For a negative, more of it takes away magenta and makes the picture greener. It starts at what was measured." },
            .{ .name = "Yellow", .text = "Yellow filter. For a negative, more of it takes away yellow and makes the picture bluer. It starts at what was measured." },
            .{ .name = "Density", .text = "Grey filter, which dims all of the light. For a negative, more of it makes the picture lighter. It starts at what the film was measured to need." },
        },
        .film => if (mode.levels == .each) return &.{
            .{ .name = "Negative", .text = "For film that shows light as dark.", .keys = cap(.invert) },
            .{ .name = "Positive", .text = "For slides.", .keys = cap(.invert) },
            .{ .name = "Auto", .text = "Measures black, white and colour balance inside the crop. Leave out everything but the picture.", .keys = cap(.auto) },
        },
        else => {},
    }
    if (mode.light == .kelvin and s == .source) return &.{
        .{ .name = "Process", .text = "How what the camera saw becomes colours. Embedded goes by the data in the RAW file. You can import camera profiles (.dcp) and tables of colours, or match a color chart." },
        .{ .name = "Tone curve", .text = "The contrast that the camera profile was made to have. Without it you only get its colours, and the contrast is up to you." },
        .{ .name = "Gamma 2.4", .text = "The imported .cube table is made for video graded on a display with a gamma of 2.4, in and out. Try the other one if the picture is too dark or its colors look off." },
        .{ .name = "Rec. 709", .text = "The imported .cube table is made for the camera curve of Rec. 709, in and out. Try the other one if the picture looks wrong." },
        .{ .name = "Match color chart", .text = "Finds the white balance and the colours of your camera with a picture of a ColorChecker or SpyderCheckr with 24 patches, and saves them as a process for other pictures taken in the same light." },
        .{ .name = "Match", .text = "Goes by the patches inside the squares.", .keys = "`Enter`" },
        .{ .name = "Cancel", .text = "Leaves the colours as they are.", .keys = "`Esc`" },
        .{ .name = "Pick neutral", .text = "Click something that was grey to set the white balance." },
        .{ .name = "As shot", .text = "White balance the camera has written into the file." },
        .{ .name = "Daylight", .text = "White balance for daylight. This camera always writes the same one into its files, whatever the light, so there is none as shot." },
        .{ .name = "Temp", .text = "Colour of the light the picture was taken in, in kelvin. Higher makes the picture warmer." },
        .{ .name = "Tint", .text = "How green that light was. Higher makes the picture more magenta, lower greener." },
    };
    if (!modes.of(medium).film) switch (s) {
        .source => return &.{
            .{ .name = "Pick neutral", .text = "Click something that was grey to set the white balance." },
            .{ .name = "As shot", .text = "White balance the camera has written into the file." },
            .{ .name = "WB red", .text = "Strength of red relative to green, before mixing." },
            .{ .name = "WB blue", .text = "Strength of blue relative to green, before mixing." },
            .{ .name = "Red mix", .text = "How much red counts, as with a red filter in front of the lens. Only the proportion to green and blue matters." },
            .{ .name = "Green mix", .text = "How much green counts. Only the proportion to red and blue matters. It usually has the least noise." },
            .{ .name = "Blue mix", .text = "How much blue counts. Only the proportion to red and green matters. It usually has the most noise." },
        },
        .film => return &.{
            .{ .name = "Auto", .text = "Makes the lightest part inside the crop white.", .keys = cap(.auto) },
            .{ .name = "Pick white", .text = "Click what should be white.", .keys = cap(.pick_base) },
            .{ .name = "White point", .text = "What becomes white. At 0 it is where the sensor is full. Higher makes the picture brighter." },
        },
        .lens => return &.{
            .{ .name = "Use a lens profile", .text = "Corrects distortion, vignetting and colour fringes with an Adobe lens profile." },
            .{ .name = "Profile", .text = "Choose the profile. The lens named in the file comes first, if there is a profile for it." },
            .{ .name = "Profile shape", .text = "How much of the distortion in the profile to correct. 100% is as measured." },
            .{ .name = "Profile light", .text = "How much of the light falloff in the profile to correct. 100% is as measured." },
            .{ .name = "Vignetting", .text = "Evens out the edges by hand, for a lens without a profile. Plus makes them lighter. Adds to the profile." },
            .{ .name = "Midpoint", .text = "How far from the middle the correction by hand begins." },
            .{ .name = "Focused at", .text = "Distance the lens was focused at. It starts at the farthest the profile knows, as files rarely say." },
            .{ .name = "Centre X", .text = "Where the lens pointed at the sensor, for one that was shifted sideways. Its corrections go around there. A cross shows where it is." },
            .{ .name = "Centre Y", .text = "The same for a lens that was raised or lowered. A raised lens puts the centre lower in the picture." },
            .{ .name = "Align red and blue photosites", .text = "Corrects lateral colour fringes, which blur the corners in black and white." },
        },
        .heal => return &.{
            .{ .name = "Heal", .text = "Click a speck, or paint along a hair.", .keys = cap(.heal) },
            .{ .name = "Done", .text = done, .keys = cap(.done) },
            .{ .name = "Dust", .text = "The brush replaces the shadows of dust on the sensor, and other specks and hairs, with what is nearby.", .keys = cap(.drying) },
            .{ .name = "Patches", .text = "For whole areas that came out lighter or darker. Only the light that was added or taken is evened out, so what is in the picture stays.", .keys = cap(.drying) },
            .{ .name = "Round", .text = "Drag from the middle of the patch to its edge. It needn’t be exact.", .keys = cap(.drying) },
            .{ .name = "Rectangle", .text = "Drag along one side, from corner to corner, at any angle. Then move to the opposite side and click. Hold Shift for a square.", .keys = cap(.drying) },
            .{ .name = "Show repairs", .text = "Shows outlines, to select and change repairs. Without them a click always makes a new one.", .keys = cap(.outlines) },
            .{ .name = "Size", .text = "Width of the repair, in pixels of the RAW. A little wider than the speck is best.", .keys = sizes },
            .{ .name = "Other place", .text = "Tries another place to copy from for the selected repair.", .keys = cap(.other_film) },
            .{ .name = "Remove", .text = "Removes the selected repair.", .keys = cap(.heal_remove) },
            .{ .name = "Remove all", .text = "Removes every repair in this picture." },
            .{ .name = "Find", .text = "Looks for specks and hairs and outlines them. Nothing is repaired until you say so.", .keys = cap(.find_dust) },
            .{ .name = "Stop", .text = "Ends the search without outlining anything." },
            .{ .name = "Forget", .text = "Takes the outlines of what was found away without repairing anything.", .keys = cap(.find_dust) },
            .{ .name = "Repair", .text = "Repairs everything outlined in red. Click an outline in the picture first to leave that one alone.", .keys = cap(.repair_dust) },
            .{ .name = "Sensitivity", .text = "How faint a speck may be. Higher finds more, but also more of the picture's own detail." },
        },
        else => {},
    };
    return switch (s) {
        .source => &.{
            .{ .name = "Every photosite", .text = "Uses each photosite as it is, for full resolution without demosaicing. Best for ordinary silver film, which has no colour." },
            .{ .name = "Channel mix", .text = "Demosaics the picture and mixes it from red, green and blue. For stained or tinted film." },
            .{ .name = "Pick neutral", .text = "Click a part of the film that ought to be grey to set the white balance." },
            .{ .name = "Measured", .text = "White balance measured from the whole scan." },
            .{ .name = "As shot", .text = "White balance the camera has written into the file." },
            .{ .name = "WB red", .text = "Strength of red relative to green, before mixing." },
            .{ .name = "WB blue", .text = "Strength of blue relative to green, before mixing." },
            .{ .name = "Red mix", .text = "How much red counts. Only the proportion to green and blue matters." },
            .{ .name = "Green mix", .text = "How much green counts. Only the proportion to red and blue matters. It usually has the least noise." },
            .{ .name = "Blue mix", .text = "How much blue counts. Only the proportion to red and green matters. Yellow or brown stain shows up most here." },
        },
        .flat => &.{
            .{ .name = "Even out the light", .text = "Corrects the scan by a picture of the empty film holder. Replaces the light falloff correction of the lens profile." },
            .{ .name = "Picture", .text = "Choose a picture of the empty film holder, taken with the same lens, aperture, focus and distance as the scan. Bright, but not overexposed." },
            .{ .name = "Remove shadows of dust", .text = "Also removes dust on the sensor or light panel that was there in both pictures. Turn it off if it leaves bright marks where the dust has moved." },
        },
        .film => &.{
            .{ .name = "Negative", .text = "Inverts the scan.", .keys = cap(.invert) },
            .{ .name = "Positive", .text = "For slides and other film that is positive already.", .keys = cap(.invert) },
            .{ .name = "Auto", .text = "Measures the levels from the film inside the crop.", .keys = cap(.auto) },
            .{ .name = "Pick base", .text = "Click clear film, such as the border of a frame, to make it black.", .keys = cap(.pick_base) },
            .{ .name = "Pick white", .text = "Click what should be white.", .keys = cap(.pick_base) },
            .{ .name = "Pick highlight", .text = "Click the densest part of the negative, which should be white.", .keys = cap(.pick_highlight) },
            .{ .name = "Film base", .text = "Density of the clear film, which becomes black. Higher makes the picture darker." },
            .{ .name = "White point", .text = "Density that becomes white. Higher makes the picture brighter." },
            .{ .name = "Range", .text = "How much denser than the base the film is where it becomes white. A smaller range gives more contrast." },
        },
        .lens => &.{
            .{ .name = "Use a lens profile", .text = "Corrects distortion, vignetting and colour fringes with an Adobe lens profile." },
            .{ .name = "Profile", .text = "Choose the profile. The lens named in the file comes first, if there is a profile for it." },
            .{ .name = "Profile shape", .text = "How much of the distortion in the profile to correct. 100% is as measured." },
            .{ .name = "Profile light", .text = "How much of the light falloff in the profile to correct. 100% is as measured." },
            .{ .name = "Vignetting", .text = "Evens out the edges of the scan by hand, for a lens without a profile or an uneven light panel. Plus makes them lighter. Adds to the profile." },
            .{ .name = "Midpoint", .text = "How far from the middle of the scan the correction by hand begins." },
            .{ .name = "Focused at", .text = "Distance the lens was focused at. It starts at the closest the profile knows, as negatives are copied close up." },
            .{ .name = "Align red and blue photosites", .text = "Corrects lateral colour fringes, which blur the corners in black and white." },
        },
        .original => &.{
            .{ .name = "Correct the lens that exposed the film", .text = "Finds the exposed frame and corrects the lens around its centre, with a profile or by hand." },
            .{ .name = "Profile", .text = "Choose a profile for the lens of the film camera. Without one, use Distortion and Vignetting below." },
            .{ .name = "Film", .text = "Format of the film. It says how much of the picture of the lens was used, and is guessed from the shape of the frame." },
            .{ .name = "Find Frame", .text = "Looks for the edges of the exposed frame again." },
            .{ .name = "Profile shape", .text = "How much of the distortion in the profile to correct. 100% is as measured." },
            .{ .name = "Profile light", .text = "How much of the light falloff in the profile to correct. 100% is as measured." },
            .{ .name = "Focused at", .text = "Distance the lens was focused at when the film was exposed." },
            .{ .name = "Find Distortion", .text = "Sets Distortion so that long lines in the picture, as in buildings, become straight. To go by several pictures from one lens, select them in the grid and use the Image menu." },
            .{ .name = "Distortion", .text = "Bends straight lines that came out curved, by hand. Adds to the profile." },
            .{ .name = "Vignetting", .text = "Makes up for dark corners of the lens, in stops of light in the camera. Adds to the profile." },
            .{ .name = "Centre X", .text = "Moves the centre of the lens sideways, for a shifted lens or a frame that is partly covered. A cross shows where it is." },
            .{ .name = "Centre Y", .text = "Moves the centre of the lens up or down, for a shifted lens or a frame that is partly covered. A cross shows where it is." },
        },
        .frame => &.{
            .{ .name = "Emulsion side faces the camera", .text = "Mirrors the picture, as the film was copied from its dull side. Turn it off if text reads backwards." },
            .{ .name = "Flip H", .text = "Swaps left and right.", .keys = cap(.flip_h) },
            .{ .name = "Flip V", .text = "Swaps top and bottom.", .keys = cap(.flip_v) },
            .{ .name = "↺ 90°", .text = "Turns the picture to the left.", .keys = cap(.turn_left) },
            .{ .name = "↻ 90°", .text = "Turns the picture to the right.", .keys = cap(.turn_right) },
            .{ .name = "Crop", .text = "Drag the edges or corners to crop.", .keys = cap(.crop) },
            .{ .name = "Done", .text = done, .keys = cap(.done) },
            .{ .name = "Crop to film", .text = "Straightens the picture by the film holder or the mount of a slide, finds the film in it and trims it to the nearest usual shape." },
            .{ .name = "Free", .text = "Crop to any shape." },
            .{ .name = "1:1", .text = "Crop to a square." },
            .{ .name = "4:5", .text = ratio },
            .{ .name = "6:7", .text = ratio },
            .{ .name = "3:4", .text = ratio },
            .{ .name = "5:7", .text = ratio },
            .{ .name = "2:3", .text = ratio },
            .{ .name = "Straighten by line", .text = "Draw along a horizon, a wall or anything else that should be level or upright, and the picture turns to make it so.", .keys = cap(.straighten) ++ " hold while cropping" },
            .{ .name = "Straighten", .text = "Turns the picture a little, for a horizon that isn’t level. The crop gets smaller to leave no empty corners." },
            .{ .name = "Punch in", .text = "Crops closer around the middle and keeps the shape. Go back to 1× for the crop as it was. To choose another spot, use Crop and drag inside the frame." },
        },
        .perspective => &.{
            .{ .name = "Auto", .text = "Straightens uprights by the lines in the picture, but not all the way, which tends to look more natural." },
            .{ .name = "Level", .text = "Only turns the picture until it is level." },
            .{ .name = "Vertical", .text = "Makes upright lines parallel." },
            .{ .name = "Full", .text = "Makes both upright and level lines parallel." },
            .{ .name = "Guided", .text = "Draw along two to four lines that ought to be upright or level.", .keys = cap(.guide_remove) ++ " remove the last" },
            .{ .name = "Done", .text = done, .keys = cap(.done) },
            .{ .name = "Vertical tilt", .text = "As if the camera had been pointed further up or down. For uprights that lean together or apart." },
            .{ .name = "Horizontal", .text = "As if the camera had been pointed further left or right. For level lines that converge to one side." },
            .{ .name = "Rotate", .text = "Turns the picture together with the correction." },
            .{ .name = "Aspect", .text = "Makes the picture wider or narrower, if proportions look wrong after a strong correction." },
        },
        .grade => &.{
            .{ .name = "Test strip", .text = "Shows the picture in bands a step of exposure or a paper grade apart, as a test strip under an enlarger. Click a band to use it. Only for looking: nothing is saved until you click.", .keys = cap(.strip) },
            .{ .name = "Exposures", .text = "Bands from dark to light, around the exposure you have." },
            .{ .name = "Grades", .text = "Bands on paper from soft to hard, each on one grade. Masks with a grade of their own keep it." },
            .{ .name = "5 steps", .text = "Number of bands in the test strip." },
            .{ .name = "7 steps", .text = "Number of bands in the test strip." },
            .{ .name = "9 steps", .text = "Number of bands in the test strip. There are only seven whole paper grades." },
            .{ .name = "1/3 stop", .text = "Exposure between the bands, for fine tuning." },
            .{ .name = "1/2 stop", .text = "Exposure between the bands." },
            .{ .name = "1 stop", .text = "Exposure between the bands, for a first try." },
            .{ .name = "1/2 grade", .text = "Half a paper grade between the bands, for fine tuning." },
            .{ .name = "1 grade", .text = "A paper grade between the bands. Seven steps show them all." },
            .{ .name = "Vertical", .text = "Upright bands side by side, as under an enlarger.", .keys = cap(.strip) },
            .{ .name = "Horizontal", .text = "Level bands one above the other, for pictures whose tones change from top to bottom.", .keys = cap(.strip) },
            .{ .name = "Exposure", .text = "Makes the whole picture brighter or darker, in stops." },
            .{ .name = "Contrast", .text = "Pushes tones away from the pivot, or pulls them towards it." },
            .{ .name = "Pivot", .text = "The tone that Contrast leaves as it is. Lower keeps the shadows in place, higher the highlights." },
            .{ .name = "One grade", .text = "Prints as on variable-contrast paper through one filter." },
            .{ .name = "Split grade", .text = "Prints as on variable-contrast paper in two exposures, through the softest filter and through the hardest. Their balance sets the contrast, and both together the brightness." },
            .{ .name = "Paper grade", .text = "From 00, the softest, to 5, the hardest. 2 leaves the picture as it is. A light grey stays, as with filters of the same speed, and the other tones move apart from it." },
            .{ .name = "Filter 00", .text = "Printing time through the softest filter, in stops. 0 is the time of a print through one filter. Longer darkens the highlights, and makes the print softer." },
            .{ .name = "Filter 5", .text = "Printing time through the hardest filter, in stops. 0 is the time of a print through one filter. Longer darkens the shadows most, and makes the print harder." },
            .{ .name = "Lift", .text = "Raises or lowers black. White stays where it is." },
            .{ .name = "Gamma", .text = "Makes middle tones brighter or darker. Black and white stay where they are." },
            .{ .name = "Gain", .text = "Raises or lowers white. Black stays where it is." },
            .{ .name = "Lift colour", .text = "Drag towards a colour to push the dark parts that way. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Lift wheel", .text = "Drag sideways to turn lift up or down in all three colours. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Lift red", .text = "Lift of red alone, on top of the lift of all three." },
            .{ .name = "Lift green", .text = "Lift of green alone, on top of the lift of all three." },
            .{ .name = "Lift blue", .text = "Lift of blue alone, on top of the lift of all three." },
            .{ .name = "Reset lift", .text = "Set lift and its colour back." },
            .{ .name = "Gamma colour", .text = "Drag towards a colour to push the middle tones that way. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Gamma wheel", .text = "Drag sideways to turn gamma up or down in all three colours. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Gamma red", .text = "Gamma of red alone, on top of the gamma of all three." },
            .{ .name = "Gamma green", .text = "Gamma of green alone, on top of the gamma of all three." },
            .{ .name = "Gamma blue", .text = "Gamma of blue alone, on top of the gamma of all three." },
            .{ .name = "Reset gamma", .text = "Set gamma and its colour back." },
            .{ .name = "Gain colour", .text = "Drag towards a colour to push the light parts that way. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Gain wheel", .text = "Drag sideways to turn gain up or down in all three colours. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Gain red", .text = "Gain of red alone, on top of the gain of all three." },
            .{ .name = "Gain green", .text = "Gain of green alone, on top of the gain of all three." },
            .{ .name = "Gain blue", .text = "Gain of blue alone, on top of the gain of all three." },
            .{ .name = "Reset gain", .text = "Set gain and its colour back." },
            .{ .name = "Saturation", .text = "How strong all colours are. −100 leaves only greys, +100 makes them twice as strong." },
            .{ .name = "Color boost", .text = "Makes weak colours stronger, and leaves strong ones nearly as they are. To the left it fades the weak ones first." },
            .{ .name = "Shadows", .text = "Opens up or deepens the dark parts only." },
            .{ .name = "Highlights", .text = "Brightens the light parts only, or brings them down." },
            .{ .name = "Toe", .text = "How gently the darkest tones run into black. 0 cuts them off." },
            .{ .name = "Roll-off", .text = "How gently what is above white runs into it, as on film. Further to the right it begins at darker tones. It also keeps a high lift from turning all of the picture white. 0 cuts everything off." },
            .{ .name = "Shoulder", .text = "How gently the lightest tones run into white. 0 cuts them off." },
        },
        .curve => &.{
            .{ .name = "Graph", .text = "Click to add a point and drag it. Double-click it, or drag it out, to remove it. The scale is in zones from black (0) to white (X), with middle grey at V." },
            .{ .name = "All channels", .text = "The curve for red, green and blue together. Those of the channels show behind it. Double-click to make it straight." },
            .{ .name = "Red channel", .text = "A curve for red alone: up for more red, down for more cyan. Double-click to make it straight." },
            .{ .name = "Green channel", .text = "A curve for green alone: up for more green, down for more magenta. Double-click to make it straight." },
            .{ .name = "Blue channel", .text = "A curve for blue alone: up for more blue, down for more yellow. Double-click to make it straight." },
        },
        .toning => &.{
            .{ .name = "Selenium", .text = "Cool plum shadows and almost neutral highlights. Click again to remove it." },
            .{ .name = "Sepia", .text = "Warm brown, strongest in the light parts. Click again to remove it." },
            .{ .name = "Gold", .text = "A slight cool blue throughout. Click again to remove it." },
            .{ .name = "Copper", .text = "Reddish brown throughout. Click again to remove it." },
            .{ .name = "Iron blue", .text = "Strong blue, deepest in the shadows. Click again to remove it." },
            .{ .name = "Split", .text = "Sepia in the highlights and selenium in the shadows. Click again to remove it." },
            .{ .name = "Split toning", .text = "One tint for the dark parts and one for the light parts, which mix in between." },
            .{ .name = "Tritone", .text = "A third tint for the middle tones, on top of the other two." },
            .{ .name = "Shadow colour", .text = "Drag towards a colour to tint the dark parts with it. The further from the middle, the stronger. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Midtone colour", .text = "Drag towards a colour to tint the middle tones with it, on top of the other two. The further from the middle, the stronger. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Reset midtone toning", .text = "Take the tint off the middle tones." },
            .{ .name = "Midtone hue", .text = "Colour of the middle tones." },
            .{ .name = "Midtone amount", .text = "How strongly the middle tones are coloured, on top of the other two." },
            .{ .name = "Highlight colour", .text = "Drag towards a colour to tint the light parts with it. The further from the middle, the stronger. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Reset shadow toning", .text = "Take the tint off the dark parts." },
            .{ .name = "Reset highlight toning", .text = "Take the tint off the light parts." },
            .{ .name = "Shadow hue", .text = "Colour of the dark parts." },
            .{ .name = "Shadow amount", .text = "How strongly the dark parts are coloured. Pure black stays black." },
            .{ .name = "Highlight hue", .text = "Colour of the light parts." },
            .{ .name = "Highlight amount", .text = "How strongly the light parts are coloured. Pure white stays white." },
            .{ .name = "Blending", .text = "How far the tints of the shadows and highlights reach into each other. To the left each keeps to its own tones, for a strong split; to the right they overlap as widely as Lift and Gain." },
            .{ .name = "Mid blending", .text = "How far the tint of the midtones reaches. To the right into nearly all tones, as Gamma does; to the left it keeps to the middle ones." },
            .{ .name = "Balance", .text = "Which colour reaches further into the middle tones: that of the shadows to the left, of the highlights to the right. The tint of the midtones moves along." },
        },
        .presence => &.{
            .{ .name = "Texture", .text = "Brings out or softens fine structure, such as skin, fabric or bark." },
            .{ .name = "Clarity", .text = "Strengthens or softens contrast between larger parts of the picture. Too much leaves halos." },
            .{ .name = "Dehaze", .text = "Removes a veil of haze or flare, or adds one." },
        },
        .detail => &.{
            .{ .name = "Sharpening", .text = "Makes contours crisper. Judge it at 1:1. Exports have a sharpening of their own for screen or paper." },
            .{ .name = "Radius", .text = "How wide the sharpening reaches around a contour. Small for a sharp scan, larger for a soft one." },
            .{ .name = "Masking", .text = "Keeps sharpening to contours, so that even areas such as sky don’t get more grain." },
            .{ .name = "Blur", .text = "Softens the picture." },
            .{ .name = "Blur radius", .text = "How far the blur spreads." },
            .{ .name = "Keep edges", .text = "Leaves contours out of the blur, so that it mostly smooths grain." },
        },
        .vignette => &.{
            .{ .name = "Edges", .text = "Minus burns the edges in, plus lightens them, in stops at the corners." },
            .{ .name = "Midpoint", .text = "How far out half of the effect is reached. 100% is the corners." },
            .{ .name = "Roundness", .text = "From an oval with the proportions of the crop to a circle." },
            .{ .name = "Feather", .text = "How gradually the edges change. 0 gives a hard line." },
        },
        .hdr => &.{
            .{ .name = "Enable HDR", .text = "Brightens highlights, and dims shadows if you like. Goes by how dense the film is, so what printing squeezes into white can be told apart again.", .keys = cap(.hdr) },
            .{ .name = "Above white", .text = "How many stops brighter than usual highlights may get, as far as the screen has room." },
            .{ .name = "Start", .text = "The tone of the finished picture from which on it gets brighter. Lower takes in more of the picture." },
            .{ .name = "Smooth grain", .text = "Goes by shapes rather than single grains, so that grain in the highlights stands out less." },
            .{ .name = "Dim shadows", .text = "How many stops darker the deepest shadows get. Less in lighter ones, and nothing from the middle tones on." },
        },
        .defects => &.{
            .{ .name = "Mottle", .text = "Evens out small dark flecks all over the picture, as backing paper leaves on old roll film. Only their density is taken away; the picture and its grain stay." },
        },
        .heal => &.{
            .{ .name = "Heal", .text = "Click a speck, or paint along a hair or scratch.", .keys = cap(.heal) },
            .{ .name = "Done", .text = done, .keys = cap(.done) },
            .{ .name = "Dust", .text = "The brush replaces specks, hairs and scratches with film from nearby.", .keys = cap(.drying) },
            .{ .name = "Drying marks", .text = "The brush looks for a faint line or round spot where water dried, and takes away only the density it adds. Paint along a line, click a spot; it needn’t be exact.", .keys = cap(.drying) },
            .{ .name = "Spills", .text = "For drops and smears of any shape, where a chemical splashed on the film. Paint over one or many, and some film around them. Only density is evened out, so picture and grain stay.", .keys = cap(.drying) },
            .{ .name = "Whole", .text = "Paint over spills with some film around them, one or many at once.", .keys = cap(.drying) },
            .{ .name = "Edge", .text = "For spills too large to paint over, or without an end. Paint along the edge: its step is taken away, and fades out smoothly on both sides.", .keys = cap(.drying) },
            .{ .name = "Patches", .text = "For whole areas that came out lighter or darker. Only the density that was added or taken is evened out, so the picture and its grain stay.", .keys = cap(.drying) },
            .{ .name = "Round", .text = "Drag from the middle of the patch to its edge. It needn’t be exact.", .keys = cap(.drying) },
            .{ .name = "Rectangle", .text = "Drag along one side, from corner to corner, at any angle. Then move to the opposite side and click. Hold Shift for a square.", .keys = cap(.drying) },
            .{ .name = "Show repairs", .text = "Shows outlines, to select and change repairs. Without them a click always makes a new one.", .keys = cap(.outlines) },
            .{ .name = "Size", .text = "Width of the repair, in pixels of the scan. A little wider than the speck or spill is best, and three or four times as wide as a drying mark’s line.", .keys = sizes },
            .{ .name = "Other film", .text = "Tries another place to copy from for the selected repair.", .keys = cap(.other_film) },
            .{ .name = "Remove", .text = "Removes the selected repair.", .keys = cap(.heal_remove) },
            .{ .name = "Remove all", .text = "Removes every repair in this picture." },
            .{ .name = "Find", .text = "Looks for specks, hairs and scratches, for drying marks or for spills, whichever is chosen above, and outlines them. Nothing is repaired until you say so.", .keys = cap(.find_dust) },
            .{ .name = "Stop", .text = "Ends the search without outlining anything." },
            .{ .name = "Forget", .text = "Takes the outlines of what was found away without repairing anything.", .keys = cap(.find_dust) },
            .{ .name = "Repair", .text = "Repairs everything outlined in red. Click an outline in the picture first to leave that one alone.", .keys = cap(.repair_dust) },
            .{ .name = "Sensitivity", .text = "How faint a mark may be. Higher finds more, but also more of the picture's own detail." },
        },
        .masks => &.{
            .{ .name = "+ Gradient", .text = "Drag across the picture, from where the effect is full to where it ends.", .keys = cap(.gradient) },
            .{ .name = "+ Radial", .text = "Drag from the middle of an oval outwards.", .keys = cap(.radial) },
            .{ .name = "+ Brush", .text = "Paint a mask by hand.", .keys = cap(.brush) },
            .{ .name = "+ Tones", .text = "Adds a mask for the whole picture that keeps to some of its tones. Click the picture to choose them." },
            .{ .name = "Find fog and bands", .text = "Looks for light leaks and for bands left by uneven development or fixing along the edges, and adds masks that correct them." },
            .{ .name = "Stop search", .text = "Ends the search for fog and bands without adding masks." },
            .{ .name = "Mask", .text = "Click to select this mask, and again to put its tools away. Double-click to rename it, drag to move it in the list." },
            .{ .name = "Remove mask", .text = "Removes this mask.", .keys = cap(.mask_remove) },
            .{ .name = "Shape", .text = "Move, resize and turn the mask by its handles." },
            .{ .name = "Paint", .text = "Paint to add to the mask.", .keys = cap(.erase) ++ " hold to erase" },
            .{ .name = "Erase", .text = "Paint to take away from the mask.", .keys = cap(.erase) ++ " hold to add" },
            .{ .name = "Feather", .text = "How gradually the effect ends towards the edge of the oval." },
            .{ .name = "Brush size", .text = "Width of the brush, in pixels of the scan.", .keys = sizes },
            .{ .name = "Soft edge", .text = "How gradually a stroke ends at its sides." },
            .{ .name = "Opacity", .text = "Strength of a stroke. With a pen, the most that pressing adds." },
            .{ .name = "Invert", .text = "Swaps what is inside and outside the mask." },
            .{ .name = "Limit to tones", .text = "Keeps the mask to tones between the two below, so that burning in a sky stops at the skyline. It goes by shapes, not by single grains." },
            .{ .name = "Pick tone", .text = "Click the picture to keep the mask to tones like the one there." },
            .{ .name = "Tones", .text = "The tones from black to white, as graded now. The red line shows which of them are in the mask." },
            .{ .name = "Darkest", .text = "The darkest tone with the full effect, counted before grading. At 0% there is no limit." },
            .{ .name = "Lightest", .text = "The lightest tone with the full effect, counted before grading. At 100% there is no limit." },
            .{ .name = "Fade", .text = "How gradually the effect ends beyond the darkest and lightest tone." },
            .{ .name = "+ Colors", .text = "Adds a mask for the whole picture that keeps to some of its colors. Click one in the picture, or drag over several." },
            .{ .name = "Limit to colors", .text = "Keeps the mask to some hues and saturations, counted before grading. Only in color." },
            .{ .name = "Pick color", .text = "Click the picture to keep the mask to colors like the one there, or drag over an area to take in all that are in it." },
            .{ .name = "Hues", .text = "All hues. The red line shows which of them are in the mask." },
            .{ .name = "Hue", .text = "The middle of the hues with the full effect." },
            .{ .name = "Hue range", .text = "How many hues around the middle have the full effect. At 360° there is no limit." },
            .{ .name = "Hue fade", .text = "How gradually the effect ends beyond these hues." },
            .{ .name = "Saturations", .text = "From grey to the strongest colors. The red line shows which of them are in the mask." },
            .{ .name = "Weakest", .text = "The weakest color with the full effect. At 0% there is no limit." },
            .{ .name = "Strongest", .text = "The strongest color with the full effect. At 100% there is no limit." },
            .{ .name = "Color fade", .text = "How gradually the effect ends beyond the weakest and strongest color." },
            .{ .name = "Show in red", .text = "Shows what the mask covers.", .keys = cap(.red) },
            .{ .name = "Reset grade", .text = "Sets the sliders of this mask back. Its shape stays." },
            .{ .name = "Exposure", .text = "Burns or dodges inside the mask, in stops." },
            .{ .name = "As picture", .text = "Prints the mask on the same paper grade as the rest of the picture." },
            .{ .name = "One grade", .text = "Prints the mask on a grade of paper of its own, as when burning in through another filter." },
            .{ .name = "Split grade", .text = "Prints the mask in two exposures of its own, through the softest and the hardest filter." },
            .{ .name = "Paper grade", .text = "The grade inside the mask, from 00, the softest, to 5, the hardest." },
            .{ .name = "Filter 00", .text = "Printing time through the softest filter inside the mask, in stops. Longer darkens the highlights, and makes it softer." },
            .{ .name = "Filter 5", .text = "Printing time through the hardest filter inside the mask, in stops. Longer darkens the shadows most, and makes it harder." },
            .{ .name = "Fog", .text = "Takes away what stray light added to the film. Shadows change most, highlights hardly." },
            .{ .name = "Contrast", .text = "Adds to or takes from the main contrast inside the mask." },
            .{ .name = "Lift", .text = "Raises or lowers black inside the mask." },
            .{ .name = "Gamma", .text = "Makes middle tones inside the mask brighter or darker." },
            .{ .name = "Gain", .text = "Raises or lowers white inside the mask." },
            .{ .name = "Lift colour", .text = "Drag towards a colour to push the dark parts inside the mask that way. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Lift wheel", .text = "Drag sideways to turn lift inside the mask up or down in all three colours. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Lift red", .text = "Lift of red alone inside the mask." },
            .{ .name = "Lift green", .text = "Lift of green alone inside the mask." },
            .{ .name = "Lift blue", .text = "Lift of blue alone inside the mask." },
            .{ .name = "Reset lift", .text = "Set lift of the mask and its colour back." },
            .{ .name = "Gamma colour", .text = "Drag towards a colour to push the middle tones inside the mask that way. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Gamma wheel", .text = "Drag sideways to turn gamma inside the mask up or down in all three colours. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Gamma red", .text = "Gamma of red alone inside the mask." },
            .{ .name = "Gamma green", .text = "Gamma of green alone inside the mask." },
            .{ .name = "Gamma blue", .text = "Gamma of blue alone inside the mask." },
            .{ .name = "Reset gamma", .text = "Set gamma of the mask and its colour back." },
            .{ .name = "Gain colour", .text = "Drag towards a colour to push the light parts inside the mask that way. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Gain wheel", .text = "Drag sideways to turn gain inside the mask up or down in all three colours. Hold Shift for fine steps, double-click to reset." },
            .{ .name = "Gain red", .text = "Gain of red alone inside the mask." },
            .{ .name = "Gain green", .text = "Gain of green alone inside the mask." },
            .{ .name = "Gain blue", .text = "Gain of blue alone inside the mask." },
            .{ .name = "Reset gain", .text = "Set gain of the mask and its colour back." },
            .{ .name = "Saturation", .text = "Makes the colours inside the mask stronger or weaker, on top of the main saturation." },
            .{ .name = "Color boost", .text = "Makes weak colours inside the mask stronger, on top of the main color boost." },
            .{ .name = "Shadows", .text = "Opens up or deepens the dark parts inside the mask." },
            .{ .name = "Highlights", .text = "Brightens the light parts inside the mask, or brings them down." },
            .{ .name = "Texture", .text = "Adds to or takes from the main texture inside the mask." },
            .{ .name = "Clarity", .text = "Adds to or takes from the main clarity inside the mask." },
            .{ .name = "Dehaze", .text = "Removes or adds haze inside the mask." },
            .{ .name = "Sharpness", .text = "Adds to or takes from the main sharpening inside the mask." },
            .{ .name = "Blur", .text = "Adds to or takes from the main blur inside the mask." },
        },
        .info => &.{},
    };
}

test "tips are short, can be drawn and are found by one name" {
    for (std.enums.values(Medium)) |medium| for (std.enums.values(Section)) |s| {
        const all = of(s, medium);
        for (all, 0..) |t, i| {
            try check(t.text);
            try drawable(t.keys);
            for (all[0..i]) |other| try std.testing.expect(!std.mem.eql(u8, t.name, other.name));
        }
        if (s != .info) try check(about(s, medium));
        try check(reset(s, medium).text);
        try drawable(reset(s, medium).keys);
    };
    for (top) |t| {
        try check(t.text);
        try drawable(t.keys);
    }
    try check(eye);
}

fn check(text: []const u8) !void {
    try std.testing.expect(text.len > 10 and text.len < 200 and text[text.len - 1] == '.');
    // Keys are drawn apart from it.
    try std.testing.expect(std.mem.findScalar(u8, text, '`') == null);
    try drawable(text);
}

fn drawable(text: []const u8) !void {
    var it = (try std.unicode.Utf8View.init(text)).iterator();
    while (it.nextCodepoint()) |cp| try std.testing.expect(ui.canDraw(cp));
}
