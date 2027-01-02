//! How a roll was exposed and developed, judged from its negatives as the zone
//! system does: exposure by the density of the deep shadows, development by
//! the density range from them to the bright highlights.
//!
//! Densities are above the film base, which is measured on the whole scan, so
//! that the edge of the film counts even when a frame is cropped to the
//! picture. The shadows and highlights are measured inside the crop.
const std = @import("std");
const analysis = @import("../../pipeline/analysis/film_range.zig");
const Document = @import("../document.zig").Document;
const roll = @import("roll.zig");
const tone = @import("../../pipeline/tone/tone.zig");

/// What one frame measures, in log10 transmittance.
pub const Frame = struct {
    /// Clearest film on the whole scan: the base, if the edge of the film shows.
    edge: f32,
    /// The clearest and the densest hundredth of the picture.
    shadow: f32,
    highlight: f32,
    /// log10 of how much light the scan let in, if the camera recorded it.
    exposure: ?f32,
};

/// Measure the open picture as it is now. Null if no film can be found.
pub fn measure(d: *Document) !?Frame {
    d.renderSource();
    const view = d.edit.view();
    const picture = try analysis.measureFilm(d.gpa, &d.proxy, view) orelse return null;
    var whole = view;
    whole.geometry.crop = whole.geometry.full();
    const film = try analysis.measureFilm(d.gpa, &d.proxy, whole) orelse return null;
    return .{
        .edge = @max(film.base, picture.base),
        .shadow = picture.shadow,
        .highlight = picture.highlight,
        .exposure = roll.exposureOf(&d.source.info),
    };
}

/// Zone I, the first tone with any detail, is this far above the film base:
/// the speed point of the film.
pub const zone_one = 0.10;
/// Deep shadows thinner than this have little detail.
pub const thin = 0.06;
/// Deep shadows denser than this had more exposure than they need.
pub const dense = 0.40;
/// The range of a normal negative, from Zone I to Zone VIII, for diffusion
/// light and grade 2 paper, and for scanning.
pub const normal = 1.20;
/// One zone, at the contrast the app assumes of film.
pub const zone = tone.stop;

/// What a frame measured above the base of its roll.
pub const Judged = struct {
    /// Density of the deep shadows.
    shadow: f32,
    /// From the deep shadows to the bright highlights.
    range: f32,
};

pub const Report = struct {
    /// Frames that could be judged, and those that could not.
    frames: usize,
    left: usize,
    /// The middle frame's.
    shadow: f32,
    /// The middle range of the frames with enough exposure, null if under a
    /// quarter had:
    /// the shadows of the others lie on the toe of the film, where its
    /// contrast is low, so their range says less about development.
    range: ?f32,
    /// How many frames the range is from.
    exposed: usize,
    /// Each frame's, by the order given; null for those left out.
    each: []?Judged,

    /// Zones more than normal from the deep shadows to the bright highlights,
    /// rounded: 1 means develop for N−1 next time.
    pub fn zonesOver(r: Report) ?i32 {
        const k: i32 = @intFromFloat(@round(((r.range orelse return null) - normal) / zone));
        return std.math.clamp(k, -3, 3);
    }
};

/// Judge the frames together. Null if none can be.
pub fn judge(gpa: std.mem.Allocator, frames: []const ?Frame) !?Report {
    // The base, as Measure as One Roll finds it, but from the whole scans.
    const as_roll = try gpa.alloc(?roll.Frame, frames.len);
    defer gpa.free(as_roll);
    for (as_roll, frames) |*o, m| o.* = if (m) |f| .{ .clear = f.edge, .dense = f.highlight, .exposure = f.exposure } else null;
    const base = if (try roll.combine(gpa, as_roll)) |r| r else single: {
        // One frame alone, or several without anything to compare them by.
        var count: usize = 0;
        var only: ?roll.Frame = null;
        for (as_roll) |m| if (m) |f| {
            count += 1;
            only = f;
        };
        if (count != 1) return null;
        break :single roll.Roll{ .base = only.?.clear - (only.?.exposure orelse 0), .range = 0, .frames = 1, .exposed = only.?.exposure != null };
    };

    const each = try gpa.alloc(?Judged, frames.len);
    errdefer gpa.free(each);
    const shadows = try gpa.alloc(f32, frames.len);
    defer gpa.free(shadows);
    const ranges = try gpa.alloc(f32, frames.len);
    defer gpa.free(ranges);
    var n: usize = 0;
    var exposed: usize = 0;
    for (each, frames, as_roll) |*o, m, r| {
        o.* = null;
        const f = m orelse continue;
        const levels = base.levelsFor(r.?) orelse continue;
        o.* = .{ .shadow = @max(0, levels.base - f.shadow), .range = @max(0, f.shadow - f.highlight) };
        shadows[n] = o.*.?.shadow;
        n += 1;
        if (o.*.?.shadow < thin) continue;
        ranges[exposed] = o.*.?.range;
        exposed += 1;
    }
    if (n == 0) {
        gpa.free(each);
        return null;
    }
    return .{
        .frames = n,
        .left = frames.len - n,
        .shadow = median(shadows[0..n]),
        // A frame or two of a roll may be of a scene with little contrast.
        .range = if (exposed > 0 and exposed * 4 >= n) median(ranges[0..exposed]) else null,
        .exposed = exposed,
        .each = each,
    };
}

fn median(v: []f32) f32 {
    std.mem.sort(f32, v, {}, std.sort.asc(f32));
    const n = v.len;
    return if (n % 2 == 1) v[n / 2] else (v[n / 2 - 1] + v[n / 2]) / 2;
}

/// The report in words. `names` are those of the frames, by the order given.
pub fn describe(w: *std.Io.Writer, r: Report, names: []const []const u8) !void {
    const typical = if (r.frames == 1) "The" else "In a typical frame, the";
    try w.print("{s} deep shadows are {d:.2} above the film base", .{ typical, r.shadow });
    if (r.shadow < thin) {
        try w.print(", under the {d:.2} of Zone I, so they hold little detail. More exposure would help: rate the film slower.", .{zone_one});
    } else if (r.shadow > dense) {
        try w.print(", well over the {d:.2} of Zone I: more exposure than they need. The film could be rated faster.", .{zone_one});
    } else try w.writeAll(", around Zone I or II: enough exposure.");

    try w.writeAll("\n\n");
    const k = r.zonesOver() orelse {
        if (r.exposed > 0) try w.print("Only {d} of {d} frames had enough exposure, too few to judge development by. ", .{ r.exposed, r.frames }) else try w.print("Development can't be judged from {s}. ", .{if (r.frames == 1) "this frame" else "these"});
        try w.writeAll("In underexposed frames the shadows lie on the toe of the film, where it has little contrast, so the range says more about exposure than about development.");
        return ending(w, r, names);
    };
    var some: [64]u8 = undefined;
    const which = if (r.frames == 1) "" else if (r.exposed == r.frames) "In a typical frame, the" else if (r.exposed == 1)
        "In the one frame with enough exposure, the"
    else
        std.fmt.bufPrint(&some, "In a typical one of the {d} frames with enough exposure, the", .{r.exposed}) catch "";
    try w.print("{s}{s} range from the deep shadows to the bright highlights is {d:.2}", .{ which, if (which.len == 0) "The" else "", r.range.? });
    if (k == 0) {
        try w.print(", close to the {d:.2} of a normal negative. Development suits scenes like these.", .{normal});
    } else {
        const many = if (@abs(k) == 1) "zone" else "zones";
        try w.print(", about {d} {s} {s} than the {d:.2} of a normal negative. For scenes like these, develop {s}, for N{s}{d}.", .{
            @abs(k),                            many,
            if (k > 0) "more" else "less",      normal,
            if (k > 0) "shorter" else "longer",
            if (k > 0) "−" else "+",
            @abs(k),
        });
    }
    return ending(w, r, names);
}

fn ending(w: *std.Io.Writer, r: Report, names: []const []const u8) !void {
    if (r.frames > 1) {
        try list(w, r, names, "\n\nThin shadows, underexposed: ", struct {
            fn is(j: Judged) bool {
                return j.shadow < thin;
            }
        }.is);
        try list(w, r, names, "\n\nDense shadows, overexposed: ", struct {
            fn is(j: Judged) bool {
                return j.shadow > dense;
            }
        }.is);
    }
    if (r.left > 0) try w.print("\n\n{d} left out, without film to measure.", .{r.left});
    try w.writeAll("\n\nMeasured inside each crop, from the clearest to the densest hundredth of the picture, above the clearest film on the whole scan. Scenes of low or high contrast move these, so a roll tells more than a frame.");
}

/// Names the frames that are so, unless all are.
fn list(w: *std.Io.Writer, r: Report, names: []const []const u8, title: []const u8, is: fn (Judged) bool) !void {
    var count: usize = 0;
    for (r.each) |m| if (m) |j| {
        count += @intFromBool(is(j));
    };
    if (count == r.frames) return;
    var first = true;
    for (r.each, names) |m, name| {
        const j = m orelse continue;
        if (!is(j)) continue;
        try w.print("{s}{s}", .{ if (first) title else ", ", name });
        first = false;
    }
    if (!first) try w.writeAll(".");
}

fn frame(edge: f32, shadow: f32, highlight: f32) ?Frame {
    return .{ .edge = edge, .shadow = shadow, .highlight = highlight, .exposure = 0 };
}

test "densities are above the base of the roll" {
    const gpa = std.testing.allocator;
    // Two frames show the edge of the film, one is cropped tight and shows
    // none even on the whole scan.
    const r = (try judge(gpa, &.{ frame(-0.6, -0.8, -2.2), frame(-0.61, -0.75, -1.9), frame(-0.9, -0.95, -2.1) })).?;
    defer gpa.free(r.each);
    try std.testing.expectEqual(3, r.frames);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), r.each[0].?.shadow, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.35), r.each[2].?.shadow, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), r.shadow, 1e-5);
    // Ranges 1.4, 1.15, 1.15.
    try std.testing.expectApproxEqAbs(@as(f32, 1.15), r.range.?, 1e-5);
    try std.testing.expectEqual(0, r.zonesOver().?);
}

test "a contrasty roll asks for less development, judged by the frames exposed enough" {
    const gpa = std.testing.allocator;
    // The third is underexposed, and its range low for that.
    const r = (try judge(gpa, &.{ frame(-0.6, -0.8, -2.6), frame(-0.6, -0.75, -2.5), frame(-0.6, -0.62, -1.2), null })).?;
    defer gpa.free(r.each);
    try std.testing.expectEqual(1, r.left);
    try std.testing.expectEqual(2, r.exposed);
    try std.testing.expectEqual(3, r.zonesOver().?);
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try describe(&w, r, &.{ "a", "b", "c", "d" });
    const s = w.buffered();
    try std.testing.expect(std.mem.indexOf(u8, s, "enough exposure.") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "of the 2 frames with enough exposure") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "N−3") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "underexposed: c.") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "1 left out") != null);
}

test "an underexposed roll says nothing of development" {
    const gpa = std.testing.allocator;
    const r = (try judge(gpa, &.{ frame(-0.6, -0.62, -1.4), frame(-0.6, -0.61, -1.0) })).?;
    defer gpa.free(r.each);
    try std.testing.expectEqual(null, r.zonesOver());
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try describe(&w, r, &.{ "a", "b" });
    const s = w.buffered();
    try std.testing.expect(std.mem.indexOf(u8, s, "rate the film slower") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "can't be judged") != null);
    // Not named one by one when all are.
    try std.testing.expect(std.mem.indexOf(u8, s, "underexposed:") == null);
}

test "development is not judged by a few frames of many" {
    const gpa = std.testing.allocator;
    const thin_one = frame(-0.6, -0.62, -1.4);
    const r = (try judge(gpa, &.{ thin_one, thin_one, thin_one, thin_one, thin_one, frame(-0.6, -0.8, -1.2) })).?;
    defer gpa.free(r.each);
    try std.testing.expectEqual(1, r.exposed);
    try std.testing.expectEqual(null, r.zonesOver());
}

test "one frame is judged by its own edge" {
    const gpa = std.testing.allocator;
    const r = (try judge(gpa, &.{frame(-0.6, -0.9, -1.8)})).?;
    defer gpa.free(r.each);
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), r.shadow, 1e-5);
    // 0.9 is 1.7 zones short.
    try std.testing.expectEqual(-2, r.zonesOver().?);
    try std.testing.expectEqual(null, try judge(gpa, &.{ null, null }));
}

test "frames are judged without a recorded exposure, if none has one" {
    const gpa = std.testing.allocator;
    var a = frame(-0.6, -0.8, -2.2).?;
    var b = frame(-0.61, -0.75, -1.9).?;
    a.exposure = null;
    b.exposure = null;
    const r = (try judge(gpa, &.{ a, b })).?;
    defer gpa.free(r.each);
    try std.testing.expectEqual(2, r.frames);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), r.each[0].?.shadow, 1e-5);
    const one = (try judge(gpa, &.{a})).?;
    defer gpa.free(one.each);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), one.shadow, 1e-5);
}
