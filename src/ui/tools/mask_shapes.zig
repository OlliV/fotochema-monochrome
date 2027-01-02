//! Masks on the picture: painting them, and moving their shapes.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const App = @import("../../app/app.zig").App;
const app_mod = @import("../../app/app.zig");
const draw = @import("../drawing.zig");
const heal_tool = @import("heal.zig");
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const grey = ui_mod.grey;
const Rect = geo.Rect;
const Vec = geo.Vec;
const heal_min = 1.6;
const heal_max = 9.25;

pub const MaskHandle = enum { none, whole, from, to, axis, second, turn };

pub fn resizeBrush(a: *App, by: f32) void {
    if (a.tool == .heal) {
        if (a.healing.isPatch()) return;
        const size = a.healSize();
        size.* = std.math.clamp(size.* + by, heal_min, if (a.healing == .moire) heal_tool.moire_max else @as(f32, heal_max));
        return;
    }
    a.brush.size = std.math.clamp(a.brush.size + by, 3, 11.5);
}

pub fn liveStroke(a: *const App) masks.Stroke {
    return .{ .erase = a.stroke_erases, .radius = a.brush.radius(), .feather = a.brush.feather, .opacity = a.brush.opacity, .points = .{ .xy = a.stroke.items }, .pressure = .{ .levels = a.stroke_levels.items } };
}

/// Give up the stroke being painted.
pub fn stopPainting(a: *App) void {
    if (!a.painting) return;
    a.painting = false;
    const i = a.selectedMask() orelse return;
    const list = &a.doc.?.edit.masks;
    if (list.items[i].shape == .brush and list.items[i].strokes.len == 0) list.remove(i);
}

pub fn maskPane(a: *App, v: Rect, who: ui_mod.Id) void {
    const u = &a.ui;
    const d = a.doc.?;
    const list = &d.edit.masks;
    const brushing = a.placing == .brush or a.placing == null and a.mask_mode != .shape and a.selectedMask() != null;
    const over = u.hot(v, who);
    if (over) u.cursor = if (a.placing != null or brushing) c.FC_CURSOR_CROSSHAIR else if (handleAt(a, u.mouse) != .none or pinAt(a, u.mouse) != null) c.FC_CURSOR_HAND else c.FC_CURSOR_ARROW;

    if (u.grab(v, who)) {
        a.drag_mouse = u.mouse;
        a.mask_created = false;
        if (a.placing) |kind| {
            const at = a.sourceAt(u.mouse);
            a.mask = list.append(.{ .shape = switch (kind) {
                .linear => .{ .linear = .{ .from = at, .to = at } },
                .radial => .{ .radial = .{ .center = at, .axis = .{ .x = 1, .y = 0 } } },
                .brush, .found => .{ .brush = .{} },
            } });
            a.placing = null;
            a.mask_mode = if (kind == .brush) .paint else .shape;
            a.mask_created = kind != .brush and a.mask != null;
        } else if (!brushing) {
            a.mask_handle = handleAt(a, u.mouse);
            if (a.mask_handle == .none) if (pinAt(a, u.mouse)) |i| {
                a.selectMask(i);
                a.reveal(.masks);
            };
        }
        if (a.selectedMask()) |i| a.mask_start = list.items[i];
        if (brushing) if (a.selectedMask()) |i| {
            a.painting = true;
            a.hidden_masks.unset(i); // or the stroke could not be seen
            // On an inverted mask, adding is done by erasing what it leaves out.
            const eraser = if (a.pen) |p| p.eraser else false;
            a.stroke_erases = (eraser or (a.mask_mode == .erase) != u.in.alt) != list.items[i].invert;
            a.stroke.clearRetainingCapacity();
            a.stroke_levels.clearRetainingCapacity();
            if (a.pen) |p| a.stroke_levels.append(a.gpa, p.level) catch {};
            paintTo(a, u.mouse);
        };
    } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0 or a.painting and a.pen != null and !u.in.released)) {
        if (a.painting) paintTo(a, u.mouse) //
        else if (a.mask_created or a.mask_handle != .none) dragMask(a) //
        else a.pan(u.in.delta);
    }
    if (u.active == who and u.in.released) {
        if (a.painting) {
            a.painting = false;
            if (a.selectedMask()) |i| d.addStroke(i, a.liveStroke()) catch a.notify("Not enough memory for the stroke", .{});
        }
        // A click rather than a drag makes nothing.
        if (a.mask_created and masks.length(masks.sub(u.mouse, a.drag_mouse)) < 6) if (a.selectedMask()) |i| {
            a.placing = std.meta.activeTag(list.items[i].shape);
            list.remove(i);
            a.mask = null;
        };
        a.mask_created = false;
        a.mask_handle = .none;
    }

    for (list.slice(), 0..) |*m, i| {
        const chosen = a.mask == i;
        if (chosen and app_mod.hasHandles(m.shape)) drawShape(a, m) //
        else if (m.anchor()) |p| if (!a.painting) draw.drawPin(u, a.sourceToScreen(p), chosen);
    }
    if (brushing and over) {
        const r = a.brush.radius() * a.zoom / a.scale;
        const core = r * (1 - a.brush.feather);
        draw.circle(u, u.mouse, r, 0.9);
        if (core > 3) draw.circle(u, u.mouse, core, 0.45);
    }
}

fn paintTo(a: *App, at: Vec) void {
    a.strokeTo(at, a.brush.radius() * 0.04);
}

/// Add a point to the stroke unless it is hardly any further on.
pub fn strokeTo(a: *App, at: Vec, spacing: f32) void {
    const p = a.sourceAt(at);
    const limit = 1e6; // far outside, but safe to convert
    const q: [2]i32 = .{ @intFromFloat(@round(std.math.clamp(p.x, -limit, limit))), @intFromFloat(@round(std.math.clamp(p.y, -limit, limit))) };
    // With a pen there is a level for each point; the first is there already.
    const levels = &a.stroke_levels;
    const pressed = levels.getLastOrNull();
    const level = if (a.pen) |pen| pen.level else pressed orelse 0;
    if (a.stroke.getLastOrNull()) |last| {
        const harder = if (pressed) |before| level >= before +| 8 else false;
        if (!harder and masks.length(masks.sub(masks.vec(q), masks.vec(last))) < @max(2, spacing)) return;
        if (pressed != null) levels.append(a.gpa, level) catch return;
    }
    a.stroke.append(a.gpa, q) catch {
        if (levels.items.len > a.stroke.items.len) levels.shrinkRetainingCapacity(a.stroke.items.len);
    };
}

/// Follow the mouse with the part of the shape that is held.
fn dragMask(a: *App) void {
    const u = &a.ui;
    const m = &a.doc.?.edit.masks.items[a.selectedMask() orelse return];
    var mouse = u.mouse;
    const moved = masks.sub(mouse, a.drag_mouse);
    if (a.mask_created and u.in.shift and m.shape == .linear) {
        if (@abs(moved.x) > @abs(moved.y)) mouse.y = a.drag_mouse.y else mouse.x = a.drag_mouse.x;
    }
    const at = a.sourceAt(mouse);
    const from = a.sourceAt(a.drag_mouse);
    const by = masks.sub(at, from);
    m.shape = switch (a.mask_start.shape) {
        .linear => |s| .{ .linear = if (a.mask_created) .{ .from = from, .to = at } else switch (a.mask_handle) {
            .from => .{ .from = draw.add(s.from, by), .to = s.to },
            .to => .{ .from = s.from, .to = draw.add(s.to, by) },
            else => .{ .from = draw.add(s.from, by), .to = draw.add(s.to, by) },
        } },
        .radial => |s| blk: {
            var r = s;
            if (a.mask_created) {
                const k = a.scale / a.zoom;
                const round = masks.length(moved);
                const w = @max(4, if (u.in.shift) round else @abs(moved.x));
                const h = @max(4, if (u.in.shift) round else @abs(moved.y));
                // Lined up with the picture on the screen, however the scan lies.
                const end = a.sourceAt(.{ .x = a.drag_mouse.x + w, .y = a.drag_mouse.y });
                r.axis = masks.sub(end, from);
                r.other = h * k;
                break :blk .{ .radial = r };
            }
            const size = masks.length(s.axis);
            const out = masks.sub(at, s.center);
            switch (a.mask_handle) {
                .axis => {
                    const n = @max(8, @abs(masks.dot(out, s.axis)) / size);
                    r.axis = draw.scaled(s.axis, n / size);
                    if (u.in.shift) r.other = s.other * n / size;
                },
                .second => {
                    const n = @max(8, @abs(masks.dot(out, s.second())) / s.other);
                    r.other = n;
                    if (u.in.shift) r.axis = draw.scaled(s.axis, n / s.other);
                },
                .turn => r.axis = draw.scaled(out, size / @max(1, masks.length(out))),
                else => r.center = draw.add(s.center, by),
            }
            break :blk .{ .radial = r };
        },
        .brush, .found => return,
    };
}

const Grip = struct { handle: MaskHandle, at: Vec };

/// Where the selected shape can be held, in the order they are tried.
fn grips(a: *const App, buf: *[6]Grip) []const Grip {
    const i = a.selectedMask() orelse return buf[0..0];
    switch (a.doc.?.edit.masks.items[i].shape) {
        .linear => |s| {
            const from = a.sourceToScreen(s.from);
            const to = a.sourceToScreen(s.to);
            buf[0] = .{ .handle = .from, .at = from };
            buf[1] = .{ .handle = .to, .at = to };
            buf[2] = .{ .handle = .whole, .at = .lerp(from, to, 0.5) };
            return buf[0..3];
        },
        .radial => |s| {
            const b = s.second();
            const end = a.sourceToScreen(draw.add(s.center, s.axis));
            const middle = a.sourceToScreen(s.center);
            const out = masks.sub(end, middle);
            buf[0] = .{ .handle = .axis, .at = end };
            buf[1] = .{ .handle = .axis, .at = a.sourceToScreen(masks.sub(s.center, s.axis)) };
            buf[2] = .{ .handle = .second, .at = a.sourceToScreen(draw.add(s.center, b)) };
            buf[3] = .{ .handle = .second, .at = a.sourceToScreen(masks.sub(s.center, b)) };
            buf[4] = .{ .handle = .turn, .at = draw.add(end, draw.scaled(out, 24 / @max(1, masks.length(out)))) };
            buf[5] = .{ .handle = .whole, .at = middle };
            return buf[0..6];
        },
        .brush, .found => return buf[0..0],
    }
}

fn handleAt(a: *const App, p: Vec) MaskHandle {
    if (a.mask_mode != .shape or a.placing != null) return .none;
    var buf: [6]Grip = undefined;
    for (grips(a, &buf)) |g| if (masks.length(masks.sub(p, g.at)) < 11) return g.handle;
    return .none;
}

fn pinAt(a: *const App, p: Vec) ?usize {
    for (a.doc.?.edit.masks.slice(), 0..) |*m, i| {
        if (a.mask == i) continue;
        if (masks.length(masks.sub(p, a.sourceToScreen(m.anchor() orelse continue))) < 11) return i;
    }
    return null;
}

fn drawShape(a: *App, m: *const masks.Mask) void {
    const u = &a.ui;
    switch (m.shape) {
        .linear => |s| {
            const from = a.sourceToScreen(s.from);
            const to = a.sourceToScreen(s.to);
            const along = masks.sub(to, from);
            const far = a.size.x + a.size.y;
            const side = draw.scaled(.{ .x = -along.y, .y = along.x }, far / @max(1, masks.length(along)));
            for ([_]Vec{ from, .lerp(from, to, 0.5), to }, [_]f32{ 0.9, 0.35, 0.6 }) |p, strength| draw.outline(u, masks.sub(p, side), draw.add(p, side), strength, draw.pale);
        },
        .radial => |s| {
            const b = s.second();
            for ([_]f32{ 1, 1 - s.feather }, [_]f32{ 0.9, 0.35 }) |size, strength| {
                if (size < 0.02) continue;
                const steps = 72;
                var last: Vec = undefined;
                for (0..steps + 1) |i| {
                    const t = @as(f32, @floatFromInt(i)) / steps * std.math.tau;
                    const p = a.sourceToScreen(draw.add(s.center, draw.add(draw.scaled(s.axis, size * @cos(t)), draw.scaled(b, size * @sin(t)))));
                    if (i > 0) draw.outline(u, last, p, strength, draw.pale);
                    last = p;
                }
            }
        },
        .brush, .found => {},
    }
    if (a.mask_mode != .shape) return;
    var buf: [6]Grip = undefined;
    for (grips(a, &buf)) |g| if (g.handle == .whole) draw.drawPin(u, g.at, true) else {
        const r: f32 = if (g.handle == .turn) 4 else 5;
        u.box(rect(g.at.x - r - 1, g.at.y - r - 1, 2 * r + 2, 2 * r + 2), grey(0.05), r + 1);
        u.box(rect(g.at.x - r, g.at.y - r, 2 * r, 2 * r), if (g.handle == .turn) theme.accent else grey(0.97), r);
    };
}
