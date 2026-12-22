//! Finds how the camera was tilted, from lines that ought to be upright or
//! level: those seen in the picture, or those the user points out.
const std = @import("std");
const geo = @import("geometry.zig");
const analysis = @import("../../analysis.zig");
const Proxy = @import("../../mono.zig").Proxy;
const Vec = geo.Vec;
const Perspective = geo.Perspective;

/// Between two points the right way up, measured from the middle of the image,
/// as `Geometry.toOriented` has them.
pub const Line = struct {
    a: Vec,
    b: Vec,
    weight: f32 = 1,

    fn lean(l: Line) f32 {
        return std.math.radiansToDegrees(std.math.atan(@abs(l.b.x - l.a.x) / @max(1e-6, @abs(l.b.y - l.a.y))));
    }
};

/// A line pointed out by the user, in source pixels without lens distortion.
pub const Guide = struct { a: Vec, b: Vec, upright: bool };
pub const most_guides = 4;

pub const Mode = enum {
    /// A little of everything, as far as it looks natural.
    auto,
    /// Only turn it.
    level,
    vertical,
    /// Horizontal lines as well.
    full,
};

// ---- from lines to a tilt

/// How well lines agree with a tilt. Those off by `tolerance`, the sine of an
/// angle, or more do not count.
fn agreement(lines: []const Line, p: Perspective, diagonal: f32, upright: bool, tolerance: f32) f32 {
    const m = p.projection(diagonal).inverse();
    var sum: f32 = 0;
    for (lines) |l| {
        const off = deviation(m, l, upright) orelse continue;
        const k = off / tolerance;
        sum += l.weight * @max(0, 1 - k * k);
    }
    return sum;
}

/// The sine of the angle between a line and where it should point.
fn deviation(m: geo.Projection, l: Line, upright: bool) ?f32 {
    const a = m.apply(l.a);
    const b = m.apply(l.b);
    if (@abs(a.x) > 1e8 or @abs(b.x) > 1e8) return null;
    const x = b.x - a.x;
    const y = b.y - a.y;
    const n = std.math.hypot(x, y);
    if (n < 1e-3) return null;
    return if (upright) x / n * std.math.sign(y) else y / n * std.math.sign(x);
}

const steep = 35;

/// Work out the correction. Null if the picture has no lines to go by. `lens`
/// is its focal length in diagonals, if known.
pub fn solve(gpa: std.mem.Allocator, lines: []const Line, diagonal: f32, mode: Mode, lens: ?f32) !?Perspective {
    var upright: std.ArrayList(Line) = .empty;
    defer upright.deinit(gpa);
    var level: std.ArrayList(Line) = .empty;
    defer level.deinit(gpa);
    for (lines) |l| {
        const lean = l.lean();
        if (lean < steep) try upright.append(gpa, l);
        if (lean > 90 - 50) try level.append(gpa, l);
    }
    // The long ones say the most, and are quicker to try.
    for ([_]*std.ArrayList(Line){ &upright, &level }) |list| {
        std.mem.sortUnstable(Line, list.items, {}, struct {
            fn longer(_: void, x: Line, y: Line) bool {
                return x.weight > y.weight;
            }
        }.longer);
        list.shrinkRetainingCapacity(@min(list.items.len, 250));
    }
    const enough = 0.35 * diagonal;
    const coarse = 0.04;

    const usual: f32 = std.math.clamp(lens orelse 1, 0.45, 4);
    var best: Perspective = .{ .focal = usual };
    var score: f32 = 0;
    for (0..25) |i| for (0..61) |j| {
        const roll = @as(f32, @floatFromInt(i)) - 12;
        const pitch = 1.5 * (@as(f32, @floatFromInt(j)) - 30);
        const p: Perspective = .{ .vertical = pitch, .rotate = roll, .focal = usual };
        const s = agreement(upright.items, p, diagonal, true, coarse) * (1 - 0.15 * (pitch * pitch / 2025 + roll * roll / 144));
        if (s > score) {
            score = s;
            best = p;
        }
    };
    const found = score > enough;
    if (found) {
        best = refine(upright.items, &.{}, best, diagonal, &.{ .rotate, .vertical });
    } else {
        // A horizon will do to level it.
        best = .{ .focal = usual };
        score = 0;
        for (0..61) |i| {
            const roll = 0.5 * (@as(f32, @floatFromInt(i)) - 30);
            const s = agreement(level.items, .{ .rotate = roll }, diagonal, false, 0.02) * (1 - 0.2 * roll * roll / 225);
            if (s > score) {
                score = s;
                best.rotate = roll;
            }
        }
        if (score < enough) best = .{ .focal = usual } else best = refine(&.{}, level.items, best, diagonal, &.{.rotate});
        if (mode == .level or mode == .vertical) return if (score < enough) null else best;
    }
    if (mode == .level) return .{ .rotate = best.rotate };
    if (mode == .vertical) return tidy(best);

    // Now to the side. With both, the lens can be told as well: upright and
    // level lines are only at right angles for one focal length.
    const widest: f32 = if (mode == .auto) 15 else Perspective.most;
    var turned = best;
    const before = agreement(level.items, best, diagonal, false, coarse);
    score = before;
    const focals = [_]f32{ 1, 0.55, 0.7, 0.85, 1.2, 1.5, 2 };
    for (focals) |f| {
        if (f != 1 and (@abs(best.vertical) < 5 or mode == .auto or lens != null)) continue;
        for (0..61) |i| {
            var p = withFocal(best, usual * f);
            p.horizontal = widest * (@as(f32, @floatFromInt(i)) - 30) / 30;
            if (@abs(p.vertical) > Perspective.most) continue;
            const s = agreement(level.items, p, diagonal, false, coarse) * (1 - 0.06 * @abs(@log2(f)) - 0.1 * p.horizontal * p.horizontal / 2025);
            if (s > score) {
                score = s;
                turned = p;
            }
        }
    }
    // Lines in every direction always agree a little with something.
    if (score > enough and score > 1.15 * before) {
        const clear = @abs(turned.vertical) > 5 and @abs(turned.horizontal) > 5 and mode == .full and lens == null;
        best = refine(upright.items, level.items, turned, diagonal, if (!found) &.{ .rotate, .horizontal } else if (clear) &.{ .rotate, .vertical, .horizontal, .focal } else &.{ .rotate, .vertical, .horizontal });
    } else if (!found and score < enough) return null;
    if (mode == .auto) {
        // Buildings that are tall look wrong without any of it.
        const natural = 20;
        if (@abs(best.vertical) > natural) best.vertical = std.math.sign(best.vertical) * (natural + (@abs(best.vertical) - natural) / 2);
    }
    return tidy(best);
}

/// The same vanishing point with another lens.
fn withFocal(p: Perspective, focal: f32) Perspective {
    var out = p;
    out.focal = focal;
    out.vertical = std.math.radiansToDegrees(std.math.atan(@tan(std.math.degreesToRadians(p.vertical)) * focal / p.focal));
    return out;
}

fn tidy(p: Perspective) Perspective {
    var out = p;
    out.vertical = std.math.clamp(p.vertical, -Perspective.most, Perspective.most);
    out.horizontal = std.math.clamp(p.horizontal, -Perspective.most, Perspective.most);
    return out;
}

const Param = enum { rotate, vertical, horizontal, focal };

fn add(p: *Perspective, which: Param, by: f32) void {
    switch (which) {
        .rotate => p.rotate = std.math.clamp(p.rotate + by, -45, 45),
        .vertical => p.vertical = std.math.clamp(p.vertical + by, -Perspective.most, Perspective.most),
        .horizontal => p.horizontal = std.math.clamp(p.horizontal + by, -Perspective.most, Perspective.most),
        // In steps that mean as much as a degree does.
        .focal => p.focal = std.math.clamp(p.focal * @exp(by / 20), 0.45, 4),
    }
}

/// Least squares over the lines that nearly agree already.
fn refine(upright: []const Line, level: []const Line, start: Perspective, diagonal: f32, free: []const Param) Perspective {
    var p = start;
    for ([_]f32{ 0.04, 0.03, 0.02, 0.015, 0.012, 0.01 }) |tolerance| p = improve(upright, level, p, diagonal, free, tolerance, 0);
    return p;
}

/// One step of Gauss and Newton. `hold` keeps the numbers near zero where the
/// lines don't decide.
fn improve(upright: []const Line, level: []const Line, p: Perspective, diagonal: f32, free: []const Param, tolerance: f32, hold: f32) Perspective {
    const h = 0.02;
    const now = p.projection(diagonal).inverse();
    var moved: [4]geo.Projection = undefined;
    for (free, moved[0..free.len]) |which, *m| {
        var q = p;
        add(&q, which, h);
        m.* = q.projection(diagonal).inverse();
    }
    var normal: [4][5]f32 = @splat(@splat(0));
    for ([_][]const Line{ upright, level }, [_]bool{ true, false }) |lines, up| for (lines) |l| {
        const off = deviation(now, l, up) orelse continue;
        const k = off / tolerance;
        if (@abs(k) >= 1) continue;
        const w = l.weight * (1 - k * k) * (1 - k * k);
        var slope: [4]f32 = undefined;
        for (moved[0..free.len], slope[0..free.len]) |m, *s| s.* = ((deviation(m, l, up) orelse off) - off) / h;
        for (0..free.len) |i| {
            for (0..free.len) |j| normal[i][j] += w * slope[i] * slope[j];
            normal[i][4] -= w * slope[i] * off;
        }
    };
    var trace: f32 = 1e-12;
    for (0..free.len) |i| trace += normal[i][i];
    for (free, 0..) |which, i| {
        normal[i][i] += 1e-4 * trace + hold;
        normal[i][4] -= hold * switch (which) {
            .rotate => p.rotate,
            .vertical => p.vertical,
            .horizontal => p.horizontal,
            .focal => 20 * @log(p.focal),
        };
    }
    // Elimination; the numbers on the diagonal are large enough.
    const n = free.len;
    for (0..n) |i| for (i + 1..n) |j| {
        const k = normal[j][i] / normal[i][i];
        for (i..5) |c| normal[j][c] -= k * normal[i][c];
    };
    var out = p;
    var step: [4]f32 = undefined;
    var i = n;
    while (i > 0) {
        i -= 1;
        var v = normal[i][4];
        for (i + 1..n) |j| v -= normal[i][j] * step[j];
        step[i] = v / normal[i][i];
        if (!std.math.isFinite(step[i])) return p;
        add(&out, free[i], std.math.clamp(step[i], -8, 8));
    }
    return out;
}

/// The least tilt that makes every guide upright or level.
pub fn follow(guides: []const Guide, g: geo.Geometry, lens: ?f32) Perspective {
    var upright: [most_guides]Line = undefined;
    var level: [most_guides]Line = undefined;
    var ups: usize = 0;
    var levels: usize = 0;
    for (guides) |guide| {
        const l: Line = .{ .a = g.toOriented(guide.a), .b = g.toOriented(guide.b) };
        if (guide.upright) {
            upright[ups] = l;
            ups += 1;
        } else {
            level[levels] = l;
            levels += 1;
        }
    }
    var p: Perspective = .{ .focal = std.math.clamp(lens orelse 1, 0.45, 4) };
    const free: []const Param = if (ups > 1 and levels > 1 and lens == null) &.{ .rotate, .vertical, .horizontal, .focal } else &.{ .rotate, .vertical, .horizontal };
    for (0..60) |i| p = improve(upright[0..ups], level[0..levels], p, std.math.hypot(g.src_w, g.src_h), free, 2, if (i < 20) 1e-5 else 1e-7);
    p.aspect = g.perspective.aspect;
    return p;
}

// ---- finding lines

/// Straight contours inside the crop, or inside the exposed frame while there
/// is no crop. The caller frees them.
pub fn findLines(gpa: std.mem.Allocator, proxy: *const Proxy, view: geo.View) ![]Line {
    const w = proxy.w;
    const h = proxy.h;
    const n = w * h;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var found: std.ArrayList(Line) = .empty;
    errdefer found.deinit(gpa);
    if (w < 16 or h < 16) return found.toOwnedSlice(gpa);

    const g = view.geometry;
    var area = g;
    if (!g.isCropped()) if (try analysis.findFrame(gpa, proxy, view)) |film| {
        area = .init(g.src_w, g.src_h, 0);
        area.crop = .{
            .x0 = film.center[0] - film.size[0] / 2 - g.src_w / 2,
            .x1 = film.center[0] + film.size[0] / 2 - g.src_w / 2,
            .y0 = film.center[1] - film.size[1] / 2 - g.src_h / 2,
            .y1 = film.center[1] + film.size[1] / 2 - g.src_h / 2,
        };
    };
    // The edge of the film is straight as well, but says nothing.
    const border = 0.025 * @min(area.crop.width(), area.crop.height());
    const inside: geo.Rect = .{ .x0 = area.crop.x0 + border, .y0 = area.crop.y0 + border, .x1 = area.crop.x1 - border, .y1 = area.crop.y1 - border };

    const logs = try a.alloc(f32, n);
    for (logs, proxy.data) |*o, v| o.* = @log2(@max(v, 1e-6));
    const strength = try a.alloc(f32, n);
    const angle = try a.alloc(f32, n);
    @memset(strength, 0);
    var counts: [256]u32 = @splat(0);
    const top = 2.0;
    for (1..h - 1) |y| for (1..w - 1) |x| {
        const i = y * w + x;
        // Sobel: smoothed along the contour.
        const dx = (logs[i - w + 1] + 2 * logs[i + 1] + logs[i + w + 1] - logs[i - w - 1] - 2 * logs[i - 1] - logs[i + w - 1]) / 4;
        const dy = (logs[i + w - 1] + 2 * logs[i + w] + logs[i + w + 1] - logs[i - w - 1] - 2 * logs[i - w] - logs[i - w + 1]) / 4;
        strength[i] = @sqrt(dx * dx + dy * dy);
        angle[i] = std.math.atan2(dy, dx);
        counts[bucket(strength[i], top)] += 1;
    };
    // The strongest first, as far as they stand out from the rest.
    var starts: [257]u32 = @splat(0);
    for (0..256) |k| starts[k + 1] = starts[k] + counts[255 - k];
    const order = try a.alloc(u32, starts[256]);
    var next = starts;
    for (1..h - 1) |y| for (1..w - 1) |x| {
        const i = y * w + x;
        const k = 255 - bucket(strength[i], top);
        order[next[k]] = @intCast(i);
        next[k] += 1;
    };
    const weakest = @max(0.06, strength[order[order.len / 4]] * 0.8);

    const used = try a.alloc(bool, n);
    @memset(used, false);
    var region: std.ArrayList(u32) = .empty;
    const shortest = 0.022 * @as(f32, @floatFromInt(@max(w, h)));
    const alike = @cos(std.math.degreesToRadians(20.0));
    for (order) |seed| {
        if (strength[seed] < weakest) break;
        if (used[seed]) continue;
        region.clearRetainingCapacity();
        try region.append(a, seed);
        used[seed] = true;
        var sx = @cos(angle[seed]);
        var sy = @sin(angle[seed]);
        var done: usize = 0;
        while (done < region.items.len) : (done += 1) {
            const i = region.items[done];
            const len = @sqrt(sx * sx + sy * sy);
            for ([_]usize{ i - w - 1, i - w, i - w + 1, i - 1, i + 1, i + w - 1, i + w, i + w + 1 }) |j| {
                if (used[j] or strength[j] < weakest) continue;
                const cx = @cos(angle[j]);
                const cy = @sin(angle[j]);
                if ((cx * sx + cy * sy) < alike * len) continue;
                used[j] = true;
                sx += cx;
                sy += cy;
                try region.append(a, @intCast(j));
            }
        }
        const l = straight(region.items, strength, w, shortest) orelse continue;
        var ends: [2]Vec = undefined;
        var out = false;
        for (&ends, [_]Vec{ l.a, l.b }) |*e, p| {
            const s: Vec = .{ .x = (p.x + 0.5) * Proxy.factor, .y = (p.y + 0.5) * Proxy.factor };
            const flat = view.film.undo(view.warp.undo(s));
            out = out or !inside.contains(area.toFrame(flat));
            e.* = g.toOriented(flat);
        }
        if (out) continue;
        const length = std.math.hypot(ends[1].x - ends[0].x, ends[1].y - ends[0].y);
        try found.append(gpa, .{ .a = ends[0], .b = ends[1], .weight = length });
    }
    return found.toOwnedSlice(gpa);
}

fn bucket(v: f32, top: f32) usize {
    return @intFromFloat(std.math.clamp(@sqrt(v / top), 0, 1) * 255);
}

/// The line through a group of pixels, if that is what they are.
fn straight(region: []const u32, strength: []const f32, w: usize, shortest: f32) ?struct { a: Vec, b: Vec } {
    if (@as(f32, @floatFromInt(region.len)) < shortest) return null;
    var sum: f32 = 0;
    var mx: f32 = 0;
    var my: f32 = 0;
    for (region) |i| {
        mx += strength[i] * @as(f32, @floatFromInt(i % w));
        my += strength[i] * @as(f32, @floatFromInt(i / w));
        sum += strength[i];
    }
    mx /= sum;
    my /= sum;
    var xx: f32 = 0;
    var xy: f32 = 0;
    var yy: f32 = 0;
    for (region) |i| {
        const x = @as(f32, @floatFromInt(i % w)) - mx;
        const y = @as(f32, @floatFromInt(i / w)) - my;
        xx += strength[i] * x * x;
        xy += strength[i] * x * y;
        yy += strength[i] * y * y;
    }
    const t = std.math.atan2(2 * xy, xx - yy) / 2;
    const c = @cos(t);
    const s = @sin(t);
    const thick = @sqrt(@max(0, (xx * s * s - 2 * xy * c * s + yy * c * c) / sum));
    var lo: f32 = 0;
    var hi: f32 = 0;
    for (region) |i| {
        const along = (@as(f32, @floatFromInt(i % w)) - mx) * c + (@as(f32, @floatFromInt(i / w)) - my) * s;
        lo = @min(lo, along);
        hi = @max(hi, along);
    }
    const length = hi - lo;
    if (length < shortest or thick > 1.3 or thick > length / 12) return null;
    return .{ .a = .{ .x = mx + c * lo, .y = my + s * lo }, .b = .{ .x = mx + c * hi, .y = my + s * hi } };
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// Uprights and levels as a tilted camera sees them, among others at random.
fn scene(gpa: std.mem.Allocator, p: Perspective, diagonal: f32) ![]Line {
    const m = p.projection(diagonal);
    var random: std.Random.DefaultPrng = .init(7);
    const r = random.random();
    const lines = try gpa.alloc(Line, 90);
    for (lines, 0..) |*l, i| {
        const x = (r.float(f32) - 0.5) * 0.6 * diagonal;
        const y = (r.float(f32) - 0.5) * 0.5 * diagonal;
        const turn = if (i < 30) std.math.pi / 2.0 else if (i < 60) 0 else r.float(f32) * std.math.pi;
        const n = 0.05 * diagonal;
        l.* = .{ .a = m.apply(.{ .x = x, .y = y }), .b = m.apply(.{ .x = x + n * @cos(turn), .y = y + n * @sin(turn) }), .weight = n };
    }
    return lines;
}

test "the tilt of the camera is found from lines" {
    const gpa = testing.allocator;
    for ([_]Perspective{
        .{ .vertical = 18, .horizontal = 12, .rotate = 2, .focal = 0.8 },
        .{ .vertical = -9, .rotate = -3 },
        .{ .horizontal = -14 },
        .{},
    }) |want| {
        const lines = try scene(gpa, want, 1000);
        defer gpa.free(lines);
        const got = (try solve(gpa, lines, 1000, .full, null)).?;
        try testing.expectApproxEqAbs(want.rotate, got.rotate, 0.3);
        try testing.expectApproxEqAbs(want.vertical, got.vertical, 1);
        try testing.expectApproxEqAbs(want.horizontal, got.horizontal, 1);
        // Whatever the lens, they end up where they belong.
        const m = got.projection(1000).inverse();
        for (lines[0..60], 0..) |l, i| try testing.expect(@abs(deviation(m, l, i < 30).?) < 0.01);

        const level = (try solve(gpa, lines, 1000, .level, null)).?;
        try testing.expect(level.vertical == 0 and level.horizontal == 0);
        const vertical = (try solve(gpa, lines, 1000, .vertical, null)).?;
        try testing.expectEqual(0, vertical.horizontal);
        const up = vertical.projection(1000).inverse();
        for (lines[0..30]) |l| try testing.expect(@abs(deviation(up, l, true).?) < 0.01);
    }
    try testing.expectEqual(null, try solve(gpa, &.{}, 1000, .auto, null));
}

test "guides are followed" {
    var g: geo.Geometry = .init(800, 600, 1);
    g.mirror = true;
    g.perspective = .{ .vertical = 12, .horizontal = 8, .rotate = 2 };
    const at = struct {
        fn at(q: geo.Geometry, x: f32, y: f32) Vec {
            return q.toSource(.{ .x = x, .y = y });
        }
    }.at;
    const guides = [_]Guide{
        .{ .a = at(g, -150, -200), .b = at(g, -150, 200), .upright = true },
        .{ .a = at(g, 150, -200), .b = at(g, 150, 200), .upright = true },
        .{ .a = at(g, -150, -200), .b = at(g, 150, -200), .upright = false },
        .{ .a = at(g, -150, 200), .b = at(g, 150, 200), .upright = false },
    };
    for (1..5) |n| {
        const got = follow(guides[0..n], g, null);
        const m = got.projection(1000).inverse();
        for (guides[0..n]) |guide| try testing.expect(@abs(deviation(m, .{ .a = g.toOriented(guide.a), .b = g.toOriented(guide.b) }, guide.upright).?) < 0.005);
        if (n == 3) try testing.expectApproxEqAbs(12, got.vertical, 1);
    }
}

test "lines are found in a picture" {
    const gpa = testing.allocator;
    var proxy: Proxy = try .init(gpa, 4800, 3600);
    defer proxy.deinit(gpa);
    var g: geo.Geometry = .init(4800, 3600, 0);
    g.perspective = .{ .vertical = 14, .rotate = 1.5 };
    const m = g.frameToSource().inverse();
    var random: std.Random.DefaultPrng = .init(3);
    // Windows in a wall.
    for (proxy.data, 0..) |*v, i| {
        // With smooth contours, as a lens draws them.
        var light: f32 = 0;
        for (0..16) |k| {
            const p = m.apply(.{
                .x = (@as(f32, @floatFromInt(i % proxy.w)) + (@as(f32, @floatFromInt(k % 4)) + 0.5) / 4) * Proxy.factor,
                .y = (@as(f32, @floatFromInt(i / proxy.w)) + (@as(f32, @floatFromInt(k / 4)) + 0.5) / 4) * Proxy.factor,
            });
            light += if (@mod(p.x, 600) < 250 and @mod(p.y, 700) < 450) 0.3 else 0.1;
        }
        v.* = light / 16 * (1 + 0.1 * (random.random().float(f32) - 0.5));
    }
    const lines = try findLines(gpa, &proxy, .{ .geometry = .init(4800, 3600, 0) });
    defer gpa.free(lines);
    try testing.expect(lines.len > 30);
    const got = (try solve(gpa, lines, 6000, .vertical, null)).?;
    try testing.expectApproxEqAbs(14, got.vertical, 0.6);
    try testing.expectApproxEqAbs(1.5, got.rotate, 0.2);
}
