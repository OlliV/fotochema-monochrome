//! How the whole is laid out: a coarse grid of cells over everything that was photographed, in
//! which the seams are found, and the part of it that becomes the picture, with its size.
const std = @import("std");
const match = @import("match.zig");

/// Pixels across a cell. One of the small copies has one value for each.
pub const cell = match.rough;
/// A cell only counts as in a picture if its middle is this many pixels from the edge, so that
/// all of it is.
pub const rim = 12;

/// What whoever asks has room for. Nothing here knows of a limit of its own.
pub const Limits = struct {
    side: ?u32 = null,
    pixels: ?u64 = null,
    /// No larger than this, where 1 is the size that the pictures have.
    scale: ?f64 = null,
};

pub const Grid = struct {
    /// Of the corner at the top left, in the whole.
    x: f64,
    y: f64,
    w: usize,
    h: usize,

    /// Around pictures of `size`.
    pub fn around(poses: anytype, size: [2]f64) Grid {
        var low = [2]f64{ std.math.inf(f64), std.math.inf(f64) };
        var high = [2]f64{ -std.math.inf(f64), -std.math.inf(f64) };
        // Along the edges too, which may be bent.
        const n = 32;
        for (poses) |p| for (0..n + 1) |i| {
            const t = @as(f64, @floatFromInt(i)) / n - 0.5;
            for ([4][2]f64{ .{ t, -0.5 }, .{ t, 0.5 }, .{ -0.5, t }, .{ 0.5, t } }) |at| {
                for (&low, &high, p.to(.{ at[0] * size[0], at[1] * size[1] })) |*l, *h, v| {
                    l.* = @min(l.*, v);
                    h.* = @max(h.*, v);
                }
            }
        };
        return .{ .x = low[0], .y = low[1], .w = @intFromFloat(@ceil((high[0] - low[0]) / cell)), .h = @intFromFloat(@ceil((high[1] - low[1]) / cell)) };
    }

    pub fn middle(g: Grid, x: usize, y: usize) [2]f64 {
        return .{ g.x + (@as(f64, @floatFromInt(x)) + 0.5) * cell, g.y + (@as(f64, @floatFromInt(y)) + 0.5) * cell };
    }
};

/// A rectangle of cells.
pub const Box = struct {
    x0: usize = 0,
    y0: usize = 0,
    x1: usize = 0,
    y1: usize = 0,

    pub fn width(b: Box) usize {
        return b.x1 - b.x0;
    }
    pub fn height(b: Box) usize {
        return b.y1 - b.y0;
    }

    /// Those that a picture may have a part in.
    pub fn of(g: Grid, p: anytype, size: [2]f64) Box {
        const own = Grid.around(&[1]@TypeOf(p){p}, size);
        const x = @max(0, (own.x - g.x) / cell);
        const y = @max(0, (own.y - g.y) / cell);
        return .{
            .x0 = @intFromFloat(@floor(x)),
            .y0 = @intFromFloat(@floor(y)),
            .x1 = @min(g.w, @as(usize, @intFromFloat(@ceil(x))) + own.w + 1),
            .y1 = @min(g.h, @as(usize, @intFromFloat(@ceil(y))) + own.h + 1),
        };
    }
};

/// How deep a place is inside a picture of `size`, in pixels from its nearest edge. Negative
/// outside.
pub fn depth(at: [2]f64, size: [2]f64) f64 {
    return @min(size[0] / 2 - @abs(at[0]), size[1] / 2 - @abs(at[1]));
}

/// The largest rectangle of cells that are all `full`.
pub fn inside(gpa: std.mem.Allocator, full: []const bool, w: usize) !Box {
    const tall = try gpa.alloc(usize, w + 1);
    defer gpa.free(tall);
    @memset(tall, 0);
    const Open = struct { from: usize, tall: usize };
    var stack: std.ArrayList(Open) = .empty;
    defer stack.deinit(gpa);
    var best: Box = .{};
    for (0..full.len / w) |y| {
        for (tall[0..w], full[y * w ..][0..w]) |*t, f| t.* = if (f) t.* + 1 else 0;
        stack.clearRetainingCapacity();
        // The last is always 0, which closes what is open.
        for (tall, 0..) |t, x| {
            var from = x;
            while (stack.items.len > 0 and stack.items[stack.items.len - 1].tall >= t) {
                const o = stack.pop().?;
                from = o.from;
                if (o.tall * (x - o.from) > best.width() * best.height()) best = .{ .x0 = o.from, .x1 = x, .y0 = y + 1 - o.tall, .y1 = y + 1 };
            }
            if (t > 0) try stack.append(gpa, .{ .from = from, .tall = t });
        }
    }
    return best;
}

/// The picture to be made.
pub const Canvas = struct {
    /// Its corner at the top left, in the whole.
    x: f64,
    y: f64,
    /// Its pixels for each of the whole, 1 at most.
    scale: f64,
    w: u32,
    h: u32,
    /// What it would be without limits.
    ideal: [2]u32,

    pub fn of(g: Grid, part: Box, limits: Limits) Canvas {
        const wide: f64 = @floatFromInt(part.width() * cell);
        const high: f64 = @floatFromInt(part.height() * cell);
        var scale: f64 = @min(1, limits.scale orelse 1);
        if (limits.side) |n| scale = @min(scale, @as(f64, @floatFromInt(n)) / @max(wide, high));
        if (limits.pixels) |n| scale = @min(scale, @sqrt(@as(f64, @floatFromInt(n)) / (wide * high)));
        return .{
            .x = g.x + @as(f64, @floatFromInt(part.x0 * cell)),
            .y = g.y + @as(f64, @floatFromInt(part.y0 * cell)),
            .scale = scale,
            // Whole pixels only, and never more than there is room for.
            .w = @max(1, @as(u32, @intFromFloat(@floor(wide * scale + 1e-6)))),
            .h = @max(1, @as(u32, @intFromFloat(@floor(high * scale + 1e-6)))),
            .ideal = .{ @intCast(part.width() * cell), @intCast(part.height() * cell) },
        };
    }
};

const testing = std.testing;

test "the largest rectangle inside" {
    const picture =
        \\.#####..
        \\.######.
        \\########
        \\.#######
        \\...####.
    ;
    var full: [40]bool = undefined;
    var n: usize = 0;
    for (picture) |ch| if (ch != '\n') {
        full[n] = ch == '#';
        n += 1;
    };
    const b = try inside(testing.allocator, &full, 8);
    try testing.expectEqual(Box{ .x0 = 1, .y0 = 0, .x1 = 6, .y1 = 4 }, b);
}

test "limits make it smaller, in proportion, and never larger" {
    const g: Grid = .{ .x = 0, .y = 0, .w = 1200, .h = 750 };
    const all: Box = .{ .x1 = 1200, .y1 = 750 };
    for ([_]Limits{ .{}, .{ .scale = 3 }, .{ .side = 19200 }, .{ .side = 16384 }, .{ .side = 16383 }, .{ .pixels = 1_000_003 }, .{ .side = 5000, .scale = 0.1 } }) |l| {
        const c: Canvas = .of(g, all, l);
        try testing.expect(c.scale <= 1);
        if (l.side) |n| try testing.expect(c.w <= n and c.h <= n);
        if (l.pixels) |n| try testing.expect(@as(u64, c.w) * c.h <= n);
        try testing.expectApproxEqAbs(1.6, @as(f64, @floatFromInt(c.w)) / @as(f64, @floatFromInt(c.h)), 0.003);
    }
    try testing.expectEqual(19200, Canvas.of(g, all, .{}).w);
    try testing.expectEqual(16384, Canvas.of(g, all, .{ .side = 16384 }).w);
}
