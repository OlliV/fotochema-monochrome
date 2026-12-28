//! Finds what splashed on film, for the user to go through: drops of any shape, and the
//! edges of what is too large to be one. `spill.zig` and `edge.zig` take them away.
//!
//! Where drops agree on which way they ran, runs are followed along it before all else, from
//! any piece of one. In pieces they can't be repaired well.
//!
//! Large splashes come next, and are taken out of a copy before the rest is looked for, as
//! a part of one would pass for a drop. They may cross the picture, so the outline is
//! searched as for a single one under the brush, around places all over the calm parts of
//! the scan.
//!
//! Drops are looked for as under the brush, in overlapping parts of the scan. Whatever
//! is denser than the rest may as well be a cloud, and hundreds of them look just like
//! drops, so only thinner ones are reported. Denser ones only count against those near
//! them, as in clouds there are both. Foliage and houses are full of small areas with an
//! outline, so what is found counts for less where neighbours differ by more than the
//! grain does.
//!
//! Haze and thin cloud are as faint as the faintest drops, so those only count near deeper
//! ones.
//!
//! Edges are looked for once the drops are gone, as those have edges too. As with drying
//! marks, a narrow part of the film is compared with what is beside it in many directions
//! at each place, and the places where one side is lighter are joined.
const std = @import("std");
const dust = @import("dust.zig");
const edging = @import("edge.zig");
const heal = @import("heal.zig");
const median = heal.median;
const masks = @import("../masks/masks.zig");
const parallel = @import("../../parallel.zig");
const residue = @import("residue.zig");
const spill = @import("spill.zig");

const Plane = residue.Plane;
const Vec = @import("../frame/geometry.zig").Vec;
const Speck = dust.Speck;

/// Stops that a chemical takes away or adds. More than that is the picture.
const deepest_drop = 0.3;
const deepest_edge = 0.15;
/// The most there is any use in going through.
const most = 600;
/// Drops at least this clear are taken away before looking for edges.
const surely = 2.05;
/// These make scores mean the same as those of dust.
const drop_scale = 0.58;
/// How many times more than by grain neighbours may differ around a drop.
const most_rough = 1.6;
const guided_scale = 1.86;
const splash_scale = 1.3;
/// Less clear than this, a large splash isn't worth a second look.
const least_clear = 1;
const edge_scale = 0.865;

/// How far a search has got, for others to see while it goes on, and to stop it.
pub const Progress = struct {
    stopped: std.atomic.Value(bool) = .init(false),
    /// Thousandths of all of it.
    part: std.atomic.Value(u32) = .init(0),
    /// What the present stage adds to that. Only changed between stages.
    from: u32 = 0,
    to: u32 = 0,
    count: usize = 1,
    done: std.atomic.Value(usize) = .init(0),

    pub fn stop(p: *Progress) void {
        p.stopped.store(true, .monotonic);
    }
    pub fn share(p: *const Progress) f32 {
        return @as(f32, @floatFromInt(p.part.load(.monotonic))) / 1000;
    }
    /// Begin a stage of `count` pieces, after which it has got to `to`.
    fn stage(p: *Progress, to: u32, count: usize) error{Stopped}!void {
        if (p.stopped.load(.monotonic)) return error.Stopped;
        p.from = p.to;
        p.to = to;
        p.count = @max(1, count);
        p.done.store(0, .monotonic);
        p.part.store(p.from, .monotonic);
    }
    /// Before each piece, on any thread. Returns whether to go on with it.
    fn next(p: *Progress) bool {
        if (p.stopped.load(.monotonic)) return false;
        const before = @min(p.count, p.done.fetchAdd(1, .monotonic));
        _ = p.part.fetchMax(p.from + @as(u32, @intCast(@as(u64, p.to - p.from) * before / p.count)), .monotonic);
        return true;
    }
};

/// Look for spills in a scan, in the order they are best repaired in. What is returned
/// lives in `arena`. It works in `pixels`, so give it a copy.
pub fn find(gpa: std.mem.Allocator, arena: std.mem.Allocator, pixels: []f16, w: usize, progress: *Progress) ![]Speck {
    var work_state: std.heap.ArenaAllocator = .init(gpa);
    defer work_state.deinit();
    const work = work_state.allocator();
    var out: std.ArrayList(Speck) = .empty;
    const calm: Calm = try .init(work, pixels, w);
    const nearby = try candidates(gpa, work, pixels, w, cells[1..2], progress, after.nearby);
    for (nearby) |*t| {
        const even = @min(1, most_rough / @max(1e-3, calm.roughAt(t.drop.spot)));
        t.score *= even * even;
    }
    try runs(gpa, work, arena, pixels, w, calm, nearby, progress, &out);
    // Otherwise a part of one might be taken for a drop, and what is left of it be harder
    // to repair.
    try splashes(gpa, work, arena, pixels, w, calm, nearby, progress, &out);
    var kept = out.items.len;
    try drops(gpa, work, arena, pixels, w, calm, nearby, progress, &out);
    try progress.stage(after.taken, out.items.len - kept);
    for (out.items[kept..]) |s| {
        if (!progress.next()) return error.Stopped;
        if (s.score >= surely) {
            const patch = try heal.apply(gpa, pixels, w, s.spots[0]);
            defer gpa.free(patch.before);
            if (!patch.found) continue;
        }
        out.items[kept] = s;
        kept += 1;
    }
    out.shrinkRetainingCapacity(kept);
    try edges(gpa, work, arena, pixels, w, progress, &out);
    // Pieces that were left out would be missing.
    if (progress.stopped.load(.monotonic)) return error.Stopped;
    return out.items;
}

/// Whether something that was found is still there.
pub fn shows(gpa: std.mem.Allocator, pixels: []const f16, w: usize, s: heal.Spot) bool {
    if (s.kind == .edge) return (edging.judge(gpa, pixels, w, s) catch return true) != null;
    const j = (spill.judge(gpa, pixels, w, s) catch return true) orelse return false;
    return j.step > 0 and guided_scale * j.clear >= surely;
}

/// About how much of the time has gone by after each stage, in thousandths.
const after = struct {
    const nearby = 80;
    const runs = 350;
    const splashes = [_]u32{ 640, 740 };
    const joined = 748;
    const judged = 758;
    const candidates = 855;
    const drops = 928;
    const taken = 955;
    const steps = [_]u32{ 963, 966 };
    const edges = 1000;
};

// ---- runs

/// Grows a narrow stroke along a run, from a piece of it.
const Growing = struct {
    gpa: std.mem.Allocator,
    pixels: []const f16,
    w: usize,
    calm: Calm,
    around: []const Try,
    seeds: []const heal.Spot,
    /// Which way they run, as an angle.
    down: f32,
    out: []Run,
    progress: *Progress,

    const Run = struct {
        xy: [most_points][2]i32 = undefined,
        n: usize = 0,
        radius: f32 = 0,
        clear: f32 = 0,
        step: f32 = 0,
        score: f32 = 0,

        fn spot(r: *const Run) heal.Spot {
            return .{ .kind = .spill, .radius = r.radius, .points = .{ .xy = r.xy[0..r.n] } };
        }
    };
    const most_points = 16;
    const narrowest = 40;
    const widest = 110;

    fn look(c: Growing, from: Run) ?Run {
        // Without memory for it, it counts as nothing found.
        const j = spill.judge(c.gpa, c.pixels, c.w, from.spot()) catch null orelse return null;
        if (j.step <= 0 or j.step > deepest_drop) return null;
        var r = from;
        r.clear = j.clear;
        r.step = j.step;
        return r;
    }

    fn run(c: Growing, from: usize, to: usize) void {
        for (c.seeds[from..to], c.out[from..to]) |s, *o| {
            if (!c.progress.next()) return;
            const m = middle(s);
            var best: Run = .{};
            for ([_]f32{ 0.6, 1 }) |k| {
                const radius = std.math.clamp(k * s.radius, narrowest, widest);
                for ([_]f32{ -0.4, -0.2, 0, 0.2, 0.4 }) |turn| {
                    const d = along(c.down + turn, 1.5 * radius);
                    var r: Run = .{ .n = 2, .radius = radius };
                    r.xy[0] = place(.{ .x = m.x - d.x, .y = m.y - d.y });
                    r.xy[1] = place(.{ .x = m.x + d.x, .y = m.y + d.y });
                    const seen = c.look(r) orelse continue;
                    if (seen.clear > best.clear) best = seen;
                }
            }
            if (best.clear < least_clear) continue;
            for (0..2) |_| {
                while (best.n < most_points) {
                    const end = masks.vec(best.xy[best.n - 1]);
                    const back = masks.sub(end, masks.vec(best.xy[best.n - 2]));
                    const way = std.math.atan2(back.y, back.x);
                    var next: ?Run = null;
                    for ([_]f32{ 0, -0.35, 0.35 }) |turn| {
                        if (@abs(@cos(way + turn - c.down)) < 0.8) continue;
                        const d = along(way + turn, 1.2 * best.radius);
                        var r = best;
                        r.xy[r.n] = place(.{ .x = end.x + d.x, .y = end.y + d.y });
                        r.n += 1;
                        const seen = c.look(r) orelse continue;
                        if (seen.clear > if (next) |q| q.clear else 0.95 * best.clear) next = seen;
                    }
                    best = next orelse break;
                }
                std.mem.reverse([2]i32, best.xy[0..best.n]);
            }
            for ([_]usize{ 0, best.n - 1 }) |i| for ([_]f32{ -0.5, 0.5 }) |side| {
                const d = along(c.down + std.math.pi / 2.0, side * best.radius);
                const q = masks.vec(best.xy[i]);
                var r = best;
                r.xy[i] = place(.{ .x = q.x + d.x, .y = q.y + d.y });
                const seen = c.look(r) orelse continue;
                if (seen.clear > best.clear) best = seen;
            };
            for ([_]f32{ 0.8, 1.25 }) |k| {
                var r = best;
                r.radius *= k;
                const seen = c.look(r) orelse continue;
                if (seen.clear > best.clear) best = seen;
            }
            const even = @min(1, most_rough / @max(1e-3, c.calm.roughAt(best.spot())));
            const clear = best.clear * even * even;
            best.score = @min(12, guided_scale * clear * Siding.share(c.around, middle(best.spot()), 1, guided_scale * clear));
            o.* = best;
        }
    }
    fn along(angle: f32, by: f32) Vec {
        return .{ .x = by * @cos(angle), .y = by * @sin(angle) };
    }
    fn place(v: Vec) [2]i32 {
        return .{ @intFromFloat(@round(v.x)), @intFromFloat(@round(v.y)) };
    }
};

/// Which way things ran down the film, going by drops that are longer than wide. Null if
/// they don't agree, or if there is as much that is denser, as in streaks of cloud.
fn flow(list: []const Try) ?f32 {
    var sum: Vec = .{ .x = 0, .y = 0 };
    var all: f32 = 0;
    var denser: f32 = 0;
    var count: usize = 0;
    for (list) |t| {
        const xy = t.drop.spot.points.xy;
        if (t.score < dust.least_score) continue;
        const d = masks.sub(masks.vec(xy[xy.len - 1]), masks.vec(xy[0]));
        if (masks.length(d) < t.drop.spot.radius) continue;
        // Twice the angle, as both ways are the same.
        const angle = 2 * std.math.atan2(d.y, d.x);
        const v = @min(t.score, 6);
        if (t.drop.step < 0) {
            denser += v;
            continue;
        }
        sum.x += v * @cos(angle);
        sum.y += v * @sin(angle);
        all += v;
        count += 1;
    }
    if (count < 8 or masks.length(sum) < 0.6 * all or denser > 0.6 * all) return null;
    return std.math.atan2(sum.y, sum.x) / 2;
}

/// Where a splash ran down the film. Such runs are wider here and there, so by their
/// outlines alone only pieces of them are found. Repaired one by one, or as part of
/// something larger, they would leave what is too faint to be found again. So each is
/// followed as far as it goes and taken out of `pixels` before all else.
fn runs(gpa: std.mem.Allocator, work: std.mem.Allocator, arena: std.mem.Allocator, pixels: []f16, w: usize, calm: Calm, nearby: []const Try, progress: *Progress, out: *std.ArrayList(Speck)) !void {
    const down = flow(nearby) orelse return;
    var seeds: std.ArrayList(heal.Spot) = .empty;
    for (nearby) |t| {
        if (t.drop.step <= 0 or t.score < 0.7 or t.drop.spot.radius < 0.8 * Growing.narrowest or t.drop.spot.radius > 1.3 * Growing.widest) continue;
        if (Siding.share(nearby, middle(t.drop.spot), 1, t.score) < 0.3) continue;
        const known = for (seeds.items) |s| {
            if (alike(s, t.drop.spot)) break true;
        } else false;
        if (!known) try seeds.append(work, t.drop.spot);
    }
    const found = try work.alloc(Growing.Run, seeds.items.len);
    @memset(found, .{});
    try progress.stage(after.runs, found.len);
    parallel.balanced(found.len, Growing{ .gpa = gpa, .pixels = pixels, .w = w, .calm = calm, .around = nearby, .seeds = seeds.items, .down = down, .out = found, .progress = progress }, Growing.run);
    std.mem.sortUnstable(Growing.Run, found, {}, struct {
        fn before(_: void, a: Growing.Run, b: Growing.Run) bool {
            return a.score > b.score;
        }
    }.before);
    for (found) |*r| {
        if (progress.stopped.load(.monotonic)) return error.Stopped;
        if (r.score < surely) break;
        // It may be gone with another one.
        const now = try spill.judge(gpa, pixels, w, r.spot()) orelse continue;
        if (now.step <= 0 or now.step > deepest_drop or now.clear < 0.6 * r.clear or guided_scale * now.clear < surely) continue;
        const patch = try heal.apply(gpa, pixels, w, r.spot());
        defer gpa.free(patch.before);
        if (patch.found) try add(arena, out, r.spot(), r.score, r.step);
    }
}

// ---- splashes

/// How far from a place in a large splash it may go on, in pixels.
const far = [_]f32{ 300, 550 };

const Splashes = struct {
    gpa: std.mem.Allocator,
    pixels: []const f16,
    w: usize,
    calm: Calm,
    /// What tells clouds.
    around: []const Try,
    wide: spill.Wide,
    /// Pixels between the places that are tried.
    step: f32,
    across: usize,
    out: []One,
    progress: *Progress,

    const One = struct { arena: std.heap.ArenaAllocator, found: ?spill.Wide.Splash = null };

    fn run(c: Splashes, from: usize, to: usize) void {
        var work: std.heap.ArenaAllocator = .init(c.gpa);
        defer work.deinit();
        for (c.out[from..to], from..) |*o, i| {
            if (!c.progress.next()) return;
            _ = work.reset(.retain_capacity);
            const x: i32 = @intFromFloat((@as(f32, @floatFromInt(i % c.across)) + 0.5) * c.step);
            const y: i32 = @intFromFloat((@as(f32, @floatFromInt(i / c.across)) + 0.5) * c.step);
            const here: heal.Spot = .{ .radius = c.step, .points = .{ .xy = &.{.{ x, y }} } };
            if (Siding.share(c.around, masks.vec(.{ x, y }), 1, 6) < 0.3 or c.calm.roughAt(here) > most_rough / 0.6) continue;
            // Without memory for it, it counts as nothing found.
            const s = c.wide.around(work.allocator(), masks.vec(.{ x, y })) catch continue orelse continue;
            if (s.clear < least_clear or s.step > deepest_drop) continue;
            // Once more as if it was painted over, as that is how it is repaired.
            const j = spill.judge(c.gpa, c.pixels, c.w, s.spot) catch continue orelse continue;
            if (j.clear < least_clear or j.step <= 0 or j.step > deepest_drop) continue;
            const calm = @min(1, most_rough / @max(1e-3, c.calm.roughAt(s.spot)));
            var kept = s;
            const clear = @min(s.clear, j.clear) * calm * calm;
            kept.clear = clear * @min(1, 1.7 * Siding.share(c.around, middle(s.spot), 1, splash_scale * clear)) * company(c.around, middle(s.spot), j.step);
            kept.spot.points.xy = o.arena.allocator().dupe([2]i32, s.spot.points.xy) catch continue;
            o.found = kept;
        }
    }
};

/// Whether two are likely the same one.
fn alike(p: heal.Spot, q: heal.Spot) bool {
    const most_radius = @max(p.radius, q.radius);
    return masks.length(masks.sub(middle(p), middle(q))) < 0.7 * most_radius and most_radius < 2 * @min(p.radius, q.radius);
}

const Joining = struct {
    gpa: std.mem.Allocator,
    pixels: []const f16,
    w: usize,
    list: []Pair,
    progress: *Progress,

    const Pair = struct { spot: heal.Spot, score: f32, clear: f32 = 0, step: f32 = 0 };

    fn run(c: Joining, from: usize, to: usize) void {
        for (c.list[from..to]) |*o| {
            if (!c.progress.next()) return;
            const tightest = o.spot.radius;
            for ([_]f32{ 0.75, 0.9 }) |k| {
                var s = o.spot;
                s.radius = k * tightest;
                // Without memory for it, it counts as nothing found.
                const j = spill.judge(c.gpa, c.pixels, c.w, s) catch null orelse continue;
                if (j.step <= 0 or j.step > deepest_drop or j.clear <= o.clear) continue;
                o.clear = j.clear;
                o.step = j.step;
                o.spot.radius = s.radius;
            }
        }
    }
};

/// A long splash that crosses the picture may be found in two halves. Repaired one by
/// one they would leave a seam, so they are joined if it is as clear in one piece.
fn joined(gpa: std.mem.Allocator, work: std.mem.Allocator, pixels: []const f16, w: usize, nearby: []const Try, progress: *Progress, found: *std.ArrayList(Speck)) !void {
    var pairs: std.ArrayList(Joining.Pair) = .empty;
    const list = found.items[0..@min(80, found.items.len)];
    for (list, 0..) |a, i| for (list[i + 1 ..]) |b| {
        const p = a.spots[0];
        const q = b.spots[0];
        const small = @min(p.radius, q.radius);
        const apart = masks.length(masks.sub(middle(p), middle(q)));
        if (small < 100 or @max(p.radius, q.radius) > 1.6 * small or apart < 0.7 * small or apart > 2.5 * small) continue;
        // From one's far end over the near ones to the other's.
        const xy = try work.alloc([2]i32, p.points.xy.len + q.points.xy.len);
        @memcpy(xy[0..p.points.xy.len], p.points.xy);
        @memcpy(xy[p.points.xy.len..], q.points.xy);
        const first = xy[0..p.points.xy.len];
        const last = xy[p.points.xy.len..];
        if (length(first[0], middle(q)) < length(first[first.len - 1], middle(q))) std.mem.reverse([2]i32, first);
        if (length(last[0], middle(p)) > length(last[last.len - 1], middle(p))) std.mem.reverse([2]i32, last);
        try pairs.append(work, .{ .spot = .{ .kind = .spill, .radius = small, .points = .{ .xy = xy } }, .score = @max(a.score, b.score) });
    };
    try progress.stage(after.joined, pairs.items.len);
    parallel.balanced(pairs.items.len, Joining{ .progress = progress, .gpa = gpa, .pixels = pixels, .w = w, .list = pairs.items }, Joining.run);
    for (pairs.items) |*o| {
        o.clear *= company(nearby, middle(o.spot), o.step);
        if (splash_scale * o.clear < @max(surely, 0.65 * o.score)) continue;
        // Before its halves.
        try add(work, found, o.spot, 1.05 * @max(o.score, splash_scale * o.clear), o.step);
    }
}

fn length(p: [2]i32, q: Vec) f32 {
    return masks.length(masks.sub(masks.vec(p), q));
}

/// Large splashes, which are taken out of `pixels`.
fn splashes(gpa: std.mem.Allocator, work: std.mem.Allocator, arena: std.mem.Allocator, pixels: []f16, w: usize, calm: Calm, nearby: []const Try, progress: *Progress, out: *std.ArrayList(Speck)) !void {
    const h = pixels.len / w;
    var found: std.ArrayList(Speck) = .empty;
    for (far, after.splashes) |f, end| {
        const step = 0.2 * f;
        const across: usize = @intFromFloat(@as(f32, @floatFromInt(w)) / step);
        const down: usize = @intFromFloat(@as(f32, @floatFromInt(h)) / step);
        const list = try work.alloc(Splashes.One, across * down);
        for (list) |*o| o.* = .{ .arena = .init(gpa) };
        defer for (list) |o| o.arena.deinit();
        try progress.stage(end, list.len);
        parallel.balanced(list.len, Splashes{ .progress = progress, .gpa = gpa, .pixels = pixels, .w = w, .calm = calm, .around = nearby, .wide = try .init(work, pixels, w, f), .step = step, .across = across, .out = list }, Splashes.run);
        for (list) |o| if (o.found) |s| {
            const score = @min(12, splash_scale * s.clear);
            if (score >= dust.least_score) try add(work, &found, s.spot, score, s.step);
        };
    }
    std.mem.sortUnstable(Speck, found.items, {}, better);
    // Those found from several places in them.
    var kept: usize = 0;
    next: for (found.items) |s| {
        for (found.items[0..kept]) |o| if (alike(o.spots[0], s.spots[0])) continue :next;
        found.items[kept] = s;
        kept += 1;
    }
    found.shrinkRetainingCapacity(kept);
    try joined(gpa, work, pixels, w, nearby, progress, &found);
    std.mem.sortUnstable(Speck, found.items, {}, better);
    try progress.stage(after.judged, found.items.len);
    for (found.items) |s| {
        if (!progress.next()) return error.Stopped;
        const q = s.spots[0];
        // It may be gone with another one.
        const now = try spill.judge(gpa, pixels, w, q) orelse continue;
        const score = @min(s.score, splash_scale * now.clear);
        if (now.step <= 0 or now.step > deepest_drop or score < dust.least_score) continue;
        if (score >= surely) {
            const patch = try heal.apply(gpa, pixels, w, q);
            defer gpa.free(patch.before);
            if (!patch.found) continue;
        }
        try add(arena, out, q, score, s.depth);
    }
}

fn add(arena: std.mem.Allocator, out: *std.ArrayList(Speck), s: heal.Spot, score: f32, depth: f32) !void {
    const list = try arena.alloc(heal.Spot, 1);
    list[0] = s;
    list[0].points.xy = try arena.dupe([2]i32, s.points.xy);
    try out.append(arena, .{ .spots = list, .score = score, .depth = depth });
}

fn better(_: void, a: Speck, b: Speck) bool {
    return if (a.score == b.score) larger({}, a, b) else a.score > b.score;
}
fn larger(_: void, a: Speck, b: Speck) bool {
    return a.spots[0].radius > b.spots[0].radius;
}

// ---- drops

/// Sides of the cells, as under the brush.
const cells = [_]usize{ 3, 6, 12 };

/// A part of the scan, half over the next one, so that any drop up to half its size is
/// whole in one of them.
const Part = struct {
    arena: std.heap.ArenaAllocator,
    drops: [2][]const spill.Drop = .{ &.{}, &.{} },
};

const Searching = struct {
    pixels: []const f16,
    w: usize,
    cell: usize,
    /// Parts side by side.
    columns: usize,
    progress: *Progress,
    out: []Part,
    const side = 256;

    /// How many parts it takes along so many pixels.
    fn across(cell: usize, length_: usize) usize {
        return @max(2, std.math.divCeil(usize, length_, side * cell / 2) catch unreachable) - 1;
    }

    fn run(c: Searching, from: usize, to: usize) void {
        for (c.out[from..to], from..) |*part, i| {
            if (!c.progress.next()) return;
            var work: std.heap.ArenaAllocator = .init(part.arena.child_allocator);
            defer work.deinit();
            const step = side * c.cell / 2;
            const x0 = i % c.columns * step;
            const y0 = i / c.columns * step;
            const area: heal.Area = .{ .x0 = x0, .y0 = y0, .x1 = @min(c.w, x0 + 2 * step), .y1 = @min(c.pixels.len / c.w, y0 + 2 * step) };
            for ([_]f32{ 1, -1 }, &part.drops) |sign, *o| {
                _ = work.reset(.retain_capacity);
                // Without memory for it, it counts as nothing found.
                const found = spill.search(work.allocator(), c.pixels, c.w, area, c.cell, sign) catch continue;
                o.* = keep(part.arena.allocator(), found) catch &.{};
            }
        }
    }
    fn keep(arena: std.mem.Allocator, found: []const spill.Drop) ![]const spill.Drop {
        const list = try arena.dupe(spill.Drop, found);
        for (list) |*d| d.spot.points.xy = try arena.dupe([2]i32, d.spot.points.xy);
        return list;
    }
};

/// How much neighbours differ, compared with where there is nothing but grain.
const Calm = struct {
    in: Plane,
    grain: f32,
    const cell = 4;
    /// The film at least this far around a drop, in cells.
    const near = 10;
    /// And in a wider area, where there may be more in a few places.
    const wide = 70;
    /// How much more that is for grain alone: a tenth of it is this many times its median.
    const tail = 2.44;

    fn init(work: std.mem.Allocator, pixels: []const f16, w: usize) !Calm {
        var c: Calm = .{ .in = try .init(work, w / cell, pixels.len / w / cell), .grain = 1 };
        parallel.rows(c.in.h, residue.Shrink{ .pixels = pixels, .w = w, .cell = cell, .out = c.in }, residue.Shrink.run);
        var all: std.ArrayList(f32) = .empty;
        var y: usize = near;
        while (y + near < c.in.h) : (y += 2 * near) {
            var x: usize = near;
            while (x + near < c.in.w) : (x += 2 * near) if (c.rough(x, y, near, 0.5)) |v| try all.append(work, v);
        }
        if (all.items.len == 0) return c;
        std.mem.sortUnstable(f32, all.items, {}, std.sort.asc(f32));
        c.grain = @max(1e-4, all.items[all.items.len / 10]);
        return c;
    }
    fn rough(c: Calm, x: usize, y: usize, reach: usize, share: f32) ?f32 {
        var some: [1024]f32 = undefined;
        var n: usize = 0;
        const x0 = @max(3, x -| reach);
        const x1 = @min(c.in.w -| 3, x + reach);
        const y0 = y -| reach;
        const y1 = @min(c.in.h, y + reach);
        if (x1 <= x0 or y1 <= y0) return null;
        const every = (x1 - x0) * (y1 - y0) / some.len + 1;
        var i: usize = 0;
        while (i < (x1 - x0) * (y1 - y0)) : (i += every) {
            const at = c.in.data[(y0 + i / (x1 - x0)) * c.in.w + x0 + i % (x1 - x0) - 3 ..][0..7];
            some[n] = @abs(at[3] - (at[0] + at[6]) / 2);
            n += 1;
        }
        if (share == 0.5) return median(some[0..n]);
        std.mem.sortUnstable(f32, some[0..n], {}, std.sort.asc(f32));
        return some[@intFromFloat(share * @as(f32, @floatFromInt(n - 1)))];
    }
    /// How many times more than grain there is around a drop.
    fn roughAt(c: Calm, s: heal.Spot) f32 {
        const m = middle(s);
        const x: usize = @intFromFloat(std.math.clamp(m.x / cell, 0, @as(f32, @floatFromInt(c.in.w))));
        const y: usize = @intFromFloat(std.math.clamp(m.y / cell, 0, @as(f32, @floatFromInt(c.in.h))));
        const v = c.rough(x, y, @max(near, @as(usize, @intFromFloat(1.3 * s.radius / cell))), 0.5) orelse return 100;
        const around = c.rough(x, y, @max(wide, @as(usize, @intFromFloat(2 * s.radius / cell))), 0.9) orelse return 100;
        return @max(v, around / tail) / c.grain;
    }
};

/// One that may be a drop. Those that aren't tiny are looked at once more as if they were
/// painted over one at a time, which finds the outline better.
const Try = struct {
    drop: spill.Drop,
    score: f32,
};

const Trying = struct {
    gpa: std.mem.Allocator,
    pixels: []const f16,
    w: usize,
    calm: Calm,
    list: []Try,
    progress: *Progress,

    fn run(c: Trying, from: usize, to: usize) void {
        for (c.list[from..to]) |*t| {
            if (!c.progress.next()) return;
            const calm = @min(1, most_rough / @max(1e-3, c.calm.roughAt(t.drop.spot)));
            t.score *= calm * calm;
            if (calm < 0.6 or t.drop.spot.radius < 20) continue;
            // Without memory for it, it counts as nothing found.
            const j = spill.judge(c.gpa, c.pixels, c.w, t.drop.spot) catch null orelse continue;
            if (j.step * t.drop.step <= 0 or @abs(j.step) > deepest_drop) continue;
            t.score = @max(t.score, @min(12, guided_scale * j.clear) * calm * calm);
        }
    }
};

/// Clouds have thinner places among denser ones, where a chemical left only one kind. So
/// each counts by how many more of its kind there are around it.
const Siding = struct {
    list: []const Try,
    out: []f32,
    /// Pixels around a drop that count.
    const near = 500;

    fn run(c: Siding, from: usize, to: usize) void {
        for (c.list[from..to], c.out[from..to]) |t, *o| o.* = share(c.list, middle(t.drop.spot), t.drop.step, 0);
    }
    /// For one with a given score that isn't in the list.
    fn share(list: []const Try, at: Vec, step: f32, score: f32) f32 {
        var same: f32 = @min(score, 6);
        var other: f32 = 0;
        for (list) |q| {
            if (q.score < dust.least_score) continue;
            const d = masks.sub(middle(q.drop.spot), at);
            if (@abs(d.x) > 2 * near or @abs(d.y) > 2 * near) continue;
            const v = @min(q.score, 6) * @exp(-masks.dot(d, d) / (2 * near * near));
            if (q.drop.step * step > 0) same += v else other += v;
        }
        return std.math.clamp(1.25 * (same - other) / @max(1e-3, same), 0, 1);
    }
};

/// Thin cloud and haze are as faint as the faintest drops, with outlines as sharp, but
/// where something splashed there are deeper drops among those. So a faint one counts by
/// how much there is of deeper ones around it. `list` is what tells.
fn company(list: []const Try, at: Vec, step: f32) f32 {
    const enough = 6;
    var sum: f32 = enough * deep(step);
    for (list) |q| {
        if (sum >= enough) return 1;
        if (q.drop.step <= 0 or q.score < dust.least_score) continue;
        const d = masks.sub(middle(q.drop.spot), at);
        sum += @min(q.score, 6) * deep(q.drop.step) * @exp(-masks.dot(d, d) / (2 * Siding.near * Siding.near));
    }
    return @min(1, sum / enough);
}
/// Whether a step is more than that of haze, from 0 to 1.
fn deep(step: f32) f32 {
    return std.math.clamp((step - 0.06) / 0.03, 0, 1);
}

/// All that may be drops, thinner or denser, going by their outlines alone.
fn candidates(gpa: std.mem.Allocator, work: std.mem.Allocator, pixels: []const f16, w: usize, with: []const usize, progress: *Progress, end: u32) ![]Try {
    const h = pixels.len / w;
    var count: usize = 0;
    for (with) |cell| count += Searching.across(cell, w) * Searching.across(cell, h);
    try progress.stage(end, count);
    var tried: std.ArrayList(Try) = .empty;
    var seen: std.AutoHashMapUnmanaged([4]i32, void) = .empty;
    for (with) |cell| {
        const across = Searching.across(cell, w);
        const parts = try work.alloc(Part, across * Searching.across(cell, h));
        for (parts) |*p| p.* = .{ .arena = .init(gpa) };
        defer for (parts) |p| p.arena.deinit();
        parallel.balanced(parts.len, Searching{ .progress = progress, .pixels = pixels, .w = w, .cell = cell, .columns = across, .out = parts }, Searching.run);
        for (parts) |p| for (p.drops) |found| for (found) |d| {
            if (@abs(d.step) > deepest_drop) continue;
            const by_outline = drop_scale * @min(12, @abs(d.step) / @max(1e-3, d.spread)) * d.shown * d.shown * std.math.pow(f32, d.count / 20, 0.15);
            // Parts overlap, so most are found several times.
            const at = d.spot.points.xy[0];
            if ((try seen.getOrPut(work, .{ at[0], at[1], @intFromFloat(d.spot.radius), @intFromBool(d.step > 0) })).found_existing) continue;
            var kept = d;
            kept.spot.points.xy = try work.dupe([2]i32, d.spot.points.xy);
            try tried.append(work, .{ .drop = kept, .score = by_outline });
        };
    }
    return tried.items;
}

fn drops(gpa: std.mem.Allocator, work: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, calm: Calm, nearby: []const Try, progress: *Progress, out: *std.ArrayList(Speck)) !void {
    var list: std.ArrayList(Speck) = .empty;
    const tried = try candidates(gpa, work, pixels, w, &cells, progress, after.candidates);
    try progress.stage(after.drops, tried.len);
    parallel.balanced(tried.len, Trying{ .progress = progress, .gpa = gpa, .pixels = pixels, .w = w, .calm = calm, .list = tried }, Trying.run);
    const alone = try work.alloc(f32, tried.len);
    parallel.balanced(alone.len, Siding{ .list = tried, .out = alone }, Siding.run);
    for (tried, alone) |*t, share| {
        if (t.score >= dust.least_score) t.score *= share * company(nearby, middle(t.drop.spot), t.drop.step);
    }
    for (tried) |t| {
        if (t.drop.step <= 0 or t.score < dust.least_score) continue;
        try add(work, &list, t.drop.spot, t.score, t.drop.step);
    }
    std.mem.sortUnstable(Speck, list.items, {}, better);
    const first = out.items.len;
    next: for (list.items) |s| {
        if (out.items.len - first == most) break;
        const q = s.spots[0];
        const at = middle(q);
        // The same one, found in another part or with other cells.
        for (out.items[first..]) |o| {
            const p = o.spots[0];
            if (masks.length(masks.sub(middle(p), at)) < 0.7 * @max(p.radius, q.radius) and @max(p.radius, q.radius) < 2 * @min(p.radius, q.radius)) continue :next;
        }
        try add(arena, out, q, s.score, s.depth);
    }
    // The large ones first, as small ones on them are clearer without.
    std.mem.sortUnstable(Speck, out.items[first..], {}, larger);
}

fn middle(s: heal.Spot) Vec {
    return masks.vec(s.points.xy[s.points.xy.len / 2]);
}

// ---- edges

/// Sides of the cells for sharper and for softer edges.
const coarse = [_]usize{ 8, 20 };
/// Pixels from end to end of an edge, at least.
const shortest = 150;

/// How much one side is lighter than the other, all along a narrow part of the film, for
/// the direction where that is most.
const Steps = struct {
    in: Plane,
    out: residue.Ridges,
    /// The step has to show in all of these along it.
    const segments = 5;
    const each = 7;
    const margin = segments * each / 2 + 8;
    const lanes = 8;
    const V = @Vector(lanes, f32);

    fn run(c: Steps, from: usize, to: usize) void {
        const w = c.in.w;
        const row: isize = @intCast(w);
        for (0..residue.turns) |t| {
            const d = residue.direction(t);
            const off = struct {
                fn of(dir: [2]f32, stride: isize, l: f32, k: f32) isize {
                    return @as(isize, @intFromFloat(@round(l * dir[1] + k * dir[0]))) * stride + @as(isize, @intFromFloat(@round(l * dir[0] - k * dir[1])));
                }
            }.of;
            var at: [segments][4][each * 3]isize = undefined;
            for (&at, 0..) |*seg, s| for (seg, [_]f32{ -5, -2, 2, 5 }) |*side, k0| for (side, 0..) |*o, i| {
                const l = @as(f32, @floatFromInt(s * each + i / 3)) - segments * each / 2;
                o.* = off(d, row, l, k0 + @as(f32, @floatFromInt(i % 3)) - 1);
            };
            for (@max(from, margin)..@max(@max(from, margin), @min(to, c.in.h -| margin))) |y| {
                var x: usize = margin;
                while (x + margin + lanes <= w) : (x += lanes) {
                    var low: V = @splat(std.math.inf(f32));
                    var high: V = @splat(-std.math.inf(f32));
                    var sum: V = @splat(0);
                    for (at) |seg| {
                        var m: [4]V = @splat(@splat(0));
                        for (&m, seg) |*o, side| for (side) |a| {
                            o.* += c.in.data[@as(usize, @intCast(@as(isize, @intCast(y * w + x)) + a))..][0..lanes].*;
                        };
                        // Less the slope there is on both sides.
                        const v = ((m[2] - m[1]) - ((m[3] - m[2]) + (m[1] - m[0])) * @as(V, @splat(4.0 / 6.0))) / @as(V, @splat(3 * each));
                        low = @min(low, v);
                        high = @max(high, v);
                        sum += v / @as(V, @splat(segments));
                    }
                    // The same way in all of them, or nearly.
                    const s: V = @splat(0.5);
                    const v: [lanes]f32 = @max(@min(sum, low + s * sum), @min(-sum, -high - s * sum));
                    for (v, x..) |one, i| if (one > c.out.best.data[y * w + i]) {
                        c.out.best.data[y * w + i] = one;
                        c.out.turn[y * w + i] = @intCast(t);
                    };
                }
            }
        }
    }
};
const Judging = struct {
    gpa: std.mem.Allocator,
    pixels: []const f16,
    w: usize,
    list: []const heal.Spot,
    out: []?edging.Judged,
    progress: *Progress,

    fn run(c: Judging, from: usize, to: usize) void {
        // Without memory for it, it counts as nothing found.
        for (c.list[from..to], c.out[from..to]) |s, *o| {
            if (!c.progress.next()) return;
            o.* = edging.judge(c.gpa, c.pixels, c.w, s) catch null;
        }
    }
};

fn cellAt(p: [2]usize) Vec {
    return .{ .x = @floatFromInt(p[0]), .y = @floatFromInt(p[1]) };
}

fn edges(gpa: std.mem.Allocator, work: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, progress: *Progress, out: *std.ArrayList(Speck)) !void {
    const h = pixels.len / w;
    var tried: std.ArrayList(heal.Spot) = .empty;
    for (coarse, after.steps) |cell, end| {
        if (w / cell < 2 * Steps.margin + Steps.lanes or h / cell < 2 * Steps.margin) continue;
        try progress.stage(end, 1);
        const plane = try Plane.init(work, w / cell, h / cell);
        parallel.rows(plane.h, residue.Shrink{ .pixels = pixels, .w = w, .cell = cell, .out = plane }, residue.Shrink.run);
        const r: residue.Ridges = .{
            .in = plane,
            .best = try .init(work, plane.w, plane.h),
            .turn = try work.alloc(u8, plane.w * plane.h),
            .usual = try .init(work, plane.w / residue.tile + 1, plane.h / residue.tile + 1),
        };
        @memset(r.turn, 0);
        parallel.balanced(plane.h, Steps{ .in = plane, .out = r }, Steps.run);
        parallel.rows(r.usual.h, residue.Usual{ .in = r.best, .out = r.usual }, residue.Usual.run);
        for (0..plane.h) |y| for (0..plane.w) |x| {
            r.best.data[y * plane.w + x] /= residue.Usual.at(r.usual, x, y);
        };
        for (try residue.chains(work, &r)) |path| {
            if (path.len < 3 or masks.length(masks.sub(cellAt(path[0]), cellAt(path[path.len - 1]))) * @as(f32, @floatFromInt(cell)) < shortest) continue;
            const xy = try work.alloc([2]i32, path.len);
            for (xy, path) |*o, q| o.* = .{ @intCast(q[0] * cell + cell / 2), @intCast(q[1] * cell + cell / 2) };
            try tried.append(work, .{ .kind = .edge, .radius = @floatFromInt(8 * cell), .points = .{ .xy = xy } });
        }
    }
    const judged = try work.alloc(?edging.Judged, tried.items.len);
    @memset(judged, null);
    try progress.stage(after.edges, tried.items.len);
    parallel.balanced(judged.len, Judging{ .progress = progress, .gpa = gpa, .pixels = pixels, .w = w, .list = tried.items, .out = judged }, Judging.run);
    var list: std.ArrayList(Speck) = .empty;
    for (tried.items, judged) |s, judgement| {
        const j = judgement orelse continue;
        if (!j.sharp) continue;
        const shallow = @min(1, deepest_edge / @abs(j.step));
        // A longer one is less likely to be chance.
        const long = std.math.pow(f32, @as(f32, @floatFromInt(s.points.xy.len)) * s.radius / 640, 0.25);
        const score = edge_scale * @min(6, j.clear) * j.shown * j.shown * shallow * shallow * long;
        if (score >= dust.least_score) try add(work, &list, s, score, j.step);
    }
    std.mem.sortUnstable(Speck, list.items, {}, better);
    const first = out.items.len;
    next: for (list.items) |s| {
        const xy = s.spots[0].points.xy;
        // The same one, with other cells.
        for (out.items[first..]) |o| {
            var on: usize = 0;
            for (xy) |p| on += @intFromBool(o.spots[0].distance(masks.vec(p), false) < @max(o.spots[0].radius, s.spots[0].radius));
            if (2 * on > xy.len) continue :next;
        }
        try add(arena, out, s.spots[0], s.score, s.depth);
    }
}

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 1800;
    const h = 1400;
    const round = [_][3]f32{ .{ 400, 300, 60 }, .{ 900, 250, 25 }, .{ 1350, 420, 40 }, .{ 500, 650, 90 } };

    /// Haze with grain; foliage at the bottom, and drops and a wave across it if `spilled`.
    fn make(gpa: std.mem.Allocator, spilled: bool) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(5);
        for (pixels, 0..) |*p, i| {
            const x: f32 = @floatFromInt(i % w);
            const y: f32 = @floatFromInt(i / w);
            var v = -3 + 0.0002 * y + 0.05 * @sin(x / 400);
            if (y > 1100) v += 0.5 * @sin(x / 7) * @sin(y / 9) + 0.4 * @sin((x + y) / 13);
            if (spilled) {
                for (round) |d| if (std.math.hypot(x - d[0], y - d[1]) < d[2]) {
                    v += 0.12;
                };
                if (y > wave(x) and y < 1100) v += 0.1;
            }
            p.* = @floatCast(@exp2(v + 0.05 * random.random().floatNorm(f32)));
        }
        return pixels;
    }
    fn wave(x: f32) f32 {
        return 880 + 40 * @sin(x / 350);
    }
};

test "drops and the edge of a wave are found, and foliage isn't" {
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const pixels = try TestFilm.make(gpa, true);
    defer gpa.free(pixels);
    var progress: Progress = .{};
    const found = try find(gpa, arena, pixels, TestFilm.w, &progress);
    for (TestFilm.round) |d| {
        const hit = for (found) |s| {
            const q = s.spots[0];
            if (q.kind == .spill and s.score >= surely and masks.length(masks.sub(middle(q), .{ .x = d[0], .y = d[1] })) < 0.4 * d[2] and q.radius > d[2] and q.radius < 2 * d[2] + 50) break true;
        } else false;
        try std.testing.expect(hit);
    }
    // Until it is repaired.
    const film = try TestFilm.make(gpa, true);
    defer gpa.free(film);
    const large: heal.Spot = .{ .kind = .spill, .radius = 130, .points = .{ .xy = &.{.{ 500, 650 }} } };
    try std.testing.expect(shows(gpa, film, TestFilm.w, large));
    (try heal.apply(gpa, film, TestFilm.w, large)).deinit(gpa);
    try std.testing.expect(!shows(gpa, film, TestFilm.w, large));
    // Most of the length of the wave.
    var along: usize = 0;
    for (0..18) |i| {
        const x: f32 = @floatFromInt(i * 100 + 50);
        for (found) |s| if (s.spots[0].kind == .edge and s.score >= surely and s.spots[0].distance(.{ .x = x, .y = TestFilm.wave(x) }, false) < 64) {
            along += 1;
            break;
        };
    }
    try std.testing.expect(along >= 12);
    var astray: usize = 0;
    for (found) |s| astray += @intFromBool(s.score >= surely and middle(s.spots[0]).y > 1150);
    try std.testing.expect(astray == 0);
}

test "hardly anything is found on clean film" {
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const pixels = try TestFilm.make(gpa, false);
    defer gpa.free(pixels);
    var wrong: usize = 0;
    var progress: Progress = .{};
    for (try find(gpa, arena_state.allocator(), pixels, TestFilm.w, &progress)) |s| wrong += @intFromBool(s.score >= surely);
    try std.testing.expect(wrong <= 2);
    // Too small to look at.
    var again: Progress = .{};
    try std.testing.expectEqual(0, (try find(gpa, arena_state.allocator(), pixels[0 .. 40 * 30], 40, &again)).len);
}

test "a large splash across the edge of a cloud is found in one piece" {
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const w = 1800;
    const h = 1500;
    const pixels = try gpa.alloc(f16, w * h);
    defer gpa.free(pixels);
    var random: std.Random.DefaultPrng = .init(9);
    const a: Vec = .{ .x = 800, .y = 450 };
    const b: Vec = .{ .x = 1000, .y = 1000 };
    const splash: heal.Spot = .{ .radius = 120, .points = .{ .xy = &.{ .{ 800, 450 }, .{ 1000, 1000 } } } };
    for (pixels, 0..) |*p, i| {
        const at: Vec = .{ .x = @floatFromInt(i % w), .y = @floatFromInt(i / w) };
        // The cloud has more contrast than the splash.
        const cloud = -0.35 * (0.5 + 0.5 * std.math.tanh((at.y - 700 - 0.2 * at.x + 40 * @sin(at.x / 90)) / 25));
        const spilled: f32 = if (splash.distance(at, false) < 120) 0.1 else 0;
        p.* = @floatCast(@exp2(-3 + cloud + spilled + 0.05 * random.random().floatNorm(f32)));
    }
    var progress: Progress = .{};
    const hit = for (try find(gpa, arena_state.allocator(), pixels, w, &progress)) |s| {
        const q = s.spots[0];
        if (q.kind == .spill and s.score >= surely and q.distance(a, false) < q.radius and q.distance(b, false) < q.radius) break true;
    } else false;
    try std.testing.expect(hit);
}

test "a search can be stopped, and says how far it has got" {
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const pixels = try TestFilm.make(gpa, true);
    defer gpa.free(pixels);
    const Watch = struct {
        fn run(p: *Progress, seen: *f32) void {
            while (p.share() < 0.1) std.Thread.yield() catch {};
            p.stop();
            seen.* = p.share();
        }
    };
    var progress: Progress = .{};
    var seen: f32 = 0;
    const thread = try std.Thread.spawn(.{}, Watch.run, .{ &progress, &seen });
    const found = find(gpa, arena_state.allocator(), pixels, TestFilm.w, &progress);
    thread.join();
    try std.testing.expectError(error.Stopped, found);
    try std.testing.expect(seen >= 0.1 and seen < 1);
}

test "a run is followed from end to end, though its width changes" {
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const w = 1800;
    const h = 1400;
    const pixels = try gpa.alloc(f16, w * h);
    defer gpa.free(pixels);
    var random: std.Random.DefaultPrng = .init(11);
    for (pixels, 0..) |*p, i| {
        const x: f32 = @floatFromInt(i % w);
        const y: f32 = @floatFromInt(i / w);
        // Everything ran down, and a little to the left.
        const along = x + 0.2 * y;
        var v: f32 = -3 + 0.0001 * y;
        for (0..14) |k| {
            const at: [2]f32 = .{ 200 + 230 * @as(f32, @floatFromInt(k % 7)), if (k < 7) 200 else 1200 };
            if (std.math.hypot((along - at[0] - 0.2 * at[1]) / 18, (y - at[1]) / 90) < 1) v += 0.12;
        }
        if (y > 450 and y < 950 and @abs(along - 1000) < 34 + 12 * @sin(y / 60)) v += 0.08;
        p.* = @floatCast(@exp2(v + 0.05 * random.random().floatNorm(f32)));
    }
    var progress: Progress = .{};
    const hit = for (try find(gpa, arena_state.allocator(), pixels, w, &progress)) |s| {
        const q = s.spots[0];
        const top: Vec = .{ .x = 1000 - 0.2 * 490, .y = 490 };
        const bottom: Vec = .{ .x = 1000 - 0.2 * 910, .y = 910 };
        if (s.score >= surely and q.radius < 120 and q.distance(top, false) < q.radius and q.distance(bottom, false) < q.radius) break true;
    } else false;
    try std.testing.expect(hit);
}

test "faint drops only count near deeper ones" {
    const gpa = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const w = 1200;
    const h = 1000;
    const pixels = try gpa.alloc(f16, w * h);
    defer gpa.free(pixels);
    for ([_]bool{ false, true }) |splashed| {
        var random: std.Random.DefaultPrng = .init(3);
        for (pixels, 0..) |*p, i| {
            const x: f32 = @floatFromInt(i % w);
            const y: f32 = @floatFromInt(i / w);
            var v: f32 = -3;
            if (std.math.hypot(x - 600, y - 500) < 50) v += 0.05;
            if (splashed) for ([_][2]f32{ .{ 400, 350 }, .{ 800, 350 }, .{ 400, 650 }, .{ 800, 650 } }) |d| {
                if (std.math.hypot(x - d[0], y - d[1]) < 40) v += 0.14;
            };
            p.* = @floatCast(@exp2(v + 0.05 * random.random().floatNorm(f32)));
        }
        var progress: Progress = .{};
        const hit = for (try find(gpa, arena_state.allocator(), pixels, w, &progress)) |s| {
            const m = middle(s.spots[0]);
            if (s.score >= surely and std.math.hypot(m.x - 600, m.y - 500) < 40) break true;
        } else false;
        try std.testing.expectEqual(splashed, hit);
    }
}
