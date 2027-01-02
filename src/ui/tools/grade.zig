//! *Grade*: exposure, contrast and paper grades, and the color wheels.
const std = @import("std");
const c = @import("c");
const tone = @import("../../pipeline/tone/tone.zig");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const strip_mod = @import("../../pipeline/tone/strip.zig");
const toning = @import("../../pipeline/monochrome/toning.zig");
const dials = @import("../../app/color_panel/dials.zig");
const modes = @import("../../document/modes.zig");
const Chroma = @import("../../pipeline/color/wheels.zig").Chroma;
const Wheel = @import("../../pipeline/color/wheels.zig").Wheel;
const Wheels = @import("../../pipeline/color/wheels.zig").Wheels;
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const Strip = strip_mod.Strip;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Rect = geo.Rect;

pub fn gradeSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const t = &d.edit.tone;
    const pct = dials.part;
    const testing = a.tool == .strip;
    if (u.button(col.row(24), "Test strip", .{ .on = testing })) a.setTool(if (testing) .view else .strip);
    if (testing) {
        col.y += 6;
        const s = &a.strip;
        if (modes.of(d.edit.medium).grades) {
            if (u.segmented(col.row(24), &.{ "Exposures", "Grades" }, @backingInt(s.tests))) |i| s.tests = @fromBackingInt(@intCast(i));
            col.y += 6;
        }
        for (Column.cells(col.row(24), Strip.counts.len), Strip.counts, [_][]const u8{ "5 steps", "7 steps", "9 steps" }) |r, n, name| {
            if (u.button(r, name, .{ .on = s.steps == n })) s.steps = n;
        }
        col.y += 6;
        switch (s.tests) {
            .exposure => for (Column.cells(col.row(24), Strip.sizes.len), Strip.sizes, [_][]const u8{ "1/3 stop", "1/2 stop", "1 stop" }) |r, size, name| {
                if (u.button(r, name, .{ .on = s.step == size })) s.step = size;
            },
            .grade => for (Column.cells(col.row(24), Strip.grade_sizes.len), Strip.grade_sizes, [_][]const u8{ "1/2 grade", "1 grade" }) |r, size, name| {
                if (u.button(r, name, .{ .on = s.grade_step == size })) s.grade_step = size;
            },
        }
        col.y += 6;
        const turn = s.turned(a.rectToScreen(a.shown(d).geometry.crop));
        if (u.segmented(col.row(24), &.{ "Vertical", "Horizontal" }, @backingInt(turn))) |i| {
            const to: Strip.Turn = @fromBackingInt(@intCast(i));
            if (to != turn) s.* = s.laid(to);
        }
    }
    col.y += 6;
    _ = u.slider(col.row(24), "Exposure", &t.exposure, dials.exposure);
    _ = u.slider(col.row(24), "Contrast", &t.contrast, pct);
    _ = u.slider(col.row(24), "Pivot", &t.pivot, dials.pivot);
    col.y += 6;
    if (modes.of(d.edit.medium).grades) {
        if (u.segmented(col.row(24), &.{ "One grade", "Split grade" }, @intFromBool(t.printing.split))) |i| {
            if (i == 1 and !t.printing.split) t.printing = .splitLike(t.printing.grade);
            if (i == 0) t.printing.split = false;
        }
        a.printingSliders(col, &t.printing, 0);
        col.y += 6;
    }
    if (modes.of(d.edit.medium).channels == .three) {
        a.colorSliders(col, t, &d.edit.wheels, &d.edit.chroma, 0);
    } else {
        _ = u.slider(col.row(24), "Lift", &t.lift, pct);
        _ = u.slider(col.row(24), "Gamma", &t.gamma, pct);
        _ = u.slider(col.row(24), "Gain", &t.gain, pct);
    }
    col.y += 6;
    _ = u.slider(col.row(24), "Shadows", &t.shadows, pct);
    _ = u.slider(col.row(24), "Highlights", &t.highlights, pct);
    const ends = dials.softEnd(d.edit.medium);
    _ = u.slider(col.row(24), "Toe", &t.toe, ends);
    if (modes.of(d.edit.medium).channels == .three) {
        _ = u.slider(col.row(24), "Roll-off", &d.edit.roll_off, dials.roll_off);
    } else _ = u.slider(col.row(24), "Shoulder", &t.shoulder, ends);
}

const wheel_size = 90;

/// The wheels and how strong the colors are: of the picture, or of a mask,
/// with a salt. `level` has lift, gamma and gain.
pub fn colorSliders(a: *App, col: *Column, level: anytype, w: *Wheels, chroma: *Chroma, salt: u64) void {
    const u = &a.ui;
    const cells = Column.cells(col.row(24 + wheel_size + 8 + 16 + 6 + 24 + 2 + 24), 3);
    colorWheel(a, cells[0], &level.lift, &w.lift, salt, .{ "Lift", "Lift color", "Lift wheel", "Lift red", "Lift green", "Lift blue", "Reset lift" });
    colorWheel(a, cells[1], &level.gamma, &w.gamma, salt, .{ "Gamma", "Gamma color", "Gamma wheel", "Gamma red", "Gamma green", "Gamma blue", "Reset gamma" });
    colorWheel(a, cells[2], &level.gain, &w.gain, salt, .{ "Gain", "Gain color", "Gain wheel", "Gain red", "Gain green", "Gain blue", "Reset gain" });
    col.y += 6;
    const part = dials.salted(dials.part, salt);
    _ = u.slider(col.row(24), "Saturation", &chroma.saturation, part);
    _ = u.slider(col.row(24), "Color boost", &chroma.boost, part);
    _ = u.slider(col.row(24), "Hue shift", &chroma.hue, dials.salted(dials.hue_shift, salt));
}

/// As in Resolve: the color on the wheel, the level on the ring under it,
/// and their numbers.
fn colorWheel(a: *App, cell: Rect, level: *f32, w: *Wheel, salt: u64, names: [7][]const u8) void {
    const u = &a.ui;
    const limits = dials.salted(dials.wheel, salt);
    const size = wheel_size;
    const r = rect(@round(cell.center().x - size / 2), cell.y0, size, cell.height());
    const can = level.* != 0 or !std.meta.eql(w.*, .{});
    if (a.wheelTitle(r, names[0], names[6], limits.salt, can, can)) {
        level.* = 0;
        w.* = .{};
    }
    const plate = rect(r.x0, r.y0 + 24, size, size);
    const who = ui_mod.id(names[1]) +% salt;
    u.explain(plate, names[1]);
    if (u.grab(plate, who) and u.in.clicks == 2) {
        w.* = .{};
    } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) {
        const k: f32 = if (u.in.shift) 0.001 else 0.01;
        w.push(.{ u.in.delta.x * k, -u.in.delta.y * k }, limits.max);
    }
    if (u.hot(plate, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
    const at = w.place();
    const rolled = std.mem.findScalar(ui_mod.Id, &u.lit, ui_mod.id(names[3]) +% salt) != null;
    // Numbers can put it beyond the edge.
    const far = @max(1, std.math.hypot(at[0], at[1]));
    u.wheel(plate, .{ .x = at[0] / far, .y = at[1] / far }, rolled or u.active == who);

    const turned = std.mem.findScalar(ui_mod.Id, &u.lit, ui_mod.id(names[0]) +% salt) != null;
    u.jog(rect(r.x0, plate.y1 + 8, size, 16), names[2], level, limits, turned);
    const y = plate.y1 + 30;
    const reach = 75 * (limits.max - limits.min);
    _ = u.number(rect(r.x0, y, size, 24), names[0], level, limits, reach, theme.dim);
    const colors = [_]f32{ 25, 145, 265 };
    // Close together, for -100 to fit.
    const each = (size - 4) / 3;
    for (0.., [_]*f32{ &w.red, &w.green, &w.blue }, names[3..6], colors) |i, v, name, hue| {
        const box = rect(r.x0 + @as(f32, @floatFromInt(i)) * (each + 2), y + 26, each, 24);
        _ = u.number(box, name, v, limits, reach, toning.swatch(hue));
    }
}

/// Whether the button to reset it was pressed.
pub fn wheelTitle(a: *App, r: Rect, name: []const u8, reset_name: []const u8, salt: u64, lit: bool, can: bool) bool {
    const u = &a.ui;
    u.label(rect(r.x0 + 2, r.y0, r.width(), 20), name, .body, if (lit) theme.text else theme.dim, .left);
    const reset = rect(r.x1 - 20, r.y0, 20, 20);
    const back = ui_mod.id(reset_name) +% salt;
    u.explain(reset, reset_name);
    u.note(.{ .kind = .button, .name = reset_name, .at = reset, .enabled = can });
    const over = can and u.hot(reset, back);
    _ = u.grab(reset, back);
    u.label(reset, "↺", .strong, if (!can) theme.line else if (over) theme.text else theme.dim, .center);
    return over and u.active == back and u.in.released;
}

/// The grade of the paper, or the two times of a split grade.
pub fn printingSliders(a: *App, col: *Column, p: *tone.Printing, which: usize) void {
    const u = &a.ui;
    if (p.split) {
        // Reset to the times closest to grade 2.
        const usual: tone.Printing = .{};
        var time: Ui.Slider = .{ .min = tone.Printing.shortest, .max = 2, .default = usual.soft, .decimals = 1, .signed = true, .salt = which };
        _ = u.slider(col.row(24), "Filter 00", &p.soft, time);
        time.default = usual.hard;
        _ = u.slider(col.row(24), "Filter 5", &p.hard, time);
        return;
    }
    // Dragging goes smoothly, and the grade follows in halves.
    const drag = &a.grade_drag[which];
    if (tone.Printing.snap(drag.*) != p.grade) drag.* = p.grade;
    var buf: [8]u8 = undefined;
    _ = u.slider(col.row(24), "Paper grade", drag, .{ .min = tone.Printing.softest, .max = tone.Printing.hardest, .default = tone.Printing.neutral, .text = tone.Printing.name(drag.*, &buf), .salt = which });
    p.grade = tone.Printing.snap(drag.*);
}
