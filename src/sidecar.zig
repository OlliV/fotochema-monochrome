//! Saved edits: a small JSON file next to the RAW, named after it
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
    edit: Edit,
};

pub const Loaded = union(enum) {
    /// No sidecar yet.
    none,
    edit: Edit,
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
    const edit = parse(gpa, bytes) orelse return .unreadable;
    const g = edit.geometry;
    if (g.src_w != width or g.src_h != height) return .unreadable;
    return .{ .edit = edit };
}

/// The saved edits, if there are any that can be read, whichever picture they
/// were made for.
pub fn peek(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8) ?Edit {
    const path = pathFor(gpa, raw_path) catch return null;
    defer gpa.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20)) catch return null;
    defer gpa.free(bytes);
    return parse(gpa, bytes);
}

/// Settings missing from the file keep their defaults and unknown ones are
/// ignored, so files survive settings being added later.
fn parse(gpa: std.mem.Allocator, bytes: []const u8) ?Edit {
    const parsed = std.json.parseFromSlice(Contents, gpa, bytes, .{ .ignore_unknown_fields = true }) catch return null;
    defer parsed.deinit();
    const v = parsed.value;
    if (v.version > version or !finite(v.edit)) return null;
    const g = v.edit.geometry;
    if (g.crop.width() < 1 or g.crop.height() < 1 or !g.cropFits(g.crop)) return null;
    return v.edit;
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

pub fn save(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8, edit: Edit) !void {
    const path = try pathFor(gpa, raw_path);
    defer gpa.free(path);
    const bytes = try serialize(gpa, edit);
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

fn serialize(gpa: std.mem.Allocator, edit: Edit) ![]u8 {
    return std.json.Stringify.valueAlloc(gpa, Contents{ .version = version, .edit = edit }, .{ .whitespace = .indent_2 });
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
    const bytes = try serialize(gpa, example());
    defer gpa.free(bytes);
    try std.testing.expectEqual(example(), parse(gpa, bytes).?);
}

test "older files load and unusable ones are refused" {
    const gpa = std.testing.allocator;
    const old = parse(gpa,
        \\{"version":1,"future":true,"edit":{"tone":{"contrast":0.25},"geometry":{"src_w":10,"src_h":10,"crop":{"x0":-5,"y0":-5,"x1":5,"y1":5}}}}
    ).?;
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
    try save(gpa, io, raw, example());
    try std.testing.expectEqual(example(), (try load(gpa, io, raw, 800, 600)).edit);
    try std.testing.expect(try load(gpa, io, raw, 999, 600) == .unreadable);
    try tmp.dir.writeFile(io, .{ .sub_path = "a.3FR.fcm", .data = "{" });
    try std.testing.expect(try load(gpa, io, raw, 800, 600) == .unreadable);
    try setAside(gpa, io, raw);
    try std.testing.expect(try load(gpa, io, raw, 800, 600) == .none);
    const kept = try tmp.dir.readFileAlloc(io, "a.3FR.fcm.bak", gpa, .limited(10));
    defer gpa.free(kept);
    try std.testing.expectEqualStrings("{", kept);
}
