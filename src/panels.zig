//! Which order the inspector's sections are in, and which are collapsed.
//! Belongs to the user rather than to a picture, so it is kept in the app's
//! settings and not in the edit.
const std = @import("std");

/// In default order.
pub const Section = enum {
    source,
    film,
    lens,
    frame,
    grade,
    vignette,
    heal,
    masks,

    pub fn title(s: Section) []const u8 {
        return switch (s) {
            .source => "RAW to monochrome",
            .film => "Film",
            .lens => "Lens",
            .frame => "Frame",
            .grade => "Grade",
            .vignette => "Vignette",
            .heal => "Heal",
            .masks => "Masks",
        };
    }
};

pub const count = std.enums.values(Section).len;

pub const Layout = struct {
    order: [count]Section = std.enums.values(Section)[0..count].*,
    collapsed: std.EnumSet(Section) = .empty,

    /// Move a section to just before the one now at `gap`, or to the end if
    /// `gap` is `count`.
    pub fn move(l: *Layout, s: Section, gap: usize) void {
        const from = std.mem.findScalar(Section, &l.order, s).?;
        const to = if (gap > from) gap - 1 else gap;
        if (to > from) {
            std.mem.copyForwards(Section, l.order[from..to], l.order[from + 1 .. to + 1]);
        } else std.mem.copyBackwards(Section, l.order[to + 1 .. from + 1], l.order[to..from]);
        l.order[to] = s;
    }

    /// Such as "source,film,-lens,frame,grade,vignette"; a dash is collapsed.
    pub fn format(l: *const Layout, buf: []u8) [:0]const u8 {
        var w: std.Io.Writer = .fixed(buf[0 .. buf.len - 1]);
        for (l.order, 0..) |s, i| {
            w.print("{s}{s}{s}", .{ if (i > 0) "," else "", if (l.collapsed.contains(s)) "-" else "", @tagName(s) }) catch {};
        }
        buf[w.end] = 0;
        return buf[0..w.end :0];
    }

    /// Forgiving, as the text may come from an older or newer version: unknown
    /// names are skipped and missing sections go to the end.
    pub fn parse(text: []const u8) Layout {
        var l: Layout = .{};
        var seen: std.EnumSet(Section) = .empty;
        var n: usize = 0;
        var it = std.mem.tokenizeScalar(u8, text, ',');
        while (it.next()) |word| {
            const hidden = word[0] == '-';
            const s = std.meta.stringToEnum(Section, if (hidden) word[1..] else word) orelse continue;
            if (seen.contains(s)) continue;
            seen.insert(s);
            if (hidden) l.collapsed.insert(s);
            l.order[n] = s;
            n += 1;
        }
        for (std.enums.values(Section)) |s| if (!seen.contains(s)) {
            l.order[n] = s;
            n += 1;
        };
        return l;
    }
};

test "sections move to the gap they are dropped in" {
    var l: Layout = .{};
    l.move(.vignette, 1);
    try std.testing.expectEqual([count]Section{ .source, .vignette, .film, .lens, .frame, .grade, .heal, .masks }, l.order);
    l.move(.vignette, count - 2);
    try std.testing.expectEqual((Layout{}).order, l.order);
    // Both gaps next to a section leave it where it is.
    l.move(.lens, 2);
    l.move(.lens, 3);
    try std.testing.expectEqual((Layout{}).order, l.order);
    l.move(.source, 3);
    try std.testing.expectEqual([count]Section{ .film, .lens, .source, .frame, .grade, .vignette, .heal, .masks }, l.order);
}

test "layout survives being saved, and odd text is tolerated" {
    var buf: [128]u8 = undefined;
    var l: Layout = .{};
    l.move(.grade, 0);
    l.collapsed.insert(.lens);
    try std.testing.expectEqualStrings("grade,source,film,-lens,frame,vignette,heal,masks", l.format(&buf));
    try std.testing.expectEqual(l, Layout.parse(l.format(&buf)));
    try std.testing.expectEqual(Layout{}, Layout.parse(""));
    const odd: Layout = .parse("-,future,film,film,-grade");
    try std.testing.expectEqual([count]Section{ .film, .grade, .source, .lens, .frame, .vignette, .heal, .masks }, odd.order);
}
