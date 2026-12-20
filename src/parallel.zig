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
