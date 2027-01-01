//! Looking at a picture without one of the tools. Only for the screen: the
//! edit itself, and so saving and exporting, never goes through here.
const std = @import("std");
const Edit = @import("document.zig").Edit;
const settings = @import("settings.zig");
const Section = settings.Section;
const masks = @import("tools/masks/masks.zig");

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
