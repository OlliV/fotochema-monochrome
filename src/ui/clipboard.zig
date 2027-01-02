//! Settings taken from a picture, to paste or as a preset, and the dialog to
//! choose them in.
const std = @import("std");
const c = @import("c");
const Name = @import("../pipeline/masks/masks.zig").Name;
const settings = @import("../document/settings.zig");
const modes = @import("../document/modes.zig");
const Edit = @import("../document/edits/edit.zig").Edit;
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;

pub const Clip = struct {
    /// Holds all of it.
    arena: std.heap.ArenaAllocator,
    edit: Edit,
    /// File name of the picture, or the name of the preset.
    name: []const u8,
    /// Where a preset is saved.
    file: [:0]const u8 = "",
    /// What to paste.
    parts: settings.Set,
    /// What was done to the picture, if known.
    changed: ?settings.Set,

    pub fn create(gpa: std.mem.Allocator, edit: *const Edit, name: []const u8, parts: settings.Set, changed: ?settings.Set) !*Clip {
        const clip = try gpa.create(Clip);
        clip.arena = .init(gpa);
        clip.file = "";
        errdefer clip.destroy();
        const arena = clip.arena.allocator();
        clip.edit = try settings.dupe(arena, edit.*);
        clip.name = try arena.dupe(u8, name);
        clip.parts = parts;
        clip.changed = changed;
        return clip;
    }

    /// What there is to choose from: only the tools that the picture has.
    pub fn offered(clip: *const Clip) settings.Set {
        return modes.parts(clip.edit.medium);
    }

    pub fn destroy(clip: *Clip) void {
        const gpa = clip.arena.child_allocator;
        clip.arena.deinit();
        gpa.destroy(clip);
    }
};

const row_h = 25;
const pad = 24;
const columns = 3;
const width = 800;
const title_h = 76;
const footer_h = 92;

pub const Answer = enum { yes, cancel };

/// The dialog, while it is open.
pub const Form = struct {
    clip: *Clip,
    purpose: enum { copy, preset, default },
    /// For a preset.
    name: Name = .{},
    /// There is a preset with this name.
    taken: bool = false,
    /// That has just turned out; the user should see it before replacing it.
    unseen: bool = false,
    /// The name is being typed.
    typing: bool = false,

    pub fn isReady(f: *const Form) bool {
        return f.clip.parts.count() > 0 and (f.purpose != .preset or f.name.slice().len > 0 and !f.isReserved());
    }
    /// The menus call the default preset this.
    fn isReserved(f: *const Form) bool {
        return std.ascii.eqlIgnoreCase(f.name.slice(), "default");
    }
};

/// Draws the dialog over everything else. It belongs to the tools in
/// settings.zig only as far as their titles go, so new ones just appear.
pub fn dialog(u: *Ui, size: geo.Vec, form: *Form) ?Answer {
    const clip = form.clip;
    const offered = clip.offered();
    var there: [std.enums.values(settings.Section).len]settings.Section = undefined;
    var many: usize = 0;
    for (std.enums.values(settings.Section)) |s| if (s.parts().intersectWith(offered).count() > 0) {
        there[many] = s;
        many += 1;
    };
    const sections = there[0..many];
    var rows: usize = 0;
    for (sections) |s| rows += height(s, offered);
    // The columns start with these sections.
    var longest: f32 = 0;
    var y: f32 = 0;
    var so_far: usize = 0;
    var starts: [columns]usize = @splat(sections.len);
    starts[0] = 0;
    var filled: usize = 1;
    for (sections, 0..) |s, i| {
        if (filled < columns and so_far * columns >= rows * filled) {
            starts[filled] = i;
            filled += 1;
            y = 0;
        }
        so_far += height(s, offered);
        y += row_h * @as(f32, @floatFromInt(height(s, offered))) + 8;
        longest = @max(longest, y);
    }

    u.box(rect(0, 0, size.x, size.y), .{ 0, 0, 0, 0.5 }, 0);
    const head: f32 = title_h + @as(f32, if (form.purpose == .preset) 36 else 0);
    const h = head + longest + footer_h;
    const card = rect(@round((size.x - width) / 2), @round(@max(8, (size.y - h) / 2)), width, h);
    u.box(card, theme.panel, 8);
    u.border(card, theme.line, 8, 1);
    var buf: [256]u8 = undefined;
    var title: [300]u8 = undefined;
    const name = u.shortened(&buf, .title, clip.name, width - 2 * pad - 250);
    const line: geo.Rect = rect(card.x0 + pad, card.y0 + 18, width - 2 * pad, 26);
    u.label(line, (switch (form.purpose) {
        .copy => std.fmt.bufPrint(&title, "Copy from {s}", .{name}),
        .preset => std.fmt.bufPrint(&title, "Save preset from {s}", .{name}),
        .default => std.fmt.bufPrint(&title, "New default from {s}", .{name}),
    }) catch "", .title, theme.text, .left);
    const under = rect(line.x0, line.y1, line.width(), 18);
    if (clip.changed != null) {
        u.box(rect(under.x0 + 1, under.y0 + 6, 6, 6), theme.accent, 3);
        u.label(.{ .x0 = under.x0 + 14, .y0 = under.y0, .x1 = under.x1, .y1 = under.y1 }, "changed in this picture", .body, theme.dim, .left);
    }

    if (form.purpose == .preset) {
        const field = rect(line.x0, card.y0 + title_h - 4, line.width(), 26);
        u.box(field, theme.well, 4);
        u.border(field, theme.line, 4, 1);
        if (u.grab(field, ui_mod.id("preset name"))) form.typing = true;
        if (form.typing) {
            c.fc_edit_text(@ptrCast(&(form.name.bytes ++ [_]u8{0})), field.x0 + 5, field.y0 + 5, field.width() - 10, field.height() - 8);
        } else {
            const empty = form.name.slice().len == 0;
            u.label(.{ .x0 = field.x0 + 8, .y0 = field.y0, .x1 = field.x1, .y1 = field.y1 }, if (empty) "Name" else form.name.slice(), .body, if (empty) theme.faint else theme.text, .left);
        }
    }

    const column = (width - (columns + 1) * pad) / columns;
    var x = line.x0;
    y = card.y0 + head;
    for (sections, 0..) |s, i| {
        if (i > 0 and std.mem.findScalar(usize, &starts, i) != null) {
            x += column + pad;
            y = card.y0 + head;
        }
        const all = s.parts().intersectWith(offered);
        const title_of = s.titleFor(clip.edit.medium);
        const ticked = all.intersectWith(clip.parts).count();
        const state: Ui.Tick = if (ticked == 0) .off else if (ticked == all.count()) .on else .some;
        const single = all.count() == 1;
        if (u.tick(rect(x, y, column, row_h), title_of, state, .strong, ui_mod.id("copy section"))) {
            if (state == .on) clip.parts = clip.parts.differenceWith(all) else clip.parts.setUnion(all);
        }
        if (single and isChanged(clip, all)) dot(u, x + 22 + u.textWidth(.strong, title_of), y);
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
    u.label(rect(line.x0, foot + 4, line.width(), 20), switch (form.purpose) {
        .copy => "Pasted masks and repairs replace those the other picture has.",
        .default => "Every picture without saved edits will start with this.",
        .preset => if (form.isReserved()) "Default is taken. Use Save as Default in the menu to change it." //
        else if (form.taken) "This replaces the preset with the same name." //
        else "Pictures keep their edits if the preset is changed later.",
    }, .body, theme.dim, .left);
    const by = card.y1 - pad - 26;
    if (u.button(rect(line.x0, by, 56, 26), "All", .{})) clip.parts = offered;
    if (u.button(rect(line.x0 + 62, by, 56, 26), "None", .{})) clip.parts = .empty;
    if (u.button(rect(line.x0 + 124, by, 76, 26), "Changed", .{ .enabled = clip.changed != null })) clip.parts = clip.changed.?;
    if (u.button(rect(line.x1 - 178, by, 86, 26), "Cancel", .{})) return .cancel;
    // What is being typed is not known until the field is left.
    const ready = form.isReady() or (form.typing and clip.parts.count() > 0);
    if (u.button(rect(line.x1 - 86, by, 86, 26), if (form.purpose == .copy) "Copy" else if (form.taken) "Replace" else "Save", .{ .on = ready, .enabled = ready })) return .yes;
    return null;
}

/// In rows. A tool with a single part is only a heading.
fn height(s: settings.Section, offered: settings.Set) usize {
    const n = s.parts().intersectWith(offered).count();
    return if (n == 1) 1 else n + 1;
}

fn isChanged(clip: *const Clip, parts: settings.Set) bool {
    return if (clip.changed) |set| set.intersectWith(parts).count() > 0 else false;
}

fn dot(u: *Ui, x: f32, y: f32) void {
    u.box(rect(x + 8, y + row_h / 2 - 2.5, 6, 6), theme.accent, 3);
}
