//! The color spaces of photographs and screens, by their primaries and white.
const matrices = @import("matrix.zig");
const Matrix = @import("matrix.zig").Matrix;

pub const Space = struct {
    /// x and y of red, green, and blue.
    primaries: [3][2]f64,
    /// XYZ of the white they are relative to.
    white: [3]f64 = d65,
};

pub const d65 = xyzOf(.{ 0.3127, 0.3290 });
/// That of ICC profiles.
pub const d50 = [3]f64{ 0.9642, 1, 0.8249 };

pub const srgb: Space = .{ .primaries = .{ .{ 0.64, 0.33 }, .{ 0.3, 0.6 }, .{ 0.15, 0.06 } } };
pub const display_p3: Space = .{ .primaries = .{ .{ 0.68, 0.32 }, .{ 0.265, 0.69 }, .{ 0.15, 0.06 } } };
pub const adobe_rgb: Space = .{ .primaries = .{ .{ 0.64, 0.33 }, .{ 0.21, 0.71 }, .{ 0.15, 0.06 } } };
pub const rec2020: Space = .{ .primaries = .{ .{ 0.708, 0.292 }, .{ 0.17, 0.797 }, .{ 0.131, 0.046 } } };
pub const prophoto: Space = .{ .primaries = .{ .{ 0.7347, 0.2653 }, .{ 0.1596, 0.8404 }, .{ 0.0366, 0.0001 } }, .white = d50 };
pub const acescg: Space = .{ .primaries = .{ .{ 0.713, 0.293 }, .{ 0.165, 0.83 }, .{ 0.128, 0.044 } }, .white = xyzOf(.{ 0.32168, 0.33767 }) };

fn xyzOf(xy: [2]f64) [3]f64 {
    return .{ xy[0] / xy[1], 1, (1 - xy[0] - xy[1]) / xy[1] };
}

/// To XYZ relative to the space's own white.
pub fn toXyz(space: Space) Matrix {
    var m: Matrix = undefined;
    for (space.primaries, 0..) |p, i| {
        m[0][i] = p[0];
        m[1][i] = p[1];
        m[2][i] = 1 - p[0] - p[1];
    }
    return matrices.product(m, matrices.diagonal(matrices.column(matrices.inverse(m), space.white)));
}
