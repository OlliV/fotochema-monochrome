//! Making one picture of several that overlap, in the background.
const std = @import("std");
const c = @import("c");
const stitcher = @import("../output/stitch/stitch.zig");
const App = @import("app.zig").App;
const Progress = @import("../core/progress.zig").Progress;
const Start = @import("../document/edits/start.zig").Start;

pub const Stitching = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    thread: std.Thread,
    /// Keeps what is in `result`.
    arena: std.heap.ArenaAllocator,
    /// The caller's, to free when done.
    paths: [][:0]u8,
    options: stitcher.Options,
    first: *Start,
    progress: Progress = .{},
    done: std.atomic.Value(bool) = .init(false),
    // Valid once `done`.
    result: anyerror!stitcher.Result = error.Stopped,
    reason: stitcher.Reason = .{},

    fn run(j: *Stitching) void {
        j.result = stitcher.run(j.arena.allocator(), j.gpa, j.io, j.paths, j.options, j.first, &j.progress, &j.reason);
        j.done.store(true, .release);
        c.fc_wake();
    }

    pub fn status(j: *const Stitching, buf: []u8) []const u8 {
        // As the stages of `stitch.zig` and how far they get.
        const part = j.progress.part.load(.monotonic);
        const what = if (part < 450) "reading" else if (part < 560) "finding where they belong" else if (part < 900) "putting them together" else "writing";
        return std.fmt.bufPrint(buf, "Stitching {d} pictures · {s}", .{ j.paths.len, what }) catch "Stitching…";
    }
};

/// Ask how much of it to keep, which the pictures don't say.
pub fn askStitch(a: *App) void {
    if (!a.inGrid() or a.browser.picked() < 2) return a.notify("Select the pictures to stitch in the grid", .{});
    var buf: [96]u8 = undefined;
    const title = std.fmt.bufPrintSentinel(&buf, "Stitch {d} pictures into one?", .{a.browser.picked()}, 0) catch return;
    c.fc_choose(title.ptr, "For pictures taken by turning the camera, or by moving its back behind a lens that stays where it is. The result is a new DNG next to them, to be edited like a RAW. Of their edits only the flat fields are used, and lens correction if the camera was turned. The outline is rarely straight: keep the largest rectangle inside it, or everything, with black around it.", c.FC_CMD_STITCH_KEEP, "Rectangle", "rectangle", "Everything", "everything");
}

pub fn stitch(a: *App, everything: bool) void {
    if (a.pasting != null or a.batch != null or a.exporting != null or a.stitching != null) return a.notify("Wait until the files have been read or written", .{});
    if (!a.inGrid() or a.browser.picked() < 2) return a.notify("Select the pictures to stitch in the grid", .{});
    a.save();
    const paths = a.targets() catch return;
    start(a, paths, everything) catch {
        a.freePaths(paths);
        a.notify("Stitching could not start", .{});
    };
}

fn start(a: *App, paths: [][:0]u8, everything: bool) !void {
    const j = try a.gpa.create(Stitching);
    errdefer a.gpa.destroy(j);
    j.* = .{
        .gpa = a.gpa,
        .io = a.io,
        .thread = undefined,
        .arena = .init(a.gpa),
        .paths = paths,
        // Larger ones would be made smaller each time they are opened.
        .options = .{ .everything = everything, .limits = .{ .side = c.FC_MOST_SIDE } },
        .first = &a.start,
    };
    j.thread = try std.Thread.spawn(.{}, Stitching.run, .{j});
    a.stitching = j;
    a.notice[0] = 0;
}

pub fn finishStitching(a: *App) void {
    const j = a.stitching orelse return;
    j.thread.join();
    a.stitching = null;
    defer {
        a.freePaths(j.paths);
        j.arena.deinit();
        a.gpa.destroy(j);
    }
    const r = j.result catch |e| return switch (e) {
        error.Stopped => a.notify("Stitching was stopped", .{}),
        error.Impossible => a.notify("{s}", .{j.reason.text}),
        error.OutOfMemory => a.notify("There isn't enough memory to stitch these", .{}),
        error.NoSpaceLeft => a.notify("There isn't enough space on the disk", .{}),
        error.FileTooBig => a.notify("The stitched picture is too large for a DNG", .{}),
        else => a.notify("The pictures couldn't be stitched: {s}", .{@errorName(e)}),
    };
    a.browser.refresh();
    var smaller: [64]u8 = undefined;
    const size = if (r.w == r.ideal[0]) "" else std.fmt.bufPrint(&smaller, ", made smaller from {d} × {d}", .{ r.ideal[0], r.ideal[1] }) catch "";
    a.notify("Stitched {d} pictures into {s}: {d} × {d}{s}. The {s}. They fit to {d:.1} pixels", .{ j.paths.len, std.fs.path.basename(r.path), r.w, r.h, size, if (r.turned_camera) "camera was turned" else "back was moved", r.apart });
}

/// Nothing is written then.
pub fn stopStitching(a: *App) void {
    const j = a.stitching orelse return;
    j.progress.stop();
    a.finishStitching();
}
