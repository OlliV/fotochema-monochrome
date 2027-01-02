//! Repairs with a neural network: instead of copying film from nearby, it makes up what
//! could be under the stroke by all that is around it, so lines and edges go on.
//!
//! The network (src/platform/inpaint.m) fills holes in finished pictures of 512 by 512. So a
//! square around the stroke is made to look like one, by what is in it and never by the
//! grade, or repairs would change with that. What comes back is evened out to meet its
//! surroundings, gets grain from nearby, as it has less than the scan, and goes back to
//! the values of the scan.
//!
//! The same scan and stroke always give the same repair, so only the stroke is saved, with the
//! name of the model. Without the model the repair is a copy, as others are.
const std = @import("std");
const c = @import("c");
const heal = @import("heal.zig");
const models = @import("../../platform/models.zig");
const Area = heal.Area;
const Patch = heal.Patch;
const Spot = heal.Spot;

const pages = std.heap.page_allocator;
/// Cells along each side of what the network sees. In small repairs, one is a pixel.
const cells = c.FC_INPAINT_SIDE;
/// How much wider than a stroke its square is.
const room = 2.2;
/// Most of a square that may be hole. With more there is too little to go by.
const most_hole = 0.3;
/// How far around the hole to look at how well the filling meets the rest, in cells.
const ring = 8;
/// How much more contrast a picture with little of it may get.
const most_contrast = 5;
/// Sides of the pieces grain is put together from. They overlap by half.
const piece = 64;
/// How long a stroke may get before it is made into several repairs.
pub const longest = 2500;

// ------------------------------------------------------------- the network

/// Kept open, as opening it takes longer than a repair.
var open: ?struct { model: usize, net: *c.FcInpainter } = null;
/// Files that are not what they should be, and aren't read for each repair again.
var broken: [models.count]bool = @splat(false);
/// The picture is repaired in the window, and in exports in the background.
var mutex: std.Io.Mutex = .init;

const Network = struct {
    net: *c.FcInpainter,

    fn run(n: Network, in: []const f32, hole: []const f32, out: []f32) bool {
        return c.fc_inpainter_run(n.net, in.ptr, hole.ptr, out.ptr);
    }
};

/// Whether repairs made with this model are made with it, as far as is known.
pub fn works(name: []const u8) bool {
    const i = models.known(.heal, name) orelse return false;
    return models.ready[i] and !broken[i];
}

/// Gives back what the network takes up until the next repair, and tries files again that
/// were broken.
pub fn rest() void {
    const io = models.io orelse return;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (open) |o| c.fc_inpainter_close(o.net);
    open = null;
    broken = @splat(false);
}

/// Null if the model isn't there or fails. Then nothing was changed.
pub fn apply(gpa: std.mem.Allocator, planes: [3][]f16, w: usize, s: Spot) !?[3]Patch {
    if (!works(s.model.slice())) return null;
    const io = models.io orelse return null;
    const model = models.known(.heal, s.model.slice()).?;
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    if (open) |o| if (o.model != model) {
        c.fc_inpainter_close(o.net);
        open = null;
    };
    if (open == null) {
        const net = c.fc_inpainter_open(@intCast(model), models.path(model).ptr) orelse {
            broken[model] = true;
            return null;
        };
        open = .{ .model = model, .net = net };
    }
    return fillWith(gpa, planes, w, s, Network{ .net = open.?.net }) catch |e| switch (e) {
        error.Failed => null,
        else => |other| other,
    };
}

// ------------------------------------------------------------- the picture

/// From the values of the scan to those of a finished picture and back, by the middle value
/// of each color around the repair. Noise is about as strong in light and dark in it.
const Look = struct {
    usual: f32,
    /// How much more contrast it gets, the same in all colors. The network is a little off
    /// everywhere, and that counts for more where there is less.
    contrast: f32 = 1,
    /// The value of what is blown out around it, if anything is.
    blown: ?f32 = null,

    /// Where the middle value goes without that, and about where with it.
    const middle = 0.465;

    /// Goes on a little below black, or noise would get brighter there.
    const below = 0.02;

    fn there(l: Look, v: f32) f32 {
        const t = @sqrt(@max(0, v / l.usual + below)) - @sqrt(@as(f32, below));
        return middle + l.contrast * (t / (1 + @abs(t)) - middle);
    }
    fn back(l: Look, v: f32) f32 {
        const u = std.math.clamp(middle + (v - middle) / l.contrast, -0.5, 0.995);
        const t = @max(0, u / (1 - @abs(u)) + @sqrt(@as(f32, below)));
        return l.usual * (t * t - below);
    }
    /// The same with grain, but for what is blown out: all of it is the same there, and the
    /// least difference between colors would show.
    fn grainy(l: Look, v: f32, grain: f32) f32 {
        const out = l.back(v + grain);
        const most = l.blown orelse return out;
        return std.math.lerp(out, most, std.math.clamp((l.back(v) / most - 0.85) / 0.1, 0, 1));
    }
};

const Scan = struct {
    planes: [3][]f16,
    w: usize,
    h: usize,

    /// Mirrored beyond the edges.
    fn index(s: Scan, x: i64, y: i64) usize {
        return mirrored(y, s.h) * s.w + mirrored(x, s.w);
    }
};

fn mirrored(x: i64, len: usize) usize {
    if (len == 1) return 0;
    const last: i64 = @intCast(len - 1);
    const v = @mod(x, 2 * last);
    return @intCast(if (v > last) 2 * last - v else v);
}

/// What is to be repaired, as far as it is in the picture.
const Hole = struct {
    area: Area,
    /// Squared distances to the middle of the stroke.
    dist: []const f32,
    /// Squared radius of the brush.
    limit: f32,
    /// What is still to be filled.
    left: []bool,

    fn place(o: Hole, x: i64, y: i64) ?usize {
        const a = o.area;
        if (x < a.x0 or y < a.y0 or x >= a.x1 or y >= a.y1) return null;
        return (@as(usize, @intCast(y)) - a.y0) * a.width() + @as(usize, @intCast(x)) - a.x0;
    }
    fn isLeft(o: Hole, x: i64, y: i64) bool {
        return if (o.place(x, y)) |i| o.left[i] else false;
    }
    /// Whether any of it was there in the beginning.
    fn was(o: Hole, x: i64, y: i64) bool {
        return if (o.place(x, y)) |i| o.dist[i] < o.limit else false;
    }

    /// How much of a square of this size would be hole, where it is most.
    fn share(o: Hole, gpa: std.mem.Allocator, width: usize) !f32 {
        const step = 16;
        const n = o.area.width() / step + 1;
        const m = o.area.height() / step + 1;
        // Sums of all to the left and above.
        const sums = try gpa.alloc(u32, (n + 1) * (m + 1));
        defer gpa.free(sums);
        @memset(sums, 0);
        for (0..m) |y| for (0..n) |x| {
            const at = @min(y * step, o.area.height() - 1) * o.area.width() + @min(x * step, o.area.width() - 1);
            const i = (y + 1) * (n + 1) + x + 1;
            sums[i] = sums[i - 1] + sums[i - n - 1] - sums[i - n - 2] + @intFromBool(o.dist[at] < o.limit);
        };
        const half = width / 2 / step;
        var most: u32 = 0;
        for (0..m) |y| for (0..n) |x| {
            const x0 = x -| half;
            const y0 = y -| half;
            const x1 = @min(n, x + half + 1);
            const y1 = @min(m, y + half + 1);
            most = @max(most, sums[y1 * (n + 1) + x1] + sums[y0 * (n + 1) + x0] - sums[y0 * (n + 1) + x1] - sums[y1 * (n + 1) + x0]);
        };
        const all: f32 = @floatFromInt((2 * half + 1) * (2 * half + 1));
        return @as(f32, @floatFromInt(most)) / all;
    }

    /// As small as will do, since repairs in large squares are less sharp. All of what was
    /// painted over like a thing goes into one, while a hair is followed in several.
    fn side(o: Hole, gpa: std.mem.Allocator) !usize {
        const whole: f32 = @max(cells, room * @as(f32, @floatFromInt(@max(o.area.width(), o.area.height()))));
        var out: f32 = cells;
        while (out < whole and (out < 4 * @sqrt(o.limit) or try o.share(gpa, @intFromFloat(out)) > most_hole)) out *= 1.5;
        return 2 * @as(usize, @intFromFloat(@ceil(@min(out, whole) / 2)));
    }

    /// The middle of the next square to fill, whose inner three quarters have something
    /// left. Null if nothing is.
    fn next(o: Hole, side_: usize) ?[2]i64 {
        const a = o.area;
        const reach = side_ * 3 / 4 - 2;
        const w = a.width();
        const y0 = (std.mem.indexOfScalar(bool, o.left, true) orelse return null) / w;
        const y1 = @as(usize, @min(a.height(), y0 + reach));
        var x0 = w;
        for (y0..y1) |y| x0 = @min(x0, std.mem.indexOfScalar(bool, o.left[y * w ..][0..w], true) orelse w);
        var x1 = x0;
        var top = y1;
        var bottom = y0;
        for (y0..y1) |y| for (x0..@min(w, x0 + reach)) |x| if (o.left[y * w + x]) {
            x1 = @max(x1, x);
            top = @min(top, y);
            bottom = @max(bottom, y);
        };
        return .{ @intCast(a.x0 + (x0 + x1) / 2), @intCast(a.y0 + (top + bottom) / 2) };
    }
};

fn fillWith(gpa: std.mem.Allocator, planes: [3][]f16, w: usize, s: Spot, network: anytype) ![3]Patch {
    const scan: Scan = .{ .planes = planes, .w = w, .h = planes[0].len / w };
    const radius = s.size();
    const area: Area = .around(s, radius, scan.w, scan.h);
    const n = area.width();
    var out: [3]Patch = undefined;
    var made: usize = 0;
    errdefer for (out[0..made], planes[0..made]) |p, plane| {
        p.undo(plane, w);
        p.deinit(gpa);
    };
    for (&out, planes) |*p, plane| {
        p.* = .{ .spot = s, .area = area, .before = try gpa.alloc(f16, n * area.height()) };
        for (0..area.height()) |y| @memcpy(p.before[y * n ..][0..n], plane[(area.y0 + y) * w + area.x0 ..][0..n]);
        made += 1;
    }
    if (area.isEmpty()) return out;

    const dist = try heal.distances(gpa, s, area, radius);
    defer gpa.free(dist);
    const left = try gpa.alloc(bool, dist.len);
    defer gpa.free(left);
    for (left, dist) |*l, d| l.* = d < radius * radius;
    const hole: Hole = .{ .area = area, .dist = dist, .limit = radius * radius, .left = left };
    const side = try hole.side(gpa);
    while (hole.next(side)) |middle| try fillSquare(gpa, scan, hole, middle, side, network);

    // Soft at the edge, as copies are.
    const fade = std.math.clamp(radius * 0.15, 1.5, 8);
    for (0..area.height()) |y| for (0..n) |x| {
        const i = y * n + x;
        if (dist[i] >= radius * radius) continue;
        const cover = @min(1, (radius - @sqrt(dist[i])) / fade);
        for (out, planes) |p, plane| {
            const o = &plane[(area.y0 + y) * w + area.x0 + x];
            o.* = @floatCast(std.math.lerp(@as(f32, p.before[i]), @as(f32, o.*), cover));
        }
    };
    return out;
}

/// Where a square starts along one side: inside the picture, if it has room.
fn startOf(middle: i64, side: usize, len: usize) i64 {
    const first = middle - @as(i64, @intCast(side / 2));
    const last = @as(i64, @intCast(len)) - @as(i64, @intCast(side));
    return if (last < 0) @divFloor(last, 2) else std.math.clamp(first, 0, last);
}

fn fillSquare(gpa: std.mem.Allocator, scan: Scan, hole: Hole, middle: [2]i64, side: usize, network: anytype) !void {
    const all = cells * cells;
    const x0 = startOf(middle[0], side, scan.w);
    const y0 = startOf(middle[1], side, scan.h);
    const scale = @as(f32, @floatFromInt(side)) / cells;

    const held = try pages.alloc(f32, 9 * all);
    defer pages.free(held);
    const in = held[0 .. 3 * all];
    const out = held[3 * all ..][0 .. 3 * all];
    const mask = held[6 * all ..][0..all];
    const near = held[7 * all ..][0..all];
    const off = held[8 * all ..][0..all];

    // Smaller, without what is in the hole. A cell with any hole in it is filled.
    @memset(held, 0);
    for (0..side) |y| {
        const down = shareOf(y, scale);
        for (0..side) |x| {
            const px = x0 + @as(i64, @intCast(x));
            const py = y0 + @as(i64, @intCast(y));
            const across = shareOf(x, scale);
            // What is mirrored beyond the edges may be hole as well.
            const left = hole.isLeft(@intCast(mirrored(px, scan.w)), @intCast(mirrored(py, scan.h)));
            const at = scan.index(px, py);
            for (down) |dy| for (across) |dx| {
                const much = dy.much * dx.much;
                if (much <= 1e-4) continue;
                const cell = dy.cell * cells + dx.cell;
                if (left) {
                    mask[cell] = 1;
                    continue;
                }
                near[cell] += much;
                for (0..3) |k| in[k * all + cell] += much * @as(f32, scan.planes[k][at]);
            };
        }
    }
    // One more all around, as what is next to a hole often has some of it.
    widen(mask, off, 1);
    var looks: [3]Look = undefined;
    var lows: [3]f32 = undefined;
    var highs: [3]f32 = undefined;
    var widest: f32 = 0;
    for (&looks, 0..) |*l, k| {
        const plane = in[k * all ..][0..all];
        for (plane, near) |*v, n| if (n > 0) {
            v.* /= n;
        };
        var some: usize = 0;
        for (plane, mask, 0..) |v, m, i| if (m == 0 and i % 5 == 0) {
            off[some] = v;
            some += 1;
        };
        if (some == 0) return error.Failed; // nothing to go by
        l.* = .{ .usual = @max(1e-4, heal.median(off[0..some])) };
        const top = off[some - 1];
        if (top > 2 * l.usual and off[some - 1 - some / 200] >= 0.995 * top) l.blown = top;
        // Sorted now. The very brightest and darkest may be cut off.
        for ([_]usize{ some / 200, some - 1 - some / 200 }) |i| widest = @max(widest, @abs(l.there(off[i]) - Look.middle));
    }
    for (&looks, &lows, &highs, 0..) |*l, *low, *high, k| {
        l.contrast = std.math.clamp(0.42 / @max(1e-3, widest), 1, most_contrast);
        low.* = 1;
        high.* = 0;
        for (in[k * all ..][0..all], mask) |*v, m| {
            if (m == 0) {
                v.* = std.math.clamp(l.there(v.*), 0, 1);
                low.* = @min(low.*, v.*);
                high.* = @max(high.*, v.*);
            } else v.* = 0;
        }
    }
    if (!network.run(in, mask, out)) return error.Failed;

    // How far it is off right around the hole, carried on smoothly across it.
    @memcpy(near, mask);
    widen(near, off, ring);
    for (near, mask) |*v, m| v.* = if (v.* > 0 and m == 0) 0.25 else 0;
    const sure = try pages.alloc(f32, 2 * all);
    defer pages.free(sure);
    for (0..3) |k| {
        const plane = out[k * all ..][0..all];
        const known = in[k * all ..][0..all];
        for (plane) |v| if (!std.math.isFinite(v)) return error.Failed;
        var some: usize = 0;
        for (off, near, known, plane) |*o, n, want, got| {
            o.* = if (n > 0) want - got else 0;
            if (n > 0) {
                sure[some] = o.*;
                some += 1;
            }
        }
        const usual = heal.median(sure[0..some]);
        for (sure[0..some]) |*v| v.* = @abs(v.* - usual);
        const limit = @max(0.01, 4 * heal.median(sure[0..some]));
        for (off, near) |*o, n| if (n > 0) {
            o.* = std.math.clamp(o.*, usual - limit, usual + limit);
        };
        const weight = sure[all..];
        @memcpy(weight, near);
        try heal.fill(gpa, off, weight, cells, cells);
        for (plane, known, mask, off) |*v, want, m, by| v.* = if (m > 0) std.math.clamp(v.* + by, lows[k], highs[k]) else want;
    }

    // Only the inner part, as more of the hole may go on beyond it. What is filled now is
    // there to go by for the rest.
    const core: i64 = @intCast(side * 3 / 8);
    const a = hole.area;
    const part: Area = .{
        .x0 = @intCast(std.math.clamp(middle[0] - core, @as(i64, @intCast(a.x0)), @as(i64, @intCast(a.x1)))),
        .y0 = @intCast(std.math.clamp(middle[1] - core, @as(i64, @intCast(a.y0)), @as(i64, @intCast(a.y1)))),
        .x1 = @intCast(std.math.clamp(middle[0] + core, @as(i64, @intCast(a.x0)), @as(i64, @intCast(a.x1)))),
        .y1 = @intCast(std.math.clamp(middle[1] + core, @as(i64, @intCast(a.y0)), @as(i64, @intCast(a.y1)))),
    };
    const filling: Filling = .{ .data = out, .x0 = x0, .y0 = y0, .scale = scale };
    const grain = try pages.alloc(f32, 3 * part.width() * part.height());
    defer pages.free(grain);
    @memset(grain, 0);
    try addGrain(gpa, scan, hole, looks, filling, side, part, grain);
    const n = part.width() * part.height();
    for (part.y0..part.y1) |y| for (part.x0..part.x1) |x| {
        const at = hole.place(@intCast(x), @intCast(y)).?;
        if (!hole.left[at]) continue;
        hole.left[at] = false;
        const i = (y - part.y0) * part.width() + x - part.x0;
        for (scan.planes, looks, 0..) |plane, l, k| {
            plane[y * scan.w + x] = @floatCast(l.grainy(filling.at(k, @intCast(x), @intCast(y)), grain[k * n + i]));
        }
    };
}

/// Which cells a pixel is in, and how much of it in each.
fn shareOf(x: usize, scale: f32) [2]struct { cell: usize, much: f32 } {
    const from = @as(f32, @floatFromInt(x)) / scale;
    const to = @as(f32, @floatFromInt(x + 1)) / scale;
    const first: usize = @min(cells - 1, @as(usize, @intFromFloat(from)));
    const edge: f32 = @floatFromInt(first + 1);
    const much = @min(to, edge) - from;
    return .{ .{ .cell = first, .much = much }, .{ .cell = @min(cells - 1, first + 1), .much = if (first + 1 < cells) to - from - much else 0 } };
}

/// Makes what is above 0 wider by so many cells on all sides.
fn widen(v: []f32, work: []f32, by: usize) void {
    for (0..cells) |y| for (0..cells) |x| {
        work[y * cells + x] = std.mem.max(f32, v[y * cells + x -| by .. y * cells + @min(cells, x + by + 1)]);
    };
    for (0..cells) |y| for (0..cells) |x| {
        var most: f32 = 0;
        for (y -| by..@min(cells, y + by + 1)) |j| most = @max(most, work[j * cells + x]);
        v[y * cells + x] = most;
    };
}

/// What the network made, for each pixel.
const Filling = struct {
    data: []const f32,
    x0: i64,
    y0: i64,
    scale: f32,

    fn at(f: Filling, k: usize, x: i64, y: i64) f32 {
        const cx = (@as(f32, @floatFromInt(x - f.x0)) + 0.5) / f.scale - 0.5;
        const cy = (@as(f32, @floatFromInt(y - f.y0)) + 0.5) / f.scale - 0.5;
        return heal.between(f.data[k * cells * cells ..][0 .. cells * cells], cells, cells, cx, cy);
    }
};

// ------------------------------------------------------------- grain

/// The finest of a piece of the picture, without what is larger.
const Fine = struct {
    data: [3][piece * piece]f32,
    /// Of each color, how light it is and how strong the finest is.
    light: [3]f32,
    strength: [3]f32,

    const most_margin = 24;

    /// `from` has the values, as in the finished picture.
    fn of(f: *Fine, from: anytype, x0: i64, y0: i64, sigma: f32) void {
        const margin: usize = @min(most_margin, @as(usize, @intFromFloat(@ceil(2.5 * sigma))));
        var kernel: [2 * most_margin + 1]f32 = undefined;
        var sum: f32 = 0;
        for (kernel[0 .. 2 * margin + 1], 0..) |*v, i| {
            const d = (@as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(margin))) / sigma;
            v.* = @exp(-0.5 * d * d);
            sum += v.*;
        }
        const wide = piece + 2 * margin;
        var whole: [(piece + 2 * most_margin) * (piece + 2 * most_margin)]f32 = undefined;
        var rows: [(piece + 2 * most_margin) * piece]f32 = undefined;
        for (0..3) |k| {
            for (0..wide) |y| for (0..wide) |x| {
                whole[y * wide + x] = from.at(k, x0 + @as(i64, @intCast(x)) - @as(i64, @intCast(margin)), y0 + @as(i64, @intCast(y)) - @as(i64, @intCast(margin)));
            };
            for (0..wide) |y| for (0..piece) |x| {
                var v: f32 = 0;
                for (kernel[0 .. 2 * margin + 1], whole[y * wide + x ..][0 .. 2 * margin + 1]) |a, b| v += a * b;
                rows[y * piece + x] = v / sum;
            };
            var light: f32 = 0;
            var strength: f32 = 0;
            for (0..piece) |y| for (0..piece) |x| {
                var v: f32 = 0;
                for (kernel[0 .. 2 * margin + 1], 0..) |a, j| v += a * rows[(y + j) * piece + x];
                const own = whole[(y + margin) * wide + x + margin];
                f.data[k][y * piece + x] = own - v / sum;
                light += own;
                strength += @abs(own - v / sum);
            };
            f.light[k] = light / (piece * piece);
            f.strength[k] = strength / (piece * piece);
        }
    }
};

const Finished = struct {
    scan: Scan,
    looks: [3]Look,

    fn at(f: Finished, k: usize, x: i64, y: i64) f32 {
        return f.looks[k].there(f.scan.planes[k][f.scan.index(x, y)]);
    }
};

/// As much as the filling lacks, from where it is about as light and has little else.
fn addGrain(gpa: std.mem.Allocator, scan: Scan, hole: Hole, looks: [3]Look, filling: Filling, side: usize, part: Area, out: []f32) !void {
    const sigma = std.math.clamp(0.6 * filling.scale, 1.5, 8);
    const picture: Finished = .{ .scan = scan, .looks = looks };
    const Source = struct { x: i64, y: i64, light: [3]f32, strength: [3]f32, used: f32 = 0 };
    var sources: std.ArrayList(Source) = .empty;
    defer sources.deinit(gpa);
    const fine = try gpa.create(Fine);
    defer gpa.destroy(fine);
    // Even, here and below, so that what a demosaic leaves stays in step.
    const step: i64 = @intCast(2 * (@max(piece, side / 14) / 2));
    const end: i64 = @intCast(side - piece);
    var y: i64 = 0;
    while (y <= end) : (y += step) {
        var x: i64 = 0;
        next: while (x <= end) : (x += step) {
            const px = 2 * @divFloor(filling.x0 + x + 1, 2);
            const py = 2 * @divFloor(filling.y0 + y + 1, 2);
            if (px < 0 or py < 0 or px + piece > scan.w or py + piece > scan.h) continue;
            for (0..piece / 4 + 1) |j| for (0..piece / 4 + 1) |i| {
                if (hole.was(px + 4 * @as(i64, @intCast(i)), py + 4 * @as(i64, @intCast(j)))) continue :next;
            };
            fine.of(picture, px, py, sigma);
            try sources.append(gpa, .{ .x = px, .y = py, .light = fine.light, .strength = fine.strength });
        }
    }
    if (sources.items.len == 0) return;

    const n = part.width();
    const all = n * part.height();
    const half = piece / 2;
    var ty = 2 * @as(i64, @intCast(part.y0 / 2)) - half;
    while (ty < part.y1) : (ty += half) {
        var tx = 2 * @as(i64, @intCast(part.x0 / 2)) - half;
        next: while (tx < part.x1) : (tx += half) {
            needed: {
                for (0..piece / 2) |j| for (0..piece / 2) |i| if (hole.isLeft(tx + 2 * @as(i64, @intCast(i)), ty + 2 * @as(i64, @intCast(j)))) break :needed;
                continue :next;
            }
            fine.of(filling, tx, ty, sigma);
            const light = fine.light;
            const has = fine.strength;
            var best: *Source = &sources.items[0];
            var least = std.math.inf(f32);
            for (sources.items) |*s| {
                var cost: f32 = 0;
                for (s.light, light, s.strength) |a, b, much| cost += 0.5 * @abs(a - b) + 3 * much * (1 + 0.15 * s.used);
                if (cost < least) {
                    least = cost;
                    best = s;
                }
            }
            best.used += 1;
            fine.of(picture, best.x, best.y, sigma);
            for (0..3) |k| {
                const part_of = has[k] / @max(1e-6, best.strength[k]);
                const much = @sqrt(@max(0, 1 - part_of * part_of));
                for (0..piece) |j| for (0..piece) |i| {
                    const px = tx + @as(i64, @intCast(i));
                    const py = ty + @as(i64, @intCast(j));
                    if (px < part.x0 or py < part.y0 or px >= part.x1 or py >= part.y1) continue;
                    const at = (@as(usize, @intCast(py)) - part.y0) * n + @as(usize, @intCast(px)) - part.x0;
                    // Squared they add up to 1, so it stays as strong.
                    out[k * all + at] += much * fine.data[k][j * piece + i] * window(i) * window(j);
                };
            }
        }
    }
}

fn window(i: usize) f32 {
    return @sin(std.math.pi * (@as(f32, @floatFromInt(i)) + 0.5) / piece);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// Fills with the means of what is known in the rows, which is right for the test picture
/// but for an offset, as networks have one too.
const Plain = struct {
    runs: *usize,

    fn run(p: Plain, in: []const f32, hole: []const f32, out: []f32) bool {
        p.runs.* += 1;
        for (0..3) |k| for (0..cells) |y| {
            var sum: f32 = 0;
            var n: f32 = 0;
            for (in[(k * cells + y) * cells ..][0..cells], hole[y * cells ..][0..cells]) |v, m| if (m == 0) {
                sum += v;
                n += 1;
            };
            for (out[(k * cells + y) * cells ..][0..cells]) |*o| o.* = 0.05 + if (n > 0) sum / n else 0.5;
        };
        return true;
    }
};

const Failing = struct {
    fn run(_: Failing, _: []const f32, _: []const f32, _: []f32) bool {
        return false;
    }
};

const TestPicture = struct {
    const w = 1400;
    const h = 1100;
    const grain = 0.05;

    fn clean(k: usize, y: usize) f32 {
        return ([3]f32{ 0.2, 0.4, 0.1 })[k] * @exp2(0.001 * @as(f32, @floatFromInt(y)));
    }
    fn make(all: []f16) [3][]f16 {
        var random: std.Random.DefaultPrng = .init(3);
        for (all, 0..) |*v, i| v.* = @floatCast(clean(i / (w * h), i % (w * h) / w) * (1 + grain * random.random().floatNorm(f32)));
        return .{ all[0 .. w * h], all[w * h ..][0 .. w * h], all[2 * w * h ..] };
    }
};

test "repairs meet what surrounds them, with its grain, and change nothing else" {
    const gpa = testing.allocator;
    const w = TestPicture.w;
    const all = try gpa.alloc(f16, 3 * w * TestPicture.h);
    defer gpa.free(all);
    const planes = TestPicture.make(all);
    const original = try gpa.dupe(f16, all);
    defer gpa.free(original);
    const Case = struct { spot: Spot, runs: [2]usize };
    for ([_]Case{
        .{ .spot = .{ .radius = 20, .points = .{ .xy = &.{.{ 700, 500 }} } }, .runs = .{ 1, 1 } },
        // At the edge, and partly beyond it.
        .{ .spot = .{ .radius = 30, .points = .{ .xy = &.{.{ 5, 1090 }} } }, .runs = .{ 1, 1 } },
        // A hair goes in several squares, and a thing in one.
        .{ .spot = .{ .radius = 8, .points = .{ .xy = &.{ .{ 100, 100 }, .{ 1300, 900 } } } }, .runs = .{ 3, 6 } },
        .{ .spot = .{ .radius = 150, .points = .{ .xy = &.{ .{ 600, 500 }, .{ 800, 500 } } } }, .runs = .{ 1, 1 } },
    }) |case| {
        const s = case.spot;
        @memcpy(all, original);
        for (0..w * TestPicture.h) |i| {
            if (s.distance(.{ .x = @floatFromInt(i % w), .y = @floatFromInt(i / w) }, false) < 0.8 * s.radius) for (planes) |p| {
                p[i] *= 0.2;
            };
        }
        const dusty = try gpa.dupe(f16, all);
        defer gpa.free(dusty);
        var runs: usize = 0;
        const patches = try fillWith(gpa, planes, w, s, Plain{ .runs = &runs });
        defer for (patches) |p| p.deinit(gpa);
        try testing.expect(runs >= case.runs[0] and runs <= case.runs[1]);
        for (planes, 0..) |p, k| {
            var sum: f32 = 0;
            var squares: f32 = 0;
            var n: f32 = 0;
            for (p, dusty[k * p.len ..][0..p.len], 0..) |v, was, i| {
                const d = s.distance(.{ .x = @floatFromInt(i % w), .y = @floatFromInt(i / w) }, false);
                if (d >= s.radius) {
                    try testing.expectEqual(was, v);
                } else if (d < 0.8 * s.radius - 1) {
                    const e = @as(f32, v) / TestPicture.clean(k, i / w) - 1;
                    sum += e;
                    squares += e * e;
                    n += 1;
                }
            }
            const mean = sum / n;
            try testing.expectApproxEqAbs(0, mean, 0.03);
            const grain = @sqrt(squares / n - mean * mean);
            try testing.expect(grain > 0.6 * TestPicture.grain and grain < 1.4 * TestPicture.grain);
        }
        for (patches, planes) |p, plane| p.undo(plane, w);
        try testing.expectEqualSlices(f16, dusty, all);
    }
}

test "what is blown out stays even" {
    const gpa = testing.allocator;
    const w = TestPicture.w;
    const all = try gpa.alloc(f16, 3 * w * TestPicture.h);
    defer gpa.free(all);
    const planes = TestPicture.make(all);
    const most = [3]f16{ 1.9, 2.5, 1.4 };
    for (planes, most) |p, v| for (450..550) |y| @memset(p[y * w ..][0..w], v);
    const s: Spot = .{ .radius = 20, .points = .{ .xy = &.{.{ 700, 500 }} } };
    for (planes) |p| p[500 * w + 700] = 0.1;
    var runs: usize = 0;
    for (try fillWith(gpa, planes, w, s, Plain{ .runs = &runs })) |p| p.deinit(gpa);
    for (planes, most) |p, v| for (490..510) |y| for (p[y * w + 690 ..][0..20]) |got| try testing.expectApproxEqAbs(v, got, 0.002);
}

test "if it fails, nothing is changed" {
    const gpa = testing.allocator;
    const all = try gpa.alloc(f16, 3 * TestPicture.w * TestPicture.h);
    defer gpa.free(all);
    const planes = TestPicture.make(all);
    const original = try gpa.dupe(f16, all);
    defer gpa.free(original);
    const s: Spot = .{ .radius = 20, .model = models.Name.from("lama-big").?, .points = .{ .xy = &.{.{ 700, 500 }} } };
    try testing.expectError(error.Failed, fillWith(gpa, planes, TestPicture.w, s, Failing{}));
    try testing.expectEqualSlices(f16, original, all);
    // There are no models in tests, so it is copied.
    try testing.expectEqual(null, try apply(gpa, planes, TestPicture.w, s));
}

test "damaged values do no harm" {
    const gpa = testing.allocator;
    const w = 60;
    const all = try gpa.alloc(f16, 3 * w * 40);
    defer gpa.free(all);
    @memset(all, 0);
    const planes: [3][]f16 = .{ all[0 .. w * 40], all[w * 40 ..][0 .. w * 40], all[2 * w * 40 ..] };
    const big = std.math.maxInt(i32);
    var runs: usize = 0;
    for ([_]Spot{
        .{},
        .{ .points = .{ .xy = &.{.{ big, -big }} } },
        .{ .radius = -5, .points = .{ .xy = &.{.{ 10, 10 }} } },
        .{ .radius = 9, .points = .{ .xy = &.{ .{ 10, 10 }, .{ -big, big } } } },
    }) |s| for (try fillWith(gpa, planes, w, s, Plain{ .runs = &runs })) |p| p.deinit(gpa);
    // All of it, which leaves nothing to go by.
    try testing.expectError(error.Failed, fillWith(gpa, planes, w, .{ .radius = 500, .points = .{ .xy = &.{.{ 10, 10 }} } }, Plain{ .runs = &runs }));
    for (all) |v| try testing.expect(std.math.isFinite(v));
}
