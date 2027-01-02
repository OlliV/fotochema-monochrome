//! A column of the side panel, which controls are put in from the top down.
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const rect = ui_mod.rect;
const Rect = geo.Rect;

pub const Column = struct {
    x: f32,
    w: f32,
    y: f32,
    pub fn row(col: *Column, h: f32) Rect {
        const r = rect(col.x, col.y, col.w, h);
        col.y += h;
        return r;
    }
    /// Two next to each other, the first with this share of the width.
    pub fn split(r: Rect, share: f32) [2]Rect {
        const gap = 6;
        const w = (r.width() - gap) * share;
        return .{ rect(r.x0, r.y0, w, r.height()), rect(r.x0 + w + gap, r.y0, r.width() - w - gap, r.height()) };
    }
    pub fn cells(r: Rect, comptime n: usize) [n]Rect {
        const gap = 6;
        const w = (r.width() - gap * (n - 1)) / @as(f32, n);
        var out: [n]Rect = undefined;
        for (&out, 0..) |*o, i| o.* = rect(r.x0 + (w + gap) * @as(f32, @floatFromInt(i)), r.y0, w, r.height());
        return out;
    }
};
