//! A roll in monochrome, see `colors.zig` for color: one film base and range for frames that were developed together, so
//! that they print alike, as a roll does under an enlarger at one time and grade.
//!
//! Each frame is measured as `Document.autoLevels` does it, inside its crop.
//! What a frame measures depends on how long the camera exposed the scan as
//! well as on the film, so the values are first brought to one exposure, by
//! what the camera recorded, and given back to each frame at its own.
const std = @import("std");
const c = @import("c");
const analysis = @import("../../pipeline/analysis/film_range.zig");
const Document = @import("../document.zig").Document;

/// What one frame measures, in log10 transmittance.
pub const Frame = struct {
    /// Clearest film, which is the base if the crop shows any.
    clear: f32,
    /// Densest film.
    dense: f32,
    /// log10 of how much light the scan let in, if the camera recorded it.
    exposure: ?f32,
};

pub const Levels = struct { base: f32, range: f32 };

/// The film base and range of the roll, at a scan exposure of 1 (log10 0).
pub const Roll = struct {
    base: f32,
    range: f32,
    /// How many frames it was measured from.
    frames: usize,
    /// Whether it was brought to one exposure by what the camera recorded.
    /// If no frame had that, all were taken as scanned alike.
    exposed: bool = true,

    /// For a frame scanned at `exposure`. Null for a frame that can't be
    /// compared with the others.
    pub fn levelsFor(r: Roll, f: Frame) ?Levels {
        const e = if (r.exposed) f.exposure orelse return null else 0;
        return .{ .base = r.base + e, .range = r.range };
    }
};

/// log10 of the light a scan let in: time, sensitivity and aperture.
pub fn exposureOf(info: *const c.FcRawInfo) ?f32 {
    if (info.shutter <= 0 or info.iso <= 0 or info.aperture <= 0) return null;
    return @log10(info.shutter * info.iso / (info.aperture * info.aperture));
}

/// Measure the open picture as it is now. Null if no film can be found.
pub fn measure(d: *Document) !?Frame {
    d.renderSource();
    const film = try analysis.measureFilm(d.gpa, &d.proxy, d.edit.view()) orelse return null;
    return .{ .clear = film.base, .dense = film.dense, .exposure = exposureOf(&d.source.info) };
}

/// Frames that are clearer than most of the roll by more than this see
/// something else than film, such as the light around it.
pub const stray = 0.1;
/// Clearer than this, the sensor was full and the film could have been
/// clearer still.
const clipped = -0.01;

/// Combine what the frames measured. The base is the clearest film, apart
/// from frames much clearer than the rest; a frame cropped to the picture
/// doesn't show the base, but on a roll some will. The range is the middle
/// one, so that a frame exposed more or less in the camera prints lighter or
/// darker, as it would in the darkroom. Frames without a known exposure only
/// count if none has one, and frames whose clearest film filled the sensor
/// only count for the base if all did. Null with fewer than two frames.
pub fn combine(gpa: std.mem.Allocator, frames: []const ?Frame) !?Roll {
    var known: usize = 0;
    var any: usize = 0;
    for (frames) |m| if (m) |f| {
        any += 1;
        known += @intFromBool(f.exposure != null);
    };
    const usable = if (known > 0) known else any;
    if (usable < 2) return null;
    const clear = try gpa.alloc(f32, usable);
    defer gpa.free(clear);
    const dense = try gpa.alloc(f32, usable);
    defer gpa.free(dense);
    var n: usize = 0;
    var seen: usize = 0;
    for (frames) |m| if (m) |f| {
        if (known > 0 and f.exposure == null) continue;
        const e = f.exposure orelse 0;
        dense[n] = f.dense - e;
        n += 1;
        if (f.clear > clipped) continue;
        clear[seen] = f.clear - e;
        seen += 1;
    };
    if (seen == 0) {
        // The base is at least as clear as what filled the sensor.
        n = 0;
        for (frames) |m| if (m) |f| if (known == 0 or f.exposure != null) {
            clear[n] = f.clear - (f.exposure orelse 0);
            n += 1;
        };
        seen = n;
    }

    const clearest = clear[0..seen];
    std.mem.sort(f32, clearest, {}, std.sort.asc(f32));
    const quartile = clearest[(seen - 1) * 3 / 4];
    var base = clearest[0];
    for (clearest) |v| if (v <= quartile + stray) {
        base = @max(base, v);
    };
    for (dense) |*v| v.* = base - v.*;
    std.mem.sort(f32, dense, {}, std.sort.asc(f32));
    const middle = if (n % 2 == 1) dense[n / 2] else (dense[n / 2 - 1] + dense[n / 2]) / 2;
    return .{ .base = base, .range = std.math.clamp(middle, 0.3, 3.5), .frames = n, .exposed = known > 0 };
}

/// Exposure 0 means the scans were made alike.
fn frame(clear: f32, dense: f32, exposure: ?f32) ?Frame {
    return .{ .clear = clear, .dense = dense, .exposure = exposure };
}

test "the base is the clearest film, apart from strays" {
    const gpa = std.testing.allocator;
    // Two frames show the rebate, two are cropped to the picture, and one
    // sees the light past the edge of the film.
    const r = (try combine(gpa, &.{ frame(-0.6, -2, 0), frame(-0.61, -1.8, 0), frame(-0.75, -1.9, 0), frame(-0.7, -2.4, 0), frame(-0.05, -2, 0) })).?;
    try std.testing.expectApproxEqAbs(@as(f32, -0.6), r.base, 1e-6);
    // Ranges above that base: 1.4, 1.2, 1.3, 1.8, 1.4.
    try std.testing.expectApproxEqAbs(@as(f32, 1.4), r.range, 1e-6);
    try std.testing.expectEqual(5, r.frames);
}

test "scans exposed differently get the same film" {
    const gpa = std.testing.allocator;
    // The same film scanned a stop apart: everything twice as light.
    const stop: f32 = @log10(2.0);
    const a = frame(-0.6, -2, 0);
    const b = frame(-0.6 + stop, -2 + stop, stop);
    const r = (try combine(gpa, &.{ a, b })).?;
    try std.testing.expectApproxEqAbs(@as(f32, 1.4), r.range, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -0.6), r.levelsFor(a.?).?.base, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -0.6) + stop, r.levelsFor(b.?).?.base, 1e-6);
}

test "a frame that filled the sensor doesn't say where the base is" {
    const gpa = std.testing.allocator;
    // Scanned two stops longer, its clearest film filled the sensor.
    const four: f32 = @log10(4.0);
    const r = (try combine(gpa, &.{ frame(-0.6, -2, 0), frame(-0.65, -1.9, 0), frame(-0.001, -2 + four, four) })).?;
    try std.testing.expectApproxEqAbs(@as(f32, -0.6), r.base, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.4), r.range, 1e-6);
}

test "frames that can't be compared are left out" {
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(null, try combine(gpa, &.{ frame(-0.6, -2, 0), null }));
    // Without a recorded exposure, unless no frame has one.
    const r = (try combine(gpa, &.{ frame(-0.6, -2, 0), frame(-0.6, -2.2, 0), frame(0, -1, null) })).?;
    try std.testing.expectEqual(2, r.frames);
    try std.testing.expectEqual(null, r.levelsFor(frame(0, -1, null).?));
    const unknown = (try combine(gpa, &.{ frame(-0.6, -2, null), frame(-0.5, -2.2, null) })).?;
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), unknown.base, 1e-6);
    // Then every frame gets the roll's base as it is.
    try std.testing.expectApproxEqAbs(@as(f32, -0.5), unknown.levelsFor(frame(-0.6, -2, null).?).?.base, 1e-6);
}
