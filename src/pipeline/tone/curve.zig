//! The point curve: from tone to tone through points the user sets, and the
//! zones that tones are named by.
const std = @import("std");
const srgb = @import("../../core/color_science/srgb.zig");

pub const max = 16;

/// Points from black to white, 0 to 1 both ways. None is a straight line.
pub const Curve = struct {
    points: [max][2]f32 = @splat(.{ 0, 0 }),
    len: usize = 0,

    const straight = [_][2]f32{ .{ 0, 0 }, .{ 1, 1 } };

    pub fn slice(c: *const Curve) []const [2]f32 {
        return if (c.len == 0) &straight else c.points[0..c.len];
    }

    /// Give a straight line its two ends as points, to move them.
    pub fn start(c: *Curve) void {
        c.points[0..2].* = straight;
        c.len = 2;
    }

    /// Put a point in its place. Returns where, or null if there is no room.
    pub fn insert(c: *Curve, p: [2]f32) ?usize {
        if (c.len == 0) c.start();
        if (c.len == max) return null;
        var i: usize = 0;
        while (i < c.len and c.points[i][0] < p[0]) i += 1;
        std.mem.copyBackwards([2]f32, c.points[i + 1 .. c.len + 1], c.points[i..c.len]);
        c.points[i] = p;
        c.len += 1;
        return i;
    }

    /// The ends can only be moved.
    pub fn remove(c: *Curve, i: usize) void {
        if (i == 0 or i + 1 >= c.len) return;
        std.mem.copyForwards([2]f32, c.points[i .. c.len - 1], c.points[i + 1 .. c.len]);
        c.len -= 1;
        c.points[c.len] = .{ 0, 0 };
        c.tidy();
    }

    /// Move a point without passing its neighbours.
    pub fn move(c: *Curve, i: usize, to: [2]f32) void {
        const gap = 0.01;
        const lo = if (i == 0) 0 else c.points[i - 1][0] + gap;
        const hi = if (i + 1 == c.len) 1 else c.points[i + 1][0] - gap;
        c.points[i] = .{ @min(@max(to[0], lo), @max(lo, hi)), std.math.clamp(to[1], 0, 1) };
        c.tidy();
    }

    /// A straight line is always written the same way.
    fn tidy(c: *Curve) void {
        if (c.len == 2 and std.meta.eql(c.points[0..2].*, straight)) c.* = .{};
    }

    /// Smooth, and never beyond the points on either side (Fritsch and Carlson).
    pub fn eval(c: *const Curve, x: f32) f32 {
        if (c.len == 0) return x;
        const p = c.slice();
        if (x <= p[0][0]) return p[0][1];
        if (x >= p[p.len - 1][0]) return p[p.len - 1][1];
        var i: usize = 0;
        while (x > p[i + 1][0]) i += 1;
        const h = p[i + 1][0] - p[i][0];
        const t = (x - p[i][0]) / h;
        const a = slope(p, i) * h;
        const b = slope(p, i + 1) * h;
        const y0 = p[i][1];
        const y1 = p[i + 1][1];
        const u = 1 - t;
        return y0 * u * u * (1 + 2 * t) + y1 * t * t * (3 - 2 * t) + a * t * u * u - b * t * t * u;
    }

    fn slope(p: []const [2]f32, i: usize) f32 {
        const d = struct {
            fn of(q: []const [2]f32, k: usize) f32 {
                return (q[k + 1][1] - q[k][1]) / @max(1e-4, q[k + 1][0] - q[k][0]);
            }
        }.of;
        if (i == 0) return d(p, 0);
        if (i + 1 == p.len) return d(p, p.len - 2);
        const a = d(p, i - 1);
        const b = d(p, i);
        if (a * b <= 0) return 0;
        // The harmonic mean, weighted by distance.
        const ha = p[i][0] - p[i - 1][0];
        const hb = p[i + 1][0] - p[i][0];
        return 3 * (ha + hb) / ((2 * hb + ha) / a + (hb + 2 * ha) / b);
    }

    /// Whether it makes sense, wherever it came from.
    pub fn usable(c: *const Curve) bool {
        if (c.len == 1 or c.len > max) return false;
        for (c.points[0..c.len], 0..) |p, i| {
            if (!(p[0] >= 0 and p[0] <= 1 and p[1] >= 0 and p[1] <= 1)) return false;
            if (i > 0 and p[0] <= c.points[i - 1][0]) return false;
        }
        return true;
    }

    pub fn jsonStringify(c: *const Curve, writer: anytype) !void {
        try writer.write(c.points[0..c.len]);
    }
    pub fn jsonParse(arena: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Curve {
        const points = try std.json.innerParse([]const [2]f32, arena, source, options);
        if (points.len > max) return error.LengthMismatch;
        var c: Curve = .{ .len = points.len };
        @memcpy(c.points[0..points.len], points);
        return if (c.usable()) c else error.InvalidNumber;
    }
};

/// Curves for red, green and blue, each on its own. Only in color, after the one for all
/// three.
pub const Channels = struct {
    red: Curve = .{},
    green: Curve = .{},
    blue: Curve = .{},

    pub fn of(c: *const Channels) [3]*const Curve {
        return .{ &c.red, &c.green, &c.blue };
    }
};

pub const zones = [_][]const u8{ "0", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X" };

/// Where a finished tone lies between zone 0, black, and zone X, white. Zone V
/// reflects 18% of the light. They are evenly spaced to the eye.
pub fn zone(tone: f32) f32 {
    const v = std.math.clamp(tone, 0, 1);
    const y = srgb.toLight(v);
    return if (y > 0.008856) 11.6 * std.math.cbrt(y) - 1.6 else 90.33 * y;
}

/// The tone in the middle of a zone.
pub fn toneOfZone(z: f32) f32 {
    const l = (z + 1.6) / 11.6;
    const y = if (z > 0.8) l * l * l else z / 90.33;
    return srgb.toTone(y);
}

pub fn zoneName(tone: f32) []const u8 {
    return zones[@intFromFloat(@round(zone(tone)))];
}

test "the curve goes through its points and never turns back" {
    var c: Curve = .{};
    try std.testing.expectEqual(@as(f32, 0.3), c.eval(0.3));
    try std.testing.expectEqual(@as(?usize, 1), c.insert(.{ 0.25, 0.1 }));
    try std.testing.expectEqual(@as(?usize, 2), c.insert(.{ 0.7, 0.85 }));
    try std.testing.expectApproxEqAbs(0.1, c.eval(0.25), 1e-5);
    try std.testing.expectApproxEqAbs(0.85, c.eval(0.7), 1e-5);
    var last: f32 = 0;
    for (0..1001) |i| {
        const y = c.eval(@as(f32, @floatFromInt(i)) / 1000);
        try std.testing.expect(y >= last - 1e-6 and y <= 1);
        last = y;
    }
    c.move(1, .{ 0.9, 0.2 }); // stops at its neighbour
    try std.testing.expect(c.points[1][0] < 0.7);
    c.remove(0);
    try std.testing.expectEqual(@as(usize, 4), c.len);
    c.remove(1);
    c.remove(1);
    try std.testing.expectEqual(Curve{}, c);
    c = .{ .len = 2, .points = @splat(.{ 0, 0 }) };
    try std.testing.expect(!c.usable());
}

test "zones" {
    try std.testing.expectEqualStrings("0", zoneName(0));
    try std.testing.expectEqualStrings("V", zoneName(0.466)); // 18% grey
    try std.testing.expectEqualStrings("X", zoneName(1));
    for (0..11) |i| try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(i)), zone(toneOfZone(@floatFromInt(i))), 0.01);
}
