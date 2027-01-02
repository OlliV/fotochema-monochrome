//! The small copy of a scan that measurements are made on.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");

/// Box-averaged small copy used by the scopes and automatic analysis.
pub const Proxy = struct {
    pub const factor = 8;
    w: usize,
    h: usize,
    data: []f32,

    pub fn init(gpa: std.mem.Allocator, width: usize, height: usize) !Proxy {
        const w = @max(1, width / factor);
        const h = @max(1, height / factor);
        return .{ .w = w, .h = h, .data = try gpa.alloc(f32, w * h) };
    }

    pub fn deinit(p: *Proxy, gpa: std.mem.Allocator) void {
        gpa.free(p.data);
    }

    /// Bring the part made from these rows up to date.
    pub fn update(p: *Proxy, full: []const f16, width: usize, from: usize, to: usize) void {
        const first = @min(p.h, from / factor);
        const last = @min(p.h, (to + factor - 1) / factor);
        if (first >= last) return;
        const Ctx = struct {
            p: *Proxy,
            full: []const f16,
            width: usize,
            first: usize,
            fn run(ctx: @This(), y0: usize, y1: usize) void {
                for (ctx.first + y0..ctx.first + y1) |y| for (0..ctx.p.w) |x| {
                    var sum: f32 = 0;
                    for (0..factor) |dy| {
                        const line = ctx.full[(y * factor + dy) * ctx.width + x * factor ..][0..factor];
                        const v: @Vector(factor, f16) = line.*;
                        sum += @reduce(.Add, @as(@Vector(factor, f32), @floatCast(v)));
                    }
                    ctx.p.data[y * ctx.p.w + x] = sum / (factor * factor);
                };
            }
        };
        parallel.rows(last - first, Ctx{ .p = p, .full = full, .width = width, .first = first }, Ctx.run);
    }

    /// Nearest sample at a position in full-resolution source pixels.
    pub fn sample(p: *const Proxy, x: f32, y: f32) ?f32 {
        const i = p.index(x, y) orelse return null;
        return p.data[i];
    }

    pub fn index(p: *const Proxy, x: f32, y: f32) ?usize {
        if (x < 0 or y < 0) return null;
        const ix: usize = @intFromFloat(x / factor);
        const iy: usize = @intFromFloat(y / factor);
        if (ix >= p.w or iy >= p.h) return null;
        return iy * p.w + ix;
    }
};
