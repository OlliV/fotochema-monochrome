//! White balance as a colour of light: kelvin and tint, for the strengths of red
//! and blue that are saved. Which light goes with which strengths depends on the
//! colours the camera sees.
//!
//! Kelvin is that of the nearest glowing body, by Krystek's formula in the CIE
//! 1960 chart. Tint is how far the light is from that, greener if plus, by 3000 to
//! the unit of the chart, as other programs count it. So, as with those, higher
//! kelvin makes the picture warmer and a higher tint makes it more magenta.
const std = @import("std");
const fwg = @import("fwg.zig");

pub const Light = struct { kelvin: f32, tint: f32 };

/// Where the formula holds.
const coldest = 15000.0;
const warmest = 1000.0;
const tint_scale = 3000.0;

/// From XYZ to the camera's own colours. One that LibRaw doesn't know counts as
/// one that sees sRGB.
pub fn cameraOf(from_xyz: [9]f32) fwg.Matrix {
    if (std.mem.allEqual(f32, &from_xyz, 0)) return .{ .{ 3.2406, -1.5372, -0.4986 }, .{ -0.9689, 1.8758, 0.0415 }, .{ 0.0557, -0.2040, 1.0570 } };
    var out: fwg.Matrix = undefined;
    for (&out, 0..) |*row, i| for (row, 0..) |*v, k| {
        v.* = from_xyz[i * 3 + k];
    };
    return out;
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
pub fn gainsOf(from_xyz: [9]f32, light: Light) [2]f32 {
    const seen = fwg.column(cameraOf(from_xyz), xyzOf(light));
    var out: [2]f32 = undefined;
    for (&out, [2]f64{ seen[0], seen[2] }) |*o, s| o.* = @floatCast(std.math.clamp(seen[1] / @max(s, 1e-6), 0.05, 20));
    return out;
}

/// What a camera with these strengths takes for grey, against the light of
/// daylight film and most light panels, in FWG.
pub fn againstPanel(from_xyz: [9]f32, gains: [2]f32) [3]f32 {
    const panel = 5000;
    const to_rgb = comptime fwg.inverse(fwg.to_xyz_d50);
    const usual = fwg.column(to_rgb, xyzOf(.{ .kelvin = panel, .tint = 0 }));
    const seen = fwg.column(to_rgb, fwg.column(fwg.inverse(cameraOf(from_xyz)), .{ 1 / @as(f64, @max(gains[0], 1e-3)), 1, 1 / @as(f64, @max(gains[1], 1e-3)) }));
    var out: [3]f32 = undefined;
    for (&out, seen, usual) |*o, s, k| o.* = @floatCast(s / k);
    return out;
}

/// The light that these strengths make grey.
pub fn lightOf(from_xyz: [9]f32, gains: [2]f32) Light {
    const xyz = fwg.column(fwg.inverse(cameraOf(from_xyz)), .{ 1 / @as(f64, @max(gains[0], 1e-3)), 1, 1 / @as(f64, @max(gains[1], 1e-3)) });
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

test "kelvin and tint go to strengths and back" {
    // A Canon EOS R, by Adobe's matrix.
    const camera = [9]f32{ 0.6446, -0.0366, -0.0864, -0.4436, 1.2204, 0.2513, -0.0952, 0.2496, 0.6348 };
    for ([_][9]f32{ camera, @splat(0) }) |m| for ([_]f32{ 2000, 2856, 5000, 6500, 12000 }) |kelvin| for ([_]f32{ -100, 0, 10, 100 }) |tint| {
        const gains = gainsOf(m, .{ .kelvin = kelvin, .tint = tint });
        // Some warm and green lights can't be: blue would be less than none.
        if (gains[1] >= 20) {
            try testing.expect(kelvin < 3000);
            continue;
        }
        const back = lightOf(m, gains);
        try testing.expectApproxEqRel(kelvin, back.kelvin, 0.002);
        try testing.expectApproxEqAbs(tint, back.tint, 0.1);
    };
    // Daylight is a little greener than what glows.
    const day = lightOf(@splat(0), .{ 1, 1 });
    try testing.expectApproxEqAbs(6504, day.kelvin, 60);
    try testing.expect(day.tint > 5 and day.tint < 15);
}

test "higher kelvin is warmer, and a higher tint more magenta" {
    const m: [9]f32 = @splat(0);
    const usual = gainsOf(m, .{ .kelvin = 5500, .tint = 0 });
    const warmer = gainsOf(m, .{ .kelvin = 7500, .tint = 0 });
    try testing.expect(warmer[0] > usual[0] and warmer[1] < usual[1]);
    const magenta = gainsOf(m, .{ .kelvin = 5500, .tint = 40 });
    try testing.expect(magenta[0] > usual[0] and magenta[1] > usual[1]);
}

test "a camera set to the light behind the film sees it as white" {
    const m: [9]f32 = @splat(0);
    const same = againstPanel(m, gainsOf(m, .{ .kelvin = 5000, .tint = 0 }));
    for (same) |v| try testing.expectApproxEqRel(same[0], v, 1e-3);
    // Set to a warmer light, its white has less blue.
    const warm = againstPanel(m, gainsOf(m, .{ .kelvin = 3200, .tint = 0 }));
    try testing.expect(warm[0] > warm[1] and warm[1] > warm[2]);
}
