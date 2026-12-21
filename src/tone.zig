//! The whole tonal pipeline as one function of transmittance.
//!
//! With a single channel, inversion and every grading control are pointwise, so
//! they collapse into one 1D curve. That curve is baked into a table which the
//! GPU viewer and the CPU scopes both read, so they can never disagree.
//!
//! Inversion comes first. Everything after it operates on the positive, so
//! "exposure up" always means a brighter picture and "shadows" always means the
//! dark parts of the picture.
const std = @import("std");
const Curve = @import("curve.zig").Curve;

pub const Params = struct {
    invert: bool = true,
    /// log10 transmittance of clear film base (or of white for a positive).
    base: f32 = 0,
    /// Density above base that maps to paper white.
    range: f32 = 1.6,

    exposure: f32 = 0, // stops
    contrast: f32 = 0, // -1..1
    pivot: f32 = 0.5,
    lift: f32 = 0, // -1..1
    gamma: f32 = 0,
    gain: f32 = 0,
    shadows: f32 = 0,
    highlights: f32 = 0,
    toe: f32 = 0.1, // 0..1 softness
    shoulder: f32 = 0.1,
    /// Drawn through points, on top of it all.
    curve: Curve = .{},

    /// Keeps the measured film values and the curve, clears the sliders.
    pub fn resetGrade(p: *Params) void {
        p.* = .{ .invert = p.invert, .base = p.base, .range = p.range, .curve = p.curve };
    }
};

/// Typical negative development: density produced per log10 of exposure.
pub const film_gamma = 0.6;
pub const log10_2 = 0.30103;
/// Density a stop of exposure makes on the film.
pub const stop = log10_2 * film_gamma;

/// Transmittance -> display-encoded tone (0 black, 1 white).
pub fn apply(p: Params, transmittance: f32) f32 {
    const t = @max(transmittance, 1e-7);
    var x: f32 = undefined;
    if (p.invert) {
        // Density is already a logarithmic, perceptually even scale, so it maps
        // straight onto display-encoded tone.
        x = ungraded(p, @log2(t));
        // A stop in the scene is a fixed density step on the negative.
        x += p.exposure * stop / @max(p.range, 0.05);
    } else {
        x = std.math.pow(f32, t * std.math.pow(f32, 10, -p.base) * @exp2(p.exposure), 1.0 / 2.2);
    }
    return grade(p, x);
}

/// The tone before any grading, about 0 to 1, from log2 of the transmittance.
/// Only the film base and range matter.
pub fn ungraded(p: Params, l: f32) f32 {
    if (p.invert) return (p.base - l * log10_2) / @max(p.range, 0.05);
    return @exp2((l - p.base / log10_2) / 2.2);
}

/// The other way: log2 of the transmittance that gives a tone.
pub fn lightOf(p: Params, x: f32) f32 {
    if (p.invert) return (p.base - x * @max(p.range, 0.05)) / log10_2;
    return p.base / log10_2 + 2.2 * @log2(@max(x, 1e-4));
}

fn grade(p: Params, in: f32) f32 {
    var x = in;
    const black = p.lift * 0.5;
    const white = 1 + p.gain * 0.5;
    x = black + x * (white - black);
    if (x > 0) x = std.math.pow(f32, x, @exp2(-p.gamma));
    x = p.pivot + (x - p.pivot) * @exp2(p.contrast * 1.5);

    // Each bump is monotonic on its own over its whole slider range, so
    // applying them in sequence can never reverse tones.
    if (x > 0 and x < 1) {
        const u = 1 - x;
        x += p.shadows * @as(f32, if (p.shadows > 0) 2.5 else 0.95) * x * u * u * u;
    }
    if (x > 0 and x < 1) {
        x += p.highlights * @as(f32, if (p.highlights > 0) 0.95 else 2.5) * x * x * x * (1 - x);
    }
    x = 1 - softFloor(1 - x, p.shoulder * 0.5);
    x = softFloor(x, p.toe * 0.5);
    return std.math.clamp(p.curve.eval(std.math.clamp(x, 0, 1)), 0, 1);
}

/// Identity above `w`, easing exponentially towards 0 below it.
fn softFloor(x: f32, w: f32) f32 {
    if (w <= 0.0001) return @max(x, 0);
    return if (x >= w) x else w * @exp((x - w) / w);
}

/// Tabulated over log2(transmittance); shared with shaders.metal.
pub const Lut = struct {
    pub const size = 4096;
    pub const min_log2 = -20.0;
    pub const max_log2 = 2.0;
    data: [size]f32 = @splat(0),

    pub fn bake(l: *Lut, p: Params) void {
        for (&l.data, 0..) |*v, i| {
            const f = @as(f32, @floatFromInt(i)) / (size - 1);
            v.* = apply(p, @exp2(min_log2 + f * (max_log2 - min_log2)));
        }
    }

    pub fn eval(l: *const Lut, transmittance: f32) f32 {
        return l.at(position(transmittance));
    }

    /// Where a transmittance is in any table.
    pub fn position(transmittance: f32) f32 {
        return positionOf(@log2(@max(transmittance, 1e-7)));
    }
    pub fn positionOf(lg: f32) f32 {
        return std.math.clamp((lg - min_log2) / (max_log2 - min_log2), 0, 1) * (size - 1);
    }

    /// The other way: log2 of the transmittance at a position.
    pub fn lightAt(pos: f32) f32 {
        return min_log2 + pos / (size - 1) * (max_log2 - min_log2);
    }

    pub fn at(l: *const Lut, f: f32) f32 {
        const i: usize = @min(size - 2, @as(usize, @intFromFloat(f)));
        return std.math.lerp(l.data[i], l.data[i + 1], f - @as(f32, @floatFromInt(i)));
    }
};

// ---------------------------------------------------------------- tests

const expect = std.testing.expect;

test "inverted: clear film is black, dense film is white" {
    const p: Params = .{ .base = -0.8, .range = 1.5, .toe = 0, .shoulder = 0 };
    try std.testing.expectApproxEqAbs(@as(f32, 0), apply(p, std.math.pow(f32, 10, -0.8)), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1), apply(p, std.math.pow(f32, 10, -2.3)), 1e-4);
}

test "controls act on the positive in both modes" {
    for ([_]bool{ true, false }) |invert| {
        const base: Params = .{ .invert = invert, .base = -0.5, .range = 1.5 };
        for ([_]f32{ 0.02, 0.05, 0.1 }) |t| {
            const ref = apply(base, t);
            inline for (.{ "exposure", "lift", "gamma", "gain", "shadows", "highlights" }) |name| {
                var p = base;
                @field(p, name) = 0.5;
                try expect(apply(p, t) > ref);
                @field(p, name) = -0.5;
                try expect(apply(p, t) < ref);
            }
        }
    }
}

test "extreme settings never reverse tones" {
    const ends = [_]f32{ -1, 1 };
    for (ends) |contrast| for (ends) |shadows| for (ends) |highlights| for (ends) |gamma| {
        const p: Params = .{ .contrast = contrast, .shadows = shadows, .highlights = highlights, .gamma = gamma };
        var prev: f32 = 2;
        for (0..400) |i| {
            const v = apply(p, @exp2(-8.0 + @as(f32, @floatFromInt(i)) / 50));
            try expect(v <= prev + 1e-5);
            prev = v;
        }
    };
}

test "table matches the function" {
    const p: Params = .{ .base = -0.7, .contrast = 0.4, .shadows = -0.3 };
    var lut: Lut = .{};
    lut.bake(p);
    var t: f32 = 0.0005;
    while (t < 1) : (t *= 1.037) try std.testing.expectApproxEqAbs(apply(p, t), lut.eval(t), 2e-3);
}
