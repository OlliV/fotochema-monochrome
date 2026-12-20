//! Writing files so that a crash or a full disk never leaves a broken one.
const std = @import("std");

pub fn writeAtomic(io: std.Io, path: []const u8, bytes: []const u8) !void {
    var f = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true });
    defer f.deinit(io);
    try f.file.writeStreamingAll(io, bytes);
    try f.replace(io);
}
