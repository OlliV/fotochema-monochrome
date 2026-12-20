//! Pasting settings onto several pictures that are not open.
//!
//! One after the other: a worker thread reads the RAW, because what is not
//! pasted may have to be measured first, and the main thread writes the
//! sidecar. So nothing is written while the interface is in the middle of
//! rating or opening the same picture.
const std = @import("std");
const c = @import("c");
const settings = @import("settings.zig");
const sidecar = @import("sidecar.zig");
const Clip = @import("clipboard.zig").Clip;
const Defaults = @import("lens/default.zig").Defaults;
const Document = @import("document.zig").Document;
const Edit = @import("document.zig").Edit;

/// What a picture was like before, to be able to undo it.
const Done = struct {
    path: [:0]const u8,
    before: ?Edit,
    /// Identifies the edits that were written.
    after: u64,
};

pub const Paste = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    lenses: ?*Defaults,
    /// Holds everything below. The worker uses it only while it runs.
    arena: std.heap.ArenaAllocator,
    paths: []const [:0]const u8,
    from: Edit,
    parts: settings.Set,

    at: usize = 0,
    cancel: bool = false,
    failed: usize = 0,
    first_failed: usize = 0,
    done: std.ArrayList(Done) = .empty,

    thread: ?std.Thread = null,
    finished: std.atomic.Value(bool) = .init(false),
    // From the worker.
    before: ?Edit = null,
    after: anyerror!Edit = error.NotRead,
    /// Identifies the saved edits it started from.
    stamp: u64 = 0,

    pub fn create(gpa: std.mem.Allocator, io: std.Io, clip: *const Clip, paths: []const [:0]u8, lenses: ?*Defaults) !*Paste {
        const p = try gpa.create(Paste);
        p.* = .{ .gpa = gpa, .io = io, .lenses = lenses, .arena = .init(gpa), .paths = undefined, .from = undefined, .parts = clip.parts };
        errdefer p.destroy();
        const arena = p.arena.allocator();
        p.from = try settings.dupe(arena, clip.edit);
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
        return std.fmt.bufPrint(buf, "Pasting {d} of {d} · {s}", .{ i + 1, p.paths.len, std.fs.path.basename(p.paths[i]) }) catch "Pasting…";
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
                if (p.isLive(live) or sidecar.summary(p.gpa, p.io, p.paths[p.at]).edits != p.stamp) continue;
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

    fn read(p: *Paste) !Edit {
        const path = p.paths[p.at];
        const arena = p.arena.allocator();
        p.stamp = sidecar.summary(p.gpa, p.io, path).edits;
        var err: [256]u8 = undefined;
        const d = try Document.open(p.gpa, p.io, path, p.lenses, &err);
        defer d.close();
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        p.before = if (p.stamp == 0) null else try settings.dupe(arena, d.edit);
        try d.paste(p.io, &p.from, p.parts);
        return settings.dupe(arena, d.edit);
    }

    fn write(p: *Paste) !void {
        const path = p.paths[p.at];
        const edit = try p.after;
        try p.done.ensureUnusedCapacity(p.arena.allocator(), 1);
        try sidecar.setEdit(p.gpa, p.io, path, edit);
        p.done.appendAssumeCapacity(.{ .path = path, .before = p.before, .after = sidecar.summary(p.gpa, p.io, path).edits });
    }

    fn inPlace(p: *Paste, d: *Document) !void {
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        const arena = p.arena.allocator();
        try d.save(p.io);
        const had = sidecar.summary(p.gpa, p.io, d.path).edits != 0;
        const before: ?Edit = if (had) try settings.dupe(arena, d.edit) else null;
        try p.done.ensureUnusedCapacity(arena, 1);
        try d.paste(p.io, &p.from, p.parts);
        d.commit();
        try d.save(p.io);
        p.done.appendAssumeCapacity(.{ .path = p.paths[p.at], .before = before, .after = sidecar.summary(p.gpa, p.io, d.path).edits });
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
        if (sidecar.summary(p.gpa, p.io, it.path).edits != it.after) return error.Changed;
        const back: ?Edit = if (doc) |d| if (it.before) |e| try settings.dupe(d.arena.allocator(), e) else d.initial else null;
        try sidecar.setEdit(p.gpa, p.io, it.path, it.before);
        const d = doc orelse return;
        d.edit = back.?;
        d.commit();
        d.saved = d.edit;
    }
};
