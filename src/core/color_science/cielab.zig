//! CIE Lab, and how different two colors look.
const std = @import("std");
const color_spaces = @import("spaces.zig");

/// CIELAB of XYZ whose white is `color_spaces.d50`.
pub fn labOf(xyz: [3]f64) [3]f64 {
    var f: [3]f64 = undefined;
    for (&f, xyz, color_spaces.d50) |*o, v, w| {
        const t = v / w;
        o.* = if (t > 216.0 / 24389.0) std.math.cbrt(t) else (24389.0 / 27.0 * t + 16) / 116;
    }
    return .{ 116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2]) };
}

pub fn xyzOf(lab: [3]f64) [3]f64 {
    const y = (lab[0] + 16) / 116;
    var out = [3]f64{ y + lab[1] / 500, y, y - lab[2] / 200 };
    for (&out, color_spaces.d50) |*v, w| {
        const cubed = v.* * v.* * v.*;
        v.* = w * if (cubed > 216.0 / 24389.0) cubed else (116 * v.* - 16) * 27.0 / 24389.0;
    }
    return out;
}

/// CIEDE2000, how different two colors look: 1 can just be seen side by side. As in
/// Open Light Master.
pub fn ciede2000(one: [3]f64, two: [3]f64) f64 {
    const wide = struct {
        /// How far a strength is on the way to strong.
        fn of(c: f64) f64 {
            const c7 = std.math.pow(f64, c, 7);
            return @sqrt(c7 / (c7 + std.math.pow(f64, 25, 7)));
        }
        fn hue(a: f64, b: f64) f64 {
            if (a == 0 and b == 0) return 0;
            return @mod(std.math.radiansToDegrees(std.math.atan2(b, a)), 360);
        }
        fn cos(degrees: f64) f64 {
            return @cos(std.math.degreesToRadians(degrees));
        }
    };
    const g = 1 + 0.5 * (1 - wide.of((std.math.hypot(one[1], one[2]) + std.math.hypot(two[1], two[2])) / 2));
    const c1 = std.math.hypot(g * one[1], one[2]);
    const c2 = std.math.hypot(g * two[1], two[2]);
    const h1 = wide.hue(g * one[1], one[2]);
    const h2 = wide.hue(g * two[1], two[2]);
    const grey = c1 * c2 == 0;
    var turn = if (grey) 0 else h1 - h2;
    if (turn > 180) turn -= 360 else if (turn < -180) turn += 360;
    const dh = 2 * @sqrt(c1 * c2) * @sin(std.math.degreesToRadians(turn / 2));
    const l = (one[0] + two[0]) / 2;
    const c = (c1 + c2) / 2;
    var h = h1 + h2;
    if (!grey) {
        if (@abs(h1 - h2) > 180) h += if (h < 360) 360 else -360;
        h /= 2;
    }
    const t = 1 - 0.17 * wide.cos(h - 30) + 0.24 * wide.cos(2 * h) + 0.32 * wide.cos(3 * h + 6) - 0.2 * wide.cos(4 * h - 63);
    const middle = (l - 50) * (l - 50);
    const dl = (one[0] - two[0]) / (1 + 0.015 * middle / @sqrt(20 + middle));
    const dc = (c1 - c2) / (1 + 0.045 * c);
    const dh_ = dh / (1 + 0.015 * c * t);
    const blue = (h - 275) / 25;
    const tilt = -@sin(std.math.degreesToRadians(60 * @exp(-blue * blue))) * 2 * wide.of(c);
    return @sqrt(@max(0, dl * dl + dc * dc + dh_ * dh_ + tilt * dc * dh_));
}

/// CIE Lab of XYZ adapted to D50, as `quickLabOf` but in single precision, for many colors.
pub fn quickLabOf(xyz: [3]f32) [3]f32 {
    var f: [3]f32 = undefined;
    for (&f, xyz, d50) |*o, v, w| o.* = (lightness(@max(v / w, 0)) + 16) / 116;
    return .{ 116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2]) };
}
pub fn distance(a: [3]f32, b: [3]f32) f32 {
    return @sqrt((a[0] - b[0]) * (a[0] - b[0]) + (a[1] - b[1]) * (a[1] - b[1]) + (a[2] - b[2]) * (a[2] - b[2]));
}
/// How different two colors look, by CIE94: strong ones may differ more.
pub fn cie94(a: [3]f32, b: [3]f32) f32 {
    const l = a[0] - b[0];
    const strong = std.math.hypot(a[1], a[2]);
    const chroma = strong - std.math.hypot(b[1], b[2]);
    const all = distance(a, b);
    const hue = @max(0, all * all - l * l - chroma * chroma);
    const by_chroma = chroma / (1 + 0.045 * strong);
    const by_hue = 1 + 0.015 * strong;
    return @sqrt(l * l + by_chroma * by_chroma + hue / (by_hue * by_hue));
}

pub const d50 = [3]f32{ 0.9642, 1, 0.8249 };

/// L* of CIE Lab.
pub fn lightness(y: f32) f32 {
    return if (y > 0.008856) 116 * std.math.cbrt(y) - 16 else 903.3 * y;
}
