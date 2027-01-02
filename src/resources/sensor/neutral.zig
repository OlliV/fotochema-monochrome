//! Every photosite as a sample of light, for film without colors of its own: a silver
//! negative on a light panel. Each measures the same density up to the gain of its
//! channel, so nothing has to be demosaiced.
const std = @import("std");
const sources = @import("source.zig");

/// `j` is a `Job` of `demosaic.zig`, for one plane.
pub fn run(j: anytype, y0: usize, y1: usize) void {
    const s = j.src;
    const w: usize = s.info.width;
    const k = s.scale();
    for (y0..y1) |y| {
        // Bilinear gain field: interpolate in y once per row, then in x.
        const fy = gridPos(y, s.info.height, sources.tiles_y);
        var row: [sources.tiles_x][2]f32 = undefined;
        for (&row, 0..) |*r, tx| for (r, 0..) |*v, ch| {
            v.* = std.math.lerp(s.gains[fy.i][tx][ch], s.gains[fy.i + 1][tx][ch], fy.t);
        };
        const line = j.out[0][y * w ..][0..w];
        for (0..2) |phase| {
            const ch = s.color(phase, y);
            var x = phase;
            while (x < w) : (x += 2) {
                var v = s.value(x, y) * k;
                if (ch != 1) {
                    const fx = gridPos(x, w, sources.tiles_x);
                    const i: usize = if (ch == 0) 0 else 1;
                    v *= std.math.lerp(row[fx.i][i], row[fx.i + 1][i], fx.t);
                }
                line[x] = @floatCast(v);
            }
        }
    }
}

const GridPos = struct { i: usize, t: f32 };
inline fn gridPos(p: usize, size: usize, comptime n: usize) GridPos {
    const f = (@as(f32, @floatFromInt(p)) + 0.5) / @as(f32, @floatFromInt(size)) * n - 0.5;
    const g = std.math.clamp(f, 0, @as(f32, n) - 1.0001);
    const i: usize = @intFromFloat(g);
    return .{ .i = i, .t = g - @as(f32, @floatFromInt(i)) };
}
