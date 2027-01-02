//! The files with profiles, in the folders of *Settings › Paths*.
const std = @import("std");
const c = @import("c");
const files = @import("../../core/files.zig");
const natural = @import("../../core/natural.zig");
const dcp = @import("dcp.zig");
const Text = @import("../../core/text.zig").Text;
const Table = @import("table.zig").Table;
const xmp = @import("xmp.zig");
const chart_file = @import("chart_file.zig");
const Chart = @import("chart_file.zig").Chart;
const camera_profile = @import("camera_profile.zig");
const Settings = @import("camera_profile.zig").Settings;
const camera_colors = @import("camera.zig");
const process_file = @import("process.zig");
const Process = process_file.Process;
const testing = std.testing;

/// The files in the app's folder. Pictures are made on several threads, which all
/// need them, so there is one of these for the whole app.
pub const Library = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// Where imported ones are kept. Empty to have none.
    folder: []const u8,
    /// More to look in after that, one per line. What an earlier one has wins.
    extra: []const u8 = "",
    /// The files in all of them and in the folders inside, by name. Null until needed.
    index: ?Index = null,
    mutex: std.Io.Mutex = .init,
    /// Once read a table stays, as somebody may be using it. Null if it can't be
    /// read.
    known: std.ArrayList(Known) = .empty,
    /// The cameras that files are for, null if for any. Only of those that could be read.
    cameras: std.ArrayList(struct { name: []const u8, path: []const u8, camera: ?[]const u8 }) = .empty,

    /// Without a name it is no longer found, but may still be in use.
    /// Reads the cameras ahead of time: see `preload`.
    reader: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),

    const Known = struct { name: []const u8, path: []const u8, is: ?Is };
    const Is = union(enum) { table: *const Tables, chart: *const std.json.Parsed(Chart), process: *const std.json.Parsed(Process), dcp: *dcp.Profile };

    /// One for each `Settings.Gamma`, of the same grid.
    const Tables = std.EnumArray(Settings.Gamma, Table);

    const max_size = 128 << 20;

    pub fn deinit(l: *Library) void {
        l.stopReading();
        for (l.known.items) |k| {
            if (k.is) |is| l.free(is);
            l.gpa.free(k.name);
            l.gpa.free(k.path);
        }
        l.known.deinit(l.gpa);
        for (l.cameras.items) |k| {
            if (k.camera) |camera| l.gpa.free(camera);
            l.gpa.free(k.name);
            l.gpa.free(k.path);
        }
        l.cameras.deinit(l.gpa);
        l.gpa.free(l.folder);
        l.gpa.free(l.extra);
        l.forgetIndex();
    }

    /// Look in these besides the app's folder, one per line. What pictures use by now
    /// stays as it is, unless another folder comes first for a file of that name.
    pub fn setExtra(l: *Library, text: []const u8) !void {
        const copy = try l.gpa.dupe(u8, text);
        {
            l.mutex.lockUncancelable(l.io);
            defer l.mutex.unlock(l.io);
            l.gpa.free(l.extra);
            l.extra = copy;
            l.forgetIndex();
            for (l.known.items) |*k| if (k.is != null) l.retire(k);
            for (l.cameras.items) |*k| l.retire(k);
        }
        l.forgetMissing();
    }
    fn retire(l: *Library, k: anytype) void {
        if (k.name.len == 0) return;
        const now = l.locate(k.name) catch null;
        defer if (now) |path| l.gpa.free(path);
        if (now) |path| if (std.mem.eql(u8, path, k.path)) return;
        l.gpa.free(k.name);
        k.name = &.{};
    }

    /// All folders, the app's first.
    const Folders = struct {
        own: ?[]const u8,
        extra: std.mem.TokenIterator(u8, .scalar),

        fn next(f: *Folders) ?[]const u8 {
            defer f.own = null;
            return f.own orelse f.extra.next();
        }
    };
    fn folders(l: *const Library) Folders {
        return .{ .own = l.folder, .extra = std.mem.tokenizeScalar(u8, l.extra, '\n') };
    }

    const Index = struct {
        arena: std.heap.ArenaAllocator,
        paths: std.StringArrayHashMapUnmanaged([]const u8) = .empty,

        /// Of a name that is there more than once, what an earlier folder has counts,
        /// and then what is the least deep inside it.
        fn read(l: *const Library) !Index {
            var x: Index = .{ .arena = .init(l.gpa) };
            errdefer x.arena.deinit();
            const arena = x.arena.allocator();
            var all = l.folders();
            while (all.next()) |folder| {
                var dir = std.Io.Dir.cwd().openDir(l.io, folder, .{ .iterate = true }) catch continue;
                defer dir.close(l.io);
                var walker = try dir.walk(l.gpa);
                defer walker.deinit();
                var inside: std.ArrayList([]const u8) = .empty;
                while (walker.next(l.io) catch null) |entry| {
                    const name = entry.basename;
                    if (entry.kind == .directory or name[0] == '.' or !camera_profile.isProfile(name) or Text(160).from(name) == null) continue;
                    try inside.append(arena, try arena.dupe(u8, entry.path));
                }
                std.mem.sort([]const u8, inside.items, {}, struct {
                    fn before(_: void, a: []const u8, b: []const u8) bool {
                        const deep = [2]usize{ std.mem.countScalar(u8, a, '/'), std.mem.countScalar(u8, b, '/') };
                        return if (deep[0] != deep[1]) deep[0] < deep[1] else std.mem.lessThan(u8, a, b);
                    }
                }.before);
                for (inside.items) |path| {
                    const slot = try x.paths.getOrPut(arena, std.fs.path.basename(path));
                    if (!slot.found_existing) slot.value_ptr.* = try std.fs.path.join(arena, &.{ folder, path });
                }
            }
            return x;
        }
    };
    fn forgetIndex(l: *Library) void {
        if (l.index) |*x| x.arena.deinit();
        l.index = null;
    }

    /// The path of the first file of this name. Only while `mutex` is held.
    fn locate(l: *Library, name: []const u8) ![]const u8 {
        if (l.index == null) l.index = try .read(l);
        if (l.index.?.paths.get(name)) |path| if (std.Io.Dir.cwd().access(l.io, path, .{})) return l.gpa.dupe(u8, path) else |_| {};
        // Put there since, or written with other capitals.
        var it = l.folders();
        while (it.next()) |folder| {
            const path = try std.fs.path.join(l.gpa, &.{ folder, name });
            if (std.Io.Dir.cwd().access(l.io, path, .{})) return path else |_| l.gpa.free(path);
        }
        return error.FileNotFound;
    }

    fn free(l: *Library, is: Is) void {
        switch (is) {
            .table => |t| {
                l.gpa.free(t.values[0].grid);
                l.gpa.destroy(t);
            },
            .chart => |chart| {
                chart.deinit();
                l.gpa.destroy(chart);
            },
            .process => |p| {
                p.deinit();
                l.gpa.destroy(p);
            },
            .dcp => |p| {
                p.deinit();
                l.gpa.destroy(p);
            },
        }
    }

    pub fn find(l: *Library, name: []const u8, gamma: Settings.Gamma) ?*const Table {
        const is = l.open(name) orelse return null;
        return if (is == .table) is.table.getPtrConst(if (camera_profile.isCube(name)) gamma else .g2_4) else null;
    }

    pub fn open(l: *Library, name: []const u8) ?Is {
        if (l.folder.len == 0 or name.len == 0) return null;
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        for (l.known.items) |k| if (std.mem.eql(u8, k.name, name)) return k.is;
        const key = l.gpa.dupe(u8, name) catch return null;
        // Out of a file somebody else may have made.
        const sound = std.mem.findAny(u8, name, "/\\") == null and camera_profile.isProfile(name);
        const path: []const u8 = if (sound) l.locate(name) catch &.{} else &.{};
        const is = if (path.len > 0) l.load(name, path) catch null else null;
        l.known.append(l.gpa, .{ .name = key, .path = path, .is = is }) catch {
            l.gpa.free(key);
            l.gpa.free(path);
            if (is) |x| l.free(x);
            return null;
        };
        return is;
    }

    fn load(l: *Library, name: []const u8, path: []const u8) !Is {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(l.io, path, l.gpa, .limited(max_size));
        defer l.gpa.free(bytes);
        if (camera_profile.isChart(name)) {
            const chart = try l.gpa.create(std.json.Parsed(Chart));
            errdefer l.gpa.destroy(chart);
            const arena = try l.gpa.create(std.heap.ArenaAllocator);
            arena.* = .init(l.gpa);
            chart.arena = arena;
            errdefer chart.deinit();
            chart.value = try chart_file.readChart(arena.allocator(), bytes);
            return .{ .chart = chart };
        }
        if (camera_profile.isProcess(name)) {
            const p = try l.gpa.create(std.json.Parsed(Process));
            errdefer l.gpa.destroy(p);
            const arena = try l.gpa.create(std.heap.ArenaAllocator);
            arena.* = .init(l.gpa);
            p.arena = arena;
            errdefer p.deinit();
            p.value = try process_file.readProcess(arena.allocator(), bytes);
            return .{ .process = p };
        }
        if (camera_profile.isDcp(name)) {
            const p = try l.gpa.create(dcp.Profile);
            errdefer l.gpa.destroy(p);
            p.* = try dcp.read(l.gpa, bytes);
            return .{ .dcp = p };
        }
        const t = try l.gpa.create(Tables);
        errdefer l.gpa.destroy(t);
        const table = try camera_profile.read(l.gpa, name, bytes);
        t.* = .initFill(table);
        if (camera_profile.isCube(name)) {
            // The curve of Rec.2020 is that of Rec.709, with more digits.
            const other: Table = .init(table.grid, table.n, .srgb, .rec2020);
            const to = t.getPtr(.rec709);
            to.encode = other.encode;
            to.decode = other.decode;
        }
        return .{ .table = t };
    }

    /// Those that couldn't be read are tried again.
    fn forgetMissing(l: *Library) void {
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        var i: usize = 0;
        while (i < l.known.items.len) if (l.known.items[i].is == null) {
            const k = l.known.swapRemove(i);
            l.gpa.free(k.name);
            l.gpa.free(k.path);
        } else {
            i += 1;
        };
    }

    /// The camera that a file is for, if it says so. Only its name is read, as there
    /// may be many files. It stays for as long as the library.
    pub fn cameraOf(l: *Library, name: []const u8) ?[]const u8 {
        if (l.folder.len == 0 or name.len == 0 or std.mem.findAny(u8, name, "/\\") != null or camera_profile.isCube(name) or camera_profile.isChart(name) or camera_profile.isProcess(name) or !camera_profile.isProfile(name)) return null;
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        for (l.cameras.items) |k| if (std.mem.eql(u8, k.name, name)) return k.camera;
        return l.findCamera(name) catch null;
    }
    fn findCamera(l: *Library, name: []const u8) !?[]const u8 {
        const path = try l.locate(name);
        errdefer l.gpa.free(path);
        // The start of a `.dcp` usually has it, and there can be thousands of them.
        var start: [16 << 10]u8 = undefined;
        var whole: []const u8 = &.{};
        defer l.gpa.free(whole);
        const found = blk: {
            if (camera_profile.isDcp(name)) if (dcp.modelIn(try std.Io.Dir.cwd().readFile(l.io, path, &start))) |model| break :blk model else |_| {};
            whole = try std.Io.Dir.cwd().readFileAlloc(l.io, path, l.gpa, .limited(max_size));
            break :blk if (camera_profile.isDcp(name)) try dcp.modelIn(whole) else xmp.property(whole, "crs:CameraModelRestriction");
        };
        try l.cameras.ensureUnusedCapacity(l.gpa, 1);
        const key = try l.gpa.dupe(u8, name);
        errdefer l.gpa.free(key);
        const camera = if (found) |x| (if (x.len > 0) try l.gpa.dupe(u8, x) else null) else null;
        l.cameras.appendAssumeCapacity(.{ .name = key, .path = path, .camera = camera });
        return camera;
    }

    /// Find out in the background which cameras the files are for, so that the first
    /// menu doesn't have to. Again after the folders have changed. The library has to
    /// stay where it is.
    pub fn preload(l: *Library) void {
        l.stopReading();
        l.reader = std.Thread.spawn(.{}, readCameras, .{l}) catch null;
    }
    fn stopReading(l: *Library) void {
        const thread = l.reader orelse return;
        l.stop.store(true, .release);
        thread.join();
        l.stop.store(false, .release);
        l.reader = null;
    }
    fn readCameras(l: *Library) void {
        var arena: std.heap.ArenaAllocator = .init(l.gpa);
        defer arena.deinit();
        // The lock is only held for one file at a time, so nobody waits for long.
        for (l.list(arena.allocator()) catch return) |name| {
            if (l.stop.load(.acquire)) return;
            _ = l.cameraOf(name);
        }
    }

    /// Whether a file is of use for pictures of this camera: made for it, or for any.
    pub fn suitsCamera(l: *Library, name: []const u8, info: *const c.FcRawInfo) bool {
        if (camera_profile.isChart(name)) {
            const is = l.open(name) orelse return true;
            return is != .chart or is.chart.value.suits(info);
        }
        if (camera_profile.isProcess(name)) {
            const is = l.open(name) orelse return true;
            if (is != .process) return true;
            const p = &is.process.value;
            return if (p.colors == .file) l.suitsCamera(p.file, info) else p.colors.isIn(info);
        }
        return camera_colors.isCalled(info, l.cameraOf(name) orelse return true);
    }

    /// The names of all files, sorted, also of those in folders inside.
    pub fn list(l: *Library, arena: std.mem.Allocator) ![]const []const u8 {
        l.forgetMissing();
        var out: std.ArrayList([]const u8) = .empty;
        if (l.folder.len == 0) return out.items;
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        l.forgetIndex();
        l.index = try .read(l);
        for (l.index.?.paths.keys()) |name| try out.append(arena, try arena.dupe(u8, name));
        std.mem.sort([]const u8, out.items, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return natural.less(a, b);
            }
        }.before);
        return out.items;
    }

    /// Copy a file into the folder, if it is of any use. Returns what it is called
    /// there. The same file again stays the one it is.
    pub fn import(l: *Library, arena: std.mem.Allocator, path: []const u8) ![]const u8 {
        if (l.folder.len == 0) return error.NoFolder;
        if (!camera_profile.isProfile(path)) return error.NoTable;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(l.io, path, arena, .limited(max_size));
        if (camera_profile.isChart(path)) {
            _ = try chart_file.readChart(arena, bytes);
        } else if (camera_profile.isProcess(path)) {
            _ = try process_file.readProcess(arena, bytes);
        } else if (camera_profile.isDcp(path)) {
            var p = try dcp.read(l.gpa, bytes);
            p.deinit();
        } else {
            const table = try camera_profile.read(l.gpa, path, bytes);
            l.gpa.free(table.grid);
        }
        var buf: [120]u8 = undefined;
        var stem: []const u8 = std.fs.path.stem(path);
        if (std.ascii.endsWithIgnoreCase(path, ".xmp")) if (xmp.nameIn(&buf, bytes)) |own| {
            for (buf[0..own.len]) |*ch| if (ch.* == '/' or ch.* == ':' or ch.* == '\\' or ch.* < ' ') {
                ch.* = '-';
            };
            if (own[0] != '.') stem = own;
        };
        if (stem.len > 120) stem = path[0..0];
        if (stem.len == 0) stem = "Profile";
        return l.keep(arena, stem, if (camera_profile.isCube(path)) ".cube" else if (camera_profile.isChart(path)) Chart.extension else if (camera_profile.isProcess(path)) Process.extension else if (camera_profile.isDcp(path)) ".dcp" else ".xmp", bytes);
    }

    /// Save what was found with a chart. Returns what it is called in the folder.
    pub fn keepChart(l: *Library, arena: std.mem.Allocator, stem: []const u8, chart: *const Chart) ![]const u8 {
        if (l.folder.len == 0) return error.NoFolder;
        if (!chart.isSound()) return error.Damaged;
        return l.keep(arena, stem[0..@min(stem.len, 120)], Chart.extension, try std.json.Stringify.valueAlloc(arena, chart.*, .{ .whitespace = .indent_2 }));
    }

    /// Save one that the user has made. Returns what it is called in the folder, which has
    /// a number if there is another of that name.
    pub fn keepProcess(l: *Library, arena: std.mem.Allocator, name: []const u8, process: *const Process) ![]const u8 {
        if (l.folder.len == 0) return error.NoFolder;
        if (!process.isSound()) return error.Damaged;
        const stem = try arena.dupe(u8, name[0..@min(name.len, 120)]);
        for (stem, 0..) |*ch, i| if (ch.* == '/' or ch.* == ':' or ch.* == '\\' or ch.* < ' ' or i == 0 and ch.* == '.') {
            ch.* = '-';
        };
        return l.keep(arena, if (stem.len == 0) "Process" else stem, Process.extension, try std.json.Stringify.valueAlloc(arena, process.*, .{ .whitespace = .indent_2 }));
    }

    fn keep(l: *Library, arena: std.mem.Allocator, stem: []const u8, extension: []const u8, bytes: []const u8) ![]const u8 {
        try std.Io.Dir.cwd().createDirPath(l.io, l.folder);
        defer l.forgetMissing();
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        l.forgetIndex();
        for (1..1000) |i| {
            const name = if (i == 1) try std.mem.concat(arena, u8, &.{ stem, extension }) else try std.fmt.allocPrint(arena, "{s} {d}{s}", .{ stem, i, extension });
            // Pictures only know the name, so one in another folder counts as well.
            const found = l.locate(name) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory else null;
            defer if (found) |path| l.gpa.free(path);
            const to = found orelse try std.fs.path.join(arena, &.{ l.folder, name });
            const there = std.Io.Dir.cwd().readFileAlloc(l.io, to, arena, .limited(max_size)) catch |err| switch (err) {
                error.FileNotFound => {
                    try files.writeAtomic(l.io, to, bytes);
                    l.forgetIndex();
                    return name;
                },
                else => continue,
            };
            if (std.mem.eql(u8, there, bytes)) return name;
        }
        return error.NoFolder;
    }
};

var shared: ?Library = null;

/// Before anything needs it, or in scripts while nothing does.
pub fn setFolder(gpa: std.mem.Allocator, io: std.Io, folder: []const u8) void {
    close();
    shared = .{ .gpa = gpa, .io = io, .folder = gpa.dupe(u8, folder) catch return };
}
pub fn close() void {
    if (shared) |*l| l.deinit();
    shared = null;
}
pub fn library() ?*Library {
    return if (shared) |*l| l else null;
}

// ---------------------------------------------------------------- tests

test "files are kept once, under a name of their own" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [1024]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    const text = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
    const a = try std.fs.path.join(arena, &.{ root, "Look.cube" });
    try files.writeAtomic(testing.io, a, text);
    var l: Library = .{ .gpa = testing.allocator, .io = testing.io, .folder = try std.fs.path.join(testing.allocator, &.{ root, "Processes" }) };
    defer l.deinit();
    try testing.expect(l.find("Look.cube", .g2_4) == null);
    try testing.expectEqualStrings("Look.cube", try l.import(arena, a));
    try testing.expectEqualStrings("Look.cube", try l.import(arena, a));
    try testing.expect(l.find("Look.cube", .g2_4) != null);
    const two = [_]*const Table{ l.find("Look.cube", .g2_4).?, l.find("Look.cube", .rec709).? };
    try testing.expect(two[0] != two[1] and two[0].grid.ptr == two[1].grid.ptr);
    // Halfway in light is 0.749 by 2.4 and 0.705 by Rec.709.
    try testing.expectApproxEqAbs(0.7492, two[0].encode[@round(Table.steps * 0.70710678)], 1e-3);
    try testing.expectApproxEqAbs(0.7055, two[1].encode[@round(Table.steps * 0.70710678)], 1e-3);
    try files.writeAtomic(testing.io, a, text ++ "# other\n");
    try testing.expectEqualStrings("Look 2.cube", try l.import(arena, a));
    try testing.expectEqual(2, (try l.list(arena)).len);
    try testing.expect(l.find("../Look.cube", .g2_4) == null);
    try files.writeAtomic(testing.io, a, "nothing");
    try testing.expectError(error.NoTable, l.import(arena, a));
}

test "files in extra folders are found by name, and the first folder wins" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [1024]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    const text = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
    const own = try std.fs.path.join(arena, &.{ root, "Processes" });
    const a = try std.fs.path.join(arena, &.{ root, "a" });
    const b = try std.fs.path.join(arena, &.{ root, "b" });
    for ([_][]const u8{ own, a, b }) |folder| try std.Io.Dir.cwd().createDirPath(testing.io, folder);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ a, "Look.cube" }), text);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ b, "Look.cube" }), text ++ "# other\n");
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ b, "More.cube" }), text);

    var l: Library = .{ .gpa = testing.allocator, .io = testing.io, .folder = try testing.allocator.dupe(u8, own) };
    defer l.deinit();
    try testing.expect(l.find("Look.cube", .g2_4) == null);
    try l.setExtra(a);
    const first = l.find("Look.cube", .g2_4).?;
    // One more after it changes nothing for what is in use.
    try l.setExtra(try std.mem.join(arena, "\n", &.{ a, b }));
    try testing.expectEqual(first, l.find("Look.cube", .g2_4).?);
    try testing.expectEqual(2, (try l.list(arena)).len);
    // Before it, the other file counts. The old one may still be in use.
    try l.setExtra(try std.mem.join(arena, "\n", &.{ b, a }));
    try testing.expect(l.find("Look.cube", .g2_4).? != first);
    try testing.expectEqual(2, first.n);
    // Importing doesn't take the place of a file that pictures may use.
    const c_ = try std.fs.path.join(arena, &.{ root, "Look.cube" });
    try files.writeAtomic(testing.io, c_, text ++ "# third\n");
    try testing.expectEqualStrings("Look 2.cube", try l.import(arena, c_));
    // Folders inside count too, but what lies further out comes first.
    const deep = try std.fs.path.join(arena, &.{ own, "Studio", "2026" });
    try std.Io.Dir.cwd().createDirPath(testing.io, deep);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ deep, "Deep.cube" }), text);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ deep, "Look 2.cube" }), "nothing");
    try testing.expectEqual(4, (try l.list(arena)).len);
    try testing.expect(l.find("Deep.cube", .g2_4) != null and l.find("Look 2.cube", .g2_4) != null);
    try testing.expectEqualStrings("Deep.cube", try l.import(arena, try std.fs.path.join(arena, &.{ deep, "Deep.cube" })));
    try l.setExtra("");
    try testing.expect(l.find("Look.cube", .g2_4) == null and l.find("Look 2.cube", .g2_4) != null);
}

test "a profile that is dropped into the folder is there without importing it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [1024]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    setFolder(testing.allocator, testing.io, root);
    defer close();
    var info = std.mem.zeroes(c.FcRawInfo);
    @memcpy(info.make[0..5], "MAKER");
    @memcpy(info.model[0..3], "One");
    const other = std.mem.zeroes(c.FcRawInfo);
    var s: Settings = .{ .kind = .file, .file = Text(160).from("Maker One Standard.DCP").? };
    try testing.expect(camera_profile.isMissing(&s) and camera_profile.lookFor(&s, &info, .{ 2, 1.5 }) == null);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ root, "Maker One Standard.DCP" }), try dcp.sample(arena));
    // Reading ahead finds its camera, and can be started again at any time.
    library().?.preload();
    library().?.preload();
    library().?.reader.?.join();
    library().?.reader = null;
    try testing.expectEqual(1, library().?.cameras.items.len);
    // Opening the menu looks again.
    try testing.expectEqualStrings("Maker One Standard.DCP", (try library().?.list(arena))[0]);
    try testing.expect(!camera_profile.isMissing(&s) and camera_profile.tableFor(&s) == null);
    const plain = camera_profile.lookFor(&s, &info, .{ 2, 1.5 }).?;
    s.tone_curve = true;
    const toned = camera_profile.lookFor(&s, &info, .{ 2, 1.5 }).?;
    try testing.expectEqual(plain.address(), toned.address());
    try testing.expect(plain.numbers()[1] == 0 and toned.numbers()[1] == 1 and plain.numbers()[0] == toned.numbers()[0]);
    // Its matrix, for whatever light, leaves greys grey.
    for ([_][2]f32{ .{ 2, 1.5 }, .{ 1.3, 2.4 } }) |gains| for (camera_profile.matrixFor(&info, gains, &s)) |row| try testing.expectApproxEqAbs(1, row[0] + row[1] + row[2], 1e-3);
    // With another camera it does nothing.
    try testing.expect(camera_profile.suits(&s, &info) and !camera_profile.suits(&s, &other) and camera_profile.lookFor(&s, &other, .{ 2, 1.5 }) == null);
    try testing.expectEqual(camera_profile.matrixFor(&other, .{ 2, 1.5 }, &.{}), camera_profile.matrixFor(&other, .{ 2, 1.5 }, &s));
    // Looks may be for one as well, or for any.
    for ([_][]const u8{ "", "Maker One", "Maker Two" }, [_]bool{ true, true, false }) |camera, fits| {
        const name = try std.fmt.allocPrint(arena, "For {s}.xmp", .{camera});
        try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ root, name }), try std.fmt.allocPrint(arena, "<a crs:CameraModelRestriction=\"{s}\"/>", .{camera}));
        try testing.expectEqual(fits, library().?.suitsCamera(name, &info));
    }
}
