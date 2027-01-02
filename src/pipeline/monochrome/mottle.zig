//! Evens out mottle: small dark flecks all over a picture, as the backing paper
//! leaves on roll film that is old or was kept damp.
//!
//! A fleck changes the density by about a tenth of a stop and leaves the picture
//! and the grain in it, so only that density is taken away. What tells it from
//! the picture is that it is darker than what surrounds it in every direction. A
//! line is not darker than itself further along, and neither is an edge. Film of
//! quite another density than the point itself doesn't count, so flecks right
//! beside an edge are found as well. What counts as such goes by how uneven the
//! calmest parts of the scan are.
//!
//! Works on the scan's light values, before repairs and tone.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const simd = @import("../../core/simd.zig");
const F = simd.F;

pub const Settings = struct {
    /// How much of the mottle to take away, 0 to 1.
    amount: f32 = 0,
};

/// What the pixels depend on.
pub const Use = struct {
    amount: f32 = 0,
    /// Flecks are dark in the picture: clear film in a negative, dense in a positive.
    negative: bool = true,

    pub fn of(s: Settings, negative: bool) Use {
        const amount = std.math.clamp(s.amount, 0, 1);
        return if (amount > 0) .{ .amount = amount, .negative = negative } else .{};
    }
};

/// How far to look around a point, in cells: a few times the size of a fleck.
const reach = 24;
const step = 2;
const directions = 12;
/// Flecks are often so dense that they hide each other at first.
const passes = 4;
/// Blur that takes away most of the grain, in cells.
const soft = 1.3;
/// Film that differs by more than this many times the usual unevenness is
/// something else in the picture.
const range = 5.5;
/// Cells up to this size are worked on with vectors. Larger ones would take a
/// scan of some 17,000 pixels.
const widest = 8;
/// Beyond this, in stops, even the calmest parts are full of detail.
const most = 0.08;

/// The mottle in a scan, in stops, never negative.
pub const Field = struct {
    /// Side of a cell in pixels.
    cell: usize,
    w: usize,
    h: usize,
    data: []f32,
    negative: bool,

    pub fn deinit(f: Field, gpa: std.mem.Allocator) void {
        gpa.free(f.data);
    }

    /// What taking away this much adds to the light where there is mottle, for
    /// each stop of it.
    pub fn stops(f: Field, amount: f32) f32 {
        return if (f.negative) -amount else amount;
    }

    /// Which cell the middle of a pixel comes after, and how far on it is to the next.
    inline fn between(f: Field, x: usize, count: usize) struct { i: usize, t: f32 } {
        const p = (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(f.cell)) - 0.5;
        const q = std.math.clamp(p, 0, @as(f32, @floatFromInt(count - 1)));
        const i: usize = @intFromFloat(q);
        return .{ .i = i, .t = q - @as(f32, @floatFromInt(i)) };
    }
};

/// Large enough to even out grain, small enough for a fleck to take several.
/// About a 2000th of the scan, as the size of a frame of roll film varies little.
fn cellFor(w: usize, h: usize) usize {
    return @max(1, (@max(w, h) + 1000) / 2000);
}

pub fn find(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize, negative: bool) !Field {
    const src_h = pixels.len / src_w;
    const cell = cellFor(src_w, src_h);
    const w = @max(1, src_w / cell);
    const h = @max(1, src_h / cell);
    const total = try gpa.alloc(f32, w * h);
    errdefer gpa.free(total);
    @memset(total, 0);
    const field: Field = .{ .cell = cell, .w = w, .h = h, .data = total, .negative = negative };

    const film = try gpa.alloc(f32, w * h);
    defer gpa.free(film);
    parallel.rows(h, Shrink{ .pixels = pixels, .src_w = src_w, .cell = cell, .w = w, .out = film }, Shrink.run);
    const small = try gpa.alloc(f32, w * h);
    defer gpa.free(small);
    try blur(gpa, film, small, w, soft);
    const uneven = try unevenness(gpa, small, w) orelse return field;
    const limit = range * @min(uneven, most);

    // With a margin all around, so that looking around needs no checks.
    const pw = w + 2 * reach;
    const padded = try gpa.alloc(f32, pw * (h + 2 * reach));
    defer gpa.free(padded);
    for (0..passes) |_| {
        parallel.rows(h + 2 * reach, Pad{ .film = small, .total = total, .w = w, .h = h, .sign = if (negative) 1 else -1, .out = padded }, Pad.run);
        parallel.balanced(h, Look{ .film = padded, .pw = pw, .total = total, .w = w, .limit = limit }, Look.run);
    }
    return field;
}

/// Averages of cells, in stops.
const Shrink = struct {
    pixels: []const f16,
    src_w: usize,
    cell: usize,
    w: usize,
    out: []f32,

    fn run(s: Shrink, y0: usize, y1: usize) void {
        const n: f32 = @floatFromInt(s.cell * s.cell);
        for (y0..y1) |y| {
            const out = s.out[y * s.w ..][0..s.w];
            switch (s.cell) {
                inline 1...widest => |cell| s.sums(cell, y, out),
                else => s.sums(null, y, out),
            }
            var x: usize = 0;
            while (x + simd.n <= s.w) : (x += simd.n) {
                const v: F = out[x..][0..simd.n].*;
                out[x..][0..simd.n].* = simd.log2(@max(simd.splat(1e-4), v / simd.splat(n)));
            }
            for (out[x..]) |*o| o.* = @log2(@max(1e-4, o.* / n));
        }
    }

    inline fn sums(s: Shrink, comptime known: ?usize, y: usize, out: []f32) void {
        const cell = known orelse s.cell;
        @memset(out, 0);
        for (0..cell) |dy| {
            const line = s.pixels[(y * cell + dy) * s.src_w ..][0..s.src_w];
            for (out, 0..) |*o, x| {
                if (known) |k| {
                    const v: @Vector(k, f16) = line[x * k ..][0..k].*;
                    o.* += @reduce(.Add, @as(@Vector(k, f32), @floatCast(v)));
                } else for (line[x * cell ..][0..cell]) |v| {
                    o.* += v;
                }
            }
        }
    }
};

const Pad = struct {
    film: []const f32,
    total: []const f32,
    w: usize,
    h: usize,
    sign: f32,
    out: []f32,

    fn run(p: Pad, y0: usize, y1: usize) void {
        const pw = p.w + 2 * reach;
        for (y0..y1) |y| {
            const from = (std.math.clamp(y, reach, reach + p.h - 1) - reach) * p.w;
            const line = p.out[y * pw ..][0..pw];
            for (line[reach..][0..p.w], p.film[from..][0..p.w], p.total[from..][0..p.w]) |*o, v, t| o.* = p.sign * v - t;
            @memset(line[0..reach], line[reach]);
            @memset(line[reach + p.w ..], line[reach + p.w - 1]);
        }
    }
};

/// Places to look at in each direction, on one side. Directions that follow
/// each other are far apart, as the first ones often settle it.
const ways = blk: {
    var out: [directions][reach / step][2]isize = undefined;
    for (&out, 0..) |*way, k| for (way, 1..) |*o, i| {
        const angle = std.math.pi * @as(f64, k * 5 % directions) / directions;
        o.* = .{ @intFromFloat(@round(@cos(angle) * i * step)), @intFromFloat(@round(@sin(angle) * i * step)) };
    };
    break :blk out;
};

/// Adds to `total` how far each cell stands out.
const Look = struct {
    film: []const f32,
    pw: usize,
    total: []f32,
    w: usize,
    limit: f32,

    fn run(l: Look, y0: usize, y1: usize) void {
        for (y0..y1) |y| {
            const total = l.total[y * l.w ..][0..l.w];
            const row = (y + reach) * l.pw + reach;
            var x: usize = 0;
            while (x + simd.n <= l.w) : (x += simd.n) {
                const old: F = total[x..][0..simd.n].*;
                total[x..][0..simd.n].* = old + l.excess(F, row + x);
            }
            while (x < l.w) : (x += 1) total[x] += l.excess(@Vector(1, f32), row + x)[0];
        }
    }

    /// How much darker the film is than its surroundings, in the direction in
    /// which that is the least.
    inline fn excess(l: Look, comptime V: type, i: usize) V {
        const n = @typeInfo(V).vector.len;
        const here: V = l.film[i..][0..n].*;
        const one: V = @splat(1);
        const zero: V = @splat(0);
        const k: V = @splat(1 / l.limit);
        var least: V = @splat(std.math.inf(f32));
        inline for (ways) |way| {
            // The point itself counts, too, so there is always something.
            var sum = zero;
            var weight = one;
            inline for (way) |o| {
                const by = o[1] * @as(isize, @intCast(l.pw)) + o[0];
                inline for (.{ by, -by }) |d| {
                    const there: V = l.film[@intCast(@as(isize, @intCast(i)) + d)..][0..n].*;
                    const off = here - there;
                    const near = @max(zero, one - off * k * off * k);
                    sum += near * near * off;
                    weight += near * near;
                }
            }
            least = @min(least, sum / weight);
            // Most film has no flecks, which soon shows.
            if (@reduce(.Max, least) <= 0) return zero;
        }
        return @max(zero, least);
    }
};

/// How much the film varies over the size of a fleck where there is little else,
/// in stops. Null if there is no film.
fn unevenness(gpa: std.mem.Allocator, film: []const f32, w: usize) !?f32 {
    const h = film.len / w;
    const wide = try gpa.alloc(f32, film.len);
    defer gpa.free(wide);
    try blur(gpa, film, wide, w, 9);
    const across = w / Blocks.side;
    const all = try gpa.alloc(f32, across * (h / Blocks.side));
    defer gpa.free(all);
    if (all.len == 0) return null;
    parallel.rows(h / Blocks.side, Blocks{ .film = film, .wide = wide, .w = w, .out = all }, Blocks.run);
    // Those without film come last.
    std.mem.sortUnstable(f32, all, {}, std.sort.asc(f32));
    const count = std.mem.indexOfScalar(f32, all, std.math.inf(f32)) orelse all.len;
    if (count == 0) return null;
    const v = all[count / 4];
    return if (v > 1e-4) v else null;
}

/// The standard deviation of each block, or infinity where there is no film.
const Blocks = struct {
    film: []const f32,
    wide: []const f32,
    w: usize,
    out: []f32,

    const side = 32;
    const V = @Vector(side, f32);

    fn run(b: Blocks, y0: usize, y1: usize) void {
        const across = b.w / side;
        for (y0..y1) |by| for (b.out[by * across ..][0..across], 0..) |*o, bx| {
            o.* = b.deviation((by * b.w + bx) * side);
        };
    }

    fn deviation(b: Blocks, at: usize) f32 {
        var level: V = @splat(0);
        var sum: V = @splat(0);
        var squares: V = @splat(0);
        var darkest: V = @splat(std.math.inf(f32));
        for (0..side) |dy| {
            const film: V = b.film[at + dy * b.w ..][0..side].*;
            const v = film - @as(V, b.wide[at + dy * b.w ..][0..side].*);
            level += film;
            sum += v;
            squares += v * v;
            darkest = @min(darkest, film);
        }
        const n = side * side;
        // Neither the holder nor the bare light.
        if (@reduce(.Min, darkest) < -10 or @reduce(.Add, level) / n > -0.15) return std.math.inf(f32);
        const mean = @reduce(.Add, sum) / n;
        return @sqrt(@max(0, @reduce(.Add, squares) / n - mean * mean));
    }
};

/// Gaussian, with the edges repeated.
fn blur(gpa: std.mem.Allocator, in: []const f32, out: []f32, w: usize, comptime sigma: f32) !void {
    const mid = try gpa.alloc(f32, in.len);
    defer gpa.free(mid);
    const h = in.len / w;
    const B = Blur(sigma);
    parallel.rows(h, B{ .in = in, .out = mid, .w = w, .h = h }, B.along);
    parallel.rows(h, B{ .in = mid, .out = out, .w = w, .h = h }, B.across);
}

fn Blur(comptime sigma: f32) type {
    return struct {
        in: []const f32,
        out: []f32,
        w: usize,
        h: usize,

        const r: usize = @ceil(3 * sigma);
        const kernel = blk: {
            var k: [2 * r + 1]f32 = undefined;
            var sum: f32 = 0;
            for (&k, 0..) |*v, i| {
                const d = (@as(f32, i) - r) / sigma;
                v.* = @exp(-d * d / 2);
                sum += v.*;
            }
            for (&k) |*v| v.* /= sum;
            break :blk k;
        };

        fn along(b: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| {
                const line = b.in[y * b.w ..][0..b.w];
                for (b.out[y * b.w ..][0..b.w], 0..) |*o, x| {
                    var sum: f32 = 0;
                    if (x >= r and x + r < b.w) {
                        const near: @Vector(kernel.len, f32) = line[x - r ..][0..kernel.len].*;
                        sum = @reduce(.Add, near * @as(@Vector(kernel.len, f32), kernel));
                    } else for (kernel, 0..) |k, i| {
                        sum += k * line[@min(b.w - 1, (x + i) -| r)];
                    }
                    o.* = sum;
                }
            }
        }
        fn across(b: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| {
                const out = b.out[y * b.w ..][0..b.w];
                @memset(out, 0);
                for (kernel, 0..) |k, i| {
                    const line = b.in[@min(b.h - 1, (y + i) -| r) * b.w ..][0..b.w];
                    for (out, line) |*o, v| o.* += k * v;
                }
            }
        }
    };
}

/// Take away part of the mottle. `in` and `out` may be the same. The gain is
/// worked out for each cell and then interpolated: it hardly changes from one
/// to the next, and pixels are many.
pub fn apply(gpa: std.mem.Allocator, field: Field, amount: f32, in: []const f16, out: []f16, src_w: usize) !void {
    const gain = try gpa.alloc(f32, field.data.len);
    defer gpa.free(gain);
    parallel.rows(field.h, Gain{ .field = field, .by = field.stops(amount), .out = gain }, Gain.run);
    parallel.balanced(in.len / src_w, Apply{ .field = field, .gain = gain, .in = in, .out = out, .src_w = src_w }, Apply.run);
}

const Gain = struct {
    field: Field,
    by: f32,
    out: []f32,

    fn run(g: Gain, y0: usize, y1: usize) void {
        const in = g.field.data[y0 * g.field.w .. y1 * g.field.w];
        const out = g.out[y0 * g.field.w ..][0..in.len];
        var i: usize = 0;
        while (i + simd.n <= in.len) : (i += simd.n) out[i..][0..simd.n].* = simd.exp2(simd.splat(g.by) * @as(F, in[i..][0..simd.n].*));
        for (in[i..], out[i..]) |v, *o| o.* = @exp2(g.by * v);
    }
};

const Apply = struct {
    field: Field,
    gain: []const f32,
    in: []const f16,
    out: []f16,
    src_w: usize,

    fn run(a: Apply, y0: usize, y1: usize) void {
        const f = a.field;
        for (y0..y1) |y| {
            const v = f.between(y, f.h);
            const upper = a.gain[v.i * f.w ..][0..f.w];
            const lower = a.gain[@min(v.i + 1, f.h - 1) * f.w ..][0..f.w];
            const in = a.in[y * a.src_w ..][0..a.src_w];
            const out = a.out[y * a.src_w ..][0..a.src_w];
            switch (f.cell) {
                inline 1...widest => |cell| row(cell, upper, lower, v.t, in, out),
                else => for (0..a.src_w) |x| one(f, upper, lower, v.t, in, out, x),
            }
        }
    }

    /// From the middle of each cell to that of the next all pixels at once.
    inline fn row(comptime cell: usize, upper: []const f32, lower: []const f32, t: f32, in: []const f16, out: []f16) void {
        const V = @Vector(cell, f32);
        const on: V = comptime blk: {
            var o: [cell]f32 = undefined;
            for (&o, 0..) |*x, i| x.* = (@as(f32, i) + if (cell % 2 == 0) 0.5 else 0) / cell;
            break :blk o;
        };
        const half = cell / 2;
        var here = std.math.lerp(upper[0], lower[0], t);
        const first = @min(half, in.len);
        for (in[0..first], out[0..first]) |p, *o| o.* = @floatCast(@as(f32, p) * here);
        for (upper[1..], lower[1..], 0..) |u, l, i| {
            const next = std.math.lerp(u, l, t);
            const x = half + i * cell;
            const p: @Vector(cell, f16) = in[x..][0..cell].*;
            const gain = @mulAdd(V, @splat(next - here), on, @splat(here));
            out[x..][0..cell].* = @as(@Vector(cell, f16), @floatCast(@as(V, @floatCast(p)) * gain));
            here = next;
        }
        const last = @min(in.len, half + (upper.len - 1) * cell);
        for (in[last..], out[last..]) |p, *o| o.* = @floatCast(@as(f32, p) * here);
    }

    fn one(f: Field, upper: []const f32, lower: []const f32, t: f32, in: []const f16, out: []f16, x: usize) void {
        const u = f.between(x, f.w);
        const next = @min(u.i + 1, f.w - 1);
        const gain = std.math.lerp(std.math.lerp(upper[u.i], lower[u.i], t), std.math.lerp(upper[next], lower[next], t), u.t);
        out[x] = @floatCast(@as(f32, in[x]) * gain);
    }
};

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 640;
    const h = 480;

    /// A slope with an edge and a faint dark line across it.
    fn picture(x: usize, y: usize) f32 {
        const line: f32 = if (y >= 300 and y < 306) 0.12 else 0;
        const edge: f32 = if (x >= 400) 1.5 else 0;
        return -4 + 0.0005 * @as(f32, @floatFromInt(x)) + line + edge;
    }
    /// Flecks in rows, one of them right beside the edge.
    fn fleck(x: usize, y: usize) f32 {
        const dx = @as(f32, @floatFromInt(x % 20)) - 10;
        const dy = @as(f32, @floatFromInt(y % 20)) - 10;
        return 0.15 * @exp(-(dx * dx + dy * dy) / 18);
    }
    fn make(gpa: std.mem.Allocator, flecks: f32, sign: f32) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(1);
        for (pixels, 0..) |*p, i| p.* = @floatCast(@exp2(-4 + sign * (4 + picture(i % w, i / w) + flecks * fleck(i % w, i / w)) + 0.02 * random.random().floatNorm(f32)));
        return pixels;
    }
    /// Mean over a square, in stops.
    fn mean(pixels: []const f16, x: usize, y: usize, side: usize) f32 {
        var sum: f32 = 0;
        for (y - side / 2..y + side / 2) |j| for (x - side / 2..x + side / 2) |i| {
            sum += @log2(@as(f32, pixels[j * w + i]));
        };
        return sum / @as(f32, @floatFromInt(side / 2 * 2 * (side / 2 * 2)));
    }
};

test "flecks go, while lines, edges and grain stay" {
    const gpa = std.testing.allocator;
    for ([_]bool{ true, false }) |negative| {
        const sign: f32 = if (negative) 1 else -1;
        const clean = try TestFilm.make(gpa, 0, sign);
        defer gpa.free(clean);
        const pixels = try TestFilm.make(gpa, 1, sign);
        defer gpa.free(pixels);
        const field = try find(gpa, pixels, TestFilm.w, negative);
        defer field.deinit(gpa);
        const out = try gpa.alloc(f16, pixels.len);
        defer gpa.free(out);
        try apply(gpa, field, 1, pixels, out, TestFilm.w);
        for ([_][2]usize{ .{ 110, 110 }, .{ 230, 190 }, .{ 390, 230 }, .{ 550, 150 } }) |p| {
            const was = @abs(TestFilm.mean(pixels, p[0], p[1], 4) - TestFilm.mean(clean, p[0], p[1], 4));
            const left = @abs(TestFilm.mean(out, p[0], p[1], 4) - TestFilm.mean(clean, p[0], p[1], 4));
            try std.testing.expect(was > 0.1 and left < 0.4 * was);
        }
        // Half way between flecks, on the line, and on both sides of the edge.
        for ([_][2]usize{ .{ 120, 303 }, .{ 200, 303 }, .{ 397, 240 }, .{ 403, 240 } }) |p|
            try std.testing.expectApproxEqAbs(TestFilm.mean(clean, p[0], p[1], 4), TestFilm.mean(out, p[0], p[1], 4), 0.03);
        // Neighbouring pixels differ as before.
        var before: f32 = 0;
        var after: f32 = 0;
        for (1..pixels.len) |i| {
            before += @abs(@log2(@as(f32, pixels[i])) - @log2(@as(f32, pixels[i - 1])));
            after += @abs(@log2(@as(f32, out[i])) - @log2(@as(f32, out[i - 1])));
        }
        try std.testing.expectApproxEqRel(before, after, 0.05);
    }
}

test "nothing to go by changes nothing" {
    const gpa = std.testing.allocator;
    // A holder, bare light, and scans smaller than a block.
    for ([_]struct { usize, usize, f16 }{ .{ 200, 100, 0 }, .{ 200, 100, 1 }, .{ 5, 3, 0.1 }, .{ 1, 1, 0.1 } }) |t| {
        const pixels = try gpa.alloc(f16, t[0] * t[1]);
        defer gpa.free(pixels);
        @memset(pixels, t[2]);
        const field = try find(gpa, pixels, t[0], true);
        defer field.deinit(gpa);
        try apply(gpa, field, 1, pixels, pixels, t[0]);
        for (pixels) |p| try std.testing.expectEqual(t[2], p);
    }
    try std.testing.expectEqual(Use{}, Use.of(.{ .amount = -1 }, false));
}

test "the gain lands on the right pixels, whatever the size of a cell" {
    const gpa = std.testing.allocator;
    const w = 101;
    const h = 67;
    var in: [w * h]f16 = undefined;
    @memset(&in, 1);
    var out: [w * h]f16 = undefined;
    for (1..widest + 2) |cell| {
        // Rises evenly to the right and down, and stays level beyond the last cells.
        const field: Field = .{ .cell = cell, .w = w / cell, .h = h / cell, .data = try gpa.alloc(f32, (w / cell) * (h / cell)), .negative = false };
        defer field.deinit(gpa);
        for (field.data, 0..) |*v, i| v.* = @as(f32, @floatFromInt(cell)) * (0.002 * @as(f32, @floatFromInt(i % field.w)) + 0.001 * @as(f32, @floatFromInt(i / field.w)));
        try apply(gpa, field, 0.5, &in, &out, w);
        for (out, 0..) |o, i| {
            const x = field.between(i % w, field.w);
            const y = field.between(i / w, field.h);
            const want = @as(f32, @floatFromInt(cell)) * (0.002 * (@as(f32, @floatFromInt(x.i)) + x.t) + 0.001 * (@as(f32, @floatFromInt(y.i)) + y.t));
            try std.testing.expectApproxEqAbs(@exp2(0.5 * want), @as(f32, o), 0.0012);
        }
    }
}
