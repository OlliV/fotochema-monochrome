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
const parallel = @import("../parallel.zig");
const Vec = @import("frame/geometry.zig").Vec;
const simd = @import("../simd.zig");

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
                try soften(l.gpa, plane, pixels, src_w, need.blur, l.soft);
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

    /// `sample` along a row, at `x` and `y`.
    pub fn sampleLanes(l: *const Layers, x: simd.F, y: f32) SampleLanes {
        var r: SampleLanes = .{};
        if (l.bands.len == 0) return r;
        inline for (0..simd.n) |k| {
            const s = l.sample(.{ .x = x[k], .y = y });
            inline for (comptime std.meta.fieldNames(Sample)) |name| @field(r, name)[k] = @field(s, name);
        }
        return r;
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
        const around = veilSize(long);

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

/// The same for a picture in colour. How much sharper a place gets goes by
/// how light it is, and is the same for all three colours, or contours would get
/// coloured fringes and the noise of blue would grow. Texture and clarity are alike. But a
/// blur takes each colour for itself, or colours would stay sharp in soft tones, and
/// haze is the same grey in all three, which weakens colours until it is taken away.
pub const InColors = struct {
    gpa: std.mem.Allocator,
    /// Of how light it is, without `soft`.
    base: Layers,
    soft: [3][]f16 = @splat(&.{}),
    /// The radius `soft` was made for, 0 if it isn't there.
    blur: f32 = 0,
    /// What the veil was made for, if it was. It is a tone here, not light.
    tones: ?Tones = null,

    /// From black to white in the picture, for each channel of the scan on its own,
    /// so that the mask of a negative is no colour. As in `Shape`.
    pub const Tones = struct {
        invert: bool = false,
        base: [3]f32 = @splat(0),
        range: [3]f32 = @splat(1),

        pub fn of(t: *const Tones, k: usize, l: simd.F) simd.F {
            return if (t.invert) (simd.splat(t.base[k]) - l) / simd.splat(t.range[k]) else simd.exp2((l - simd.splat(t.base[k])) / simd.splat(2.2));
        }
        fn lightOf(t: *const Tones, k: usize, x: simd.F) simd.F {
            return if (t.invert) simd.splat(t.base[k]) - x * simd.splat(t.range[k]) else simd.splat(t.base[k]) + simd.splat(2.2) * simd.log2(@max(x, simd.splat(1e-3)));
        }
    };

    /// How much each channel counts for how light something is.
    pub const light = [3]f32{ 0.25, 0.5, 0.25 };

    pub const Changed = struct { base: Layers.Changed = .{}, soft: bool = false };

    pub fn init(gpa: std.mem.Allocator) InColors {
        return .{ .gpa = gpa, .base = .{ .gpa = gpa } };
    }
    pub fn deinit(l: *InColors) void {
        l.base.deinit();
        l.dropSoft();
        l.tones = null;
    }
    fn dropSoft(l: *InColors) void {
        for (&l.soft) |*s| {
            l.gpa.free(s.*);
            s.* = &.{};
        }
        l.blur = 0;
    }

    /// As `Layers.update`. Nothing in the planes counts as more than `full`: where the
    /// sensor was, one colour may seem to have more light than the others, and a blur
    /// would spread that around as a coloured glow. `tones` is for taking away haze, null if
    /// that isn't needed.
    pub fn update(l: *InColors, planes: [3][]const f16, full: f32, w: usize, need: Need, tones: ?Tones, again: bool) !Changed {
        var did: Changed = .{};
        if (!need.any) {
            l.deinit();
            return did;
        }
        errdefer l.deinit();
        const pages = std.heap.page_allocator;
        // Only the veil would be another if it weren't inverted, and that is made below.
        const plain: Need = .{ .any = true, .invert = true, .sharpen = need.sharpen };
        const softer = need.blur > 0 and (again or l.blur != need.blur);
        if (need.blur == 0) l.dropSoft();
        const other = again or l.base.src_w != w or !std.meta.eql(l.base.have, plain);
        defer if (tones == null) {
            l.tones = null;
        };
        const veiled = tones != null and (other or l.tones == null or !std.meta.eql(l.tones.?, tones.?));
        if (!other and !softer and !veiled) return did;
        const plane = try pages.alloc(f16, planes[0].len);
        defer pages.free(plane);
        const h = plane.len / w;
        if (other) {
            parallel.rows(h, Capped{ .in = planes, .weights = light, .full = full, .w = w, .out = plane }, Capped.run);
            did.base = try l.base.update(plane, w, plain, again);
        }
        if (softer) {
            l.blur = 0; // in case this fails halfway
            for (&l.soft, 0..) |*out, k| {
                if (out.len != plane.len) {
                    l.gpa.free(out.*);
                    out.* = &.{};
                    out.* = try l.gpa.alloc(f16, plane.len);
                }
                parallel.rows(h, Capped{ .in = planes, .weights = only(k), .full = full, .w = w, .out = plane }, Capped.run);
                if (need.blur > widest) {
                    const small = try reduce(l.gpa, plane, w);
                    defer l.gpa.free(small.data);
                    try soften(l.gpa, small, plane, w, need.blur, out.*);
                } else compare(plane, w, need.blur, -1, out.*);
            }
            l.blur = need.blur;
            did.soft = true;
        }
        if (veiled) {
            l.tones = null;
            var small: [3]Plane = undefined;
            var made: usize = 0;
            defer for (small[0..made]) |p| l.gpa.free(p.data);
            for (&small, planes) |*p, all| {
                p.* = try reduce(l.gpa, all, w);
                made += 1;
                for (p.data) |*v| v.* = @min(v.*, @log2(full));
            }
            const all = try l.gpa.alloc(f32, small[0].data.len);
            defer l.gpa.free(all);
            const each: [3][]f32 = .{ small[0].data, small[1].data, small[2].data };
            together(each, all);
            try l.findVeil(each, all, tones.?);
            did.base.bands = true;
        }
        return did;
    }

    /// Only the coarse layers, from a picture that is small already, as `Layers.fromSmall`.
    pub fn fromSmall(gpa: std.mem.Allocator, planes: [3][]const f32, full: f32, w: usize, src_w: f32, tones: ?Tones) !InColors {
        const n = planes[0].len;
        const logs = try gpa.alloc(f32, 4 * n);
        defer gpa.free(logs);
        const each: [3][]f32 = .{ logs[0..n], logs[n..][0..n], logs[2 * n ..][0..n] };
        for (each, planes) |to, plane| for (to, plane) |*o, v| {
            o.* = @log2(std.math.clamp(v, darkest, full));
        };
        const all = logs[3 * n ..];
        together(each, all);
        var l: InColors = .init(gpa);
        errdefer l.deinit();
        l.base.factor = src_w / @as(f32, @floatFromInt(w));
        try l.base.split(.{ .data = all, .w = w, .h = n / w }, true);
        if (tones) |t| try l.findVeil(each, all, t);
        return l;
    }

    /// How light three planes of logarithms are together.
    fn together(planes: [3][]const f32, out: []f32) void {
        for (out, planes[0], planes[1], planes[2]) |*o, r, g, b| {
            o.* = @log2(light[0] * @exp2(r) + light[1] * @exp2(g) + light[2] * @exp2(b));
        }
    }

    /// Replaces the veil of `base` by one in tones. Haze is grey, so it can be no lighter
    /// than the darkest of the three colours: a blue sky is none, though it is light.
    fn findVeil(l: *InColors, planes: [3][]const f32, all: []const f32, tones: Tones) !void {
        const b = &l.base;
        const n = all.len;
        const buffer = try l.gpa.alloc(f32, 9 * n);
        defer l.gpa.free(buffer);
        const t = Scratch.of(buffer[0 .. 8 * n]);
        const dark = buffer[8 * n ..];
        for (dark, planes[0], planes[1], planes[2]) |*o, red, green, blue| {
            o.* = std.math.inf(f32);
            for ([3]f32{ red, green, blue }, 0..) |v, k| o.* = @min(o.*, tones.of(k, simd.splat(v))[0]);
        }
        const long: f32 = @floatFromInt(@max(b.w, b.h));
        const around = veilSize(long);
        extreme(dark, t.other, t.tmp, b.w, b.h, around, false);
        extreme(t.other, t.other, t.tmp, b.w, b.h, around, true);
        smooth(all, t.other, t, t.out, b.w, b.h, 3 * around, 0.08);
        for (b.bands, t.out) |*o, v| o[2] = @floatCast(v);
        l.tones = tones;
    }

    /// Changes eight pixels of a row, from `x` on, of a picture with `factor` source pixels
    /// to each.
    pub fn change(l: *const InColors, v: *[3]simd.F, m: MixLanes, s: Shape, t: *const Tones, full: f32, x: usize, y: usize, factor: f32) void {
        const at = l.base.sampleLanes(simd.middles(x) * simd.splat(factor), (@as(f32, @floatFromInt(y)) + 0.5) * factor);
        var softer: [3]simd.F = @splat(@splat(0));
        const i = y * l.base.src_w + x;
        for (&softer, l.soft) |*o, soft| if (soft.len > 0) inline for (0..simd.n) |k| {
            o[k] = if (x + k < l.base.src_w) soft[i + k] else 0;
        };
        applyTo(v, m, s, t, full, at, softer);
    }

    /// Must match `color_detail` in shaders.metal.
    pub fn applyTo(v: *[3]simd.F, m: MixLanes, s: Shape, t: *const Tones, full: f32, sample: SampleLanes, soft: [3]simd.F) void {
        const sp = simd.splat;
        const zero = sp(0);
        const top = sp(full);
        var at = sample;
        // Contrast between areas follows below, as it goes by the tones of all three.
        var simple = m;
        simple.clarity = zero;
        simple.dehaze = zero;
        var stops: [3]simd.F = undefined;
        for (&stops, soft) |*o, one| {
            at.soft = one;
            o.* = applyLanes(zero, simple, s, at);
        }
        for (v) |*o| o.* = @min(top, o.*);
        const hazy = m.dehaze != zero;
        if (@reduce(.And, (m.clarity == zero) & (m.dehaze == zero))) {
            for (v, stops) |*o, more| o.* = @min(top, o.* * simd.exp2(more));
            return;
        }
        var logs: [3]simd.F = undefined;
        var tone = zero;
        for (&logs, v, 0..) |*o, one, k| {
            o.* = simd.log2(@max(one, sp(darkest)));
            tone += sp(light[k]) * t.of(k, o.*);
        }
        // Less at the ends, as in monochrome.
        const off = sp(2) * tone - sp(1);
        const more = at.clarity * @select(f32, m.clarity > zero, sp(1.2) * m.clarity, sp(0.9) * @max(m.clarity, sp(-1))) * @max(zero, sp(1) - off * off * off * off);
        const haze = @select(f32, m.dehaze > zero, @min(m.dehaze, sp(1)) * sp(0.85) * simd.clamp(at.veil, 0, 0.85), sp(0.5) * m.dehaze);
        for (v, logs, stops, 0..) |*o, log, stop, k| {
            const by = stop + more;
            const clear = t.lightOf(k, (t.of(k, log + by) - haze) / (sp(1) - haze));
            o.* = @min(top, @select(f32, hazy, simd.exp2(clear), o.* * simd.exp2(by)));
        }
    }

    /// Of masking and edges only.
    pub fn shapeOf(d: Detail) Shape {
        return .{ .masking = d.masking, .keep_edges = d.keep_edges, .invert = true, .base = 0, .range = 1 };
    }

    const Capped = struct {
        in: [3][]const f16,
        weights: [3]f32,
        full: f32,
        w: usize,
        out: []f16,
        fn run(j: @This(), y0: usize, y1: usize) void {
            const n = (y1 - y0) * j.w;
            const from = y0 * j.w;
            for (j.out[from..][0..n], j.in[0][from..][0..n], j.in[1][from..][0..n], j.in[2][from..][0..n]) |*o, r, g, b| {
                o.* = @floatCast(j.weights[0] * @min(j.full, @as(f32, r)) + j.weights[1] * @min(j.full, @as(f32, g)) + j.weights[2] * @min(j.full, @as(f32, b)));
            }
        }
    };
};

/// A wide blur of `pixels`, less the pixels, by way of `plane`, which is the same reduced
/// and is lost.
fn soften(gpa: std.mem.Allocator, plane: Plane, pixels: []const f16, w: usize, radius: f32, out: []f16) !void {
    const t = try gpa.alloc(f32, 2 * plane.data.len);
    defer gpa.free(t);
    // Three times even is nearly a bell curve.
    const r = boxOf(radius);
    for (0..3) |_| box(plane.data, plane.data, t[0..plane.data.len], plane.w, plane.h, r);
    parallel.rows(pixels.len / w, Enlarge{ .plane = plane, .pixels = pixels, .w = w, .out = out }, Enlarge.run);
}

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
    smooth(data, data, t, t.out, w, h, @max(1, @as(usize, @intFromFloat(@round(long * 0.003)))), eps);
    @memcpy(data, t.out);
}

const darkest = 1e-7;

/// How far around a place haze is looked for, for a picture this long.
fn veilSize(long: f32) usize {
    return @max(2, @as(usize, @intFromFloat(@round(long * 0.008))));
}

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
fn extreme(in: []const f32, out: []f32, tmp: []f32, w: usize, h: usize, r: usize, largest: bool) void {
    const sign: f32 = if (largest) 1 else -1;
    parallel.rows(h, extremeJob(in, tmp, w, h, r, sign), ExtremeJob.across);
    parallel.rows(h, extremeJob(tmp, out, w, h, r, sign), ExtremeJob.down);
}

fn extremeJob(in: []const f32, out: []f32, w: usize, h: usize, r: usize, sign: f32) ExtremeJob {
    return .{ .in = in, .out = out, .w = w, .h = h, .r = r, .sign = sign };
}

const ExtremeJob = struct {
    in: []const f32,
    out: []f32,
    w: usize,
    h: usize,
    r: usize,
    sign: f32,
    fn across(j: @This(), y0: usize, y1: usize) void {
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
    fn slowly(j: @This(), y0: usize, y1: usize) void {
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

/// How the GPU makes `fine`, or `soft`, for the screen: the same as `update` does, but much
/// sooner, and where it is needed. `weights` are how much each channel counts, and the
/// light of a pixel counts up to `full` in each.
pub fn recipe(which: enum { fine, soft }, weights: [3]f32, radius: f32, full: f32) gpu.FcLayerRecipe {
    var out: gpu.FcLayerRecipe = .{ .weights = weights ++ .{if (which == .fine) @as(f32, 1) else -1}, .full = full, .reach = 0, .box = 0, .pad = 0, .bell = @splat(0) };
    // Sharpening never has a wide one.
    if (which == .soft and radius > widest) {
        out.box = @floatFromInt(boxOf(radius));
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

/// How far the averages of a wide blur reach, in the reduced picture.
fn boxOf(radius: f32) usize {
    return @intFromFloat(@max(1, @round(radius / Layers.scale)));
}

/// The weights of a narrow blur, from `reach` before the pixel to as far after it.
pub const Bell = struct {
    reach: usize,
    kernel: [2 * most + 1]f32 = @splat(0),

    pub const most = 19;

    fn of(sigma: f32) Bell {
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
fn compare(pixels: []const f16, w: usize, sigma: f32, sign: f32, out: []f16) void {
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

test "sharpening in colour leaves the colours, and a blur softens each of them" {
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

test "in colour, clarity leaves the colours, and dehaze takes out a grey veil but no blue sky" {
    const gpa = testing.allocator;
    const w = 256;
    const h = 128;
    const d: Detail = .{};
    const t: InColors.Tones = .{};
    // Two colours in patches, and what a grey veil makes of them.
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
                // Most of the way back to the colour without it.
                try testing.expect(@abs(is - want) < 0.35 * @abs(from - want) + 0.01);
                // The darkest of the colours is 0.05, and 0.85 of that may pass for haze.
            } else try testing.expectApproxEqAbs(want, is, 0.05 * 0.85 + 0.002);
        };
    }
}

test "blurring where the sensor was full leaves no coloured glow" {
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
    const shaders = @import("../platform/shaders.zig").source;
    var random: std.Random.DefaultPrng = .init(5);
    var planes: [3][]f16 = undefined;
    for (&planes, 0..) |*p, k| {
        p.* = try gpa.alloc(f16, w * h);
        // Stripes that are elsewhere in each colour, with noise, some of it black.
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
            ExtremeJob.across(extremeJob(in, quick, w, h, c[2], sign), 0, h);
            ExtremeJob.slowly(extremeJob(in, slow, w, h, c[2], sign), 0, h);
            for (quick, slow) |a, b| try std.testing.expect(simd.same(a, b));
        }
    }
}
