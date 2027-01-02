//! The colors a photosite didn't measure, by H. S. Malvar, L. He and R. Cutler, "High-quality
//! linear interpolation for demosaicing of Bayer-patterned color images", ICASSP 2004:
//! bilinear, corrected by how the color that was measured changes. It is quick, and doesn't
//! follow edges.

/// Mixed on the fly unless the colors are kept. `j` is a `Job` of `demosaic.zig`.
pub fn run(j: anytype, y0: usize, y1: usize) void {
    const s = j.src;
    const w: usize = s.info.width;
    if (j.out.len == 3) {
        const weight = [3]f32{ j.set.wb_r * s.scale(), s.scale(), j.set.wb_b * s.scale() };
        for (y0..y1) |y| for (0..w) |x| {
            for (j.out, colorsAt(j, x, y), weight) |plane, v, k| plane[y * w + x] = @floatCast(@max(0, v * k));
        };
        return;
    }
    const mix = j.set.mix;
    const norm = s.scale() / j.total();
    const weight = [3]f32{ mix[0] * j.set.wb_r * norm, mix[1] * norm, mix[2] * j.set.wb_b * norm };
    for (y0..y1) |y| for (0..w) |x| {
        const rgb = colorsAt(j, x, y);
        j.out[0][y * w + x] = @floatCast(@max(0, rgb[0] * weight[0] + rgb[1] * weight[1] + rgb[2] * weight[2]));
    };
}

inline fn at(j: anytype, x: usize, y: usize, comptime dx: isize, comptime dy: isize) f32 {
    return j.src.value(mirror(x, dx, j.src.info.width), mirror(y, dy, j.src.info.height));
}

/// Reflect at the borders; reflection preserves Bayer parity.
inline fn mirror(p: usize, comptime d: isize, size: usize) usize {
    const q = @as(isize, @intCast(p)) + d;
    const last = @as(isize, @intCast(size)) - 1;
    return @intCast(if (q < 0) -q else if (q > last) 2 * last - q else q);
}

inline fn colorsAt(j: anytype, x: usize, y: usize) [3]f32 {
    const o = at(j, x, y, 0, 0);
    const n1 = at(j, x, y, 0, -1) + at(j, x, y, 0, 1);
    const e1 = at(j, x, y, -1, 0) + at(j, x, y, 1, 0);
    const n2 = at(j, x, y, 0, -2) + at(j, x, y, 0, 2);
    const e2 = at(j, x, y, -2, 0) + at(j, x, y, 2, 0);
    const diag = at(j, x, y, -1, -1) + at(j, x, y, 1, -1) + at(j, x, y, -1, 1) + at(j, x, y, 1, 1);
    const here = j.src.color(x, y);
    var rgb: [3]f32 = undefined;
    rgb[here] = o;
    if (here == 1) {
        const horizontal = (5 * o + 4 * e1 - diag - e2 + 0.5 * n2) / 8;
        const vertical = (5 * o + 4 * n1 - diag - n2 + 0.5 * e2) / 8;
        const side = j.src.color(x ^ 1, y);
        rgb[side] = horizontal;
        rgb[2 - side] = vertical;
    } else {
        rgb[1] = (4 * o + 2 * (n1 + e1) - (n2 + e2)) / 8;
        rgb[2 - here] = (6 * o + 2 * diag - 1.5 * (n2 + e2)) / 8;
    }
    return rgb;
}
