//! What an open picture in color has besides the monochrome one.
const std = @import("std");
const color = @import("../pipeline/color/color.zig");
const masks = @import("../pipeline/masks/masks.zig");
const fwg = @import("../core/color_science/fwg.zig");
const detail = @import("../pipeline/detail/detail.zig");
const heal = @import("../pipeline/repair/heal.zig");
const Proxy = @import("../resources/sensor/proxy.zig").Proxy;
const contrast = @import("../pipeline/color/contrast.zig");
const Curves = @import("../pipeline/color/curves.zig").Curves;
const Finish = @import("../pipeline/color/finish.zig").Finish;
const Edit = @import("edits/edit.zig").Edit;
const Rendered = @import("edits/edit.zig").Rendered;
const InColors = @import("../pipeline/detail/in_colors.zig").InColors;
const Raster = @import("../pipeline/masks/raster.zig").Raster;

/// The picture in color, next to `Document.pixels`, which stay monochrome for
/// all that looks for film, lines and the like.
pub const Colors = struct {
    /// The scan in the colors of the camera, for the GPU to finish.
    planes: color.Planes,
    /// What it was made for.
    held: ?color.Scan = null,
    /// Changes whenever `planes` do.
    stamp: u32 = 0,
    /// Those in `planes`.
    repairs: heal.InColors = .{},
    /// The scan in small, the same finished, and how light that is, as
    /// `color.asLight` of its tones.
    small: [3]Proxy,
    done: [3]Proxy,
    seen: Proxy,
    /// What `done` was made for.
    drawn: ?color.Key = null,
    /// What `done` and `seen` are in.
    drawn_in: fwg.Gamut = .srgb,
    /// Where the masks are, as large as `small`, and what those that go by tones
    /// were read from.
    raster: Raster,
    read: ?Rendered = null,
    read_hues: ?color.Origin = null,
    /// Contrast between areas of `small`, if there is any to change.
    layers: ?InColors = null,
    /// The scan they were made from, by `stamp`.
    layers_of: u32 = 0,
    /// The tables `done` was made with, for the GPU as well.
    curves: []Curves = &.{},
    /// What glows by *Film look*, if anything does, for the GPU as well, and a number that
    /// changes whenever it is made again.
    glows: ?Finish.Glows = null,
    glows_stamp: u32 = 0,

    pub fn init(gpa: std.mem.Allocator, w: usize, h: usize) !Colors {
        // Straight from the system, as they are large.
        const all = try std.heap.page_allocator.alloc(f16, w * h * 3);
        errdefer std.heap.page_allocator.free(all);
        var proxies: [7]Proxy = undefined;
        var n: usize = 0;
        errdefer for (proxies[0..n]) |*p| p.deinit(gpa);
        for (&proxies) |*p| {
            p.* = try .init(gpa, w, h);
            n += 1;
        }
        return .{ .planes = .{ all[0 .. w * h], all[w * h ..][0 .. w * h], all[2 * w * h ..] }, .small = proxies[0..3].*, .done = proxies[3..6].*, .seen = proxies[6], .raster = .init(gpa, w, h, Proxy.factor) };
    }
    /// How much of each mask there is at a place in the source.
    pub fn coverAt(s: *const Colors, e: *const Edit, room: *[masks.max]f32, x: f32, y: f32) []const f32 {
        for (room[0..e.masks.len], 0..) |*v, m| v.* = s.raster.sample(m, .{ .x = x, .y = y });
        return room[0..e.masks.len];
    }
    /// The scan there, at `i` in `small`, with what changes contrast between areas.
    pub fn lightAt(s: *const Colors, e: *const Edit, f: *const Finish, cover: []const f32, i: usize, x: f32, y: f32) [3]f32 {
        var light: [3]f32 = .{ s.small[0].data[i], s.small[1].data[i], s.small[2].data[i] };
        if (s.layers) |*l| contrast.changePixel(&light, l, f, e, cover, .{ .x = x, .y = y });
        return light;
    }

    /// What finished colors depend on, with the noise as it was taken away.
    pub fn keyOf(s: *const Colors, e: *const Edit) color.Key {
        var out: color.Key = .of(e);
        out.scan.noise = s.held.?.noise;
        return out;
    }

    pub fn deinit(s: *Colors, gpa: std.mem.Allocator) void {
        std.heap.page_allocator.free(s.planes[0].ptr[0 .. s.planes[0].len * 3]);
        for (&s.small, &s.done) |*p, *q| {
            p.deinit(gpa);
            q.deinit(gpa);
        }
        s.seen.deinit(gpa);
        s.raster.deinit();
        if (s.layers) |*l| l.deinit();
        gpa.free(s.curves);
        if (s.glows) |*g| g.deinit(gpa);
        s.repairs.deinit(gpa);
    }
};
