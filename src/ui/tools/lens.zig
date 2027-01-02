//! *Lens*: the profile and corrections of the lens in front of the sensor.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const correction = @import("../../resources/lens/correction.zig");
const library = @import("../../resources/lens/library.zig");
const lens_default = @import("../../resources/lens/default.zig");
const modes = @import("../../document/modes.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Which = @import("../../app/lens_profiles.zig").Which;
const Document = document.Document;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const Rect = geo.Rect;
const Vec = geo.Vec;

pub fn showLensMenu(a: *App, which: Which, at: Rect) void {
    const l = a.library orelse return;
    const d = a.doc orelse return;
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    buildLensMenu(a, arena_state.allocator(), l, d, which, at) catch a.notify("Not enough memory for the menu", .{});
}

fn buildLensMenu(a: *App, arena: std.mem.Allocator, l: *const library.Library, d: *const Document, which: Which, at: Rect) !void {
    var items: std.ArrayList(c.FcMenuItem) = .empty;
    const z = struct {
        fn z(al: std.mem.Allocator, s: []const u8) ![*:0]const u8 {
            return (try al.dupeSentinel(u8, s, 0)).ptr;
        }
    }.z;
    var buf: [256]u8 = undefined;
    const separator = std.mem.zeroes(c.FcMenuItem);
    const original = which == .original;
    const choose: c_int = if (original) c.FC_CMD_ORIGINAL_PROFILE else c.FC_CMD_LENS_PROFILE;
    const current = if (original) d.edit.original.path.slice() else d.edit.lens.path.slice();
    if (original) {
        try items.append(arena, .{ .title = "No Profile", .value = "", .command = choose, .checked = current.len == 0 });
        if (a.originalMatch(d)) |m| try items.append(arena, .{
            .title = try z(arena, try std.fmt.allocPrint(arena, "Lens in the metadata: {s}", .{library.label(&buf, m.title())})),
            .value = try z(arena, m.path),
            .command = choose,
            .checked = std.mem.eql(u8, m.path, current),
        });
        try items.append(arena, separator);
    } else if (a.lens_match) |m| {
        try items.append(arena, .{
            .title = try z(arena, try std.fmt.allocPrint(arena, "Lens in the file: {s}", .{library.label(&buf, m.title())})),
            .command = c.FC_CMD_LENS_AUTO,
            .checked = std.mem.eql(u8, m.path, current),
        });
        try items.append(arena, separator);
    }
    for (std.enums.values(library.Origin)) |origin| for (l.items) |item| {
        if (item.origin != origin) continue;
        try items.append(arena, .{
            .title = try z(arena, library.label(&buf, item.title())),
            .group = switch (origin) {
                .extra => try z(arena, try std.fmt.allocPrint(arena, "From {s}", .{std.fs.path.basename(item.folder)})),
                .own, .user => "My Profiles",
                .builtin => "Adobe Profiles",
            },
            .subgroup = if (origin == .builtin) try z(arena, if (item.header.make.len > 0) item.header.make else "Other") else null,
            .value = try z(arena, item.path),
            .command = choose,
            .checked = std.mem.eql(u8, item.path, current),
        });
    };
    if (items.items.len > 0) try items.append(arena, separator);
    try items.append(arena, .{ .title = "Show My Profiles in Finder", .command = c.FC_CMD_LENS_OWN });
    try items.append(arena, .{ .title = "Reload Profiles", .command = c.FC_CMD_LENS_RELOAD });
    try items.append(arena, .{ .title = "Profile Folders…", .command = c.FC_CMD_PATHS });
    c.fc_popup_menu(items.items.ptr, items.items.len, at.x0, at.y1 + 4);
}

pub fn lensSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.lens;
    const toggle = u.checkbox(col.row(22), "Use a lens profile", s.enabled);
    col.y += 6;
    const chooser = col.row(24);
    if (toggle) {
        if (s.enabled) s.enabled = false //
        else if (s.path.len > 0) s.enabled = true //
        else if (a.lens_match) |m| a.useProfile(m.path) //
        else a.showLensMenu(.scan, chooser);
    }
    var label: [256]u8 = undefined;
    const name = if (s.path.len > 0) library.label(&label, s.name.slice()) //
        else if (a.lens_match) |m| library.label(&label, m.title()) //
        else if (a.scanner != null) "Looking for lens profiles…" //
        else "Choose a lens profile";
    var short: [256]u8 = undefined;
    var title: [264]u8 = undefined;
    const button_text = std.fmt.bufPrint(&title, "{s} ▾", .{u.shortened(&short, .body, name, chooser.width() - 34)}) catch "Choose ▾";
    u.explain(chooser, "Profile");
    if (u.button(chooser, button_text, .{ .enabled = a.library != null })) a.showLensMenu(.scan, chooser);
    col.y += 2;
    const info = &d.source.info;
    const lens = std.mem.sliceTo(&info.lens, 0);
    const missing = s.enabled and a.profileAt(.scan, s.path.slice()) == null;
    const note: []const u8 = if (missing) "Profile file not found. Using the saved values." //
        else if (lens.len == 0) "The file does not name its lens" //
        else if (a.lens_match == null and s.path.len == 0 and a.library != null and a.scanner == null) "No profile matches the lens in the file" //
        else "";
    if (note.len > 0) u.label(col.row(20), note, .body, theme.dim, .left);
    if (s.enabled) {
        const k = &s.coefficients;
        const strength: Ui.Slider = .{ .min = 0, .max = 2, .default = 1, .scale = 100, .decimals = 0, .unit = "%" };
        _ = u.slider(col.row(24), "Profile shape", &s.distortion, strength);
        if (k.has_vignette and !d.edit.isEven()) _ = u.slider(col.row(24), "Profile light", &s.vignetting, strength);
        if (a.profileAt(.scan, s.path.slice())) |p| {
            const range = p.distances();
            if (range[1] > range[0]) {
                // Even steps in dioptres, like a focusing ring.
                var power = if (s.distance > 0) 1 / s.distance else 0;
                var buf: [32]u8 = undefined;
                const text = if (power < 0.01) "∞" else std.fmt.bufPrint(&buf, "{d:.2} m", .{1 / power}) catch "";
                if (u.slider(col.row(24), "Focused at", &power, .{ .min = 1 / range[1], .max = 1 / range[0], .default = 1 / (if (modes.of(d.edit.medium).focus == .nearest) range[0] else range[1]), .text = text })) {
                    s.distance = if (power < 0.01) 0 else 1 / power;
                    s.coefficients = lens_default.resolve(p, &d.source.info, s.distance);
                }
            }
        }
        if (k.has_ca and !d.source.info.mono and u.checkbox(col.row(22), "Align red and blue photosites", s.ca)) s.ca = !s.ca;
    }
    edgeSliders(a, col, d);
    if (modes.of(d.edit.medium).shifts and (s.enabled or s.manual.amount != 0 or s.isShifted())) {
        const info_diagonal = d.source.info.sensor_diagonal;
        const diagonal: f32 = if (info_diagonal > 0) info_diagonal else correction.full_frame;
        if (a.centreSliders(col, &d.edit.geometry, &s.offset, @round(diagonal / 2))) s.measure(info_diagonal);
        if (info_diagonal <= 0 and s.isShifted()) u.label(col.row(20), "Sensor size unknown, taken for 36 × 24 mm", .body, theme.dim, .left);
    }
}

/// Vignetting of the lens next to the sensor, by hand.
fn edgeSliders(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.lens;
    const m = &s.manual;
    if (d.edit.isEven()) {
        if (s.enabled and s.coefficients.has_vignette) u.label(col.row(20), "The flat field takes care of vignetting", .body, theme.dim, .left);
        // One that is set still works, so it has to be seen.
        if (m.amount == 0) return;
    }
    const defaults: correction.Falloff = .{};
    _ = u.slider(col.row(24), "Vignetting", &m.amount, .{ .min = -2, .max = 2, .default = 0, .signed = true });
    if (m.amount != 0) _ = u.slider(col.row(24), "Midpoint", &m.midpoint, .{ .min = 0, .max = 0.9, .default = defaults.midpoint, .scale = 100, .decimals = 0, .unit = "%", .salt = 1 });
}

/// Where the centre of a lens is, in millimetres from the middle. Returns
/// whether it was moved.
pub fn centreSliders(a: *App, col: *Column, geometry: *const geo.Geometry, offset: *[2]f32, limit: f32) bool {
    const u = &a.ui;
    // The way it looks on screen, whichever way round the picture is.
    var g = geometry.*;
    g.angle = 0;
    g.perspective = .{};
    var on_screen = g.toFrame(.{ .x = g.src_w / 2 + offset[0], .y = g.src_h / 2 + offset[1] });
    const shift: Ui.Slider = .{ .min = -limit, .max = limit, .default = 0, .decimals = 1, .signed = true, .unit = " mm" };
    const first = col.row(24);
    const second = col.row(24);
    const moved_x = u.slider(first, "Centre X", &on_screen.x, shift);
    const moved_y = u.slider(second, "Centre Y", &on_screen.y, shift);
    if (moved_x or moved_y) {
        const p = g.toSource(on_screen);
        offset.* = .{ p.x - g.src_w / 2, p.y - g.src_h / 2 };
    }
    a.show_axis = u.hovering(first) or u.hovering(second) or u.active == ui_mod.id("Centre X") or u.active == ui_mod.id("Centre Y");
    return moved_x or moved_y;
}

/// The exposed frame, and where the axis of its lens went through it.
pub fn drawAxis(a: *App) void {
    const d = a.doc orelse return;
    if (!(a.show_axis or a.keep_axis)) return;
    const u = &a.ui;
    const w = d.edit.geometry.src_w;
    const h = d.edit.geometry.src_h;
    const e = a.shown(d);
    if (modes.of(e.medium).shifts) return drawCross(a, e.nearLens().axis(w, h));
    const o = &e.original;
    if (!o.enabled or !modes.of(e.medium).has(.original)) return;
    const film = if (o.isPlaced()) o.film else @TypeOf(o.film).whole(w, h);
    const corners = [4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
    var at: [4]Vec = undefined;
    for (corners, &at) |k, *p| p.* = a.sourceToScreen(.{ .x = film.center[0] + k[0] * film.size[0] / 2, .y = film.center[1] + k[1] * film.size[1] / 2 });
    for (at, 0..) |p, i| u.line(p, at[(i + 1) % 4], theme.accent, 1);
    drawCross(a, o.axis(w, h));
}

/// Where the axis of a lens was, in source pixels.
fn drawCross(a: *App, at: Vec) void {
    const u = &a.ui;
    const p = a.sourceToScreen(at);
    for ([_]struct { f32, ui_mod.Color }{ .{ 3, .{ 0, 0, 0, 0.6 } }, .{ 1.2, theme.accent } }) |s| {
        u.line(.{ .x = p.x - 14, .y = p.y }, .{ .x = p.x + 14, .y = p.y }, s[1], s[0]);
        u.line(.{ .x = p.x, .y = p.y - 14 }, .{ .x = p.x, .y = p.y + 14 }, s[1], s[0]);
    }
}
