//! Presence, sharpening and blur in color, which change the scan before it is finished.
const std = @import("std");
const detail = @import("../detail/detail.zig");
const masks = @import("../masks/masks.zig");
const simd = @import("../../core/simd.zig");
const geo = @import("../../core/geometry/geometry.zig");
const parallel = @import("../../core/parallel.zig");
const Edit = @import("../../document/edits/edit.zig").Edit;
const Cover = @import("finish.zig").Cover;
const Finish = @import("finish.zig").Finish;
const Planes = @import("color.zig").Planes;
const InColors = @import("../detail/in_colors.zig").InColors;
const Raster = @import("../masks/raster.zig").Raster;

/// Which layers `Detail` and `Presence` need, those of masks too.
pub fn layersFor(e: *const Edit) detail.Need {
    var need: detail.Need = .{};
    need.include(e.detail, mixOf(e, null));
    for (0..e.masks.len) |m| need.include(e.detail, mixOf(e, m));
    return need;
}

/// How much of them the picture has, or a mask adds.
pub fn mixOf(e: *const Edit, mask: ?usize) detail.Mix {
    return if (mask) |m| e.masks.items[m].grade.mix() else .of(e.detail, e.presence);
}

/// Whether the picture or a mask has any `name` of a `Mix`.
fn anywhere(e: *const Edit, comptime name: []const u8) bool {
    for (0..e.masks.len) |m| if (@field(mixOf(e, m), name) != 0) return true;
    return @field(mixOf(e, null), name) != 0;
}

/// What the layers for haze go by, null if none is taken away or added.
pub fn tonesFor(f: *const Finish, e: *const Edit) ?InColors.Tones {
    return if (anywhere(e, "dehaze")) f.tones() else null;
}

/// Whether there is contrast between areas to change, which shows from afar too.
pub fn hasPresence(e: *const Edit) bool {
    return anywhere(e, "texture") or anywhere(e, "clarity") or anywhere(e, "dehaze");
}

/// An area of the scan, or of a small copy of it, in its own pixels.
pub const Area = struct { x0: usize = 0, y0: usize = 0, x1: usize, y1: usize };

/// Does what `Detail` and `Presence` do to an area of the scan itself. Until then the
/// masks have to be drawn, as they go by what it was. The shader does it to each pixel
/// it draws.
pub fn applyDetail(gpa: std.mem.Allocator, planes: Planes, w: usize, f: *const Finish, e: *const Edit, raster: *const Raster, area: Area) !void {
    const need = layersFor(e);
    if (!need.any) return;
    var layers: InColors = .init(gpa);
    defer layers.deinit();
    _ = try layers.update(.{ planes[0], planes[1], planes[2] }, f.full, w, need, tonesFor(f, e), true);
    changeArea(f16, planes, &layers, w, f, e, .{ .raster = raster }, area);
}

pub fn changeArea(comptime T: type, planes: [3][]T, layers: *const InColors, w: usize, f: *const Finish, e: *const Edit, cover: Cover, area: Area) void {
    const Work = struct {
        planes: [3][]T,
        layers: *const InColors,
        full: f32,
        tones: InColors.Tones,
        w: usize,
        e: *const Edit,
        cover: Cover,
        area: Area,
        fn rows(j: *const @This(), first: usize, last: usize) void {
            const main: detail.MixLanes = .of(mixOf(j.e, null));
            const shape = InColors.shapeOf(j.e.detail);
            for (j.area.y0 + first..j.area.y0 + last) |y| {
                var x = j.area.x0;
                while (x < j.area.x1) : (x += simd.n) {
                    var mix = main;
                    for (0..j.e.masks.len) |m| mix.add(mixOf(j.e, m), j.cover.lanes(m, x, y));
                    if (@reduce(.And, mix.isNone())) continue;
                    const n = @min(simd.n, j.area.x1 - x);
                    var v: [3]simd.F = @splat(@splat(0));
                    for (&v, j.planes) |*o, plane| {
                        var some: [simd.n]f32 = @splat(0);
                        for (some[0..n], plane[y * j.w + x ..][0..n]) |*s, p| s.* = p;
                        o.* = some;
                    }
                    j.layers.change(&v, mix, shape, &j.tones, j.full, x, y, j.cover.step);
                    for (v, j.planes) |o, plane| {
                        const some: [simd.n]f32 = o;
                        for (some[0..n], plane[y * j.w + x ..][0..n]) |s, *p| p.* = @floatCast(s);
                    }
                }
            }
        }
    };
    const work: Work = .{ .planes = planes, .layers = layers, .full = f.full, .tones = f.tones(), .w = w, .e = e, .cover = cover, .area = area };
    parallel.balanced(area.y1 - area.y0, &work, Work.rows);
}

/// The same for one pixel, at a place in the source.
pub fn changePixel(light: *[3]f32, layers: *const InColors, f: *const Finish, e: *const Edit, cover: []const f32, place: geo.Vec) void {
    var mix: detail.MixLanes = .of(mixOf(e, null));
    for (cover, 0..) |k, m| mix.add(mixOf(e, m), @splat(k));
    var v: [3]simd.F = undefined;
    for (&v, light) |*o, one| o.* = @splat(one);
    const sample = layers.base.sampleLanes(@splat(place.x), place.y);
    InColors.applyTo(&v, mix, InColors.shapeOf(e.detail), &f.tones(), f.full, sample, @splat(@splat(0)));
    for (light, v) |*o, all| o.* = all[0];
}
