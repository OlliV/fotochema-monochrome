//! Takes away what splashed on the film: drops, runs and smears of any shape.
//!
//! Where developer, water or fixer got on the film before its time, development went
//! differently, and left the film thinner or denser. As with patches, the picture
//! is still there, changed by much the same density all over a drop, so that is
//! measured and taken away, and grain and picture stay. But the shape can be anything,
//! and there may be hundreds.
//!
//! The brush only says where to look. What it covers is searched in two ways:
//!
//! - For one spill that fills most of the brush (`guided`). Its outline is the closed
//!   line between the middle of the brush and its edge along which the same step shows
//!   best, found as a minimum cut. It may cross the picture, such as clouds with far
//!   more contrast than the step has.
//! - Otherwise for any number of them (`pass`). Every connected area that is thinner
//!   than what is around it is looked at, for every level there is; these form a tree,
//!   in which sums along the outlines of all of them can be made in one go. A spill has
//!   nearly the same step all around. Clouds don't.
//!
//! What is taken away (`correction`) is the step along the outline, carried on smoothly
//! across the inside. Along the outline itself the film is made to go smoothly from one
//! side to the other, apart from its grain. A rim wider than that stays, and is a line
//! for `drying.zig`.
//!
//! Only the stroke is saved, and all of this is worked out anew from it each time.
const std = @import("std");
const heal = @import("heal.zig");
const median = heal.median;
const parallel = @import("../../core/parallel.zig");
const Vec = @import("../../core/geometry/geometry.zig").Vec;

/// Sides of the cells, in pixels, that many spills are searched with. A multiple of
/// the first. The coarser ones are for large, faint spills.
const cells = [_]usize{ 3, 6, 12 };
/// How often each is searched, as spills overlap.
const searches = 3;
/// How many cells the outline is soft for, on each side.
const band = 2;
/// How much the step may differ from place to place in one spill, as a share of it.
const uneven = 0.35;
/// Steps, in stops, that are tried for a single spill.
const steps = [_]f32{ 0.06, 0.09, 0.13, 0.19, 0.28 };
/// How clear a single spill has to be. Clouds without one got no more than 0.6, and
/// spills that can be seen from 0.7 to 2.
const clear = 0.7;

/// Take away what was spilled under a stroke. Returns false, with nothing changed, if
/// nothing stands out. `area` is what the brush covers and `before` a copy of it.
pub fn apply(gpa: std.mem.Allocator, pixels: []f16, w: usize, s: heal.Spot, area: heal.Area, before: []const f16) !bool {
    if (area.isEmpty() or s.points.xy.len == 0) return false;
    // Without enough memory it may have been taken away in part.
    errdefer for (area.y0..area.y1, 0..) |y, i| @memcpy(pixels[y * w + area.x0 ..][0..area.width()], before[i * area.width() ..][0..area.width()]);
    const film: Film = .{ .pixels = pixels, .stride = w, .area = area };
    const radius = std.math.clamp(s.radius, 1, 2000);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    if (try guided(arena, film, s, radius)) return true;
    _ = arena_state.reset(.free_all);

    const cover = try Cover.init(arena, area, s, radius);
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    // Whatever was spilled, it did the same everywhere, so only one of thinner and
    // denser is looked for. Otherwise bright clouds would go as well.
    var sign: f32 = 0;
    var found = false;
    for (cells) |cell| {
        if (cell > cells[0] and @as(f32, @floatFromInt(cell * 6)) > radius) break;
        for (0..searches) |_| {
            _ = scratch.reset(.retain_capacity);
            if (sign == 0) {
                const thin = try pass(scratch.allocator(), film, cover, cell, 1, false);
                const dense = try pass(scratch.allocator(), film, cover, cell, -1, false);
                if (thin == 0 and dense == 0) break;
                sign = if (thin >= dense) 1 else -1;
                _ = scratch.reset(.retain_capacity);
            }
            if (try pass(scratch.allocator(), film, cover, cell, sign, true) == 0) break;
            found = true;
        }
    }
    return found;
}

/// The part of the scan that is worked on.
const Film = struct {
    pixels: []f16,
    stride: usize,
    area: heal.Area,
    /// Whether to use all cores. Not where many are looked at side by side already.
    spread: bool = true,

    /// Stops of light in cells, thinner film being more, or less if `sign` is -1.
    /// Slightly blurred, against the grain.
    fn average(f: Film, arena: std.mem.Allocator, cell: usize, sign: f32, out: []f32) !void {
        const w = f.area.width() / cell;
        const h = f.area.height() / cell;
        const raw = try arena.alloc(f32, w * h);
        const averaging: Averaging = .{ .film = f, .cell = cell, .w = w, .out = raw, .sign = sign };
        const blurring: Blurring = .{ .from = raw, .out = out, .w = w, .h = h };
        if (f.spread) {
            parallel.rows(h, averaging, Averaging.run);
            parallel.rows(h, blurring, Blurring.run);
        } else {
            averaging.run(0, h);
            blurring.run(0, h);
        }
    }

    /// Take away the spills that `label` marks. `u` is changed.
    fn clean(f: Film, arena: std.mem.Allocator, cell: usize, sign: f32, label: []const bool, u: []f32) !void {
        const w = f.area.width() / cell;
        const h = f.area.height() / cell;
        // Sharp edges are blurred in the cells, so some is left the first time.
        for (0..2) |round| {
            if (round > 0) try f.average(arena, cell, sign, u);
            const by = try correction(arena, u, label, w, h);
            parallel.rows(f.area.height(), Taking{ .film = f, .by = by, .w = w, .h = h, .cell = cell, .sign = sign }, Taking.run);
        }
    }

    /// Whether the side of the area that way is the edge of the scan, where a spill may
    /// be cut off.
    fn endsAt(f: Film, d: [2]i32) bool {
        if (d[0] < 0) return f.area.x0 == 0;
        if (d[0] > 0) return f.area.x1 == f.stride;
        if (d[1] < 0) return f.area.y0 == 0;
        return f.area.y1 == f.pixels.len / f.stride;
    }
};

/// What is under the brush, in the smallest cells.
const Cover = struct {
    w: usize,
    h: usize,
    in: []bool,

    fn init(arena: std.mem.Allocator, area: heal.Area, s: heal.Spot, radius: f32) !Cover {
        const w = area.width() / cells[0];
        const h = area.height() / cells[0];
        const c: Cover = .{ .w = w, .h = h, .in = try arena.alloc(bool, w * h) };
        parallel.balanced(h, Covering{ .cover = c, .area = area, .spot = s, .radius = radius }, Covering.run);
        return c;
    }
    fn at(c: Cover, cell: usize, x: usize, y: usize) bool {
        const k = cell / cells[0];
        return c.in[@min(c.h - 1, y * k + k / 2) * c.w + @min(c.w - 1, x * k + k / 2)];
    }
};

const Covering = struct {
    cover: Cover,
    area: heal.Area,
    spot: heal.Spot,
    radius: f32,
    fn run(c: Covering, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..c.cover.w) |x| {
            c.cover.in[y * c.cover.w + x] = c.spot.distance(middleOf(c.area, cells[0], x, y), false) <= c.radius;
        };
    }
};

fn middleOf(area: heal.Area, cell: usize, x: usize, y: usize) Vec {
    const k: f32 = @floatFromInt(cell);
    return .{
        .x = @as(f32, @floatFromInt(area.x0)) + (@as(f32, @floatFromInt(x)) + 0.5) * k,
        .y = @as(f32, @floatFromInt(area.y0)) + (@as(f32, @floatFromInt(y)) + 0.5) * k,
    };
}

/// Take away one spill that fills most of the brush, if there is one.
fn guided(arena: std.mem.Allocator, film: Film, s: heal.Spot, radius: f32) !bool {
    const g = try Guided.look(arena, film, s, radius) orelse return false;
    if (g.best.score < clear) return false;
    if (g.best.sign < 0) for (g.u) |*v| {
        v.* = -v.*;
    };
    try film.clean(arena, g.cell, g.best.sign, g.best.label, g.u);
    return true;
}

/// How clear a single spill under a stroke is, with 1 for one that would just be taken
/// away, and its step in stops. `judge` stays in the calling thread.
pub const Judged = struct { clear: f32, step: f32 };

pub fn judge(gpa: std.mem.Allocator, pixels: []const f16, w: usize, s: heal.Spot) !?Judged {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const area: heal.Area = .around(s, s.radius, w, pixels.len / w);
    if (area.isEmpty()) return null;
    // Nothing is written without taking a spill away.
    const film: Film = .{ .pixels = @constCast(pixels), .stride = w, .area = area, .spread = false };
    const g = try Guided.look(arena_state.allocator(), film, s, s.radius) orelse return null;
    return .{ .clear = g.best.score / clear, .step = g.best.sign * g.best.mean };
}

const Guided = struct {
    u: []f32,
    cell: usize,
    best: Trying,

    fn look(arena: std.mem.Allocator, film: Film, s: heal.Spot, radius: f32) !?Guided {
        // Always about as many across the brush.
        const cell: usize = @intFromFloat(std.math.clamp(@round(radius / 16), 2, 40));
        const w = film.area.width() / cell;
        const h = film.area.height() / cell;
        if (w < 8 or h < 8 or w * h > 200_000) return null;
        const u = try arena.alloc(f32, w * h);
        try film.average(arena, cell, 1, u);
        const place = try arena.alloc(Cut.Place, w * h);
        for (place, 0..) |*o, i| {
            const d = s.distance(middleOf(film.area, cell, i % w, i / w), false);
            o.* = if (d < 0.2 * radius) .inside else if (d > radius - 1.5 * @as(f32, @floatFromInt(cell))) .outside else .free;
        }
        var tries: [2 * steps.len]Trying = undefined;
        for (&tries, 0..) |*t, i| t.* = .{
            .u = u,
            .place = place,
            .w = w,
            .h = h,
            .sign = if (i < steps.len) 1 else -1,
            .step = steps[i % steps.len],
            .label = try arena.alloc(bool, w * h),
            .cut = try .init(arena, w * h),
        };
        if (film.spread) parallel.balanced(tries.len, @as([]Trying, &tries), Trying.run) else Trying.run(&tries, 0, tries.len);
        var best = &tries[0];
        for (tries[1..]) |*t| if (t.score > best.score) {
            best = t;
        };
        return .{ .u = u, .cell = cell, .best = best.* };
    }
};

/// Looking for a spill with a step of about a given size.
const Trying = struct {
    u: []const f32,
    place: []const Cut.Place,
    /// How much outlines cost in each cell, if not the same everywhere.
    pull: ?[]const f32 = null,
    w: usize,
    h: usize,
    sign: f32,
    step: f32,
    label: []bool,
    cut: Cut,
    score: f32 = 0,
    mean: f32 = 0,

    fn run(tries: []Trying, from: usize, to: usize) void {
        for (tries[from..to]) |*t| {
            t.cut.find(t.u, t.place, t.pull, t.w, t.h, t.sign, t.step, t.label);
            t.score = t.judge();
        }
    }
    fn judge(t: *Trying) f32 {
        var e: Edge = .{};
        for (t.label, 0..) |in, i| if (in) for (ways[0..4]) |d| {
            const x = i % t.w;
            const y = i / t.w;
            const q = at(t.w, t.h, x, y, d, 1) orelse continue;
            if (!t.label[q]) e.add(.of(t.sign * across(t.u, t.w, t.h, x, y, d), 0.4 * t.step), 1);
        };
        if (e.count == 0) return 0;
        const mean = e.sum / e.count;
        const shown = e.shown / e.count;
        t.mean = mean;
        if (mean < 0.03 or shown < 0.7) return 0;
        return mean / @max(e.spread(), 0.01) * shown * shown;
    }
};

/// The way to each neighbour, each followed by the way back.
const ways = [8][2]i32{ .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 }, .{ 1, 1 }, .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 } };

/// How much thinner a cell is than the one next to it that way, taken a cell further
/// apart on both sides, as edges are soft.
fn across(u: []const f32, w: usize, h: usize, x: usize, y: usize, d: [2]i32) f32 {
    const here = y * w + x;
    const next = at(w, h, x, y, d, 1) orelse here;
    return u[at(w, h, x, y, d, -1) orelse here] - u[at(w, h, x, y, d, 2) orelse next];
}

/// The closed line between the middle of the brush and its edge that costs least,
/// where a line is cheap that has the step all along it. It is where the largest flow
/// from the middle outwards is held up, which is found as Dinic did.
const Cut = struct {
    const Place = enum { free, inside, outside };
    /// Less than this is nothing.
    const full = 1e-6;

    /// What can still flow to each neighbour.
    cap: [][8]f32,
    /// How many cells from the middle.
    depth: []i32,
    queue: []u32,
    /// The next neighbour to try.
    next: []u8,
    path: []u8,

    fn init(arena: std.mem.Allocator, n: usize) !Cut {
        return .{
            .cap = try arena.alloc([8]f32, n),
            .depth = try arena.alloc(i32, n),
            .queue = try arena.alloc(u32, n),
            .next = try arena.alloc(u8, n),
            .path = try arena.alloc(u8, n),
        };
    }

    fn find(c: *const Cut, u: []const f32, place: []const Place, pull: ?[]const f32, w: usize, h: usize, sign: f32, step: f32, out: []bool) void {
        const cap = c.cap;
        const depth = c.depth;
        const queue = c.queue;
        const next = c.next;
        const path = c.path;
        for (cap, 0..) |*all, i| for (ways, all, 0..) |d, *o, k| {
            o.* = 0;
            const x = i % w;
            const y = i / w;
            const q = at(w, h, x, y, d, 1) orelse continue;
            if (place[i] == .outside or place[q] == .inside) continue;
            const off = (sign * across(u, w, h, x, y, d) - step) / (0.6 * step);
            o.* = (0.04 + @min(1, off * off)) * @as(f32, if (k < 4) 1 else std.math.sqrt1_2);
            if (pull) |v| o.* *= (v[i] + v[q]) / 2;
        };
        // Nothing can flow out of the grid, so whatever has something left is in it.
        var beside: [8]isize = undefined;
        for (&beside, ways) |*o, d| o.* = d[1] * @as(isize, @intCast(w)) + d[0];
        while (true) {
            @memset(depth, -1);
            var tail: usize = 0;
            for (place, 0..) |p, i| if (p == .inside) {
                depth[i] = 0;
                queue[tail] = @intCast(i);
                tail += 1;
            };
            const sources = tail;
            var head: usize = 0;
            var reached = false;
            while (head < tail) : (head += 1) {
                const i = queue[head];
                if (place[i] == .outside) {
                    reached = true;
                    continue;
                }
                for (beside, cap[i]) |by, left| if (left > full) {
                    const q = beyond(i, by);
                    if (depth[q] >= 0) continue;
                    depth[q] = depth[i] + 1;
                    queue[tail] = @intCast(q);
                    tail += 1;
                };
            }
            if (!reached) break;
            @memset(next, 0);
            for (queue[0..sources]) |from| {
                var i: usize = from;
                var len: usize = 0;
                while (true) {
                    if (place[i] == .outside) {
                        var most = std.math.inf(f32);
                        var j: usize = from;
                        for (path[0..len]) |k| {
                            most = @min(most, cap[j][k]);
                            j = beyond(j, beside[k]);
                        }
                        j = from;
                        var back: usize = len;
                        for (path[0..len], 0..) |k, l| {
                            cap[j][k] -= most;
                            if (cap[j][k] <= full and l < back) back = l;
                            j = beyond(j, beside[k]);
                            cap[j][k ^ 1] += most;
                        }
                        // On from where it is full.
                        i = from;
                        for (path[0..back]) |k| i = beyond(i, beside[k]);
                        len = back;
                        continue;
                    }
                    var went = false;
                    while (next[i] < 8) : (next[i] += 1) {
                        const k = next[i];
                        if (cap[i][k] <= full) continue;
                        const q = beyond(i, beside[k]);
                        if (depth[q] != depth[i] + 1) continue;
                        path[len] = k;
                        len += 1;
                        i = q;
                        went = true;
                        break;
                    }
                    if (went) continue;
                    if (len == 0) break;
                    len -= 1;
                    i = beyond(i, beside[path[len] ^ 1]);
                    next[i] += 1;
                }
            }
        }
        for (out, depth) |*o, d| o.* = d >= 0;
    }
};

const none = std.math.maxInt(u32);

/// Look for any number of spills and, if `take`, take them away. Returns how much
/// speaks for there being some, 0 for none.
fn pass(arena: std.mem.Allocator, film: Film, cover: Cover, cell: usize, sign: f32, take: bool) !f32 {
    const m = try Marks.find(arena, film, cover, cell, sign, false) orelse return 0;
    var evidence: f32 = 0;
    for (m.order) |p| if (m.of[p] == p) {
        evidence += m.edge[p].sum;
    };
    if (evidence == 0 or !take) return evidence;
    const label = try arena.alloc(bool, m.of.len);
    for (label, m.of) |*l, o| l.* = o != none;
    try film.clean(arena, cell, sign, label, m.u);
    return evidence;
}

/// Spills in the cells of a part of the scan.
const Marks = struct {
    u: []f32,
    /// Those under the brush, from the densest to the thinnest.
    order: []u32,
    /// The spill each is in, by the cell that stands for it, or `none`.
    of: []u32,
    /// For the cells that stand for a spill.
    edge: []Edge,

    fn find(arena: std.mem.Allocator, film: Film, cover: Cover, cell: usize, sign: f32, loose: bool) !?Marks {
        const w = film.area.width() / cell;
        const h = film.area.height() / cell;
        if (w < 8 or h < 8) return null;
        const n = w * h;
        const u = try arena.alloc(f32, n);
        try film.average(arena, cell, sign, u);
        const inside = try arena.alloc(bool, n);
        for (inside, 0..) |*o, i| o.* = cover.at(cell, i % w, i / w);

        // Of cells from their neighbours, so that the picture has little part in it.
        var count: usize = 0;
        const work = try arena.alloc(f32, n / 7 + 1);
        var j: usize = 0;
        while (j < n) : (j += 7) {
            const x = j % w;
            if (!inside[j] or x < 3 or x + 3 >= w) continue;
            work[count] = @abs(u[j] - (u[j - 3] + u[j + 3]) / 2);
            count += 1;
        }
        if (count < 5) return null;
        const noise = @max(5e-4, 1.48 / @sqrt(1.5) * median(work[0..count]));

        // From the densest to the thinnest, in small steps.
        var lo = std.math.inf(f32);
        var hi = -std.math.inf(f32);
        for (u, inside) |v, in| if (in) {
            lo = @min(lo, v);
            hi = @max(hi, v);
        };
        const unit = @max((hi - lo) / 60000, 0.004);
        const level = try arena.alloc(u16, n);
        for (level, u) |*l, v| l.* = @intFromFloat(std.math.clamp((v - lo) / unit, 0, 65000));
        const start = try arena.alloc(u32, 65002);
        @memset(start, 0);
        for (level, inside) |l, in| if (in) {
            start[@as(usize, l) + 1] += 1;
        };
        for (1..start.len) |i| start[i] += start[i - 1];
        const order = try arena.alloc(u32, start[start.len - 1]);
        for (level, inside, 0..) |l, in, i| if (in) {
            order[start[l]] = @intCast(i);
            start[l] += 1;
        };

        // Areas grow from the thinnest places down, and join. Every cell ends up below one
        // that stands for the smallest area with it, at its level.
        const parent = try arena.alloc(u32, n);
        const up = try arena.alloc(u32, n);
        @memset(parent, none);
        @memset(up, none);
        var k = order.len;
        while (k > 0) {
            k -= 1;
            const p = order[k];
            parent[p] = p;
            up[p] = p;
            var it: Around = .{ .i = p, .w = w, .h = h };
            while (it.next()) |q| if (up[q] != none) {
                const r = root(up, q);
                if (r != p) {
                    parent[r] = p;
                    up[r] = p;
                }
            };
        }
        for (order) |p| {
            const q = parent[p];
            if (level[parent[q]] == level[q]) parent[p] = parent[q];
        }

        // A pair of neighbours is on the outline of all areas with the thinner cell but not
        // the denser one. So it is added where the thinner one is and taken away where the
        // denser one is, and each area then sums up all below it.
        const edge = try arena.alloc(Edge, n);
        @memset(edge, .{});
        const some = @max(0.02, 2 * noise);
        for (order) |p| {
            edge[p].area += 1;
            const x = p % w;
            const y = p / w;
            for (ways[0..4]) |d| {
                const beside = at(w, h, x, y, d, 1);
                if (beside == null and film.endsAt(d)) continue;
                const q = beside orelse p;
                if (beside == null or !inside[q]) {
                    // It goes on beyond the brush, so where it ends isn't known.
                    edge[p].open += 1;
                    continue;
                }
                if (level[q] >= level[p]) continue;
                const e: Edge = .of(across(u, w, h, x, y, d), some);
                edge[p].add(e, 1);
                edge[q].add(e, -1);
            }
        }
        // Of areas within areas, the clearest.
        const best = try arena.alloc(f32, n);
        const own = try arena.alloc(f32, n);
        @memset(best, 0);
        @memset(own, 0);
        k = order.len;
        while (k > 0) {
            k -= 1;
            const p = order[k];
            const q = parent[p];
            if (q == p or level[q] != level[p]) {
                own[p] = edge[p].score(noise);
                if (own[p] == 0 and loose) own[p] = 0.1 * edge[p].hint(noise);
                best[p] = @max(best[p], own[p]);
            }
            if (q != p) {
                edge[q].add(edge[p], 1);
                edge[q].area += edge[p].area;
                best[q] = @max(best[q], best[p]);
            }
        }
        const of = try arena.alloc(u32, n);
        @memset(of, none);
        for (order) |p| {
            const q = parent[p];
            if (q != p and of[q] != none) {
                of[p] = of[q];
            } else if (own[p] > 0 and own[p] >= best[p]) of[p] = p;
        }
        return .{ .u = u, .order = order, .of = of, .edge = edge };
    }
};

/// A spill that was found without a brush.
pub const Drop = struct {
    /// Along it, a little wider than it is.
    spot: heal.Spot,
    /// Stops of light more or less than around it.
    step: f32,
    /// How much that differs along the outline.
    spread: f32,
    /// Pairs of cells along the outline.
    count: f32,
    /// How many of those show the step.
    shown: f32,
};

/// Look for spills in a part of the scan, thinner than the rest for a `sign` of 1 and
/// denser for -1. Those cut off by the part aren't found.
pub fn search(arena: std.mem.Allocator, pixels: []const f16, w: usize, area: heal.Area, cell: usize, sign: f32) ![]const Drop {
    // Nothing is written without taking a spill away.
    const film: Film = .{ .pixels = @constCast(pixels), .stride = w, .area = area, .spread = false };
    const cover: Cover = .{ .w = area.width() / cells[0], .h = area.height() / cells[0], .in = try arena.alloc(bool, (area.width() / cells[0]) * (area.height() / cells[0])) };
    @memset(cover.in, true);
    const m = try Marks.find(arena, film, cover, cell, sign, true) orelse return &.{};
    const cw = area.width() / cell;
    var out: std.ArrayList(Drop) = .empty;
    const shapes = try arena.alloc(Shape, m.of.len);
    for (m.order) |p| if (m.of[p] == p) {
        shapes[p] = .{};
    };
    for (m.order) |p| if (m.of[p] != none) shapes[m.of[p]].add(p % cw, p / cw);
    for (m.order) |p| if (m.of[p] == p) shapes[p].turn();
    for (m.order) |p| if (m.of[p] != none) shapes[m.of[p]].reach(p % cw, p / cw);
    for (m.order) |p| if (m.of[p] == p) {
        const e = m.edge[p];
        try out.append(arena, .{
            .spot = try shapes[p].stroke(arena, area, cell),
            .step = sign * e.sum / e.count,
            .spread = e.spread(),
            .count = e.count,
            .shown = e.shown / e.count,
        });
    };
    return out.items;
}

/// Where the cells of an area are, for a stroke along it.
const Shape = struct {
    n: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,
    xx: f64 = 0,
    xy: f64 = 0,
    yy: f64 = 0,
    dir: Vec = .{ .x = 1, .y = 0 },
    along: [2]f32 = .{ 0, 0 },
    across: f32 = 0,

    /// First all of its cells, then `turn`, then all of them again with `reach`.
    fn add(o: *Shape, cx: usize, cy: usize) void {
        const x: f64 = @floatFromInt(cx);
        const y: f64 = @floatFromInt(cy);
        o.n += 1;
        o.x += x;
        o.y += y;
        o.xx += x * x;
        o.xy += x * y;
        o.yy += y * y;
    }
    fn turn(o: *Shape) void {
        o.x /= o.n;
        o.y /= o.n;
        const angle: f32 = @floatCast(0.5 * std.math.atan2(2 * (o.xy / o.n - o.x * o.y), (o.xx / o.n - o.x * o.x) - (o.yy / o.n - o.y * o.y)));
        o.dir = .{ .x = @cos(angle), .y = @sin(angle) };
    }
    fn reach(o: *Shape, cx: usize, cy: usize) void {
        const x: f32 = @floatCast(@as(f64, @floatFromInt(cx)) - o.x);
        const y: f32 = @floatCast(@as(f64, @floatFromInt(cy)) - o.y);
        const l = x * o.dir.x + y * o.dir.y;
        o.along = .{ @min(o.along[0], l), @max(o.along[1], l) };
        o.across = @max(o.across, @abs(y * o.dir.x - x * o.dir.y));
    }
    /// Along it, a little wider than it is.
    fn stroke(o: Shape, arena: std.mem.Allocator, area: heal.Area, cell: usize) !heal.Spot {
        const size: f32 = @floatFromInt(cell);
        const origin = middleOf(area, cell, 0, 0);
        const half = o.across + 1;
        var xy: std.ArrayList([2]i32) = .empty;
        const ends = [2]f32{ @min(0, o.along[0] + half), @max(0, o.along[1] - half) };
        // As closely as a painted one, for what follows it.
        const pieces: usize = @intFromFloat(@ceil((ends[1] - ends[0]) / half));
        for (0..pieces + 1) |i| {
            const l = if (pieces == 0) (ends[0] + ends[1]) / 2 else std.math.lerp(ends[0], ends[1], @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(pieces)));
            try xy.append(arena, .{
                @intFromFloat(@round(origin.x + size * (@as(f32, @floatCast(o.x)) + l * o.dir.x))),
                @intFromFloat(@round(origin.y + size * (@as(f32, @floatCast(o.y)) + l * o.dir.y))),
            });
        }
        return .{ .kind = .spill, .radius = size * (1.35 * half + 4), .points = .{ .xy = xy.items } };
    }
};

/// The film in cells, to look for one large spill around many places in it.
pub const Wide = struct {
    area: heal.Area,
    cell: usize,
    w: usize,
    h: usize,
    u: []f32,
    /// How far around a place, in cells.
    const reach = 26;
    const side = 2 * reach + 1;

    /// `far` is how far from a place its spill may go on, in pixels.
    pub fn init(arena: std.mem.Allocator, pixels: []const f16, w: usize, far: f32) !Wide {
        const area: heal.Area = .{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = pixels.len / w };
        const cell: usize = @intFromFloat(@max(2, @round(far / reach)));
        const film: Film = .{ .pixels = @constCast(pixels), .stride = w, .area = area };
        const o: Wide = .{ .area = area, .cell = cell, .w = area.width() / cell, .h = area.height() / cell, .u = try arena.alloc(f32, (area.width() / cell) * (area.height() / cell)) };
        try film.average(arena, cell, 1, o.u);
        return o;
    }

    pub const Splash = struct { spot: heal.Spot, clear: f32, step: f32 };

    /// The clearest spill with this place in it that is thinner than the film around it.
    /// It may cross the picture, as with a brush, but its shape is unknown.
    pub fn around(o: Wide, arena: std.mem.Allocator, place: Vec) !?Splash {
        const size: f32 = @floatFromInt(o.cell);
        const mx: usize = @intFromFloat(@max(0, place.x / size));
        const my: usize = @intFromFloat(@max(0, place.y / size));
        const x0 = mx -| reach;
        const y0 = my -| reach;
        const x1 = @min(o.w, mx + reach + 1);
        const y1 = @min(o.h, my + reach + 1);
        if (x1 < x0 + 8 or y1 < y0 + 8) return null;
        const w = x1 - x0;
        const h = y1 - y0;
        const u = try arena.alloc(f32, w * h);
        const places = try arena.alloc(Cut.Place, w * h);
        const pull = try arena.alloc(f32, w * h);
        for (0..h) |y| {
            @memcpy(u[y * w ..][0..w], o.u[(y0 + y) * o.w + x0 ..][0..w]);
            for (0..w) |x| {
                const d = std.math.hypot(@as(f32, @floatFromInt(x0 + x)) - @as(f32, @floatFromInt(mx)), @as(f32, @floatFromInt(y0 + y)) - @as(f32, @floatFromInt(my)));
                places[y * w + x] = if (d < 2) .inside else if (d > reach - 1.5) .outside else .free;
                // A short outline around the place would always cost least. So that all
                // circles cost the same, each part counts for the angle it is seen at.
                pull[y * w + x] = reach / @max(2, d);
            }
        }
        var t: Trying = .{ .u = u, .place = places, .pull = pull, .w = w, .h = h, .sign = 1, .step = 0, .label = try arena.alloc(bool, w * h), .cut = try .init(arena, w * h) };
        const best = try arena.alloc(bool, w * h);
        var top: f32 = 0;
        var mean: f32 = 0;
        for ([_]f32{ 0.08, 0.15 }) |step| {
            t.step = step;
            var one = [_]Trying{t};
            Trying.run(&one, 0, 1);
            if (one[0].score <= top) continue;
            top = one[0].score;
            mean = one[0].mean;
            @memcpy(best, t.label);
        }
        if (top == 0) return null;
        var shape: Shape = .{};
        for (best, 0..) |in, i| if (in) shape.add(x0 + i % w, y0 + i / w);
        shape.turn();
        for (best, 0..) |in, i| if (in) shape.reach(x0 + i % w, y0 + i / w);
        return .{ .spot = try shape.stroke(arena, o.area, o.cell), .clear = top / clear, .step = mean };
    }
};

/// What the film does along the outline of an area.
const Edge = struct {
    area: f32 = 0,
    count: f32 = 0,
    sum: f32 = 0,
    squares: f32 = 0,
    /// Where the step can be seen.
    shown: f32 = 0,
    /// Where the brush ends rather than the area.
    open: f32 = 0,

    fn of(v: f32, some: f32) Edge {
        return .{ .count = 1, .sum = v, .squares = v * v, .shown = if (v > some) 1 else 0 };
    }
    fn add(e: *Edge, o: Edge, k: f32) void {
        e.count += k * o.count;
        e.sum += k * o.sum;
        e.squares += k * o.squares;
        e.shown += k * o.shown;
        e.open += k * o.open;
    }
    fn spread(e: Edge) f32 {
        const mean = e.sum / e.count;
        return @sqrt(@max(0, e.squares / e.count - mean * mean));
    }
    /// How clear it is that there may be one, to be looked at more closely.
    fn hint(e: Edge, noise: f32) f32 {
        if (e.area < 30 or e.open > 0) return 0;
        const mean = e.sum / e.count;
        const shown = e.shown / e.count;
        if (mean < @max(0.035, 2 * noise) or shown < 0.65 or e.spread() > 1.1 * mean) return 0;
        return mean * shown * shown;
    }
    /// How clear a spill it is, 0 if it is none.
    fn score(e: Edge, noise: f32) f32 {
        if (e.area < 6 or e.count < 6 or e.open > 0) return 0;
        const mean = e.sum / e.count;
        const shown = e.shown / e.count;
        if (mean < @max(0.045, 3 * noise) or shown < 0.88 or e.spread() > 0.55 * mean) return 0;
        return mean * shown * shown;
    }
};

fn beyond(i: usize, by: isize) usize {
    return @intCast(@as(isize, @intCast(i)) + by);
}

/// The cell `k` steps that way.
fn at(w: usize, h: usize, x: usize, y: usize, d: [2]i32, k: i32) ?usize {
    const a = @as(i64, @intCast(x)) + d[0] * k;
    const b = @as(i64, @intCast(y)) + d[1] * k;
    if (a < 0 or b < 0 or a >= w or b >= h) return null;
    return @as(usize, @intCast(b)) * w + @as(usize, @intCast(a));
}

const Around = struct {
    i: usize,
    w: usize,
    h: usize,
    k: u3 = 0,
    fn next(a: *Around) ?usize {
        while (a.k < 4) {
            const k = a.k;
            a.k += 1;
            switch (k) {
                0 => if (a.i % a.w > 0) return a.i - 1,
                1 => if (a.i % a.w + 1 < a.w) return a.i + 1,
                2 => if (a.i >= a.w) return a.i - a.w,
                else => if (a.i + a.w < a.w * a.h) return a.i + a.w,
            }
        }
        return null;
    }
};

fn root(up: []u32, i: usize) u32 {
    var r: u32 = @intCast(i);
    while (up[r] != r) r = up[r];
    var j: u32 = @intCast(i);
    while (up[j] != r) {
        const next = up[j];
        up[j] = r;
        j = next;
    }
    return r;
}

/// Stops to add to each cell to take away what is marked.
fn correction(arena: std.mem.Allocator, u: []const f32, label: []const bool, w: usize, h: usize) ![]f32 {
    const n = w * h;
    // Steps from the outline, both ways.
    const far = try arena.alloc(u8, n);
    @memset(far, 255);
    for (0..n) |i| {
        var it: Around = .{ .i = i, .w = w, .h = h };
        while (it.next()) |q| if (label[q] != label[i]) {
            far[i] = 1;
        };
    }
    for (1..band + 1) |k| for (0..n) |i| if (far[i] == 255) {
        var it: Around = .{ .i = i, .w = w, .h = h };
        while (it.next()) |q| if (far[q] == k and label[q] == label[i]) {
            far[i] = @intCast(k + 1);
        };
    };
    const known = try arena.alloc(bool, n);
    const c = try arena.alloc(f32, n);
    // The film just outside is carried straight across the outline, a cell at a time. To
    // spread it smoothly over all of the inside would wash out the edges of clouds.
    const outside = try arena.dupe(f32, u);
    for (known, label, far) |*o, in, f| o.* = !in and f == band + 1;
    var ring: std.ArrayList(u32) = .empty;
    for (0..2 * band + 1) |_| {
        ring.clearRetainingCapacity();
        for (0..n) |i| if (!known[i] and far[i] <= band + 1) {
            var sum: f32 = 0;
            var m: f32 = 0;
            var it: Around = .{ .i = i, .w = w, .h = h };
            while (it.next()) |q| if (known[q]) {
                sum += outside[q];
                m += 1;
            };
            if (m == 0) continue;
            outside[i] = sum / m;
            try ring.append(arena, @intCast(i));
        };
        for (ring.items) |i| known[i] = true;
    }
    // The step, all along the inside of the band.
    const sum = try arena.alloc(f32, n);
    const weight = try arena.alloc(f32, n);
    for (0..n) |i| {
        const on = label[i] and far[i] == band + 1 and known[i];
        weight[i] = if (on) 1 else 0;
        sum[i] = if (on) outside[i] - u[i] else 0;
        c[i] = sum[i];
    }
    const usual = try usualSteps(arena, c, weight, label, w, h);
    const tmp = try arena.alloc(f32, n);
    for (0..3) |_| {
        box(sum, tmp, w, h, 3);
        box(weight, tmp, w, h, 3);
    }
    @memset(c, 0);
    for (0..n) |i| {
        known[i] = !(label[i] and far[i] > band + 1);
        if (!label[i] or far[i] != band + 1) continue;
        // It is much the same all over, so what is far off comes from the picture.
        const most = uneven * @abs(usual[i]);
        c[i] = if (weight[i] > 0) std.math.clamp(sum[i] / weight[i], usual[i] - most, usual[i] + most) else usual[i];
    }
    // Zero elsewhere must not be mixed in: only the core and its rim take part.
    try membrane(arena, c, known, w, h);
    const r = try arena.dupe(f32, u);
    for (0..n) |i| {
        const core = label[i] and far[i] > band;
        known[i] = far[i] > band;
        if (core) r[i] += c[i];
    }
    try membrane(arena, r, known, w, h);
    for (0..n) |i| {
        if (far[i] <= band) c[i] = r[i] - u[i] else if (!label[i]) c[i] = 0;
    }
    return c;
}

/// For each marked cell, the middle one of the steps along the outline of its spill.
fn usualSteps(arena: std.mem.Allocator, step: []const f32, weight: []const f32, label: []const bool, w: usize, h: usize) ![]f32 {
    const out = try arena.alloc(f32, step.len);
    @memset(out, 0);
    const seen = try arena.alloc(bool, step.len);
    @memset(seen, false);
    var spill: std.ArrayList(u32) = .empty;
    var all: std.ArrayList(f32) = .empty;
    for (label, 0..) |in, first| {
        if (!in or seen[first]) continue;
        spill.clearRetainingCapacity();
        all.clearRetainingCapacity();
        seen[first] = true;
        try spill.append(arena, @intCast(first));
        var k: usize = 0;
        while (k < spill.items.len) : (k += 1) {
            const i = spill.items[k];
            if (weight[i] > 0) try all.append(arena, step[i]);
            var it: Around = .{ .i = i, .w = w, .h = h };
            while (it.next()) |q| if (label[q] and !seen[q]) {
                seen[q] = true;
                try spill.append(arena, @intCast(q));
            };
        }
        const usual = median(all.items);
        for (spill.items) |i| out[i] = usual;
    }
    return out;
}

/// Smoothly across what isn't known.
fn membrane(arena: std.mem.Allocator, v: []f32, known: []const bool, w: usize, h: usize) !void {
    const weight = try arena.alloc(f32, v.len);
    var count: usize = 0;
    for (weight, known) |*o, k| {
        o.* = if (k) 1 else 0;
        count += @intFromBool(!k);
    }
    const open = try arena.alloc(u32, count);
    count = 0;
    for (known, 0..) |k, i| if (!k) {
        open[count] = @intCast(i);
        count += 1;
    };
    // Close to it at once, however large.
    try heal.fill(arena, v, weight, w, h);
    for (0..60) |_| for (open) |i| {
        var s: f32 = 0;
        var m: f32 = 0;
        var it: Around = .{ .i = i, .w = w, .h = h };
        while (it.next()) |q| {
            s += v[q];
            m += 1;
        }
        v[i] = s / m;
    };
}

/// Sums over squares, not divided.
fn box(v: []f32, tmp: []f32, w: usize, h: usize, r: usize) void {
    for (0..h) |y| for (0..w) |x| {
        var s: f32 = 0;
        for (x -| r..@min(w, x + r + 1)) |i| s += v[y * w + i];
        tmp[y * w + x] = s;
    };
    for (0..h) |y| for (0..w) |x| {
        var s: f32 = 0;
        for (y -| r..@min(h, y + r + 1)) |j| s += tmp[j * w + x];
        v[y * w + x] = s;
    };
}

const Blurring = struct {
    from: []const f32,
    out: []f32,
    w: usize,
    h: usize,
    fn run(b: Blurring, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..b.w) |x| {
            var s: f32 = 0;
            var m: f32 = 0;
            for (y -| 1..@min(b.h, y + 2)) |j| for (x -| 1..@min(b.w, x + 2)) |i| {
                const k: f32 = (if (i == x) @as(f32, 2) else 1) * (if (j == y) @as(f32, 2) else 1);
                s += k * b.from[j * b.w + i];
                m += k;
            };
            b.out[y * b.w + x] = s / m;
        };
    }
};

const Averaging = struct {
    film: Film,
    cell: usize,
    w: usize,
    out: []f32,
    sign: f32,
    fn run(a: Averaging, y0: usize, y1: usize) void {
        const size: f32 = @floatFromInt(a.cell * a.cell);
        const f = a.film;
        for (y0..y1) |y| for (0..a.w) |x| {
            var s: f32 = 0;
            for (0..a.cell) |j| for (f.pixels[(f.area.y0 + y * a.cell + j) * f.stride + f.area.x0 + x * a.cell ..][0..a.cell]) |v| {
                s += @log2(std.math.clamp(@as(f32, v), 1e-4, 1e4));
            };
            a.out[y * a.w + x] = a.sign * s / size;
        };
    }
};

const Taking = struct {
    film: Film,
    by: []const f32,
    w: usize,
    h: usize,
    cell: usize,
    sign: f32,
    fn run(t: Taking, y0: usize, y1: usize) void {
        const k: f32 = @floatFromInt(t.cell);
        const f = t.film;
        for (y0..y1) |y| for (f.pixels[(f.area.y0 + y) * f.stride + f.area.x0 ..][0..f.area.width()], 0..) |*p, x| {
            const by = heal.between(t.by, t.w, t.h, (@as(f32, @floatFromInt(x)) + 0.5) / k - 0.5, (@as(f32, @floatFromInt(y)) + 0.5) / k - 0.5);
            if (by != 0) p.* = @floatCast(@as(f32, p.*) * @exp2(t.sign * by));
        };
    }
};

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 700;
    const h = 500;

    /// A slope, and clouds with more contrast than what is spilled on them.
    fn clean(x: usize, y: usize) f32 {
        const fx: f32 = @floatFromInt(x);
        const fy: f32 = @floatFromInt(y);
        const cloud = 0.2 * std.math.tanh((fy - 250 - 25 * @sin(fx / 40)) / 12);
        return -3 + 0.0004 * fx + cloud;
    }
    fn make(gpa: std.mem.Allocator) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(1);
        for (pixels, 0..) |*p, i| p.* = @floatCast(@exp2(clean(i % w, i / w) + 0.06 * random.random().floatNorm(f32)));
        return pixels;
    }
    /// A drop with a tail, `r` wide at its head and four times as long.
    fn drop(pixels: []f16, x: f32, y: f32, r: f32, step: f32) void {
        for (pixels, 0..) |*p, i| {
            const dx = @as(f32, @floatFromInt(i % w)) - x;
            const dy = @as(f32, @floatFromInt(i / w)) - y;
            const t = std.math.clamp(dy / (3 * r), 0, 1);
            const d = r * (1 - 0.6 * t) - @sqrt(dx * dx + (dy - t * 3 * r) * (dy - t * 3 * r));
            p.* = @floatCast(@as(f32, p.*) * @exp2(step * std.math.clamp(d / 3 + 0.5, 0, 1)));
        }
    }
    /// The largest error, in squares large enough for grain to even out.
    fn worst(pixels: []const f16, original: []const f16) f32 {
        const side = 10;
        var most: f32 = 0;
        for (0..h / side) |by| for (0..w / side) |bx| {
            var s: f32 = 0;
            for (0..side) |j| for (0..side) |i| {
                const k = (by * side + j) * w + bx * side + i;
                s += @log2(@as(f32, pixels[k])) - @log2(@as(f32, original[k]));
            };
            most = @max(most, @abs(s / (side * side)));
        };
        return most;
    }
    /// The usual error over all of the squares that `spilled` changed by much.
    fn left(pixels: []const f16, spilled: []const f16, original: []const f16) f32 {
        const side = 10;
        var sum: f32 = 0;
        var n: f32 = 0;
        for (0..h / side) |by| for (0..w / side) |bx| {
            var now: f32 = 0;
            var then: f32 = 0;
            for (0..side) |j| for (0..side) |i| {
                const k = (by * side + j) * w + bx * side + i;
                const was = @log2(@as(f32, original[k]));
                now += @log2(@as(f32, pixels[k])) - was;
                then += @log2(@as(f32, spilled[k])) - was;
            };
            if (@abs(then) < 0.05 * side * side) continue;
            sum += @abs(now) / (side * side);
            n += 1;
        };
        return sum / n;
    }
    fn repair(pixels: []f16, s: heal.Spot) !bool {
        const gpa = std.testing.allocator;
        const area: heal.Area = .around(s, s.radius, w, h);
        const before = try gpa.alloc(f16, area.width() * area.height());
        defer gpa.free(before);
        for (area.y0..area.y1, 0..) |y, i| @memcpy(before[i * area.width() ..][0..area.width()], pixels[y * w + area.x0 ..][0..area.width()]);
        return apply(gpa, pixels, w, s, area, before);
    }
};

test "many drops go with one stroke, thinner or denser" {
    const gpa = std.testing.allocator;
    const original = try TestFilm.make(gpa);
    defer gpa.free(original);
    const pixels = try gpa.alloc(f16, original.len);
    defer gpa.free(pixels);
    for ([_]f32{ 0.17, -0.17 }) |step| {
        @memcpy(pixels, original);
        for ([_][3]f32{ .{ 150, 60, 9 }, .{ 260, 90, 14 }, .{ 330, 50, 6 }, .{ 420, 70, 18 }, .{ 560, 90, 10 } }) |d| TestFilm.drop(pixels, d[0], d[1], d[2], step);
        try std.testing.expect(TestFilm.worst(pixels, original) > 0.15);
        try std.testing.expect(try TestFilm.repair(pixels, .{ .radius = 105, .points = .{ .xy = &.{ .{ 100, 100 }, .{ 600, 100 } } } }));
        try std.testing.expect(TestFilm.worst(pixels, original) < 0.06);
    }
}

test "a spill across the edge of a cloud goes and the cloud stays" {
    const gpa = std.testing.allocator;
    const original = try TestFilm.make(gpa);
    defer gpa.free(original);
    const pixels = try gpa.dupe(f16, original);
    defer gpa.free(pixels);
    TestFilm.drop(pixels, 350, 200, 40, 0.15);
    const spilled = try gpa.dupe(f16, pixels);
    defer gpa.free(spilled);
    try std.testing.expect(try TestFilm.repair(pixels, .{ .radius = 65, .points = .{ .xy = &.{ .{ 350, 200 }, .{ 350, 310 } } } }));
    // Right where the edge of the cloud meets the outline, a little more may be left.
    try std.testing.expect(TestFilm.left(pixels, spilled, original) < 0.02);
    try std.testing.expect(TestFilm.worst(pixels, original) < 0.09);
    for (pixels, original, 0..) |a, b, i| if (i % TestFilm.w < 280 or i % TestFilm.w > 420) try std.testing.expectEqual(b, a);
}

test "film without spills is left alone, as is one that goes on beyond the brush" {
    const gpa = std.testing.allocator;
    const original = try TestFilm.make(gpa);
    defer gpa.free(original);
    const pixels = try gpa.dupe(f16, original);
    defer gpa.free(pixels);
    for ([_]heal.Spot{
        .{ .radius = 100, .points = .{ .xy = &.{ .{ 120, 120 }, .{ 580, 120 } } } },
        .{ .radius = 60, .points = .{ .xy = &.{.{ 300, 250 }} } },
        .{ .radius = 20, .points = .{ .xy = &.{.{ 0, 0 }} } },
        .{ .radius = 1, .points = .{ .xy = &.{.{ 5, 5 }} } },
    }) |s| {
        try std.testing.expect(!try TestFilm.repair(pixels, s));
        try std.testing.expectEqualSlices(f16, original, pixels);
    }
    TestFilm.drop(pixels, 300, 60, 30, 0.17);
    const spilled = try gpa.dupe(f16, pixels);
    defer gpa.free(spilled);
    try std.testing.expect(!try TestFilm.repair(pixels, .{ .radius = 25, .points = .{ .xy = &.{.{ 300, 60 }} } }));
    try std.testing.expectEqualSlices(f16, spilled, pixels);
}

test "nothing is changed without enough memory" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa);
    defer gpa.free(pixels);
    TestFilm.drop(pixels, 300, 60, 10, 0.17);
    const spilled = try gpa.dupe(f16, pixels);
    defer gpa.free(spilled);
    const s: heal.Spot = .{ .radius = 60, .points = .{ .xy = &.{.{ 280, 80 }} } };
    const area: heal.Area = .around(s, s.radius, TestFilm.w, TestFilm.h);
    const before = try gpa.alloc(f16, area.width() * area.height());
    defer gpa.free(before);
    for (area.y0..area.y1, 0..) |y, i| @memcpy(before[i * area.width() ..][0..area.width()], pixels[y * TestFilm.w + area.x0 ..][0..area.width()]);
    for (0..12) |n| {
        var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = n });
        if (apply(failing.allocator(), pixels, TestFilm.w, s, area, before)) |_| break else |_| {}
        try std.testing.expectEqualSlices(f16, spilled, pixels);
    }
}
