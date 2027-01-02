//! Where the app looks for profiles: its own folders, those of Adobe's software, and
//! the ones added in Settings › Paths, which are saved as settings, one per line.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const camera_profile = @import("../resources/camera_profile/camera_profile.zig");
const lenses = @import("../resources/lens/library.zig");
const profiles = @import("../resources/camera_profile/library.zig");

pub const Kind = enum(c_int) {
    lens = c.FC_PATHS_LENS,
    camera = c.FC_PATHS_CAMERA,

    pub fn setting(k: Kind) [:0]const u8 {
        return switch (k) {
            .lens => "lensProfileFolder", // from when there could only be one
            .camera => "cameraProfileFolders",
        };
    }
};

/// Use the folders that are saved.
pub fn load(a: *App, kind: Kind) void {
    var buf: [32 << 10]u8 = undefined;
    buf[0] = 0;
    c.fc_get_setting(kind.setting().ptr, &buf, buf.len);
    use(a, kind, std.mem.sliceTo(&buf, 0));
}

fn use(a: *App, kind: Kind, text: []const u8) void {
    switch (kind) {
        .lens => a.setLensFolders(text),
        .camera => if (profiles.library()) |l| l.setExtra(text) catch {},
    }
}

fn extra(a: *const App, kind: Kind) []const u8 {
    return switch (kind) {
        .lens => a.lens_folders,
        .camera => if (profiles.library()) |l| l.extra else "",
    };
}

fn change(a: *App, kind: Kind, text: [:0]const u8) void {
    use(a, kind, text);
    c.fc_set_setting(kind.setting().ptr, text.ptr);
    if (kind == .camera) if (profiles.library()) |l| l.preload();
}

/// False if it is looked in already.
pub fn add(a: *App, kind: Kind, path: []const u8) bool {
    var known: [64]c.FcPath = undefined;
    for (known[0..list(a, kind, &known)]) |*p| if (std.mem.eql(u8, std.mem.sliceTo(&p.path, 0), path)) return false;
    const text = with(a.gpa, extra(a, kind), path) catch return true;
    defer a.gpa.free(text);
    change(a, kind, text);
    return true;
}

pub fn remove(a: *App, kind: Kind, path: []const u8) void {
    const text = without(a.gpa, extra(a, kind), path) catch return;
    defer a.gpa.free(text);
    change(a, kind, text);
}

fn with(gpa: std.mem.Allocator, text: []const u8, path: []const u8) ![:0]u8 {
    return std.fmt.allocPrintSentinel(gpa, "{s}{s}{s}", .{ text, if (text.len > 0) "\n" else "", path }, 0);
}

fn without(gpa: std.mem.Allocator, text: []const u8, path: []const u8) ![:0]u8 {
    var left: std.ArrayList([]const u8) = .empty;
    defer left.deinit(gpa);
    var it = std.mem.tokenizeScalar(u8, text, '\n');
    while (it.next()) |p| if (!std.mem.eql(u8, p, path)) try left.append(gpa, p);
    return std.mem.joinZ(gpa, "\n", left.items);
}

/// All folders of a kind, in the order they are looked in. Returns how many.
pub fn list(a: *App, kind: Kind, out: []c.FcPath) usize {
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var n: usize = 0;
    switch (kind) {
        .lens => {
            const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "";
            for (lenses.folders(arena, a.io, home, a.lens_folders) catch &.{}) |f| put(a.io, out, &n, f.path, switch (f.origin) {
                .own => c.FC_PATH_OWN,
                .extra => c.FC_PATH_EXTRA,
                .user, .builtin => c.FC_PATH_ADOBE,
            });
        },
        .camera => {
            var usual: [1024]u8 = @splat(0);
            c.fc_support_folder("Processes", &usual, usual.len);
            put(a.io, out, &n, if (profiles.library()) |l| l.folder else std.mem.sliceTo(&usual, 0), c.FC_PATH_OWN);
            var it = std.mem.tokenizeScalar(u8, extra(a, kind), '\n');
            while (it.next()) |path| put(a.io, out, &n, path, c.FC_PATH_EXTRA);
        },
    }
    return n;
}

fn put(io: std.Io, out: []c.FcPath, n: *usize, path: []const u8, whose: c_int) void {
    if (n.* == out.len) return;
    const p = &out[n.*];
    if (path.len >= p.path.len) return;
    p.* = std.mem.zeroes(c.FcPath);
    @memcpy(p.path[0..path.len], path);
    p.whose = whose;
    p.there = if (std.Io.Dir.cwd().access(io, path, .{})) true else |_| false;
    n.* += 1;
}

test "folders are added at the end and removed by path" {
    const gpa = std.testing.allocator;
    const one = try with(gpa, "", "/a b");
    defer gpa.free(one);
    const two = try with(gpa, one, "/c");
    defer gpa.free(two);
    try std.testing.expectEqualStrings("/a b\n/c", two);
    const left = try without(gpa, two, "/a b");
    defer gpa.free(left);
    try std.testing.expectEqualStrings("/c", left);
    const none = try without(gpa, left, "/c");
    defer gpa.free(none);
    try std.testing.expectEqualStrings("", none);
}
