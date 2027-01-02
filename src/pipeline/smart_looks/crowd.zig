//! Who a Smart look is for, when there are several people.
//!
//! One map says whose each part of the picture is. Choosing makes the map that is drawn out of
//! it and of what was found for everyone, which is kept to choose again.
const std = @import("std");
const Found = @import("../masks/found.zig").Found;
const Vec = @import("../../core/geometry/geometry.zig").Vec;
const Map = @import("../masks/found.zig").Map;

pub const Person = struct {
    /// Their face or head, in source pixels.
    x: f32 = 0,
    y: f32 = 0,
    /// The look isn't for them.
    off: bool = false,
};

/// What was found, for everyone.
pub const Place = struct { where: Found, crowd: Crowd = .{} };

pub const Crowd = struct {
    /// Nobody if there is no choice. Unused places hold the default, so that they can be compared.
    people: [most]Person = @splat(.{}),
    len: usize = 0,
    /// Whose each place is, as large as what was found: 1 for the first, and 0 for nobody.
    parts: Map = .{},
    /// What was found for everyone, while not all are chosen.
    all: Map = .{},

    /// As many as `Map.pack` can tell apart, and a few less.
    pub const most = 48;

    /// `parts` has the numbers. Null if there are too many people, or only one.
    pub fn of(gpa: std.mem.Allocator, people: []const Person, parts: []const u8, w: usize, h: usize) !Crowd {
        if (people.len < 2 or people.len > most) return .{};
        const numbers = try gpa.alloc(f32, w * h);
        defer gpa.free(numbers);
        for (numbers, parts) |*o, n| o.* = @as(f32, @floatFromInt(n)) / Map.steps;
        var out: Crowd = .{ .len = people.len, .parts = try .pack(gpa, w, h, numbers) };
        @memcpy(out.people[0..people.len], people);
        return out;
    }

    pub fn slice(l: *const Crowd) []const Person {
        return l.people[0..l.len];
    }
    pub fn chosen(l: *const Crowd) usize {
        var n: usize = 0;
        for (l.slice()) |p| n += @intFromBool(!p.off);
        return n;
    }

    fn number(v: u16) usize {
        return (@as(usize, v) * Map.steps + 32767) / 65535;
    }

    /// Who is at a place in the picture.
    pub fn at(l: *const Crowd, where: Found, p: Vec) ?usize {
        const d = l.parts.values();
        if (d.w == 0) return null;
        const u = (p.x - where.box.x0) / where.box.width();
        const v = (p.y - where.box.y0) / where.box.height();
        if (!(u >= 0 and v >= 0 and u <= 1 and v <= 1)) return null;
        const x: usize = @intFromFloat(u * @as(f32, @floatFromInt(d.w - 1)) + 0.5);
        const y: usize = @intFromFloat(v * @as(f32, @floatFromInt(d.h - 1)) + 0.5);
        const n = number(d.data[y * d.w + x]);
        return if (n == 0 or n > l.len) null else n - 1;
    }

    /// Makes `where` be for those that are chosen.
    pub fn apply(l: *Crowd, gpa: std.mem.Allocator, where: *Found) !void {
        const everyone = if (l.all.text.len > 0) l.all else where.map;
        if (l.chosen() == l.len) {
            where.map = everyone;
            l.all = .{};
            return;
        }
        const all = everyone.values();
        const parts = l.parts.values();
        if (all.w != parts.w or all.h != parts.h or all.w == 0) return;
        const w = all.w;
        const out = try gpa.alloc(f32, all.data.len);
        defer gpa.free(out);
        for (out, all.data, 0..) |*o, v, i| {
            o.* = 0;
            if (v == 0) continue;
            // Between somebody who is chosen and somebody who isn't the edge is a little soft.
            // Where nobody is doesn't count, as that edge is in the map already.
            const x = i % w;
            const y = i / w;
            var on: u32 = 0;
            var of_all: u32 = 0;
            for (y -| soft..@min(all.h, y + soft + 1)) |j| for (x -| soft..@min(w, x + soft + 1)) |k| {
                const n = number(parts.data[j * w + k]);
                if (n == 0 or n > l.len) continue;
                of_all += 1;
                on += @intFromBool(!l.people[n - 1].off);
            };
            if (of_all > 0) o.* = @as(f32, @floatFromInt(v)) / 65535 * @as(f32, @floatFromInt(on)) / @as(f32, @floatFromInt(of_all));
        }
        where.map = try .pack(gpa, w, all.h, out);
        l.all = everyone;
    }
    const soft = 2;

    const File = struct {
        people: []const Person = &.{},
        parts: Map = .{},
        all: Map = .{},
    };
    pub fn jsonStringify(l: *const Crowd, writer: anytype) !void {
        try writer.write(File{ .people = l.slice(), .parts = l.parts, .all = l.all });
    }
    pub fn jsonParseFromValue(arena: std.mem.Allocator, v: std.json.Value, options: std.json.ParseOptions) !Crowd {
        const f = try std.json.innerParseFromValue(File, arena, v, options);
        if (f.people.len > most) return error.LengthMismatch;
        var l: Crowd = .{ .len = f.people.len, .parts = f.parts, .all = f.all };
        @memcpy(l.people[0..l.len], f.people);
        return l;
    }
};

// ------------------------------------------------------------------ tests

const testing = std.testing;

/// Two people side by side, 20 by 10.
pub fn testPlace(gpa: std.mem.Allocator) !Place {
    var cover: [200]f32 = undefined;
    var parts: [200]u8 = undefined;
    for (&cover, &parts, 0..) |*v, *n, i| {
        v.* = if (i < 20) 0 else 1;
        n.* = if (i < 20) 0 else if (i % 20 < 10) 1 else 2;
    }
    return .{
        .where = .{ .box = .{ .x0 = 0, .y0 = 0, .x1 = 1900, .y1 = 900 }, .map = try .pack(gpa, 20, 10, &cover) },
        .crowd = try .of(gpa, &.{ .{ .x = 500, .y = 300 }, .{ .x = 1400, .y = 300 } }, &parts, 20, 10),
    };
}

test "a look is for those who are chosen" {
    const gpa = testing.allocator;
    const whole = try testPlace(gpa);
    var p = whole;
    try testing.expectEqual(0, p.crowd.at(p.where, .{ .x = 300, .y = 500 }));
    try testing.expectEqual(1, p.crowd.at(p.where, .{ .x = 1700, .y = 500 }));
    try testing.expectEqual(null, p.crowd.at(p.where, .{ .x = 300, .y = 0 }));
    try testing.expectEqual(null, p.crowd.at(p.where, .{ .x = 300, .y = 2000 }));

    p.crowd.people[1].off = true;
    try p.crowd.apply(gpa, &p.where);
    const s = p.where.sampler();
    try testing.expectEqual(1, s.cover(.{ .x = 300, .y = 500 }));
    try testing.expectEqual(0, s.cover(.{ .x = 1700, .y = 500 }));
    // The edge to where nobody is stays as it was.
    try testing.expectEqual(whole.where.sampler().cover(.{ .x = 300, .y = 50 }), s.cover(.{ .x = 300, .y = 50 }));

    // The other one instead, which needs what was found for everyone.
    p.crowd.people[0].off = true;
    p.crowd.people[1].off = false;
    try p.crowd.apply(gpa, &p.where);
    try testing.expectEqual(0, p.where.sampler().cover(.{ .x = 300, .y = 500 }));
    try testing.expectEqual(1, p.where.sampler().cover(.{ .x = 1700, .y = 500 }));
    p.crowd.people[1].off = true;
    try p.crowd.apply(gpa, &p.where);
    try testing.expectEqual(0, p.where.sampler().cover(.{ .x = 1700, .y = 500 }));

    // And back to everyone, as if nothing had been.
    for (p.crowd.people[0..2]) |*o| o.off = false;
    try p.crowd.apply(gpa, &p.where);
    try testing.expectEqual(whole, p);
}

test "one person is no choice" {
    try testing.expectEqual(Crowd{}, try Crowd.of(testing.allocator, &.{.{}}, &.{ 1, 1, 1, 1 }, 2, 2));
}
