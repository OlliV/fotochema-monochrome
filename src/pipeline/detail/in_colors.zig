//! The layers of a scan in color, which hold the same as those in monochrome.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const simd = @import("../../core/simd.zig");
const Layers = @import("layers.zig").Layers;
const detail = @import("detail.zig");
const Detail = @import("detail.zig").Detail;
const MixLanes = @import("detail.zig").MixLanes;
const Need = @import("detail.zig").Need;
const Plane = @import("filters.zig").Plane;
const SampleLanes = @import("detail.zig").SampleLanes;
const Scratch = @import("filters.zig").Scratch;
const Shape = @import("detail.zig").Shape;
const filters = @import("filters.zig");

/// The same for a picture in color. How much sharper a place gets goes by
/// how light it is, and is the same for all three colors, or contours would get
/// colored fringes and the noise of blue would grow. Texture and clarity are alike. But a
/// blur takes each color for itself, or colors would stay sharp in soft tones, and
/// haze is the same grey in all three, which weakens colors until it is taken away.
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
    /// so that the mask of a negative is no color. As in `Shape`.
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
    /// sensor was, one color may seem to have more light than the others, and a blur
    /// would spread that around as a colored glow. `tones` is for taking away haze, null if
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
                parallel.rows(h, Capped{ .in = planes, .weights = detail.only(k), .full = full, .w = w, .out = plane }, Capped.run);
                if (need.blur > filters.widest) {
                    const small = try filters.reduce(l.gpa, plane, w);
                    defer l.gpa.free(small.data);
                    try filters.soften(l.gpa, small, plane, w, need.blur, out.*);
                } else filters.compare(plane, w, need.blur, -1, out.*);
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
                p.* = try filters.reduce(l.gpa, all, w);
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
            o.* = @log2(std.math.clamp(v, filters.darkest, full));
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
    /// than the darkest of the three colors: a blue sky is none, though it is light.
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
        const around = detail.veilSize(long);
        filters.extreme(dark, t.other, t.tmp, b.w, b.h, around, false);
        filters.extreme(t.other, t.other, t.tmp, b.w, b.h, around, true);
        filters.smooth(all, t.other, t, t.out, b.w, b.h, 3 * around, 0.08);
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
            o.* = detail.applyLanes(zero, simple, s, at);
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
            o.* = simd.log2(@max(one, sp(filters.darkest)));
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
