//! What is known about a camera: the colors it sees, the white balance its pictures
//! start with, and its names.
const std = @import("std");
const c = @import("c");
const fwg = @import("../../core/color_science/fwg.zig");
const white_balance = @import("../../core/color_science/white_balance.zig");
const hasselblad = @import("hasselblad.zig");
const leaf = @import("leaf.zig");
const Matrix = @import("../../core/color_science/matrix.zig").Matrix;
const testing = std.testing;

/// What is known of the colors a camera sees, in a warmer and a cooler light.
/// They are the same if it is known only for one.
pub const Camera = struct {
    kelvins: [2]f64,
    /// From XYZ to its own colors.
    from_xyz: [2]Matrix,
    /// From its colors, white balanced, to XYZ in D50, if the file says so.
    to_xyz: ?[2]Matrix,

    /// One that LibRaw doesn't know counts as one that sees sRGB.
    pub fn of(info: *const c.FcRawInfo) Camera {
        if (std.mem.allEqual(f32, &info.from_xyz[0], 0)) return .one(.{ .{ 3.2406, -1.5372, -0.4986 }, .{ -0.9689, 1.8758, 0.0415 }, .{ 0.0557, -0.2040, 1.0570 } });
        const to_xyz: ?[2]Matrix = if (std.mem.allEqual(f32, &info.to_xyz[0], 0)) null else .{ rows(info.to_xyz[0]), rows(info.to_xyz[1]) };
        // Only the one for daylight, which a MOS file and a DNG made of it share.
        if (leaf.isAptus(info)) return .{ .kelvins = @splat(5500), .from_xyz = @splat(leaf.aptus_from_xyz), .to_xyz = if (to_xyz) |m| @splat(m[1]) else null };
        return .{
            .kelvins = .{ info.light[0], info.light[1] },
            .from_xyz = .{ rows(info.from_xyz[0]), rows(info.from_xyz[1]) },
            .to_xyz = to_xyz,
        };
    }

    /// Only by what the file says, or null if it says nothing. With a matrix to XYZ alone,
    /// the light is found as `of` does.
    pub fn ofFile(info: *const c.FcRawInfo) ?Camera {
        const to_xyz: ?[2]Matrix = if (std.mem.allEqual(f32, &info.file_to_xyz[0], 0)) null else .{ rows(info.file_to_xyz[0]), rows(info.file_to_xyz[1]) };
        if (std.mem.allEqual(f32, &info.file_from_xyz[0], 0)) {
            var out: Camera = .of(info);
            out.kelvins = @splat(out.kelvins[1]);
            out.from_xyz = @splat(out.from_xyz[1]);
            out.to_xyz = to_xyz orelse return null;
            return out;
        }
        return .{
            .kelvins = .{ info.file_light[0], info.file_light[1] },
            .from_xyz = .{ rows(info.file_from_xyz[0]), rows(info.file_from_xyz[1]) },
            .to_xyz = to_xyz,
        };
    }

    /// Only by the matrix LibRaw has for the camera, or null if it doesn't know it.
    pub fn ofLibRaw(info: *const c.FcRawInfo) ?Camera {
        return if (std.mem.allEqual(f32, &info.libraw_from_xyz, 0)) null else .one(rows(info.libraw_from_xyz));
    }

    /// Of which nothing but this is known.
    pub fn one(from_xyz: Matrix) Camera {
        return .{ .kelvins = @splat(5500), .from_xyz = @splat(from_xyz), .to_xyz = null };
    }

    fn rows(m: [9]f32) Matrix {
        var out: Matrix = undefined;
        for (&out, 0..) |*row, i| for (row, 0..) |*v, k| {
            v.* = m[i * 3 + k];
        };
        return out;
    }

    /// Where a light is between the two, by 1/T: 0 for the warmer one, 1 for the cooler.
    pub fn coolness(camera: *const Camera, kelvin: f64) f64 {
        const t = camera.kelvins;
        if (!(t[1] > t[0])) return 0;
        return std.math.clamp((1 / t[0] - 1 / kelvin) / (1 / t[0] - 1 / t[1]), 0, 1);
    }

    /// Blended by 1/T, and the nearest one outside.
    pub fn blend(camera: *const Camera, pair: *const [2]Matrix, kelvin: f64) Matrix {
        if (!(camera.kelvins[1] > camera.kelvins[0])) return pair[0];
        const w = camera.coolness(kelvin);
        var out: Matrix = undefined;
        for (&out, pair[0], pair[1]) |*row, a, b| for (row, a, b) |*v, x, y| {
            v.* = (1 - w) * x + w * y;
        };
        return out;
    }
};

/// The strengths a digital picture in color starts with: those in the file, or
/// daylight if they mean nothing.
pub fn startOf(info: *const c.FcRawInfo) [2]f32 {
    if (leaf.isMeasured(info)) return .{ info.as_shot[0], info.as_shot[2] };
    return white_balance.gainsOf(&.of(info), .{ .kelvin = 5500, .tint = 0 });
}

/// Whether a profile means this camera by `name`. Makers, LibRaw and Adobe write the
/// same name with other spaces, capitals, or the maker twice.
pub fn isCalled(info: *const c.FcRawInfo, name: []const u8) bool {
    const make = std.mem.sliceTo(&info.make, 0);
    const model = std.mem.sliceTo(&info.model, 0);
    if (name.len == 0) return false;
    for ([_][2][]const u8{
        .{ make, model },
        .{ "", model },
        .{ "", std.mem.sliceTo(&info.camera, 0) },
        .{ "", hasselblad.sensorName(std.mem.sliceTo(&info.known_as[0], 0)) },
        .{ "", std.mem.sliceTo(&info.known_as[1], 0) },
    }) |own| {
        var a: Letters = .{ .text = name };
        var first: Letters = .{ .text = own[0] };
        var second: Letters = .{ .text = own[1] };
        while (true) {
            const x = a.next();
            if (x != (first.next() orelse second.next())) break;
            if (x == null) return true;
        }
    }
    return false;
}
const Letters = struct {
    text: []const u8,
    i: usize = 0,
    fn next(l: *Letters) ?u8 {
        while (l.i < l.text.len) {
            defer l.i += 1;
            if (l.text[l.i] > ' ') return std.ascii.toLower(l.text[l.i]);
        }
        return null;
    }
};

// ---------------------------------------------------------------- tests

test "cameras are known by all of their names" {
    var info = std.mem.zeroes(c.FcRawInfo);
    @memcpy(info.make[0..10], "Hasselblad");
    @memcpy(info.model[0..10], "X1D II 50C");
    @memcpy(info.known_as[0][0..27], "Hasselblad 50-15-Coated5-II");
    try testing.expect(isCalled(&info, "Hasselblad X1D II 50C") and isCalled(&info, "hasselblad 50-15-coated5"));
    for ([_][]const u8{ "", "Hasselblad", "Hasselblad X1D", "Hasselblad 50-Coated5", "Hasselblad 50-15-Coated", "Canon EOS R" }) |other| try testing.expect(!isCalled(&info, other));
}
