//! Finding pictures in many folders at once, by what is noted about them. Only
//! those that have been edited or rated are known. The sidecars have the truth;
//! the index of them is only a cache, and can be made again at any time.
const std = @import("std");
const c = @import("c");
const files = @import("../../core/files.zig");
const natural = @import("../../core/natural.zig");
const sidecar = @import("../../document/sidecar.zig");
const listing = @import("listing.zig");
const Metadata = @import("../../resources/metadata/metadata.zig").Metadata;

const Entry = struct {
    /// Of the RAW.
    path: []const u8,
    /// Of the sidecar when it was read. 0 if it hasn't been yet.
    modified: i64 = 0,
    size: u64 = 0,
    /// Edited, rated or rejected, or its sidecar can't be read.
    worked: bool = true,
    /// What it is found by: `fold`ed, one line each.
    words: []const u8 = "",
};

/// Saved as JSON. Another version is made anew.
const Saved = struct { version: u32 = format, entries: []const Entry };
const format = 1;

pub const Index = struct {
    arena: std.heap.ArenaAllocator,
    /// In the order of their paths.
    entries: []const Entry = &.{},
    /// Some sidecars are only in the cloud and have not been read.
    pending: bool = false,

    fn create(gpa: std.mem.Allocator) !*Index {
        const x = try gpa.create(Index);
        x.* = .{ .arena = .init(gpa) };
        return x;
    }

    pub fn destroy(x: *Index) void {
        const gpa = x.arena.child_allocator;
        x.arena.deinit();
        gpa.destroy(x);
    }

    /// Look through `roots` and the folders inside. Sidecars that `old` knows
    /// are not read again. `download`: also read those only in the cloud.
    /// `stop`: give up.
    pub fn build(gpa: std.mem.Allocator, io: std.Io, roots: []const []const u8, old: ?*const Index, download: bool, stop: *const std.atomic.Value(bool)) !*Index {
        const x = try create(gpa);
        errdefer x.destroy();
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        var walk: Walk = .{ .x = x, .io = io, .scratch = scratch.allocator(), .download = download, .stop = stop };
        if (old) |o| for (o.entries) |*e| try walk.known.put(walk.scratch, e.path, e);
        for (roots) |root| {
            if (try walk.folder(root, std.fs.path.dirname(root) orelse "")) continue;
            // Perhaps on a disk that isn't there now.
            if (old) |o| for (o.entries) |e| if (within(e.path, root)) try walk.add(e);
        }
        std.mem.sort(Entry, walk.entries.items, {}, before);
        x.entries = walk.entries.items;
        return x;
    }

    fn before(_: void, a: Entry, b: Entry) bool {
        return natural.less(a.path, b.path);
    }

    /// The paths of the pictures that have every word of `text`.
    pub fn search(x: *const Index, arena: std.mem.Allocator, text: []const u8) ![]const []const u8 {
        var words: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
        while (it.next()) |w| {
            const folded = try fold(arena, w);
            if (folded.len > 0) try words.append(arena, folded);
        }
        var out: std.ArrayList([]const u8) = .empty;
        if (words.items.len == 0) return out.items;
        outer: for (x.entries) |e| {
            if (!e.worked) continue;
            for (words.items) |w| if (std.mem.find(u8, e.words, w) == null) continue :outer;
            try out.append(arena, try arena.dupe(u8, e.path));
        }
        return out.items;
    }

    /// How many pictures can be found.
    pub fn count(x: *const Index) usize {
        var n: usize = 0;
        for (x.entries) |e| n += @intFromBool(e.worked);
        return n;
    }

    pub fn save(x: *const Index, gpa: std.mem.Allocator, io: std.Io, path: []const u8) !void {
        const bytes = try std.json.Stringify.valueAlloc(gpa, Saved{ .entries = x.entries }, .{});
        defer gpa.free(bytes);
        try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(path) orelse ".");
        try files.writeAtomic(io, path, bytes);
    }

    pub fn load(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !*Index {
        const x = try create(gpa);
        errdefer x.destroy();
        const arena = x.arena.allocator();
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(256 << 20));
        const saved = try std.json.parseFromSliceLeaky(Saved, arena, bytes, .{ .ignore_unknown_fields = true });
        if (saved.version != format) return error.OtherVersion;
        x.entries = saved.entries;
        return x;
    }
};

fn within(path: []const u8, root: []const u8) bool {
    return std.mem.startsWith(u8, path, root) and (std.mem.endsWith(u8, root, "/") or (path.len > root.len and path[root.len] == '/'));
}

const Walk = struct {
    x: *Index,
    io: std.Io,
    scratch: std.mem.Allocator,
    download: bool,
    stop: *const std.atomic.Value(bool),
    known: std.StringHashMapUnmanaged(*const Entry) = .empty,
    /// Folders to look through may be inside one another.
    seen: std.StringHashMapUnmanaged(void) = .empty,
    entries: std.ArrayList(Entry) = .empty,

    fn add(w: *Walk, e: Entry) !void {
        const arena = w.x.arena.allocator();
        if ((try w.seen.getOrPut(w.scratch, try w.scratch.dupe(u8, e.path))).found_existing) return;
        var copy = e;
        copy.path = try arena.dupe(u8, e.path);
        copy.words = try arena.dupe(u8, e.words);
        try w.entries.append(arena, copy);
    }

    /// `above`: the part of the path that isn't searched. False if the folder
    /// can't be read.
    fn folder(w: *Walk, path: []const u8, above: []const u8) (std.mem.Allocator.Error || error{Stopped})!bool {
        if (w.stop.load(.acquire)) return error.Stopped;
        var raws: std.StringHashMapUnmanaged(void) = .empty;
        var sidecars: std.ArrayList([]const u8) = .empty;
        var inside: std.ArrayList([]const u8) = .empty;
        {
            var dir = std.Io.Dir.cwd().openDir(w.io, path, .{ .iterate = true }) catch return false;
            defer dir.close(w.io);
            var it = dir.iterate();
            while (it.next(w.io) catch null) |entry| {
                if (entry.name[0] == '.') continue;
                if (entry.kind == .directory) {
                    // Apple's own library of pictures.
                    if (std.mem.endsWith(u8, entry.name, ".photoslibrary")) continue;
                    try inside.append(w.scratch, try w.scratch.dupe(u8, entry.name));
                } else if (std.mem.endsWith(u8, entry.name, sidecar.extension)) {
                    try sidecars.append(w.scratch, try w.scratch.dupe(u8, entry.name[0 .. entry.name.len - sidecar.extension.len]));
                } else if (listing.isRaw(entry.name)) try raws.put(w.scratch, try w.scratch.dupe(u8, entry.name), {});
            }
        }
        const base = if (path.len == 1) "" else path;
        for (sidecars.items) |name| if (raws.contains(name)) try w.picture(try std.fmt.allocPrint(w.scratch, "{s}/{s}", .{ base, name }), above);
        for (inside.items) |name| _ = try w.folder(try std.fmt.allocPrint(w.scratch, "{s}/{s}", .{ base, name }), above);
        return true;
    }

    fn picture(w: *Walk, path: []const u8, above: []const u8) !void {
        if (w.stop.load(.acquire)) return error.Stopped;
        const file = try std.fmt.allocPrintSentinel(w.scratch, "{s}{s}", .{ path, sidecar.extension }, 0);
        var e: Entry = .{ .path = path };
        var offline = false;
        if (!c.fc_file_info(file.ptr, &e.modified, &e.size, &offline)) return;
        if (w.known.get(path)) |k| if (k.modified == e.modified and k.size == e.size) return w.add(k.*);

        var arena_state: std.heap.ArenaAllocator = .init(w.x.arena.child_allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var info: Metadata = .{};
        if (!offline or w.download) {
            if (sidecar.peek(arena, w.io, path)) |saved| {
                if (saved.edit()) |edit| info = edit.info;
                e.worked = saved.versions.len > 0 or saved.rating > 0 or saved.rejected;
                offline = false;
            }
        }
        if (offline) {
            // To be found by its name meanwhile.
            e.modified = 0;
            w.x.pending = true;
        }
        e.words = try wordsOf(arena, path, above, &info);
        try w.add(e);
    }
};

/// The names of the file and its folders, and the metadata.
fn wordsOf(arena: std.mem.Allocator, path: []const u8, above: []const u8, info: *const Metadata) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var names = std.mem.tokenizeScalar(u8, path[above.len..], '/');
    while (names.next()) |name| try line(arena, &out, try listing.label(arena, try arena.dupeSentinel(u8, name, 0)));
    inline for (.{ .camera_make, .camera, .lens_make, .lens, .focal, .film, .iso, .frame, .date, .developer, .development, .title, .caption, .creator }) |field| {
        var buf: [64]u8 = undefined;
        try line(arena, &out, info.get(field, &buf));
    }
    return out.items;
}

fn line(arena: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    const folded = try fold(arena, text);
    if (folded.len == 0) return;
    try out.appendSlice(arena, folded);
    try out.append(arena, '\n');
}

/// Only letters and digits, in lower case, so that "apx100" finds "APX 100".
fn fold(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = (std.unicode.Utf8View.init(text) catch return "").iterator();
    while (it.nextCodepoint()) |ch| switch (ch) {
        0...0x7f => if (std.ascii.isAlphanumeric(@intCast(ch))) try out.append(arena, std.ascii.toLower(@intCast(ch))),
        // Signs, spaces and dashes.
        0x80...0xbf, 0xd7, 0xf7, 0x2000...0x206f, 0x2212 => {},
        else => {
            var buf: [4]u8 = undefined;
            const small = if (ch >= 0xc0 and ch <= 0xde) ch + 0x20 else ch;
            const n = std.unicode.utf8Encode(small, &buf) catch continue;
            try out.appendSlice(arena, buf[0..n]);
        },
    };
    return out.items;
}

/// The folders to search, and what is known of them. All on the main thread
/// but for reading them.
pub const Library = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// Absolute, without a slash at the end.
    roots: std.ArrayList([]u8) = .empty,
    /// Where the index is kept, or "" to not keep it.
    file: []u8 = &.{},
    index: ?*Index = null,
    worker: ?*Worker = null,
    /// Look through the folders once more when it is done.
    again: bool = false,
    /// The app is about to end.
    stop: std.atomic.Value(bool) = .init(false),

    const Worker = struct {
        thread: std.Thread,
        library: *const Library,
        roots: []const []const u8,
        old: ?*const Index,
        download: bool,
        result: ?*Index = null,
        done: std.atomic.Value(bool) = .init(false),

        fn run(w: *Worker) void {
            const l = w.library;
            w.result = Index.build(l.gpa, l.io, w.roots, w.old, w.download, &l.stop) catch null;
            if (w.result) |x| if (l.file.len > 0) x.save(l.gpa, l.io, l.file) catch {}; // only a cache
            w.done.store(true, .release);
            c.fc_wake();
        }
    };

    pub fn deinit(l: *Library) void {
        l.stop.store(true, .release);
        if (l.worker) |w| {
            w.thread.join();
            if (w.result) |x| x.destroy();
            l.end(w);
        }
        if (l.index) |x| x.destroy();
        for (l.roots.items) |r| l.gpa.free(r);
        l.roots.deinit(l.gpa);
        l.gpa.free(l.file);
    }

    /// Before anything is read. `folder` is for files that can be made again.
    pub fn keepIn(l: *Library, folder: []const u8) void {
        if (folder.len == 0 or l.worker != null) return;
        const file = std.fmt.allocPrint(l.gpa, "{s}/library.json", .{folder}) catch return;
        l.gpa.free(l.file);
        l.file = file;
        if (l.index == null) l.index = Index.load(l.gpa, l.io, file) catch null;
    }

    /// As in the setting: a path on each line.
    pub fn setRoots(l: *Library, text: []const u8) void {
        for (l.roots.items) |r| l.gpa.free(r);
        l.roots.clearRetainingCapacity();
        var it = std.mem.tokenizeScalar(u8, text, '\n');
        while (it.next()) |path| _ = l.addRoot(path);
    }

    pub fn rootsText(l: *const Library, arena: std.mem.Allocator) ![:0]const u8 {
        return std.mem.joinZ(arena, "\n", l.roots.items);
    }

    /// False if it is there already, by itself or inside another.
    pub fn addRoot(l: *Library, path: []const u8) bool {
        const trimmed = std.mem.trimEnd(u8, path, "/");
        const root = if (trimmed.len == 0) "/" else trimmed;
        for (l.roots.items) |r| if (std.mem.eql(u8, r, root) or within(root, r)) return false;
        const copy = l.gpa.dupe(u8, root) catch return false;
        l.roots.append(l.gpa, copy) catch {
            l.gpa.free(copy);
            return false;
        };
        return true;
    }

    pub fn removeRoot(l: *Library, path: []const u8) void {
        for (l.roots.items, 0..) |r, i| if (std.mem.eql(u8, r, path)) {
            l.gpa.free(l.roots.orderedRemove(i));
            return;
        };
    }

    /// Look through the folders for what has changed.
    pub fn refresh(l: *Library) void {
        if (l.worker != null) l.again = true else l.start(false);
    }

    fn start(l: *Library, download: bool) void {
        const w = l.gpa.create(Worker) catch return;
        w.* = .{ .thread = undefined, .library = l, .roots = &.{}, .old = l.index, .download = download };
        w.roots = l.copyRoots() catch return l.gpa.destroy(w);
        w.thread = std.Thread.spawn(.{}, Worker.run, .{w}) catch return l.end(w);
        l.worker = w;
    }

    fn copyRoots(l: *const Library) ![]const []const u8 {
        const out = try l.gpa.alloc([]const u8, l.roots.items.len);
        var n: usize = 0;
        errdefer {
            for (out[0..n]) |r| l.gpa.free(r);
            l.gpa.free(out);
        }
        for (l.roots.items) |r| {
            out[n] = try l.gpa.dupe(u8, r);
            n += 1;
        }
        return out;
    }

    fn end(l: *Library, w: *Worker) void {
        for (w.roots) |r| l.gpa.free(r);
        l.gpa.free(w.roots);
        l.gpa.destroy(w);
        l.worker = null;
    }

    pub fn busy(l: *const Library) bool {
        return l.worker != null;
    }

    /// Adopt finished work. Returns whether there was any.
    pub fn poll(l: *Library) bool {
        const w = l.worker orelse return false;
        if (!w.done.load(.acquire)) return false;
        w.thread.join();
        const new = w.result;
        const downloaded = w.download;
        l.end(w);
        if (new) |x| {
            if (l.index) |old| old.destroy();
            l.index = x;
        }
        if (l.again) {
            l.again = false;
            l.start(false);
        } else if (new) |x| if (x.pending and !downloaded) l.start(true);
        return new != null;
    }
};

// ---------------------------------------------------------------- tests

const Fixture = struct {
    tmp: std.testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    root: []const u8 = "",

    fn init(f: *Fixture) !void {
        f.* = .{ .tmp = std.testing.tmpDir(.{}), .arena = .init(std.testing.allocator) };
        f.root = try std.fmt.allocPrint(f.arena.allocator(), ".zig-cache/tmp/{s}/Films", .{f.tmp.sub_path});
    }
    fn deinit(f: *Fixture) void {
        f.arena.deinit();
        f.tmp.cleanup();
    }
    fn pathOf(f: *Fixture, name: []const u8) ![]const u8 {
        return std.fmt.allocPrint(f.arena.allocator(), "{s}/{s}", .{ f.root, name });
    }
    fn raw(f: *Fixture, name: []const u8) ![]const u8 {
        const path = try f.pathOf(name);
        try std.Io.Dir.cwd().createDirPath(std.testing.io, std.fs.path.dirname(path).?);
        try files.writeAtomic(std.testing.io, path, "x");
        return path;
    }
    fn edited(f: *Fixture, name: []const u8, info: Metadata) !void {
        const path = try f.raw(name);
        const version: sidecar.Version = .{ .edit = .{ .geometry = .init(800, 600, 0), .info = info } };
        try sidecar.save(std.testing.allocator, std.testing.io, path, .{ .versions = &.{version} });
    }
    fn build(f: *Fixture, old: ?*const Index) !*Index {
        return .build(std.testing.allocator, std.testing.io, &.{f.root}, old, true, &.init(false));
    }
    fn expect(f: *Fixture, x: *const Index, text: []const u8, want: []const []const u8) !void {
        const got = try x.search(f.arena.allocator(), text);
        errdefer std.debug.print("searched for: {s}\n", .{text});
        try std.testing.expectEqual(want.len, got.len);
        for (want, got) |name, path| try std.testing.expectEqualStrings(try f.pathOf(name), path);
    }
};

fn filled(comptime values: []const struct { @import("../../resources/metadata/metadata.zig").Field, []const u8 }) Metadata {
    var m: Metadata = .{};
    for (values) |v| std.debug.assert(m.set(v[0], v[1]));
    return m;
}

test "pictures are found by their metadata and folders, if worked on" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.edited("2007 APX100/A10.3FR", filled(&.{ .{ .film, "Agfa APX 100" }, .{ .developer, "ADOX Rodinal" } }));
    try f.edited("2007 APX100/A9.3FR", filled(&.{ .{ .film, "Agfa APX 100" }, .{ .date, "2007-08-12" } }));
    try f.edited("Jyväskylä/B1.3FR", filled(&.{ .{ .film, "Ilford HP5 Plus 400" }, .{ .camera, "Leica M6" }, .{ .title, "ÄITI" } }));
    try sidecar.setMark(std.testing.allocator, std.testing.io, try f.raw("rated/C1.3FR"), .{ .rating = 3 });
    _ = try f.raw("rated/untouched.3FR");
    // Without its picture.
    try files.writeAtomic(std.testing.io, try f.pathOf("rated/gone.3FR.fcm"), "{\"version\":1,\"rating\":3}");
    // Rated once, but no longer.
    try files.writeAtomic(std.testing.io, try std.fmt.allocPrint(f.arena.allocator(), "{s}.fcm", .{try f.raw("rated/C2.3FR")}), "{\"version\":1,\"rating\":0}");

    const x = try f.build(null);
    defer x.destroy();
    try std.testing.expectEqual(4, x.count());
    try f.expect(x, "apx100", &.{ "2007 APX100/A9.3FR", "2007 APX100/A10.3FR" });
    try f.expect(x, "rodinal APX", &.{"2007 APX100/A10.3FR"});
    try f.expect(x, "2007-08", &.{"2007 APX100/A9.3FR"});
    try f.expect(x, "hp5 leica m6", &.{"Jyväskylä/B1.3FR"});
    try f.expect(x, "jyväskylä äiti", &.{"Jyväskylä/B1.3FR"});
    try f.expect(x, "rated", &.{"rated/C1.3FR"});
    try f.expect(x, "hp5 rodinal", &.{});
    try f.expect(x, " - ", &.{});
    // Words don't run on from one thing to the next, nor above the folder.
    try f.expect(x, "rodinala", &.{});
    try f.expect(x, "zigcache", &.{});
}

test "only sidecars that changed are read again" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.edited("a/A1.3FR", filled(&.{.{ .film, "Kodak Tri-X 400" }}));
    try f.edited("a/A2.3FR", filled(&.{.{ .film, "Kodak Tri-X 400" }}));
    const first = try f.build(null);
    defer first.destroy();

    // Kept in a file, with a mark to tell what was read anew.
    const marked = try f.arena.allocator().dupe(Entry, first.entries);
    for (marked) |*e| e.words = "marked\n";
    const marked_index: Index = .{ .arena = .init(gpa), .entries = marked };
    const file = try f.pathOf("cache/library.json");
    try marked_index.save(gpa, io, file);
    const old: *Index = try .load(gpa, io, file);
    defer old.destroy();

    try f.edited("a/A2.3FR", filled(&.{.{ .film, "Ilford Delta 3200 Professional" }}));
    const second = try f.build(old);
    defer second.destroy();
    try f.expect(second, "marked", &.{"a/A1.3FR"});
    try f.expect(second, "delta", &.{"a/A2.3FR"});

    // Gone with its picture.
    try std.Io.Dir.cwd().deleteFile(io, try f.pathOf("a/A1.3FR"));
    const third = try f.build(second);
    defer third.destroy();
    try std.testing.expectEqual(1, third.count());

    // Kept while the folder can't be read.
    const cwd = std.Io.Dir.cwd();
    const away = try std.fmt.allocPrint(f.arena.allocator(), "{s}-away", .{f.root});
    try cwd.rename(f.root, cwd, away, io);
    const fourth = try f.build(third);
    defer fourth.destroy();
    try std.testing.expectEqual(1, fourth.count());

    try std.testing.expectError(error.FileNotFound, Index.load(gpa, io, file));
}

test "a library reads its folders on its own thread" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.edited("a/A1.3FR", filled(&.{.{ .film, "Kodak Tri-X 400" }}));
    var l: Library = .{ .gpa = gpa, .io = io };
    defer l.deinit();
    l.setRoots("/x/Films/\n/y\n");
    try std.testing.expect(!l.addRoot("/x/Films"));
    try std.testing.expect(!l.addRoot("/x/Films/2007"));
    try std.testing.expect(l.addRoot("/x/Films 2"));
    try std.testing.expectEqualStrings("/x/Films\n/y\n/x/Films 2", try l.rootsText(f.arena.allocator()));
    l.removeRoot("/y");
    try std.testing.expectEqual(2, l.roots.items.len);

    l.setRoots(f.root);
    l.refresh();
    // Asked for again while it is at work.
    l.refresh();
    while (l.busy()) if (!l.poll()) try io.sleep(.fromMilliseconds(1), .awake);
    try f.expect(l.index.?, "tri-x", &.{"a/A1.3FR"});
}
