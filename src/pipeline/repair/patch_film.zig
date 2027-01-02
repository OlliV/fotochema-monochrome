//! The film around the edge of a patch, laid out straight, and finding and measuring the edge in it.
const std = @import("std");
const heal = @import("heal.zig");
const masks = @import("../masks/masks.zig");
const parallel = @import("../../core/parallel.zig");
const Vec = @import("../../core/geometry/geometry.zig").Vec;
const patch = @import("patch.zig");
const Box = @import("patch.zig").Box;
const median = heal.median;

/// Film this dense, in stops, or the holder, has nothing to tell.
pub const opaque_film = -9;
/// Directions the step is measured in on its own.
const sectors = 48;

/// Radius, how far its middle is off, and how oval it is, in cells.
pub const Oval = [5]f32;

/// What is compared: `wide` cells on each side, `gap` cells off the edge.
pub const Bands = struct { gap: usize, wide: usize };

pub const Fit = struct {
    /// How much smaller the differences get by taking the step away.
    gain: f32 = 0,
    step: f32 = 0,
    /// The same as a share of the most possible.
    clear: f32 = 0,
};

/// How much smaller the differences across an edge get by each of many steps. Those
/// much larger than the step can't add much to that, nor take much away, as they are
/// part of the picture.
pub const Tally = struct {
    /// Steps from 0.02 to 0.6 stops, both ways.
    pub const steps = 60;

    gains: [steps]f32 = @splat(0),
    all: f32 = 0,
    tried: f32 = 0,

    pub fn best(t: *const Tally) Fit {
        if (t.tried == 0) return .{};
        var top: usize = 0;
        for (t.gains, 0..) |g, k| if (g > t.gains[top]) {
            top = k;
        };
        const step = stepOf(top);
        // Half of it may be outside the picture, but not nearly all.
        const known = t.all > 0.05 * t.tried;
        return .{ .gain = t.gains[top] / t.tried, .step = step, .clear = if (known) t.gains[top] / (@abs(step) * t.all) else 0 };
    }
    /// Gain by the step closest to this.
    pub fn of(t: *const Tally, step: f32) f32 {
        const k = std.math.clamp(@round(@abs(step) / 0.02), 1, steps / 2);
        return t.gains[2 * (@as(usize, @intFromFloat(k)) - 1) + @intFromBool(step < 0)];
    }
    pub fn stepOf(k: usize) f32 {
        const v = 0.02 * @as(f32, @floatFromInt(k / 2 + 1));
        return if (k % 2 == 0) v else -v;
    }
};

pub const Trying = struct {
    film: *const Film,
    ovals: []const Oval,
    fits: []Fit,

    pub fn run(t: Trying, from: usize, to: usize) void {
        for (t.ovals[from..to], t.fits[from..to]) |o, *f| f.* = t.film.fitting(o, .{ .gap = 4, .wide = 20 }, 8);
    }
};

/// What the patch adds: a level, and waves around the edge, which fade towards the
/// middle the sooner the shorter they are, as a stretched skin would.
pub const Added = struct {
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
    pub fn at(a: Added, d: Vec) f32 {
        const v = a.sum(parts(d));
        return if (a.k[0] < 0) @min(0, v) else @max(0, v);
    }
    fn sum(a: Added, p: [count]f32) f32 {
        var v: f32 = 0;
        for (a.k, p) |k, x| v += k * x;
        return v;
    }
};

pub const Scan = struct {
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
pub const Film = struct {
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
    /// Where the rows start, and which way they go.
    from: union(enum) {
        /// All around this.
        middle: Vec,
        /// One after the other along a side.
        side: struct { start: Vec, way: Vec, out: Vec, within: [2]Vec },
    },
    /// Rows at both ends of a side that are too close to a corner to compare.
    ends: usize = 0,

    /// Around a circle. The columns start at a distance from its middle.
    pub fn init(arena: std.mem.Allocator, scan: Scan, middle: Vec, radius: f32) !Film {
        const cell = @max(1, radius / 200);
        return lay(arena, scan, .{
            .cell = cell,
            .first = patch.nearest * radius,
            .turns = @intFromFloat(@round(std.math.tau * radius / cell)),
            .n = @intFromFloat((patch.farthest - patch.nearest) * radius / cell),
            .light = undefined,
            .lean = undefined,
            .trust = undefined,
            .from = .{ .middle = middle },
        });
    }

    /// Along side `i` of a rectangle, whose corners may be `slack` off, as a share of
    /// its narrow half. The columns start inside it, at a negative distance.
    pub fn initSide(arena: std.mem.Allocator, scan: Scan, b: Box, i: usize, slack: f32) !Film {
        const cell = @max(1, @min(b.size() / 200, b.narrow() / 60));
        const deep = 0.6 * b.narrow();
        const way = b.way(i);
        const corner = b.on(i, 0, 0);
        const rows: usize = @intFromFloat(@round(2 * b.half[i % 2] / cell));
        const near = @min(14, @as(f32, @floatFromInt(rows)) / 8) + slack * b.narrow() / cell;
        return lay(arena, scan, .{
            .cell = cell,
            .first = -deep,
            .turns = rows + 2 * patch.beyond,
            .n = @intFromFloat(2 * deep / cell),
            .light = undefined,
            .lean = undefined,
            .trust = undefined,
            .from = .{ .side = .{
                .start = .{ .x = corner.x - patch.beyond * cell * way.x, .y = corner.y - patch.beyond * cell * way.y },
                .way = way,
                .out = b.outward(i),
                .within = .{ b.within(corner), b.within(b.on(i, 1, 0)) },
            } },
            .ends = patch.beyond + @as(usize, @intFromFloat(near)),
        });
    }

    fn lay(arena: std.mem.Allocator, scan: Scan, plan: Film) !Film {
        const turns = plan.turns;
        const n = plan.n;
        const f: Film = .{
            .cell = plan.cell,
            .first = plan.first,
            .turns = turns,
            .n = n,
            .from = plan.from,
            .ends = plan.ends,
            .light = try arena.alloc(f32, turns * n),
            .lean = try arena.alloc(f32, turns * n),
            .trust = try arena.alloc(f32, turns * n),
        };
        parallel.rows(turns, Laying{ .film = &f, .scan = scan }, Laying.run);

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
            const along = (smooth[f.beside(t, 1) * n + m] - smooth[f.beside(t, -1) * n + m]) / 2;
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

        fn run(l: Laying, from: usize, to: usize) void {
            const f = l.film;
            const parts: usize = @intFromFloat(@ceil(f.cell));
            const part = 1 / @as(f32, @floatFromInt(parts));
            for (from..to) |t| {
                const row = f.light[t * f.n ..][0..f.n];
                @memset(row, 0);
                for (0..parts) |j| {
                    const along = @as(f32, @floatFromInt(t)) + (@as(f32, @floatFromInt(j)) + 0.5) * part;
                    const angle = along / @as(f32, @floatFromInt(f.turns)) * std.math.tau;
                    const start: Vec, const d: Vec = switch (f.from) {
                        .middle => |q| .{ q, .{ .x = @cos(angle), .y = @sin(angle) } },
                        .side => |s| .{ .{ .x = s.start.x + along * f.cell * s.way.x, .y = s.start.y + along * f.cell * s.way.y }, s.out },
                    };
                    for (row, 0..) |*o, m| for (0..parts) |i| {
                        const r = f.first + (@as(f32, @floatFromInt(m)) + (@as(f32, @floatFromInt(i)) + 0.5) * part) * f.cell;
                        // The middle of a pixel is at a whole number.
                        o.* += l.scan.at(.{ .x = start.x + r * d.x + 0.5, .y = start.y + r * d.y + 0.5 }) * part * part;
                    };
                }
            }
        }
    };

    fn isClosed(f: *const Film) bool {
        return f.from == .middle;
    }
    /// A row further on: around, or up to the last one along a side.
    fn beside(f: *const Film, t: usize, by: isize) usize {
        const at = @as(isize, @intCast(t)) + by;
        const n: isize = @intCast(f.turns);
        return @intCast(if (f.isClosed()) @mod(at, n) else std.math.clamp(at, 0, n - 1));
    }
    /// How far along its side a row is, 0 to 1 between the corners.
    pub fn partOf(f: *const Film, t: usize) f32 {
        return (@as(f32, @floatFromInt(t)) + 0.5 - patch.beyond) / @as(f32, @floatFromInt(f.turns - 2 * patch.beyond));
    }

    /// Of a cell from those beside it, as far as they differ by grain.
    fn grain(f: *const Film, arena: std.mem.Allocator) !f32 {
        const work = try arena.alloc(f32, f.turns * f.n);
        var count: usize = 0;
        for (0..f.turns) |t| for (0..f.n) |m| {
            const v = f.light[t * f.n + m];
            if (v < opaque_film) continue;
            work[count] = @abs(v - (f.light[f.beside(t, 1) * f.n + m] + f.light[f.beside(t, -1) * f.n + m]) / 2);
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
                const by: isize = @intCast(reach);
                for (0..2 * reach + 1) |k| sum += v[f.beside(k, -by) * n + m];
                for (0..f.turns) |t| {
                    other[t * n + m] = @floatCast(sum / @as(f64, @floatFromInt(2 * reach + 1)));
                    sum += @as(f64, v[f.beside(t, by + 1) * n + m]) - v[f.beside(t, -by) * n + m];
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

    pub fn turn(f: *const Film, t: usize) f32 {
        return (@as(f32, @floatFromInt(t)) + 0.5) / @as(f32, @floatFromInt(f.turns));
    }

    /// The column of the edge. For a side, `o` is where its middle is, and by how
    /// much it changes with each row.
    pub fn edge(f: *const Film, o: Oval, t: usize) f32 {
        if (!f.isClosed()) return o[0] + o[1] * (@as(f32, @floatFromInt(t)) + 0.5 - @as(f32, @floatFromInt(f.turns)) / 2);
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
            const to_row = @as(f32, @floatFromInt(t)) + (if (f.isClosed()) all else 0) + off;
            // Round a corner is something else.
            if (!f.isClosed() and !(to_row >= patch.beyond and to_row < all - patch.beyond - 1)) return null;
            const i: usize = @intFromFloat(to_row);
            sum += std.math.lerp(f.light[i % f.turns * f.n + m], f.light[(i + 1) % f.turns * f.n + m], to_row - @floor(to_row));
        }
        return sum / (b - a);
    }

    /// Whether nearly everywhere around, the film well inside differs so much from
    /// that well outside that it can't be the picture, nor be evened out.
    pub fn isOpaque(f: *const Film, radius: f32) bool {
        var o: Opaque = .{};
        f.countOpaque(0.52 * radius, 0.72 * radius, 1.3 * radius, 1.5 * radius, &o);
        return o.isMost();
    }
    pub const Opaque = struct {
        rows: usize = 0,
        known: usize = 0,
        lighter: usize = 0,
        denser: usize = 0,

        pub fn isMost(o: Opaque) bool {
            return 4 * o.known > o.rows and 10 * @max(o.lighter, o.denser) > 9 * o.known;
        }
    };
    /// Compares the film between two distances with that between two others.
    pub fn countOpaque(f: *const Film, in0: f32, in1: f32, out0: f32, out1: f32, o: *Opaque) void {
        var at: [4]usize = undefined;
        for (&at, [_]f32{ in0, in1, out0, out1 }) |*v, r| v.* = @intFromFloat(std.math.clamp((r - f.first) / f.cell, 0, @as(f32, @floatFromInt(f.n))));
        for (f.ends..@max(f.ends, f.turns -| f.ends)) |t| {
            o.rows += 1;
            const cells = f.light[t * f.n ..][0..f.n];
            const in = patch.mean(cells[at[0]..at[1]]);
            const out = patch.mean(cells[at[2]..at[3]]);
            // Dense film inside is just what this looks for.
            if (out < opaque_film) continue;
            o.known += 1;
            o.lighter += @intFromBool(in - out > patch.strongest);
            o.denser += @intFromBool(out - in > patch.strongest);
        }
    }

    const Jump = struct { by: f32, trust: f32 };

    /// How much lighter it is just inside than just outside.
    fn jump(f: *const Film, t: usize, at: f32, bands: Bands) ?Jump {
        if (t < f.ends or t + f.ends >= f.turns) return null;
        const gap: i32 = @intCast(bands.gap);
        // A small patch has no room for wide ones.
        const wide: i32 = @intCast(@max(3, @min(bands.wide, f.n / 6)));
        const in = f.band(t, at, -gap - wide, -gap) orelse return null;
        const out = f.band(t, at, gap, gap + wide) orelse return null;
        if (in < opaque_film or out < opaque_film) return null;
        return .{ .by = in - out, .trust = f.trust[t * f.n + @as(usize, @intFromFloat(@round(at)))] };
    }

    /// How well a single step all along an outline explains the differences
    /// across it.
    pub fn fitting(f: *const Film, o: Oval, bands: Bands, every: usize) Fit {
        var t: Tally = .{};
        f.tally(o, bands, every, &t);
        return t.best();
    }
    /// Pictures are full of straight lines, though seldom of arcs. A jump many times
    /// the step is one of those, and says nothing about a side.
    fn likely(times: f32) f32 {
        return std.math.clamp(2 - @abs(times - 1) / 1.5, 0, 1);
    }
    pub fn tally(f: *const Film, o: Oval, bands: Bands, every: usize, to: *Tally) void {
        const straight = !f.isClosed();
        var t = f.ends;
        while (t + f.ends < f.turns) : (t += every) {
            to.tried += 1;
            const j = f.jump(t, f.edge(o, t), bands) orelse continue;
            to.all += j.trust;
            for (&to.gains, 0..) |*g, k| g.* += j.trust * (@abs(j.by) - @abs(j.by - Tally.stepOf(k))) * (if (straight) likely(j.by / Tally.stepOf(k)) else 1);
        }
    }

    /// The outline for each row: the oval, moved a few cells to where the edge is.
    pub fn follow(f: *const Film, arena: std.mem.Allocator, o: Oval, step: f32) ![]f32 {
        const reach = 8;
        const w = 2 * reach + 1;
        const every = 4;
        const n = f.turns / every;
        const gains = try arena.alloc([w]f32, n);
        for (gains, 0..) |*own, i| for (own, 0..) |*g, k| {
            const off = @as(f32, @floatFromInt(k)) - reach;
            g.* = -0.004 * off * off;
            for (0..every) |j| {
                const t = i * every + j;
                const v = f.jump(t, f.edge(o, t) + off, .{ .gap = 1, .wide = 7 }) orelse continue;
                g.* += v.trust * (@abs(v.by) - @abs(v.by - step)) / @abs(step) / every;
            }
        };
        // The best way around. Twice, so that the middle of it is a closed line.
        const length = if (f.isClosed()) 2 * n else n;
        const best = try arena.alloc([w]f32, length);
        const from = try arena.alloc([w]usize, length);
        for (best, from, 0..) |*own, *back, i| for (own, back, 0..) |*b, *way, k| {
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
        for (best[length - 1], 0..) |b, i| if (b > best[length - 1][k]) {
            k = i;
        };
        const offs = try arena.alloc(f32, n);
        const skipped = (length - n) / 2;
        var i = length;
        while (i > 0) {
            i -= 1;
            if (i >= skipped and i < skipped + n) offs[i % n] = @as(f32, @floatFromInt(k)) - reach;
            k = from[i][k];
        }
        const line = try arena.alloc(f32, f.turns);
        for (line, 0..) |*v, t| {
            var sum: f32 = 0;
            var weight: f32 = 0;
            for (0..25) |j| {
                const d = @as(f32, @floatFromInt(j)) - 12;
                const g = @exp(-d * d / 32);
                const at = @min(n - 1, t / every);
                sum += g * offs[if (f.isClosed()) (at + 12 * n + j - 12) % n else @min(n - 1, (at + j) -| 12)];
                weight += g;
            }
            v.* = f.edge(o, t) + sum / weight;
        }
        return line;
    }

    /// How gradual the edge is, in cells, as `share` counts it.
    pub fn softness(arena: std.mem.Allocator, films: []const Film, lines: []const []const f32) !f32 {
        const reach = 12;
        var rows: usize = 0;
        for (films) |f| rows += f.turns;
        const work = try arena.alloc(f32, rows);
        var profile: [2 * reach]f32 = undefined;
        for (&profile, 0..) |*o, i| {
            const d = @as(i32, @intCast(i)) - reach;
            var n: usize = 0;
            for (films, lines) |*f, line| for (line, 0..) |at, t| {
                const j = f.jump(t, at, .{ .gap = 3, .wide = 12 }) orelse continue;
                if (j.trust < 0.5) continue;
                const out = f.band(t, at, 6, reach) orelse continue;
                const in = f.band(t, at, -reach, -6) orelse continue;
                work[n] = (f.band(t, at, d, d + 1) orelse continue) - (in + out) / 2;
                n += 1;
            };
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
                const m = patch.share((@as(f32, @floatFromInt(i)) + 0.5 - reach) / soft) - 0.5;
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

    /// The step along an outline, as it goes around. `soft` is in cells.
    pub fn measure(arena: std.mem.Allocator, films: []const Film, lines: []const []const f32, soft: f32) !?Added {
        const bands: Bands = .{ .gap = 3, .wide = 12 };
        // A soft edge reaches into what is compared, so that shows less than all of it.
        var seen: f32 = 0;
        for (0..bands.wide) |i| {
            const d = (@as(f32, @floatFromInt(bands.gap + i)) + 0.5) / soft;
            seen += (patch.share(-d) - patch.share(d)) / @as(f32, @floatFromInt(bands.wide));
        }
        seen = @max(0.5, seen);
        var rows: usize = 0;
        for (films) |f| rows += f.turns - 2 * f.ends;
        const work = try arena.alloc(f32, rows);
        // Rounded up for each side.
        var steps: [sectors + 4]struct { x: f32, y: f32, by: f32, weight: f32 } = undefined;
        var known: usize = 0;
        for (films, lines) |*f, line| {
            const own = f.turns - 2 * f.ends;
            const count = std.math.divCeil(usize, sectors * own, rows) catch return null;
            for (0..count) |s| {
                const from = f.ends + s * own / count;
                const to = f.ends + (s + 1) * own / count;
                var n: usize = 0;
                var weight: f32 = 0;
                for (from..to) |t| {
                    const j = f.jump(t, line[t], bands) orelse continue;
                    work[n] = j.by;
                    n += 1;
                    weight += j.trust;
                }
                // Partly outside the film: what is left is its border, not the picture.
                if (n == 0 or 5 * n < 4 * (to - from)) continue;
                const d = f.towards(@as(f32, @floatFromInt(from + to)) / 2);
                steps[known] = .{ .x = d.x, .y = d.y, .by = median(work[0..n]) / seen, .weight = weight / @as(f32, @floatFromInt(to - from)) };
                known += 1;
            }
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

    /// Where the edge is at a row, as `Added` wants it.
    fn towards(f: *const Film, at: f32) Vec {
        switch (f.from) {
            .middle => {
                const angle = at / @as(f32, @floatFromInt(f.turns)) * std.math.tau;
                return .{ .x = @cos(angle), .y = @sin(angle) };
            },
            .side => |s| {
                const k = (at - patch.beyond) / @as(f32, @floatFromInt(f.turns - 2 * patch.beyond));
                const q: Vec = .{ .x = std.math.lerp(s.within[0].x, s.within[1].x, k), .y = std.math.lerp(s.within[0].y, s.within[1].y, k) };
                const len = masks.length(q);
                return .{ .x = q.x / len, .y = q.y / len };
            },
        }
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
