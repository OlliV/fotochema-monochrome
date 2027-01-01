//! Matrices of three by three, for colors.

/// Row by row, for multiplying columns.
pub const Matrix = [3][3]f64;

/// `m` times `v`, in 32 bits. The matrices are worked out while compiling.
pub fn times(comptime m: Matrix, v: [3]f32) [3]f32 {
    var out: [3]f32 = undefined;
    inline for (&out, m) |*o, r| {
        const by = comptime [3]f32{ @floatCast(r[0]), @floatCast(r[1]), @floatCast(r[2]) };
        o.* = by[0] * v[0] + by[1] * v[1] + by[2] * v[2];
    }
    return out;
}

const bradford: Matrix = .{ .{ 0.8951, 0.2664, -0.1614 }, .{ -0.7502, 1.7135, 0.0367 }, .{ 0.0389, -0.0685, 1.0296 } };

/// What takes XYZ relative to one white to that relative to another.
pub fn adaptation(from: [3]f64, to: [3]f64) Matrix {
    var scale: [3]f64 = undefined;
    for (&scale, column(bradford, from), column(bradford, to)) |*s, a, b| s.* = b / a;
    return product(inverse(bradford), product(diagonal(scale), bradford));
}

pub fn column(m: Matrix, v: [3]f64) [3]f64 {
    var out: [3]f64 = undefined;
    for (&out, m) |*o, r| o.* = r[0] * v[0] + r[1] * v[1] + r[2] * v[2];
    return out;
}

pub fn diagonal(v: [3]f64) Matrix {
    return .{ .{ v[0], 0, 0 }, .{ 0, v[1], 0 }, .{ 0, 0, v[2] } };
}

pub fn product(a: Matrix, b: Matrix) Matrix {
    @setEvalBranchQuota(20_000);
    var out: Matrix = undefined;
    for (&out, a) |*row, r| {
        for (row, 0..) |*o, j| o.* = r[0] * b[0][j] + r[1] * b[1][j] + r[2] * b[2][j];
    }
    return out;
}

pub fn inverse(m: Matrix) Matrix {
    @setEvalBranchQuota(20_000);
    var out: Matrix = undefined;
    for (0..3) |i| for (0..3) |j| {
        // Cofactors, transposed; going round keeps the signs right.
        const r = .{ (j + 1) % 3, (j + 2) % 3 };
        const k = .{ (i + 1) % 3, (i + 2) % 3 };
        out[i][j] = m[r[0]][k[0]] * m[r[1]][k[1]] - m[r[0]][k[1]] * m[r[1]][k[0]];
    };
    const size = m[0][0] * out[0][0] + m[0][1] * out[1][0] + m[0][2] * out[2][0];
    for (&out) |*row| for (row) |*x| {
        x.* /= size;
    };
    return out;
}
