//! Toning: tints for the dark, the middle and the light parts of the finished
//! picture. The dark and the light ones are as chemical toners give them.
//!
//! It comes last and only adds colour, never changing how light anything is.
//! So all before it, and exported files without toning, stay greyscale.
const std = @import("std");
const srgb = @import("../srgb.zig");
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
    /// other two, most where they meet.
    midtones: Tint = .{ .hue = 40 },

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
            s.mode = .split;
            s.midtones = (Toning{}).midtones;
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
    /// There is no colour in it.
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

fn tint(t: Toning, v: f32) [4]f32 {
    const light = toLight(v);
    const l = std.math.cbrt(light);
    // Pure black and white have no room for colour, and paper has none there.
    const low = 1 - std.math.pow(f32, 1 - @min(l / 0.4, 1), 2);
    const high = 1 - std.math.pow(f32, @max(l - 0.6, 0) / 0.4, 3);
    const middle = 0.55 - 0.35 * std.math.clamp(t.balance, -1, 1);
    const x = std.math.clamp((l - middle + 0.3) / 0.6, 0, 1);
    const share = x * x * (3 - 2 * x);
    const dark = strongest * low * high * (1 - share) * std.math.clamp(t.shadows.amount, 0, 1);
    const bright = strongest * low * high * share * std.math.clamp(t.highlights.amount, 0, 1);
    const hs = std.math.degreesToRadians(t.shadows.hue);
    const hh = std.math.degreesToRadians(t.highlights.hue);
    var a = dark * @cos(hs) + bright * @cos(hh);
    var b = dark * @sin(hs) + bright * @sin(hh);
    if (t.hasMidtones()) {
        const middling = strongest * low * high * 4 * share * (1 - share) * @min(t.midtones.amount, 1);
        const hm = std.math.degreesToRadians(t.midtones.hue);
        a += middling * @cos(hm);
        b += middling * @sin(hm);
    }
    const rgb = colour(light, l, a, b);
    return .{ toTone(rgb[0]) - v, toTone(rgb[1]) - v, toTone(rgb[2]) - v, 0 };
}

/// Linear sRGB with exactly the given light, as close as it gets to an Oklab
/// colour.
fn colour(light: f32, l: f32, a: f32, b: f32) [3]f32 {
    const lms = [3]f32{
        cube(l + 0.3963377774 * a + 0.2158037573 * b),
        cube(l - 0.1055613458 * a - 0.0638541728 * b),
        cube(l - 0.0894841775 * a - 1.2914855480 * b),
    };
    var rgb = [3]f32{
        4.0767416621 * lms[0] - 3.3077115913 * lms[1] + 0.2309699292 * lms[2],
        -1.2684380046 * lms[0] + 2.6097574011 * lms[1] - 0.3413193965 * lms[2],
        -0.0041960863 * lms[0] - 0.7034186147 * lms[1] + 1.7076147010 * lms[2],
    };
    const got = lightOf(rgb);
    if (!(got > 1e-9)) return @splat(light);
    // Less colour where there would be more than fits.
    var k: f32 = 1;
    for (&rgb) |*x| {
        x.* = (x.* - got) * light / got;
        if (x.* > 0) k = @min(k, (1 - light) / x.*) else if (x.* < 0) k = @min(k, -light / x.*);
    }
    for (&rgb) |*x| x.* = std.math.clamp(light + k * x.*, 0, 1);
    return rgb;
}

pub fn lightOf(rgb: [3]f32) f32 {
    return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2];
}

fn cube(v: f32) f32 {
    return v * v * v;
}

/// To show a hue by, display-encoded.
pub fn swatch(hue: f32) [4]f32 {
    const h = std.math.degreesToRadians(hue);
    const l = 0.72;
    const rgb = colour(l * l * l, l, strongest * @cos(h), strongest * @sin(h));
    return .{ toTone(rgb[0]), toTone(rgb[1]), toTone(rgb[2]), 1 };
}

// ---------------------------------------------------------------- tests

const expect = std.testing.expect;

test "without an amount nothing gets a colour" {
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
    // Little of it gets to the ends.
    try expect(cast(t, 0.08) < cast(t, 0.45) / 4);
    try expect(cast(t, 0.95) < cast(t, 0.45) / 4);
    // It moves with the place where the others meet.
    const lower: Table = .of(.{ .mode = .tritone, .midtones = .{ .hue = 250, .amount = 0.5 }, .balance = 1 });
    try expect(cast(lower, 0.2) > cast(t, 0.2));
    // Its hue alone changes nothing.
    var look = looks[1].toning;
    const plain: Table = .of(look);
    look.mode = .tritone;
    look.midtones.hue = 200;
    try std.testing.expectEqual(plain, Table.of(look));
    try expect(look.sameLook(&looks[1].toning));
    // Nor does any of it while there are only two.
    look.midtones.amount = 1;
    try expect(!look.sameLook(&looks[1].toning));
    look.mode = .split;
    try std.testing.expectEqual(plain, Table.of(look));
    try expect(look.sameLook(&looks[1].toning));
    try expect((Toning{ .midtones = .{ .hue = 0, .amount = 1 } }).isNeutral());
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
