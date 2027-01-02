//! Ratings, rejected pictures and the Trash.
const std = @import("std");
const c = @import("c");
const document = @import("../document/document.zig");
const sidecar = @import("../document/sidecar.zig");
const App = @import("app.zig").App;
const Document = document.Document;

/// Whether what is selected in the grid is what commands are for, rather
/// than the open picture: also on the Print page, whose sheet it is.
pub fn inGrid(a: *const App) bool {
    return a.page == .grid or a.page == .print;
}

/// Rate what is selected, or just the item whose stars were clicked.
pub fn rate(a: *App, only: ?usize, rating: u8) void {
    const b = &a.browser;
    markAll(a, only, .{ .rating = rating });
    if (a.solo) a.notify("{d} of 5 stars", .{rating});
    // What no longer passes the filter leaves, and the next takes its place.
    const was = b.current();
    b.applyFilter();
    if (a.page == .edit or was == null or b.isVisible(was.?)) return;
    const next = b.neighbour(1) orelse b.neighbour(-1) orelse return;
    if (a.inGrid()) b.setCurrent(next) else a.openItem(next);
}

/// Reject what is selected, or just this item. If all of it is rejected
/// already, keep it again. Nothing moves, so that culling can go on.
pub fn reject(a: *App, only: ?usize) void {
    const b = &a.browser;
    var found = false;
    var all = true;
    if (b.listing) |l| for (l.items, 0..) |item, i| if (isMarked(a, i, only)) {
        found = true;
        all = all and item.rejected;
    };
    if (!found) all = if (a.doc) |d| d.rejected else return;
    markAll(a, only, .{ .rejected = !all });
    if (a.solo) a.notify("{s}", .{if (all) "Kept" else "Rejected"});
}

/// Whether rating or rejecting is for this item: what is selected, or
/// `only` if that is something else.
fn isMarked(a: *const App, i: usize, only: ?usize) bool {
    const b = &a.browser;
    const item = b.listing.?.items[i];
    if (item.folder) return false;
    if (a.inGrid() and b.picked() > 0 and (only == null or b.tiles[only.?].picked)) return b.tiles[i].picked;
    if (only) |o| return i == o;
    return std.mem.eql(u8, item.name, b.selected) and (!a.inGrid() or b.isVisible(i));
}

fn markAll(a: *App, only: ?usize, what: sidecar.Mark) void {
    const b = &a.browser;
    var found = false;
    if (b.listing) |l| for (0..l.items.len) |i| {
        if (!isMarked(a, i, only)) continue;
        found = true;
        var buf: [4096]u8 = undefined;
        const path = b.pathOf(i, &buf) orelse continue;
        if (markFile(a, path, what)) b.noteMark(i, what);
    };
    if (!found and !a.inGrid()) if (a.doc) |d| {
        _ = markFile(a, d.path, what);
    };
}

fn markFile(a: *App, path: []const u8, what: sidecar.Mark) bool {
    const d: ?*Document = if (a.doc) |d| if (std.mem.eql(u8, d.path, path)) d else null else null;
    setMark(a, d, path, what) catch |e| {
        if (e == error.UnreadableSidecar) a.notify("{s} has a sidecar that can’t be read, so it was not changed", .{std.fs.path.basename(path)}) else a.notify("The sidecar could not be saved next to the RAW ({s})", .{@errorName(e)});
        return false;
    };
    if (d) |doc| switch (what) {
        .rating => |n| doc.rating = n,
        .rejected => |yes| doc.rejected = yes,
    };
    return true;
}

fn setMark(a: *App, doc: ?*Document, path: []const u8, what: sidecar.Mark) !void {
    if (doc) |d| if (d.foreign_sidecar) {
        try sidecar.setAside(a.gpa, a.io, path);
        d.foreign_sidecar = false;
    };
    try sidecar.setMark(a.gpa, a.io, path, what);
}

/// Whether a command is for this item. `any`: something is selected in the grid.
pub fn isMeant(a: *const App, i: usize, any: bool) bool {
    const b = &a.browser;
    const item = b.listing.?.items[i];
    if (item.folder) return false;
    if (a.inGrid()) return b.isTarget(i, any);
    return if (a.aim.len > 0) b.indexOf(a.aim) == i else std.mem.eql(u8, item.name, b.selected);
}

/// Paths of the selected pictures, or of the open one outside the grid.
pub fn targets(a: *App) ![][:0]u8 {
    var list: std.ArrayList([:0]u8) = .empty;
    errdefer {
        for (list.items) |p| a.gpa.free(p);
        list.deinit(a.gpa);
    }
    const b = &a.browser;
    const any = a.inGrid() and b.picked() > 0;
    if (b.listing) |l| for (0..l.items.len) |i| {
        if (!a.isMeant(i, any)) continue;
        var buf: [4096]u8 = undefined;
        const path = b.pathOf(i, &buf) orelse continue;
        try list.ensureUnusedCapacity(a.gpa, 1);
        list.appendAssumeCapacity(try a.gpa.dupeSentinel(u8, path, 0));
    };
    return list.toOwnedSlice(a.gpa);
}

pub fn targetCount(a: *const App) usize {
    const n = a.browser.picked();
    if (n > 0) return n;
    const i = a.browser.current() orelse return 0;
    return @intFromBool(a.browser.isVisible(i));
}

pub fn freePaths(a: *App, paths: [][:0]u8) void {
    for (paths) |p| a.gpa.free(p);
    a.gpa.free(paths);
}

/// Ask before moving files to the Trash: RAWs with their sidecars, or only
/// the sidecars.
pub fn askTrash(a: *App, whole: bool) void {
    if (a.loader != null or a.exporting != null or a.batch != null or a.stitching != null or a.pasting != null) return a.notify("Wait until the files have been read or written", .{});
    // So that edits made a moment ago are there to be deleted.
    if (!whole) a.save();
    const paths = a.targets() catch return;
    if (paths.len == 0) return a.freePaths(paths);
    a.freePaths(a.pending.paths);
    a.pending = .{ .paths = paths, .whole = whole };
    var title: [1200]u8 = undefined;
    var one: [1100]u8 = undefined;
    const what = if (paths.len == 1) std.fs.path.basename(paths[0]) else std.fmt.bufPrint(&one, "{d} pictures", .{paths.len}) catch return;
    const t = if (whole)
        std.fmt.bufPrintSentinel(&title, "Move {s} to the Trash?", .{what}, 0) catch return
    else
        std.fmt.bufPrintSentinel(&title, "Delete the edits of {s}?", .{what}, 0) catch return;
    c.fc_confirm(t.ptr, if (whole)
        "The RAW and its saved edits and rating both go to the Trash."
    else
        "The saved edits and the rating go to the Trash. The RAW stays.", if (whole) "Move to Trash" else "Delete Edits");
}

/// The rejected pictures that are shown. What the filter hides is left
/// alone, as nobody would see it go.
fn rejects(a: *App) ![][:0]u8 {
    var list: std.ArrayList([:0]u8) = .empty;
    errdefer {
        for (list.items) |p| a.gpa.free(p);
        list.deinit(a.gpa);
    }
    const b = &a.browser;
    for (b.visible.items) |i| if (b.listing.?.items[i].rejected) {
        var buf: [4096]u8 = undefined;
        const path = b.pathOf(i, &buf) orelse continue;
        try list.ensureUnusedCapacity(a.gpa, 1);
        list.appendAssumeCapacity(try a.gpa.dupeSentinel(u8, path, 0));
    };
    return list.toOwnedSlice(a.gpa);
}

pub fn anyRejects(a: *const App) bool {
    for (a.browser.visible.items) |i| if (a.browser.listing.?.items[i].rejected) return true;
    return false;
}

pub fn askTrashRejected(a: *App) void {
    if (a.loader != null or a.exporting != null or a.batch != null or a.stitching != null or a.pasting != null) return a.notify("Wait until the files have been read or written", .{});
    const paths = rejects(a) catch return;
    if (paths.len == 0) {
        a.freePaths(paths);
        return a.notify("No rejected pictures here", .{});
    }
    a.freePaths(a.pending.paths);
    a.pending = .{ .paths = paths, .whole = true };
    var title: [1200]u8 = undefined;
    const t = (if (paths.len == 1)
        std.fmt.bufPrintSentinel(&title, "Move the rejected {s} to the Trash?", .{std.fs.path.basename(paths[0])}, 0)
    else
        std.fmt.bufPrintSentinel(&title, "Move {d} rejected pictures to the Trash?", .{paths.len}, 0)) catch return;
    c.fc_confirm(t.ptr, if (a.browser.filter.active())
        "The RAWs and their saved edits and ratings all go to the Trash. Rejected pictures hidden by the filter stay."
    else
        "The RAWs and their saved edits and ratings all go to the Trash.", "Move to Trash");
}

/// `why` is filled in if it fails.
pub fn trash(a: *App, path: [:0]const u8, why: *[512]u8) bool {
    if (a.trash_folder.len == 0) return c.fc_trash(path.ptr, why, why.len);
    var buf: [4096]u8 = undefined;
    const to = std.fmt.bufPrint(&buf, "{s}/{s}", .{ a.trash_folder, std.fs.path.basename(path) }) catch return false;
    const cwd = std.Io.Dir.cwd();
    cwd.rename(path, cwd, to, a.io) catch return false;
    return true;
}

pub fn confirmed(a: *App) void {
    const p = a.pending;
    a.pending = .{};
    defer a.freePaths(p.paths);
    switch (p.other) {
        .none => {},
        .preset => |name| return a.deletePreset(name.slice()),
        .default => return a.resetDefault(),
        .version => |number| {
            const d = a.doc orelse return;
            if (p.paths.len != 1 or !std.mem.eql(u8, p.paths[0], d.path) or d.version().number != number) return;
            const frame = d.edit.geometry;
            d.removeVersion();
            a.other_paper = false;
            a.afterReplacing(frame);
            return a.commit();
        },
    }
    const b = &a.browser;
    const next = if (p.whole) b.survivor(p.paths) else null;
    var failed: usize = 0;
    var why: [512]u8 = @splat(0);
    var gone = false;
    for (p.paths) |path| {
        const open_doc = if (a.doc) |d| std.mem.eql(u8, d.path, path) else false;
        if (p.whole) {
            if (!a.trash(path, &why)) {
                failed += 1;
                continue;
            }
            if (b.indexOf(path)) |i| if (b.current() == i) {
                gone = true;
            };
            if (open_doc) dropDocument(a);
        }
        const side = std.fmt.allocPrintSentinel(a.gpa, "{s}" ++ sidecar.extension, .{path}, 0) catch continue;
        defer a.gpa.free(side);
        var modified: i64 = 0;
        var size: u64 = 0;
        const exists = c.fc_file_info(side.ptr, &modified, &size, null);
        if (exists and !a.trash(side, &why)) {
            failed += 1;
            continue;
        }
        if (!p.whole and open_doc) {
            a.doc.?.forgetEdits();
            a.thumb_stale = true;
        }
    }
    if (failed > 0) {
        // Not only in the status bar, where it is easily missed.
        var title: [100]u8 = undefined;
        const t = std.fmt.bufPrintSentinel(&title, "{d} of {d} could not be moved to the Trash", .{ failed, p.paths.len }, 0) catch return;
        a.notify("{s}", .{t});
        c.fc_inform(t.ptr, if (why[0] != 0) @ptrCast(&why) else "Check that the files are not locked and that you may change the folder.");
    } else if (p.whole) a.notify("Moved {d} {s} to the Trash", .{ p.paths.len, if (p.paths.len == 1) "picture" else "pictures" });
    if (gone) if (next) |i| if (a.inGrid()) b.setCurrent(i) else a.openItem(i);
    b.pickNone();
    b.refresh();
}

/// Close the open scan without saving it.
fn dropDocument(a: *App) void {
    a.finishMend();
    const d = a.doc orelse return;
    a.stopNoise();
    a.stopMoire();
    a.forgetParts();
    a.doc = null;
    a.showAll();
    a.forgetMasks();
    d.close();
    a.browser.setLive("");
    a.shown_source = null;
    a.shown_flecks = null;
    a.shown_tone = null;
    a.shown_before = null;
    a.forgetBeforeColors();
    a.shown_view = null;
    a.forgetArea();
    a.tool = .view;
    a.lens_match = null;
    c.fc_set_title("Fotochema Monochrome", null);
}
