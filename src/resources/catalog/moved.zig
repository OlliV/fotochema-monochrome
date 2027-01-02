//! Finds pictures of a catalog that were moved to other folders since. Names alone aren't
//! enough, as cameras use them again and again, so the size of the file has to be the same.
const std = @import("std");
const c = @import("c");
const types = @import("catalog.zig");
const Catalog = types.Catalog;
const Picture = types.Picture;

/// A picture that isn't where it was, by its place in the list.
const Gone = struct { at: usize, size: u64, found: bool = false };

/// The pictures of a catalog, while it is read.
pub const Finder = struct {
    /// Of all pictures, as the catalog has them.
    folders: std.ArrayList([]const u8) = .empty,
    gone: std.ArrayList(Gone) = .empty,

    /// The picture at `at` is not where it was. `size` is that of the file, 0 if unknown.
    pub fn lost(f: *Finder, arena: std.mem.Allocator, at: usize, size: u64) !void {
        try f.gone.append(arena, .{ .at = at, .size = size });
    }

    /// Looks for those, and leaves out of `pictures` what stays missing. `home` is never
    /// searched as a whole.
    pub fn finish(f: *Finder, arena: std.mem.Allocator, io: std.Io, pictures: *std.ArrayList(Picture), home: []const u8) !Catalog {
        if (f.gone.items.len > 0) try search(arena, io, pictures.items, f.gone.items, f.folders.items, home);
        var out: Catalog = .{ .pictures = &.{} };
        // From the end, so that those before stay where they are.
        var i = f.gone.items.len;
        while (i > 0) {
            i -= 1;
            const g = f.gone.items[i];
            if (g.found) {
                out.moved += 1;
                continue;
            }
            out.missing += 1;
            _ = pictures.orderedRemove(g.at);
        }
        out.pictures = pictures.items;
        return out;
    }
};

/// Looks for files with the same name and size in the folder that holds nearly all pictures
/// of the catalog, and in those inside it, then beside that folder if some are still
/// missing. Nothing is read or downloaded for it.
fn search(arena: std.mem.Allocator, io: std.Io, pictures: []Picture, gone: []Gone, folders: []const []const u8, home: []const u8) !void {
    const near = try common(arena, io, folders);
    if (isTooMuch(near, home)) return;
    var by_name: std.StringHashMapUnmanaged(std.ArrayList(usize)) = .empty;
    for (gone, 0..) |g, i| if (g.size > 0) {
        const name = try std.ascii.allocLowerString(arena, std.fs.path.basename(pictures[g.at].path));
        const at = try by_name.getOrPut(arena, name);
        if (!at.found_existing) at.value_ptr.* = .empty;
        try at.value_ptr.append(arena, i);
    };
    // A file that the catalog has as another picture isn't this one, but a copy of it.
    var taken: std.StringHashMapUnmanaged(void) = .empty;
    var next: usize = 0;
    for (pictures, 0..) |*p, i| {
        if (next < gone.len and gone[next].at == i) next += 1 else try taken.put(arena, p.path, {});
    }
    try searchIn(arena, io, near, "", pictures, gone, &by_name, &taken);
    const around = std.fs.path.dirname(near) orelse return;
    if (isTooMuch(around, home)) return;
    for (gone) |g| if (!g.found and g.size > 0) return searchIn(arena, io, around, near, pictures, gone, &by_name, &taken);
}

/// Everywhere in `from` but in `except`.
fn searchIn(arena: std.mem.Allocator, io: std.Io, from: []const u8, except: []const u8, pictures: []Picture, gone: []Gone, by_name: *const std.StringHashMapUnmanaged(std.ArrayList(usize)), taken: *const std.StringHashMapUnmanaged(void)) !void {
    var left: std.ArrayList([]const u8) = .empty;
    try left.append(arena, from);
    while (left.pop()) |folder| {
        var dir = std.Io.Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.name[0] == '.') continue;
            if (entry.kind == .directory) {
                const inside = try std.fs.path.join(arena, &.{ folder, entry.name });
                if (!std.mem.eql(u8, inside, except)) try left.append(arena, inside);
                continue;
            }
            var buf: [256]u8 = undefined;
            if (entry.name.len > buf.len) continue;
            const meant = by_name.get(std.ascii.lowerString(&buf, entry.name)) orelse continue;
            const path = try std.fs.path.joinZ(arena, &.{ folder, entry.name });
            if (taken.contains(path)) continue;
            var modified: i64 = 0;
            var size: u64 = 0;
            var offline = false;
            if (!c.fc_file_info(path.ptr, &modified, &size, &offline)) continue;
            for (meant.items) |i| {
                const g = &gone[i];
                const pic = &pictures[g.at];
                // Of several that are the same, always the same one.
                if (g.size != size or g.found and std.mem.lessThan(u8, pic.path, path)) continue;
                g.found = true;
                pic.path = path;
                pic.size = size;
                pic.offline = offline;
            }
        }
    }
}

/// More than one wants to look through: a whole disk of the Mac, or all of the user's files.
fn isTooMuch(folder: []const u8, home: []const u8) bool {
    return folder.len <= 1 or std.mem.eql(u8, folder, "/Volumes") or std.mem.eql(u8, folder, home) or isIn(folder, home);
}

/// The innermost folder that holds nine tenths of them, or what is left of it.
fn common(arena: std.mem.Allocator, io: std.Io, folders: []const []const u8) ![]const u8 {
    var at: []const u8 = "/";
    while (true) {
        var counts: std.StringHashMapUnmanaged(usize) = .empty;
        var best: []const u8 = "";
        var most: usize = 0;
        for (folders) |f| {
            if (!isIn(at, f)) continue;
            const from = if (at.len == 1) 1 else at.len + 1;
            const part = f[0 .. std.mem.findScalarPos(u8, f, from, '/') orelse f.len];
            const n = try counts.getOrPut(arena, part);
            if (!n.found_existing) n.value_ptr.* = 0;
            n.value_ptr.* += 1;
            if (n.value_ptr.* > most) {
                most = n.value_ptr.*;
                best = part;
            }
        }
        if (most == 0 or most * 10 < folders.len * 9) break;
        at = best;
    }
    // The folder itself may be what was moved.
    while (at.len > 1) : (at = std.fs.path.dirname(at) orelse "/") {
        if (std.Io.Dir.cwd().access(io, at, .{})) |_| break else |_| {}
    }
    return at;
}

fn isIn(folder: []const u8, path: []const u8) bool {
    if (folder.len == 1) return path.len > 1;
    return path.len > folder.len and std.mem.startsWith(u8, path, folder) and path[folder.len] == '/';
}

test "not everything is searched" {
    try std.testing.expect(isTooMuch("/", "/Users/me") and isTooMuch("/Users", "/Users/me") and isTooMuch("/Users/me", "/Users/me") and isTooMuch("/Volumes", "/Users/me"));
    try std.testing.expect(!isTooMuch("/Users/me/Pictures", "/Users/me") and !isTooMuch("/Volumes/Photos", "/Users/me") and !isTooMuch("/Users/me2", "/Users/me"));
}
