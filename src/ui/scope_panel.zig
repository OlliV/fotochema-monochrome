//! The scopes above the tools, and the area they measure.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const document = @import("../document/document.zig");
const masks = @import("../pipeline/masks/masks.zig");
const tips = @import("tips.zig");
const Vignette = @import("../pipeline/tone/vignette.zig").Vignette;
const fwg = @import("../core/color_science/fwg.zig");
const color_scopes = @import("../pipeline/analysis/color_scopes.zig");
const App = @import("../app/app.zig").App;
const draw = @import("drawing.zig");
const status = @import("status_bar.zig");
const View = @import("../core/geometry/warp.zig").View;
const Document = document.Document;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const inset = ui_mod.inset;
const grey = ui_mod.grey;
const Rect = geo.Rect;
const Vec = geo.Vec;

pub fn refreshTraces(a: *App, d: *const Document, view: View, area: Rect, vignette: Vignette) void {
    const choice = a.scopes_shown;
    if (!a.traces_stale or choice.wave == .grey and !choice.vectors) return;
    const done = d.finished() orelse return;
    const Traces = color_scopes.Traces;
    if (a.traces == null) a.traces = a.gpa.create(Traces) catch return a.notify("Not enough memory for the scopes", .{});
    const t = a.traces.?;
    t.update(done, view, area, vignette, choice);
    if (choice.wave != .grey) c.fc_upload_scope(c.FC_SCOPE_WAVE, &t.wave[0], Traces.wave_w, Traces.wave_h);
    if (choice.vectors) c.fc_upload_scope(c.FC_SCOPE_VECTORS, &t.vectors[0], Traces.side, Traces.side);
    a.traces_stale = false;
}

pub fn measureIn(a: *App, gamut: fwg.Gamut) void {
    if (a.measured_colors == gamut) return;
    a.measured_colors = gamut;
    c.fc_request_redraw_in(0);
}

pub fn showScopes(a: *App, choice: color_scopes.Shown) void {
    if (std.meta.eql(a.scopes_shown, choice)) return;
    a.scopes_shown = choice;
    a.traces_stale = true;
    c.fc_request_redraw_in(0);
}

fn chooseScopes(a: *App, choice: color_scopes.Shown) void {
    var buf: [32]u8 = undefined;
    c.fc_set_setting("scopes", choice.format(&buf).ptr);
    a.showScopes(choice);
}

/// What the scopes measure in a frame, unless that is all of the crop.
pub fn measuredArea(a: *const App, g: geo.Geometry) ?Rect {
    if (a.page != .edit) return null;
    const m = a.measured orelse return null;
    return g.carried(m.box, m.in).overlap(g.crop);
}

pub fn forgetArea(a: *App) void {
    a.measured = null;
    a.area_drag = null;
}

pub fn toggleArea(a: *App) void {
    if (a.tool != .area) return a.setTool(.area);
    a.forgetArea();
    a.setTool(.view);
}

/// Drag a box for the scopes to measure, or move the one there is.
pub fn areaPane(a: *App, v: Rect, who: ui_mod.Id) void {
    const u = &a.ui;
    const g = a.shown(a.doc.?).geometry;
    const at = a.toFrame(u.mouse);
    const box = a.measuredArea(g);
    const over = if (box) |b| b.contains(at) else false;
    if (u.hot(v, who)) {
        const moving = if (a.area_drag) |drag| drag.box != null else false;
        u.cursor = if (moving) c.FC_CURSOR_GRAB else if (over and a.area_drag == null) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;
    }
    if (u.grab(v, who)) {
        a.area_drag = .{ .from = at, .box = if (over) box else null };
    } else if (u.active == who) if (a.area_drag) |*drag| {
        if (masks.length(masks.sub(u.mouse, a.toScreen(drag.from))) > 4) drag.moved = true;
        if (drag.moved) {
            if (drag.box) |b| {
                // Kept inside the crop, and its size.
                a.measured = .{ .in = g, .box = b.at(.{
                    .x = @max(g.crop.x0 - b.x0, @min(g.crop.x1 - b.x1, at.x - drag.from.x)),
                    .y = @max(g.crop.y0 - b.y0, @min(g.crop.y1 - b.y1, at.y - drag.from.y)),
                }) };
            } else {
                const drawn: Rect = .{ .x0 = @min(drag.from.x, at.x), .y0 = @min(drag.from.y, at.y), .x1 = @max(drag.from.x, at.x), .y1 = @max(drag.from.y, at.y) };
                a.measured = if (drawn.overlap(g.crop)) |b| .{ .in = g, .box = b } else null;
            }
        } else if (u.in.released and drag.box == null) a.measured = null;
        if (u.in.released) a.area_drag = null;
        c.fc_request_redraw_in(0);
    };
}

pub fn drawArea(a: *App) void {
    if (a.solo or a.tool == .crop) return;
    const r = a.rectToScreen(a.measuredArea(a.shown(a.doc.?).geometry) orelse return);
    const corners = [_]Vec{ .{ .x = r.x0, .y = r.y0 }, .{ .x = r.x1, .y = r.y0 }, .{ .x = r.x1, .y = r.y1 }, .{ .x = r.x0, .y = r.y1 } };
    for (corners, 0..) |p, i| draw.outline(&a.ui, p, corners[(i + 1) % 4], 1, draw.pale);
}

pub fn drawHistogram(a: *App, r: Rect) void {
    const u = &a.ui;
    u.box(r, theme.well, 4);
    const p = inset(r, 6);
    for (1..4) |i| {
        const x = std.math.lerp(p.x0, p.x1, @as(f32, @floatFromInt(i)) / 4);
        u.box(rect(x, p.y0, 1, p.height()), grey(0.14), 0);
    }
    if (a.doc == null) return;
    // One bar per point of width rather than per bin, so all are equally wide.
    const n: usize = @intFromFloat(@max(2, @floor(p.width())));
    for (0..n) |i| {
        const f = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n - 1));
        const pos = f * 255;
        const k: usize = @min(254, @as(usize, @intFromFloat(pos)));
        const v = std.math.lerp(a.scopes.histogram[k], a.scopes.histogram[k + 1], pos - @as(f32, @floatFromInt(k)));
        if (v <= 0) continue;
        // Drawn in the grey it counts, lifted to stay visible.
        const top = p.y1 - @max(0.5, v * p.height());
        u.box(rect(p.x0 + @as(f32, @floatFromInt(i)), top, 1, p.y1 - top), grey(0.34 + 0.5 * f), 0);
    }
    clippingLamps(a, r);
}

/// Lit by more than 0.1% of the picture.
fn clippingLamps(a: *App, r: Rect) void {
    const u = &a.ui;
    if (a.scopes.clipped_black > 0.001) u.box(rect(r.x0 + 5, r.y0 + 5, 7, 7), theme.accent, 3.5);
    if (a.scopes.clipped_white > 0.001) u.box(rect(r.x1 - 12, r.y0 + 5, 7, 7), theme.accent, 3.5);
}

pub fn drawWaveform(a: *App, r: Rect) void {
    const u = &a.ui;
    u.box(r, theme.well, 4);
    const p: Rect = .{ .x0 = r.x0 + 28, .y0 = r.y0 + 8, .x1 = r.x1 - 6, .y1 = r.y1 - 8 };
    for ([_][]const u8{ "100", "75", "50", "25", "0" }, 0..) |name, i| {
        const y = std.math.lerp(p.y0, p.y1, @as(f32, @floatFromInt(i)) / 4);
        u.box(rect(p.x0, y - 0.5, p.width(), 1), grey(0.16), 0);
        u.label(.{ .x0 = r.x0, .x1 = p.x0 - 5, .y0 = y - 6, .y1 = y + 6 }, name, .body, theme.faint, .right);
    }
    if (a.doc != null) u.waveform(p, grey(0.92));
}

pub fn scopeButtons(a: *App, row: Rect) void {
    const u = &a.ui;
    var choice = a.scopes_shown;
    const cells = scopeCells(row);
    a.scope_row = row;
    if (u.segmented(cells.wave, &.{ "Parade", "RGB", "Waveform" }, @backingInt(choice.wave))) |i| choice.wave = @fromBackingInt(@intCast(i));
    if (u.button(cells.vectors, "Vectorscope", .{ .on = choice.vectors })) choice.vectors = !choice.vectors;
    if (!std.meta.eql(choice, a.scopes_shown)) chooseScopes(a, choice);
    a.areaButton(cells.area);
    u.explain(cells.menu, "Scope settings");
    if (u.button(cells.menu, "▾", .{ .enabled = a.hasScopeMenu() })) a.scope_menu = true;
}

pub fn scopeCells(row: Rect) struct { wave: Rect, vectors: Rect, area: Rect, menu: Rect } {
    const gap = 4;
    const h = row.height();
    const more = rect(row.x1 - 18, row.y0, 18, h);
    const area = rect(more.x0 - gap - 24, row.y0, 24, h);
    const vectors = rect(area.x0 - gap - 78, row.y0, 78, h);
    return .{ .wave = .{ .x0 = row.x0, .y0 = row.y0, .x1 = vectors.x0 - gap, .y1 = row.y1 }, .vectors = vectors, .area = area, .menu = more };
}

/// Like `toggleArea`, with an eyedropper on it.
pub fn areaButton(a: *App, r: Rect) void {
    const u = &a.ui;
    const on = a.tool == .area;
    u.explain(r, "Measure area");
    const pressed = u.button(r, "", .{ .on = on });
    const ink = if (on) grey(0.05) else theme.text;
    const m = r.center();
    const at = struct {
        fn at(o: Vec, x: f32, y: f32) Vec {
            return .{ .x = o.x + x, .y = o.y + y };
        }
    }.at;
    // The bulb, the collar, both sides of the glass, and the tip.
    u.line(at(m, 2.5, -2.5), at(m, 4.5, -4.5), ink, 4);
    u.line(at(m, -0.5, -3.5), at(m, 3.5, 0.5), ink, 1.5);
    u.line(at(m, 0, -2), at(m, -5, 3), ink, 1);
    u.line(at(m, 2, 0), at(m, -3, 5), ink, 1);
    u.line(at(m, -5, 3), at(m, -5.5, 5.5), ink, 1);
    u.line(at(m, -3, 5), at(m, -5.5, 5.5), ink, 1);
    if (pressed) a.toggleArea();
}

/// The waveform and the histogram have nothing to set.
pub fn hasScopeMenu(a: *const App) bool {
    const d = a.doc orelse return false;
    return a.page == .edit and !a.solo and App.inColor(d) and (a.scopes_shown.wave != .grey or a.scopes_shown.vectors);
}

pub fn scopeMenuAt(a: *const App) Rect {
    return rect(a.scope_row.x0, a.scope_row.y1 + 4, a.scope_row.width(), 40);
}

/// Over what is below the buttons.
pub fn scopeMenu(a: *App) void {
    const u = &a.ui;
    const r = a.scopeMenuAt();
    u.box(rect(r.x0 - 1, r.y0 + 1, r.width() + 2, r.height() + 2), .{ 0, 0, 0, 0.35 }, 7);
    u.box(r, grey(0.17), 6);
    u.border(r, grey(0.32), 6, 1);
    u.tips = &tips.top;
    defer u.tips = &.{};
    var choice = a.scopes_shown;
    const limits = color_scopes.Shown;
    if (u.slider(.{ .x0 = r.x0 + 10, .y0 = r.y0 + 8, .x1 = r.x1 - 10, .y1 = r.y1 - 8 }, "Intensity", &choice.intensity, .{ .min = limits.min_intensity, .max = limits.max_intensity, .default = 1, .scale = 100, .decimals = 0, .unit = "%" })) chooseScopes(a, choice);
}

pub fn drawColorWave(a: *App, r: Rect, parade: bool) void {
    const u = &a.ui;
    u.box(r, theme.well, 4);
    const p: Rect = .{ .x0 = r.x0 + 34, .y0 = r.y0 + 8, .x1 = r.x1 - 6, .y1 = r.y1 - 8 };
    // In the steps of 10 bits, as is usual for video.
    for ([_][]const u8{ "1023", "768", "512", "256", "0" }, [_]f32{ 1023, 768, 512, 256, 0 }) |name, v| {
        const y = std.math.lerp(p.y1, p.y0, v / 1023);
        u.box(rect(p.x0, y - 0.5, p.width(), 1), grey(0.16), 0);
        u.label(.{ .x0 = r.x0, .x1 = p.x0 - 5, .y0 = y - 6, .y1 = y + 6 }, name, .body, theme.faint, .right);
    }
    if (a.traces == null) return;
    if (!parade) return u.scope(p, c.FC_SCOPE_WAVE, .{ 0, 0, 1, 1 });
    const gap = 4;
    const w = (p.width() - 2 * gap) / 3;
    // Not into the color next to it.
    const edge = 0.5 / @as(f32, color_scopes.Traces.wave_w);
    for (0..3) |i| {
        const k: f32 = @floatFromInt(i);
        u.scope(rect(p.x0 + (w + gap) * k, p.y0, w, p.height()), c.FC_SCOPE_WAVE, .{ k / 3 + edge, 0, (k + 1) / 3 - edge, 1 });
    }
}

/// The name of the color space that the scopes measure in.
pub fn measuredIn(a: *App, at: Vec) void {
    a.ui.label(.{ .x0 = at.x, .x1 = at.x + 80, .y0 = at.y - 6, .y1 = at.y + 6 }, status.nameOf(a.measured_colors), .body, .{ 0.66, 0.62, 0.46, 1 }, .left);
}

pub fn drawVectorscope(a: *App, r: Rect) void {
    const u = &a.ui;
    u.box(r, theme.well, 4);
    const half = r.height() / 2 - 8;
    const m = r.center();
    const p = rect(m.x - half, m.y - half, 2 * half, 2 * half);
    u.box(rect(p.x0, m.y - 0.5, p.width(), 1), grey(0.16), 0);
    u.box(rect(m.x - 0.5, p.y0, 1, p.height()), grey(0.16), 0);
    if (a.traces != null) u.scope(p, c.FC_SCOPE_VECTORS, .{ 0, 0, 1, 1 });
    u.border(p, grey(0.34), half, 1);
    const skin = std.math.degreesToRadians(color_scopes.skin_angle);
    u.line(m, .{ .x = m.x + half * @cos(skin), .y = m.y - half * @sin(skin) }, .{ 1, 0.78, 0.55, 0.45 }, 1);
    // Boxes for bars of 75%, and the names where those of 100% are.
    const scale = half / color_scopes.reach(a.scopes_shown.zoomed);
    for (color_scopes.targets) |t| {
        const full = color_scopes.chromaOf(t.rgb);
        const to: Vec = .{ .x = full[0] * scale, .y = -full[1] * scale };
        const far = std.math.hypot(to.x, to.y);
        if (0.75 * far + 4 > half) continue;
        u.border(rect(m.x + 0.75 * to.x - 2.5, m.y + 0.75 * to.y - 2.5, 5, 5), .{ 1, 1, 1, 0.4 }, 0, 1);
        const at: Vec = .{ .x = m.x + to.x, .y = m.y + to.y };
        u.label(.{ .x0 = at.x - 12, .x1 = at.x + 12, .y0 = at.y - 6, .y1 = at.y + 6 }, t.name, .body, theme.dim, .center);
    }
    clippingLamps(a, r);
    a.measuredIn(.{ .x = r.x0 + 8, .y = r.y1 - 14 });
    var choice = a.scopes_shown;
    if (u.button(rect(r.x1 - 34, r.y1 - 26, 28, 20), "2×", .{ .on = choice.zoomed })) {
        choice.zoomed = !choice.zoomed;
        chooseScopes(a, choice);
    }
}
