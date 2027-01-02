//! Exports: from the frame as it is in the scan to that of the finished picture.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const parallel = @import("../../core/parallel.zig");
const Edit = @import("../../document/edits/edit.zig").Edit;
const Field = @import("../../pipeline/tone/vignette.zig").Field;
const simd = @import("../../core/simd.zig");
const lens_light = @import("../../resources/sensor/lens_light.zig");
const Mapping = @import("../../core/geometry/warp.zig").Mapping;
const Area = @import("../../core/geometry/area.zig").Area;
const srgb = @import("../../core/color_science/srgb.zig");
const hdr = @import("../../pipeline/tone/hdr.zig");
const Image = @import("export.zig").Image;

/// The size of the cropped picture.
pub fn cropSize(edit: Edit) [2]u32 {
    const g = edit.geometry;
    return .{ @intFromFloat(@max(1, @round(g.crop.width()))), @intFromFloat(@max(1, @round(g.crop.height()))) };
}

/// Crop, turn and straighten finished tones, which are those of `area`.
pub fn reframe(gpa: std.mem.Allocator, toned: []const f32, src_w: usize, src_h: usize, area: Area, edit: Edit) !Image {
    const w, const h = cropSize(edit);
    const out = try gpa.alloc(u16, @as(usize, w) * h);
    parallel.balanced(h, Reframe.of(edit, toned, src_w, src_h, area, out), Reframe.run);
    return .{ .w = w, .h = h, .data = out };
}

/// The part of the scan that `reframe` reads from: where every pixel of the
/// crop comes from, and the pixels around that which it interpolates.
pub fn reach(gpa: std.mem.Allocator, src_w: usize, src_h: usize, edit: Edit) !Area {
    const h = cropSize(edit)[1];
    const bounds = try gpa.alloc([4]f32, h);
    defer gpa.free(bounds);
    const r: Reframe = .of(edit, &.{}, src_w, src_h, .whole(src_w, src_h), &.{});
    parallel.balanced(h, Reach{ .r = r, .bounds = bounds }, Reach.run);
    var b: [4]f32 = .{ std.math.inf(f32), std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
    for (bounds) |row| b = .{ @min(b[0], row[0]), @min(b[1], row[1]), @max(b[2], row[2]), @max(b[3], row[3]) };
    // As `Reframe.at` and `bicubic` find their pixels; copying exactly reads
    // pixels in this range as well.
    if (!(b[0] <= b[2] and b[1] <= b[3])) return .whole(src_w, src_h);
    const x0 = r.column(@floor(b[0] - 0.5) - 1);
    const y0 = r.row(@floor(b[1] - 0.5) - 1);
    const x1 = r.column(@floor(b[2] - 0.5) + 2);
    const y1 = r.row(@floor(b[3] - 0.5) + 2);
    return .{ .x0 = x0, .y0 = y0, .w = x1 - x0 + 1, .h = y1 - y0 + 1 };
}

pub const Reach = struct {
    r: Reframe,
    /// Of each row of the crop: least x and y, most x and y.
    bounds: [][4]f32,

    pub fn run(j: Reach, y0: usize, y1: usize) void {
        for (y0..y1) |y| {
            var lo_x: simd.F = @splat(std.math.inf(f32));
            var lo_y = lo_x;
            var hi_x: simd.F = @splat(-std.math.inf(f32));
            var hi_y = hi_x;
            if (j.r.w >= simd.n) {
                var x: usize = 0;
                while (x < j.r.w) : (x += simd.n) {
                    // The last ones overlap those before, as `run` does them one by one.
                    const p = j.r.map.applyLanes(j.r.placeLanes(@min(x, j.r.w - simd.n), y));
                    lo_x = @min(lo_x, p.x);
                    lo_y = @min(lo_y, p.y);
                    hi_x = @max(hi_x, p.x);
                    hi_y = @max(hi_y, p.y);
                }
            } else for (0..j.r.w) |x| {
                const p = j.r.map.apply(j.r.place(x, y));
                lo_x[0] = @min(lo_x[0], p.x);
                lo_y[0] = @min(lo_y[0], p.y);
                hi_x[0] = @max(hi_x[0], p.x);
                hi_y[0] = @max(hi_y[0], p.y);
            }
            j.bounds[y] = .{ @reduce(.Min, lo_x), @reduce(.Min, lo_y), @reduce(.Max, hi_x), @reduce(.Max, hi_y) };
        }
    }
};

pub const Reframe = struct {
    /// The tones of `area`.
    src: []const f32,
    src_w: usize,
    src_h: usize,
    area: Area,
    out: []u16,
    w: usize,
    crop: geo.Rect,
    map: Mapping,
    vignette: Field,
    /// With nothing to straighten or undistort, pixels are copied rather than interpolated.
    exact: bool,

    pub fn of(edit: Edit, src: []const f32, src_w: usize, src_h: usize, area: Area, out: []u16) Reframe {
        const view = edit.view();
        const g = edit.geometry;
        return .{
            .src = src,
            .src_w = src_w,
            .src_h = src_h,
            .area = area,
            .out = out,
            .w = cropSize(edit)[0],
            .crop = g.crop,
            .map = view.mapping(),
            .vignette = edit.vignette.over(g.crop),
            .exact = g.angle == 0 and g.perspective.isNone() and !view.warp.active and !view.film.active,
        };
    }

    pub fn run(r: Reframe, y0: usize, y1: usize) void {
        for (y0..y1) |y| {
            var x: usize = 0;
            while (x + simd.n <= r.w) : (x += simd.n) r.out[y * r.w + x ..][0..simd.n].* = r.lanesAt(x, y);
            while (x < r.w) : (x += 1) r.out[y * r.w + x] = r.one(x, y);
        }
    }

    /// Of the pixel at `x`, `y` in the crop.
    pub fn place(r: Reframe, x: usize, y: usize) geo.Vec {
        return .{
            .x = r.crop.x0 + @as(f32, @floatFromInt(x)) + 0.5,
            .y = r.crop.y0 + @as(f32, @floatFromInt(y)) + 0.5,
        };
    }

    pub fn one(r: Reframe, x: usize, y: usize) u16 {
        const place_ = r.place(x, y);
        const p = r.map.apply(place_);
        const v = if (r.exact) r.at(@floor(p.x), @floor(p.y)) else r.bicubic(p.x - 0.5, p.y - 0.5);
        return @intFromFloat(r.vignette.apply(std.math.clamp(v, 0, 1), place_) * 65535 + 0.5);
    }

    pub inline fn column(r: Reframe, x: f32) usize {
        return @intFromFloat(std.math.clamp(x, 0, @as(f32, @floatFromInt(r.src_w - 1))));
    }
    pub inline fn row(r: Reframe, y: f32) usize {
        return @intFromFloat(std.math.clamp(y, 0, @as(f32, @floatFromInt(r.src_h - 1))));
    }
    pub inline fn index(r: Reframe, x: f32, y: f32) usize {
        return (r.row(y) - r.area.y0) * r.area.w + r.column(x) - r.area.x0;
    }

    inline fn at(r: Reframe, x: f32, y: f32) f32 {
        return r.src[r.index(x, y)];
    }

    inline fn bicubic(r: Reframe, x: f32, y: f32) f32 {
        const fx = @floor(x);
        const fy = @floor(y);
        const wx = lens_light.catmullRom(x - fx);
        const wy = lens_light.catmullRom(y - fy);
        var sum: f32 = 0;
        inline for (0..4) |j| {
            var row_: f32 = 0;
            inline for (0..4) |i| row_ += wx[i] * r.at(fx + @as(f32, i) - 1, fy + @as(f32, j) - 1);
            sum += wy[j] * row_;
        }
        return sum;
    }

    // The same for `simd.n` pixels of a row at once, step by step.

    fn placeLanes(r: Reframe, x: usize, y: usize) simd.Vec {
        const i: simd.U = std.simd.iota(u32, simd.n) + @as(simd.U, @splat(@intCast(x)));
        return .{
            .x = simd.splat(r.crop.x0) + @as(simd.F, @floatFromInt(i)) + simd.splat(0.5),
            .y = simd.splat(r.crop.y0 + @as(f32, @floatFromInt(y)) + 0.5),
        };
    }

    fn lanesAt(r: Reframe, x: usize, y: usize) [simd.n]u16 {
        const place_ = r.placeLanes(x, y);
        const p = r.map.applyLanes(place_);
        const v = if (r.exact) r.atLanes(@floor(p.x), @floor(p.y)) else r.bicubicLanes(p.x - simd.splat(0.5), p.y - simd.splat(0.5));
        const tones: @Vector(simd.n, u16) = @intFromFloat(r.vignette.applyLanes(simd.clamp(v, 0, 1), place_) * simd.splat(65535) + simd.splat(0.5));
        return tones;
    }

    inline fn columnLanes(r: Reframe, x: simd.F) simd.U {
        return @intFromFloat(simd.clamp(x, 0, @floatFromInt(r.src_w - 1)));
    }
    inline fn rowLanes(r: Reframe, y: simd.F) simd.U {
        return @intFromFloat(simd.clamp(y, 0, @floatFromInt(r.src_h - 1)));
    }
    inline fn atLanes(r: Reframe, x: simd.F, y: simd.F) simd.F {
        const u = simd.U;
        const i = (r.rowLanes(y) - @as(u, @splat(@intCast(r.area.y0)))) * @as(u, @splat(@intCast(r.area.w))) + r.columnLanes(x) - @as(u, @splat(@intCast(r.area.x0)));
        return simd.gather(f32, r.src, i);
    }

    inline fn bicubicLanes(r: Reframe, x: simd.F, y: simd.F) simd.F {
        const fx = @floor(x);
        const fy = @floor(y);
        const wx = catmullRomLanes(x - fx);
        const wy = catmullRomLanes(y - fy);
        var sum: simd.F = @splat(0);
        // Away from the edges nothing has to be held inside the scan, and the
        // pixels around each are found from the first.
        const inside = (fx >= simd.splat(1)) & (fx <= simd.splat(@floatFromInt(r.src_w - 3))) & (fy >= simd.splat(1)) & (fy <= simd.splat(@floatFromInt(r.src_h - 3)));
        if (@reduce(.And, inside)) {
            const u = simd.U;
            const first = (@as(u, @intFromFloat(fy)) - @as(u, @splat(@intCast(r.area.y0 + 1)))) * @as(u, @splat(@intCast(r.area.w))) + @as(u, @intFromFloat(fx)) - @as(u, @splat(@intCast(r.area.x0 + 1)));
            inline for (0..4) |j| {
                const taps = tapsAcross(r, first, j * r.area.w);
                var row_: simd.F = @splat(0);
                inline for (0..4) |i| row_ += wx[i] * taps[i];
                sum += wy[j] * row_;
            }
            return sum;
        }
        inline for (0..4) |j| {
            var row_: simd.F = @splat(0);
            inline for (0..4) |i| row_ += wx[i] * r.atLanes(fx + simd.splat(i) - simd.splat(1), fy + simd.splat(j) - simd.splat(1));
            sum += wy[j] * row_;
        }
        return sum;
    }
};

/// Four pixels side by side, from `first + offset` on, for each lane: the
/// first of them for every lane, then the second, and so on.
fn tapsAcross(r: Reframe, first: simd.U, offset: usize) [4]simd.F {
    const V4 = @Vector(4, f32);
    var block: [simd.n]V4 = undefined;
    inline for (&block, 0..) |*b, k| b.* = r.src[first[k] + offset ..][0..4].*;
    var out: [4]simd.F = undefined;
    inline for (0..4) |i| {
        var v: simd.F = undefined;
        inline for (0..simd.n) |k| v[k] = block[k][i];
        out[i] = v;
    }
    return out;
}

/// `lens_light.catmullRom` for lanes, step by step the same.
inline fn catmullRomLanes(t: simd.F) [4]simd.F {
    const sp = simd.splat;
    return .{
        ((sp(-0.5) * t + sp(1)) * t - sp(0.5)) * t,
        (sp(1.5) * t - sp(2.5)) * t * t + sp(1),
        ((sp(-1.5) * t + sp(2)) * t + sp(0.5)) * t,
        (sp(0.5) * t - sp(0.5)) * t * t,
    };
}

/// Makes the picture in HDR from the finished one, and from how much each
/// place of the scan is to be brightened.
pub const Brighten = struct {
    r: Reframe,
    shine: []const f16,
    how: [4]f32,
    dim: f32,
    limit: f32,
    in: []const u16,
    out: []u16,

    pub fn run(j: Brighten, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (j.in[y * j.r.w ..][0..j.r.w], j.out[y * j.r.w ..][0..j.r.w], 0..) |v, *o, x| {
            const p = j.r.map.apply(j.r.place(x, y));
            const risen = if (j.r.exact) j.at(@floor(p.x), @floor(p.y)) else j.between(p.x - 0.5, p.y - 0.5);
            const t = @as(f32, @floatFromInt(v)) / 65535;
            const light = srgb.toLight(t) * @exp2(hdr.change(j.how, risen, j.dim, t) - j.limit);
            o.* = @intFromFloat(srgb.toTone(@min(light, 1)) * 65535 + 0.5);
        };
    }
    fn at(j: Brighten, x: f32, y: f32) f32 {
        return j.shine[j.r.index(x, y)];
    }
    fn between(j: Brighten, x: f32, y: f32) f32 {
        const x0 = @floor(x);
        const y0 = @floor(y);
        return std.math.lerp(std.math.lerp(j.at(x0, y0), j.at(x0 + 1, y0), x - x0), std.math.lerp(j.at(x0, y0 + 1), j.at(x0 + 1, y0 + 1), x - x0), y - y0);
    }
};
