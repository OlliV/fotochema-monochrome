//! What *Halation* and *Bloom* add to each place from the light around it: a small copy of
//! the picture, blurred.
//!
//! It is made here for the screen, the scopes and exports alike, from the same small copy, so
//! that they show the same. The GPU only looks it up. Both are so wide and soft that one
//! texel for every 8 pixels of a scan is enough.
const std = @import("std");
const simd = @import("../../../core/simd.zig");
const parallel = @import("../../../core/parallel.zig");
const film_look = @import("film_look.zig");
const Effect = film_look.Effect;
const testing = std.testing;

pub const Glow = struct {
    /// Red, green and blue to be added to light; the fourth is only for the GPU.
    texels: []const [4]f16 = &.{},
    w: usize = 0,
    h: usize = 0,
    /// Pixels of the scan for each texel.
    factor: f32 = 1,

    pub fn deinit(g: *Glow, gpa: std.mem.Allocator) void {
        gpa.free(g.texels);
        g.* = .{};
    }

    /// Of a small copy of the picture, after the look, whose pixels are `factor` of the scan
    /// wide. `light` is changed.
    ///
    /// Halation takes some of the brightest light from each place and spreads it, which
    /// makes a ring around a lamp and leaves even light as it is. Only what is spread is in
    /// here; `Effect.lanes` takes away what a place gives.
    pub fn of(gpa: std.mem.Allocator, e: *const Effect, light: [3][]f32, w: usize, factor: f32) !Glow {
        const n = light[0].len;
        const h = n / w;
        const room = try gpa.alloc(f32, 3 * n);
        defer gpa.free(room);
        const spare = try gpa.alloc(f32, n);
        defer gpa.free(spare);
        const texels = try gpa.alloc([4]f16, n);
        errdefer gpa.free(texels);
        var work: Work = .{ .e = e, .light = light, .given = undefined, .texels = texels, .w = w };
        for (&work.given, 0..) |*o, k| o.* = room[k * n ..][0..n];
        @memset(room, 0);
        if (e.halation > 0) {
            parallel.balanced(h, &work, Work.give);
            const bell: Bell = .of(e.halation_width, factor);
            for (work.given) |plane| bell.blur(plane, spare, w);
        }
        if (e.bloom > 0) {
            // It comes after halation, which has to be in the light for that.
            if (e.halation > 0) parallel.balanced(h, &work, Work.take);
            const bell: Bell = .of(e.bloom_width, factor);
            for (light) |plane| bell.blur(plane, spare, w);
        }
        parallel.balanced(h, &work, Work.add);
        return .{ .texels = texels, .w = w, .h = h, .factor = factor };
    }

    /// Between the texels, as the GPU does it, at a position in pixels of the scan.
    pub fn lanes(g: *const Glow, px: simd.F, py: f32) [3]simd.F {
        const sp = simd.splat;
        const x = simd.clamp(px / sp(g.factor) - sp(0.5), 0, @floatFromInt(g.w - 1));
        const y = std.math.clamp(py / g.factor - 0.5, 0, @as(f32, @floatFromInt(g.h - 1)));
        const x0: simd.U = @intFromFloat(x);
        const y0: usize = @intFromFloat(y);
        const y1 = @min(y0 + 1, g.h - 1);
        const fx = x - @floor(x);
        const fy = sp(y - @floor(y));
        var corners: [4][3]simd.F = undefined;
        inline for (0..simd.n) |i| {
            const left = x0[i];
            const right = @min(left + 1, g.w - 1);
            inline for (&corners, [4]usize{ y0 * g.w + left, y0 * g.w + right, y1 * g.w + left, y1 * g.w + right }) |*c, at| {
                inline for (c, 0..) |*v, k| v[i] = g.texels[at][k];
            }
        }
        var out: [3]simd.F = undefined;
        for (&out, 0..) |*o, k| o.* = simd.lerp(simd.lerp(corners[0][k], corners[1][k], fx), simd.lerp(corners[2][k], corners[3][k], fx), fy);
        return out;
    }
};

const Work = struct {
    e: *const Effect,
    light: [3][]f32,
    given: [3][]f32,
    texels: [][4]f16,
    w: usize,

    fn lightAt(j: *const Work, i: usize) [3]f32 {
        return .{ j.light[0][i], j.light[1][i], j.light[2][i] };
    }

    fn give(j: *const Work, first: usize, last: usize) void {
        for (first * j.w..last * j.w) |i| for (j.given, j.e.given(j.lightAt(i))) |plane, v| {
            plane[i] = v;
        };
    }

    fn take(j: *const Work, first: usize, last: usize) void {
        for (first * j.w..last * j.w) |i| {
            const own = j.e.given(j.lightAt(i));
            for (j.light, j.given, own) |plane, spread, v| plane[i] += spread[i] - v;
        }
    }

    fn add(j: *const Work, first: usize, last: usize) void {
        const most = std.math.floatMax(f16);
        for (first * j.w..last * j.w) |i| {
            j.texels[i] = .{ 0, 0, 0, 0 };
            for (j.texels[i][0..3], j.light, j.given) |*o, light, given| o.* = @floatCast(std.math.clamp(given[i] + film_look.bloom_most * j.e.bloom * light[i], -most, most));
        }
    }
};

/// A Gaussian, across and then down.
const Bell = struct {
    /// Of the middle and of those on one side.
    weights: [most + 1]f32 = @splat(0),
    reach: usize = 0,

    const most = 96;

    /// `width` is in pixels of the scan. Averaging the pixels of a texel and looking up
    /// between texels blur by a quarter of a texel squared together, which is left out here.
    fn of(width: f32, factor: f32) Bell {
        const texels = width / factor;
        const square = texels * texels - 0.25;
        var out: Bell = .{};
        if (square <= 0) {
            out.weights[0] = 1;
            return out;
        }
        out.reach = @min(most, @as(usize, @intFromFloat(@ceil(3.5 * @sqrt(square)))));
        var sum: f32 = 0;
        for (out.weights[0 .. out.reach + 1], 0..) |*v, i| {
            const x: f32 = @floatFromInt(i);
            v.* = @exp(-x * x / (2 * square));
            sum += if (i == 0) v.* else 2 * v.*;
        }
        for (&out.weights) |*v| v.* /= sum;
        return out;
    }

    /// The edges go on as they are.
    fn blur(b: *const Bell, plane: []f32, spare: []f32, w: usize) void {
        if (b.reach == 0) return;
        const Pass = struct {
            b: *const Bell,
            from: []const f32,
            to: []f32,
            w: usize,
            h: usize,

            fn across(j: @This(), first: usize, last: usize) void {
                for (first..last) |y| {
                    const row = j.from[y * j.w ..][0..j.w];
                    for (j.to[y * j.w ..][0..j.w], 0..) |*o, x| {
                        var sum = j.b.weights[0] * row[x];
                        for (j.b.weights[1 .. j.b.reach + 1], 1..) |k, i| sum += k * (row[x -| i] + row[@min(j.w - 1, x + i)]);
                        o.* = sum;
                    }
                }
            }
            fn down(j: @This(), first: usize, last: usize) void {
                for (first..last) |y| {
                    const out = j.to[y * j.w ..][0..j.w];
                    for (out, j.from[y * j.w ..][0..j.w]) |*o, v| o.* = j.b.weights[0] * v;
                    for (j.b.weights[1 .. j.b.reach + 1], 1..) |k, i| {
                        for (out, j.from[(y -| i) * j.w ..][0..j.w], j.from[@min(j.h - 1, y + i) * j.w ..][0..j.w]) |*o, above, below| o.* += k * (above + below);
                    }
                }
            }
        };
        const h = plane.len / w;
        parallel.balanced(h, Pass{ .b = b, .from = plane, .to = spare, .w = w, .h = h }, Pass.across);
        parallel.balanced(h, Pass{ .b = b, .from = spare, .to = plane, .w = w, .h = h }, Pass.down);
    }
};

// ---------------------------------------------------------------- tests

/// A picture of one pixel for each texel, `side` each way, as the effect leaves it.
const Trial = struct {
    planes: [3][]f32,
    side: usize,

    fn init(side: usize, level: f32) !Trial {
        var out: Trial = .{ .planes = undefined, .side = side };
        for (&out.planes) |*p| {
            p.* = try testing.allocator.alloc(f32, side * side);
            @memset(p.*, level);
        }
        return out;
    }
    fn deinit(t: *Trial) void {
        for (t.planes) |p| testing.allocator.free(p);
    }
    fn run(t: *Trial, e: *const Effect) !void {
        var copy: Trial = try .init(t.side, 0);
        defer copy.deinit();
        for (copy.planes, t.planes) |to, from| @memcpy(to, from);
        var glow: Glow = try .of(testing.allocator, e, copy.planes, t.side, 1);
        defer glow.deinit(testing.allocator);
        for (0..t.side) |y| for (0..t.side) |x| {
            const i = y * t.side + x;
            const px = simd.splat(@as(f32, @floatFromInt(x)) + 0.5);
            var light: [3]simd.F = undefined;
            for (&light, t.planes) |*v, p| v.* = simd.splat(p[i]);
            for (t.planes, e.lanes(light, &.{ .glow = glow.lanes(px, @as(f32, @floatFromInt(y)) + 0.5) })) |p, v| p[i] = v[0];
        };
    }
    fn total(t: *const Trial, k: usize) f64 {
        var sum: f64 = 0;
        for (t.planes[k]) |v| sum += v;
        return sum;
    }
};

test "halation leaves even light alone, and only moves the light of a lamp" {
    const e: Effect = .{ .halation = 1, .halation_width = 4, .bloom_width = 4 };
    for ([_]f32{ 0, 0.18, 1, 6 }) |level| {
        var even: Trial = try .init(40, level);
        defer even.deinit();
        try even.run(&e);
        for (even.planes) |p| for (p) |v| try testing.expectApproxEqAbs(level, v, 1e-3 * level);
    }
    var lamp: Trial = try .init(81, 0);
    defer lamp.deinit();
    const middle = 40 * 81 + 40;
    for (lamp.planes) |p| for (38..43) |y| @memset(p[y * 81 + 38 ..][0..5], 1);
    try lamp.run(&e);
    for (0..3) |k| try testing.expectApproxEqRel(25, lamp.total(k), 2e-3);
    // The ring is red, with a little less blue than there was, and comes from the lamp.
    const beside = middle + 7;
    try testing.expect(lamp.planes[0][beside] > 1.5 * lamp.planes[1][beside] and lamp.planes[1][beside] > 0);
    try testing.expect(lamp.planes[2][beside] < 0);
    try testing.expect(lamp.planes[0][middle] < 1 and lamp.planes[2][middle] > 1);
}

test "halation is hardly there in the midtones" {
    // A step of grey as high as the lamp would make far more of it.
    var change: [2]f32 = undefined;
    for (&change, [_]f32{ 0.18, 1 }) |*o, level| {
        var t: Trial = try .init(41, 0);
        defer t.deinit();
        for (t.planes) |p| @memset(p[0 .. 20 * 41], level);
        try t.run(&.{ .halation = 1, .halation_width = 4, .bloom_width = 4 });
        o.* = t.planes[0][21 * 41 + 20] / level;
    }
    try testing.expectApproxEqRel(0.18 * 0.18, change[0] / change[1], 0.02);
}

test "bloom adds a twentieth of the light, as wide as it says" {
    const width = 5;
    var t: Trial = try .init(101, 0);
    defer t.deinit();
    const middle = 50 * 101 + 50;
    for (t.planes) |p| p[middle] = 1;
    try t.run(&.{ .bloom = 0.6, .bloom_width = width, .halation_width = 1 });
    for (0..3) |k| try testing.expectApproxEqRel(1 + 0.05 * 0.6, t.total(k), 2e-4);
    // The variance across of what was added, with that of the lookup left out.
    var sum: f64 = 0;
    var square: f64 = 0;
    for (t.planes[0], 0..) |v, i| {
        const x = @as(f64, @floatFromInt(i % 101)) - 50;
        const added: f64 = if (i == middle) v - 1 else v;
        sum += added;
        square += added * x * x;
    }
    try testing.expectApproxEqRel(@sqrt(width * width - 0.25), @sqrt(square / sum), 0.01);
}
