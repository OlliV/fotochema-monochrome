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
const simd = @import("../../core/simd.zig");

pub const Params = struct {
    invert: bool = true,
    /// log10 transmittance of clear film base (or of white for a positive).
    base: f32 = 0,
    /// Density above base that maps to paper white.
    range: f32 = 1.6,

    exposure: f32 = 0, // stops
    contrast: f32 = 0, // -1..1
    pivot: f32 = 0.5,
    lift: f32 = 0, // -1..1, and twice that in color, as gamma and gain
    gamma: f32 = 0,
    gain: f32 = 0,
    shadows: f32 = 0,
    highlights: f32 = 0,
    toe: f32 = 0.1, // 0..1 softness
    shoulder: f32 = 0.1,
    /// Printed on variable-contrast paper, before the rest of the grade.
    printing: Printing = .{},
    /// Drawn through points, on top of it all.
    curve: Curve = .{},
};

/// Variable-contrast paper, printed through one filter or split between the
/// softest and the hardest. Like filters made to need the same time, every
/// grade prints a light middle grey the same; the rest moves apart from it.
pub const Printing = struct {
    split: bool = false,
    /// From -1, which is 00, to 5, in half grades. 2 changes nothing.
    grade: f32 = 2,
    /// Printing times of a split grade, in stops, through filter 00 and
    /// through filter 5. 0 is the time of a print through one filter. The
    /// defaults come closest to grade 2.
    soft: f32 = -0.38,
    hard: f32 = -1.98,
    /// Shortest time, which is next to none.
    pub const shortest = -6;

    pub const softest = -1;
    pub const hardest = 5;
    pub const neutral = 2;

    pub fn isNeutral(p: Printing) bool {
        return !p.split and p.grade == neutral;
    }

    /// How steep a grade prints, against grade 2.
    pub fn slope(g: f32) f32 {
        return exposure_ranges[neutral + 1] / rangeOf(g);
    }

    /// Log exposure from paper white to black, as for the ISO range of
    /// paper, from 00 to 5. Half grades lie in between.
    const exposure_ranges = [_]f32{ 1.8, 1.6, 1.3, 1.1, 0.9, 0.7, 0.5 };

    fn rangeOf(g: f32) f32 {
        const at = std.math.clamp(g, softest, hardest) - softest;
        const i: usize = @min(exposure_ranges.len - 2, @as(usize, @intFromFloat(at)));
        const f = at - @as(f32, @floatFromInt(i));
        return @exp(std.math.lerp(@log(exposure_ranges[i]), @log(exposure_ranges[i + 1]), f));
    }

    /// Of the scale of grade 2 that a stop of printing time moves along.
    pub const time_stop = log10_2 / exposure_ranges[neutral + 1];

    /// The tone every grade prints the same: density 0.6 on paper, where
    /// the speed of paper is measured, of about 2 at the most.
    pub const pivot = 0.7;

    /// Variable-contrast paper is a mix of emulsions with the same contrast,
    /// that of grade 5. Blue light, through the hard filter, reaches them all
    /// alike, so that they darken together. To green light, through the soft
    /// one, some are slower: they darken one after the other, which makes the
    /// print soft. With both, each adds up the light it gets, so the balance
    /// of the times sets the contrast and their sum the exposure.
    ///
    /// How much later each darkens in green light than in blue, on the scale
    /// of grade 2. Fitted so that a split can come close to every grade. If
    /// they were further apart, tones in between would run together in a soft
    /// print.
    const delays = [_]f32{ -0.286, 0.206, 0.806 };

    /// Density of one emulsion, 0 to 1: steep as grade 5 in the middle, and
    /// rounded at both ends over this part of its range.
    const rounding = 0.8;
    fn emulsion(u: f32) f32 {
        const v = (1 - pivot) + slope(hardest) * (u - (1 - pivot));
        return bend(v) - bend(v - 1);
    }
    fn bend(v: f32) f32 {
        const w = rounding / 2.0;
        if (v <= -w) return 0;
        if (v >= w) return v;
        return (v + w) * (v + w) / (2 * rounding);
    }

    /// Density of a split grade where the paper gets the light `u`: 0 at
    /// paper white with grade 2, and 1 at black.
    fn density(p: Printing, u: f32) f32 {
        const green = @exp2(p.soft);
        const blue = @exp2(p.hard);
        var sum: f32 = 0;
        for (delays) |d| sum += emulsion(u + @log2(blue + green * @exp2(-d / time_stop)) * time_stop);
        return sum / delays.len;
    }

    /// The times of a split grade that come closest to one grade, in hundredths
    /// of a stop.
    pub fn splitLike(g: f32) Printing {
        var best: Printing = .{ .split = true, .grade = g };
        var least = std.math.inf(f32);
        const one: Printing = .{ .grade = g };
        // Only the balance is searched; the light grey gives the sum.
        for (0..121) |i| {
            const balance = @as(f32, @floatFromInt(i)) / 10 - 6;
            var p: Printing = .{ .split = true, .grade = g, .soft = @min(0, -balance), .hard = @min(0, balance) };
            var lo: f32 = -3;
            var hi: f32 = 3;
            for (0..16) |_| {
                const t = (lo + hi) / 2;
                if (p.density(1 - pivot + t * time_stop) < 1 - pivot) lo = t else hi = t;
            }
            p.soft = @max(shortest, @round((p.soft + lo) * 100) / 100);
            p.hard = @max(shortest, @round((p.hard + lo) * 100) / 100);
            var off: f32 = 0;
            for (0..21) |j| {
                const x = @as(f32, @floatFromInt(j)) / 20;
                const d = p.print(x) - std.math.clamp(one.print(x), 0, 1);
                // A grey instead of white shows the most.
                off += d * d * @as(f32, if (x > 0.9) 3 else 1);
            }
            if (off < least) {
                least = off;
                best = p;
            }
        }
        return best;
    }

    /// The print of a tone, 0 black and 1 white.
    fn print(p: Printing, x: f32) f32 {
        if (p.split) return 1 - p.density(1 - x);
        return pivot + slope(p.grade) * (x - pivot);
    }

    /// The grade nearest to a value, in halves.
    pub fn snap(g: f32) f32 {
        return std.math.clamp(@round(g * 2) / 2, softest, hardest);
    }

    /// How a grade is written: 00, 0, 1½ and so on.
    pub fn name(g: f32, buf: []u8) []const u8 {
        const s = snap(g);
        if (s < 0) return "00";
        const whole: u32 = @intFromFloat(@floor(s));
        const half = s - @floor(s) > 0.25;
        return std.fmt.bufPrint(buf, "{d}{s}", .{ whole, if (half) "½" else "" }) catch "";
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

/// What the grade and the curve make of a tone, without exposure, film base and
/// range. Only of monochrome: color has a `graded` of its own in `color.zig`.
fn grade(p: Params, in: f32) f32 {
    var x = in;
    if (!p.printing.isNeutral()) x = p.printing.print(x);
    // A picture that was in color may have more of these.
    const black = std.math.clamp(p.lift, -1, 1) * 0.5;
    const white = 1 + std.math.clamp(p.gain, -1, 1) * 0.5;
    x = black + x * (white - black);
    if (x > 0) x = std.math.pow(f32, x, @exp2(-std.math.clamp(p.gamma, -1, 1)));
    x = p.pivot + (x - p.pivot) * @exp2(p.contrast * 1.5);
    return shape(p, x);
}

/// The rest of the grade, from *Shadows* to the curve, which is the same in color.
pub fn shape(p: Params, in: f32) f32 {
    var x = in;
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

    // The same for several pixels at once.
    pub fn positionLanes(transmittance: simd.F) simd.F {
        return positionOfLanes(simd.log2(@max(transmittance, simd.splat(1e-7))));
    }
    pub fn positionOfLanes(lg: simd.F) simd.F {
        return simd.clamp((lg - simd.splat(min_log2)) / simd.splat(max_log2 - min_log2), 0, 1) * simd.splat(size - 1);
    }
    pub fn lightAtLanes(pos: simd.F) simd.F {
        return simd.splat(min_log2) + pos / simd.splat(size - 1) * simd.splat(max_log2 - min_log2);
    }
    pub fn atLanes(l: *const Lut, f: simd.F) simd.F {
        const i = @min(@as(simd.U, @splat(size - 2)), @as(simd.U, @intFromFloat(f)));
        return simd.lerp(simd.gather(f32, &l.data, i), simd.gather(f32, &l.data, i + @as(simd.U, @splat(1))), f - @as(simd.F, @floatFromInt(i)));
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

test "paper grade 2 changes nothing, and other grades keep a light grey" {
    const film = [_]f32{ 0.9, 0.5, 0.1 };
    const plain: Params = .{ .base = -0.2, .range = 1.4 };
    var hard = plain;
    hard.printing.grade = 4;
    var soft = plain;
    soft.printing.grade = Printing.softest;
    var two = plain;
    two.printing.grade = 2;
    for (film) |x| {
        const t = @exp2(lightOf(plain, x));
        try std.testing.expectEqual(apply(plain, t), apply(two, t));
    }
    // A light grey stays, the shadows get darker and the highlights lighter
    // with a harder grade.
    const grey = @exp2(lightOf(plain, Printing.pivot));
    try std.testing.expectApproxEqAbs(apply(plain, grey), apply(hard, grey), 0.01);
    const dark = @exp2(lightOf(plain, 0.3));
    const light = @exp2(lightOf(plain, 0.9));
    try expect(apply(hard, dark) < apply(plain, dark) - 0.1);
    try expect(apply(hard, light) > apply(plain, light) + 0.05);
    try expect(apply(soft, dark) > apply(plain, dark) + 0.1);
}

test "a split grade comes close to the grade it was made from, and never reverses tones" {
    var buf: [8]u8 = undefined;
    try std.testing.expectEqualStrings("00", Printing.name(-1, &buf));
    try std.testing.expectEqualStrings("2½", Printing.name(2.4, &buf));
    try std.testing.expectEqual(Printing{ .split = true }, Printing.splitLike(2));
    for (0..13) |i| {
        const g = @as(f32, @floatFromInt(i)) / 2 - 1;
        const split = Printing.splitLike(g);
        const one: Printing = .{ .grade = g };
        for (0..21) |j| {
            const x = @as(f32, @floatFromInt(j)) / 20;
            const want = std.math.clamp(one.print(x), 0, 1);
            try std.testing.expectApproxEqAbs(want, split.print(x), 0.1);
        }
        try std.testing.expectApproxEqAbs(Printing.pivot, split.print(Printing.pivot), 0.02);
    }
    for ([_]f32{ -2, 0, 1.5 }) |s| for ([_]f32{ -5, -3, 0, 1 }) |h| {
        const p: Params = .{ .printing = .{ .split = true, .soft = s, .hard = h } };
        var prev: f32 = 2;
        for (0..400) |i| {
            const v = apply(p, @exp2(-8.0 + @as(f32, @floatFromInt(i)) / 50));
            try expect(v <= prev + 1e-5);
            prev = v;
        }
    };
}

test "a split grade is never steeper than grade 5, and has no flat part" {
    for ([_]f32{ -6, -2, 0 }) |soft| for ([_]f32{ -6, -2, -1, 0 }) |hard| {
        const p: Printing = .{ .split = true, .soft = soft, .hard = hard };
        for (0..400) |i| {
            const x = 2 - @as(f32, @floatFromInt(i)) / 100;
            const k = (p.print(x + 0.01) - p.print(x)) / 0.01;
            try expect(k <= Printing.slope(Printing.hardest) + 1e-3);
            const v = p.print(x);
            if (v > 0.1 and v < 0.9) try expect(k > 0.3);
        }
    };
}

test "both times of a split grade together only change the exposure" {
    const a: Printing = .{ .split = true, .soft = -1, .hard = -2 };
    const b: Printing = .{ .split = true, .soft = 0, .hard = -1 };
    for (0..21) |i| {
        const x = @as(f32, @floatFromInt(i)) / 20;
        try std.testing.expectApproxEqAbs(a.print(x - Printing.time_stop), b.print(x), 1e-4);
    }
}

test "one grade looks like Contrast with Pivot at the light grey" {
    for ([_]f32{ -1, 0, 1, 3, 4, 5 }) |g| {
        const graded: Params = .{ .base = -0.2, .range = 1.4, .printing = .{ .grade = g } };
        const contrast: Params = .{ .base = -0.2, .range = 1.4, .pivot = Printing.pivot, .contrast = @log2(Printing.slope(g)) / 1.5 };
        for (0..200) |i| {
            const t = @exp2(-6.0 + @as(f32, @floatFromInt(i)) / 40);
            try std.testing.expectApproxEqAbs(apply(contrast, t), apply(graded, t), 1e-4);
        }
    }
}
