//! Smart looks: ready-made looks for a part of the picture that is found by itself.
//!
//! For now that part is always the sky (sky.zig). Each look in the list is drawn as one more
//! mask on top of those of the user (`Edit.drawn`), so nothing else in the edit changes, and
//! it can be turned down or taken away on its own.
const std = @import("std");
const fog = @import("masks/fog.zig");
const masks = @import("masks/masks.zig");
const Grade = masks.Grade;

/// What a look is for. The menu has a group for each.
pub const Part = enum {
    sky,

    pub fn title(p: Part) [:0]const u8 {
        return switch (p) {
            .sky => "Sky",
        };
    }
};

/// The names are saved.
pub const Look = enum {
    deeper,
    dramatic,
    warm,

    pub const all = std.enums.values(Look);

    pub fn part(l: Look) Part {
        return switch (l) {
            .deeper, .dramatic, .warm => .sky,
        };
    }

    /// In the menu, under its part.
    pub fn name(l: Look) [:0]const u8 {
        return switch (l) {
            .deeper => "Deeper",
            .dramatic => "Dramatic",
            .warm => "Warm",
        };
    }

    /// On its own.
    pub fn title(l: Look) [:0]const u8 {
        return switch (l) {
            .deeper => "Deeper sky",
            .dramatic => "Dramatic sky",
            .warm => "Warm sky",
        };
    }

    /// At full strength.
    pub fn grade(l: Look, in_color: bool) Grade {
        return switch (l) {
            .deeper => if (in_color) .{ .exposure = -0.8, .chroma = .{ .saturation = 0.1, .boost = 0.3 } } else .{ .exposure = -1.2, .contrast = 0.1 },
            .dramatic => if (in_color) .{ .exposure = -0.9, .clarity = 0.7, .dehaze = 0.35, .chroma = .{ .saturation = -0.15 } } else .{ .exposure = -1, .clarity = 0.7, .dehaze = 0.35, .contrast = 0.15 },
            .warm => .{ .exposure = -0.5, .wheels = .{ .gain = .{ .red = 0.2, .green = 0.02, .blue = -0.25 } } },
        };
    }

    /// There is nothing warm about greys.
    pub fn suits(l: Look, in_color: bool) bool {
        return in_color or l != .warm;
    }
};

pub const Set = std.EnumSet(Look);

pub const usual_amount = 0.6;

/// How many can be drawn at once, each look being there once.
pub const most = masks.max - masks.most;
comptime {
    std.debug.assert(Look.all.len <= most);
}

pub const Item = struct {
    look: Look = .deeper,
    amount: f32 = usual_amount,
};

/// In the order they were added. Unused places hold the default, as in `masks.List`.
pub const List = struct {
    items: [most]Item = @splat(.{}),
    len: usize = 0,

    pub fn slice(l: *const List) []const Item {
        return l.items[0..l.len];
    }
    pub fn find(l: *const List, look: Look) ?usize {
        for (l.slice(), 0..) |s, i| if (s.look == look) return i;
        return null;
    }
    /// Does nothing if it is there.
    pub fn add(l: *List, item: Item) void {
        if (l.find(item.look) != null or l.len == most) return;
        l.items[l.len] = item;
        l.len += 1;
    }
    pub fn remove(l: *List, look: Look) void {
        const i = l.find(look) orelse return;
        std.mem.copyForwards(Item, l.items[i .. l.len - 1], l.items[i + 1 .. l.len]);
        l.len -= 1;
        l.items[l.len] = .{};
    }

    pub fn jsonStringify(l: *const List, writer: anytype) !void {
        try writer.write(l.slice());
    }
    pub fn jsonParse(arena: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !List {
        var l: List = .{};
        for (try std.json.innerParse([]const Item, arena, source, options)) |item| l.add(item);
        return l;
    }
};

pub const Settings = struct {
    looks: List = .{},
    /// Where the sky is, for all of them. Without a map it still has to be found.
    sky: fog.Found = .{},

    pub fn isFound(s: *const Settings) bool {
        return s.sky.map.text.len > 0;
    }

    /// Whether the sky has to be found first to show this.
    pub fn lacksSky(s: *const Settings) bool {
        return s.looks.len > 0 and !s.isFound();
    }

    /// Takes a look away, and with the last one all that was for them.
    pub fn remove(s: *Settings, look: Look) void {
        s.looks.remove(look);
        if (s.looks.len == 0) s.* = .{};
    }

    /// What one of them does to the picture, if anything.
    pub fn mask(s: *const Settings, i: usize, in_color: bool) ?masks.Mask {
        const item = s.looks.items[i];
        if (item.amount <= 0 or !s.isFound() or !item.look.suits(in_color)) return null;
        return .{ .name = .of(item.look.title()), .shape = .{ .found = s.sky }, .grade = times(item.look.grade(in_color), std.math.clamp(item.amount, 0, 1)) };
    }
};

/// Every number in `v`, which is 0 for no change, times `k`.
fn times(v: anytype, k: f32) @TypeOf(v) {
    var out = v;
    switch (@typeInfo(@TypeOf(v))) {
        .float => out *= k,
        .@"struct" => inline for (comptime std.meta.fieldNames(@TypeOf(v))) |name| {
            @field(out, name) = times(@field(v, name), k);
        },
        .optional => std.debug.assert(v == null), // a paper grade can't be halved
        else => comptime unreachable,
    }
    return out;
}

test "a look is as strong as it is set" {
    const t = std.testing;
    var s: Settings = .{};
    try t.expect(!s.lacksSky());
    s.looks.add(.{});
    try t.expect(s.lacksSky());
    try t.expectEqual(null, s.mask(0, true));
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    s.sky.map = try .pack(arena.allocator(), 2, 2, &.{ 1, 1, 0, 0 });
    for (Look.all) |l| for ([_]bool{ true, false }) |in_color| {
        s.looks.items[0] = .{ .look = l, .amount = 1 };
        if (!l.suits(in_color)) {
            try t.expectEqual(null, s.mask(0, in_color));
            continue;
        }
        const whole = s.mask(0, in_color).?.grade;
        try t.expectEqual(l.grade(in_color), whole);
        s.looks.items[0].amount = 0.5;
        const half = s.mask(0, in_color).?.grade;
        try t.expectApproxEqAbs(whole.exposure / 2, half.exposure, 1e-6);
        try t.expectApproxEqAbs(whole.chroma.saturation / 2, half.chroma.saturation, 1e-6);
        try t.expectApproxEqAbs(whole.wheels.gain.blue / 2, half.wheels.gain.blue, 1e-6);
        s.looks.items[0].amount = 0;
        try t.expectEqual(null, s.mask(0, in_color));
    };
}

test "each look is in the list once, and the last one takes the sky with it" {
    const t = std.testing;
    var s: Settings = .{};
    s.sky.box.x1 = 5;
    for (Look.all) |l| s.looks.add(.{ .look = l });
    s.looks.add(.{ .look = .warm, .amount = 1 });
    try t.expectEqual(Look.all.len, s.looks.len);
    try t.expectEqual(usual_amount, s.looks.items[s.looks.find(.warm).?].amount);
    s.remove(.deeper);
    try t.expectEqual(null, s.looks.find(.deeper));
    try t.expectEqual(0, s.looks.find(.dramatic));
    try t.expectEqual(5, s.sky.box.x1);
    s.remove(.dramatic);
    s.remove(.warm);
    try t.expectEqual(Settings{}, s);
}
