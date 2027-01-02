//! The picture in the window, and what the pointer does on it.
const std = @import("std");
const c = @import("c");
const tone = @import("../pipeline/tone/tone.zig");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const hues = @import("../pipeline/masks/hues.zig");
const modes = @import("../document/modes.zig");
const App = @import("../app/app.zig").App;
const draw = @import("drawing.zig");
const theme = ui_mod.theme;
const grey = ui_mod.grey;
const Rect = geo.Rect;
const Vec = geo.Vec;

pub fn viewerPane(a: *App) void {
    const u = &a.ui;
    const v = a.viewer();
    const who = ui_mod.id("viewer");
    u.clip = v;
    defer u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };

    if (u.hovering(v)) {
        if (u.in.magnify != 0) a.zoomTo(a.zoom * (1 + u.in.magnify), u.mouse);
        if (u.in.scroll.x != 0 or u.in.scroll.y != 0) {
            if (u.in.cmd or u.in.alt) a.zoomTo(a.zoom * @exp(u.in.scroll.y * 0.005), u.mouse) else a.pan(u.in.scroll);
        }
    }
    a.splitHandle();
    defer a.drawSplit();
    const picking = a.tool == .pick_base or a.tool == .pick_white or a.tool == .pick_wb or a.tool == .pick_tone;
    if (a.space or a.tool == .view) {
        if (u.hot(v, who)) u.cursor = if (u.active == who) c.FC_CURSOR_GRAB else if (a.space or !a.fit) c.FC_CURSOR_HAND else c.FC_CURSOR_ARROW;
        if (u.grab(v, who) and u.in.clicks == 2 and !a.space) {
            if (a.fit) a.zoomTo(1, u.mouse) else a.fit = true;
        } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) a.pan(u.in.delta);
    } else if (picking) {
        if (u.hot(v, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
        if (u.grab(v, who)) pick(a, u.mouse);
    } else if (a.tool == .mask) a.maskPane(v, who) else if (a.tool == .pick_color) colorPane(a, v, who) else if (a.tool == .heal) a.healPane(v, who) else if (a.tool == .guide) a.guidePane(v, who) else if (a.tool == .chart) a.chartPane(v, who) else if (a.tool == .strip) a.stripPane(v, who) else if (a.tool == .area) a.areaPane(v, who) else if (a.tool == .people) a.peoplePane(v, who) else a.cropOverlay(who);
    a.drawArea();
    const levelling = if (a.panel_turn) |t| t.shift == .down and (t.dial == .middle_ring or t.dial == .middle_ball) else false;
    if (a.show_grid or levelling) drawGrid(a);
    if (a.pointer) |p| if (v.contains(p)) for ([_]Vec{ .{ .x = 1, .y = 0 }, .{ .x = -1, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = 0, .y = -1 } }) |to| {
        // Open in the middle, to see what is there.
        const from = draw.add(p, draw.scaled(to, 5));
        const end = draw.add(p, draw.scaled(to, 17));
        u.line(from, end, .{ 0, 0, 0, 0.7 }, 4.5);
        u.line(from, end, if (a.selecting) theme.accent else grey(0.97), 2);
    };
}

/// Keep the mask to the colors under the pointer, or in the box dragged so far.
fn colorPane(a: *App, v: Rect, who: ui_mod.Id) void {
    const u = &a.ui;
    if (u.hot(v, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
    if (u.grab(v, who)) {
        // Nothing happens outside the picture.
        if (pickColors(a, u.mouse, u.mouse)) a.color_from = u.mouse;
    } else if (a.color_from) |from| {
        if (u.active != who) {
            if (a.passive) return;
            a.color_from = null;
            if (a.selectedMask()) |i| a.selectMask(i);
            return;
        }
        if (u.in.delta.x != 0 or u.in.delta.y != 0) _ = pickColors(a, from, u.mouse);
        const p: Rect = .{ .x0 = @min(from.x, u.mouse.x), .y0 = @min(from.y, u.mouse.y), .x1 = @max(from.x, u.mouse.x), .y1 = @max(from.y, u.mouse.y) };
        const corners = [_]Vec{ .{ .x = p.x0, .y = p.y0 }, .{ .x = p.x1, .y = p.y0 }, .{ .x = p.x1, .y = p.y1 }, .{ .x = p.x0, .y = p.y1 } };
        for (corners, 0..) |corner, i| {
            u.line(corner, corners[(i + 1) % 4], .{ 0, 0, 0, 0.6 }, 3);
            u.line(corner, corners[(i + 1) % 4], grey(0.97), 1);
        }
    }
}

/// Returns whether there was anything to pick.
fn pickColors(a: *App, from: Vec, to: Vec) bool {
    const d = a.doc.?;
    const i = a.selectedMask() orelse {
        a.setTool(.view);
        return false;
    };
    if (a.raster.reading.hues.isEmpty()) a.refresh(); // clicked before anything was drawn
    const guide = &a.raster.reading.hues;
    if (guide.isEmpty()) return false;
    const each = 24;
    var found: [each * each]hues.Tint = undefined;
    var n: usize = 0;
    const view = a.shown(d).view();
    const one = @abs(to.x - from.x) < 3 and @abs(to.y - from.y) < 3;
    const steps: usize = if (one) 1 else each;
    for (0..steps) |y| for (0..steps) |x| {
        const s: Vec = if (one) from else .{ .x = std.math.lerp(from.x, to.x, @as(f32, @floatFromInt(x)) / (each - 1)), .y = std.math.lerp(from.y, to.y, @as(f32, @floatFromInt(y)) / (each - 1)) };
        const p = view.toSource(a.toFrame(s));
        if (d.proxy.sample(p.x, p.y) == null) continue;
        found[n] = guide.at(p);
        n += 1;
    };
    if (n == 0) return false;
    const limit = &d.edit.masks.items[i].colors;
    limit.* = limit.around(found[0..n]);
    return true;
}

fn pick(a: *App, at: Vec) void {
    const d = a.doc.?;
    const f = a.toFrame(at);
    const p = a.shown(d).view().toSource(f);
    if (a.tool == .pick_tone) {
        const i = a.selectedMask() orelse return a.setTool(.view);
        const g = &a.raster.reading.guide;
        if (g.data.len == 0) a.refresh(); // clicked before anything was drawn
        if (g.data.len == 0 or d.proxy.sample(p.x, p.y) == null) return;
        const soft = d.edit.masks.items[i].tones.soft;
        d.edit.masks.items[i].tones = .around(tone.ungraded(d.edit.tone, g.at(p)));
        d.edit.masks.items[i].tones.soft = soft;
        return a.selectMask(i);
    }
    // Measure with everything on, whatever is hidden.
    d.renderSource();
    if (a.tool == .pick_wb) {
        const wb = d.evened(d.edit.flat.use()).pickWhiteBalance(p.x, p.y) orelse return;
        d.edit.source.wb_r = wb[0];
        d.edit.source.wb_b = wb[1];
    } else if (modes.of(d.edit.medium).levels == .each) {
        const found = d.pickEnd(if (a.tool == .pick_base) .thin else .dense, p.x, p.y) catch return a.notify("Not enough memory to measure the film", .{});
        if (!found) return;
    } else {
        const t = @max(1e-6, d.proxy.sample(p.x, p.y) orelse return);
        if (a.tool == .pick_base) {
            // Keep the white end where it was.
            const white = d.edit.tone.base - d.edit.tone.range;
            d.edit.tone.base = @log10(t);
            d.edit.tone.range = std.math.clamp(d.edit.tone.base - white, 0.1, 3.5);
        } else d.edit.tone.range = std.math.clamp(d.edit.tone.base - @log10(t), 0.1, 3.5);
    }
    a.tool = .view;
}

fn drawGrid(a: *App) void {
    const u = &a.ui;
    const r = a.rectToScreen(a.shown(a.doc.?).geometry.crop);
    const n = 12;
    for (1..n) |i| {
        const f = @as(f32, @floatFromInt(i)) / n;
        const x = std.math.lerp(r.x0, r.x1, f);
        const y = std.math.lerp(r.y0, r.y1, f);
        u.line(.{ .x = x, .y = r.y0 }, .{ .x = x, .y = r.y1 }, .{ 1, 1, 1, 0.3 }, 1);
        u.line(.{ .x = r.x0, .y = y }, .{ .x = r.x1, .y = y }, .{ 1, 1, 1, 0.3 }, 1);
    }
}
