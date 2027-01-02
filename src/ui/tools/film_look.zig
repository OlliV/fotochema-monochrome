//! *Film look*: only the controls. What they do is in `src/pipeline/color/film_look/`.
const std = @import("std");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const film_look = @import("../../pipeline/color/film_look/film_look.zig");
const stocks = @import("../../pipeline/color/film_look/stocks.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;

pub fn filmLookSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.film_look;
    const usual: film_look.Settings = .{};
    const part: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0, .unit = "%", .salt = 6 };
    const names = comptime std.enums.values(stocks.Name);
    const across = 4;
    comptime std.debug.assert(names.len % across == 0);

    // Each box works on its own, also without a stock. All of it is always there, so that
    // nothing moves away under the mouse.
    var stock = box(u, col, 24 + names.len / across * 30 + 48);
    const heading = stock.row(24);
    u.label(heading, "Stock", .strong, theme.text, .left);
    if (s.stock != .none and stocks.get(s.stock) == null) u.label(heading, "Its file can’t be read", .body, theme.accent, .right);
    var i: usize = 0;
    while (i < names.len) : (i += across) {
        for (Column.cells(stock.row(24), across), names[i..][0..across]) |r, name| {
            if (u.button(r, name.title(), .{ .on = s.stock == name })) s.stock = name;
        }
        stock.y += 6;
    }
    _ = u.slider(stock.row(24), "Amount", &s.amount, App.with(part, usual.amount));
    _ = u.slider(stock.row(24), "Bleach", &s.bleach, App.with(part, usual.bleach));

    var grain = box(u, col, 72);
    _ = u.slider(grain.row(24), "Grain", &s.grain, part);
    _ = u.slider(grain.row(24), "Grain size", &s.grain_size, App.with(part, usual.grain_size));
    _ = u.slider(grain.row(24), "Grain style", &s.grain_style, App.with(part, usual.grain_style));

    var halation = box(u, col, 48);
    _ = u.slider(halation.row(24), "Halation", &s.halation, part);
    _ = u.slider(halation.row(24), "Radius", &s.halation_radius, App.with(part, usual.halation_radius));

    var bloom = box(u, col, 24);
    _ = u.slider(bloom.row(24), "Bloom", &s.bloom, part);
}

/// Around things that belong together, `height` in all.
fn box(u: *Ui, col: *Column, height: f32) Column {
    const edge = 8;
    const r = col.row(height + 2 * 4);
    u.box(r, theme.well, 5);
    col.y += 6;
    return .{ .x = r.x0 + edge, .w = r.width() - 2 * edge, .y = r.y0 + 4 };
}
