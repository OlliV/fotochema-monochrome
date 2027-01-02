//! A scan as if the light had been even; `flat_field/measure.zig` measures the light.
const std = @import("std");
const flat = @import("../flat_field/flat.zig");
const Source = @import("source.zig").Source;

/// A scan with pixels of its own.
pub const Flattened = struct {
    source: Source,
    data: []u16,
    /// Of a file with all three colors at every pixel.
    colors: []u16 = &.{},

    pub fn deinit(f: Flattened) void {
        std.heap.page_allocator.free(f.colors);
        std.heap.page_allocator.free(f.data);
    }
};

pub const Even = struct {
    src: *const Source,
    map: *const flat.Map,
    out: []u16,

    pub fn run(e: Even, y0: usize, y1: usize) void {
        const s = e.src;
        const w: usize = s.info.width;
        var rows: flat.Rows = .{ .map = e.map };
        var gains: [3][flat.Rows.widest * 4 + 4]f32 = undefined;
        for (y0..y1) |y| {
            rows.row(y, &.{ gains[0][0..w], gains[1][0..w], gains[2][0..w] });
            for (e.out[y * w ..][0..w], 0..) |*o, x| {
                const black = s.info.black[(y & 1) * 2 + (x & 1)];
                o.* = @intFromFloat(std.math.clamp(@round(black + s.value(x, y) * gains[s.color(x, y)][x]), 0, 65535));
            }
        }
    }
};

pub const EvenColors = struct {
    src: *const Source,
    map: *const flat.Map,
    out: []u16,

    pub fn run(e: EvenColors, y0: usize, y1: usize) void {
        const info = &e.src.info;
        const w: usize = info.width;
        var rows: flat.Rows = .{ .map = e.map };
        var gains: [3][flat.Rows.widest * 4 + 4]f32 = undefined;
        for (y0..y1) |y| {
            rows.row(y, &.{ gains[0][0..w], gains[1][0..w], gains[2][0..w] });
            for (&gains, info.colors_black, 0..) |*gain, black, k| for (gain[0..w], 0..) |g, x| {
                const i = (y * w + x) * 3 + k;
                e.out[i] = @intFromFloat(std.math.clamp(@round(black + (@as(f32, @floatFromInt(info.colors[i])) - black) * g), 0, 65535));
            };
        }
    }
};
