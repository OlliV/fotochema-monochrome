//! Saved edits and the rating: a small JSON file next to the RAW, named after it
//! ("B0002669.3FR.fcm"), in the manner of Phocus's .phos. The RAW itself is
//! never written to.
const std = @import("std");
const Edit = @import("document.zig").Edit;
const files = @import("files.zig");

pub const extension = ".fcm";
const version = 1;
/// Brush strokes take room.
const max_size = 32 << 20;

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
/// Brush strokes stay in `arena`.
pub fn load(arena: std.mem.Allocator, io: std.Io, raw_path: []const u8, width: f32, height: f32) !Loaded {
    const path = try pathFor(arena, raw_path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_size)) catch |e| switch (e) {
        error.FileNotFound => return .none,
        error.OutOfMemory => return error.OutOfMemory,
        else => return .unreadable,
    };
    const saved = parse(arena, bytes) orelse return .unreadable;
    if (saved.edit) |e| if (e.geometry.src_w != width or e.geometry.src_h != height) return .unreadable;
    return .{ .saved = saved };
}

/// The saved edits, if there are any that can be read, whichever picture they
/// were made for. Brush strokes stay in `arena`.
pub fn peek(arena: std.mem.Allocator, io: std.Io, raw_path: []const u8) ?Saved {
    const path = pathFor(arena, raw_path) catch return null;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_size)) catch return null;
    return parse(arena, bytes);
}

pub const Summary = struct {
    /// There is a sidecar, readable or not.
    exists: bool = false,
    rating: u8 = 0,
    /// Changes whenever the edits do; 0 if there are none.
    edits: u64 = 0,
};

/// What the file browser needs to know.
pub fn summary(parent: std.mem.Allocator, io: std.Io, raw_path: []const u8) Summary {
    var arena_state: std.heap.ArenaAllocator = .init(parent);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const path = pathFor(gpa, raw_path) catch return .{};
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_size)) catch |e| return .{ .exists = e != error.FileNotFound };
    const saved = parse(gpa, bytes) orelse return .{ .exists = true };
    const edit = saved.edit orelse return .{ .exists = true, .rating = saved.rating };
    // Not a hash of the file: that also changes with the rating.
    const text = std.json.Stringify.valueAlloc(gpa, edit, .{}) catch return .{ .exists = true, .rating = saved.rating };
    return .{ .exists = true, .rating = saved.rating, .edits = std.hash.Wyhash.hash(0, text) | 1 };
}

/// Change only the rating. Whatever else is in the file stays.
pub fn setRating(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8, rating: u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try pathFor(arena, raw_path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_size)) catch |e| switch (e) {
        error.FileNotFound => {
            if (rating == 0) return;
            return write(gpa, io, path, .{ .rating = rating });
        },
        else => return e,
    };
    if (parse(arena, bytes) == null) return error.UnreadableSidecar;
    var root = try std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{});
    try root.object.put(arena, "rating", .{ .integer = rating });
    try files.writeAtomic(io, path, try std.json.Stringify.valueAlloc(arena, root, .{ .whitespace = .indent_2 }));
}

/// Change only the edits, or take them away. The rating stays.
pub fn setEdit(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8, edit: ?Edit) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try pathFor(arena, raw_path);
    const rating = if (std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_size))) |bytes|
        (parse(arena, bytes) orelse return error.UnreadableSidecar).rating
    else |e| switch (e) {
        error.FileNotFound => if (edit == null) return else 0,
        else => return e,
    };
    if (edit == null and rating == 0) return std.Io.Dir.cwd().deleteFile(io, path);
    try write(gpa, io, path, .{ .rating = rating, .edit = edit });
}

/// Settings missing from the file keep their defaults and unknown ones are
/// ignored, so files survive settings being added later.
fn parse(arena: std.mem.Allocator, bytes: []const u8) ?Saved {
    const v = std.json.parseFromSliceLeaky(Contents, arena, bytes, .{ .ignore_unknown_fields = true }) catch return null;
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
        .pointer => |p| {
            if (p.size == .slice) for (v) |x| if (!finite(x)) return false;
            return true;
        },
        .@"union" => switch (v) {
            inline else => |x| return finite(x),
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
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const bytes = try serialize(gpa, .{ .rating = 4, .edit = example() });
    try std.testing.expectEqual(Saved{ .rating = 4, .edit = example() }, parse(gpa, bytes).?);
}

test "masks survive saving and loading" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var e = example();
    _ = e.masks.append(.{ .name = .of("Yö \"1\""), .shape = .{ .linear = .{ .from = .{ .x = 1.25, .y = -3 } } }, .grade = .{ .exposure = 0.3 } });
    _ = e.masks.append(.{ .shape = .{ .radial = .{ .other = 7 } }, .invert = true });
    _ = e.masks.append(.{ .strokes = &.{ .{ .points = .{ .xy = &.{ .{ 5, -6 }, .{ 700, 8 } } } }, .{ .erase = true, .radius = 12.5 } } });
    e.heal = &.{ .{ .radius = 12.5, .from = .{ -40, 6 }, .points = .{ .xy = &.{.{ 30, 40 }} } }, .{ .points = .{ .xy = &.{ .{ 1, 2 }, .{ 3, 4 } } } } };
    const bytes = try serialize(arena, .{ .edit = e });
    const loaded = parse(arena, bytes).?.edit.?;
    try std.testing.expectEqualDeep(e.masks, loaded.masks);
    try std.testing.expectEqualDeep(e.heal, loaded.heal);
    try std.testing.expect(std.mem.find(u8, bytes, "\"5,-6 700,8\"") != null);
    // Compare as saved, since strokes are told apart by where they are.
    try std.testing.expectEqualStrings(bytes, try serialize(arena, parse(arena, bytes).?));
    e.masks.items[0].grade.gain = std.math.inf(f32);
    try std.testing.expect(!finite(e));
}

test "older files load and unusable ones are refused" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const old = parse(gpa,
        \\{"version":1,"future":true,"edit":{"tone":{"contrast":0.25},"geometry":{"src_w":10,"src_h":10,"crop":{"x0":-5,"y0":-5,"x1":5,"y1":5}}}}
    ).?.edit.?;
    try std.testing.expectEqual(@as(f32, 0.25), old.tone.contrast);
    try std.testing.expect(old.tone.invert);
    try std.testing.expectEqual(null, parse(gpa, "{\"version\":2,\"edit\":{}}"));
    try std.testing.expectEqual(null, parse(gpa, "not json"));
}

test "files on disk: none, saved, damaged, set aside" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const raw = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/a.3FR", .{tmp.sub_path});
    try std.testing.expect(try load(gpa, io, raw, 800, 600) == .none);
    try save(gpa, io, raw, .{ .edit = example() });
    try std.testing.expectEqual(example(), (try load(gpa, io, raw, 800, 600)).saved.edit.?);
    try std.testing.expect(try load(gpa, io, raw, 999, 600) == .unreadable);
    try tmp.dir.writeFile(io, .{ .sub_path = "a.3FR.fcm", .data = "{" });
    try std.testing.expect(try load(gpa, io, raw, 800, 600) == .unreadable);
    try setAside(gpa, io, raw);
    try std.testing.expect(try load(gpa, io, raw, 800, 600) == .none);
    const kept = try tmp.dir.readFileAlloc(io, "a.3FR.fcm.bak", gpa, .limited(10));
    try std.testing.expectEqualStrings("{", kept);
}

test "rating leaves the edits alone, and edits are not needed" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const raw = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/a.3FR", .{tmp.sub_path});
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

    try setEdit(gpa, io, raw, null);
    try std.testing.expectEqual(Summary{ .exists = true, .rating = 5 }, summary(gpa, io, raw));
    try setEdit(gpa, io, raw, example());
    try std.testing.expectEqual(after, summary(gpa, io, raw));
    try setRating(gpa, io, raw, 0);
    try setEdit(gpa, io, raw, null); // nothing is left to keep
    try std.testing.expect(!summary(gpa, io, raw).exists);
    try setEdit(gpa, io, raw, null);

    try tmp.dir.writeFile(io, .{ .sub_path = "a.3FR.fcm", .data = "{" });
    try std.testing.expectError(error.UnreadableSidecar, setRating(gpa, io, raw, 1));
    try std.testing.expectError(error.UnreadableSidecar, setEdit(gpa, io, raw, example()));
}
