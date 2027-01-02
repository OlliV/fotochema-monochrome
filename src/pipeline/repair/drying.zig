//! Takes away the lines and spots that drying leaves on film.
//!
//! Where a drop or a run of the last bath dried, what was dissolved in it is left
//! along its edge: a line a few dozen pixels wide, only a few hundredths of a stop
//! denser than the film around it. That is far less than the grain, but it goes
//! on for thousands of pixels, so it shows. As the picture underneath is still
//! all there, nothing is copied from elsewhere. Instead, the density the line adds
//! is measured and taken away, which leaves grain and detail where they are.
//!
//! The brush only says roughly where the line runs. The film under it is laid out
//! straight, as columns across the brush. The line is then the path along them
//! that stands out most from what is on either side, and what it adds at each
//! place is the average over a stretch of it, leaving out what doesn't fit, such as
//! a wire that crosses it.
//!
//! Faint round spots add density in the same way. Some may be from bubbles, but
//! most are shadows of dust on the camera's sensor, in the same place in every scan;
//! a flat field takes those away before they get here. For the others, a click
//! looks for one under the brush, and what it adds is averaged around its middle.
const std = @import("std");
const heal = @import("heal.zig");
const median = heal.median;
const masks = @import("../masks/masks.zig");
const parallel = @import("../../core/parallel.zig");
const Vec = @import("../../core/geometry/geometry.zig").Vec;

/// Half the width of a line, in rows, that are looked for.
const widths = [_]f32{ 2, 3, 4.5, 6.5, 9 };
/// How far the core of a line reaches, and where the film beside it begins and
/// ends, in halves of its width.
const core = 1.4;
const beside = 2;
const beyond = 3.4;
/// How clear a line has to be per column, on average. The best path through mere
/// grain gets 0.5 or so, and the shorter it is, the more that varies.
fn least(columns: usize) f32 {
    return 0.55 + 0.6 / @sqrt(@as(f32, @floatFromInt(columns)));
}
/// More columns than any stroke has.
const most_columns = 20_000;

/// Take the line under a stroke away, or the spot under a click. Returns false,
/// with nothing changed, if there is none. `area` is what the brush covers and
/// `before` a copy of it.
pub fn apply(gpa: std.mem.Allocator, pixels: []f16, w: usize, s: heal.Spot, area: heal.Area, before: []const f16) !bool {
    if (area.isEmpty()) return false;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const radius = clamped(s.radius);
    switch (try Mark.under(arena, .{ .pixels = pixels, .w = w, .h = pixels.len / w }, s) orelse return false) {
        .round => |spot| spot.take(pixels, before, w, area, s, radius),
        .line => |l| parallel.rows(area.height(), Taking{
            .pixels = pixels,
            .before = before,
            .w = w,
            .area = area,
            .outer = l.outer,
            .places = l.places,
            .strip = &l.strip,
            .line = l.line,
            .added = try l.strip.measure(arena, l.line, radius),
            .spot = s,
            .radius = radius,
        }, Taking.run),
    }
    return true;
}

/// What a repair would find.
pub const Judged = struct {
    /// How clear it is. Below 1, nothing would be done.
    score: f32,
    /// Stops of light it adds; less than nothing where it is denser.
    depth: f32,
    /// How uneven the film beside it is, in how much grain would make it, so
    /// about 1 where there is nothing else in the picture.
    rough: f32,
};

pub fn judge(gpa: std.mem.Allocator, pixels: []const f16, w: usize, s: heal.Spot) !?Judged {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    return switch (try Mark.under(arena_state.allocator(), .{ .pixels = pixels, .w = w, .h = pixels.len / w }, s) orelse return null) {
        .round => |spot| .{ .score = spot.score, .depth = spot.depth, .rough = spot.rough },
        .line => |l| .{ .score = l.line.score, .depth = l.line.depth, .rough = l.line.rough },
    };
}

fn clamped(radius: f32) f32 {
    return std.math.clamp(radius, 1, 2000);
}

const Mark = union(enum) {
    round: Round,
    line: struct { outer: heal.Area, places: []const Place, strip: Strip, line: Line },

    fn under(arena: std.mem.Allocator, scan: Scan, s: heal.Spot) !?Mark {
        if (s.points.xy.len == 0) return null;
        const radius = clamped(s.radius);
        if (isDab(s.points.xy, radius)) return .{ .round = try Round.find(arena, scan, s, radius) orelse return null };
        const path = try Path.init(arena, s.points.xy, radius, scan.w, scan.h) orelse return null;
        const outer: heal.Area = .around(s, path.reach + radius, scan.w, scan.h);
        const places = try arena.alloc(Place, outer.width() * outer.height());
        parallel.rows(outer.height(), Placing{ .path = &path, .area = outer, .out = places }, Placing.run);
        const strip = try Strip.init(arena, scan.pixels, scan.w, outer, places, &path);
        const line = try strip.trace(arena) orelse return null;
        return .{ .line = .{ .outer = outer, .places = places, .strip = strip, .line = line } };
    }
};

/// Pixels per column of a line's strip.
fn columnWidth(radius: f32) f32 {
    return std.math.clamp(radius / 4, 4, 24);
}

/// Whether a stroke is too short to tell a line from a clump of grain.
fn isDab(xy: []const [2]i32, radius: f32) bool {
    var length: f32 = 0;
    for (xy[1..], xy[0 .. xy.len - 1]) |b, a| length += masks.length(masks.sub(masks.vec(b), masks.vec(a)));
    return length < @max(8 * columnWidth(radius), radius);
}

/// How much of a repair is made at a place, fading out at the edge of the brush.
fn cover(s: heal.Spot, radius: f32, x: usize, y: usize) f32 {
    const fade = std.math.clamp(radius * 0.15, 1.5, 8);
    const inside = radius - s.distance(.{ .x = @floatFromInt(x), .y = @floatFromInt(y) }, false);
    return std.math.clamp(inside / fade, 0, 1);
}

const Scan = struct {
    pixels: []const f16,
    w: usize,
    h: usize,
};

/// A round spot, and what it adds at each distance from its middle.
const Round = struct {
    x: f32,
    y: f32,
    /// Pixels between the values of `added`. The last one is 0.
    step: f32,
    added: []f32,
    score: f32,
    depth: f32,
    rough: f32,

    /// Radii that are looked for, in cells.
    const radii = [_]f32{ 3, 4.2, 5.8, 8, 11 };
    /// The film around it, in radii.
    const inner = 1.8;
    const outer = 2.6;
    /// How many times it has to stand out from the grain. The best place under a
    /// brush gets about 5 where there is nothing, and faint spots 10.
    const clear = 7;

    fn find(arena: std.mem.Allocator, scan: Scan, s: heal.Spot, radius: f32) !?Round {
        // Cells that average grain, always about as many whatever the brush.
        const cell: usize = @intFromFloat(@max(1, @round(radius / 16)));
        const size: f32 = @floatFromInt(cell);
        const a: heal.Area = .around(s, radius + outer * radii[radii.len - 1] * size, scan.w, scan.h);
        const w = a.width() / cell;
        const h = a.height() / cell;
        if (w < 8 or h < 8) return null;
        const cells = try arena.alloc(f32, w * h);
        for (0..h) |y| for (0..w) |x| {
            var sum: f32 = 0;
            for (0..cell) |j| for (scan.pixels[(a.y0 + y * cell + j) * scan.w + a.x0 + x * cell ..][0..cell]) |v| {
                sum += stops(v);
            };
            cells[y * w + x] = sum / (size * size);
        };

        // Of cells from their neighbours, so that the picture has little part in it.
        const work = try arena.alloc(f32, w * h);
        var n: usize = 0;
        for (0..h) |y| for (1..w - 1) |x| {
            const i = y * w + x;
            work[n] = @abs(cells[i] - (cells[i - 1] + cells[i + 1]) / 2);
            n += 1;
        };
        const noise = @max(1e-4, 1.48 / @sqrt(1.5) * median(work[0..n]));

        var most: f32 = 0;
        var best: struct { x: usize, y: usize, r: f32 } = undefined;
        for (radii) |r| {
            const reach: usize = @intFromFloat(@ceil(outer * r));
            for (0..h) |y| for (0..w) |x| {
                const at: Vec = .{
                    .x = @as(f32, @floatFromInt(a.x0)) + (@as(f32, @floatFromInt(x)) + 0.5) * size,
                    .y = @as(f32, @floatFromInt(a.y0)) + (@as(f32, @floatFromInt(y)) + 0.5) * size,
                };
                // All of it has to be under the brush.
                if (s.distance(at, false) > radius - r * size) continue;
                // Halves of the ring apart, as an edge has only one of them.
                var sums: [5][2]f32 = @splat(.{ 0, 0 });
                for (y -| reach..@min(h, y + reach + 1)) |j| for (x -| reach..@min(w, x + reach + 1)) |i| {
                    const dx = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(x));
                    const dy = @as(f32, @floatFromInt(j)) - @as(f32, @floatFromInt(y));
                    const d = @sqrt(dx * dx + dy * dy);
                    const k: usize = if (d <= r) 4 else if (d < inner * r or d > outer * r) continue else @as(usize, @intFromBool(dx > 0)) + 2 * @as(usize, @intFromBool(dy > 0));
                    sums[k][0] += cells[j * w + i];
                    sums[k][1] += 1;
                };
                const here = sums[4][0] / sums[4][1];
                var low: f32 = std.math.inf(f32);
                var high: f32 = -std.math.inf(f32);
                var known: f32 = 0;
                var ring: f32 = 0;
                for (sums[0..4]) |q| if (q[1] > 0) {
                    const v = here - q[0] / q[1];
                    low = @min(low, v);
                    high = @max(high, v);
                    ring += v;
                    known += 1;
                };
                if (known == 0 or low * high <= 0) continue;
                const v = @abs(ring / known);
                // From lines and edges it differs on some sides only.
                if (@min(@abs(low), @abs(high)) < 0.4 * v) continue;
                const score = v * @sqrt(sums[4][1]) / noise;
                if (score > most) {
                    most = score;
                    best = .{ .x = x, .y = y, .r = r };
                }
            };
        }
        if (most < clear) return null;

        // The film below it is a slope, by what is around it.
        const reach: usize = @intFromFloat(@ceil(outer * best.r));
        const steps: usize = @intFromFloat(@ceil(inner * best.r));
        var around: Slope = .{};
        for (0..3) |_| {
            var next: Slope.Fit = .{};
            for (best.y -| reach..@min(h, best.y + reach + 1)) |j| for (best.x -| reach..@min(w, best.x + reach + 1)) |i| {
                const dx = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(best.x));
                const dy = @as(f32, @floatFromInt(j)) - @as(f32, @floatFromInt(best.y));
                const d = @sqrt(dx * dx + dy * dy);
                if (d < inner * best.r or d > outer * best.r) continue;
                const v = cells[j * w + i];
                if (around.known and @abs(v - around.at(dx, dy)) > 3 * noise) continue;
                next.add(dx, dy, v);
            };
            around = next.solve() orelse break;
        }
        if (!around.known) return null;
        // In blocks of cells, where grain mostly evens out and a picture doesn't.
        var squares: f32 = 0;
        var blocks: f32 = 0;
        const block = 3;
        var by = best.y -| 2 * reach;
        while (by + block <= @min(h, best.y + 2 * reach + 1)) : (by += block) {
            var bx = best.x -| 2 * reach;
            while (bx + block <= @min(w, best.x + 2 * reach + 1)) : (bx += block) {
                const dx = @as(f32, @floatFromInt(bx + 1)) - @as(f32, @floatFromInt(best.x));
                const dy = @as(f32, @floatFromInt(by + 1)) - @as(f32, @floatFromInt(best.y));
                const d = @sqrt(dx * dx + dy * dy);
                if (d < inner * best.r + 1 or d > 1.6 * outer * best.r) continue;
                var sum: f32 = 0;
                for (by..by + block) |j| for (bx..bx + block) |i| {
                    sum += cells[j * w + i];
                };
                const off = sum / (block * block) - around.at(dx, dy);
                squares += off * off;
                blocks += 1;
            }
        }
        const rough = @sqrt(squares / @max(1, blocks)) * block / noise;

        // Rings around its middle, leaving out what doesn't fit.
        const added = try arena.alloc(f32, steps + 2);
        const weight = try arena.alloc(f32, steps + 1);
        for (added[0 .. steps + 1], weight, 0..) |*o, *count, k| {
            n = 0;
            for (best.y -| reach..@min(h, best.y + reach + 1)) |j| for (best.x -| reach..@min(w, best.x + reach + 1)) |i| {
                const dx = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(best.x));
                const dy = @as(f32, @floatFromInt(j)) - @as(f32, @floatFromInt(best.y));
                if (@round(@sqrt(dx * dx + dy * dy)) != @as(f32, @floatFromInt(k))) continue;
                work[n] = cells[j * w + i] - around.at(dx, dy);
                n += 1;
            };
            const usual = median(work[0..n]);
            var sum: f32 = 0;
            count.* = 0;
            for (work[0..n]) |v| if (@abs(v - usual) <= 2.5 * noise) {
                sum += v;
                count.* += 1;
            };
            o.* = if (count.* > 0) sum / count.* else 0;
        }
        added[steps + 1] = 0;
        var total: f32 = 0;
        for (added[0 .. @as(usize, @intFromFloat(best.r)) + 1], weight[0 .. @as(usize, @intFromFloat(best.r)) + 1]) |v, c| total += v * c;
        const sign: f32 = if (total < 0) -1 else 1;
        falling(added[0 .. steps + 1], weight, sign);
        for (added[0 .. steps + 1], 0..) |*v, k| {
            const d = @as(f32, @floatFromInt(k)) / best.r;
            v.* = sign * v.* * std.math.clamp((inner - d) / (inner - 1.3), 0, 1);
        }
        return .{
            .x = @as(f32, @floatFromInt(a.x0)) + (@as(f32, @floatFromInt(best.x)) + 0.5) * size - 0.5,
            .y = @as(f32, @floatFromInt(a.y0)) + (@as(f32, @floatFromInt(best.y)) + 0.5) * size - 0.5,
            .step = size,
            .added = added,
            .score = most / clear,
            .depth = added[0],
            .rough = rough,
        };
    }

    /// Never more further out, nor less than nothing: the closest there is to what
    /// was measured. The middle has few cells, and gets the most from this.
    fn falling(v: []f32, weight: []f32, sign: f32) void {
        for (v) |*x| x.* *= sign;
        var i: usize = 0;
        while (i < v.len) {
            // The stretch from here with the highest mean is one level.
            var sum: f32 = 0;
            var count: f32 = 0;
            var top = -std.math.inf(f32);
            var end = i + 1;
            for (v[i..], weight[i..], i + 1..) |x, c, k| {
                sum += x * c;
                count += c;
                if (count > 0 and sum / count >= top) {
                    top = sum / count;
                    end = k;
                }
            }
            @memset(v[i..end], if (std.math.isFinite(top)) @max(0, top) else 0);
            i = end;
        }
    }

    fn take(r: Round, pixels: []f16, before: []const f16, w: usize, area: heal.Area, s: heal.Spot, radius: f32) void {
        const n = area.width();
        for (area.y0..area.y1, 0..) |y, j| for (pixels[y * w + area.x0 ..][0..n], before[j * n ..][0..n], area.x0..) |*o, v, x| {
            const dx = @as(f32, @floatFromInt(x)) - r.x;
            const dy = @as(f32, @floatFromInt(y)) - r.y;
            const d = @sqrt(dx * dx + dy * dy) / r.step;
            if (d >= @as(f32, @floatFromInt(r.added.len - 1))) continue;
            const k: usize = @intFromFloat(d);
            const added = std.math.lerp(r.added[k], r.added[k + 1], d - @as(f32, @floatFromInt(k)));
            o.* = @floatCast(@as(f32, v) * @exp2(-added * cover(s, radius, x, y)));
        };
    }
};

/// A plane through values, by least squares.
const Slope = struct {
    known: bool = false,
    level: f32 = 0,
    x: f32 = 0,
    y: f32 = 0,

    fn at(s: Slope, x: f32, y: f32) f32 {
        return s.level + s.x * x + s.y * y;
    }

    const Fit = struct {
        n: f64 = 0,
        x: f64 = 0,
        y: f64 = 0,
        v: f64 = 0,
        xx: f64 = 0,
        xy: f64 = 0,
        yy: f64 = 0,
        xv: f64 = 0,
        yv: f64 = 0,

        fn add(f: *Fit, x: f64, y: f64, v: f64) void {
            f.n += 1;
            f.x += x;
            f.y += y;
            f.v += v;
            f.xx += x * x;
            f.xy += x * y;
            f.yy += y * y;
            f.xv += x * v;
            f.yv += y * v;
        }
        fn solve(f: Fit) ?Slope {
            if (f.n < 6) return null;
            const xx = f.xx - f.x * f.x / f.n;
            const xy = f.xy - f.x * f.y / f.n;
            const yy = f.yy - f.y * f.y / f.n;
            const xv = f.xv - f.x * f.v / f.n;
            const yv = f.yv - f.y * f.v / f.n;
            const det = xx * yy - xy * xy;
            if (det < 1e-3 * xx * yy or det <= 0) return null;
            const a = (xv * yy - yv * xy) / det;
            const b = (yv * xx - xv * xy) / det;
            return .{ .known = true, .level = @floatCast((f.v - a * f.x - b * f.y) / f.n), .x = @floatCast(a), .y = @floatCast(b) };
        }
    };
};

/// Where a pixel is, seen from the stroke.
pub const Place = struct {
    /// Along it, in columns, and across it, in rows. Not a number if it is out of reach.
    x: f32 = std.math.nan(f32),
    y: f32 = 0,
};

/// The middle of the stroke, without the jitter of the hand, and a little longer.
pub const Path = struct {
    points: []const Vec,
    /// Pixels per column, and per row.
    along: f32,
    across: f32,
    /// How far to either side to look.
    reach: f32,
    columns: usize,
    rows: usize,

    pub fn init(arena: std.mem.Allocator, xy: []const [2]i32, radius: f32, w: usize, h: usize) !?Path {
        // Nothing far outside the picture matters, however far it is.
        const far = 4 * radius + 100;
        const raw = try arena.alloc(Vec, xy.len);
        for (raw, xy) |*o, p| o.* = .{
            .x = std.math.clamp(@as(f32, @floatFromInt(p[0])), -far, @as(f32, @floatFromInt(w)) + far),
            .y = std.math.clamp(@as(f32, @floatFromInt(p[1])), -far, @as(f32, @floatFromInt(h)) + far),
        };
        var length: f32 = 0;
        for (raw[1..], raw[0 .. raw.len - 1]) |b, a| length += masks.length(masks.sub(b, a));
        const along = columnWidth(radius);
        const across = std.math.clamp(radius / 16, 1, 6);
        // What is left of a stroke far outside the picture.
        if (length < along) return null;
        const n: usize = @intFromFloat(@ceil(length / along));
        if (n > most_columns) return null;

        const even = try arena.alloc(Vec, n + 1);
        var i: usize = 1;
        var start: f32 = 0;
        for (even, 0..) |*o, k| {
            const at = length * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n));
            while (true) {
                const step = masks.length(masks.sub(raw[i], raw[i - 1]));
                if (at <= start + step or i + 1 == raw.len) {
                    const t = std.math.clamp((at - start) / @max(1e-3, step), 0, 1);
                    o.* = mix(raw[i - 1], raw[i], t);
                    break;
                }
                start += step;
                i += 1;
            }
        }

        // Smoothed over half the brush, then drawn out to where the brush ends.
        const spread: f32 = 0.5 * radius / along;
        const reach_n: i64 = @intFromFloat(@ceil(2.5 * spread));
        const extra: usize = @intFromFloat(@ceil(radius / along));
        const points = try arena.alloc(Vec, n + 1 + 2 * extra);
        const last: i64 = @intCast(n);
        for (points[extra..][0 .. n + 1], 0..) |*o, k| {
            var sum: Vec = .{ .x = 0, .y = 0 };
            var weight: f32 = 0;
            var j = -reach_n;
            while (j <= reach_n) : (j += 1) {
                const g = bell(@as(f32, @floatFromInt(j)) / spread);
                const at = @as(i64, @intCast(k)) + j;
                // Turned around its ends, so that they stay where they are.
                const end: i64 = if (at < 0) 0 else last;
                const p = if (at >= 0 and at <= last) even[@intCast(at)] else blk: {
                    const q = even[@intCast(std.math.clamp(2 * end - at, 0, last))];
                    const e = even[@intCast(end)];
                    break :blk Vec{ .x = 2 * e.x - q.x, .y = 2 * e.y - q.y };
                };
                sum.x += g * p.x;
                sum.y += g * p.y;
                weight += g;
            }
            o.* = .{ .x = sum.x / weight, .y = sum.y / weight };
        }
        const back = @min(n, @max(1, extra));
        const first = points[extra];
        const final = points[extra + n];
        const out = masks.sub(first, points[extra + back]);
        const on = masks.sub(final, points[extra + n - back]);
        for (0..extra) |k| {
            const t = @as(f32, @floatFromInt(k + 1)) * along;
            const a = t / @max(1e-3, masks.length(out));
            const b = t / @max(1e-3, masks.length(on));
            points[extra - 1 - k] = .{ .x = first.x + a * out.x, .y = first.y + a * out.y };
            points[extra + n + 1 + k] = .{ .x = final.x + b * on.x, .y = final.y + b * on.y };
        }
        const reach = radius + @max(16, 0.6 * radius);
        return .{
            .points = points,
            .along = along,
            .across = across,
            .reach = reach,
            .columns = points.len - 1,
            .rows = 2 * @as(usize, @intFromFloat(@ceil(reach / across))) + 1,
        };
    }
};

/// Finds for every pixel the nearest place on the path.
pub const Placing = struct {
    path: *const Path,
    area: heal.Area,
    out: []Place,

    pub fn run(t: Placing, y0: usize, y1: usize) void {
        const w = t.area.width();
        @memset(t.out[y0 * w .. y1 * w], .{});
        const p = t.path;
        const middle: f32 = @floatFromInt(p.rows / 2);
        for (y0..y1) |row| {
            const y: f32 = @floatFromInt(t.area.y0 + row);
            const line = t.out[row * w ..][0..w];
            for (p.points[1..], p.points[0 .. p.points.len - 1], 0..) |b, a, i| {
                if (y < @min(a.y, b.y) - p.reach or y > @max(a.y, b.y) + p.reach) continue;
                const x0: f32 = @floatFromInt(t.area.x0);
                const from = std.math.clamp(@ceil(@min(a.x, b.x) - p.reach - x0), 0, @as(f32, @floatFromInt(w)));
                const to = std.math.clamp(@floor(@max(a.x, b.x) + p.reach - x0) + 1, from, @as(f32, @floatFromInt(w)));
                const d = masks.sub(b, a);
                const len2 = @max(1e-6, masks.dot(d, d));
                for (@intFromFloat(from)..@intFromFloat(to)) |x| {
                    const q: Vec = .{ .x = x0 + @as(f32, @floatFromInt(x)) - a.x, .y = y - a.y };
                    const along = masks.dot(q, d) / len2;
                    // Beyond the ends is no place on it.
                    if ((i == 0 and along < 0) or (i + 2 == p.points.len and along > 1)) continue;
                    const s = std.math.clamp(along, 0, 1);
                    const o: Vec = .{ .x = q.x - s * d.x, .y = q.y - s * d.y };
                    const off = @sqrt(masks.dot(o, o));
                    const now = &line[x];
                    if (off > p.reach or (!std.math.isNan(now.x) and off >= @abs(now.y))) continue;
                    now.* = .{
                        .x = @as(f32, @floatFromInt(i)) + s,
                        .y = if (d.x * q.y - d.y * q.x < 0) -off else off,
                    };
                }
            }
            // Pixels first, as that is what compares, then rows.
            for (line) |*o| o.y = o.y / p.across + middle;
        }
    }
};

const Line = struct {
    /// The row its middle is in, for each column.
    middle: []f32,
    /// Half its width in rows.
    half: f32,
    /// 1 if more light comes through, -1 if less, as what is left of the bath does.
    sign: f32,
    score: f32 = 0,
    depth: f32 = 0,
    rough: f32 = 0,
};

/// The film along the stroke, laid out straight, in stops.
pub const Strip = struct {
    w: usize,
    h: usize,
    along: f32,
    mean: []f32,
    count: []f32,

    pub fn init(arena: std.mem.Allocator, pixels: []const f16, w: usize, area: heal.Area, places: []const Place, path: *const Path) !Strip {
        const s: Strip = .{
            .w = path.columns,
            .h = path.rows,
            .along = path.along,
            .mean = try arena.alloc(f32, path.columns * path.rows),
            .count = try arena.alloc(f32, path.columns * path.rows),
        };
        @memset(s.mean, 0);
        @memset(s.count, 0);
        const n = area.width();
        for (area.y0..area.y1, 0..) |y, j| for (pixels[y * w + area.x0 ..][0..n], places[j * n ..][0..n]) |v, p| {
            if (std.math.isNan(p.x)) continue;
            const x: usize = @min(s.w - 1, @as(usize, @intFromFloat(p.x)));
            const row: usize = @min(s.h - 1, @as(usize, @intFromFloat(@round(@max(0, p.y)))));
            s.mean[row * s.w + x] += stops(v);
            s.count[row * s.w + x] += 1;
        };
        for (s.mean, s.count) |*m, c| if (c > 0) {
            m.* /= c;
        };
        return s;
    }

    /// Mean of a column between two rows. Null if nothing is known there.
    /// `sums` are those of `running`.
    pub fn part(s: *const Strip, sums: []const [2]f64, x: usize, from: f32, to: f32) ?f32 {
        const last: f32 = @floatFromInt(s.h);
        const a: usize = @intFromFloat(std.math.clamp(@round(from), 0, last));
        const b: usize = @intFromFloat(std.math.clamp(@round(to), 0, last));
        if (b <= a) return null;
        const lo = sums[a * s.w + x];
        const hi = sums[b * s.w + x];
        if (hi[1] - lo[1] < 1) return null;
        return @floatCast((hi[0] - lo[0]) / (hi[1] - lo[1]));
    }

    /// Sums of each column down to every row, with how many pixels they are of.
    pub fn running(s: *const Strip, arena: std.mem.Allocator) ![][2]f64 {
        const sums = try arena.alloc([2]f64, (s.h + 1) * s.w);
        @memset(sums[0..s.w], .{ 0, 0 });
        for (0..s.h) |y| for (0..s.w) |x| {
            const i = y * s.w + x;
            sums[i + s.w] = .{ sums[i][0] + @as(f64, s.mean[i]) * s.count[i], sums[i][1] + s.count[i] };
        };
        return sums;
    }

    /// Follow the line from one end to the other.
    fn trace(s: *const Strip, arena: std.mem.Allocator) !?Line {
        const sums = try s.running(arena);
        const stands = try arena.alloc(f32, s.w * s.h);
        const best = try arena.alloc(f32, s.w * s.h);
        const from = try arena.alloc(i8, s.w * s.h);
        const work = try arena.alloc(f32, s.w * s.h);
        var line: Line = .{ .middle = try arena.alloc(f32, s.w), .half = 0, .sign = 0 };
        var most: f32 = 0;
        for (widths) |half| {
            // Room for the film beside it, whatever the brush covers.
            const margin: usize = @intFromFloat(@ceil(beyond * half));
            if (s.h < 2 * margin + 3) break;
            var n: usize = 0;
            for (0..s.h) |y| for (0..s.w) |x| {
                const o = &stands[y * s.w + x];
                o.* = 0;
                if (y < margin or y + margin >= s.h) continue;
                const c = @as(f32, @floatFromInt(y)) + 0.5;
                const here = s.part(sums, x, c - half, c + half) orelse continue;
                const above = s.part(sums, x, c - beyond * half, c - beside * half) orelse continue;
                const below = s.part(sums, x, c + beside * half, c + beyond * half) orelse continue;
                // By the side it differs less from, or edges would be lines.
                const a = here - above;
                const b = here - below;
                o.* = if (a * b <= 0) 0 else std.math.copysign(@min(@abs(a), @abs(b)), a);
                work[n] = @abs(here - (above + below) / 2);
                n += 1;
            };
            if (n == 0) continue;
            const usual = @max(1e-4, 1.48 * median(work[0..n]));
            for ([_]f32{ -1, 1 }) |sign| {
                for (0..s.w) |x| for (margin..s.h - margin) |y| {
                    const i = y * s.w + x;
                    // One very clear place must not decide on its own.
                    const v = std.math.clamp(sign * stands[i] / usual, -2.5, 2.5);
                    if (x == 0) {
                        best[i] = v;
                        continue;
                    }
                    var top = -std.math.inf(f32);
                    for ([_]i8{ 0, -1, 1, -2, 2 }) |step| {
                        const y0 = @as(i64, @intCast(y)) + step;
                        if (y0 < margin or y0 >= s.h - margin) continue;
                        const bend = @as(f32, @floatFromInt(step));
                        const sum = best[@as(usize, @intCast(y0)) * s.w + x - 1] - 0.3 * bend * bend;
                        if (sum > top) {
                            top = sum;
                            from[i] = step;
                        }
                    }
                    best[i] = top + v;
                };
                var end: usize = margin;
                for (margin..s.h - margin) |y| if (best[y * s.w + s.w - 1] > best[end * s.w + s.w - 1]) {
                    end = y;
                };
                const sum = best[end * s.w + s.w - 1];
                if (sum <= most) continue;
                most = sum;
                line.half = half;
                line.sign = sign;
                var y = end;
                var x = s.w;
                while (x > 0) {
                    x -= 1;
                    line.middle[x] = @floatFromInt(y);
                    if (x > 0) y = @intCast(@as(i64, @intCast(y)) + from[y * s.w + x]);
                }
            }
        }
        if (most < least(s.w) * @as(f32, @floatFromInt(s.w))) return null;
        line.score = most / (least(s.w) * @as(f32, @floatFromInt(s.w)));
        try smooth(arena, line.middle, 2);

        // Following it works best with less than its whole width. That shows
        // once it is known where it is, from all of it together.
        var clearest: f32 = 0;
        for (widths) |half| {
            var n: usize = 0;
            for (line.middle, 0..) |y, x| {
                const c = y + 0.5;
                const here = s.part(sums, x, c - half, c + half) orelse continue;
                const above = s.part(sums, x, c - beyond * half, c - beside * half) orelse continue;
                const below = s.part(sums, x, c + beside * half, c + beyond * half) orelse continue;
                work[n] = line.sign * (here - (above + below) / 2);
                n += 1;
            }
            if (2 * n < s.w) break;
            const depth = median(work[0..n]);
            const clear = depth * @sqrt(half);
            // A wider one sees more of the picture, so it has to be worth it.
            if (clear <= 1.1 * clearest) continue;
            clearest = clear;
            line.depth = line.sign * depth;
            line.half = half;
        }
        line.rough = s.roughness(sums, line, work);
        return line;
    }

    /// How much the two sides differ from each other along it, in how much that
    /// changes from one column to the next, which is mostly grain.
    fn roughness(s: *const Strip, sums: []const [2]f64, line: Line, work: []f32) f32 {
        const block = 5;
        var n: usize = 0;
        for (line.middle, 0..) |y, x| {
            const c = y + 0.5;
            const above = s.part(sums, x, c - beyond * line.half, c - beside * line.half) orelse continue;
            const below = s.part(sums, x, c + beside * line.half, c + beyond * line.half) orelse continue;
            work[n] = above - below;
            n += 1;
        }
        if (n < 2 * block) return std.math.inf(f32);
        var grain: f32 = 0;
        for (work[1..n], work[0 .. n - 1]) |b, a| grain += (b - a) * (b - a) / 2;
        grain /= @floatFromInt(n - 1);
        var squares: f32 = 0;
        const blocks = n / block;
        for (0..blocks) |i| {
            const v = mean(work[i * block ..][0..block]);
            squares += v * v;
        }
        return @sqrt(squares / @as(f32, @floatFromInt(blocks)) * block / @max(1e-9, grain));
    }

    /// What the line adds, laid out with its middle straight: a row for each of
    /// the strip's, counted from the line.
    fn measure(s: *const Strip, arena: std.mem.Allocator, line: Line, radius: f32) !Added {
        const half_rows: usize = @intFromFloat(@ceil(beside * line.half));
        const out: Added = .{ .w = s.w, .middle = half_rows, .data = try arena.alloc(f32, s.w * (2 * half_rows + 1)) };
        const rows = 2 * half_rows + 1;
        // Each column less a slope between the film on both sides of the line.
        const over = try arena.alloc(f32, s.w * rows);
        const sides = try arena.alloc(f32, 2 * s.h);
        for (0..s.w) |x| {
            var level: [2]?f32 = undefined;
            for (&level, [_]f32{ -1, 1 }) |*l, side| {
                var n: usize = 0;
                var d = beside * line.half;
                while (d <= beyond * line.half) : (d += 1) if (s.at(x, line.middle[x] + side * d)) |v| {
                    sides[n] = v;
                    n += 1;
                };
                l.* = if (n > 0) mean(sides[0..n]) else null;
            }
            const a = level[0] orelse level[1] orelse std.math.nan(f32);
            const b = level[1] orelse a;
            for (0..rows) |j| {
                const d = @as(f32, @floatFromInt(j)) - @as(f32, @floatFromInt(half_rows));
                const slope = std.math.lerp(a, b, 0.5 + 0.5 * d / (0.5 * (beside + beyond) * line.half));
                over[j * s.w + x] = if (s.at(x, line.middle[x] + d)) |v| v - slope else std.math.nan(f32);
            }
        }
        // Then averaged along the line.
        const spread = @max(3, 1.5 * radius / s.along);
        const reach: usize = @intFromFloat(@ceil(2 * spread));
        const near = try arena.alloc(f32, 3 * (2 * reach + 1));
        const work = try arena.alloc(f32, near.len);
        for (0..rows) |j| for (0..s.w) |x| {
            var n: usize = 0;
            const x0 = x -| reach;
            const x1 = @min(s.w, x + reach + 1);
            for (j -| 1..@min(rows, j + 2)) |k| for (over[k * s.w + x0 .. k * s.w + x1]) |v| if (!std.math.isNan(v)) {
                near[n] = v;
                n += 1;
            };
            @memcpy(work[0..n], near[0..n]);
            const usual = median(work[0..n]);
            for (work[0..n]) |*v| v.* = @abs(v.* - usual);
            const limit = @max(1e-4, 2.5 * 1.48 * median(work[0..n]));
            var sum: f32 = 0;
            var weight: f32 = 0;
            for (j -| 1..@min(rows, j + 2)) |k| for (over[k * s.w + x0 .. k * s.w + x1], x0..) |v, i| {
                if (std.math.isNan(v) or @abs(v - usual) > limit) continue;
                const g = bell((@as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(x))) / spread) * @as(f32, if (k == j) 1 else 0.5);
                sum += g * v;
                weight += g;
            };
            const d = @abs(@as(f32, @floatFromInt(j)) - @as(f32, @floatFromInt(half_rows)));
            const fade = std.math.clamp((beside * line.half - d) / ((beside - core) * line.half), 0, 1);
            // A line adds or takes away, never both.
            out.data[j * s.w + x] = if (weight > 0) line.sign * @max(0, line.sign * sum / weight) * fade else 0;
        };
        return out;
    }

    fn at(s: *const Strip, x: usize, y: f32) ?f32 {
        const row = @round(y);
        if (row < 0 or row >= @as(f32, @floatFromInt(s.h))) return null;
        const i = @as(usize, @intFromFloat(row)) * s.w + x;
        return if (s.count[i] > 0) s.mean[i] else null;
    }
};

const Added = struct {
    w: usize,
    /// The row that is the middle of the line.
    middle: usize,
    data: []f32,

    fn at(a: Added, x: f32, y: f32) f32 {
        const rows = 2 * a.middle + 1;
        const v = y + @as(f32, @floatFromInt(a.middle));
        if (v <= 0 or v >= @as(f32, @floatFromInt(rows - 1))) return 0;
        const j: usize = @intFromFloat(v);
        const c = between(a.w, x);
        return std.math.lerp(
            std.math.lerp(a.data[j * a.w + c.i], a.data[j * a.w + c.next], c.t),
            std.math.lerp(a.data[(j + 1) * a.w + c.i], a.data[(j + 1) * a.w + c.next], c.t),
            v - @as(f32, @floatFromInt(j)),
        );
    }
};

/// Takes away what was measured, where the brush was.
const Taking = struct {
    pixels: []f16,
    before: []const f16,
    w: usize,
    area: heal.Area,
    outer: heal.Area,
    places: []const Place,
    strip: *const Strip,
    line: Line,
    added: Added,
    spot: heal.Spot,
    radius: f32,

    fn run(t: Taking, y0: usize, y1: usize) void {
        const n = t.area.width();
        for (y0..y1) |j| {
            const y = t.area.y0 + j;
            const places = t.places[(y - t.outer.y0) * t.outer.width() + t.area.x0 - t.outer.x0 ..][0..n];
            for (t.pixels[y * t.w + t.area.x0 ..][0..n], t.before[j * n ..][0..n], places, t.area.x0..) |*o, v, p, x| {
                if (std.math.isNan(p.x)) continue;
                const c = between(t.added.w, p.x);
                const added = t.added.at(p.x, p.y - std.math.lerp(t.line.middle[c.i], t.line.middle[c.next], c.t));
                if (added == 0) continue;
                o.* = @floatCast(@as(f32, v) * @exp2(-added * cover(t.spot, t.radius, x, y)));
            }
        }
    }
};

/// The columns whose middles are around a place, and how far it is from the first.
fn between(n: usize, x: f32) struct { i: usize, next: usize, t: f32 } {
    const v = std.math.clamp(x - 0.5, 0, @as(f32, @floatFromInt(n - 1)));
    const i: usize = @intFromFloat(v);
    return .{ .i = i, .next = @min(i + 1, n - 1), .t = v - @as(f32, @floatFromInt(i)) };
}

fn stops(v: f16) f32 {
    return @log2(@max(1e-4, @as(f32, v)));
}
fn mix(a: Vec, b: Vec, t: f32) Vec {
    return .{ .x = std.math.lerp(a.x, b.x, t), .y = std.math.lerp(a.y, b.y, t) };
}
fn bell(x: f32) f32 {
    return @exp(-0.5 * x * x);
}
fn mean(v: []const f32) f32 {
    var sum: f32 = 0;
    for (v) |x| sum += x;
    return sum / @as(f32, @floatFromInt(v.len));
}

pub fn smooth(arena: std.mem.Allocator, v: []f32, spread: f32) !void {
    const in = try arena.dupe(f32, v);
    const reach: usize = @intFromFloat(@ceil(2.5 * spread));
    for (v, 0..) |*o, i| {
        var sum: f32 = 0;
        var weight: f32 = 0;
        for (i -| reach..@min(v.len, i + reach + 1)) |k| {
            const g = bell((@as(f32, @floatFromInt(k)) - @as(f32, @floatFromInt(i))) / spread);
            sum += g * in[k];
            weight += g;
        }
        o.* = sum / weight;
    }
}

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 1200;
    const h = 420;
    const radius = 54;

    /// The middle of the line. It wanders more than a hand could follow.
    fn middle(x: f32) f32 {
        return 210 + 22 * @sin(x / 110);
    }
    /// Half its width is about 12 pixels.
    fn line(x: f32, y: f32) f32 {
        const d = (y - middle(x)) / 9;
        return bell(d);
    }
    /// Sky with a wire through it.
    fn clean(x: f32, y: f32) f32 {
        return -3 + 0.0004 * x + 0.0003 * y - @as(f32, if (@abs(x - 600 - 0.5 * (y - 210)) < 4) 0.5 else 0);
    }
    fn make(gpa: std.mem.Allocator, depth: f32) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(5);
        for (pixels, 0..) |*p, i| {
            const x: f32 = @floatFromInt(i % w);
            const y: f32 = @floatFromInt(i / w);
            p.* = @floatCast(@exp2(clean(x, y) + depth * line(x, y) + 0.2 * random.random().floatNorm(f32)));
        }
        return pixels;
    }
    const stroke: [21][2]i32 = blk: {
        var xy: [21][2]i32 = undefined;
        for (&xy, 0..) |*p, i| p.* = .{ 100 + 50 * i, 210 + @as(i32, if (i % 2 == 0) 3 else -3) };
        break :blk xy;
    };
    const spot: heal.Spot = .{ .kind = .drying, .radius = radius, .points = .{ .xy = &stroke } };

    /// How much of a line there is in the difference to another picture.
    fn share(a: []const f16, b: []const f16) f32 {
        var sum: f32 = 0;
        var n: f32 = 0;
        for (120..1080) |x| {
            const y0: usize = @intFromFloat(middle(@floatFromInt(x)));
            for (y0 - 4..y0 + 5) |y| {
                sum += stops(a[y * w + x]) - stops(b[y * w + x]);
                n += line(@floatFromInt(x), @floatFromInt(y));
            }
        }
        return sum / n;
    }
};

test "a line fainter than the grain is taken away, and nothing else" {
    const gpa = std.testing.allocator;
    const clean = try TestFilm.make(gpa, 0);
    defer gpa.free(clean);
    // Denser, as what is left of the bath makes it, or thinner.
    for ([_]f32{ -0.06, 0.06 }) |depth| {
        const pixels = try TestFilm.make(gpa, depth);
        defer gpa.free(pixels);
        const marked = try gpa.dupe(f16, pixels);
        defer gpa.free(marked);
        const patch = try heal.apply(gpa, pixels, TestFilm.w, TestFilm.spot);
        defer patch.deinit(gpa);
        try std.testing.expect(patch.found);
        try std.testing.expectApproxEqAbs(depth, TestFilm.share(marked, clean), 0.002);
        try std.testing.expect(@abs(TestFilm.share(pixels, clean)) < 0.2 * @abs(depth));
        for (pixels, marked, clean, 0..) |p, m, was, i| {
            const at: Vec = .{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) };
            const off = TestFilm.spot.distance(at, false);
            if (off >= TestFilm.radius) try std.testing.expectEqual(m, p);
            // Grain and the wire are where they were.
            if (off < TestFilm.radius - 8) try std.testing.expect(@abs(stops(p) - stops(was)) < 0.035);
        }
        patch.undo(pixels, TestFilm.w);
        try std.testing.expectEqualSlices(f16, marked, pixels);
    }
}

test "a click takes away a round spot" {
    const gpa = std.testing.allocator;
    const clean = try TestFilm.make(gpa, 0);
    defer gpa.free(clean);
    // The click is beside its middle.
    const spot: heal.Spot = .{ .kind = .drying, .radius = 54, .points = .{ .xy = &.{.{ 310, 192 }} } };
    for ([_]f32{ -0.15, 0.15 }) |depth| {
        const pixels = try gpa.dupe(f16, clean);
        defer gpa.free(pixels);
        for (pixels, 0..) |*p, i| {
            const d = masks.length(.{ .x = @as(f32, @floatFromInt(i % TestFilm.w)) - 300, .y = @as(f32, @floatFromInt(i / TestFilm.w)) - 200 });
            p.* = @floatCast(@as(f32, p.*) * @exp2(depth * std.math.clamp((26 - d) / 10, 0, 1)));
        }
        const marked = try gpa.dupe(f16, pixels);
        defer gpa.free(marked);
        const patch = try heal.apply(gpa, pixels, TestFilm.w, spot);
        defer patch.deinit(gpa);
        try std.testing.expect(patch.found);
        var left: f32 = 0;
        for (185..216) |y| for (285..316) |x| {
            left += (stops(pixels[y * TestFilm.w + x]) - stops(clean[y * TestFilm.w + x])) / (31 * 31);
        };
        try std.testing.expect(@abs(left) < 0.15 * @abs(depth));
        for (pixels, marked, 0..) |p, m, i| {
            const at: Vec = .{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) };
            if (spot.distance(at, false) >= spot.radius) try std.testing.expectEqual(m, p);
        }
        patch.undo(pixels, TestFilm.w);
        try std.testing.expectEqualSlices(f16, marked, pixels);
    }
}

test "where there is no line or spot, nothing changes" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa, 0);
    defer gpa.free(pixels);
    const before = try gpa.dupe(f16, pixels);
    defer gpa.free(before);
    const big = std.math.maxInt(i32);
    for ([_]heal.Spot{
        TestFilm.spot,
        .{ .kind = .drying },
        .{ .kind = .drying, .radius = 40, .points = .{ .xy = &.{.{ 300, 200 }} } },
        .{ .kind = .drying, .radius = 40, .points = .{ .xy = &.{ .{ 300, 200 }, .{ 300, 200 } } } },
        .{ .kind = .drying, .radius = 40, .points = .{ .xy = &.{ .{ big, -big }, .{ big, big } } } },
    }) |s| {
        const patch = try heal.apply(gpa, pixels, TestFilm.w, s);
        defer patch.deinit(gpa);
        try std.testing.expect(!patch.found);
        try std.testing.expectEqualSlices(f16, before, pixels);
    }
}

test "damaged values do no harm" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa, -0.06);
    defer gpa.free(pixels);
    const big = std.math.maxInt(i32);
    for ([_]heal.Spot{
        .{ .kind = .drying, .radius = -5, .points = .{ .xy = &.{ .{ 0, 0 }, .{ 1199, 419 } } } },
        .{ .kind = .drying, .radius = 1e9, .points = .{ .xy = &.{ .{ 10, 10 }, .{ -big, big } } } },
        // Back and forth, and out of the picture.
        .{ .kind = .drying, .radius = 30, .points = .{ .xy = &.{ .{ -200, 200 }, .{ 1100, 210 }, .{ -100, 190 }, .{ 600, 900 } } } },
    }) |s| (try heal.apply(gpa, pixels, TestFilm.w, s)).deinit(gpa);
    for (pixels) |p| try std.testing.expect(std.math.isFinite(p));
}
