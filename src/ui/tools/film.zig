//! *Film*: the film base and range.
const document = @import("../../document/document.zig");
const dials = @import("../../app/color_panel/dials.zig");
const modes = @import("../../document/modes.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;

pub fn filmSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const t = &d.edit.tone;
    if (modes.of(d.edit.medium).polarity) {
        if (u.segmented(col.row(26), &.{ "Negative", "Positive" }, if (t.invert) 0 else 1)) |i| a.setInvert(i == 0);
        col.y += 8;
    }
    const b = Column.cells(col.row(24), 3);
    if (u.button(b[0], "Auto", .{})) d.autoLevels() catch {};
    const each = modes.of(d.edit.medium).levels == .each;
    if (u.button(b[1], if (t.invert) "Pick base" else "Pick white", .{ .on = a.tool == .pick_base })) a.setTool(.pick_base);
    if ((t.invert or each) and u.button(b[2], if (t.invert) "Pick highlight" else "Pick black", .{ .on = a.tool == .pick_white })) a.setTool(.pick_white);
    col.y += 4;
    if (each) {
        const m = &d.edit.colors;
        if (!m.measured) return;
        const first = &d.origin().colors;
        var base = m.base();
        var range = m.range();
        const based = u.slider(col.row(24), if (t.invert) "Film base" else "White point", &base, dials.densityOfColors(first.base()));
        if (based) m.setBase(base);
        const ranged = u.slider(col.row(24), "Range", &range, dials.range(first.range()));
        if (ranged) m.setRange(range);
        // Exactly, or there would still be something to reset.
        if ((based or ranged) and d.origin().tone.invert == t.invert and m.isNear(first)) m.* = first.*;
        return;
    }
    const start = d.origin().tone;
    // Shown as density, so a larger number is darker film.
    var density = -t.base;
    if (u.slider(col.row(24), if (t.invert) "Film base" else "White point", &density, dials.density(start.base))) t.base = -density;
    if (t.invert) _ = u.slider(col.row(24), "Range", &t.range, dials.range(start.range));
}
