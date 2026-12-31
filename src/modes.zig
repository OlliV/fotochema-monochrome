//! The modes: which tools there are for each kind of picture, what they are
//! called, and what they are able to do.
//!
//! All of it is known when compiling, and nothing here has a default: a new
//! mode, tool, kind of repair, or trait doesn't compile until every mode says
//! what it does with it. Ask for what a mode has rather than for which mode it
//! is, so that a new one only has to be added here.
//!
//! The mode of a picture is only known when it is opened. Code that should be
//! compiled for each mode on its own gets there once, outside its loops:
//!
//!     switch (edit.medium) {
//!         inline else => |m| render(modes.of(m), …), // as a comptime argument
//!     }
const std = @import("std");
const Medium = @import("document.zig").Medium;
const settings = @import("settings.zig");
const Section = settings.Section;
const Repair = @import("tools/heal/heal.zig").Spot.Kind;

pub const Tool = union(enum) {
    /// Not there, and without any effect on the picture. What was set is kept.
    none,
    usual,
    /// There by another name.
    named: []const u8,
};

pub const Mode = struct {
    /// On the button that chooses it.
    title: []const u8,
    /// As in "only suits pictures of film".
    pictures: []const u8,
    tools: std.EnumArray(Section, Tool),
    /// What the brush of Heal can be for. Repairs that were made before are
    /// shown and made in any mode, as later ones may copy from them.
    repairs: std.EnumArray(Repair, bool),

    /// The picture may be a negative.
    polarity: bool,
    /// The light that came through the film had no colour, so that every photosite
    /// measures the same. Not that the picture is: a digital one is made
    /// monochrome from its colours.
    monochrome: bool,
    /// There is a piece of film in the scan: its base and frame can be found, it
    /// has a side with emulsion, and light may have leaked in at its edges.
    film: bool,
    /// The lens may have been shifted, as on a technical camera. One that copies
    /// film is in front of it.
    shifts: bool,
    /// Where a lens usually was focused, as files rarely say.
    focus: enum { nearest, farthest },

    pub fn has(m: *const Mode, s: Section) bool {
        return m.tools.get(s) != .none;
    }

    pub fn name(m: *const Mode, s: Section) []const u8 {
        return switch (m.tools.get(s)) {
            .named => |n| n,
            .none, .usual => s.title(),
        };
    }

    /// The next kind of repair there is, around and around.
    pub fn repairAfter(m: *const Mode, kind: Repair) Repair {
        const all = std.enums.values(Repair);
        const order = [_]Repair{ .film, .drying, .spill, .edge, .patch, .rectangle };
        comptime std.debug.assert(order.len == all.len);
        var i = std.mem.findScalar(Repair, &order, kind).?;
        for (order) |_| {
            i = (i + 1) % order.len;
            if (m.repairs.get(order[i])) break;
        }
        return order[i];
    }

    fn parts(m: *const Mode) settings.Set {
        var set: settings.Set = .empty;
        for (std.enums.values(settings.Part)) |p| if (m.has(p.info().section)) set.insert(p);
        if (!m.polarity) set.remove(.polarity);
        if (!m.shifts) set.remove(.lens_center);
        return set;
    }
};

const all_repairs: std.EnumArray(Repair, bool) = .initFill(true);

const table: std.EnumArray(Medium, Mode) = .init(.{
    .film = .{
        .title = "Film",
        .pictures = "pictures of film",
        .tools = .initFill(.usual),
        .repairs = all_repairs,
        .polarity = true,
        .monochrome = true,
        .film = true,
        .shifts = false,
        .focus = .nearest,
    },
    .digital = .{
        .title = "Digital",
        .pictures = "digital pictures",
        .tools = .init(.{
            .source = .usual,
            .flat = .usual,
            .film = .{ .named = "White point" },
            .lens = .{ .named = "Taking lens" },
            .original = .none,
            .frame = .usual,
            .perspective = .usual,
            .grade = .usual,
            .curve = .usual,
            .toning = .usual,
            .presence = .usual,
            .detail = .usual,
            .vignette = .usual,
            .hdr = .usual,
            .defects = .none,
            .heal = .usual,
            .masks = .usual,
            .info = .usual,
        }),
        // Dust sits on sensors as well.
        .repairs = .init(.{ .film = true, .drying = false, .spill = false, .edge = false, .patch = true, .rectangle = true }),
        .polarity = false,
        .monochrome = false,
        .film = false,
        .shifts = true,
        .focus = .farthest,
    },
});

const parts_of: std.EnumArray(Medium, settings.Set) = blk: {
    @setEvalBranchQuota(100_000);
    var out: std.EnumArray(Medium, settings.Set) = .initUndefined();
    for (std.enums.values(Medium)) |m| out.set(m, table.get(m).parts());
    break :blk out;
};

pub inline fn of(medium: Medium) *const Mode {
    return table.getPtrConst(medium);
}

/// The settings of the tools that are there.
pub fn parts(medium: Medium) settings.Set {
    return parts_of.get(medium);
}

/// On the buttons, in the order of `Medium`.
pub const titles: [std.enums.values(Medium).len][]const u8 = blk: {
    var out: [std.enums.values(Medium).len][]const u8 = undefined;
    for (std.enums.values(Medium), &out) |m, *t| t.* = table.get(m).title;
    break :blk out;
};

test "a mode without a tool has none of its settings, and its repairs go around" {
    const t = std.testing;
    try t.expectEqual(settings.Set.full.differenceWith(.initOne(.lens_center)), parts(.film));
    try t.expect(parts(.digital).contains(.lens_center));
    try t.expect(!parts(.digital).contains(.mottle) and !parts(.digital).contains(.original_profile) and !parts(.digital).contains(.polarity));
    try t.expect(parts(.digital).contains(.levels) and parts(.digital).contains(.heal));
    try t.expectEqual(.patch, of(.digital).repairAfter(.film));
    try t.expectEqual(.film, of(.digital).repairAfter(.rectangle));
    for (std.enums.values(Medium)) |m| {
        // The app falls back on it.
        try t.expect(of(m).repairs.get(.film));
        // No two tools may share a name, as scripts find them by it.
        for (Section.tools, 0..) |s, i| if (of(m).has(s)) for (Section.tools[0..i]) |o| {
            if (of(m).has(o)) try t.expect(!std.mem.eql(u8, of(m).name(s), of(m).name(o)));
        };
    }
}

test "modes can be used to compile code for each on its own" {
    var medium: Medium = .digital;
    _ = &medium;
    const inverts = switch (medium) {
        inline else => |m| comptime of(m).polarity,
    };
    try std.testing.expect(!inverts);
}
