//! *Import from Lightroom Classic* and *Import from Capture One*: reads a catalog in the background, asks which of its
//! pictures to go through, and hands them to the batch in src/document/edits/paste.zig.
const std = @import("std");
const c = @import("c");
const capture_one = @import("../resources/catalog/capture_one.zig");
const catalog = @import("../resources/catalog/catalog.zig");
const lightroom = @import("../resources/catalog/lightroom.zig");
const listing = @import("browser/listing.zig");
const Importing = @import("../document/edits/paste.zig").Importing;
const Paste = @import("../document/edits/paste.zig").Paste;
const App = @import("app.zig").App;

/// A catalog, while it is read and until the user has said what to do with it.
pub const Job = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    arena: std.heap.ArenaAllocator,
    program: catalog.Program,
    path: []const u8 = "",
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    result: catalog.Error!catalog.Catalog = error.Unreadable,

    fn start(gpa: std.mem.Allocator, io: std.Io, program: catalog.Program, path: []const u8) !*Job {
        const j = try gpa.create(Job);
        j.* = .{ .gpa = gpa, .io = io, .arena = .init(gpa), .program = program };
        errdefer j.destroy();
        j.path = try j.arena.allocator().dupe(u8, path);
        j.thread = try std.Thread.spawn(.{}, run, .{j});
        return j;
    }

    /// Waits for it if need be.
    pub fn destroy(j: *Job) void {
        if (j.thread) |t| t.join();
        j.arena.deinit();
        j.gpa.destroy(j);
    }

    fn run(j: *Job) void {
        const arena = j.arena.allocator();
        const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "";
        j.result = switch (j.program) {
            .lightroom => lightroom.read(arena, j.io, j.path, listing.isRaw, home),
            .capture_one => capture_one.read(arena, j.io, j.path, listing.isRaw, home),
        };
        j.done.store(true, .release);
        c.fc_wake();
    }
};

const Scope = enum { folder, all };

fn isBusy(a: *const App) bool {
    return a.pasting != null or a.batch != null or a.merging != null or a.exporting != null;
}

/// Once without a path to ask for one, then with the answer.
pub fn importCatalog(a: *App, program: catalog.Program, path: []const u8) void {
    if (isBusy(a)) return a.notify("Wait until the files have been read or written", .{});
    if (a.catalog) |j| {
        if (!j.done.load(.acquire)) return a.notify("Wait until the catalog has been read", .{});
        j.destroy();
        a.catalog = null;
    }
    if (path.len == 0) return switch (program) {
        .lightroom => c.fc_choose_catalog(c.FC_CMD_LIGHTROOM, "Choose a catalog of Lightroom Classic (.lrcat). Quit Lightroom first. The catalog isn’t changed.", "lrcat", "Lightroom"),
        .capture_one => c.fc_choose_catalog(c.FC_CMD_CAPTURE_ONE, "Choose a catalog or session of Capture One (.cocatalogdb or .cosessiondb). A catalog may be in a folder of its name. Quit Capture One first. Nothing in it is changed.", "cocatalogdb cosessiondb cocatalog", ""),
    };
    // Where progress, Stop and the outcome are seen without a picture being open, and where
    // it can be undone.
    a.setPage(.grid);
    a.catalog = Job.start(a.gpa, a.io, program, path) catch return a.notify("Not enough memory", .{});
    a.catalog_asked = false;
    a.notify("Reading the catalog…", .{});
}

/// Whether it still has to be read.
pub fn readsCatalog(a: *const App) bool {
    return if (a.catalog) |_| !a.catalog_asked else false;
}

/// It has been read: ask what to do with it.
pub fn finishCatalog(a: *App) void {
    const j = a.catalog.?;
    a.catalog_asked = true;
    a.notice[0] = 0;
    const found = j.result catch |e| {
        switch (e) {
            error.InUse => a.notify("{s} has this catalog open. Quit it, then try again", .{j.program.name()}),
            error.Unreadable => a.notify("{s} is not a catalog of {s} that can be read", .{ std.fs.path.basename(j.path), j.program.name() }),
            error.OutOfMemory => a.notify("Not enough memory", .{}),
        }
        return forget(a);
    };
    const all = count(a, found.pictures, .all);
    const here = count(a, found.pictures, .folder);
    if (all.pictures == 0) {
        if (found.missing > 0) a.notify("None of the pictures in this catalog are where {s} last saw them", .{j.program.name()}) //
        else a.notify("There is nothing to import in this catalog", .{});
        return forget(a);
    }
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    ask(arena_state.allocator(), j.program, all, here, &found) catch {
        a.notify("Not enough memory", .{});
        forget(a);
    };
}

const Count = struct {
    pictures: usize = 0,
    raws: usize = 0,
    /// Of those, only in the cloud, and their size.
    offline: usize = 0,
    bytes: u64 = 0,
    /// The disk of the first of them, and what is left on it.
    disk: u64 = 0,
    free: u64 = 0,
};

fn count(a: *const App, pictures: []const catalog.Picture, scope: Scope) Count {
    var out: Count = .{};
    for (pictures) |*p| if (isMeant(a, p, scope)) {
        out.pictures += 1;
        out.raws += @intFromBool(p.needsRaw());
        if (!p.offline or !p.needsRaw()) continue;
        if (out.offline == 0) c.fc_disk_space(p.path.ptr, &out.disk, &out.free);
        out.offline += 1;
        out.bytes += p.size;
    };
    return out;
}

fn isMeant(a: *const App, p: *const catalog.Picture, scope: Scope) bool {
    return !p.isEmpty() and (scope == .all or isIn(a.browser.folder, p.path));
}

/// Also in folders inside it.
fn isIn(folder: []const u8, path: []const u8) bool {
    const f = std.mem.trimEnd(u8, folder, "/");
    return f.len > 0 and std.mem.startsWith(u8, path, f) and path.len > f.len and path[f.len] == '/';
}

fn ask(arena: std.mem.Allocator, program: catalog.Program, all: Count, here: Count, found: *const catalog.Catalog) !void {
    const some = here.pictures > 0 and here.pictures < all.pictures;
    var text: std.Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    w.print("{s}. Edits go into new versions named {s}, and nothing you did here is replaced.", .{ switch (program) {
        .lightroom => "Stars, captions, crops, white balance and virtual copies are imported, and film converted with Negative Lab Pro, but no other tone and color",
        .capture_one => "Stars, descriptions, crops, rotation, white balance and variants are imported, and roughly the same look",
    }, program.name() }) catch return error.OutOfMemory;
    if (all.raws > all.offline) w.print("\n\n{s}{d} {s} to be read, which takes a while. You can stop at any time.", .{ if (some) "For the whole catalog, " else "", all.raws - all.offline, if (all.raws - all.offline == 1) "RAW has" else "RAWs have" }) catch return error.OutOfMemory;
    if (all.offline > 0) w.print("\n\n{d} {s} only in the cloud. Without being downloaded they get just their stars for now.", .{ all.offline, if (all.offline == 1) "RAW is" else "RAWs are" }) catch return error.OutOfMemory;
    if (found.moved > 0) w.print("\n\n{d} were moved since, and were found by their name and size.", .{found.moved}) catch return error.OutOfMemory;
    if (found.missing > 0) w.print("\n\n{d} are no longer where {s} last saw them, and are left out.", .{ found.missing, program.name() }) catch return error.OutOfMemory;
    const title = if (some) try std.fmt.allocPrintSentinel(arena, "Import from {s}?", .{program.name()}, 0) else try std.fmt.allocPrintSentinel(arena, "Import {d} {s} from {s}?", .{ all.pictures, if (all.pictures == 1) "picture" else "pictures", program.name() }, 0);
    const first = if (some) try std.fmt.allocPrintSentinel(arena, "Only This Folder ({d})", .{here.pictures}, 0) else "Import";
    const downloads: c.FcDownloads = .{
        .box = "Download RAWs that are only in the cloud",
        .added = download_too,
        .total = all.disk,
        .free = all.free,
        .reserve = Importing.reserve,
        .names = if (some) .{ "This folder", "Whole catalog" } else .{ "These pictures", null },
        .bytes = if (some) .{ here.bytes, all.bytes } else .{ all.bytes, 0 },
    };
    const message = try arena.dupeSentinel(u8, text.written(), 0);
    const second = if (some) try std.fmt.allocPrintSentinel(arena, "Whole Catalog ({d})", .{all.pictures}, 0) else null;
    c.fc_choose_download(title.ptr, message.ptr, c.FC_CMD_CATALOG_IMPORT, first.ptr, if (some) "folder" else "all", if (second) |x| x.ptr else null, if (some) "all" else null, if (all.offline > 0) &downloads else null);
}

/// After the scope in an answer.
const download_too = ",download";

/// The answer.
pub fn importPictures(a: *App, value: []const u8) void {
    const j = a.catalog orelse return;
    if (!a.catalog_asked) return;
    if (isBusy(a)) return a.notify("Wait until the files have been read or written", .{});
    defer forget(a);
    const download = std.mem.endsWith(u8, value, download_too);
    const scope = std.meta.stringToEnum(Scope, if (download) value[0 .. value.len - download_too.len] else value) orelse return;
    const found = j.result catch return;
    var list: std.ArrayList(catalog.Picture) = .empty;
    defer list.deinit(a.gpa);
    for (found.pictures) |*p| if (isMeant(a, p, scope)) list.append(a.gpa, p.*) catch return a.notify("Not enough memory", .{});
    if (list.items.len == 0) return a.notify("None of the pictures in this folder are in the catalog", .{});
    a.pasting = Paste.createImport(a.gpa, a.io, j.program, list.items, download, &a.start) catch return a.notify("Not enough memory", .{});
    a.notice[0] = 0;
    a.advancePaste();
}

fn forget(a: *App) void {
    if (a.catalog) |j| j.destroy();
    a.catalog = null;
    a.catalog_asked = false;
}

/// What came of it, for the status bar.
pub fn tell(a: *App, p: *const Paste, undo: []const u8) void {
    const m = &p.importing.?;
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    var text: std.Io.Writer.Allocating = .init(arena_state.allocator());
    const w = &text.writer;
    (told: {
        const n = p.done.items.len;
        w.print("{s} {d} {s} from {s}", .{ if (p.at < p.paths.len) "Stopped after importing" else "Imported", n, if (n == 1) "picture" else "pictures", m.program.name() }) catch |e| break :told e;
        if (m.waiting > 0) w.print(" · {d} in the cloud wait for their edits{s}", .{ m.waiting, if (m.full) ", as the disk is nearly full" else "" }) catch |e| break :told e;
        if (m.incomplete > 0) w.print(" · {d} without all of their edits", .{m.incomplete}) catch |e| break :told e;
        if (m.left > 0) w.print(" · {d} had nothing new", .{m.left}) catch |e| break :told e;
        if (p.failed > 0) w.print(" · {d} failed, the first was {s}", .{ p.failed, std.fs.path.basename(p.paths[p.first_failed]) }) catch |e| break :told e;
        if (n > 0) w.print(" · {s}", .{undo}) catch |e| break :told e;
    }) catch {};
    a.notify("{s}", .{text.written()});
}

test "a folder holds what is in it, and not what only starts alike" {
    try std.testing.expect(isIn("/a/b", "/a/b/c.dng") and isIn("/a/b/", "/a/b/x/c.dng"));
    try std.testing.expect(!isIn("/a/b", "/a/bc/c.dng") and !isIn("", "/a/b/c.dng") and !isIn("/a/b", "/a/b"));
}
