//! White balance as a colour of light: kelvin and tint, for the strengths of red
//! and blue that are saved. Which light goes with which strengths depends on the
//! colours the camera sees.
//!
//! Kelvin is that of the nearest glowing body, by Krystek's formula in the CIE
//! 1960 chart. Tint is how far the light is from that, greener if plus, by 3000 to
//! the unit of the chart, as other programs count it. So, as with those, higher
//! kelvin makes the picture warmer and a higher tint makes it more magenta.
const std = @import("std");
const c = @import("c");
const fwg = @import("fwg.zig");

pub const Light = struct { kelvin: f32, tint: f32 };

/// Where the formula holds.
const coldest = 15000.0;
const warmest = 1000.0;
const tint_scale = 3000.0;

/// What is known of the colours a camera sees, in a warmer and a cooler light.
/// They are the same if it is known only for one.
pub const Camera = struct {
    kelvins: [2]f64,
    /// From XYZ to its own colours.
    from_xyz: [2]fwg.Matrix,
    /// From its colours, white balanced, to XYZ in D50, if the file says so.
    to_xyz: ?[2]fwg.Matrix,

    /// One that LibRaw doesn't know counts as one that sees sRGB.
    pub fn of(info: *const c.FcRawInfo) Camera {
        if (std.mem.allEqual(f32, &info.from_xyz[0], 0)) return .one(.{ .{ 3.2406, -1.5372, -0.4986 }, .{ -0.9689, 1.8758, 0.0415 }, .{ 0.0557, -0.2040, 1.0570 } });
        const to_xyz: ?[2]fwg.Matrix = if (std.mem.allEqual(f32, &info.to_xyz[0], 0)) null else .{ rows(info.to_xyz[0]), rows(info.to_xyz[1]) };
        // Only the one for daylight, which a MOS file and a DNG made of it share.
        if (isAptus(info)) return .{ .kelvins = @splat(5500), .from_xyz = @splat(aptus_ii_5), .to_xyz = if (to_xyz) |m| @splat(m[1]) else null };
        return .{
            .kelvins = .{ info.light[0], info.light[1] },
            .from_xyz = .{ rows(info.from_xyz[0]), rows(info.from_xyz[1]) },
            .to_xyz = to_xyz,
        };
    }

    /// Of which nothing but this is known.
    pub fn one(from_xyz: fwg.Matrix) Camera {
        return .{ .kelvins = @splat(5500), .from_xyz = @splat(from_xyz), .to_xyz = null };
    }

    fn rows(m: [9]f32) fwg.Matrix {
        var out: fwg.Matrix = undefined;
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
    pub fn blend(camera: *const Camera, pair: *const [2]fwg.Matrix, kelvin: f64) fwg.Matrix {
        if (!(camera.kelvins[1] > camera.kelvins[0])) return pair[0];
        const w = camera.coolness(kelvin);
        var out: fwg.Matrix = undefined;
        for (&out, pair[0], pair[1]) |*row, a, b| for (row, a, b) |*v, x, y| {
            v.* = (1 - w) * x + w * y;
        };
        return out;
    }
};

/// Leaf Aptus-II 5. That of LibRaw, with red and blue scaled so that the greys of a
/// colour chart in the light of a flash, a Godox AD200 Pro II, are at 5800 K with no
/// tint. As it is, that light would have a tint of -20, and one of +68 by the
/// matrices that Adobe's programs write into DNGs.
const aptus_ii_5: fwg.Matrix = .{ .{ 0.8583, 0.1534, -0.1291 }, .{ -0.8777, 1.6582, 0.2280 }, .{ -0.2861, 0.4687, 0.5661 } };

fn isAptus(info: *const c.FcRawInfo) bool {
    return std.ascii.eqlIgnoreCase(std.mem.sliceTo(&info.make, 0), "Leaf") and std.mem.eql(u8, std.mem.sliceTo(&info.model, 0), "Aptus-II 5");
}

/// Whether the white balance in the file was measured. This back always writes the
/// same one, whatever the light, and DNGs made of its files have it as well.
pub fn isMeasured(info: *const c.FcRawInfo) bool {
    const always = [2]f32{ 16383.0 / 14742.0, 16383.0 / 13478.0 };
    return !(isAptus(info) and @abs(info.as_shot[0] - always[0]) < 0.001 and @abs(info.as_shot[2] - always[1]) < 0.001);
}

/// The strengths a digital picture in colour starts with: those in the file, or
/// daylight if they mean nothing.
pub fn startOf(info: *const c.FcRawInfo) [2]f32 {
    if (isMeasured(info)) return .{ info.as_shot[0], info.as_shot[2] };
    return gainsOf(&.of(info), .{ .kelvin = 5500, .tint = 0 });
}

/// What the camera saw of a grey, by the strengths that make it one.
pub fn neutralOf(gains: [2]f32) [3]f64 {
    return .{ 1 / @as(f64, @max(gains[0], 1e-3)), 1, 1 / @as(f64, @max(gains[1], 1e-3)) };
}

/// Of a glowing body, by millions through kelvin, which is about even to the eye.
fn glowing(mired: f64) [2]f64 {
    const t = 1e6 / mired;
    return .{
        (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * t * t) / (1 + 8.42420235e-4 * t + 7.08145163e-7 * t * t),
        (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * t * t) / (1 - 2.89741816e-5 * t + 1.61456053e-7 * t * t),
    };
}

/// Which way they go from there as they get warmer, of length 1.
fn along(mired: f64) [2]f64 {
    const a = glowing(mired - 0.01);
    const b = glowing(mired + 0.01);
    const n = std.math.hypot(b[0] - a[0], b[1] - a[1]);
    return .{ (b[0] - a[0]) / n, (b[1] - a[1]) / n };
}

/// Where Y is 1.
fn xyzOf(light: Light) [3]f64 {
    const mired = 1e6 / std.math.clamp(@as(f64, light.kelvin), warmest, coldest);
    const at = glowing(mired);
    const way = along(mired);
    const off = light.tint / tint_scale;
    const u = at[0] - way[1] * off;
    const v = at[1] + way[0] * off;
    return .{ 1.5 * u / v, 1, (4 - u - 10 * v) / (2 * v) };
}

/// The strengths of red and blue, against green, that make this light grey.
pub fn gainsOf(camera: *const Camera, light: Light) [2]f32 {
    const seen = fwg.column(camera.blend(&camera.from_xyz, light.kelvin), xyzOf(light));
    var out: [2]f32 = undefined;
    for (&out, [2]f64{ seen[0], seen[2] }) |*o, s| o.* = @floatCast(std.math.clamp(seen[1] / @max(s, 1e-6), 0.05, 20));
    return out;
}

/// What a camera with these strengths takes for grey, against the light of
/// daylight film and most light panels, in FWG.
pub fn againstPanel(camera: *const Camera, gains: [2]f32) [3]f32 {
    const panel = 5000;
    const to_rgb = comptime fwg.inverse(fwg.to_xyz_d50);
    const usual = fwg.column(to_rgb, xyzOf(.{ .kelvin = panel, .tint = 0 }));
    const seen = fwg.column(to_rgb, fwg.column(fwg.inverse(camera.blend(&camera.from_xyz, lightOf(camera, gains).kelvin)), neutralOf(gains)));
    var out: [3]f32 = undefined;
    for (&out, seen, usual) |*o, s, k| o.* = @floatCast(s / k);
    return out;
}

/// The light that these strengths make grey.
pub fn lightOf(camera: *const Camera, gains: [2]f32) Light {
    const neutral = neutralOf(gains);
    if (!(camera.kelvins[1] > camera.kelvins[0])) return nearest(camera.from_xyz[0], neutral);
    // The matrix depends on the light, and the light on the matrix: look for where
    // one leads to the other. If the two matrices differ a lot there can be several
    // such lights. All but one are usually far from what glows, so take the least
    // tinted.
    const Search = struct {
        camera: *const Camera,
        neutral: [3]f64,
        best: ?Light = null,

        fn at(s: *const @This(), mired: f64) Light {
            return nearest(s.camera.blend(&s.camera.from_xyz, 1e6 / mired), s.neutral);
        }
        /// How much warmer the light is than the one the matrix is for.
        fn off(s: *const @This(), mired: f64) f64 {
            return 1e6 / @as(f64, s.at(mired).kelvin) - mired;
        }
        fn found(s: *@This(), mired: f64) void {
            const light = s.at(mired);
            if (s.best == null or @abs(light.tint) < @abs(s.best.?.tint)) s.best = light;
        }
        fn between(s: *@This(), from: f64, to: f64, count: usize) void {
            var low = from;
            var before = s.off(low);
            for (1..count + 1) |i| {
                const high = from + (to - from) * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(count));
                const after = s.off(high);
                // The path has a corner where the blend ends, and may only touch there.
                if (@abs(after) < 0.01) s.found(high);
                if ((before > 0) != (after > 0)) {
                    var a = low;
                    var b = high;
                    for (0..30) |_| {
                        const middle = (a + b) / 2;
                        if ((s.off(middle) > 0) == (before > 0)) a = middle else b = middle;
                    }
                    s.found((a + b) / 2);
                }
                low = high;
                before = after;
            }
        }
    };
    var s: Search = .{ .camera = camera, .neutral = neutral };
    const cool = 1e6 / camera.kelvins[1];
    const warm = 1e6 / camera.kelvins[0];
    s.between(1e6 / coldest, cool, 4);
    s.between(cool, warm, 32);
    s.between(warm, 1e6 / warmest, 4);
    return s.best orelse s.at(cool);
}

/// The light a camera with this matrix sees so.
fn nearest(from_xyz: fwg.Matrix, neutral: [3]f64) Light {
    const xyz = fwg.column(fwg.inverse(from_xyz), neutral);
    const sum = xyz[0] + 15 * xyz[1] + 3 * xyz[2];
    const u = 4 * xyz[0] / sum;
    const v = 6 * xyz[1] / sum;
    // The nearest is where the light lies at a right angle.
    var low: f64 = 1e6 / coldest;
    var high: f64 = 1e6 / warmest;
    for (0..50) |_| {
        const middle = (low + high) / 2;
        const at = glowing(middle);
        const way = along(middle);
        if ((u - at[0]) * way[0] + (v - at[1]) * way[1] > 0) low = middle else high = middle;
    }
    const mired = (low + high) / 2;
    const at = glowing(mired);
    const way = along(mired);
    return .{ .kelvin = @floatCast(1e6 / mired), .tint = @floatCast(tint_scale * ((v - at[1]) * way[0] - (u - at[0]) * way[1])) };
}

const testing = std.testing;

const unknown: Camera = .of(&std.mem.zeroes(c.FcRawInfo));
/// What a Leaf Aptus-II 5 writes, which differs a lot between its two lights.
const two: Camera = .{
    .kelvins = .{ 2850, 5500 },
    .from_xyz = .{
        .{ .{ 0.3941, 0.2002, 0.192 }, .{ -0.2742, 0.6674, 0.7236 }, .{ -0.051, 0.1923, 0.83 } },
        .{ .{ 0.2046, 0.8818, -0.1354 }, .{ -1.2994, 1.9563, 0.3596 }, .{ -0.2984, 0.4897, 0.753 } },
    },
    .to_xyz = null,
};

test "kelvin and tint go to strengths and back" {
    // A Canon EOS R, by Adobe's matrix.
    const canon: Camera = .one(.{ .{ 0.6446, -0.0366, -0.0864 }, .{ -0.4436, 1.2204, 0.2513 }, .{ -0.0952, 0.2496, 0.6348 } });
    for ([_]*const Camera{ &canon, &unknown, &two }) |m| for ([_]f32{ 2000, 2856, 5000, 6500, 12000 }) |kelvin| for ([_]f32{ -100, 0, 10, 100 }) |tint| {
        const gains = gainsOf(m, .{ .kelvin = kelvin, .tint = tint });
        // Some warm and green lights can't be: blue would be less than none.
        if (gains[1] >= 20) {
            try testing.expect(kelvin < 3000);
            continue;
        }
        const back = lightOf(m, gains);
        // Strong tints can be another light just as well, but it has to look the same.
        if (m == &two and tint != 0) {
            const again = gainsOf(m, back);
            for (gains, again) |x, y| try testing.expectApproxEqRel(x, y, 0.002);
            continue;
        }
        try testing.expectApproxEqRel(kelvin, back.kelvin, 0.002);
        try testing.expectApproxEqAbs(tint, back.tint, 0.1);
    };
    // Daylight is a little greener than what glows.
    const day = lightOf(&unknown, .{ 1, 1 });
    try testing.expectApproxEqAbs(6504, day.kelvin, 60);
    try testing.expect(day.tint > 5 and day.tint < 15);
}

test "higher kelvin is warmer, and a higher tint more magenta" {
    const m = &unknown;
    const usual = gainsOf(m, .{ .kelvin = 5500, .tint = 0 });
    const warmer = gainsOf(m, .{ .kelvin = 7500, .tint = 0 });
    try testing.expect(warmer[0] > usual[0] and warmer[1] < usual[1]);
    const magenta = gainsOf(m, .{ .kelvin = 5500, .tint = 40 });
    try testing.expect(magenta[0] > usual[0] and magenta[1] > usual[1]);
}

test "a camera set to the light behind the film sees it as white" {
    const m = &unknown;
    const same = againstPanel(m, gainsOf(m, .{ .kelvin = 5000, .tint = 0 }));
    for (same) |v| try testing.expectApproxEqRel(same[0], v, 1e-3);
    // Set to a warmer light, its white has less blue.
    const warm = againstPanel(m, gainsOf(m, .{ .kelvin = 3200, .tint = 0 }));
    try testing.expect(warm[0] > warm[1] and warm[1] > warm[2]);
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
        const light = lightOf(&.of(&info), gains);
        try near(5800, light.kelvin, 40);
        try near(0, light.tint, 1.5);
    }
    info.as_shot = .{ 1.1113, 1, 1.2155 };
    try std.testing.expect(!isMeasured(&info));
    const start = lightOf(&.of(&info), startOf(&info));
    try near(5500, start.kelvin, 1);
    try near(0, start.tint, 0.1);
    // Another balance has been set by somebody, and other cameras mean theirs.
    info.as_shot[0] = 1.3;
    try std.testing.expectEqual([2]f32{ 1.3, 1.2155 }, startOf(&info));
    info.as_shot[0] = 1.1113;
    info.model[9] = '6';
    try std.testing.expect(isMeasured(&info));
}
