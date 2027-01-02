//! Color film: from the light that comes through a negative or a slide to a
//! finished picture in Fotochema Wide Gamut.
//!
//! This is no model of the dyes. Each channel is stretched between the thinnest
//! and the densest film in the picture, which takes away the orange mask and
//! the different contrasts of the layers, and then goes through a curve of its
//! own. No channel is mixed into another. All of that happens in codes: tones
//! as they are stored, 0 to 1, in FWG's primaries with the curve of sRGB.
//!
//! In and out it is linear light in FWG. What comes in is relative to the white
//! of the scan. What comes out is a finished picture, where 1 is the white of
//! the output, so no tone mapping is to follow.
const std = @import("std");
const srgb = @import("../../core/color_science/srgb.zig");
const Curve = @import("../tone/curve.zig").Curve;

pub const Kind = enum { negative, positive };

/// How much lighter the scan is made first. What is above white then is lost.
const lift = 1.28;
/// Light of one over this has the code 1.
pub const codes_per_light = lift;

/// The codes of a scan's light.
pub fn codesOf(scan: [3]f32) [3]f32 {
    var out = scan;
    for (&out) |*v| v.* = srgb.toTone(unit(v.* * lift));
    return out;
}

/// The code of light of any strength, for an end of the film. Above 1 it would be lost.
pub fn codeOf(light: f32) f32 {
    return srgb.toTone(@max(0, light) * lift);
}

/// The scan's light with these codes.
pub fn lightAt(codes: [3]f32) [3]f64 {
    var out: [3]f64 = undefined;
    for (&out, codes) |*o, v| o.* = srgb.toLight(v) / lift;
    return out;
}

// ---- measuring

pub const Histogram = struct {
    const last = 255;
    counts: [3][last + 1]u32 = @splat(@splat(0)),

    pub fn add(h: *Histogram, codes: [3]f32) void {
        for (&h.counts, codes) |*bins, v| bins[@intFromFloat(unit(v) * last + 0.5)] += 1;
    }
};

/// Where the film of a picture begins and ends in each channel, in codes.
pub const Levels = struct {
    /// The densest film: white in the picture if it is a negative.
    low: [3]f32,
    high: [3]f32,
    /// The average tone between the two, 0 dark and 1 light in the picture.
    mean: f32,

    /// Null if a channel has next to nothing in it.
    pub fn of(h: *const Histogram, kind: Kind) ?Levels {
        var out: Levels = .{ .low = undefined, .high = undefined, .mean = 0 };
        // Dust is darker than film, holes and scratches lighter.
        const above: f64 = if (kind == .negative) 5e-4 else 1e-4;
        for (&h.counts, &out.low, &out.high) |*bins, *low, *high| {
            var total: u64 = 0;
            for (bins) |n| total += n;
            const count: f64 = @floatFromInt(total);
            const from = tail(bins, 1e-4 * count, false) orelse return null;
            const to = tail(bins, above * count, true) orelse return null;
            low.* = @as(f32, @floatFromInt(from)) / Histogram.last;
            high.* = @as(f32, @floatFromInt(to)) / Histogram.last;
            // Without the ends, which are mostly noise.
            const first: usize = @intFromFloat(@round(1.005 * @as(f64, @floatFromInt(from))));
            const end: usize = @intFromFloat(@round(0.995 * @as(f64, @floatFromInt(to))));
            if (end <= first) return null;
            var sum: f64 = 0;
            var inside: f64 = 0;
            for (bins[first .. end + 1], 0..) |n, i| {
                sum += @as(f64, @floatFromInt(n)) * @as(f64, @floatFromInt(i));
                inside += @floatFromInt(n);
            }
            if (inside == 0) return null;
            const mean: f32 = @floatCast(sum / (inside * @as(f64, @floatFromInt(end - first))));
            out.mean += (if (kind == .negative) 1 - mean else mean) / 3;
        }
        return out;
    }

    /// The first bin, from either end, with more than `count` up to it.
    fn tail(bins: *const [Histogram.last + 1]u32, count: f64, down: bool) ?usize {
        var sum: f64 = 0;
        for (0..bins.len) |i| {
            const at = if (down) bins.len - 1 - i else i;
            sum += @floatFromInt(bins[at]);
            if (sum > count) return at;
        }
        return null;
    }

    /// The channels stretched to 0 to 1, dark to light in the picture.
    fn stretch(l: *const Levels, kind: Kind, codes: [3]f32) [3]f32 {
        var out: [3]f32 = undefined;
        for (&out, codes, l.low, l.high) |*o, v, low, high| {
            const u = unit((v - low) / (high - low));
            o.* = if (kind == .negative) 1 - u else u;
        }
        return out;
    }

    /// With this many codes, of 255, more room in the highlights of a positive.
    /// That is for red; the others get as large a share of their own range,
    /// so that all reach white together.
    fn softened(l: Levels, soft: f32) Levels {
        var out = l;
        const more = 1 + soft / Histogram.last / (l.high[0] - l.low[0]);
        for (&out.high, l.low) |*high, low| high.* = low + more * (high.* - low);
        return out;
    }
};

/// How much steeper green and blue get towards the shadows, against red.
/// Minus makes them lighter, so plus is less green, and less blue.
pub const Balance = struct {
    green: f32 = 0,
    blue: f32 = 0,

    /// The exponent of a channel is one over this: from twice to half. The
    /// formula has no meaning from a balance of 100 on.
    fn divisor(v: f32) f32 {
        return std.math.clamp(1 - 0.01 * v, 0.5, 2);
    }

    /// What color negatives need on average: green and blue get steeper
    /// towards the shadows than red. From eight pictures on several films.
    const typical: Balance = .{ .green = 8, .blue = 18 };
};

/// How many pixels there are of each stretched color, to find the balance that
/// makes the greys grey. Only what is nearly grey counts: averages of all
/// colors take green leaves or red walls for a cast.
const Greys = struct {
    const n = 32;
    counts: [n][n][n]u32 = @splat(@splat(@splat(0))),

    fn add(g: *Greys, rgb: [3]f32) void {
        g.counts[bin(rgb[0])][bin(rgb[1])][bin(rgb[2])] += 1;
    }

    fn bin(v: f32) usize {
        return @min(n - 1, @as(usize, @intFromFloat(unit(v) * n)));
    }

    /// Which colors are nearly grey depends on the balance, so it goes from
    /// what is typical towards what fits, a step at a time.
    fn balance(g: *const Greys) Balance {
        // How far from grey a color can be, as a standard deviation.
        const width = 0.08;
        // How much the typical balance counts, as a share of all pixels.
        const hold = 0.1;
        var tones: [n]f32 = undefined;
        var logs: [n]f64 = undefined;
        for (&tones, &logs, 0..) |*v, *l, i| {
            v.* = (@as(f32, @floatFromInt(i)) + 0.5) / n;
            l.* = @log(@as(f64, v.*));
        }
        var out: Balance = .typical;
        for (0..12) |_| {
            var green: [n]f32 = undefined;
            var blue: [n]f32 = undefined;
            for (tones, &green, &blue) |v, *to_green, *to_blue| {
                to_green.* = std.math.pow(f32, v, 1 / Balance.divisor(out.green));
                to_blue.* = std.math.pow(f32, v, 1 / Balance.divisor(out.blue));
            }
            // The lines through 0 that fit the logarithms of green and of blue
            // to those of red. The ends of the scale are left out, as much of
            // what is there was cut off.
            var all: f64 = 0;
            var square: f64 = 0;
            var with_green: f64 = 0;
            var with_blue: f64 = 0;
            for (1..n - 1) |i| for (1..n - 1) |j| for (1..n - 1) |k| {
                if (g.counts[i][j][k] == 0) continue;
                const count: f64 = @floatFromInt(g.counts[i][j][k]);
                const a = green[j] - tones[i];
                const b = blue[k] - tones[i];
                const c = green[j] - blue[k];
                const weight = count * @exp(-(a * a + b * b + c * c) / (2 * width * width));
                all += count * logs[i] * logs[i];
                square += weight * logs[i] * logs[i];
                with_green += weight * logs[i] * logs[j];
                with_blue += weight * logs[i] * logs[k];
            };
            if (all == 0) return .typical;
            const held = hold * all;
            out = .{
                .green = @floatCast(100 * (1 - (with_green + held * (1 - 0.01 * Balance.typical.green)) / (square + held))),
                .blue = @floatCast(100 * (1 - (with_blue + held * (1 - 0.01 * Balance.typical.blue)) / (square + held))),
            };
        }
        return out;
    }
};

pub const Measured = struct {
    levels: Levels,
    /// None for a positive, which has the colors it was meant to have.
    balance: Balance = .{},

    /// `scan` is linear light in FWG, in rows of `w`: a small copy of the picture
    /// alone, averaged so that grain and specks don't count. A twentieth at each side
    /// is left out. Null if there is nothing to go by.
    pub fn of(scan: []const [3]f32, w: usize, kind: Kind) ?Measured {
        if (w == 0) return null;
        const h = scan.len / w;
        var histogram: Histogram = .{};
        for (h / 20..h - h / 20) |y| for (scan[y * w ..][w / 20 .. w - w / 20]) |p| histogram.add(codesOf(p));
        var out: Measured = .{ .levels = Levels.of(&histogram, kind) orelse return null };
        if (kind == .positive) return out;
        var greys: Greys = .{};
        for (h / 20..h - h / 20) |y| for (scan[y * w ..][w / 20 .. w - w / 20]) |p| greys.add(out.levels.stretch(kind, codesOf(p)));
        out.balance = greys.balance();
        return out;
    }
};

/// Pixels of several pictures of the same film, for what they have in common.
/// Only for negatives.
pub const Pool = struct {
    greys: Greys = .{},
    sums: [3]f64 = @splat(0),
    counts: [3]f64 = @splat(0),

    /// Add pixels of light in FWG, by the levels of their picture.
    pub fn addAll(p: *Pool, levels: *const Levels, sample: []const [3]f32, gain: f32) void {
        for (sample) |light| {
            const codes = codesOf(.{ light[0] * gain, light[1] * gain, light[2] * gain });
            const tones = levels.stretch(.negative, codes);
            p.greys.add(tones);
            for (&p.sums, &p.counts, codes, tones, levels.low, levels.high) |*sum, *count, v, tone, low, high| {
                if (v < low or v > high) continue;
                sum.* += tone;
                count.* += 1;
            }
        }
    }

    pub fn balance(p: *const Pool) Balance {
        return p.greys.balance();
    }

    /// As in `Levels`.
    pub fn mean(p: *const Pool) f32 {
        var out: f64 = 0;
        for (p.sums, p.counts) |sum, count| out += if (count > 0) sum / count / 3 else 0.5 / 3.0;
        return @floatCast(out);
    }
};

// ---- developing

/// The filters in the color head of an enlarger, in hundredths of density. For a
/// negative, filter makes the print have less of its own color, and density
/// makes it lighter; for a slide it is the other way round.
pub const Filters = struct {
    cyan: f32 = 0,
    magenta: f32 = 0,
    yellow: f32 = 0,
    /// Of all light alike.
    density: f32 = 0,

    pub const most = 200;
    /// How much the middle tones change for each density: about as if the light
    /// were less for a negative that fills the whole range.
    const steep = 1.4;

    /// What a paper made for film with an orange mask would need for film as
    /// clear as the scan is white. Chosen so that such film comes to about 50
    /// magenta and 50 yellow, as is usual, with no cyan.
    const masked: Filters = .{ .magenta = 75, .yellow = 112, .density = 100 };
    /// The same for slides, which have no mask, but reach densities of 3 to 4.
    /// The dial starts well above 0, as only less density makes them lighter.
    const plain: Filters = .{ .magenta = 50, .yellow = 50, .density = 225 };

    /// What was measured, as the filters that an enlarger would need for the same
    /// print. The denser the film is in a channel, the less filter. `white` is
    /// what counts as white in the scan, in FWG, against the light behind
    /// the film.
    pub fn needed(m: *const Measured, kind: Kind, white: [3]f32) Filters {
        var middle: [3]f32 = undefined;
        for (&middle, m.levels.low, m.levels.high, white) |*d, low, high, w| {
            d.* = (densityOf(low) + densityOf(high)) / 2 - 100 * std.math.log10(@max(w, 0.01));
        }
        const paper = if (kind == .negative) masked else plain;
        return .{
            .magenta = dial(paper.magenta - (middle[1] - middle[0]) + ofBalance(m.balance.green)),
            .yellow = dial(paper.yellow - (middle[2] - middle[0]) + ofBalance(m.balance.blue)),
            // From the thinnest film to the middle, however the scan was exposed.
            .density = dial(paper.density - (densityOf(m.levels.low[0]) - densityOf(m.levels.high[0])) / 2),
        };
    }

    fn densityOf(code: f32) f32 {
        return -100 * std.math.log10(@max(srgb.toLight(code), 1e-4));
    }

    /// The filter that changes a middle grey as much as the balance does.
    fn ofBalance(v: f32) f32 {
        const u = std.math.pow(f32, 0.5, 1 / Balance.divisor(v));
        return 100 * std.math.log10(u / (1 - u)) / steep;
    }

    fn dial(v: f32) f32 {
        return @round(std.math.clamp(v, 0, most));
    }

    /// `f` as dials that were moved from `at`, for a picture that starts at `to`,
    /// so that they show the same numbers.
    pub fn moved(f: Filters, at: Filters, to: Filters) Filters {
        var out: Filters = undefined;
        inline for (comptime std.meta.fieldNames(Filters)) |name| {
            @field(out, name) = @field(at, name) + @field(f, name) - @field(to, name);
        }
        return out;
    }

    /// By how much light and dark weigh differently in red, green and blue.
    /// The paper's own white and black stay.
    fn odds(f: Filters, kind: Kind) [3]f32 {
        var out = [3]f32{ f.cyan, f.magenta, f.yellow };
        for (&out) |*v| {
            const less = steep * (v.* + f.density) / 100;
            v.* = std.math.pow(f32, 10, if (kind == .negative) less else -less);
        }
        return out;
    }
};

pub const Settings = struct {
    kind: Kind = .negative,
    balance: Balance = .{},
    /// Moves the middle tones towards the average tone of the picture.
    auto_tone: bool = true,
    brightness: f32 = 0,
    /// -100 to 100. Does nothing below 1.
    contrast: f32 = 10,
    /// By how many codes, of 255, black is lighter and white darker than they could be.
    blacks: f32 = 2,
    whites: f32 = 2,
    /// Room above the highlights, in codes.
    soft: f32 = 0,
    /// Middle tones of red, green, and blue; plus makes them lighter.
    grade: [3]f32 = @splat(0),

    /// What a picture starts with.
    pub fn of(kind: Kind, m: *const Measured) Settings {
        return switch (kind) {
            .negative => .{ .balance = m.balance },
            .positive => .{ .kind = .positive, .balance = m.balance, .auto_tone = false, .contrast = 0, .blacks = 0, .whites = 0, .soft = 3 },
        };
    }

    /// The finished tone of a stretched one, both 0 to 1. `mean` is that of `Levels`.
    fn shape(s: *const Settings, mean: f32, channel: usize, stretched: f32) f32 {
        const divisor = switch (channel) {
            0 => 1,
            1 => Balance.divisor(s.balance.green),
            else => Balance.divisor(s.balance.blue),
        };
        const bright = 1 / (1 + 0.02 * std.math.clamp(s.brightness, -40, 1000));
        const exponent = @max(0.05, 1 - 0.01 * s.grade[channel]) * bright / (divisor * s.gamma(mean));
        var u = std.math.pow(f32, unit(stretched), exponent);
        u = contrasted(u, s.contrast);
        // Both fade out quickly from their end of the scale.
        const fade = 3.68;
        if (u < 0.9) u += s.blacks / 255 * @exp(-u * fade);
        if (u > 0.1) u -= s.whites / 255 * @exp(-(1 - u) * fade);
        return unit(u);
    }

    fn gamma(s: *const Settings, mean: f32) f32 {
        if (!s.auto_tone) return 1;
        const r = @log(std.math.clamp(mean, 0.01, 0.99)) / @log(0.5);
        return std.math.clamp(if (s.kind == .negative) 1 / r else r, 0.8, 1.1);
    }
};

/// Part of a tanh, from `reach` below white up to white. Darker tones stay.
fn contrasted(u: f32, amount: f32) f32 {
    const reach = 0.9;
    const pivot = 0.75;
    if (u <= 1 - reach or @abs(amount) < 1) return u;
    const steep = (0.5 + 0.1 * @abs(amount)) / 2;
    const from = std.math.tanh(-steep * pivot);
    const over = std.math.tanh(steep * (1 - pivot)) - from;
    const x = (1 - u) / reach;
    // Less contrast is the same the other way round.
    return 1 - reach * if (amount > 0) (std.math.tanh(steep * (x - pivot)) - from) / over else pivot + std.math.atanh(from + x * over) / steep;
}

/// All that is done to a picture, ready to be done to each pixel.
pub const Development = struct {
    kind: Kind,
    levels: Levels,
    /// From stretched to finished codes.
    curves: [3]Curve,
    /// Of `Filters`.
    odds: [3]f32,

    pub fn of(levels: Levels, s: *const Settings, filters: Filters) Development {
        const l = if (s.kind == .positive) levels.softened(s.soft) else levels;
        const n = points(&l, s.kind);
        var out: Development = .{ .kind = s.kind, .levels = l, .curves = @splat(.{ .len = n }), .odds = filters.odds(s.kind) };
        for (&out.curves, 0..) |*curve, channel| for (curve.points[0..n], 0..) |*p, i| {
            const u = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n - 1));
            p.* = .{ u, s.shape(levels.mean, channel, u) };
        };
        return out;
    }

    /// Fewer where a channel has few codes, or the curve would follow noise.
    fn points(l: *const Levels, kind: Kind) usize {
        if (kind == .positive) return 7;
        var least: f32 = 1;
        for (l.low, l.high) |low, high| least = @min(least, high - low);
        const width = @round(least * Histogram.last);
        return if (width <= 30) 3 else if (width <= 70) 5 else if (width < 128) 7 else 9;
    }

    /// From codes of the scan to finished ones.
    pub fn finish(d: *const Development, codes: [3]f32) [3]f32 {
        var out = d.levels.stretch(d.kind, codes);
        for (&out, &d.curves, d.odds) |*v, *curve, k| {
            const u = unit(curve.eval(v.*));
            v.* = u * k / (1 + u * (k - 1));
        }
        return out;
    }

    /// Both are linear light in FWG. The channels don't mix.
    pub fn apply(d: *const Development, scan: [3]f32) [3]f32 {
        var out = d.finish(codesOf(scan));
        for (&out) |*v| v.* = srgb.toLight(v.*);
        return out;
    }
};

/// Within 0 to 1; what is no number becomes 0.
fn unit(v: f32) f32 {
    return @min(1, @max(0, v));
}

// ---------------------------------------------------------------- tests

const expect = std.testing.expect;
const near = std.testing.expectApproxEqAbs;

test "tones of a negative are those of the reference" {
    // Worked out apart from this code, in 64 bits.
    const Case = struct { mean: f32, green: f32, blue: f32, channel: usize, want: [9]f32 };
    for ([_]Case{
        .{ .mean = 0.455, .green = 0, .blue = 0, .channel = 0, .want = .{ 0.0078431, 0.0997419, 0.2162123, 0.3448541, 0.4798332, 0.6163488, 0.7498548, 0.8762843, 0.9921569 } },
        .{ .mean = 0.3, .green = -34, .blue = -68, .channel = 0, .want = .{ 0.0078431, 0.0802917, 0.1844772, 0.3078450, 0.4432278, 0.5850272, 0.7274699, 0.8649051, 0.9921569 } },
        .{ .mean = 0.3, .green = -34, .blue = -68, .channel = 1, .want = .{ 0.0078431, 0.1500960, 0.2875523, 0.4220557, 0.5520235, 0.6755248, 0.7908552, 0.8964514, 0.9921569 } },
        .{ .mean = 0.3, .green = -34, .blue = -68, .channel = 2, .want = .{ 0.0078431, 0.2223401, 0.3750943, 0.5082998, 0.6273101, 0.7341819, 0.8300792, 0.9156170, 0.9921569 } },
        .{ .mean = 0.6, .green = 20, .blue = -10, .channel = 1, .want = .{ 0.0078431, 0.0996840, 0.2161210, 0.3447503, 0.4797326, 0.6162640, 0.7497948, 0.8762541, 0.9921569 } },
        .{ .mean = 0.6, .green = 20, .blue = -10, .channel = 2, .want = .{ 0.0078431, 0.1871435, 0.3340236, 0.4688251, 0.5934657, 0.7081572, 0.8128328, 0.9072353, 0.9921569 } },
    }) |c| {
        const s: Settings = .{ .balance = .{ .green = c.green, .blue = c.blue } };
        for (c.want, 0..) |want, i| try near(want, s.shape(c.mean, c.channel, @as(f32, @floatFromInt(i)) / 8), 2e-6);
    }
}

test "contrast" {
    for ([_]f32{ 0, 0.1239109, 0.2414983, 0.3575013, 0.4741167, 0.5936126, 0.7186087, 0.8524718, 1 }, 0..) |want, i| {
        try near(want, contrasted(@as(f32, @floatFromInt(i)) / 8, -10), 2e-6);
    }
    for ([_]f32{ -100, -10, 10, 100 }) |amount| {
        var last: f32 = 0;
        for (0..10_001) |i| {
            const u = @as(f32, @floatFromInt(i)) / 10_000;
            const got = contrasted(u, amount);
            try expect(got >= last - 1e-5 and got <= 1 + 1e-5);
            if (u < 0.101) try near(u, got, 0.02); // no step where it begins
            last = got;
        }
    }
}

test "the balance makes greys grey, whatever else there is" {
    const want: Balance = .{ .green = 15, .blue = -5 };
    var g: Greys = .{};
    for (0..1000) |i| {
        const v = 0.05 + 0.9 * @as(f32, @floatFromInt(i)) / 1000;
        g.add(.{ v, std.math.pow(f32, v, Balance.divisor(want.green)), std.math.pow(f32, v, Balance.divisor(want.blue)) });
        // Twice as many leaves.
        for (0..2) |_| g.add(.{ 0.4 * v, 0.9 * v, 0.2 * v });
    }
    // Part of the way is the typical balance.
    const got = g.balance();
    try near(want.green, got.green, 4);
    try near(want.blue, got.blue, 8);
    try std.testing.expectEqual(Balance.typical, (Greys{}).balance());
}

test "levels" {
    var h: Histogram = .{};
    for (&h.counts, 0..) |*bins, c| {
        const from = 40 + 20 * c;
        for (bins[from .. from + 101]) |*n| n.* = 1000;
        bins[2] = 5; // dust
        bins[250] = 20; // a hole
    }
    const l = Levels.of(&h, .negative).?;
    for (l.low, l.high, 0..) |low, high, c| {
        try near(@as(f32, @floatFromInt(40 + 20 * c)) / 255, low, 1e-6);
        try near(@as(f32, @floatFromInt(140 + 20 * c)) / 255, high, 1e-6);
    }
    try near(0.5, l.mean, 0.01);
    // All get the same share of more room.
    const soft = l.softened(3);
    for (l.low, l.high, soft.high) |low, high, got| try near(1.03, (got - low) / (high - low), 1e-5);
    try expect(Levels.of(&.{}, .negative) == null);
}

/// What a scan of a color negative lets through, for light of the scene: an
/// orange mask, and layers of different contrast.
fn negative(scene: [3]f32) [3]f32 {
    const base = [3]f32{ 0.05, 0.2, 0.35 };
    const steepness = [3]f32{ 0.55, 0.62, 0.7 };
    var out: [3]f32 = undefined;
    for (&out, scene, base, steepness) |*o, v, b, k| {
        o.* = 0.7 * std.math.pow(f32, 10, -b - k * @max(0, @log10(v / 0.004)));
    }
    return out;
}

test "a negative becomes a picture" {
    // Greys of nine stops, with a border of bare light and some colored things.
    const w = 100;
    const scan = try std.testing.allocator.alloc([3]f32, w * w);
    defer std.testing.allocator.free(scan);
    for (scan, 0..) |*p, i| {
        const x = i % w;
        const y = i / w;
        const v = 0.004 * @exp2(9 * @as(f32, @floatFromInt(x)) / w);
        p.* = if (x < 4 or y < 4) @splat(1) else negative(if (y % 20 == 0) .{ v, v / 2, v / 2 } else if (y % 20 == 1) .{ v / 2, v / 2, v } else @splat(v));
    }
    const m = Measured.of(scan, w, .negative).?;
    const s: Settings = .of(.negative, &m);
    const d: Development = .of(m.levels, &s, .{});
    var last: f32 = -1;
    for (10..90) |x| {
        const v = 0.004 * @exp2(9 * @as(f32, @floatFromInt(x)) / w);
        const got = d.finish(codesOf(negative(@splat(v))));
        // Lighter in the scene is lighter in the picture, and grey stays about grey.
        try expect(got[1] >= last);
        last = got[1];
        try expect(@max(got[0], got[1], got[2]) - @min(got[0], got[1], got[2]) < 0.06);
    }
    const red = d.finish(codesOf(negative(.{ 0.3, 0.08, 0.08 })));
    try expect(red[0] > red[1] + 0.1 and red[0] > red[2] + 0.1);
}

test "a positive is only stretched" {
    const levels: Levels = .{ .low = .{ 0.1, 0.15, 0.2 }, .high = .{ 0.9, 0.8, 0.7 }, .mean = 0.3 };
    const s: Settings = .of(.positive, &.{ .levels = levels });
    const d: Development = .of(levels, &s, .{});
    for (0..11) |i| {
        const u = @as(f32, @floatFromInt(i)) / 10;
        var codes: [3]f32 = undefined;
        for (&codes, d.levels.low, d.levels.high) |*v, low, high| v.* = low + u * (high - low);
        for (d.finish(codes)) |v| try near(u, v, 1e-5);
    }
    // White in the wide space is white.
    for (d.apply(@splat(1))) |v| try near(1, v, 1e-5);
}

test "what is no picture does no harm" {
    try expect(Measured.of(&.{}, 0, .negative) == null);
    try expect(Measured.of(&@as([400][3]f32, @splat(@splat(0.5))), 20, .negative) == null);
    const levels: Levels = .{ .low = @splat(0.1), .high = @splat(0.9), .mean = 0 };
    const s: Settings = .{ .balance = .{ .green = 500, .blue = -500 }, .brightness = -100, .contrast = 100 };
    const d: Development = .of(levels, &s, .{});
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    for ([_][3]f32{ @splat(nan), .{ inf, -inf, 0 }, @splat(-5), @splat(1e30) }) |scan| {
        for (d.apply(scan)) |v| try expect(std.math.isFinite(v));
    }
}

test "the dials work as on an enlarger" {
    const levels: Levels = .{ .low = @splat(0.2), .high = @splat(0.8), .mean = 0.5 };
    const s: Settings = .{};
    const grey = [3]f32{ 0.5, 0.5, 0.5 };
    const plain = Development.of(levels, &s, .{}).finish(grey);
    // More yellow filter: less light for the layer that makes yellow, so bluer.
    const yellow = Development.of(levels, &s, .{ .yellow = 10 }).finish(grey);
    try std.testing.expect(yellow[2] > plain[2] + 0.03 and yellow[2] < plain[2] + 0.15);
    try std.testing.expect(yellow[0] == plain[0] and yellow[1] == plain[1]);
    try std.testing.expect(Development.of(levels, &s, .{ .magenta = -10 }).finish(grey)[1] < plain[1]);
    try std.testing.expect(Development.of(levels, &s, .{ .cyan = 10 }).finish(grey)[0] > plain[0]);
    // All three are the same as density.
    const three = Development.of(levels, &s, .{ .cyan = 20, .magenta = 20, .yellow = 20 }).finish(grey);
    const density = Development.of(levels, &s, .{ .density = 20 }).finish(grey);
    for (three, density) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-6);
    // White paper and full black stay.
    for ([_]f32{ 0.1, 0.9 }) |v| {
        const a = Development.of(levels, &.{ .blacks = 0, .whites = 0 }, .{}).finish(@splat(v));
        const b = Development.of(levels, &.{ .blacks = 0, .whites = 0 }, .{ .yellow = 40 }).finish(@splat(v));
        try std.testing.expectApproxEqAbs(a[2], b[2], 1e-5);
    }
    // On paper for slides, yellow filter gives yellow.
    const slide: Settings = .{ .kind = .positive, .auto_tone = false };
    try std.testing.expect(Development.of(levels, &slide, .{ .yellow = 10 }).finish(grey)[2] < Development.of(levels, &slide, .{}).finish(grey)[2]);
}

test "the filters come from the density of the film" {
    // Codes of film that lets a share of the light through.
    const codes = struct {
        fn of(light: [3]f32) [3]f32 {
            var out = light;
            for (&out) |*v| v.* = srgb.toTone(v.*);
            return out;
        }
    };
    // As it is for film with an orange mask: green 25 and blue 60 denser than red.
    const g = std.math.pow(f32, 10, -0.25);
    const b = std.math.pow(f32, 10, -0.6);
    const m: Measured = .{ .levels = .{ .low = codes.of(.{ 0.08, 0.08 * g, 0.08 * b }), .high = codes.of(.{ 0.8, 0.8 * g, 0.8 * b }), .mean = 0.5 } };
    const usual = Filters.needed(&m, .negative, @splat(1));
    try std.testing.expectEqual(Filters{ .magenta = 50, .yellow = 52, .density = 50 }, usual);
    // The same film, if the camera took its light for white.
    const unseen: Measured = .{ .levels = .{ .low = codes.of(@splat(0.08)), .high = codes.of(@splat(0.8)), .mean = 0.5 } };
    try std.testing.expectEqual(usual, Filters.needed(&unseen, .negative, .{ 1, g, b }));
    // A slide without a cast, from clear film to a density of 3.5.
    const slide: Measured = .{ .levels = .{ .low = codes.of(@splat(0.8 * std.math.pow(f32, 10, -3.5))), .high = codes.of(@splat(0.8)), .mean = 0.5 } };
    try std.testing.expectEqual(Filters{ .magenta = 50, .yellow = 50, .density = 50 }, Filters.needed(&slide, .positive, @splat(1)));
    // Another picture gets the same numbers, not the same change.
    const set: Filters = .{ .yellow = 10 };
    try std.testing.expectEqual(Filters{ .yellow = 5 }, set.moved(.{ .yellow = 50 }, .{ .yellow = 55 }));
}
