//! Matrices from the colors of a camera, with white balance, to Fotochema Wide Gamut,
//! and those that were measured for one camera in several lights.

/// Row by row, for camera colors with white balance.
pub const Matrix = [3][3]f32;

/// Matrices of one camera, each measured in light of another kelvin.
pub const Measured = struct {
    kelvins: []const f32,
    matrices: []const Matrix,

    /// Blended by 1/T, as the spec says, and the nearest one outside.
    pub fn at(m: *const Measured, kelvin: f32) Matrix {
        const last = m.kelvins.len - 1;
        if (!(kelvin > m.kelvins[0])) return m.matrices[0];
        for (m.kelvins[0..last], m.kelvins[1..], m.matrices[0..last], m.matrices[1..]) |t1, t2, a, b| {
            if (kelvin > t2) continue;
            const w = (1 / t1 - 1 / kelvin) / (1 / t1 - 1 / t2);
            var out: Matrix = undefined;
            for (&out, a, b) |*row, ra, rb| for (row, ra, rb) |*v, x, y| {
                v.* = (1 - w) * x + w * y;
            };
            return out;
        }
        return m.matrices[last];
    }
};

pub fn times(m: *const Matrix, v: [3]f32) [3]f32 {
    var out: [3]f32 = undefined;
    for (&out, m) |*o, r| o.* = r[0] * v[0] + r[1] * v[1] + r[2] * v[2];
    return out;
}
