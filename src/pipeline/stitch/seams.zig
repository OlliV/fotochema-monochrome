//! Which picture each place is taken from. Where several show the same place, only one of them
//! is used, as averages would show whatever moved twice. The seams between them go where they
//! differ least, which leaves a cloud or a branch that moved whole in one of them.
//!
//! The lens lights only a circle, and the back may see its edge or that of the bellows. So where
//! a picture is much darker than another of the same place, it is left out.
const std = @import("std");
const layout = @import("layout.zig");
const match = @import("match.zig");
const Box = layout.Box;
const Grid = layout.Grid;
const Pose = @import("solve.zig").Pose;
const Allocator = std.mem.Allocator;

/// A place that no picture shows.
pub const nowhere = std.math.maxInt(u16);

/// A picture in the cells of the grid, those of `box`.
pub const View = struct {
    box: Box,
    /// Red, green and blue as light, with the exposure evened out; the same in monochrome.
    light: [][3]f32,
    /// Pixels to the nearest edge of the picture; below 0 if the middle of the cell isn't in it.
    depth: []f32,
    /// How many stops darker it is than the lightest picture of the same place.
    darker: []f32,

    pub fn deinit(v: View, gpa: Allocator) void {
        gpa.free(v.light);
        gpa.free(v.depth);
        gpa.free(v.darker);
    }

    pub fn index(v: *const View, x: usize, y: usize) ?usize {
        const b = v.box;
        if (x < b.x0 or x >= b.x1 or y < b.y0 or y >= b.y1) return null;
        return (y - b.y0) * b.width() + x - b.x0;
    }

    fn has(v: *const View, x: usize, y: usize) ?usize {
        const i = v.index(x, y) orelse return null;
        return if (v.depth[i] >= layout.rim) i else null;
    }
};

/// The light of a picture, averaged over cells of its own.
pub const Small = struct {
    light: [][3]f32,
    w: usize,
    h: usize,

    pub fn deinit(s: Small, gpa: Allocator) void {
        gpa.free(s.light);
    }

    fn at(s: *const Small, x: f64, y: f64) [3]f32 {
        const px = std.math.clamp(x / layout.cell - 0.5, 0, @as(f64, @floatFromInt(s.w - 1)));
        const py = std.math.clamp(y / layout.cell - 0.5, 0, @as(f64, @floatFromInt(s.h - 1)));
        const x0: usize = @intFromFloat(px);
        const y0: usize = @intFromFloat(py);
        const x1 = @min(s.w - 1, x0 + 1);
        const y1 = @min(s.h - 1, y0 + 1);
        const fx: f32 = @floatCast(px - @floor(px));
        const fy: f32 = @floatCast(py - @floor(py));
        var out: [3]f32 = undefined;
        for (&out, s.light[y0 * s.w + x0], s.light[y0 * s.w + x1], s.light[y1 * s.w + x0], s.light[y1 * s.w + x1]) |*o, a, b, c, d| {
            o.* = std.math.lerp(std.math.lerp(a, b, fx), std.math.lerp(c, d, fx), fy);
        }
        return out;
    }
};

pub fn view(gpa: Allocator, g: Grid, small: *const Small, pose: anytype, size: [2]f64) !View {
    const box: Box = .of(g, pose, size);
    const n = box.width() * box.height();
    const light = try gpa.alloc([3]f32, n);
    errdefer gpa.free(light);
    const depth = try gpa.alloc(f32, n);
    errdefer gpa.free(depth);
    const darker = try gpa.alloc(f32, n);
    @memset(darker, 0);
    for (0..box.height()) |y| for (0..box.width()) |x| {
        const at = pose.from(g.middle(box.x0 + x, box.y0 + y));
        const i = y * box.width() + x;
        depth[i] = @floatCast(layout.depth(at, size));
        light[i] = small.at(at[0] + size[0] / 2, at[1] + size[1] / 2);
    };
    return .{ .box = box, .light = light, .depth = depth, .darker = darker };
}

fn grey(v: [3]f32) f32 {
    return (v[0] + 2 * v[1] + v[2]) / 4;
}

/// How much lighter the first of two pictures is where both show the same, in stops, and in how
/// many cells. Goes by the median, as some things moved and corners may be dark.
pub fn lighter(gpa: Allocator, a: *const View, b: *const View, full: f32) !?struct { stops: f64, cells: usize } {
    var all: std.ArrayList(f32) = .empty;
    defer all.deinit(gpa);
    for (a.box.y0..a.box.y1) |y| for (a.box.x0..a.box.x1) |x| {
        const i = a.has(x, y) orelse continue;
        const k = b.has(x, y) orelse continue;
        const p = a.light[i];
        const q = b.light[k];
        // Neither nearly black nor nearly full.
        if (@min(grey(p), grey(q)) < 0.0005 or @max(p[0], p[1], p[2], q[0], q[1], q[2]) > full) continue;
        try all.append(gpa, @log2(grey(p) / grey(q)));
    };
    if (all.items.len < 20) return null;
    std.mem.sort(f32, all.items, {}, std.sort.asc(f32));
    return .{ .stops = all.items[all.items.len / 2], .cells = all.items.len };
}

/// Fills in `darker`, once the exposures are evened out.
pub fn compare(gpa: Allocator, g: Grid, views: []View) !void {
    const most = try gpa.alloc(f32, g.w * g.h);
    defer gpa.free(most);
    @memset(most, 0);
    for (views) |*v| {
        for (v.darker, v.light) |*o, l| o.* = grey(l);
        try match.blur(gpa, v.darker, v.box.width(), v.box.height(), 4);
        for (v.darker, v.depth, 0..) |d, in, i| if (in >= layout.rim) {
            const o = &most[(v.box.y0 + i / v.box.width()) * g.w + v.box.x0 + i % v.box.width()];
            o.* = @max(o.*, d);
        };
    }
    for (views) |*v| for (v.darker, 0..) |*d, i| {
        const m = most[(v.box.y0 + i / v.box.width()) * g.w + v.box.x0 + i % v.box.width()];
        // With a floor, as noise says nothing.
        d.* = @max(0, @log2((m + 0.0005) / (d.* + 0.0005)));
    };
}

/// Darker than this by so many stops and it is a shadow in the camera. Clouds that moved rarely are.
pub const shaded: f32 = 1;

/// Cells across one of those that the seams are found in at first. All at once, in cells as
/// small as the others, would take minutes.
const coarse = 4;
/// How far from there they may still go, in the small ones.
const band = 6;

/// The picture for each cell, or `nowhere`.
pub fn find(gpa: Allocator, g: Grid, views: []const View, out: []u16) !void {
    // Differences count as the eye sees them, compared with what is light in the picture.
    var greys: std.ArrayList(f32) = .empty;
    defer greys.deinit(gpa);
    for (views) |v| {
        var i: usize = 0;
        while (i < v.light.len) : (i += 37) if (v.depth[i] >= layout.rim) try greys.append(gpa, grey(v.light[i]));
    }
    if (greys.items.len == 0) return error.Empty;
    std.mem.sort(f32, greys.items, {}, std.sort.asc(f32));
    const white = @max(1e-4, greys.items[greys.items.len * 95 / 100]);

    const rough_g: Grid = .{ .x = g.x, .y = g.y, .w = (g.w - 1) / coarse + 1, .h = (g.h - 1) / coarse + 1 };
    const rough_views = try gpa.alloc(View, views.len);
    defer gpa.free(rough_views);
    var made: usize = 0;
    defer for (rough_views[0..made]) |v| v.deinit(gpa);
    for (rough_views, views) |*o, *v| {
        o.* = try coarser(gpa, v);
        made += 1;
    }
    const rough_out = try gpa.alloc(u16, rough_g.w * rough_g.h);
    defer gpa.free(rough_out);
    const free = try gpa.alloc(bool, out.len);
    defer gpa.free(free);
    @memset(free, true);
    const first: Seams = .{ .g = rough_g, .views = rough_views, .out = rough_out, .white = white, .free = free[0..rough_out.len], .scale = coarse };
    first.begin();
    try first.improve(gpa, 5);

    const s: Seams = .{ .g = g, .views = views, .out = out, .white = white, .free = free, .scale = 1 };
    s.begin();
    for (out, 0..) |*o, i| {
        const k = rough_out[i / g.w / coarse * rough_g.w + i % g.w / coarse];
        if (k != nowhere and views[k].has(i % g.w, i / g.w) != null) o.* = k;
    }
    @memset(free, false);
    for (0..g.h) |y| for (0..g.w) |x| {
        const k = out[y * g.w + x];
        if ((x + 1 == g.w or out[y * g.w + x + 1] == k) and (y + 1 == g.h or out[(y + 1) * g.w + x] == k)) continue;
        for (y -| band..@min(g.h, y + band + 2)) |ny| @memset(free[ny * g.w ..][x -| band..@min(g.w, x + band + 2)], true);
    };
    try s.improve(gpa, 3);
}

fn coarser(gpa: Allocator, v: *const View) !View {
    const box: Box = .{ .x0 = v.box.x0 / coarse, .y0 = v.box.y0 / coarse, .x1 = (v.box.x1 - 1) / coarse + 1, .y1 = (v.box.y1 - 1) / coarse + 1 };
    const n = box.width() * box.height();
    const light = try gpa.alloc([3]f32, n);
    errdefer gpa.free(light);
    const depth = try gpa.alloc(f32, n);
    errdefer gpa.free(depth);
    const darker = try gpa.alloc(f32, n);
    for (light, depth, darker, 0..) |*l, *d, *k, i| {
        const x0 = (box.x0 + i % box.width()) * coarse;
        const y0 = (box.y0 + i / box.width()) * coarse;
        l.* = @splat(0);
        d.* = std.math.inf(f32);
        k.* = 0;
        // All of it has to be there, and the worst of it counts.
        for (y0..y0 + coarse) |y| for (x0..x0 + coarse) |x| {
            const at = v.index(x, y) orelse {
                d.* = -1;
                continue;
            };
            for (l, v.light[at]) |*o, a| o.* += a / (coarse * coarse);
            d.* = @min(d.*, v.depth[at]);
            k.* = @max(k.*, v.darker[at]);
        };
    }
    return .{ .box = box, .light = light, .depth = depth, .darker = darker };
}

/// One cell more around what is covered, as the nearest. What is cut out along the edge of that
/// would fade to black otherwise.
pub fn spread(gpa: Allocator, labels: []u16, w: usize) !void {
    const from = try gpa.dupe(u16, labels);
    defer gpa.free(from);
    const h = labels.len / w;
    for (labels, 0..) |*o, i| {
        if (o.* != nowhere) continue;
        const x = i % w;
        const y = i / w;
        search: for (y -| 1..@min(h, y + 2)) |ny| for (x -| 1..@min(w, x + 2)) |nx| {
            if (from[ny * w + nx] == nowhere) continue;
            o.* = from[ny * w + nx];
            break :search;
        };
    }
}

const Seams = struct {
    g: Grid,
    views: []const View,
    out: []u16,
    white: f32,
    /// The cells that may change.
    free: []const bool,
    /// Cells of the usual size across one. What a cell costs grows with its area, and what a
    /// seam costs with its length.
    scale: f32,

    /// What is best for each cell alone.
    fn begin(s: Seams) void {
        for (s.out, 0..) |*o, i| {
            o.* = nowhere;
            var best = std.math.inf(f32);
            for (s.views, 0..) |_, k| {
                // Much for the middle only here, where it is a start that isn't bad.
                const v = s.alone(i % s.g.w, i / s.g.w, @intCast(k), 1) orelse continue;
                if (v < best) {
                    best = v;
                    o.* = @intCast(k);
                }
            }
        }
    }

    fn improve(s: Seams, gpa: Allocator, rounds: usize) !void {
        var biggest: usize = 0;
        for (s.views) |v| biggest = @max(biggest, v.light.len);
        var cut: Cut = try .init(gpa, biggest);
        defer cut.deinit(gpa);
        for (0..rounds) |_| {
            var changed = false;
            for (s.views, 0..) |_, k| changed = s.expand(&cut, @intCast(k)) or changed;
            if (!changed) break;
        }
    }

    /// What it costs to use picture `k` for a cell. None if it doesn't show it.
    fn alone(s: Seams, x: usize, y: usize, k: u16, for_middle: f32) ?f32 {
        const v = &s.views[k];
        const i = v.has(x, y) orelse return null;
        // A little, where nothing else speaks for one of them.
        var cost = for_middle * 0.3 / (1 + v.depth[i] / (4 * layout.cell));
        // There has to be room for the seam.
        if (v.depth[i] < layout.rim + 2 * layout.cell) cost += 0.6;
        cost += 0.8 * @max(0, v.darker[i] - shaded);
        return cost * s.scale;
    }

    /// How much two pictures differ in a cell.
    fn apart(s: Seams, x: usize, y: usize, a: u16, b: u16) f32 {
        if (a == b) return 0;
        if (a == nowhere or b == nowhere) return 0;
        const i = s.views[a].has(x, y) orelse return 0.7;
        const k = s.views[b].has(x, y) orelse return 0.7;
        var sum: f32 = 0;
        for (s.views[a].light[i], s.views[b].light[k]) |p, q| sum += @abs(@sqrt(@max(0, p) / s.white) - @sqrt(@max(0, q) / s.white));
        return sum / 3;
    }

    /// A seam between two cells that are side by side.
    fn seam(s: Seams, x: usize, y: usize, nx: usize, ny: usize, a: u16, b: u16) f32 {
        if (a == b or a == nowhere or b == nowhere) return 0;
        return 0.02 + s.apart(x, y, a, b) + s.apart(nx, ny, a, b);
    }

    /// Give picture `k` any cells that make it all cost less, as many at once as that takes
    /// (an alpha expansion, as in Boykov, Veksler and Zabih, "Fast approximate energy
    /// minimization via graph cuts", 2001). Returns whether any changed.
    fn expand(s: Seams, cut: *Cut, k: u16) bool {
        const b = s.views[k].box;
        const w = b.width();
        const h = b.height();
        cut.clear(w, h);
        for (0..h) |row| for (0..w) |column| {
            const x = b.x0 + column;
            const y = b.y0 + row;
            const i = row * w + column;
            const now = s.out[y * s.g.w + x];
            if (!s.takes(x, y, k)) continue;
            var keep = s.alone(x, y, now, small_wish).?;
            var change = s.alone(x, y, k, small_wish).?;
            const beside = [4]?[2]usize{ if (x > 0) .{ x - 1, y } else null, if (x + 1 < s.g.w) .{ x + 1, y } else null, if (y > 0) .{ x, y - 1 } else null, if (y + 1 < s.g.h) .{ x, y + 1 } else null };
            for (beside, 0..) |maybe, way| {
                const n = maybe orelse continue;
                const other = s.out[n[1] * s.g.w + n[0]];
                if (!s.takes(n[0], n[1], k)) {
                    keep += s.seam(x, y, n[0], n[1], now, other);
                    change += s.seam(x, y, n[0], n[1], k, other);
                    continue;
                }
                // Each two only once.
                if (way == 0 or way == 2) continue;
                const both_keep = s.seam(x, y, n[0], n[1], now, other);
                const first_keeps = s.seam(x, y, n[0], n[1], now, k);
                const second_keeps = s.seam(x, y, n[0], n[1], k, other);
                const q = if (way == 1) i + 1 else i + w;
                // On the side of the source they keep what they have.
                keep += both_keep;
                keep -= second_keeps;
                cut.add(q, second_keeps, 0);
                const between = @max(0, first_keeps + second_keeps - both_keep);
                cut.join(i, way, between);
            }
            cut.add(i, keep, change);
        };
        cut.run();
        var changed = false;
        for (0..h) |row| for (0..w) |column| {
            const o = &s.out[(b.y0 + row) * s.g.w + b.x0 + column];
            if (!s.takes(b.x0 + column, b.y0 + row, k) or cut.keeps(row * w + column)) continue;
            o.* = k;
            changed = true;
        };
        return changed;
    }
    const small_wish = 0.02;

    fn takes(s: Seams, x: usize, y: usize, k: u16) bool {
        const now = s.out[y * s.g.w + x];
        return s.free[y * s.g.w + x] and now != k and now != nowhere and s.views[k].has(x, y) != null;
    }
};

/// A minimum cut in a grid where each cell has four neighbours, found as Dinic did.
const Cut = struct {
    w: usize = 0,
    h: usize = 0,
    /// From the source, less what goes to the sink. Negative is to the sink.
    own: []f32,
    /// To the left, right, up and down.
    to: [][4]f32,
    depth: []i32,
    queue: []u32,
    next: []u8,
    path: []u8,

    const full = 1e-6;

    fn init(gpa: Allocator, n: usize) !Cut {
        const own = try gpa.alloc(f32, n);
        errdefer gpa.free(own);
        const to = try gpa.alloc([4]f32, n);
        errdefer gpa.free(to);
        const depth = try gpa.alloc(i32, n);
        errdefer gpa.free(depth);
        const queue = try gpa.alloc(u32, n);
        errdefer gpa.free(queue);
        const next = try gpa.alloc(u8, n);
        errdefer gpa.free(next);
        return .{ .own = own, .to = to, .depth = depth, .queue = queue, .next = next, .path = try gpa.alloc(u8, n) };
    }
    fn deinit(c: *Cut, gpa: Allocator) void {
        gpa.free(c.own);
        gpa.free(c.to);
        gpa.free(c.depth);
        gpa.free(c.queue);
        gpa.free(c.next);
        gpa.free(c.path);
    }

    fn clear(c: *Cut, w: usize, h: usize) void {
        c.w = w;
        c.h = h;
        @memset(c.own[0 .. w * h], 0);
        @memset(c.to[0 .. w * h], @splat(0));
    }

    /// What it costs to end up on the side of the source (`keep`), and on that of the sink. It
    /// is cut from the source if it changes, so that link holds what changing costs.
    fn add(c: *Cut, i: usize, keep: f32, change: f32) void {
        c.own[i] += change - keep;
    }

    /// Costs `v` if `i` keeps and its neighbour that way changes.
    fn join(c: *Cut, i: usize, way: usize, v: f32) void {
        c.to[i][way] += v;
    }

    fn beside(c: *const Cut, i: usize, way: usize) usize {
        return switch (way) {
            0 => i - 1,
            1 => i + 1,
            2 => i - c.w,
            else => i + c.w,
        };
    }

    fn run(c: *Cut) void {
        const n = c.w * c.h;
        while (true) {
            // How far each is from one that still has something from the source.
            @memset(c.depth[0..n], -1);
            var tail: usize = 0;
            for (c.own[0..n], 0..) |v, i| if (v > full) {
                c.depth[i] = 0;
                c.queue[tail] = @intCast(i);
                tail += 1;
            };
            const sources = tail;
            var head: usize = 0;
            var last: i32 = std.math.maxInt(i32);
            while (head < tail) : (head += 1) {
                const i = c.queue[head];
                if (c.depth[i] >= last) break;
                if (c.own[i] < -full) {
                    last = c.depth[i];
                    continue;
                }
                for (c.to[i], 0..) |v, way| if (v > full) {
                    const q = c.beside(i, way);
                    if (c.depth[q] >= 0) continue;
                    c.depth[q] = c.depth[i] + 1;
                    c.queue[tail] = @intCast(q);
                    tail += 1;
                };
            }
            if (last == std.math.maxInt(i32)) return;
            @memset(c.next[0..n], 0);
            for (c.queue[0..sources]) |from| while (c.own[from] > full) {
                if (!c.push(from)) break;
            };
        }
    }

    /// One path to the sink. False if there are no more from here.
    fn push(c: *Cut, from: usize) bool {
        var i = from;
        var len: usize = 0;
        while (c.own[i] >= -full or i == from) {
            while (c.next[i] < 4) : (c.next[i] += 1) {
                const way = c.next[i];
                if (c.to[i][way] <= full) continue;
                const q = c.beside(i, way);
                if (c.depth[q] != c.depth[i] + 1) continue;
                c.path[len] = way;
                len += 1;
                i = q;
                break;
            } else {
                if (len == 0) return false;
                len -= 1;
                i = c.beside(i, c.path[len] ^ 1);
                c.next[i] += 1;
            }
        }
        var most = @min(c.own[from], -c.own[i]);
        var j = from;
        for (c.path[0..len]) |way| {
            most = @min(most, c.to[j][way]);
            j = c.beside(j, way);
        }
        c.own[from] -= most;
        c.own[i] += most;
        j = from;
        for (c.path[0..len]) |way| {
            c.to[j][way] -= most;
            j = c.beside(j, way);
            c.to[j][way ^ 1] += most;
        }
        return true;
    }

    /// Whether it is on the side of the source, after `run`.
    fn keeps(c: *const Cut, i: usize) bool {
        return c.depth[i] >= 0;
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "the cut costs as little as any" {
    const gpa = testing.allocator;
    const w = 4;
    const h = 3;
    var cut: Cut = try .init(gpa, w * h);
    defer cut.deinit(gpa);
    var random: std.Random.DefaultPrng = .init(11);
    const r = random.random();
    for (0..50) |_| {
        cut.clear(w, h);
        var keep: [w * h]f32 = undefined;
        var change: [w * h]f32 = undefined;
        var right: [w * h]f32 = @splat(0);
        var below: [w * h]f32 = @splat(0);
        for (0..w * h) |i| {
            keep[i] = r.float(f32);
            change[i] = r.float(f32);
            cut.add(i, keep[i], change[i]);
            if (i % w + 1 < w) {
                right[i] = r.float(f32) * 0.5;
                cut.join(i, 1, right[i]);
            }
            if (i / w + 1 < h) {
                below[i] = r.float(f32) * 0.5;
                cut.join(i, 3, below[i]);
            }
        }
        cut.run();
        var least = std.math.inf(f32);
        var got: f32 = 0;
        for (0..1 << (w * h)) |sides| {
            var sum: f32 = 0;
            var same = true;
            for (0..w * h) |i| {
                const kept = sides >> @intCast(i) & 1 == 1;
                same = same and kept == cut.keeps(i);
                sum += if (kept) keep[i] else change[i];
                if (kept and right[i] > 0 and sides >> @intCast(i + 1) & 1 == 0) sum += right[i];
                if (kept and below[i] > 0 and sides >> @intCast(i + w) & 1 == 0) sum += below[i];
            }
            least = @min(least, sum);
            if (same) got = sum;
        }
        try testing.expectApproxEqAbs(least, got, 1e-4);
    }
}

test "a seam goes around what moved, and a dark corner isn't used" {
    const gpa = testing.allocator;
    const size = [2]f64{ 60 * layout.cell, 40 * layout.cell };
    const poses = [2]Pose{ .{}, .{ .x = 30 * layout.cell } };
    const g: Grid = .around(&poses, size);
    var views: [2]View = undefined;
    for (&views, poses, 0..) |*v, p, k| {
        const light = try gpa.alloc([3]f32, 60 * 40);
        defer gpa.free(light);
        for (light, 0..) |*l, i| {
            const x = i % 60 + k * 30;
            const y = i / 60;
            l.* = @splat(0.3);
            // Something in the middle of the overlap that is elsewhere in the second.
            const at: usize = if (k == 0) 42 else 49;
            if (x >= at and x < at + 5 and y > 15 and y < 25) l.* = @splat(0.9);
            // The second is black in a corner that the first has too.
            if (k == 1 and x < 40 and y > 32) l.* = @splat(0.01);
        }
        v.* = try view(gpa, g, &.{ .light = light, .w = 60, .h = 40 }, p, size);
    }
    defer for (views) |v| v.deinit(gpa);
    try compare(gpa, g, &views);
    const out = try gpa.alloc(u16, g.w * g.h);
    defer gpa.free(out);
    try find(gpa, g, &views, out);
    for (1..39) |y| {
        try testing.expectEqual(0, out[y * g.w + 5]);
        try testing.expectEqual(1, out[y * g.w + 80]);
        if (y > 33) try testing.expectEqual(0, out[y * g.w + 36]);
        // Each is there whole or not at all.
        if (y > 15 and y < 25) for ([_]usize{ 42, 49 }) |at| for (at..at + 5) |x| try testing.expectEqual(out[20 * g.w + at], out[y * g.w + x]);
    }
}
