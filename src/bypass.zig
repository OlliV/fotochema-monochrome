//! Looking at a picture without one of the tools. Only for the screen: the
//! edit itself, and so saving and exporting, never goes through here.
const std = @import("std");
const Edit = @import("document.zig").Edit;
const Section = @import("panels.zig").Section;

pub const Set = std.EnumSet(Section);

/// `edit` as it would be if the tools in `hidden` had not been used. `initial`
/// is the untouched starting point of the same picture.
pub fn without(edit: Edit, initial: *const Edit, hidden: Set) Edit {
    var e = edit;
    if (hidden.contains(.source)) e.source = initial.source;
    if (hidden.contains(.lens)) e.lens.enabled = false;
    if (hidden.contains(.vignette)) e.vignette = .{};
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
