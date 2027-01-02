//! Smart looks: ready-made looks for a part of the picture that is found by itself.
//!
//! The edit has a list of them. Each has settings of its own, among them where its part is:
//! the sky (sky.zig), the people or their faces (people.zig), or eyes and the like
//! (features.zig). When something is drawn each
//! is one more mask on top of those of the user (`Edit.drawn`), so nothing else in the edit
//! changes, and it can be turned down or taken away on its own.
const std = @import("std");
const Found = @import("../masks/found.zig").Found;
const crowd = @import("crowd.zig");
const masks = @import("../masks/masks.zig");
const Grade = masks.Grade;

/// What a look is for. The menu has a group for each.
pub const Part = enum {
    sky,
    portrait,

    pub fn title(p: Part) [:0]const u8 {
        return switch (p) {
            .sky => "Sky",
            .portrait => "Portrait",
        };
    }
};

/// What has to be found in the picture for it.
pub const Target = enum {
    sky,
    people,
    faces,
    skin,
    eyes,
    teeth,
    brows,
    hair,
    beard,

    pub const all = std.enums.values(Target);

    /// A part of faces, which takes a closer look.
    pub fn isFeature(t: Target) bool {
        return switch (t) {
            .sky, .people, .faces => false,
            .skin, .eyes, .teeth, .brows, .hair, .beard => true,
        };
    }

    /// What it is called in a sentence.
    pub fn name(t: Target) [:0]const u8 {
        return switch (t) {
            .sky => "the sky",
            .people => "people",
            .faces => "faces",
            .skin => "facial skin",
            .eyes => "open eyes",
            .teeth => "teeth",
            .brows => "eyebrows",
            .hair => "hair",
            .beard => "beards",
        };
    }
};

/// The names are saved.
pub const Look = enum {
    deeper_sky,
    dramatic_sky,
    warm_sky,
    darker_background,
    brighter_people,
    light_on_faces,
    smooth_skin,
    brighter_eyes,
    whiter_teeth,
    darker_eyebrows,
    defined_hair,
    darker_beard,

    pub const all = std.enums.values(Look);

    pub fn part(l: Look) Part {
        return switch (l) {
            .deeper_sky, .dramatic_sky, .warm_sky => .sky,
            .darker_background, .brighter_people, .light_on_faces, .smooth_skin, .brighter_eyes, .whiter_teeth, .darker_eyebrows, .defined_hair, .darker_beard => .portrait,
        };
    }

    pub fn target(l: Look) Target {
        return switch (l) {
            .deeper_sky, .dramatic_sky, .warm_sky => .sky,
            .darker_background, .brighter_people => .people,
            .light_on_faces => .faces,
            .smooth_skin => .skin,
            .brighter_eyes => .eyes,
            .whiter_teeth => .teeth,
            .darker_eyebrows => .brows,
            .defined_hair => .hair,
            .darker_beard => .beard,
        };
    }

    /// In the menu, under its part.
    pub fn name(l: Look) [:0]const u8 {
        return switch (l) {
            .deeper_sky => "Deeper",
            .dramatic_sky => "Dramatic",
            .warm_sky => "Warm",
            else => l.title(),
        };
    }

    /// On its own.
    pub fn title(l: Look) [:0]const u8 {
        return switch (l) {
            .deeper_sky => "Deeper sky",
            .dramatic_sky => "Dramatic sky",
            .warm_sky => "Warm sky",
            .darker_background => "Darker background",
            .brighter_people => "Brighter people",
            .light_on_faces => "Light on faces",
            .smooth_skin => "Smooth skin",
            .brighter_eyes => "Brighter eyes",
            .whiter_teeth => "Whiter teeth",
            .darker_eyebrows => "Darker eyebrows",
            .defined_hair => "Defined hair",
            .darker_beard => "Darker beard",
        };
    }

    /// There is nothing warm about greys.
    pub fn suits(l: Look, in_color: bool) bool {
        return in_color or l != .warm_sky;
    }

    /// As it is when it is added.
    pub fn fresh(l: Look) Item {
        switch (l) {
            inline else => |k| return @unionInit(Item, @tagName(k), .{}),
        }
    }
};

pub const Set = std.EnumSet(Look);

pub const usual_amount = 0.6;

/// The settings of a look for the sky. All looks have these two.
pub const Plain = struct {
    amount: f32 = usual_amount,
    /// Where its part is. Without a map it still has to be found.
    found: Found = .{},
};

/// Of a look for people or faces.
pub const Portrait = struct {
    amount: f32 = usual_amount,
    /// Those of them that are chosen.
    found: Found = .{},
    who: crowd.Crowd = .{},
};

pub const Background = struct {
    amount: f32 = usual_amount,
    found: Found = .{},
    who: crowd.Crowd = .{},
    /// How much of its color goes. Only in color.
    fade: f32 = usual_fade,

    pub const usual_fade = 0.4;
};

/// A look with its settings. In a file it is an object with the name of the look and, beside
/// it, whatever that look has. So each can have what it needs.
pub const Item = union(Look) {
    deeper_sky: Plain,
    dramatic_sky: Plain,
    warm_sky: Plain,
    darker_background: Background,
    brighter_people: Portrait,
    light_on_faces: Portrait,
    smooth_skin: Portrait,
    brighter_eyes: Portrait,
    whiter_teeth: Portrait,
    darker_eyebrows: Portrait,
    defined_hair: Portrait,
    darker_beard: Portrait,

    pub fn look(item: *const Item) Look {
        return item.*;
    }
    pub fn amount(item: *Item) *f32 {
        return switch (item.*) {
            inline else => |*s| &s.amount,
        };
    }
    pub fn found(item: *const Item) Found {
        return switch (item.*) {
            inline else => |s| s.found,
        };
    }
    pub fn put(item: *Item, where: crowd.Place) void {
        switch (item.*) {
            inline else => |*s| {
                s.found = where.where;
                if (@hasField(@TypeOf(s.*), "who")) s.who = where.crowd;
            },
        }
    }
    /// What was found, whoever is chosen.
    fn place(item: *const Item) crowd.Place {
        var p: crowd.Place = .{ .where = item.found() };
        switch (item.*) {
            inline else => |*s| if (@hasField(@TypeOf(s.*), "who")) {
                p.crowd = s.who;
            },
        }
        if (p.crowd.all.text.len > 0) p.where.map = p.crowd.all;
        p.crowd.all = .{};
        for (&p.crowd.people) |*o| o.off = false;
        return p;
    }
    /// The people to choose from. Null if there are none or only one.
    pub fn who(item: *const Item) ?*const crowd.Crowd {
        switch (item.*) {
            inline else => |*s| return if (@hasField(@TypeOf(s.*), "who") and s.who.len > 0) &s.who else null,
        }
    }
    /// Chooses others.
    pub fn choose(item: *Item, gpa: std.mem.Allocator, those: crowd.Crowd) !void {
        switch (item.*) {
            inline else => |*s| if (@hasField(@TypeOf(s.*), "who")) {
                var new = those;
                try new.apply(gpa, &s.found);
                s.who = new;
            },
        }
    }
    pub fn isFound(item: *const Item) bool {
        return item.found().map.text.len > 0;
    }

    /// At full strength.
    fn grade(item: *const Item, in_color: bool) Grade {
        return switch (item.*) {
            .deeper_sky => if (in_color) .{ .exposure = -0.8, .chroma = .{ .saturation = 0.1, .boost = 0.3 } } else .{ .exposure = -1.2, .contrast = 0.1 },
            .dramatic_sky => if (in_color) .{ .exposure = -0.9, .clarity = 0.7, .dehaze = 0.35, .chroma = .{ .saturation = -0.15 } } else .{ .exposure = -1, .clarity = 0.7, .dehaze = 0.35, .contrast = 0.15 },
            .warm_sky => .{ .exposure = -0.5, .wheels = .{ .gain = .{ .red = 0.2, .green = 0.02, .blue = -0.25 } } },
            .darker_background => |s| if (in_color) .{ .exposure = -1.3, .chroma = .{ .saturation = -s.fade } } else .{ .exposure = -1.3 },
            .brighter_people => .{ .exposure = 0.8 },
            .light_on_faces => .{ .exposure = 0.9 },
            // Blotches and lines are as large as what clarity changes. Pores are smaller, and stay.
            .smooth_skin => .{ .texture = -1, .clarity = -1 },
            .brighter_eyes => .{ .exposure = 0.7, .texture = 0.4 },
            .whiter_teeth => if (in_color) .{ .exposure = 0.5, .chroma = .{ .saturation = -0.7 } } else .{ .exposure = 0.6 },
            .darker_eyebrows => .{ .exposure = -0.8 },
            // Strands and their shine.
            .defined_hair => if (in_color) .{ .texture = 0.9, .clarity = 0.5, .chroma = .{ .saturation = 0.15 } } else .{ .texture = 0.9, .clarity = 0.5 },
            .darker_beard => .{ .exposure = -0.9, .texture = 0.4 },
        };
    }

    /// What it does to the picture, if anything.
    pub fn mask(item: *const Item, in_color: bool) ?masks.Mask {
        const strength = switch (item.*) {
            inline else => |s| s.amount,
        };
        if (!(strength > 0) or !item.isFound() or !item.look().suits(in_color)) return null;
        return .{
            .name = .of(item.look().title()),
            .shape = .{ .found = item.found() },
            .invert = item.* == .darker_background,
            .grade = times(item.grade(in_color), @min(strength, 1)),
        };
    }

    pub fn jsonStringify(item: *const Item, writer: anytype) !void {
        try writer.beginObject();
        try writer.objectField("look");
        try writer.write(@tagName(item.*));
        switch (item.*) {
            inline else => |*s| inline for (comptime std.meta.fieldNames(@TypeOf(s.*))) |name| {
                if (if (comptime std.mem.eql(u8, name, "who")) s.who.len > 0 else !std.mem.eql(u8, name, "found") or item.isFound()) {
                    try writer.objectField(name);
                    try writer.write(@field(s, name));
                }
            },
        }
        try writer.endObject();
    }

    /// Null for a look that only a newer version of the app knows.
    fn parse(arena: std.mem.Allocator, v: std.json.Value, options: std.json.ParseOptions) !?Item {
        if (v != .object) return error.UnexpectedToken;
        const name = v.object.get("look") orelse return error.MissingField;
        if (name != .string) return error.UnexpectedToken;
        // What is missing is as usual, and what is unknown is left out.
        var o = options;
        o.ignore_unknown_fields = true;
        switch (std.meta.stringToEnum(Look, name.string) orelse return null) {
            inline else => |k| return @unionInit(Item, @tagName(k), try std.json.innerParseFromValue(@FieldType(Item, @tagName(k)), arena, v, o)),
        }
    }
};

/// In the order they were added. Unused places hold the default, as in `masks.List`.
pub const List = struct {
    items: [most]Item = @splat(.{ .deeper_sky = .{} }),
    len: usize = 0,

    /// Each look is there at most once.
    const most = Look.all.len;
    comptime {
        std.debug.assert(masks.max - masks.most == most);
    }

    pub fn slice(l: *const List) []const Item {
        return l.items[0..l.len];
    }
    pub fn find(l: *const List, look: Look) ?usize {
        for (l.slice(), 0..) |*s, i| if (s.look() == look) return i;
        return null;
    }
    /// Does nothing if it is there.
    pub fn add(l: *List, item: Item) void {
        if (l.find(item.look()) != null) return;
        l.items[l.len] = item;
        l.len += 1;
    }
    pub fn remove(l: *List, look: Look) void {
        const i = l.find(look) orelse return;
        std.mem.copyForwards(Item, l.items[i .. l.len - 1], l.items[i + 1 .. l.len]);
        l.len -= 1;
        l.items[l.len] = .{ .deeper_sky = .{} };
    }

    /// Where something is, if one of the looks knows.
    pub fn place(l: *const List, target: Target) ?crowd.Place {
        for (l.slice()) |*s| if (s.look().target() == target and s.isFound()) return s.place();
        return null;
    }
    /// Whether one of the looks still has to be told where something is.
    pub fn lacks(l: *const List, target: Target) bool {
        for (l.slice()) |*s| if (s.look().target() == target and !s.isFound()) return true;
        return false;
    }
    /// Tells those that lack it.
    pub fn tell(l: *List, target: Target, where: crowd.Place) void {
        for (l.items[0..l.len]) |*s| if (s.look().target() == target and !s.isFound()) s.put(where);
    }
    /// For another picture, where everything is elsewhere.
    pub fn unfound(l: *const List) List {
        var out = l.*;
        for (out.items[0..out.len]) |*s| s.put(.{ .where = .{} });
        return out;
    }

    pub fn jsonStringify(l: *const List, writer: anytype) !void {
        try writer.write(l.slice());
    }
    pub fn jsonParse(arena: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !List {
        return jsonParseFromValue(arena, try std.json.innerParse(std.json.Value, arena, source, options), options);
    }
    pub fn jsonParseFromValue(arena: std.mem.Allocator, v: std.json.Value, options: std.json.ParseOptions) !List {
        var l: List = .{};
        switch (v) {
            .array => |a| for (a.items) |item| if (try Item.parse(arena, item, options)) |i| l.add(i),
            // For a day it was an object, for the sky only.
            .object => {
                const First = struct {
                    looks: []const struct { look: enum { deeper, dramatic, warm } = .deeper, amount: f32 = usual_amount } = &.{},
                    sky: Found = .{},
                };
                const first = try std.json.innerParseFromValue(First, arena, v, options);
                for (first.looks) |s| {
                    var item = switch (s.look) {
                        .deeper => Look.deeper_sky,
                        .dramatic => Look.dramatic_sky,
                        .warm => Look.warm_sky,
                    }.fresh();
                    item.amount().* = s.amount;
                    item.put(.{ .where = first.sky });
                    l.add(item);
                }
            },
            else => return error.UnexpectedToken,
        }
        return l;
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

// ------------------------------------------------------------------ tests

const testing = std.testing;

fn testPlace(arena: std.mem.Allocator, model: []const u8) !Found {
    return .{ .box = .{ .x0 = 1, .y0 = 2, .x1 = 30, .y1 = 20 }, .map = try .pack(arena, 2, 2, &.{ 1, 1, 0, 0 }), .model = @import("../../platform/models.zig").Name.from(model).? };
}

test "a look is as strong as it is set" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (Look.all) |l| for ([_]bool{ true, false }) |in_color| {
        var s = l.fresh();
        try testing.expectEqual(null, s.mask(in_color));
        s.put(.{ .where = try testPlace(arena.allocator(), "a") });
        s.amount().* = 1;
        if (!l.suits(in_color)) {
            try testing.expectEqual(null, s.mask(in_color));
            continue;
        }
        const whole = s.mask(in_color).?;
        try testing.expectEqual(s.grade(in_color), whole.grade);
        // Around the people, not them.
        try testing.expectEqual(l == .darker_background, whole.invert);
        s.amount().* = 0.5;
        const half = s.mask(in_color).?.grade;
        try testing.expectApproxEqAbs(whole.grade.exposure / 2, half.exposure, 1e-6);
        try testing.expectApproxEqAbs(whole.grade.chroma.saturation / 2, half.chroma.saturation, 1e-6);
        try testing.expectApproxEqAbs(whole.grade.wheels.gain.blue / 2, half.wheels.gain.blue, 1e-6);
        s.amount().* = 0;
        try testing.expectEqual(null, s.mask(in_color));
    };
}

test "each look is in the list once, and is told where its part is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var l: List = .{};
    for (Target.all) |t| try testing.expect(!l.lacks(t));
    for (Look.all) |k| l.add(k.fresh());
    l.add(.{ .warm_sky = .{ .amount = 1 } });
    try testing.expectEqual(Look.all.len, l.len);
    try testing.expectEqual(usual_amount, l.items[l.find(.warm_sky).?].amount().*);
    for (Target.all) |t| try testing.expect(l.lacks(t));
    const people = try testPlace(arena.allocator(), "people");
    l.tell(.people, .{ .where = people });
    try testing.expect(!l.lacks(.people) and l.lacks(.sky) and l.lacks(.faces));
    try testing.expectEqual(people, l.items[l.find(.darker_background).?].found());
    try testing.expectEqual(people, l.place(.people).?.where);
    // One that knows already stays as it is.
    l.tell(.people, .{ .where = .{} });
    try testing.expectEqual(people, l.place(.people).?.where);
    try testing.expect(l.unfound().lacks(.people));
    for (Look.all) |k| l.remove(k);
    try testing.expectEqual(List{}, l);
}

test "every look keeps settings of its own in a file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var l: List = .{};
    l.add(.{ .darker_background = .{ .amount = 0.25, .fade = 0.5, .found = try testPlace(arena, "people") } });
    l.add(.{ .warm_sky = .{ .found = try testPlace(arena, "sky") } });
    l.add(.{ .light_on_faces = .{} });
    const text = try std.json.Stringify.valueAlloc(arena, l, .{});
    try testing.expect(std.mem.startsWith(u8, text, "[{\"look\":\"darker_background\",\"amount\":"));
    try testing.expectEqual(1, std.mem.count(u8, text, "fade"));
    // Without a place there is nothing about it.
    try testing.expectEqual(2, std.mem.count(u8, text, "found"));
    try testing.expectEqual(l, try std.json.parseFromSliceLeaky(List, arena, text, .{}));

    // What only a newer app knows is left out, and what is missing is as usual.
    const other = try std.json.parseFromSliceLeaky(List, arena,
        \\[{"look": "moonlight", "phase": [1, {"a": 2}]}, {"look": "darker_background", "glow": 3, "amount": 0.5}]
    , .{});
    try testing.expectEqual(1, other.len);
    try testing.expectEqual(Item{ .darker_background = .{ .amount = 0.5 } }, other.items[0]);
    try testing.expectError(error.MissingField, std.json.parseFromSliceLeaky(List, arena, "[{\"amount\": 1}]", .{}));
}

test "looks choose people on their own, and a file keeps whom" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const two = try crowd.testPlace(arena);
    var l: List = .{};
    l.add(.{ .brighter_people = .{} });
    l.tell(.people, two);
    var those = l.items[0].who().?.*;
    those.people[0].off = true;
    try l.items[0].choose(arena, those);
    // The next one starts with everyone.
    try testing.expectEqual(two, l.place(.people).?);
    l.add(.{ .darker_background = .{} });
    l.tell(.people, l.place(.people).?);
    try testing.expectEqual(1, l.items[0].who().?.chosen());
    try testing.expectEqual(2, l.items[1].who().?.chosen());

    const text = try std.json.Stringify.valueAlloc(arena, l, .{});
    const back = try std.json.parseFromSliceLeaky(List, arena, text, .{});
    try testing.expectEqual(l, back);
    for (l.unfound().slice()) |*s| try testing.expectEqual(null, s.who());
}

test "looks are read from before each had its own settings" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const sky = try testPlace(arena, "skyseg-1");
    const text = try std.fmt.allocPrint(arena, "{{\"looks\": [{{\"look\": \"dramatic\", \"amount\": 0.5}}, {{\"look\": \"warm\"}}], \"sky\": {s}}}", .{try std.json.Stringify.valueAlloc(arena, sky, .{})});
    const l = try std.json.parseFromSliceLeaky(List, arena, text, .{});
    try testing.expectEqual(2, l.len);
    try testing.expectEqual(Item{ .dramatic_sky = .{ .amount = 0.5, .found = sky } }, l.items[0]);
    try testing.expectEqual(Item{ .warm_sky = .{ .found = sky } }, l.items[1]);
}
