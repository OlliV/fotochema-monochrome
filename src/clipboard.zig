//! Settings copied from a picture, and the dialog to choose them in.
const std = @import("std");
const settings = @import("settings.zig");
const Edit = @import("document.zig").Edit;
const geo = @import("geometry.zig");
const ui_mod = @import("ui.zig");
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;

pub const Clip = struct {
    /// Holds all of it.
    arena: std.heap.ArenaAllocator,
    edit: Edit,
    /// File name of the picture.
    name: []const u8,
    /// What to paste.
    parts: settings.Set,
    /// What was done to the picture, if known.
    changed: ?settings.Set,

    pub fn create(gpa: std.mem.Allocator, edit: *const Edit, name: []const u8, parts: settings.Set, changed: ?settings.Set) !*Clip {
        const clip = try gpa.create(Clip);
        clip.arena = .init(gpa);
        errdefer clip.destroy();
        const arena = clip.arena.allocator();
        clip.edit = try settings.dupe(arena, edit.*);
        clip.name = try arena.dupe(u8, name);
        clip.parts = parts;
        clip.changed = changed;
        return clip;
    }

    pub fn destroy(clip: *Clip) void {
        const gpa = clip.arena.child_allocator;
        clip.arena.deinit();
        gpa.destroy(clip);
    }
};

const row_h = 25;
const pad = 24;
const width = 580;
const title_h = 76;
const footer_h = 92;

pub const Answer = enum { copy, cancel };

/// Draws the dialog over everything else. It belongs to the tools in
/// settings.zig only as far as their titles go, so new ones just appear.
pub fn dialog(u: *Ui, size: geo.Vec, clip: *Clip) ?Answer {
    const sections = std.enums.values(settings.Section);
    var rows: usize = 0;
    for (sections) |s| rows += height(s);
    // Two columns, the first one at least as long.
    var longest: f32 = 0;
    var y: f32 = 0;
    var so_far: usize = 0;
    var second: usize = sections.len;
    for (sections, 0..) |s, i| {
        if (so_far * 2 >= rows and second == sections.len) {
            second = i;
            y = 0;
        }
        so_far += height(s);
        y += row_h * @as(f32, @floatFromInt(height(s))) + 8;
        longest = @max(longest, y);
    }

    u.box(rect(0, 0, size.x, size.y), .{ 0, 0, 0, 0.5 }, 0);
    const h = title_h + longest + footer_h;
    const card = rect(@round((size.x - width) / 2), @round(@max(8, (size.y - h) / 2)), width, h);
    u.box(card, theme.panel, 8);
    u.border(card, theme.line, 8, 1);
    var buf: [256]u8 = undefined;
    var title: [300]u8 = undefined;
    const name = u.shortened(&buf, .title, clip.name, width - 2 * pad - 130);
    const line: geo.Rect = rect(card.x0 + pad, card.y0 + 18, width - 2 * pad, 26);
    u.label(line, std.fmt.bufPrint(&title, "Copy from {s}", .{name}) catch "Copy", .title, theme.text, .left);
    const under = rect(line.x0, line.y1, line.width(), 18);
    if (clip.changed != null) {
        u.box(rect(under.x0 + 1, under.y0 + 6, 6, 6), theme.accent, 3);
        u.label(.{ .x0 = under.x0 + 14, .y0 = under.y0, .x1 = under.x1, .y1 = under.y1 }, "changed in this picture", .body, theme.dim, .left);
    }

    const column = (width - 3 * pad) / 2;
    var x = line.x0;
    y = card.y0 + title_h;
    for (sections, 0..) |s, i| {
        if (i == second) {
            x += column + pad;
            y = card.y0 + title_h;
        }
        const all = s.parts();
        const ticked = all.intersectWith(clip.parts).count();
        const state: Ui.Tick = if (ticked == 0) .off else if (ticked == all.count()) .on else .some;
        const single = all.count() == 1;
        if (u.tick(rect(x, y, column, row_h), s.title(), state, .strong, ui_mod.id("copy section"))) {
            if (state == .on) clip.parts = clip.parts.differenceWith(all) else clip.parts.setUnion(all);
        }
        if (single and isChanged(clip, all)) dot(u, x + 22 + u.textWidth(.strong, s.title()), y);
        y += row_h;
        if (!single) for (std.enums.values(settings.Part)) |p| if (all.contains(p)) {
            const r = rect(x + 22, y, column - 22, row_h);
            if (u.tick(r, p.info().title, if (clip.parts.contains(p)) .on else .off, .body, ui_mod.id("copy part"))) clip.parts.toggle(p);
            if (isChanged(clip, .initOne(p))) dot(u, r.x0 + 22 + u.textWidth(.body, p.info().title), y);
            y += row_h;
        };
        y += 8;
    }

    const foot = card.y1 - footer_h;
    u.label(rect(line.x0, foot + 4, line.width(), 20), "Pasted masks and repairs replace those the other picture has.", .body, theme.dim, .left);
    const by = card.y1 - pad - 26;
    if (u.button(rect(line.x0, by, 56, 26), "All", .{})) clip.parts = .full;
    if (u.button(rect(line.x0 + 62, by, 56, 26), "None", .{})) clip.parts = .empty;
    if (u.button(rect(line.x0 + 124, by, 76, 26), "Changed", .{ .enabled = clip.changed != null })) clip.parts = clip.changed.?;
    if (u.button(rect(line.x1 - 178, by, 86, 26), "Cancel", .{})) return .cancel;
    if (u.button(rect(line.x1 - 86, by, 86, 26), "Copy", .{ .on = clip.parts.count() > 0, .enabled = clip.parts.count() > 0 })) return .copy;
    return null;
}

/// In rows. A tool with a single part is only a heading.
fn height(s: settings.Section) usize {
    const n = s.parts().count();
    return if (n == 1) 1 else n + 1;
}

fn isChanged(clip: *const Clip, parts: settings.Set) bool {
    return if (clip.changed) |c| c.intersectWith(parts).count() > 0 else false;
}

fn dot(u: *Ui, x: f32, y: f32) void {
    u.box(rect(x + 8, y + row_h / 2 - 2.5, 6, 6), theme.accent, 3);
}
