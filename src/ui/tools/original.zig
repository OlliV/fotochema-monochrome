//! *Taking lens*: the lens that exposed the film.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const library = @import("../../resources/lens/library.zig");
const lens_default = @import("../../resources/lens/default.zig");
const Format = @import("../../resources/lens/original.zig").Format;
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const Rect = geo.Rect;

pub fn autoBend(a: *App) void {
    const d = a.doc.?;
    a.hide(.original, false);
    const before = d.edit.original;
    useOriginal(a, d);
    const found = d.findBend() catch null;
    if (found) |f| if (f.isClear()) {
        d.edit.original.bend = f.bend;
        return;
    };
    d.edit.original = before;
    a.notify("Too few long straight lines in this picture to go by. Select several from the same lens in the grid, and use the Image menu", .{});
}

pub fn originalSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const o = &d.edit.original;
    if (u.checkbox(col.row(22), "Correct the lens that exposed the film", o.enabled)) {
        if (o.enabled) o.enabled = false else useOriginal(a, d);
    }
    if (!o.enabled) return;
    col.y += 6;
    const chooser = col.row(24);
    var short: [256]u8 = undefined;
    var title: [264]u8 = undefined;
    var label: [256]u8 = undefined;
    const name = if (o.path.len > 0) library.label(&label, o.name.slice()) else "No profile";
    u.explain(chooser, "Profile");
    if (u.button(chooser, std.fmt.bufPrint(&title, "{s} ▾", .{u.shortened(&short, .body, name, chooser.width() - 34)}) catch "Choose ▾", .{ .enabled = a.library != null })) a.showLensMenu(.original, chooser);
    col.y += 6;
    const pair = Column.cells(col.row(24), 2);
    const format = std.fmt.bufPrint(&title, "Film: {s} ▾", .{o.actualFormat().title()}) catch "Film ▾";
    u.explain(pair[0], "Film");
    if (u.button(pair[0], format, .{})) showFormatMenu(a, pair[0]);
    if (u.button(pair[1], "Find Frame", .{})) d.settleOriginal(a.io, &d.edit, true);
    col.y += 2;
    u.label(col.row(20), switch (o.film.found) {
        .frame => "Centred on the exposed frame",
        .holder => "Centred on the opening of the holder",
        .nothing => "No film edges found, centred on the scan",
    }, .body, theme.dim, .left);

    if (o.path.len > 0) {
        const missing = a.profileAt(.original, o.path.slice()) == null;
        const note = if (missing) "Profile file not found. Using the saved values." //
            else if (d.edit.info.focal == 0 or d.edit.info.aperture == 0) "Uses focal length and aperture in Metadata" else "";
        if (note.len > 0) u.label(col.row(20), note, .body, theme.dim, .left);
        const strength: Ui.Slider = .{ .min = 0, .max = 2, .default = 1, .scale = 100, .decimals = 0, .unit = "%", .salt = 1 };
        _ = u.slider(col.row(24), "Profile shape", &o.distortion, strength);
        if (o.coefficients.has_vignette) _ = u.slider(col.row(24), "Profile light", &o.vignetting, strength);
        if (a.profileAt(.original, o.path.slice())) |p| {
            const range = p.distances();
            if (range[1] > range[0]) {
                var power = if (o.distance > 0) 1 / o.distance else 0;
                var buf: [32]u8 = undefined;
                const text = if (power < 0.01) "∞" else std.fmt.bufPrint(&buf, "{d:.2} m", .{1 / power}) catch "";
                if (u.slider(col.row(24), "Focused at", &power, .{ .min = 1 / range[1], .max = 1 / range[0], .default = 1 / range[1], .text = text, .salt = 1 })) {
                    o.distance = if (power < 0.01) 0 else 1 / power;
                    o.coefficients = lens_default.resolveOriginal(p, o, &d.edit.info);
                }
            }
        }
    }
    if (u.button(col.row(24), "Find Distortion", .{})) a.autoBend();
    col.y += 2;
    _ = u.slider(col.row(24), "Distortion", &o.bend, .{ .min = -0.15, .max = 0.15, .default = 0, .scale = 100, .decimals = 1, .signed = true, .unit = "%", .salt = 1 });
    _ = u.slider(col.row(24), "Vignetting", &o.edges, .{ .min = -3, .max = 3, .default = 0, .signed = true, .salt = 1 });

    _ = a.centreSliders(col, &d.edit.geometry, &o.offset, 0.25 * o.actualFormat().size()[0]);
    if (u.hovering(pair[1])) a.show_axis = true;
}

/// Turn the correction of the taking lens on, if it isn't.
fn useOriginal(a: *App, d: *Document) void {
    const o = &d.edit.original;
    if (o.enabled) return;
    o.enabled = true;
    if (o.path.len == 0) if (a.originalMatch(d)) |m| a.useOriginalProfile(m.path);
    d.settleOriginal(a.io, &d.edit, false);
}

fn showFormatMenu(a: *App, at: Rect) void {
    const d = a.doc orelse return;
    var items: [std.enums.values(Format).len]c.FcMenuItem = undefined;
    for (std.enums.values(Format), &items) |f, *item| item.* = .{
        .title = f.title().ptr,
        .value = @tagName(f).ptr,
        .command = c.FC_CMD_ORIGINAL_FORMAT,
        .checked = d.edit.original.format == f,
    };
    c.fc_popup_menu(&items, items.len, at.x0, at.y1 + 4);
}
