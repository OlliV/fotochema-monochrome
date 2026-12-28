//! Telling how far something has got that goes on in another thread, and stopping it.
const std = @import("std");

/// How far a search has got, for others to see while it goes on, and to stop it.
pub const Progress = struct {
    stopped: std.atomic.Value(bool) = .init(false),
    /// Thousandths of all of it.
    part: std.atomic.Value(u32) = .init(0),
    /// What the present stage adds to that. Only changed between stages.
    from: u32 = 0,
    to: u32 = 0,
    count: usize = 1,
    done: std.atomic.Value(usize) = .init(0),

    pub fn stop(p: *Progress) void {
        p.stopped.store(true, .monotonic);
    }
    pub fn share(p: *const Progress) f32 {
        return @as(f32, @floatFromInt(p.part.load(.monotonic))) / 1000;
    }
    /// Begin a stage of `count` pieces, after which it has got to `to`.
    pub fn stage(p: *Progress, to: u32, count: usize) error{Stopped}!void {
        if (p.stopped.load(.monotonic)) return error.Stopped;
        p.from = p.to;
        p.to = to;
        p.count = @max(1, count);
        p.done.store(0, .monotonic);
        p.part.store(p.from, .monotonic);
    }
    /// Before each piece, on any thread. Returns whether to go on with it.
    pub fn next(p: *Progress) bool {
        if (p.stopped.load(.monotonic)) return false;
        const before = @min(p.count, p.done.fetchAdd(1, .monotonic));
        _ = p.part.fetchMax(p.from + @as(u32, @intCast(@as(u64, p.to - p.from) * before / p.count)), .monotonic);
        return true;
    }
};
