//! Pictures taken by turning the camera around its lens. Each shows a part of everything around
//! that one place, so it is laid on a cylinder that stands around the camera and is then
//! unrolled. Where a picture is turned to, and how long the lens is, comes from places that were
//! found in two pictures.
//!
//! Unlike where only the back moves, the middle of the lens is at the same place in all of them,
//! and what its distortion does isn't the same in two pictures. So it has to be undone first.
const std = @import("std");
const solve = @import("solve.zig");
const Match = solve.Match;
const Rest = solve.Rest;
const Warp = @import("../../core/geometry/warp.zig").Warp;

const Vec3 = [3]f64;
/// Rows first.
pub const Rotation = [3][3]f64;

pub const upright: Rotation = .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };

pub fn product(a: Rotation, b: Rotation) Rotation {
    var out: Rotation = undefined;
    for (&out, a) |*row, r| for (row, 0..) |*o, k| {
        o.* = r[0] * b[0][k] + r[1] * b[1][k] + r[2] * b[2][k];
    };
    return out;
}

fn apply(m: Rotation, v: Vec3) Vec3 {
    var out: Vec3 = undefined;
    for (&out, m) |*o, r| o.* = r[0] * v[0] + r[1] * v[1] + r[2] * v[2];
    return out;
}

fn back(m: Rotation, v: Vec3) Vec3 {
    var out: Vec3 = undefined;
    for (&out, 0..) |*o, k| o.* = m[0][k] * v[0] + m[1][k] * v[1] + m[2][k] * v[2];
    return out;
}

/// Around the direction of `v`, by its length in radians.
fn around(v: Vec3) Rotation {
    const t = @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    const a = if (t > 1e-9) @sin(t) / t else 1;
    const b = if (t > 1e-5) (1 - @cos(t)) / (t * t) else 0.5;
    const x, const y, const z = v;
    return .{
        .{ 1 - b * (y * y + z * z), b * x * y - a * z, b * x * z + a * y },
        .{ b * x * y + a * z, 1 - b * (x * x + z * z), b * y * z - a * x },
        .{ b * x * z - a * y, b * y * z + a * x, 1 - b * (x * x + y * y) },
    };
}

/// The lens, the same for all pictures.
pub const Lens = struct {
    /// In pixels.
    focal: f64,
    /// Of the picture.
    size: [2]f64,
    /// The camera was held upright, so the cylinder lies on its side in the picture.
    sideways: bool = false,
    /// From the middle of the picture to that of the lens, which may be shifted.
    middle: [2]f64 = .{ 0, 0 },
    /// What the lens does to straight lines. Without `fill`, as nothing is cut off here.
    warp: Warp = .{},
    /// How far from its middle the picture goes, without distortion. Farther out the formula for
    /// that may turn around and come back into the picture.
    reach: f64 = std.math.inf(f64),

    /// Fills in `reach`.
    pub fn measure(l: *Lens) void {
        l.reach = 0;
        for ([_]f64{ -0.5, 0.5 }) |u| for ([_]f64{ -0.5, 0.5 }) |v| {
            const p = l.straight(.{ u * l.size[0], v * l.size[1] });
            l.reach = @max(l.reach, std.math.hypot(p[0], p[1]));
        };
        // With a little around it, for what is asked about its edges.
        l.reach *= 1.02;
    }

    /// From a place in the picture, from its middle, to where it would be without distortion,
    /// from the middle of the lens.
    pub fn straight(l: *const Lens, at: [2]f64) [2]f64 {
        if (!l.warp.active) return .{ at[0] - l.middle[0], at[1] - l.middle[1] };
        const p = l.warp.undo(.{ .x = @floatCast(at[0] + l.size[0] / 2), .y = @floatCast(at[1] + l.size[1] / 2) });
        return .{ p.x - l.warp.center.x, p.y - l.warp.center.y };
    }
    pub fn bent(l: *const Lens, at: [2]f64) [2]f64 {
        if (!l.warp.active) return .{ at[0] + l.middle[0], at[1] + l.middle[1] };
        const p = l.warp.apply(.{ .x = @floatCast(at[0] + l.warp.center.x), .y = @floatCast(at[1] + l.warp.center.y) });
        return .{ p.x - l.size[0] / 2, p.y - l.size[1] / 2 };
    }
    fn swapped(l: *const Lens, v: [2]f64) [2]f64 {
        return if (l.sideways) .{ v[1], v[0] } else v;
    }
};

/// Where a picture is on the cylinder.
pub const Turn = struct {
    lens: *const Lens,
    /// From the directions around the camera to those of this picture.
    rotation: Rotation = upright,
    /// How far around its middle is, which may be more than once.
    angle: f64 = 0,

    pub fn to(t: Turn, at: [2]f64) [2]f64 {
        const l = t.lens;
        const p = l.swapped(l.straight(at));
        const d = back(t.rotation, .{ p[0] / l.focal, p[1] / l.focal, 1 });
        const off = @mod(std.math.atan2(d[0], d[2]) - t.angle + std.math.pi, std.math.tau) - std.math.pi;
        return l.swapped(.{ l.focal * (t.angle + off), l.focal * d[1] / std.math.hypot(d[0], d[2]) });
    }
    pub fn from(t: Turn, v: [2]f64) [2]f64 {
        const l = t.lens;
        const q = l.swapped(v);
        const angle = q[0] / l.focal;
        // Behind the camera, or next to it.
        const nowhere = [2]f64{ 1e7, 1e7 };
        if (@abs(angle - t.angle) > std.math.pi) return nowhere;
        const d = apply(t.rotation, .{ @sin(angle), q[1] / l.focal, @cos(angle) });
        if (d[2] < 0.05 * @abs(d[0]) + 0.05 * @abs(d[1]) + 1e-3) return nowhere;
        const p = [2]f64{ l.focal * d[0] / d[2], l.focal * d[1] / d[2] };
        if (std.math.hypot(p[0], p[1]) > l.reach) return nowhere;
        return l.bent(l.swapped(p));
    }

    /// Goes by `rotation`, and by about where the angle was.
    fn settle(t: *Turn) void {
        const d = t.rotation[2];
        const now = std.math.atan2(d[0], d[2]);
        t.angle += @mod(now - t.angle + std.math.pi, std.math.tau) - std.math.pi;
    }
};

/// Where a picture belongs, whichever way they were taken.
pub const Place = union(enum) {
    shift: solve.Pose,
    turn: Turn,

    pub fn to(p: Place, v: [2]f64) [2]f64 {
        return switch (p) {
            inline else => |q| q.to(v),
        };
    }
    pub fn from(p: Place, v: [2]f64) [2]f64 {
        return switch (p) {
            inline else => |q| q.from(v),
        };
    }
    /// Pixels of the whole for one of the picture, in its middle.
    pub fn size(p: Place) f64 {
        return switch (p) {
            .shift => |q| q.size(),
            .turn => 1,
        };
    }
};

/// A picture on a cylinder of its own, which is what pictures are compared as. Turning the
/// camera then only moves it.
pub const Own = struct {
    turn: Turn,
    /// The lens as it was taken to be when the picture was laid on it.
    rolled: *const Lens,

    fn alone(o: Own) Turn {
        return .{ .lens = o.rolled };
    }
    pub fn to(o: Own, at: [2]f64) [2]f64 {
        return o.turn.to(o.alone().from(at));
    }
    pub fn from(o: Own, v: [2]f64) [2]f64 {
        return o.alone().to(o.turn.from(v));
    }
};

/// The first guess: a picture whose own cylinder is this far from that of the first.
pub fn guess(lens: *const Lens, by: [2]f64) Turn {
    const v = lens.swapped(by);
    const angle = v[0] / lens.focal;
    const up = std.math.atan(v[1] / lens.focal);
    const aside: Rotation = .{ .{ @cos(angle), 0, -@sin(angle) }, .{ 0, 1, 0 }, .{ @sin(angle), 0, @cos(angle) } };
    const tilt: Rotation = .{ .{ 1, 0, 0 }, .{ 0, @cos(up), -@sin(up) }, .{ 0, @sin(up), @cos(up) } };
    return .{ .lens = lens, .rotation = product(tilt, aside), .angle = angle };
}

/// How far the second place is from where the first would be in the second picture, on the
/// cylinder each pixel of which is one of the middle of the picture.
const Difference = struct { off: [2]f64, by: [2][7]f64 };

fn difference(a: *const Turn, b: *const Turn, at: [2][2]f64) ?Difference {
    const l = a.lens;
    const f = l.focal;
    const p = l.swapped(at[0]);
    const q = l.swapped(at[1]);
    const ray = Vec3{ p[0] / f, p[1] / f, 1 };
    var m: Rotation = undefined;
    for (&m, b.rotation) |*row, r| for (row, a.rotation) |*o, s| {
        o.* = r[0] * s[0] + r[1] * s[1] + r[2] * s[2];
    };
    const v = apply(m, ray);
    if (v[2] < 0.1) return null;
    const x = v[0] / v[2];
    const y = v[1] / v[2];
    var out: Difference = .{ .off = .{ f * x - q[0], f * y - q[1] }, .by = undefined };
    // What a change of `v` does, in pixels.
    const rows = [2]Vec3{ .{ f / v[2], 0, -f * x / v[2] }, .{ 0, f / v[2], -f * y / v[2] } };
    for (&out.by, rows, [2]f64{ x, y }) |*by, row, xy| {
        for (0..3) |k| {
            var e: Vec3 = @splat(0);
            e[k] = 1 / f;
            by[k] = -dot(row, cross(apply(m, e), v));
            by[3 + k] = dot(row, cross(e, v));
        }
        // And the focal length, as its logarithm in the same unit.
        by[6] = (f * xy + dot(row, apply(m, .{ -ray[0], -ray[1], 0 }))) / f;
    }
    return out;
}

fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
fn dot(a: Vec3, b: Vec3) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

/// How sure it is what the file says of the focal length, which is rounded and is that at
/// infinity.
const trust = 0.02;

/// Finds where all are turned to, and the focal length. The matches are of `straight` places.
pub fn place(gpa: std.mem.Allocator, lens: *Lens, matches: []Match, turns: []Turn) !Rest {
    if (matches.len == 0) return error.Singular;
    const n = turns.len * 3 + 1;
    const a = try gpa.alloc(f64, n * n);
    defer gpa.free(a);
    const b = try gpa.alloc(f64, n);
    defer gpa.free(b);
    const off = try gpa.alloc(f64, matches.len);
    defer gpa.free(off);
    const sorted = try gpa.alloc(f64, matches.len);
    defer gpa.free(sorted);
    const said = lens.focal;
    for (off, matches) |*o, m| o.* = apart(turns, m);
    var scale: f64 = undefined;
    for (0..40) |_| {
        @memcpy(sorted, off);
        std.mem.sort(f64, sorted, {}, std.sort.asc(f64));
        scale = @max(0.25, 1.48 * sorted[sorted.len / 2]);
        @memset(a, 0);
        @memset(b, 0);
        for (matches, off) |m, o| {
            const d = difference(&turns[m.pair[0]], &turns[m.pair[1]], m.at) orelse continue;
            const w = 1 / (1 + (o / scale) * (o / scale));
            const i = @as(usize, m.pair[0]) * 3;
            const k = @as(usize, m.pair[1]) * 3;
            const column = [7]usize{ i, i + 1, i + 2, k, k + 1, k + 2, n - 1 };
            for (d.off, d.by) |e, by| for (by, column) |x, c| {
                b[c] -= w * x * e;
                for (by, column) |z, g| a[c * n + g] += w * x * z;
            };
        }
        // All of them may turn together. `level` decides that.
        const hold = @as(f64, @floatFromInt(matches.len)) * 1e-3;
        for (0..3) |c| for (0..turns.len) |f| for (0..turns.len) |g| {
            a[(f * 3 + c) * n + g * 3 + c] += hold;
        };
        const unit = lens.focal * trust;
        const firm = @as(f64, @floatFromInt(matches.len)) * 1e-4 * scale * scale / (unit * unit) * lens.focal;
        a[n * n - 1] += firm;
        b[n - 1] -= firm * lens.focal * @log(lens.focal / said);
        try solve.eliminate(a, b);
        var most: f64 = 0;
        for (turns, 0..) |*t, f| {
            const by = Vec3{ b[f * 3] / lens.focal, b[f * 3 + 1] / lens.focal, b[f * 3 + 2] / lens.focal };
            t.rotation = product(around(by), t.rotation);
            for (b[f * 3 ..][0..3]) |v| most = @max(most, @abs(v));
        }
        lens.focal *= @exp(std.math.clamp(b[n - 1] / lens.focal, -0.1, 0.1));
        for (off, matches) |*o, m| o.* = apart(turns, m);
        if (most < 1e-3) break;
    }
    level(turns);
    return solve.judge(matches, off, sorted, scale);
}

fn apart(turns: []const Turn, m: Match) f64 {
    const d = difference(&turns[m.pair[0]], &turns[m.pair[1]], m.at) orelse return 1e6;
    return std.math.hypot(d.off[0], d.off[1]);
}

/// Stands the cylinder upright: cameras are turned to the side and tilted, but hardly ever
/// leaned over, so all their rows lie in one plane, which is that of the horizon. Pictures that
/// are on top of each other don't say, and then the camera itself is taken to be upright.
fn level(turns: []Turn) void {
    var spread: Rotation = @splat(@splat(0));
    var up: Vec3 = @splat(0);
    for (turns) |t| {
        for (0..3) |i| {
            up[i] += t.rotation[1][i];
            for (0..3) |k| spread[i][k] += t.rotation[0][i] * t.rotation[0][k];
        }
    }
    normalize(&up);
    const mean = up;
    const weak = 1e-3 * @as(f64, @floatFromInt(turns.len));
    for (0..3) |i| for (0..3) |k| {
        spread[i][k] += weak * ((if (i == k) @as(f64, 1) else 0) - mean[i] * mean[k]);
    };
    // The direction in which the rows differ least, by going against the one they differ most in.
    for (0..3) |i| spread[i][i] += 1e-9;
    for (0..50) |_| {
        var m: [9]f64 = undefined;
        for (0..3) |i| for (0..3) |k| {
            m[i * 3 + k] = spread[i][k];
        };
        solve.eliminate(&m, &up) catch break;
        normalize(&up);
    }
    if (dot(up, mean) < 0) for (&up) |*v| {
        v.* = -v.*;
    };
    // And the middle of them straight ahead.
    var ahead: Vec3 = @splat(0);
    for (turns) |t| for (&ahead, t.rotation[2]) |*o, v| {
        o.* += v;
    };
    if (@sqrt(dot(ahead, ahead)) < 0.2 * @as(f64, @floatFromInt(turns.len))) ahead = turns[0].rotation[2];
    const along = dot(ahead, up);
    for (&ahead, up) |*v, u| v.* -= along * u;
    normalize(&ahead);
    const aside = cross(up, ahead);
    const all: Rotation = .{ aside, up, ahead };
    var middle: f64 = 0;
    for (turns) |*t| {
        // Seen from the new directions.
        for (&t.rotation) |*row| row.* = apply(all, row.*);
        t.settle();
        middle += t.angle;
    }
    // All the way around the middle one isn't straight ahead, but each has to be within reach.
    middle = @round(middle / @as(f64, @floatFromInt(turns.len)) / std.math.tau) * std.math.tau;
    for (turns) |*t| t.angle -= middle;
}

fn normalize(v: *Vec3) void {
    const n = @sqrt(dot(v.*, v.*));
    for (v) |*x| x.* /= @max(n, 1e-12);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "turned cameras and their focal length are found again" {
    const gpa = testing.allocator;
    for ([_]bool{ false, true }) |sideways| {
        const size = [2]f64{ 6000, 4000 };
        var real: Lens = .{ .focal = 5100, .size = size, .sideways = sideways, .warp = .fit(6000, 4000, .{ 0.5, 0.5 }, .{ -0.03, 0.01, 0 }) };
        real.warp.fill = 1;
        var turns: [5]Turn = undefined;
        for (&turns, 0..) |*t, i| {
            const x = (@as(f64, @floatFromInt(i)) - 2) * 0.35;
            t.* = guess(&real, real.swapped(.{ x * real.focal, (0.1 + 0.02 * x) * real.focal }));
        }
        var random: std.Random.DefaultPrng = .init(5);
        const r = random.random();
        var matches: std.ArrayList(Match) = .empty;
        defer matches.deinit(gpa);
        for (0..4) |i| for (0..80) |k| {
            const at = [2]f64{ (r.float(f64) - 0.5) * size[0], (r.float(f64) - 0.5) * size[1] };
            var there = turns[i + 1].from(turns[i].to(at));
            if (@abs(there[0]) > size[0] / 2 or @abs(there[1]) > size[1] / 2) continue;
            if (k % 6 == 0) there[0] += 15;
            const p = real.straight(at);
            const q = real.straight(there);
            try matches.append(gpa, .{ .pair = .{ @intCast(i), @intCast(i + 1) }, .at = .{ p, .{ q[0] + 0.1 * r.floatNorm(f64), q[1] + 0.1 * r.floatNorm(f64) } } });
        };
        var lens = real;
        lens.focal = 5000;
        var found: [5]Turn = undefined;
        for (&found, 0..) |*t, i| t.* = guess(&lens, lens.swapped(.{ @as(f64, @floatFromInt(i)) * 1700, 20 }));
        const rest = try place(gpa, &lens, matches.items, &found);
        try testing.expect(rest.median < 0.3);
        try testing.expectApproxEqRel(5100, lens.focal, 2e-3);
        for (found, turns) |t, want| {
            // The same height everywhere, as the horizon is level.
            try testing.expectApproxEqAbs(want.angle, t.angle, 2e-3);
            for (t.rotation, want.rotation) |x, y| for (x, y) |u, v| try testing.expectApproxEqAbs(v, u, 5e-3);
            for (t.from(t.to(.{ 900, -700 })), [2]f64{ 900, -700 }) |u, v| try testing.expectApproxEqAbs(v, u, 0.02);
        }
    }
}

test "a lens as it turns only moves the picture on its own cylinder" {
    const lens: Lens = .{ .focal = 4000, .size = .{ 3000, 2000 } };
    const a: Own = .{ .turn = .{ .lens = &lens }, .rolled = &lens };
    const b: Own = .{ .turn = guess(&lens, .{ 1200, 0 }), .rolled = &lens };
    const there = b.from(a.to(.{ 1000, 300 }));
    try testing.expectApproxEqAbs(-200, there[0], 1e-3);
    try testing.expectApproxEqAbs(300, there[1], 1e-3);
}

test "what is far outside a picture doesn't come back into it" {
    var lens: Lens = .{ .focal = 4000, .size = .{ 3000, 2000 }, .warp = .fit(3000, 2000, .{ 0.5, 0.5 }, .{ -0.06, -0.02, 0 }) };
    lens.warp.fill = 1;
    lens.measure();
    const t: Turn = .{ .lens = &lens };
    for (0..400) |i| {
        const x = @as(f64, @floatFromInt(i)) * 30;
        const at = t.from(.{ x + 1, 0 });
        // The picture ends at 1500, and a little later without distortion.
        try testing.expect((@abs(at[0]) < 1500) == (x + 1 < t.to(.{ 1500, 0 })[0]));
    }
}
