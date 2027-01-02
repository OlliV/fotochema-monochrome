//! *Curve*: the point curve and the paper zones.
const std = @import("std");
const c = @import("c");
const tone = @import("../../pipeline/tone/tone.zig");
const curve = @import("../../pipeline/tone/curve.zig");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const inset = ui_mod.inset;
const grey = ui_mod.grey;
const alpha = ui_mod.alpha;
const Rect = geo.Rect;
const Vec = geo.Vec;

/// Click to add a point, drag it, and double-click it or drag it away to
/// remove it.
pub fn curveSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const in_color = App.inColor(d);
    const own = &d.edit.channel_curves;
    const four = [_]*curve.Curve{ &d.edit.tone.curve, &own.red, &own.green, &own.blue };
    const shades = [_]ui_mod.Color{ grey(0.9), .{ 0.95, 0.3, 0.26, 1 }, .{ 0.32, 0.8, 0.36, 1 }, .{ 0.36, 0.56, 1, 1 } };
    if (in_color) curveChannels(a, col.row(24), four, &shades) else a.curve_channel = 0;
    const channel = a.curve_channel;
    const k = four[channel];
    const r = col.row(210);
    u.explain(r, "Graph");
    u.box(r, theme.well, 4);
    const p: Rect = .{ .x0 = r.x0 + 12, .y0 = r.y0 + 12, .x1 = r.x1 - 12, .y1 = r.y1 - 20 };
    const on = struct {
        fn at(b: Rect, q: [2]f32) Vec {
            return .{ .x = std.math.lerp(b.x0, b.x1, q[0]), .y = std.math.lerp(b.y1, b.y0, q[1]) };
        }
    }.at;
    const here: [2]f32 = .{ (u.mouse.x - p.x0) / p.width(), (p.y1 - u.mouse.y) / p.height() };

    const who = ui_mod.id("point curve");
    var near: ?usize = null;
    for (k.slice(), 0..) |q, i| {
        const s = on(p, q);
        const off = @abs(s.x - u.mouse.x);
        if (off < 4 or off < 9 and @abs(s.y - u.mouse.y) < 9) near = i;
    }
    if (u.grab(r, who)) {
        a.curve_point = null;
        if (near != null and u.in.clicks == 2) {
            k.remove(near.?);
            near = null;
        } else if (near) |i| {
            if (k.len > 0 or i == 0 or i == 1) a.curve_point = i;
        } else if (here[0] > 0 and here[0] < 1) {
            a.curve_point = k.insert(.{ here[0], std.math.clamp(here[1], 0, 1) });
            if (a.curve_point == null) a.notify("{d} points is the most a curve can have", .{curve.max});
        }
    } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) if (a.curve_point) |i| {
        if (k.len == 0) k.start();
        const away = 40;
        if (i > 0 and i + 1 < k.len and !inset(r, -away).contains(u.mouse)) {
            k.remove(i);
            a.curve_point = null;
        } else k.move(i, here);
    };
    if (u.active != who) a.curve_point = null;
    if (u.hot(r, who)) u.cursor = if (near != null) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;

    // Zones, across and up.
    for (curve.zones, 0..) |name, i| {
        const s = on(p, @splat(curve.toneOfZone(@floatFromInt(i))));
        const shade = grey(if (i == 5) 0.24 else 0.14);
        u.box(rect(s.x - 0.5, p.y0, 1, p.height()), shade, 0);
        u.box(rect(p.x0, s.y - 0.5, p.width(), 1), shade, 0);
        u.label(rect(s.x - 14, p.y1 + 4, 28, 12), name, .body, theme.faint, .center);
    }
    u.line(on(p, .{ 0, 0 }), on(p, .{ 1, 1 }), grey(0.28), 1);
    // The tone under the pointer, before the curve.
    if (a.viewer().contains(u.mouse)) if (a.sampleAt(u.mouse)) |t| {
        var plain = d.edit.tone;
        if (channel == 0) plain.curve = .{};
        const x = if (in_color) found: {
            var e = d.edit;
            e.tone = plain;
            const at = a.sourceAt(u.mouse);
            if (channel > 0) {
                @as([3]*curve.Curve, .{ &e.channel_curves.red, &e.channel_curves.green, &e.channel_curves.blue })[channel - 1].* = .{};
                break :found d.toneOfChannel(&e, at.x, at.y, channel - 1) orelse 0;
            }
            e.channel_curves = .{};
            break :found d.toneOfColors(&e, at.x, at.y) orelse 0;
        } else tone.apply(plain, t);
        u.box(rect(on(p, .{ x, 0 }).x - 0.5, p.y0, 1, p.height()), alpha(theme.accent, 0.8), 0);
    };
    // The chosen one on top of the others, which only show if they do something.
    for (four, shades, 0..) |other, shade, i| if (in_color and i != channel and other.len > 0) drawCurve(u, p, other, alpha(shade, 0.4), 1);
    drawCurve(u, p, k, shades[channel], 1.5);
    for (k.slice(), 0..) |q, i| {
        const s = on(p, q);
        const chosen = a.curve_point == i or a.curve_point == null and near == i and u.hovering(r);
        u.box(rect(s.x - 4, s.y - 4, 8, 8), grey(0.05), 4);
        u.box(rect(s.x - 3, s.y - 3, 6, 6), if (chosen) theme.accent else grey(0.97), 3);
    }
    col.y += 6;
    const row = col.row(24);
    var buf: [64]u8 = undefined;
    const hints = [_][]const u8{ "Click to add a point", "Up for red, down for cyan", "Up for green, down for magenta", "Up for blue, down for yellow" };
    const text = if (channel > 0 and u.hovering(r) and here[0] >= 0 and here[0] <= 1)
        std.fmt.bufPrint(&buf, "{d:.0}% becomes {d:.0}%", .{ here[0] * 100, k.eval(here[0]) * 100 }) catch ""
    else if (u.hovering(r) and here[0] >= 0 and here[0] <= 1)
        std.fmt.bufPrint(&buf, "Zone {s} becomes {s}", .{ curve.zoneName(here[0]), curve.zoneName(k.eval(here[0])) }) catch ""
    else
        hints[channel];
    u.label(row, text, .body, theme.dim, .left);
}

/// Which curve the graph is for: a circle each for all channels, red, green and blue. Those
/// that aren't straight have a dot in them.
fn curveChannels(a: *App, row: Rect, four: [4]*curve.Curve, shades: *const [4]ui_mod.Color) void {
    const u = &a.ui;
    for (four, shades, [_][]const u8{ "All channels", "Red channel", "Green channel", "Blue channel" }, 0..) |k, shade, name, i| {
        const cell = rect(row.x0 + 30 * @as(f32, @floatFromInt(i)), row.y0, 28, row.height());
        const chosen = a.curve_channel == i;
        u.explain(cell, name);
        u.note(.{ .kind = .button, .name = name, .at = cell, .on = chosen });
        const who = ui_mod.id(name);
        if (u.grab(cell, who)) {
            if (u.in.clicks == 2) k.* = .{};
            a.curve_channel = i;
            a.curve_point = null;
        }
        const over = u.hot(cell, who);
        if (chosen or over) u.box(cell, if (chosen) theme.control_hot else theme.control, 4);
        const at = cell.center();
        u.border(rect(at.x - 7, at.y - 7, 14, 14), alpha(shade, if (chosen or over) 1 else 0.7), 7, if (chosen) 2.5 else 1.5);
        if (k.len > 0) u.box(rect(at.x - 2.5, at.y - 2.5, 5, 5), shade, 2.5);
    }
}

fn drawCurve(u: *Ui, p: Rect, k: *const curve.Curve, shade: ui_mod.Color, width: f32) void {
    const steps = 96;
    var last: Vec = undefined;
    for (0..steps + 1) |i| {
        const x = @as(f32, @floatFromInt(i)) / steps;
        const next: Vec = .{ .x = std.math.lerp(p.x0, p.x1, x), .y = std.math.lerp(p.y1, p.y0, std.math.clamp(k.eval(x), 0, 1)) };
        if (i > 0) u.line(last, next, shade, width);
        last = next;
    }
}
