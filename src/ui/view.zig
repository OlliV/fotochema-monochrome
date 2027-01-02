//! Where the picture is in the window: zoom, and from points on the screen to the picture and
//! back.
const std = @import("std");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const browser = @import("browser/browser.zig");
const App = @import("../app/app.zig").App;
const app_mod = @import("../app/app.zig");
const inset = ui_mod.inset;
const Rect = geo.Rect;
const Vec = geo.Vec;

/// Where the controls on the right begin.
pub fn right(a: *const App) f32 {
    return if (a.page == .edit or a.page == .print) a.size.x - app_mod.inspector_w else a.size.x;
}

pub fn viewer(a: *const App) Rect {
    if (a.solo or a.bare) return .{ .x0 = 0, .y0 = 0, .x1 = a.size.x, .y1 = a.size.y };
    return .{ .x0 = if (a.browser.shown) browser.width else 0, .y0 = app_mod.toolbar_h, .x1 = a.right(), .y1 = a.size.y - app_mod.status_h };
}

pub fn updateFit(a: *App) void {
    const d = a.doc orelse return;
    if (!a.fit) return;
    const g = a.shown(d).geometry;
    const target = if (a.tool == .crop) g.bounds() else g.crop;
    const v = inset(a.viewer(), if (a.tool == .crop) 36 else if (a.solo or a.bare) 0 else 20);
    a.zoom = @max(1e-4, @min(v.width() / target.width(), v.height() / target.height()) * a.scale);
    a.center = target.center();
}

pub fn zoomTo(a: *App, zoom: f32, anchor: Vec) void {
    const f = a.toFrame(anchor);
    const z = std.math.clamp(zoom, 0.02, 16);
    const k = a.zoom / z;
    a.center = .{ .x = f.x - (f.x - a.center.x) * k, .y = f.y - (f.y - a.center.y) * k };
    a.zoom = z;
    a.fit = false;
}

pub fn toFrame(a: *const App, p: Vec) Vec {
    const m = a.viewer().center();
    const k = a.scale / a.zoom;
    return .{ .x = a.center.x + (p.x - m.x) * k, .y = a.center.y + (p.y - m.y) * k };
}

pub fn toScreen(a: *const App, p: Vec) Vec {
    const m = a.viewer().center();
    const k = a.zoom / a.scale;
    return .{ .x = m.x + (p.x - a.center.x) * k, .y = m.y + (p.y - a.center.y) * k };
}

pub fn rectToScreen(a: *const App, r: Rect) Rect {
    const p = a.toScreen(.{ .x = r.x0, .y = r.y0 });
    const q = a.toScreen(.{ .x = r.x1, .y = r.y1 });
    return .{ .x0 = p.x, .y0 = p.y, .x1 = q.x, .y1 = q.y };
}

/// Scroll the side panel so that this place in it comes into view.
pub fn scrollTo(a: *App, r: Rect, clip: Rect) void {
    if (r.x0 >= a.size.x - app_mod.inspector_w) a.inspector_scroll += r.center().y - clip.center().y;
}

/// The position in the scan under a point of the window.
pub fn sourceAt(a: *const App, screen: Vec) Vec {
    return a.shown(a.doc.?).view().toSource(a.toFrame(screen));
}

pub fn sampleAt(a: *const App, screen: Vec) ?f32 {
    const d = a.doc orelse return null;
    const p = a.sourceAt(screen);
    return d.proxy.sample(p.x, p.y);
}

pub fn pan(a: *App, by: Vec) void {
    const k = a.scale / a.zoom;
    // Keep the picture reachable.
    const b = a.shown(a.doc.?).geometry.bounds();
    a.center.x = std.math.clamp(a.center.x - by.x * k, b.x0, b.x1);
    a.center.y = std.math.clamp(a.center.y - by.y * k, b.y0, b.y1);
    a.fit = false;
}

pub fn sourceToScreen(a: *const App, p: Vec) Vec {
    return a.toScreen(a.shown(a.doc.?).view().toFrame(p));
}
