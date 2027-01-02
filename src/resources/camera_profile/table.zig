//! A table of colors with three sides, as `.cube` files and the profiles of Lightroom have.
const std = @import("std");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const matrix = @import("matrix.zig");
const Matrix = @import("matrix.zig").Matrix;
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");

/// A three-dimensional table of colors, from a file.
pub const Table = struct {
    /// Colors at even steps, blue the fastest and red the slowest.
    grid: []const [3]f32,
    n: usize,
    /// What the ends of the table stand for.
    low: [3]f32 = @splat(0),
    high: [3]f32 = @splat(1),
    /// FWG to the space the table is made in, and back.
    in: Matrix,
    out: Matrix,
    /// By the root of the light, and by the code.
    encode: Curve,
    decode: Curve,

    pub const steps = 2048;
    const Curve = [steps + 1]f32;

    /// In the order they are counted in Adobe's tables.
    pub const Primaries = enum(u32) { srgb, adobe, prophoto, p3, rec2020 };
    pub const Gamma = enum(u32) {
        linear,
        srgb,
        g1_8,
        g2_2,
        rec2020,
        /// Not one of Adobe's: what grading for video is watched with.
        video,

        fn toCode(g: Gamma, v: f32) f32 {
            return switch (g) {
                .linear => v,
                .srgb => srgb.toTone(v),
                .g1_8 => std.math.pow(f32, v, 1.0 / 1.8),
                .g2_2 => std.math.pow(f32, v, 256.0 / 563.0),
                .rec2020 => if (v < 0.018054) 4.5 * v else 1.099297 * std.math.pow(f32, v, 0.45) - 0.099297,
                .video => std.math.pow(f32, v, 1.0 / 2.4),
            };
        }
        fn toLight(g: Gamma, v: f32) f32 {
            return switch (g) {
                .linear => v,
                .srgb => srgb.toLight(v),
                .g1_8 => std.math.pow(f32, v, 1.8),
                .g2_2 => std.math.pow(f32, v, 563.0 / 256.0),
                .rec2020 => if (v < 0.081243) v / 4.5 else std.math.pow(f32, (v + 0.099297) / 1.099297, 1.0 / 0.45),
                .video => std.math.pow(f32, v, 2.4),
            };
        }
    };

    pub fn init(grid: []const [3]f32, n: usize, primaries: Primaries, gamma: Gamma) Table {
        const space = switch (primaries) {
            .srgb => color_spaces.srgb,
            .adobe => color_spaces.adobe_rgb,
            .prophoto => color_spaces.prophoto,
            .p3 => color_spaces.display_p3,
            .rec2020 => color_spaces.rec2020,
        };
        var t: Table = .{ .grid = grid, .n = n, .in = small(fwg.outOf(space)), .out = small(fwg.into(space)), .encode = undefined, .decode = undefined };
        for (&t.encode, &t.decode, 0..) |*e, *d, i| {
            const v = @as(f32, @floatFromInt(i)) / steps;
            e.* = gamma.toCode(v * v);
            d.* = gamma.toLight(v);
        }
        return t;
    }

    /// As `ColorLook` in the shader has it: the numbers, both curves, and the grid.
    pub fn forShader(t: *const Table, gpa: std.mem.Allocator) ![]f32 {
        const out = try gpa.alloc(f32, shader_head + 2 * (steps + 1) + 3 * t.grid.len);
        for (0..3) |i| {
            out[i * 4 ..][0..4].* = t.in[i] ++ .{0};
            out[12 + i * 4 ..][0..4].* = t.out[i] ++ .{0};
        }
        out[24..28].* = t.low ++ .{@as(f32, @floatFromInt(t.n))};
        out[28..32].* = t.high ++ .{0};
        @memcpy(out[shader_head..][0 .. steps + 1], &t.encode);
        @memcpy(out[shader_head + steps + 1 ..][0 .. steps + 1], &t.decode);
        @memcpy(out[shader_head + 2 * (steps + 1) ..], @as([]const f32, @ptrCast(t.grid)));
        return out;
    }
    pub const shader_head = 32;
    /// What the shader gets for no table: one of no steps.
    pub const none: [shader_head]f32 = @splat(0);

    pub fn small(m: matrices.Matrix) Matrix {
        var out: Matrix = undefined;
        for (&out, m) |*row, from| for (row, from) |*v, x| {
            v.* = @floatCast(x);
        };
        return out;
    }

    /// Linear light in FWG. What the table has no room for, such as highlights
    /// above white, keeps its distance from what it has.
    pub fn apply(t: *const Table, wide: [3]f32) [3]f32 {
        const light = matrix.times(&t.in, wide);
        var inside: [3]f32 = undefined;
        var codes: [3]f32 = undefined;
        for (&inside, &codes, light) |*i, *code, v| {
            i.* = @min(1, @max(0, v));
            code.* = at(&t.encode, @sqrt(i.*));
        }
        var done = t.look(codes);
        for (&done, light, inside) |*v, l, i| v.* = at(&t.decode, @min(1, @max(0, v.*))) + l - i;
        return matrix.times(&t.out, done);
    }

    fn at(curve: *const Curve, v: f32) f32 {
        const x = v * steps;
        const i: usize = @min(steps - 1, @as(usize, @intFromFloat(x)));
        return curve[i] + (x - @as(f32, @floatFromInt(i))) * (curve[i + 1] - curve[i]);
    }

    /// Between the four corners of a tetrahedron, one edge of which is where
    /// greys are, so that they stay as the table has them.
    pub fn look(t: *const Table, codes: [3]f32) [3]f32 {
        const strides = [3]usize{ t.n * t.n, t.n, 1 };
        var corner: usize = 0;
        var part: [3]f32 = undefined;
        for (&part, codes, t.low, t.high, strides) |*p, v, low, high, stride| {
            const x = @min(1, @max(0, (v - low) / (high - low))) * @as(f32, @floatFromInt(t.n - 1));
            const i: usize = @min(t.n - 2, @as(usize, @intFromFloat(x)));
            p.* = x - @as(f32, @floatFromInt(i));
            corner += i * stride;
        }
        // From the channel that is furthest on to the one that is least.
        var order = [3]usize{ 0, 1, 2 };
        if (part[order[0]] < part[order[1]]) std.mem.swap(usize, &order[0], &order[1]);
        if (part[order[1]] < part[order[2]]) std.mem.swap(usize, &order[1], &order[2]);
        if (part[order[0]] < part[order[1]]) std.mem.swap(usize, &order[0], &order[1]);
        var out = t.grid[corner];
        for (order) |k| {
            const next = corner + strides[k];
            for (&out, t.grid[corner], t.grid[next]) |*o, a, b| o.* += part[k] * (b - a);
            corner = next;
        }
        return out;
    }
};

pub const Error = error{ NoTable, Damaged, Unsupported, OutOfMemory };
/// Steps each way. Adobe's go up to 32, others to 65 and rarely more.
pub const most_steps = 129;
