//! Repairs dust, hairs and scratches with film from nearby.
//!
//! Works on the scan's light values, before tone. What is copied keeps its own
//! grain; only its density is shifted, smoothly, to meet what surrounds the
//! repair. Repairs are made one after the other, so a later one may copy from
//! an earlier one. Drying marks, spills, edges and patches are repaired in
//! other ways, in `drying.zig`, `spill.zig`, `edge.zig` and `patch.zig`.
const std = @import("std");
const drying = @import("drying.zig");
const masks = @import("../masks/masks.zig");
const patching = @import("patch.zig");
const spill = @import("spill.zig");
const edging = @import("edge.zig");
const Vec = @import("../frame/geometry.zig").Vec;

pub const Spot = struct {
    /// Copy film from elsewhere, or only take away what drying left along a line,
    /// see `drying.zig`, or what changed all of a disc or a rectangle, see
    /// `patch.zig`, or areas of any shape under the brush, see `spill.zig`,
    /// or the edge of something larger, see `edge.zig`. Only the first needs a `from`.
    kind: Kind = .film,
    /// Of the brush. For a patch, how soft its edge is.
    radius: f32 = 20,
    /// From the repair to the film it is made with, in whole source pixels.
    from: [2]i32 = .{ 0, 0 },
    /// One for a speck, several along a hair. For a patch, its middle and then its
    /// outline, evenly by angle; for a rectangle, as many along each side, starting
    /// at a corner. Never changed once made.
    points: masks.Points = .{},

    pub const Kind = enum {
        film,
        drying,
        patch,
        rectangle,
        spill,
        edge,

        /// What a chemical did, painted over or along its edge.
        pub fn isSpill(k: Kind) bool {
            return k == .spill or k == .edge;
        }
        /// Evens out all that is inside an outline.
        pub fn isPatch(k: Kind) bool {
            return k == .patch or k == .rectangle;
        }
    };

    fn size(s: Spot) f32 {
        return std.math.clamp(s.radius, 1, 2000);
    }

    /// Distance from the middle of the repair, or of its source. For a patch, from
    /// its outline, so that repairs inside it can still be reached.
    pub fn distance(s: Spot, p: Vec, source: bool) f32 {
        if (s.kind.isPatch()) return patching.distance(s, p);
        const q: Vec = if (source) masks.sub(p, masks.vec(s.from)) else p;
        var best = std.math.inf(f32);
        const xy = s.points.xy;
        for (xy, 0..) |b, i| best = @min(best, toSegment(q, masks.vec(xy[i -| 1]), masks.vec(b)));
        return @sqrt(best);
    }
};

pub const List = []const Spot;
pub const none: List = &.{};

pub fn same(a: List, b: List) bool {
    return a.len == b.len and (a.len == 0 or a.ptr == b.ptr);
}

/// A copy for a picture of another size, with the middles matched up.
pub fn fitted(arena: std.mem.Allocator, list: List, from: Vec, to: Vec) !List {
    if (list.len == 0) return none;
    const f: masks.Fit = .init(from, to);
    const out = try arena.dupe(Spot, list);
    for (out) |*s| {
        s.radius *= f.k;
        s.points = try f.points(arena, s.points);
        // Even, so that photosites of the same colour replace each other.
        for (&s.from) |*v| v.* = 2 * @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(v.*)) * f.k / 2)));
    }
    return out;
}

/// A rectangle of whole pixels.
pub const Area = struct {
    x0: usize = 0,
    y0: usize = 0,
    x1: usize = 0,
    y1: usize = 0,

    pub fn width(a: Area) usize {
        return a.x1 - a.x0;
    }
    pub fn height(a: Area) usize {
        return a.y1 - a.y0;
    }
    pub fn isEmpty(a: Area) bool {
        return a.x1 <= a.x0 or a.y1 <= a.y0;
    }
    pub fn join(a: Area, b: Area) Area {
        if (a.isEmpty()) return b;
        if (b.isEmpty()) return a;
        return .{ .x0 = @min(a.x0, b.x0), .y0 = @min(a.y0, b.y0), .x1 = @max(a.x1, b.x1), .y1 = @max(a.y1, b.y1) };
    }

    /// What lies within `reach` of the repair.
    pub fn around(s: Spot, reach: f32, w: usize, h: usize) Area {
        if (s.points.xy.len == 0) return .{};
        var lo = masks.vec(s.points.xy[0]);
        var hi = lo;
        for (s.points.xy) |q| {
            const p = masks.vec(q);
            lo = .{ .x = @min(lo.x, p.x), .y = @min(lo.y, p.y) };
            hi = .{ .x = @max(hi.x, p.x), .y = @max(hi.y, p.y) };
        }
        const a: Area = .{
            .x0 = index(lo.x - reach, w),
            .y0 = index(lo.y - reach, h),
            .x1 = index(hi.x + reach + 1, w),
            .y1 = index(hi.y + reach + 1, h),
        };
        return if (a.isEmpty()) .{} else a;
    }
    fn index(v: f32, limit: usize) usize {
        return @intFromFloat(std.math.clamp(@floor(v), 0, @as(f32, @floatFromInt(limit))));
    }
};

/// A repair that was made, and what was there before.
pub const Patch = struct {
    spot: Spot,
    area: Area,
    before: []f16,
    /// False if there was nothing to take away.
    found: bool = true,

    pub fn undo(p: Patch, pixels: []f16, w: usize) void {
        const n = p.area.width();
        for (p.area.y0..p.area.y1, 0..) |y, i| @memcpy(pixels[y * w + p.area.x0 ..][0..n], p.before[i * n ..][0..n]);
    }
    /// Take the repair back, or make it again, and keep the other for next time.
    pub fn swap(p: Patch, pixels: []f16, w: usize) void {
        const n = p.area.width();
        for (p.area.y0..p.area.y1, 0..) |y, i| {
            for (pixels[y * w + p.area.x0 ..][0..n], p.before[i * n ..][0..n]) |*a, *b| std.mem.swap(f16, a, b);
        }
    }
    pub fn deinit(p: Patch, gpa: std.mem.Allocator) void {
        gpa.free(p.before);
    }
};

/// The film around a repair that it is matched to.
fn ringWidth(radius: f32) f32 {
    return std.math.clamp(radius * 0.5, 4, 60);
}

/// Read-only access to a scan in stops, where grain and density add.
const Scan = struct {
    pixels: []const f16,
    w: usize,
    h: usize,

    fn at(s: Scan, x: i64, y: i64) f32 {
        const ix: usize = @intCast(std.math.clamp(x, 0, @as(i64, @intCast(s.w - 1))));
        const iy: usize = @intCast(std.math.clamp(y, 0, @as(i64, @intCast(s.h - 1))));
        return @log2(@max(1e-4, @as(f32, s.pixels[iy * s.w + ix])));
    }
    /// Mean of a square, from 16 samples at most.
    fn mean(s: Scan, x: i64, y: i64, side: usize) f32 {
        const n: usize = @min(side, 4); // or it would get a type too small for n * n
        const step: i64 = @intCast(side / n);
        var sum: f32 = 0;
        for (0..n) |j| for (0..n) |i| {
            sum += s.at(x + @as(i64, @intCast(i)) * step, y + @as(i64, @intCast(j)) * step);
        };
        return sum / @as(f32, @floatFromInt(n * n));
    }
};

/// Squared distance to the middle of the repair, for each pixel of `area`. Only
/// right up to `reach`; beyond that it may be too large.
fn distances(gpa: std.mem.Allocator, s: Spot, area: Area, reach: f32) ![]f32 {
    const out = try gpa.alloc(f32, area.width() * area.height());
    @memset(out, std.math.inf(f32));
    const xy = s.points.xy;
    for (xy, 0..) |q, i| {
        if (i == 0 and xy.len > 1) continue;
        const ends = [2][2]i32{ xy[i -| 1], q };
        const a = masks.vec(ends[0]);
        const b = masks.vec(ends[1]);
        // `around` is cut off by the whole picture, which `area` is part of.
        const near = Area.around(.{ .points = .{ .xy = &ends } }, reach, area.x1, area.y1);
        for (@max(near.y0, area.y0)..@max(near.y1, area.y0)) |y| for (@max(near.x0, area.x0)..@max(near.x1, area.x0)) |x| {
            const o = &out[(y - area.y0) * area.width() + x - area.x0];
            o.* = @min(o.*, toSegment(.{ .x = @floatFromInt(x), .y = @floatFromInt(y) }, a, b));
        };
    }
    return out;
}

/// Squared distance from a line between two points.
pub fn toSegment(p: Vec, a: Vec, b: Vec) f32 {
    const d = masks.sub(b, a);
    const q = masks.sub(p, a);
    const t = std.math.clamp(masks.dot(q, d) / @max(1e-6, masks.dot(d, d)), 0, 1);
    const o: Vec = .{ .x = q.x - t * d.x, .y = q.y - t * d.y };
    return masks.dot(o, o);
}

/// Make one repair.
pub fn apply(gpa: std.mem.Allocator, pixels: []f16, w: usize, s: Spot) !Patch {
    const h = pixels.len / w;
    const scan: Scan = .{ .pixels = pixels, .w = w, .h = h };
    const radius = s.size();
    const reach = radius + ringWidth(radius);
    const area: Area = .around(s, switch (s.kind) {
        .patch, .rectangle => patching.reachBeyond(s),
        .edge => edging.reachBeyond(s),
        else => radius,
    }, w, h);
    const n = area.width();
    const before = try gpa.alloc(f16, n * area.height());
    errdefer gpa.free(before);
    if (area.isEmpty()) return .{ .spot = s, .area = area, .before = before, .found = s.kind == .film };
    for (area.y0..area.y1, 0..) |y, i| @memcpy(before[i * n ..][0..n], pixels[y * w + area.x0 ..][0..n]);
    switch (s.kind) {
        .film => {},
        .drying => return .{ .spot = s, .area = area, .before = before, .found = try drying.apply(gpa, pixels, w, s, area, before) },
        .spill => return .{ .spot = s, .area = area, .before = before, .found = try spill.apply(gpa, pixels, w, s, area, before) },
        .edge => return .{ .spot = s, .area = area, .before = before, .found = try edging.apply(gpa, pixels, w, s, area) },
        .patch, .rectangle => return .{ .spot = s, .area = area, .before = before, .found = try patching.apply(gpa, pixels, w, s, area, before) },
    }

    const outer: Area = .around(s, reach, w, h);
    const dist = try distances(gpa, s, outer, reach);
    defer gpa.free(dist);
    const shift = try Shift.init(gpa, scan, s, outer, dist);
    defer shift.deinit(gpa);

    // Into a copy first, as the source may be dragged over the repair itself.
    const result = try gpa.dupe(f16, before);
    defer gpa.free(result);
    const fade = std.math.clamp(radius * 0.15, 1.5, 8);
    for (area.y0..area.y1, 0..) |y, j| for (area.x0..area.x1, 0..) |x, i| {
        const d2 = dist[(y - outer.y0) * outer.width() + x - outer.x0];
        if (d2 >= radius * radius) continue;
        const cover = @min(1, (radius - @sqrt(d2)) / fade);
        const there = scan.at(@as(i64, @intCast(x)) + s.from[0], @as(i64, @intCast(y)) + s.from[1]) + shift.at(x - outer.x0, y - outer.y0);
        const o = &result[j * n + i];
        o.* = @floatCast(std.math.lerp(@as(f32, o.*), @exp2(there), cover));
    };
    for (area.y0..area.y1, 0..) |y, i| @memcpy(pixels[y * w + area.x0 ..][0..n], result[i * n ..][0..n]);
    return .{ .spot = s, .area = area, .before = before };
}

/// How much denser or thinner the copy must become: the difference around the
/// repair, carried on smoothly across it.
const Shift = struct {
    /// Side of a cell in pixels. Each averages enough grain away.
    cell: usize,
    w: usize,
    h: usize,
    data: []f32,

    fn init(gpa: std.mem.Allocator, scan: Scan, s: Spot, outer: Area, dist: []const f32) !Shift {
        const radius = s.size();
        const cell: usize = @intFromFloat(@max(2, @round(radius / 5)));
        const w = (outer.width() + cell - 1) / cell;
        const h = (outer.height() + cell - 1) / cell;
        const data = try gpa.alloc(f32, w * h);
        errdefer gpa.free(data);
        const weight = try gpa.alloc(f32, w * h);
        defer gpa.free(weight);
        @memset(data, 0);
        @memset(weight, 0);
        for (0..outer.height()) |y| for (0..outer.width()) |x| {
            const d2 = dist[y * outer.width() + x];
            if (d2 <= radius * radius or d2 > (radius + ringWidth(radius)) * (radius + ringWidth(radius))) continue;
            const px: i64 = @intCast(outer.x0 + x);
            const py: i64 = @intCast(outer.y0 + y);
            const i = y / cell * w + x / cell;
            data[i] += scan.at(px, py) - scan.at(px + s.from[0], py + s.from[1]);
            weight[i] += 1;
        };
        // Other dust in the ring must not be carried into the repair.
        const known = try gpa.alloc(f32, w * h);
        defer gpa.free(known);
        var count: usize = 0;
        for (data, weight) |*v, n| if (n > 0) {
            v.* /= n;
            known[count] = v.*;
            count += 1;
        };
        const middle = median(known[0..count]);
        for (known[0..count]) |*v| v.* = @abs(v.* - middle);
        const limit = @max(0.02, 4 * median(known[0..count]));
        const full: f32 = @floatFromInt(cell * cell);
        for (data, weight) |*v, *n| if (n.* > 0) {
            v.* = std.math.clamp(v.*, middle - limit, middle + limit);
            // Less than certain, so that single cells are smoothed as well.
            n.* = 0.25 * n.* / full;
        };
        try fill(gpa, data, weight, w, h);
        return .{ .cell = cell, .w = w, .h = h, .data = data };
    }
    fn deinit(s: Shift, gpa: std.mem.Allocator) void {
        gpa.free(s.data);
    }
    fn at(s: Shift, x: usize, y: usize) f32 {
        const k: f32 = @floatFromInt(s.cell);
        return between(s.data, s.w, s.h, (@as(f32, @floatFromInt(x)) + 0.5) / k - 0.5, (@as(f32, @floatFromInt(y)) + 0.5) / k - 0.5);
    }
};

/// The middle value, the upper one of two; 0 for none. Sorts `v`. Also used
/// by `drying` and `residue`, which measure noise and grain the same way.
pub fn median(v: []f32) f32 {
    if (v.len == 0) return 0;
    std.mem.sortUnstable(f32, v, {}, std.sort.asc(f32));
    return v[v.len / 2];
}

/// Bilinear, with the edges repeated.
pub fn between(v: []const f32, w: usize, h: usize, x: f32, y: f32) f32 {
    const px = std.math.clamp(x, 0, @as(f32, @floatFromInt(w - 1)));
    const py = std.math.clamp(y, 0, @as(f32, @floatFromInt(h - 1)));
    const ix: usize = @intFromFloat(px);
    const iy: usize = @intFromFloat(py);
    const nx = @min(ix + 1, w - 1);
    const ny = @min(iy + 1, h - 1);
    const fx = px - @as(f32, @floatFromInt(ix));
    const fy = py - @as(f32, @floatFromInt(iy));
    return std.math.lerp(
        std.math.lerp(v[iy * w + ix], v[iy * w + nx], fx),
        std.math.lerp(v[ny * w + ix], v[ny * w + nx], fx),
        fy,
    );
}

/// Where little or nothing is known, take it from ever coarser averages.
pub fn fill(gpa: std.mem.Allocator, data: []f32, weight: []f32, w: usize, h: usize) !void {
    if (w == 1 and h == 1) return;
    const cw = (w + 1) / 2;
    const ch = (h + 1) / 2;
    const coarse = try gpa.alloc(f32, cw * ch);
    defer gpa.free(coarse);
    const sure = try gpa.alloc(f32, cw * ch);
    defer gpa.free(sure);
    @memset(coarse, 0);
    @memset(sure, 0);
    for (0..h) |y| for (0..w) |x| {
        const i = y / 2 * cw + x / 2;
        coarse[i] += data[y * w + x] * weight[y * w + x];
        sure[i] += weight[y * w + x];
    };
    for (coarse, sure) |*v, *n| if (n.* > 0) {
        v.* /= n.*;
        n.* = @min(1, n.*);
    };
    try fill(gpa, coarse, sure, cw, ch);
    for (0..h) |y| for (0..w) |x| {
        const i = y * w + x;
        const rest = between(coarse, cw, ch, (@as(f32, @floatFromInt(x)) + 0.5) / 2 - 0.5, (@as(f32, @floatFromInt(y)) + 0.5) / 2 - 0.5);
        data[i] = std.math.lerp(rest, data[i], weight[i]);
    };
}

/// Find film to make a repair with: its surroundings look like those of the
/// repair, and it has no dust of its own. Nothing close to what is in `tried`
/// is taken. Null if there is no room for it.
pub fn findSource(gpa: std.mem.Allocator, pixels: []const f16, w: usize, s: Spot, tried: []const [2]i32) !?[2]i32 {
    const h = pixels.len / w;
    const scan: Scan = .{ .pixels = pixels, .w = w, .h = h };
    const radius = s.size();
    const reach = radius + ringWidth(radius);
    const area: Area = .around(s, radius, w, h);
    if (area.isEmpty()) return null;
    const outer: Area = .around(s, reach, w, h);
    const dist = try distances(gpa, s, outer, reach);
    defer gpa.free(dist);

    // A few hundred places around the repair and in it.
    const Place = struct { x: i64, y: i64 };
    var ring: std.ArrayList(Place) = .empty;
    defer ring.deinit(gpa);
    var inside: std.ArrayList(Place) = .empty;
    defer inside.deinit(gpa);
    var n: usize = 0;
    for (dist) |d2| n += @intFromBool(d2 <= reach * reach);
    const step: usize = @intFromFloat(@max(2, @sqrt(@as(f32, @floatFromInt(n)) / 700)));
    var y: usize = 0;
    while (y < outer.height()) : (y += step) {
        var x: usize = 0;
        while (x < outer.width()) : (x += step) {
            const d2 = dist[y * outer.width() + x];
            const p: Place = .{ .x = @intCast(outer.x0 + x), .y = @intCast(outer.y0 + y) };
            if (d2 <= radius * radius) try inside.append(gpa, p) else if (d2 <= reach * reach) try ring.append(gpa, p);
        }
    }
    if (ring.items.len == 0) return null;
    const here = try gpa.alloc(f32, ring.items.len);
    defer gpa.free(here);
    const work = try gpa.alloc(f32, ring.items.len);
    defer gpa.free(work);
    for (ring.items, here) |p, *v| v.* = scan.mean(p.x, p.y, step);
    @memcpy(work, here);
    const usual = median(work);
    for (work) |*v| v.* = @abs(v.* - usual);
    const spread = @max(0.02, median(work));

    var best: ?[2]i32 = null;
    var best_score = std.math.inf(f32);
    for ([_]f32{ 2.2, 3, 4, 5.5, 8 }) |far| next: for (0..16) |turn| {
        const angle = (@as(f32, @floatFromInt(turn)) + far) / 16 * std.math.tau;
        // Even, so that photosites of one colour are copied to the same colour.
        const from = [2]i32{
            2 * @as(i32, @intFromFloat(@round(far * radius * @cos(angle) / 2))),
            2 * @as(i32, @intFromFloat(@round(far * radius * @sin(angle) / 2))),
        };
        for (tried) |t| if (masks.length(masks.sub(masks.vec(from), masks.vec(t))) < radius) continue :next;
        if (!fits(area.x0, area.x1, from[0], w) or !fits(area.y0, area.y1, from[1], h)) continue;

        for (ring.items, here, work) |p, v, *o| o.* = v - scan.mean(p.x + from[0], p.y + from[1], step);
        const shift = median(work);
        var unlike: f32 = 0;
        for (work) |v| unlike += @abs(v - shift);
        unlike /= @floatFromInt(work.len);
        var odd: f32 = 0;
        for (inside.items) |p| {
            const x = p.x + from[0];
            const py = p.y + from[1];
            // It must not copy the dust itself.
            if (x >= outer.x0 and x < outer.x1 and py >= outer.y0 and py < outer.y1) {
                const i = (@as(usize, @intCast(py)) - outer.y0) * outer.width() + @as(usize, @intCast(x)) - outer.x0;
                if (dist[i] < radius * radius) continue :next;
            }
            odd = @max(odd, @abs(scan.mean(x, py, step) + shift - usual) - 4 * spread);
        }
        const score = (unlike + 0.3 * @abs(shift) + 0.5 * odd) * (1 + 0.03 * far);
        if (score < best_score) {
            best_score = score;
            best = from;
        }
    };
    return best;
}

fn fits(from: usize, to: usize, by: i32, limit: usize) bool {
    return @as(i64, @intCast(from)) + by >= 0 and @as(i64, @intCast(to)) + by <= limit;
}

/// How many of the points make up the first repair of a long stroke: each gets
/// a source of its own. The next one starts at the last of these.
pub fn pieceLength(xy: []const [2]i32) usize {
    const limit = 1500;
    if (xy.len == 0) return 0;
    var lo = xy[0];
    var hi = xy[0];
    for (xy, 0..) |p, i| {
        for (0..2) |k| {
            lo[k] = @min(lo[k], p[k]);
            hi[k] = @max(hi[k], p[k]);
        }
        if (i > 1 and (@as(i64, hi[0]) - lo[0] > limit or @as(i64, hi[1]) - lo[1] > limit)) return i;
    }
    return xy.len;
}

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 400;
    const h = 300;

    /// A slope with grain.
    fn clean(x: usize, y: usize) f32 {
        return -2 + 0.003 * @as(f32, @floatFromInt(x)) + 0.002 * @as(f32, @floatFromInt(y));
    }
    fn make(gpa: std.mem.Allocator) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(1);
        for (pixels, 0..) |*p, i| p.* = @floatCast(@exp2(clean(i % w, i / w) + 0.05 * random.random().floatNorm(f32)));
        return pixels;
    }
    fn dust(pixels: []f16, s: Spot, radius: f32) void {
        for (pixels, 0..) |*p, i| {
            if (s.distance(.{ .x = @floatFromInt(i % w), .y = @floatFromInt(i / w) }, false) < radius) p.* *= 0.3;
        }
    }
    /// Mean error and grain left in the middle of a repair.
    fn check(pixels: []const f16, s: Spot) !void {
        var sum: f32 = 0;
        var squares: f32 = 0;
        var worst: f32 = 0;
        var n: f32 = 0;
        for (pixels, 0..) |p, i| {
            if (s.distance(.{ .x = @floatFromInt(i % w), .y = @floatFromInt(i / w) }, false) > s.radius) continue;
            const e = @log2(@as(f32, p)) - clean(i % w, i / w);
            sum += e;
            squares += e * e;
            worst = @max(worst, @abs(e));
            n += 1;
        }
        try std.testing.expect(@abs(sum / n) < 0.02);
        const grain = @sqrt(squares / n - (sum / n) * (sum / n));
        try std.testing.expect(grain > 0.038 and grain < 0.062);
        try std.testing.expect(worst < 0.3);
    }
};

test "specks and hairs are replaced by film with the same density and grain" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa);
    defer gpa.free(pixels);
    const original = try gpa.dupe(f16, pixels);
    defer gpa.free(original);
    for ([_]Spot{
        .{ .radius = 14, .points = .{ .xy = &.{.{ 200, 150 }} } },
        .{ .radius = 5, .points = .{ .xy = &.{.{ 60, 60 }} } },
        .{ .radius = 8, .points = .{ .xy = &.{ .{ 100, 200 }, .{ 180, 240 }, .{ 300, 250 } } } },
        .{ .radius = 28, .points = .{ .xy = &.{.{ 200, 150 }} } },
        .{ .radius = 40, .points = .{ .xy = &.{.{ 200, 150 }} } },
        // Half of it is outside the picture.
        .{ .radius = 14, .points = .{ .xy = &.{.{ 0, 150 }} } },
    }) |spot| {
        @memcpy(pixels, original);
        TestFilm.dust(pixels, spot, spot.radius * 0.7);
        const dusty = try gpa.dupe(f16, pixels);
        defer gpa.free(dusty);
        var s = spot;
        s.from = (try findSource(gpa, pixels, TestFilm.w, s, &.{})).?;
        const patch = try apply(gpa, pixels, TestFilm.w, s);
        defer patch.deinit(gpa);
        try TestFilm.check(pixels, s);
        for (pixels, dusty, 0..) |a, b, i| if (a != b) {
            try std.testing.expect(s.distance(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) }, false) < s.radius);
        };
        patch.undo(pixels, TestFilm.w);
        try std.testing.expectEqualSlices(f16, dusty, pixels);
    }
}

test "the source is free of other dust, and another can be asked for" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa);
    defer gpa.free(pixels);
    var s: Spot = .{ .radius = 12, .points = .{ .xy = &.{.{ 200, 150 }} } };
    TestFilm.dust(pixels, s, 9);
    const others = [_]Spot{
        .{ .points = .{ .xy = &.{.{ 226, 150 }} } },
        .{ .points = .{ .xy = &.{.{ 174, 152 }} } },
        .{ .points = .{ .xy = &.{.{ 200, 180 }} } },
    };
    for (others) |o| TestFilm.dust(pixels, o, 6);
    var tried: [4][2]i32 = undefined;
    for (0..tried.len) |i| {
        s.from = (try findSource(gpa, pixels, TestFilm.w, s, tried[0..i])).?;
        for (tried[0..i]) |t| try std.testing.expect(!std.meta.eql(t, s.from));
        tried[i] = s.from;
        for (others) |o| try std.testing.expect(s.distance(masks.vec(o.points.xy[0]), true) > 10);
    }
}

test "damaged values do no harm" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa);
    defer gpa.free(pixels);
    const big = std.math.maxInt(i32);
    for ([_]Spot{
        .{},
        .{ .points = .{ .xy = &.{.{ big, -big }} } },
        .{ .radius = -5, .from = .{ big, big }, .points = .{ .xy = &.{.{ 10, 10 }} } },
        .{ .radius = 1e9, .from = .{ -big, 3 }, .points = .{ .xy = &.{ .{ 10, 10 }, .{ -big, big } } } },
    }) |s| (try apply(gpa, pixels, TestFilm.w, s)).deinit(gpa);
    for (pixels) |p| try std.testing.expect(std.math.isFinite(p));
    try std.testing.expectEqual(null, try findSource(gpa, pixels, TestFilm.w, .{ .radius = 1000, .points = .{ .xy = &.{.{ 10, 10 }} } }, &.{}));
}

test "long strokes are split" {
    var xy: [50][2]i32 = undefined;
    for (&xy, 0..) |*p, i| p.* = .{ @intCast(i * 100), 0 };
    try std.testing.expectEqual(16, pieceLength(&xy));
    try std.testing.expectEqual(10, pieceLength(xy[0..10]));
    // Even two points very far apart make one, or it would never end.
    try std.testing.expectEqual(2, pieceLength(&.{ .{ 0, 0 }, .{ 9000, 0 } }));
}
