//! What can be changed about a picture, as it is saved, kept for undo and copied.
const std = @import("std");
const c = @import("c");
const sensor = @import("../../resources/sensor/source.zig");
const color = @import("../../pipeline/color/color.zig");
const camera_profile = @import("../../resources/camera_profile/camera_profile.zig");
const profiles = @import("../../resources/camera_profile/library.zig");
const Demosaic = @import("../../resources/sensor/demosaic.zig").Demosaic;
const tone = @import("../../pipeline/tone/tone.zig");
const geo = @import("../../core/geometry/geometry.zig");
const lens = @import("../../resources/lens/correction.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const curve = @import("../../pipeline/tone/curve.zig");
const slices = @import("../../pipeline/color/slices.zig");
const detail = @import("../../pipeline/detail/detail.zig");
const heal = @import("../../pipeline/repair/heal.zig");
const mottle = @import("../../pipeline/monochrome/mottle.zig");
const noise = @import("../../pipeline/color/noise/noise.zig");
const smart = @import("../../pipeline/smart_looks/looks.zig");
const modes = @import("../modes.zig");
const flat = @import("../../resources/flat_field/flat.zig");
const Vignette = @import("../../pipeline/tone/vignette.zig").Vignette;
const Original = @import("../../resources/lens/original.zig").Original;
const Metadata = @import("../../resources/metadata/metadata.zig").Metadata;
const hdr = @import("../../pipeline/tone/hdr.zig");
const Measured = @import("../../pipeline/color/film_levels.zig").Measured;
const Chroma = @import("../../pipeline/color/wheels.zig").Chroma;
const Wheels = @import("../../pipeline/color/wheels.zig").Wheels;
const Toning = @import("../../pipeline/monochrome/toning.zig").Toning;
const View = @import("../../core/geometry/warp.zig").View;
const film_look = @import("../../pipeline/color/film_look/film_look.zig");

/// What the pixels depend on.
pub const Rendered = struct { source: sensor.Settings, flat: flat.Use, optics: lens.Optics, mottle: mottle.Use, heal: heal.List };

/// Stands for the repairs in `rendered` while they are not all made. Never the same
/// as those of an edit.
pub const unfinished: heal.List = &.{.{ .radius = 0, .points = .{ .xy = &.{} } }};

/// What the camera took the picture of: film, to be turned into the picture on
/// it, or the scene itself. The last two are in color. The names are saved.
pub const Medium = enum { film, digital, color_film, color_digital };

/// Everything the user can change. Plain data, so undo is a list of copies. Only
/// the brush strokes and repairs are elsewhere, where they stay as long as the document.
pub const Edit = struct {
    /// Files from before there was a choice are all of film.
    medium: Medium = .film,
    source: sensor.Settings = .{},
    /// What makes colors of what the camera saw, in digital pictures in color. The
    /// app calls it the process.
    camera_profile: camera_profile.Settings = .{},
    flat: flat.Settings = .{},
    tone: tone.Params = .{},
    /// What was measured in color film. Monochrome has `tone.base` and `tone.range`.
    colors: Measured = .{},
    /// How far the filters for color film are from those in `colors`.
    filtration: color.Filters = .{},
    /// On top of `tone.lift`, `gamma` and `gain`, for each color. Only in color.
    wheels: Wheels = .{},
    /// After `tone.curve`, for each color. Only in color.
    channel_curves: curve.Channels = .{},
    /// How strong the colors are. Only in color.
    chroma: Chroma = .{},
    /// Hue, saturation and density of some hues. Only in color.
    slices: slices.Slices = .{},
    /// The colors of a film, grain, halation and bloom, after the grade. Only in color.
    film_look: film_look.Settings = .{},
    /// How gently what the grade pushes above white runs into it, 0..1. Only in
    /// color, in place of `tone.shoulder`.
    roll_off: f32 = 0.5,
    geometry: geo.Geometry = .{},
    /// Of the lens that made the scan...
    lens: lens.Settings = .{},
    /// ...and of the one that exposed the film.
    original: Original = .{},
    vignette: Vignette = .{},
    toning: Toning = .{},
    /// After all the rest, on the screen only for now.
    hdr: hdr.Settings = .{},
    presence: detail.Presence = .{},
    detail: detail.Detail = .{},
    masks: masks.List = .{},
    /// Drawn on top of those, see `drawn`.
    smart: smart.List = .{},
    /// Evened out before the repairs, which may copy from anywhere.
    mottle: mottle.Settings = .{},
    /// That of the sensor. Only in digital pictures in color.
    noise: noise.Settings = .{},
    /// In the order they are made.
    heal: heal.List = heal.none,
    info: Metadata = .{},

    /// As it is to be drawn: with each of the Smart looks as one more mask. Nothing if that was done already.
    pub fn drawn(e: *const Edit) Edit {
        var out = e.*;
        out.smart = .{};
        const mode = modes.of(e.medium);
        if (!mode.has(.smart)) return out;
        for (e.smart.slice()) |*look| if (look.mask(mode.channels == .three)) |m| out.masks.lay(m);
        return out;
    }

    /// Everything done to the light before tone.
    pub fn optics(e: *const Edit) lens.Optics {
        var o = e.lens.optics();
        // The same lens made the picture of the light.
        if (e.isEven()) o.vignetting = 0;
        e.lens.manual.addTo(&o, e.tone.invert);
        e.nearLens().shiftLight(&o, e.geometry.src_w, e.geometry.src_h);
        if (modes.of(e.medium).has(.original)) o.film = e.original.light(e.geometry.src_w, e.geometry.src_h, e.tone.invert);
        return o;
    }

    /// Whether a flat field takes care of uneven light.
    pub fn isEven(e: *const Edit) bool {
        return e.flat.use().light.text.len > 0;
    }

    pub fn rendered(e: *const Edit) Rendered {
        var source = e.source;
        // In color this is only for masks that go by tones, and the neutral mode has no demosaic.
        if (modes.of(e.medium).channels == .three or source.mode == .neutral) source.demosaic = .linear;
        return .{ .source = source, .flat = e.flat.use(), .optics = e.optics(), .mottle = e.flecks(), .heal = if (modes.of(e.medium).has(.heal)) e.heal else heal.none };
    }

    /// How the colors of the picture are demosaiced: as the process says, if the user has
    /// made one, or else as the edit does.
    pub fn demosaic(e: *const Edit) Demosaic {
        const mode = modes.of(e.medium);
        if (!mode.film and mode.channels == .three) if (camera_profile.processFor(&e.camera_profile)) |p| return p.demosaic;
        return e.source.demosaic;
    }

    /// The mottle to take away.
    pub fn flecks(e: *const Edit) mottle.Use {
        return if (modes.of(e.medium).has(.defects)) .of(e.mottle, e.tone.invert) else .{};
    }

    /// The noise to take away.
    pub fn grain(e: *const Edit) noise.Use {
        return if (modes.of(e.medium).has(.noise)) e.noise.use() else .{};
    }

    /// Which layers it takes to show this.
    pub fn layers(e: *const Edit) detail.Need {
        var need: detail.Need = .{ .invert = e.tone.invert };
        need.include(e.detail, .of(e.detail, e.presence));
        for (e.masks.slice()) |m| need.include(e.detail, m.grade.mix());
        return need;
    }

    pub fn view(e: *const Edit) View {
        var v = e.scanView();
        if (modes.of(e.medium).has(.original)) v.film = e.original.warp(v.warp, e.geometry.src_w, e.geometry.src_h);
        return v;
    }

    /// With the film as it lies there, only the scan corrected.
    pub fn scanView(e: *const Edit) View {
        return .{ .geometry = e.geometry, .warp = e.nearLens().warp(e.geometry.src_w, e.geometry.src_h) };
    }

    /// The lens next to the sensor, as far as it can be set in this mode.
    pub fn nearLens(e: *const Edit) lens.Settings {
        var out = e.lens;
        if (!modes.of(e.medium).shifts) out.offset = .{ 0, 0 };
        return out;
    }
};

/// Whether the film is a negative, if the scanner that made the file says so.
pub fn filmFromFile(e: *Edit, polarity: c_int) void {
    switch (polarity) {
        c.FC_NEGATIVE => e.tone.invert = true,
        c.FC_POSITIVE => e.tone.invert = false,
        else => {},
    }
}

// ---------------------------------------------------------------- tests

test "a process of the user's own says how digital color is demosaiced, and nothing else" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var buf: [1024]u8 = undefined;
    profiles.setFolder(std.testing.allocator, std.testing.io, buf[0..try tmp.dir.realPath(std.testing.io, &buf)]);
    defer profiles.close();
    const name = try profiles.library().?.keepProcess(arena.allocator(), "Old", &.{ .demosaic = .linear });
    var e: Edit = .{ .medium = .color_digital, .source = .{ .mode = .color, .demosaic = .lmmse } };
    try std.testing.expectEqual(.lmmse, color.Scan.of(&e).demosaic);
    e.camera_profile = .{ .kind = .file, .file = @import("../../core/text.zig").Text(160).from(name).? };
    try std.testing.expectEqual(.linear, color.Scan.of(&e).demosaic);
    for ([_]Medium{ .color_film, .digital }) |m| {
        e.medium = m;
        try std.testing.expectEqual(.lmmse, e.demosaic());
    }
    // Without its file the picture is as it was.
    e.medium = .color_digital;
    e.camera_profile.file = @import("../../core/text.zig").Text(160).from("Gone.fcprocess").?;
    try std.testing.expectEqual(.lmmse, e.demosaic());
}

test "only new pictures start with the newer demosaic, and only where it is seen" {
    try std.testing.expectEqual(.linear, (Edit{}).source.demosaic);
    var e: Edit = .{ .medium = .digital, .source = .{ .mode = .color, .demosaic = .newest } };
    try std.testing.expectEqual(.lmmse, e.rendered().source.demosaic);
    e.source.mode = .neutral;
    try std.testing.expectEqual(.linear, e.rendered().source.demosaic);
    e.source.mode = .color;
    e.medium = .color_digital;
    try std.testing.expectEqual(.linear, e.rendered().source.demosaic);
    try std.testing.expectEqual(.lmmse, color.Scan.of(&e).demosaic);
}
