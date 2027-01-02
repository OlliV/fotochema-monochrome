//! Changing some hues on their own, as with the ColorSlice of DaVinci Resolve.
//!
//! The circle of hues in Oklab has seven places on it, each with a hue,
//! saturation, and density of its own. Between two of them one goes over into the
//! other, so that there are no edges, and all seven set alike are the same as one
//! setting for everything. Greys have no hue and stay as they are.
//! `color.Chroma` applies it, together with what is for all colors.
const std = @import("std");
const masks = @import("../masks/masks.zig");

pub const Slice = struct {
    /// Where the slice has its full effect. At -1 and 1 that is a good part of
    /// the way to the slices on either side.
    center: f32 = 0,
    /// At -1 and 1 the colors become those of the slices on either side.
    hue: f32 = 0,
    /// -1..1: from grey to twice as strong.
    saturation: f32 = 0,
    /// -1..1. More makes strong colors darker, as more dye does.
    density: f32 = 0,

    pub fn isNeutral(s: Slice) bool {
        return std.meta.eql(s, .{});
    }
};

pub const Name = enum {
    red,
    skin,
    yellow,
    green,
    cyan,
    blue,
    magenta,

    /// In Oklab, in degrees. Those of sRGB, and about the middle of skin of any color.
    pub fn hue(n: Name) f32 {
        return middles[@backingInt(n)];
    }

    /// The one further on, or back, around the circle.
    pub fn next(n: Name) Name {
        return @fromBackingInt(@intCast((@as(usize, @backingInt(n)) + 1) % count));
    }
    pub fn previous(n: Name) Name {
        return @fromBackingInt(@intCast((@as(usize, @backingInt(n)) + count - 1) % count));
    }
};
pub const count = std.enums.values(Name).len;
const middles = [count]f32{ 29, 55, 110, 142, 195, 264, 328 };

pub const Slices = struct {
    red: Slice = .{},
    skin: Slice = .{},
    yellow: Slice = .{},
    green: Slice = .{},
    cyan: Slice = .{},
    blue: Slice = .{},
    magenta: Slice = .{},

    pub fn at(s: *Slices, n: Name) *Slice {
        return switch (n) {
            inline else => |one| &@field(s, @tagName(one)),
        };
    }

    fn all(s: Slices) [count]Slice {
        var out: [count]Slice = undefined;
        inline for (&out, comptime std.meta.fieldNames(Slices)) |*o, name| o.* = @field(s, name);
        return out;
    }
};

comptime {
    for (std.meta.fieldNames(Slices), std.meta.fieldNames(Name)) |a, b| std.debug.assert(std.mem.eql(u8, a, b));
}

/// What to do to a color.
pub const Change = struct {
    /// In radians.
    turn: f32 = 0,
    /// Times as strong, less 1.
    saturation: f32 = 0,
    /// By how many stops the strongest colors get darker.
    stops: f32 = 0,
};

/// How far a center moves, as a share of the way to the next. Less than half, or
/// two could meet.
const roaming = 0.4;
/// The most stops darker, and lighter. What is light already has less room.
const darker = 2;
const lighter = 1;

/// The slices as the places on the circle where something is known, for
/// `Finish` and the shader. The first is there again at the end, a turn later.
pub const Ring = struct {
    /// Without it nothing is changed.
    on: bool = false,
    /// In radians, and in order.
    at: [count + 1]f32 = undefined,
    changes: [count + 1]Change = undefined,

    pub fn of(s: Slices) Ring {
        if (std.meta.eql(s, .{})) return .{};
        const all = s.all();
        var out: Ring = .{ .on = true };
        for (out.at[0..count], all, 0..) |*o, one, i| {
            const to = if (one.center < 0) (i + count - 1) % count else (i + 1) % count;
            o.* = std.math.degreesToRadians(middles[i] + one.center * roaming * way(middles[i], middles[to]));
        }
        out.at[count] = out.at[0] + std.math.tau;
        // Two next to each other may be sent towards one another. They meet then
        // rather than pass, or hues in between would be the wrong way round.
        var hues: [count]f32 = undefined;
        for (&hues, all) |*h, one| h.* = one.hue;
        for (0..count) |i| {
            const k = (i + 1) % count;
            const sum = all[i].hue - all[k].hue;
            if (all[i].hue > 0 and all[k].hue < 0 and sum > 1) {
                hues[i] /= sum;
                hues[k] /= sum;
            }
        }
        for (out.changes[0..count], all, hues, 0..) |*o, one, h, i| {
            const before = if (i == 0) out.at[count] - out.at[count - 1] else out.at[i] - out.at[i - 1];
            o.* = .{
                .turn = h * if (h < 0) before else out.at[i + 1] - out.at[i],
                .saturation = one.saturation,
                .stops = one.density * @as(f32, if (one.density > 0) darker else lighter),
            };
        }
        out.changes[count] = out.changes[0];
        return out;
    }

    /// For a hue in radians, from -pi to pi. Must match `color_slice` in the shader.
    pub fn change(r: *const Ring, hue: f32) Change {
        if (!r.on) return .{};
        const h = if (hue < r.at[0]) hue + std.math.tau else hue;
        var i: usize = 0;
        while (i + 2 < r.at.len and h >= r.at[i + 1]) i += 1;
        const t = std.math.clamp((h - r.at[i]) / (r.at[i + 1] - r.at[i]), 0, 1);
        const a = r.changes[i];
        const b = r.changes[i + 1];
        // Hues go evenly, as with anything else some would overtake others.
        const soft = t * t * (3 - 2 * t);
        return .{
            .turn = a.turn + t * (b.turn - a.turn),
            .saturation = a.saturation + soft * (b.saturation - a.saturation),
            .stops = a.stops + soft * (b.stops - a.stops),
        };
    }

    /// How much of the change one slice has a hue in degrees gets, for the side panel.
    pub fn share(s: Slices, n: Name, hue: f32) f32 {
        var only: Slices = .{};
        inline for (comptime std.meta.fieldNames(Slices)) |name| @field(only, name).center = @field(s, name).center;
        only.at(n).saturation = 1;
        return Ring.of(only).change(std.math.degreesToRadians(if (hue > 180) hue - 360 else hue)).saturation;
    }
};

/// The slices of the picture, and those of its masks on top, one after the other as
/// with nodes. Each goes by the hue that the ones before have left. So hues keep
/// their order whatever is set, which just adding up their turns wouldn't see to.
pub const Rings = struct {
    picture: Ring = .{},
    masks: [masks.max]Ring = @splat(.{}),
    /// Whether any mask has some.
    masked: bool = false,

    pub fn of(s: Slices, list: []const masks.Mask) Rings {
        var out: Rings = .{ .picture = .of(s) };
        for (out.masks[0..list.len], list) |*ring, *m| {
            ring.* = .of(m.grade.slices);
            out.masked = out.masked or ring.on;
        }
        return out;
    }

    /// Whether there is anything to do where the masks cover this much.
    pub fn on(r: *const Rings, cover: []const f32) bool {
        if (r.picture.on) return true;
        if (r.masked) for (r.masks[0..cover.len], cover) |*ring, k| if (ring.on and k != 0) return true;
        return false;
    }

    /// For a hue in radians, from -pi to pi. Must match `color_sliced` in the shader.
    pub fn change(r: *const Rings, cover: []const f32, hue: f32) Change {
        var out = r.picture.change(hue);
        if (r.masked) for (r.masks[0..cover.len], cover) |*ring, k| if (ring.on and k != 0) {
            const more = ring.change(around(hue + out.turn));
            out.turn += k * more.turn;
            out.saturation = (1 + out.saturation) * (1 + k * more.saturation) - 1;
            out.stops += k * more.stops;
        };
        return out;
    }
};

/// A hue as from -pi to pi.
fn around(hue: f32) f32 {
    return hue - std.math.tau * @round(hue / std.math.tau);
}

/// How many degrees from one hue to another, the shorter way.
fn way(from: f32, to: f32) f32 {
    const d = @mod(to - from + 180, 360) - 180;
    return @abs(d);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn radians(degrees: f32) f32 {
    return std.math.degreesToRadians(if (degrees > 180) degrees - 360 else degrees);
}

test "a slice has its full effect in its middle, and none in those of the others" {
    for (std.enums.values(Name)) |n| {
        var s: Slices = .{};
        s.at(n).* = .{ .saturation = 0.5, .density = 1 };
        const r: Ring = .of(s);
        for (std.enums.values(Name)) |other| {
            const c = r.change(radians(other.hue()));
            try testing.expectApproxEqAbs(@as(f32, if (n == other) 0.5 else 0), c.saturation, 1e-4);
            try testing.expectApproxEqAbs(@as(f32, if (n == other) darker else 0), c.stops, 1e-4);
        }
        try testing.expectApproxEqAbs(1, Ring.share(s, n, n.hue()), 1e-4);
    }
    try testing.expectEqual(Change{}, Ring.of(.{}).change(1));
}

test "all slices alike change all hues alike" {
    var s: Slices = .{};
    for (std.enums.values(Name)) |n| s.at(n).* = .{ .saturation = 0.3, .density = -0.5, .center = if (n == .green) 0.7 else 0 };
    const r: Ring = .of(s);
    for (0..360) |i| {
        const c = r.change(radians(@floatFromInt(i)));
        try testing.expectApproxEqAbs(0.3, c.saturation, 1e-5);
        try testing.expectApproxEqAbs(-0.5, c.stops, 1e-5);
    }
}

test "a hue at its end is that of the next slice" {
    var s: Slices = .{ .red = .{ .hue = -1 }, .green = .{ .hue = 1 } };
    const r: Ring = .of(s);
    try testing.expectApproxEqAbs(radians(195), radians(142) + r.change(radians(142)).turn - std.math.tau, 1e-4);
    // Back over 0.
    try testing.expectApproxEqAbs(radians(328), radians(29) + r.change(radians(29)).turn, 1e-4);
    s = .{ .yellow = .{ .hue = 1 }, .green = .{ .hue = -1 } };
    const meet: Ring = .of(s);
    try testing.expectApproxEqAbs(110 + meet.changes[2].turn * 180 / std.math.pi, 142 + meet.changes[3].turn * 180 / std.math.pi, 1e-3);
}

test "hues keep their order and have no gaps, whatever is set" {
    var random: std.Random.DefaultPrng = .init(5);
    const r = random.random();
    for (0..400) |round| {
        var s: Slices = .{};
        for (std.enums.values(Name)) |n| {
            const ends = round % 2 == 0;
            s.at(n).* = .{
                .center = if (ends) @floatFromInt(r.intRangeAtMost(i32, -1, 1)) else r.float(f32) * 2 - 1,
                .hue = if (ends) @floatFromInt(r.intRangeAtMost(i32, -1, 1)) else r.float(f32) * 2 - 1,
                .saturation = r.float(f32) * 2 - 1,
            };
        }
        s.red.density = 0.1; // so that there is always something
        const ring: Ring = .of(s);
        for (ring.at[0..count], ring.at[1..]) |a, b| try testing.expect(b - a > 0.03);
        var last: ?f32 = null;
        var before: f32 = 0;
        const steps = 7200;
        for (0..steps + 1) |i| {
            const h = -std.math.pi + std.math.tau * @as(f32, @floatFromInt(i)) / steps;
            const c = ring.change(h);
            if (last) |l| {
                try testing.expect(h + c.turn >= l - 1e-4);
                try testing.expect(h + c.turn - l < 0.05);
                try testing.expect(@abs(c.saturation - before) < 0.06);
            }
            last = h + c.turn;
            before = c.saturation;
        }
    }
}

test "slices of masks come on top, by how much there is of the mask" {
    var list: [3]masks.Mask = @splat(.{});
    list[0].grade.slices = .{ .blue = .{ .hue = 1, .saturation = 0.5, .density = 1 } };
    list[2].grade.slices = .{ .magenta = .{ .saturation = -1 }, .blue = .{ .density = 0.5 } };
    const r: Rings = .of(.{}, &list);
    const blue = radians(Name.blue.hue());
    try testing.expect(!r.on(&.{}) and !r.on(&.{ 0, 1, 0 }) and r.on(&.{ 0.1, 0, 0 }));
    try testing.expectEqual(Change{}, r.change(&.{ 0, 1, 0 }, blue));
    const half = r.change(&.{ 0.5, 0, 0 }, blue);
    try testing.expectApproxEqAbs(0.5 * (radians(328) - blue), half.turn, 1e-4);
    try testing.expectApproxEqAbs(0.25, half.saturation, 1e-4);
    try testing.expectApproxEqAbs(1, half.stops, 1e-4);
    // It has become magenta by the time of the last one.
    const both = r.change(&.{ 1, 0, 1 }, blue);
    try testing.expectApproxEqAbs(-1, both.saturation, 1e-4);
    try testing.expectApproxEqAbs(2, both.stops, 1e-3);
}

test "masks keep the order of hues too" {
    var random: std.Random.DefaultPrng = .init(6);
    const r = random.random();
    for (0..60) |_| {
        var list: [4]masks.Mask = @splat(.{});
        var own: Slices = .{};
        for (std.enums.values(Name)) |n| {
            own.at(n).* = .{ .hue = @floatFromInt(r.intRangeAtMost(i32, -1, 1)), .center = r.float(f32) * 2 - 1 };
            for (&list) |*m| m.grade.slices.at(n).* = .{ .hue = @floatFromInt(r.intRangeAtMost(i32, -1, 1)), .center = r.float(f32) * 2 - 1 };
        }
        var cover: [4]f32 = undefined;
        for (&cover) |*k| k.* = if (r.boolean()) 1 else r.float(f32);
        const rings: Rings = .of(own, &list);
        var last: ?f32 = null;
        for (0..3601) |i| {
            const h = -std.math.pi + std.math.tau * @as(f32, @floatFromInt(i)) / 3600;
            const now = h + rings.change(&cover, h).turn;
            if (last) |l| try testing.expect(now >= l - 1e-4);
            last = now;
        }
    }
}
