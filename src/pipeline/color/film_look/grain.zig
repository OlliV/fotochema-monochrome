//! The grain of *Film look*: noise that belongs to a place in the scan rather than to a pixel
//! of a screen or file, so that it is the same wherever the picture is drawn.
//!
//! Each place on a lattice has random numbers of its own, by a hash of where it is, and a
//! pixel gets a weighted mean of the 16 around it. The weights are cubic B-splines, whose
//! blur is round enough for the lattice not to show; a second, coarser lattice is turned
//! against the first. There is nothing to keep or to send to the GPU, and a part of the
//! picture can be drawn on its own.
const std = @import("std");
const simd = @import("../../../core/simd.zig");
const testing = std.testing;

/// The same for every picture. Another one would change those that are edited.
const seed: u32 = 20270101;

/// Of the variance, what the coarse lattice has, and what each color has of its own, in the
/// middle of *Grain style*. The left end is like sand and has one pattern for all colors. At the
/// right end they have more of their own, in wider blotches. What is meant is light in FWG: in
/// sRGB the colors differ more, and the middle is more colorful there than most grain on film.
const coarse_share = 0.10;
const own_share = 0.20;
const own_most = 0.28;
const own_coarse_most = 0.60;
/// How the coarse lattice is turned: 3, 4, 5 makes the numbers exact.
const turn = [2]f32{ 0.8, 0.6 };
/// How wide a B-spline blurs, in steps of the lattice, and a pixel, in pixels.
const spline_width = 0.57735027;
const pixel_width = 0.28867513;

pub const Grain = struct {
    /// How wide the two lattices blur, in pixels of the scan.
    fine: f32,
    coarse: f32,
    /// The place in the scan that stays where it is when the size changes: its middle.
    middle: [2]f32 = .{ 0, 0 },
    /// Of the variance, what each color has of its own, and how much of that is coarse.
    own: f32 = own_share,
    own_coarse: f32 = coarse_share,
    /// How much it is like sand, 0 to 1, for what goes by the light: `Effect.lanes`.
    sand: f32 = 0,

    /// `size` and `style` are the sliders, 0 to 1, and `w` and `h` what the scan measures. In the middle
    /// it is 0.8 and 1.4 pixels for a shorter side of 1200, and half and twice as much at the ends.
    pub fn of(size: f32, style: f32, w: f32, h: f32) Grain {
        const sand = @max(0, 1 - 2 * style);
        const color = @max(0, 2 * style - 1);
        const by = @min(w, h) / 1200 * @exp2(2 * size - 1);
        return .{
            .fine = @max(0.1, 0.80 * by),
            .coarse = @max(0.1, 1.40 * by),
            .middle = .{ w / 2, h / 2 },
            .own = own_share * (1 - sand) + (own_most - own_share) * color,
            .own_coarse = coarse_share + (own_coarse_most - coarse_share) * color,
            .sand = sand,
        };
    }

    /// For red, green and blue, with a mean of 0 and a variance of 1 where `step` is 1. `at_x`
    /// and `at_y` are the middles of pixels, in the scan, and `step` how many pixels of it each
    /// is wide: several grains even out in one. Must match `film_noise` in shaders.metal.
    pub fn lanes(g: *const Grain, at_x: simd.F, at_y: simd.F, step: f32) [3]simd.F {
        const sp = simd.splat;
        const x = at_x - sp(g.middle[0]);
        const y = at_y - sp(g.middle[1]);
        const fine = lattice(x, y, 1 / (g.fine / spline_width), seed);
        const coarse = lattice(sp(turn[0]) * x - sp(turn[1]) * y, sp(turn[1]) * x + sp(turn[0]) * y, 1 / (g.coarse / spline_width), seed +% 1);
        const a = sp(@sqrt(1 - coarse_share) * left(g.fine, step));
        const b = sp(@sqrt(coarse_share) * left(g.coarse, step));
        const shared = sp(@sqrt(1 - g.own)) * (a * fine[0] + b * coarse[0]);
        const own_a = sp(@sqrt(1 - g.own_coarse) * left(g.fine, step));
        const own_b = sp(@sqrt(g.own_coarse) * left(g.coarse, step));
        var out: [3]simd.F = undefined;
        for (&out, fine[1..], coarse[1..]) |*o, f, c| o.* = shared + sp(@sqrt(g.own)) * (own_a * f + own_b * c);
        return out;
    }

    /// The variance of the pattern that the colors share, which is less than 1 in larger pixels.
    pub fn spreadAt(g: *const Grain, step: f32) f32 {
        const a = left(g.fine, step);
        const b = left(g.coarse, step);
        return (1 - coarse_share) * a * a + coarse_share * b * b;
    }

    /// How much is left of grain this wide in pixels of `step`.
    fn left(width: f32, step: f32) f32 {
        const wider = pixel_width * pixel_width * @max(0, step * step - 1);
        return width / @sqrt(width * width + wider);
    }
};

/// Four values that know nothing of each other, each with a variance of 1.
fn lattice(x: simd.F, y: simd.F, per_pixel: f32, salt: u32) [4]simd.F {
    const sp = simd.splat;
    const u = x * sp(per_pixel);
    const v = y * sp(per_pixel);
    const left_edge = @floor(u);
    const top_edge = @floor(v);
    const wx = weights(u - left_edge);
    const wy = weights(v - top_edge);
    const I = @Vector(simd.n, i32);
    const cx: simd.U = @bitCast(@as(I, @intFromFloat(left_edge)));
    const cy: simd.U = @bitCast(@as(I, @intFromFloat(top_edge)));
    var sums: [4]simd.F = @splat(sp(0));
    inline for (0..4) |j| inline for (0..4) |i| {
        const w = wx[i] * wy[j];
        const bits = hash(cx +% whole(i), cy +% whole(j), salt);
        inline for (&sums, 0..) |*sum, k| sum.* += w * @as(simd.F, @floatFromInt((bits >> @splat(8 * k)) & whole(255)));
    };
    // Dividing by the root of the squares makes the variance the same everywhere, on the
    // lattice and between it. The weights add up to 1, which takes the mean away.
    const square = (wx[0] * wx[0] + wx[1] * wx[1] + wx[2] * wx[2] + wx[3] * wx[3]) * (wy[0] * wy[0] + wy[1] * wy[1] + wy[2] * wy[2] + wy[3] * wy[3]);
    const by = sp(1.0 / spread) / @sqrt(square);
    for (&sums) |*sum| sum.* = (sum.* - sp(127.5)) * by;
    return sums;
}
/// The standard deviation of whole numbers from 0 to 255.
const spread = 73.900271;

fn whole(v: u32) simd.U {
    return @splat(v);
}

/// Of the four nearest places on a line, from the one before the last.
fn weights(t: simd.F) [4]simd.F {
    const sp = simd.splat;
    const s = sp(1) - t;
    const sixth = sp(1.0 / 6.0);
    return .{ s * s * s * sixth, (sp(4) + t * t * (sp(3) * t - sp(6))) * sixth, (sp(4) + s * s * (sp(3) * s - sp(6))) * sixth, t * t * t * sixth };
}

fn hash(x: simd.U, y: simd.U, salt: u32) simd.U {
    var h = (x *% whole(0x8da6b343)) ^ (y *% whole(0xd8163841)) ^ whole(salt *% 0xcb1ab31f);
    h = (h ^ (h >> @splat(16))) *% whole(0x85ebca6b);
    h = (h ^ (h >> @splat(13))) *% whole(0xc2b2ae35);
    return h ^ (h >> @splat(16));
}

// ---------------------------------------------------------------- tests

test "grain has a mean of 0 and a variance of 1, mostly shared by the colors, at any size and as the style says" {
    for ([_]f32{ 0, 0.5, 1, 0.5, 0.5 }, [_]f32{ 0.5, 0.5, 0.5, 0, 1 }, [_]f32{ 0.8, 0.8, 0.8, 1, 0.72 }) |size, style, alike| {
        const g: Grain = .of(size, style, 3000, 3000);
        var sum: [3]f64 = @splat(0);
        var squares: [3]f64 = @splat(0);
        var both: f64 = 0;
        const side = 800;
        for (0..side) |y| for (0..side / simd.n) |x| {
            const n = g.lanes(simd.middles(x * simd.n), simd.splat(@as(f32, @floatFromInt(y)) + 0.5), 1);
            for (&sum, &squares, n) |*a, *b, v| {
                a.* += @reduce(.Add, v);
                b.* += @reduce(.Add, v * v);
            }
            both += @reduce(.Add, n[0] * n[2]);
        };
        const count = side * side;
        for (sum, squares) |a, b| {
            try testing.expectApproxEqAbs(0, a / count, 0.03);
            try testing.expectApproxEqAbs(1, b / count, 0.04);
        }
        try testing.expectApproxEqAbs(alike, both / count, 0.04);
    }
}

test "grain is as wide as it says in every direction" {
    const g: Grain = .of(0.5, 0.5, 3600, 3600);
    // How alike two places are that are this far apart, for a blur of `fine` and `coarse`.
    const apart = 4;
    var want: f64 = 0;
    for ([_]f64{ g.fine, g.coarse }, [_]f64{ 1 - coarse_share, coarse_share }) |w, share| want += share * @exp(-apart * apart / (4 * w * w));
    for ([_][2]f32{ .{ 1, 0 }, .{ 0, 1 }, .{ 0.70710678, 0.70710678 }, .{ 0.70710678, -0.70710678 } }) |way| {
        var sum: f64 = 0;
        const side = 800;
        for (0..side) |y| for (0..side / simd.n) |x| {
            const px = simd.middles(x * simd.n);
            const py = simd.splat(@as(f32, @floatFromInt(y)) + 0.5);
            sum += @reduce(.Add, g.lanes(px, py, 1)[1] * g.lanes(px + simd.splat(apart * way[0]), py + simd.splat(apart * way[1]), 1)[1]);
        };
        try testing.expectApproxEqAbs(want, sum / (side * side), 0.04);
    }
}

test "in larger pixels there is as much grain left as if they were averaged" {
    const g: Grain = .of(0.5, 0.5, 2400, 2400);
    const step = 6;
    var averaged: f64 = 0;
    var drawn: f64 = 0;
    const side = 240;
    for (0..side) |y| for (0..side) |x| {
        var sum: f32 = 0;
        for (0..step) |dy| {
            const row: [simd.n]f32 = g.lanes(simd.middles(x * step), simd.splat(@as(f32, @floatFromInt(y * step + dy)) + 0.5), 1)[1];
            for (row[0..step]) |v| sum += v;
        }
        averaged += std.math.pow(f64, sum / (step * step), 2);
        const at = g.lanes(simd.splat((@as(f32, @floatFromInt(x)) + 0.5) * step), simd.splat((@as(f32, @floatFromInt(y)) + 0.5) * step), step)[1][0];
        drawn += at * at;
    };
    const count = side * side;
    try testing.expectApproxEqRel(@sqrt(averaged / count), @sqrt(drawn / count), 0.08);
}

test "a place has the same grain wherever in a row it is asked for" {
    const g: Grain = .of(0.3, 0.5, 4000, 4000);
    const whole_row: [simd.n]f32 = g.lanes(simd.middles(40), simd.splat(7.5), 1)[0];
    const shifted: [simd.n]f32 = g.lanes(simd.middles(43), simd.splat(7.5), 1)[0];
    try testing.expectEqualSlices(f32, whole_row[3..], shifted[0 .. simd.n - 3]);
}

test "grain grows from the middle of the scan" {
    const small: Grain = .of(0.25, 0.5, 3000, 2000);
    const large: Grain = .of(0.75, 0.5, 3000, 2000);
    // The large one is twice as wide, so it has the same at twice the way from the middle.
    for ([_][2]f32{ .{ 0, 0 }, .{ 40, -25 }, .{ -310, 170 } }) |way| {
        const a = small.lanes(simd.splat(1500 + way[0]), simd.splat(1000 + way[1]), 1);
        const b = large.lanes(simd.splat(1500 + 2 * way[0]), simd.splat(1000 + 2 * way[1]), 1);
        for (a, b) |v, w| try testing.expectApproxEqAbs(v[0], w[0], 0.01);
    }
}
