//! Finds scratches that run a long way over the film.
const std = @import("std");
const heal = @import("heal.zig");
const parallel = @import("../../core/parallel.zig");
const Progress = @import("../../core/progress.zig").Progress;
const Vec = @import("../../core/geometry/geometry.zig").Vec;
const dust = @import("dust.zig");
const Along = @import("dust.zig").Along;
const Level = @import("dust.zig").Level;
const Plane = @import("dust.zig").Plane;
const Speck = @import("dust.zig").Speck;

/// Scratches from the way through a camera or a tank: thin, nearly straight and
/// along one side of the film, but often so faint that no part of them stands
/// out. So the scan is cut into strips across them, the pixels of each are added
/// up along every slope, and what continues from strip to strip is a scratch.
pub const scratches = struct {
    /// Length of a strip on the first level.
    const longest = 64;
    /// Most that a scratch may rise or fall along it.
    const steepest = 12;
    /// Rows that share a measure of what is usual.
    const block = 96;
    /// What each strip has to stand out by, for there is always some way through
    /// the grain that does a little.
    const toll = 2.4;
    const most_rows = @import("c").FC_MOST_SIDE;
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
                const middle = dust.quantile(part, 0.5);
                for (part) |*o| o.* = @abs(o.* - middle);
                u.* = .{ middle, @max(0.004, 1.48 * dust.quantile(part, 0.5)) };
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

    pub fn find(work: std.mem.Allocator, arena: std.mem.Allocator, level: *const [dust.levels]Level, sign: f32, along: Along, seen: []u8, out: *std.ArrayList(Speck)) !void {
        for ([_]usize{ 0, 1 }) |k| for ([_]bool{ false, true }) |turned| {
            // Turned, the strips are cut across columns.
            if (along == (if (turned) Along.rows else Along.columns)) continue;
            const l = &level[k];
            const w = if (turned) l.values.h else l.values.w;
            const h = if (turned) l.values.w else l.values.h;
            const strip = longest / @as(usize, @intFromFloat(l.scale));
            const n = w / strip;
            if (n < least_strips or h < 64 or h > most_rows) continue;
            const depths = try dust.plane(work, w, h);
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
        return dust.quantile(off, 0.5);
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
        const half = @max(whole.half(), dust.quantile(wide[0..clear], 0.8));
        const uneven = try sides(work, l, strip, rows, start, turned) / depth;
        // The picture itself has more that is wide and soft.
        const enough: f32 = if (l.scale > 1) 10 else 7;
        const score = sum / enough / (1 + 4 * uneven * uneven);
        if (score < dust.least_score) return null;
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

fn scratchAt(u: f32) f32 {
    return 500 + 0.03 * u + 6 * @sin(u / 300);
}

// ---------------------------------------------------------------- tests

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
        const found = try dust.find(gpa, arena.allocator(), pixels, w, .either, &progress);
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
        const across = try dust.find(gpa, across_arena.allocator(), pixels, w, if (upright) .rows else .columns, &progress);
        for (across) |f| for (f.spots) |s| try std.testing.expect(s.points.xy.len < 5);
    }
}
