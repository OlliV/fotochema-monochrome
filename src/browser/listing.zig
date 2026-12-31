//! The folders and RAW files in one folder.
const std = @import("std");
const c = @import("c");
const natural = @import("../natural.zig");
const sidecar = @import("../sidecar.zig");
const thumbnail = @import("thumbnail.zig");

pub const Item = struct {
    name: [:0]const u8,
    /// `name` as the interface can draw it.
    label: []const u8,
    folder: bool,
    stamp: thumbnail.Stamp = .{},
    /// `sidecar.Summary.edits`.
    edits: u64 = 0,
    rating: u8 = 0,
    /// Marked to be deleted.
    rejected: bool = false,
    /// It has a sidecar, though perhaps only with a rating.
    sidecar: bool = false,
    /// How many versions it has, and the number of the one in use.
    versions: usize = 0,
    version: u32 = 1,
};

pub const Listing = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    items: []Item = &.{},
    /// The folder could not be read.
    failed: bool = false,

    pub fn destroy(l: *Listing) void {
        const gpa = l.arena.child_allocator;
        l.arena.deinit();
        gpa.destroy(l);
    }

    pub fn read(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !*Listing {
        const l = try gpa.create(Listing);
        l.* = .{ .arena = .init(gpa), .path = undefined };
        errdefer l.destroy();
        const arena = l.arena.allocator();
        l.path = try arena.dupe(u8, path);
        var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch {
            l.failed = true;
            return l;
        };
        defer dir.close(io);
        var items: std.ArrayList(Item) = .empty;
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.name[0] == '.') continue;
            const folder = entry.kind == .directory;
            if (!folder and !isRaw(entry.name)) continue;
            const name = try arena.dupeSentinel(u8, entry.name, 0);
            var item: Item = .{ .name = name, .label = try label(arena, name), .folder = folder };
            if (!folder) {
                const full = try std.fmt.allocPrintSentinel(arena, "{s}/{s}", .{ path, name }, 0);
                const s = sidecar.summary(gpa, io, full);
                item.rating = s.rating;
                item.rejected = s.rejected;
                item.sidecar = s.exists;
                item.versions = s.versions;
                item.version = s.current;
                item.stamp = thumbnail.Stamp.of(full, s.look) orelse continue;
                item.edits = s.edits;
            }
            try items.append(arena, item);
        }
        std.mem.sort(Item, items.items, {}, before);
        l.items = items.items;
        return l;
    }

    fn before(_: void, a: Item, b: Item) bool {
        if (a.folder != b.folder) return a.folder;
        return natural.less(a.name, b.name);
    }

    pub fn find(l: *const Listing, name: []const u8) ?usize {
        for (l.items, 0..) |item, i| if (std.mem.eql(u8, item.name, name)) return i;
        return null;
    }
};

/// File names are stored with accents as separate characters, which the glyph
/// atlas does not combine.
pub fn label(arena: std.mem.Allocator, name: [:0]const u8) ![]const u8 {
    var buf: [1024]u8 = undefined;
    c.fc_display_name(name.ptr, &buf, buf.len);
    return arena.dupe(u8, std.mem.sliceTo(&buf, 0));
}

pub fn isRaw(name: []const u8) bool {
    const known = [_][]const u8{ "3fr", "fff", "dng", "iiq", "cap", "mos", "mef", "cr2", "cr3", "crw", "nef", "nrw", "arw", "raf", "orf", "rw2", "rwl", "pef", "srw", "x3f", "erf", "kdc", "dcr" };
    const ext = std.fs.path.extension(name);
    if (ext.len < 2) return false;
    for (known) |k| if (std.ascii.eqlIgnoreCase(ext[1..], k)) return true;
    return false;
}

test "only RAW files are listed" {
    try std.testing.expect(isRaw("B0002671-2.3FR"));
    try std.testing.expect(isRaw("a.b.dng"));
    for ([_][]const u8{ "B0002671.3FR.fcm", "B0002671.3FR.phos", "3fr", "a.", "a.jpg" }) |n| try std.testing.expect(!isRaw(n));
}

test "folders come first, then files in number order" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [256]u8 = undefined;
    for ([_][]const u8{ "B10.3FR", "B9.3FR", ".hidden.3FR", "B9.3FR.fcm", "notes.txt" }) |n| {
        const p = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/{s}", .{ tmp.sub_path, n });
        try @import("../files.zig").writeAtomic(io, p, "x");
    }
    const root = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(root);
    try std.Io.Dir.cwd().createDirPath(io, try std.fmt.bufPrint(&buf, "{s}/zz", .{root}));
    const l: *Listing = try .read(gpa, io, root);
    defer l.destroy();
    try std.testing.expectEqual(3, l.items.len);
    for ([_][]const u8{ "zz", "B9.3FR", "B10.3FR" }, l.items) |want, item| try std.testing.expectEqualStrings(want, item.name);
    try std.testing.expect(l.items[1].sidecar and !l.items[2].sidecar);
    const gone: *Listing = try .read(gpa, io, "/nowhere/at/all");
    defer gone.destroy();
    try std.testing.expect(gone.failed);
}
