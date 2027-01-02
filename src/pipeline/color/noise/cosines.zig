//! The cosine transform of blocks of eight by eight, several at once.
const std = @import("std");
const simd = @import("../../../core/simd.zig");
const F = simd.F;

/// Cells along each side of a block.
pub const side = 8;
pub const Block = [side]F;

/// Cosine transform of the columns of a block, scaled so that noise stays as it is.
inline fn cosines(b: *Block) void {
    const s = simd.splat;
    const a0 = b[0] + b[7];
    const a7 = b[0] - b[7];
    const a1 = b[1] + b[6];
    const a6 = b[1] - b[6];
    const a2 = b[2] + b[5];
    const a5 = b[2] - b[5];
    const a3 = b[3] + b[4];
    const a4 = b[3] - b[4];
    const e0 = a0 + a3;
    const e3 = a0 - a3;
    const e1 = a1 + a2;
    const e2 = a1 - a2;
    b[0] = (e0 + e1) * s(c4);
    b[4] = (e0 - e1) * s(c4);
    b[2] = e3 * s(c2) + e2 * s(c6);
    b[6] = e3 * s(c6) - e2 * s(c2);
    b[1] = a7 * s(c1) + a6 * s(c3) + a5 * s(c5) + a4 * s(c7);
    b[3] = a7 * s(c3) - a6 * s(c7) - a5 * s(c1) - a4 * s(c5);
    b[5] = a7 * s(c5) - a6 * s(c1) + a5 * s(c7) + a4 * s(c3);
    b[7] = a7 * s(c7) - a6 * s(c5) + a5 * s(c3) - a4 * s(c1);
}
inline fn uncosines(b: *Block) void {
    const s = simd.splat;
    const p = (b[0] + b[4]) * s(c4);
    const q = (b[0] - b[4]) * s(c4);
    const r = b[2] * s(c2) + b[6] * s(c6);
    const t = b[2] * s(c6) - b[6] * s(c2);
    const e0 = p + r;
    const e3 = p - r;
    const e1 = q + t;
    const e2 = q - t;
    const o0 = b[1] * s(c1) + b[3] * s(c3) + b[5] * s(c5) + b[7] * s(c7);
    const o1 = b[1] * s(c3) - b[3] * s(c7) - b[5] * s(c1) - b[7] * s(c5);
    const o2 = b[1] * s(c5) - b[3] * s(c1) + b[5] * s(c7) + b[7] * s(c3);
    const o3 = b[1] * s(c7) - b[3] * s(c5) + b[5] * s(c3) - b[7] * s(c1);
    b.* = .{ e0 + o0, e1 + o1, e2 + o2, e3 + o3, e3 - o3, e2 - o2, e1 - o1, e0 - o0 };
}
const c1 = @cos(std.math.pi * 1.0 / 16.0) / 2.0;
const c2 = @cos(std.math.pi * 2.0 / 16.0) / 2.0;
const c3 = @cos(std.math.pi * 3.0 / 16.0) / 2.0;
const c4 = @cos(std.math.pi * 4.0 / 16.0) / 2.0;
const c5 = @cos(std.math.pi * 5.0 / 16.0) / 2.0;
const c6 = @cos(std.math.pi * 6.0 / 16.0) / 2.0;
const c7 = @cos(std.math.pi * 7.0 / 16.0) / 2.0;

inline fn turn(b: *Block) void {
    const lo = [8]i32{ 0, -1, 1, -2, 2, -3, 3, -4 };
    const hi = [8]i32{ 4, -5, 5, -6, 6, -7, 7, -8 };
    var a = b.*;
    // Three times the same shuffle of halves turns rows into columns.
    inline for (0..3) |_| {
        var t: Block = undefined;
        inline for (0..4) |i| {
            t[2 * i] = @shuffle(f32, a[i], a[i + 4], lo);
            t[2 * i + 1] = @shuffle(f32, a[i], a[i + 4], hi);
        }
        a = t;
    }
    b.* = a;
}

/// In both directions. The result lies on its side, which `backward` undoes.
pub fn forward(b: *Block) void {
    cosines(b);
    turn(b);
    cosines(b);
}
pub fn backward(b: *Block) void {
    uncosines(b);
    turn(b);
    uncosines(b);
}

/// Sums and differences across blocks. Twice is as before, but `count` times as large.
pub inline fn across(blocks: []Block) void {
    var gap: usize = 1;
    while (gap < blocks.len) : (gap *= 2) {
        var i: usize = 0;
        while (i < blocks.len) : (i += 2 * gap) for (i..i + gap) |k| {
            for (&blocks[k], &blocks[k + gap]) |*a, *b| {
                const p = a.*;
                a.* = p + b.*;
                b.* = p - b.*;
            }
        };
    }
}
