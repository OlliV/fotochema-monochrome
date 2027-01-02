//! Which order the inspector's sections are in, and which are collapsed.
//! Belongs to the user rather than to a picture, so it is kept in the app's
//! settings and not in the edit.
const std = @import("std");

const Section = @import("../document/settings.zig").Section;
const Tool = @import("../pipeline/masks/masks.zig").Tool;

pub const count = Section.tools.len;

const in_mask = "mask.";

pub const Layout = struct {
    order: [count]Section = Section.tools[0..count].*,
    collapsed: std.EnumSet(Section) = .empty,
    /// The same inside masks, whose tools are in the order of the others.
    mask_collapsed: std.EnumSet(Tool) = .empty,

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
    /// Those of masks are only there if they are, as "-mask.detail".
    pub fn format(l: *const Layout, buf: []u8) [:0]const u8 {
        var w: std.Io.Writer = .fixed(buf[0 .. buf.len - 1]);
        for (l.order, 0..) |s, i| {
            w.print("{s}{s}{s}", .{ if (i > 0) "," else "", if (l.collapsed.contains(s)) "-" else "", @tagName(s) }) catch {};
        }
        for (std.enums.values(Tool)) |t| if (l.mask_collapsed.contains(t)) w.print(",-" ++ in_mask ++ "{s}", .{@tagName(t)}) catch {};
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
            if (hidden and std.mem.startsWith(u8, word[1..], in_mask)) {
                if (std.meta.stringToEnum(Tool, word[1 + in_mask.len ..])) |t| l.mask_collapsed.insert(t);
                continue;
            }
            const s = std.meta.stringToEnum(Section, if (hidden) word[1..] else word) orelse continue;
            if (std.mem.findScalar(Section, Section.tools, s) == null) continue;
            if (seen.contains(s)) continue;
            seen.insert(s);
            if (hidden) l.collapsed.insert(s);
            l.order[n] = s;
            n += 1;
        }
        for (Section.tools) |s| if (!seen.contains(s)) {
            // A new tool comes after the one it normally follows.
            const normally = std.mem.findScalar(Section, Section.tools, s).?;
            const at = if (normally == 0) 0 else 1 + std.mem.findScalar(Section, l.order[0..n], Section.tools[normally - 1]).?;
            std.mem.copyBackwards(Section, l.order[at + 1 .. n + 1], l.order[at..n]);
            l.order[at] = s;
            n += 1;
        };
        return l;
    }
};

test "sections move to the gap they are dropped in" {
    var l: Layout = .{};
    l.move(.vignette, 1);
    try std.testing.expectEqual([count]Section{ .source, .vignette, .flat, .film, .lens, .original, .frame, .perspective, .grade, .curve, .film_look, .slices, .toning, .noise, .presence, .detail, .hdr, .defects, .heal, .smart, .masks }, l.order);
    l.move(.vignette, count - 5);
    try std.testing.expectEqual((Layout{}).order, l.order);
    // Both gaps next to a section leave it where it is.
    l.move(.lens, 3);
    l.move(.lens, 4);
    try std.testing.expectEqual((Layout{}).order, l.order);
    l.move(.source, 3);
    try std.testing.expectEqual([count]Section{ .flat, .film, .source, .lens, .original, .frame, .perspective, .grade, .curve, .film_look, .slices, .toning, .noise, .presence, .detail, .vignette, .hdr, .defects, .heal, .smart, .masks }, l.order);
}

test "layout survives being saved, and odd text is tolerated" {
    var buf: [320]u8 = undefined;
    var l: Layout = .{};
    l.move(.grade, 0);
    l.collapsed.insert(.lens);
    try std.testing.expectEqualStrings("grade,source,flat,film,-lens,original,frame,perspective,curve,film_look,slices,toning,noise,presence,detail,vignette,hdr,defects,heal,smart,masks", l.format(&buf));
    try std.testing.expectEqual(l, Layout.parse(l.format(&buf)));
    l.mask_collapsed = .full;
    l.collapsed = .full;
    l.collapsed.remove(.info); // has no heading
    try std.testing.expect(std.mem.endsWith(u8, l.format(&buf), ",-masks,-mask.grade,-mask.slices,-mask.presence,-mask.detail"));
    try std.testing.expectEqual(l, Layout.parse(l.format(&buf)));
    try std.testing.expectEqual(Layout{}, Layout.parse(""));
    const odd: Layout = .parse("-,future,info,film,film,-grade");
    try std.testing.expectEqual([count]Section{ .source, .flat, .film, .lens, .original, .frame, .perspective, .grade, .curve, .film_look, .slices, .toning, .noise, .presence, .detail, .vignette, .hdr, .defects, .heal, .smart, .masks }, odd.order);
}
