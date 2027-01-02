//! Correction of the lens that took the picture, as opposed to the one that
//! copied the negative. Its image is centred on the film rather than on the
//! scan, and was recorded by the film before it got to the sensor. So the scan
//! is corrected first, then this.
const std = @import("std");
const lcp = @import("lcp.zig");
const geo = @import("../../core/geometry/geometry.zig");
const Text = @import("../../core/text.zig").Text;
const View = @import("../../core/geometry/warp.zig").View;
const Warp = @import("../../core/geometry/warp.zig").Warp;

/// What the camera exposed, which says how large the image circle was.
pub const Format = enum {
    auto,
    half,
    small,
    f645,
    f6x6,
    f6x7,
    f6x9,
    f4x5,
    f8x10,

    pub fn title(f: Format) [:0]const u8 {
        return switch (f) {
            .auto => "Automatic",
            .half => "Half frame",
            .small => "35 mm",
            .f645 => "6×4.5",
            .f6x6 => "6×6",
            .f6x7 => "6×7",
            .f6x9 => "6×9",
            .f4x5 => "4×5 in",
            .f8x10 => "8×10 in",
        };
    }

    /// Long and short side in millimetres.
    pub fn size(f: Format) [2]f32 {
        return switch (f) {
            .auto, .small => .{ 36, 24 },
            .half => .{ 24, 18 },
            .f645 => .{ 56, 41.5 },
            .f6x6 => .{ 56, 56 },
            .f6x7 => .{ 69.5, 56 },
            .f6x9 => .{ 84, 56 },
            .f4x5 => .{ 120, 95 },
            .f8x10 => .{ 245, 194 },
        };
    }

    /// The most common one of this shape.
    fn guess(w: f32, h: f32) Format {
        const ratio = @max(w, h) / @max(1e-6, @min(w, h));
        var best: Format = .small;
        for ([_]Format{ .f645, .f6x6, .f6x7, .f4x5 }) |f| {
            if (off(f, ratio) < off(best, ratio)) best = f;
        }
        return best;
    }
    fn off(f: Format, ratio: f32) f32 {
        return @abs(@log(ratio * f.size()[1] / f.size()[0]));
    }
};

/// Where the exposed frame is on the sensor, in source pixels.
pub const Film = struct {
    center: [2]f32 = .{ 0, 0 },
    /// Along the sides of the sensor. 0 until it has been looked for.
    size: [2]f32 = .{ 0, 0 },
    found: Found = .nothing,

    /// What it was found by.
    pub const Found = enum { nothing, holder, frame };

    pub fn whole(w: f32, h: f32) Film {
        return .{ .center = .{ w / 2, h / 2 }, .size = .{ w, h } };
    }
};

pub const Original = struct {
    enabled: bool = false,
    /// None without a path: most lenses for film have no profile.
    path: Text(1024) = .{},
    name: Text(160) = .{},
    /// Metres; 0 stands for infinity.
    distance: f32 = 0,
    coefficients: lcp.Coefficients = .{},
    format: Format = .auto,
    /// Strength of the profile, 1 = as measured.
    distortion: f32 = 1,
    vignetting: f32 = 1,
    /// By hand, on top of the profile: how far the corners move in, as a part of
    /// their distance from the centre...
    bend: f32 = 0,
    /// ...and by how many stops they get lighter.
    edges: f32 = 0,
    /// From the middle of the film to the middle of the lens, in millimetres on
    /// the film and in the directions of the sensor.
    offset: [2]f32 = .{ 0, 0 },
    film: Film = .{},

    pub fn isPlaced(o: *const Original) bool {
        return o.film.size[0] > 0 and o.film.size[1] > 0;
    }

    fn placed(o: *const Original, w: f32, h: f32) Film {
        return if (o.isPlaced()) o.film else .whole(w, h);
    }

    pub fn actualFormat(o: *const Original) Format {
        if (o.format != .auto) return o.format;
        return if (o.isPlaced()) .guess(o.film.size[0], o.film.size[1]) else .small;
    }

    /// Where the axis of the lens met the film, in source pixels.
    pub fn axis(o: *const Original, w: f32, h: f32) geo.Vec {
        const f = o.placed(w, h);
        const mm = o.actualFormat().size();
        const scale = std.math.hypot(f.size[0], f.size[1]) / std.math.hypot(mm[0], mm[1]);
        return .{ .x = f.center[0] + o.offset[0] * scale, .y = f.center[1] + o.offset[1] * scale };
    }

    /// Distortion, for a picture that `scan` has been undone in.
    pub fn warp(o: *const Original, scan: Warp, w: f32, h: f32) Warp {
        if (!o.enabled) return .{};
        var k = o.coefficients.distortion;
        for (&k) |*v| v.* *= o.distortion;
        k[0] -= o.bend;
        if (std.mem.allEqual(f32, &k, 0)) return .{};
        const f = o.placed(w, h);
        // Its sides where the scan is corrected.
        const x = f.center[0];
        const y = f.center[1];
        return .fitIn(.{
            .x0 = scan.undo(.{ .x = x - f.size[0] / 2, .y = y }).x,
            .y0 = scan.undo(.{ .x = x, .y = y - f.size[1] / 2 }).y,
            .x1 = scan.undo(.{ .x = x + f.size[0] / 2, .y = y }).x,
            .y1 = scan.undo(.{ .x = x, .y = y + f.size[1] / 2 }).y,
        }, scan.undo(o.axis(w, h)), k);
    }

    /// Falloff, for a scan of a negative or of a positive.
    pub fn light(o: *const Original, w: f32, h: f32, negative: bool) Light {
        const strength = if (o.enabled and o.coefficients.has_vignette) o.vignetting else 0;
        const stops = if (o.enabled) std.math.clamp(o.edges, -4, 4) else 0;
        if (strength == 0 and stops == 0) return .{};
        const f = o.placed(w, h);
        const at = o.axis(w, h);
        return .{
            .active = true,
            .axis = .{ at.x, at.y },
            .center = f.center,
            .half = .{ f.size[0] / 2, f.size[1] / 2 },
            .vignette = if (strength == 0) @splat(0) else o.coefficients.vignette,
            .strength = strength,
            .stops = stops,
            .contrast = if (negative) -negative_contrast else positive_contrast,
        };
    }
};

/// How steeply film turns exposure into density. Black and white negatives are
/// normally developed to about this; what is seen in the print is the negative
/// with the paper's contrast, so a lens that loses a stop loses only 0.18 D.
const negative_contrast = 0.6;
const positive_contrast = 1.5;

/// The light the lens lost towards the edges of the film, as it shows in the
/// light that gets through the film.
pub const Light = struct {
    active: bool = false,
    axis: [2]f32 = .{ 0, 0 }, // source pixels
    center: [2]f32 = .{ 0, 0 }, // of the film
    half: [2]f32 = .{ 0, 0 }, // its size
    vignette: [3]f32 = @splat(0),
    strength: f32 = 0,
    stops: f32 = 0,
    contrast: f32 = 1,

    /// One over the squared half diagonal.
    pub fn scale(l: *const Light) f32 {
        return 1 / @max(1, l.half[0] * l.half[0] + l.half[1] * l.half[1]);
    }

    /// Gain on the transmittance.
    pub fn gain(l: *const Light, r2: f32) f32 {
        const a = l.vignette;
        const brightness = @max(0.1, 1 + r2 * (a[0] + r2 * (a[1] + r2 * a[2])));
        const lost = @max(0.05, 1 + (1 / brightness - 1) * l.strength) * @exp2(l.stops * r2);
        return std.math.pow(f32, lost, l.contrast);
    }

    /// The clear border around the frame was not exposed through the lens, so
    /// the gain fades out shortly after the edge.
    pub inline fn part(l: *const Light, outside: f32) f32 {
        return std.math.clamp(1 - outside / (0.03 * (l.half[0] + l.half[1])), 0, 1);
    }
};

test "the taking lens is undone around the middle of the film" {
    const o: Original = .{ .enabled = true, .bend = 0.05, .format = .small, .film = .{ .center = .{ 2200, 1400 }, .size = .{ 3600, 2400 }, .found = .frame } };
    const m = o.warp(.{}, 5000, 3000);
    // Nothing moves in the middle, nor because of the fill outside of it.
    const c = m.apply(.{ .x = 2200, .y = 1400 });
    try std.testing.expectApproxEqAbs(@as(f32, 2200), c.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1400), c.y, 0.01);
    // The frame's corners come from inside the frame, and some border from it.
    const corner = m.apply(.{ .x = 400, .y = 200 });
    try std.testing.expect(corner.x > 400 and corner.y > 200);
    // A shifted lens: 1 mm is 100 pixels.
    var shifted = o;
    shifted.offset = .{ 3, -2 };
    const axis = shifted.axis(5000, 3000);
    try std.testing.expectApproxEqAbs(@as(f32, 2500), axis.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 1200), axis.y, 0.01);
    try std.testing.expect(!(Original{ .enabled = true }).warp(.{}, 5000, 3000).active);
    try std.testing.expect(!(Original{ .bend = 0.1 }).warp(.{}, 5000, 3000).active);
}

test "both lenses are undone in turn" {
    // A point on the scene goes through the taking lens, then the scanning one.
    const w = 5000;
    const h = 3000;
    const scan: Warp = .fit(w, h, .{ 0.5, 0.5 }, .{ 0.02, 0, 0 });
    const there = scan.apply(.{ .x = 2300, .y = 1450 });
    var o: Original = .{ .enabled = true, .coefficients = .{ .distortion = .{ -0.06, 0.01, 0 } }, .film = .{ .center = .{ there.x, there.y }, .size = .{ 3400 * scan.fill, 2300 * scan.fill }, .found = .frame } };
    const film = o.warp(scan, w, h);
    try std.testing.expectApproxEqAbs(@as(f32, 2300), film.center.x, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 1450), film.center.y, 0.1);
    const view: View = .{ .geometry = .init(w, h, 1), .warp = scan, .film = film };
    for ([_]geo.Vec{ .{ .x = 0, .y = 0 }, .{ .x = 900, .y = -1200 }, .{ .x = -1000, .y = 1500 } }) |p| {
        const back = view.toFrame(view.toSource(p));
        try std.testing.expectApproxEqAbs(p.x, back.x, 0.1);
        try std.testing.expectApproxEqAbs(p.y, back.y, 0.1);
        const direct = view.mapping().apply(p);
        try std.testing.expectApproxEqAbs(view.toSource(p).x, direct.x, 0.01);
    }
}

test "a stop lost in the camera is a fraction of one in the scan" {
    const o: Original = .{ .enabled = true, .edges = 1, .film = .{ .center = .{ 50, 50 }, .size = .{ 80, 60 } } };
    const negative = o.light(100, 100, true);
    try std.testing.expectApproxEqAbs(@as(f32, 1), negative.gain(0), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.6598), negative.gain(1), 1e-3); // 0.18 D denser
    try std.testing.expect(o.light(100, 100, false).gain(1) > 1);
    try std.testing.expect(negative.part(-5) == 1 and negative.part(0) == 1 and negative.part(10) == 0);
    try std.testing.expect(!(Original{}).light(100, 100, true).active);
}

test "the format is guessed from the shape" {
    try std.testing.expectEqual(Format.small, Format.guess(3000, 2010));
    try std.testing.expectEqual(Format.f6x6, Format.guess(3000, 2950));
    try std.testing.expectEqual(Format.f6x7, Format.guess(2400, 3000));
    try std.testing.expectEqual(Format.f645, Format.guess(3000, 2230));
    try std.testing.expectEqual(Format.f4x5, Format.guess(3000, 2340));
}
