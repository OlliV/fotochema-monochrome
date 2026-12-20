//! Looking at a picture without one of the tools. Only for the screen: the
//! edit itself, and so saving and exporting, never goes through here.
const std = @import("std");
const Edit = @import("document.zig").Edit;
const Section = @import("panels.zig").Section;
const masks = @import("masks.zig");
const heal = @import("heal.zig");

pub const Set = std.EnumSet(Section);
/// Single masks, by their place in the list.
pub const MaskSet = std.bit_set.Integer(masks.max);

/// `edit` as it would be if the tools in `hidden` had not been used. `initial`
/// is the untouched starting point of the same picture.
pub fn without(edit: Edit, initial: *const Edit, hidden: Set) Edit {
    var e = edit;
    if (hidden.contains(.source)) e.source = initial.source;
    if (hidden.contains(.lens)) e.lens.enabled = false;
    if (hidden.contains(.vignette)) e.vignette = .{};
    if (hidden.contains(.masks)) e.masks = .{};
    if (hidden.contains(.heal)) e.heal = heal.none;
    if (hidden.contains(.frame)) {
        // The whole scan, but still the right way up.
        e.geometry.angle = 0;
        e.geometry.crop = e.geometry.full();
    }
    if (hidden.contains(.grade)) e.tone.resetGrade();
    if (hidden.contains(.film)) {
        e.tone.invert = false;
        e.tone.base = initial.tone.base;
    }
    return e;
}

/// Leave out single masks. They keep their place in the list, without a grade.
pub fn withoutMasks(list: *masks.List, hidden: MaskSet) void {
    for (list.items[0..list.len], 0..) |*m, i| if (hidden.isSet(i)) {
        m.grade = .{};
    };
}

/// Which masks are still hidden after the list went from `old` to `new`: they
/// may have moved, and one that was changed is shown again.
pub fn follow(hidden: MaskSet, old: *const masks.List, new: *const masks.List) MaskSet {
    var out: MaskSet = .empty;
    const shorter = @min(old.len, new.len);
    var i: usize = 0;
    while (i < shorter and old.items[i].sameLook(new.items[i])) : (i += 1) out.setValue(i, hidden.isSet(i));
    var tail: usize = 0;
    while (tail < shorter - i and old.items[old.len - 1 - tail].sameLook(new.items[new.len - 1 - tail])) : (tail += 1) {
        out.setValue(new.len - 1 - tail, hidden.isSet(old.len - 1 - tail));
    }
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
    _ = new.append(.{});
    const added = follow(hidden, &old, &new);
    try std.testing.expect(added.isSet(0) and added.isSet(2) and !added.isSet(3));
}

/// Whether the settings of one tool are different.
pub fn differs(s: Section, a: *const Edit, b: *const Edit) bool {
    return switch (s) {
        .source => !std.meta.eql(a.source, b.source),
        .film => a.tone.invert != b.tone.invert or a.tone.base != b.tone.base or a.tone.range != b.tone.range,
        .lens => !std.meta.eql(a.lens, b.lens),
        .frame => !std.meta.eql(a.geometry, b.geometry),
        .grade => blk: {
            var t = a.tone;
            t.invert = b.tone.invert;
            t.base = b.tone.base;
            t.range = b.tone.range;
            break :blk !std.meta.eql(t, b.tone);
        },
        .vignette => !std.meta.eql(a.vignette, b.vignette),
        .heal => !heal.same(a.heal, b.heal),
        .masks => !a.masks.sameLook(&b.masks),
    };
}

test "each tool is left out on its own" {
    const initial: Edit = .{ .geometry = .init(300, 200, 1), .tone = .{ .base = -0.4 } };
    var e = initial;
    e.source.mode = .color;
    e.tone.base = -0.5;
    e.tone.exposure = 1;
    e.lens.enabled = true;
    e.vignette.amount = 0.5;
    _ = e.masks.append(.{ .invert = true });
    e.heal = &.{.{}};
    e.geometry.mirror = true;
    e.geometry.crop = .centered(40, 60);

    try std.testing.expectEqual(e, without(e, &initial, .empty));
    for (std.enums.values(Section)) |hidden| {
        const shown = without(e, &initial, .initOne(hidden));
        for (std.enums.values(Section)) |s| try std.testing.expectEqual(s == hidden, differs(s, &e, &shown));
    }
    const whole = without(e, &initial, .initOne(.frame)).geometry;
    try std.testing.expect(whole.mirror and whole.turns == 1 and !whole.isCropped());
}
