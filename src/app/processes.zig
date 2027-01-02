//! Choosing the process, which is how the colors of the camera are read, making one, and
//! finding it with a color chart.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const modes = @import("../document/modes.zig");
const process_form = @import("../ui/process_form.zig");
const Menu = @import("../ui/menu.zig").Menu;
const Process = @import("../resources/camera_profile/process.zig").Process;
const Document = @import("../document/document.zig").Document;
const camera_profile = @import("../resources/camera_profile/camera_profile.zig");
const profiles = @import("../resources/camera_profile/library.zig");
const Text = @import("../core/text.zig").Text;
const App = @import("app.zig").App;
const Rect = geo.Rect;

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
    const kept = keepImported(a, arena.allocator(), path) orelse return;
    a.useProcess(kept);
    a.notify("Imported {s}", .{std.fs.path.stem(kept)});
}

/// What the file is called in the app's folder now, or null if it is of no use for the
/// open picture, which the user is told.
fn keepImported(a: *App, arena: std.mem.Allocator, path: []const u8) ?[]const u8 {
    const name = std.fs.path.basename(path);
    const l = profiles.library() orelse {
        a.notify("There is no folder to keep processes in", .{});
        return null;
    };
    const kept = l.import(arena, path) catch |e| {
        switch (e) {
            error.NoTable => a.notify("{s} has no table of colors, so there is nothing to import", .{name}),
            error.Damaged => a.notify("{s} is damaged or incomplete", .{name}),
            error.Unsupported => a.notify("{s} has a kind of table or matrix that isn’t supported", .{name}),
            else => a.notify("{s} could not be imported ({s})", .{ name, @errorName(e) }),
        }
        return null;
    };
    const d = a.doc orelse return null;
    if (l.suitsCamera(kept, &d.source.info)) return kept;
    if (camera_profile.isProcess(kept)) a.notify("Imported {s}, but it has no matrix for this picture", .{std.fs.path.stem(kept)}) //
    else a.notify("Imported {s}, but it is for another camera ({s})", .{ std.fs.path.stem(kept), l.cameraOf(kept) orelse "see its chart" });
    return null;
}

// ---- making one

pub fn showProcessForm(a: *App) void {
    const d = a.doc orelse return;
    if (modes.of(d.edit.medium).light != .kelvin) return a.notify("Processes are for digital pictures in color", .{});
    if (profiles.library() == null) return a.notify("There is no folder to keep processes in", .{});
    if (a.solo) a.setSolo(false);
    a.making = .of(&d.edit.camera_profile, d.edit.demosaic());
}

pub fn answerProcess(a: *App, yes: bool) void {
    const form = a.making orelse return;
    if (yes and !form.isReady()) return;
    a.making = null;
    if (!yes) return;
    const d = a.doc orelse return;
    const l = profiles.library() orelse return;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const kept = l.keepProcess(arena.allocator(), form.name.slice(), &form.process()) catch |e| return a.notify("The process could not be saved ({s})", .{@errorName(e)});
    a.notify("Saved the process {s}", .{std.fs.path.stem(kept)});
    if (!l.suitsCamera(kept, &d.source.info)) return;
    a.useProcess(kept);
    a.commit();
}

/// `value` is one of `Process.Colors`, or the name of a file.
pub fn chooseMatrix(a: *App, value: []const u8) void {
    const form = if (a.making) |*f| f else return;
    if (std.meta.stringToEnum(Process.Colors, value)) |from| {
        if (from != .file) form.colors = from;
        return;
    }
    if (!camera_profile.isProfile(value) or camera_profile.isProcess(value)) return;
    form.file = Text(160).from(value) orelse return;
    form.colors = .file;
}

pub fn importMatrix(a: *App, path: []const u8) void {
    if (a.making == null) return;
    if (camera_profile.isProcess(path)) return a.notify("{s} is a process itself", .{std.fs.path.basename(path)});
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    chooseMatrix(a, keepImported(a, arena.allocator(), path) orelse return);
}

pub fn showMatrixMenu(a: *App, d: *const Document, form: *const process_form.Form) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    buildMatrixMenu(arena.allocator(), d, form, process_form.matrixAt(a.size)) catch a.notify("Not enough memory for the menu", .{});
}

fn buildMatrixMenu(arena: std.mem.Allocator, d: *const Document, form: *const process_form.Form, at: Rect) !void {
    const info = &d.source.info;
    var m: Menu = .{ .arena = arena };
    for ([_]Process.Colors{ .embedded, .raw, .libraw, .film }) |from| {
        if (from == .film and !from.isIn(info)) continue;
        try m.add(process_form.colorsTitle(from, ""), c.FC_CMD_PROCESS_MATRIX, @tagName(from), null, form.colors == from);
        m.disable(!from.isIn(info));
    }
    try m.separator();
    if (profiles.library()) |l| {
        var any = false;
        for (try l.list(arena)) |name| {
            if (camera_profile.isProcess(name) or !l.suitsCamera(name, info)) continue;
            any = true;
            try m.add(std.fs.path.stem(name), c.FC_CMD_PROCESS_MATRIX, name, null, form.colors == .file and std.mem.eql(u8, name, form.file.slice()));
        }
        if (any) try m.separator();
    }
    try m.add("Import…", c.FC_CMD_PROCESS_MATRIX_FILE, "", null, false);
    m.show(at);
}
