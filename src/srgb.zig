//! The sRGB curve: tones as they are stored and shown, and the light they
//! stand for. The shader has its own copy, in `zone_of` and `tone_of_zone`.
const std = @import("std");

/// From a display-encoded tone to linear light, both 0..1.
pub fn toLight(v: f32) f32 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

/// From linear light to a display-encoded tone, both 0..1.
pub fn toTone(v: f32) f32 {
    return if (v <= 0.0031308) v * 12.92 else 1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
}

test "tones go to light and back" {
    for (0..256) |i| {
        const v = @as(f32, @floatFromInt(i)) / 255;
        try std.testing.expectApproxEqAbs(v, toTone(toLight(v)), 1e-5);
    }
    try std.testing.expectApproxEqAbs(0.18, toLight(0.4613561), 1e-5);
}
