//! Exports in monochrome: the finished tones of the scan.
const std = @import("std");
const tone = @import("../tone/tone.zig");
const detail = @import("../detail/detail.zig");
const geo = @import("../geometry/geometry.zig");
const parallel = @import("../parallel.zig");
const Edit = @import("../edits/edit.zig").Edit;
const srgb = @import("../color_science/srgb.zig");
const hdr = @import("../tone/hdr.zig");
const Layers = @import("../detail/layers.zig").Layers;
const Raster = @import("../masks/raster.zig").Raster;
const Curves = @import("../masks/curves.zig").Curves;
const Reframe = @import("reframe.zig").Reframe;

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

/// How much each place of the scan is to be brightened, by its light alone.
const Shine = struct {
    d: Develop,
    guide: *const detail.Guide,
    smooth: f32,
    how: [4]f32,
    out: []f16,

    fn run(j: Shine, y0: usize, y1: usize) void {
        const d = j.d;
        for (y0..y1) |y| {
            const row = d.area.y0 + y;
            for (d.pixels[row * d.src_w + d.area.x0 ..][0..d.area.w], j.out[y * d.area.w ..][0..d.area.w], d.area.x0..) |t, *o, x| {
                const p: geo.Vec = .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(row)) + 0.5 };
                var light = tone.Lut.lightAt(d.curves.graded(d.raster, d.layers, t, p));
                if (j.smooth > 0) light += j.smooth * (j.guide.sample(p) - @log2(@max(@as(f32, t), 1e-7)));
                o.* = @floatCast(hdr.rise(j.how, light));
            }
        }
    }
};

/// A part of the scan, in source pixels.
pub const Area = struct {
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,

    pub fn whole(w: usize, h: usize) Area {
        return .{ .x0 = 0, .y0 = 0, .w = w, .h = h };
    }
};

/// Turn linear transmittance into finished tones, in `area`. Those are not
/// logarithmic, so they need 32 bits: 16-bit floats leave only 2048 steps above
/// middle grey.
pub fn develop(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize, edit: Edit, area: Area) ![]f32 {
    var how: [4]f32 = undefined;
    return developBoth(gpa, pixels, src_w, edit, area, null, &how);
}

/// With `shine`, also how much to brighten each pixel for HDR, before its tone
/// is taken into account, and in `how` the numbers that go with it.
pub fn developBoth(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize, edit: Edit, area: Area, shine: ?[]f16, how: *[4]f32) ![]f32 {
    const curves = try gpa.create(Curves);
    defer gpa.destroy(curves);
    curves.bake(edit.tone, edit.detail, edit.presence, &edit.masks);
    var layers: Layers = .{ .gpa = gpa };
    defer layers.deinit();
    _ = try layers.update(pixels, src_w, edit.layers(), true);
    var raster: Raster = .init(gpa, src_w, pixels.len / src_w, Raster.detail);
    defer raster.deinit();
    const smooth = if (shine != null) edit.hdr.smooth else 0;
    if (edit.masks.readsTones() or smooth > 0) raster.reading = .{ .guide = try .of(gpa, pixels, src_w), .tone = edit.tone };
    try raster.drawAll(&edit.masks);
    const toned = try gpa.alloc(f32, area.w * area.h);
    const job: Develop = .{ .curves = curves, .raster = &raster, .layers = &layers, .pixels = pixels, .toned = toned, .src_w = src_w, .area = area };
    parallel.balanced(area.h, job, Develop.run);
    if (shine) |out| {
        // No screen limits it here.
        how.* = hdr.of(&curves.tables[0], edit.tone.invert, edit.hdr, std.math.inf(f32));
        parallel.balanced(area.h, Shine{ .d = job, .guide = &raster.reading.guide, .smooth = smooth, .how = how.*, .out = out }, Shine.run);
    }
    return toned;
}

const Develop = struct {
    curves: *const Curves,
    raster: *const Raster,
    layers: *const Layers,
    pixels: []const f16,
    toned: []f32,
    src_w: usize,
    area: Area,

    fn run(d: Develop, y0: usize, y1: usize) void {
        for (y0..y1) |y| {
            const at = d.area.y0 + y;
            d.curves.evalRow(d.raster, d.layers, d.pixels[at * d.src_w + d.area.x0 ..][0..d.area.w], d.area.x0, at, d.toned[y * d.area.w ..][0..d.area.w]);
        }
    }
};
