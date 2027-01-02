//! Values between the pixels of a picture that is moved, turned, or made larger or smaller.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// Catmull and Rom's, made wider where the picture becomes smaller.
pub const Taps = struct {
    /// Rounded up to whole `lanes`; the ones beyond are 0.
    n: usize,
    /// From the one before the place to the first.
    back: isize,
    table: []f32,

    const lanes = 8;
    const V = @Vector(lanes, f32);
    const phases = 256;

    pub fn init(gpa: Allocator, step_: f64) !Taps {
        const step = @max(1, step_);
        const reach: usize = @intFromFloat(@ceil(2 * step));
        const n = std.mem.alignForward(usize, 2 * reach, lanes);
        const table = try gpa.alloc(f32, n * (phases + 1));
        for (0..phases + 1) |phase| {
            const at = @as(f64, @floatFromInt(phase)) / phases;
            var sum: f64 = 0;
            for (0..n) |i| sum += kernel((@as(f64, @floatFromInt(i)) - @as(f64, @floatFromInt(reach - 1)) - at) / step);
            for (table[phase * n ..][0..n], 0..) |*t, i| {
                t.* = @floatCast(kernel((@as(f64, @floatFromInt(i)) - @as(f64, @floatFromInt(reach - 1)) - at) / step) / sum);
            }
        }
        return .{ .n = n, .back = @intCast(reach - 1), .table = table };
    }
    pub fn deinit(t: Taps, gpa: Allocator) void {
        gpa.free(t.table);
    }

    fn kernel(x_: f64) f64 {
        const x = @abs(x_);
        if (x >= 2) return 0;
        return if (x < 1) (1.5 * x - 2.5) * x * x + 1 else ((-0.5 * x + 2.5) * x - 4) * x + 2;
    }

    pub const At = struct { from: isize, weights: []const f32 };
    pub fn of(t: *const Taps, v: f64) At {
        const whole = @floor(v);
        const phase: usize = @intFromFloat(@round((v - whole) * phases));
        return .{ .from = @as(isize, @intFromFloat(whole)) - t.back, .weights = t.table[phase * t.n ..][0..t.n] };
    }

    /// What a plane of `w` times `h` has there. It goes on past its edges as they are.
    pub fn sample(t: *const Taps, plane: []const f16, w: usize, h: usize, tx: At, ty: At) f32 {
        const n = t.n;
        const inside = tx.from >= 0 and @as(usize, @intCast(tx.from)) + n <= w;
        var sum: V = @splat(0);
        var low: V = @splat(std.math.inf(f32));
        var high: V = @splat(-std.math.inf(f32));
        for (ty.weights, 0..) |wy, i| {
            if (wy == 0) continue;
            const y: usize = @intCast(std.math.clamp(ty.from + @as(isize, @intCast(i)), 0, @as(isize, @intCast(h - 1))));
            const line = plane[y * w ..][0..w];
            var k: usize = 0;
            while (k < n) : (k += lanes) {
                const wx: V = tx.weights[k..][0..lanes].*;
                var v: @Vector(lanes, f16) = undefined;
                if (inside) {
                    v = line[@as(usize, @intCast(tx.from)) + k ..][0..lanes].*;
                } else inline for (0..lanes) |lane| {
                    v[lane] = line[@intCast(std.math.clamp(tx.from + @as(isize, @intCast(k + lane)), 0, @as(isize, @intCast(w - 1))))];
                }
                const f: V = @floatCast(v);
                sum = @mulAdd(V, wx * @as(V, @splat(wy)), f, sum);
                const used = wx != @as(V, @splat(0));
                low = @select(f32, used, @min(low, f), low);
                high = @select(f32, used, @max(high, f), high);
            }
        }
        // No halos around what is very light, where light rings more than the eye forgives.
        return std.math.clamp(@reduce(.Add, sum), @reduce(.Min, low), @reduce(.Max, high));
    }
};
