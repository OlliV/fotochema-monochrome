//! A process that the user has made: how to demosaic, and where the matrix of the
//! camera comes from. Saved as `.fcprocess`.
const std = @import("std");
const c = @import("c");
const files = @import("../../core/files.zig");
const camera_profile = @import("camera_profile.zig");
const profiles = @import("library.zig");
const Settings = camera_profile.Settings;
const Camera = @import("camera.zig").Camera;
const Demosaic = @import("../sensor/demosaic.zig").Demosaic;
const Error = @import("table.zig").Error;
const Text = @import("../../core/text.zig").Text;
const testing = std.testing;

/// A process that the user has made. Saved as JSON, and never changed afterwards, as
/// pictures only know its name.
pub const Process = struct {
    version: u32 = 1,
    demosaic: Demosaic = .newest,
    colors: Colors = .embedded,
    /// Name of another file of the library, for `file`.
    file: []const u8 = "",

    pub const Colors = enum {
        /// What the file says, or else LibRaw, as without a process.
        embedded,
        /// Only what the file says.
        raw,
        /// Only what LibRaw has for the camera.
        libraw,
        film,
        file,

        /// Whether there is such a matrix for this picture.
        pub fn isIn(from: Colors, info: *const c.FcRawInfo) bool {
            return switch (from) {
                .embedded, .file => true,
                .raw => Camera.ofFile(info) != null,
                .libraw => Camera.ofLibRaw(info) != null,
                .film => camera_profile.hasFilm(info),
            };
        }
    };

    pub const extension = ".fcprocess";

    pub fn isSound(p: *const Process) bool {
        if (p.colors != .file) return true;
        // One made of another could go round in circles.
        return camera_profile.isProfile(p.file) and !camera_profile.isProcess(p.file) and Text(160).from(p.file) != null and std.mem.findAny(u8, p.file, "/\\") == null;
    }
};

pub fn readProcess(arena: std.mem.Allocator, bytes: []const u8) Error!Process {
    const Version = struct { version: u32 };
    const options: std.json.ParseOptions = .{ .ignore_unknown_fields = true, .allocate = .alloc_always };
    // A newer one may have choices that this app doesn't know.
    const v = std.json.parseFromSliceLeaky(Version, arena, bytes, options) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.Damaged;
    if (v.version != 1) return error.Unsupported;
    const p = std.json.parseFromSliceLeaky(Process, arena, bytes, options) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidEnumTag => error.Unsupported,
        else => error.Damaged,
    };
    return if (p.isSound()) p else error.Damaged;
}

/// Whether the matrix in the file is the one that `embedded` goes by.
pub fn embeddedIsOfFile(info: *const c.FcRawInfo) bool {
    return !std.mem.allEqual(f32, &info.to_xyz[0], 0) or
        !std.mem.allEqual(f32, &info.file_from_xyz[0], 0) and std.meta.eql(info.from_xyz, info.file_from_xyz);
}

// ---------------------------------------------------------------- tests

test "a process of the user's own says how to demosaic and which matrix counts" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [1024]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    profiles.setFolder(testing.allocator, testing.io, root);
    defer profiles.close();
    const l = profiles.library().?;

    // The file says something else than LibRaw, and is what counts usually.
    const of_file = [9]f32{ 1.0887, -0.6152, 0.1034, -0.3564, 1.2412, 0.4224, 0.0063, 0.0626, 1.0123 };
    const of_libraw = [9]f32{ 0.8236, 0.1746, -0.1314, -0.8251, 1.5953, 0.2428, -0.3673, 0.5786, 0.5771 };
    var info = std.mem.zeroes(c.FcRawInfo);
    info.light = @splat(5500);
    info.file_light = @splat(5500);
    info.from_xyz = @splat(of_file);
    info.file_from_xyz = @splat(of_file);
    info.libraw_from_xyz = of_libraw;
    const gains = [2]f32{ 1.8, 1.5 };
    const usual = camera_profile.matrixFor(&info, gains, &.{});
    const Make = struct {
        fn make(lib: *profiles.Library, al: std.mem.Allocator, name: []const u8, p: Process) !Settings {
            return .{ .kind = .file, .file = Text(160).from(try lib.keepProcess(al, name, &p)).? };
        }
    };
    const plain = try Make.make(l, arena, "Plain", .{ .demosaic = .linear });
    const raw = try Make.make(l, arena, "Raw", .{ .colors = .raw });
    const other = try Make.make(l, arena, "a/b", .{ .colors = .libraw });
    try testing.expectEqualStrings("a-b.fcprocess", other.file.slice());
    try testing.expect(!camera_profile.isMissing(&plain) and camera_profile.processFor(&plain).?.demosaic == .linear and camera_profile.processFor(&raw).?.demosaic == .lmmse);
    try testing.expectEqual(usual, camera_profile.matrixFor(&info, gains, &plain));
    try testing.expectEqual(usual, camera_profile.matrixFor(&info, gains, &raw));
    var known = info;
    known.from_xyz = @splat(of_libraw);
    try testing.expectEqual(camera_profile.matrixFor(&known, gains, &.{}), camera_profile.matrixFor(&info, gains, &other));
    try testing.expect(!std.meta.eql(usual, camera_profile.matrixFor(&info, gains, &other)));
    try testing.expect(embeddedIsOfFile(&info) and !embeddedIsOfFile(&known));
    // A matrix to XYZ alone, as Leaf's backs write.
    known.file_from_xyz = @splat(@splat(0));
    known.file_to_xyz = @splat(.{ 0.7, 0.2, 0.06, 0.3, 0.8, -0.1, 0, -0.2, 1.02 });
    const back = camera_profile.matrixFor(&known, gains, &raw);
    for (back) |row| try testing.expectApproxEqAbs(1, row[0] + row[1] + row[2], 1e-4);
    try testing.expect(!std.meta.eql(back, camera_profile.matrixFor(&known, gains, &.{})));
    // Without such a matrix it isn't offered, and is as without a process.
    known.file_to_xyz = @splat(@splat(0));
    known.libraw_from_xyz = @splat(0);
    for ([_]*const Settings{ &raw, &other }) |s| {
        try testing.expect(!camera_profile.suits(s, &known) and !camera_profile.isMissing(s));
        try testing.expectEqual(camera_profile.matrixFor(&known, gains, &.{}), camera_profile.matrixFor(&known, gains, s));
    }

    // One with a file does what the file does.
    const cube = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ root, "Look.cube" }), cube);
    const table: Settings = .{ .kind = .file, .file = Text(160).from("Look.cube").? };
    const with_table = try Make.make(l, arena, "Table", .{ .colors = .file, .file = "Look.cube" });
    try testing.expect(with_table.hasGamma() and camera_profile.tableFor(&with_table).? == camera_profile.tableFor(&table).?);
    const gone = try Make.make(l, arena, "Gone", .{ .demosaic = .linear, .colors = .file, .file = "Gone.cube" });
    try testing.expect(camera_profile.isMissing(&gone) and camera_profile.processFor(&gone).?.demosaic == .linear);

    // Another of the same name doesn't take its place, and none is made of another.
    const second = try Make.make(l, arena, "Plain", .{ .demosaic = .lmmse });
    try testing.expectEqualStrings("Plain 2.fcprocess", second.file.slice());
    try testing.expectError(error.Damaged, l.keepProcess(arena, "x", &.{ .colors = .file, .file = "Plain.fcprocess" }));
    const newer = try std.fs.path.join(arena, &.{ root, "Newer.fcprocess" });
    for ([_][]const u8{ "{\"version\": 2, \"demosaic\": \"better\"}", "{\"version\": 1, \"demosaic\": \"better\"}" }) |text| {
        try files.writeAtomic(testing.io, newer, text);
        try testing.expectError(error.Unsupported, l.import(arena, newer));
    }
}
