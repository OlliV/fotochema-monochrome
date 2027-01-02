//! Measuring the light in a picture of it.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const flat = @import("flat.zig");
const Mosaic = @import("flat.zig").Mosaic;
const Rows = @import("flat.zig").Rows;
const Surface = @import("flat.zig").Surface;
const Field = @import("flat.zig").Field;
const Tile = @import("flat.zig").Tile;
const most_tiles = @import("flat.zig").most_tiles;

pub const Problem = error{ TooDark, Overexposed, NotEven, Picture, TooSmall, OutOfMemory };

/// Take the light apart. The result belongs to the caller.
pub fn measure(gpa: std.mem.Allocator, m: Mosaic) Problem!Field {
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    const tmp = scratch.allocator();
    const cw = m.w / flat.cell;
    const ch = m.h / flat.cell;
    const bw = cw / flat.block;
    const bh = ch / flat.block;
    if (bw < 8 or bh < 8 or cw > Rows.widest or m.w > 65535 or m.h > 65535) return error.TooSmall;

    var planes: [3][]f32 = undefined;
    for (&planes) |*p| p.* = try tmp.alloc(f32, cw * ch);
    const clipped = try tmp.alloc(bool, cw * ch);
    parallel.rows(ch, Average{ .m = m, .planes = planes, .clipped = clipped, .cw = cw }, Average.run);

    // Blocks: their median isn't bothered by dust.
    var blocks: [3][]f32 = undefined;
    for (&blocks, planes) |*b, p| {
        b.* = try tmp.alloc(f32, bw * bh);
        parallel.rows(bh, Medians{ .plane = p, .cw = cw, .out = b.*, .bw = bw }, Medians.run);
    }
    const found = try findLight(tmp, blocks[1], bw, bh);
    const lit = found.all;
    var area: usize = 0;
    var bad: usize = 0;
    for (lit, 0..) |l, i| if (l) {
        area += 1;
        for (0..flat.block) |y| for (0..flat.block) |x| {
            bad += @intFromBool(clipped[((i / bw) * flat.block + y) * cw + (i % bw) * flat.block + x]);
        };
    };
    if (area < 64 or area * 33 < bw * bh) return error.TooDark;
    if (bad * 200 > area * flat.block * flat.block) return error.Overexposed;

    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    for (&blocks) |b| toStops(b, found.clean);
    for ([_]usize{ 0, 2 }) |c| for (blocks[c], blocks[1]) |*v, g| {
        v.* -= g;
    };
    var shade: [3]Surface = undefined;
    var level: [3]f32 = undefined;
    for (&shade, &level, [_]usize{ 1, 0, 2 }, [_]usize{ flat.spacing, flat.chroma_spacing, flat.chroma_spacing }) |*s, *l, c, step| {
        s.* = .{ .w = (m.w + step / 2) / step + 1, .h = (m.h + step / 2) / step + 1, .v = undefined };
        s.w = @max(3, s.w);
        s.h = @max(3, s.h);
        s.v = try a.alloc(f32, s.w * s.h);
        l.* = try fit(tmp, s, blocks[c], found.clean, bw, bh, @as(f32, @floatFromInt(step)) / flat.spacing, .{ m.w, m.h });
    }
    var f: Field = .{ .arena = undefined, .w = m.w, .h = m.h, .shade = shade };
    f.tiles = try findSpots(tmp, a, &f, m.electrons, planes, .{ @exp2(level[0] + level[1]), @exp2(level[0]), @exp2(level[0] + level[2]) }, lit, cw, ch, bw, area);
    f.arena = arena;
    return f;
}

/// Average of each color over the cells, 0 to 1.
const Average = struct {
    m: Mosaic,
    planes: [3][]f32,
    clipped: []bool,
    cw: usize,

    fn run(s: Average, y0: usize, y1: usize) void {
        const m = s.m;
        const range = @max(1, m.white - m.black[0]);
        for (y0..y1) |y| for (0..s.cw) |x| {
            var sum: [3]f32 = @splat(0);
            var n: [3]f32 = @splat(0);
            var peak: f32 = 0;
            for (0..flat.cell) |dy| for (0..flat.cell) |dx| {
                const i = (dy & 1) * 2 + (dx & 1);
                const v = @as(f32, @floatFromInt(m.data[(y * flat.cell + dy) * m.stride + x * flat.cell + dx])) - m.black[i];
                sum[m.cfa[i]] += v;
                n[m.cfa[i]] += 1;
                peak = @max(peak, v);
            };
            // Without filters, what one shows is what all would show.
            if (m.mono) {
                for (s.planes) |p| p[y * s.cw + x] = (sum[0] + sum[1] + sum[2]) / (flat.cell * flat.cell * range);
            } else for (s.planes, sum, n) |p, v, k| p[y * s.cw + x] = v / (@max(1, k) * range);
            s.clipped[y * s.cw + x] = peak > 0.985 * range;
        };
    }
};

const Medians = struct {
    plane: []const f32,
    cw: usize,
    out: []f32,
    bw: usize,

    fn run(s: Medians, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..s.bw) |x| {
            var v: [flat.block * flat.block]f32 = undefined;
            for (0..flat.block) |dy| @memcpy(v[dy * flat.block ..][0..flat.block], s.plane[(y * flat.block + dy) * s.cw + x * flat.block ..][0..flat.block]);
            std.mem.sortUnstable(f32, &v, {}, std.sort.asc(f32));
            s.out[y * s.bw + x] = (v[v.len / 2 - 1] + v[v.len / 2]) / 2;
        };
    }
};

fn toStops(v: []f32, lit: []const bool) void {
    for (v, lit) |*x, l| x.* = if (l) @log2(@max(x.*, 1e-6)) else 0;
}

/// Blocks that see the light, and those of them that nothing is in the way of.
const Lit = struct { all: []bool, clean: []bool };

/// Which blocks see the light itself, rather than the holder or its blurred edge.
fn findLight(tmp: std.mem.Allocator, green: []const f32, w: usize, h: usize) !Lit {
    const sorted = try tmp.dupe(f32, green);
    std.mem.sortUnstable(f32, sorted, {}, std.sort.asc(f32));
    const bright = sorted[sorted.len * 97 / 100];
    var lit = try tmp.alloc(bool, w * h);
    if (bright < 0.03) {
        @memset(lit, false);
        return .{ .all = lit, .clean = lit };
    }
    // Light falls off, but never as suddenly as where the holder begins.
    const steep = 0.3;
    for (0..h) |y| for (0..w) |x| {
        const v = green[y * w + x];
        var ok = v > 0.04 * bright;
        if (ok) for (y -| 1..@min(h, y + 2)) |yy| for (x -| 1..@min(w, x + 2)) |xx| {
            if (@abs(@log2(@max(green[yy * w + xx], 1e-6) / v)) > steep) ok = false;
        };
        lit[y * w + x] = ok;
    };
    // The largest area in one piece.
    const mark = try tmp.alloc(u32, w * h);
    @memset(mark, 0);
    const queue = try tmp.alloc(usize, w * h);
    var most: usize = 0;
    var best: u32 = 0;
    var id: u32 = 0;
    for (0..w * h) |start| {
        if (!lit[start] or mark[start] != 0) continue;
        id += 1;
        mark[start] = id;
        queue[0] = start;
        var n: usize = 1;
        var at: usize = 0;
        while (at < n) : (at += 1) {
            const p = queue[at];
            const x = p % w;
            const next = [_]?usize{ if (x > 0) p - 1 else null, if (x + 1 < w) p + 1 else null, if (p >= w) p - w else null, if (p + w < w * h) p + w else null };
            for (next) |q| if (q) |i| if (lit[i] and mark[i] == 0) {
                mark[i] = id;
                queue[n] = i;
                n += 1;
            };
        }
        if (n > most) {
            most = n;
            best = id;
        }
    }
    if (id == 0) return .{ .all = lit, .clean = lit };
    // What it goes all the way around is a shadow in it, not the holder.
    const inside = try tmp.alloc(bool, w * h);
    for (inside, mark) |*o, m| o.* = m == best;
    const seen = try tmp.alloc(bool, w * h);
    @memcpy(seen, inside);
    for (0..w * h) |start| {
        if (seen[start]) continue;
        seen[start] = true;
        queue[0] = start;
        var n: usize = 1;
        var at: usize = 0;
        var open = false;
        while (at < n) : (at += 1) {
            const x = queue[at] % w;
            const y = queue[at] / w;
            if (x == 0 or y == 0 or x + 1 == w or y + 1 == h) open = true;
            for (y -| 1..@min(h, y + 2)) |yy| for (x -| 1..@min(w, x + 2)) |xx| {
                const q = yy * w + xx;
                if (seen[q]) continue;
                seen[q] = true;
                queue[n] = q;
                n += 1;
            };
        }
        if (!open and n * 50 < most) for (queue[0..n]) |q| {
            inside[q] = true;
        };
    }
    // Less a margin for the blur of the edge.
    const all = try tmp.alloc(bool, w * h);
    const clean = try tmp.alloc(bool, w * h);
    for (0..h) |y| for (0..w) |x| {
        var missing: usize = 0;
        for (y -| 1..@min(h, y + 2)) |yy| for (x -| 1..@min(w, x + 2)) |xx| {
            missing += @intFromBool(!inside[yy * w + xx]);
        };
        all[y * w + x] = missing == 0;
        clean[y * w + x] = missing == 0 and mark[y * w + x] == best;
    };
    return .{ .all = all, .clean = clean };
}

/// A curved surface fitted to what is near each node. Unlike an average it has
/// no bias next to the holder or where the light falls off quickly. Blocks that stick out count less.
fn fit(tmp: std.mem.Allocator, s: *Surface, v: []const f32, lit: []const bool, bw: usize, bh: usize, wide: f32, size: [2]usize) !f32 {
    const sigma = 2.0 * wide;
    const known = try tmp.alloc(bool, s.v.len);
    var low: f32 = std.math.inf(f32);
    var high: f32 = -std.math.inf(f32);
    var mean: f64 = 0;
    var total: f64 = 0;
    for (v, lit) |x, l| if (l) {
        low = @min(low, x);
        high = @max(high, x);
        mean += x;
        total += 1;
    };
    const average: f32 = @floatCast(mean / total);
    const Job = struct {
        s: *Surface,
        v: []const f32,
        lit: []const bool,
        known: []bool,
        bw: usize,
        bh: usize,
        sigma: f32,
        average: f32,
        low: f32,
        high: f32,
        /// Blocks across and down, with the rest that is no whole block.
        across: f32,
        down: f32,

        fn run(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| for (0..j.s.w) |x| {
                const px = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(j.s.w - 1)) * j.across - 0.5;
                const py = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(j.s.h - 1)) * j.down - 0.5;
                // Next to the holder, and a little under it, look further.
                const r = j.node(px, py, j.sigma) orelse j.node(px, py, 2 * j.sigma);
                j.known[y * j.s.w + x] = r != null;
                j.s.v[y * j.s.w + x] = (r orelse j.average) - j.average;
            };
        }

        fn node(j: @This(), px: f32, py: f32, width: f32) ?f32 {
            const reach = 3.2 * width;
            const x0: usize = @intFromFloat(@max(0, @ceil(px - reach)));
            const y0: usize = @intFromFloat(@max(0, @ceil(py - reach)));
            const x1: usize = @min(j.bw, @as(usize, @intFromFloat(@max(0, @floor(px + reach) + 1))));
            const y1: usize = @min(j.bh, @as(usize, @intFromFloat(@max(0, @floor(py + reach) + 1))));
            var c: [terms]f32 = undefined;
            for (0..3) |round| {
                var m: [terms][terms + 1]f32 = @splat(@splat(0));
                for (y0..y1) |y| for (x0..x1) |x| {
                    if (!j.lit[y * j.bw + x]) continue;
                    const dx = (@as(f32, @floatFromInt(x)) - px) / width;
                    const dy = (@as(f32, @floatFromInt(y)) - py) / width;
                    const value = j.v[y * j.bw + x];
                    var k = @exp(-(dx * dx + dy * dy) / 2);
                    if (round > 0) {
                        const off = (value - c[0] - c[1] * dx - c[2] * dy - c[3] * dx * dx - c[4] * dx * dy - c[5] * dy * dy) / 0.02;
                        k /= 1 + off * off;
                    }
                    const b = [terms + 1]f32{ 1, dx, dy, dx * dx, dx * dy, dy * dy, value };
                    for (0..terms) |i| for (0..terms + 1) |n| {
                        m[i][n] += k * b[i] * b[n];
                    };
                };
                if (m[0][0] < 0.4 * width) return null;
                // Little on one side only: lean towards level.
                for (1..3) |i| m[i][i] += 0.002 * m[0][0] + 0.01;
                for (3..terms) |i| m[i][i] += 0.01 * m[0][0] + 0.1;
                c = solve(m);
            }
            return std.math.clamp(c[0], j.low - 0.5, j.high + 0.2);
        }
    };
    parallel.rows(s.h, Job{ .s = s, .v = v, .lit = lit, .known = known, .bw = bw, .bh = bh, .sigma = sigma, .average = average, .low = low, .high = high, .across = @as(f32, @floatFromInt(size[0])) / (flat.cell * flat.block), .down = @as(f32, @floatFromInt(size[1])) / (flat.cell * flat.block) }, Job.run);
    // Under the holder it doesn't matter much, as long as it is smooth.
    const next = try tmp.alloc(f32, s.v.len);
    const reached = try tmp.alloc(bool, s.v.len);
    while (std.mem.indexOfScalar(bool, known, false) != null) {
        @memcpy(reached, known);
        @memcpy(next, s.v);
        var any = false;
        for (0..s.h) |y| for (0..s.w) |x| {
            if (known[y * s.w + x]) continue;
            var sum: f32 = 0;
            var n: f32 = 0;
            for (y -| 1..@min(s.h, y + 2)) |yy| for (x -| 1..@min(s.w, x + 2)) |xx| if (known[yy * s.w + xx]) {
                sum += s.v[yy * s.w + xx];
                n += 1;
            };
            if (n == 0) continue;
            next[y * s.w + x] = sum / n;
            reached[y * s.w + x] = true;
            any = true;
        };
        if (!any) break;
        @memcpy(known, reached);
        @memcpy(s.v, next);
    }
    return average;
}

const terms = 6;

fn solve(in: [terms][terms + 1]f32) [terms]f32 {
    var m = in;
    for (0..terms) |i| {
        for (i + 1..terms) |r| {
            const k = m[r][i] / m[i][i];
            for (i..terms + 1) |n| m[r][n] -= k * m[i][n];
        }
    }
    var out: [terms]f32 = undefined;
    var i: usize = terms;
    while (i > 0) {
        i -= 1;
        var v = m[i][terms];
        for (i + 1..terms) |n| v -= m[i][n] * out[n];
        out[i] = v / m[i][i];
    }
    return out;
}

/// What the shade leaves over, where that can't be noise.
fn findSpots(tmp: std.mem.Allocator, a: std.mem.Allocator, f: *Field, electrons: f32, planes: [3][]f32, level: [3]f32, lit: []const bool, cw: usize, ch: usize, bw: usize, area: usize) Problem![]Tile {
    const rest = try tmp.alloc(f32, cw * ch);
    const soft = try tmp.alloc(f32, cw * ch);
    const bh = ch / flat.block;
    const isLit = struct {
        fn at(l: []const bool, w: usize, h: usize, x: usize, y: usize) bool {
            return x / flat.block < w and y / flat.block < h and l[(y / flat.block) * w + x / flat.block];
        }
    }.at;
    // Dust takes away from all colors alike. Together they have less noise.
    const Rest = struct {
        f: *const Field,
        planes: [3][]f32,
        level: [3]f32,
        lit: []const bool,
        cw: usize,
        ch: usize,
        bw: usize,
        out: []f32,
        fn run(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| for (0..j.cw) |x| {
                const i = y * j.cw + x;
                j.out[i] = 0;
                if (!isLit(j.lit, j.bw, j.ch / flat.block, x, y)) continue;
                const fx = (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(j.cw));
                const fy = (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(j.ch));
                var got: f32 = 0;
                var want: f32 = 0;
                const g = j.f.shade[0].at(fx, fy);
                // Half of the photosites are green.
                for (j.planes, j.level, [3]f32{ 1, 2, 1 }, [3]f32{ j.f.shade[1].at(fx, fy), 0, j.f.shade[2].at(fx, fy) }) |p, l, k, c| {
                    got += k * p[i];
                    want += k * l * @exp2(g + c);
                }
                j.out[i] = @log2(@max(got, 1e-6) / @max(want, 1e-6));
            };
        }
    };
    parallel.rows(ch, Rest{ .f = f, .planes = planes, .level = level, .lit = lit, .cw = cw, .ch = ch, .bw = bw, .out = rest }, Rest.run);
    const Soft = struct {
        in: []const f32,
        out: []f32,
        w: usize,
        h: usize,
        fn run(j: @This(), y0: usize, y1: usize) void {
            const k = [5]f32{ 0.0545, 0.2442, 0.4026, 0.2442, 0.0545 };
            for (y0..y1) |y| for (0..j.w) |x| {
                var sum: f32 = 0;
                for (k, 0..) |kj, dy| {
                    const line = j.in[@min((y + dy) -| 2, j.h - 1) * j.w ..][0..j.w];
                    for (k, 0..) |ki, dx| sum += kj * ki * line[@min((x + dx) -| 2, j.w - 1)];
                }
                j.out[y * j.w + x] = sum;
            };
        }
    };
    parallel.rows(ch, Soft{ .in = rest, .out = soft, .w = cw, .h = ch }, Soft.run);

    // What usually differs from one cell to the next is noise.
    var sizes: std.ArrayList(f32) = .empty;
    var i: usize = 0;
    while (i < rest.len) : (i += 7) if (i % cw + 1 < cw and isLit(lit, bw, bh, i % cw, i / cw) and isLit(lit, bw, bh, i % cw + 1, i / cw)) try sizes.append(tmp, @abs(rest[i] - rest[i + 1]));
    std.mem.sortUnstable(f32, sizes.items, {}, std.sort.asc(f32));
    if (sizes.items.len == 0) return &.{};
    const noise = @max(1e-5, sizes.items[sizes.items.len / 2] * 1.4826 / @sqrt(2.0) * 0.2873); // what is left of it in `soft`

    // Begin where it is certain, and go on to where it fades into the noise.
    const sure = @max(6 * noise, 0.006);
    const faint = @max(3 * noise, 0.002);
    const mark = try tmp.alloc(bool, cw * ch);
    @memset(mark, false);
    var queue: std.ArrayList(u32) = .empty;
    for (soft, 0..) |v, n| if (@abs(v) > sure) {
        mark[n] = true;
        try queue.append(tmp, @intCast(n));
    };
    while (queue.pop()) |p| {
        const x = p % cw;
        const y = p / cw;
        for (y -| 1..@min(ch, y + 2)) |yy| for (x -| 1..@min(cw, x + 2)) |xx| {
            const n = yy * cw + xx;
            if (mark[n] or soft[n] * soft[p] <= 0 or @abs(soft[n]) < faint) continue;
            mark[n] = true;
            try queue.append(tmp, @intCast(n));
        };
    }
    var covered: usize = 0;
    for (mark, soft) |m, v| covered += @intFromBool(m and @abs(v) > 0.02);
    // That much is no dust, but a picture.
    if (covered * 8 > area * flat.block * flat.block) return error.NotEven;

    // How much noise there is in light itself can be told. Film has grain.
    var variance: f32 = 0;
    for (level, [3]f32{ 1, 2, 1 }, [3]f32{ 4, 8, 4 }) |l, k, n| variance += k * k * l / (electrons * n);
    const expected = @sqrt(variance) / (level[0] + 2 * level[1] + level[2]) * 1.4427 * 0.2873;
    f.film = noise > 3 * expected;
    if (f.film and covered * 100 > area * flat.block * flat.block) return error.Picture;

    var list: std.ArrayList(Tile) = .empty;
    for (0..bh) |ty| for (0..bw) |tx| {
        var peak: f32 = 0;
        var v: [flat.block * flat.block]f32 = undefined;
        for (&v, 0..) |*o, n| {
            const at = (ty * flat.block + n / flat.block) * cw + tx * flat.block + n % flat.block;
            // Strong ones are sharper as they were.
            const t = std.math.clamp(@abs(soft[at]) / noise / 12 - 0.5, 0, 1);
            o.* = if (mark[at]) std.math.lerp(soft[at], rest[at], t) else 0;
            peak = @max(peak, @abs(o.*));
        }
        if (peak == 0) continue;
        // As it will be once it has been through `encode`.
        const scale = std.math.clamp(@ceil(peak / 127 / flat.shade_unit * 256), 1, 65535) * flat.shade_unit / 256;
        var t: Tile = .{ .x = @intCast(tx), .y = @intCast(ty), .scale = scale, .v = undefined };
        for (&t.v, v) |*o, x| o.* = @intFromFloat(std.math.clamp(@round(x / scale), -127, 127));
        try list.append(tmp, t);
    };
    if (list.items.len > most_tiles) {
        std.mem.sortUnstable(Tile, list.items, {}, struct {
            fn stronger(_: void, x: Tile, y: Tile) bool {
                return x.scale > y.scale;
            }
        }.stronger);
        list.shrinkRetainingCapacity(most_tiles);
    }
    return a.dupe(Tile, list.items);
}
