//! The neural networks that can be downloaded in Settings, for everything that has an AI of
//! its own. What they are is in src/platform/weights.m, and downloading them in model.m.
//!
//! Each edit says which ones it was made with, by `id`, and keeps to them, so that it stays as
//! it is when there are newer ones. Until one is there, something else stands in.
const std = @import("std");
const c = @import("c");
const Text = @import("tools/lens/correction.zig").Text;

pub const count = c.FC_MODELS;
/// As it is saved. One that is too long would make the whole file unreadable.
pub const Name = Text(64);

pub const Use = enum(c_int) { noise = c.FC_MODEL_NOISE, heal = c.FC_MODEL_HEAL, sky = c.FC_MODEL_SKY, parts = c.FC_MODEL_PARTS };

var paths: [count][4096]u8 = @splat(@splat(0));
/// Which models are there. A file of the right size counts; whether it is the right one is
/// seen when it is read.
pub var ready: [count]bool = @splat(false);
/// Null before there is a folder.
pub var io: ?std.Io = null;

pub fn path(model: usize) [:0]const u8 {
    return std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&paths[model])), 0);
}

pub fn about(model: usize) *const c.FcModel {
    return c.fc_model(@intCast(model));
}

pub fn nameOf(model: usize) Name {
    return Name.from(std.mem.span(about(model).id)).?;
}

/// What an edit gets that had none yet.
pub fn newest(use: Use) usize {
    var i: usize = count;
    while (i > 0) {
        i -= 1;
        if (about(i).use == @backingInt(use)) return i;
    }
    unreachable; // there is one for each
}

/// By the name in an edit. Null for one that only a newer version of the app knows.
pub fn known(use: Use, name: []const u8) ?usize {
    for (0..count) |i| if (about(i).use == @backingInt(use) and std.mem.eql(u8, std.mem.span(about(i).id), name)) return i;
    return null;
}

/// The same, whatever it is for.
pub fn named(name: []const u8) ?usize {
    for (std.enums.values(Use)) |use| if (known(use, name)) |i| return i;
    return null;
}

/// Where the models are kept. Main thread, as is `look`, and not while one is in use.
pub fn setFolder(io_: std.Io, folder: []const u8) void {
    io = io_;
    for (&paths, 0..) |*p, i| {
        p.* = @splat(0);
        if (folder.len > 0) _ = std.fmt.bufPrint(p[0 .. p.len - 1], "{s}/{s}", .{ folder, about(i).file }) catch {
            p[0] = 0;
        };
    }
    look(io_);
}

/// Sees which models are there, as they may have come or gone.
pub fn look(io_: std.Io) void {
    for (&ready, 0..) |*r, i| {
        r.* = false;
        const at = path(i);
        if (at.len == 0) continue;
        const stat = std.Io.Dir.cwd().statFile(io_, at, .{}) catch continue;
        r.* = stat.size == about(i).size;
    }
}

test "models are found by the names in saved edits" {
    const testing = std.testing;
    try testing.expectEqual(0, known(.noise, "okeinla-1.2"));
    try testing.expectEqual(1, known(.heal, "lama-big"));
    try testing.expectEqual(2, known(.sky, "skyseg-1"));
    try testing.expectEqual(3, known(.parts, "mediapipe-multiclass-1"));
    try testing.expectEqual(null, known(.noise, "okeinla-9"));
    try testing.expectEqual(null, known(.noise, "lama-big"));
    for (std.enums.values(Use)) |use| try testing.expectEqual(@backingInt(use), about(newest(use)).use);
    for (0..count) |i| {
        try testing.expectEqual(i, named(std.mem.span(about(i).id)));
        try testing.expect(Name.from(std.mem.span(about(i).id)) != null);
        // They are all in one folder.
        for (0..i) |k| try testing.expect(!std.mem.eql(u8, std.mem.span(about(i).file), std.mem.span(about(k).file)));
    }
}
