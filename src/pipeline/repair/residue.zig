//! Finds what drying left on film, for the user to go through: lines along the
//! edges of drops and runs, and faint round spots. `drying.zig` takes them away, and
//! has the last word on whether there is something.
//!
//! Both are denser than what is around them by less than the grain, so they only
//! show in averages over a larger part. For lines that part is long and narrow and
//! has to lie along the line, so it is tried in many directions at each place, and
//! the places where it stands out are then joined. How much it takes to stand out
//! depends on what else there is nearby: in foliage, everything does.
const std = @import("std");
const drying = @import("drying.zig");
const dust = @import("dust.zig");
const heal = @import("heal.zig");
const median = heal.median;
const masks = @import("../masks/masks.zig");
const parallel = @import("../../core/parallel.zig");
const Progress = @import("../../core/progress.zig").Progress;

const Speck = dust.Speck;

/// Deeper than this is dust, or the picture.
const deepest_line = 0.15;
const deepest_spot = 0.4;
/// The most there is any use in going through.
const most = 300;

/// What grain alone gives, in how much a cell differs from its neighbours, and so
/// the least there is, for lines and for each size of spot. Where there is more,
/// there is something in the picture.
const line_grain = 0.28;
const spot_grain = [sides.len]f32{ 0.38, 0.32, 0.25, 0.19 };

/// How far to trust what stands out where there is this much more than grain.
fn trust(busy: f32, even: f32) f32 {
    return std.math.pow(f32, @min(1, 1.15 * even / @max(1e-3, busy)), 3);
}
/// How far to trust it by the film right beside it, which a mark leaves alone and
/// what belongs to the picture mostly doesn't.
fn alone(rough: f32) f32 {
    const v = @min(1, 2.6 / @max(1e-3, rough));
    return v * v;
}
/// These make scores mean the same as those of dust.
const line_scale = 1.7;
const spot_scale = 2.9;

/// Look for marks in a scan, best first. What is returned lives in `arena`.
pub fn find(gpa: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, progress: *Progress) ![]Speck {
    const h = pixels.len / w;
    var work_state: std.heap.ArenaAllocator = .init(gpa);
    defer work_state.deinit();
    const work = work_state.allocator();
    // About as many cells for every scan, as a mark has the same size on film.
    const cell = @max(2, 4 * ((@max(w, h) + 2048) / 4096) / 2);
    if (w / cell < 8 * long or h / cell < 8 * long) return &.{};

    const fine = try Plane.init(work, w / cell, h / cell);
    parallel.rows(fine.h, Shrink{ .pixels = pixels, .w = w, .cell = cell, .out = fine }, Shrink.run);
    var out: std.ArrayList(Speck) = .empty;
    try lines(gpa, work, arena, pixels, w, fine, cell, &out, progress);
    try spots(gpa, work, arena, pixels, w, fine, cell, &out, progress);
    std.mem.sortUnstable(Speck, out.items, {}, struct {
        fn before(_: void, a: Speck, b: Speck) bool {
            return a.score > b.score;
        }
    }.before);
    return out.items[0..@min(most, out.items.len)];
}

pub const Plane = struct {
    w: usize,
    h: usize,
    data: []f32,

    pub fn init(gpa: std.mem.Allocator, w: usize, h: usize) !Plane {
        const p: Plane = .{ .w = w, .h = h, .data = try gpa.alloc(f32, w * h) };
        @memset(p.data, 0);
        return p;
    }
};

/// Light in stops, averaged over cells.
pub const Shrink = struct {
    pixels: []const f16,
    w: usize,
    cell: usize,
    out: Plane,

    pub fn run(c: Shrink, from: usize, to: usize) void {
        const n: f32 = @floatFromInt(c.cell * c.cell);
        for (from..to) |y| for (c.out.data[y * c.out.w ..][0..c.out.w], 0..) |*o, x| {
            var sum: f32 = 0;
            for (0..c.cell) |j| for (c.pixels[(y * c.cell + j) * c.w + x * c.cell ..][0..c.cell]) |v| {
                sum += v;
            };
            o.* = @log2(@max(1e-4, sum / n));
        };
    }
};

/// How much a cell differs from its neighbours, in each tile. In even areas that
/// is only grain.
const Grain = struct {
    in: Plane,
    out: Plane,

    fn run(c: Grain, from: usize, to: usize) void {
        var some: [2 * tile * 2 * tile / 4]f32 = undefined;
        for (from..to) |ty| for (0..c.out.w) |tx| {
            const x0 = @max(1, (tx * tile) -| tile / 2);
            const y0 = (ty * tile) -| tile / 2;
            var n: usize = 0;
            var y = y0;
            while (y < @min(c.in.h, y0 + 2 * tile)) : (y += 2) {
                var x = x0;
                while (x < @min(c.in.w - 1, x0 + 2 * tile - 1)) : (x += 2) {
                    const at = c.in.data[y * c.in.w + x - 1 ..][0..3];
                    some[n] = @abs(at[1] - (at[0] + at[2]) / 2);
                    n += 1;
                }
            }
            c.out.data[ty * c.out.w + tx] = if (n < 32) 0 else @max(1e-4, median(some[0..n]));
        };
    }
};

// ---- lines

/// Cells of a line's own plane, twice as large as the finest.
const long = 25;
pub const turns = 24;
/// Rows across it: the line itself, and the film on both sides.
const core = [_]f32{ -1, 0, 1 };
const flank = [_]f32{ 3, 4, 5 };
pub const tile = 48;
/// A line begins where it is this clear, and goes on while it is that clear.
const start_at = 4.0;
const go_on = 2.2;
/// Cells from one place on a line to the next.
const stride = 5;

pub fn direction(turn: usize) [2]f32 {
    const a = std.math.pi * @as(f32, @floatFromInt(turn)) / turns;
    return .{ @cos(a), @sin(a) };
}

pub const Ridges = struct {
    in: Plane,
    /// How much denser than both sides, for the direction where that is most.
    best: Plane,
    turn: []u8,
    /// How much it usually differs, in each tile.
    usual: Plane,

    const margin = long / 2 + 6;

    fn run(c: Ridges, from: usize, to: usize) void {
        const w = c.in.w;
        const stride_y: isize = @intCast(w);
        for (0..turns) |t| {
            const d = direction(t);
            var along: [long]isize = undefined;
            for (&along, 0..) |*o, i| {
                const k = @as(f32, @floatFromInt(i)) - long / 2;
                o.* = @as(isize, @intFromFloat(@round(k * d[1]))) * stride_y + @as(isize, @intFromFloat(@round(k * d[0])));
            }
            var across: [3][3]isize = undefined;
            for (&across, [_]f32{ 0, -1, 1 }) |*row, side| for (row, core, flank) |*o, a, b| {
                const k = if (side == 0) a else side * b;
                o.* = @as(isize, @intFromFloat(@round(k * d[0]))) * stride_y + @as(isize, @intFromFloat(@round(-k * d[1])));
            };
            for (@max(from, margin)..@max(@max(from, margin), @min(to, c.in.h - margin))) |y| {
                var x: usize = margin;
                const lanes = 8;
                const V = @Vector(lanes, f32);
                while (x + margin + lanes <= w) : (x += lanes) {
                    var part: [3]V = @splat(@splat(0));
                    for (&part, across) |*sum, row| for (row) |a| for (along) |b| {
                        const i: usize = @intCast(@as(isize, @intCast(y * w + x)) + a + b);
                        sum.* += c.in.data[i..][0..lanes].*;
                    };
                    const scale: V = @splat(1.0 / @as(f32, 3 * long));
                    const v = (@min(part[1], part[2]) - part[0]) * scale;
                    const now: [lanes]f32 = v;
                    for (now, x..) |one, i| if (one > c.best.data[y * w + i]) {
                        c.best.data[y * w + i] = one;
                        c.turn[y * w + i] = @intCast(t);
                    };
                }
            }
        }
    }
};

/// The usual size of what is not 0, per tile.
pub const Usual = struct {
    in: Plane,
    out: Plane,

    pub fn run(c: Usual, from: usize, to: usize) void {
        var some: [2 * tile * 2 * tile / 4]f32 = undefined;
        for (from..to) |ty| for (0..c.out.w) |tx| {
            // From twice the size, so that tiles overlap.
            const x0 = (tx * tile) -| tile / 2;
            const y0 = (ty * tile) -| tile / 2;
            var n: usize = 0;
            var y = y0;
            while (y < @min(c.in.h, y0 + 2 * tile)) : (y += 2) {
                var x = x0;
                while (x < @min(c.in.w, x0 + 2 * tile)) : (x += 2) {
                    const v = c.in.data[y * c.in.w + x];
                    if (v <= 0) continue;
                    some[n] = v;
                    n += 1;
                }
            }
            c.out.data[ty * c.out.w + tx] = if (n < 32) std.math.inf(f32) else @max(1e-4, median(some[0..n]));
        };
    }
    pub fn at(p: Plane, x: usize, y: usize) f32 {
        return p.data[@min(p.h - 1, y / tile) * p.w + @min(p.w - 1, x / tile)];
    }
};

/// Differences from what is around, none of them large, so that a single lamp
/// doesn't count as a line in every direction.
const Flatten = struct {
    in: Plane,
    out: Plane,
    const reach = 6;
    const limit = 0.12;

    fn run(c: Flatten, from: usize, to: usize) void {
        for (from..to) |y| for (0..c.in.w) |x| {
            var ring: [16]f32 = undefined;
            for (&ring, 0..) |*o, i| {
                const a = std.math.tau * @as(f32, @floatFromInt(i)) / 16;
                const px = @as(f32, @floatFromInt(x)) + reach * @cos(a);
                const py = @as(f32, @floatFromInt(y)) + reach * @sin(a);
                const ix: usize = @intFromFloat(std.math.clamp(@round(px), 0, @as(f32, @floatFromInt(c.in.w - 1))));
                const iy: usize = @intFromFloat(std.math.clamp(@round(py), 0, @as(f32, @floatFromInt(c.in.h - 1))));
                o.* = c.in.data[iy * c.in.w + ix];
            }
            const middle = median(&ring);
            c.out.data[y * c.in.w + x] = middle + std.math.clamp(c.in.data[y * c.in.w + x] - middle, -limit, limit);
        };
    }
};

const after_ridges = 200;
const after_lines = 350;
const after_blobs = 500;

fn lines(gpa: std.mem.Allocator, work: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, fine: Plane, cell: usize, out: *std.ArrayList(Speck), progress: *Progress) !void {
    const half = try Plane.init(work, fine.w / 2, fine.h / 2);
    for (0..half.h) |y| for (0..half.w) |x| {
        const i = 2 * y * fine.w + 2 * x;
        half.data[y * half.w + x] = (fine.data[i] + fine.data[i + 1] + fine.data[i + fine.w] + fine.data[i + fine.w + 1]) / 4;
    };
    const flat = try Plane.init(work, half.w, half.h);
    parallel.rows(half.h, Flatten{ .in = half, .out = flat }, Flatten.run);

    const r: Ridges = .{
        .in = flat,
        .best = try .init(work, half.w, half.h),
        .turn = try work.alloc(u8, half.w * half.h),
        .usual = try .init(work, half.w / tile + 1, half.h / tile + 1),
    };
    @memset(r.turn, 0);
    // About as much of the time as each takes, in thousandths.
    try progress.stage(after_ridges, 1);
    parallel.rows(half.h, r, Ridges.run);
    parallel.rows(r.usual.h, Usual{ .in = r.best, .out = r.usual }, Usual.run);
    const grain = try Plane.init(work, r.usual.w, r.usual.h);
    parallel.rows(grain.h, Grain{ .in = half, .out = grain }, Grain.run);
    // From here on in how many times the usual it is.
    for (0..half.h) |y| for (0..half.w) |x| {
        r.best.data[y * half.w + x] /= Usual.at(r.usual, x, y);
    };

    const size: f32 = @floatFromInt(2 * cell);
    const paths = try chains(work, &r);
    try progress.stage(after_lines, paths.len);
    for (paths) |path| {
        if (!progress.next()) return error.Stopped;
        if (path.len < 6) continue;
        var clear: f32 = 0;
        for (path) |p| clear += r.best.data[p[1] * half.w + p[0]];
        clear /= float(path.len);
        const xy = try work.alloc([2]i32, path.len);
        for (xy, path) |*o, p| o.* = .{ @intFromFloat((float(p[0]) + 0.5) * size), @intFromFloat((float(p[1]) + 0.5) * size) };
        // A longer one is less likely to be chance.
        const middle = path[path.len / 2];
        const score = clear * std.math.pow(f32, float(path.len) / 10, 0.25) / line_scale *
            trust(Usual.at(r.usual, middle[0], middle[1]) / Usual.at(grain, middle[0], middle[1]), line_grain);
        if (score < dust.least_score) continue;
        const spot: heal.Spot = .{ .kind = .drying, .radius = 5.5 * size, .points = .{ .xy = xy } };
        const judged = try drying.judge(gpa, pixels, w, spot) orelse continue;
        if (judged.depth >= 0 or judged.depth < -deepest_line) continue;
        const final = score * alone(judged.rough);
        if (final >= dust.least_score) try add(arena, out, spot, final, judged.depth);
    }
}

/// Join the places that stand out into lines, from the clearest on.
pub fn chains(work: std.mem.Allocator, r: *const Ridges) ![]const []const [2]usize {
    const w = r.best.w;
    const h = r.best.h;
    var out: std.ArrayList([]const [2]usize) = .empty;
    var seeds: std.ArrayList(u32) = .empty;
    for (r.best.data, 0..) |v, i| if (v >= start_at) try seeds.append(work, @intCast(i));
    std.mem.sortUnstable(u32, seeds.items, r.best.data, struct {
        fn before(v: []f32, a: u32, b: u32) bool {
            return v[a] > v[b];
        }
    }.before);
    const seen = try work.alloc(bool, r.best.data.len);
    @memset(seen, false);
    var path: std.ArrayList([2]usize) = .empty;
    for (seeds.items) |seed| {
        if (seen[seed]) continue;
        path.clearRetainingCapacity();
        for ([_]f32{ -1, 1 }) |way| {
            var at: [2]usize = .{ seed % w, seed / w };
            var d = direction(r.turn[seed]);
            d = .{ way * d[0], way * d[1] };
            if (way > 0) {
                std.mem.reverse([2]usize, path.items);
                try path.append(work, at);
            }
            while (path.items.len < 2000) {
                const next = follow(r, seen, at, d) orelse break;
                const step: [2]f32 = .{ float(next[0]) - float(at[0]), float(next[1]) - float(at[1]) };
                at = next;
                // The way the filter lies there, whichever end is ahead.
                const e = direction(r.turn[at[1] * w + at[0]]);
                const s: f32 = if (e[0] * step[0] + e[1] * step[1] < 0) -1 else 1;
                d = .{ s * e[0], s * e[1] };
                try path.append(work, at);
                if (loops(path.items)) break;
            }
        }
        for (path.items, 0..) |b, i| {
            const a = path.items[i -| 1];
            for (0..stride + 1) |k| {
                const t = float(k) / stride;
                const x: usize = @intFromFloat(@round(std.math.lerp(float(a[0]), float(b[0]), t)));
                const y: usize = @intFromFloat(@round(std.math.lerp(float(a[1]), float(b[1]), t)));
                for (y -| 5..@min(h, y + 6)) |j| @memset(seen[j * w + (x -| 5) .. j * w + @min(w, x + 6)], true);
            }
        }
        try out.append(work, try work.dupe([2]usize, path.items));
    }
    return out.items;
}

fn follow(r: *const Ridges, seen: []const bool, at: [2]usize, d: [2]f32) ?[2]usize {
    const w = r.best.w;
    // Over a weak place if it goes on after it.
    for ([_]f32{ stride, 2 * stride }) |far| {
        var top: f32 = go_on;
        var found: ?[2]usize = null;
        for (0..5) |k| {
            const side = float(k) - 2;
            const x = float(at[0]) + far * d[0] - side * d[1];
            const y = float(at[1]) + far * d[1] + side * d[0];
            if (x < 0 or y < 0 or x >= float(w) - 1 or y >= float(r.best.h) - 1) continue;
            const p: [2]usize = .{ @intFromFloat(@round(x)), @intFromFloat(@round(y)) };
            const i = p[1] * w + p[0];
            if (seen[i]) continue;
            const e = direction(r.turn[i]);
            if (@abs(e[0] * d[0] + e[1] * d[1]) < 0.8) continue;
            const v = r.best.data[i] - 0.1 * @abs(side);
            if (v > top) {
                top = v;
                found = p;
            }
        }
        if (found) |p| return p;
    }
    return null;
}

/// Whether the last place is back at an earlier one.
fn loops(path: []const [2]usize) bool {
    const p = path[path.len - 1];
    for (path[0..path.len -| 4]) |q| {
        const x = float(p[0]) - float(q[0]);
        const y = float(p[1]) - float(q[1]);
        if (x * x + y * y < stride * stride) return true;
    }
    return false;
}

fn add(arena: std.mem.Allocator, out: *std.ArrayList(Speck), s: heal.Spot, score: f32, depth: f32) !void {
    const list = try arena.alloc(heal.Spot, 1);
    list[0] = s;
    list[0].points.xy = try arena.dupe([2]i32, s.points.xy);
    try out.append(arena, .{ .spots = list, .score = score, .depth = -depth });
}

// ---- spots

/// Halves of the side of a square about as large as the spot, in cells.
const sides = [_]usize{ 2, 3, 4, 6 };

const Blobs = struct {
    sums: []const f64,
    in: Plane,
    side: usize,
    out: Plane,

    fn mean(c: Blobs, x: isize, y: isize) f32 {
        const r: isize = @intCast(c.side);
        const w = c.in.w + 1;
        const x0: usize = @intCast(x - r);
        const y0: usize = @intCast(y - r);
        const n = 2 * c.side + 1;
        const v = c.sums[(y0 + n) * w + x0 + n] - c.sums[y0 * w + x0 + n] - c.sums[(y0 + n) * w + x0] + c.sums[y0 * w + x0];
        return @floatCast(v / float(n * n));
    }
    fn run(c: Blobs, from: usize, to: usize) void {
        const step: isize = @intCast(2 * c.side + 1 + c.side / 2);
        const margin = 4 * c.side + 3;
        for (from..to) |y| {
            const row = c.out.data[y * c.out.w ..][0..c.out.w];
            @memset(row, 0);
            if (y < margin or y + margin >= c.in.h) continue;
            for (margin..c.in.w - margin) |x| {
                const px: isize = @intCast(x);
                const py: isize = @intCast(y);
                const here = c.mean(px, py);
                var low: f32 = std.math.inf(f32);
                var sum: f32 = 0;
                for ([_]isize{ -1, 0, 1 }) |j| for ([_]isize{ -1, 0, 1 }) |i| {
                    if (i == 0 and j == 0) continue;
                    const v = c.mean(px + i * step, py + j * step) - here;
                    low = @min(low, v);
                    sum += v / 8;
                };
                // As a line or an edge, it would be like what is on some side.
                row[x] = @max(0, @min(sum, 2.5 * low));
            }
        }
    }
};

fn spots(gpa: std.mem.Allocator, work: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, fine: Plane, cell: usize, out: *std.ArrayList(Speck), progress: *Progress) !void {
    const sums = try work.alloc(f64, (fine.w + 1) * (fine.h + 1));
    @memset(sums, 0);
    for (0..fine.h) |y| {
        var row: f64 = 0;
        for (0..fine.w) |x| {
            row += fine.data[y * fine.w + x];
            sums[(y + 1) * (fine.w + 1) + x + 1] = sums[y * (fine.w + 1) + x + 1] + row;
        }
    }
    const Peak = struct { x: usize, y: usize, side: usize, score: f32 };
    var peaks: std.ArrayList(Peak) = .empty;
    const plane = try Plane.init(work, fine.w, fine.h);
    const usual = try Plane.init(work, fine.w / tile + 1, fine.h / tile + 1);
    const grain = try Plane.init(work, usual.w, usual.h);
    parallel.rows(grain.h, Grain{ .in = fine, .out = grain }, Grain.run);
    try progress.stage(after_blobs, sides.len);
    for (sides, spot_grain) |side, even| {
        if (!progress.next()) return error.Stopped;
        parallel.rows(fine.h, Blobs{ .sums = sums, .in = fine, .side = side, .out = plane }, Blobs.run);
        parallel.rows(usual.h, Usual{ .in = plane, .out = usual }, Usual.run);
        for (1..fine.h - 1) |y| for (1..fine.w - 1) |x| {
            const v = plane.data[y * fine.w + x];
            if (v == 0) continue;
            const clear = v / Usual.at(usual, x, y);
            const score = clear / spot_scale * trust(Usual.at(usual, x, y) / Usual.at(grain, x, y), even);
            if (score < dust.least_score) continue;
            const top = for (y - 1..y + 2) |j| {
                if (std.mem.max(f32, plane.data[j * fine.w + x - 1 ..][0..3]) > v) break false;
            } else true;
            if (top) try peaks.append(work, .{ .x = x, .y = y, .side = side, .score = score });
        };
    }
    std.mem.sortUnstable(Peak, peaks.items, {}, struct {
        fn before(_: void, a: Peak, b: Peak) bool {
            return a.score > b.score;
        }
    }.before);
    const size: f32 = @floatFromInt(cell);
    const lines_found = out.items.len;
    // All at once, as this takes the longest by far.
    const tried = peaks.items[0..@min(4 * most, peaks.items.len)];
    const list = try work.alloc(Try, tried.len);
    for (list, tried) |*t, p| t.* = .{
        .xy = .{.{ @intFromFloat((float(p.x) + 0.5) * size), @intFromFloat((float(p.y) + 0.5) * size) }},
        .radius = size * @max(6, 2.6 * (float(p.side) + 0.5) * 1.13),
        .score = p.score,
    };
    try progress.stage(1000, list.len);
    parallel.rows(list.len, Trying{ .gpa = gpa, .pixels = pixels, .w = w, .list = list, .progress = progress }, Trying.run);
    if (progress.stopped.load(.monotonic)) return error.Stopped;
    next: for (list) |*t| {
        const judged = t.judged orelse continue;
        if (judged.depth >= 0 or judged.depth < -deepest_spot) continue;
        const score = t.score * alone(judged.rough);
        if (score < dust.least_score) continue;
        var instead: ?usize = null;
        for (out.items, 0..) |o, i| for (o.spots) |q| {
            // Where a line was found, a clearer part of it isn't a spot. But a
            // clear spot looks like a short line, whichever way one tries.
            const line = i < lines_found and q.points.xy.len > 1;
            const reach = if (line) q.radius * 0.6 else @max(q.radius, t.radius);
            if (q.distance(masks.vec(t.xy[0]), false) >= reach) continue;
            if (!line or q.points.xy.len > 9 or score <= o.score or instead != null) continue :next;
            instead = i;
        };
        if (instead) |i| {
            try add(arena, out, t.spot(), score, judged.depth);
            out.items[i] = out.pop().?;
            continue;
        }
        try add(arena, out, t.spot(), score, judged.depth);
    }
}

const Try = struct {
    xy: [1][2]i32,
    radius: f32,
    score: f32,
    judged: ?drying.Judged = null,

    fn spot(t: *const Try) heal.Spot {
        return .{ .kind = .drying, .radius = t.radius, .points = .{ .xy = &t.xy } };
    }
};

const Trying = struct {
    gpa: std.mem.Allocator,
    pixels: []const f16,
    w: usize,
    list: []Try,
    progress: *Progress,

    fn run(c: Trying, from: usize, to: usize) void {
        // Without memory for it, it counts as nothing found.
        for (c.list[from..to]) |*t| if (c.progress.next()) {
            t.judged = drying.judge(c.gpa, c.pixels, c.w, t.spot()) catch null;
        };
    }
};

fn float(v: usize) f32 {
    return @floatFromInt(v);
}

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 1800;
    const h = 1400;

    /// Film with grain, and foliage in its right part if `picture`.
    fn make(gpa: std.mem.Allocator, picture: bool) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(11);
        const r = random.random();
        var leaves: [900][4]f32 = undefined;
        for (&leaves) |*l| l.* = .{ 1200 + 600 * r.float(f32), h * r.float(f32), 6 + 14 * r.float(f32), 0.5 * r.floatNorm(f32) };
        for (pixels, 0..) |*p, i| p.* = @floatCast(-3 + 0.0002 * float(i % w) + 0.12 * r.floatNorm(f32));
        if (picture) for (leaves) |l| blob(pixels, l[0], l[1], l[2], l[3]);
        return pixels;
    }
    /// Until `finish`, values are in stops.
    fn finish(pixels: []f16) void {
        for (pixels) |*p| p.* = @floatCast(@exp2(@as(f32, p.*)));
    }
    fn blob(pixels: []f16, x: f32, y: f32, r: f32, depth: f32) void {
        const x0: usize = @intFromFloat(@max(0, x - r));
        const y0: usize = @intFromFloat(@max(0, y - r));
        for (y0..@min(h, y0 + @as(usize, @intFromFloat(2 * r)) + 2)) |j| for (x0..@min(w, x0 + @as(usize, @intFromFloat(2 * r)) + 2)) |i| {
            const d = @sqrt((float(i) - x) * (float(i) - x) + (float(j) - y) * (float(j) - y));
            pixels[j * w + i] += @floatCast(depth * std.math.clamp((r - d) / 5, 0, 1));
        };
    }
    fn middle(y: f32) f32 {
        return 400 + 60 * @sin(y / 260);
    }
};

test "lines and spots fainter than the grain are found, but not foliage" {
    var progress: Progress = .{};
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa, true);
    defer gpa.free(pixels);
    for (200..1200) |y| for (0..TestFilm.w) |x| {
        const d = (float(x) - TestFilm.middle(float(y))) / 7;
        if (@abs(d) < 4) pixels[y * TestFilm.w + x] -= @floatCast(0.05 * @exp(-0.5 * d * d));
    };
    const at = [_][2]i32{ .{ 750, 350 }, .{ 900, 1050 } };
    for (at) |p| TestFilm.blob(pixels, @floatFromInt(p[0]), @floatFromInt(p[1]), 22, -0.12);
    TestFilm.finish(pixels);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var length: f32 = 0;
    var seen: [at.len]bool = @splat(false);
    var leaves: usize = 0;
    for (try find(gpa, arena.allocator(), pixels, TestFilm.w, &progress)) |s| {
        // What is shown to begin with.
        if (s.score < 2.05) continue;
        const spot = s.spots[0];
        const xy = spot.points.xy;
        // A few of the 900 leaves are as lonely as a spot.
        if (xy[0][0] >= 1200) {
            leaves += 1;
            continue;
        }
        // The best come first.
        try std.testing.expectEqual(0, leaves);
        if (xy.len > 1) {
            for (xy) |p| if (p[1] > 250 and p[1] < 1150) {
                try std.testing.expect(@abs(TestFilm.middle(@floatFromInt(p[1])) - @as(f32, @floatFromInt(p[0]))) < 25);
            };
            length += @floatFromInt(@abs(xy[xy.len - 1][1] - xy[0][1]));
        }
        for (at, &seen) |p, *o| if (spot.distance(masks.vec(p), false) < 12) {
            o.* = true;
        };
    }
    try std.testing.expect(length > 800 and length < 1250);
    try std.testing.expect(seen[0] and seen[1]);
    try std.testing.expect(leaves < 8);
}

test "nothing is found in clean film" {
    var progress: Progress = .{};
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa, false);
    defer gpa.free(pixels);
    TestFilm.finish(pixels);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for (try find(gpa, arena.allocator(), pixels, TestFilm.w, &progress)) |s| try std.testing.expect(s.score < 2.05);
    try std.testing.expectEqual(0, (try find(gpa, arena.allocator(), pixels[0..10_000], 100, &progress)).len);
}
