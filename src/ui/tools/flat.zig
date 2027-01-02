//! *Flat field*.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const theme = ui_mod.theme;
const Rect = geo.Rect;

fn showFlatMenu(a: *App, d: *const Document, at: Rect) void {
    if (a.flats.items.len == 0) return a.chooseFlat();
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var items: std.ArrayList(c.FcMenuItem) = .empty;
    for (a.flats.items) |path| {
        // File names say little without the folder.
        const folder = std.fs.path.basename(std.fs.path.dirname(path) orelse "");
        const title = std.fmt.allocPrint(arena, "{s} – {s}", .{ std.fs.path.basename(path), folder }) catch return;
        items.append(arena, .{
            .title = (arena.dupeSentinel(u8, title, 0) catch return).ptr,
            .value = path.ptr,
            .command = c.FC_CMD_FLAT_FILE,
            .checked = std.mem.eql(u8, path, d.edit.flat.path.slice()),
        }) catch return;
    }
    items.append(arena, std.mem.zeroes(c.FcMenuItem)) catch return;
    items.append(arena, .{ .title = "Choose a Picture of the Light…", .command = c.FC_CMD_FLAT_FILE }) catch return;
    c.fc_popup_menu(items.items.ptr, items.items.len, at.x0, at.y1 + 4);
}

pub fn flatSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = d.edit.flat;
    const toggle = u.checkbox(col.row(22), "Even out the light", s.enabled);
    col.y += 6;
    const chooser = col.row(24);
    if (toggle) {
        if (s.light.text.len > 0) {
            var new = s;
            new.enabled = !s.enabled;
            a.useFlat(new);
        } else showFlatMenu(a, d, chooser);
    }
    const name = if (a.measuring != null) "Measuring the light…" //
        else if (s.path.len > 0) std.fs.path.basename(s.path.slice()) //
        else "Choose a picture of the light";
    var short: [256]u8 = undefined;
    var buf: [264]u8 = undefined;
    const title = std.fmt.bufPrint(&buf, "{s} ▾", .{u.shortened(&short, .body, name, chooser.width() - 34)}) catch "Choose ▾";
    u.explain(chooser, "Picture");
    if (u.button(chooser, title, .{ .enabled = a.measuring == null })) showFlatMenu(a, d, chooser);
    col.y += 2;
    if (!s.enabled) return;
    const info = &d.source.info;
    const same_size = s.width == info.width and s.height == info.height;
    const other_opening = s.aperture > 0 and info.aperture > 0 and @abs(@log2(s.aperture / info.aperture)) > 0.1;
    const note: []const u8 = if (!same_size) "Made with another camera" //
        else if (!std.mem.eql(u8, s.lens.slice(), std.mem.sliceTo(&info.lens, 0))) "Made with another lens" //
        else if (s.film) "Made through clear film, whose dust doesn’t count" //
        else if (other_opening) std.fmt.bufPrint(&buf, "Made at f/{d:.1}, but this scan at f/{d:.1}", .{ s.aperture, info.aperture }) catch "" //
        else "";
    if (note.len > 0) u.label(col.row(20), note, .body, theme.dim, .left);
    // Dust is elsewhere on another sensor.
    if (same_size and u.checkbox(col.row(22), "Remove shadows of dust", s.spots)) {
        var new = s;
        new.spots = !s.spots;
        a.useFlat(new);
    }
}
