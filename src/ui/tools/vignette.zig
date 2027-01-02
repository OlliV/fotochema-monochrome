//! *Vignette*.
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const Vignette = @import("../../pipeline/tone/vignette.zig").Vignette;
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const Ui = ui_mod.Ui;

pub fn vignetteSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const v = &d.edit.vignette;
    const defaults: Vignette = .{};
    const part: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0, .unit = "%", .salt = 3 };
    _ = u.slider(col.row(24), "Edges", &v.edges, .{ .min = -3, .max = 3, .default = 0, .signed = true });
    _ = u.slider(col.row(24), "Midpoint", &v.midpoint, App.with(part, defaults.midpoint));
    _ = u.slider(col.row(24), "Roundness", &v.roundness, App.with(part, defaults.roundness));
    _ = u.slider(col.row(24), "Feather", &v.feather, App.with(part, defaults.feather));
}
