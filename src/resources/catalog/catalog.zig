//! What the catalogs of other programs say was done to pictures, as far as the app can do
//! the same. `lightroom.zig` and `capture_one.zig` read them.
const std = @import("std");
const Curve = @import("../../pipeline/tone/curve.zig").Curve;

pub const Program = enum {
    lightroom,
    capture_one,

    /// Also of the versions that are imported.
    pub fn name(p: Program) []const u8 {
        return switch (p) {
            .lightroom => "Lightroom",
            .capture_one => "Capture One",
        };
    }
};

/// Part of a picture, as Lightroom counts it: from 0 to 1 across and down the picture as it
/// is in the file, whichever way it is turned. The corners are those of the upright
/// rectangle once the picture was turned by `angle`.
pub const Crop = struct {
    left: f64 = 0,
    top: f64 = 0,
    right: f64 = 1,
    bottom: f64 = 1,
    /// In degrees. Positive turns the picture counterclockwise.
    angle: f64 = 0,
};

/// How a picture is turned, clockwise first and then mirrored from left to right.
pub const Orientation = struct {
    turns: u2 = 0,
    mirror: bool = false,
};

pub const Light = struct { kelvin: f32, tint: f32 };

/// Part of a picture, as Capture One counts it. Found by comparing pictures it had exported
/// with where its catalog says they are cropped.
pub const Placement = struct {
    /// How far the sensor's picture is turned clockwise, in degrees. Quarter turns included.
    rotation: f64 = 0,
    /// All of it if null.
    area: ?struct {
        /// The middle, in pixels across and down the sensor.
        x: f64,
        y: f64,
        /// Of the upright rectangle, once the picture was turned.
        width: f64,
        height: f64,
    } = null,
};

/// How film was made a picture with Negative Lab Pro. All of it ends up in tone curves, so
/// those are all that is needed, whatever it was told.
pub const Conversion = struct {
    color: bool,
    negative: bool,
    /// Of red, green and blue: from the tone of the scan to that of the picture.
    tones: [3]Curve,
    /// The tone that the thinnest film has in the scan.
    thin: [3]f32,
};

/// Roughly how bright a digital picture is, all in one curve that takes the place of what the
/// other program does.
pub const Rendering = struct {
    /// In stops, before the curve.
    exposure: f32 = 0,
    /// From the light of the sensor, 1 being full, to the power of 1 / 2.2.
    tones: Curve,
    /// -1 to 1.
    saturation: f32 = 0,
    /// The same, but mostly of weak colors.
    boost: f32 = 0,
    monochrome: bool = false,
    /// The user changed something, rather than that it is as the program shows any picture.
    changed: bool = false,
};

/// What the user can leave out.
pub const Parts = struct {
    /// How bright and colorful digital pictures are, roughly.
    look: bool = true,
    /// What was made with Negative Lab Pro.
    negative_lab: bool = true,
};

/// What was done to a picture, or to a virtual copy of it.
pub const Look = struct {
    /// Of a virtual copy. Empty for the picture itself.
    name: []const u8 = "",
    crop: ?Crop = null,
    /// The perspective was corrected, so the crop is of a picture of another shape.
    transformed: bool = false,
    orientation: ?Orientation = null,
    /// Null if it is as the camera had it.
    light: ?Light = null,
    /// How much more red and blue than that, for programs that keep the gains themselves.
    gains: ?[2]f32 = null,
    /// Instead of `crop` and `orientation`.
    placement: ?Placement = null,
    film: ?Conversion = null,
    /// Null if it isn't known.
    rendering: ?Rendering = null,
    /// Of the picture, as the file has it. 0 if unknown.
    width: f64 = 0,
    height: f64 = 0,

    /// Whether there is more to it than showing the file as it is.
    pub fn isEdited(l: *const Look, parts: Parts) bool {
        const turned = if (l.orientation) |o| !std.meta.eql(o, Orientation{}) else false;
        return l.crop != null or l.placement != null or l.light != null or l.gains != null or (parts.negative_lab and l.film != null) or turned or
            (parts.look and l.rendering != null and l.rendering.?.changed);
    }
};

pub const Picture = struct {
    path: [:0]const u8,
    /// 0 to 5.
    rating: u8 = 0,
    caption: []const u8 = "",
    /// The picture itself, then its virtual copies.
    looks: []const Look,
    /// It is only in the cloud: reading it would download it.
    offline: bool = false,
    /// Of the file, in bytes.
    size: u64 = 0,

    /// Whether the RAW is needed to say the same in an edit.
    pub fn needsRaw(p: *const Picture, parts: Parts) bool {
        return p.looks.len > 1 or p.looks[0].isEdited(parts);
    }
    pub fn isEmpty(p: *const Picture, parts: Parts) bool {
        return p.rating == 0 and p.caption.len == 0 and !p.needsRaw(parts);
    }
};

pub const Catalog = struct {
    pictures: []const Picture,
    /// Files that are no longer where they were last seen,
    missing: usize = 0,
    /// and those that were found elsewhere.
    moved: usize = 0,
};

pub const Error = error{
    OutOfMemory,
    /// The program has it open, or didn't close it properly.
    InUse,
    /// Not a catalog, or damaged, or of a version that is too different.
    Unreadable,
};
