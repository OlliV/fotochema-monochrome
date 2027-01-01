//! What is particular to the cameras and digital backs of Hasselblad.
const std = @import("std");
const matrix = @import("matrix.zig");
const Measured = @import("matrix.zig").Measured;
const testing = std.testing;

/// Hasselblad X1D II 50C, used for the CFV II 50C as well
pub const x1d2: Measured = .{
    .kelvins = &.{ 2100, 2950, 5650, 9200 },
    .matrices = &.{
        .{
            .{ 0.641526372, 0.334590284, 0.023883344 },
            .{ -0.115969737, 0.964887331, 0.151082406 },
            .{ 0.163547846, -0.598560668, 1.435012822 },
        },
        .{
            .{ 0.761397514, 0.249371878, -0.010769393 },
            .{ -0.040629070, 1.038083270, 0.002545800 },
            .{ 0.157164796, -0.409715839, 1.252551043 },
        },
        .{
            .{ 0.966659225, 0.152521991, -0.119181216 },
            .{ 0.050303694, 1.171713178, -0.222016872 },
            .{ 0.129274431, -0.216777706, 1.087503275 },
        },
        .{
            .{ 1.030455340, 0.059257813, -0.089713153 },
            .{ 0.119901411, 1.124140626, -0.244042037 },
            .{ 0.119215082, -0.112698684, 0.993483602 },
        },
    },
};

/// Theirs are named by sensor and coating. LibRaw adds what came after it, like "-II",
/// but has the same colors for these. Adobe has one profile for all.
pub fn sensorName(known_as: []const u8) []const u8 {
    const coating = std.mem.find(u8, known_as, "-Coated") orelse return known_as;
    return known_as[0 .. std.mem.findScalarPos(u8, known_as, coating + 1, '-') orelse known_as.len];
}

// ---------------------------------------------------------------- tests

fn expectNear(want: [3]f32, got: [3]f32, by: f32) !void {
    for (want, got) |a, b| try testing.expectApproxEqAbs(a, b, by);
}

test "the measured matrices are met, blended by 1/T, and kept at the ends" {
    // Worked out apart from this code.
    const want = [_][3]f32{ .{ 0.390069577, 0.150100838, 0.105563072 }, .{ 0.429496193, 0.187556699, 0.121894335 }, .{ 0.501915889, 0.237292795, 0.130032002 }, .{ 0.518107917, 0.260374627, 0.136416165 } };
    for (x1d2.kelvins, want) |t, w| try expectNear(w, matrix.times(&x1d2.at(t), .{ 0.5, 0.2, 0.1 }), 2e-6);
    try testing.expectEqual(x1d2.matrices[0], x1d2.at(1500));
    try testing.expectEqual(x1d2.matrices[3], x1d2.at(12000));
    // Half way in 1/T.
    const half = x1d2.at(2.0 / (1.0 / 2950.0 + 1.0 / 5650.0));
    try testing.expectApproxEqAbs((x1d2.matrices[1][0][0] + x1d2.matrices[2][0][0]) / 2, half[0][0], 1e-5);
    var t: f32 = 1900;
    while (t < 10000) : (t += 130) try expectNear(@splat(1), matrix.times(&x1d2.at(t), @splat(1)), 2e-6);
}
