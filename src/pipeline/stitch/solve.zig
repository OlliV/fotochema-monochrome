//! Where each picture lies in the whole, from places that were found in two of them, and how
//! much brighter or darker each was taken.
//!
//! The lens stays and the back moves behind it, so a picture is a window on one larger
//! picture, and all that should differ is where the window is. Real rails aren't quite
//! parallel to the sensor, though, and have some play. Over a few centimetres that changes the
//! size by a few thousandths and turns the back a little, which is many pixels in the corners.
//! So each picture also has a size and a turn of its own. How large those are is told, and too
//! much of them means that something else was moved.
const std = @import("std");

/// From a picture to the whole, both in pixels of the picture, from its middle.
pub const Pose = struct {
    /// Size and turn: 1 and 0 for a back that only moves sideways.
    a: f64 = 1,
    b: f64 = 0,
    x: f64 = 0,
    y: f64 = 0,

    pub fn to(p: Pose, v: [2]f64) [2]f64 {
        return .{ p.a * v[0] - p.b * v[1] + p.x, p.b * v[0] + p.a * v[1] + p.y };
    }
    pub fn from(p: Pose, v: [2]f64) [2]f64 {
        const n = p.a * p.a + p.b * p.b;
        const x = v[0] - p.x;
        const y = v[1] - p.y;
        return .{ (p.a * x + p.b * y) / n, (p.a * y - p.b * x) / n };
    }
    pub fn size(p: Pose) f64 {
        return std.math.hypot(p.a, p.b);
    }
    pub fn turn(p: Pose) f64 {
        return std.math.atan2(p.b, p.a);
    }
};

/// The same thing in two pictures, in pixels from the middle of each.
pub const Match = struct {
    pair: [2]u16,
    at: [2][2]f64,
    /// Whether the solution agrees with it.
    good: bool = true,
};

/// What of the differences is left, in pixels.
pub const Rest = struct {
    /// Of those that agree.
    median: f64 = 0,
    /// Nineteen of twenty are less than this.
    most: f64 = 0,
    good: usize = 0,
    all: usize = 0,
};

/// Gaussian elimination. `a` has `n` rows of `n` numbers, and `b` becomes the answer.
pub fn eliminate(a: []f64, b: []f64) error{Singular}!void {
    const n = b.len;
    for (0..n) |k| {
        var best = k;
        for (k + 1..n) |i| if (@abs(a[i * n + k]) > @abs(a[best * n + k])) {
            best = i;
        };
        if (@abs(a[best * n + k]) < 1e-12) return error.Singular;
        if (best != k) {
            for (k..n) |j| std.mem.swap(f64, &a[k * n + j], &a[best * n + j]);
            std.mem.swap(f64, &b[k], &b[best]);
        }
        for (k + 1..n) |i| {
            const f = a[i * n + k] / a[k * n + k];
            if (f == 0) continue;
            for (k..n) |j| a[i * n + j] -= f * a[k * n + j];
            b[i] -= f * b[k];
        }
    }
    var i = n;
    while (i > 0) {
        i -= 1;
        for (i + 1..n) |j| b[i] -= a[i * n + j] * b[j];
        b[i] /= a[i * n + i];
    }
}

/// Sizes and turns are counted in this many pixels from the middle, so that all unknowns
/// are about as large.
const unit = 1000.0;

/// Finds `poses` from all matches together. Things that moved, such as clouds, are outvoted.
/// The sizes and turns come out as 1 and 0 on average. Every picture has to be connected.
pub fn place(gpa: std.mem.Allocator, matches: []Match, poses: []Pose) !Rest {
    const n = poses.len * 4;
    const a = try gpa.alloc(f64, n * n);
    defer gpa.free(a);
    const b = try gpa.alloc(f64, n);
    defer gpa.free(b);
    const off = try gpa.alloc(f64, matches.len);
    defer gpa.free(off);
    const sorted = try gpa.alloc(f64, matches.len);
    defer gpa.free(sorted);
    if (matches.len == 0) return error.Singular;
    var scale: f64 = std.math.inf(f64);
    for (off, matches) |*o, m| o.* = apart(poses, m);
    for (0..40) |round| {
        // From the spread that there is, so that it starts tolerant and becomes strict.
        @memcpy(sorted, off);
        std.mem.sort(f64, sorted, {}, std.sort.asc(f64));
        const now = @max(0.25, 1.48 * sorted[sorted.len / 2]);
        if (round > 4 and @abs(now - scale) < 1e-4) break;
        scale = now;
        @memset(a, 0);
        @memset(b, 0);
        for (matches, off) |m, o| {
            // Cauchy's: far ones count for next to nothing.
            const w = 1 / (1 + (o / scale) * (o / scale));
            const i = @as(usize, m.pair[0]) * 4;
            const k = @as(usize, m.pair[1]) * 4;
            const u = m.at[0][0] / unit;
            const v = m.at[0][1] / unit;
            const p = m.at[1][0] / unit;
            const q = m.at[1][1] / unit;
            // Its x and y in the whole, from either picture, are the same.
            const rows = [2][8]f64{ .{ 1, 0, u, -v, -1, 0, -p, q }, .{ 0, 1, v, u, 0, -1, -q, -p } };
            const wanted = [2]f64{ m.at[1][0] - m.at[0][0], m.at[1][1] - m.at[0][1] };
            const column = [8]usize{ i, i + 1, i + 2, i + 3, k, k + 1, k + 2, k + 3 };
            for (rows, wanted) |row, want| for (row, column) |x, c| {
                if (x == 0) continue;
                b[c] += w * x * want;
                for (row, column) |z, d| a[c * n + d] += w * x * z;
            };
        }
        // What can't be told from the matches: where the whole is, its size and its turn.
        const hold: f64 = @floatFromInt(matches.len);
        for (0..4) |c| for (0..poses.len) |f| for (0..poses.len) |g| {
            a[(f * 4 + c) * n + g * 4 + c] += hold * 1e-3;
        };
        try eliminate(a, b);
        for (poses, 0..) |*p, f| p.* = .{ .x = b[f * 4], .y = b[f * 4 + 1], .a = 1 + b[f * 4 + 2] / unit, .b = b[f * 4 + 3] / unit };
        for (off, matches) |*o, m| o.* = apart(poses, m);
    }
    return judge(matches, off, sorted, scale);
}

/// Tells which of them agree, by how far they are `off` and how much that is to be expected.
pub fn judge(matches: []Match, off: []const f64, sorted: []f64, scale: f64) !Rest {
    var rest: Rest = .{ .all = matches.len };
    const limit = @max(1.5, 3 * scale);
    for (matches, off) |*m, o| {
        m.good = o <= limit;
        if (!m.good) continue;
        sorted[rest.good] = o;
        rest.good += 1;
    }
    if (rest.good == 0) return error.Singular;
    std.mem.sort(f64, sorted[0..rest.good], {}, std.sort.asc(f64));
    rest.median = sorted[rest.good / 2];
    rest.most = sorted[rest.good * 19 / 20];
    return rest;
}

fn apart(poses: []const Pose, m: Match) f64 {
    const p = poses[m.pair[0]].to(m.at[0]);
    const q = poses[m.pair[1]].to(m.at[1]);
    return std.math.hypot(p[0] - q[0], p[1] - q[1]);
}

/// How many stops lighter the first of two is where both show the same, and how much that
/// counts.
pub const Lighter = struct { pair: [2]u16, stops: f64, weight: f64 };

/// How many stops to add to each so that all agree, 0 on average.
pub fn even(gpa: std.mem.Allocator, pairs: []const Lighter, out: []f64) !void {
    const n = out.len;
    const a = try gpa.alloc(f64, n * n);
    defer gpa.free(a);
    @memset(out, 0);
    for (0..20) |_| {
        const b = try gpa.alloc(f64, n);
        defer gpa.free(b);
        @memset(a, 0);
        @memset(b, 0);
        var total: f64 = 0;
        for (pairs) |p| {
            const i = p.pair[0];
            const k = p.pair[1];
            const off = out[i] - out[k] + p.stops;
            const w = p.weight / (1 + (off / 0.05) * (off / 0.05));
            total += w;
            a[i * n + i] += w;
            a[k * n + k] += w;
            a[i * n + k] -= w;
            a[k * n + i] -= w;
            b[i] -= w * p.stops;
            b[k] += w * p.stops;
        }
        for (a) |*v| v.* += total / @as(f64, @floatFromInt(n * n));
        try eliminate(a, b);
        @memcpy(out, b);
    }
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "poses are found again, in spite of what moved" {
    const gpa = testing.allocator;
    const real = [_]Pose{ .{ .a = 1.001, .b = 0.0005 }, .{ .a = 0.999, .b = -0.0005, .x = 1500, .y = 20 }, .{ .a = 1.002, .x = -40, .y = 1400 }, .{ .a = 0.998, .x = 1480, .y = 1420 } };
    var random: std.Random.DefaultPrng = .init(3);
    const r = random.random();
    var matches: std.ArrayList(Match) = .empty;
    defer matches.deinit(gpa);
    for (0..4) |i| for (i + 1..4) |k| for (0..60) |n| {
        const in_first = [2]f64{ r.float(f64) * 3000 - 1500, r.float(f64) * 2400 - 1200 };
        var in_second = real[k].from(real[i].to(in_first));
        // A fifth are on a cloud.
        if (n % 5 == 0) in_second[0] += 12 + 5 * r.float(f64);
        for (&in_second) |*v| v.* += 0.1 * r.floatNorm(f64);
        try matches.append(gpa, .{ .pair = .{ @intCast(i), @intCast(k) }, .at = .{ in_first, in_second } });
    };
    var poses: [4]Pose = @splat(.{});
    const rest = try place(gpa, matches.items, &poses);
    try testing.expect(rest.median < 0.3);
    try testing.expectEqual(rest.all * 4 / 5, rest.good);
    for (0..4) |i| for ([_][2]f64{ .{ -1500, -1200 }, .{ 1500, 1200 } }) |corner| {
        // Seen from the first, as where the whole is can't be known.
        const want = real[0].from(real[i].to(corner));
        const got = poses[0].from(poses[i].to(corner));
        for (want, got) |x, y| try testing.expectApproxEqAbs(x, y, 0.3);
    };
    for (poses) |p| for (p.from(p.to(.{ 300, -200 })), [2]f64{ 300, -200 }) |x, y| try testing.expectApproxEqAbs(y, x, 1e-9);
}

test "exposures are evened out" {
    const real = [_]f64{ 0.5, -0.3, 0.2, -0.4 };
    var pairs: [6]Lighter = undefined;
    var n: usize = 0;
    for (0..4) |i| for (i + 1..4) |k| {
        pairs[n] = .{ .pair = .{ @intCast(i), @intCast(k) }, .stops = real[k] - real[i], .weight = 1 };
        n += 1;
    };
    var out: [4]f64 = undefined;
    try even(testing.allocator, &pairs, &out);
    for (real, out) |x, y| try testing.expectApproxEqAbs(x, y, 1e-6);
}
