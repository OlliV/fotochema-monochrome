//! *Frame*: crop, straighten and perspective.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const perspective = @import("../../core/geometry/perspective.zig");
const dials = @import("../../app/color_panel/dials.zig");
const modes = @import("../../document/modes.zig");
const App = @import("../../app/app.zig").App;
const draw = @import("../drawing.zig");
const Column = @import("../column.zig").Column;
const ratios = @import("../../core/geometry/aspects.zig");
const Document = document.Document;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const grey = ui_mod.grey;
const Rect = geo.Rect;
const Vec = geo.Vec;
const aspects = ratios.aspects;

pub const Handle = packed struct(u4) { left: bool = false, right: bool = false, top: bool = false, bottom: bool = false };

pub fn cropOverlay(a: *App, who: ui_mod.Id) void {
    const u = &a.ui;
    const g = &a.doc.?.edit.geometry;
    followAspect(a);
    const s = a.rectToScreen(g.crop);

    if (u.active != who and !a.passive) a.level_from = null; // let go while panning
    // A drag stays what it was when it began.
    const drawing = if (u.active == who) a.level_from != null else a.leveling or a.cmd_held;
    if (drawing) {
        if (u.hot(a.viewer(), who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
        if (u.grab(a.viewer(), who)) a.level_from = a.toFrame(u.mouse) else if (u.active == who and u.in.released) levelLine(a);
    } else if (u.hot(a.viewer(), who)) {
        const h = if (u.active == who) a.drag_handle else hitHandle(s, u.mouse);
        const bits: u4 = @bitCast(h);
        u.cursor = if (h.left and h.top or h.right and h.bottom) c.FC_CURSOR_NWSE //
        else if (h.right and h.top or h.left and h.bottom) c.FC_CURSOR_NESW //
        else if (h.left or h.right) c.FC_CURSOR_EW //
        else if (bits != 0) c.FC_CURSOR_NS //
        else if (s.contains(if (u.active == who) a.drag_mouse else u.mouse)) c.FC_CURSOR_HAND else c.FC_CURSOR_ROTATE;
    }
    if (drawing) {} else if (u.grab(a.viewer(), who)) {
        a.drag_handle = hitHandle(s, u.mouse);
        a.drag_rect = g.crop;
        a.drag_mouse = u.mouse;
        a.drag_angle = g.angle;
        a.drag_cancelled = false;
    } else if (u.active == who and !a.drag_cancelled and (u.in.delta.x != 0 or u.in.delta.y != 0)) dragCrop(a);

    // Redraw from the updated rectangle.
    const r = a.rectToScreen(g.crop);
    for (1..3) |i| {
        const f = @as(f32, @floatFromInt(i)) / 3;
        const x = std.math.lerp(r.x0, r.x1, f);
        const y = std.math.lerp(r.y0, r.y1, f);
        u.line(.{ .x = x, .y = r.y0 }, .{ .x = x, .y = r.y1 }, .{ 1, 1, 1, 0.22 }, 1);
        u.line(.{ .x = r.x0, .y = y }, .{ .x = r.x1, .y = y }, .{ 1, 1, 1, 0.22 }, 1);
    }
    u.border(r, grey(0.95), 0, 1);
    const m = r.center();
    for ([_]Vec{
        .{ .x = r.x0, .y = r.y0 }, .{ .x = m.x, .y = r.y0 }, .{ .x = r.x1, .y = r.y0 }, .{ .x = r.x1, .y = m.y },
        .{ .x = r.x1, .y = r.y1 }, .{ .x = m.x, .y = r.y1 }, .{ .x = r.x0, .y = r.y1 }, .{ .x = r.x0, .y = m.y },
    }) |p| {
        u.box(rect(p.x - 4.5, p.y - 4.5, 9, 9), grey(0.05), 2);
        u.box(rect(p.x - 3.5, p.y - 3.5, 7, 7), grey(0.97), 1.5);
    }
    var buf: [48]u8 = undefined;
    const size = std.fmt.bufPrint(&buf, "{d:.0} × {d:.0}", .{ g.crop.width(), g.crop.height() }) catch return;
    const tag = rect(r.x0 + 10, r.y0 + 10, u.textWidth(.body, size) + 14, 20);
    u.box(tag, .{ 0, 0, 0, 0.65 }, 4);
    u.label(tag, size, .body, theme.text, .center);

    if (a.level_from) |from| {
        const p = a.toScreen(from);
        draw.outline(u, p, u.mouse, 1, draw.pale);
        for ([_]Vec{ p, u.mouse }) |e| draw.drawPin(u, e, false);
    }
}

/// Straighten by the line that was drawn up to the pointer.
fn levelLine(a: *App) void {
    const from = a.level_from orelse return;
    a.level_from = null;
    // A click draws nothing.
    if (masks.length(masks.sub(a.toScreen(from), a.ui.mouse)) < 20) return;
    a.leveling = false;
    const g = &a.doc.?.edit.geometry;
    const middle = g.toSource(a.center);
    g.straighten(g.angleAlong(from, a.toFrame(a.ui.mouse)), g.crop);
    a.center = g.toFrame(middle);
    a.aspect_of = g.crop; // turning doesn't change its shape
}

fn hitHandle(r: Rect, p: Vec) Handle {
    const reach = 10;
    if (p.x < r.x0 - reach or p.x > r.x1 + reach or p.y < r.y0 - reach or p.y > r.y1 + reach) return .{};
    const left = @abs(p.x - r.x0) < reach;
    const top = @abs(p.y - r.y0) < reach;
    return .{
        .left = left,
        .right = !left and @abs(p.x - r.x1) < reach,
        .top = top,
        .bottom = !top and @abs(p.y - r.y1) < reach,
    };
}

fn dragCrop(a: *App) void {
    const u = &a.ui;
    const g = &a.doc.?.edit.geometry;
    defer a.aspect_of = g.crop;
    const start = a.drag_rect;
    const k = a.scale / a.zoom;
    const d: Vec = .{ .x = (u.mouse.x - a.drag_mouse.x) * k, .y = (u.mouse.y - a.drag_mouse.y) * k };
    const h = a.drag_handle;
    const on_screen = a.rectToScreen(start);

    if (@as(u4, @bitCast(h)) == 0 and !on_screen.contains(a.drag_mouse)) {
        const m = on_screen.center();
        const from = std.math.atan2(a.drag_mouse.y - m.y, a.drag_mouse.x - m.x);
        const to = std.math.atan2(u.mouse.y - m.y, u.mouse.x - m.x);
        var turn = std.math.radiansToDegrees(to - from);
        if (turn > 180) turn -= 360;
        if (turn < -180) turn += 360;
        g.straighten(std.math.clamp(a.drag_angle + turn, -geo.Geometry.most_angle, geo.Geometry.most_angle), start);
        return;
    }

    g.crop = start;
    if (@as(u4, @bitCast(h)) == 0) {
        // One axis at a time, so the crop slides along the image edge.
        g.dragCrop(.{ .x0 = start.x0 + d.x, .x1 = start.x1 + d.x, .y0 = start.y0, .y1 = start.y1 });
        g.dragCrop(.{ .x0 = g.crop.x0, .x1 = g.crop.x1, .y0 = start.y0 + d.y, .y1 = start.y1 + d.y });
        return;
    }
    const min = geo.Geometry.least_crop;
    g.punch = 1; // this is the crop now
    var want = start;
    if (h.left) want.x0 = @min(start.x0 + d.x, start.x1 - min);
    if (h.right) want.x1 = @max(start.x1 + d.x, start.x0 + min);
    if (h.top) want.y0 = @min(start.y0 + d.y, start.y1 - min);
    if (h.bottom) want.y1 = @max(start.y1 + d.y, start.y0 + min);
    if (aspects[a.aspect].ratio == null) {
        g.dragCrop(.{ .x0 = want.x0, .x1 = want.x1, .y0 = start.y0, .y1 = start.y1 });
        g.dragCrop(.{ .x0 = g.crop.x0, .x1 = g.crop.x1, .y0 = want.y0, .y1 = want.y1 });
        return;
    }
    // Locked: the dragged axis leads, the other follows around its anchor.
    const ratio = start.width() / start.height();
    const sides = h.left or h.right;
    const ends = h.top or h.bottom;
    const w = if (sides and ends) @max(want.width(), want.height() * ratio) else if (sides) want.width() else want.height() * ratio;
    const height = w / ratio;
    const c0 = start.center();
    if (h.left) want.x0 = start.x1 - w else if (h.right) want.x1 = start.x0 + w else {
        want.x0 = c0.x - w / 2;
        want.x1 = c0.x + w / 2;
    }
    if (h.top) want.y0 = start.y1 - height else if (h.bottom) want.y1 = start.y0 + height else {
        want.y0 = c0.y - height / 2;
        want.y1 = c0.y + height / 2;
    }
    g.dragCrop(want);
}

pub fn setTilt(a: *App, to: geo.Perspective) void {
    const g = &a.doc.?.edit.geometry;
    a.tilt_from = beforeTilt(a);
    const at = g.toSource(a.center);
    g.* = a.tilt_from;
    g.tilt(to);
    a.tilt_made = g.*;
    a.center = g.toFrame(at);
}

fn beforeTilt(a: *const App) geo.Geometry {
    const g = a.doc.?.edit.geometry;
    return if (std.meta.eql(a.tilt_made, g)) a.tilt_from else g;
}

fn autoTilt(a: *App, mode: perspective.Mode) void {
    const d = a.doc.?;
    a.hide(.perspective, false);
    const found = d.findTilt(beforeTilt(a), mode) catch null;
    if (found) |p| a.setTilt(p) else a.notify("Too few straight lines in this picture to go by. Try Guided", .{});
}

pub fn followGuides(a: *App) void {
    const g = a.doc.?.edit.geometry;
    if (a.guide_count < 2) return;
    a.setTilt(perspective.follow(a.guides[0..a.guide_count], g, a.doc.?.filmFocal()).besides(g.angle));
}

/// Guides are kept where no lens has bent them.
pub fn guidePane(a: *App, v: Rect, who: ui_mod.Id) void {
    const u = &a.ui;
    const g = &a.doc.?.edit.geometry;
    const reach = 9;
    var near: ?@TypeOf(a.guide_drag.?) = null;
    for (a.guides[0..a.guide_count], 0..) |l, i| for ([_]Vec{ l.a, l.b }, 0..) |p, k| {
        if (masks.length(masks.sub(a.toScreen(g.toFrame(p)), u.mouse)) < reach) near = .{ .line = i, .second = k == 1 };
    };
    if (u.hot(v, who)) u.cursor = if (near != null) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;
    const here = g.toSource(a.toFrame(u.mouse));
    if (u.grab(v, who)) {
        a.guide_drag = near;
        if (near == null and a.guide_count < a.guides.len) {
            a.guides[a.guide_count] = .{ .a = here, .b = here, .upright = true };
            a.guide_drag = .{ .line = a.guide_count, .second = true };
            a.guide_count += 1;
        }
    } else if (u.active == who) if (a.guide_drag) |drag| {
        const l = &a.guides[drag.line];
        if (u.in.delta.x != 0 or u.in.delta.y != 0) {
            if (drag.second) l.b = here else l.a = here;
            const way = masks.sub(g.toFrame(l.b), g.toFrame(l.a));
            l.upright = @abs(way.y) > @abs(way.x);
        }
        if (u.in.released) {
            // A click draws nothing.
            if (masks.length(masks.sub(a.toScreen(g.toFrame(l.a)), a.toScreen(g.toFrame(l.b)))) < 20) {
                a.guide_count -= 1;
                std.mem.swap(perspective.Guide, l, &a.guides[a.guide_count]);
            }
            a.guide_drag = null;
            a.followGuides();
        }
    };
    for (a.guides[0..a.guide_count]) |l| {
        const p = a.toScreen(g.toFrame(l.a));
        const q = a.toScreen(g.toFrame(l.b));
        draw.outline(u, p, q, 1, draw.pale);
        for ([_]Vec{ p, q }) |e| draw.drawPin(u, e, false);
    }
}

/// Select the ratio of a crop that was not made just now, such as when
/// another picture was opened, so that adjusting it keeps its shape.
fn followAspect(a: *App) void {
    const g = &a.doc.?.edit.geometry;
    if (a.aspect_of) |r| if (std.meta.eql(r, g.crop)) return;
    a.aspect_of = g.crop;
    a.aspect = if (std.meta.eql(g.crop, g.full())) 0 else ratios.exactAspect(g.crop);
}

fn chooseAspect(a: *App, index: usize) void {
    const g = &a.doc.?.edit.geometry;
    defer a.aspect_of = g.crop;
    const again = a.aspect == index;
    a.aspect = index;
    const ratio = aspects[index].ratio orelse return;
    const wide = g.crop.width() >= g.crop.height();
    // Choosing the same ratio again turns it the other way round.
    g.setAspect(if (wide != again) ratio else 1 / ratio);
}

pub fn frameSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const g = &d.edit.geometry;
    const film = modes.of(d.edit.medium).film;
    if (film) {
        if (u.checkbox(col.row(22), "Emulsion side faces the camera", g.mirror)) g.flipHorizontal();
        col.y += 6;
    }
    const b = Column.cells(col.row(24), 4);
    if (u.button(b[0], "Flip H", .{})) g.flipHorizontal();
    if (u.button(b[1], "Flip V", .{})) g.flipVertical();
    if (u.button(b[2], "↺ 90°", .{})) g.rotateCounterClockwise();
    if (u.button(b[3], "↻ 90°", .{})) g.rotateClockwise();
    col.y += 6;
    const e = Column.cells(col.row(24), 2);
    if (u.button(e[0], if (a.tool == .crop) "Done" else "Crop", .{ .on = a.tool == .crop })) a.command(c.FC_CMD_CROP);
    if (film and u.button(e[1], "Crop to film", .{})) {
        d.cropToFilm() catch {};
        a.aspect_of = null; // select its ratio, even if nothing moved
    }
    if (a.tool == .crop) {
        followAspect(a);
        col.y += 6;
        const chips = Column.cells(col.row(24), aspects.len);
        for (aspects, chips, 0..) |aspect, r, i| {
            if (u.button(r, aspect.name, .{ .on = a.aspect == i })) chooseAspect(a, i);
        }
    }
    col.y += 6;
    if (u.button(col.row(24), "Straighten by line", .{ .on = a.leveling })) {
        const on = !a.leveling;
        if (a.tool != .crop) a.setTool(.crop);
        a.leveling = on;
    }
    col.y += 4;
    const row = col.row(24);
    if (u.in.pressed and u.hovering(row)) a.drag_rect = g.crop;
    var angle = g.angle;
    if (u.slider(row, "Straighten", &angle, dials.straighten)) g.straighten(angle, a.drag_rect);
    const closer = col.row(24);
    if (u.in.pressed and u.hovering(closer)) a.punch_from = g.*;
    var punch = g.punch;
    if (u.slider(closer, "Punch in", &punch, dials.punch)) g.punchIn(punch, a.punch_from);
}

pub fn perspectiveSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const choices = [_]struct { []const u8, perspective.Mode }{ .{ "Auto", .auto }, .{ "Level", .level }, .{ "Vertical", .vertical }, .{ "Full", .full } };
    for (Column.cells(col.row(24), choices.len), choices) |r, m| if (u.button(r, m[0], .{})) autoTilt(a, m[1]);
    col.y += 6;
    if (u.button(col.row(24), if (a.tool == .guide) "Done" else "Guided", .{ .on = a.tool == .guide })) a.setTool(if (a.tool == .guide) .view else .guide);
    col.y += 4;
    const top = col.y;
    const degrees = dials.tilt;
    var p = d.edit.geometry.perspective;
    const tilt = col.row(24);
    u.explain(tilt, "Vertical tilt"); // there is a button of that name
    var moved = u.slider(tilt, "Vertical", &p.vertical, degrees);
    moved = u.slider(col.row(24), "Horizontal", &p.horizontal, degrees) or moved;
    moved = u.slider(col.row(24), "Rotate", &p.rotate, .{ .min = -15, .max = 15, .default = 0, .signed = true, .unit = "°" }) or moved;
    moved = u.slider(col.row(24), "Aspect", &p.aspect, .{ .min = -1, .max = 1, .default = 0, .scale = 100, .decimals = 0, .signed = true }) or moved;
    if (moved) a.setTilt(p);
    if (u.in.pressed and u.hovering(.{ .x0 = col.x + 80, .x1 = col.x + col.w, .y0 = top, .y1 = col.y })) a.show_grid = true;
    if (!u.down) a.show_grid = false;
}
