//! *Toning*.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const toning = @import("../../pipeline/monochrome/toning.zig");
const dials = @import("../../app/color_panel/dials.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Rect = geo.Rect;

pub fn toningSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const t = &d.edit.toning;
    var i: usize = 0;
    while (i < toning.looks.len) : (i += 3) {
        for (Column.cells(col.row(24), 3), toning.looks[i..][0..3]) |r, look| {
            var like = look.toning;
            like.mode = t.mode;
            const on = t.sameLook(&like);
            if (u.button(r, look.name, .{ .on = on })) {
                const mode = t.mode;
                t.* = if (on) .{} else look.toning;
                t.mode = mode;
            }
        }
        col.y += 6;
    }
    const usual: toning.Toning = .{};
    // Not just Split, which is one of the looks.
    if (u.segmented(col.row(26), &.{ "Split toning", "Tritone" }, @backingInt(t.mode))) |m| t.mode = @fromBackingInt(@intCast(m));
    col.y += 8;
    const three = t.mode == .tritone;
    const size: f32 = if (three) 90 else 116;
    const row = col.row(24 + size + 8 + 24);
    const wheels: [3]Rect = if (three) Column.cells(row, 3) else blk: {
        const two = Column.cells(row, 2);
        break :blk .{ two[0], undefined, two[1] };
    };
    tintWheel(a, wheels[0], size, &t.shadows, usual.shadows, .{ "Shadows", "Shadow color", "Shadow hue", "Shadow amount", "Reset shadow toning" });
    if (three) tintWheel(a, wheels[1], size, &t.midtones, usual.midtones, .{ "Midtones", "Midtone color", "Midtone hue", "Midtone amount", "Reset midtone toning" });
    tintWheel(a, wheels[2], size, &t.highlights, usual.highlights, .{ "Highlights", "Highlight color", "Highlight hue", "Highlight amount", "Reset highlight toning" });
    col.y += 6;
    _ = u.slider(col.row(24), "Blending", &t.blending, dials.blending);
    if (three) _ = u.slider(col.row(24), "Mid blending", &t.midtone_blending, dials.midtone_blending);
    _ = u.slider(col.row(24), "Balance", &t.balance, dials.part);
}

/// A tint as on the color wheels of Resolve, for what the trackballs of
/// its panel do: a title, the wheel, and its hue and amount below.
fn tintWheel(a: *App, cell: Rect, size: f32, t: *toning.Tint, usual: toning.Tint, names: [5][]const u8) void {
    const u = &a.ui;
    const lit = std.mem.findScalar(ui_mod.Id, &u.lit, ui_mod.id(names[2])) != null or std.mem.findScalar(ui_mod.Id, &u.lit, ui_mod.id(names[3])) != null;
    // No wider than the wheel, for the title and the button to belong to it.
    const r = rect(@round(cell.center().x - size / 2), cell.y0, size, cell.height());
    if (a.wheelTitle(r, names[0], names[4], 0, t.amount > 0, !std.meta.eql(t.*, usual))) t.* = usual;

    const w = rect(r.x0, r.y0 + 24, size, size);
    const who = ui_mod.id(names[1]);
    u.explain(w, names[1]);
    // Relative, as with the sliders, so that taking hold changes nothing.
    if (u.grab(w, who) and u.in.clicks == 2) {
        t.* = usual;
    } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) {
        // The dot lags behind the pointer a little, for finer steps than
        // the size of the wheel would give.
        const k: f32 = if (u.in.shift) 0.002 else 0.02;
        dials.pushTint(t, .{ u.in.delta.x * k, -u.in.delta.y * k });
    }
    if (u.hot(w, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
    const at = dials.place(t.*);
    u.wheel(w, .{ .x = at[0], .y = at[1] }, lit or u.active == who);

    const numbers = Column.cells(rect(r.x0 + 1, w.y1 + 8, r.width() - 2, 24), 2);
    var around = dials.hue;
    around.default = usual.hue;
    // Without an amount choosing a color would show nothing.
    if (u.number(numbers[0], names[2], &t.hue, around, 150, toning.swatch(t.hue)) and t.amount == 0 and u.in.clicks != 2) t.amount = 0.25;
    _ = u.number(numbers[1], names[3], &t.amount, dials.amount, 150, theme.faint);
}
