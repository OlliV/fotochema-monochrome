//! *Color slices*.
const std = @import("std");
const slices = @import("../../pipeline/color/slices.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const hues = @import("../../pipeline/masks/hues.zig");
const dials = @import("../../app/color_panel/dials.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const alpha = ui_mod.alpha;

/// One slice at a time, with a circle for each as for the curves of the channels.
pub fn slicesSection(a: *App, col: *Column, d: *Document) void {
    a.sliceSliders(col, &d.edit.slices, &a.slice, dials.slice_salt, .{ "Hue", "Saturation", "Density", "Center" });
}

/// Those of the picture or of a mask. The names are for scripts and tooltips.
pub fn sliceSliders(a: *App, col: *Column, all: *slices.Slices, picked: *slices.Name, salt: u64, names: [4][]const u8) void {
    const u = &a.ui;
    const row = col.row(24);
    for (std.enums.values(slices.Name), 0..) |n, i| {
        const cell = rect(row.x0 + 30 * @as(f32, @floatFromInt(i)), row.y0, 28, row.height());
        const one = all.at(n);
        const chosen = picked.* == n;
        const name = switch (n) {
            inline else => |known| comptime title: {
                const tag = @tagName(known);
                break :title [_]u8{std.ascii.toUpper(tag[0])} ++ tag[1..] ++ " slice";
            },
        };
        u.explain(cell, name);
        u.note(.{ .kind = .button, .name = name, .at = cell, .on = chosen });
        const who = ui_mod.id(name) +% salt;
        if (u.grab(cell, who)) {
            if (u.in.clicks == 2) one.* = .{};
            picked.* = n;
        }
        const over = u.hot(cell, who);
        if (chosen or over) u.box(cell, if (chosen) theme.control_hot else theme.control, 4);
        const at = cell.center();
        const rgb = hues.sample(n.hue(), 0.6);
        const shade: ui_mod.Color = .{ rgb[0], rgb[1], rgb[2], 1 };
        u.border(rect(at.x - 7, at.y - 7, 14, 14), alpha(shade, if (chosen or over) 1 else 0.7), 7, if (chosen) 2.5 else 1.5);
        if (!one.isNeutral()) u.box(rect(at.x - 2.5, at.y - 2.5, 5, 5), shade, 2.5);
    }
    const n = picked.*;
    var title: [16]u8 = undefined;
    const word = std.fmt.bufPrint(&title, "{s}", .{@tagName(n)}) catch unreachable;
    word[0] = std.ascii.toUpper(word[0]);
    u.label(row, word, .body, theme.dim, .right);
    col.y += 4;
    const strip = col.row(18);
    u.explain(strip, "Slice hues");
    const steps = 72;
    for (0..steps) |i| {
        const x = (@as(f32, @floatFromInt(i)) + 0.5) / steps;
        const x0 = strip.x0 + @round(strip.width() / steps * @as(f32, @floatFromInt(i)));
        const w = strip.x0 + @round(strip.width() / steps * @as(f32, @floatFromInt(i + 1))) - x0;
        const rgb = hues.sample(360 * x, 0.6);
        u.box(rect(x0, strip.y0 + 3, w, 9), .{ rgb[0], rgb[1], rgb[2], 1 }, 0);
        var red = theme.accent;
        red[3] *= slices.Ring.share(all.*, n, 360 * x);
        u.box(rect(x0, strip.y0 + 13, w, 3), red, 0);
    }
    const s = all.at(n);
    const part = dials.salted(dials.part, salt + @as(u64, @backingInt(n)));
    for ([_][]const u8{ "Hue", "Saturation", "Density", "Center" }, names, [_]*f32{ &s.hue, &s.saturation, &s.density, &s.center }) |label, name, v| {
        const line = col.row(24);
        u.explain(line, name);
        _ = u.slider(line, label, v, part);
    }
    var buf: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "Hue: left to {s}, right to {s}", .{ @tagName(n.previous()), @tagName(n.next()) }) catch "";
    u.label(col.row(20), text, .body, theme.dim, .left);
}
