//! Choices in the Settings window that the Zig side reads when it needs them.
//! The window keeps them with `fc_set_setting` (src/platform/settings.m).
const std = @import("std");
const c = @import("c");
const Strip = @import("strip.zig").Strip;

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
