//! Several pixels at once, for exports. Each function that works on lanes has
//! a twin for one value, and does the same operations in the same order, so
//! the results are the same to the bit; their tests check that.
const std = @import("std");

/// Pixels in one go: two NEON registers of floats.
pub const n = 8;
pub const F = @Vector(n, f32);
pub const B = @Vector(n, bool);
pub const U = @Vector(n, u32);

pub inline fn splat(x: f32) F {
    return @splat(x);
}

/// As `std.math.clamp`.
pub inline fn clamp(v: F, lo: f32, hi: f32) F {
    return @max(splat(lo), @min(v, splat(hi)));
}

/// As `std.math.lerp`.
pub inline fn lerp(a: F, b: F, t: F) F {
    return @mulAdd(F, b - a, t, a);
}

/// `0, 1, 2, …` from `x0`, as floats, plus a half: the middles of pixels.
pub inline fn middles(x0: usize) F {
    const i: U = std.simd.iota(u32, n) + @as(U, @splat(@intCast(x0)));
    return @as(F, @floatFromInt(i)) + splat(0.5);
}

/// `data[i]` for each lane.
pub inline fn gather(comptime T: type, data: []const T, i: U) F {
    var out: F = undefined;
    inline for (0..n) |k| out[k] = floatOf(data[i[k]]);
    return out;
}
inline fn floatOf(v: anytype) f32 {
    return switch (@typeInfo(@TypeOf(v))) {
        .int => @floatFromInt(v),
        else => @floatCast(v),
    };
}

/// A pair of lanes, as `geo.Vec` for one.
pub const Vec = struct { x: F, y: F };

/// As `std.math.hypot` for f32.
pub inline fn hypot(x: F, y: F) F {
    const inf: F = @splat(std.math.inf(f32));
    const r: F = @floatCast(@sqrt(@mulAdd(@Vector(n, f64), @floatCast(x), @floatCast(x), @as(@Vector(n, f64), @floatCast(y)) * @as(@Vector(n, f64), @floatCast(y)))));
    const nan = (x != x) | (y != y);
    const infinite = (@abs(x) == inf) | (@abs(y) == inf);
    return @select(f32, infinite, inf, @select(f32, nan, @as(F, @splat(std.math.nan(f32))), r));
}

// `@log2` and `@exp2` of vectors would call the functions for one value
// lane by lane. These are those functions, the ones of Zig's compiler_rt
// (from musl) that the app is linked with, for all lanes at once: the same
// steps, so the same results to the bit, which the tests check.

const I = @Vector(n, i32);

inline fn bits(x: F) U {
    return @bitCast(x);
}
inline fn float(u: U) F {
    return @bitCast(u);
}
inline fn uint(v: u32) U {
    return @splat(v);
}

/// As `@log2` of one f32.
pub fn log2(x_: F) F {
    const ivln2hi: f32 = 1.4428710938e+00;
    const ivln2lo: f32 = -1.7605285393e-04;
    const Lg1: f32 = 0xaaaaaa.0p-24;
    const Lg2: f32 = 0xccce13.0p-25;
    const Lg3: f32 = 0x91e9ee.0p-25;
    const Lg4: f32 = 0xf89e26.0p-26;
    const zero_u = uint(0);

    const given = bits(x_);
    // Below the smallest normal number, or negative.
    const low = (given < uint(0x00800000)) | ((given >> @splat(31)) != zero_u);
    const zero = (given << @splat(1)) == zero_u;
    const negative = (given >> @splat(31)) != zero_u;
    const tiny = low & !zero & !negative;
    const x = @select(f32, tiny, x_ * splat(0x1.0p25), x_);
    var k: I = @select(i32, tiny, @as(I, @splat(-25)), @as(I, @splat(0)));
    var ix = bits(x);

    // Into [sqrt(2) / 2, sqrt(2)].
    ix +%= uint(0x3F800000 - 0x3F3504F3);
    k +%= @as(I, @bitCast(ix >> @splat(23))) -% @as(I, @splat(0x7F));
    ix = (ix & uint(0x007FFFFF)) +% uint(0x3F3504F3);
    const f = float(ix) - splat(1.0);
    const s = f / (splat(2.0) + f);
    const z = s * s;
    const w = z * z;
    const t1 = w * (splat(Lg2) + w * splat(Lg4));
    const t2 = z * (splat(Lg1) + w * splat(Lg3));
    const R = t2 + t1;
    const hfsq = splat(0.5) * f * f;
    const hi = float(bits(f - hfsq) & uint(0xFFFFF000));
    const lo = f - hi - hfsq + s * (hfsq + R);
    const r = (lo + hi) * splat(ivln2lo) + lo * splat(ivln2hi) + hi * splat(ivln2hi) + @as(F, @floatFromInt(k));

    var out = r;
    out = @select(f32, given == uint(0x3F800000), splat(0), out);
    out = @select(f32, !low & (given >= uint(0x7F800000)), x_, out);
    out = @select(f32, negative & !zero, (x_ - x_) / splat(0.0), out);
    out = @select(f32, zero, splat(-1) / (x_ * x_), out);
    return out;
}

const exp2ft = [_]f64{
    0x1.6a09e667f3bcdp-1, 0x1.7a11473eb0187p-1, 0x1.8ace5422aa0dbp-1, 0x1.9c49182a3f090p-1,
    0x1.ae89f995ad3adp-1, 0x1.c199bdd85529cp-1, 0x1.d5818dcfba487p-1, 0x1.ea4afa2a490dap-1,
    0x1.0000000000000p+0, 0x1.0b5586cf9890fp+0, 0x1.172b83c7d517bp+0, 0x1.2387a6e756238p+0,
    0x1.306fe0a31b715p+0, 0x1.3dea64c123422p+0, 0x1.4bfdad5362a27p+0, 0x1.5ab07dd485429p+0,
};

/// As `@exp2` of one f32.
pub fn exp2(x: F) F {
    const D = @Vector(n, f64);
    const tblsiz: u32 = exp2ft.len;
    const redux: f32 = 0x1.8p23 / @as(f32, @floatFromInt(tblsiz));
    const P1: f32 = 0x1.62e430p-1;
    const P2: f32 = 0x1.ebfbe0p-3;
    const P3: f32 = 0x1.c6b348p-5;
    const P4: f32 = 0x1.3b2c9cp-7;

    const u = bits(x);
    const ix = u & uint(0x7FFFFFFF);

    var uf = x + splat(redux);
    var i_0 = bits(uf) +% uint(tblsiz / 2);
    const k = i_0 / uint(tblsiz);
    const uk: D = @bitCast((@as(@Vector(n, u64), uint(0x3FF) +% k)) << @splat(52));
    i_0 &= uint(tblsiz - 1);
    uf -= splat(redux);
    const z: D = @floatCast(x - uf);
    var r: D = undefined;
    inline for (0..n) |lane| r[lane] = exp2ft[i_0[lane]];
    const t = r * z;
    const d = struct {
        inline fn of(v: f32) D {
            return @splat(v);
        }
    }.of;
    r = r + t * (d(P1) + z * d(P2)) + t * (z * z) * (d(P3) + z * d(P4));
    var out: F = @floatCast(r * uk);

    // |x| > 126
    const big = ix > uint(0x42FC0000);
    const negative = u >= uint(0x80000000);
    out = @select(f32, big & negative & (u >= uint(0xC3160000)), splat(0), out);
    out = @select(f32, big & (u >= uint(0x43000000)) & !negative, x * splat(0x1.0p127), out);
    out = @select(f32, big & (ix > uint(0x7F800000)), x, out);
    // |x| <= 0x1p-25
    out = @select(f32, ix <= uint(0x33000000), splat(1.0) + x, out);
    return out;
}

/// Whether two values are the same to the bit; for the tests of the twins.
pub fn same(a: f32, b: f32) bool {
    return @as(u32, @bitCast(a)) == @as(u32, @bitCast(b));
}

test "hypot as one at a time" {
    var prng: std.Random.DefaultPrng = .init(1);
    const r = prng.random();
    for (0..2000) |_| {
        var x: [n]f32 = undefined;
        var y: [n]f32 = undefined;
        for (&x, &y) |*a, *b| {
            a.* = (r.float(f32) - 0.5) * std.math.pow(f32, 10, r.float(f32) * 8 - 4);
            b.* = (r.float(f32) - 0.5) * std.math.pow(f32, 10, r.float(f32) * 8 - 4);
        }
        x[0] = 0;
        y[1] = std.math.inf(f32);
        const v: [n]f32 = hypot(x, y);
        for (0..n) |k| try std.testing.expect(same(std.math.hypot(x[k], y[k]), v[k]));
    }
}

test "log2 and exp2 as one at a time" {
    // A spread of all floats, and the ones that are special.
    var x: [n]f32 = undefined;
    var k: usize = 0;
    var u: u64 = 0;
    const specials = [_]u32{ 0, 0x80000000, 1, 0x007FFFFF, 0x00800000, 0x3F800000, 0x7F800000, 0xFF800000, 0x7FC00000, 0xFFC00001, 0x42FC0000, 0x42FC0001, 0x43000000, 0xC3160000, 0xC315FFFF, 0x33000000, 0x33000001, 0xB3000000 };
    var at: usize = 0;
    while (u < 1 << 32) : (u += if (at < specials.len) 0 else 65521) {
        const v: u32 = if (at < specials.len) specials[at] else @intCast(u);
        at += 1;
        x[k] = @bitCast(v);
        k += 1;
        if (k < n) continue;
        k = 0;
        const l: [n]f32 = log2(x);
        const e: [n]f32 = exp2(x);
        for (x, l, e) |a, got_l, got_e| {
            try std.testing.expect(same(@log2(a), got_l) or (std.math.isNan(got_l) and std.math.isNan(@log2(a))));
            try std.testing.expect(same(@exp2(a), got_e) or (std.math.isNan(got_e) and std.math.isNan(@exp2(a))));
        }
    }
}

test "log2 and exp2 as one at a time, for every float (FC_EXHAUSTIVE=1, ReleaseFast)" {
    if (std.c.getenv("FC_EXHAUSTIVE") == null) return;
    const Check = struct {
        fn run(bad: *std.atomic.Value(u64), from: u64, to: u64) void {
            var u = from;
            while (u < to) : (u += n) {
                var x: [n]f32 = undefined;
                for (&x, 0..) |*v, k| v.* = @bitCast(@as(u32, @intCast(u + k)));
                const l: [n]f32 = log2(x);
                const e: [n]f32 = exp2(x);
                for (x, l, e) |a, gl, ge| {
                    const wl = @log2(a);
                    const we = @exp2(a);
                    if (!(same(wl, gl) or (wl != wl and gl != gl))) _ = bad.fetchAdd(1, .monotonic);
                    if (!(same(we, ge) or (we != we and ge != ge))) _ = bad.fetchAdd(1, .monotonic);
                }
            }
        }
    };
    var bad: std.atomic.Value(u64) = .init(0);
    var threads: [16]std.Thread = undefined;
    const part: u64 = (1 << 32) / 16;
    for (&threads, 0..) |*t, i| t.* = try std.Thread.spawn(.{}, Check.run, .{ &bad, i * part, (i + 1) * part });
    for (threads) |t| t.join();
    std.debug.print("exhaustive: {d} differ\n", .{bad.load(.monotonic)});
    try std.testing.expectEqual(0, bad.load(.monotonic));
}
