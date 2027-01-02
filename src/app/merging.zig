//! Making one picture of several in the background: stitched side by side, or stacked for focus.
const std = @import("std");
const c = @import("c");
const stacker = @import("../output/stack/stack.zig");
const stitcher = @import("../output/stitch/stitch.zig");
const App = @import("app.zig").App;
const Progress = @import("../core/progress.zig").Progress;
const Start = @import("../document/edits/start.zig").Start;

/// What is to come of them.
const Task = union(enum) { stitch: stitcher.Options, stack };

const Result = union(enum) { stitch: stitcher.Result, stack: stacker.Result };

pub const Merging = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    thread: std.Thread,
    /// Keeps what is in `result`.
    arena: std.heap.ArenaAllocator,
    /// The caller's, to free when done.
    paths: [][:0]u8,
    task: Task,
    first: *Start,
    progress: Progress = .{},
    done: std.atomic.Value(bool) = .init(false),
    // Valid once `done`.
    result: anyerror!Result = error.Stopped,
    reason: stitcher.Reason = .{},

    fn run(j: *Merging) void {
        j.result = j.make();
        j.done.store(true, .release);
        c.fc_wake();
    }

    fn make(j: *Merging) !Result {
        const arena = j.arena.allocator();
        return switch (j.task) {
            .stitch => |options| .{ .stitch = try stitcher.run(arena, j.gpa, j.io, j.paths, options, j.first, &j.progress, &j.reason) },
            .stack => .{ .stack = try stacker.run(arena, j.gpa, j.io, j.paths, j.first, &j.progress, &j.reason) },
        };
    }

    /// At the start of a sentence, for what it does, and for what has been done.
    fn doing(j: *const Merging) []const u8 {
        return if (j.task == .stitch) "Stitching" else "Stacking";
    }
    fn did(j: *const Merging) []const u8 {
        return if (j.task == .stitch) "stitched" else "stacked";
    }

    pub fn status(j: *const Merging, buf: []u8) []const u8 {
        // As the stages of `stitch.zig` and `stack.zig` and how far they get.
        const part = j.progress.part.load(.monotonic);
        const ends: [3]u32 = if (j.task == .stitch) .{ 450, 560, 900 } else .{ stacker.stages.read, stacker.stages.placed, stacker.stages.fused };
        const what = if (part < ends[0]) "reading" else if (part < ends[1]) "finding where they belong" else if (part < ends[2]) "putting them together" else "writing";
        return std.fmt.bufPrint(buf, "{s} {d} pictures · {s}", .{ j.doing(), j.paths.len, what }) catch "Working…";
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
    // Larger ones would be made smaller each time they are opened.
    merge(a, .{ .stitch = .{ .everything = everything, .limits = .{ .side = c.FC_MOST_SIDE } } });
}

/// There is nothing to ask: no file is replaced, and the pictures say the rest.
pub fn stackFocus(a: *App) void {
    merge(a, .stack);
}

fn merge(a: *App, task: Task) void {
    if (a.pasting != null or a.batch != null or a.exporting != null or a.merging != null) return a.notify("Wait until the files have been read or written", .{});
    if (!a.inGrid() or a.browser.picked() < 2) return a.notify("Select the pictures to {s} in the grid", .{@tagName(task)});
    a.save();
    const paths = a.targets() catch return;
    start(a, paths, task) catch {
        a.freePaths(paths);
        a.notify("There isn't enough memory to start", .{});
    };
}

fn start(a: *App, paths: [][:0]u8, task: Task) !void {
    const j = try a.gpa.create(Merging);
    errdefer a.gpa.destroy(j);
    j.* = .{
        .gpa = a.gpa,
        .io = a.io,
        .thread = undefined,
        .arena = .init(a.gpa),
        .paths = paths,
        .task = task,
        .first = &a.start,
    };
    j.thread = try std.Thread.spawn(.{}, Merging.run, .{j});
    a.merging = j;
    a.notice[0] = 0;
}

pub fn finishMerging(a: *App) void {
    const j = a.merging orelse return;
    j.thread.join();
    a.merging = null;
    defer {
        a.freePaths(j.paths);
        j.arena.deinit();
        a.gpa.destroy(j);
    }
    const result = j.result catch |e| return switch (e) {
        error.Stopped => a.notify("{s} was stopped", .{j.doing()}),
        error.Impossible => a.notify("{s}", .{j.reason.text}),
        error.OutOfMemory => a.notify("There isn't enough memory for these pictures", .{}),
        error.NoSpaceLeft => a.notify("There isn't enough space on the disk", .{}),
        error.FileTooBig => a.notify("The {s} picture is too large for a DNG", .{j.did()}),
        else => a.notify("The pictures couldn't be {s}: {s}", .{ j.did(), @errorName(e) }),
    };
    a.browser.refresh();
    switch (result) {
        .stitch => |r| {
            var smaller: [64]u8 = undefined;
            const size = if (r.w == r.ideal[0]) "" else std.fmt.bufPrint(&smaller, ", made smaller from {d} × {d}", .{ r.ideal[0], r.ideal[1] }) catch "";
            a.notify("Stitched {d} pictures into {s}: {d} × {d}{s}. The {s}. They fit to {d:.1} pixels", .{ j.paths.len, std.fs.path.basename(r.path), r.w, r.h, size, if (r.turned_camera) "camera was turned" else "back was moved", r.apart });
        },
        .stack => |r| {
            var without: [120]u8 = undefined;
            const left = if (r.left_out.len == 0) "" else std.fmt.bufPrint(&without, ". Left out, as they don't fit: {s}", .{r.left_out}) catch ". Some don't fit and were left out";
            a.notify("Stacked {d} pictures into {s}. They fit to {d:.1} pixels{s}", .{ r.used, std.fs.path.basename(r.path), r.apart, left });
        },
    }
}

/// Nothing is written then.
pub fn stopMerging(a: *App) void {
    const j = a.merging orelse return;
    j.progress.stop();
    a.finishMerging();
}
