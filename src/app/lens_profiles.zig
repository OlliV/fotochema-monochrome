//! The lens profiles of the computer: looking for them in the background, and reading the
//! one that the open picture needs.
const std = @import("std");
const c = @import("c");
const document = @import("../document/document.zig");
const lcp = @import("../resources/lens/lcp.zig");
const library = @import("../resources/lens/library.zig");
const lens_default = @import("../resources/lens/default.zig");
const Text = @import("../core/text.zig").Text;
const App = @import("app.zig").App;
const Document = document.Document;

/// The last profile read in full, or the fact that it could not be.
pub const OpenProfile = struct { path: Text(1024), profile: ?lcp.Profile };

/// Index the installed profiles plus those in `folders`, one per line, in the
/// background.
pub fn setLensFolders(a: *App, folders: []const u8) void {
    if (!std.mem.eql(u8, folders, a.lens_folders)) {
        const copy = a.gpa.dupe(u8, folders) catch return;
        // A running scan is still reading the old one.
        a.waitForScan();
        a.gpa.free(a.lens_folders);
        a.lens_folders = copy;
    }
    if (a.scanner != null) return;
    a.scanned.store(false, .release);
    a.start.lenses.begin();
    a.scanner = std.Thread.spawn(.{}, scan, .{a}) catch return a.start.lenses.finish(null);
}

fn scan(a: *App) void {
    const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "";
    a.scan_result = library.Library.scan(a.gpa, a.io, home, a.lens_folders) catch null;
    a.start.lenses.finish(a.scan_result);
    a.scanned.store(true, .release);
    c.fc_wake();
}

pub fn finishScan(a: *App) void {
    a.waitForScan();
    if (a.library) |l| if (l.missing) |folder| a.notify("The lens profile folder {s} can’t be opened", .{folder});
}

pub fn waitForScan(a: *App) void {
    const thread = a.scanner orelse return;
    thread.join();
    a.scanner = null;
    if (a.scan_result) |new| {
        if (a.library) |old| old.destroy();
        a.library = new;
        a.scan_result = null;
        // Files may have changed too, so read the one in use again.
        a.forgetProfile();
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena.deinit();
        a.suggest(arena.allocator(), .lens) catch {};
    }
    a.matchLens();
}

pub fn matchLens(a: *App) void {
    a.lens_match = null;
    const l = a.library orelse return;
    const d = a.doc orelse return;
    a.lens_match = l.match(std.mem.sliceTo(&d.source.info.make, 0), std.mem.sliceTo(&d.source.info.lens, 0));
}

pub fn forgetProfile(a: *App) void {
    for (&a.lens_profile) |*slot| dropProfile(slot);
}

fn dropProfile(slot: *?OpenProfile) void {
    if (slot.*) |*o| if (o.profile) |*p| p.deinit();
    slot.* = null;
}

/// The lens that made the scan, or the one that exposed the film.
pub const Which = enum { scan, original };

/// The contents of a profile, or null if it cannot be read.
pub fn profileAt(a: *App, which: Which, path: []const u8) ?*const lcp.Profile {
    const text = Text(1024).from(path) orelse return null;
    const slot = &a.lens_profile[@backingInt(which)];
    if (slot.* == null or !std.mem.eql(u8, slot.*.?.path.slice(), path)) {
        dropProfile(slot);
        slot.* = .{ .path = text, .profile = blk: {
            const bytes = std.Io.Dir.cwd().readFileAlloc(a.io, path, a.gpa, .limited(64 << 20)) catch break :blk null;
            defer a.gpa.free(bytes);
            break :blk lcp.Profile.parse(a.gpa, bytes) catch null;
        } };
    }
    return if (slot.*.?.profile) |*p| p else null;
}

pub fn useProfile(a: *App, path: []const u8) void {
    const d = a.doc orelse return;
    const p = a.profileAt(.scan, path) orelse return a.notify("{s} can’t be used as a lens profile", .{std.fs.path.basename(path)});
    const new = lens_default.settings(p, path, &d.source.info, d.edit.medium) orelse return;
    const s = &d.edit.lens;
    s.enabled = true;
    s.path = new.path;
    s.name = new.name;
    s.distance = new.distance;
    s.coefficients = new.coefficients;
}

/// Use a profile for the lens that exposed the film, or none.
pub fn useOriginalProfile(a: *App, path: []const u8) void {
    const d = a.doc orelse return;
    const o = &d.edit.original;
    o.enabled = true;
    o.path = .{};
    o.name = .{};
    o.coefficients = .{};
    if (path.len > 0) {
        const p = a.profileAt(.original, path) orelse return a.notify("{s} can’t be used as a lens profile", .{std.fs.path.basename(path)});
        o.path = Text(1024).from(path) orelse return;
        o.name = Text(160).from(if (p.header.name.len > 0) p.header.name else std.fs.path.stem(path)) orelse .{};
        // Most of the world is far away.
        const farthest = p.distances()[1];
        o.distance = if (std.math.isInf(farthest)) 0 else farthest;
    }
    d.settleOriginal(a.io, &d.edit, false);
}

/// The profile for the lens in the metadata, if that came from the list.
pub fn originalMatch(a: *const App, d: *const Document) ?*const library.Item {
    const name = d.edit.info.lens.slice();
    const l = a.library orelse return null;
    if (name.len == 0) return null;
    for (l.items) |*item| if (std.ascii.eqlIgnoreCase(item.lensName(), name)) return item;
    return null;
}
