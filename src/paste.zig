//! Doing the same to several pictures that are not open: pasting settings,
//! applying a preset, or starting a new version with one.
//!
//! One after the other: a worker thread reads the RAW, because what is not
//! replaced may have to be measured first, and the main thread writes the
//! sidecar. So nothing is written while the interface is in the middle of
//! rating or opening the same picture.
const std = @import("std");
const c = @import("c");
const settings = @import("settings.zig");
const sidecar = @import("sidecar.zig");
const Start = @import("start.zig").Start;
const Change = @import("document.zig").Change;
const Document = @import("document.zig").Document;

/// What a picture was like before, to be able to undo it.
const Done = struct {
    path: [:0]const u8,
    before: sidecar.Saved,
    /// Identifies the versions that were written.
    after: u64,
};

pub const Paste = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    start: ?*Start,
    /// Holds everything below. The worker uses it only while it runs.
    arena: std.heap.ArenaAllocator,
    paths: []const [:0]const u8,
    change: Change,
    /// What to call it: the name of a preset or, if pasted, of a picture.
    name: []const u8,
    pasted: bool,

    at: usize = 0,
    cancel: bool = false,
    failed: usize = 0,
    /// Kept what depends on the kind of sensor.
    partly: usize = 0,
    first_failed: usize = 0,
    done: std.ArrayList(Done) = .empty,

    thread: ?std.Thread = null,
    finished: std.atomic.Value(bool) = .init(false),
    // From the worker.
    before: sidecar.Saved = .{},
    after: anyerror!sidecar.Saved = error.NotRead,
    /// Identifies the saved versions it started from.
    stamp: u64 = 0,

    pub fn create(gpa: std.mem.Allocator, io: std.Io, change: Change, name: []const u8, pasted: bool, paths: []const [:0]u8, start: ?*Start) !*Paste {
        const p = try gpa.create(Paste);
        p.* = .{ .gpa = gpa, .io = io, .start = start, .arena = .init(gpa), .paths = undefined, .change = change, .name = "", .pasted = pasted };
        errdefer p.destroy();
        const arena = p.arena.allocator();
        p.name = try arena.dupe(u8, name);
        if (change.from) |from| {
            const copy = try arena.create(@TypeOf(from.*));
            copy.* = try settings.dupe(arena, from.*);
            p.change.from = copy;
        }
        const list = try arena.alloc([:0]const u8, paths.len);
        for (list, paths) |*to, path| to.* = try arena.dupeSentinel(u8, path, 0);
        p.paths = list;
        return p;
    }

    pub fn destroy(p: *Paste) void {
        if (p.thread) |t| t.join();
        p.arena.deinit();
        p.gpa.destroy(p);
    }

    pub fn status(p: *const Paste, buf: []u8) []const u8 {
        const i = @min(p.at, p.paths.len - 1);
        const file = std.fs.path.basename(p.paths[i]);
        return (if (p.change.add)
            std.fmt.bufPrint(buf, "Starting new versions {d} of {d} · {s}", .{ i + 1, p.paths.len, file })
        else if (p.pasted)
            std.fmt.bufPrint(buf, "Pasting {d} of {d} · {s}", .{ i + 1, p.paths.len, file })
        else
            std.fmt.bufPrint(buf, "Applying {s} {d} of {d} · {s}", .{ p.name, i + 1, p.paths.len, file })) catch "Working…";
    }

    /// Go as far as possible without waiting. `live` is the open picture, which
    /// is changed in place. Returns whether all is done.
    pub fn advance(p: *Paste, live: ?*Document) bool {
        while (true) {
            if (p.thread) |t| {
                if (!p.finished.load(.acquire)) return false;
                t.join();
                p.thread = null;
                // It may have been opened or edited since it was read.
                if (p.isLive(live) or sidecar.summary(p.gpa, p.io, p.paths[p.at]).all != p.stamp) continue;
                p.next(p.write());
            } else {
                if (p.at == p.paths.len or p.cancel) return true;
                if (p.isLive(live)) {
                    p.next(p.inPlace(live.?));
                    continue;
                }
                p.finished.store(false, .release);
                p.thread = std.Thread.spawn(.{}, work, .{p}) catch |e| {
                    p.next(e);
                    continue;
                };
            }
        }
    }

    fn isLive(p: *const Paste, live: ?*Document) bool {
        return if (live) |d| std.mem.eql(u8, d.path, p.paths[p.at]) else false;
    }

    fn next(p: *Paste, result: anyerror!void) void {
        result catch {
            if (p.failed == 0) p.first_failed = p.at;
            p.failed += 1;
        };
        p.at += 1;
    }

    fn work(p: *Paste) void {
        p.after = p.read();
        p.finished.store(true, .release);
        c.fc_wake();
    }

    fn read(p: *Paste) !sidecar.Saved {
        const path = p.paths[p.at];
        const arena = p.arena.allocator();
        p.stamp = sidecar.summary(p.gpa, p.io, path).all;
        var err: [256]u8 = undefined;
        const d = try Document.open(p.gpa, p.io, path, p.start, &err);
        defer d.close();
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        p.before = if (d.has_edits) try settings.dupe(arena, try d.snapshot(arena)) else .{};
        try d.apply(p.io, p.change);
        return settings.dupe(arena, try d.snapshot(arena));
    }

    fn countPartly(p: *Paste, e: *const @import("document.zig").Edit) void {
        const from = p.change.from orelse return;
        p.partly += @intFromBool(settings.unfit(from, e, p.change.parts).count() > 0);
    }

    fn write(p: *Paste) !void {
        const path = p.paths[p.at];
        const after = try p.after;
        try p.done.ensureUnusedCapacity(p.arena.allocator(), 1);
        try sidecar.setVersions(p.gpa, p.io, path, after);
        p.done.appendAssumeCapacity(.{ .path = path, .before = p.before, .after = sidecar.summary(p.gpa, p.io, path).all });
        if (after.edit()) |e| p.countPartly(e);
    }

    fn inPlace(p: *Paste, d: *Document) !void {
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        const arena = p.arena.allocator();
        try d.save(p.io);
        const before: sidecar.Saved = if (d.has_edits) try settings.dupe(arena, try d.snapshot(arena)) else .{};
        try p.done.ensureUnusedCapacity(arena, 1);
        try d.apply(p.io, p.change);
        d.commit();
        // Even if nothing changed, the picture has edits from now on.
        d.versions_changed = true;
        try d.save(p.io);
        p.done.appendAssumeCapacity(.{ .path = p.paths[p.at], .before = before, .after = sidecar.summary(p.gpa, p.io, d.path).all });
        p.countPartly(&d.edit);
    }

    /// Put the edits back. Pictures that were changed since are left alone, and
    /// counted in the result.
    pub fn undo(p: *Paste, live: ?*Document) usize {
        var kept: usize = 0;
        for (p.done.items) |it| p.restore(it, live) catch {
            kept += 1;
        };
        return kept;
    }

    fn restore(p: *Paste, it: Done, live: ?*Document) !void {
        const doc: ?*Document = if (live) |d| if (std.mem.eql(u8, d.path, it.path)) d else null else null;
        if (doc) |d| if (d.needsSaving()) return error.Changed;
        if (sidecar.summary(p.gpa, p.io, it.path).all != it.after) return error.Changed;
        if (doc) |d| try d.restore(it.before);
        errdefer if (doc) |d| {
            d.versions_changed = true; // saves what is on the screen later
        };
        try sidecar.setVersions(p.gpa, p.io, it.path, it.before);
        if (doc) |d| d.markSaved(it.before.versions.len > 0);
    }
};
