//! The side panel: its sections, their headings, and the order they are in.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const document = @import("../document/document.zig");
const panels = @import("panels.zig");
const settings = @import("../document/settings.zig");
const tips = @import("tips.zig");
const color_scopes = @import("../pipeline/analysis/color_scopes.zig");
const modes = @import("../document/modes.zig");
const editing = @import("../document/edits/edit.zig");
const App = @import("../app/app.zig").App;
const app_mod = @import("../app/app.zig");
const Column = @import("column.zig").Column;
const Document = document.Document;
const Section = settings.Section;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Rect = geo.Rect;
const heading_h = App.heading_h;

pub fn inspector(a: *App) void {
    const u = &a.ui;
    const x = a.size.x - app_mod.inspector_w;
    const panel: Rect = .{ .x0 = x, .y0 = app_mod.toolbar_h, .x1 = a.size.x, .y1 = a.size.y };
    u.box(panel, theme.panel, 0);
    u.box(rect(x, 0, 1, a.size.y), theme.line, 0);

    var top: Column = .{ .x = x + 14, .w = app_mod.inspector_w - 28, .y = app_mod.toolbar_h + 12 };
    u.tips = &tips.top;
    defer u.tips = &.{};
    // Those of color are for pictures in color only.
    const scopes: color_scopes.Shown = if (a.doc != null and App.inColor(a.doc.?)) a.scopes_shown else .{ .wave = .grey, .vectors = false };
    if (scopes.vectors) {
        const r = top.row(184);
        u.explain(r, "Vectorscope");
        a.drawVectorscope(r);
    } else {
        if (a.doc != null and App.inColor(a.doc.?)) {
            // A line above it for the name.
            const line = top.row(18);
            u.box(.{ .x0 = line.x0, .y0 = line.y0, .x1 = line.x1, .y1 = line.y1 + 10 }, theme.well, 4);
            a.measuredIn(.{ .x = line.x0 + 8, .y = line.y0 + 11 });
        }
        const histogram = top.row(84);
        u.explain(histogram, "Histogram");
        a.drawHistogram(histogram);
        // In color it is next to the other buttons.
        if (a.doc != null and !App.inColor(a.doc.?)) a.areaButton(rect(histogram.x1 - 42, histogram.y0 + 5, 24, 20));
    }
    top.y += 8;
    const waveform = top.row(124);
    u.explain(waveform, switch (scopes.wave) {
        .parade => "Parade",
        .rgb => "RGB",
        .grey => "Waveform",
    });
    if (scopes.wave == .grey) a.drawWaveform(waveform) else a.drawColorWave(waveform, scopes.wave == .parade);
    if (a.doc != null and App.inColor(a.doc.?)) {
        top.y += 8;
        a.scopeButtons(top.row(24));
    }
    top.y += 12;
    u.box(rect(x, top.y, app_mod.inspector_w, 1), theme.line, 0);

    const d = a.doc orelse return;
    top.y += 9;
    if (a.proofing) {
        a.paperControls(&top, d);
        top.y += 9;
        u.box(rect(x, top.y, app_mod.inspector_w, 1), theme.line, 0);
        top.y += 9;
    }
    a.versionButtons(top.row(24));
    top.y += 8;
    modeButtons(a, &top, d);
    u.box(rect(x, top.y, app_mod.inspector_w, 1), theme.line, 0);
    // The scopes stay put; the controls scroll if the window is short.
    const body: Rect = .{ .x0 = x, .y0 = top.y + 1, .x1 = a.size.x, .y1 = a.size.y };
    u.clip = body;
    defer u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };
    if (u.hovering(body)) a.inspector_scroll -= u.in.scroll.y;
    var col: Column = .{ .x = top.x, .w = top.w, .y = body.y0 - a.inspector_scroll };
    // Where a section can be dropped: above each one, and at the end.
    var gaps: [panels.count + 1]f32 = undefined;
    for (a.panels.order, gaps[0..panels.count]) |s, *gap| {
        gap.* = col.y;
        // A scanner evens out its own light, and its lens has no profile.
        if (d.source.sensor() == .scan and (s == .flat or s == .lens)) continue;
        // Nor does an ordinary TIFF have photosites to even out.
        if (d.source.sensor() == .finished and s == .flat) continue;
        if (!s.suits(d.edit.medium)) continue;
        u.tips = tips.of(s, d.edit.medium);
        u.inGroup(s.titleFor(d.edit.medium));
        const open_before = !a.panels.collapsed.contains(s);
        heading(a, &col, s, d);
        if (open_before) {
            switch (s) {
                .source => a.sourceSection(&col, d),
                .flat => a.flatSection(&col, d),
                .film => a.filmSection(&col, d),
                .lens => a.lensSection(&col, d),
                .original => a.originalSection(&col, d),
                .frame => a.frameSection(&col, d),
                .perspective => a.perspectiveSection(&col, d),
                .grade => a.gradeSection(&col, d),
                .curve => a.curveSection(&col, d),
                .film_look => a.filmLookSection(&col, d),
                .slices => a.slicesSection(&col, d),
                .toning => a.toningSection(&col, d),
                .presence => a.presenceSection(&col, d),
                .detail => a.detailSection(&col, d),
                .vignette => a.vignetteSection(&col, d),
                .hdr => a.hdrSection(&col, d),
                .noise => a.noiseSection(&col, d),
                .defects => a.defectsSection(&col, d),
                .heal => a.healSection(&col, d),
                .smart => a.smartSection(&col, d),
                .masks => a.masksSection(&col, d),
                .info => {},
            }
            col.y += 8;
        }
        u.box(rect(col.x, col.y, col.w, 1), theme.line, 0);
        col.y += 1;
    }
    u.inGroup("");
    gaps[panels.count] = col.y;
    // Where the controls end, measured before anything below moves the
    // scroll: `col.y` is where they were drawn this frame.
    const end = col.y + a.inspector_scroll;
    moveSection(a, body, &gaps);
    if (a.reveal_section) |s| {
        a.reveal_section = null;
        const y = gaps[std.mem.findScalar(Section, &a.panels.order, s).?];
        if (y < body.y0 or y > body.y1 - 300) {
            a.inspector_scroll += y - body.y0;
            c.fc_request_redraw_in(0); // it is drawn there only then
        }
    }
    const overflow = @max(0, end + 12 - body.y0 - body.height());
    a.inspector_scroll = std.math.clamp(a.inspector_scroll, 0, overflow);
}

/// Film or digital, and in color or not: only what the file can be.
fn modeButtons(a: *App, top: *Column, d: *const Document) void {
    const u = &a.ui;
    const now = modes.of(if (a.switching) |t| t.to else d.edit.medium);
    const in_color = now.channels == .three;
    const origins = d.allows(.digital);
    const colors = d.allows(.color_film);
    if (!origins and !colors) return;
    const row = top.row(26);
    const both = origins and colors;
    const middle = row.x0 + @round((row.width() - 8) * 0.42);
    if (origins) {
        const at: Rect = .{ .x0 = row.x0, .y0 = row.y0, .x1 = if (both) middle else row.x1, .y1 = row.y1 };
        if (u.segmented(at, &.{ "Film", "Digital" }, @intFromBool(!now.film))) |i| setMedium(a, modes.find(i == 0, in_color));
    }
    if (colors) {
        const at: Rect = .{ .x0 = if (both) middle + 8 else row.x0, .y0 = row.y0, .x1 = row.x1, .y1 = row.y1 };
        if (u.segmented(at, &.{ "Monochrome", "Color" }, @intFromBool(in_color))) |i| setMedium(a, modes.find(now.film, i == 1));
    }
    top.y += 8;
}

/// Click to collapse or expand, drag to reorder.
fn setMedium(a: *App, to: editing.Medium) void {
    const d = a.doc orelse return;
    if (a.switching == null and d.edit.medium == to) return;
    // Script runs have nobody to show the progress to.
    if (!a.gradual) return setMediumNow(a, to);
    a.switching = .{ .to = to };
    c.fc_request_redraw_in(0);
}

/// First show the progress, then prepare, then switch, each before a redraw.
pub fn stepSwitch(a: *App) void {
    const t = if (a.switching) |*t| t else return;
    const d = a.doc orelse {
        a.switching = null;
        return;
    };
    c.fc_request_redraw_in(0);
    const prepared = t.prepared orelse {
        t.prepared = false;
        return;
    };
    if (!prepared) {
        d.prepare(t.to);
        t.prepared = true;
        return;
    }
    const to = t.to;
    a.switching = null;
    setMediumNow(a, to);
    a.commit();
}

fn setMediumNow(a: *App, to: editing.Medium) void {
    const d = a.doc.?;
    if (d.edit.medium == to) return;
    // Tools that are going away, or mean something else.
    switch (a.tool) {
        .pick_base, .pick_white, .pick_wb, .chart => a.setTool(.view),
        else => {},
    }
    if (modes.of(to).channels == .three) {
        a.setTool(.view);
        a.mask = null;
    }
    const frame = d.edit.geometry;
    d.setMedium(&d.edit, to);
    a.afterReplacing(frame);
}

fn heading(a: *App, col: *Column, s: Section, d: *Document) void {
    const u = &a.ui;
    const r = col.row(heading_h);
    const is_open = !a.panels.collapsed.contains(s);
    const spots = headingSpots(r);
    const handle = spots.handle;
    a.eyeButton(spots.eye, .{ .section = s }, theme.panel);
    if (resetButton(a, spots.reset, s, d)) a.resetTool(s);
    u.tell(handle, tips.about(s, d.edit.medium), "");
    u.note(.{ .kind = .section, .name = s.titleFor(d.edit.medium), .at = handle, .on = is_open });
    const who = ui_mod.id("section") +% @as(u64, @backingInt(s));
    if (u.grab(handle, who)) {
        a.held_section = s;
        a.moving_section = false;
        a.drag_mouse = u.mouse;
    }
    if (a.held_section == s and u.active == who) {
        if (@abs(u.mouse.y - a.drag_mouse.y) > 5) a.moving_section = true;
        if (u.in.released and !a.moving_section) {
            a.panels.collapsed.toggle(s);
            a.held_section = null;
            a.savePanels();
        }
    }
    const moving = a.held_section == s and a.moving_section;
    const hot = u.hot(handle, who);
    a.headingLook(r, s.titleFor(d.edit.medium), .{
        .open = is_open,
        .hot = hot,
        .ink = if (moving or a.hidden.contains(s)) theme.faint else theme.text,
        .dot = settings.differs(s, &d.edit, d.origin()),
    });
}

/// Where the buttons of a heading are, and what is left to click.
pub fn headingSpots(r: Rect) struct { handle: Rect, reset: Rect, eye: Rect } {
    const eye = rect(r.x1 - 24, r.y0 + 7, 24, 22);
    const reset = rect(eye.x0 - 24, eye.y0, 24, 22);
    return .{ .handle = .{ .x0 = r.x0, .y0 = r.y0, .x1 = reset.x0 - 4, .y1 = r.y1 }, .reset = reset, .eye = eye };
}

pub fn headingLook(a: *App, r: Rect, title: []const u8, look: struct { open: bool, hot: bool, ink: ui_mod.Color, dot: bool }) void {
    const u = &a.ui;
    const x = r.x0 + 4;
    const y = (r.y0 + r.y1) / 2;
    const arrow = if (look.hot) theme.text else theme.dim;
    if (look.open) {
        u.line(.{ .x = x - 3.5, .y = y - 2 }, .{ .x = x, .y = y + 2 }, arrow, 1.5);
        u.line(.{ .x = x, .y = y + 2 }, .{ .x = x + 3.5, .y = y - 2 }, arrow, 1.5);
    } else {
        u.line(.{ .x = x - 2, .y = y - 3.5 }, .{ .x = x + 2, .y = y }, arrow, 1.5);
        u.line(.{ .x = x + 2, .y = y }, .{ .x = x - 2, .y = y + 3.5 }, arrow, 1.5);
    }
    var label = r;
    label.x0 += 16;
    u.label(label, title, .strong, look.ink, .left);
    // A collapsed section still says that it changes the picture.
    if (!look.open and look.dot) u.box(rect(headingSpots(r).reset.x0 - 12, y - 3, 6, 6), theme.accent, 3);
}

/// Faint while there is nothing to set back.
fn resetButton(a: *App, r: Rect, s: Section, d: *const Document) bool {
    const enabled = settings.differs(s, &d.edit, &d.withReset(s));
    return a.resetMark(r, ui_mod.id("reset") +% @as(u64, @backingInt(s)), tips.reset(s, d.edit.medium), enabled);
}

pub fn resetMark(a: *App, r: Rect, who: ui_mod.Id, tip: ui_mod.Tip, enabled: bool) bool {
    const u = &a.ui;
    u.tell(r, tip.text, tip.keys);
    u.note(.{ .kind = .button, .name = tip.name, .at = r, .enabled = enabled });
    const over = enabled and u.hot(r, who);
    // Taken even if there is nothing to do, so as not to press what is behind.
    _ = u.grab(r, who);
    u.label(r, "↺", .strong, if (!enabled) theme.line else if (over) theme.text else theme.dim, .center);
    return over and u.active == who and u.in.released;
}

/// Set a tool back to how it was before anything was done with it.
pub fn resetTool(a: *App, s: Section) void {
    const d = a.doc orelse return;
    switch (s) {
        // Levels that were measured in this light are measured again.
        .flat => return a.useFlat(d.origin().flat),
        .perspective => {
            a.guide_count = 0;
            return a.setTilt(.{});
        },
        .source => if (a.tool == .pick_wb or a.tool == .chart) a.setTool(.view),
        .curve => a.curve_point = null,
        .heal => a.selectHeal(null),
        .masks => {
            if (a.onMask()) a.setTool(.view);
            a.mask = null;
            a.renaming = null;
        },
        else => {},
    }
    d.edit = d.withReset(s);
}

/// Show where the held section would go, and put it there on release.
fn moveSection(a: *App, body: Rect, gaps: *const [panels.count + 1]f32) void {
    const u = &a.ui;
    const s = a.held_section orelse return;
    if (!u.down and !u.in.released) a.held_section = null;
    if (!a.moving_section) return;
    u.cursor = c.FC_CURSOR_GRAB;
    // Keep going when held near the top or bottom of a panel that scrolls.
    const edge = 30;
    if (u.in.delta.y != 0) {
        if (u.mouse.y < body.y0 + edge) a.inspector_scroll -= 12;
        if (u.mouse.y > body.y1 - edge) a.inspector_scroll += 12;
    }
    var gap: usize = 0;
    for (gaps, 0..) |y, i| if (@abs(y - u.mouse.y) < @abs(gaps[gap] - u.mouse.y)) {
        gap = i;
    };
    if (u.in.released) {
        a.panels.move(s, gap);
        a.held_section = null;
        a.savePanels();
        return;
    }
    const y = std.math.clamp(gaps[gap] - 1, body.y0 + 1, body.y1 - 3);
    u.box(rect(body.x0 + 8, y - 1, body.width() - 16, 3), theme.accent, 1.5);
    const tag = rect(body.x0 + 14, u.mouse.y - 14, body.width() - 28, 28);
    u.box(tag, theme.control_hot, 5);
    u.label(.{ .x0 = tag.x0 + 16, .y0 = tag.y0, .x1 = tag.x1, .y1 = tag.y1 }, s.titleFor(if (a.doc) |d| d.edit.medium else .film), .strong, theme.text, .left);
}

pub fn savePanels(a: *App) void {
    var buf: [320]u8 = undefined;
    c.fc_set_setting("panels", a.panels.format(&buf).ptr);
}
