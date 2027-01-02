//! What goes where in the window, page by page.
const std = @import("std");
const c = @import("c");
const ui_mod = @import("ui.zig");
const browser = @import("browser/browser.zig");
const clipboard = @import("clipboard.zig");
const process_form = @import("process_form.zig");
const preferences = @import("../app/preferences.zig");
const App = @import("../app/app.zig").App;
const app_mod = @import("../app/app.zig");
const theme = ui_mod.theme;
const rect = ui_mod.rect;

/// Above the grid.
const search_h = 35;

pub fn layout(a: *App, in: ui_mod.Input) void {
    const u = &a.ui;
    if (a.bare) return bareLayout(a, in);
    a.renaming_shown = false;
    // Scrolled or switched away: keep what was typed so far.
    defer if (!a.renaming_shown) c.fc_end_text();
    // The dialog has the mouse to itself.
    const mouse = u.mouse;
    const choosing: ?*clipboard.Form = if (a.form) |*f| f else null;
    if (a.scope_menu and !a.hasScopeMenu()) a.scope_menu = false;
    const over_menu = a.scope_menu and !a.asking() and !a.show_keys and a.scopeMenuAt().contains(mouse);
    const covered = a.asking() or a.show_keys or over_menu;
    if (covered) u.mouse = .{ .x = -1, .y = -1 };
    defer u.mouse = mouse;
    u.begin(if (covered) .{} else in);
    a.releaseEye();
    const opening = a.openingNow();
    a.browser.tick();
    // A second way to spend every core would only slow opening down.
    a.browser.refine = a.page != .edit and a.loader == null and a.batch == null and a.stitching == null and a.exporting == null and a.pasting == null and !a.print.busy();
    var action: ?browser.Action = null;
    if (a.page == .print) {
        a.printPane();
    } else if (a.inGrid()) {
        const v = a.viewer();
        const bar = rect(v.x0, v.y0, v.width(), search_h);
        action = a.browser.gridPane(u, .{ .x0 = v.x0, .y0 = bar.y1, .x1 = v.x1, .y1 = v.y1 });
        a.searchBar(bar);
    } else {
        a.updateFit();
        if (a.doc != null) a.viewerPane() else emptyState(a, opening);
    }
    if (a.solo) {
        soloStatus(a, opening);
        keysPane(a, in);
        return u.end();
    }
    a.drawAxis();
    a.show_axis = false; // unless the inspector says so again
    a.toolbar();
    a.statusBar(opening);
    if (a.page == .edit) a.inspector();
    if (a.page == .print) a.printPanel();
    if (a.browser.shown) if (a.browser.pane(u, .{ .x0 = 0, .y0 = app_mod.toolbar_h, .x1 = browser.width, .y1 = a.size.y }, switch (a.page) {
        .grid => .none,
        .print => .pick,
        .loupe, .edit => .open,
    }, opening)) |from_pane| {
        action = from_pane;
    };
    if (a.scope_menu) {
        if (over_menu) {
            u.mouse = mouse;
            u.in = in;
            u.cursor = c.FC_CURSOR_ARROW;
        }
        a.scopeMenu();
    }
    if (choosing) |form| {
        u.mouse = mouse;
        u.in = in;
        u.cursor = c.FC_CURSOR_ARROW;
        const answer = clipboard.dialog(u, a.size, form);
        a.renaming_shown = form.typing;
        if (answer) |yes| {
            a.renaming_shown = false;
            a.answerForm(yes);
        }
    }
    if (a.making) |*form| if (a.doc) |d| {
        u.mouse = mouse;
        u.in = in;
        u.cursor = c.FC_CURSOR_ARROW;
        const answer = process_form.dialog(u, a.size, form, &d.source.info);
        a.renaming_shown = form.typing;
        if (answer) |is| {
            a.renaming_shown = false;
            switch (is) {
                .yes => a.answerProcess(true),
                .cancel => a.answerProcess(false),
                .matrix => a.showMatrixMenu(d, form),
            }
        }
    } else {
        a.making = null;
    };
    showTip(a);
    keysPane(a, in);
    u.end();
    if (action) |what| switch (what) {
        .open => |path| a.open(path),
        .look => |path| {
            a.browser.select(path);
            a.setPage(.loupe);
        },
        .rate => |r| a.rate(r.item, r.rating),
        .choose_folder => a.chooseFolder(),
        .folder_menu => |at| a.showFolderMenu(at),
        .menu => |i| a.showItemMenu(i, mouse),
    };
}

/// The window on the other screen. The controls and messages are beside it.
fn bareLayout(a: *App, in: ui_mod.Input) void {
    const u = &a.ui;
    const mouse = u.mouse;
    const covered = a.asking() or a.show_keys;
    if (covered) u.mouse = .{ .x = -1, .y = -1 };
    defer u.mouse = mouse;
    // Scripts ask for the controls of the program's window.
    const record = u.record;
    u.record = null;
    defer u.record = record;
    u.begin(if (covered) .{} else in);
    if (a.doc != null and !a.inGrid()) {
        a.updateFit();
        a.viewerPane();
    }
    u.end();
}

fn keysPane(a: *App, in: ui_mod.Input) void {
    if (!a.show_keys) return;
    a.ui.in = in;
    a.ui.cursor = c.FC_CURSOR_ARROW;
    a.keys.draw(&a.ui, a.size, switch (a.page) {
        .grid, .print => .grid,
        .loupe => .loupe,
        .edit => switch (a.tool) {
            .view => null,
            .area, .people => .view,
            .crop, .guide => .frame,
            .pick_base, .pick_white, .pick_wb, .chart => .film,
            .heal => .heal,
            .mask, .pick_tone, .pick_color => .masks,
            .strip => .film,
        },
    });
}

pub fn toggleKeys(a: *App) void {
    if (a.asking() or a.info != null) return;
    a.show_keys = !a.show_keys;
    a.keys.scroll = 0;
    a.keys.panel = preferences.colorPanel().on;
}

/// Say what is under the pointer once it has rested there, or at once if
/// another tooltip was there just now.
fn showTip(a: *App) void {
    const u = &a.ui;
    const t = &a.tip;
    const now = a.milliseconds();
    const delay = 700;
    defer t.shown = t.at != null and !t.gone and now - t.since >= delay;
    const tip = u.tip orelse {
        if (t.shown) t.hidden_at = now;
        t.at = null;
        return;
    };
    if (t.at == null or !std.meta.eql(t.at.?, tip.at)) {
        const at_once = t.shown or now - t.hidden_at < 300;
        t.* = .{ .at = tip.at, .since = if (at_once) now - delay else now };
        if (!at_once) c.fc_request_redraw_in((delay + 20.0) / 1000.0);
    }
    if (u.down or u.in.scroll.y != 0) t.gone = true;
    if (t.gone or now - t.since < delay) return;
    // Beside the panel, where it hides none of the controls.
    u.tooltip(tip.text, tip.keys, a.size.x - app_mod.inspector_w - 8, tip.at.y0 - 4, app_mod.toolbar_h + 8, a.size.y - 36);
}

/// What can't wait until the status bar is back.
fn soloStatus(a: *App, opening: ?browser.Browser.Opening) void {
    const u = &a.ui;
    const text = if (opening) |o| o.text else if (a.message[0] != 0) std.mem.sliceTo(&a.message, 0) else if (a.notice[0] != 0) std.mem.sliceTo(&a.notice, 0) else return;
    const w = u.textWidth(.body, text) + 28;
    const r = rect((a.size.x - w) / 2, a.size.y - 52, w, 28);
    u.box(r, .{ 0, 0, 0, 0.7 }, 14);
    u.label(r, text, .body, theme.text, .center);
    if (opening) |o| u.progress(rect(r.x0 + 14, r.y1 - 4, r.width() - 28, 2), o.share, o.phase);
}

fn emptyState(a: *App, opening: ?browser.Browser.Opening) void {
    const u = &a.ui;
    const v = a.viewer();
    u.box(v, theme.viewer, 0);
    const m = v.center();
    const loading = opening != null;
    const failed = !loading and a.message[0] != 0;
    u.label(rect(v.x0, m.y - 60, v.width(), 30), if (opening) |o| o.text else if (failed) "Could not open the file" else "Open a picture", .title, theme.text, .center);
    const hint = if (failed) std.mem.sliceTo(&a.message, 0) else if (loading) "" else "Drop a RAW or TIFF file here";
    u.label(rect(v.x0, m.y - 24, v.width(), 20), hint, .body, theme.dim, .center);
    if (!loading and u.button(rect(m.x - 55, m.y + 12, 110, 28), "Open…", .{})) c.fc_show_open_dialog();
}
