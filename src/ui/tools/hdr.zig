//! *HDR*.
const std = @import("std");
const c = @import("c");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const hdr = @import("../../pipeline/tone/hdr.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;

pub fn hdrSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.hdr;
    const usual: hdr.Settings = .starting;
    if (u.checkbox(col.row(20), "Enable HDR", s.enabled)) s.enabled = !s.enabled;
    if (!s.enabled) return;
    col.y += 4;
    const part: Ui.Slider = .{ .min = 0, .max = 1, .default = usual.smooth, .scale = 100, .decimals = 0, .unit = "%", .salt = 4 };
    _ = u.slider(col.row(24), "Above white", &s.stops, .{ .min = 0, .max = 3, .default = usual.stops, .decimals = 1, .unit = " EV" });
    // Digital color goes by the grade, which begins to make room for what is above white
    // where *Roll-off* does.
    const by_grade = d.edit.medium == .color_digital;
    if (!by_grade) _ = u.slider(col.row(24), "Start", &s.start, .{ .min = 0.5, .max = 0.98, .default = usual.start, .scale = 100, .decimals = 0, .unit = "%" });
    const negative = d.edit.tone.invert;
    if (d.edit.medium == .color_film) _ = u.slider(col.row(24), "Highlight color", if (negative) &s.color else &s.slide_color, .{ .min = 0, .max = 1, .default = if (negative) usual.color else usual.slide_color, .scale = 100, .decimals = 0, .unit = "%", .salt = 5 });
    if (!by_grade) _ = u.slider(col.row(24), "Smooth grain", &s.smooth, part);
    _ = u.slider(col.row(24), "Dim shadows", &s.dim, .{ .min = 0, .max = 2, .default = usual.dim, .decimals = 1, .unit = " EV" });
    var best: f32 = 1;
    const now = @log2(c.fc_hdr_room(&best));
    var buf: [96]u8 = undefined;
    const says: []const u8 = if (a.printed() != null)
        "Not shown while proofing"
    else if (a.marks != .none)
        "Not shown with clipping or zones"
    else if (best < 1.05)
        "This screen can’t show HDR"
    else if (App.inColor(d) and !a.goes_above)
        (if (by_grade) "Nothing is above white · raise Exposure or Gain" else "Nothing is as light as Start")
    else if (now < @min(s.stops, @log2(best)) - 0.05)
        std.fmt.bufPrint(&buf, "Room for {d:.1} EV · more on a dimmer screen", .{now}) catch ""
    else
        std.fmt.bufPrint(&buf, "The screen has room for {d:.1} EV", .{now}) catch "";
    u.label(col.row(20), says, .body, theme.dim, .left);
    u.label(col.row(20), "JPEG exports have it too, JPEG XL if asked", .body, theme.dim, .left);
}
