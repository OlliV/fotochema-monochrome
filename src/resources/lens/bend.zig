//! Finds the distortion of the taking lens from the picture alone, for lenses
//! without a profile. Whatever the perspective, what was straight in front of
//! the lens is straight in the picture, unless the lens bent it. So the right
//! correction is the one that leaves most of the long contours straight. Things
//! that really are round disagree with each other, and are outvoted.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const contours = @import("../../core/geometry/contours.zig");
const Proxy = @import("../sensor/proxy.zig").Proxy;
const Original = @import("original.zig").Original;
const Warp = @import("../../core/geometry/warp.zig").Warp;
const Vec = geo.Vec;

/// The most that is looked for either way, as far as the slider goes.
pub const most = 0.15;

pub const Found = struct {
    /// For `Original.bend`.
    bend: f32,
    /// How far that might be off, judging by how much the contours disagree.
    spread: f32,
    /// How many contours agree and have a say in it,
    count: usize,
    /// and how many pictures have such contours.
    pictures: usize,

    /// Whether it is better than leaving the picture alone.
    pub fn isClear(f: Found) bool {
        return f.count >= 5 and f.spread < 0.008 and @abs(f.bend) < 0.97 * most;
    }
};

/// Distortions that are tried; those between them are interpolated.
const knots = 31;
const step = 2.0 * most / @as(f32, knots - 1);

/// How far the middle of a contour is out of line with its ends, for each
/// distortion, as a multiple of what it may be for a straight one.
pub const Bow = struct {
    off: [knots]f32,
    weight: f32,

    fn at(b: *const Bow, bend: f32) f32 {
        const t = std.math.clamp((bend + most) / step, 0, knots - 1);
        const i: usize = @min(knots - 2, @as(usize, @intFromFloat(t)));
        return std.math.lerp(b.off[i], b.off[i + 1], t - @as(f32, @floatFromInt(i)));
    }
    /// How well it agrees, from 0 to 1.
    fn agrees(b: *const Bow, bend: f32) f32 {
        const k = b.at(bend) / 3;
        const u = @max(0, 1 - k * k);
        return u * u;
    }
};

/// What the contours in a picture say about the lens, for `vote`. The caller
/// frees it. `o` says where the film is and which profile is corrected besides;
/// `scan` is the scanning lens. Only what is in `crop` counts, if there is one:
/// a frame that wasn't found has edges in it.
pub fn measure(gpa: std.mem.Allocator, proxy: *const Proxy, o: *const Original, scan: Warp, crop: ?geo.Geometry) ![]Bow {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var bows: std.ArrayList(Bow) = .empty;
    if (proxy.w < 16 or proxy.h < 16) return gpa.alloc(Bow, 0);
    const w: f32 = @floatFromInt(proxy.w * Proxy.factor);
    const h: f32 = @floatFromInt(proxy.h * Proxy.factor);
    const film = if (o.isPlaced()) o.film else @TypeOf(o.film).whole(w, h);
    // The edge of the film wasn't drawn by the lens, and is straight already.
    const border = 0.025 * @min(film.size[0], film.size[1]);
    const half: [2]f32 = .{ film.size[0] / 2 - border, film.size[1] / 2 - border };

    var warps: [knots]Warp = undefined;
    for (&warps, 0..) |*m, i| {
        var tried = o.*;
        tried.enabled = true;
        tried.bend = @as(f32, @floatFromInt(i)) * step - most;
        m.* = tried.warp(scan, w, h);
    }

    var all: contours.Contours = try .init(a, proxy);
    for (all.used, all.strength, 0..) |*used, strength, i| {
        if (strength < all.weakest) continue;
        const s = middle(@floatFromInt(i % all.w), @floatFromInt(i / all.w));
        used.* = @abs(s.x - film.center[0]) > half[0] or @abs(s.y - film.center[1]) > half[1] or
            (if (crop) |g| !g.crop.contains(g.toFrame(warps[knots / 2].undo(scan.undo(s)))) else false);
    }
    const size = @max(film.size[0], film.size[1]) / Proxy.factor;
    const pieces = try join(a, &all, 0.012 * size, size);
    for (pieces) |piece| {
        const fit = piece.fit;
        if (piece.part or fit.length() < 0.05 * size) continue;
        var nodes: Nodes = .of(piece.pixels, all.strength, all.w, fit);
        if (nodes.len < 6) continue;
        for (nodes.slice()) |*n| n.p = scan.undo(middle(n.p.x, n.p.y));
        try bows.append(a, nodes.bow(&warps) orelse continue);
    }
    return gpa.dupe(Bow, bows.items);
}

/// Of a pixel of the small copy, in the scan.
fn middle(x: f32, y: f32) Vec {
    return .{ .x = (x + 0.5) * Proxy.factor, .y = (y + 0.5) * Proxy.factor };
}

/// A contour that is about straight, or several that continue each other.
const Piece = struct {
    pixels: []const u32,
    fit: contours.Fit,
    /// Which side is lighter, across the direction of the fit.
    side: f32,
    /// Of a longer one by now.
    part: bool = false,

    fn of(pixels: []const u32, all: *const contours.Contours) Piece {
        const fit: contours.Fit = .of(pixels, all.strength, all.w);
        var side: f32 = 0;
        for (pixels) |i| side += all.strength[i] * (@sin(all.angle[i]) * fit.c - @cos(all.angle[i]) * fit.s);
        return .{ .pixels = pixels, .fit = fit, .side = side };
    }

    /// How far beside this one the other lies where they would meet. Null if
    /// it doesn't continue it.
    fn meets(p: *const Piece, q: *const Piece) ?f32 {
        const f = p.fit;
        const g = q.fit;
        const same = f.c * g.c + f.s * g.s;
        // Nearly the same direction, which is less certain for short ones, and
        // light on the same side.
        const turn = @abs(f.c * g.s - f.s * g.c);
        if (turn > 0.03 + 1 / @min(f.length(), g.length()) or @abs(same) < 0.9 or (p.side * q.side * same) < 0) return null;
        const ahead = (g.x - f.x) * f.c + (g.y - f.y) * f.s > 0;
        // The end of the other one that is closer.
        const t = if (ahead == (same > 0)) g.lo else g.hi;
        const x = g.x + g.c * t - f.x;
        const y = g.y + g.s * t - f.y;
        const along = x * f.c + y * f.s;
        const gap = if (ahead) along - f.hi else f.lo - along;
        if (gap < -3 or gap > std.math.clamp(0.3 * f.length(), 8, 60)) return null;
        const off = @abs(y * f.c - x * f.s);
        // The lens may have bent it.
        return if (off < 1.5 + 0.006 * f.length()) off else null;
    }
};

/// Grain, and people who stand in front of it, break a long edge into pieces
/// that are too short to tell whether they are bent.
fn join(a: std.mem.Allocator, all: *contours.Contours, shortest: f32, size: f32) ![]Piece {
    var list: std.ArrayList(Piece) = .empty;
    while (try all.next(a)) |region| {
        if (@as(f32, @floatFromInt(region.len)) < shortest) continue;
        const piece: Piece = .of(region, all);
        const f = piece.fit;
        if (f.length() < shortest or f.thick > 1.3 + 0.02 * f.length() or f.thick > f.length() / 8) continue;
        var kept = piece;
        kept.pixels = try a.dupe(u32, region);
        try list.append(a, kept);
    }
    const pieces = list.items;
    std.mem.sortUnstable(Piece, pieces, {}, struct {
        fn longer(_: void, x: Piece, y: Piece) bool {
            return x.fit.length() > y.fit.length();
        }
    }.longer);
    for (pieces, 0..) |*p, i| {
        // Shorter ones have nothing left to join.
        if (p.part or p.fit.length() < 0.02 * size) continue;
        while (true) {
            var closest: f32 = 1e9;
            var other: ?*Piece = null;
            for (pieces[i + 1 ..]) |*q| {
                if (q.part) continue;
                const off = p.meets(q) orelse continue;
                if (off < closest) {
                    closest = off;
                    other = q;
                }
            }
            const q = other orelse break;
            q.part = true;
            p.* = .of(try std.mem.concat(a, u32, &.{ p.pixels, q.pixels }), all);
        }
    }
    return pieces;
}

/// Points along a contour, each from several pixels.
const Nodes = struct {
    const Node = struct { p: Vec = .{ .x = 0, .y = 0 }, weight: f32 = 0 };
    all: [64]Node = @splat(.{}),
    len: usize = 0,

    fn slice(n: *Nodes) []Node {
        return n.all[0..n.len];
    }

    fn of(region: []const u32, strength: []const f32, w: usize, fit: contours.Fit) Nodes {
        var out: Nodes = .{};
        const count: f32 = @floor(std.math.clamp(fit.length() / 4, 1, 64));
        for (region) |i| {
            const x: f32 = @floatFromInt(i % w);
            const y: f32 = @floatFromInt(i / w);
            const along = (x - fit.x) * fit.c + (y - fit.y) * fit.s;
            const k: usize = @intFromFloat(std.math.clamp((along - fit.lo) / fit.length() * count, 0, count - 1));
            const n = &out.all[k];
            n.p.x += strength[i] * x;
            n.p.y += strength[i] * y;
            n.weight += strength[i];
        }
        for (out.all) |n| if (n.weight > 0) {
            out.all[out.len] = .{ .p = .{ .x = n.p.x / n.weight, .y = n.p.y / n.weight }, .weight = n.weight };
            out.len += 1;
        };
        return out;
    }

    /// Null if it says nothing about the lens.
    fn bow(nodes: *Nodes, warps: *const [knots]Warp) ?Bow {
        var out: Bow = .{ .off = undefined, .weight = 1 };
        var noise: f32 = 1e9;
        var long: f32 = 0;
        for (warps, &out.off) |m, *off| {
            var p: [64]Vec = undefined;
            for (nodes.slice(), p[0..nodes.len]) |n, *q| q.* = m.undo(n.p);
            const arc = Arc.of(p[0..nodes.len], nodes.slice()) orelse return null;
            off.* = arc.bow;
            noise = @min(noise, arc.noise);
            long = arc.length;
        }
        const px = Proxy.factor;
        // Neither an arc nor straight.
        if (noise > 0.6 * px) return null;
        const n: f32 = @floatFromInt(nodes.len);
        // Neighbouring pixels share their noise, and nothing is quite straight.
        const from_noise = 2 * noise * @sqrt(45.0 / 4.0 / n);
        const usual = @sqrt(from_noise * from_noise + 0.04 * 0.04 * px * px + 0.0008 * 0.0008 * long * long);
        for (&out.off) |*v| v.* /= usual;
        // Lines towards the middle of the lens stay straight whatever it does.
        const says = @abs(out.off[knots - 1] - out.off[0]) / (2 * most);
        if (says * 0.03 < 1) return null;
        return out;
    }
};

/// A parabola through points.
const Arc = struct {
    /// How far its middle is from the line between its ends,
    bow: f32,
    /// how far the points are from it,
    noise: f32,
    length: f32,

    fn of(p: []const Vec, nodes: []const Nodes.Node) ?Arc {
        const a = p[0];
        const b = p[p.len - 1];
        const length = std.math.hypot(b.x - a.x, b.y - a.y);
        if (length < 1) return null;
        const c = (b.x - a.x) / length;
        const s = (b.y - a.y) / length;
        // Along from -1 to 1, and across.
        var m: [3][4]f64 = @splat(@splat(0));
        for (p, nodes) |q, n| {
            const t = 2 * ((q.x - a.x) * c + (q.y - a.y) * s) / length - 1;
            const v = (q.y - a.y) * c - (q.x - a.x) * s;
            const base: [4]f64 = .{ 1, t, t * t, v };
            for (0..3) |i| for (0..4) |j| {
                m[i][j] += n.weight * base[i] * base[j];
            };
        }
        for (0..3) |i| for (i + 1..3) |j| {
            if (m[i][i] < 1e-9) return null;
            const k = m[j][i] / m[i][i];
            for (i..4) |l| m[j][l] -= k * m[i][l];
        };
        if (m[2][2] < 1e-9) return null;
        const q2 = m[2][3] / m[2][2];
        const q1 = (m[1][3] - m[1][2] * q2) / m[1][1];
        const q0 = (m[0][3] - m[0][2] * q2 - m[0][1] * q1) / m[0][0];
        var sum: f64 = 0;
        var all: f64 = 0;
        for (p, nodes) |q, n| {
            const t = 2 * ((q.x - a.x) * c + (q.y - a.y) * s) / length - 1;
            const v = (q.y - a.y) * c - (q.x - a.x) * s;
            const e = v - (q0 + t * (q1 + t * q2));
            sum += n.weight * e * e;
            all += n.weight;
        }
        return .{ .bow = @floatCast(q2), .noise = @floatCast(@sqrt(sum / all)), .length = length };
    }
};

/// The distortion that most contours agree on, in one picture or in several
/// that were taken with the same lens. Null if there is nothing to go by.
pub fn vote(gpa: std.mem.Allocator, pictures: []const []const Bow) !?Found {
    var all: std.ArrayList(Bow) = .empty;
    defer all.deinit(gpa);
    // Where the contours of each picture start.
    var starts: std.ArrayList(usize) = .empty;
    defer starts.deinit(gpa);
    for (pictures) |bows| if (bows.len > 0) {
        try starts.append(gpa, all.items.len);
        try all.appendSlice(gpa, bows);
    };
    const bows = all.items;
    if (bows.len == 0) return null;
    const count = starts.items.len;
    try starts.append(gpa, bows.len);

    const bend = best(bows);
    var agree: usize = 0;
    for (bows) |*b| agree += @intFromBool(@abs(b.at(bend)) < 2);
    // Would other pictures, with other contours of the same kind, have said the
    // same? Those of one picture may all be bent by the same road.
    var random: std.Random.DefaultPrng = .init(1);
    const r = random.random();
    const rounds = 40;
    var off: [rounds]f32 = undefined;
    for (&off) |*v| {
        for (bows) |*b| b.weight = 0;
        for (0..count) |_| {
            const i = if (count > 1) r.uintLessThan(usize, count) else 0;
            const some = bows[starts.items[i]..starts.items[i + 1]];
            for (0..some.len) |_| some[r.uintLessThan(usize, some.len)].weight += 1;
        }
        v.* = @abs(best(bows) - bend);
    }
    std.mem.sortUnstable(f32, &off, {}, std.sort.asc(f32));
    // Five in six are closer than this.
    return .{ .bend = bend, .spread = off[rounds * 5 / 6], .count = agree, .pictures = count };
}

fn best(bows: []const Bow) f32 {
    var at: f32 = 0;
    var score: f32 = -1;
    const tries = 121;
    const fine = 2.0 * most / @as(f32, tries - 1);
    for (0..tries) |i| {
        const bend = @as(f32, @floatFromInt(i)) * fine - most;
        const s = total(bows, bend);
        if (s > score) {
            score = s;
            at = bend;
        }
    }
    var width: f32 = fine / 2;
    for (0..6) |_| {
        for ([_]f32{ at - width, at + width }) |bend| {
            const s = total(bows, bend);
            if (s > score) {
                score = s;
                at = bend;
            }
        }
        width /= 2;
    }
    return std.math.clamp(at, -most, most);
}

fn total(bows: []const Bow, bend: f32) f32 {
    var sum: f32 = 0;
    for (bows) |*b| if (b.weight > 0) {
        sum += b.weight * b.agrees(bend);
    };
    return sum;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// A picture of the size of a scan, with grain, as `o` would have to correct it.
fn picture(gpa: std.mem.Allocator, o: *const Original, comptime scene: fn (Vec) bool) !Proxy {
    const proxy: Proxy = try .init(gpa, 6400, 4800);
    const m = o.warp(.{}, 6400, 4800);
    var random: std.Random.DefaultPrng = .init(5);
    for (proxy.data, 0..) |*v, i| {
        var light: f32 = 0;
        for (0..16) |k| {
            const p = m.undo(.{
                .x = (@as(f32, @floatFromInt(i % proxy.w)) + (@as(f32, @floatFromInt(k % 4)) + 0.5) / 4) * Proxy.factor,
                .y = (@as(f32, @floatFromInt(i / proxy.w)) + (@as(f32, @floatFromInt(k / 4)) + 0.5) / 4) * Proxy.factor,
            });
            light += if (scene(p)) 0.3 else 0.1;
        }
        v.* = light / 16 * (1 + 0.1 * (random.random().float(f32) - 0.5));
    }
    return proxy;
}

fn find(gpa: std.mem.Allocator, proxy: *const Proxy, o: *const Original) !?Found {
    const bows = try measure(gpa, proxy, o, .{}, null);
    defer gpa.free(bows);
    return vote(gpa, &.{bows});
}

fn placed(bend: f32) Original {
    return .{ .enabled = true, .bend = bend, .film = .{ .center = .{ 3300, 2350 }, .size = .{ 5600, 4200 }, .found = .frame } };
}

/// Boards, some upright and some level, seen from the side and with a ball in
/// front of them.
fn boards(p: Vec) bool {
    if (std.math.hypot(p.x - 2600, p.y - 2900) < 700) return true;
    const w = 1 + p.x / 20000;
    return if (p.x < 3700) @mod(p.y / w, 700) < 350 else @mod(p.x / w, 600) < 300;
}

/// Rings, none of them straight.
fn rings(p: Vec) bool {
    return @mod(std.math.hypot(@mod(p.x, 1500) - 750, @mod(p.y, 1300) - 650), 260) < 130;
}

test "distortion is found from things that are straight" {
    const gpa = testing.allocator;
    for ([_]f32{ 0.04, -0.025, 0 }) |bend| {
        const o = placed(bend);
        var proxy = try picture(gpa, &o, boards);
        defer proxy.deinit(gpa);
        // Whatever the slider is at.
        const f = (try find(gpa, &proxy, &placed(0.1))).?;
        try testing.expect(f.isClear());
        try testing.expectApproxEqAbs(bend, f.bend, 0.003);
        // What a profile does already isn't corrected again.
        var known = placed(0);
        known.coefficients.distortion = .{ -0.02, 0, 0 };
        const rest = (try find(gpa, &proxy, &known)).?;
        try testing.expectApproxEqAbs(bend - 0.02, rest.bend, 0.003);
    }
}

test "round things say nothing about the lens" {
    const gpa = testing.allocator;
    var proxy = try picture(gpa, &placed(0), rings);
    defer proxy.deinit(gpa);
    if (try find(gpa, &proxy, &placed(0))) |f| try testing.expect(!f.isClear());
    @memset(proxy.data, 0.2);
    try testing.expectEqual(null, try find(gpa, &proxy, &placed(0)));
}

/// Two boards only, along one side.
fn few(p: Vec) bool {
    return @abs(p.y - 700) < 150;
}

test "pictures that say too little alone are enough together" {
    const gpa = testing.allocator;
    const o = placed(0.03);
    var proxy = try picture(gpa, &o, few);
    defer proxy.deinit(gpa);
    const some = try measure(gpa, &proxy, &placed(0), .{}, null);
    defer gpa.free(some);
    try testing.expect(!(try vote(gpa, &.{some})).?.isClear());
    const f = (try vote(gpa, &.{ some, &.{}, some, some })).?;
    try testing.expect(f.isClear());
    try testing.expectEqual(3, f.pictures);
    try testing.expectApproxEqAbs(@as(f32, 0.03), f.bend, 0.003);

    // Pictures from different lenses don't add up to anything.
    var other = try picture(gpa, &placed(-0.05), few);
    defer other.deinit(gpa);
    const against = try measure(gpa, &other, &placed(0), .{}, null);
    defer gpa.free(against);
    try testing.expect(!(try vote(gpa, &.{ some, some, against, against })).?.isClear());
}
