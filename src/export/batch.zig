//! Exporting several pictures, one after the other, on a worker thread.
const std = @import("std");
const c = @import("c");
const exporter = @import("export.zig");
const naming = @import("naming.zig");
const Start = @import("../edits/start.zig").Start;
const Document = @import("../document.zig").Document;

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
            if (b.one(path, i + 1, &taken)) |wrote| {
                if (wrote) b.written += 1 else b.skipped += 1;
            } else |_| {
                if (b.failed == 0) b.first_failed = i;
                b.failed += 1;
            }
        }
        b.done.store(true, .release);
        c.fc_wake();
    }

    /// False if it was skipped.
    fn one(b: *Batch, path: []const u8, seq: usize, taken: *naming.Taken) !bool {
        var err: [256]u8 = undefined;
        const d = try Document.openToRender(b.gpa, b.io, path, b.first, &err);
        defer d.close();
        // Better to stop here than to export a picture without its edits.
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        var buf: [4096]u8 = undefined;
        const to = try target(&buf, b.io, d, b.options, b.folder, seq, taken) orelse return false;
        _ = try exporter.run(b.gpa, b.io, &d.source, d.edit, to, b.options);
        if (b.first_written[0] == 0) _ = std.fmt.bufPrintSentinel(&b.first_written, "{s}", .{to}, 0) catch {};
        return true;
    }
};

/// The file to export the open version of `d` to, or null to leave it out.
/// `chosen` is the folder asked for after the options. Makes the subfolder.
pub fn target(buf: []u8, io: std.Io, d: *const Document, o: exporter.Options, chosen: []const u8, seq: usize, taken: ?*naming.Taken) !?[:0]const u8 {
    var dir_buf: [4096]u8 = undefined;
    const dir = try naming.folder(&dir_buf, o.place, o.folder.slice(), if (o.in_subfolder) o.subfolder.slice() else null, d.path, chosen);
    try std.Io.Dir.cwd().createDirPath(io, dir);
    var name_buf: [256]u8 = undefined;
    const name = try naming.fileName(&name_buf, o.pattern.slice(), picture(d, seq));
    return naming.destination(buf, io, dir, name, o.format.extension(), o.existing, taken);
}

pub fn picture(d: *const Document, seq: usize) naming.Picture {
    return .{ .path = d.path, .info = &d.edit.info, .version = d.version().number, .versions = d.versions.items.len, .seq = seq };
}
