//! *Smart looks*.
const std = @import("std");
const c = @import("c");
const models = @import("../../platform/models.zig");
const finder = @import("../../pipeline/smart_looks/finder.zig");
const smart = @import("../../pipeline/smart_looks/looks.zig");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const Found = @import("../../pipeline/masks/found.zig").Found;
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const grey = ui_mod.grey;
const Rect = geo.Rect;
const Vec = geo.Vec;

/// Adds a look to the list, or selects it if it is there.
pub fn addLook(a: *App, d: *Document, look: smart.Look) void {
    if (!App.suits(d, .smart)) return;
    const s = &d.edit.smart;
    const target = look.target();
    const known = s.place(target);
    // The first one for it.
    a.flash_look = a.gradual and known == null;
    s.add(look.fresh());
    if (known) |where| s.tell(target, where);
    a.look = look;
    a.hidden_looks.remove(look);
    a.reveal(.smart);
    a.seekParts(d);
}

fn removeLook(a: *App, d: *Document, look: smart.Look) void {
    const s = &d.edit.smart;
    const i = s.find(look) orelse return;
    const target = look.target();
    // The next look doesn't have to search for it, unless it would be found better now.
    if (target != .faces and a.seen_parts.get(target) == null) if (s.place(target)) |where| if (!finder.isOutdated(target, where.where.model.slice())) {
        a.seen_parts.set(target, .{ .found = .{ .place = where, .share = shareOf(where.where) } });
    };
    s.remove(look);
    a.hidden_looks.remove(look);
    a.look = if (s.len == 0) null else s.items[@min(i, s.len - 1)].look();
}

/// The look to choose people for, if there are several.
fn crowdedLook(a: *const App) ?*smart.Item {
    const d = a.doc orelse return null;
    const s = &d.edit.smart;
    const i = s.find(a.look orelse return null) orelse return null;
    return if (s.items[i].who() == null) null else &s.items[i];
}

fn chooseAll(a: *App, item: *smart.Item, on: bool) void {
    var those = item.who().?.*;
    for (those.people[0..those.len]) |*p| p.off = !on;
    item.choose(a.gpa, those) catch a.notify("Not enough memory to choose them", .{});
}

/// Turns the selected look on or off for whom is clicked.
pub fn peoplePane(a: *App, v: Rect, who: ui_mod.Id) void {
    const u = &a.ui;
    const item = crowdedLook(a) orelse return a.setTool(.view);
    const those = item.who().?;
    const on = personAt(a, item, u.mouse);
    if (u.hot(v, who)) u.cursor = if (on != null) c.FC_CURSOR_HAND else c.FC_CURSOR_ARROW;
    if (u.grab(v, who)) if (on) |i| {
        var new = those.*;
        new.people[i].off = !new.people[i].off;
        item.choose(a.gpa, new) catch a.notify("Not enough memory to choose them", .{});
    };
    for (item.who().?.slice(), 0..) |p, i| {
        const at = a.sourceToScreen(.{ .x = p.x, .y = p.y });
        const r: f32 = if (on == i) 9 else 7;
        u.box(rect(at.x - r - 1.5, at.y - r - 1.5, 2 * r + 3, 2 * r + 3), .{ 0, 0, 0, 0.6 }, r + 1.5);
        u.box(rect(at.x - r, at.y - r, 2 * r, 2 * r), grey(0.97), r);
        u.box(rect(at.x - r + 2, at.y - r + 2, 2 * r - 4, 2 * r - 4), if (p.off) grey(0.15) else theme.accent, r - 2);
    }
}

/// By their dot first, as somebody may be nearly hidden.
fn personAt(a: *const App, item: *const smart.Item, mouse: Vec) ?usize {
    const those = item.who().?;
    var best: ?usize = null;
    var nearest: f32 = 14;
    for (those.slice(), 0..) |p, i| {
        const away = masks.length(masks.sub(a.sourceToScreen(.{ .x = p.x, .y = p.y }), mouse));
        if (away < nearest) {
            nearest = away;
            best = i;
        }
    }
    return best orelse those.at(item.found(), a.sourceAt(mouse));
}

/// Shows in red for a moment what was found, so that it is clear at once whether it is in
/// the right place.
pub fn flashLook(a: *App) void {
    if (!a.flash_look) return;
    a.flash_look = false;
    a.look_red_until = a.milliseconds() + 900;
    c.fc_request_redraw_in(0.95);
}

fn lookToMask(a: *App, d: *Document, i: usize) void {
    const m = d.edit.smart.items[i].mask(App.inColor(d)) orelse return;
    const at = d.edit.masks.append(m) orelse return a.notify("{d} masks is the most a picture can have", .{masks.most});
    removeLook(a, d, d.edit.smart.items[i].look());
    a.selectMask(at);
    a.reveal(.masks);
}

fn showLookMenu(d: *const Document, at: Rect) void {
    var items: [smart.Look.all.len]c.FcMenuItem = undefined;
    var n: usize = 0;
    for (smart.Look.all) |look| {
        if (!look.suits(App.inColor(d))) continue;
        items[n] = .{ .title = look.name().ptr, .group = look.part().title().ptr, .value = @tagName(look).ptr, .command = c.FC_CMD_SMART_LOOK, .checked = d.edit.smart.find(look) != null };
        n += 1;
    }
    c.fc_popup_menu(&items, n, at.x0, at.y1 + 4);
}

pub fn smartSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.smart;
    const top = col.row(24);
    if (u.button(top, "+ Add look ▾", .{})) showLookMenu(d, top);
    if (s.len == 0) return u.label(col.row(20), "Ready-made looks for the sky and for people", .body, theme.dim, .left);
    col.y += 6;
    if (a.look == null or s.find(a.look.?) == null) a.look = s.items[0].look();
    var remove = false;
    for (s.slice()) |*item| {
        const look = item.look();
        const row = col.row(24);
        const chosen = a.look == look;
        const who = ui_mod.id("look") +% @backingInt(look);
        u.explain(row, "Look");
        if (chosen) {
            const close = rect(row.x1 - 48, row.y0, 24, 24);
            u.explain(close, "Remove look");
            u.note(.{ .kind = .button, .name = "Remove look", .at = close });
            if (u.grab(close, ui_mod.id("remove look"))) remove = true;
        }
        const eye = rect(row.x1 - 24, row.y0, 24, 24);
        if (!u.hovering(eye) and u.grab(row, who)) a.look = look;
        const over = u.hot(row, who);
        const behind = if (chosen) theme.control_hot else if (over) theme.control else theme.panel;
        if (chosen or over) u.box(row, behind, 4);
        a.eyeButton(eye, .{ .look = look }, behind);
        const name = look.title();
        u.note(.{ .kind = .row, .name = name, .at = rect(row.x0, row.y0, row.width() - 48, row.height()), .on = chosen });
        const does = look.suits(App.inColor(d)) and !a.hidden_looks.contains(look);
        u.label(.{ .x0 = row.x0 + 8, .y0 = row.y0, .x1 = row.x1, .y1 = row.y1 }, name, .body, if (!does) theme.faint else if (chosen) theme.text else theme.dim, .left);
        if (chosen) u.label(rect(row.x1 - 48, row.y0, 24, 24), "×", .strong, theme.dim, .center);
    }
    if (remove) return removeLook(a, d, a.look.?);
    col.y += 6;
    const i = s.find(a.look.?) orelse return;
    const item = &s.items[i];
    const target = item.look().target();
    if (!item.isFound()) return partState(a, col, target);
    if (!item.look().suits(App.inColor(d))) u.label(col.row(20), "Only for color, so without effect here", .body, theme.dim, .left);
    _ = u.slider(col.row(24), "Amount", item.amount(), .{ .min = 0, .max = 1, .default = smart.usual_amount, .scale = 100, .decimals = 0, .unit = "%" });
    switch (item.*) {
        .darker_background => |*b| if (App.inColor(d)) {
            _ = u.slider(col.row(24), "Fade color", &b.fade, .{ .min = 0, .max = 1, .default = @TypeOf(b.*).usual_fade, .scale = 100, .decimals = 0, .unit = "%" });
        },
        else => {},
    }
    col.y += 2;
    if (item.who() != null) {
        const choosing = a.tool == .people;
        const row = col.row(24);
        const choices = Column.cells(row, 3);
        if (u.button(if (choosing) choices[0] else row, if (choosing) "Done" else if (target == .people) "Choose people" else "Choose faces", .{ .on = choosing })) a.setTool(if (choosing) .view else .people);
        if (choosing) {
            if (u.button(choices[1], "Everyone", .{})) chooseAll(a, item, true);
            if (u.button(choices[2], "No one", .{})) chooseAll(a, item, false);
        }
        col.y += 6;
    }
    const more = Column.cells(col.row(24), 2);
    if (u.button(more[0], "Show mask", .{ .on = a.look_red })) a.look_red = !a.look_red;
    if (u.button(more[1], "Turn into mask", .{ .enabled = item.mask(App.inColor(d)) != null })) return lookToMask(a, d, i);
    var buf: [128]u8 = undefined;
    const where = item.found();
    const id = where.model.slice();
    const last = col.row(20);
    const what = switch (target) {
        .sky => "Sky",
        .people => "People",
        // Those of them in which it was found.
        else => "Faces",
    };
    u.label(last, (if (item.who()) |w|
        std.fmt.bufPrint(&buf, "{s}: {d} of {d}", .{ what, w.chosen(), w.len })
    else
        std.fmt.bufPrint(&buf, "{s}: {d:.0}% of the picture", .{ what, 100 * shareOf(where) })) catch "", .body, theme.dim, .left);
    var by: [64]u8 = undefined;
    if (id.len > 0) u.label(last, finder.nameOf(&by, id) orelse id, .body, theme.dim, .right);
}

/// Why the looks do nothing yet, and what to do about it.
fn partState(a: *App, col: *Column, target: smart.Target) void {
    const u = &a.ui;
    var buf: [128]u8 = undefined;
    if (finder.model(target)) |model| if (!models.ready[model]) {
        const state = c.fc_model_state(@intCast(model));
        if (state.loading) {
            u.label(col.row(20), std.fmt.bufPrint(&buf, "Downloading the model: {d:.0}%", .{100 * state.share}) catch "", .body, theme.dim, .left);
            if (u.button(col.row(24), "Stop", .{})) c.fc_model_stop(@intCast(model));
            return;
        }
        u.label(col.row(20), if (state.problem[0] != 0) "The download failed" else std.fmt.bufPrint(&buf, "Finding {s} needs an AI model", .{target.name()}) catch "", .body, theme.dim, .left);
        const size = @as(f64, @floatFromInt(models.about(model).size)) / 1e6;
        if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Download {s}, {d:.0} MB", .{ models.about(model).name, size }) catch "", .{})) c.fc_model_download(@intCast(model));
        return;
    };
    const what = target.name();
    const now = a.seen_parts.get(target) orelse return u.label(col.row(20), std.fmt.bufPrint(&buf, "Looking for {s}…", .{what}) catch "", .body, theme.dim, .left);
    u.label(col.row(20), switch (now) {
        .found => "",
        .none => std.fmt.bufPrint(&buf, "No {s} found, so without effect", .{if (target == .sky) "sky" else what}) catch "",
        .dark => "Too dark to find the sky",
        .failed => std.fmt.bufPrint(&buf, "The search for {s} failed", .{what}) catch "",
    }, .body, theme.dim, .left);
    if (u.button(col.row(24), "Look again", .{})) a.forgetMisses();
}

/// How much of its map a place covers. It is asked for the same one over and over.
fn shareOf(where: Found) f32 {
    const known = struct {
        var text: []const u8 = "";
        var share: f32 = 0;
    };
    if (known.text.ptr != where.map.text.ptr) {
        var sum: f64 = 0;
        const data = where.map.values().data;
        for (data) |v| sum += @floatFromInt(v);
        known.share = @floatCast(sum / 65535 / @as(f64, @floatFromInt(@max(1, data.len))));
        known.text = where.map.text;
    }
    return known.share;
}
