//! What is particular to the digital backs of Leaf.
const std = @import("std");
const c = @import("c");
const fwg = @import("../../core/color_science/fwg.zig");
const matrix = @import("matrix.zig");
const Measured = @import("matrix.zig").Measured;
const camera_profile = @import("camera_profile.zig");
const white_balance = @import("../../core/color_science/white_balance.zig");
const camera_colors = @import("camera.zig");
const Matrix = @import("../../core/color_science/matrix.zig").Matrix;
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");
const testing = std.testing;

/// Leaf Aptus-II 5. That of LibRaw, with red and blue scaled so that the greys of a
/// color chart in the light of a flash, a Godox AD200 Pro II, are at 5800 K with no
/// tint. As it is, that light would have a tint of -20, and one of +68 by the
/// matrices that Adobe's programs write into DNGs.
pub const aptus_from_xyz: Matrix = .{ .{ 0.8583, 0.1534, -0.1291 }, .{ -0.8777, 1.6582, 0.2280 }, .{ -0.2861, 0.4687, 0.5661 } };

pub fn isAptus(info: *const c.FcRawInfo) bool {
    return std.ascii.eqlIgnoreCase(std.mem.sliceTo(&info.make, 0), "Leaf") and std.mem.eql(u8, std.mem.sliceTo(&info.model, 0), "Aptus-II 5");
}

/// Whether the white balance in the file was measured. This back always writes the
/// same one, whatever the light, and DNGs made of its files have it as well.
pub fn isMeasured(info: *const c.FcRawInfo) bool {
    const always = [2]f32{ 16383.0 / 14742.0, 16383.0 / 13478.0 };
    return !(isAptus(info) and @abs(info.as_shot[0] - always[0]) < 0.001 and @abs(info.as_shot[2] - always[1]) < 0.001);
}

/// Leaf Aptus-II 5. Only measured with flash, a Godox AD200 Pro II of about
/// 5800 K, so it is the same in any light.
/// To add one, put its kelvin and matrix in order beside this.
///
/// The matrix the back writes into MOS files, which is `ForwardMatrix2` in DNGs
/// made of them, and then what a color chart was matched with; a test has both.
pub const aptus_ii_5: Measured = .{
    .kelvins = &.{5800},
    .matrices = &.{
        .{
            .{ 1.003967771, 0.060704397, -0.064672168 },
            .{ 0.075750308, 1.159000845, -0.234751152 },
            .{ 0.135511358, -0.748953950, 1.613442592 },
        },
    },
};

// ---------------------------------------------------------------- tests

fn expectNear(want: [3]f32, got: [3]f32, by: f32) !void {
    for (want, got) |a, b| try testing.expectApproxEqAbs(a, b, by);
}

test "the matrix of the Aptus is that of the back and then the one for flash" {
    // What a color chart was matched with in Resolve is a matrix of linear light
    // in Rec. 709. It made greys warmer and lighter as well, for the white balance
    // and exposure of that one picture, which is left out here.
    const aptus_flash: Matrix = .{ .{ 1.062313, 0.116835, -0.179148 }, .{ -0.012168, 1.147161, -0.134993 }, .{ 0.016843, -0.202061, 1.185218 } };
    const forward: Matrix = .{ .{ 0.8667, -0.0909, 0.1885 }, .{ 0.3786, 0.7354, -0.114 }, .{ 0.0082, -0.4355, 1.2524 } };
    const to_srgb = matrices.product(fwg.outOf(color_spaces.srgb), matrices.product(matrices.inverse(fwg.to_xyz_d50), forward));
    const want = matrices.product(fwg.into(color_spaces.srgb), matrices.product(aptus_flash, to_srgb));
    for (want, aptus_ii_5.matrices[0]) |a, b| for (a, b) |x, y| try testing.expectApproxEqAbs(x, y, 5e-4);
    // Greys stay grey, in any light.
    for ([_]f32{ 2000, 5500, 9000 }) |t| try expectNear(@splat(1), matrix.times(&aptus_ii_5.at(t), @splat(1)), 1e-6);

    var info = std.mem.zeroes(c.FcRawInfo);
    @memcpy(info.make[0..4], "Leaf");
    @memcpy(info.model[0..10], "Aptus-II 5");
    try testing.expectEqual(aptus_ii_5.matrices[0], camera_profile.matrixFor(&info, .{ 1.2, 1.4 }, &.{ .kind = .film }));
    info.model[9] = '6';
    try testing.expect(!camera_profile.hasFilm(&info));
}

test "the Aptus has the light of the flash right, and starts in daylight" {
    const near = std.testing.expectApproxEqAbs;
    var info = std.mem.zeroes(c.FcRawInfo);
    @memcpy(info.make[0..4], "Leaf");
    @memcpy(info.model[0..10], "Aptus-II 5");
    info.from_xyz = @splat(.{ 0.7914, 0.1414, -0.119, -0.8777, 1.6582, 0.228, -0.2811, 0.4605, 0.5562 });
    info.light = .{ 2850, 5500 };
    // Three greys of the chart.
    for ([_][2]f32{ .{ 1.2055, 1.3533 }, .{ 1.2067, 1.3583 }, .{ 1.2079, 1.3582 } }) |gains| {
        const light = white_balance.lightOf(&.of(&info), gains);
        try near(5800, light.kelvin, 40);
        try near(0, light.tint, 1.5);
    }
    info.as_shot = .{ 1.1113, 1, 1.2155 };
    try std.testing.expect(!isMeasured(&info));
    const start = white_balance.lightOf(&.of(&info), camera_colors.startOf(&info));
    try near(5500, start.kelvin, 1);
    try near(0, start.tint, 0.1);
    // Another balance has been set by somebody, and other cameras mean theirs.
    info.as_shot[0] = 1.3;
    try std.testing.expectEqual([2]f32{ 1.3, 1.2155 }, camera_colors.startOf(&info));
    info.as_shot[0] = 1.1113;
    info.model[9] = '6';
    try std.testing.expect(isMeasured(&info));
}
