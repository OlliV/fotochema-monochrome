//! Where the folders and pictures of the browser are, and scrolling them.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const browser = @import("browser.zig");
const Ui = ui_mod.Ui;
const Rect = geo.Rect;
const theme = ui_mod.theme;
const rect = ui_mod.rect;

/// A scrolling arrangement of folders and pictures.
pub const Area = struct {
    body: Rect = rect(0, 0, 0, 0),
    scroll: f32 = 0,
    columns: usize = browser.columns,
    tile_w: f32 = 0,
    picture_h: f32 = 0,
    folders: usize = 0,
    /// Scroll to the item named `reveal` at the next opportunity.
    reveal: bool = false,

    pub fn fit(r: *Area, body: Rect, across: usize) void {
        r.body = body;
        r.columns = across;
        const n: f32 = @floatFromInt(across);
        r.tile_w = @floor((body.width() - 2 * browser.pad - browser.gap * (n - 1)) / n);
        r.picture_h = @floor(r.tile_w * 0.76);
    }
    pub fn folder(r: *const Area, i: usize) Rect {
        return rect(r.body.x0 + 4, r.body.y0 + 4 - r.scroll + browser.folder_h * @as(f32, @floatFromInt(i)), r.body.width() - 8, browser.folder_h);
    }
    pub fn picture(r: *const Area, i: usize) Rect {
        const below: f32 = if (r.folders > 0) r.folder(r.folders).y0 + 4 else r.body.y0 + browser.pad - r.scroll;
        return rect(
            r.body.x0 + browser.pad + (r.tile_w + browser.gap) * @as(f32, @floatFromInt(i % r.columns)),
            below + (r.picture_h + browser.caption_h + browser.gap) * @as(f32, @floatFromInt(i / r.columns)),
            r.tile_w,
            r.picture_h + browser.caption_h,
        );
    }
    pub fn show(r: *Area, item: Rect) void {
        if (item.y0 < r.body.y0) r.scroll -= r.body.y0 - item.y0 + browser.gap;
        if (item.y1 > r.body.y1) r.scroll += item.y1 - r.body.y1 + browser.gap;
    }
    /// Follow the scroll wheel, within `pictures` and the folders.
    pub fn wheel(r: *Area, u: *const Ui, pictures: usize) void {
        if (u.hovering(r.body)) r.scroll -= u.in.scroll.y;
        const end = r.height(pictures);
        r.scroll = std.math.clamp(r.scroll, 0, @max(0, end - r.body.height()));
    }
    pub fn height(r: *const Area, pictures: usize) f32 {
        const last = if (pictures > 0) r.picture(pictures - 1) else if (r.folders > 0) r.folder(r.folders - 1) else return 0;
        return last.y1 + r.scroll + browser.pad - r.body.y0;
    }
    pub fn bar(r: *const Area, u: *Ui, pictures: usize) void {
        const all = r.height(pictures);
        const h = r.body.height();
        if (all <= h) return;
        const size = @max(24, h * h / all);
        u.box(rect(r.body.x1 - 6, r.body.y0 + (h - size) * r.scroll / (all - h), 3, size), theme.line, 1.5);
    }
};
