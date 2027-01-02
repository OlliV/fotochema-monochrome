//! *Presence* and *Detail*.
const detail = @import("../../pipeline/detail/detail.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const dials = @import("../../app/color_panel/dials.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const Ui = ui_mod.Ui;

pub fn presenceSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const p = &d.edit.presence;
    const pct = dials.part;
    _ = u.slider(col.row(24), "Texture", &p.texture, pct);
    _ = u.slider(col.row(24), "Clarity", &p.clarity, pct);
    _ = u.slider(col.row(24), "Dehaze", &p.dehaze, pct);
}

pub fn detailSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const v = &d.edit.detail;
    const usual: detail.Detail = .{};
    const pct: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0 };
    _ = u.slider(col.row(24), "Sharpening", &v.sharpen, dials.sharpening);
    _ = u.slider(col.row(24), "Radius", &v.radius, .{ .min = 0.5, .max = 5, .default = usual.radius, .decimals = 1, .unit = " px" });
    _ = u.slider(col.row(24), "Masking", &v.masking, .{ .min = 0, .max = 1, .default = usual.masking, .scale = 100, .decimals = 0 });
    col.y += 6;
    _ = u.slider(col.row(24), "Blur", &v.blur, pct);
    const spread = col.row(24);
    u.explain(spread, "Blur radius");
    _ = u.slider(spread, "Radius", &v.blur_radius, .{ .min = 0.5, .max = 60, .default = usual.blur_radius, .decimals = 1, .unit = " px", .salt = 2 });
    _ = u.slider(col.row(24), "Keep edges", &v.keep_edges, pct);
}
