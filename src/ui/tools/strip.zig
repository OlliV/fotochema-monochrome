//! The test strip on the picture.
const std = @import("std");
const c = @import("c");
const tone = @import("../../pipeline/tone/tone.zig");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const strip_mod = @import("../../pipeline/tone/strip.zig");
const App = @import("../../app/app.zig").App;
const draw = @import("../drawing.zig");
const Strip = strip_mod.Strip;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Rect = geo.Rect;

/// Drag to lay the test strip, click a band to use its exposure or grade.
pub fn stripPane(a: *App, v: Rect, who: ui_mod.Id) void {
    const u = &a.ui;
    const d = a.doc.?;
    const crop = a.rectToScreen(a.shown(d).geometry.crop);
    const s = &a.strip;
    if (u.hot(v, who)) u.cursor = if (a.strip_laying) c.FC_CURSOR_CROSSHAIR else c.FC_CURSOR_ARROW;
    if (u.grab(v, who)) {
        a.strip_press = u.mouse;
        a.strip_laying = false;
    } else if (u.active == who) if (a.strip_press) |from| {
        if (masks.length(masks.sub(u.mouse, from)) > 12) a.strip_laying = true;
        if (a.strip_laying) {
            s.from = Strip.share(crop, from);
            s.to = Strip.share(crop, u.mouse);
        }
        if (u.in.released) {
            if (!a.strip_laying and crop.contains(u.mouse)) {
                const i = s.band(crop, u.mouse);
                switch (s.tests) {
                    .exposure => if (s.offset(i) != 0) {
                        d.edit.tone.exposure += s.offset(i);
                        a.notify("Exposure {s} · the strip is around it now", .{stripValue(a, (s.steps - 1) / 2)});
                    },
                    .grade => {
                        const p = &d.edit.tone.printing;
                        const g = s.grades(p.grade).list[i];
                        if (p.split or p.grade != g) {
                            a.notify("Paper grade {s}", .{stripValue(a, i)});
                            p.split = false;
                            p.grade = g;
                        }
                    },
                }
            }
            a.strip_press = null;
            a.strip_laying = false;
        }
    };
    if (a.compare) return;
    const under: ?usize = if (crop.contains(u.mouse) and !a.strip_laying) s.band(crop, u.mouse) else null;
    if (a.strip_laying) draw.outline(u, a.strip_press.?, u.mouse, 1, draw.pale);
    for (0..s.count()) |i| {
        const m = s.middle(crop, i);
        const text = stripValue(a, i);
        const w = u.textWidth(.body, text) + 14;
        const tag = rect(m.x - w / 2, m.y - 10, w, 20);
        const chosen = under == i;
        u.box(tag, if (chosen) theme.accent else .{ 0, 0, 0, 0.65 }, 4);
        u.label(tag, text, .body, theme.text, .center);
    }
}

/// Off, then bands upright, then level, then off again.
pub fn cycleStrip(a: *App) void {
    const d = a.doc orelse return;
    const crop = a.rectToScreen(a.shown(d).geometry.crop);
    if (a.tool != .strip) {
        a.setTool(.strip);
        if (a.tool != .strip) return;
        // A strip laid by hand with upright bands is kept.
        if (a.strip.turned(crop) != .vertical) a.strip = a.strip.laid(.vertical);
    } else if (a.strip.turned(crop) == .vertical) {
        a.strip = a.strip.laid(.horizontal);
    } else a.setTool(.view);
}

/// The exposure or the grade that band `i` of the test strip shows.
fn stripValue(a: *App, i: usize) []const u8 {
    if (a.strip.tests == .grade) return tone.Printing.name(a.strip.grades(a.doc.?.edit.tone.printing.grade).list[i], &a.strip_text[i]);
    const value = a.doc.?.edit.tone.exposure + a.strip.offset(i);
    const r = @round(value * 100) / 100 + 0.0;
    const sign = if (r < 0) "−" else if (r > 0) "+" else "";
    return std.fmt.bufPrint(&a.strip_text[i], "{s}{d:.2}", .{ sign, @abs(r) }) catch "";
}
