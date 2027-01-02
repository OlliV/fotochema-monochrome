//! Looking at a picture without one of the tools. Only for the screen: the
//! edit itself, and so saving and exporting, never goes through here.
const std = @import("std");
const Edit = @import("edits/edit.zig").Edit;
const settings = @import("settings.zig");
const Section = settings.Section;
const masks = @import("../pipeline/masks/masks.zig");
const looks = @import("../pipeline/smart_looks/looks.zig");

pub const Set = std.EnumSet(Section);
/// Single masks, by their place in the list.
pub const MaskSet = std.bit_set.Integer(masks.max);

/// `edit` as it would be if the tools in `hidden` had not been used. `initial`
/// is the untouched starting point of the same picture.
pub fn without(edit: Edit, initial: *const Edit, hidden: Set) Edit {
    var e = edit;
    for (std.enums.values(Section)) |s| if (hidden.contains(s)) settings.leaveOut(&e, initial, s);
    return e;
}

/// The masks that each of their tools is hidden in.
pub const ToolSets = std.EnumArray(masks.Tool, MaskSet);

pub fn withoutTools(list: *masks.List, hidden: *const ToolSets) void {
    for (std.enums.values(masks.Tool)) |t| for (list.items[0..list.len], 0..) |*m, i| if (hidden.get(t).isSet(i)) t.reset(&m.grade);
}

/// As `follow`, but a mask that was changed only shows the tool it was changed with.
pub fn followTools(hidden: *const ToolSets, old: *const masks.List, new: *const masks.List) ToolSets {
    var out: ToolSets = .initFill(.empty);
    for (origins(old, new)[0..new.len], 0..) |from, i| {
        const k = from orelse if (old.len == new.len) i else continue;
        for (std.enums.values(masks.Tool)) |t| {
            if (hidden.get(t).isSet(k) and !t.differs(&old.items[k].grade, &new.items[i].grade)) out.getPtr(t).set(i);
        }
    }
    return out;
}

/// Leave out single masks. They keep their place in the list, without a grade.
pub fn withoutMasks(list: *masks.List, hidden: MaskSet) void {
    for (list.items[0..list.len], 0..) |*m, i| if (hidden.isSet(i)) {
        m.grade = .{};
    };
}

/// Where each mask of `new` was in `old`: they may have moved. Null for new
/// ones and those that look different.
pub fn origins(old: *const masks.List, new: *const masks.List) [masks.max]?usize {
    var out: [masks.max]?usize = @splat(null);
    var taken: MaskSet = .empty;
    // Those that stayed where they were, from either end, come first, as
    // there may be several alike.
    const shorter = @min(old.len, new.len);
    var i: usize = 0;
    while (i < shorter and old.items[i].sameLook(new.items[i])) : (i += 1) {
        out[i] = i;
        taken.set(i);
    }
    var tail: usize = 1;
    while (tail <= shorter - i and old.items[old.len - tail].sameLook(new.items[new.len - tail])) : (tail += 1) {
        out[new.len - tail] = old.len - tail;
        taken.set(old.len - tail);
    }
    for (new.slice(), out[0..new.len]) |*m, *o| if (o.* == null) for (old.slice(), 0..) |*was, k| {
        if (taken.isSet(k) or !was.sameLook(m.*)) continue;
        o.* = k;
        taken.set(k);
        break;
    };
    return out;
}

/// Which masks are still hidden after the list went from `old` to `new`. One
/// that was changed is shown again.
pub fn follow(hidden: MaskSet, old: *const masks.List, new: *const masks.List) MaskSet {
    var out: MaskSet = .empty;
    for (origins(old, new), 0..) |from, i| if (from) |k| out.setValue(i, hidden.isSet(k));
    return out;
}

/// The same for Smart looks. That what one is for has been found is no change to it.
pub fn followLooks(hidden: looks.Set, old: *const looks.List, new: *const looks.List) looks.Set {
    var out = hidden;
    for (looks.Look.all) |l| if (hidden.contains(l)) {
        const was = &old.items[old.find(l) orelse continue];
        const now = if (new.find(l)) |i| &new.items[i] else null;
        if (now == null or was.isFound() and !std.meta.eql(was.*, now.?.*)) out.remove(l);
    };
    return out;
}

test "a hidden look comes back when it is changed" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var old: looks.List = .{};
    old.add(.{ .dramatic_sky = .{} });
    old.add(.{ .smooth_skin = .{} });
    const hidden: looks.Set = .initMany(&.{ .dramatic_sky, .smooth_skin });
    // Found while it was hidden.
    var found = old;
    found.tell(.sky, .{ .where = .{ .box = .{ .x0 = 0, .y0 = 0, .x1 = 9, .y1 = 9 }, .map = try .pack(arena_state.allocator(), 2, 2, &.{ 1, 1, 0, 0 }) } });
    try std.testing.expect(found.items[0].isFound());
    try std.testing.expectEqual(hidden, followLooks(hidden, &old, &found));

    var new = found;
    new.items[0].amount().* = 0.8;
    try std.testing.expectEqual(looks.Set.initOne(.smooth_skin), followLooks(hidden, &found, &new));
    // Another one doesn't matter, nor its place in the list.
    new = found;
    new.add(.{ .warm_sky = .{} });
    new.remove(.smooth_skin);
    try std.testing.expectEqual(looks.Set.initOne(.dramatic_sky), followLooks(hidden, &found, &new));
}

test "hidden masks are followed through the list" {
    var old: masks.List = .{};
    for ([_]f32{ 1, 2, 3 }) |x| _ = old.append(.{ .grade = .{ .exposure = x } });
    var hidden: MaskSet = .empty;
    hidden.set(0);
    hidden.set(2);

    var shown = old;
    withoutMasks(&shown, hidden);
    try std.testing.expect(shown.items[0].grade.isNeutral() and !shown.items[1].grade.isNeutral() and shown.len == 3);

    var new = old;
    new.remove(1);
    const after = follow(hidden, &old, &new);
    try std.testing.expect(after.isSet(0) and after.isSet(1) and after.count() == 2);
    // And back, as undo does.
    const back = follow(after, &new, &old);
    try std.testing.expect(back.isSet(0) and !back.isSet(1) and back.isSet(2));

    new = old;
    new.items[2].grade.exposure = 1.5;
    const changed = follow(hidden, &old, &new);
    try std.testing.expect(changed.isSet(0) and !changed.isSet(2));
    new = old;
    new.items[2].name = .of("Sky");
    try std.testing.expect(follow(hidden, &old, &new).isSet(2));
    new = old;
    _ = new.move(2, 0);
    const moved = follow(hidden, &old, &new);
    try std.testing.expect(moved.isSet(0) and moved.isSet(1) and !moved.isSet(2));
    new = old;
    _ = new.append(.{});
    const added = follow(hidden, &old, &new);
    try std.testing.expect(added.isSet(0) and added.isSet(2) and !added.isSet(3));
}

test "a hidden tool of a mask comes back when it is used" {
    var old: masks.List = .{};
    for ([_]f32{ 1, 2 }) |x| _ = old.append(.{ .grade = .{ .exposure = x, .clarity = 0.5 } });
    var hidden: ToolSets = .initFill(.empty);
    hidden.getPtr(.presence).set(1);

    var shown = old;
    withoutTools(&shown, &hidden);
    try std.testing.expectEqual(@as(f32, 0), shown.items[1].grade.clarity);
    try std.testing.expectEqual(@as(f32, 2), shown.items[1].grade.exposure);
    try std.testing.expectEqual(@as(f32, 0.5), shown.items[0].grade.clarity);

    var new = old;
    new.items[1].grade.exposure = 3;
    try std.testing.expect(followTools(&hidden, &old, &new).get(.presence).isSet(1));
    new.items[1].grade.clarity = 0.6;
    try std.testing.expect(!followTools(&hidden, &old, &new).get(.presence).isSet(1));
    new = old;
    new.remove(0);
    try std.testing.expect(followTools(&hidden, &old, &new).get(.presence).isSet(0));
}

test "each tool is left out on its own" {
    const initial: Edit = .{ .geometry = .init(300, 200, 1), .tone = .{ .base = -0.4 } };
    var e = initial;
    e.source.mode = .color;
    e.tone.base = -0.5;
    e.tone.exposure = 1;
    e.flat.enabled = true;
    e.lens.enabled = true;
    e.lens.manual.amount = 0.3;
    e.original.enabled = true;
    _ = e.tone.curve.insert(.{ 0.4, 0.5 });
    e.toning.highlights.amount = 0.5;
    e.presence.clarity = 0.5;
    e.detail.sharpen = 0.5;
    e.vignette.edges = 0.5;
    e.hdr.enabled = true;
    e.mottle.amount = 0.5;
    e.smart.add(.{ .warm_sky = .{} });
    _ = e.masks.append(.{ .invert = true });
    e.heal = &.{.{}};
    e.geometry.mirror = true;
    e.info.iso = 400;
    e.geometry.perspective.vertical = 4;
    e.geometry.crop = .centered(40, 60);

    try std.testing.expectEqual(e, without(e, &initial, .empty));
    for (std.enums.values(Section)) |hidden| {
        const shown = without(e, &initial, .initOne(hidden));
        for (std.enums.values(Section)) |s| try std.testing.expectEqual(s == hidden and s.suits(e.medium), settings.differs(s, &e, &shown));
    }
    const whole = without(e, &initial, .initOne(.frame)).geometry;
    try std.testing.expect(whole.mirror and whole.turns == 1 and !whole.isCropped());
}
