//! Takes away round patches where the film came out lighter or darker.
//!
//! The window in the back of the camera, or a drop, can leave a disc with an edge.
//! Often all it did is to change the density by much the same amount everywhere
//! inside, over a picture that is still all there.
//! So nothing is copied from elsewhere: the step at the edge is measured, and
//! taken away from everything inside, which leaves the grain and the picture where
//! they are.
//!
//! The difficulty is to tell the edge from the picture, whose contrast may be ten
//! times that of the step. The film around the edge is laid out straight, by angle
//! and distance from the middle. What is just inside is compared with what is just
//! outside not straight across, but along the lines of the picture where they cross
//! the edge, so that they cancel out. Where they run along the edge instead, that
//! can't be done, and those places count for little. The outline is then the oval,
//! close to the circle that was drawn, along which the same step explains the most.
const std = @import("std");
const heal = @import("heal.zig");
const median = heal.median;
const masks = @import("../masks/masks.zig");
const parallel = @import("../../parallel.zig");
const Vec = @import("../frame/geometry.zig").Vec;

/// How many points an outline is saved as, not counting its middle.
const outline_points = 96;
/// Smallest and largest circle that can be drawn.
const smallest = 24;
const largest = 3000;
/// How far around the drawn circle to look, as a share of its radius.
const nearest = 0.5;
const farthest = 1.55;
/// Film this dense, in stops, or the holder, has nothing to tell.
const opaque_film = -9;
/// Directions the step is measured in on its own.
const sectors = 48;
/// The share of the edge that has to show the step, from -1 to 1, and the smallest
/// step. Patches that can be seen get 0.3 or more, even over stripes; most places
/// without one stay below, though not all.
const clear = 0.29;
const faintest = 0.035;
/// Stops from which on there is hardly a picture left inside to even out.
const strongest = 0.8;

pub const Found = union(enum) { none, too_strong, patch: heal.Spot };

/// Find the patch near a circle. `radius` of the repair is how soft its edge is, and
/// its points are the middle and then the outline, evenly by angle. The points
/// belong to `arena`.
pub fn find(gpa: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, middle: Vec, radius: f32) !Found {
    if (!(radius >= smallest and radius <= largest)) return .none;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const film: Film = try .init(a, .{ .pixels = pixels, .w = w, .h = pixels.len / w }, middle, radius);
    if (film.isOpaque(radius)) return .too_strong;

    // A rough circle first, then ever finer, letting it become an oval.
    const unit = radius / film.cell;
    var oval: Oval = .{ (radius - film.first) / film.cell, 0, 0, 0, 0 };
    var fit: Fit = .{};
    {
        const start = oval[0];
        // Up to a quarter off, as the middle may be hard to guess.
        const tries = 15;
        var fits: [tries * tries * tries]Fit = undefined;
        var ovals: [fits.len]Oval = undefined;
        for (&ovals, 0..) |*o, i| {
            const at = [3]usize{ i / (tries * tries), i / tries % tries, i % tries };
            o.* = .{ start, 0, 0, 0, 0 };
            for (at, 0..) |k, n| o[n] += (@as(f32, @floatFromInt(k)) - tries / 2) * 0.035 * unit;
        }
        parallel.rows(fits.len, Trying{ .film = &film, .ovals = &ovals, .fits = &fits }, Trying.run);
        fit.gain = -std.math.inf(f32);
        for (fits, ovals) |f, o| if (f.gain > fit.gain) {
            fit = f;
            oval = o;
        };
    }
    for ([_]struct { step: f32, bands: Bands }{
        .{ .step = 0.02, .bands = .{ .gap = 3, .wide = 14 } },
        .{ .step = 0.01, .bands = .{ .gap = 3, .wide = 12 } },
        .{ .step = 0.005, .bands = .{ .gap = 2, .wide = 10 } },
        .{ .step = 0.0025, .bands = .{ .gap = 2, .wide = 10 } },
    }) |pass| {
        fit = film.fitting(oval, pass.bands, 2);
        for (0..30) |_| {
            var better = false;
            for (0..oval.len) |k| for ([_]f32{ -2, -1, 1, 2 }) |by| {
                var next = oval;
                next[k] += by * pass.step * unit;
                if (@max(@abs(next[3]), @abs(next[4])) > 0.08 * unit) continue;
                const f = film.fitting(next, pass.bands, 2);
                if (f.gain <= fit.gain + 1e-6) continue;
                fit = f;
                oval = next;
                better = true;
            };
            if (!better) break;
        }
    }
    if (fit.clear < clear or @abs(fit.step) < faintest) return .none;

    const line = try film.follow(a, oval, fit.step);
    const xy = try arena.alloc([2]i32, outline_points + 1);
    xy[0] = whole(middle);
    for (xy[1..], 0..) |*p, i| {
        const turn = @as(f32, @floatFromInt(i)) / outline_points;
        const r = film.first + around(line, turn) * film.cell;
        p.* = whole(.{ .x = middle.x + r * @cos(turn * std.math.tau), .y = middle.y + r * @sin(turn * std.math.tau) });
    }
    return .{ .patch = .{ .kind = .patch, .radius = try film.softness(a, line) * film.cell, .points = .{ .xy = xy } } };
}

/// Take away the patch inside the outline of `s`. Returns false, with nothing
/// changed, if there is no step there. `area` holds all of it and `before` a copy.
pub fn apply(gpa: std.mem.Allocator, pixels: []f16, w: usize, s: heal.Spot, area: heal.Area, before: []const f16) !bool {
    if (area.isEmpty() or s.points.xy.len < 9) return false;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const middle = masks.vec(s.points.xy[0]);
    const radii = try a.alloc(f32, s.points.xy.len - 1);
    var radius: f32 = 0;
    for (radii, s.points.xy[1..]) |*r, p| {
        r.* = masks.length(masks.sub(masks.vec(p), middle));
        radius += r.* / @as(f32, @floatFromInt(radii.len));
    }
    if (!(radius >= smallest * nearest and radius <= largest * farthest)) return false;
    const film: Film = try .init(a, .{ .pixels = pixels, .w = w, .h = pixels.len / w }, middle, radius);
    const line = try a.alloc(f32, film.turns);
    for (line, 0..) |*o, t| o.* = (around(radii, film.turn(t)) - film.first) / film.cell;
    const soft = std.math.clamp(s.radius, 0.5, 200);
    const added = try film.measure(a, line, soft / film.cell) orelse return false;
    parallel.rows(area.height(), Taking{
        .pixels = pixels,
        .before = before,
        .w = w,
        .area = area,
        .middle = middle,
        .radii = radii,
        .soft = soft,
        .added = added,
    }, Taking.run);
    try Rim.even(a, pixels, w, area, middle, radii, radius, added);
    return true;
}

/// How far a place is from the outline.
pub fn distance(s: heal.Spot, p: Vec) f32 {
    const xy = s.points.xy;
    if (xy.len < 2) return std.math.inf(f32);
    var best = std.math.inf(f32);
    for (xy[1..], 0..) |b, i| best = @min(best, heal.toSegment(p, masks.vec(if (i == 0) xy[xy.len - 1] else xy[i]), masks.vec(b)));
    return @sqrt(best);
}

fn whole(p: Vec) [2]i32 {
    const limit = 1e6;
    return .{ @intFromFloat(@round(std.math.clamp(p.x, -limit, limit))), @intFromFloat(@round(std.math.clamp(p.y, -limit, limit))) };
}

/// Between values that go once around. `turn` is 0 to 1.
fn around(v: []const f32, turn: f32) f32 {
    const at = turn * @as(f32, @floatFromInt(v.len));
    const i: usize = @intFromFloat(@max(0, at));
    return std.math.lerp(v[i % v.len], v[(i + 1) % v.len], at - @as(f32, @floatFromInt(i)));
}

fn turnOf(d: Vec) f32 {
    const turn = std.math.atan2(d.y, d.x) / std.math.tau;
    return if (turn < 0) turn + 1 else turn;
}

/// Radius, how far its middle is off, and how oval it is, in cells.
const Oval = [5]f32;

/// What is compared: `wide` cells on each side, `gap` cells off the edge.
const Bands = struct { gap: usize, wide: usize };

const Fit = struct {
    /// How much smaller the differences get by taking the step away.
    gain: f32 = 0,
    step: f32 = 0,
    /// The same as a share of the most possible.
    clear: f32 = 0,
};

const Trying = struct {
    film: *const Film,
    ovals: []const Oval,
    fits: []Fit,

    fn run(t: Trying, from: usize, to: usize) void {
        for (t.ovals[from..to], t.fits[from..to]) |o, *f| f.* = t.film.fitting(o, .{ .gap = 4, .wide = 20 }, 8);
    }
};

/// What the patch adds: a level, and waves around the edge, which fade towards the
/// middle the sooner the shorter they are, as a stretched skin would.
const Added = struct {
    const waves = 5;
    const count = 1 + 2 * waves;

    /// The level, then a pair for each wave.
    k: [count]f32 = @splat(0),

    /// `d` is from the middle, 1 at the edge.
    fn parts(d: Vec) [count]f32 {
        var out: [count]f32 = undefined;
        out[0] = 1;
        var q = d;
        for (0..waves) |i| {
            out[1 + 2 * i] = q.x;
            out[2 + 2 * i] = q.y;
            q = .{ .x = q.x * d.x - q.y * d.y, .y = q.x * d.y + q.y * d.x };
        }
        return out;
    }
    /// The step never changes its direction.
    fn at(a: Added, d: Vec) f32 {
        const v = a.sum(parts(d));
        return if (a.k[0] < 0) @min(0, v) else @max(0, v);
    }
    fn sum(a: Added, p: [count]f32) f32 {
        var v: f32 = 0;
        for (a.k, p) |k, x| v += k * x;
        return v;
    }
};

const Scan = struct {
    pixels: []const f16,
    w: usize,
    h: usize,

    fn at(s: Scan, p: Vec) f32 {
        if (!(p.x >= 0 and p.y >= 0 and p.x < @as(f32, @floatFromInt(s.w)) and p.y < @as(f32, @floatFromInt(s.h)))) return 2 * opaque_film;
        return @log2(@max(1e-4, @as(f32, s.pixels[@as(usize, @intFromFloat(p.y)) * s.w + @as(usize, @intFromFloat(p.x))])));
    }
};

/// A ring of film around the edge, laid out straight: a row for each direction, and
/// a column for each distance from the middle. In stops.
const Film = struct {
    /// Pixels per column, and per row at the radius that was drawn.
    cell: f32,
    /// Distance of the first column from the middle, in pixels.
    first: f32,
    turns: usize,
    n: usize,
    light: []f32,
    /// How many rows the lines of the picture move by for each column.
    lean: []f32,
    /// How much a place counts: less where the picture changes across the edge in
    /// a way that following its lines doesn't explain.
    trust: []f32,

    fn init(arena: std.mem.Allocator, scan: Scan, middle: Vec, radius: f32) !Film {
        const cell = @max(1, radius / 200);
        const turns: usize = @intFromFloat(@round(std.math.tau * radius / cell));
        const n: usize = @intFromFloat((farthest - nearest) * radius / cell);
        const f: Film = .{
            .cell = cell,
            .first = nearest * radius,
            .turns = turns,
            .n = n,
            .light = try arena.alloc(f32, turns * n),
            .lean = try arena.alloc(f32, turns * n),
            .trust = try arena.alloc(f32, turns * n),
        };
        parallel.rows(turns, Laying{ .film = &f, .scan = scan, .middle = middle }, Laying.run);

        // How it changes along the edge and across it, without most of the grain.
        const smooth = try arena.alloc(f32, turns * n);
        for (smooth, f.light) |*o, v| o.* = @max(opaque_film, v);
        try f.blur(arena, smooth, 2);
        const along2 = try arena.alloc(f32, turns * n);
        const both = try arena.alloc(f32, turns * n);
        const across2 = try arena.alloc(f32, turns * n);
        for (0..turns) |t| for (0..n) |m| {
            const lo = m -| 1;
            const hi = @min(n - 1, m + 1);
            const along = (smooth[(t + 1) % turns * n + m] - smooth[(t + turns - 1) % turns * n + m]) / 2;
            const across = (smooth[t * n + hi] - smooth[t * n + lo]) / @as(f32, @floatFromInt(hi - lo));
            const i = t * n + m;
            along2[i] = along * along;
            both[i] = along * across;
            across2[i] = across * across;
        };
        for ([_][]f32{ along2, both, across2 }) |v| try f.blur(arena, v, 8);

        // An edge of the patch changes nothing along it, so it has no part in
        // `lean`. What grain has makes that smaller, down to straight across.
        const noise = try f.grain(arena);
        const from_grain = 0.012 * noise * noise + 1e-9;
        const usual = 0.015; // stops per cell; the edge itself changes by as much
        for (f.lean, f.trust, along2, both, across2) |*lean, *trust, a, b, c| {
            lean.* = std.math.clamp(-b / (a + 4 * from_grain), -4, 4);
            const rest = @max(0, c - b * b / (a + from_grain));
            trust.* = 1 / (1 + rest / (usual * usual));
        }
        return f;
    }

    const Laying = struct {
        film: *const Film,
        scan: Scan,
        middle: Vec,

        fn run(l: Laying, from: usize, to: usize) void {
            const f = l.film;
            const parts: usize = @intFromFloat(@ceil(f.cell));
            const part = 1 / @as(f32, @floatFromInt(parts));
            for (from..to) |t| {
                const row = f.light[t * f.n ..][0..f.n];
                @memset(row, 0);
                for (0..parts) |j| {
                    const angle = (@as(f32, @floatFromInt(t)) + (@as(f32, @floatFromInt(j)) + 0.5) * part) / @as(f32, @floatFromInt(f.turns)) * std.math.tau;
                    const d: Vec = .{ .x = @cos(angle), .y = @sin(angle) };
                    for (row, 0..) |*o, m| for (0..parts) |i| {
                        const r = f.first + (@as(f32, @floatFromInt(m)) + (@as(f32, @floatFromInt(i)) + 0.5) * part) * f.cell;
                        // The middle of a pixel is at a whole number.
                        o.* += l.scan.at(.{ .x = l.middle.x + r * d.x + 0.5, .y = l.middle.y + r * d.y + 0.5 }) * part * part;
                    };
                }
            }
        }
    };

    /// Of a cell from those beside it, as far as they differ by grain.
    fn grain(f: *const Film, arena: std.mem.Allocator) !f32 {
        const work = try arena.alloc(f32, f.turns * f.n);
        var count: usize = 0;
        for (0..f.turns) |t| for (0..f.n) |m| {
            const v = f.light[t * f.n + m];
            if (v < opaque_film) continue;
            work[count] = @abs(v - (f.light[(t + 1) % f.turns * f.n + m] + f.light[(t + f.turns - 1) % f.turns * f.n + m]) / 2);
            count += 1;
        };
        return 1.48 / @sqrt(1.5) * median(work[0..count]);
    }

    /// Mean of a square, twice.
    fn blur(f: *const Film, arena: std.mem.Allocator, v: []f32, reach: usize) !void {
        const n = f.n;
        const other = try arena.alloc(f32, v.len);
        for (0..2) |_| {
            for (0..n) |m| {
                var sum: f64 = 0;
                for (0..2 * reach + 1) |k| sum += v[(f.turns * (reach + 1) + k - reach) % f.turns * n + m];
                for (0..f.turns) |t| {
                    other[t * n + m] = @floatCast(sum / @as(f64, @floatFromInt(2 * reach + 1)));
                    sum += @as(f64, v[(t + reach + 1) % f.turns * n + m]) - v[(t + f.turns * (reach + 1) - reach) % f.turns * n + m];
                }
            }
            for (0..f.turns) |t| {
                const row = other[t * n ..][0..n];
                var sum: f64 = 0;
                var count: f64 = 0;
                for (row[0..@min(n, reach)]) |x| {
                    sum += x;
                    count += 1;
                }
                for (v[t * n ..][0..n], 0..) |*o, m| {
                    if (m + reach < n) {
                        sum += row[m + reach];
                        count += 1;
                    }
                    if (m > reach) {
                        sum -= row[m - reach - 1];
                        count -= 1;
                    }
                    o.* = @floatCast(sum / count);
                }
            }
        }
    }

    fn turn(f: *const Film, t: usize) f32 {
        return (@as(f32, @floatFromInt(t)) + 0.5) / @as(f32, @floatFromInt(f.turns));
    }

    fn edge(f: *const Film, o: Oval, t: usize) f32 {
        const angle = f.turn(t) * std.math.tau;
        const x = @cos(angle);
        const y = @sin(angle);
        return o[0] + o[1] * x + o[2] * y + o[3] * (x * x - y * y) + o[4] * 2 * x * y;
    }

    /// Mean of the columns from `from` to `to`, counted from the edge, along the
    /// lines of the picture. Null if that is not all on the ring.
    fn band(f: *const Film, t: usize, at: f32, from: i32, to: i32) ?f32 {
        const last: f32 = @floatFromInt(f.n);
        const a = @round(at + @as(f32, @floatFromInt(from)));
        const b = @round(at + @as(f32, @floatFromInt(to)));
        if (!(a >= 0 and b <= last and b > a and at >= 0 and at < last - 0.5)) return null;
        const lean = f.lean[t * f.n + @as(usize, @intFromFloat(@round(at)))];
        const all: f32 = @floatFromInt(f.turns);
        var sum: f32 = 0;
        for (@intFromFloat(a)..@intFromFloat(b)) |m| {
            // Far round a small circle, but never more than once.
            const off = std.math.clamp(lean * (@as(f32, @floatFromInt(m)) + 0.5 - at), -all / 4, all / 4);
            const row = @as(f32, @floatFromInt(t)) + all + off;
            const i: usize = @intFromFloat(row);
            sum += std.math.lerp(f.light[i % f.turns * f.n + m], f.light[(i + 1) % f.turns * f.n + m], row - @floor(row));
        }
        return sum / (b - a);
    }

    /// Whether nearly everywhere around, the film well inside differs so much from
    /// that well outside that it can't be the picture, nor be evened out.
    fn isOpaque(f: *const Film, radius: f32) bool {
        const n: f32 = @floatFromInt(f.n);
        const at = struct {
            fn at(film: *const Film, size: f32, r: f32, limit: f32) usize {
                return @intFromFloat(std.math.clamp((r * size - film.first) / film.cell, 0, limit));
            }
        }.at;
        const inner = [2]usize{ at(f, radius, 0.52, n), at(f, radius, 0.72, n) };
        const outer = [2]usize{ at(f, radius, 1.3, n), at(f, radius, 1.5, n) };
        var known: usize = 0;
        var lighter: usize = 0;
        var denser: usize = 0;
        for (0..f.turns) |t| {
            const row = f.light[t * f.n ..][0..f.n];
            const in = mean(row[inner[0]..inner[1]]);
            const out = mean(row[outer[0]..outer[1]]);
            // Dense film inside is just what this looks for.
            if (out < opaque_film) continue;
            known += 1;
            lighter += @intFromBool(in - out > strongest);
            denser += @intFromBool(out - in > strongest);
        }
        return 4 * known > f.turns and 10 * @max(lighter, denser) > 9 * known;
    }

    const Jump = struct { by: f32, trust: f32 };

    /// How much lighter it is just inside than just outside.
    fn jump(f: *const Film, t: usize, at: f32, bands: Bands) ?Jump {
        const gap: i32 = @intCast(bands.gap);
        // A small patch has no room for wide ones.
        const wide: i32 = @intCast(@max(3, @min(bands.wide, f.n / 6)));
        const in = f.band(t, at, -gap - wide, -gap) orelse return null;
        const out = f.band(t, at, gap, gap + wide) orelse return null;
        if (in < opaque_film or out < opaque_film) return null;
        return .{ .by = in - out, .trust = f.trust[t * f.n + @as(usize, @intFromFloat(@round(at)))] };
    }

    /// How well a single step all along an outline explains the differences
    /// across it. Those much larger than the step can't add much to that, nor
    /// take much away, as they are part of the picture.
    fn fitting(f: *const Film, o: Oval, bands: Bands, every: usize) Fit {
        // Steps from 0.02 to 0.6 stops, both ways.
        const steps = 30;
        var gains: [2 * steps]f32 = @splat(0);
        var all: f32 = 0;
        var tried: f32 = 0;
        var t: usize = 0;
        while (t < f.turns) : (t += every) {
            tried += 1;
            const j = f.jump(t, f.edge(o, t), bands) orelse continue;
            all += j.trust;
            for (&gains, 0..) |*g, k| g.* += j.trust * (@abs(j.by) - @abs(j.by - stepOf(k)));
        }
        var best: usize = 0;
        for (gains, 0..) |g, k| if (g > gains[best]) {
            best = k;
        };
        const step = stepOf(best);
        // Half of it may be outside the picture, but not nearly all.
        const known = all > 0.05 * tried;
        return .{ .gain = gains[best] / tried, .step = step, .clear = if (known) gains[best] / (@abs(step) * all) else 0 };
    }
    fn stepOf(k: usize) f32 {
        const v = 0.02 * @as(f32, @floatFromInt(k / 2 + 1));
        return if (k % 2 == 0) v else -v;
    }

    /// The outline for each row: the oval, moved a few cells to where the edge is.
    fn follow(f: *const Film, arena: std.mem.Allocator, o: Oval, step: f32) ![]f32 {
        const reach = 8;
        const w = 2 * reach + 1;
        const every = 4;
        const n = f.turns / every;
        const gains = try arena.alloc([w]f32, n);
        for (gains, 0..) |*row, i| for (row, 0..) |*g, k| {
            const off = @as(f32, @floatFromInt(k)) - reach;
            g.* = -0.004 * off * off;
            for (0..every) |j| {
                const t = i * every + j;
                const v = f.jump(t, f.edge(o, t) + off, .{ .gap = 1, .wide = 7 }) orelse continue;
                g.* += v.trust * (@abs(v.by) - @abs(v.by - step)) / @abs(step) / every;
            }
        };
        // The best way around. Twice, so that the middle of it is a closed line.
        const best = try arena.alloc([w]f32, 2 * n);
        const from = try arena.alloc([w]usize, 2 * n);
        for (best, from, 0..) |*row, *back, i| for (row, back, 0..) |*b, *way, k| {
            b.* = gains[i % n][k];
            way.* = k;
            if (i == 0) continue;
            var top = -std.math.inf(f32);
            for ([_]usize{ k, k -| 1, @min(w - 1, k + 1) }) |q| {
                const v = best[i - 1][q] - @as(f32, if (q == k) 0 else 0.5);
                if (v > top) {
                    top = v;
                    way.* = q;
                }
            }
            b.* += top;
        };
        var k: usize = 0;
        for (best[2 * n - 1], 0..) |b, i| if (b > best[2 * n - 1][k]) {
            k = i;
        };
        const offs = try arena.alloc(f32, n);
        var i = 2 * n;
        while (i > 0) {
            i -= 1;
            if (i >= n / 2 and i < n / 2 + n) offs[i % n] = @as(f32, @floatFromInt(k)) - reach;
            k = from[i][k];
        }
        const line = try arena.alloc(f32, f.turns);
        for (line, 0..) |*v, t| {
            var sum: f32 = 0;
            var weight: f32 = 0;
            for (0..25) |j| {
                const d = @as(f32, @floatFromInt(j)) - 12;
                const g = @exp(-d * d / 32);
                sum += g * offs[(@min(n - 1, t / every) + 12 * n + j - 12) % n];
                weight += g;
            }
            v.* = f.edge(o, t) + sum / weight;
        }
        return line;
    }

    /// How gradual the edge is, in cells, as `share` counts it.
    fn softness(f: *const Film, arena: std.mem.Allocator, line: []const f32) !f32 {
        const reach = 12;
        const work = try arena.alloc(f32, f.turns);
        var profile: [2 * reach]f32 = undefined;
        for (&profile, 0..) |*o, i| {
            const d = @as(i32, @intCast(i)) - reach;
            var n: usize = 0;
            for (line, 0..) |at, t| {
                const j = f.jump(t, at, .{ .gap = 3, .wide = 12 }) orelse continue;
                if (j.trust < 0.5) continue;
                const out = f.band(t, at, 6, reach) orelse continue;
                const in = f.band(t, at, -reach, -6) orelse continue;
                work[n] = (f.band(t, at, d, d + 1) orelse continue) - (in + out) / 2;
                n += 1;
            }
            o.* = median(work[0..n]);
        }
        var best: f32 = 1;
        var least = std.math.inf(f32);
        var soft: f32 = 0.3;
        while (soft < 8) : (soft *= 1.2) {
            var mm: f32 = 0;
            var mv: f32 = 0;
            var vv: f32 = 0;
            for (profile, 0..) |v, i| {
                const m = share((@as(f32, @floatFromInt(i)) + 0.5 - reach) / soft) - 0.5;
                mm += m * m;
                mv += m * v;
                vv += v * v;
            }
            const left = vv - mv * mv / mm;
            if (left < least) {
                least = left;
                best = soft;
            }
        }
        return best;
    }

    /// The step along an outline, as it goes around. `soft`
    /// is in cells.
    fn measure(f: *const Film, arena: std.mem.Allocator, line: []const f32, soft: f32) !?Added {
        const bands: Bands = .{ .gap = 3, .wide = 12 };
        // A soft edge reaches into what is compared, so that shows less than all of it.
        var seen: f32 = 0;
        for (0..bands.wide) |i| {
            const d = (@as(f32, @floatFromInt(bands.gap + i)) + 0.5) / soft;
            seen += (share(-d) - share(d)) / @as(f32, @floatFromInt(bands.wide));
        }
        seen = @max(0.5, seen);
        const work = try arena.alloc(f32, f.turns);
        var steps: [sectors]struct { x: f32, y: f32, by: f32, weight: f32 } = undefined;
        var known: usize = 0;
        for (0..sectors) |s| {
            const from = s * f.turns / sectors;
            const to = (s + 1) * f.turns / sectors;
            var n: usize = 0;
            var weight: f32 = 0;
            for (from..to) |t| {
                const j = f.jump(t, line[t], bands) orelse continue;
                work[n] = j.by;
                n += 1;
                weight += j.trust;
            }
            // Partly outside the film: what is left is its border, not the picture.
            if (5 * n < 4 * (to - from)) continue;
            const angle = (@as(f32, @floatFromInt(s)) + 0.5) / sectors * std.math.tau;
            steps[known] = .{ .x = @cos(angle), .y = @sin(angle), .by = median(work[0..n]) / seen, .weight = weight / @as(f32, @floatFromInt(to - from)) };
            known += 1;
        }
        if (known < sectors / 6) return null;

        // A few sectors may have got it wrong, and must not matter.
        var added: Added = .{};
        added.k[0] = weighted(steps[0..known]);
        if (@abs(added.k[0]) < 0.005) return null;
        const n = Added.count;
        for (0..20) |_| {
            var m: [n][n + 1]f64 = @splat(@splat(0));
            var all: f64 = 0;
            for (steps[0..known]) |s| {
                const p = Added.parts(.{ .x = s.x, .y = s.y });
                const weight = s.weight / @max(0.02, @abs(s.by - added.sum(p)));
                all += weight;
                for (0..n) |i| {
                    for (0..n) |j| m[i][j] += weight * p[i] * p[j];
                    m[i][n] += weight * p[i] * s.by;
                }
            }
            // No more unevenness than there is reason for, least of all in short waves.
            for (1..n) |i| {
                const wave: f64 = @floatFromInt((i + 1) / 2);
                m[i][i] += 0.03 * wave * wave * all;
            }
            for (0..n) |i| for (i + 1..n) |k| {
                const by = m[k][i] / m[i][i];
                for (i..n + 1) |j| m[k][j] -= by * m[i][j];
            };
            var i: usize = n;
            while (i > 0) {
                i -= 1;
                var v = m[i][n];
                for (i + 1..n) |j| v -= m[i][j] * added.k[j];
                added.k[i] = @floatCast(v / m[i][i]);
            }
        }
        for (added.k) |k| if (!std.math.isFinite(k)) return null;
        return added;
    }

    /// The middle one, counting each by its weight. Sorts them.
    fn weighted(steps: anytype) f32 {
        const Step = @TypeOf(steps[0]);
        std.mem.sortUnstable(Step, steps, {}, struct {
            fn less(_: void, a: Step, b: Step) bool {
                return a.by < b.by;
            }
        }.less);
        var all: f32 = 0;
        for (steps) |s| all += s.weight;
        var sum: f32 = 0;
        for (steps) |s| {
            sum += s.weight;
            if (2 * sum >= all) return s.by;
        }
        return 0;
    }
};

fn mean(v: []const f32) f32 {
    var sum: f32 = 0;
    for (v) |x| sum += x;
    return sum / @as(f32, @floatFromInt(@max(1, v.len)));
}

/// How much of the step there is at a distance outwards from the edge.
fn share(d: f32) f32 {
    return 1 / (1 + @exp(std.math.clamp(d, -40, 40)));
}

const Taking = struct {
    pixels: []f16,
    before: []const f16,
    w: usize,
    area: heal.Area,
    middle: Vec,
    radii: []const f32,
    soft: f32,
    added: Added,

    fn run(t: Taking, from: usize, to: usize) void {
        const n = t.area.width();
        for (from..to) |j| {
            const y = t.area.y0 + j;
            for (t.pixels[y * t.w + t.area.x0 ..][0..n], t.before[j * n ..][0..n], t.area.x0..) |*o, v, x| {
                const d = masks.sub(.{ .x = @floatFromInt(x), .y = @floatFromInt(y) }, t.middle);
                const r = @max(1, around(t.radii, turnOf(d)));
                const off = masks.length(d) - r;
                if (off > reachOf(t.soft)) continue;
                const k = @min(1 / r, 1 / @max(1, masks.length(d)));
                const by = t.added.at(.{ .x = d.x * k, .y = d.y * k }) * share(off / t.soft);
                o.* = @floatCast(@as(f32, v) * @exp2(-by));
            }
        }
    }
};

/// How far from the outline anything outside it changes.
pub fn reachBeyond(s: heal.Spot) f32 {
    if (s.points.xy.len < 2) return 0;
    var radius: f32 = 0;
    for (s.points.xy[1..]) |p| radius = @max(radius, masks.length(masks.sub(masks.vec(p), masks.vec(s.points.xy[0]))));
    return @max(reachOf(s.radius), Rim.widthOf(radius));
}
fn reachOf(soft: f32) f32 {
    return 6 * std.math.clamp(soft, 0.5, 200);
}

/// What gathered along the edge: smudges and lines, which would still show where the
/// patch was. From each place near the edge, the lines of the picture are followed
/// both ways until they are clear of it. The film there says how light it should be;
/// what differs, without the grain, is taken away.
const Rim = struct {
    cell: f32,
    x0: f32,
    y0: f32,
    w: usize,
    h: usize,
    middle: Vec,
    radii: []const f32,
    /// To either side of the outline.
    width: f32,
    /// The step that was taken away. Much more than that is part of the picture.
    step: f32,
    light: []f32,
    smooth: []f32,
    /// Along the lines of the picture.
    along: []Vec,
    over: []f32,

    fn widthOf(radius: f32) f32 {
        return std.math.clamp(0.07 * radius, 6, 40);
    }

    fn even(arena: std.mem.Allocator, pixels: []f16, w: usize, area: heal.Area, middle: Vec, radii: []const f32, radius: f32, added: Added) !void {
        const h = pixels.len / w;
        const cell: usize = @intFromFloat(@max(2, @round(radius / 250)));
        var longest: f32 = 0;
        for (radii) |r| longest = @max(longest, r);
        const all: heal.Area = .around(.{ .points = .{ .xy = &.{whole(middle)} } }, 1.4 * longest + 60, w, h);
        var r: Rim = .{
            .cell = @floatFromInt(cell),
            .x0 = @floatFromInt(all.x0),
            .y0 = @floatFromInt(all.y0),
            .w = all.width() / cell,
            .h = all.height() / cell,
            .middle = middle,
            .radii = radii,
            .width = widthOf(longest),
            .step = @abs(added.k[0]),
            .light = undefined,
            .smooth = undefined,
            .along = undefined,
            .over = undefined,
        };
        if (r.w < 40 or r.h < 40) return;
        const n = r.w * r.h;
        r.light = try arena.alloc(f32, n);
        for (0..r.h) |y| for (0..r.w) |x| {
            var sum: f32 = 0;
            for (0..cell) |j| for (pixels[(all.y0 + y * cell + j) * w + all.x0 + x * cell ..][0..cell]) |v| {
                sum += @log2(@max(1e-4, @as(f32, v)));
            };
            r.light[y * r.w + x] = @max(opaque_film, sum / (r.cell * r.cell));
        };
        r.smooth = try arena.dupe(f32, r.light);
        const other = try arena.alloc(f32, n);
        r.blur(r.smooth, other, 2);

        const xx = try arena.alloc(f32, n);
        const xy = try arena.alloc(f32, n);
        const yy = try arena.alloc(f32, n);
        for (0..r.h) |y| for (0..r.w) |x| {
            const i = y * r.w + x;
            const dx = (r.smooth[y * r.w + @min(r.w - 1, x + 1)] - r.smooth[y * r.w + (x -| 1)]) / 2;
            const dy = (r.smooth[@min(r.h - 1, y + 1) * r.w + x] - r.smooth[(y -| 1) * r.w + x]) / 2;
            xx[i] = dx * dx;
            xy[i] = dx * dy;
            yy[i] = dy * dy;
        };
        for ([_][]f32{ xx, xy, yy }) |v| r.blur(v, other, 8);
        // Where there are no lines to follow, go straight across the edge.
        const some = 0.004 * 0.004;
        r.along = try arena.alloc(Vec, n);
        for (r.along, 0..) |*o, i| {
            const d = masks.sub(r.place(i % r.w, i / r.w), middle);
            const len = @max(1, masks.length(d));
            const t: Vec = .{ .x = -d.y / len, .y = d.x / len };
            const a = xx[i] + some * t.x * t.x;
            const b = xy[i] + some * t.x * t.y;
            const c = yy[i] + some * t.y * t.y;
            // The direction it changes most in, turned by a quarter.
            const angle = 0.5 * std.math.atan2(2 * b, a - c);
            o.* = .{ .x = -@sin(angle), .y = @cos(angle) };
        }

        r.over = try arena.alloc(f32, n);
        parallel.rows(r.h, &r, across);
        r.blur(r.over, other, 1);

        for (area.y0..area.y1) |y| for (area.x0..area.x1) |x| {
            const p: Vec = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
            const off = @abs(r.outwards(p)) / r.width;
            if (off >= 1) continue;
            const by = r.at(r.over, p) * @min(1, 2.5 * (1 - off));
            const o = &pixels[y * w + x];
            o.* = @floatCast(@as(f32, o.*) * @exp2(-by));
        };
    }

    fn place(r: *const Rim, x: usize, y: usize) Vec {
        return .{
            .x = r.x0 + (@as(f32, @floatFromInt(x)) + 0.5) * r.cell - 0.5,
            .y = r.y0 + (@as(f32, @floatFromInt(y)) + 0.5) * r.cell - 0.5,
        };
    }
    /// Outwards from the outline.
    fn outwards(r: *const Rim, p: Vec) f32 {
        const d = masks.sub(p, r.middle);
        return masks.length(d) - around(r.radii, turnOf(d));
    }
    fn inside(r: *const Rim, p: Vec) bool {
        return p.x >= r.x0 and p.y >= r.y0 and p.x < r.x0 + r.cell * @as(f32, @floatFromInt(r.w)) - 1 and p.y < r.y0 + r.cell * @as(f32, @floatFromInt(r.h)) - 1;
    }
    fn at(r: *const Rim, v: []const f32, p: Vec) f32 {
        const x = std.math.clamp((p.x + 0.5 - r.x0) / r.cell - 0.5, 0, @as(f32, @floatFromInt(r.w)) - 1.001);
        const y = std.math.clamp((p.y + 0.5 - r.y0) / r.cell - 0.5, 0, @as(f32, @floatFromInt(r.h)) - 1.001);
        const i: usize = @intFromFloat(x);
        const j: usize = @intFromFloat(y);
        const fx = x - @floor(x);
        const row = v[j * r.w + i ..];
        return std.math.lerp(std.math.lerp(row[0], row[1], fx), std.math.lerp(row[r.w], row[r.w + 1], fx), y - @floor(y));
    }
    fn blur(r: *const Rim, v: []f32, other: []f32, by: usize) void {
        for (0..2) |_| {
            for (0..r.h) |y| line(v[y * r.w ..], other[y * r.w ..], 1, r.w, by);
            for (0..r.w) |x| line(other[x..], v[x..], r.w, r.h, by);
        }
    }
    fn line(from: []const f32, to: []f32, stride: usize, n: usize, by: usize) void {
        var sum: f64 = 0;
        for (0..@min(by, n)) |i| sum += from[i * stride];
        for (0..n) |i| {
            if (i + by < n) sum += from[(i + by) * stride];
            if (i > by) sum -= from[(i - by - 1) * stride];
            to[i * stride] = @floatCast(sum / @as(f64, @floatFromInt(@min(n, i + by + 1) - (i -| by))));
        }
    }

    const End = struct { light: f32, far: f32 };

    /// Light where a line comes clear of the edge, and how far that is.
    fn follow(r: *const Rim, from: Vec, sign: f32) ?End {
        const span = 24;
        var p = from;
        var way: Vec = .{ .x = 0, .y = 0 };
        var sum: f32 = 0;
        var n: f32 = 0;
        var far: f32 = 0;
        for (0..400) |step| {
            const x: usize = @intFromFloat((p.x + 0.5 - r.x0) / r.cell);
            const y: usize = @intFromFloat((p.y + 0.5 - r.y0) / r.cell);
            var d = r.along[@min(r.h - 1, y) * r.w + @min(r.w - 1, x)];
            const turned = if (step == 0) sign < 0 else masks.dot(d, way) < 0;
            if (turned) d = .{ .x = -d.x, .y = -d.y };
            way = d;
            p = .{ .x = p.x + d.x * r.cell, .y = p.y + d.y * r.cell };
            if (!r.inside(p)) break;
            if (@abs(r.outwards(p)) < r.width) {
                if (n > 0) break;
                continue;
            }
            const v = r.at(r.light, p);
            if (v <= opaque_film + 0.5) break;
            if (n == 0) far = @as(f32, @floatFromInt(step + 1));
            sum += v;
            n += 1;
            if (n == span) break;
        }
        return if (n >= span / 2) .{ .light = sum / n, .far = far + n / 2 } else null;
    }

    fn across(r: *const Rim, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (r.over[y * r.w ..][0..r.w], 0..) |*o, x| {
            o.* = 0;
            const p = r.place(x, y);
            if (@abs(r.outwards(p)) >= r.width + 2 * r.cell) continue;
            const a = r.follow(p, 1) orelse continue;
            const b = r.follow(p, -1) orelse continue;
            // Different things at the two ends: that line can't be trusted.
            if (@abs(a.light - b.light) > 2 * r.step) continue;
            const v = r.smooth[y * r.w + x] - std.math.lerp(a.light, b.light, a.far / (a.far + b.far));
            o.* = v * std.math.clamp(2 - @abs(v) / (1.5 * r.step), 0, 1);
        };
    }
};

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 700;
    const h = 600;
    const middle: Vec = .{ .x = 340, .y = 310 };
    const radius = 170;

    /// Stripes with many times the contrast of the patch, soft at their edges.
    fn stripes(x: f32, y: f32) f32 {
        return -4.8 + 0.4 * std.math.clamp(3 * @sin((y + 0.1 * x) / 11), -1, 1);
    }
    fn sky(x: f32, y: f32) f32 {
        return -6 + 0.0004 * x - 0.0003 * y;
    }
    fn inside(x: f32, y: f32) f32 {
        // Not quite round.
        const d = masks.sub(.{ .x = x, .y = y }, middle);
        return share((masks.length(.{ .x = d.x * 1.02, .y = d.y * 0.98 }) - radius) / 2);
    }
    fn make(gpa: std.mem.Allocator, picture: fn (f32, f32) f32, step: f32) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(3);
        for (pixels, 0..) |*p, i| {
            const x: f32 = @floatFromInt(i % w);
            const y: f32 = @floatFromInt(i / w);
            p.* = @floatCast(@exp2(picture(x, y) + step * inside(x, y) + 0.1 * random.random().floatNorm(f32)));
        }
        return pixels;
    }
    /// Mean difference to another picture between two distances from the middle.
    fn left(a: []const f16, b: []const f16, from: f32, to: f32) f32 {
        var sum: f32 = 0;
        var n: f32 = 0;
        for (a, b, 0..) |p, q, i| {
            const d = masks.length(masks.sub(.{ .x = @floatFromInt(i % w), .y = @floatFromInt(i / w) }, middle));
            if (d < from or d >= to) continue;
            sum += @log2(@as(f32, p) / @as(f32, q));
            n += 1;
        }
        return sum / n;
    }
};

test "a patch over stripes is taken away, and the stripes stay" {
    const gpa = std.testing.allocator;
    inline for (.{ TestFilm.stripes, TestFilm.sky }) |picture| for ([_]f32{ -0.13, 0.13 }) |step| {
        const clean = try TestFilm.make(gpa, picture, 0);
        defer gpa.free(clean);
        const pixels = try TestFilm.make(gpa, picture, step);
        defer gpa.free(pixels);
        const marked = try gpa.dupe(f16, pixels);
        defer gpa.free(marked);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        // Drawn by hand, so neither the middle nor the size is right.
        const s = (try find(gpa, arena.allocator(), pixels, TestFilm.w, .{ .x = 352, .y = 301 }, 182)).patch;
        for (s.points.xy[1..]) |p| {
            const d = masks.length(masks.sub(masks.vec(p), TestFilm.middle));
            try std.testing.expect(@abs(d - TestFilm.radius) < 12);
        }
        const done = try heal.apply(gpa, pixels, TestFilm.w, s);
        defer done.deinit(gpa);
        try std.testing.expect(done.found);
        try std.testing.expectApproxEqAbs(0, TestFilm.left(pixels, clean, 0, 150), 0.02);
        try std.testing.expectApproxEqAbs(0, TestFilm.left(pixels, clean, 150, 162), 0.03);
        try std.testing.expectApproxEqAbs(0, TestFilm.left(pixels, clean, 190, 230), 0.005);
        // Nothing is moved or smoothed: every pixel only gets lighter or darker, and
        // away from the edge by no more than the step.
        for (pixels, marked, 0..) |p, m, i| {
            const d = masks.length(masks.sub(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) }, TestFilm.middle));
            if (@abs(d - TestFilm.radius) > 30) try std.testing.expect(@abs(@log2(@as(f32, p) / @as(f32, m)) + step / 2) < @abs(step));
        }
        done.undo(pixels, TestFilm.w);
        try std.testing.expectEqualSlices(f16, marked, pixels);
    };
}

test "smudges along the edge go as well" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const clean = try TestFilm.make(gpa, TestFilm.stripes, 0);
    defer gpa.free(clean);
    const pixels = try TestFilm.make(gpa, TestFilm.stripes, 0.13);
    defer gpa.free(pixels);
    // At both sides, each inside a stripe. Right where two stripes meet, too little
    // is known of how light it should be.
    const places = [_]Vec{ .{ .x = 340 + 167, .y = 316 }, .{ .x = 340 - 167, .y = 311 } };
    for (pixels, 0..) |*p, i| for (places) |q| {
        const d = masks.length(masks.sub(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) }, q));
        p.* = @floatCast(@as(f32, p.*) * @exp2(-0.12 * @exp(-d * d / 50)));
    };
    const s = (try find(gpa, arena.allocator(), pixels, TestFilm.w, .{ .x = 345, .y = 305 }, 176)).patch;
    (try heal.apply(gpa, pixels, TestFilm.w, s)).deinit(gpa);
    for (places) |q| {
        var left: f32 = 0;
        var n: f32 = 0;
        for (pixels, clean, 0..) |p, c, i| {
            if (masks.length(masks.sub(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) }, q)) > 5) continue;
            left += @log2(@as(f32, p) / @as(f32, c));
            n += 1;
        }
        try std.testing.expect(@abs(left / n) < 0.05);
    }
}

test "where there is no patch, none is found" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    inline for (.{ TestFilm.stripes, TestFilm.sky }) |picture| {
        const pixels = try TestFilm.make(gpa, picture, 0);
        defer gpa.free(pixels);
        for ([_]f32{ 40, 100, 180 }) |r| try std.testing.expectEqual(Found.none, try find(gpa, arena.allocator(), pixels, TestFilm.w, TestFilm.middle, r));
    }
}

test "what is nearly opaque is left alone" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const pixels = try TestFilm.make(gpa, TestFilm.sky, -2);
    defer gpa.free(pixels);
    try std.testing.expectEqual(Found.too_strong, try find(gpa, arena.allocator(), pixels, TestFilm.w, TestFilm.middle, 175));
}

test "damaged values do no harm" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa, TestFilm.sky, 0.1);
    defer gpa.free(pixels);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const nan = std.math.nan(f32);
    for ([_]f32{ -1, 0, 1, 1e9, nan }) |r| try std.testing.expectEqual(Found.none, try find(gpa, arena.allocator(), pixels, TestFilm.w, TestFilm.middle, r));
    // Hardly any of it is in the picture.
    _ = try find(gpa, arena.allocator(), pixels, TestFilm.w, .{ .x = -300, .y = 0 }, 310);
    const big = std.math.maxInt(i32);
    var odd: [12][2]i32 = @splat(.{ big, -big });
    @memset(odd[6..], .{ -big, 5 });
    var spread: [12][2]i32 = @splat(.{ 300, 300 });
    for (spread[1..], 0..) |*p, i| p.* = .{ 300 + 900 * @as(i32, @intCast(i % 2)), 100 };
    for ([_]heal.Spot{
        .{ .kind = .patch },
        .{ .kind = .patch, .points = .{ .xy = &.{.{ 10, 10 }} } },
        .{ .kind = .patch, .points = .{ .xy = &odd } },
        .{ .kind = .patch, .radius = 1e9, .points = .{ .xy = &spread } },
        .{ .kind = .patch, .radius = -1, .points = .{ .xy = &spread } },
    }) |s| (try heal.apply(gpa, pixels, TestFilm.w, s)).deinit(gpa);
    for (pixels) |p| try std.testing.expect(std.math.isFinite(p));
}
