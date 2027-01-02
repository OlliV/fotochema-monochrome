//! Lines and marks drawn over the picture.
const std = @import("std");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const grey = ui_mod.grey;
const Vec = geo.Vec;

pub fn add(p: Vec, q: Vec) Vec {
    return .{ .x = p.x + q.x, .y = p.y + q.y };
}

pub fn scaled(p: Vec, k: f32) Vec {
    return .{ .x = p.x * k, .y = p.y * k };
}

/// A line that shows on any tone.
pub const pale = grey(1);

pub fn outline(u: *Ui, p: Vec, q: Vec, strength: f32, ink: ui_mod.Color) void {
    u.line(p, q, .{ 0, 0, 0, 0.35 * strength }, 3);
    u.line(p, q, .{ ink[0], ink[1], ink[2], strength }, 1);
}

pub fn circle(u: *Ui, m: Vec, r: f32, strength: f32) void {
    u.border(rect(m.x - r - 1, m.y - r - 1, 2 * r + 2, 2 * r + 2), .{ 0, 0, 0, 0.4 * strength }, r + 1, 1);
    u.border(rect(m.x - r, m.y - r, 2 * r, 2 * r), .{ 1, 1, 1, strength }, r, 1);
}

pub fn drawPin(u: *Ui, m: Vec, chosen: bool) void {
    u.box(rect(m.x - 7, m.y - 7, 14, 14), grey(0.05), 7);
    u.box(rect(m.x - 6, m.y - 6, 12, 12), grey(0.97), 6);
    u.box(rect(m.x - 3.5, m.y - 3.5, 7, 7), if (chosen) theme.accent else grey(0.3), 3.5);
}

/// Part of a circle, in dashes if asked for.
pub fn arc(u: *Ui, m: Vec, r: f32, from: f32, to: f32, dashed: bool, strength: f32, ink: ui_mod.Color) void {
    const steps: usize = @intFromFloat(std.math.clamp(@abs(to - from) * @sqrt(r) * 1.6, 8, 64));
    var last: Vec = undefined;
    for (0..steps + 1) |i| {
        const t = std.math.lerp(from, to, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps)));
        const p: Vec = .{ .x = m.x + r * @cos(t), .y = m.y + r * @sin(t) };
        if (i > 0 and (!dashed or i % 2 == 0)) outline(u, last, p, strength, ink);
        last = p;
    }
}
