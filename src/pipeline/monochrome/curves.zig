//! The tone curves of the picture and its masks, as tables.
const std = @import("std");
const tone = @import("../tone/tone.zig");
const geo = @import("../../core/geometry/geometry.zig");
const local = @import("../detail/detail.zig");
const fog = @import("fog.zig");
const Field = @import("../tone/vignette.zig").Field;
const simd = @import("../../core/simd.zig");
const Layers = @import("../detail/layers.zig").Layers;
const Raster = @import("../masks/raster.zig").Raster;
const masks = @import("../masks/masks.zig");
const List = @import("../masks/masks.zig").List;
const Vec = geo.Vec;

/// The tone curve of the whole picture, then one for each mask. Every one
/// starts from the scan, so a mask can bring back what the first one clips.
/// Must match image_fragment in shaders.metal.
pub const Curves = struct {
    tables: [masks.max + 1]tone.Lut = @splat(.{}),
    count: usize = 0,
    /// Local contrast and sharpness, the same way: overall, then what each mask adds.
    mixes: [masks.max + 1]local.Mix = @splat(.{}),
    shape: local.Shape = .{},
    /// Whether there is any.
    any_local: bool = false,
    /// Exposure each mask takes away, see `fog.clear`.
    fogs: [masks.max]f32 = @splat(0),
    any_fog: bool = false,

    pub fn bake(c: *Curves, p: tone.Params, d: local.Detail, presence: local.Presence, list: *const List) void {
        c.mixes[0] = .of(d, presence);
        c.shape = .init(d, p.invert, p.base, p.range);
        c.any_local = !c.mixes[0].isNone();
        for (list.slice(), c.mixes[1..][0..list.len]) |m, *x| {
            x.* = m.grade.mix();
            c.any_local = c.any_local or !x.isNone();
        }
        c.any_fog = false;
        for (list.slice(), c.fogs[0..list.len]) |m, *f| {
            f.* = if (p.invert) fog.exposure(m.grade.fog) else 0;
            c.any_fog = c.any_fog or f.* != 0;
        }
        bakeTables(c.tables[0 .. list.len + 1], p, list);
        c.count = list.len;
    }

    /// The table of the whole picture, then one for each mask.
    pub fn bakeTables(tables: []tone.Lut, p: tone.Params, list: *const List) void {
        tables[0].bake(p);
        for (list.slice(), tables[1..]) |m, *t| {
            if (m.grade.isNeutral()) t.* = tables[0] else t.bake(m.grade.addTo(p));
        }
    }

    /// What a band of the test strip does differently.
    pub const Band = struct {
        /// Added to log2 of the light just before the tone tables, after
        /// detail and fog. That is where more exposure acts, see `strip.shift`.
        shift: f32 = 0,
        /// Tables to use for its grade of paper, from `bakeTables`.
        tables: ?[]const tone.Lut = null,
    };

    /// `at` is the position in source pixels. Where masks overlap, what they
    /// do adds up.
    pub fn eval(c: *const Curves, raster: ?*const Raster, layers: ?*const Layers, transmittance: f32, at: Vec) f32 {
        return c.evalBand(raster, layers, transmittance, at, .{});
    }

    /// The same in a band of the test strip.
    pub fn evalBand(c: *const Curves, raster: ?*const Raster, layers: ?*const Layers, transmittance: f32, at: Vec, band: Band) f32 {
        var pos = c.graded(raster, layers, transmittance, at);
        if (band.shift != 0) pos = tone.Lut.positionOf(tone.Lut.lightAt(pos) + band.shift);
        const tables = band.tables orelse &c.tables;
        const plain = tables[0].at(pos);
        const r = raster orelse return plain;
        if (c.count == 0) return plain;
        var v = plain;
        for (tables[1..][0..c.count], 0..) |*t, i| v += r.sample(i, at) * (t.at(pos) - plain);
        return std.math.clamp(v, 0, 1);
    }

    /// Where the light is in the tone tables, after detail and fog.
    pub fn graded(c: *const Curves, raster: ?*const Raster, layers: ?*const Layers, transmittance: f32, at: Vec) f32 {
        var pos = tone.Lut.position(transmittance);
        if (c.any_local) if (layers) |l| {
            var m = c.mixes[0];
            if (raster) |r| for (c.mixes[1..][0..c.count], 0..) |x, i| if (!x.isNone()) m.add(x, r.sample(i, at));
            if (!m.isNone()) pos = tone.Lut.positionOf(local.apply(@log2(@max(transmittance, 1e-7)), m, c.shape, l.sample(at)));
        };
        if (c.any_fog) if (raster) |r| {
            var f: f32 = 0;
            for (c.fogs[0..c.count], 0..) |x, i| f += if (x != 0) x * r.sample(i, at) else 0;
            pos = tone.Lut.positionOf(fog.clear(tone.Lut.lightAt(pos), f, c.shape.base));
        };
        return pos;
    }

    /// `eval` of a row of pixels, `light[i]` at `x0 + i` in row `y`, into `out`.
    pub fn evalRow(c: *const Curves, raster: ?*const Raster, layers: ?*const Layers, light: []const f16, x0: usize, y: usize, out: []f32) void {
        const at_y = @as(f32, @floatFromInt(y)) + 0.5;
        var i: usize = 0;
        while (i + simd.n <= out.len) : (i += simd.n) {
            const t: simd.F = @floatCast(@as(@Vector(simd.n, f16), light[i..][0..simd.n].*));
            out[i..][0..simd.n].* = c.evalLanes(raster, layers, t, simd.middles(x0 + i), at_y);
        }
        for (out[i..], light[i..out.len], x0 + i..) |*o, t, x| o.* = c.eval(raster, layers, t, .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = at_y });
    }

    /// `eval` at `x` and `y`, step by step the same.
    pub fn evalLanes(c: *const Curves, raster: ?*const Raster, layers: ?*const Layers, transmittance: simd.F, x: simd.F, y: f32) simd.F {
        // Each mask, where it is, read once rather than for every use.
        var cover: [masks.max]simd.F = undefined;
        if (raster) |r| for (cover[0..c.count], 0..) |*v, i| {
            v.* = r.sampleLanes(i, x, y);
        };
        var pos = tone.Lut.positionLanes(transmittance);
        if (c.any_local) if (layers) |l| {
            var m: local.MixLanes = .of(c.mixes[0]);
            if (raster != null) for (c.mixes[1..][0..c.count], cover[0..c.count]) |mix, k| if (!mix.isNone()) m.add(mix, k);
            const none = m.isNone();
            if (!@reduce(.And, none)) {
                const lg = simd.log2(@max(transmittance, simd.splat(1e-7)));
                pos = @select(f32, none, pos, tone.Lut.positionOfLanes(local.applyLanes(lg, m, c.shape, l.sampleLanes(x, y))));
            }
        };
        if (c.any_fog) if (raster != null) {
            var f: simd.F = @splat(0);
            for (c.fogs[0..c.count], cover[0..c.count]) |amount, k| f += if (amount != 0) simd.splat(amount) * k else simd.splat(0);
            pos = tone.Lut.positionOfLanes(fog.clearLanes(tone.Lut.lightAtLanes(pos), f, c.shape.base));
        };
        const plain = c.tables[0].atLanes(pos);
        if (raster == null or c.count == 0) return plain;
        var v = plain;
        for (c.tables[1..][0..c.count], cover[0..c.count]) |*t, k| v += k * (t.atLanes(pos) - plain);
        return simd.clamp(v, 0, 1);
    }

    /// The finished tone, before toning: `eval` at `at` in source pixels,
    /// then the vignette at `place` in the frame. The scopes, the tone under
    /// the pointer and thumbnails all go through this, so that a new step on
    /// the finished tones is added here once. Exports interpolate between the
    /// two, so `src/output/export/export.zig` has its own, and the shader too.
    /// `band` is that of the test strip, if there is one.
    pub fn finished(c: *const Curves, raster: ?*const Raster, layers: ?*const Layers, transmittance: f32, at: Vec, band: Band, edges: *const Field, place: Vec) f32 {
        return edges.apply(std.math.clamp(c.evalBand(raster, layers, transmittance, at, band), 0, 1), place);
    }
};
