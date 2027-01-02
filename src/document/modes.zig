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
const Medium = @import("edits/edit.zig").Medium;
const settings = @import("settings.zig");
const Section = settings.Section;
const Repair = @import("../pipeline/repair/heal.zig").Spot.Kind;

pub const Tool = union(enum) {
    /// Not there, and without any effect on the picture. What was set is kept.
    none,
    usual,
    /// There by another name.
    named: []const u8,
};

pub const Mode = struct {
    /// How many colors the picture has from the RAW to the end: 1, or 3 for red,
    /// green and blue. Those of 3 have a pipeline of their own, in `color.zig`.
    channels: enum(u2) { one = 1, three = 3 },
    /// As in "only suits pictures of film".
    pictures: []const u8,
    tools: std.EnumArray(Section, Tool),
    /// What the brush of Heal can be for. Repairs that were made before are
    /// shown and made in any mode, as later ones may copy from them.
    repairs: std.EnumArray(Repair, bool),

    /// The picture may be a negative.
    polarity: bool,
    /// The light that came through the film had no color, so that every photosite
    /// measures the same. Not that the picture is: a digital one is made
    /// monochrome from its colors.
    monochrome: bool,
    /// How the color of the light is set: by the strengths of red and blue, by
    /// kelvin and tint, or by the filters of an enlarger.
    light: enum { strengths, kelvin, filters },
    /// There is a piece of film in the scan: its base and frame can be found, it
    /// has a side with emulsion, and light may have leaked in at its edges.
    film: bool,
    /// What black and white go by: one pair for the picture, set by hand or picked in it,
    /// or a pair for each channel, which are measured with their balance, and can be picked
    /// or moved together by hand.
    levels: enum { one, each },
    /// Prints as on variable-contrast paper. Color paper has no grades.
    grades: bool,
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
        const order = [_]Repair{ .film, .drying, .spill, .edge, .patch, .rectangle, .moire };
        comptime std.debug.assert(order.len == all.len);
        var i = std.mem.findScalar(Repair, &order, kind).?;
        for (order) |_| {
            i = (i + 1) % order.len;
            if (m.repairs.get(order[i])) break;
        }
        return order[i];
    }

    /// Whether a negative has one film base and one range, which can be compared
    /// with those of others. Color negatives have one for each channel, see `roll/colors.zig`.
    pub fn comparesFilm(m: *const Mode) bool {
        return m.film and m.levels == .one;
    }

    fn parts(m: *const Mode) settings.Set {
        var set: settings.Set = .empty;
        for (std.enums.values(settings.Part)) |p| if (m.has(p.info().section)) set.insert(p);
        if (!m.polarity) set.remove(.polarity);
        if (!m.shifts) set.remove(.lens_center);
        if (!m.grades) set.remove(.printing);
        // Nothing is mixed.
        if (m.channels == .three) set.remove(.method) else set = set.differenceWith(.initMany(&.{ .wheels, .channel_curves, .chroma, .roll_off }));
        // Film has colors of its own, which the matrices of cameras are not made for.
        if (m.light != .kelvin) set.remove(.process);
        // The light behind the film is what it is.
        set.remove(if (m.light == .filters) .white_balance else .filters);
        return set;
    }
};

/// False color is something the photosites of a color sensor make of the picture itself.
const film_repairs: std.EnumArray(Repair, bool) = .init(.{ .film = true, .drying = true, .spill = true, .edge = true, .patch = true, .rectangle = true, .moire = false });

const table: std.EnumArray(Medium, Mode) = .init(.{
    .film = .{
        .channels = .one,
        .pictures = "monochrome pictures of film",
        .tools = blk: {
            var all: std.EnumArray(Section, Tool) = .initFill(.usual);
            all.set(.film_look, .none);
            all.set(.slices, .none);
            all.set(.noise, .none);
            break :blk all;
        },
        .repairs = film_repairs,
        .polarity = true,
        .monochrome = true,
        .light = .strengths,
        .film = true,
        .levels = .one,
        .grades = true,
        .shifts = false,
        .focus = .nearest,
    },
    .digital = .{
        .channels = .one,
        .pictures = "monochrome digital pictures",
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
            .film_look = .none,
            .slices = .none,
            .toning = .usual,
            .noise = .none,
            .presence = .usual,
            .detail = .usual,
            .vignette = .usual,
            .hdr = .usual,
            .defects = .none,
            .heal = .usual,
            .smart = .usual,
            .masks = .usual,
            .info = .usual,
        }),
        // Dust sits on sensors as well.
        .repairs = .init(.{ .film = true, .drying = false, .spill = false, .edge = false, .patch = true, .rectangle = true, .moire = false }),
        .polarity = false,
        .monochrome = false,
        .light = .strengths,
        .film = false,
        .levels = .one,
        .grades = true,
        .shifts = true,
        .focus = .farthest,
    },
    .color_film = .{
        .channels = .three,
        .pictures = "pictures of color film",
        .tools = colorTools("Color head", .usual, .{ .named = "Scanning lens" }, .usual, .usual, .none),
        .repairs = color_repairs,
        .polarity = true,
        .monochrome = false,
        .light = .filters,
        .film = true,
        .levels = .each,
        .grades = false,
        .shifts = false,
        .focus = .nearest,
    },
    .color_digital = .{
        .channels = .three,
        .pictures = "digital pictures in color",
        .tools = colorTools("White balance", .{ .named = "White point" }, .{ .named = "Taking lens" }, .none, .usual, .usual),
        .repairs = .init(.{ .film = true, .drying = false, .spill = false, .edge = false, .patch = true, .rectangle = true, .moire = true }),
        .polarity = false,
        .monochrome = false,
        .light = .kelvin,
        .film = false,
        .levels = .one,
        .grades = false,
        .shifts = true,
        .focus = .farthest,
    },
});

/// Until they exist for color, most tools are left out.
fn colorTools(source: []const u8, film: Tool, lens: Tool, original: Tool, hdr: Tool, noise: Tool) std.EnumArray(Section, Tool) {
    return .init(.{
        .source = .{ .named = source },
        .flat = .usual,
        .film = film,
        .lens = lens,
        .original = original,
        .frame = .usual,
        .perspective = .usual,
        .grade = .usual,
        .curve = .usual,
        .film_look = .usual,
        .slices = .usual,
        .toning = .none,
        .noise = noise,
        .presence = .usual,
        .detail = .usual,
        .vignette = .usual,
        .hdr = hdr,
        .defects = .none,
        .heal = .usual,
        .smart = .usual,
        .masks = .usual,
        .info = .usual,
    });
}

/// Film in color has drying marks and spills as well, but they can't be repaired there yet.
const color_repairs: std.EnumArray(Repair, bool) = .init(.{ .film = true, .drying = false, .spill = false, .edge = false, .patch = true, .rectangle = true, .moire = false });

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

/// The one for film or not, in color or not.
pub fn find(film: bool, in_color: bool) Medium {
    for (std.enums.values(Medium)) |m| if (of(m).film == film and (of(m).channels == .three) == in_color) return m;
    unreachable;
}

/// Whether a picture can be in this mode. Scanners only ever see film, and not every
/// file has colors.
pub fn possible(m: Medium, scanner: bool, has_colors: bool) bool {
    return (of(m).film or !scanner) and (of(m).channels == .one or has_colors);
}

/// What a picture without edits starts as: what the user's default says, or the nearest
/// to it that the file allows. Without one it is what the file was made to be: a scanner's
/// is of film and a camera's is digital, in color if it has any. That the camera took a
/// picture of film can't be told.
pub fn first(wanted: ?Medium, scanner: bool, has_colors: bool) Medium {
    const film = scanner or if (wanted) |m| of(m).film else false;
    const in_color = has_colors and if (wanted) |m| of(m).channels == .three else true;
    return find(film, in_color);
}

test "pictures start as what the file was made to be, unless the default says otherwise" {
    const t = std.testing;
    try t.expectEqual(.color_digital, first(null, false, true));
    try t.expectEqual(.digital, first(null, false, false));
    try t.expectEqual(.color_film, first(null, true, true));
    try t.expectEqual(.film, first(null, true, false));
    for ([_]bool{ false, true }) |scanner| for ([_]bool{ false, true }) |has_colors| {
        try t.expect(possible(first(null, scanner, has_colors), scanner, has_colors));
        for (std.enums.values(Medium)) |m| {
            const got = first(m, scanner, has_colors);
            try t.expect(possible(got, scanner, has_colors));
            if (possible(m, scanner, has_colors)) try t.expectEqual(m, got);
        }
    };
    // What can't be had of the default leaves the rest of it.
    try t.expectEqual(.film, first(.color_film, false, false));
    try t.expectEqual(.film, first(.digital, true, true));
}

test "a mode without a tool has none of its settings, and its repairs go around" {
    const t = std.testing;
    try t.expectEqual(settings.Set.full.differenceWith(.initMany(&.{ .lens_center, .filters, .process, .wheels, .channel_curves, .chroma, .film_look, .slices, .roll_off, .noise })), parts(.film));
    try t.expect(parts(.color_digital).contains(.process) and !parts(.color_film).contains(.process) and !parts(.digital).contains(.process));
    try t.expect(parts(.digital).contains(.lens_center));
    try t.expect(parts(.color_digital).contains(.hdr) and parts(.color_film).contains(.hdr));
    try t.expect(!parts(.digital).contains(.mottle) and !parts(.digital).contains(.original_profile) and !parts(.digital).contains(.polarity));
    try t.expect(parts(.digital).contains(.levels) and parts(.digital).contains(.heal));
    try t.expectEqual(.patch, of(.digital).repairAfter(.film));
    try t.expectEqual(.film, of(.digital).repairAfter(.rectangle));
    for ([_]Medium{ .color_film, .color_digital }) |m| {
        try t.expect(parts(m).contains(.heal));
        try t.expect(of(m).repairs.get(.patch) and !of(m).repairs.get(.drying) and !of(m).repairs.get(.spill));
    }
    try t.expectEqual(.moire, of(.color_digital).repairAfter(.rectangle));
    try t.expectEqual(.film, of(.film).repairAfter(.rectangle));
    for (std.enums.values(Medium)) |m| {
        try t.expectEqual(m == .color_digital, of(m).repairs.get(.moire));
        // The app falls back on it.
        try t.expect(of(m).repairs.get(.film));
        // No two tools may share a name, as scripts find them by it.
        for (Section.tools, 0..) |s, i| if (of(m).has(s)) for (Section.tools[0..i]) |o| {
            if (of(m).has(o)) try t.expect(!std.mem.eql(u8, of(m).name(s), of(m).name(o)));
        };
    }
}

test "there is one mode of each kind" {
    for ([_]bool{ false, true }) |film| for ([_]bool{ false, true }) |in_color| {
        var n: usize = 0;
        for (std.enums.values(Medium)) |m| n += @intFromBool(of(m).film == film and (of(m).channels == .three) == in_color);
        try std.testing.expectEqual(1, n);
    };
    try std.testing.expectEqual(.film, find(true, false));
    try std.testing.expect(parts(.color_film).contains(.wheels) and !parts(.color_film).contains(.printing));
    try std.testing.expect(!parts(.color_film).contains(.method) and parts(.color_film).contains(.medium));
}

test "modes can be used to compile code for each on its own" {
    var medium: Medium = .digital;
    _ = &medium;
    const inverts = switch (medium) {
        inline else => |m| comptime of(m).polarity,
    };
    try std.testing.expect(!inverts);
}

test "only monochrome film has one base and range to compare" {
    for (std.enums.values(Medium)) |m| try std.testing.expectEqual(m == .film, of(m).comparesFilm());
}
