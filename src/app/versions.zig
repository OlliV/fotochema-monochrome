//! Presets and the versions of a picture.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const masks = @import("../pipeline/masks/masks.zig");
const clipboard = @import("../ui/clipboard.zig");
const Presets = @import("../document/edits/presets.zig").Presets;
const App = @import("app.zig").App;
const Column = @import("../ui/column.zig").Column;
const Menu = @import("../ui/menu.zig").Menu;
const Rect = geo.Rect;

pub fn savePreset(a: *App, clip: *clipboard.Clip, name: masks.Name) !void {
    clip.name = try clip.arena.allocator().dupe(u8, name.slice());
    try a.presets.add(clip);
}

/// Have the preset of this name applied, or the default one without a name.
pub fn applyPreset(a: *App, name: []const u8, new: bool) void {
    if (name.len == 0) return a.change(.{ .base = .fresh, .add = new, .name = if (new) .of("Default") else .{} }, "Default", false);
    const clip = a.presets.list.items[a.presets.find(name) orelse return];
    a.change(.{ .base = if (new) .fresh else .current, .from = &clip.edit, .parts = clip.parts, .add = new, .name = .of(clip.name) }, clip.name, false);
}

/// Pictures without saved edits look like this from now on, the open one
/// included. Null for the factory settings.
pub fn changeDefault(a: *App, clip: ?*clipboard.Clip) void {
    a.start.setPreset(clip, if (clip) |p| Presets.stamp(p) else 0);
    a.browser.startChanged();
    const d = a.doc orelse return;
    const frame = d.edit.geometry;
    if (d.restart(&a.start)) a.afterReplacing(frame);
    a.thumb_stale = true;
}

pub fn askPreset(a: *App, name: []const u8) void {
    var title: [200]u8 = undefined;
    const t = std.fmt.bufPrintSentinel(&title, "Delete the preset {s}?", .{name}, 0) catch return;
    a.freePaths(a.pending.paths);
    a.pending = .{ .other = .{ .preset = .of(name) } };
    c.fc_confirm(t.ptr, "Pictures it was used on keep their edits.", "Delete Preset");
}

pub fn deletePreset(a: *App, name: []const u8) void {
    const i = a.presets.find(name) orelse return;
    var why: [512]u8 = undefined;
    if (!a.trash(a.presets.list.items[i].file, &why)) return a.notify("The preset could not be deleted", .{});
    a.notify("Deleted the preset {s}", .{name});
    a.presets.drop(i);
}

pub fn askDefault(a: *App) void {
    a.freePaths(a.pending.paths);
    a.pending = .{ .other = .default };
    c.fc_confirm("Reset the default to factory settings?", "Every picture without saved edits goes back to them. Pictures with saved edits stay as they are.", "Reset Default");
}

pub fn resetDefault(a: *App) void {
    const clip = a.start.preset orelse return;
    var why: [512]u8 = undefined;
    if (!a.trash(clip.file, &why)) return a.notify("The default could not be reset", .{});
    a.changeDefault(null);
    a.notify("Pictures without saved edits now start with the factory settings", .{});
}

pub fn useVersion(a: *App, number: u32) void {
    const d = a.doc orelse return;
    const frame = d.edit.geometry;
    for (d.versions.items, 0..) |v, i| if (v.number == number) {
        d.use(i);
        a.other_paper = false;
        return a.afterReplacing(frame);
    };
}

pub fn askVersion(a: *App) void {
    const d = a.doc orelse return;
    if (d.versions.items.len == 1) return;
    var title: [64]u8 = undefined;
    const t = std.fmt.bufPrintSentinel(&title, "Delete version {d}?", .{d.version().number}, 0) catch return;
    const paths = a.gpa.alloc([:0]u8, 1) catch return;
    paths[0] = a.gpa.dupeSentinel(u8, d.path, 0) catch return a.gpa.free(paths);
    a.freePaths(a.pending.paths);
    a.pending = .{ .paths = paths, .other = .{ .version = d.version().number } };
    c.fc_confirm(t.ptr, "This can’t be undone. The other versions stay.", "Delete Version");
}

pub fn showPresetMenu(a: *App, at: Rect) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    buildPresetMenu(a, arena.allocator(), at) catch a.notify("Not enough memory for the menu", .{});
}

fn buildPresetMenu(a: *App, arena: std.mem.Allocator, at: Rect) !void {
    var m: Menu = .{ .arena = arena };
    try m.presets(a, c.FC_CMD_PRESET_APPLY, null, true);
    try m.separator();
    try m.add("Save Preset…", c.FC_CMD_PRESET_SAVE, "", null, false);
    if (a.presets.list.items.len > 0) {
        try m.presets(a, c.FC_CMD_PRESET_SAVE, "Replace", false);
        try m.presets(a, c.FC_CMD_PRESET_DELETE, "Delete", false);
    }
    try m.separator();
    try m.add("Save as Default…", c.FC_CMD_DEFAULT_SAVE, "", null, false);
    if (a.start.preset != null) try m.add("Reset Default to Factory Settings…", c.FC_CMD_DEFAULT_RESET, "", null, false);
    m.show(at);
}

fn showVersionMenu(a: *App, at: Rect) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    buildVersionMenu(a, arena.allocator(), at) catch a.notify("Not enough memory for the menu", .{});
}

fn buildVersionMenu(a: *App, arena: std.mem.Allocator, at: Rect) !void {
    const d = a.doc orelse return;
    var m: Menu = .{ .arena = arena };
    for (d.versions.items, 0..) |*v, i| {
        const name = v.name.slice();
        const title = try std.fmt.allocPrint(arena, "Version {d}{s}{s}", .{ v.number, if (name.len > 0) " · " else "", name });
        try m.add(title, c.FC_CMD_VERSION_USE, try std.fmt.allocPrint(arena, "{d}", .{v.number}), null, i == d.current);
    }
    try m.separator();
    try m.add("New Version from This One", c.FC_CMD_VERSION_NEW, "", null, false);
    try m.presets(a, c.FC_CMD_PRESET_VERSION, "New Version from Preset", true);
    if (d.versions.items.len > 1) {
        try m.separator();
        try m.add(try std.fmt.allocPrint(arena, "Delete Version {d}…", .{d.version().number}), c.FC_CMD_VERSION_DELETE, "", null, false);
    }
    m.show(at);
}

/// Which version is used, and the presets.
pub fn versionButtons(a: *App, r: Rect) void {
    const d = a.doc orelse return;
    var buf: [32]u8 = undefined;
    const version = std.fmt.bufPrint(&buf, "Version {d} ▾", .{d.version().number}) catch "Version ▾";
    const wide = r.width() > 240; // the loupe has no room for more
    const three = Column.cells(r, 3);
    const cells = if (wide) three[0..2].* else Column.cells(r, 2);
    a.ui.explain(cells[0], "Version");
    if (a.ui.button(cells[0], version, .{})) showVersionMenu(a, cells[0]);
    if (a.ui.button(cells[1], "Presets ▾", .{})) a.showPresetMenu(cells[1]);
    if (wide and a.ui.button(three[2], "Metadata…", .{})) a.command(c.FC_CMD_INFO);
}
