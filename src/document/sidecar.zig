//! Saved edits and the rating: a small JSON file next to the RAW, named after it
//! ("B0002669.3FR.fcm"), in the manner of Phocus's .phos. The RAW itself is
//! never written to.
const std = @import("std");
const Edit = @import("edits/edit.zig").Edit;
const Name = @import("../pipeline/masks/masks.zig").Name;
const Paper = @import("../output/print/paper.zig").Paper;
const files = @import("../core/files.zig");

pub const extension = ".fcm";
/// Brush strokes take room.
const max_size = 32 << 20;

/// One way to edit the picture, independent of the others.
pub const Version = struct {
    /// What the user knows it by. Never 0.
    number: u32 = 1,
    /// The preset it was started with, if any.
    name: Name = .{},
    /// What it was made to be printed on, if that was said.
    paper: ?Paper = null,
    edit: Edit = .{},
};

pub const Saved = struct {
    /// 0 to 5 stars, for all versions together.
    rating: u8 = 0,
    /// Marked to be deleted.
    rejected: bool = false,
    /// Number of the version being used.
    current: u32 = 1,
    /// Empty if the picture has only been rated.
    versions: []const Version = &.{},

    /// The edit being used.
    pub fn edit(s: *const Saved) ?*const Edit {
        for (s.versions) |*v| if (v.number == s.current) return &v.edit;
        return null;
    }
};

/// A picture with one version is saved in the first format, which had only that.
const One = struct { app: []const u8 = app_name, version: u32 = 1, rating: u8, rejected: ?bool, edit: ?Edit };
const Several = struct { app: []const u8 = app_name, version: u32 = 2, rating: u8, rejected: ?bool, current: u32, versions: []const Version };
const app_name = "Fotochema Monochrome";

/// Either format.
const Contents = struct {
    version: u32,
    rating: u8 = 0,
    rejected: bool = false,
    edit: ?Edit = null,
    current: u32 = 1,
    versions: []const Version = &.{},
};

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
    for (saved.versions) |v| if (v.edit.geometry.src_w != width or v.edit.geometry.src_h != height) return .unreadable;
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
    rejected: bool = false,
    /// Changes whenever the edit being used does; 0 if there is none.
    edits: u64 = 0,
    /// The same, but only for what shows in the picture, not its metadata.
    look: u64 = 0,
    /// The same for all versions, and which of them is used.
    all: u64 = 0,
    versions: usize = 0,
    current: u32 = 1,
};

/// What the file browser needs to know.
pub fn summary(parent: std.mem.Allocator, io: std.Io, raw_path: []const u8) Summary {
    var arena_state: std.heap.ArenaAllocator = .init(parent);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const path = pathFor(gpa, raw_path) catch return .{};
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_size)) catch |e| return .{ .exists = e != error.FileNotFound };
    const saved = parse(gpa, bytes) orelse return .{ .exists = true };
    const edit = saved.edit() orelse return .{ .exists = true, .rating = saved.rating, .rejected = saved.rejected };
    // Not a hash of the file: that also changes with the rating.
    var out: Summary = .{ .exists = true, .rating = saved.rating, .rejected = saved.rejected, .versions = saved.versions.len, .current = saved.current };
    out.edits = hash(gpa, edit.*) catch return out;
    out.look = hash(gpa, Look{ .edit = edit }) catch 0;
    out.all = hash(gpa, .{ saved.current, saved.versions }) catch 0;
    return out;
}

fn hash(gpa: std.mem.Allocator, v: anytype) !u64 {
    return std.hash.Wyhash.hash(0, try std.json.Stringify.valueAlloc(gpa, v, .{})) | 1;
}

/// Writes an edit without its metadata.
const Look = struct {
    edit: *const Edit,

    pub fn jsonStringify(l: Look, w: anytype) !void {
        try w.beginObject();
        inline for (comptime std.meta.fieldNames(Edit)) |name| if (comptime !std.mem.eql(u8, name, "info")) {
            try w.objectField(name);
            try w.write(@field(l.edit, name));
        };
        try w.endObject();
    }
};

/// What is noted about a picture besides its edits.
pub const Mark = union(enum) { rating: u8, rejected: bool };

/// Change only this. Whatever else is in the file stays.
pub fn setMark(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8, mark: Mark) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try pathFor(arena, raw_path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_size)) catch |e| switch (e) {
        error.FileNotFound => {
            switch (mark) {
                .rating => |n| if (n > 0) try write(gpa, io, path, .{ .rating = n }),
                .rejected => |yes| if (yes) try write(gpa, io, path, .{ .rejected = true }),
            }
            return;
        },
        else => return e,
    };
    if (parse(arena, bytes) == null) return error.UnreadableSidecar;
    var root = try std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{});
    switch (mark) {
        .rating => |n| try root.object.put(arena, "rating", .{ .integer = n }),
        .rejected => |yes| if (yes) try root.object.put(arena, "rejected", .{ .bool = true }) else {
            _ = root.object.orderedRemove("rejected");
        },
    }
    try files.writeAtomic(io, path, try std.json.Stringify.valueAlloc(arena, root, .{ .whitespace = .indent_2 }));
}

/// Change only the versions, or take them all away. The rating and the reject flag stay.
pub fn setVersions(gpa: std.mem.Allocator, io: std.Io, raw_path: []const u8, new: Saved) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try pathFor(arena, raw_path);
    var saved = new;
    const old: Saved = if (std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_size))) |bytes|
        parse(arena, bytes) orelse return error.UnreadableSidecar
    else |e| switch (e) {
        error.FileNotFound => if (new.versions.len == 0) return else .{},
        else => return e,
    };
    saved.rating = old.rating;
    saved.rejected = old.rejected;
    if (saved.versions.len == 0 and saved.rating == 0 and !saved.rejected) return std.Io.Dir.cwd().deleteFile(io, path);
    try write(gpa, io, path, saved);
}

/// What files from before there were two kinds of vignettes say about theirs,
/// which is now a part of the scanning lens.
pub const Old = struct {
    edit: ?Edited = null,
    versions: []const struct { edit: Edited = .{} } = &.{},

    pub const Edited = struct {
        vignette: struct { amount: ?f32 = null, midpoint: f32 = 0.2 } = .{},

        /// Put it where it belongs, so that the picture stays as it was.
        /// Returns whether there was one, even if it did nothing.
        pub fn carryOver(o: *const Edited, e: *Edit) bool {
            const amount = o.vignette.amount orelse return false;
            e.vignette = .{};
            e.lens.manual = .{ .amount = amount, .midpoint = o.vignette.midpoint };
            return true;
        }
    };

    pub fn of(arena: std.mem.Allocator, bytes: []const u8) ?Old {
        if (std.mem.find(u8, bytes, "\"amount\"") == null) return null;
        return std.json.parseFromSliceLeaky(Old, arena, bytes, .{ .ignore_unknown_fields = true }) catch null;
    }
};

/// Settings missing from the file keep their defaults and unknown ones are
/// ignored, so files survive settings being added later.
fn parse(arena: std.mem.Allocator, bytes: []const u8) ?Saved {
    var v = std.json.parseFromSliceLeaky(Contents, arena, bytes, .{ .ignore_unknown_fields = true }) catch return null;
    if (Old.of(arena, bytes)) |old| {
        if (old.edit) |*o| if (v.edit) |*e| {
            _ = o.carryOver(e);
        };
        const versions = arena.dupe(Version, v.versions) catch return null;
        for (versions, old.versions) |*new, *o| _ = o.edit.carryOver(&new.edit);
        v.versions = versions;
    }
    if (v.rating > 5) return null;
    const out: Saved = switch (v.version) {
        0, 1 => .{ .rating = v.rating, .rejected = v.rejected, .versions = if (v.edit) |e| arena.dupe(Version, &.{.{ .edit = e }}) catch return null else &.{} },
        2 => .{ .rating = v.rating, .rejected = v.rejected, .current = v.current, .versions = v.versions },
        else => return null,
    };
    for (out.versions, 0..) |*a, i| {
        if (a.number == 0 or !usable(&a.edit)) return null;
        for (out.versions[0..i]) |b| if (a.number == b.number) return null;
    }
    if (out.versions.len > 0 and out.edit() == null) return null;
    return out;
}

/// Whether nothing in it would upset the rest of the program.
pub fn usable(e: *const Edit) bool {
    const g = e.geometry;
    return finite(e.*) and g.src_w >= 1 and g.src_h >= 1 and g.punch >= 1 and g.crop.width() >= 1 and g.crop.height() >= 1 and g.cropFits(g.crop);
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
    const options: std.json.Stringify.Options = .{ .whitespace = .indent_2, .emit_null_optional_fields = false };
    const v = saved.versions;
    // Left out unless it is set, as in files from before there was one.
    const rejected: ?bool = if (saved.rejected) true else null;
    if (v.len == 0) return std.json.Stringify.valueAlloc(gpa, One{ .rating = saved.rating, .rejected = rejected, .edit = null }, options);
    if (v.len == 1 and v[0].number == 1 and v[0].name.slice().len == 0 and v[0].paper == null) return std.json.Stringify.valueAlloc(gpa, One{ .rating = saved.rating, .rejected = rejected, .edit = v[0].edit }, options);
    return std.json.Stringify.valueAlloc(gpa, Several{ .rating = saved.rating, .rejected = rejected, .current = saved.current, .versions = v }, options);
}

// ---------------------------------------------------------------- tests

fn example() Edit {
    @setEvalBranchQuota(10_000);
    var e: Edit = .{ .geometry = .init(800, 600, 1) };
    e.geometry.mirror = true;
    e.geometry.straighten(2.5, e.geometry.crop);
    e.source.mode = .color;
    e.tone.shadows = -0.37;
    return e;
}

fn only(comptime rating: u8, comptime e: Edit) Saved {
    return .{ .rating = rating, .versions = &.{.{ .edit = e }} };
}

test "an edit survives saving and loading exactly" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const bytes = try serialize(gpa, only(4, comptime example()));
    try std.testing.expectEqualDeep(only(4, comptime example()), parse(gpa, bytes).?);
}

test "an old vignette moves to the scanning lens" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const g = "\"geometry\":{\"src_w\":800,\"src_h\":600,\"crop\":{\"x0\":-10,\"y0\":-10,\"x1\":10,\"y1\":10}}";
    const old = "{\"version\":1,\"edit\":{" ++ g ++ ",\"vignette\":{\"amount\":-0.75,\"midpoint\":0.3}}}";
    const one = parse(arena, old).?.edit().?;
    try std.testing.expectEqual(@TypeOf(one.lens.manual){ .amount = -0.75, .midpoint = 0.3 }, one.lens.manual);
    try std.testing.expectEqual(@TypeOf(one.vignette){}, one.vignette);
    // It stays there, and the new one is left alone.
    var again = one.*;
    again.vignette = .{ .edges = 1, .midpoint = 0.4 };
    const saved = parse(arena, try serialize(arena, .{ .versions = &.{.{ .edit = again }} })).?;
    try std.testing.expectEqualDeep(again, saved.edit().?.*);

    const several = "{\"version\":2,\"current\":2,\"versions\":[{\"number\":1,\"edit\":{" ++ g ++ "}},{\"number\":2,\"edit\":{" ++ g ++ ",\"vignette\":{\"amount\":1,\"midpoint\":0.2}}}]}";
    const both = parse(arena, several).?;
    try std.testing.expect(both.versions[0].edit.lens.manual.amount == 0 and both.edit().?.lens.manual.amount == 1);
}

test "masks survive saving and loading" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var e = example();
    _ = e.masks.append(.{ .name = .of("Yö \"1\""), .shape = .{ .linear = .{ .from = .{ .x = 1.25, .y = -3 } } }, .grade = .{ .exposure = 0.3 } });
    _ = e.masks.append(.{ .shape = .{ .radial = .{ .other = 7 } }, .invert = true });
    _ = e.masks.append(.{ .strokes = &.{ .{ .points = .{ .xy = &.{ .{ 5, -6 }, .{ 700, 8 } } }, .pressure = .{ .levels = &.{ 10, 255 } } }, .{ .erase = true, .radius = 12.5 } } });
    e.heal = &.{ .{ .radius = 12.5, .from = .{ -40, 6 }, .points = .{ .xy = &.{.{ 30, 40 }} } }, .{ .radius = 9, .model = @import("../platform/models.zig").nameOf(1), .points = .{ .xy = &.{.{ 31, 41 }} } }, .{ .kind = .drying, .points = .{ .xy = &.{ .{ 1, 2 }, .{ 3, 4 } } } }, .{ .kind = .patch, .radius = 2.5, .points = .{ .xy = &.{ .{ 50, 50 }, .{ 90, 50 }, .{ 50, 90 } } } }, .{ .kind = .rectangle, .radius = 2, .points = .{ .xy = &.{ .{ 5, 5 }, .{ 9, 5 }, .{ 9, 8 }, .{ 5, 8 } } } }, .{ .kind = .spill, .radius = 60, .points = .{ .xy = &.{.{ 7, 7 }} } }, .{ .kind = .edge, .points = .{ .xy = &.{ .{ 1, 7 }, .{ 90, 7 } } } }, .{ .kind = .moire, .radius = 300, .amount = 0.5, .points = .{ .xy = &.{.{ 8, 8 }} } } };
    const bytes = try serialize(arena, .{ .versions = &.{.{ .edit = e }} });
    const loaded = parse(arena, bytes).?.edit().?;
    try std.testing.expectEqualDeep(e.masks, loaded.masks);
    try std.testing.expectEqualDeep(e.heal, loaded.heal);
    try std.testing.expect(std.mem.find(u8, bytes, "\"5,-6 700,8\"") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "\"0aff\"") != null);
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
    ).?.edit().?;
    try std.testing.expectEqual(@as(f32, 0.25), old.tone.contrast);
    try std.testing.expect(old.tone.invert);
    // From before there was a choice.
    try std.testing.expectEqual(.film, old.medium);
    try std.testing.expectEqual(.linear, old.source.demosaic);
    const digital = parse(gpa,
        \\{"version":1,"edit":{"medium":"digital","tone":{"invert":false},"geometry":{"src_w":10,"src_h":10,"crop":{"x0":-5,"y0":-5,"x1":5,"y1":5}}}}
    ).?;
    try std.testing.expectEqual(.digital, digital.edit().?.medium);
    try std.testing.expectEqual(.digital, parse(gpa, try serialize(gpa, digital)).?.edit().?.medium);
    try std.testing.expectEqual(null, parse(gpa, "{\"version\":3,\"edit\":{}}"));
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
    try save(gpa, io, raw, only(0, comptime example()));
    try std.testing.expectEqual(example(), (try load(gpa, io, raw, 800, 600)).saved.edit().?.*);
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
    try setMark(gpa, io, raw, .{ .rating = 0 });
    try std.testing.expect(!summary(gpa, io, raw).exists);
    try setMark(gpa, io, raw, .{ .rating = 3 });
    try std.testing.expectEqual(Summary{ .exists = true, .rating = 3 }, summary(gpa, io, raw));
    try std.testing.expectEqual(null, (try load(gpa, io, raw, 1, 1)).saved.edit());

    try save(gpa, io, raw, only(3, comptime example()));
    const before = summary(gpa, io, raw);
    try setMark(gpa, io, raw, .{ .rating = 5 });
    const after = summary(gpa, io, raw);
    try std.testing.expectEqual(5, after.rating);
    try std.testing.expectEqual(before.edits, after.edits);
    try std.testing.expectEqual(example(), peek(gpa, io, raw).?.edit().?.*);

    try setVersions(gpa, io, raw, .{});
    try std.testing.expectEqual(Summary{ .exists = true, .rating = 5 }, summary(gpa, io, raw));
    try setVersions(gpa, io, raw, only(0, comptime example()));
    try std.testing.expectEqual(after, summary(gpa, io, raw));
    try setMark(gpa, io, raw, .{ .rating = 0 });
    try setVersions(gpa, io, raw, .{}); // nothing is left to keep
    try std.testing.expect(!summary(gpa, io, raw).exists);
    try setVersions(gpa, io, raw, .{});

    try tmp.dir.writeFile(io, .{ .sub_path = "a.3FR.fcm", .data = "{" });
    try std.testing.expectError(error.UnreadableSidecar, setMark(gpa, io, raw, .{ .rating = 1 }));
    try std.testing.expectError(error.UnreadableSidecar, setVersions(gpa, io, raw, only(0, comptime example())));
}

test "rejecting leaves the rest alone and goes away without a trace" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const gpa = arena_state.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const raw = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/a.3FR", .{tmp.sub_path});
    // Nothing to keep, nothing written.
    try setMark(gpa, io, raw, .{ .rejected = false });
    try std.testing.expect(!summary(gpa, io, raw).exists);
    try setMark(gpa, io, raw, .{ .rejected = true });
    try std.testing.expectEqual(Summary{ .exists = true, .rejected = true }, summary(gpa, io, raw));

    // It outlives rating, and changing the versions from elsewhere.
    try setMark(gpa, io, raw, .{ .rating = 2 });
    try setVersions(gpa, io, raw, only(0, comptime example()));
    const s = summary(gpa, io, raw);
    try std.testing.expect(s.rejected and s.rating == 2 and s.versions == 1);
    try setMark(gpa, io, raw, .{ .rating = 0 });
    try setVersions(gpa, io, raw, .{});
    try std.testing.expect(summary(gpa, io, raw).rejected);

    try save(gpa, io, raw, only(4, comptime example()));
    const path = try pathFor(gpa, raw);
    const before = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_size));
    try std.testing.expect(std.mem.find(u8, before, "rejected") == null);
    try setMark(gpa, io, raw, .{ .rejected = true });
    try std.testing.expect(peek(gpa, io, raw).?.rejected);
    try setMark(gpa, io, raw, .{ .rejected = false });
    const after = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(max_size));
    try std.testing.expect(std.mem.find(u8, after, "rejected") == null);
    try std.testing.expectEqualDeep(only(4, comptime example()), peek(gpa, io, raw).?);
}

test "several versions survive saving and loading" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var other = example();
    other.tone.exposure = 1;
    const paper: Paper = .{ .kind = .profile, .path = @FieldType(Paper, "path").from("/a/Rag.icc").?, .name = .of("Rag"), .intent = .relative };
    const saved: Saved = .{ .rating = 2, .current = 4, .versions = &.{ .{ .edit = example() }, .{ .number = 4, .name = .of("Hard"), .paper = paper, .edit = other } } };
    const bytes = try serialize(arena, saved);
    const back = parse(arena, bytes).?;
    // Only where there is one, so that other files stay as they were.
    try std.testing.expectEqual(1, std.mem.count(u8, bytes, "\"paper\""));
    try std.testing.expectEqualDeep(saved, back);
    try std.testing.expectEqual(@as(f32, 1), back.edit().?.tone.exposure);
    // Not without the version in use, nor two with the same number.
    try std.testing.expectEqual(null, parse(arena, try serialize(arena, .{ .current = 3, .versions = saved.versions })));
    try std.testing.expectEqual(null, parse(arena, try serialize(arena, .{ .versions = &.{ saved.versions[0], saved.versions[0] } })));

    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const raw = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/a.3FR", .{tmp.sub_path});
    try save(arena, io, raw, saved);
    const a = summary(arena, io, raw);
    try std.testing.expect(a.versions == 2 and a.current == 4);
    try setMark(arena, io, raw, .{ .rating = 5 });
    try std.testing.expectEqual(a.all, summary(arena, io, raw).all);
    try setVersions(arena, io, raw, .{ .current = 1, .versions = saved.versions });
    const b = summary(arena, io, raw);
    try std.testing.expect(a.all != b.all and a.edits != b.edits and b.rating == 5);
}

test "Smart looks are saved with what was found for them, and the model that found it" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var e = example();
    for (@import("../pipeline/smart_looks/looks.zig").Look.all) |look| e.smart.add(look.fresh());
    e.smart.items[1].amount().* = 0.4;
    for ([_][]const u8{ "skyseg-1", "vision-people-1-macos-27.2.1", "vision-faces-3-macos-27.2.1", "vision-landmarks-3-macos-27.2.1+mediapipe-multiclass-1" }, [_]@import("../pipeline/smart_looks/looks.zig").Target{ .sky, .people, .faces, .beard }) |model, target| {
        e.smart.tell(target, .{ .where = .{ .box = .{ .x0 = 2, .y0 = 2, .x1 = 90, .y1 = 60 }, .map = try .pack(arena, 3, 2, &.{ 1, 1, 0.5, 0, 0, 0 }), .model = @import("../platform/models.zig").Name.from(model).? } });
    }
    const in_color = @import("modes.zig").of(e.medium).channels == .three;
    const shown: usize = if (in_color) 7 else 6;
    // As a mask of its own it still says so.
    _ = e.masks.append(e.smart.items[0].mask(true).?);
    const bytes = try serialize(arena, .{ .versions = &.{.{ .edit = e }} });
    const loaded = parse(arena, bytes).?.edit().?;
    try std.testing.expect(std.meta.eql(e.smart, loaded.smart));
    try std.testing.expectEqualStrings("skyseg-1", loaded.masks.items[0].shape.found.model.slice());
    try std.testing.expectEqual(4, std.mem.count(u8, bytes, "skyseg-1"));
    try std.testing.expectEqual(2, std.mem.count(u8, bytes, "vision-people-1"));
    try std.testing.expectEqual(1, std.mem.count(u8, bytes, "27.2.1+mediapipe-multiclass-1\""));
    // One more mask than there may be doesn't get into a file.
    while (e.masks.append(.{})) |_| {}
    try std.testing.expectEqual(16, e.masks.len);
    try std.testing.expectEqual(16 + shown, e.drawn().masks.len);
    try std.testing.expectEqual(16 + shown, e.drawn().drawn().masks.len);
    try std.testing.expect(parse(arena, try serialize(arena, .{ .versions = &.{.{ .edit = e }} })) != null);
    try std.testing.expect(parse(arena, try serialize(arena, .{ .versions = &.{.{ .edit = e.drawn() }} })) == null);
}
