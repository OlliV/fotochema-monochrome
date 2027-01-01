//! Choosing the process, which is how the colors of the camera are read, and finding it with
//! a color chart.
const std = @import("std");
const camera_profile = @import("../camera_profile/camera_profile.zig");
const profiles = @import("../camera_profile/library.zig");
const Text = @import("../text.zig").Text;
const App = @import("app.zig").App;

pub fn useProcess(a: *App, value: []const u8) void {
    const d = a.doc orelse return;
    const Settings = camera_profile.Settings;
    d.edit.camera_profile = if (camera_profile.isProfile(value))
        .{ .kind = .file, .file = Text(160).from(value) orelse return, .gamma = d.edit.camera_profile.gamma, .tone_curve = d.edit.camera_profile.tone_curve }
    else
        .{ .kind = std.meta.stringToEnum(Settings.Kind, value) orelse return };
    // It was found in one light, and is for pictures in the same.
    if (camera_profile.chartFor(&d.edit.camera_profile)) |of| if (of.suits(&d.source.info)) {
        d.edit.source.wb_r, d.edit.source.wb_b = of.white_balance;
        a.notify("The white balance is that of the chart too", .{});
    };
}

/// Find how the camera saw the chart, and keep that as a process.
pub fn matchChart(a: *App) void {
    const d = a.doc orelse return;
    const quad = a.chart_at orelse return a.notify("Drag across the chart first, from corner to corner", .{});
    if (!quad.isSound()) return a.notify("The corners are crossed", .{});
    const found = d.matchChart(quad) orelse return;
    const m = found catch |e| return switch (e) {
        error.Outside => a.notify("Part of the chart is outside the picture", .{}),
        error.TooLight => a.notify("The chart is overexposed. Take the picture again with less light", .{}),
        error.TooDark => a.notify("The chart is too dark to go by", .{}),
        error.NoChart => a.notify("These don’t look like the patches of a chart. Drag the corners onto its corner patches", .{}),
    };
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const info = &d.source.info;
    const l = profiles.library() orelse return a.notify("There is no folder to keep processes in", .{});
    const stem = std.fmt.allocPrint(arena.allocator(), "{s} chart", .{std.fs.path.stem(d.path)}) catch return;
    const kept = l.keepChart(arena.allocator(), stem, &.{
        .make = std.mem.sliceTo(&info.make, 0),
        .model = std.mem.sliceTo(&info.model, 0),
        .white_balance = m.gains,
        .matrix = m.matrix,
        .off = m.off,
    }) catch |e| return a.notify("The process could not be saved ({s})", .{@errorName(e)});
    a.useProcess(kept);
    a.setTool(.view);
    a.notify("Saved as {s} · patches off by {d:.1} on average, {d:.1} at most (CIEDE2000)", .{ std.fs.path.stem(kept), m.off, m.furthest });
}

pub fn importProcess(a: *App, path: []const u8) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const name = std.fs.path.basename(path);
    const l = profiles.library() orelse return a.notify("There is no folder to keep processes in", .{});
    const kept = l.import(arena.allocator(), path) catch |e| return switch (e) {
        error.NoTable => a.notify("{s} has no table of colors, so there is nothing to import", .{name}),
        error.Damaged => a.notify("{s} is damaged or incomplete", .{name}),
        error.Unsupported => a.notify("{s} has a kind of table or matrix that isn’t supported", .{name}),
        else => a.notify("{s} could not be imported ({s})", .{ name, @errorName(e) }),
    };
    const d = a.doc orelse return;
    if (!l.suitsCamera(kept, &d.source.info)) return a.notify("Imported {s}, but it is for another camera ({s})", .{ std.fs.path.stem(kept), l.cameraOf(kept) orelse "see its chart" });
    a.useProcess(kept);
    a.notify("Imported {s}", .{std.fs.path.stem(kept)});
}
