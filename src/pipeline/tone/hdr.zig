//! Highlights brighter than white, on screens that can: an optional last step
//! after the finished picture, which stays as it is. JPEG files get it as a gain
//! map, see `src/output/export/gain.zig`.
//!
//! Film goes on recording above the density that prints as white. From where
//! the picture gets light, what is denser is brightened by as many stops as the
//! scene was brighter there. Below that nothing changes, and the usual tones
//! come first, so shape and detail in them are kept.
const std = @import("std");
const tone = @import("tone.zig");

pub const Settings = struct {
    enabled: bool = false,
    /// The most stops above the usual tone. What a screen has room for is not
    /// kept, as it says nothing about the picture.
    stops: f32 = 2,
    /// The finished tone from which on highlights are brightened.
    start: f32 = 0.85,
    /// How far to go by the film without its grain, 0 to 1. Files without it had all of
    /// it, but pictures start with less, see `starting`.
    smooth: f32 = 1,
    /// Of color negatives, how far each color is brightened by its own density rather
    /// than all of them by that of the brightest, 0 to 1.
    color: f32 = 0.5,
    /// The same of slides in color, whose white easily gets a tint.
    slide_color: f32 = 0,
    /// How many stops darker the shadows get, the most in black.
    dim: f32 = 0,

    /// What pictures start with. All of *Smooth grain* takes the life out of skies, and
    /// the sparkle out of what is small and bright.
    pub const starting: Settings = .{ .smooth = 0.5 };

    /// The same, but as pictures start now if HDR was never used.
    pub fn orStarting(s: Settings) Settings {
        return if (std.meta.eql(s, Settings{})) starting else s;
    }
};

/// How much thinner the film of a slide in color is where the scene was taken to be a
/// stop brighter. A slide has hardly half a stop left between light tones and clear film,
/// so this makes three times as much of it.
pub const slide_stop = 0.1;

/// What the shader needs: log2 of the light where it starts, how much more of
/// that makes a stop, how many stops there may be, 0 for none, and the tone
/// where it starts.
pub const none: [4]f32 = @splat(0);

/// How much to dim the shadows. Only together with HDR, so that whatever can't
/// show that shows the normal picture.
pub fn dimming(s: Settings, room: f32) f32 {
    return if (s.enabled and room > 1.01) @max(s.dim, 0) else 0;
}

/// `room` is how much brighter than white the screen can get.
pub fn of(lut: *const tone.Lut, invert: bool, s: Settings, room: f32) [4]f32 {
    if (!s.enabled) return none;
    const limit = @min(s.stops, @log2(@max(room, 1)));
    if (limit < 0.01) return none;
    const from = start(lut, invert, s.start) orelse return none;
    // A stop in the scene, on typically developed film or in the light itself.
    return .{ from, if (invert) -tone.stop / tone.log10_2 else 1, limit, s.start };
}

/// How many stops brighter a highlight gets by its light alone. `v` is from
/// `of`. Must match `brightened` in shaders.metal, as `change` must.
pub fn rise(v: [4]f32, light: f32) f32 {
    if (v[2] <= 0) return 0;
    const knee = 0.25;
    var stops = (light - v[0]) / v[1];
    stops = if (stops < -knee) 0 else if (stops < knee) (stops + knee) * (stops + knee) / (4 * knee) else stops;
    const soft = 0.2 * v[2];
    if (stops > v[2] - soft) stops = v[2] - soft * @exp((v[2] - soft - stops) / soft);
    return stops;
}

/// How many stops brighter or darker a pixel gets, by its finished tone, what
/// `rise` says about it, and `dim` from `dimming`.
pub fn change(v: [4]f32, risen: f32, dim: f32, t: f32) f32 {
    return risen * ramp(t, v[3] - 0.15, v[3]) - dim * (1 - ramp(t, 0, 0.5));
}

/// What the light of a pixel in color is multiplied by to dim shadows. `t` is the tone
/// of its brightest channel. As in `color_fragment`.
pub fn dimmed(dim: f32, t: f32) f32 {
    return @exp2(-dim * (1 - ramp(t, 0, 0.5)));
}

fn ramp(x: f32, from: f32, to: f32) f32 {
    const t = std.math.clamp((x - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

/// log2 of the light that gets the tone `from`, if any does.
fn start(lut: *const tone.Lut, invert: bool, from: f32) ?f32 {
    // From dark to light in the picture.
    var before: usize = if (invert) tone.Lut.size - 1 else 0;
    if (lut.data[before] >= from) return null;
    for (1..tone.Lut.size) |n| {
        const i = if (invert) tone.Lut.size - 1 - n else n;
        const v = lut.data[i];
        if (v >= from) {
            const f = (from - lut.data[before]) / (v - lut.data[before]);
            return tone.Lut.lightAt(std.math.lerp(@as(f32, @floatFromInt(before)), @as(f32, @floatFromInt(i)), f));
        }
        before = i;
    }
    return null;
}

test "it starts where the picture gets light" {
    for ([_]bool{ true, false }) |invert| for ([_]f32{ 0.6, 0.85, 0.95 }) |from| {
        var lut: tone.Lut = .{};
        lut.bake(.{ .invert = invert, .base = -0.3, .exposure = 0.4 });
        const v = of(&lut, invert, .{ .enabled = true, .start = from }, 16);
        try std.testing.expectApproxEqAbs(from, lut.at(tone.Lut.positionOf(v[0])), 1e-3);
        // Brighter in the scene is brighter still.
        try std.testing.expect(lut.at(tone.Lut.positionOf(v[0] + v[1] * 0.2)) > from);
        try std.testing.expectEqual(2, v[2]);
        try std.testing.expectEqual(from, v[3]);
    };
}

test "brightening is even, and ends at the limit" {
    const v: [4]f32 = .{ -4, -0.6, 2, 0.85 };
    var last: f32 = 0;
    for (0..60) |i| {
        const r = rise(v, -3.5 - @as(f32, @floatFromInt(i)) * 0.05);
        try std.testing.expect(r >= last and r - last < 0.1 and r <= 2);
        last = r;
    }
    try std.testing.expect(last > 1.9);
    try std.testing.expectEqual(last, change(v, last, 1, 0.9));
    try std.testing.expectEqual(-1, change(v, last, 1, 0));
    try std.testing.expectEqual(0, change(v, last, 1, 0.6));
}

test "shadows are only dimmed where there is HDR" {
    try std.testing.expectEqual(1, dimming(.{ .enabled = true, .dim = 1 }, 4));
    // Also without brighter highlights.
    try std.testing.expectEqual(1, dimming(.{ .enabled = true, .dim = 1, .stops = 0 }, 4));
    try std.testing.expectEqual(0, dimming(.{ .enabled = true, .dim = 1 }, 1));
    try std.testing.expectEqual(0, dimming(.{ .dim = 1 }, 4));
}

test "the screen limits it, and it can be off" {
    const on: Settings = .{ .enabled = true };
    var lut: tone.Lut = .{};
    lut.bake(.{});
    try std.testing.expectEqual(1, of(&lut, true, on, 2)[2]);
    try std.testing.expectEqual(none, of(&lut, true, on, 1));
    try std.testing.expectEqual(none, of(&lut, true, .{}, 16));
    try std.testing.expectEqual(none, of(&lut, true, .{ .enabled = true, .stops = 0 }, 16));
    // Too dark a picture to have any.
    lut.bake(.{ .range = 100 });
    try std.testing.expectEqual(none, of(&lut, true, on, 16));
}

test "pictures start with less smooth grain, and edits that use HDR stay as they are" {
    try std.testing.expectEqual(Settings.starting, (Settings{}).orStarting());
    const used: Settings = .{ .enabled = true };
    try std.testing.expectEqual(used, used.orStarting());
    try std.testing.expectEqual(1, used.smooth);
}
