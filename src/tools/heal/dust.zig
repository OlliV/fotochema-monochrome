//! Finds dust, hairs and scratches for the user to go through.
//!
//! What lies on film blocks light, so it is thinner than its surroundings in the
//! scan and stands alone, while grain is everywhere and the picture's own detail
//! comes with more of its kind. So everything narrow and dark is looked for at
//! several sizes, and judged by how much it stands out from grain and from what
//! surrounds it. Scratches and holes in the emulsion do the opposite; so does
//! dust that lay on the film in the camera. They are found the same way.
//!
//! Scratches that run a long way are looked for on their own, see `scratches`.
const std = @import("std");
const heal = @import("heal.zig");
const masks = @import("../masks/masks.zig");
const parallel = @import("../../parallel.zig");
const Progress = @import("../../progress.zig").Progress;
const Vec = @import("../frame/geometry.zig").Vec;

pub const Speck = struct {
    /// Repairs that cover it, still without a source. More than one if it
    /// branches.
    spots: []const heal.Spot,
    /// How many times it stands out from what is around it.
    score: f32,
    /// Stops of light it takes away.
    depth: f32,
};

/// Below this, most of what is found is grain and detail.
pub const least_score = 1.3;
/// The most there is any use in going through.
const most = 3000;

const Plane = struct {
    w: usize,
    h: usize,
    data: []f32,

    fn at(p: Plane, x: i64, y: i64) f32 {
        const ix: usize = @intCast(std.math.clamp(x, 0, @as(i64, @intCast(p.w)) - 1));
        const iy: usize = @intCast(std.math.clamp(y, 0, @as(i64, @intCast(p.h)) - 1));
        return p.data[iy * p.w + ix];
    }
    /// Bilinear; whole numbers are the middles of pixels.
    fn between(p: Plane, x: f32, y: f32) f32 {
        const fx = @floor(x);
        const fy = @floor(y);
        const ix: i64 = @intFromFloat(fx);
        const iy: i64 = @intFromFloat(fy);
        return std.math.lerp(
            std.math.lerp(p.at(ix, iy), p.at(ix + 1, iy), x - fx),
            std.math.lerp(p.at(ix, iy + 1), p.at(ix + 1, iy + 1), x - fx),
            y - fy,
        );
    }
};

/// One size to look at.
const Level = struct {
    /// Pixels of the first level per pixel of this one.
    scale: f32,
    values: Plane,
    /// The usual value around each pixel.
    around: Plane,
    /// How much grain and detail there is, per tile.
    grain: Plane,

    const tile = 48;

    fn toOwn(l: Level, v: f32) f32 {
        return (v + 0.5) / l.scale - 0.5;
    }
    fn grainAt(l: Level, x: f32, y: f32) f32 {
        return l.grain.between((x + 0.5) / tile - 0.5, (y + 0.5) / tile - 0.5);
    }
};

const levels = 4;

/// Which way long scratches may run in the scan: along its rows, along its
/// columns, or either.
pub const Along = enum { either, rows, columns };

/// Look for dust in a scan, best first. What is returned lives in `arena`.
/// Long scratches are only looked for `along` the film, as nothing in the
/// camera or the tank makes them across it, while the picture has many lines
/// that way too: rails, the lights along a bridge.
pub fn find(gpa: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, along: Along, progress: *Progress) ![]Speck {
    const h = pixels.len / w;
    if (w < 64 or h < 64) return &.{};
    var work_state: std.heap.ArenaAllocator = .init(gpa);
    defer work_state.deinit();
    const work = work_state.allocator();

    var level: [levels]Level = undefined;
    try progress.stage(120, levels);
    for (&level, 0..) |*l, i| {
        if (!progress.next()) return error.Stopped;
        l.scale = @floatFromInt(@as(usize, 1) << @intCast(i));
        const from_w = if (i == 0) w else level[i - 1].values.w;
        const from_h = if (i == 0) h else level[i - 1].values.h;
        l.values = try plane(work, from_w / 2, from_h / 2);
        if (i == 0) {
            parallel.rows(l.values.h, Halve{ .pixels = pixels, .w = w, .out = l.values }, Halve.run);
        } else parallel.rows(l.values.h, HalveAgain{ .in = level[i - 1].values, .out = l.values }, HalveAgain.run);
        l.around = try plane(work, l.values.w, l.values.h);
        parallel.rows(l.values.h, Around{ .in = l.values, .out = l.around }, Around.run);
        l.grain = try plane(work, @max(1, l.values.w / Level.tile), @max(1, l.values.h / Level.tile));
        parallel.rows(l.grain.h, Grain{ .level = l.* }, Grain.run);
    }

    const seen = try work.alloc(u8, level[0].values.data.len);
    var out: std.ArrayList(Speck) = .empty;
    // About as much of the time as each takes, in thousandths.
    for ([_]f32{ 1, -1 }, [_]u32{ 200, 640 }, [_]u32{ 560, 1000 }) |sign, scratched, grown| {
        @memset(seen, 0);
        try progress.stage(scratched, 1);
        // First, as they would come in many parts otherwise.
        try scratches.find(work, arena, &level, sign, along, seen, &out);
        var peaks: std.ArrayList(Peak) = .empty;
        for (&level, 0..) |*l, i| try findPeaks(work, l, @intCast(i), sign, &peaks);
        std.mem.sortUnstable(Peak, peaks.items, {}, Peak.before);
        var g: Grower = .{ .work = work, .level = &level, .sign = sign, .seen = seen };
        try progress.stage(grown, peaks.items.len);
        for (peaks.items) |p| {
            if (!progress.next()) return error.Stopped;
            if (try g.grow(arena, p)) |s| try out.append(arena, s);
        }
    }
    std.mem.sortUnstable(Speck, out.items, {}, struct {
        fn before(_: void, a: Speck, b: Speck) bool {
            return a.score > b.score;
        }
    }.before);
    return out.items[0..@min(most, out.items.len)];
}

fn plane(gpa: std.mem.Allocator, w: usize, h: usize) !Plane {
    return .{ .w = w, .h = h, .data = try gpa.alloc(f32, w * h) };
}

/// Light in stops, at half the size.
const Halve = struct {
    pixels: []const f16,
    w: usize,
    out: Plane,

    fn run(c: Halve, from: usize, to: usize) void {
        for (from..to) |y| {
            const a = c.pixels[2 * y * c.w ..][0..c.w];
            const b = c.pixels[(2 * y + 1) * c.w ..][0..c.w];
            for (c.out.data[y * c.out.w ..][0..c.out.w], 0..) |*o, x| {
                const sum = @as(f32, a[2 * x]) + a[2 * x + 1] + b[2 * x] + b[2 * x + 1];
                o.* = @log2(@max(1e-4, sum / 4));
            }
        }
    }
};

const HalveAgain = struct {
    in: Plane,
    out: Plane,

    fn run(c: HalveAgain, from: usize, to: usize) void {
        for (from..to) |y| for (0..c.out.w) |x| {
            const i = 2 * y * c.in.w + 2 * x;
            c.out.data[y * c.out.w + x] = (c.in.data[i] + c.in.data[i + 1] + c.in.data[i + c.in.w] + c.in.data[i + c.in.w + 1]) / 4;
        };
    }
};

/// The median of a ring. Unlike in a mean, a hair through the middle doesn't
/// count, and next to an edge it is the value of the near side.
const Around = struct {
    in: Plane,
    out: Plane,

    const reach = 5;
    const ring = [16][2]i64{
        .{ 5, 0 },  .{ 5, 2 },   .{ 4, 4 },   .{ 2, 5 },   .{ 0, 5 },  .{ -2, 5 }, .{ -4, 4 }, .{ -5, 2 },
        .{ -5, 0 }, .{ -5, -2 }, .{ -4, -4 }, .{ -2, -5 }, .{ 0, -5 }, .{ 2, -5 }, .{ 4, -4 }, .{ 5, -2 },
    };
    const lanes = 8;
    const V = @Vector(lanes, f32);

    fn run(c: Around, from: usize, to: usize) void {
        const w = c.in.w;
        for (from..to) |y| {
            const out = c.out.data[y * w ..][0..w];
            const inner = y >= reach and y + reach < c.in.h;
            var x: usize = 0;
            while (x < w) {
                if (inner and x >= reach and x + reach + lanes <= w) {
                    var v: [16]V = undefined;
                    for (&v, ring) |*o, r| {
                        const i: usize = @intCast(@as(i64, @intCast(y * w + x)) + r[1] * @as(i64, @intCast(w)) + r[0]);
                        o.* = c.in.data[i..][0..lanes].*;
                    }
                    out[x..][0..lanes].* = middle(V, &v);
                    x += lanes;
                } else {
                    var v: [16]f32 = undefined;
                    for (&v, ring) |*o, r| o.* = c.in.at(@as(i64, @intCast(x)) + r[0], @as(i64, @intCast(y)) + r[1]);
                    out[x] = middle(f32, &v);
                    x += 1;
                }
            }
        }
    }

    /// Sorts with Batcher's network, which has no branches.
    inline fn middle(comptime T: type, v: *[16]T) T {
        comptime var p = 1;
        inline while (p < 16) : (p *= 2) {
            comptime var k = p;
            inline while (k >= 1) : (k /= 2) {
                comptime var j = k % p;
                inline while (j + k < 16) : (j += 2 * k) {
                    comptime var i = 0;
                    inline while (i < k) : (i += 1) {
                        if (comptime i + j + k < 16 and (i + j) / (p * 2) == (i + j + k) / (p * 2)) {
                            const a = v[i + j];
                            const b = v[i + j + k];
                            v[i + j] = @min(a, b);
                            v[i + j + k] = @max(a, b);
                        }
                    }
                }
            }
        }
        const half: T = if (T == f32) 0.5 else @splat(0.5);
        return (v[7] + v[8]) * half;
    }
};

const Grain = struct {
    level: Level,

    fn run(c: Grain, from: usize, to: usize) void {
        const l = c.level;
        var off: [Level.tile * Level.tile / 4]f32 = undefined;
        for (from..to) |ty| for (0..l.grain.w) |tx| {
            var n: usize = 0;
            var y: usize = 0;
            while (y < Level.tile) : (y += 2) {
                var x = y / 2 % 2;
                while (x < Level.tile) : (x += 2) {
                    const i = (ty * Level.tile + y) * l.values.w + tx * Level.tile + x;
                    if (i >= l.values.data.len) continue;
                    off[n] = @abs(l.values.data[i] - l.around.data[i]);
                    n += 1;
                }
            }
            l.grain.data[ty * l.grain.w + tx] = @max(0.004, 1.48 * quantile(off[0..n], 0.5));
        };
    }
};

fn quantile(v: []f32, q: f32) f32 {
    if (v.len == 0) return 0;
    std.mem.sortUnstable(f32, v, {}, std.sort.asc(f32));
    return v[@intFromFloat(q * @as(f32, @floatFromInt(v.len - 1)))];
}

const Peak = struct {
    level: u8,
    /// On the first level.
    x: u32,
    y: u32,
    depth: f32,
    /// Times the grain.
    strength: f32,

    fn before(_: void, a: Peak, b: Peak) bool {
        return a.strength > b.strength;
    }
};

/// Less can hardly be seen.
const least_depth = 0.07;

fn findPeaks(work: std.mem.Allocator, l: *const Level, number: u8, sign: f32, out: *std.ArrayList(Peak)) !void {
    const w = l.values.w;
    if (l.values.h < 9 or w < 9) return;
    for (4..l.values.h - 4) |y| for (4..w - 4) |x| {
        const i = y * w + x;
        const depth = sign * (l.around.data[i] - l.values.data[i]);
        if (depth < least_depth) continue;
        const grain = l.grainAt(@floatFromInt(x), @floatFromInt(y));
        const strength = depth / grain;
        if (strength < 5) continue;
        const top = for ([_]usize{ i - w - 1, i - w, i - w + 1, i - 1, i + 1, i + w - 1, i + w, i + w + 1 }) |j| {
            if (sign * (l.around.data[j] - l.values.data[j]) > depth) break false;
        } else true;
        if (!top) continue;
        const k: usize = @intFromFloat(l.scale);
        try out.append(work, .{ .level = number, .x = @intCast(x * k + k / 2), .y = @intCast(y * k + k / 2), .depth = depth, .strength = strength });
    };
}

const Pixel = struct {
    x: i32,
    y: i32,

    fn vec(p: Pixel) Vec {
        return .{ .x = @floatFromInt(p.x), .y = @floatFromInt(p.y) };
    }
};
const Grower = struct {
    work: std.mem.Allocator,
    level: *const [levels]Level,
    /// 1 for what takes light away, -1 for what lets more through.
    sign: f32,
    /// Whether what is being looked at is lost in the grain on the first level,
    /// such as dust out of focus.
    soft: bool = false,
    /// Of the first level: what has been part of something already.
    seen: []u8,
    region: std.ArrayList(Pixel) = .empty,
    grid: std.ArrayList(u16) = .empty,
    parent: std.ArrayList(u32) = .empty,
    off: std.ArrayList(f32) = .empty,

    const largest = 6_000;
    const steps = blk: {
        var out: [24][2]i32 = undefined;
        var n: usize = 0;
        for (0..5) |y| for (0..5) |x| if (x != 2 or y != 2) {
            out[n] = .{ @as(i32, x) - 2, @as(i32, y) - 2 };
            n += 1;
        };
        // Nearest first, so that paths are straight.
        for (0..n) |i| for (i + 1..n) |j| if (sq(out[j]) < sq(out[i])) std.mem.swap([2]i32, &out[i], &out[j]);
        break :blk out;
    };
    fn sq(v: [2]i32) i32 {
        return v[0] * v[0] + v[1] * v[1];
    }

    /// How much a pixel of the first level differs from its surroundings.
    fn depthAt(g: *const Grower, l: *const Level, x: i32, y: i32) f32 {
        const first = &g.level[0].values;
        if (g.soft) return g.sign * (l.around.between(l.toOwn(@floatFromInt(x)), l.toOwn(@floatFromInt(y))) - l.values.between(l.toOwn(@floatFromInt(x)), l.toOwn(@floatFromInt(y))));
        const around = if (l == &g.level[0]) l.around.data[@as(usize, @intCast(y)) * first.w + @as(usize, @intCast(x))] else l.around.between(l.toOwn(@floatFromInt(x)), l.toOwn(@floatFromInt(y)));
        return g.sign * (around - first.data[@as(usize, @intCast(y)) * first.w + @as(usize, @intCast(x))]);
    }

    /// All of what a peak belongs to, and what to do about it. Null if it isn't dust.
    fn grow(g: *Grower, arena: std.mem.Allocator, p: Peak) !?Speck {
        const l = &g.level[p.level];
        const w: i32 = @intCast(g.level[0].values.w);
        const h: i32 = @intCast(g.level[0].values.h);
        const start: Pixel = .{ .x = @min(w - 1, @as(i32, @intCast(p.x))), .y = @min(h - 1, @as(i32, @intCast(p.y))) };
        if (g.seen[@intCast(start.y * w + start.x)] != 0) return null;
        const grain = g.level[0].grainAt(@floatFromInt(start.x), @floatFromInt(start.y));
        // Only the shadow of the holder is so noisy.
        if (grain > 0.35) return null;
        g.soft = p.level > 0 and p.depth < 3.5 * grain;
        const enough = @max(0.35 * p.depth, @min(2.5 * if (g.soft) p.depth / p.strength else grain, 0.8 * p.depth));

        g.region.clearRetainingCapacity();
        try g.region.append(g.work, start);
        g.seen[@intCast(start.y * w + start.x)] = 1;
        var lo = start;
        var hi = start;
        var next: usize = 0;
        while (next < g.region.items.len) : (next += 1) {
            if (g.region.items.len > largest) return null;
            const q = g.region.items[next];
            lo = .{ .x = @min(lo.x, q.x), .y = @min(lo.y, q.y) };
            hi = .{ .x = @max(hi.x, q.x), .y = @max(hi.y, q.y) };
            for (steps) |s| {
                const x = q.x + s[0];
                const y = q.y + s[1];
                if (x < 0 or y < 0 or x >= w or y >= h) continue;
                const seen = &g.seen[@intCast(y * w + x)];
                if (seen.* != 0 or g.depthAt(l, x, y) < enough) continue;
                seen.* = 1;
                try g.region.append(g.work, .{ .x = x, .y = y });
            }
        }
        if (g.region.items.len < 3) return null;
        // At the border of the scan is the holder.
        if (lo.x < 6 or lo.y < 6 or hi.x >= w - 6 or hi.y >= h - 6) return null;

        // Its surroundings.
        const count: f32 = @floatFromInt(g.region.items.len);
        const pad: i32 = 5 + @as(i32, @intFromFloat(@min(20, @sqrt(count))));
        const x0 = @max(0, lo.x - pad);
        const y0 = @max(0, lo.y - pad);
        const gw: usize = @intCast(@min(w, hi.x + pad + 1) - x0);
        const gh: usize = @intCast(@min(h, hi.y + pad + 1) - y0);
        try g.grid.resize(g.work, gw * gh);
        const far = 60_000;
        @memset(g.grid.items, far);
        var sum: f32 = 0;
        for (g.region.items) |q| {
            g.grid.items[@as(usize, @intCast(q.y - y0)) * gw + @as(usize, @intCast(q.x - x0))] = 0;
            sum += g.depthAt(l, q.x, q.y);
        }
        const depth = sum / count;
        spread(g.grid.items, gw);
        g.off.clearRetainingCapacity();
        for (g.grid.items, 0..) |d, i| if (d >= 3 * 3 and d <= 3 * @as(u16, @intCast(pad))) {
            try g.off.append(g.work, @abs(g.depthAt(l, x0 + @as(i32, @intCast(i % gw)), y0 + @as(i32, @intCast(i / gw)))));
        };
        if (g.off.items.len < 12) return null;
        const texture = quantile(g.off.items, 0.9);
        // Only the noise in the shadow of the holder is that rough.
        if (texture > 0.4) return null;
        // Next to an edge the values around it are of two kinds. Something long
        // may well lie across one, and be in several parts.
        const long: f32 = @floatFromInt(@max(hi.x - lo.x, hi.y - lo.y) + 1);
        const thread = long > 24 and count < 0.25 * long * long and count < 9 * long;
        const step = if (thread and long > 60) 0 else try g.unevenness(x0, y0, gw, @intCast(pad));
        const others = g.crowd(&g.level[@max(1, p.level)], lo, hi, depth);
        const score = depth / @max(0.02, texture, 0.7 * step) / (1 + others / @as(f32, if (thread) 0.016 else 0.004));
        if (score < least_score) return null;

        // Its middle line.
        var spots: std.ArrayList(heal.Spot) = .empty;
        var left: usize = g.region.items.len;
        for (g.region.items) |q| g.grid.items[@as(usize, @intCast(q.y - y0)) * gw + @as(usize, @intCast(q.x - x0))] = 0;
        for (g.grid.items) |*d| if (d.* != 0) {
            d.* = far;
        };
        while (left > 2 and spots.items.len < 12) {
            const s = try g.line(arena, .{ .x = x0, .y = y0 }, gw, gh, &left) orelse break;
            // It is an object rather than something on the film.
            if (s.radius > 60) return null;
            try spots.append(arena, s);
        }
        if (spots.items.len == 0) return null;
        const beside = try g.sides(spots.items);
        // Twigs and gaps look like holes, which are rare.
        const final = @min(score, depth / @max(0.02, beside)) * @as(f32, if (g.sign < 0) 0.6 else 1);
        if (final < least_score) return null;
        return .{ .spots = spots.items, .score = final, .depth = depth };
    }

    /// How far the values around the region are from a slope.
    fn unevenness(g: *Grower, x0: i32, y0: i32, gw: usize, pad: u16) !f32 {
        const first = &g.level[0].values;
        const Sums = struct { n: f32 = 0, x: f32 = 0, y: f32 = 0, v: f32 = 0, xx: f32 = 0, yy: f32 = 0, xy: f32 = 0, xv: f32 = 0, yv: f32 = 0 };
        var t: Sums = .{};
        const gh = g.grid.items.len / gw;
        const mx = @as(f32, @floatFromInt(gw)) / 2;
        const my = @as(f32, @floatFromInt(gh)) / 2;
        for (g.grid.items, 0..) |d, i| if (d >= 9 and d <= 3 * pad) {
            const x = @as(f32, @floatFromInt(i % gw)) - mx;
            const y = @as(f32, @floatFromInt(i / gw)) - my;
            const v = first.at(x0 + @as(i64, @intCast(i % gw)), y0 + @as(i64, @intCast(i / gw)));
            t.n += 1;
            t.x += x;
            t.y += y;
            t.v += v;
            t.xx += x * x;
            t.yy += y * y;
            t.xy += x * y;
            t.xv += x * v;
            t.yv += y * v;
        };
        const xx = t.xx - t.x * t.x / t.n;
        const yy = t.yy - t.y * t.y / t.n;
        const xy = t.xy - t.x * t.y / t.n;
        const xv = t.xv - t.x * t.v / t.n;
        const yv = t.yv - t.y * t.v / t.n;
        const det = @max(1e-3, xx * yy - xy * xy);
        const a = (xv * yy - yv * xy) / det;
        const b = (yv * xx - xv * xy) / det;
        g.off.clearRetainingCapacity();
        for (g.grid.items, 0..) |d, i| if (d >= 9 and d <= 3 * pad) {
            const x = @as(f32, @floatFromInt(i % gw)) - mx - t.x / t.n;
            const y = @as(f32, @floatFromInt(i / gw)) - my - t.y / t.n;
            const v = first.at(x0 + @as(i64, @intCast(i % gw)), y0 + @as(i64, @intCast(i / gw)));
            try g.off.append(g.work, @abs(v - t.v / t.n - a * x - b * y));
        };
        return quantile(g.off.items, 0.85);
    }

    /// How much one side of a line differs from the other, as it would along the
    /// outline of something.
    fn sides(g: *Grower, spots: []const heal.Spot) !f32 {
        g.off.clearRetainingCapacity();
        const first = &g.level[0].values;
        for (spots) |s| {
            const xy = s.points.xy;
            if (xy.len < 3) continue;
            for (xy[1..], xy[0 .. xy.len - 1]) |a, b| {
                const p = masks.vec(a);
                const q = masks.vec(b);
                const along = masks.sub(p, q);
                const k = (s.radius + 4) / @max(1, masks.length(along));
                const m: Vec = .{ .x = (p.x + q.x) / 2, .y = (p.y + q.y) / 2 };
                var v: [2]f32 = undefined;
                for (&v, [_]f32{ -k, k }) |*o, n| {
                    // The mean of a few, for the grain.
                    o.* = 0;
                    for ([_]f32{ 1, 1.2, 1.4, 1.6 }) |far| for ([_]f32{ -0.3, 0, 0.3 }) |t| {
                        o.* += first.between((m.x + t * along.x - n * far * along.y - 0.5) / 2, (m.y + t * along.y + n * far * along.x - 0.5) / 2) / 12;
                    };
                }
                try g.off.append(g.work, @abs(v[0] - v[1]));
            }
        }
        return quantile(g.off.items, 0.5);
    }

    /// The share of the wider surroundings taken up by things like this one:
    /// there is little dust, but a tree has many gaps between its leaves.
    fn crowd(g: *const Grower, l: *const Level, lo: Pixel, hi: Pixel, depth: f32) f32 {
        const scale: i32 = @intFromFloat(l.scale);
        const wide = @divFloor(90, scale);
        const x0 = @divFloor(lo.x, scale);
        const y0 = @divFloor(lo.y, scale);
        const x1 = @divFloor(hi.x, scale);
        const y1 = @divFloor(hi.y, scale);
        const w: i32 = @intCast(l.values.w);
        const h: i32 = @intCast(l.values.h);
        var n: f32 = 0;
        var like: f32 = 0;
        var y = @max(0, y0 - wide);
        while (y < @min(h, y1 + wide)) : (y += 1) {
            var x = @max(0, x0 - wide);
            while (x < @min(w, x1 + wide)) : (x += 1) {
                if (x >= x0 - 2 and x <= x1 + 2 and y >= y0 - 2 and y <= y1 + 2) continue;
                const i: usize = @intCast(y * w + x);
                n += 1;
                if (g.sign * (l.around.data[i] - l.values.data[i]) > 0.5 * depth) like += 1;
            }
        }
        return like / @max(1, n);
    }

    /// Distances from the region, in thirds of a pixel.
    fn spread(d: []u16, w: usize) void {
        const h = d.len / w;
        for (0..h) |y| for (0..w) |x| {
            const o = &d[y * w + x];
            if (x > 0) o.* = @min(o.*, d[y * w + x - 1] + 3);
            if (y > 0) {
                o.* = @min(o.*, d[(y - 1) * w + x] + 3);
                if (x > 0) o.* = @min(o.*, d[(y - 1) * w + x - 1] + 4);
                if (x + 1 < w) o.* = @min(o.*, d[(y - 1) * w + x + 1] + 4);
            }
        };
        var y = h;
        while (y > 0) {
            y -= 1;
            var x = w;
            while (x > 0) {
                x -= 1;
                const o = &d[y * w + x];
                if (x + 1 < w) o.* = @min(o.*, d[y * w + x + 1] + 3);
                if (y + 1 < h) {
                    o.* = @min(o.*, d[(y + 1) * w + x] + 3);
                    if (x > 0) o.* = @min(o.*, d[(y + 1) * w + x - 1] + 4);
                    if (x + 1 < w) o.* = @min(o.*, d[(y + 1) * w + x + 1] + 4);
                }
            }
        }
    }

    /// From the grid, where the rest of the region is 0: the longest way
    /// through one part of it, as a repair. What that covers is taken out.
    fn line(g: *Grower, arena: std.mem.Allocator, corner: Pixel, gw: usize, gh: usize, left: *usize) !?heal.Spot {
        const cells = g.grid.items;
        try g.parent.resize(g.work, cells.len);
        const first = for (g.region.items) |q| {
            const i = @as(usize, @intCast(q.y - corner.y)) * gw + @as(usize, @intCast(q.x - corner.x));
            if (cells[i] == 0) break i;
        } else return null;
        var queue: std.ArrayList(u32) = .empty;
        defer queue.deinit(g.work);
        const a = try g.farthest(first, gw, gh, &queue);
        const b = try g.farthest(a, gw, gh, &queue);
        const part = queue.items;

        var path: std.ArrayList(Vec) = .empty;
        defer path.deinit(g.work);
        var at: u32 = b;
        while (true) {
            try path.append(g.work, .{ .x = @floatFromInt(at % gw), .y = @floatFromInt(at / gw) });
            if (at == a) break;
            at = g.parent.items[at];
        }
        var long: f32 = 1;
        for (path.items[1..], path.items[0 .. path.items.len - 1]) |p, q| long += masks.length(masks.sub(p, q));
        const thick = @as(f32, @floatFromInt(part.len)) / long;

        // In pixels of the scan from here on.
        const Out = struct {
            corner: Pixel,
            fn of(c: @This(), v: Vec) [2]i32 {
                return .{ @intFromFloat(@round(2 * (v.x + @as(f32, @floatFromInt(c.corner.x))) + 0.5)), @intFromFloat(@round(2 * (v.y + @as(f32, @floatFromInt(c.corner.y))) + 0.5)) };
            }
        };
        const to: Out = .{ .corner = corner };
        var points: std.ArrayList([2]i32) = .empty;
        var reach = thick / 2 + 1;
        if (long < 2.5 * thick + 2) {
            var m: Vec = .{ .x = 0, .y = 0 };
            for (part) |i| {
                m.x += @floatFromInt(i % gw);
                m.y += @floatFromInt(i / gw);
            }
            m = .{ .x = m.x / @as(f32, @floatFromInt(part.len)), .y = m.y / @as(f32, @floatFromInt(part.len)) };
            try points.append(arena, to.of(m));
            reach = 0;
            for (part) |i| reach = @max(reach, masks.length(masks.sub(.{ .x = @floatFromInt(i % gw), .y = @floatFromInt(i / gw) }, m)));
        } else {
            const step: usize = @intFromFloat(@max(3, thick));
            var i: usize = 0;
            while (true) {
                const from = i -| step / 2;
                const end = @min(path.items.len, i + step / 2 + 1);
                var m: Vec = .{ .x = 0, .y = 0 };
                for (path.items[from..end]) |p| m = .{ .x = m.x + p.x, .y = m.y + p.y };
                const n: f32 = @floatFromInt(end - from);
                try points.append(arena, to.of(if (i == 0 or i + 1 == path.items.len) path.items[i] else .{ .x = m.x / n, .y = m.y / n }));
                if (i + 1 == path.items.len) break;
                i = @min(i + step, path.items.len - 1);
            }
        }
        const spot: heal.Spot = .{ .radius = 2 * reach + 2.5 + 0.3 * thick, .points = .{ .xy = points.items } };
        // Beside a line it may be up to here.
        var gone: usize = 0;
        for (part) |i| {
            const p = to.of(.{ .x = @floatFromInt(i % gw), .y = @floatFromInt(i / gw) });
            if (spot.distance(masks.vec(p), false) <= spot.radius) {
                cells[i] = 60_000;
                gone += 1;
            }
        }
        // Crumbs beside it aren't worth a repair of their own.
        left.* -= gone;
        if (gone == 0) return null;
        return spot;
    }

    /// Fills `queue` with everything connected, and returns its last.
    fn farthest(g: *Grower, from: usize, gw: usize, gh: usize, queue: *std.ArrayList(u32)) !u32 {
        queue.clearRetainingCapacity();
        const none = std.math.maxInt(u32);
        for (g.grid.items, g.parent.items) |c, *p| p.* = if (c == 0) none else 0;
        try queue.append(g.work, @intCast(from));
        g.parent.items[from] = @intCast(from);
        var next: usize = 0;
        while (next < queue.items.len) : (next += 1) {
            const at = queue.items[next];
            const x: i32 = @intCast(at % gw);
            const y: i32 = @intCast(at / gw);
            for (steps) |s| {
                const nx = x + s[0];
                const ny = y + s[1];
                if (nx < 0 or ny < 0 or nx >= @as(i32, @intCast(gw)) or ny >= @as(i32, @intCast(gh))) continue;
                const i = @as(usize, @intCast(ny)) * gw + @as(usize, @intCast(nx));
                if (g.grid.items[i] != 0 or g.parent.items[i] != none) continue;
                g.parent.items[i] = at;
                try queue.append(g.work, @intCast(i));
            }
        }
        return queue.items[queue.items.len - 1];
    }
};

/// Scratches from the way through a camera or a tank: thin, nearly straight and
/// along one side of the film, but often so faint that no part of them stands
/// out. So the scan is cut into strips across them, the pixels of each are added
/// up along every slope, and what continues from strip to strip is a scratch.
const scratches = struct {
    /// Length of a strip on the first level.
    const longest = 64;
    /// Most that a scratch may rise or fall along it.
    const steepest = 12;
    /// Rows that share a measure of what is usual.
    const block = 96;
    /// What each strip has to stand out by, for there is always some way through
    /// the grain that does a little.
    const toll = 2.4;
    const most_rows = 16384;
    const least_strips = 5;
    const least_sum = 11;

    const Cell = struct {
        /// How much it stands out, and the slope that is best for that.
        z: f32 = 0,
        slope: i8 = 0,
        /// Of the best way here, and how far down that was a strip earlier.
        sum: f32 = 0,
        from: i8 = 0,
    };

    /// Depths, clipped so that nothing small counts for much. Kept column by
    /// column.
    const Depths = struct {
        level: *const Level,
        sign: f32,
        turned: bool,
        out: Plane,

        fn run(c: Depths, from: usize, to: usize) void {
            const l = c.level;
            for (from..to) |y| for (0..c.out.w) |x| {
                const o = &c.out.data[x * c.out.h + y];
                const i = if (c.turned) x * l.values.w + y else y * l.values.w + x;
                const grain = if (c.turned) l.grainAt(@floatFromInt(y), @floatFromInt(x)) else l.grainAt(@floatFromInt(x), @floatFromInt(y));
                const most_depth = 4 * grain;
                // Only the shadow of the holder is so noisy.
                o.* = if (grain > 0.35) 0 else std.math.clamp(c.sign * (l.around.data[i] - l.values.data[i]), -most_depth, most_depth);
            };
        }
    };

    /// How much each row of each strip stands out.
    const Strips = struct {
        in: Plane,
        strip: usize,
        cells: []Cell,

        fn run(c: Strips, from: usize, to: usize) void {
            const h = c.in.h;
            const strip: i64 = @intCast(c.strip);
            const slope = @divExact(strip * steepest, longest);
            const rim: usize = @intCast(slope + 6);
            var best_buf: [most_rows]f32 = undefined;
            var row_buf: [most_rows]f32 = undefined;
            const best = best_buf[0..h];
            const row = row_buf[0..h];
            for (from..to) |n| {
                const cells = c.cells[n * h ..][0..h];
                @memset(cells, .{});
                @memset(best, -1);
                var s = -slope;
                while (s <= slope) : (s += 1) {
                    @memset(row, 0);
                    for (0..c.strip) |x| {
                        const dy = @divFloor(s * (2 * @as(i64, @intCast(x)) + 1 - strip) + strip, 2 * strip);
                        for (row[@intCast(slope) .. h - @as(usize, @intCast(slope))], @intCast(slope)..) |*o, y| {
                            o.* += c.in.data[(n * c.strip + x) * h + @as(usize, @intCast(@as(i64, @intCast(y)) + dy))];
                        }
                    }
                    for (best[rim .. h - rim], cells[rim .. h - rim], rim..) |*o, *cell, y| {
                        const mid = (row[y - 1] + row[y] + row[y + 1]) / 3;
                        // Beside the outline of something it is the other way round.
                        const above = (row[y - 6] + row[y - 5] + row[y - 4]) / 3;
                        const below = (row[y + 6] + row[y + 5] + row[y + 4]) / 3;
                        const v = (mid - @max(0, above, below) + 2 * @min(0, above, below)) / @as(f32, @floatFromInt(strip));
                        if (v > o.*) {
                            o.* = v;
                            cell.slope = @intCast(s);
                        }
                    }
                }
                normalise(best, cells);
            }
        }

        fn normalise(v: []const f32, out: []Cell) void {
            var usual: [most_rows / block + 1][2]f32 = undefined;
            const count = @max(1, v.len / block);
            for (usual[0..count], 0..) |*u, i| {
                // A little more on either side.
                const a = i * block -| block / 2;
                const b = @min(v.len, (i + 1) * block + block / 2);
                var buf: [2 * block]f32 = undefined;
                const part = buf[0 .. b - a];
                @memcpy(part, v[a..b]);
                const middle = quantile(part, 0.5);
                for (part) |*o| o.* = @abs(o.* - middle);
                u.* = .{ middle, @max(0.004, 1.48 * quantile(part, 0.5)) };
            }
            for (v, out, 0..) |x, *o, y| {
                const t = std.math.clamp((@as(f32, @floatFromInt(y)) + 0.5) / block - 0.5, 0, @as(f32, @floatFromInt(count - 1)));
                const i: usize = @intFromFloat(t);
                const j = @min(i + 1, count - 1);
                const f = t - @floor(t);
                const middle = std.math.lerp(usual[i][0], usual[j][0], f);
                const wide = std.math.lerp(usual[i][1], usual[j][1], f);
                o.z = std.math.clamp((x - middle) / wide, -4, 10);
            }
        }
    };

    fn find(work: std.mem.Allocator, arena: std.mem.Allocator, level: *const [levels]Level, sign: f32, along: Along, seen: []u8, out: *std.ArrayList(Speck)) !void {
        for ([_]usize{ 0, 1 }) |k| for ([_]bool{ false, true }) |turned| {
            // Turned, the strips are cut across columns.
            if (along == (if (turned) Along.rows else Along.columns)) continue;
            const l = &level[k];
            const w = if (turned) l.values.h else l.values.w;
            const h = if (turned) l.values.w else l.values.h;
            const strip = longest / @as(usize, @intFromFloat(l.scale));
            const n = w / strip;
            if (n < least_strips or h < 64 or h > most_rows) continue;
            const depths = try plane(work, w, h);
            defer work.free(depths.data);
            parallel.rows(h, Depths{ .level = l, .sign = sign, .turned = turned, .out = depths }, Depths.run);
            const cells = try work.alloc(Cell, n * h);
            defer work.free(cells);
            parallel.rows(n, Strips{ .in = depths, .strip = strip, .cells = cells }, Strips.run);
            join(cells, h, steepest / @as(usize, @intFromFloat(l.scale)));
            try collect(work, arena, l, strip, sign, level[0].values, depths, cells, h, turned, seen, out);
        };
    }

    /// The best way to every cell. It starts anew wherever that is better.
    fn join(cells: []Cell, h: usize, slope: usize) void {
        for (0..cells.len / h) |n| for (0..h) |y| {
            const c = &cells[n * h + y];
            var before: f32 = 0;
            if (n > 0) for (0..2 * slope + 1) |i| {
                const from = y + i;
                if (from < slope or from - slope >= h) continue;
                const off = @as(i32, @intCast(i)) - @as(i32, @intCast(slope));
                const last = cells[(n - 1) * h + from - slope];
                // They hardly bend. `off` leads back, slopes forwards.
                const bend = @abs(2 * off + last.slope + c.slope);
                const sum = last.sum - 0.08 * @as(f32, @floatFromInt(@min(12, bend)));
                if (sum > before) {
                    before = sum;
                    c.from = @intCast(off);
                }
            };
            c.sum = @max(0, before + c.z - toll);
        };
    }

    fn collect(work: std.mem.Allocator, arena: std.mem.Allocator, l: *const Level, strip: usize, sign: f32, first: Plane, depths: Plane, cells: []Cell, h: usize, turned: bool, seen: []u8, out: *std.ArrayList(Speck)) !void {
        const End = struct { at: u32, sum: f32 };
        var ends: std.ArrayList(End) = .empty;
        defer ends.deinit(work);
        for (cells, 0..) |c, i| if (c.sum > least_sum) try ends.append(work, .{ .at = @intCast(i), .sum = c.sum });
        std.mem.sortUnstable(End, ends.items, {}, struct {
            fn before(_: void, a: End, b: End) bool {
                return a.sum > b.sum;
            }
        }.before);
        const used = try work.alloc(bool, cells.len);
        defer work.free(used);
        @memset(used, false);
        var rows: std.ArrayList(usize) = .empty;
        defer rows.deinit(work);
        next: for (ends.items) |end| {
            if (used[end.at]) continue;
            rows.clearRetainingCapacity();
            var n = end.at / h;
            var y = end.at % h;
            while (true) {
                if (used[n * h + y]) continue :next;
                try rows.append(work, y);
                const c = cells[n * h + y];
                if (n == 0 or c.sum - c.z + toll <= 0) break;
                y = @intCast(@as(i64, @intCast(y)) + c.from);
                n -= 1;
            }
            for (rows.items, 0..) |r, i| @memset(used[(n + rows.items.len - 1 - i) * h ..][r -| 8..@min(h, r + 9)], true);
            if (rows.items.len < least_strips) continue;
            std.mem.reverse(usize, rows.items);
            // It is known where to look now, so that fainter ends will do.
            try follow(work, cells, h, n + rows.items.len, 1, &rows);
            std.mem.reverse(usize, rows.items);
            const count = rows.items.len;
            try follow(work, cells, h, n, -1, &rows);
            n -= rows.items.len - count;
            std.mem.reverse(usize, rows.items);
            for (rows.items, n..) |r, i| @memset(used[i * h ..][r -| 8..@min(h, r + 9)], true);
            const speck = try describe(work, arena, l, strip, depths, rows.items, n, end.sum * @as(f32, if (sign < 0) 0.6 else 1), turned) orelse continue;
            // Found at the other size already?
            const xy = speck.spots[0].points.xy;
            var known: usize = 0;
            for (xy) |p| known += @intFromBool(seen[index(first, p[0], p[1])] != 0);
            if (2 * known > xy.len) continue;
            mark(first, speck.spots[0], seen);
            try out.append(arena, speck);
        }
    }

    /// Go on in the same direction from before or after strip `from`.
    fn follow(work: std.mem.Allocator, cells: []const Cell, h: usize, from: usize, step: i2, rows: *std.ArrayList(usize)) !void {
        var n: i64 = @intCast(if (step > 0) from else from -| 1);
        if (step < 0 and from == 0) return;
        const wide = 2;
        var good = rows.items.len;
        var sum: f32 = 0;
        var most_sum: f32 = 0;
        while (n >= 0 and n < cells.len / h and sum > most_sum - 8) : (n += step) {
            const last = rows.items.len - 1;
            const back = @min(last, 6);
            const y0: f32 = @floatFromInt(rows.items[last - back]);
            const y1: f32 = @floatFromInt(rows.items[last]);
            const guess: i64 = @intFromFloat(@round(y1 + (y1 - y0) / @as(f32, @floatFromInt(@max(1, back)))));
            if (guess < wide or guess + wide >= h) break;
            var best: usize = @intCast(guess);
            const column = cells[@as(usize, @intCast(n)) * h ..][0..h];
            for (column[@intCast(guess - wide)..@intCast(guess + wide + 1)], @intCast(guess - wide)..) |c, y| if (c.z > column[best].z) {
                best = y;
            };
            try rows.append(work, best);
            // Something bright may lie across it.
            sum += @max(-0.5, column[best].z) - 1.4;
            if (sum > most_sum) {
                most_sum = sum;
                good = rows.items.len;
            }
        }
        rows.shrinkRetainingCapacity(good);
    }

    /// How much one side usually differs from the other. The edge of the film or
    /// of something in the picture isn't a scratch.
    fn sides(work: std.mem.Allocator, l: *const Level, strip: usize, rows: []const usize, start: usize, turned: bool) !f32 {
        const off = try work.alloc(f32, rows.len);
        defer work.free(off);
        for (off, rows, start..) |*o, r, n| {
            o.* = 0;
            for (0..strip) |x| for ([_]i64{ 8, 11, 14 }) |far| {
                const u: i64 = @intCast(n * strip + x);
                const y: i64 = @intCast(r);
                o.* += (if (turned) l.values.at(y + far, u) - l.values.at(y - far, u) else l.values.at(u, y + far) - l.values.at(u, y - far)) / @as(f32, @floatFromInt(3 * strip));
            };
            o.* = @abs(o.*);
        }
        return quantile(off, 0.5);
    }

    fn index(first: Plane, x: i32, y: i32) usize {
        const ix: usize = @intCast(std.math.clamp(@divFloor(x, 2), 0, @as(i32, @intCast(first.w)) - 1));
        const iy: usize = @intCast(std.math.clamp(@divFloor(y, 2), 0, @as(i32, @intCast(first.h)) - 1));
        return iy * first.w + ix;
    }

    /// So that nothing is found in it again.
    fn mark(first: Plane, s: heal.Spot, seen: []u8) void {
        const xy = s.points.xy;
        const r: i32 = @intFromFloat(s.radius);
        for (xy[1..], xy[0 .. xy.len - 1]) |a, b| {
            const many = @max(1, @max(@abs(a[0] - b[0]), @abs(a[1] - b[1])));
            const flat = @abs(a[0] - b[0]) > @abs(a[1] - b[1]);
            for (0..many) |i| {
                const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(many));
                const x: i32 = @intFromFloat(std.math.lerp(@as(f32, @floatFromInt(b[0])), @as(f32, @floatFromInt(a[0])), t));
                const y: i32 = @intFromFloat(std.math.lerp(@as(f32, @floatFromInt(b[1])), @as(f32, @floatFromInt(a[1])), t));
                var d = -r;
                while (d <= r) : (d += 1) seen[if (flat) index(first, x, y + d) else index(first, x + d, y)] = 1;
            }
        }
    }

    /// Places per strip to follow a scratch by.
    const steps = 4;

    /// What it looks like across.
    const Across = struct {
        const reach = 7;
        v: [2 * reach + 1]f32 = @splat(0),
        noise: f32 = 0,

        /// Around column `x`, which is at `at[i]`, up to `far` steps to either side.
        fn of(depths: Plane, at: []const f32, x: usize, i: usize, step: usize, far: usize) Across {
            var a: Across = .{};
            const from = x -| far * step;
            const to = @min(depths.w, x + far * step);
            if (from >= to) return a;
            const n: f32 = @floatFromInt(to - from);
            var squares: f32 = 0;
            for (from..to) |u| {
                const t = (@as(f32, @floatFromInt(u)) + 0.5 - @as(f32, @floatFromInt(x))) / @as(f32, @floatFromInt(step));
                const other = if (t < 0) at[i -| 1] else at[@min(i + 1, at.len - 1)];
                const y: i64 = @intFromFloat(@round(at[i] + @abs(t) * (other - at[i])));
                for (&a.v, 0..) |*o, k| {
                    const row = std.math.clamp(y + @as(i64, @intCast(k)) - reach, 0, @as(i64, @intCast(depths.h)) - 1);
                    const v = depths.data[u * depths.h + @as(usize, @intCast(row))];
                    o.* += v / n;
                    if (k < 2 or k + 2 >= a.v.len) squares += v * v / (4 * n);
                }
            }
            a.noise = @sqrt(squares / n);
            return a;
        }
        fn top(a: *const Across) f32 {
            return std.mem.max(f32, a.v[reach - 3 .. reach + 4]);
        }
        fn stands(a: *const Across) bool {
            return a.top() > 4 * a.noise;
        }
        fn middle(a: *const Across) f32 {
            var sum: f32 = 1e-6;
            var moment: f32 = 0;
            const least = 0.3 * a.top();
            for (a.v[reach - 4 .. reach + 5], 0..) |v, k| if (v > least) {
                sum += v;
                moment += v * (@as(f32, @floatFromInt(k)) - 4);
            };
            return moment / sum;
        }
        /// From the middle to where it ends.
        fn half(a: *const Across) f32 {
            for (1..reach + 1) |k| if (@max(a.v[reach - k], a.v[reach + k]) < 0.2 * a.top()) return @as(f32, @floatFromInt(k)) - 0.5;
            return reach;
        }
    };

    fn describe(work: std.mem.Allocator, arena: std.mem.Allocator, l: *const Level, strip: usize, depths: Plane, rows: []const usize, start: usize, sum: f32, turned: bool) !?Speck {
        // Where it is and how wide, step by step.
        const parts = rows.len * steps + 1;
        const at = try work.alloc(f32, parts);
        defer work.free(at);
        const wide = try work.alloc(f32, parts);
        defer work.free(wide);
        const step = strip / steps;
        for (at, 0..) |*o, i| {
            // `rows` are those of the middles of strips.
            const t = @as(f32, @floatFromInt(i)) / steps - 0.5;
            const j: usize = @intFromFloat(std.math.clamp(@floor(t), 0, @as(f32, @floatFromInt(rows.len - 2))));
            const from: f32 = @floatFromInt(rows[j]);
            o.* = from + (t - @as(f32, @floatFromInt(j))) * (@as(f32, @floatFromInt(rows[j + 1])) - from);
        }
        for (0..3) |_| {
            for (at, wide, 0..) |*o, *n, i| {
                const p: Across = .of(depths, at, start * strip + i * step, i, step, 1);
                n.* = p.half();
                // In a faint part it could be anywhere.
                if (p.stands()) o.* += std.math.clamp(p.middle(), -2, 2);
            }
            var last = at[0];
            for (at[1 .. parts - 1], at[2..]) |*o, next| {
                const own = o.*;
                o.* = (last + 2 * own + next) / 4;
                last = own;
            }
        }
        var whole: Across = .{};
        var clear: usize = 0;
        for (0..parts) |i| {
            const p: Across = .of(depths, at, start * strip + i * step, i, step, 1);
            for (&whole.v, p.v) |*o, v| o.* += v / @as(f32, @floatFromInt(parts));
            if (p.stands()) {
                wide[clear] = p.half();
                clear += 1;
            }
        }
        const depth = whole.top();
        if (depth < 0.01) return null;
        const half = @max(whole.half(), quantile(wide[0..clear], 0.8));
        const uneven = try sides(work, l, strip, rows, start, turned) / depth;
        // The picture itself has more that is wide and soft.
        const enough: f32 = if (l.scale > 1) 10 else 7;
        const score = sum / enough / (1 + 4 * uneven * uneven);
        if (score < least_score) return null;
        const points = try arena.alloc([2]i32, parts);
        for (points, at, 0..) |*o, y, i| {
            const k = 2 * l.scale;
            const u: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(start * strip + i * step)) * k));
            const v: i32 = @intFromFloat(@round((y + 0.5) * k));
            o.* = if (turned) .{ v, u } else .{ u, v };
        }
        const spots = try arena.alloc(heal.Spot, 1);
        spots[0] = .{ .radius = 2 * l.scale * half + 4, .points = .{ .xy = points } };
        return .{ .spots = spots, .score = score, .depth = depth };
    }
};

// ---------------------------------------------------------------- tests

test "finds specks and a hair, not grain, edges or a crowd" {
    var progress: Progress = .{};
    const gpa = std.testing.allocator;
    const w = 900;
    const h = 700;
    const pixels = try gpa.alloc(f16, w * h);
    defer gpa.free(pixels);
    var random: std.Random.DefaultPrng = .init(7);
    const rng = random.random();
    const dot = struct {
        fn dot(p: Vec, x: f32, y: f32, radius: f32) bool {
            return std.math.hypot(p.x - x, p.y - y) < radius;
        }
    }.dot;
    // A tree: leaves everywhere.
    var leaves: [160]Vec = undefined;
    for (&leaves) |*l| l.* = .{ .x = 620 + 260 * rng.float(f32), .y = 420 + 260 * rng.float(f32) };
    for (0..h) |y| for (0..w) |x| {
        const p: Vec = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
        var stops = -2 + 0.001 * p.x + 0.05 * rng.floatNorm(f32);
        if (p.x + 0.3 * p.y > 700 and p.y < 380) stops -= 1.5;
        for (leaves) |l| if (dot(p, l.x, l.y, 5)) {
            stops -= 1;
            break;
        };
        if (dot(p, 200, 150, 6)) stops -= 1.2;
        if (dot(p, 450, 300, 3)) stops -= 1.5;
        if (dot(p, 300, 420, 5)) stops += 1.5;
        if (p.x > 80 and p.x < 330 and @abs(p.y - 560 - 25 * @sin(p.x / 40)) < 3) stops -= 0.8;
        pixels[y * w + x] = @floatCast(@exp2(stops));
    };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const found = try find(gpa, arena.allocator(), pixels, w, .either, &progress);
    try std.testing.expect(found.len >= 4 and found.len < 12);
    const marks = [_]Vec{ .{ .x = 200, .y = 150 }, .{ .x = 450, .y = 300 }, .{ .x = 300, .y = 420 }, .{ .x = 200, .y = 560 + 25 * @sin(5.0) } };
    var hits: usize = 0;
    for (found) |f| {
        if (f.score < 2) continue;
        const near = for (marks) |m| {
            if (for (f.spots) |s| {
                if (s.distance(m, false) < s.radius) break true;
            } else false) break true;
        } else false;
        try std.testing.expect(near);
        hits += 1;
    }
    try std.testing.expectEqual(4, hits);
    // The hair in one go, from one end to the other.
    const hair = for (found) |f| {
        if (f.spots[0].points.xy.len > 10) break f.spots[0];
    } else return error.TestUnexpectedResult;
    for ([_]f32{ 84, 150, 250, 326 }) |x| try std.testing.expect(hair.distance(.{ .x = x, .y = 560 + 25 * @sin(x / 40) }, false) < hair.radius);
    try std.testing.expect(hair.radius < 12);
}

test "finds long scratches too faint to see up close, not edges" {
    var progress: Progress = undefined;
    const gpa = std.testing.allocator;
    const w = 1600;
    const h = 1500;
    const pixels = try gpa.alloc(f16, w * h);
    defer gpa.free(pixels);
    for ([_]bool{ false, true }) |upright| {
        var random: std.Random.DefaultPrng = .init(3);
        const rng = random.random();
        for (0..h) |y| for (0..w) |x| {
            const u: f32 = @floatFromInt(if (upright) y else x);
            const v: f32 = @floatFromInt(if (upright) x else y);
            var stops = -2 + 0.0005 * u + 0.15 * rng.floatNorm(f32);
            // Half as strong as the grain, and gone at both ends.
            if (u > 200 and u < 1300 and @abs(v - scratchAt(u)) < 4) stops -= 0.075;
            if (v > 1000 + 0.02 * u) stops -= 0.8; // a horizon
            pixels[y * w + x] = @floatCast(@exp2(stops));
        };
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        progress = .{};
        const found = try find(gpa, arena.allocator(), pixels, w, .either, &progress);
        var long: usize = 0;
        for (found) |f| for (f.spots) |s| {
            if (s.points.xy.len < 5) continue;
            long += 1;
            for ([_]f32{ 350, 700, 1150 }) |u| {
                const p: Vec = if (upright) .{ .x = scratchAt(u), .y = u } else .{ .x = u, .y = scratchAt(u) };
                try std.testing.expect(s.distance(p, false) < s.radius - 3);
            }
            try std.testing.expect(s.radius < 14);
        };
        try std.testing.expectEqual(1, long);
        // Not across the film.
        var across_arena: std.heap.ArenaAllocator = .init(gpa);
        defer across_arena.deinit();
        progress = .{};
        const across = try find(gpa, across_arena.allocator(), pixels, w, if (upright) .rows else .columns, &progress);
        for (across) |f| for (f.spots) |s| try std.testing.expect(s.points.xy.len < 5);
    }
}
fn scratchAt(u: f32) f32 {
    return 500 + 0.03 * u + 6 * @sin(u / 300);
}

test "a clean or tiny scan has nothing" {
    var progress: Progress = .{};
    const gpa = std.testing.allocator;
    const pixels = try gpa.alloc(f16, 300 * 200);
    defer gpa.free(pixels);
    @memset(pixels, 0.2);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try std.testing.expectEqual(0, (try find(gpa, arena.allocator(), pixels, 300, .either, &progress)).len);
    try std.testing.expectEqual(0, (try find(gpa, arena.allocator(), pixels[0..200], 20, .either, &progress)).len);
}
