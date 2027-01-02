//! Histogram and waveform in monochrome, computed on the CPU from the small copy.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const masks = @import("../masks/masks.zig");
const Layers = @import("../detail/layers.zig").Layers;
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const Vignette = @import("../tone/vignette.zig").Vignette;
const Raster = @import("../masks/raster.zig").Raster;
const Curves = @import("../monochrome/curves.zig").Curves;
const View = @import("../../core/geometry/warp.zig").View;

pub const Scopes = struct {
    pub const wave_w = 512;
    pub const wave_h = 256;
    const columns = wave_w;
    const lines = 400;

    histogram: [256]f32 = @splat(0), // 0..1, normalised for display
    waveform: [wave_w * wave_h]u8 = @splat(0), // row 0 is white
    share: [256]f32 = @splat(0), // fraction of the picture with each tone
    clipped_black: f32 = 0, // fraction of the picture; in color, by the brightest channel
    clipped_white: f32 = 0,

    /// Of what is inside `area`, in the frame. In color, `colors` are the finished
    /// tones that `proxy` is how light they are.
    pub fn update(s: *Scopes, proxy: *const Proxy, curves: *const Curves, raster: ?*const Raster, layers: ?*const Layers, view: View, area: geo.Rect, vignette: Vignette, colors: ?*const [3]Proxy) void {
        const edges = vignette.over(view.geometry.crop);
        var bins: [256]u32 = @splat(0);
        var wave: [wave_w * wave_h]u16 = @splat(0);
        const m = view.mapping();
        var total: u32 = 0;
        var ends: [2]u32 = @splat(0);
        for (0..lines) |row| for (0..columns) |col| {
            const at: geo.Vec = .{
                .x = std.math.lerp(area.x0, area.x1, (@as(f32, @floatFromInt(col)) + 0.5) / columns),
                .y = std.math.lerp(area.y0, area.y1, (@as(f32, @floatFromInt(row)) + 0.5) / lines),
            };
            const p = m.apply(at);
            const v = curves.finished(raster, layers, proxy.sample(p.x, p.y) orelse continue, p, .{}, &edges, at);
            const level: usize = @intFromFloat(v * 255 + 0.5);
            bins[level] += 1;
            wave[(255 - level) * wave_w + col] += 1;
            total += 1;
            if (colors) |channels| {
                // As the shader marks them.
                const i = proxy.index(p.x, p.y).?;
                const top = edges.apply(@max(channels[0].data[i], channels[1].data[i], channels[2].data[i]), at);
                ends[0] += @intFromBool(top < 0.5 / 255.0);
                ends[1] += @intFromBool(top >= 254.5 / 255.0);
            }
        };
        if (colors == null) ends = .{ bins[0], bins[255] };
        const n: f32 = @floatFromInt(@max(1, total));
        s.clipped_black = @as(f32, @floatFromInt(ends[0])) / n;
        s.clipped_white = @as(f32, @floatFromInt(ends[1])) / n;

        for (&s.share, bins) |*x, b| x.* = @as(f32, @floatFromInt(b)) / n;

        // Scale to the tallest interior bin so that clipping spikes at the ends
        // don't flatten everything else.
        var peak: u32 = 1;
        for (bins[1..255]) |b| peak = @max(peak, b);
        for (&s.histogram, bins) |*h, b| {
            h.* = @min(1, @sqrt(@as(f32, @floatFromInt(b)) / @as(f32, @floatFromInt(peak))));
        }
        for (&s.waveform, wave) |*o, v| {
            o.* = if (v == 0) 0 else @intFromFloat(@min(255, 40 + 46 * @log2(1 + @as(f32, @floatFromInt(v)))));
        }
    }
};

// ---------------------------------------------------------------- tests

test "scopes follow the crop and the tone curve" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 800, 800);
    defer proxy.deinit(gpa);
    for (proxy.data, 0..) |*v, i| v.* = if (i % proxy.w < proxy.w / 2) 0.0001 else 0.9;
    var curves: Curves = .{};
    curves.bake(.{ .base = 0, .toe = 0, .shoulder = 0 }, .{}, .{}, &.{});
    var s: Scopes = .{};
    var g: geo.Geometry = .init(800, 800, 0);
    s.update(&proxy, &curves, null, null, .{ .geometry = g }, g.crop, .{}, null);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s.clipped_white, 0.01);
    g.crop.x0 = 0; // the clear half only
    s.update(&proxy, &curves, null, null, .{ .geometry = g }, g.crop, .{}, null);
    try std.testing.expectEqual(@as(f32, 0), s.clipped_white);
}

test "scopes of an area leave out the rest, but the vignette stays that of the crop" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 800, 800);
    defer proxy.deinit(gpa);
    for (proxy.data, 0..) |*v, i| v.* = if (i % proxy.w < proxy.w / 2) 0.0001 else 0.9;
    var curves: Curves = .{};
    curves.bake(.{ .base = 0, .toe = 0, .shoulder = 0 }, .{}, .{}, &.{});
    var s: Scopes = .{};
    const view: View = .{ .geometry = .init(800, 800, 0) };
    // White as it is in the middle, where nothing is burnt in.
    const middle: geo.Rect = .{ .x0 = -60, .y0 = -40, .x1 = -20, .y1 = 40 };
    const burnt: Vignette = .{ .edges = -2, .midpoint = 50 };
    s.update(&proxy, &curves, null, null, view, middle, .{}, null);
    try std.testing.expectEqual(@as(f32, 1), s.clipped_white);
    s.update(&proxy, &curves, null, null, view, middle, burnt, null);
    try std.testing.expectEqual(@as(f32, 1), s.clipped_white);
    s.update(&proxy, &curves, null, null, view, .{ .x0 = -400, .y0 = -400, .x1 = -360, .y1 = -360 }, burnt, null);
    try std.testing.expectEqual(@as(f32, 0), s.clipped_white);
    s.update(&proxy, &curves, null, null, view, .{ .x0 = 20, .y0 = -40, .x1 = 60, .y1 = 40 }, .{}, null);
    try std.testing.expectEqual(@as(f32, 0), s.clipped_white);
}

test "in color one full channel is clipped, but only black without any is" {
    const gpa = std.testing.allocator;
    var planes: [4]Proxy = undefined;
    var made: usize = 0;
    defer for (planes[0..made]) |*p| p.deinit(gpa);
    for (&planes) |*p| {
        p.* = try .init(gpa, 800, 800);
        made += 1;
    }
    // In quarters: strong red, black, dark blue, and grey.
    const quarters = [4][3]f32{ .{ 1, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0.1 }, .{ 0.5, 0.5, 0.5 } };
    for (planes[0..3], 0..) |*p, c| for (p.data, 0..) |*v, i| {
        v.* = quarters[i % p.w * 4 / p.w][c];
    };
    @memset(planes[3].data, 0.5);
    var curves: Curves = .{};
    curves.bake(.{ .base = 0, .toe = 0, .shoulder = 0 }, .{}, .{}, &.{});
    var s: Scopes = .{};
    const view: View = .{ .geometry = .init(800, 800, 0) };
    s.update(&planes[3], &curves, null, null, view, view.geometry.crop, .{}, planes[0..3]);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), s.clipped_white, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), s.clipped_black, 0.01);
    // Burnt in, white isn't white any more.
    s.update(&planes[3], &curves, null, null, view, view.geometry.crop, .{ .edges = -2, .midpoint = 0 }, planes[0..3]);
    try std.testing.expect(s.clipped_white < 0.2);
}
