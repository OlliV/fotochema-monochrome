//! The tables that the finish of a picture in color is baked into, for the shader and the
//! scopes.
const std = @import("std");
const srgb = @import("../../core/color_science/srgb.zig");
const simd = @import("../../core/simd.zig");
const parallel = @import("../../core/parallel.zig");
const Finish = @import("finish.zig").Finish;

/// `Finish.finished` as a table for each channel, for the shader as well. By the
/// root of the light, as dark tones need the finest steps.
pub const Curves = struct {
    channels: [3][size + 1]f32,

    pub const size = 4096;
    pub const floats = 3 * (size + 1);
    comptime {
        std.debug.assert(@sizeOf(Curves) == floats * @sizeOf(f32));
    }

    /// The root of the brightest light in the tables. Film has none above 1.
    /// Digital pictures keep four stops above white, to get back with *Exposure*.
    pub fn reachOf(f: *const Finish) f32 {
        return if (f.film != null) 1 else 4;
    }

    /// Tables are made in this many parts, on several cores.
    pub const parts = 16;

    /// That of the picture, then those of the masks.
    pub fn bakeAll(out: []Curves, f: *const Finish) void {
        const Work = struct {
            f: *const Finish,
            out: []Curves,
            fn rows(b: @This(), from: usize, to: usize) void {
                for (from..to) |i| b.out[i / parts].bakePart(b.f, i / parts, i % parts);
            }
        };
        parallel.balanced(out.len * parts, Work{ .f = f, .out = out }, Work.rows);
    }

    pub fn bakeOne(out: *Curves, f: *const Finish, i: usize) void {
        for (0..parts) |part| out.bakePart(f, i, part);
    }

    /// Of the one for the picture, if `i` is 0, or for the mask before that. Those of
    /// masks have tones rather than light, as that is what is added up.
    pub fn bakePart(out: *Curves, f: *const Finish, i: usize, part: usize) void {
        const own = if (i == 0) f.* else f.masked(&f.masks[i - 1]);
        const reach = reachOf(f);
        for (part * (size + 1) / parts..(part + 1) * (size + 1) / parts) |k| {
            const root = @as(f32, @floatFromInt(k)) / size * reach;
            for (&out.channels, own.finished(@splat(root * root))) |*table, v| table[k] = if (i == 0) v else srgb.toTone(v);
        }
    }

    /// The same for HDR, which the shader needs as well if `f.hdr_stops` isn't 0. Of a
    /// color negative it is how many stops brighter each color gets, and only the first counts.
    pub fn bakeAbove(out: *Curves, f: *const Finish, i: usize) void {
        if (f.shine) |*s| {
            for (0..size + 1) |k| {
                const root = @as(f32, @floatFromInt(k)) / size * reachOf(f);
                for (&out.channels, s.each(&f.film.?, @splat(root * root))) |*table, v| table[k] = v;
            }
            return;
        }
        const own = if (i == 0) f.* else f.masked(&f.masks[i - 1]);
        const reach = reachOf(f);
        for (0..size + 1) |k| {
            const root = @as(f32, @floatFromInt(k)) / size * reach;
            for (&out.channels, own.finishedAbove(@splat(root * root))) |*table, v| table[k] = if (i == 0) v else srgb.toTone(v);
        }
    }

    /// As `apply`.
    pub fn lanes(t: *const Curves, wide: [3]simd.F, reach: f32) [3]simd.F {
        var out = wide;
        for (&out, &t.channels) |*v, *table| v.* = atLanes(table, @min(simd.splat(1), @sqrt(@max(simd.splat(0), v.*)) / simd.splat(reach)));
        return out;
    }

    pub fn apply(t: *const Curves, wide: [3]f32, reach: f32) [3]f32 {
        var out = wide;
        for (&out, &t.channels) |*v, *table| v.* = at(table, @min(1, @sqrt(@max(0, v.*)) / reach));
        return out;
    }
};

/// The value at `x`, 0 to 1, of a table over that.
pub fn at(table: anytype, x: f32) f32 {
    const size = table.len - 1;
    const f = x * @as(f32, @floatFromInt(size));
    const i: usize = @min(size - 1, @as(usize, @intFromFloat(f)));
    return table[i] + (f - @as(f32, @floatFromInt(i))) * (table[i + 1] - table[i]);
}

/// As `at`, for several.
pub fn atLanes(table: []const f32, x: simd.F) simd.F {
    const f = x * simd.splat(@floatFromInt(table.len - 1));
    const i = @min(@as(simd.U, @splat(@intCast(table.len - 2))), @as(simd.U, @intFromFloat(f)));
    const a = simd.gather(f32, table, i);
    return a + (f - @as(simd.F, @floatFromInt(i))) * (simd.gather(f32, table, i + @as(simd.U, @splat(1))) - a);
}
