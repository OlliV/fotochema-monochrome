//! Choices in the Settings window that the Zig side reads when it needs them.
//! The window keeps them with `fc_set_setting` (src/platform/settings.m).
const std = @import("std");
const c = @import("c");
const color_panel = @import("color_panel/color_panel.zig");
const Strip = @import("../pipeline/tone/strip.zig").Strip;
const fwg = @import("../core/color_science/fwg.zig");
const color_scopes = @import("../pipeline/analysis/color_scopes.zig");

/// What frames measured as one roll share: setting `roll`. `ask` leaves it to
/// the user each time; `both` shares the film base and the range; `base` only
/// the film base.
pub const RollChoice = enum { ask, both, base };

pub fn rollChoice() RollChoice {
    var buf: [16]u8 = @splat(0);
    c.fc_get_setting("roll", &buf, buf.len);
    return parseRoll(std.mem.sliceTo(&buf, 0));
}

fn parseRoll(text: []const u8) RollChoice {
    return std.meta.stringToEnum(RollChoice, text) orelse .ask;
}

test parseRoll {
    try std.testing.expectEqual(.ask, parseRoll(""));
    try std.testing.expectEqual(.ask, parseRoll("ask"));
    try std.testing.expectEqual(.both, parseRoll("both"));
    try std.testing.expectEqual(.base, parseRoll("base"));
    try std.testing.expectEqual(.ask, parseRoll("everything"));
}

/// Whether assistants may use the window that is open: setting `assistant`.
pub fn letsAssistants() bool {
    var buf: [8]u8 = @splat(0);
    c.fc_get_setting("assistant", &buf, buf.len);
    return buf[0] == '1';
}

/// The DaVinci Resolve Micro Color Panel: settings `colorPanel`, and
/// `colorPanelLight` for how bright its keys are, in percent.
pub fn colorPanel() color_panel.Choice {
    var on: [8]u8 = @splat(0);
    c.fc_get_setting("colorPanel", &on, on.len);
    var light: [8]u8 = @splat(0);
    c.fc_get_setting("colorPanelLight", &light, light.len);
    return .{ .on = on[0] == '1', .light = parseLight(std.mem.sliceTo(&light, 0)) };
}

/// Whether masks move against the trackballs rather than with them: setting
/// `colorPanelReverse`.
pub fn reversesBalls() bool {
    var buf: [8]u8 = @splat(0);
    c.fc_get_setting("colorPanelReverse", &buf, buf.len);
    return buf[0] == '1';
}

fn parseLight(text: []const u8) u8 {
    const percent = std.fmt.parseInt(u32, text, 10) catch return color_panel.usual_light;
    return @intCast(std.math.clamp(percent, color_panel.min_light, color_panel.max_light));
}

test parseLight {
    try std.testing.expectEqual(60, parseLight(""));
    try std.testing.expectEqual(35, parseLight("35"));
    try std.testing.expectEqual(5, parseLight("0"));
    try std.testing.expectEqual(100, parseLight("300"));
}

/// The colors that pictures in color are shown with: setting `screenColors`,
/// `srgb` or `display_p3`.
pub fn screenColors() fwg.Gamut {
    var buf: [16]u8 = @splat(0);
    c.fc_get_setting("screenColors", &buf, buf.len);
    return std.meta.stringToEnum(fwg.Gamut, std.mem.sliceTo(&buf, 0)) orelse .srgb;
}

/// What the scopes of pictures in color measure in, and clipping is marked in: setting
/// `measureColors`. `generic` is as on the screen, `monitoring` as the video monitor gets it.
pub const Measure = enum { @"export", generic, monitoring };

pub fn measuredColors() fwg.Gamut {
    var buf: [16]u8 = @splat(0);
    c.fc_get_setting("measureColors", &buf, buf.len);
    return switch (parseMeasure(std.mem.sliceTo(&buf, 0))) {
        .@"export" => exportColors(),
        .generic => screenColors(),
        // As Finish.forShader fits them. Rec. 709 has the primaries of sRGB.
        .monitoring => if (c.fc_monitor_hdr()) .display_p3 else .srgb,
    };
}

fn parseMeasure(text: []const u8) Measure {
    return std.meta.stringToEnum(Measure, text) orelse .@"export";
}

test parseMeasure {
    try std.testing.expectEqual(.@"export", parseMeasure(""));
    try std.testing.expectEqual(.@"export", parseMeasure("export"));
    try std.testing.expectEqual(.generic, parseMeasure("generic"));
    try std.testing.expectEqual(.monitoring, parseMeasure("monitoring"));
    try std.testing.expectEqual(.@"export", parseMeasure("paper"));
}

/// The colors that pictures in color are exported in, as last chosen in the export window:
/// its settings `exportGamut` and `exportColor`. Those in greyscale are in sRGB.
pub fn exportColors() fwg.Gamut {
    var color: [8]u8 = @splat(0);
    c.fc_get_setting("exportColor", &color, color.len);
    var gamut: [8]u8 = @splat(0);
    c.fc_get_setting("exportGamut", &gamut, gamut.len);
    return parseExport(std.mem.sliceTo(&color, 0), std.mem.sliceTo(&gamut, 0));
}

fn parseExport(color: []const u8, gamut: []const u8) fwg.Gamut {
    if ((std.fmt.parseInt(c_int, color, 10) catch c.FC_COLOR_IF_TONED) == c.FC_COLOR_NEVER) return .srgb;
    return if ((std.fmt.parseInt(c_int, gamut, 10) catch c.FC_GAMUT_SRGB) == c.FC_GAMUT_P3) .display_p3 else .srgb;
}

test parseExport {
    try std.testing.expectEqual(.srgb, parseExport("", ""));
    try std.testing.expectEqual(.srgb, parseExport("0", "0"));
    try std.testing.expectEqual(.display_p3, parseExport("0", "1"));
    try std.testing.expectEqual(.display_p3, parseExport("", "1"));
    try std.testing.expectEqual(.srgb, parseExport("1", "1"));
}

/// The scopes of pictures in color, which are chosen below them: setting `scopes`.
pub fn scopes() color_scopes.Shown {
    var buf: [32]u8 = @splat(0);
    c.fc_get_setting("scopes", &buf, buf.len);
    return .parse(std.mem.sliceTo(&buf, 0));
}

/// Which way film lies in the holder: setting `film`. Scratches from the
/// camera and the tank run along it. `either` when it isn't known.
pub const FilmRuns = enum { either, long, short };

pub fn filmRuns() FilmRuns {
    var buf: [16]u8 = @splat(0);
    c.fc_get_setting("film", &buf, buf.len);
    return std.meta.stringToEnum(FilmRuns, std.mem.sliceTo(&buf, 0)) orelse .either;
}

/// What the test strip starts with: setting `strip`, the number of steps and
/// the stops between them, such as `7,1/2`.
pub const StripStart = struct { steps: u8 = 7, step: f32 = 0.5 };
pub const stop_names = [_][]const u8{ "1/3", "1/2", "1" }; // in the order of Strip.sizes

pub fn stripStart() StripStart {
    var buf: [16]u8 = @splat(0);
    c.fc_get_setting("strip", &buf, buf.len);
    return parseStrip(std.mem.sliceTo(&buf, 0));
}

fn parseStrip(text: []const u8) StripStart {
    var it = std.mem.splitScalar(u8, text, ',');
    var start: StripStart = .{};
    const steps = std.fmt.parseInt(u8, it.first(), 10) catch return start;
    if (std.mem.findScalar(u8, &Strip.counts, steps) != null) start.steps = steps;
    const stop = it.next() orelse return start;
    for (stop_names, Strip.sizes) |name, size| if (std.mem.eql(u8, stop, name)) {
        start.step = size;
    };
    return start;
}

test parseStrip {
    try std.testing.expectEqual(StripStart{}, parseStrip(""));
    try std.testing.expectEqual(StripStart{ .steps = 9, .step = 1 }, parseStrip("9,1"));
    try std.testing.expectEqual(StripStart{ .steps = 5, .step = 1.0 / 3.0 }, parseStrip("5,1/3"));
    try std.testing.expectEqual(StripStart{ .steps = 7, .step = 0.5 }, parseStrip("6,2"));
    try std.testing.expectEqual(StripStart{ .steps = 9, .step = 0.5 }, parseStrip("9"));
}
