//! Takes away edges where a wave of developer or another bath stopped for a moment.
//!
//! On one side of such an edge the film is thinner than on the other, but the area it
//! belongs to is as large as the picture, runs out of it, or fades into the rest. So
//! there is no inside that could be evened out, as in `spill.zig` and `patch.zig`. What
//! shows is the edge, as nobody can see a change that is spread over a wide distance.
//!
//! So the brush is painted along the edge. The film under it is laid out straight, as
//! for `drying.zig`, and the edge is the path through it with the clearest step from one
//! side to the other. The step is then measured along it, and taken away by a field that
//! jumps by just as much there, is smooth everywhere else, and fades with distance. That
//! of a thin double layer of charges does so: at each place it is the angle at which the
//! edge is seen from there, as a share of a full turn, times the step. Around a closed
//! edge it would be the whole step inside and nothing outside.
const std = @import("std");
const drying = @import("drying.zig");
const heal = @import("heal.zig");
const median = heal.median;
const masks = @import("../masks/masks.zig");
const parallel = @import("../../core/parallel.zig");
const Vec = @import("../../core/geometry/geometry.zig").Vec;

/// Rows between the two sides that are compared: edges can be soft.
const gaps = [_]f32{ 1, 3, 7, 15 };
/// Rows on each side that are compared.
fn wide(gap: f32) f32 {
    return 8 + gap;
}
/// The smallest step, in stops.
const faintest = 0.012;
/// In how many places along an edge its step has to show, and how many times larger it
/// has to be than it varies. Edges that can be seen get 0.77 and 1 or more. Of strokes at
/// random, only those along the edge of a cloud or a branch do.
const most_shown = 0.72;
const clear = 0.9;
/// How much larger than usual the step may be in places.
const most_uneven = 1.25;
/// How soft an edge may be, in rows. The last one stands for anything softer, which is
/// part of the picture.
const softness = [_]f32{ 0.7, 1, 1.5, 2, 3, 4, 6, 8, 12, 24 };
/// Pixels between places where the field is worked out, away from the edge.
const cell = 16;
/// Pixels per piece of the edge that the field is the sum of.
const piece = 24;

fn clamped(radius: f32) f32 {
    return std.math.clamp(radius, 4, 2000);
}

/// How far from the stroke the film is changed.
pub fn reachBeyond(s: heal.Spot) f32 {
    var length: f32 = 0;
    const xy = s.points.xy;
    for (xy, 0..) |p, i| length += masks.length(masks.sub(masks.vec(p), masks.vec(xy[i -| 1])));
    const radius = clamped(s.radius);
    return std.math.clamp(0.5 * length, 2 * radius, @max(2 * radius, 1200));
}

/// Take the edge under a stroke away. Returns false, with nothing changed, if there is
/// none. `area` is all within reach.
pub fn apply(gpa: std.mem.Allocator, pixels: []f16, w: usize, s: heal.Spot, area: heal.Area) !bool {
    if (area.isEmpty()) return false;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const looked = try lookUnder(arena, pixels, w, s, true) orelse return false;
    const path = looked.path;
    const edge = looked.edge;

    const reach = reachBeyond(s);
    var line = path;
    line.points = edge.points;
    line.across = 1;
    line.reach = 3 * cell + 3 * edge.soft;
    line.rows = 1;
    // Pieces of the edge, each with one step.
    const every: usize = @intFromFloat(@max(1, @round(piece / path.along)));
    var pieces: std.ArrayList(Piece) = .empty;
    var i: usize = 0;
    while (i < looked.columns) {
        const j = @min(looked.columns, i + every);
        var sum: f32 = 0;
        for (edge.step[i..j]) |v| sum += v;
        try pieces.append(arena, .{ .a = edge.points[i], .b = edge.points[j], .step = sum / @as(f32, @floatFromInt(j - i)) });
        i = j;
    }
    const gw = area.width() / cell + 2;
    const gh = area.height() / cell + 2;
    const field = try arena.alloc(f32, gw * gh);
    const fade = try arena.alloc(f32, gw * gh);
    parallel.balanced(gh, Seeing{ .out = field, .fade = fade, .w = gw, .area = area, .pieces = pieces.items, .spot = s, .reach = reach }, Seeing.run);
    parallel.balanced(area.height(), Taking{ .pixels = pixels, .stride = w, .area = area, .line = &line, .field = field, .fade = fade, .gw = gw, .gh = gh, .pieces = pieces.items, .every = every, .columns = looked.columns, .soft = edge.soft }, Taking.run);
    return true;
}

pub const Judged = struct {
    /// Stops of light more on one side than on the other.
    step: f32,
    /// How many times larger that is than it varies along the edge.
    clear: f32,
    /// In how much of its length the step shows.
    shown: f32,
    /// Whether it is clearly sharper than the edges of clouds are. A stroke by hand
    /// needn't be, but of the many places a search tries, too many others are clouds.
    sharp: bool,
};

/// The edge under a stroke, without taking it away. Stays in the calling thread, as many
/// are looked at side by side.
pub fn judge(gpa: std.mem.Allocator, pixels: []const f16, w: usize, s: heal.Spot) !?Judged {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const looked = try lookUnder(arena_state.allocator(), pixels, w, s, false) orelse return null;
    return looked.edge.judged;
}

const Looked = struct { path: drying.Path, columns: usize, edge: Edge };

fn lookUnder(arena: std.mem.Allocator, pixels: []const f16, w: usize, s: heal.Spot, spread: bool) !?Looked {
    const h = pixels.len / w;
    const radius = clamped(s.radius);
    const path = try drying.Path.init(arena, s.points.xy, radius, w, h) orelse return null;
    if (path.columns < 8) return null;
    const near: heal.Area = .around(s, path.reach + radius, w, h);
    if (near.isEmpty()) return null;
    const places = try arena.alloc(drying.Place, near.width() * near.height());
    const placing: drying.Placing = .{ .path = &path, .area = near, .out = places };
    if (spread) parallel.rows(near.height(), placing, drying.Placing.run) else placing.run(0, near.height());
    const strip = try drying.Strip.init(arena, pixels, w, near, places, &path);
    return .{ .path = path, .columns = strip.w, .edge = try Edge.trace(arena, &strip, &path, radius, w, h) orelse return null };
}

const Piece = struct { a: Vec, b: Vec, step: f32 };

/// The field at a place: jumps by the step across each piece.
fn seen(pieces: []const Piece, p: Vec) f32 {
    var sum: f32 = 0;
    for (pieces) |q| {
        const a = masks.sub(q.a, p);
        const b = masks.sub(q.b, p);
        sum += q.step * std.math.atan2(a.x * b.y - a.y * b.x, masks.dot(a, b));
    }
    return sum / std.math.tau;
}

const Edge = struct {
    /// One more than there are columns.
    points: []Vec,
    /// How much more light comes through on the side of the higher rows, in each column.
    step: []f32,
    /// Pixels from its middle to where it is mostly over.
    soft: f32,
    judged: Judged,

    fn trace(arena: std.mem.Allocator, s: *const drying.Strip, path: *const drying.Path, radius: f32, w: usize, h: usize) !?Edge {
        const sums = try s.running(arena);
        const stands = try arena.alloc(f32, s.w * s.h);
        const best = try arena.alloc(f32, s.w * s.h);
        const from = try arena.alloc(i8, s.w * s.h);
        const work = try arena.alloc(f32, s.w * s.h);
        const middle = try arena.alloc(f32, s.w);
        var most: f32 = 0;
        var gap: f32 = 0;
        for (gaps) |g| {
            // The middle of the edge has to be under the brush.
            const margin: usize = @intFromFloat(@max(g + 3, @floor((path.reach - radius) / path.across)));
            if (s.h < 2 * margin + 3) break;
            var n: usize = 0;
            for (0..s.h) |y| for (0..s.w) |x| {
                const o = &stands[y * s.w + x];
                o.* = 0;
                if (y < margin or y + margin >= s.h) continue;
                const c: f32 = @floatFromInt(y);
                const lo = s.part(sums, x, c - g - wide(g), c - g) orelse continue;
                const hi = s.part(sums, x, c + g, c + g + wide(g)) orelse continue;
                o.* = hi - lo;
                work[n] = @abs(o.*);
                n += 1;
            };
            if (n == 0) continue;
            const usual = @max(1e-4, 1.48 * median(work[0..n]));
            for ([_]f32{ -1, 1 }) |sign| {
                for (0..s.w) |x| for (margin..s.h - margin) |y| {
                    const i = y * s.w + x;
                    const v = std.math.clamp(sign * stands[i] / usual, -3, 3);
                    if (x == 0) {
                        best[i] = v;
                        continue;
                    }
                    var top = -std.math.inf(f32);
                    for ([_]i8{ 0, -1, 1, -2, 2, -3, 3 }) |by| {
                        const y0 = @as(i64, @intCast(y)) + by;
                        if (y0 < margin or y0 >= s.h - margin) continue;
                        const bend: f32 = @floatFromInt(by);
                        const sum = best[@as(usize, @intCast(y0)) * s.w + x - 1] - 0.15 * bend * bend;
                        if (sum > top) {
                            top = sum;
                            from[i] = by;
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
                gap = g;
                var y = end;
                var x = s.w;
                while (x > 0) {
                    x -= 1;
                    middle[x] = @floatFromInt(y);
                    if (x > 0) y = @intCast(@as(i64, @intCast(y)) + from[y * s.w + x]);
                }
            }
        }
        if (gap == 0) return null;
        try drying.smooth(arena, middle, 2);

        // How soft it is, from all of it together.
        const half: usize = @min(s.h / 2, 60);
        const profile = try arena.alloc(f32, 2 * half);
        for (profile, 0..) |*o, k| {
            var n: usize = 0;
            for (middle, 0..) |m, x| {
                const c = m + @as(f32, @floatFromInt(k)) - @as(f32, @floatFromInt(half));
                const v = s.part(sums, x, c, c + 1) orelse continue;
                const lo = s.part(sums, x, m - gap - wide(gap), m - gap) orelse continue;
                const hi = s.part(sums, x, m + gap, m + gap + wide(gap)) orelse continue;
                work[n] = v - (lo + hi) / 2;
                n += 1;
            }
            o.* = if (n * 2 > s.w) median(work[0..n]) else std.math.nan(f32);
        }
        var soft: f32 = 0;
        var step: f32 = 0;
        var least = std.math.inf(f32);
        // The same with a head start for the softer ones.
        var least_sharp = std.math.inf(f32);
        var sharp = false;
        for (softness) |width| {
            const e = fit(profile, half, width) orelse continue;
            const rows = @max(16, 4 * width);
            const ahead = e.left * @min(1, @as(f32, @floatFromInt(half)) / rows);
            if (ahead < least_sharp) {
                least_sharp = ahead;
                sharp = width != softness[softness.len - 1];
            }
            if (e.left < least) {
                least = e.left;
                soft = width;
                step = e.step;
            }
        }
        if (soft == 0 or soft == softness[softness.len - 1] or @abs(step) < faintest) return null;

        // The step all along it, less the slope of the picture there.
        const at = try arena.alloc(f32, s.w);
        const g = @max(gap, @ceil(1.5 * soft));
        const n_w = wide(g);
        for (at, middle, 0..) |*o, m, x| {
            const a1 = s.part(sums, x, m - g - n_w, m - g) orelse std.math.nan(f32);
            const b1 = s.part(sums, x, m + g, m + g + n_w) orelse std.math.nan(f32);
            const a2 = s.part(sums, x, m - g - 2 * n_w, m - g - n_w) orelse a1;
            const b2 = s.part(sums, x, m + g + n_w, m + g + 2 * n_w) orelse b1;
            const slope = 0.5 * ((a1 - a2) + (b2 - b1)) / n_w;
            o.* = b1 - a1 - slope * (2 * g + n_w);
        }
        // Along an edge the same step shows nearly everywhere. Clouds and grain have some
        // here and some there.
        var known: usize = 0;
        var shown: usize = 0;
        for (at) |v| if (!std.math.isNan(v)) {
            work[known] = v;
            known += 1;
            shown += @intFromBool(v / step > 0.3);
        };
        if (2 * known < s.w) return null;
        const usual = median(work[0..known]);
        for (work[0..known]) |*v| v.* = @abs(v.* - usual);
        const spread = 1.48 * median(work[0..known]);
        const share = @as(f32, @floatFromInt(shown)) / @as(f32, @floatFromInt(known));
        if (share < most_shown or @abs(usual) < clear * spread or @abs(usual) < faintest) return null;

        const steps = try arena.alloc(f32, s.w);
        const span: usize = @intFromFloat(@ceil(@max(6, 1.2 * radius / path.along)));
        for (steps, 0..) |*o, x| {
            var n: usize = 0;
            for (at[x -| span..@min(s.w, x + span + 1)]) |v| if (!std.math.isNan(v)) {
                work[n] = v;
                n += 1;
            };
            const v = median(work[0..n]);
            // It may fade out, but never goes the other way, and where it is much larger, a
            // cloud ends there as well.
            o.* = if (v * usual > 0) std.math.copysign(@min(@abs(v), most_uneven * @abs(usual)), v) else 0;
        }
        try drying.smooth(arena, steps, @as(f32, @floatFromInt(span)) / 2);

        const points = try arena.alloc(Vec, s.w + 1);
        const zero: f32 = @floatFromInt(path.rows / 2);
        for (points, 0..) |*o, x| {
            const p = path.points[x];
            const d = masks.sub(path.points[@min(path.points.len - 1, x + 1)], path.points[x -| 1]);
            const len = @max(1e-3, masks.length(d));
            const m = (middle[x -| 1] + middle[@min(s.w - 1, x)]) / 2;
            const by = (m - 0.5 - zero) * path.across;
            o.* = .{ .x = p.x - d.y / len * by, .y = p.y + d.x / len * by };
        }
        // Where the stroke ends, so does the step, but not where the picture does.
        const ends: usize = @intFromFloat(@ceil(radius / path.along));
        for ([_]bool{ false, true }) |last| {
            const p = if (last) points[s.w] else points[0];
            if (p.x < 0 or p.y < 0 or p.x >= @as(f32, @floatFromInt(w)) or p.y >= @as(f32, @floatFromInt(h))) continue;
            for (0..@min(s.w / 2, 2 * ends)) |k| {
                const t = std.math.clamp(@as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(2 * ends)), 0, 1);
                steps[if (last) s.w - 1 - k else k] *= t * t * (3 - 2 * t);
            }
        }
        return .{ .points = points, .step = steps, .soft = soft * path.across, .judged = .{ .step = usual, .clear = @abs(usual) / @max(1e-4, spread), .shown = share, .sharp = sharp } };
    }

    const Fitted = struct { left: f32, step: f32 };
    /// The profile as a level, a slope and a soft step.
    fn fit(profile: []const f32, half: usize, width: f32) ?Fitted {
        // By least squares, with the odd part only: level and even parts drop out.
        var xx: f64 = 0;
        var xs: f64 = 0;
        var ss: f64 = 0;
        var xv: f64 = 0;
        var sv: f64 = 0;
        var vv: f64 = 0;
        var n: f64 = 0;
        for (0..@min(half, @as(usize, @intFromFloat(@max(16, 4 * width))))) |k| {
            const v = (profile[half + k] - profile[half - 1 - k]) / 2;
            if (std.math.isNan(v)) continue;
            const x = @as(f64, @floatFromInt(k)) + 0.5;
            const r: f64 = std.math.tanh(x / width) / 2;
            xx += x * x;
            xs += x * r;
            ss += r * r;
            xv += x * v;
            sv += r * v;
            vv += v * v;
            n += 1;
        }
        const det = xx * ss - xs * xs;
        if (det <= 1e-6 * xx * ss) return null;
        const slope = (xv * ss - sv * xs) / det;
        const step = (sv * xx - xv * xs) / det;
        return .{ .left = @floatCast((vv - slope * xv - step * sv) / n), .step = @floatCast(step) };
    }
};

const Seeing = struct {
    out: []f32,
    fade: []f32,
    w: usize,
    area: heal.Area,
    pieces: []const Piece,
    spot: heal.Spot,
    reach: f32,
    fn run(t: Seeing, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..t.w) |x| {
            const p: Vec = .{ .x = @floatFromInt(t.area.x0 + x * cell), .y = @floatFromInt(t.area.y0 + y * cell) };
            t.out[y * t.w + x] = seen(t.pieces, p);
            const d = std.math.clamp((t.reach - t.spot.distance(p, false)) / (0.8 * t.reach), 0, 1);
            t.fade[y * t.w + x] = d * d * (3 - 2 * d);
        };
    }
};

const Taking = struct {
    pixels: []f16,
    stride: usize,
    area: heal.Area,
    /// The edge itself.
    line: *const drying.Path,
    field: []const f32,
    fade: []const f32,
    gw: usize,
    gh: usize,
    pieces: []const Piece,
    every: usize,
    columns: usize,
    soft: f32,
    fn run(t: Taking, y0: usize, y1: usize) void {
        // A stretch of a row at a time, as places for all of it would take much memory.
        var places: [512]drying.Place = undefined;
        for (y0..y1) |row| {
            var x0: usize = t.area.x0;
            while (x0 < t.area.x1) : (x0 += places.len) {
                const x1 = @min(t.area.x1, x0 + places.len);
                const y = t.area.y0 + row;
                drying.Placing.run(.{ .path = t.line, .area = .{ .x0 = x0, .y0 = y, .x1 = x1, .y1 = y + 1 }, .out = places[0 .. x1 - x0] }, 0, 1);
                for (t.pixels[y * t.stride ..][x0..x1], places[0 .. x1 - x0], x0..) |*o, q, x| {
                    const by = t.at(x, y, q);
                    if (by != 0) o.* = @floatCast(@as(f32, o.*) * @exp2(-by));
                }
            }
        }
    }
    fn at(t: Taking, x: usize, y: usize, q: drying.Place) f32 {
        const gx = @as(f32, @floatFromInt(x - t.area.x0)) / cell;
        const gy = @as(f32, @floatFromInt(y - t.area.y0)) / cell;
        const fade = heal.between(t.fade, t.gw, t.gh, gx, gy);
        if (fade <= 0) return 0;
        if (std.math.isNan(q.x)) return fade * heal.between(t.field, t.gw, t.gh, gx, gy);
        // Close to the edge the field jumps, and the jump is made as soft as the edge is.
        const by = seen(t.pieces, .{ .x = @floatFromInt(x), .y = @floatFromInt(y) });
        const column: usize = @min(t.columns - 1, @as(usize, @intFromFloat(q.x)));
        const step = t.pieces[@min(t.pieces.len - 1, column / t.every)].step;
        const side: f32 = if (q.y >= 0) 0.5 else -0.5;
        return fade * (by + step * (std.math.tanh(q.y / t.soft) / 2 - side));
    }
};

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 1000;
    const h = 700;

    /// Where the edge is, for each column.
    fn line(x: f32) f32 {
        return 350 + 60 * @sin(x / 300);
    }
    /// Haze, with a cloud across the edge that has more contrast than it.
    fn clean(x: f32, y: f32) f32 {
        const d = @sqrt((x - 620) * (x - 620) / 4 + (y - 340) * (y - 340));
        return -3 + 0.0003 * y - 0.15 * (0.5 - 0.5 * std.math.tanh((d - 45) / 12));
    }
    fn make(gpa: std.mem.Allocator, step: f32, soft: f32) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(3);
        for (pixels, 0..) |*p, i| {
            const x: f32 = @floatFromInt(i % w);
            const y: f32 = @floatFromInt(i / w);
            const added = step / 2 * std.math.tanh((y - line(x)) / soft);
            p.* = @floatCast(@exp2(clean(x, y) + added + 0.06 * random.random().floatNorm(f32)));
        }
        return pixels;
    }
    /// The step left across the edge, on average over `x0` to `x1`.
    fn left(pixels: []const f16, x0: usize, x1: usize, off: f32) f32 {
        var sum: f32 = 0;
        for (x0..x1) |x| for (0..20) |k| {
            const fx: f32 = @floatFromInt(x);
            for ([_]f32{ -1, 1 }) |side| {
                const y = @round(line(fx) + side * (off + @as(f32, @floatFromInt(k))));
                sum += side * (@log2(@as(f32, pixels[@as(usize, @intFromFloat(y)) * w + x])) - clean(fx, y));
            }
        };
        return sum / @as(f32, @floatFromInt((x1 - x0) * 20));
    }
    /// All the way across the picture, not quite along the edge.
    fn stroke(turned: bool) [11][2]i32 {
        var xy: [11][2]i32 = undefined;
        for (&xy, 0..) |*p, i| {
            const k = if (turned) xy.len - 1 - i else i;
            const x: f32 = @as(f32, @floatFromInt(k)) * 110 - 50;
            p.* = .{ @intFromFloat(x), @intFromFloat(line(x) + @as(f32, if (i % 2 == 0) 9 else -9)) };
        }
        return xy;
    }
    fn repair(pixels: []f16, s: heal.Spot) !bool {
        return apply(std.testing.allocator, pixels, w, s, .around(s, reachBeyond(s), w, h));
    }
};

test "an edge goes, sharp or soft, drawn either way" {
    const gpa = std.testing.allocator;
    for ([_]struct { f32, f32, bool }{ .{ 0.1, 4, false }, .{ -0.1, 4, true }, .{ 0.12, 20, true } }) |c| {
        const pixels = try TestFilm.make(gpa, c[0], c[1]);
        defer gpa.free(pixels);
        const xy = TestFilm.stroke(c[2]);
        const off = 2 * c[1];
        try std.testing.expect(@abs(TestFilm.left(pixels, 100, 900, off)) > 0.09);
        try std.testing.expect(try TestFilm.repair(pixels, .{ .kind = .edge, .radius = 60, .points = .{ .xy = &xy } }));
        // Where the cloud ends right along the edge, the two can't quite be told apart,
        // least of all if both are soft.
        const cloudy: f32 = if (c[1] > 10) 0.05 else 0.03;
        for ([_]struct { usize, usize, f32 }{ .{ 20, 250, 0.015 }, .{ 250, 420, 0.015 }, .{ 420, 800, cloudy }, .{ 800, 980, 0.02 } }) |part| {
            try std.testing.expect(@abs(TestFilm.left(pixels, part[0], part[1], off)) < part[2]);
        }
    }
}

test "without an edge nothing is changed" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa, 0, 4);
    defer gpa.free(pixels);
    const before = try gpa.dupe(f16, pixels);
    defer gpa.free(before);
    const xy = TestFilm.stroke(false);
    const big = std.math.maxInt(i32);
    for ([_]heal.Spot{
        .{ .kind = .edge, .radius = 60, .points = .{ .xy = &xy } },
        .{ .kind = .edge, .radius = 30, .points = .{ .xy = &.{ .{ 100, 100 }, .{ 400, 130 } } } },
        // Damaged, or no stroke at all.
        .{ .kind = .edge, .points = .{ .xy = &.{.{ 100, 100 }} } },
        .{ .kind = .edge, .radius = -5, .points = .{ .xy = &.{ .{ 10, 10 }, .{ 11, 10 } } } },
        .{ .kind = .edge, .radius = 1e9, .points = .{ .xy = &.{ .{ 10, 10 }, .{ -big, big } } } },
    }) |s| {
        try std.testing.expect(!try TestFilm.repair(pixels, s));
        try std.testing.expectEqualSlices(f16, before, pixels);
    }
}
