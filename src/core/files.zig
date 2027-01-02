//! Writing files so that a crash or a full disk never leaves a broken one.
const std = @import("std");

pub fn writeAtomic(io: std.Io, path: []const u8, bytes: []const u8) !void {
    return writeAllAtomic(io, path, &.{bytes});
}

/// The same for a file in parts, one after the other.
pub fn writeAllAtomic(io: std.Io, path: []const u8, parts: []const []const u8) !void {
    var f = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true });
    defer f.deinit(io);
    for (parts) |bytes| try f.file.writeStreamingAll(io, bytes);
    try f.replace(io);
}

/// A path in `folder` for a new file named after `name`, which may hold any
/// character: one that doesn't exist yet, numbered if it has to be.
pub fn freeName(io: std.Io, arena: std.mem.Allocator, folder: []const u8, name: []const u8, comptime extension: []const u8) ![:0]const u8 {
    const stem = try arena.dupe(u8, name);
    for (stem, 0..) |*ch, i| if (ch.* < 32 or ch.* == '/' or ch.* == ':' or (i == 0 and ch.* == '.')) {
        ch.* = '-';
    };
    for (1..10000) |n| {
        const path = if (n == 1)
            try std.fmt.allocPrintSentinel(arena, "{s}/{s}" ++ extension, .{ folder, stem }, 0)
        else
            try std.fmt.allocPrintSentinel(arena, "{s}/{s}-{d}" ++ extension, .{ folder, stem, n }, 0);
        std.Io.Dir.cwd().access(io, path, .{}) catch |e| if (e == error.FileNotFound) return path;
    }
    return error.NoFreeName;
}

test "new files are named after what they hold, and never replace one" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const folder = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const first = try freeName(io, arena, folder, ".a/b:c", ".x");
    try std.testing.expectEqualStrings("-a-b-c.x", std.fs.path.basename(first));
    try writeAtomic(io, first, "");
    try std.testing.expectEqualStrings("-a-b-c-2.x", std.fs.path.basename(try freeName(io, arena, folder, ".a/b:c", ".x")));
}
