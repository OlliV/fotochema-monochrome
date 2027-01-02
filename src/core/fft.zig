//! The fast Fourier transform of numbers in two dimensions, for finding how far one
//! picture is shifted against another.
const std = @import("std");

pub const Complex = struct { re: f32, im: f32 };

/// For grids of `w` × `h`, both powers of two.
pub const Plan = struct {
    w: usize,
    h: usize,
    /// Turns of a full circle, for the longer side.
    turns: []Complex,

    pub fn init(gpa: std.mem.Allocator, w: usize, h: usize) !Plan {
        std.debug.assert(std.math.isPowerOfTwo(w) and std.math.isPowerOfTwo(h));
        const n = @max(w, h);
        const turns = try gpa.alloc(Complex, n / 2 + 1);
        for (turns, 0..) |*t, i| {
            const a = -2 * std.math.pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
            t.* = .{ .re = @floatCast(@cos(a)), .im = @floatCast(@sin(a)) };
        }
        return .{ .w = w, .h = h, .turns = turns };
    }

    pub fn deinit(p: *Plan, gpa: std.mem.Allocator) void {
        gpa.free(p.turns);
    }

    /// In place, by rows. `room` is as large as `data`. Going back it isn't divided by how
    /// many there are.
    pub fn run(p: *const Plan, data: []Complex, room: []Complex, back: bool) void {
        std.debug.assert(data.len == p.w * p.h and room.len == data.len);
        for (0..p.h) |y| p.line(data[y * p.w ..][0..p.w], back);
        flip(data, room, p.w, p.h);
        for (0..p.w) |x| p.line(room[x * p.h ..][0..p.h], back);
        flip(room, data, p.h, p.w);
    }

    fn flip(from: []const Complex, to: []Complex, w: usize, h: usize) void {
        const block = 16;
        var y0: usize = 0;
        while (y0 < h) : (y0 += block) {
            var x0: usize = 0;
            while (x0 < w) : (x0 += block) {
                for (y0..@min(h, y0 + block)) |y| for (x0..@min(w, x0 + block)) |x| {
                    to[x * h + y] = from[y * w + x];
                };
            }
        }
    }

    fn line(p: *const Plan, a: []Complex, back: bool) void {
        const n = a.len;
        if (n < 2) return;
        const shift: std.math.Log2Int(usize) = @intCast(@bitSizeOf(usize) - @as(usize, std.math.log2_int(usize, n)));
        for (0..n) |i| {
            const j = @bitReverse(i) >> shift;
            if (j > i) std.mem.swap(Complex, &a[i], &a[j]);
        }
        const all = (p.turns.len - 1) * 2;
        var len: usize = 2;
        while (len <= n) : (len *= 2) {
            const half = len / 2;
            const stride = all / len;
            var start: usize = 0;
            while (start < n) : (start += len) {
                for (a[start..][0..half], a[start + half ..][0..half], 0..) |*u, *v, k| {
                    const t = p.turns[k * stride];
                    const im = if (back) -t.im else t.im;
                    const re = v.re * t.re - v.im * im;
                    const other = v.re * im + v.im * t.re;
                    v.* = .{ .re = u.re - re, .im = u.im - other };
                    u.* = .{ .re = u.re + re, .im = u.im + other };
                }
            }
        }
    }
};

test "there and back again, and a shift shows as a peak" {
    const gpa = std.testing.allocator;
    const w = 32;
    const h = 16;
    var plan: Plan = try .init(gpa, w, h);
    defer plan.deinit(gpa);
    var random: std.Random.DefaultPrng = .init(7);
    var a: [w * h]Complex = undefined;
    var b: [w * h]Complex = undefined;
    var room: [w * h]Complex = undefined;
    for (&a) |*v| v.* = .{ .re = random.random().floatNorm(f32), .im = 0 };
    for (0..h) |y| for (0..w) |x| {
        b[y * w + x] = a[(y + 3) % h * w + (x + 5) % w];
    };
    const before = a;
    plan.run(&a, &room, false);
    plan.run(&b, &room, false);
    var both: [w * h]Complex = undefined;
    for (&both, a, b) |*o, p, q| o.* = .{ .re = p.re * q.re + p.im * q.im, .im = p.im * q.re - p.re * q.im };
    plan.run(&both, &room, true);
    var best: usize = 0;
    for (both, 0..) |v, i| if (v.re > both[best].re) {
        best = i;
    };
    try std.testing.expectEqual(3 * w + 5, best);
    plan.run(&a, &room, true);
    for (a, before) |v, was| try std.testing.expectApproxEqAbs(was.re, v.re / (w * h), 1e-4);
}
