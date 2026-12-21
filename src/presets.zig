//! The user's presets: parts of an edit under a name, one JSON file each. One
//! without a name is the default, for pictures that have no saved edits.
//!
//! Applying a preset copies from it, so neither changing nor deleting one
//! touches the pictures it was used on.
const std = @import("std");
const settings = @import("settings.zig");
const sidecar = @import("sidecar.zig");
const files = @import("files.zig");
const natural = @import("natural.zig");
const Clip = @import("clipboard.zig").Clip;
const Edit = @import("document.zig").Edit;

const extension = ".fcpreset";
const default_file = "default.json";
const version = 1;
const max_size = 32 << 20;

const Contents = struct {
    app: []const u8 = "Fotochema Monochrome",
    version: u32,
    name: []const u8 = "",
    parts: []const u8,
    edit: Edit,
};

pub const Presets = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// Empty to keep nothing.
    folder: []const u8 = "",
    /// By name.
    list: std.ArrayList(*Clip) = .empty,

    pub fn deinit(p: *Presets) void {
        for (p.list.items) |clip| clip.destroy();
        p.list.deinit(p.gpa);
    }

    /// Read them all. Files that make no sense are left out.
    pub fn load(p: *Presets) void {
        for (p.list.items) |clip| clip.destroy();
        p.list.clearRetainingCapacity();
        if (p.folder.len == 0) return;
        var dir = std.Io.Dir.cwd().openDir(p.io, p.folder, .{ .iterate = true }) catch return;
        defer dir.close(p.io);
        var it = dir.iterate();
        while (it.next(p.io) catch null) |entry| {
            if (entry.name[0] == '.' or !std.mem.endsWith(u8, entry.name, extension)) continue;
            const clip = p.read(entry.name) catch continue;
            if (clip.name.len == 0 or p.find(clip.name) != null) {
                clip.destroy();
                continue;
            }
            p.list.append(p.gpa, clip) catch clip.destroy();
        }
        p.sort();
    }

    /// The default preset, or null for the factory settings.
    pub fn loadDefault(p: *Presets) ?*Clip {
        if (p.folder.len == 0) return null;
        return p.read(default_file) catch null;
    }

    fn read(p: *Presets, file: []const u8) !*Clip {
        var arena_state: std.heap.ArenaAllocator = .init(p.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const path = try std.fs.path.join(arena, &.{ p.folder, file });
        const bytes = try std.Io.Dir.cwd().readFileAlloc(p.io, path, arena, .limited(max_size));
        const v = try std.json.parseFromSliceLeaky(Contents, arena, bytes, .{ .ignore_unknown_fields = true });
        if (v.version > version or !sidecar.usable(&v.edit)) return error.Unusable;
        // A part that did not exist yet has nothing to say.
        var parts = settings.parse(v.parts, .empty);
        var edit = v.edit;
        if (sidecar.Old.of(arena, bytes)) |old| if (old.edit) |o| {
            if (o.carryOver(&edit) and parts.contains(.vignette)) parts.insert(.lens_edges);
        };
        const clip: *Clip = try .create(p.gpa, &edit, v.name, parts, null);
        errdefer clip.destroy();
        clip.file = try clip.arena.allocator().dupeSentinel(u8, path, 0);
        return clip;
    }

    fn sort(p: *Presets) void {
        std.mem.sort(*Clip, p.list.items, {}, struct {
            fn less(_: void, a: *Clip, b: *Clip) bool {
                return natural.less(a.name, b.name);
            }
        }.less);
    }

    pub fn find(p: *const Presets, name: []const u8) ?usize {
        for (p.list.items, 0..) |clip, i| if (std.ascii.eqlIgnoreCase(clip.name, name)) return i;
        return null;
    }

    /// Save a preset, in place of one with the same name. Takes over `clip`
    /// unless it fails.
    pub fn add(p: *Presets, clip: *Clip) !void {
        const old = p.find(clip.name);
        try p.list.ensureUnusedCapacity(p.gpa, 1);
        const arena = clip.arena.allocator();
        clip.file = if (old) |i| try arena.dupeSentinel(u8, p.list.items[i].file, 0) else try p.freeFile(arena, clip.name);
        try p.write(clip, clip.file);
        if (old) |i| {
            p.list.items[i].destroy();
            p.list.items[i] = clip;
        } else p.list.appendAssumeCapacity(clip);
        p.sort();
    }

    /// Forget a preset whose file is gone.
    pub fn drop(p: *Presets, i: usize) void {
        p.list.orderedRemove(i).destroy();
    }

    /// Save the default preset.
    pub fn storeDefault(p: *Presets, clip: *Clip) !void {
        clip.file = try std.fs.path.joinZ(clip.arena.allocator(), &.{ p.folder, default_file });
        try p.write(clip, clip.file);
    }

    fn write(p: *Presets, clip: *const Clip, path: []const u8) !void {
        if (p.folder.len == 0) return error.NoFolder;
        try std.Io.Dir.cwd().createDirPath(p.io, p.folder);
        var buf: [1024]u8 = undefined;
        const bytes = try std.json.Stringify.valueAlloc(p.gpa, Contents{ .version = version, .name = clip.name, .parts = settings.format(clip.parts, &buf), .edit = clip.edit }, .{ .whitespace = .indent_2 });
        defer p.gpa.free(bytes);
        try files.writeAtomic(p.io, path, bytes);
    }

    /// Identifies the contents.
    pub fn stamp(clip: *const Clip) u64 {
        var buf: [1024]u8 = undefined;
        const text = std.json.Stringify.valueAlloc(clip.arena.child_allocator, clip.edit, .{}) catch return 1;
        defer clip.arena.child_allocator.free(text);
        return std.hash.Wyhash.hash(std.hash.Wyhash.hash(0, settings.format(clip.parts, &buf)), text);
    }

    /// Named after the preset as far as a file can be.
    fn freeFile(p: *const Presets, arena: std.mem.Allocator, name: []const u8) ![:0]const u8 {
        const stem = try arena.dupe(u8, name);
        for (stem, 0..) |*ch, i| if (ch.* < 32 or ch.* == '/' or ch.* == ':' or (i == 0 and ch.* == '.')) {
            ch.* = '-';
        };
        for (1..10000) |n| {
            const path = if (n == 1)
                try std.fmt.allocPrintSentinel(arena, "{s}/{s}" ++ extension, .{ p.folder, stem }, 0)
            else
                try std.fmt.allocPrintSentinel(arena, "{s}/{s}-{d}" ++ extension, .{ p.folder, stem, n }, 0);
            std.Io.Dir.cwd().access(p.io, path, .{}) catch |e| if (e == error.FileNotFound) return path;
        }
        return error.NoFreeName;
    }
};

test "presets are saved, replaced and read again" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [256]u8 = undefined;
    const folder = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/presets", .{tmp.sub_path});
    var p: Presets = .{ .gpa = gpa, .io = io, .folder = folder };
    defer p.deinit();
    p.load(); // no folder yet
    try std.testing.expect(p.loadDefault() == null);

    var e: Edit = .{ .geometry = .init(300, 200, 0) };
    e.tone.exposure = 0.5;
    for ([_][]const u8{ "b/c", "B 10", "b:c", "B 9" }) |name| try p.add(try .create(gpa, &e, name, .initOne(.exposure), null));
    e.tone.exposure = 1;
    try p.add(try .create(gpa, &e, "b 9", .initMany(&.{ .exposure, .crop }), null));
    const def: *Clip = try .create(gpa, &e, "", .initOne(.vignette), null);
    try p.storeDefault(def);
    def.destroy();

    var q: Presets = .{ .gpa = gpa, .io = io, .folder = folder };
    defer q.deinit();
    q.load();
    try std.testing.expectEqual(4, q.list.items.len);
    try std.testing.expectEqualStrings("b 9", q.list.items[0].name);
    try std.testing.expectEqualStrings("B 10", q.list.items[1].name);
    try std.testing.expectEqual(@as(f32, 1), q.list.items[0].edit.tone.exposure);
    try std.testing.expectEqual(settings.Set.initMany(&.{ .exposure, .crop }), q.list.items[0].parts);
    const d = q.loadDefault().?;
    defer d.destroy();
    try std.testing.expectEqual(settings.Set.initOne(.vignette), d.parts);
}
