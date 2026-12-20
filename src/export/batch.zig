//! Exporting several pictures, one after the other, on a worker thread.
const std = @import("std");
const c = @import("c");
const exporter = @import("export.zig");
const Start = @import("../start.zig").Start;
const Document = @import("../document.zig").Document;

pub const Batch = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    thread: std.Thread,
    /// The caller's, to free when done.
    paths: [][:0]u8,
    folder: []u8,
    options: exporter.Options,
    first: ?*Start,

    /// The one being worked on.
    at: std.atomic.Value(usize) = .init(0),
    cancel: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    // Valid once `done`.
    written: usize = 0,
    failed: usize = 0,
    first_failed: usize = 0,

    pub fn start(gpa: std.mem.Allocator, io: std.Io, paths: [][:0]u8, folder: []const u8, options: exporter.Options, first: ?*Start) !*Batch {
        const b = try gpa.create(Batch);
        errdefer gpa.destroy(b);
        const copy = try gpa.dupe(u8, folder);
        errdefer gpa.free(copy);
        b.* = .{ .gpa = gpa, .io = io, .thread = undefined, .paths = paths, .folder = copy, .options = options, .first = first };
        b.thread = try std.Thread.spawn(.{}, run, .{b});
        return b;
    }

    pub fn destroy(b: *Batch) void {
        b.gpa.free(b.folder);
        b.gpa.destroy(b);
    }

    pub fn status(b: *const Batch, buf: []u8) []const u8 {
        const i = @min(b.at.load(.acquire), b.paths.len - 1);
        return std.fmt.bufPrint(buf, "Exporting {d} of {d} · {s}", .{ i + 1, b.paths.len, std.fs.path.basename(b.paths[i]) }) catch "Exporting…";
    }

    fn run(b: *Batch) void {
        for (b.paths, 0..) |path, i| {
            if (b.cancel.load(.acquire)) break;
            b.at.store(i, .release);
            c.fc_wake();
            if (b.one(path)) b.written += 1 else |_| {
                if (b.failed == 0) b.first_failed = i;
                b.failed += 1;
            }
        }
        b.done.store(true, .release);
        c.fc_wake();
    }

    fn one(b: *Batch, path: []const u8) !void {
        var err: [256]u8 = undefined;
        const d = try Document.open(b.gpa, b.io, path, b.first, &err);
        defer d.close();
        // Better to stop here than to export a picture without its edits.
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        var buf: [4096]u8 = undefined;
        var name: [1100]u8 = undefined;
        const to = try freeName(&buf, b.folder, try exportName(&name, d), b.options.format.extension());
        _ = try exporter.run(b.gpa, b.io, &d.source, d.edit, to, b.options);
    }
};

/// What to call an exported picture, without the extension. Says which version
/// it is if there are several.
pub fn exportName(buf: []u8, d: *const Document) ![:0]const u8 {
    const stem = std.fs.path.stem(d.path);
    if (d.versions.items.len == 1) return std.fmt.bufPrintSentinel(buf, "{s}", .{stem}, 0);
    return std.fmt.bufPrintSentinel(buf, "{s}-v{d}", .{ stem, d.version().number }, 0);
}

/// A name in `folder` that isn't taken, numbered if need be.
pub fn freeName(buf: []u8, folder: []const u8, stem: []const u8, extension: []const u8) ![:0]const u8 {
    for (1..10000) |n| {
        const name = if (n == 1)
            try std.fmt.bufPrintSentinel(buf, "{s}/{s}{s}", .{ folder, stem, extension }, 0)
        else
            try std.fmt.bufPrintSentinel(buf, "{s}/{s}-{d}{s}", .{ folder, stem, n, extension }, 0);
        var modified: i64 = 0;
        var size: u64 = 0;
        if (!c.fc_file_info(name.ptr, &modified, &size, null)) return name;
    }
    return error.NoFreeName;
}

test "exports never replace a file" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var folder_buf: [256]u8 = undefined;
    const folder = try std.fmt.bufPrint(&folder_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var buf: [512]u8 = undefined;
    try std.testing.expectEqualStrings("a.jxl", std.fs.path.basename(try freeName(&buf, folder, "a", ".jxl")));
    try tmp.dir.writeFile(io, .{ .sub_path = "a.jxl", .data = "x" });
    try std.testing.expectEqualStrings("a-2.jxl", std.fs.path.basename(try freeName(&buf, folder, "a", ".jxl")));
}
