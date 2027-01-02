//! Lighter or darker edges for the finished picture, like burning them in under
//! an enlarger. Follows the crop and comes after everything but toning, unlike the
//! corrections for uneven light, which are for the scan.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const simd = @import("../../core/simd.zig");

pub const Vignette = struct {
    /// Stops at the corners.
    edges: f32 = 0,
    /// Where half of it is reached, 1 = the corners.
    midpoint: f32 = 0.6,
    /// From an oval as wide as the crop to a circle.
    roundness: f32 = 0,
    /// How gradually it begins, 1 = all the way from the middle to the corners.
    feather: f32 = 0.8,

    /// Whether the picture looks the same with either.
    pub fn sameLook(a: *const Vignette, b: *const Vignette) bool {
        return a.edges == b.edges and (a.edges == 0 or std.meta.eql(a.*, b.*));
    }

    /// For a crop in any unit; positions are then in the same one.
    pub fn over(v: Vignette, crop: geo.Rect) Field {
        if (v.edges == 0) return .{};
        const half: geo.Vec = .{ .x = @max(1e-3, crop.width() / 2), .y = @max(1e-3, crop.height() / 2) };
        const corner = std.math.hypot(half.x, half.y);
        const round = std.math.clamp(v.roundness, 0, 1);
        const x = std.math.lerp(half.x * std.math.sqrt2, corner, round);
        const y = std.math.lerp(half.y * std.math.sqrt2, corner, round);
        // The corners stay at 1 in between as well.
        const k = 1 / std.math.hypot(half.x / x, half.y / y);
        const middle = std.math.clamp(v.midpoint, 0, 1);
        const wide = std.math.clamp(v.feather, 0.02, 1);
        return .{
            .center = crop.center(),
            .scale = .{ .x = k / x, .y = k / y },
            .from = middle - wide / 2,
            .to = middle + wide / 2,
            .stops = std.math.clamp(v.edges, -4, 4),
        };
    }
};

/// Must match `vignette` in shaders.metal.
pub const Field = struct {
    center: geo.Vec = .{ .x = 0, .y = 0 },
    scale: geo.Vec = .{ .x = 0, .y = 0 },
    from: f32 = 0,
    to: f32 = 1,
    stops: f32 = 0,

    /// `v` is a finished tone, `p` a position in the frame.
    pub inline fn apply(f: *const Field, v: f32, p: geo.Vec) f32 {
        if (f.stops == 0) return v;
        const r = std.math.hypot((p.x - f.center.x) * f.scale.x, (p.y - f.center.y) * f.scale.y);
        const t = std.math.clamp((r - f.from) / (f.to - f.from), 0, 1);
        const gain = @exp2(f.stops / 2.2 * t * t * (3 - 2 * t));
        // Burning in darkens white as well. The other way white has to stay
        // below its limit, and black should not turn to fog.
        return if (gain <= 1) v * gain else v * gain / (1 + v * (gain - 1));
    }

    /// `apply` for several pixels, step by step the same.
    pub inline fn applyLanes(f: *const Field, v: simd.F, p: simd.Vec) simd.F {
        if (f.stops == 0) return v;
        const sp = simd.splat;
        const r = simd.hypot((p.x - sp(f.center.x)) * sp(f.scale.x), (p.y - sp(f.center.y)) * sp(f.scale.y));
        const t = simd.clamp((r - sp(f.from)) / sp(f.to - f.from), 0, 1);
        const gain = simd.exp2(sp(f.stops / 2.2) * t * t * (sp(3) - sp(2) * t));
        return @select(f32, gain <= sp(1), v * gain, v * gain / (sp(1) + v * (gain - sp(1))));
    }
};

const expect = std.testing.expect;
const near = std.testing.expectApproxEqAbs;

test "darkens towards the corners of any crop, and not in the middle" {
    for ([_]f32{ 0, 0.4, 1 }) |round| for ([_]geo.Rect{ .{ .x0 = -50, .y0 = 10, .x1 = 250, .y1 = 110 }, .{ .x0 = 0, .y0 = 0, .x1 = 80, .y1 = 200 } }) |crop| {
        const f = (Vignette{ .edges = -2.2, .midpoint = 0.5, .feather = 1, .roundness = round }).over(crop);
        try near(@as(f32, 0.8), f.apply(0.8, crop.center()), 1e-6);
        for ([_]f32{ crop.x0, crop.x1 }) |x| for ([_]f32{ crop.y0, crop.y1 }) |y| try near(@as(f32, 0.4), f.apply(0.8, .{ .x = x, .y = y }), 1e-5);
    };
}

test "an oval follows the crop, a circle does not" {
    const crop: geo.Rect = .{ .x0 = 0, .y0 = 0, .x1 = 300, .y1 = 100 };
    const right: geo.Vec = .{ .x = 300, .y = 50 };
    const top: geo.Vec = .{ .x = 150, .y = 0 };
    const oval = (Vignette{ .edges = -1 }).over(crop);
    try near(oval.apply(1, right), oval.apply(1, top), 1e-5);
    const circle = (Vignette{ .edges = -1, .roundness = 1 }).over(crop);
    try expect(circle.apply(1, right) < circle.apply(1, top));
    try near(circle.apply(1, .{ .x = 190, .y = 50 }), circle.apply(1, .{ .x = 150, .y = 90 }), 1e-5);
}

test "tones keep their order and their limits" {
    for ([_]f32{ -3, 3 }) |edges| {
        const f = (Vignette{ .edges = edges }).over(.{ .x0 = 0, .y0 = 0, .x1 = 10, .y1 = 10 });
        var last: f32 = -1;
        for (0..101) |i| {
            const v = f.apply(@as(f32, @floatFromInt(i)) / 100, .{ .x = 9, .y = 9 });
            try expect(v > last and v >= 0 and v <= 1);
            last = v;
        }
        try expect((last == 1) == (edges > 0) and f.apply(0, .{ .x = 9, .y = 9 }) == 0);
    }
    try std.testing.expectEqual(@as(f32, 0.3), (Vignette{ .midpoint = 0.1 }).over(.centered(4, 4)).apply(0.3, .{ .x = 2, .y = 2 }));
}
