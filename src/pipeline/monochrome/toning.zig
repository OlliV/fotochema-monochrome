//! Toning: tints for the dark, the middle and the light parts of the finished
//! picture. The dark and the light ones are as chemical toners give them.
//!
//! It comes last and only adds color, never changing how light anything is.
//! So all before it, and exported files without toning, stay greyscale.
//!
//! Colors are worked out in Fotochema Wide Gamut and only fitted into sRGB as
//! they go into the table.
const std = @import("std");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");
const toLight = srgb.toLight;
const toTone = srgb.toTone;

pub const Tint = extern struct {
    /// Degrees in Oklab: 0 is pink, 70 orange, 110 yellow, 250 blue.
    hue: f32,
    /// 0..1
    amount: f32 = 0,
};

pub const Toning = extern struct {
    shadows: Tint = .{ .hue = 350 },
    highlights: Tint = .{ .hue = 75 },
    /// Which of the two reaches further, -1 for the shadows to 1.
    balance: f32 = 0,
    mode: Mode = .split,
    /// Only with `tritone`, and kept meanwhile without it. Comes on top of the
    /// other two.
    midtones: Tint = .{ .hue = 40 },
    /// How far those of the shadows and highlights reach into each other:
    /// hardly at 0, in a band of the middle tones at 0.5, and as widely as Lift
    /// and Gain do at 1.
    blending: f32 = 0.5,
    /// The same for the midtones: from tones of their own at 0 to all that
    /// Gamma reaches at 1.
    midtone_blending: f32 = 1,

    pub const Mode = enum(u32) { split, tritone };

    pub fn hasMidtones(t: *const Toning) bool {
        return t.mode == .tritone and t.midtones.amount > 0;
    }

    pub fn isNeutral(t: *const Toning) bool {
        return !(t.shadows.amount > 0.0005 or t.highlights.amount > 0.0005 or t.mode == .tritone and t.midtones.amount > 0.0005);
    }

    /// Without any amount the rest changes nothing.
    pub fn sameLook(a: *const Toning, b: *const Toning) bool {
        return a.isNeutral() and b.isNeutral() or std.meta.eql(a.seen(), b.seen());
    }

    /// Without what can't be seen of the midtones.
    fn seen(t: *const Toning) Toning {
        var s = t.*;
        if (!t.hasMidtones()) {
            s.midtones = (Toning{}).midtones;
            s.midtone_blending = (Toning{}).midtone_blending;
        }
        return s;
    }
};

pub const Look = struct { name: []const u8, toning: Toning };

/// To begin with. Selenium takes to the dense silver of the shadows first, and
/// sepia to the thin silver of the highlights.
pub const looks = [_]Look{
    .{ .name = "Selenium", .toning = .{ .shadows = .{ .hue = 350, .amount = 0.2 }, .highlights = .{ .hue = 20, .amount = 0.05 }, .balance = -0.2 } },
    .{ .name = "Sepia", .toning = .{ .shadows = .{ .hue = 58, .amount = 0.36 }, .highlights = .{ .hue = 76, .amount = 0.5 }, .balance = 0.2 } },
    .{ .name = "Gold", .toning = .{ .shadows = .{ .hue = 262, .amount = 0.2 }, .highlights = .{ .hue = 250, .amount = 0.1 } } },
    .{ .name = "Copper", .toning = .{ .shadows = .{ .hue = 32, .amount = 0.45 }, .highlights = .{ .hue = 48, .amount = 0.4 } } },
    .{ .name = "Iron blue", .toning = .{ .shadows = .{ .hue = 256, .amount = 0.65 }, .highlights = .{ .hue = 238, .amount = 0.35 }, .balance = -0.1 } },
    .{ .name = "Split", .toning = .{ .shadows = .{ .hue = 350, .amount = 0.22 }, .highlights = .{ .hue = 76, .amount = 0.42 }, .balance = 0.1 } },
};

/// What to add to each tone. Shared with shaders.metal.
pub const Table = struct {
    pub const size = 256;
    /// Red, green, blue, and nothing.
    data: [size][4]f32 = @splat(@splat(0)),
    /// There is no color in it.
    neutral: bool = true,

    pub fn of(t: Toning) Table {
        var out: Table = .{ .neutral = t.isNeutral() };
        if (out.neutral) return out;
        for (&out.data, 0..) |*d, i| d.* = tint(t, @as(f32, @floatFromInt(i)) / (size - 1));
        return out;
    }

    /// Display-encoded sRGB for a display-encoded tone.
    pub fn apply(t: *const Table, v: f32) [3]f32 {
        const f = std.math.clamp(v, 0, 1) * (size - 1);
        const i: usize = @min(size - 2, @as(usize, @intFromFloat(f)));
        const part = f - @as(f32, @floatFromInt(i));
        var out: [3]f32 = undefined;
        for (&out, t.data[i][0..3], t.data[i + 1][0..3]) |*o, a, b| o.* = v + std.math.lerp(a, b, part);
        return out;
    }

    /// The same for thumbnails, which have 256 tones.
    pub fn palette(t: *const Table) [size][4]u8 {
        var out: [size][4]u8 = undefined;
        for (&out, t.data, 0..) |*o, d, i| {
            const v = @as(f32, @floatFromInt(i)) / (size - 1);
            for (o[0..3], d[0..3]) |*x, add| x.* = @intFromFloat(std.math.clamp(v + add, 0, 1) * 255 + 0.5);
            o[3] = 255;
        }
        return out;
    }
};

const strongest = 0.12; // Oklab chroma

/// How much of each tint a tone gets, 0..1.
const Shares = struct { shadows: f32, midtones: f32 = 0, highlights: f32 };

fn shares(t: Toning, v: f32, l: f32) Shares {
    const balance = std.math.clamp(t.balance, -1, 1);
    const middle = 0.55 - 0.35 * balance;
    const ends: Zones = .of(l, middle, t.blending, t.mode == .tritone);
    const between: Zones = .of(l, middle, t.midtone_blending, true);

    // What a little of Lift, Gamma and Gain does to a tone, as in DaVinci
    // Resolve: v + lift * (1 - v), v ^ (1 / gamma) and v * gain. That of
    // Gamma is -v * ln v, most at 1 / e, and here 1 there.
    const x = std.math.pow(f32, std.math.clamp(v, 0, 1), @exp2(-1.5 * balance));
    return .{
        .shadows = std.math.lerp(1 - ends.above, 1 - x, ends.spread),
        .midtones = std.math.lerp(between.above * (1 - between.high) / between.most, if (x > 0) -std.math.e * x * @log(x) else 0, between.spread),
        .highlights = std.math.lerp(ends.high, x, ends.spread),
    };
}

/// Where a tone is between the shadows, the midtones and the highlights.
const Zones = struct {
    /// Past the shadows, and in the highlights, 0..1.
    above: f32,
    high: f32,
    /// Most that can be past the one and not in the other.
    most: f32,
    /// How far to go from here to Lift, Gamma and Gain.
    spread: f32,

    /// From a blending of 0.5 down the zones part, and from there up they
    /// spread. `three` leaves room for the midtones once they have parted.
    fn of(l: f32, middle: f32, blending: f32, three: bool) Zones {
        const b = std.math.clamp(blending, 0, 1);
        const parted = @max(1 - 2 * b, 0);
        const soft = 0.3 - 0.25 * parted;
        const gap: f32 = if (three) 0.15 * parted else 0;
        const top = ramp(middle, middle - gap, soft);
        return .{
            .above = ramp(l, middle - gap, soft),
            .high = ramp(l, middle + gap, soft),
            .most = top * top,
            .spread = @max(2 * b - 1, 0),
        };
    }
};

/// From 0 to 1 around `middle`, within `soft` to either side.
fn ramp(l: f32, middle: f32, soft: f32) f32 {
    const x = std.math.clamp((l - middle + soft) / (2 * soft), 0, 1);
    return x * x * (3 - 2 * x);
}

fn tint(t: Toning, v: f32) [4]f32 {
    const light = toLight(v);
    const l = std.math.cbrt(light);
    // Pure black and white have no room for color, and paper has none there.
    const low = 1 - std.math.pow(f32, 1 - @min(l / 0.4, 1), 2);
    const high = 1 - std.math.pow(f32, @max(l - 0.6, 0) / 0.4, 3);
    const share = shares(t, v, l);
    const dark = strongest * low * high * share.shadows * std.math.clamp(t.shadows.amount, 0, 1);
    const bright = strongest * low * high * share.highlights * std.math.clamp(t.highlights.amount, 0, 1);
    const hs = std.math.degreesToRadians(t.shadows.hue);
    const hh = std.math.degreesToRadians(t.highlights.hue);
    var a = dark * @cos(hs) + bright * @cos(hh);
    var b = dark * @sin(hs) + bright * @sin(hh);
    if (t.hasMidtones()) {
        const middling = strongest * low * high * share.midtones * @min(t.midtones.amount, 1);
        const hm = std.math.degreesToRadians(t.midtones.hue);
        a += middling * @cos(hm);
        b += middling * @sin(hm);
    }
    const rgb = color(light, l, a, b);
    return .{ toTone(rgb[0]) - v, toTone(rgb[1]) - v, toTone(rgb[2]) - v, 0 };
}

/// Linear sRGB with exactly the given light, as close as it gets to an Oklab
/// color.
///
/// Where there is more color than fits, mixing it with grey keeps the most of
/// it but turns the hue: yellow goes brown in the shadows, and red purple. Less
/// of it in Oklab keeps the hue, but makes dark blue dull. So the hue is kept
/// as far as that costs hardly any color. `fwg.Compressor` would make strong
/// tints lighter.
fn color(light: f32, l: f32, a: f32, b: f32) [3]f32 {
    const wide = lit(light, l, a, b) orelse return @splat(light);
    if (inside(wide)) |rgb| return rgb;
    const strong = greyed(light, wide);
    const true_hue = weakened(light, l, a, b);
    const most = chromaOf(strong);
    if (most < 1e-4) return strong;
    // All of the hue if none of the color is lost, nothing from 30% on.
    const keep = ramp(chromaOf(true_hue) / most, 0.85, 0.15);
    // Both have the same light and fit, and so does what lies between.
    var out: [3]f32 = undefined;
    for (&out, strong, true_hue) |*o, x, y| o.* = std.math.lerp(x, y, keep);
    return out;
}

/// The color in the wide space, brought to the given light.
fn lit(light: f32, l: f32, a: f32, b: f32) ?[3]f32 {
    var wide = fwg.fromOklab(l, a, b);
    const got = fwg.lightOf(wide);
    if (!(got > 1e-9)) return null;
    for (&wide) |*x| x.* *= light / got;
    return wide;
}

/// Linear sRGB of what fits into it, for the screen and for files.
fn inside(wide: [3]f32) ?[3]f32 {
    var rgb = matrices.times(comptime fwg.outOf(color_spaces.srgb), wide);
    for (&rgb) |*x| {
        if (x.* < -1e-6 or x.* > 1 + 1e-6) return null;
        x.* = std.math.clamp(x.*, 0, 1);
    }
    return rgb;
}

/// Mixed with grey of the same light until it fits into sRGB.
fn greyed(light: f32, wide: [3]f32) [3]f32 {
    var rgb = matrices.times(comptime fwg.outOf(color_spaces.srgb), wide);
    var k: f32 = 1;
    for (&rgb) |*x| {
        x.* -= light;
        if (x.* > 0) k = @min(k, (1 - light) / x.*) else if (x.* < 0) k = @min(k, -light / x.*);
    }
    for (&rgb) |*x| x.* = std.math.clamp(light + k * x.*, 0, 1);
    return rgb;
}

/// The most of the same hue that fits into sRGB.
fn weakened(light: f32, l: f32, a: f32, b: f32) [3]f32 {
    var best: [3]f32 = @splat(light);
    var fits: f32 = 0;
    var too_much: f32 = 1;
    for (0..20) |_| {
        const part = (fits + too_much) / 2;
        const rgb = if (lit(light, l, a * part, b * part)) |wide| inside(wide) else null;
        if (rgb) |x| {
            fits = part;
            best = x;
        } else too_much = part;
    }
    return best;
}

fn chromaOf(rgb: [3]f32) f32 {
    return fwg.chroma(matrices.times(comptime fwg.into(color_spaces.srgb), rgb));
}

/// How much light there is in linear sRGB.
pub fn lightOf(rgb: [3]f32) f32 {
    return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2];
}

/// To show a hue by, display-encoded.
pub fn swatch(hue: f32) [4]f32 {
    const h = std.math.degreesToRadians(hue);
    const l = 0.72;
    const rgb = color(l * l * l, l, strongest * @cos(h), strongest * @sin(h));
    return .{ toTone(rgb[0]), toTone(rgb[1]), toTone(rgb[2]), 1 };
}

// ---------------------------------------------------------------- tests

const expect = std.testing.expect;

test "without an amount nothing gets a color" {
    const none: Table = .of(.{ .shadows = .{ .hue = 200 }, .balance = 0.7 });
    try expect(none.neutral);
    for ([_]f32{ 0, 0.013, 0.5, 1 }) |v| try std.testing.expectEqual([3]f32{ v, v, v }, none.apply(v));
    try expect((Toning{ .balance = 0.5 }).sameLook(&.{}));
    try expect(!looks[0].toning.sameLook(&.{}));
}

test "toning keeps black, white and how light everything is" {
    for (looks) |look| {
        const t: Table = .of(look.toning);
        try expect(!t.neutral);
        for ([_]f32{ 0, 1 }) |v| for (t.apply(v)) |x| try std.testing.expectApproxEqAbs(v, x, 1e-4);
        var last: f32 = -1;
        for (0..1000) |i| {
            const v = @as(f32, @floatFromInt(i)) / 999;
            const rgb = t.apply(v);
            for (rgb) |x| try expect(x >= -1e-4 and x <= 1.0001);
            const seen = toTone(lightOf(.{ toLight(rgb[0]), toLight(rgb[1]), toLight(rgb[2]) }));
            try std.testing.expectApproxEqAbs(v, seen, 0.5 / 255.0);
            try expect(seen > last);
            last = seen;
        }
    }
    // Even at full strength in every hue.
    for (0..36) |i| {
        const hue: f32 = @floatFromInt(i * 10);
        const t: Table = .of(.{ .shadows = .{ .hue = hue, .amount = 1 }, .mode = .tritone, .midtones = .{ .hue = hue, .amount = 1 }, .highlights = .{ .hue = 360 - hue, .amount = 1 } });
        for (0..256) |k| {
            const v = @as(f32, @floatFromInt(k)) / 255;
            const rgb = t.apply(v);
            for (rgb) |x| try expect(x >= -1e-4 and x <= 1.0001);
            try std.testing.expectApproxEqAbs(v, toTone(lightOf(.{ toLight(rgb[0]), toLight(rgb[1]), toLight(rgb[2]) })), 1e-3);
        }
    }
}

test "midtones get a tint of their own" {
    const t: Table = .of(.{ .mode = .tritone, .midtones = .{ .hue = 250, .amount = 0.5 } });
    try expect(!t.neutral);
    const cast = struct {
        fn of(table: Table, v: f32) f32 {
            const rgb = table.apply(v);
            return rgb[2] - rgb[0];
        }
    }.of;
    try expect(cast(t, 0.45) > 0.05);
    // It reaches far both ways, but not to the ends, unless it is held back.
    const narrow: Table = .of(.{ .mode = .tritone, .midtones = .{ .hue = 250, .amount = 0.5 }, .midtone_blending = 0.5 });
    for ([_]f32{ 0.12, 0.8 }) |v| {
        try expect(cast(t, v) > cast(t, 0.45) / 4);
        try expect(cast(narrow, v) < cast(narrow, 0.45) / 4);
    }
    for ([_]f32{ 0.01, 0.98 }) |v| try expect(cast(t, v) < cast(t, 0.45) / 4);
    // It moves with the place where the others meet.
    const lower: Table = .of(.{ .mode = .tritone, .midtones = .{ .hue = 250, .amount = 0.5 }, .balance = 1 });
    try expect(cast(lower, 0.2) > cast(t, 0.2));
    // Its hue alone changes nothing.
    var three = looks[1].toning;
    three.mode = .tritone;
    var look = three;
    look.midtones.hue = 200;
    look.midtone_blending = 0;
    try std.testing.expectEqual(Table.of(three), Table.of(look));
    try expect(look.sameLook(&three));
    // Without it the other two look the same as when split.
    try std.testing.expectEqual(Table.of(looks[1].toning), Table.of(three));
    look.midtones.amount = 1;
    try expect(!look.sameLook(&three));
    // Nor does any of it while there are only two.
    look.mode = .split;
    try std.testing.expectEqual(Table.of(looks[1].toning), Table.of(look));
    try expect(look.sameLook(&looks[1].toning));
    try expect((Toning{ .midtones = .{ .hue = 0, .amount = 1 } }).isNeutral());
}

test "blending goes from zones to Lift, Gamma and Gain" {
    const t: Toning = .{ .mode = .tritone, .blending = 1 };
    const of = struct {
        fn of(x: Toning, v: f32) Shares {
            return shares(x, v, std.math.cbrt(toLight(v)));
        }
    }.of;
    for ([_][4]f32{
        .{ 0, 1, 0, 0 },
        .{ 0.1, 0.9, 0.626, 0.1 },
        .{ 0.3679, 0.632, 1, 0.368 },
        .{ 0.5, 0.5, 0.942, 0.5 },
        .{ 0.8, 0.2, 0.485, 0.8 },
        .{ 1, 0, 0, 1 },
    }) |want| {
        const got = of(t, want[0]);
        try std.testing.expectApproxEqAbs(want[1], got.shadows, 1e-3);
        try std.testing.expectApproxEqAbs(want[2], got.midtones, 1e-3);
        try std.testing.expectApproxEqAbs(want[3], got.highlights, 1e-3);
    }
    // With none, each of three has tones to itself, and so has each of two.
    const none: Toning = .{ .mode = .tritone, .blending = 0, .midtone_blending = 0 };
    for ([_][4]f32{ .{ 0.15, 1, 0, 0 }, .{ 0.45, 0, 1, 0 }, .{ 0.8, 0, 0, 1 } }) |want| {
        const got = of(none, want[0]);
        try std.testing.expectApproxEqAbs(want[1], got.shadows, 1e-3);
        try std.testing.expectApproxEqAbs(want[2], got.midtones, 1e-3);
        try std.testing.expectApproxEqAbs(want[3], got.highlights, 1e-3);
    }
    try std.testing.expectApproxEqAbs(1, of(.{ .blending = 0 }, 0.35).shadows, 1e-3);
    try std.testing.expectApproxEqAbs(1, of(.{ .blending = 0 }, 0.6).highlights, 1e-3);
    for ([_]Toning.Mode{ .split, .tritone }) |mode| for (0..11) |i| {
        const blending = @as(f32, @floatFromInt(i)) / 10;
        // Never the wrong way round, nor more than all of a tint.
        var last: Shares = .{ .shadows = 1, .highlights = 0 };
        for (0..101) |k| {
            const got = of(.{ .mode = mode, .blending = blending, .midtone_blending = blending }, @as(f32, @floatFromInt(k)) / 100);
            try expect(got.shadows <= last.shadows + 1e-5 and got.highlights >= last.highlights - 1e-5);
            for ([_]f32{ got.shadows, got.midtones, got.highlights }) |s| try expect(s >= -1e-5 and s <= 1.0001);
            last = got;
        }
        // Balance moves all of it the same way.
        const more = of(.{ .mode = mode, .blending = blending, .balance = 0.5 }, 0.45);
        const less = of(.{ .mode = mode, .blending = blending, .balance = -0.5 }, 0.45);
        try expect(more.highlights > less.highlights and more.shadows < less.shadows);
    };
}

test "split toning looks as it always did" {
    // Pictures toned before there were three must not change.
    for ([_]struct { usize, [3][3]f32 }{
        .{ 0, .{ .{ 0.03699, -0.01393, 0.00886 }, .{ 0.03822, -0.01281, 0.00602 }, .{ 0.01519, -0.00424, -0.00342 } } },
        .{ 1, .{ .{ 0.06058, -0.01656, -0.08040 }, .{ 0.08272, -0.01658, -0.13624 }, .{ 0.07487, -0.01187, -0.13225 } } },
        .{ 5, .{ .{ 0.04073, -0.01523, 0.00674 }, .{ 0.06347, -0.01447, -0.06963 }, .{ 0.06307, -0.00969, -0.11028 } } },
    }) |want| {
        const t: Table = .of(looks[want[0]].toning);
        for ([_]usize{ 40, 115, 200 }, want[1]) |i, rgb| {
            for (rgb, t.data[i][0..3]) |x, got| try std.testing.expectApproxEqAbs(x, got, 2e-5);
        }
    }
}

test "the strongest tints keep their hue, or else their color" {
    // Three full ones of the same hue, most of which don't fit into sRGB.
    // Pictures toned like this must not change.
    for ([_]struct { f32, [3][3]f32 }{
        .{ 0, .{ .{ 0.17871, -0.15686, 0.00583 }, .{ 0.42679, -0.45098, 0.01392 }, .{ 0.21569, -0.08217, 0.00558 } } },
        .{ 60, .{ .{ 0.19110, -0.15487, -0.15686 }, .{ 0.27615, -0.11078, -0.45098 }, .{ 0.21569, -0.05668, -0.28081 } } },
        .{ 95, .{ .{ 0.04865, -0.00817, -0.15686 }, .{ 0.08295, -0.00633, -0.45098 }, .{ 0.11673, -0.00669, -0.50747 } } },
        .{ 210, .{ .{ -0.15686, 0.01802, 0.05891 }, .{ -0.45098, 0.04665, 0.11109 }, .{ -0.78431, 0.07778, 0.18093 } } },
        .{ 260, .{ .{ -0.15686, -0.08806, 0.36622 }, .{ -0.45098, -0.03704, 0.53106 }, .{ -0.12183, 0.00676, 0.21569 } } },
    }) |want| {
        const full: Tint = .{ .hue = want[0], .amount = 1 };
        const t: Table = .of(.{ .shadows = full, .mode = .tritone, .midtones = full, .highlights = full });
        for ([_]usize{ 40, 115, 200 }, want[1]) |i, rgb| {
            for (rgb, t.data[i][0..3]) |x, got| try std.testing.expectApproxEqAbs(x, got, 5e-5);
        }
    }
    // Yellow loses no color by keeping its hue, so it does; dark blue would.
    const l = 0.28;
    const light = l * l * l;
    for ([_]struct { f32, f32, bool }{ .{ 100, strongest, true }, .{ 260, 2.5 * strongest, false } }) |x| {
        const h = std.math.degreesToRadians(x[0]);
        const a = x[1] * @cos(h);
        const b = x[1] * @sin(h);
        const got = color(light, l, a, b);
        const other = if (x[2]) weakened(light, l, a, b) else greyed(light, lit(light, l, a, b).?);
        for (other, got) |want, y| try std.testing.expectApproxEqAbs(want, y, 1e-3);
    }
}

test "shadows and highlights get their own tint" {
    const t: Table = .of(.{ .shadows = .{ .hue = 250, .amount = 0.5 }, .highlights = .{ .hue = 75, .amount = 0.5 } });
    const dark = t.apply(0.2);
    const bright = t.apply(0.85);
    try expect(dark[2] > dark[0] + 0.02);
    try expect(bright[0] > bright[2] + 0.02);
    // Balance lets one reach further.
    const more: Table = .of(.{ .shadows = .{ .hue = 250, .amount = 0.5 }, .highlights = .{ .hue = 75, .amount = 0.5 }, .balance = 0.8 });
    try expect(more.apply(0.4)[2] < t.apply(0.4)[2]);
    const pal = t.palette();
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pal[0]);
    try std.testing.expectEqual([4]u8{ 255, 255, 255, 255 }, pal[255]);
}
