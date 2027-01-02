//! *Import from Lightroom Classic* and *Import from Capture One*: reads a catalog in the background, asks which of its
//! pictures to go through, and hands them to the batch in src/document/edits/paste.zig.
const std = @import("std");
const c = @import("c");
const capture_one = @import("../resources/catalog/capture_one.zig");
const catalog = @import("../resources/catalog/catalog.zig");
const lightroom = @import("../resources/catalog/lightroom.zig");
const listing = @import("browser/listing.zig");
const Importing = @import("../document/edits/paste.zig").Importing;
const ImportOptions = @import("../document/edits/paste.zig").ImportOptions;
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
    var all: [4]Count = undefined;
    var here: [4]Count = undefined;
    for (&all, &here, 0..) |*x, *y, i| {
        const parts: catalog.Parts = .{ .look = i & 1 != 0, .negative_lab = i & 2 != 0 };
        x.* = count(a, found.pictures, .all, parts);
        y.* = count(a, found.pictures, .folder, parts);
    }
    if (all[3].pictures == 0) {
        if (found.missing > 0) a.notify("None of the pictures in this catalog are where {s} last saw them", .{j.program.name()}) //
        else a.notify("There is nothing to import in this catalog", .{});
        return forget(a);
    }
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    ask(arena_state.allocator(), j.program, &all, &here, &found) catch {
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
    /// The disk of the first of them, or else of the first picture, and what is left on it.
    disk: u64 = 0,
    free: u64 = 0,
};

fn count(a: *const App, pictures: []const catalog.Picture, scope: Scope, parts: catalog.Parts) Count {
    var out: Count = .{};
    for (pictures) |*p| if (isMeant(a, p, scope, parts)) {
        if (out.pictures == 0 or p.offline and out.offline == 0) c.fc_disk_space(p.path.ptr, &out.disk, &out.free);
        out.pictures += 1;
        if (!p.needsRaw(parts)) continue;
        out.raws += 1;
        if (!p.offline) continue;
        out.offline += 1;
        out.bytes += p.size;
    };
    return out;
}

fn isMeant(a: *const App, p: *const catalog.Picture, scope: Scope, parts: catalog.Parts) bool {
    return !p.isEmpty(parts) and (scope == .all or isIn(a.browser.folder, p.path));
}

/// Also in folders inside it.
fn isIn(folder: []const u8, path: []const u8) bool {
    const f = std.mem.trimEnd(u8, folder, "/");
    return f.len > 0 and std.mem.startsWith(u8, path, f) and path.len > f.len and path[f.len] == '/';
}

/// The numbers are in the order of those in `FcImportQuestion`, so the last are for everything.
fn ask(arena: std.mem.Allocator, program: catalog.Program, all: *const [4]Count, here: *const [4]Count, found: *const catalog.Catalog) !void {
    const most = &all[3];
    const some = here[3].pictures > 0 and here[3].pictures < most.pictures;
    const has_film = for (found.pictures) |*p| {
        if (for (p.looks) |*l| {
            if (l.film != null) break true;
        } else false) break true;
    } else false;
    var question: c.FcImportQuestion = .{
        .message = (try message(arena, program, found)).ptr,
        .answers = if (some) .{ "Only This Folder", "Whole Catalog" } else .{ "Import", null },
        .parts = .{ "Match the look", if (has_film) "Negative Lab Pro" else null },
        .parts_added = .{ look_too, negative_lab_too },
        .group = "Plugins",
        .numbers = undefined,
        .download = "Download RAWs that are only in the cloud",
        .download_added = download_too,
        .total = most.disk,
        .free = most.free,
        .reserve = Importing.reserve,
        .names = if (some) .{ "This folder", "Whole catalog" } else .{ "These pictures", null },
    };
    for (&question.numbers, all, here) |*n, *x, *y| {
        n.* = .{
            .message = (try reading(arena, x, if (some) y else null)).ptr,
            .bytes = if (some) .{ y.bytes, x.bytes } else .{ x.bytes, 0 },
        };
    }
    const title = try std.fmt.allocPrintSentinel(arena, "Import from {s}?", .{program.name()}, 0);
    c.fc_choose_import(title.ptr, c.FC_CMD_CATALOG_IMPORT, if (some) "folder" else "all", if (some) "all" else null, &question);
}

/// What doesn't depend on the boxes.
fn message(arena: std.mem.Allocator, program: catalog.Program, found: *const catalog.Catalog) ![:0]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    w.print("{s}. Edits go into new versions named {s}, and nothing you did here is replaced.\n\nMatching the look makes digital pictures roughly as bright and colorful as in {s}.", .{ switch (program) {
        .lightroom => "Stars, captions, crops, white balance and virtual copies are imported",
        .capture_one => "Stars, descriptions, crops, rotation, white balance and variants are imported",
    }, program.name(), program.name() }) catch return error.OutOfMemory;
    if (found.moved > 0) w.print("\n\n{d} {s} by name and size.", .{ found.moved, if (found.moved == 1) "was moved since, and was found" else "were moved since, and were found" }) catch return error.OutOfMemory;
    if (found.missing == 1) w.print("\n\n1 is no longer where {s} last saw it, and is left out.", .{program.name()}) catch return error.OutOfMemory;
    if (found.missing > 1) w.print("\n\n{d} are no longer where {s} last saw them, and are left out.", .{ found.missing, program.name() }) catch return error.OutOfMemory;
    return arena.dupeSentinel(u8, text.written(), 0);
}

/// And what does. `here` is for the folder, if that is a choice.
fn reading(arena: std.mem.Allocator, all: *const Count, here: ?*const Count) ![:0]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    const local = all.raws - all.offline;
    const plural = if (all.pictures == 1) "picture" else "pictures";
    if (here) |y| w.print("{d} {s} to import, of which {d} in this folder.", .{ all.pictures, plural, y.pictures }) catch return error.OutOfMemory //
    else w.print("{d} {s} to import.", .{ all.pictures, plural }) catch return error.OutOfMemory;
    if (local > 0) w.print("\n\n{s}{d} {s} to be read, which takes a while. You can stop at any time.", .{ if (here != null) "For the whole catalog, " else "", local, if (local == 1) "RAW has" else "RAWs have" }) catch return error.OutOfMemory;
    if (all.offline > 0) w.print("\n\n{d} {s} only in the cloud. Without being downloaded they get just their stars for now.", .{ all.offline, if (all.offline == 1) "RAW is" else "RAWs are" }) catch return error.OutOfMemory;
    return arena.dupeSentinel(u8, text.written(), 0);
}

/// After the scope in an answer.
const look_too = ",look";
const negative_lab_too = ",negative_lab";
const download_too = ",download";

const Answer = struct {
    scope: Scope,
    options: ImportOptions,

    fn from(value: []const u8) ?Answer {
        var parts = std.mem.splitScalar(u8, value, ',');
        var out: Answer = .{ .scope = std.meta.stringToEnum(Scope, parts.first()) orelse return null, .options = .{ .parts = .{ .look = false, .negative_lab = false } } };
        while (parts.next()) |part| {
            if (std.mem.eql(u8, part, look_too[1..])) out.options.parts.look = true //
            else if (std.mem.eql(u8, part, negative_lab_too[1..])) out.options.parts.negative_lab = true //
            else if (std.mem.eql(u8, part, download_too[1..])) out.options.download = true //
            else return null;
        }
        return out;
    }
};

/// The answer.
pub fn importPictures(a: *App, value: []const u8) void {
    const j = a.catalog orelse return;
    if (!a.catalog_asked) return;
    if (isBusy(a)) return a.notify("Wait until the files have been read or written", .{});
    defer forget(a);
    const answer = Answer.from(value) orelse return;
    const found = j.result catch return;
    var list: std.ArrayList(catalog.Picture) = .empty;
    defer list.deinit(a.gpa);
    for (found.pictures) |*p| if (isMeant(a, p, answer.scope, answer.options.parts)) list.append(a.gpa, p.*) catch return a.notify("Not enough memory", .{});
    if (list.items.len == 0) return a.notify("There is nothing to import for the pictures in this folder", .{});
    a.pasting = Paste.createImport(a.gpa, a.io, j.program, list.items, answer.options, &a.start) catch return a.notify("Not enough memory", .{});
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

test "an answer says what to import" {
    try std.testing.expectEqual(Answer{ .scope = .folder, .options = .{ .parts = .{ .look = false, .negative_lab = false } } }, Answer.from("folder").?);
    try std.testing.expectEqual(Answer{ .scope = .all, .options = .{ .download = true } }, Answer.from("all" ++ look_too ++ negative_lab_too ++ download_too).?);
    try std.testing.expectEqual(Answer{ .scope = .all, .options = .{ .parts = .{ .negative_lab = false } } }, Answer.from("all" ++ look_too).?);
    for ([_][]const u8{ "", "none", "all,", "all,more" }) |bad| try std.testing.expectEqual(null, Answer.from(bad));
}
