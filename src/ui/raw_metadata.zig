//! The window with what is written in the original file, which follows the current picture.
//! `raw/inspect.zig` reads it, in the background.
const std = @import("std");
const c = @import("c");
const inspect = @import("../resources/raw/inspect.zig");
const App = @import("../app/app.zig").App;

/// For the picture a command is aimed at, or else the current one.
pub fn openInspector(a: *App) void {
    var buf: [4096]u8 = undefined;
    const now = currentPath(a, &buf);
    a.inspect_key = pathKey(now);
    inspectFile(a, if (a.aim.len > 0) a.aim else now orelse return, true);
}

/// Let the window show the picture that is now the current one. Before drawing.
pub fn followInspector(a: *App) void {
    if (!c.fc_inspector_open()) return;
    var buf: [4096]u8 = undefined;
    const now = currentPath(a, &buf) orelse return;
    if (a.inspect_key == pathKey(now)) return;
    a.inspect_key = pathKey(now);
    inspectFile(a, now, false);
}

fn pathKey(path: ?[]const u8) u64 {
    return std.hash.Wyhash.hash(0, path orelse "");
}

fn currentPath(a: *const App, buf: []u8) ?[]const u8 {
    if (!a.inGrid()) return (a.doc orelse return null).path;
    const i = a.browser.current() orelse return null;
    return if (a.browser.listing.?.items[i].folder) null else a.browser.pathOf(i, buf);
}

fn inspectFile(a: *App, path: []const u8, front: bool) void {
    if (a.inspect_next) |p| a.gpa.free(p);
    a.inspect_next = null;
    a.inspect_shown = pathKey(path);
    if (a.inspected) |old| old.destroy(a.gpa);
    a.inspected = null;
    var full: [4096]u8 = undefined;
    const name = std.fmt.bufPrintSentinel(&full, "{s}", .{path}, 0) catch return;
    var modified: i64 = 0;
    var size: u64 = 0;
    var offline = false;
    // Only opening a picture downloads it.
    if (c.fc_file_info(name.ptr, &modified, &size, &offline) and offline) return showInspector(a, path, &.{}, "This file is only in the cloud. Open the picture to download it.", front);
    showInspector(a, path, &.{}, "Reading…", front);
    if (a.reading != null) { // finish this one, then take the latest
        a.inspect_next = a.gpa.dupe(u8, path) catch null;
        return;
    }
    a.reading = inspect.Reading.start(a.gpa, path) catch return showInspector(a, path, &.{}, "Not enough memory", false);
}

pub fn finishReading(a: *App, r: *inspect.Reading) void {
    a.reading = null;
    if (a.inspect_next) |path| {
        a.inspect_next = null;
        defer a.gpa.free(path);
        r.destroy(a.gpa);
        return inspectFile(a, path, false);
    }
    // Closed meanwhile, which showing it would undo, or on to a file that isn't read.
    if (!c.fc_inspector_open() or a.inspect_shown != pathKey(r.path)) return r.destroy(a.gpa);
    a.inspected = r;
    if (r.rows) |rows| showInspector(a, r.path, rows, "", false) else |_| showInspector(a, r.path, &.{}, "The metadata of this file can’t be read", false);
}

fn showInspector(a: *App, path: []const u8, rows: []const inspect.Row, note: [:0]const u8, front: bool) void {
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const title = std.fmt.allocPrintSentinel(arena, "RAW Metadata · {s}", .{std.fs.path.basename(path)}, 0) catch return;
    const list = arena.alloc(c.FcInspectorRow, rows.len) catch return;
    for (rows, list) |r, *out| out.* = .{ .group = r.group.ptr, .name = r.name.ptr, .value = r.value.ptr };
    c.fc_show_inspector(title.ptr, list.ptr, list.len, note.ptr, front);
}

/// What was read last, for scripts.
pub fn inspectorRows(a: *const App) []const inspect.Row {
    return (a.inspected orelse return &.{}).rows catch &.{};
}
