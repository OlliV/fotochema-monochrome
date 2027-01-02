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
/// What is shared with the GPU.
const gpu = @import("c");
const Vec = @import("../../core/geometry/geometry.zig").Vec;
const simd = @import("../../core/simd.zig");
const Layers = @import("layers.zig").Layers;
const InColors = @import("in_colors.zig").InColors;
const filters = @import("filters.zig");
const Bell = @import("filters.zig").Bell;
const ExtremeJob = @import("filters.zig").ExtremeJob;
const Plane = @import("filters.zig").Plane;
const Scratch = @import("filters.zig").Scratch;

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
    fn toneOfLanes(s: Shape, l: simd.F) simd.F {
        return if (s.invert) (simd.splat(s.base) - l) / simd.splat(s.range) else simd.exp2((l - simd.splat(s.base)) / simd.splat(2.2));
    }
    fn lightOfLanes(s: Shape, x: simd.F) simd.F {
        return if (s.invert) simd.splat(s.base) - x * simd.splat(s.range) else simd.splat(s.base) + simd.splat(2.2) * simd.log2(@max(x, simd.splat(1e-3)));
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

// The same for several pixels at once, for exports. `applyLanes` must do what
// `apply` does, step by step; the tests check it.

pub const MixLanes = struct {
    sharpen: simd.F,
    blur: simd.F,
    texture: simd.F,
    clarity: simd.F,
    dehaze: simd.F,

    pub fn of(m: Mix) MixLanes {
        var r: MixLanes = undefined;
        inline for (comptime std.meta.fieldNames(Mix)) |name| @field(r, name) = @splat(@field(m, name));
        return r;
    }
    pub fn isNone(m: MixLanes) simd.B {
        const zero: simd.F = @splat(0);
        return (m.sharpen == zero) & (m.blur == zero) & (m.texture == zero) & (m.clarity == zero) & (m.dehaze == zero);
    }
    pub fn add(m: *MixLanes, other: Mix, k: simd.F) void {
        inline for (comptime std.meta.fieldNames(Mix)) |name| @field(m, name) += k * @as(simd.F, @splat(@field(other, name)));
    }
};

pub const SampleLanes = struct {
    texture: simd.F = @splat(0),
    clarity: simd.F = @splat(0),
    veil: simd.F = @splat(0),
    edge: simd.F = @splat(0),
    fine: simd.F = @splat(0),
    soft: simd.F = @splat(0),
};

pub fn applyLanes(l: simd.F, m: MixLanes, s: Shape, at: SampleLanes) simd.F {
    const sp = simd.splat;
    const zero = sp(0);
    var v = l;
    v += simd.clamp(m.blur, 0, 1) * (sp(1) - sp(s.keep_edges) * rampLanes(at.edge, 0.06, 0.4)) * at.soft;
    const contour = rampLanes(at.edge, 0.15 * s.masking, 0.02 + 0.7 * s.masking);
    v += @select(f32, m.sharpen > zero, simd.clamp(sp(2) * m.sharpen * at.fine * contour, -0.8, 0.8), @max(m.sharpen, sp(-1)) * at.fine);
    v += at.texture * @select(f32, m.texture > zero, sp(1.6) * m.texture, @max(m.texture, sp(-1)));
    const off = sp(2) * s.toneOfLanes(l) - sp(1);
    v += at.clarity * @select(f32, m.clarity > zero, sp(1.2) * m.clarity, sp(0.9) * @max(m.clarity, sp(-1))) * @max(zero, sp(1) - off * off * off * off);
    const hazy = m.dehaze != zero;
    if (@reduce(.Or, hazy)) {
        const haze = @select(f32, m.dehaze > zero, @min(m.dehaze, sp(1)) * sp(0.85) * simd.clamp(s.toneOfLanes(at.veil), 0, 0.85), sp(0.5) * m.dehaze);
        v = @select(f32, hazy, s.lightOfLanes((s.toneOfLanes(v) - haze) / (sp(1) - haze)), v);
    }
    return v;
}

fn rampLanes(x: simd.F, from: f32, to: f32) simd.F {
    const t = simd.clamp((x - simd.splat(from)) / simd.splat(to - from), 0, 1);
    return t * t * (simd.splat(3) - simd.splat(2) * t);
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
        const plane = try filters.reduce(gpa, pixels, src_w);
        return .finish(gpa, plane, Layers.scale);
    }

    /// From a picture that is small already, `src_w` being the width of the
    /// scan it stands for.
    pub fn fromSmall(gpa: std.mem.Allocator, data: []const f32, w: usize, src_w: f32) !Guide {
        const logs = try gpa.alloc(f32, data.len);
        for (logs, data) |*o, v| o.* = @log2(@max(v, filters.darkest));
        return .finish(gpa, .{ .data = logs, .w = w, .h = data.len / w }, src_w / @as(f32, @floatFromInt(w)));
    }

    /// Takes over `plane`.
    fn finish(gpa: std.mem.Allocator, plane: Plane, factor: f32) !Guide {
        errdefer gpa.free(plane.data);
        try evenOut(gpa, plane.data, plane.w, plane.h, 0.04);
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

    /// Between the samples, as the GPU does it.
    pub fn sample(g: *const Guide, p: Vec) f32 {
        const x = std.math.clamp(p.x / g.factor - 0.5, 0, @as(f32, @floatFromInt(g.w - 1)));
        const y = std.math.clamp(p.y / g.factor - 0.5, 0, @as(f32, @floatFromInt(g.h - 1)));
        const x0: usize = @intFromFloat(x);
        const y0: usize = @intFromFloat(y);
        const x1 = @min(x0 + 1, g.w - 1);
        const y1 = @min(y0 + 1, g.h - 1);
        const fx = x - @floor(x);
        const upper = std.math.lerp(g.data[y0 * g.w + x0], g.data[y0 * g.w + x1], fx);
        const lower = std.math.lerp(g.data[y1 * g.w + x0], g.data[y1 * g.w + x1], fx);
        return std.math.lerp(upper, lower, y - @floor(y));
    }
};

/// Takes grain and fine detail off a small picture, but leaves contours. What
/// varies by less than `eps`, squared, counts as detail.
pub fn evenOut(gpa: std.mem.Allocator, data: []f32, w: usize, h: usize, eps: f32) !void {
    const buffer = try gpa.alloc(f32, 8 * data.len);
    defer gpa.free(buffer);
    const t = Scratch.of(buffer);
    const long: f32 = @floatFromInt(@max(w, h));
    filters.smooth(data, data, t, t.out, w, h, @max(1, @as(usize, @intFromFloat(@round(long * 0.003)))), eps);
    @memcpy(data, t.out);
}

/// How far around a place haze is looked for, for a picture this long.
pub fn veilSize(long: f32) usize {
    return @max(2, @as(usize, @intFromFloat(@round(long * 0.008))));
}

/// How the GPU makes `fine`, or `soft`, for the screen: the same as `update` does, but much
/// sooner, and where it is needed. `weights` are how much each channel counts, and the
/// light of a pixel counts up to `full` in each.
pub fn recipe(which: enum { fine, soft }, weights: [3]f32, radius: f32, full: f32) gpu.FcLayerRecipe {
    var out: gpu.FcLayerRecipe = .{ .weights = weights ++ .{if (which == .fine) @as(f32, 1) else -1}, .full = full, .reach = 0, .box = 0, .pad = 0, .bell = @splat(0) };
    // Sharpening never has a wide one.
    if (which == .soft and radius > filters.widest) {
        out.box = @floatFromInt(filters.boxOf(radius));
    } else {
        const bell: Bell = .of(radius);
        out.reach = @floatFromInt(bell.reach);
        @memcpy(out.bell[0..bell.kernel.len], &bell.kernel);
    }
    return out;
}

/// More than half floats can hold, for `full` where everything counts.
pub const all_light = 1e6;

/// The weights of one channel, or of a picture in monochrome, which has only the first.
pub fn only(channel: usize) [3]f32 {
    var out: [3]f32 = @splat(0);
    out[channel] = 1;
    return out;
}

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

test "sharpening in color leaves the colors, and a blur softens each of them" {
    const gpa = testing.allocator;
    const w = 256;
    const h = 64;
    const grey = try step(gpa, w, h);
    defer gpa.free(grey);
    // Twice as much red as green, and blue that has its edge somewhere else.
    var planes: [3][]f16 = undefined;
    for (&planes, [_]f32{ 2, 1, 1 }, 0..) |*p, much, k| {
        p.* = try gpa.alloc(f16, w * h);
        for (p.*, grey, 0..) |*o, v, i| o.* = if (k == 2) (if (i % w < w / 4) 0.1 else 0.3) else @floatCast(much * @as(f32, v));
    }
    defer for (planes) |p| gpa.free(p);
    var l: InColors = .init(gpa);
    defer l.deinit();
    const d: Detail = .{ .masking = 0, .blur_radius = 4 };
    var need: Need = .{};
    need.include(d, .{ .sharpen = 1, .blur = 1 });
    const did = try l.update(planes, 1e6, w, need, null, true);
    try testing.expect(did.soft and did.base.fine);
    try testing.expect(!(try l.update(planes, 1e6, w, need, null, false)).soft); // there already
    const y = 30;
    for ([_]usize{ w / 2 - 8, w / 2, w / 4 - 8, w / 4 }) |x| {
        var before: [3]simd.F = undefined;
        for (&before, planes) |*v, p| inline for (0..simd.n) |k| {
            v[k] = p[y * w + x + k];
        };
        var sharper = before;
        l.change(&sharper, .of(.{ .sharpen = 1 }), InColors.shapeOf(d), &.{}, 1e6, x, y, 1);
        for (0..simd.n) |i| for (1..3) |k| {
            try testing.expectApproxEqRel(@as([simd.n]f32, before[k] / before[0])[i], @as([simd.n]f32, sharper[k] / sharper[0])[i], 1e-4);
        };
        var softer = before;
        l.change(&softer, .of(.{ .blur = 1 }), InColors.shapeOf(d), &.{}, 1e6, x, y, 1);
        // Only what has its edge here changes much.
        const at_blue = x < w / 2 - 8;
        const by: [3]f32 = .{ @reduce(.Max, @abs(softer[0] / before[0] - simd.splat(1))), @reduce(.Max, @abs(softer[1] / before[1] - simd.splat(1))), @reduce(.Max, @abs(softer[2] / before[2] - simd.splat(1))) };
        for (by, 0..) |much, k| try testing.expect((much > 0.15) == ((k == 2) == at_blue));
    }
}

test "in color, clarity leaves the colors, and dehaze takes out a grey veil but no blue sky" {
    const gpa = testing.allocator;
    const w = 256;
    const h = 128;
    const d: Detail = .{};
    const t: InColors.Tones = .{};
    // Two colors in patches, and what a grey veil makes of them.
    const colors = [2][3]f32{ .{ 0.6, 0.3, 0.05 }, .{ 0.02, 0.2, 0.5 } };
    const haze = 0.3;
    var planes: [3][]f32 = undefined;
    var veiled: [3][]f32 = undefined;
    for (&planes, &veiled, 0..) |*p, *q, k| {
        p.* = try gpa.alloc(f32, w * h);
        q.* = try gpa.alloc(f32, w * h);
        for (p.*, q.*, 0..) |*o, *u, i| {
            const tone = colors[(i % w / 6 + i / w / 6) % 2][k];
            o.* = std.math.pow(f32, tone, 2.2);
            u.* = std.math.pow(f32, haze + tone * (1 - haze), 2.2);
        }
    }
    defer for (planes, veiled) |p, q| {
        gpa.free(p);
        gpa.free(q);
    };
    const x = 100;
    const y = 60;
    for ([_][3][]f32{ planes, veiled }, [_]bool{ false, true }) |some, hazy| {
        var l: InColors = try .fromSmall(gpa, .{ some[0], some[1], some[2] }, 1, w, w, t);
        defer l.deinit();
        var before: [3]simd.F = undefined;
        for (&before, some) |*v, p| v.* = p[y * w + x ..][0..simd.n].*;
        var clearer = before;
        l.change(&clearer, .of(.{ .clarity = 1, .texture = 0.5 }), InColors.shapeOf(d), &t, 1, x, y, 1);
        for (0..simd.n) |i| for (1..3) |k| {
            const was = @as([simd.n]f32, before[k] / before[0])[i];
            const is = @as([simd.n]f32, clearer[k] / clearer[0])[i];
            // Unless a channel got as light as it can.
            if (@as([simd.n]f32, clearer[0])[i] < 1 and @as([simd.n]f32, clearer[k])[i] < 1) try testing.expectApproxEqRel(was, is, 1e-4);
        };
        var dry = before;
        l.change(&dry, .of(.{ .dehaze = 1 }), InColors.shapeOf(d), &t, 1, x, y, 1);
        for (0..simd.n) |i| for (0..3) |k| {
            const clean = planes[k][y * w + x + i];
            const is = std.math.pow(f32, @as([simd.n]f32, dry[k])[i], 1.0 / 2.2);
            const from = std.math.pow(f32, @as([simd.n]f32, before[k])[i], 1.0 / 2.2);
            const want = std.math.pow(f32, clean, 1.0 / 2.2);
            if (hazy) {
                // Most of the way back to the color without it.
                try testing.expect(@abs(is - want) < 0.35 * @abs(from - want) + 0.01);
                // The darkest of the colors is 0.05, and 0.85 of that may pass for haze.
            } else try testing.expectApproxEqAbs(want, is, 0.05 * 0.85 + 0.002);
        };
    }
}

test "blurring where the sensor was full leaves no colored glow" {
    const gpa = testing.allocator;
    const w = 128;
    const h = 32;
    // White balance has made red twice as strong, but only green says how light it is.
    var planes: [3][]f16 = undefined;
    for (&planes, [_]f16{ 2, 1, 1.5 }) |*p, much| {
        p.* = try gpa.alloc(f16, w * h);
        for (p.*, 0..) |*o, i| o.* = if (i % w < w / 2) 0.05 else much;
    }
    defer for (planes) |p| gpa.free(p);
    for ([_]f32{ 4, 20 }) |radius| {
        var l: InColors = .init(gpa);
        defer l.deinit();
        const d: Detail = .{ .blur_radius = radius };
        var need: Need = .{};
        need.include(d, .{ .blur = 1 });
        _ = try l.update(planes, 1, w, need, null, true);
        for (0..w / simd.n) |i| {
            var v: [3]simd.F = undefined;
            for (&v, planes) |*o, p| inline for (0..simd.n) |k| {
                o[k] = p[8 * w + i * simd.n + k];
            };
            l.change(&v, .of(.{ .blur = 1 }), InColors.shapeOf(d), &.{}, 1, i * simd.n, 8, 1);
            for (0..simd.n) |k| for (1..3) |other| {
                try testing.expectApproxEqAbs(@as([simd.n]f32, v[0])[k], @as([simd.n]f32, v[other])[k], 1e-3);
            };
        }
    }
}

test "the GPU makes the same layers for the screen" {
    const gpa = testing.allocator;
    // No multiple of the scale, so that the ends count.
    const w = 151;
    const h = 97;
    const shaders = @import("../../platform/shaders.zig").source;
    var random: std.Random.DefaultPrng = .init(5);
    var planes: [3][]f16 = undefined;
    for (&planes, 0..) |*p, k| {
        p.* = try gpa.alloc(f16, w * h);
        // Stripes that are elsewhere in each color, with noise, some of it black.
        for (p.*, 0..) |*o, i| o.* = @floatCast(@max(0, (if ((i % w + i / w + 9 * k) % 40 < 20) @as(f32, 0.02) else 1.3) * (random.random().float(f32) * 1.1 - 0.05)));
    }
    defer for (planes) |p| gpa.free(p);
    const out = try gpa.alloc(f16, w * h);
    defer gpa.free(out);
    const pointers: [3]?*const anyopaque = .{ planes[0].ptr, planes[1].ptr, planes[2].ptr };
    const full = 0.9;
    for ([_][2]f32{ .{ 0.5, 0.5 }, .{ 1.5, 4 }, .{ 5, 7 }, .{ 2, 7.5 }, .{ 2, 60 } }) |radii| {
        // In monochrome, where all light counts.
        var mono: Layers = .{ .gpa = gpa };
        defer mono.deinit();
        _ = try mono.update(planes[0], w, .{ .any = true, .sharpen = radii[0], .blur = radii[1] }, true);
        for ([_]gpu.FcLayerRecipe{ recipe(.fine, only(0), radii[0], all_light), recipe(.soft, only(0), radii[1], all_light) }, [_][]f16{ mono.fine, mono.soft }) |how, wanted| {
            switch (gpu.fc_test_layer(shaders, &how, &pointers, w, h, out.ptr)) {
                0 => {},
                1 => return error.SkipZigTest,
                else => return error.Shader,
            }
            for (wanted, out) |want, got| try testing.expectApproxEqAbs(@as(f32, want), @as(f32, got), @max(0.01, @abs(@as(f32, want)) / 500));
        }
        var l: InColors = .init(gpa);
        defer l.deinit();
        _ = try l.update(planes, full, w, .{ .any = true, .sharpen = radii[0], .blur = radii[1] }, null, true);
        for ([_]?usize{ null, 0, 1, 2 }) |channel| {
            const how = if (channel) |k| recipe(.soft, only(k), radii[1], full) else recipe(.fine, InColors.light, radii[0], full);
            switch (gpu.fc_test_layer(shaders, &how, &pointers, w, h, out.ptr)) {
                0 => {},
                1 => return error.SkipZigTest, // where tests run without a GPU
                else => return error.Shader,
            }
            // A hundredth of a stop can't be seen. The CPU rounds to half floats on the way,
            // which are coarser for the large differences that only black makes.
            for (if (channel) |k| l.soft[k] else l.base.fine, out) |want, got| try testing.expectApproxEqAbs(@as(f32, want), @as(f32, got), @max(0.01, @abs(@as(f32, want)) / 500));
        }
    }
}

test "a narrow and a wide blur agree where they meet" {
    const gpa = testing.allocator;
    const w = 400;
    const pixels = try step(gpa, w, 120);
    defer gpa.free(pixels);
    var a: Layers = .{ .gpa = gpa };
    defer a.deinit();
    _ = try a.update(pixels, w, .{ .any = true, .blur = filters.widest }, false);
    var b: Layers = .{ .gpa = gpa };
    defer b.deinit();
    _ = try b.update(pixels, w, .{ .any = true, .blur = filters.widest + 0.01 }, false);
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

test "detail for several pixels at once is what it is for one at a time" {
    var prng: std.Random.DefaultPrng = .init(9);
    const r = prng.random();
    const fields = comptime std.meta.fieldNames(Sample);
    for (0..3000) |round| {
        const shape: Shape = .init(.{ .masking = r.float(f32), .keep_edges = r.float(f32) }, round % 2 == 0, -0.5 - r.float(f32), 0.5 + r.float(f32));
        var l: [simd.n]f32 = undefined;
        var mixes: [simd.n]Mix = undefined;
        var samples: [simd.n]Sample = undefined;
        for (&l, &mixes, &samples) |*a, *m, *s| {
            a.* = -1 - 6 * r.float(f32);
            inline for (comptime std.meta.fieldNames(Mix)) |name| @field(m, name) = if (r.uintLessThan(u8, 3) == 0) 0 else 3 * r.float(f32) - 1.5;
            inline for (fields) |name| @field(s, name) = r.floatNorm(f32) * 0.3;
            s.veil = -1 - 6 * r.float(f32);
            s.edge = r.float(f32);
        }
        var m: MixLanes = .of(.{});
        var s: SampleLanes = .{};
        inline for (0..simd.n) |k| {
            inline for (comptime std.meta.fieldNames(Mix)) |name| @field(m, name)[k] = @field(mixes[k], name);
            inline for (fields) |name| @field(s, name)[k] = @field(samples[k], name);
        }
        const v: [simd.n]f32 = applyLanes(l, m, shape, s);
        for (l, mixes, samples, v) |a, mix, sample, got| try std.testing.expect(simd.same(apply(a, mix, shape, sample), got));
    }
}

test "the largest in each window, quickly, is what going through it finds" {
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(4);
    const r = prng.random();
    for ([_][3]usize{ .{ 37, 5, 3 }, .{ 7, 3, 4 }, .{ 64, 9, 1 }, .{ 50, 2, 17 }, .{ 1, 1, 2 } }) |c| {
        const w = c[0];
        const h = c[1];
        const in = try gpa.alloc(f32, w * h);
        defer gpa.free(in);
        for (in) |*v| v.* = switch (r.uintLessThan(u8, 4)) {
            0 => 0,
            1 => -0.0,
            else => r.floatNorm(f32),
        };
        for ([_]f32{ 1, -1 }) |sign| {
            const quick = try gpa.alloc(f32, w * h);
            defer gpa.free(quick);
            const slow = try gpa.alloc(f32, w * h);
            defer gpa.free(slow);
            ExtremeJob.across(filters.extremeJob(in, quick, w, h, c[2], sign), 0, h);
            ExtremeJob.slowly(filters.extremeJob(in, slow, w, h, c[2], sign), 0, h);
            for (quick, slow) |a, b| try std.testing.expect(simd.same(a, b));
        }
    }
}
