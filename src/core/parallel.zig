//! Splits a range of rows across the CPU cores and waits for all of them.
const std = @import("std");

pub fn rows(count: usize, ctx: anytype, comptime work: fn (@TypeOf(ctx), usize, usize) void) void {
    const max_threads = 16;
    const n = @min(max_threads, @max(1, std.Thread.getCpuCount() catch 4), @max(1, count / 2));
    // Even-sized chunks keep every worker aligned to the 2x2 Bayer grid.
    const chunk = std.mem.alignForward(usize, (count + n - 1) / n, 2);
    var threads: [max_threads]?std.Thread = @splat(null);
    var start: usize = chunk;
    var i: usize = 0;
    while (start < count) : (start += chunk) {
        const end = @min(count, start + chunk);
        threads[i] = std.Thread.spawn(.{}, work, .{ ctx, start, end }) catch blk: {
            work(ctx, start, end);
            break :blk null;
        };
        i += 1;
    }
    work(ctx, 0, @min(chunk, count));
    for (threads) |t| if (t) |thread| thread.join();
}

/// As `rows`, but in many small pieces that each core takes as it gets to
/// them, so that the slower cores of a Mac don't hold the others up. Only for
/// work whose rows come out the same however they are split.
pub fn balanced(count: usize, ctx: anytype, comptime work: fn (@TypeOf(ctx), usize, usize) void) void {
    const max_threads = 16;
    const n: usize = @min(max_threads, @max(1, std.Thread.getCpuCount() catch 4), @max(1, count / 2));
    const step = std.mem.alignForward(usize, @max(2, count / (n * 8)), 2);
    var next: std.atomic.Value(usize) = .init(0);
    const Worker = struct {
        fn go(c: @TypeOf(ctx), at: *std.atomic.Value(usize), total: usize, size: usize) void {
            while (true) {
                const start = at.fetchAdd(size, .monotonic);
                if (start >= total) return;
                work(c, start, @min(total, start + size));
            }
        }
    };
    var threads: [max_threads]?std.Thread = @splat(null);
    for (threads[1..n]) |*t| t.* = std.Thread.spawn(.{}, Worker.go, .{ ctx, &next, count, step }) catch null;
    Worker.go(ctx, &next, count, step);
    for (threads) |t| if (t) |thread| thread.join();
}

test "balanced does every row once" {
    var seen: [1001]std.atomic.Value(u8) = @splat(.init(0));
    const Mark = struct {
        fn run(s: *[1001]std.atomic.Value(u8), y0: usize, y1: usize) void {
            for (s[y0..y1]) |*v| _ = v.fetchAdd(1, .monotonic);
        }
    };
    balanced(seen.len, &seen, Mark.run);
    for (seen) |v| try std.testing.expectEqual(1, v.load(.monotonic));
}
