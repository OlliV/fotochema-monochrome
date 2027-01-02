//! Keeping masks to some colors, as with the qualifier of DaVinci Resolve.
//!
//! Colors are told apart by hue and saturation in Oklab, in the light before
//! grading, so that a mask stays on the same things whatever is done to the
//! picture afterwards. How light something is makes no difference; that is for
//! `masks.Tones`.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const parallel = @import("../../core/parallel.zig");
const detail = @import("../detail/detail.zig");
const color = @import("../color/color.zig");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");
const Finish = @import("../color/finish.zig").Finish;
const Vec = geo.Vec;

/// A color without its lightness: Oklab's a and b as shares of its l.
pub const Tint = [2]f32;

/// In degrees, 0 to 360.
pub fn hueOf(t: Tint) f32 {
    return @mod(std.math.radiansToDegrees(std.math.atan2(t[1], t[0])), 360);
}

/// 0 for grey to 1 for the strongest there are. By the root, as most colors in
/// pictures are weak.
pub fn saturationOf(t: Tint) f32 {
    return @min(1, @sqrt(@sqrt(t[0] * t[0] + t[1] * t[1]) / strongest));
}
const strongest = 0.5;
/// Hues of anything weaker mean nothing.
const nearly_grey = 0.1;

/// The way round from one hue to another, -180 to 180.
fn turn(from: f32, to: f32) f32 {
    return @mod(to - from + 180, 360) - 180;
}

pub const Limit = struct {
    on: bool = false,
    /// The middle of the hues with the full effect, in degrees.
    hue: f32 = 0,
    /// How many degrees of them there are. 360 is without a limit.
    width: f32 = 360,
    /// How many degrees further it takes to fade.
    hue_soft: f32 = 15,
    /// Full effect from this saturation
    from: f32 = 0,
    /// to this one. 0 and 1 are without a limit.
    to: f32 = 1,
    soft: f32 = 0.1,

    /// How much there is of a hue, without its saturation.
    pub fn coverHue(l: Limit, hue: f32) f32 {
        if (l.width >= 360) return 1;
        return smooth((l.width / 2 - @abs(turn(l.hue, hue))) / @max(l.hue_soft, 0.5) + 1);
    }
    pub fn coverSaturation(l: Limit, s: f32) f32 {
        const soft = @max(l.soft, 0.005);
        var v: f32 = 1;
        if (l.from > 0) v = smooth((s - l.from) / soft + 1);
        if (l.to < 1) v *= smooth((l.to - s) / soft + 1);
        return v;
    }
    pub fn cover(l: Limit, t: Tint) f32 {
        const s = saturationOf(t);
        const v = l.coverSaturation(s);
        if (v == 0 or l.width >= 360) return v;
        return v * smooth(s / nearly_grey) * l.coverHue(hueOf(t));
    }

    /// The colors like those that were picked, which are put in another order.
    /// The few that stand out are left out. How it fades stays.
    pub fn around(l: Limit, picked: []Tint) Limit {
        var out = l;
        out.on = true;
        if (picked.len == 0) return out;
        std.mem.sort(Tint, picked, {}, weaker);
        const weak = saturationOf(picked[low(picked.len)]);
        const strong = saturationOf(picked[picked.len - 1 - low(picked.len)]);
        out.to = if (strong > 1 - 2 * near) 1 else strong + near;
        const clear = for (picked, 0..) |t, i| {
            if (saturationOf(t) > nearly_grey) break picked[i..];
        } else picked[picked.len..];
        if (2 * clear.len < picked.len) {
            // Something grey.
            out.width = 360;
            out.from = 0;
            return out;
        }
        // Not down to grey, where every hue is close to every other.
        out.from = @max(weak - near, @min(weak, nearly_grey));
        var sum: Tint = .{ 0, 0 };
        for (clear) |t| {
            const size = @sqrt(t[0] * t[0] + t[1] * t[1]);
            for (&sum, t) |*v, x| v.* += x / size;
        }
        const middle = hueOf(sum);
        std.mem.sort(Tint, clear, middle, before);
        const first = turn(middle, hueOf(clear[low(clear.len)]));
        const last = turn(middle, hueOf(clear[clear.len - 1 - low(clear.len)]));
        out.hue = @mod(middle + (first + last) / 2, 360);
        out.width = @min(360, last - first + 2 * near_hue);
        return out;
    }
    const near = 0.15;
    const near_hue = 20;

    fn low(n: usize) usize {
        return n / 20;
    }
    fn weaker(_: void, a: Tint, b: Tint) bool {
        return a[0] * a[0] + a[1] * a[1] < b[0] * b[0] + b[1] * b[1];
    }
    fn before(middle: f32, a: Tint, b: Tint) bool {
        return turn(middle, hueOf(a)) < turn(middle, hueOf(b));
    }
};

/// The colors of the picture without grain and fine detail, but with their
/// contours, as `detail.Guide` has the tones.
pub const Guide = struct {
    data: [2][]f32 = .{ &.{}, &.{} },
    w: usize = 0,
    h: usize = 0,
    /// Source pixels per sample.
    factor: f32 = 1,

    /// From the scan in the colors of the camera, `w` wide, with an average of
    /// `step` by `step` pixels for each sample. Each pixel is `size` of the source.
    pub fn of(gpa: std.mem.Allocator, f: *const Finish, comptime T: type, planes: [3][]const T, w: usize, step: usize, size: f32) !Guide {
        const h = planes[0].len / w;
        var g: Guide = .{ .w = @max(1, w / step), .h = @max(1, h / step), .factor = size * @as(f32, @floatFromInt(step)) };
        errdefer g.deinit(gpa);
        for (&g.data) |*plane| plane.* = try gpa.alloc(f32, g.w * g.h);
        const Work = struct {
            f: *const Finish,
            planes: [3][]const T,
            w: usize,
            h: usize,
            step: usize,
            g: *const Guide,
            fn rows(j: @This(), y0: usize, y1: usize) void {
                for (y0..y1) |y| for (0..j.g.w) |x| {
                    var sum: [3]f32 = @splat(0);
                    for (0..j.step) |dy| {
                        const row = @min(y * j.step + dy, j.h - 1) * j.w;
                        for (0..j.step) |dx| {
                            const i = row + @min(x * j.step + dx, j.w - 1);
                            for (&sum, j.planes) |*s, plane| s.* += plane[i];
                        }
                    }
                    for (&sum) |*s| s.* /= @floatFromInt(j.step * j.step);
                    const t = tintOf(j.f.ungraded(sum));
                    for (j.g.data, t) |plane, v| plane[y * j.g.w + x] = v;
                };
            }
        };
        parallel.balanced(g.h, Work{ .f = f, .planes = planes, .w = w, .h = h, .step = step, .g = &g }, Work.rows);
        for (g.data) |plane| try detail.evenOut(gpa, plane, g.w, g.h, detail_size);
        return g;
    }

    pub fn deinit(g: *Guide, gpa: std.mem.Allocator) void {
        for (g.data) |plane| gpa.free(plane);
        g.* = .{};
    }

    pub fn isEmpty(g: *const Guide) bool {
        return g.w == 0;
    }

    /// The nearest sample to a position in source pixels.
    pub fn at(g: *const Guide, p: Vec) Tint {
        const x: usize = @intFromFloat(std.math.clamp(p.x / g.factor, 0, @as(f32, @floatFromInt(g.w - 1))));
        const y: usize = @intFromFloat(std.math.clamp(p.y / g.factor, 0, @as(f32, @floatFromInt(g.h - 1))));
        return .{ g.data[0][y * g.w + x], g.data[1][y * g.w + x] };
    }
};

/// Differences in color below the root of this count as grain.
const detail_size = 0.0002;

/// The lightness, in Oklab, at which colors count half as much.
const half_dark = 0.15;

/// Of linear light in FWG. In the deepest shadows, where noise has the strongest
/// colors, they count for less.
fn tintOf(wide: [3]f32) Tint {
    var roots = matrices.times(fwg.to_cones, wide);
    for (&roots) |*v| v.* = std.math.cbrt(v.*);
    const lab = matrices.times(fwg.oklab_of_roots, roots);
    const l = @max(lab[0], 0);
    const by = l / (l * l + half_dark * half_dark);
    return .{ @floatCast(lab[1] * by), @floatCast(lab[2] * by) };
}

/// Finished tones of a color, to show it in a control.
pub fn sample(hue: f32, saturation: f32) [3]f32 {
    const l = 0.72;
    const size = l * strongest * saturation * saturation;
    const angle = std.math.degreesToRadians(hue);
    var out = fwg.Compressor.to_srgb.apply(matrices.times(comptime fwg.outOf(color_spaces.srgb), fwg.fromOklab(l, size * @cos(angle), size * @sin(angle))));
    for (&out) |*v| v.* = srgb.toTone(std.math.clamp(v.*, 0, 1));
    return out;
}

fn smooth(t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    return x * x * (3 - 2 * x);
}

const testing = std.testing;

fn tint(hue: f32, saturation: f32) Tint {
    const size = strongest * saturation * saturation;
    const angle = std.math.degreesToRadians(hue);
    return .{ size * @cos(angle), size * @sin(angle) };
}

test "a limit to colors goes round through red, and leaves out greys" {
    const l: Limit = .{ .on = true, .hue = 5, .width = 40, .hue_soft = 10, .from = 0.3 };
    for ([_][2]f32{ .{ 5, 1 }, .{ 24, 1 }, .{ 346, 1 }, .{ 340, 0.5 }, .{ 30, 0.5 }, .{ 330, 0 }, .{ 180, 0 } }) |v| try testing.expectApproxEqAbs(v[1], l.cover(tint(v[0], 0.6)), 1e-3);
    try testing.expectApproxEqAbs(0.5, l.cover(tint(5, 0.25)), 1e-3);
    try testing.expectEqual(0, l.cover(tint(5, 0.1)));
    // A hue without strength is none, even without a limit to saturation.
    try testing.expectEqual(0, (Limit{ .on = true, .width = 40 }).cover(.{ 0, 0 }));
    try testing.expectEqual(1, (Limit{ .on = true }).cover(.{ 0, 0 }));
    try testing.expectEqual(1, (Limit{ .on = true, .to = 0.2 }).cover(.{ 0, 0 }));
}

test "picking takes the colors that are there" {
    var one = [_]Tint{tint(250, 0.5)};
    const l = (Limit{ .hue_soft = 7 }).around(&one);
    try testing.expectApproxEqAbs(250, l.hue, 0.01);
    try testing.expectApproxEqAbs(40, l.width, 0.01);
    try testing.expectApproxEqAbs(0.35, l.from, 1e-3);
    try testing.expectApproxEqAbs(0.65, l.to, 1e-3);
    try testing.expectEqual(7, l.hue_soft);
    // An area on both sides of 0, with one color that doesn't belong.
    var many: [41]Tint = undefined;
    for (many[0..40], 0..) |*t, i| t.* = tint(@as(f32, @floatFromInt(i)) - 20, 0.5);
    many[40] = tint(180, 0.5);
    const wide = (Limit{}).around(&many);
    try testing.expect(@abs(turn(0, wide.hue)) < 3);
    try testing.expect(wide.width > 70 and wide.width < 90);
    // Something grey has no hue.
    var grey = [_]Tint{tint(77, 0.05)};
    const none = (Limit{}).around(&grey);
    try testing.expectEqual(360, none.width);
    try testing.expectEqual(0, none.from);
    try testing.expect(none.cover(tint(200, 0.5)) == 0);
}

test "a color stays the same in any light" {
    const wide = fwg.fromOklab(0.7, 0.08, -0.05);
    const bright = tintOf(wide);
    const dark = tintOf(.{ wide[0] / 4, wide[1] / 4, wide[2] / 4 });
    try testing.expect(@abs(turn(hueOf(bright), hueOf(dark))) < 0.1);
    try testing.expectApproxEqAbs(saturationOf(bright), saturationOf(dark), 0.02);
    for (tintOf(@splat(0.3))) |v| try testing.expectApproxEqAbs(0, v, 1e-5);
}
