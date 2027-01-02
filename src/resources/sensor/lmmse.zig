//! The colors a photosite didn't measure, by LMMSE: L. Zhang and X. Wu, "Color
//! demosaicking via directional linear minimum mean square-error estimation",
//! IEEE Trans. on Image Processing 14, 2005. Green minus red or blue is smooth
//! where either alone isn't, so that difference is what is estimated, along the
//! row and along the column, and the two are joined by how sure each is. That
//! follows edges, and is not misled by noise.
//!
//! After the version in RawTherapee, as found in librtprocess 0.12:
//! Copyright (c) 2004-2010 Gabor Horvath, adapted by Jacques Desmis and Ingo
//! Weyrich, GNU General Public License version 3 or later. Here it works in
//! tiles, each with enough around it that it makes no difference where they
//! meet, goes on past the borders as in a mirror, and doesn't cut off light
//! above white.
const std = @import("std");
const simd = @import("../../core/simd.zig");
const F = simd.F;
const n = simd.n;

/// How far a pixel can be influenced from. Even, to stay on the same colors.
const halo = 14;
const tile_w = 256;
/// Rows are handed out in halves of a tile, as `parallel.balanced` gives two at least.
pub const unit = 80;
const tile_h = 2 * unit;
/// With room to read and write whole lanes past the end.
const stride = tile_w + 2 * halo + 4 * n;
const rows = tile_h + 2 * halo;
const Plane = [rows * stride]f32;

const Room = struct {
    /// The photosites as they are, for the eye: about as light as they look.
    z: Plane,
    /// Green minus the other color, by what is beside and by what is above and below.
    across: Plane,
    down: Plane,
    /// The same without the finest detail.
    smooth_across: Plane,
    smooth_down: Plane,
    rgb: [3]Plane,
    /// Red and blue minus green, without what stands out.
    median: [2]Plane,
};

/// How many units there are to hand out for a picture.
pub fn units(height: usize) usize {
    return (height + unit - 1) / unit;
}

/// Does these units. `from` has the photosites, with `width` and `height`, `value(x, y)`,
/// in white balance and with white around 1, and `color(x, y)`: 0 to 2. It is given
/// each row in pieces with `put(x, y, rgb)`, where the color a photosite did
/// measure is only nearly what it was. Fails without memory for one tile.
pub fn run(from: anytype, first: usize, last: usize) error{OutOfMemory}!void {
    const room = try std.heap.page_allocator.create(Room);
    defer std.heap.page_allocator.destroy(room);
    var y = first * unit;
    const end = @min(from.height(), last * unit);
    while (y < end) : (y += tile_h) {
        var x: usize = 0;
        while (x < from.width()) : (x += tile_w)
            tile(from, room, x, y, @min(tile_w, from.width() - x), @min(tile_h, end - y));
    }
}

inline fn at(p: *const Plane, i: usize) F {
    return p[i..][0..n].*;
}
inline fn set(p: *Plane, i: usize, v: F) void {
    p[i..][0..n].* = v;
}
/// Every second one, for lanes that are all red or blue.
inline fn second(p: *const Plane, i: usize) F {
    const both: @Vector(2 * n, f32) = p[i..][0 .. 2 * n].*;
    return @shuffle(f32, both, undefined, blk: {
        var pick: [n]i32 = undefined;
        for (&pick, 0..) |*k, lane| k.* = 2 * lane;
        break :blk pick;
    });
}

inline fn toEye(x: F) F {
    return @select(f32, x <= simd.splat(0.001867), x * simd.splat(17), simd.splat(1.044445) * simd.exp2(simd.log2(@max(x, simd.splat(1e-6))) * simd.splat(1.0 / 2.4)) - simd.splat(0.044445));
}
inline fn toLight(x: F) F {
    return @select(f32, x <= simd.splat(0.031746), x * simd.splat(1.0 / 17.0), simd.exp2(simd.log2(@max((x + simd.splat(0.044445)) * simd.splat(1.0 / 1.044445), simd.splat(1e-6))) * simd.splat(2.4)));
}

/// As in a mirror, however small the picture is.
fn mirrored(p: isize, size: usize) usize {
    if (size == 1) return 0;
    const last: isize = @intCast(size - 1);
    const q = @mod(p, 2 * last);
    return @intCast(if (q > last) 2 * last - q else q);
}

inline fn median3(a: F, b: F, c: F) F {
    return @max(@min(a, b), @min(@max(a, b), c));
}

/// The middle one, by Paeth's network.
inline fn median9(from: [9]F) F {
    var p = from;
    inline for (.{ .{ 1, 2 }, .{ 4, 5 }, .{ 7, 8 }, .{ 0, 1 }, .{ 3, 4 }, .{ 6, 7 }, .{ 1, 2 }, .{ 4, 5 }, .{ 7, 8 }, .{ 0, 3 }, .{ 5, 8 }, .{ 4, 7 }, .{ 3, 6 }, .{ 1, 4 }, .{ 2, 5 }, .{ 4, 7 }, .{ 4, 2 }, .{ 6, 4 }, .{ 4, 2 } }) |pair| {
        const low = @min(p[pair[0]], p[pair[1]]);
        p[pair[1]] = @max(p[pair[0]], p[pair[1]]);
        p[pair[0]] = low;
    }
    return p[4];
}

const Estimate = struct { value: F, doubt: F };

/// Between the difference as it is and the smooth one, by how much either varies here.
inline fn estimate(raw: *const Plane, smooth: *const Plane, i: usize, comptime step: usize) Estimate {
    var s: [9]F = undefined;
    var mean: F = @splat(0);
    inline for (&s, 0..) |*v, k| {
        v.* = second(smooth, i + k * step - 4 * step);
        mean += v.*;
    }
    mean /= simd.splat(9);
    var signal: F = @splat(1e-7);
    var noise: F = @splat(1e-7);
    inline for (s, 0..) |v, k| {
        const a = v - mean;
        const b = v - second(raw, i + k * step - 4 * step);
        signal += a * a;
        noise += b * b;
    }
    const sum = signal + noise;
    return .{ .value = (second(raw, i) * signal + s[4] * noise) / sum, .doubt = signal * noise / sum };
}

fn tile(from: anytype, room: *Room, x0: usize, y0: usize, tw: usize, th: usize) void {
    const w = tw + 2 * halo;
    const h = th + 2 * halo;
    const z = &room.z;
    const even: simd.B = comptime blk: {
        var b: [n]bool = undefined;
        for (&b, 0..) |*v, i| v.* = i % 2 == 0;
        break :blk b;
    };
    const Color = struct {
        source: @TypeOf(from),
        fn of(s: @This(), x: usize, y: usize) usize {
            return s.source.color(x & 1, y & 1);
        }
        /// Where red or blue starts in a row: 0 or 1.
        fn start(s: @This(), y: usize) usize {
            return @intFromBool(s.of(0, y) == 1);
        }
    };
    // Tiles and what is around them start on even rows and columns.
    const color: Color = .{ .source = from };

    for (0..h) |y| {
        const sy = mirrored(@as(isize, @intCast(y0 + y)) - halo, from.height());
        const line = z[y * stride ..][0..stride];
        const inside = x0 >= halo and x0 - halo + w <= from.width();
        if (inside) {
            for (line[0..w], x0 - halo..) |*o, sx| o.* = @max(0, from.value(sx, sy));
        } else for (line[0..w], 0..) |*o, x| {
            o.* = @max(0, from.value(mirrored(@as(isize, @intCast(x0 + x)) - halo, from.width()), sy));
        }
        @memset(line[w..], 0);
        var x: usize = 0;
        while (x < w) : (x += n) line[x..][0..n].* = toEye(line[x..][0..n].*);
    }

    // Green minus red or blue, at all of them.
    const quarter = simd.splat(0.25);
    const half = simd.splat(0.5);
    for (2..h - 2) |y| {
        // `x` is even, and lanes start there.
        const other = if (color.start(y) == 0) even else !even;
        var x: usize = 2;
        while (x < w - 2) : (x += n) {
            const i = y * stride + x;
            const o = at(z, i);
            const around = simd.splat(0.0625) * (at(z, i - stride - 1) + at(z, i - stride + 1) + at(z, i + stride - 1) + at(z, i + stride + 1)) + quarter * o;
            inline for (.{ &room.across, &room.down }, .{ 1, stride }) |out, step| {
                const before = at(z, i - step);
                const after = at(z, i + step);
                const plain = half * (before + o + after) - quarter * (at(z, i - 2 * step) + at(z, i + 2 * step));
                const safe = @max(plain, simd.splat(0));
                // Much lighter than what is around it: no gradient to go by.
                const alone = o > simd.splat(1.75) * (around + half * plain);
                const green = @select(f32, alone, median3(plain, before, after), safe) - o;
                set(out, i, @select(f32, other, green, o - safe));
            }
        }
    }

    const weights = comptime blk: {
        var k: [5]f32 = undefined;
        var sum: f32 = 0;
        for (&k, 0..) |*v, i| {
            v.* = @exp(-@as(f32, i * i) / 8.0);
            sum += if (i == 0) v.* else 2 * v.*;
        }
        for (&k) |*v| v.* /= sum;
        break :blk k;
    };
    inline for (.{ &room.across, &room.down }, .{ &room.smooth_across, &room.smooth_down }, .{ 1, stride }, .{ 2, 6 }, .{ 6, 2 }) |in, out, step, top, side| {
        for (top..h - top) |y| {
            var x: usize = side;
            while (x < w - side) : (x += n) {
                const i = y * stride + x;
                var sum = simd.splat(weights[0]) * at(in, i);
                inline for (1..5) |k| sum += simd.splat(weights[k]) * (at(in, i - k * step) + at(in, i + k * step));
                set(out, i, sum);
            }
        }
    }

    // What was measured, and green at red and blue.
    const green = &room.rgb[1];
    for (0..h) |y| {
        const line = z[y * stride ..][0..stride];
        for (0..2) |phase| @memcpy(room.rgb[color.of(phase, y)][y * stride ..][0..stride], line);
        // Of these only every second one counts; green gets the others now.
        if (y < 10 or y >= h - 10) continue;
        var x: usize = 10 + color.start(y);
        while (x < w - 10) : (x += 2 * n) {
            const i = y * stride + x;
            const a = estimate(&room.across, &room.smooth_across, i, 1);
            const b = estimate(&room.down, &room.smooth_down, i, stride);
            const value: [n]f32 = (a.value * b.doubt + b.value * a.doubt) / (a.doubt + b.doubt) + second(z, i);
            for (value, 0..) |v, k| green[i + 2 * k] = v;
        }
    }

    // Red and blue beside or above green, then where the other of them is.
    for (11..h - 11) |y| {
        const start = color.start(y);
        const beside = &room.rgb[color.of(start, y)];
        const above = &room.rgb[2 - color.of(start, y)];
        var x: usize = 10 + (1 - start);
        while (x < w - 10) : (x += 2) {
            const i = y * stride + x;
            beside[i] = green[i] + 0.5 * (beside[i - 1] - green[i - 1] + beside[i + 1] - green[i + 1]);
            above[i] = green[i] + 0.5 * (above[i - stride] - green[i - stride] + above[i + stride] - green[i + stride]);
        }
    }
    for (12..h - 12) |y| {
        const start = color.start(y);
        const missing = &room.rgb[2 - color.of(start, y)];
        var x: usize = 12 + start;
        while (x < w - 12) : (x += 2) {
            const i = y * stride + x;
            missing[i] = green[i] + 0.25 * (missing[i - stride] - green[i - stride] + missing[i - 1] - green[i - 1] + missing[i + 1] - green[i + 1] + missing[i + stride] - green[i + stride]);
        }
    }

    for ([2]usize{ 0, 2 }, &room.median) |channel, *out| {
        const from_plane = &room.rgb[channel];
        for (halo..h - halo) |y| {
            var x: usize = halo;
            while (x < w - halo) : (x += n) {
                const i = y * stride + x;
                var p: [9]F = undefined;
                inline for (&p, 0..) |*v, k| {
                    const near = i + (k / 3) * stride + k % 3 - stride - 1;
                    v.* = at(from_plane, near) - at(green, near);
                }
                set(out, i, median9(p));
            }
        }
    }
    for (halo..h - halo) |y| {
        const other = if (color.start(y) == 0) even else !even;
        const own = color.of(color.start(y), y);
        const own_median = &room.median[own / 2];
        var x: usize = halo;
        while (x < w - halo) : (x += n) {
            const i = y * stride + x;
            const g = at(green, i);
            var out: [3]F = undefined;
            out[own] = @select(f32, other, at(z, i), g + at(own_median, i));
            out[2 - own] = g + at(&room.median[1 - own / 2], i);
            // Green again, half by what was measured there, less the usual difference.
            out[1] = @select(f32, other, half * (at(z, i) - at(own_median, i) + g), g);
            var light: [3][n]f32 = undefined;
            for (&light, out) |*to, v| to.* = toLight(@max(v, simd.splat(0)));
            const count = @min(n, w - halo - x);
            var k: usize = 0;
            while (k < count) : (k += 1) from.put(x0 + x - halo + k, y0 + y - halo, .{ light[0][k], light[1][k], light[2][k] });
        }
    }
}

// ---------------------------------------------------------------- tests

const Scene = struct {
    w: usize,
    h: usize,
    out: [][3]f32,
    /// Ones that aren't equally strong in the picture.
    tint: [3]f32 = .{ 1, 1, 1 },

    fn truth(s: Scene, x: usize, y: usize) [3]f32 {
        // Slanted edges, from dark to above white, over a slope.
        const at_x: f32 = @floatFromInt(x);
        const at_y: f32 = @floatFromInt(y);
        const wave = @sin(at_x * 0.55 + at_y * 0.3);
        const v = 0.55 + 0.5 * std.math.clamp(wave * 2, -1, 1) + 0.0002 * at_x;
        return .{ v * s.tint[0], v * s.tint[1], v * s.tint[2] };
    }
    fn width(s: Scene) usize {
        return s.w;
    }
    fn height(s: Scene) usize {
        return s.h;
    }
    fn color(_: Scene, x: usize, y: usize) usize {
        return ([4]usize{ 1, 0, 2, 1 })[(y & 1) * 2 + (x & 1)];
    }
    fn value(s: Scene, x: usize, y: usize) f32 {
        return s.truth(x, y)[s.color(x, y)];
    }
    fn put(s: Scene, x: usize, y: usize, rgb: [3]f32) void {
        s.out[y * s.w + x] = rgb;
    }
};

test "edges are followed, up to the borders and above white" {
    const gpa = std.testing.allocator;
    const s: Scene = .{ .w = 301, .h = 203, .out = try gpa.alloc([3]f32, 301 * 203), .tint = .{ 1, 1, 0.8 } };
    defer gpa.free(s.out);
    try run(s, 0, units(s.h));
    var sum: f64 = 0;
    for (0..s.h) |y| for (0..s.w) |x| for (s.out[y * s.w + x], s.truth(x, y)) |v, want| {
        try std.testing.expectApproxEqAbs(want, v, 0.15);
        sum += (v - want) * (v - want);
    };
    try std.testing.expect(@sqrt(sum / @as(f64, @floatFromInt(s.w * s.h * 3))) < 0.015);
}

test "the same wherever tiles meet" {
    const gpa = std.testing.allocator;
    const all = try gpa.alloc([3]f32, 300 * 500 * 2);
    defer gpa.free(all);
    const whole: Scene = .{ .w = 300, .h = 500, .out = all[0 .. 300 * 500] };
    var parts = whole;
    parts.out = all[300 * 500 ..];
    try run(whole, 0, units(500));
    // From the other halves of tiles.
    for (0..units(500)) |i| try run(parts, i, i + 1);
    try std.testing.expectEqualSlices([3]f32, whole.out, parts.out);
}

test "even colors stay, in the smallest pictures as well" {
    const gpa = std.testing.allocator;
    for ([_][2]usize{ .{ 2, 2 }, .{ 3, 5 }, .{ 20, 7 }, .{ 259, 161 } }) |size| {
        const Flat = struct {
            s: Scene,
            fn width(f: @This()) usize {
                return f.s.w;
            }
            fn height(f: @This()) usize {
                return f.s.h;
            }
            fn color(f: @This(), x: usize, y: usize) usize {
                return f.s.color(x, y);
            }
            fn value(f: @This(), x: usize, y: usize) f32 {
                return f.s.tint[f.s.color(x, y)];
            }
            fn put(f: @This(), x: usize, y: usize, rgb: [3]f32) void {
                f.s.put(x, y, rgb);
            }
        };
        const s: Scene = .{ .w = size[0], .h = size[1], .out = try gpa.alloc([3]f32, size[0] * size[1]), .tint = .{ 0.3, 0.5, 0.0005 } };
        defer gpa.free(s.out);
        try run(Flat{ .s = s }, 0, units(s.h));
        for (s.out) |rgb| for (rgb, s.tint) |v, want| try std.testing.expectApproxEqAbs(want, v, 0.001);
    }
}
