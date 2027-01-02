//! Exporting several pictures, one after the other, on a worker thread.
const std = @import("std");
const c = @import("c");
const exporter = @import("export.zig");
const naming = @import("naming.zig");
const Start = @import("../../document/edits/start.zig").Start;
const finder = @import("../../pipeline/smart_looks/finder.zig");
const Document = @import("../../document/document.zig").Document;

pub const Batch = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    thread: std.Thread,
    /// The caller's, to free when done.
    paths: [][:0]u8,
    /// The one asked for after the options, or empty.
    folder: []u8,
    options: exporter.Options,
    first: ?*Start,

    /// The one being worked on.
    at: std.atomic.Value(usize) = .init(0),
    cancel: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    /// Set when the worker waits for `answer`, about the file `asked`.
    asking: std.atomic.Value(bool) = .init(false),
    asked: [4096]u8 = @splat(0),
    /// Whether pictures are left that the answer could count for as well.
    asked_more: bool = false,
    replied: std.Io.Event = .unset,
    reply: naming.Existing = .skip,
    reply_all: bool = false,
    // Valid once `done`.
    written: usize = 0,
    /// Left alone because a file of that name was there.
    skipped: usize = 0,
    failed: usize = 0,
    /// Where the first one went.
    first_written: [4096]u8 = @splat(0),
    first_failed: usize = 0,

    pub fn start(gpa: std.mem.Allocator, io: std.Io, paths: [][:0]u8, folder: []const u8, options: exporter.Options, first: ?*Start) !*Batch {
        const b = try gpa.create(Batch);
        errdefer gpa.destroy(b);
        const copy = try gpa.dupe(u8, folder);
        errdefer gpa.free(copy);
        b.* = .{ .gpa = gpa, .io = io, .thread = undefined, .paths = paths, .folder = copy, .options = options, .first = first };
        b.thread = try std.Thread.spawn(.{}, run, .{b});
        return b;
    }

    pub fn destroy(b: *Batch) void {
        b.gpa.free(b.folder);
        b.gpa.destroy(b);
    }

    /// Finishes the picture being written, and no more.
    pub fn stop(b: *Batch) void {
        b.cancel.store(true, .release);
        b.replied.set(b.io);
    }

    /// What to do about the file `asked`, and with `all` about later ones too.
    pub fn answer(b: *Batch, existing: naming.Existing, all: bool) void {
        b.reply = existing;
        b.reply_all = all;
        b.replied.set(b.io);
    }

    /// Waits for the answer. Null if the export was stopped instead.
    fn ask(b: *Batch, path: []const u8, more: bool) ?naming.Existing {
        b.replied.reset();
        // Stopped before the reset, which would have been missed.
        if (b.cancel.load(.acquire)) return null;
        _ = std.fmt.bufPrintSentinel(&b.asked, "{s}", .{path}, 0) catch return null;
        b.asked_more = more;
        b.asking.store(true, .release);
        c.fc_wake();
        b.replied.waitUncancelable(b.io);
        if (b.cancel.load(.acquire)) return null;
        if (b.reply_all) b.options.existing = b.reply;
        return b.reply;
    }

    pub fn status(b: *const Batch, buf: []u8) []const u8 {
        const i = @min(b.at.load(.acquire), b.paths.len - 1);
        return std.fmt.bufPrint(buf, "Exporting {d} of {d} · {s}", .{ i + 1, b.paths.len, std.fs.path.basename(b.paths[i]) }) catch "Exporting…";
    }

    fn run(b: *Batch) void {
        var taken: naming.Taken = .{ .gpa = b.gpa };
        defer taken.deinit();
        for (b.paths, 0..) |path, i| {
            if (b.cancel.load(.acquire)) break;
            b.at.store(i, .release);
            c.fc_wake();
            if (b.one(path, i + 1, &taken)) |result| switch (result) {
                .written => b.written += 1,
                .skipped => b.skipped += 1,
                .stopped => break,
            } else |_| {
                if (b.failed == 0) b.first_failed = i;
                b.failed += 1;
            }
        }
        b.done.store(true, .release);
        c.fc_wake();
    }

    const Result = enum { written, skipped, stopped };

    fn one(b: *Batch, path: []const u8, seq: usize, taken: *naming.Taken) !Result {
        var err: [256]u8 = undefined;
        const d = try Document.openToRender(b.gpa, b.io, path, b.first, &err);
        defer d.close();
        // Better to stop here than to export a picture without its edits.
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        var buf: [4096]u8 = undefined;
        const found = target(&buf, b.io, d, b.options, b.folder, seq, taken, b.paths) catch |e| blk: {
            if (e != error.Exists) return e;
            var o = b.options;
            o.existing = b.ask(std.mem.sliceTo(&buf, 0), seq < b.paths.len) orelse return .stopped;
            break :blk try target(&buf, b.io, d, o, b.folder, seq, taken, b.paths);
        };
        const to = found orelse return .skipped;
        try finder.settle(b.gpa, d);
        d.dropDrawing();
        _ = try exporter.run(b.gpa, b.io, &d.source, d.edit, to, b.options);
        if (b.first_written[0] == 0) _ = std.fmt.bufPrintSentinel(&b.first_written, "{s}", .{to}, 0) catch {};
        return .written;
    }
};

/// The file to export the open version of `d` to, or null to leave it out.
/// `chosen` is the folder asked for after the options. Makes the subfolder. None of
/// `pictures`, all that are being exported, is ever replaced.
/// `error.Exists` as from `naming.destination`.
pub fn target(buf: []u8, io: std.Io, d: *const Document, o: exporter.Options, chosen: []const u8, seq: usize, taken: ?*naming.Taken, pictures: []const [:0]const u8) !?[:0]const u8 {
    var dir_buf: [4096]u8 = undefined;
    const dir = try naming.folder(&dir_buf, o.place, o.folder.slice(), if (o.in_subfolder) o.subfolder.slice() else null, d.path, chosen);
    try std.Io.Dir.cwd().createDirPath(io, dir);
    var name_buf: [256]u8 = undefined;
    const name = try naming.fileName(&name_buf, o.pattern.slice(), picture(d, seq));
    return naming.destination(buf, io, dir, name, o.format.extension(), o.existing, taken, pictures);
}

pub fn picture(d: *const Document, seq: usize) naming.Picture {
    return .{ .path = d.path, .info = &d.edit.info, .version = d.version().number, .versions = d.versions.items.len, .seq = seq };
}
