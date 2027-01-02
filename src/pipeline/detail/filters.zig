//! The filters that layers are made with: means, guided smoothing, the lightest and the darkest
//! nearby, and blurs.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const Layers = @import("layers.zig").Layers;

/// A wide blur of `pixels`, less the pixels, by way of `plane`, which is the same reduced
/// and is lost.
pub fn soften(gpa: std.mem.Allocator, plane: Plane, pixels: []const f16, w: usize, radius: f32, out: []f16) !void {
    const t = try gpa.alloc(f32, 2 * plane.data.len);
    defer gpa.free(t);
    // Three times even is nearly a bell curve.
    const r = boxOf(radius);
    for (0..3) |_| box(plane.data, plane.data, t[0..plane.data.len], plane.w, plane.h, r);
    parallel.rows(pixels.len / w, Enlarge{ .plane = plane, .pixels = pixels, .w = w, .out = out }, Enlarge.run);
}

pub const darkest = 1e-7;

/// Blurs with a larger radius than this are made from the reduced picture.
pub const widest = 7;

pub const Plane = struct { data: []f32, w: usize, h: usize };

pub const Scratch = struct {
    mean: []f32,
    mean_p: []f32,
    a: []f32,
    b: []f32,
    tmp: []f32,
    other: []f32,
    out: []f32,
    work: []f32,

    pub fn of(buffer: []f32) Scratch {
        const n = buffer.len / 8;
        var s: Scratch = undefined;
        inline for (comptime std.meta.fieldNames(Scratch), 0..) |name, i| @field(s, name) = buffer[i * n ..][0..n];
        return s;
    }
};

/// Logarithms of the average over squares of `Layers.scale` pixels.
pub fn reduce(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize) !Plane {
    const k = Layers.scale;
    const src_h = pixels.len / src_w;
    const w = @max(1, src_w / k);
    const h = @max(1, src_h / k);
    const data = try gpa.alloc(f32, w * h);
    const Job = struct {
        pixels: []const f16,
        src_w: usize,
        src_h: usize,
        w: usize,
        data: []f32,
        fn run(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| for (0..j.w) |x| {
                var sum: f32 = 0;
                for (0..k) |dy| {
                    const row = @min(y * k + dy, j.src_h - 1) * j.src_w;
                    for (0..k) |dx| sum += j.pixels[row + @min(x * k + dx, j.src_w - 1)];
                }
                j.data[y * j.w + x] = @log2(@max(sum / (k * k), darkest));
            };
        }
    };
    parallel.rows(h, Job{ .pixels = pixels, .src_w = src_w, .src_h = src_h, .w = w, .data = data }, Job.run);
    return .{ .data = data, .w = w, .h = h };
}

/// The average over a square of 2r+1. `out` may be `in`, but not `tmp`.
pub fn box(in: []const f32, out: []f32, tmp: []f32, w: usize, h: usize, r: usize) void {
    const Job = struct {
        in: []const f32,
        out: []f32,
        w: usize,
        h: usize,
        r: usize,
        fn across(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| {
                const a = j.in[y * j.w ..][0..j.w];
                const b = j.out[y * j.w ..][0..j.w];
                var sum: f32 = 0;
                for (a[0..@min(j.r, j.w)]) |v| sum += v;
                for (b, 0..) |*o, x| {
                    if (x + j.r < j.w) sum += a[x + j.r];
                    if (x > j.r) sum -= a[x - j.r - 1];
                    const n = @min(x + j.r, j.w - 1) - (x -| j.r) + 1;
                    o.* = sum / @as(f32, @floatFromInt(n));
                }
            }
        }
        fn down(j: @This(), x0: usize, x1: usize) void {
            const most = 256;
            var from = x0;
            while (from < x1) : (from += most) {
                var sums: [most]f32 = @splat(0);
                const s = sums[0..@min(most, x1 - from)];
                for (0..@min(j.r, j.h)) |y| for (s, j.in[y * j.w + from ..][0..s.len]) |*o, v| {
                    o.* += v;
                };
                for (0..j.h) |y| {
                    if (y + j.r < j.h) for (s, j.in[(y + j.r) * j.w + from ..][0..s.len]) |*o, v| {
                        o.* += v;
                    };
                    if (y > j.r) for (s, j.in[(y - j.r - 1) * j.w + from ..][0..s.len]) |*o, v| {
                        o.* -= v;
                    };
                    const k = 1 / @as(f32, @floatFromInt(@min(y + j.r, j.h - 1) - (y -| j.r) + 1));
                    for (j.out[y * j.w + from ..][0..s.len], s) |*o, v| o.* = v * k;
                }
            }
        }
    };
    parallel.rows(h, Job{ .in = in, .out = tmp, .w = w, .h = h, .r = r }, Job.across);
    parallel.rows(w, Job{ .in = tmp, .out = out, .w = w, .h = h, .r = r }, Job.down);
}

/// Smooths `p` except along the contours of `v` (a guided filter). What varies
/// by less than `eps`, squared, counts as detail.
pub fn smooth(v: []const f32, p: []const f32, t: Scratch, out: []f32, w: usize, h: usize, r: usize, eps: f32) void {
    const job: Smooth = .{ .v = v, .p = p, .t = t, .out = out, .w = w, .eps = eps };
    box(v, t.mean, t.tmp, w, h, r);
    box(p, t.mean_p, t.tmp, w, h, r);
    parallel.rows(h, job, Smooth.squares);
    box(t.a, t.a, t.tmp, w, h, r);
    box(t.b, t.b, t.tmp, w, h, r);
    parallel.rows(h, job, Smooth.fit);
    box(t.a, t.a, t.tmp, w, h, r);
    box(t.b, t.b, t.tmp, w, h, r);
    parallel.rows(h, job, Smooth.apply);
}

/// The steps of `smooth` that go pixel by pixel, a few rows at a time.
const Smooth = struct {
    v: []const f32,
    p: []const f32,
    t: Scratch,
    out: []f32,
    w: usize,
    eps: f32,

    fn squares(j: Smooth, y0: usize, y1: usize) void {
        const at = y0 * j.w;
        const n = (y1 - y0) * j.w;
        for (j.t.a[at..][0..n], j.v[at..][0..n]) |*o, x| o.* = x * x;
        for (j.t.b[at..][0..n], j.v[at..][0..n], j.p[at..][0..n]) |*o, x, y| o.* = x * y;
    }
    fn fit(j: Smooth, y0: usize, y1: usize) void {
        const at = y0 * j.w;
        const n = (y1 - y0) * j.w;
        for (j.t.a[at..][0..n], j.t.b[at..][0..n], j.t.mean[at..][0..n], j.t.mean_p[at..][0..n]) |*a, *b, m, mp| {
            const k = (b.* - m * mp) / (@max(a.* - m * m, 0) + j.eps);
            a.* = k;
            b.* = mp - k * m;
        }
    }
    fn apply(j: Smooth, y0: usize, y1: usize) void {
        const at = y0 * j.w;
        const n = (y1 - y0) * j.w;
        for (j.out[at..][0..n], j.t.a[at..][0..n], j.t.b[at..][0..n], j.v[at..][0..n]) |*o, a, b, x| o.* = a * x + b;
    }
};

/// The largest or smallest value in a square of 2r+1. `out` may be `in`.
pub fn extreme(in: []const f32, out: []f32, tmp: []f32, w: usize, h: usize, r: usize, largest: bool) void {
    const sign: f32 = if (largest) 1 else -1;
    parallel.rows(h, extremeJob(in, tmp, w, h, r, sign), ExtremeJob.across);
    parallel.rows(h, extremeJob(tmp, out, w, h, r, sign), ExtremeJob.down);
}

pub fn extremeJob(in: []const f32, out: []f32, w: usize, h: usize, r: usize, sign: f32) ExtremeJob {
    return .{ .in = in, .out = out, .w = w, .h = h, .r = r, .sign = sign };
}

pub const ExtremeJob = struct {
    in: []const f32,
    out: []f32,
    w: usize,
    h: usize,
    r: usize,
    sign: f32,
    pub fn across(j: @This(), y0: usize, y1: usize) void {
        // The largest in each window, from the largest up to each place
        // in blocks as long as a window, from the left and from the
        // right (van Herk, Gil and Werman). A window spans two blocks,
        // or lies in one. The largest of the same values is the same in
        // any order, so this is what going through each window finds.
        const k = 2 * j.r + 1;
        const n = j.w + 2 * j.r; // with nothing on either side
        const room = std.heap.page_allocator.alloc(f32, 3 * n) catch return j.slowly(y0, y1);
        defer std.heap.page_allocator.free(room);
        const padded = room[0..n];
        const left = room[n..][0..n];
        const right = room[2 * n ..][0..n];
        @memset(padded[0..j.r], -std.math.inf(f32));
        @memset(padded[j.r + j.w ..], -std.math.inf(f32));
        for (y0..y1) |y| {
            for (padded[j.r..][0..j.w], j.in[y * j.w ..][0..j.w]) |*p, v| p.* = v * j.sign;
            var at: usize = 0;
            while (at < n) : (at += k) {
                const end = @min(n, at + k);
                left[at] = padded[at];
                for (at + 1..end) |i| left[i] = @max(left[i - 1], padded[i]);
                right[end - 1] = padded[end - 1];
                var i = end - 1;
                while (i > at) : (i -= 1) right[i - 1] = @max(right[i], padded[i - 1]);
            }
            for (j.out[y * j.w ..][0..j.w], 0..) |*o, x| o.* = @max(right[x], left[x + 2 * j.r]);
        }
    }
    /// The same, window by window.
    pub fn slowly(j: @This(), y0: usize, y1: usize) void {
        for (y0..y1) |y| {
            const a = j.in[y * j.w ..][0..j.w];
            for (j.out[y * j.w ..][0..j.w], 0..) |*o, x| {
                var m = -std.math.inf(f32);
                for (a[x -| j.r..@min(j.w, x + j.r + 1)]) |v| m = @max(m, v * j.sign);
                o.* = m;
            }
        }
    }
    fn down(j: @This(), y0: usize, y1: usize) void {
        for (y0..y1) |y| {
            const o = j.out[y * j.w ..][0..j.w];
            @memset(o, -std.math.inf(f32));
            for (y -| j.r..@min(j.h, y + j.r + 1)) |k| for (o, j.in[k * j.w ..][0..j.w]) |*m, v| {
                m.* = @max(m.*, v);
            };
            for (o) |*m| m.* *= j.sign;
        }
    }
};

/// How steep the picture is.
pub const Slope = struct {
    v: []const f32,
    out: []f32,
    w: usize,
    h: usize,
    pub fn run(s: Slope, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..s.w) |x| {
            const row = y * s.w;
            const dx = s.v[row + @min(x + 1, s.w - 1)] - s.v[row + (x -| 1)];
            const dy = s.v[@min(y + 1, s.h - 1) * s.w + x] - s.v[(y -| 1) * s.w + x];
            s.out[row + x] = @sqrt(dx * dx + dy * dy);
        };
    }
};

/// A blur made small, less the pixels.
const Enlarge = struct {
    plane: Plane,
    pixels: []const f16,
    w: usize,
    out: []f16,
    fn run(e: Enlarge, y0: usize, y1: usize) void {
        const p = e.plane;
        for (y0..y1) |y| {
            const fy = std.math.clamp((@as(f32, @floatFromInt(y)) + 0.5) / Layers.scale - 0.5, 0, @as(f32, @floatFromInt(p.h - 1)));
            const iy: usize = @intFromFloat(fy);
            const ty = fy - @floor(fy);
            const a = p.data[iy * p.w ..][0..p.w];
            const b = p.data[@min(iy + 1, p.h - 1) * p.w ..][0..p.w];
            for (e.out[y * e.w ..][0..e.w], e.pixels[y * e.w ..][0..e.w], 0..) |*o, v, x| {
                const fx = std.math.clamp((@as(f32, @floatFromInt(x)) + 0.5) / Layers.scale - 0.5, 0, @as(f32, @floatFromInt(p.w - 1)));
                const ix: usize = @intFromFloat(fx);
                const right = @min(ix + 1, p.w - 1);
                const tx = fx - @floor(fx);
                const upper = std.math.lerp(a[ix], a[right], tx);
                const lower = std.math.lerp(b[ix], b[right], tx);
                o.* = @floatCast(std.math.lerp(upper, lower, ty) - log2(@splat(v))[0]);
            }
        }
    }
};

const lanes = 8;
const Lanes = @Vector(lanes, f32);

/// Good to seven digits, and much quicker than the standard one.
inline fn log2(v: Lanes) Lanes {
    const U = @Vector(lanes, u32);
    const bits: U = @bitCast(@max(v, @as(Lanes, @splat(darkest))));
    const e: Lanes = @floatFromInt(@as(@Vector(lanes, i32), @intCast(bits >> @splat(23))) - @as(@Vector(lanes, i32), @splat(127)));
    const m: Lanes = @bitCast((bits & @as(U, @splat(0x7fffff))) | @as(U, @splat(0x3f800000)));
    const root: Lanes = @splat(std.math.sqrt2);
    const s = (m - root) / (m + root);
    const q = s * s;
    const series = s * (@as(Lanes, @splat(1)) + q * (@as(Lanes, @splat(1.0 / 3.0)) + q * (@as(Lanes, @splat(1.0 / 5.0)) + q * @as(Lanes, @splat(1.0 / 7.0)))));
    return e + @as(Lanes, @splat(0.5)) + series * @as(Lanes, @splat(2.0 / @log(2.0)));
}

/// How far the averages of a wide blur reach, in the reduced picture.
pub fn boxOf(radius: f32) usize {
    return @intFromFloat(@max(1, @round(radius / Layers.scale)));
}

/// The weights of a narrow blur, from `reach` before the pixel to as far after it.
pub const Bell = struct {
    reach: usize,
    kernel: [2 * most + 1]f32 = @splat(0),

    pub const most = 19;

    pub fn of(sigma: f32) Bell {
        const s = std.math.clamp(sigma, 0.3, widest);
        var b: Bell = .{ .reach = @intFromFloat(@ceil(s * 2.7)) };
        const kernel = b.kernel[0 .. 2 * b.reach + 1];
        var sum: f32 = 0;
        for (kernel, 0..) |*k, i| {
            const d = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(b.reach));
            k.* = @exp(-d * d / (2 * s * s));
            sum += k.*;
        }
        for (kernel) |*k| k.* /= sum;
        return b;
    }
};

/// `sign` times the logarithm of each pixel less that of its surroundings.
pub fn compare(pixels: []const f16, w: usize, sigma: f32, sign: f32, out: []f16) void {
    const bell: Bell = .of(sigma);
    const job: Compare = .{ .pixels = pixels, .w = w, .h = pixels.len / w, .sign = sign, .out = out, .reach = bell.reach, .kernel = bell.kernel };
    parallel.rows(job.h, job, Compare.run);
}

const Compare = struct {
    pixels: []const f16,
    w: usize,
    h: usize,
    sign: f32,
    out: []f16,
    reach: usize,
    kernel: [2 * Bell.most + 1]f32,

    fn run(c: Compare, y0: usize, y1: usize) void {
        c.blocks(y0, y1) catch @memset(c.out[y0 * c.w .. y1 * c.w], 0); // no memory: no effect
    }

    fn blocks(c: Compare, y0: usize, y1: usize) !void {
        const block = 64;
        const r = c.reach;
        const gpa = std.heap.page_allocator;
        const logs = try gpa.alloc(f32, (block + 2 * r) * c.w);
        defer gpa.free(logs);
        const row = try gpa.alloc(f32, 2 * (c.w + 2 * r));
        defer gpa.free(row);
        const down = row[0 .. c.w + 2 * r];
        const across = row[c.w + 2 * r ..][0..c.w];
        var from = y0;
        while (from < y1) : (from += block) {
            const n = @min(block, y1 - from);
            for (0..n + 2 * r) |i| {
                const y = std.math.clamp(@as(isize, @intCast(from + i)) - @as(isize, @intCast(r)), 0, @as(isize, @intCast(c.h - 1)));
                const in = c.pixels[@as(usize, @intCast(y)) * c.w ..][0..c.w];
                const to = logs[i * c.w ..][0..c.w];
                var x: usize = 0;
                while (x + lanes <= c.w) : (x += lanes) to[x..][0..lanes].* = log2(@floatCast(@as(@Vector(lanes, f16), in[x..][0..lanes].*)));
                while (x < c.w) : (x += 1) to[x] = log2(@splat(in[x]))[0];
            }
            for (0..n) |i| {
                const middle = down[r..][0..c.w];
                @memset(middle, 0);
                for (c.kernel[0 .. 2 * r + 1], 0..) |k, j| for (middle, logs[(i + j) * c.w ..][0..c.w]) |*o, v| {
                    o.* += k * v;
                };
                @memset(down[0..r], middle[0]);
                @memset(down[r + c.w ..], middle[c.w - 1]);
                @memset(across, 0);
                for (c.kernel[0 .. 2 * r + 1], 0..) |k, j| for (across, down[j..][0..c.w]) |*o, v| {
                    o.* += k * v;
                };
                for (c.out[(from + i) * c.w ..][0..c.w], logs[(i + r) * c.w ..][0..c.w], across) |*o, v, s| o.* = @floatCast(c.sign * (v - s));
            }
        }
    }
};
