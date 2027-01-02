//! The bar above the picture.
const std = @import("std");
const c = @import("c");
const ui_mod = @import("ui.zig");
const App = @import("../app/app.zig").App;
const app_mod = @import("../app/app.zig");
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const inset = ui_mod.inset;
const alpha = ui_mod.alpha;

pub fn toolbar(a: *App) void {
    const u = &a.ui;
    const bar = rect(0, 0, a.size.x, app_mod.toolbar_h);
    u.box(bar, theme.panel, 0);
    u.box(rect(0, app_mod.toolbar_h - 1, a.size.x, 1), theme.line, 0);
    const toggle = rect(12, 8, 30, 24);
    u.called(toggle, "Browser");
    if (u.button(toggle, "", .{})) a.toggleBrowser();
    const icon = inset(toggle, 6);
    const ink = if (a.browser.shown) theme.text else theme.dim;
    u.border(.{ .x0 = icon.x0, .x1 = icon.x1, .y0 = icon.y0 - 0.5, .y1 = icon.y1 + 0.5 }, ink, 2, 1);
    u.box(rect(icon.x0 + 1, icon.y0, 5, icon.height()), if (a.browser.shown) ink else alpha(ink, 0.35), 0);
    if (u.button(rect(48, 8, 64, 24), "Open…", .{})) c.fc_show_open_dialog();
    pageButtons(a);
    if (a.page == .print) return a.printButtons();
    if (a.inGrid()) return a.gridButtons();
    const d = a.doc orelse return;

    var short: [256]u8 = undefined;
    const name = u.shortened(&short, .strong, std.fs.path.basename(d.path), a.size.x - app_mod.inspector_w - 434 - 128);
    u.text(.strong, 128, 24, name, theme.text);
    var buf: [256]u8 = undefined;
    const i = d.source.info;
    const lens = std.mem.sliceTo(&i.lens, 0);
    // Files don't always say, least of all TIFFs.
    var out: std.Io.Writer = .fixed(&buf);
    out.print("{s}{s}{s}", .{ std.mem.sliceTo(&i.camera, 0), if (lens.len > 0) " · " else "", lens }) catch {};
    if (i.shutter > 0 and i.shutter < 0.6) out.print("   1/{d:.0} s", .{1 / i.shutter}) catch {} else if (i.shutter > 0) out.print("   {d:.1} s", .{i.shutter}) catch {};
    if (i.aperture > 0) out.print("   f/{d:.1}", .{i.aperture}) catch {};
    if (i.iso > 0) out.print("   ISO {d:.0}", .{i.iso}) catch {};
    const before = out.end;
    if (d.source.shrunk()) |was| out.print("   Shrunk from {d} × {d}", .{ was[0], was[1] }) catch {};
    const all = std.mem.trimStart(u8, out.buffered(), " ");
    const shrunk = std.mem.trimStart(u8, out.buffered()[before..], " ");
    const meta_x = 128 + u.textWidth(.strong, name) + 18;
    const end = a.size.x - app_mod.inspector_w;
    // Without the rest if there is only room for that.
    const meta = if (shrunk.len > 0 and meta_x + u.textWidth(.body, all) >= end - 438) shrunk else all;
    // It stays, unlike the notice on opening.
    if (i.incomplete) {
        u.text(.body, meta_x, 24, "Incomplete file", theme.accent);
    } else if (meta_x + u.textWidth(.body, meta) < end - 438) u.text(.body, meta_x, 24, meta, theme.dim);

    const zoom = std.fmt.bufPrint(buf[0..32], "{d:.0}%", .{a.zoom * 100}) catch "";
    u.label(rect(end - 296, 8, 54, 24), zoom, .body, theme.dim, .right);
    a.copyButtons(end - 422, true);
    if (u.button(rect(end - 232, 8, 40, 24), "Fit", .{})) a.command(c.FC_CMD_FIT);
    if (u.button(rect(end - 188, 8, 40, 24), "1:1", .{})) a.command(c.FC_CMD_ACTUAL);
    a.exportButton("Export…", true);
    if (u.button(rect(end - 144, 8, 70, 24), "Compare", .{ .on = a.split })) a.command(c.FC_CMD_SPLIT);
    if (u.button(rect(end - 70, 8, 58, 24), "Proof", .{ .on = a.proofing })) a.command(c.FC_CMD_PROOF);
}

pub fn copyButtons(a: *App, x: f32, can_paste: bool) void {
    if (a.ui.button(rect(x, 8, 60, 24), "Copy…", .{})) a.command(c.FC_CMD_COPY);
    if (a.ui.button(rect(x + 66, 8, 54, 24), "Paste", .{ .enabled = can_paste and a.copied != null })) a.command(c.FC_CMD_PASTE);
}

fn pageButtons(a: *App) void {
    const at = rect(a.size.x - app_mod.inspector_w + 14, 8, 186, 24);
    if (a.ui.segmented(at, &.{ "Grid", "Loupe", "Edit", "Print" }, @backingInt(a.page))) |i| a.setPage(@fromBackingInt(@intCast(i)));
}

pub fn exportButton(a: *App, name: []const u8, enabled: bool) void {
    const r = rect(a.size.x - 98, 8, 84, 24);
    if (a.batch) |b| {
        const stopping = b.cancel.load(.acquire);
        if (a.ui.button(r, if (stopping) "Stopping…" else "Stop", .{ .enabled = !stopping })) b.stop();
        return;
    }
    if (a.stitching) |j| {
        const stopping = j.progress.stopped.load(.monotonic);
        if (a.ui.button(r, if (stopping) "Stopping…" else "Stop", .{ .enabled = !stopping })) j.progress.stop();
        return;
    }
    if (a.pasting) |p| {
        if (a.ui.button(r, if (p.cancel) "Stopping…" else "Stop", .{ .enabled = !p.cancel })) p.cancel = true;
        return;
    }
    const busy = a.exporting != null;
    if (a.ui.button(r, if (busy) "Exporting…" else name, .{ .enabled = enabled and !busy })) a.command(c.FC_CMD_EXPORT);
}
