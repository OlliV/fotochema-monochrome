//! The layers of a scan in monochrome, which hold how each place differs from its surroundings.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const Vec = @import("../../core/geometry/geometry.zig").Vec;
const simd = @import("../../core/simd.zig");
const detail = @import("detail.zig");
const Need = @import("detail.zig").Need;
const Plane = @import("filters.zig").Plane;
const Sample = @import("detail.zig").Sample;
const SampleLanes = @import("detail.zig").SampleLanes;
const Scratch = @import("filters.zig").Scratch;
const Slope = @import("filters.zig").Slope;
const filters = @import("filters.zig");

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
        const wide_blur = did.soft and need.blur > filters.widest;
        if (did.bands or wide_blur) {
            const plane = try filters.reduce(l.gpa, pixels, src_w);
            defer l.gpa.free(plane.data);
            l.factor = scale;
            if (did.bands) try l.split(plane, need.invert);
            if (wide_blur) {
                try l.room(&l.soft, pixels.len);
                try filters.soften(l.gpa, plane, pixels, src_w, need.blur, l.soft);
            }
        }
        if (did.fine) {
            try l.room(&l.fine, pixels.len);
            filters.compare(pixels, src_w, need.sharpen, 1, l.fine);
        }
        if (did.soft and !wide_blur) {
            try l.room(&l.soft, pixels.len);
            filters.compare(pixels, src_w, need.blur, -1, l.soft);
        }
        l.have = need;
        return did;
    }

    /// Only the coarse layers, from a picture that is small already. `src_w` is
    /// the width of the scan it stands for.
    pub fn fromSmall(gpa: std.mem.Allocator, data: []const f32, w: usize, src_w: f32, invert: bool) !Layers {
        const logs = try gpa.alloc(f32, data.len);
        defer gpa.free(logs);
        for (logs, data) |*o, v| o.* = @log2(@max(v, filters.darkest));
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
    pub fn split(l: *Layers, plane: Plane, invert: bool) !void {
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
        const around = detail.veilSize(long);

        filters.smooth(v, v, t, t.out, plane.w, plane.h, small, 0.012);
        for (l.bands, v, t.out) |*b, a, s| b[0] = @floatCast(a - s);
        filters.smooth(v, v, t, t.out, plane.w, plane.h, large, 0.3);
        for (l.bands, v, t.out) |*b, a, s| b[1] = @floatCast(a - s);
        // Dark in the picture is clear on a negative.
        filters.extreme(v, t.other, t.tmp, plane.w, plane.h, around, invert);
        // And back, or something dark would lighten the veil all around it.
        filters.extreme(t.other, t.other, t.tmp, plane.w, plane.h, around, !invert);
        filters.smooth(v, t.other, t, t.out, plane.w, plane.h, 3 * around, 0.08);
        for (l.bands, t.out) |*b, s| b[2] = @floatCast(s);
        parallel.rows(plane.h, Slope{ .v = v, .out = t.other, .w = plane.w, .h = plane.h }, Slope.run);
        filters.box(t.other, t.out, t.tmp, plane.w, plane.h, small);
        for (l.bands, t.out) |*b, s| b[3] = @floatCast(s);
    }
};
