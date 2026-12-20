//! Saved edits and the rating: a small JSON file next to the RAW, named after it
//! ("B0002669.3FR.fcm"), in the manner of Phocus's .phos. The RAW itself is
//! never written to.
const std = @import("std");
const Edit = @import("document.zig").Edit;
const files = @import("files.zig");

pub const extension = ".fcm";
const version = 1;

const Contents = struct {
    app: []const u8 = "Fotochema Monochrome",
    version: u32,
    /// 0 to 5 stars.
    rating: u8 = 0,
    /// Absent if the picture has only been rated.
    edit: ?Edit = null,
};

pub const Saved = struct { rating: u8 = 0, edit: ?Edit = null };

pub const Loaded = union(enum) {
    /// No sidecar yet.
    none,
    saved: Saved,
    /// Something is there that we can't use. It must not be overwritten.
    unreadable,
};

fn pathFor(gpa: std.mem.Allocator, raw_path: []const u8) ![]u8 {
    return std.mem.concat(gpa, u8, &.{ raw_path, extension });
}

/// `width` and `height` are the RAW's, to reject a sidecar for another picture.
pub fn load(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8, width: f32, height: f32) !Loaded {
    const path = try pathFor(gpa, raw_path);
    defer gpa.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch |e| switch (e) {
        error.FileNotFound => return .none,
        error.OutOfMemory => return error.OutOfMemory,
        else => return .unreadable,
    };
    defer gpa.free(bytes);
    const saved = parse(gpa, bytes) orelse return .unreadable;
    if (saved.edit) |e| if (e.geometry.src_w != width or e.geometry.src_h != height) return .unreadable;
    return .{ .saved = saved };
}

/// The saved edits, if there are any that can be read, whichever picture they
/// were made for.
pub fn peek(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8) ?Saved {
    const path = pathFor(gpa, raw_path) catch return null;
    defer gpa.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch return null;
    defer gpa.free(bytes);
    return parse(gpa, bytes);
}

pub const Summary = struct {
    /// There is a sidecar, readable or not.
    exists: bool = false,
    rating: u8 = 0,
    /// Changes whenever the edits do; 0 if there are none.
    edits: u64 = 0,
};

/// What the file browser needs to know.
pub fn summary(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8) Summary {
    const path = pathFor(gpa, raw_path) catch return .{};
    defer gpa.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch |e| return .{ .exists = e != error.FileNotFound };
    defer gpa.free(bytes);
    const saved = parse(gpa, bytes) orelse return .{ .exists = true };
    const edit = saved.edit orelse return .{ .exists = true, .rating = saved.rating };
    // Not a hash of the file: that also changes with the rating.
    const text = std.json.Stringify.valueAlloc(gpa, edit, .{}) catch return .{ .exists = true, .rating = saved.rating };
    defer gpa.free(text);
    return .{ .exists = true, .rating = saved.rating, .edits = std.hash.Wyhash.hash(0, text) | 1 };
}

/// Change only the rating. Whatever else is in the file stays.
pub fn setRating(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8, rating: u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try pathFor(arena, raw_path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |e| switch (e) {
        error.FileNotFound => {
            if (rating == 0) return;
            return write(gpa, io, path, .{ .rating = rating });
        },
        else => return e,
    };
    if (parse(gpa, bytes) == null) return error.UnreadableSidecar;
    var root = try std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{});
    try root.object.put(arena, "rating", .{ .integer = rating });
    try files.writeAtomic(io, path, try std.json.Stringify.valueAlloc(arena, root, .{ .whitespace = .indent_2 }));
}

/// Settings missing from the file keep their defaults and unknown ones are
/// ignored, so files survive settings being added later.
fn parse(gpa: std.mem.Allocator, bytes: []const u8) ?Saved {
    const parsed = std.json.parseFromSlice(Contents, gpa, bytes, .{ .ignore_unknown_fields = true }) catch return null;
    defer parsed.deinit();
    const v = parsed.value;
    if (v.version > version or v.rating > 5) return null;
    if (v.edit) |e| {
        const g = e.geometry;
        if (!finite(e) or g.crop.width() < 1 or g.crop.height() < 1 or !g.cropFits(g.crop)) return null;
    }
    return .{ .rating = v.rating, .edit = v.edit };
}

fn finite(v: anytype) bool {
    switch (@typeInfo(@TypeOf(v))) {
        .float => return std.math.isFinite(v),
        .array => {
            for (v) |x| if (!finite(x)) return false;
            return true;
        },
        .@"struct" => {
            inline for (comptime std.meta.fieldNames(@TypeOf(v))) |name| if (!finite(@field(v, name))) return false;
            return true;
        },
        else => return true,
    }
}

pub fn save(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8, saved: Saved) !void {
    const path = try pathFor(gpa, raw_path);
    defer gpa.free(path);
    try write(gpa, io, path, saved);
}

fn write(gpa: std.mem.Allocator, io: std.Io, path: []const u8, saved: Saved) !void {
    const bytes = try serialize(gpa, saved);
    defer gpa.free(bytes);
    try files.writeAtomic(io, path, bytes);
}

/// Move a sidecar we couldn't read out of the way, keeping it.
pub fn setAside(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8) !void {
    const path = try pathFor(gpa, raw_path);
    defer gpa.free(path);
    const backup = try std.mem.concat(gpa, u8, &.{ path, ".bak" });
    defer gpa.free(backup);
    const cwd = std.Io.Dir.cwd();
    try cwd.rename(path, cwd, backup, io);
}

fn serialize(gpa: std.mem.Allocator, saved: Saved) ![]u8 {
    return std.json.Stringify.valueAlloc(gpa, Contents{ .version = version, .rating = saved.rating, .edit = saved.edit }, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
}

// ---------------------------------------------------------------- tests

const geo = @import("geometry.zig");

fn example() Edit {
    var e: Edit = .{ .geometry = .init(800, 600, 1) };
    e.geometry.mirror = true;
    e.geometry.straighten(2.5, e.geometry.crop);
    e.source.mode = .color;
    e.tone.shadows = -0.37;
    return e;
}

test "an edit survives saving and loading exactly" {
    const gpa = std.testing.allocator;
    const bytes = try serialize(gpa, .{ .rating = 4, .edit = example() });
    defer gpa.free(bytes);
    try std.testing.expectEqual(Saved{ .rating = 4, .edit = example() }, parse(gpa, bytes).?);
}

test "older files load and unusable ones are refused" {
    const gpa = std.testing.allocator;
    const old = parse(gpa,
        \\{"version":1,"future":true,"edit":{"tone":{"contrast":0.25},"geometry":{"src_w":10,"src_h":10,"crop":{"x0":-5,"y0":-5,"x1":5,"y1":5}}}}
    ).?.edit.?;
    try std.testing.expectEqual(@as(f32, 0.25), old.tone.contrast);
    try std.testing.expect(old.tone.invert);
    try std.testing.expectEqual(null, parse(gpa, "{\"version\":2,\"edit\":{}}"));
    try std.testing.expectEqual(null, parse(gpa, "not json"));
}

test "files on disk: none, saved, damaged, set aside" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const raw = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/a.3FR", .{tmp.sub_path});
    defer gpa.free(raw);
    try std.testing.expect(try load(gpa, io, raw, 800, 600) == .none);
    try save(gpa, io, raw, .{ .edit = example() });
    try std.testing.expectEqual(example(), (try load(gpa, io, raw, 800, 600)).saved.edit.?);
    try std.testing.expect(try load(gpa, io, raw, 999, 600) == .unreadable);
    try tmp.dir.writeFile(io, .{ .sub_path = "a.3FR.fcm", .data = "{" });
    try std.testing.expect(try load(gpa, io, raw, 800, 600) == .unreadable);
    try setAside(gpa, io, raw);
    try std.testing.expect(try load(gpa, io, raw, 800, 600) == .none);
    const kept = try tmp.dir.readFileAlloc(io, "a.3FR.fcm.bak", gpa, .limited(10));
    defer gpa.free(kept);
    try std.testing.expectEqualStrings("{", kept);
}

test "rating leaves the edits alone, and edits are not needed" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const raw = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/a.3FR", .{tmp.sub_path});
    defer gpa.free(raw);
    try setRating(gpa, io, raw, 0);
    try std.testing.expect(!summary(gpa, io, raw).exists);
    try setRating(gpa, io, raw, 3);
    try std.testing.expectEqual(Summary{ .exists = true, .rating = 3 }, summary(gpa, io, raw));
    try std.testing.expectEqual(null, (try load(gpa, io, raw, 1, 1)).saved.edit);

    try save(gpa, io, raw, .{ .rating = 3, .edit = example() });
    const before = summary(gpa, io, raw);
    try setRating(gpa, io, raw, 5);
    const after = summary(gpa, io, raw);
    try std.testing.expectEqual(5, after.rating);
    try std.testing.expectEqual(before.edits, after.edits);
    try std.testing.expectEqual(example(), peek(gpa, io, raw).?.edit.?);

    try tmp.dir.writeFile(io, .{ .sub_path = "a.3FR.fcm", .data = "{" });
    try std.testing.expectError(error.UnreadableSidecar, setRating(gpa, io, raw, 1));
}
