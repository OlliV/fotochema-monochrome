//! The scratch folder of the MCP server, and copies of scans in it.
const std = @import("std");
const listing = @import("../app/browser/listing.zig");
const sidecar = @import("../document/sidecar.zig");

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;
extern "c" fn confstr(name: c_int, buf: [*]u8, len: usize) usize;
extern "c" fn clonefile(from: [*:0]const u8, to: [*:0]const u8, flags: c_int) c_int;
extern "c" fn copyfile(from: [*:0]const u8, to: [*:0]const u8, state: ?*anyopaque, flags: u32) c_int;
const user_temp_dir = 65537; // _CS_DARWIN_USER_TEMP_DIR
const copyfile_clone = 1 << 24; // or a real copy where that can't be

const name_start = "fotochema-mcp-";

pub fn makeScratch(arena: std.mem.Allocator) ![:0]const u8 {
    var buf: [1024]u8 = undefined;
    const n = confstr(user_temp_dir, &buf, buf.len);
    const temp = if (n > 1 and n <= buf.len) std.mem.trimEnd(u8, buf[0 .. n - 1], "/") else "/tmp";
    const path = try std.fmt.allocPrintSentinel(arena, "{s}/" ++ name_start ++ "XXXXXX", .{temp}, 0);
    if (mkdtemp(path.ptr) == null) return error.NoScratchFolder;
    return path;
}

/// Only what `makeScratch` made.
pub fn remove(io: std.Io, path: []const u8) void {
    if (!std.mem.startsWith(u8, std.fs.path.basename(path), name_start)) return;
    std.Io.Dir.cwd().deleteTree(io, path) catch {};
}

fn stat(path: [*:0]const u8) ?std.c.Stat {
    var st: std.c.Stat = undefined;
    return if (std.c.stat(path, &st) == 0) st else null;
}

pub fn isFolder(path: [:0]const u8) bool {
    const st = stat(path.ptr) orelse return false;
    return std.c.S.ISDIR(st.mode);
}

/// Tells builds of the app apart.
pub const Stamp = struct {
    inode: u64,
    seconds: i64,
    size: i64,

    pub fn of(path: [:0]const u8) ?Stamp {
        const st = stat(path.ptr) orelse return null;
        return .{ .inode = st.ino, .seconds = st.mtime().sec, .size = st.size };
    }
};

/// A RAW and its saved edits. Returns where the copy is.
pub fn copyPicture(arena: std.mem.Allocator, from: [:0]const u8, folder: []const u8) ![:0]const u8 {
    const to = try std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ folder, std.fs.path.basename(from) }, 0);
    if (copyfile(from.ptr, to.ptr, null, copyfile_clone) != 0) return error.CopyFailed;
    const edits = try std.fmt.allocPrintSentinel(arena, "{s}" ++ sidecar.extension, .{from}, 0);
    if (stat(edits.ptr) != null) {
        const edits_to = try std.fmt.allocPrintSentinel(arena, "{s}" ++ sidecar.extension, .{to}, 0);
        if (copyfile(edits.ptr, edits_to.ptr, null, copyfile_clone) != 0) return error.CopyFailed;
    }
    return to;
}

/// The RAWs in a folder and their saved edits, but only if that takes no room.
pub fn cloneFolder(io: std.Io, arena: std.mem.Allocator, from: []const u8, to: []const u8) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, from, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const edits = std.mem.endsWith(u8, entry.name, sidecar.extension);
        if (!edits and !listing.isRaw(entry.name)) continue;
        const a = try std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ from, entry.name }, 0);
        const b = try std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ to, entry.name }, 0);
        if (clonefile(a.ptr, b.ptr, 0) != 0) return error.NotCloned;
    }
}
