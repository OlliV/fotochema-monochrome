//! Sharpening, blur and local contrast.
//!
//! Everything slow is done ahead: the scan is split into layers, which hold how
//! each place differs from its surroundings. What the controls do is add more
//! or less of those, pixel by pixel, so it is as quick as the tone curve and
//! can differ from mask to mask. The GPU and the CPU read the same layers.
//!
//! All of it works on the logarithm of the light that gets through the film,
//! before the tone curve. There a given step looks the same in the shadows and
//! the highlights, and halos can't clip.
const std = @import("std");
const parallel = @import("../parallel.zig");
const Vec = @import("frame/geometry.zig").Vec;

/// Sharpening and blur, at the scale of single pixels.
pub const Detail = struct {
    sharpen: f32 = 0, // 0..1.5
    /// Source pixels.
    radius: f32 = 1.5,
    /// How much of a contour it takes, so that plain areas keep their grain.
    masking: f32 = 0.2,
    blur: f32 = 0, // 0..1
    blur_radius: f32 = 4,
    /// Leaves contours out of the blur, which smooths only the grain.
    keep_edges: f32 = 0,
};

/// Contrast between neighbouring areas, -1 to 1.
pub const Presence = struct {
    texture: f32 = 0,
    clarity: f32 = 0,
    dehaze: f32 = 0,
};

/// How much of everything, in one place.
pub const Mix = struct {
    sharpen: f32 = 0,
    blur: f32 = 0,
    texture: f32 = 0,
    clarity: f32 = 0,
    dehaze: f32 = 0,

    pub fn of(d: Detail, p: Presence) Mix {
        return .{ .sharpen = d.sharpen, .blur = d.blur, .texture = p.texture, .clarity = p.clarity, .dehaze = p.dehaze };
    }
    pub fn isNone(m: Mix) bool {
        return std.meta.eql(m, .{});
    }
    pub fn add(m: *Mix, other: Mix, k: f32) void {
        inline for (comptime std.meta.fieldNames(Mix)) |name| @field(m, name) += k * @field(other, name);
    }
};

/// What applies to the whole picture. Logarithms are to base 2.
pub const Shape = struct {
    masking: f32 = 0,
    keep_edges: f32 = 0,
    invert: bool = true,
    base: f32 = 0,
    range: f32 = 5,

    pub fn init(d: Detail, invert: bool, base: f32, range: f32) Shape {
        const k = 1.0 / @as(f32, std.math.log10(2.0));
        return .{ .masking = d.masking, .keep_edges = d.keep_edges, .invert = invert, .base = base * k, .range = @max(range, 0.05) * k };
    }

    /// From black to white in the picture, about 0 to 1.
    fn toneOf(s: Shape, l: f32) f32 {
        return if (s.invert) (s.base - l) / s.range else @exp2((l - s.base) / 2.2);
    }
    fn lightOf(s: Shape, x: f32) f32 {
        return if (s.invert) s.base - x * s.range else s.base + 2.2 * @log2(@max(x, 1e-3));
    }
};

/// What the layers hold at one place.
pub const Sample = struct {
    texture: f32 = 0,
    clarity: f32 = 0,
    /// The darkest part of the picture around it.
    veil: f32 = 0,
    edge: f32 = 0,
    fine: f32 = 0,
    soft: f32 = 0,
};

/// Must match `detail` in shaders.metal.
pub fn apply(l: f32, m: Mix, s: Shape, at: Sample) f32 {
    var v = l;
    v += std.math.clamp(m.blur, 0, 1) * (1 - s.keep_edges * ramp(at.edge, 0.06, 0.4)) * at.soft;
    const contour = ramp(at.edge, 0.15 * s.masking, 0.02 + 0.7 * s.masking);
    v += if (m.sharpen > 0) std.math.clamp(2 * m.sharpen * at.fine * contour, -0.8, 0.8) else @max(m.sharpen, -1) * at.fine;
    v += at.texture * if (m.texture > 0) 1.6 * m.texture else @max(m.texture, -1);
    // Less at the ends, where there is no room for it.
    const off = 2 * s.toneOf(l) - 1;
    v += at.clarity * (if (m.clarity > 0) 1.2 * m.clarity else 0.9 * @max(m.clarity, -1)) * @max(0, 1 - off * off * off * off);
    if (m.dehaze != 0) {
        // Haze adds the same light everywhere near, so even the darkest there
        // is grey.
        const haze = if (m.dehaze > 0) @min(m.dehaze, 1) * 0.85 * std.math.clamp(s.toneOf(at.veil), 0, 0.85) else 0.5 * m.dehaze;
        v = s.lightOf((s.toneOf(v) - haze) / (1 - haze));
    }
    return v;
}

fn ramp(x: f32, from: f32, to: f32) f32 {
    const t = std.math.clamp((x - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

/// Which layers have to be there.
pub const Need = struct {
    any: bool = false,
    invert: bool = true,
    /// Radii in source pixels, 0 if not needed.
    sharpen: f32 = 0,
    blur: f32 = 0,

    pub fn include(n: *Need, d: Detail, m: Mix) void {
        if (m.isNone()) return;
        n.any = true;
        if (m.sharpen != 0) n.sharpen = d.radius;
        if (m.blur != 0) n.blur = d.blur_radius;
    }
};

pub const Layers = struct {
    gpa: std.mem.Allocator,
    /// Of `bands`.
    w: usize = 0,
    h: usize = 0,
    /// Source pixels per sample of `bands`.
    factor: f32 = scale,
    src_w: usize = 0,
    /// Texture, clarity, veil and edge.
    bands: [][4]f16 = &.{},
    /// For every pixel: it less its surroundings, and a blur less it.
    fine: []f16 = &.{},
    soft: []f16 = &.{},
    have: Need = .{},

    pub const scale = 4;
    pub const Changed = struct { bands: bool = false, fine: bool = false, soft: bool = false };

    pub fn deinit(l: *Layers) void {
        l.gpa.free(l.bands);
        l.gpa.free(l.fine);
        l.gpa.free(l.soft);
        l.* = .{ .gpa = l.gpa };
    }

    /// Bring the layers that are needed up to date, and free the others.
    /// `again`: the pixels have changed.
    pub fn update(l: *Layers, pixels: []const f16, src_w: usize, need: Need, again: bool) !Changed {
        const have = l.have;
        if (!need.any) {
            l.deinit();
            return .{};
        }
        if (again or l.src_w != src_w) l.have = .{};
        const src_h = pixels.len / src_w;
        var did: Changed = .{
            .bands = !l.have.any or l.have.invert != need.invert,
            .fine = need.sharpen > 0 and l.have.sharpen != need.sharpen,
            .soft = need.blur > 0 and l.have.blur != need.blur,
        };
        if (need.sharpen == 0) l.drop(&l.fine);
        if (need.blur == 0) l.drop(&l.soft);
        if (std.meta.eql(have, need) and !again) did = .{};
        l.have = .{}; // in case this fails halfway
        l.src_w = src_w;
        const wide_blur = did.soft and need.blur > widest;
        if (did.bands or wide_blur) {
            const plane = try reduce(l.gpa, pixels, src_w);
            defer l.gpa.free(plane.data);
            l.factor = scale;
            if (did.bands) try l.split(plane, need.invert);
            if (wide_blur) {
                try l.room(&l.soft, pixels.len);
                const t = try l.gpa.alloc(f32, 2 * plane.data.len);
                defer l.gpa.free(t);
                // Three times even is nearly a bell curve.
                const r: usize = @intFromFloat(@max(1, @round(need.blur / scale)));
                for (0..3) |_| box(plane.data, plane.data, t[0..plane.data.len], plane.w, plane.h, r);
                parallel.rows(src_h, Enlarge{ .plane = plane, .pixels = pixels, .w = src_w, .out = l.soft }, Enlarge.run);
            }
        }
        if (did.fine) {
            try l.room(&l.fine, pixels.len);
            compare(pixels, src_w, need.sharpen, 1, l.fine);
        }
        if (did.soft and !wide_blur) {
            try l.room(&l.soft, pixels.len);
            compare(pixels, src_w, need.blur, -1, l.soft);
        }
        l.have = need;
        return did;
    }

    /// Only the coarse layers, from a picture that is small already. `src_w` is
    /// the width of the scan it stands for.
    pub fn fromSmall(gpa: std.mem.Allocator, data: []const f32, w: usize, src_w: f32, invert: bool) !Layers {
        const logs = try gpa.alloc(f32, data.len);
        defer gpa.free(logs);
        for (logs, data) |*o, v| o.* = @log2(@max(v, darkest));
        var l: Layers = .{ .gpa = gpa, .factor = src_w / @as(f32, @floatFromInt(w)) };
        try l.split(.{ .data = logs, .w = w, .h = data.len / w }, invert);
        return l;
    }

    /// Without the layers for single pixels, which mean nothing in a picture
    /// made smaller.
    pub fn coarse(l: *const Layers) Layers {
        var out = l.*;
        out.fine = &.{};
        out.soft = &.{};
        return out;
    }

    fn room(l: *Layers, layer: *[]f16, n: usize) !void {
        if (layer.len == n) return;
        l.drop(layer);
        layer.* = try l.gpa.alloc(f16, n);
    }
    fn drop(l: *Layers, layer: *[]f16) void {
        l.gpa.free(layer.*);
        layer.* = &.{};
    }

    /// At a position in source pixels.
    pub fn sample(l: *const Layers, p: Vec) Sample {
        if (l.bands.len == 0) return .{};
        const fx = std.math.clamp(p.x / l.factor - 0.5, 0, @as(f32, @floatFromInt(l.w - 1)));
        const fy = std.math.clamp(p.y / l.factor - 0.5, 0, @as(f32, @floatFromInt(l.h - 1)));
        const x: usize = @intFromFloat(fx);
        const y: usize = @intFromFloat(fy);
        const right = @min(x + 1, l.w - 1);
        const below = @min(y + 1, l.h - 1) * l.w;
        const V = @Vector(4, f32);
        const tx: V = @splat(fx - @floor(fx));
        const ty: V = @splat(fy - @floor(fy));
        const at = struct {
            inline fn band(v: [4]f16) V {
                return @floatCast(@as(@Vector(4, f16), v));
            }
        }.band;
        const a = at(l.bands[y * l.w + x]);
        const b = at(l.bands[y * l.w + right]);
        const c = at(l.bands[below + x]);
        const d = at(l.bands[below + right]);
        const upper = a + (b - a) * tx;
        const v = upper + (c + (d - c) * tx - upper) * ty;
        var s: Sample = .{ .texture = v[0], .clarity = v[1], .veil = v[2], .edge = v[3] };
        if (l.fine.len + l.soft.len > 0 and p.x >= 0 and p.y >= 0) {
            const i = @as(usize, @intFromFloat(p.y)) * l.src_w + @min(l.src_w - 1, @as(usize, @intFromFloat(p.x)));
            if (i < l.fine.len) s.fine = l.fine[i];
            if (i < l.soft.len) s.soft = l.soft[i];
        }
        return s;
    }

    /// Take apart a small picture of logarithms.
    fn split(l: *Layers, plane: Plane, invert: bool) !void {
        const n = plane.data.len;
        if (l.bands.len != n) {
            l.gpa.free(l.bands);
            l.bands = &.{};
            l.bands = try l.gpa.alloc([4]f16, n);
        }
        l.w = plane.w;
        l.h = plane.h;
        const buffer = try l.gpa.alloc(f32, 8 * n);
        defer l.gpa.free(buffer);
        const t = Scratch.of(buffer);
        const v = plane.data;
        // As shares of the picture, so that its size makes no difference.
        const long: f32 = @floatFromInt(@max(plane.w, plane.h));
        const small: usize = @max(1, @as(usize, @intFromFloat(@round(long * 0.0014))));
        const large: usize = @max(2, @as(usize, @intFromFloat(@round(long * 0.012))));
        const around: usize = @max(2, @as(usize, @intFromFloat(@round(long * 0.008))));

        smooth(v, v, t, t.out, plane.w, plane.h, small, 0.012);
        for (l.bands, v, t.out) |*b, a, s| b[0] = @floatCast(a - s);
        smooth(v, v, t, t.out, plane.w, plane.h, large, 0.3);
        for (l.bands, v, t.out) |*b, a, s| b[1] = @floatCast(a - s);
        // Dark in the picture is clear on a negative.
        extreme(v, t.other, t.tmp, plane.w, plane.h, around, invert);
        // And back, or something dark would lighten the veil all around it.
        extreme(t.other, t.other, t.tmp, plane.w, plane.h, around, !invert);
        smooth(v, t.other, t, t.out, plane.w, plane.h, 3 * around, 0.08);
        for (l.bands, t.out) |*b, s| b[2] = @floatCast(s);
        parallel.rows(plane.h, Slope{ .v = v, .out = t.other, .w = plane.w, .h = plane.h }, Slope.run);
        box(t.other, t.out, t.tmp, plane.w, plane.h, small);
        for (l.bands, t.out) |*b, s| b[3] = @floatCast(s);
    }
};

/// The scan without its grain and fine detail, but with its contours: what a
/// mask that is limited to some tones goes by.
pub const Guide = struct {
    /// Log2 of the light, at a fraction of the size of the scan.
    data: []f32 = &.{},
    w: usize = 0,
    h: usize = 0,
    /// Source pixels per sample.
    factor: f32 = Layers.scale,

    pub fn of(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize) !Guide {
        const plane = try reduce(gpa, pixels, src_w);
        return .finish(gpa, plane, Layers.scale);
    }

    /// From a picture that is small already, `src_w` being the width of the
    /// scan it stands for.
    pub fn fromSmall(gpa: std.mem.Allocator, data: []const f32, w: usize, src_w: f32) !Guide {
        const logs = try gpa.alloc(f32, data.len);
        for (logs, data) |*o, v| o.* = @log2(@max(v, darkest));
        return .finish(gpa, .{ .data = logs, .w = w, .h = data.len / w }, src_w / @as(f32, @floatFromInt(w)));
    }

    /// Takes over `plane`.
    fn finish(gpa: std.mem.Allocator, plane: Plane, factor: f32) !Guide {
        errdefer gpa.free(plane.data);
        const buffer = try gpa.alloc(f32, 8 * plane.data.len);
        defer gpa.free(buffer);
        const t = Scratch.of(buffer);
        const long: f32 = @floatFromInt(@max(plane.w, plane.h));
        smooth(plane.data, plane.data, t, t.out, plane.w, plane.h, @max(1, @as(usize, @intFromFloat(@round(long * 0.003)))), 0.04);
        @memcpy(plane.data, t.out);
        return .{ .data = plane.data, .w = plane.w, .h = plane.h, .factor = factor };
    }

    pub fn deinit(g: *Guide, gpa: std.mem.Allocator) void {
        gpa.free(g.data);
        g.* = .{};
    }

    /// The nearest sample to a position in source pixels.
    pub fn at(g: *const Guide, p: Vec) f32 {
        const x: usize = @intFromFloat(std.math.clamp(p.x / g.factor, 0, @as(f32, @floatFromInt(g.w - 1))));
        const y: usize = @intFromFloat(std.math.clamp(p.y / g.factor, 0, @as(f32, @floatFromInt(g.h - 1))));
        return g.data[y * g.w + x];
    }
};

const darkest = 1e-7;
/// Blurs with a larger radius than this are made from the reduced picture.
const widest = 7;

const Plane = struct { data: []f32, w: usize, h: usize };

const Scratch = struct {
    mean: []f32,
    mean_p: []f32,
    a: []f32,
    b: []f32,
    tmp: []f32,
    other: []f32,
    out: []f32,
    work: []f32,

    fn of(buffer: []f32) Scratch {
        const n = buffer.len / 8;
        var s: Scratch = undefined;
        inline for (comptime std.meta.fieldNames(Scratch), 0..) |name, i| @field(s, name) = buffer[i * n ..][0..n];
        return s;
    }
};

/// Logarithms of the average over squares of `Layers.scale` pixels.
fn reduce(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize) !Plane {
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
fn box(in: []const f32, out: []f32, tmp: []f32, w: usize, h: usize, r: usize) void {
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
fn smooth(v: []const f32, p: []const f32, t: Scratch, out: []f32, w: usize, h: usize, r: usize, eps: f32) void {
    box(v, t.mean, t.tmp, w, h, r);
    box(p, t.mean_p, t.tmp, w, h, r);
    for (t.a, v) |*o, x| o.* = x * x;
    box(t.a, t.a, t.tmp, w, h, r);
    for (t.b, v, p) |*o, x, y| o.* = x * y;
    box(t.b, t.b, t.tmp, w, h, r);
    for (t.a, t.b, t.mean, t.mean_p) |*a, *b, m, mp| {
        const k = (b.* - m * mp) / (@max(a.* - m * m, 0) + eps);
        a.* = k;
        b.* = mp - k * m;
    }
    box(t.a, t.a, t.tmp, w, h, r);
    box(t.b, t.b, t.tmp, w, h, r);
    for (out, t.a, t.b, v) |*o, a, b, x| o.* = a * x + b;
}

/// The largest or smallest value in a square of 2r+1. `out` may be `in`.
fn extreme(in: []const f32, out: []f32, tmp: []f32, w: usize, h: usize, r: usize, largest: bool) void {
    const Job = struct {
        in: []const f32,
        out: []f32,
        w: usize,
        h: usize,
        r: usize,
        sign: f32,
        fn across(j: @This(), y0: usize, y1: usize) void {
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
    const sign: f32 = if (largest) 1 else -1;
    parallel.rows(h, Job{ .in = in, .out = tmp, .w = w, .h = h, .r = r, .sign = sign }, Job.across);
    parallel.rows(h, Job{ .in = tmp, .out = out, .w = w, .h = h, .r = r, .sign = sign }, Job.down);
}

/// How steep the picture is.
const Slope = struct {
    v: []const f32,
    out: []f32,
    w: usize,
    h: usize,
    fn run(s: Slope, y0: usize, y1: usize) void {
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

/// `sign` times the logarithm of each pixel less that of its surroundings.
fn compare(pixels: []const f16, w: usize, sigma: f32, sign: f32, out: []f16) void {
    var c: Compare = .{ .pixels = pixels, .w = w, .h = pixels.len / w, .sign = sign, .out = out };
    c.reach = @intFromFloat(@ceil(std.math.clamp(sigma, 0.3, widest) * 2.7));
    var sum: f32 = 0;
    const s = std.math.clamp(sigma, 0.3, widest);
    for (c.kernel[0 .. 2 * c.reach + 1], 0..) |*k, i| {
        const d = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(c.reach));
        k.* = @exp(-d * d / (2 * s * s));
        sum += k.*;
    }
    for (c.kernel[0 .. 2 * c.reach + 1]) |*k| k.* /= sum;
    parallel.rows(c.h, c, Compare.run);
}

const Compare = struct {
    pixels: []const f16,
    w: usize,
    h: usize,
    sign: f32,
    out: []f16,
    reach: usize = 0,
    kernel: [2 * 19 + 1]f32 = undefined,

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

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// Half dense, half thin, with grain.
fn step(gpa: std.mem.Allocator, w: usize, h: usize) ![]f16 {
    const pixels = try gpa.alloc(f16, w * h);
    var random: std.Random.DefaultPrng = .init(1);
    for (pixels, 0..) |*p, i| p.* = @floatCast(@as(f32, if (i % w < w / 2) 0.05 else 0.2) * (1 + 0.04 * (random.random().float(f32) - 0.5)));
    return pixels;
}

test "sharpening steepens contours, and masking spares the rest" {
    const gpa = testing.allocator;
    const w = 240;
    const pixels = try step(gpa, w, 160);
    defer gpa.free(pixels);
    var l: Layers = .{ .gpa = gpa };
    defer l.deinit();
    const did = try l.update(pixels, w, .{ .any = true, .sharpen = 1.5, .blur = 20 }, false);
    try testing.expect(did.bands and did.fine and did.soft);
    try testing.expectEqual(Layers.Changed{}, try l.update(pixels, w, l.have, false));
    const m: Mix = .{ .sharpen = 1 };
    const s: Shape = .{ .masking = 0.5 };
    const at = struct {
        fn at(q: *const Layers, p: []const f16, x: usize, mix: Mix, shape: Shape) [2]f32 {
            const i = 80 * w + x;
            const v = @log2(@as(f32, p[i]));
            return .{ v, apply(v, mix, shape, q.sample(.{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = 80.5 })) };
        }
    }.at;
    const thin = at(&l, pixels, 120, m, s);
    const dense = at(&l, pixels, 119, m, s);
    try testing.expect(thin[1] > thin[0] + 0.3 and dense[1] < dense[0] - 0.3);
    const plain = at(&l, pixels, 30, m, s);
    try testing.expectApproxEqAbs(plain[0], plain[1], 1e-4);
    // A wide blur mixes the sides where they meet, and only there.
    const soft = at(&l, pixels, 119, .{ .blur = 1 }, .{});
    try testing.expectApproxEqAbs(@log2(0.1), soft[1], 0.15);
    const far = at(&l, pixels, 20, .{ .blur = 1 }, .{});
    try testing.expectApproxEqAbs(@log2(0.05), far[1], 0.02);
    const kept = at(&l, pixels, 119, .{ .blur = 1 }, .{ .keep_edges = 1 });
    try testing.expectApproxEqAbs(kept[0], kept[1], 0.05);
    _ = try l.update(pixels, w, .{ .any = true }, false);
    try testing.expect(l.fine.len == 0 and l.soft.len == 0);
}

test "a narrow and a wide blur agree where they meet" {
    const gpa = testing.allocator;
    const w = 400;
    const pixels = try step(gpa, w, 120);
    defer gpa.free(pixels);
    var a: Layers = .{ .gpa = gpa };
    defer a.deinit();
    _ = try a.update(pixels, w, .{ .any = true, .blur = widest }, false);
    var b: Layers = .{ .gpa = gpa };
    defer b.deinit();
    _ = try b.update(pixels, w, .{ .any = true, .blur = widest + 0.01 }, false);
    for (a.soft, b.soft) |x, y| try testing.expectApproxEqAbs(x, y, 0.3); // the average of logarithms is another at a contour
}

test "dehaze takes out an even veil and leaves white alone" {
    const gpa = testing.allocator;
    const w = 400;
    for ([_]bool{ true, false }) |invert| {
        const s: Shape = .init(.{}, invert, -0.5, 1.5);
        const pixels = try gpa.alloc(f16, w * 300);
        defer gpa.free(pixels);
        // Stripes from 0.4 to 1 on one side, where there is haze, and 0 to 1.
        for (pixels, 0..) |*p, i| {
            const on: f32 = @floatFromInt(i / 8 % 2);
            p.* = @floatCast(@exp2(s.lightOf(if (i % w < w / 2) 0.4 + 0.6 * on else 0.02 + 0.98 * on)));
        }
        var l: Layers = .{ .gpa = gpa };
        defer l.deinit();
        _ = try l.update(pixels, w, .{ .any = true, .invert = invert }, false);
        const m: Mix = .{ .dehaze = 1 };
        const toned = struct {
            fn toned(q: *const Layers, sh: Shape, mix: Mix, x: f32, t: f32) f32 {
                return sh.toneOf(apply(sh.lightOf(t), mix, sh, q.sample(.{ .x = x, .y = 150 })));
            }
        }.toned;
        try testing.expect(toned(&l, s, m, 60, 0.4) < 0.2);
        try testing.expectApproxEqAbs(1, toned(&l, s, m, 60, 1), 0.01);
        try testing.expectApproxEqAbs(0.02, toned(&l, s, m, 340, 0.02), 0.04);
        try testing.expect(toned(&l, s, .{ .dehaze = -1 }, 340, 0.02) > 0.3);
    }
}

test "clarity raises contrast between areas without a halo at strong contours" {
    const gpa = testing.allocator;
    const w = 800;
    const pixels = try gpa.alloc(f16, w * 600);
    defer gpa.free(pixels);
    // Soft waves on the left, one strong contour on the right.
    for (pixels, 0..) |*p, i| {
        const x: f32 = @floatFromInt(i % w);
        p.* = @floatCast(@exp2(if (x < 500) -3 + 0.2 * @sin(x / 9) else if (x < 650) @as(f32, -3) else -6));
    }
    var l: Layers = .{ .gpa = gpa };
    defer l.deinit();
    _ = try l.update(pixels, w, .{ .any = true }, false);
    var most: f32 = 0;
    for (100..400) |x| most = @max(most, @abs(l.sample(.{ .x = @floatFromInt(x), .y = 300 }).clarity));
    try testing.expect(most > 0.05);
    for (600..700) |x| try testing.expect(@abs(l.sample(.{ .x = @floatFromInt(x), .y = 300 }).clarity) < 0.2);
    // Nothing happens with everything at zero.
    try testing.expectEqual(@as(f32, -2.5), apply(-2.5, .{}, .{}, l.sample(.{ .x = 640, .y = 300 })));
}
