//! Fotochema Wide Gamut (FWG), the space that color is worked out in: linear
//! light, relative to white, with primaries wide enough for the usual
//! spaces of photographs. `docs/fwg/spec.html` defines it, and
//! `docs/fwg/fwg_reference.json` has the numbers it is tested against.
//!
//! Nothing is limited to 0..1 in here. What is shown or written has to be
//! fitted into its own space on the way out.
const std = @import("std");

/// Row by row, for multiplying columns.
pub const Matrix = [3][3]f64;

pub const Space = struct {
    /// x and y of red, green, and blue.
    primaries: [3][2]f64,
    /// XYZ of the white they are relative to.
    white: [3]f64 = d65,
};

pub const d65 = xyzOf(.{ 0.3127, 0.3290 });
/// That of ICC profiles.
pub const d50 = [3]f64{ 0.9642, 1, 0.8249 };

pub const wide: Space = .{ .primaries = .{ .{ 0.8, 0.292 }, .{ 0.02, 1.05 }, .{ 0.071, -0.075 } } };
pub const srgb: Space = .{ .primaries = .{ .{ 0.64, 0.33 }, .{ 0.3, 0.6 }, .{ 0.15, 0.06 } } };
pub const display_p3: Space = .{ .primaries = .{ .{ 0.68, 0.32 }, .{ 0.265, 0.69 }, .{ 0.15, 0.06 } } };
pub const adobe_rgb: Space = .{ .primaries = .{ .{ 0.64, 0.33 }, .{ 0.21, 0.71 }, .{ 0.15, 0.06 } } };
pub const rec2020: Space = .{ .primaries = .{ .{ 0.708, 0.292 }, .{ 0.17, 0.797 }, .{ 0.131, 0.046 } } };
pub const prophoto: Space = .{ .primaries = .{ .{ 0.7347, 0.2653 }, .{ 0.1596, 0.8404 }, .{ 0.0366, 0.0001 } }, .white = d50 };
pub const acescg: Space = .{ .primaries = .{ .{ 0.713, 0.293 }, .{ 0.165, 0.83 }, .{ 0.128, 0.044 } }, .white = xyzOf(.{ 0.32168, 0.33767 }) };

/// FWG to XYZ, relative to either white.
pub const to_xyz_d65 = toXyz(wide);
pub const to_xyz_d50 = product(adaptation(d65, d50), to_xyz_d65);

/// How much light there is in each channel. That of blue is negative, so never
/// divide by the sum without looking at it.
pub const light: [3]f32 = .{ @floatCast(to_xyz_d65[1][0]), @floatCast(to_xyz_d65[1][1]), @floatCast(to_xyz_d65[1][2]) };

/// Linear light of another space to FWG.
pub fn into(space: Space) Matrix {
    @setEvalBranchQuota(20_000);
    return product(inverse(to_xyz_d65), product(adaptation(space.white, d65), toXyz(space)));
}

/// FWG to linear light of another space, which may be below 0 or above 1 there.
pub fn outOf(space: Space) Matrix {
    return inverse(into(space));
}

pub fn lightOf(rgb: [3]f32) f32 {
    return light[0] * rgb[0] + light[1] * rgb[1] + light[2] * rgb[2];
}

/// `m` times `v`, in 32 bits. The matrices are worked out while compiling.
pub fn times(comptime m: Matrix, v: [3]f32) [3]f32 {
    var out: [3]f32 = undefined;
    inline for (&out, m) |*o, r| {
        const by = comptime [3]f32{ @floatCast(r[0]), @floatCast(r[1]), @floatCast(r[2]) };
        o.* = by[0] * v[0] + by[1] * v[1] + by[2] * v[2];
    }
    return out;
}

// ---- Oklab

// Ottosson's cone responses to linear sRGB. Going through sRGB keeps greys
// exactly grey; his matrix for XYZ was made for a slightly different D65.
const srgb_of_cones: Matrix = .{
    .{ 4.0767416621, -3.3077115913, 0.2309699292 },
    .{ -1.2684380046, 2.6097574011, -0.3413193965 },
    .{ -0.0041960863, -0.7034186147, 1.7076147010 },
};

/// FWG of a color in Oklab.
pub fn fromOklab(l: f32, a: f32, b: f32) [3]f32 {
    var roots = times(roots_of_oklab, .{ l, a, b });
    for (&roots) |*v| v.* = cube(v.*);
    return times(of_cones, roots);
}

/// FWG to cone responses, whose cube roots `oklab_of_roots` makes Oklab of.
pub const to_cones = inverse(product(into(srgb), srgb_of_cones));
pub const of_cones = product(into(srgb), srgb_of_cones);
pub const oklab_of_roots: Matrix = .{
    .{ 0.2104542553, 0.7936177850, -0.0040720468 },
    .{ 1.9779984951, -2.4285922050, 0.4505937099 },
    .{ 0.0259040371, 0.7827717662, -0.8086757660 },
};

pub const roots_of_oklab: Matrix = .{
    .{ 1, 0.3963377774, 0.2158037573 },
    .{ 1, -0.1055613458, -0.0638541728 },
    .{ 1, -0.0894841775, -1.2914855480 },
};

/// The strength of a color in Oklab.
pub fn chroma(rgb: [3]f32) f32 {
    var m = times(to_cones, rgb);
    for (&m) |*x| x.* = std.math.cbrt(x.*);
    const lab = times(oklab_of_roots, m);
    return @sqrt(lab[1] * lab[1] + lab[2] * lab[2]);
}

pub fn cube(v: f32) f32 {
    return v * v * v;
}

// ---- FWG Log

const knee = 0.18 / 32.0;
const per_unit = 16 * std.math.ln2;

/// Linear light to FWG Log: a 1/16 for each stop, and middle grey at 0.375.
/// Straight through black, so what is negative stays so.
pub fn toLog(v: f32) f32 {
    const a = @abs(v) * @as(f32, 1.0 / knee);
    const a2 = a * a;
    // One formula alone is imprecise near 0 and overflows at the top.
    const h = if (a < 0.125)
        a * (1 + a2 * (-1.0 / 6.0 + a2 * (3.0 / 40.0 - a2 * (15.0 / 336.0))))
    else if (a < 4096)
        @log(a + @sqrt(a2 + 1))
    else
        @log(a) + @as(f32, std.math.ln2);
    return std.math.copysign(h * @as(f32, 1.0 / per_unit), v);
}

pub fn fromLog(v: f32) f32 {
    const u = @abs(v) * @as(f32, per_unit);
    const uu = u * u;
    const h = if (u < 0.5) u * (1 + uu * (1.0 / 6.0 + uu * (1.0 / 120.0 + uu / 5040.0))) else blk: {
        const e = @exp(u);
        break :blk 0.5 * (e - 1 / e);
    };
    return std.math.copysign(h * @as(f32, knee), v);
}

// ---- fitting into a smaller space

/// The curve of the ACES Reference Gamut Compression: brings what is up to
/// `limits` away from the strongest channel into the space. It takes
/// 80% of the way there as it is. This changes how light a color is, and
/// leaves what is above 1, so toning doesn't use it.
/// What a finished picture in color can be in, on the screen and in files. Both have the
/// tone curve of sRGB.
pub const Gamut = enum {
    srgb,
    display_p3,

    /// From FWG, as linear light.
    pub fn matrix(g: Gamut) Matrix {
        return switch (g) {
            inline else => |own| comptime outOf(spaceOf(own)),
        };
    }
    /// A color of FWG in it, before fitting.
    pub fn of(g: Gamut, v: [3]f32) [3]f32 {
        return switch (g) {
            inline else => |own| times(comptime outOf(spaceOf(own)), v),
        };
    }
    /// How much its red, green and blue add to how light a color is.
    pub fn weights(g: Gamut) [3]f32 {
        return switch (g) {
            .srgb => .{ 0.2126, 0.7152, 0.0722 },
            .display_p3 => comptime blk: {
                const row = product(to_xyz_d65, into(display_p3))[1];
                break :blk .{ @floatCast(row[0]), @floatCast(row[1]), @floatCast(row[2]) };
            },
        };
    }
    pub fn compressor(g: Gamut) Compressor {
        return switch (g) {
            .srgb => .to_srgb,
            .display_p3 => .to_display_p3,
        };
    }
    fn spaceOf(g: Gamut) Space {
        return switch (g) {
            .srgb => srgb,
            .display_p3 => display_p3,
        };
    }
};

pub const Compressor = struct {
    limits: [3]f32,

    pub const to_srgb: Compressor = .{ .limits = .{ 1.6, 1.1, 1.12 } };
    pub const to_display_p3: Compressor = .{ .limits = .{ 1.33, 1.07, 1.02 } };
    pub const to_adobe_rgb: Compressor = .{ .limits = .{ 1.14, 1.13, 1.08 } };
    pub const to_rec2020: Compressor = .{ .limits = .{ 1.04, 1.01, 1.01 } };

    pub const threshold = 0.8;
    pub const power = 1.2;

    /// How far beyond the threshold each channel gets closer slowly.
    pub fn knees(c: Compressor) [3]f32 {
        var out = c.limits;
        for (&out) |*v| {
            const room = v.* - threshold;
            v.* = room / std.math.pow(f32, std.math.pow(f32, (1 - threshold) / room, -power) - 1, 1.0 / power);
        }
        return out;
    }

    /// `rgb` is linear light of the space to fit into.
    pub fn apply(c: Compressor, rgb: [3]f32) [3]f32 {
        const top = @max(rgb[0], rgb[1], rgb[2]);
        const size = @abs(top);
        if (size == 0) return rgb;
        var out = rgb;
        for (&out, c.knees()) |*x, s| {
            const d = (top - x.*) / size;
            if (d < threshold) continue;
            const over = d - threshold;
            x.* = top - (threshold + over / std.math.pow(f32, 1 + std.math.pow(f32, over / s, power), 1.0 / power)) * size;
        }
        return out;
    }
};

// ---- matrices

const bradford: Matrix = .{ .{ 0.8951, 0.2664, -0.1614 }, .{ -0.7502, 1.7135, 0.0367 }, .{ 0.0389, -0.0685, 1.0296 } };

fn xyzOf(xy: [2]f64) [3]f64 {
    return .{ xy[0] / xy[1], 1, (1 - xy[0] - xy[1]) / xy[1] };
}

/// To XYZ relative to the space's own white.
fn toXyz(space: Space) Matrix {
    var m: Matrix = undefined;
    for (space.primaries, 0..) |p, i| {
        m[0][i] = p[0];
        m[1][i] = p[1];
        m[2][i] = 1 - p[0] - p[1];
    }
    return product(m, diagonal(column(inverse(m), space.white)));
}

/// What takes XYZ relative to one white to that relative to another.
pub fn adaptation(from: [3]f64, to: [3]f64) Matrix {
    var scale: [3]f64 = undefined;
    for (&scale, column(bradford, from), column(bradford, to)) |*s, a, b| s.* = b / a;
    return product(inverse(bradford), product(diagonal(scale), bradford));
}

pub fn column(m: Matrix, v: [3]f64) [3]f64 {
    var out: [3]f64 = undefined;
    for (&out, m) |*o, r| o.* = r[0] * v[0] + r[1] * v[1] + r[2] * v[2];
    return out;
}

fn diagonal(v: [3]f64) Matrix {
    return .{ .{ v[0], 0, 0 }, .{ 0, v[1], 0 }, .{ 0, 0, v[2] } };
}

pub fn product(a: Matrix, b: Matrix) Matrix {
    @setEvalBranchQuota(20_000);
    var out: Matrix = undefined;
    for (&out, a) |*row, r| {
        for (row, 0..) |*o, j| o.* = r[0] * b[0][j] + r[1] * b[1][j] + r[2] * b[2][j];
    }
    return out;
}

pub fn inverse(m: Matrix) Matrix {
    @setEvalBranchQuota(20_000);
    var out: Matrix = undefined;
    for (0..3) |i| for (0..3) |j| {
        // Cofactors, transposed; going round keeps the signs right.
        const r = .{ (j + 1) % 3, (j + 2) % 3 };
        const k = .{ (i + 1) % 3, (i + 2) % 3 };
        out[i][j] = m[r[0]][k[0]] * m[r[1]][k[1]] - m[r[0]][k[1]] * m[r[1]][k[0]];
    };
    const size = m[0][0] * out[0][0] + m[0][1] * out[1][0] + m[0][2] * out[2][0];
    for (&out) |*row| for (row) |*x| {
        x.* /= size;
    };
    return out;
}

// ---------------------------------------------------------------- tests

const expect = std.testing.expect;
const near = std.testing.expectApproxEqAbs;

const Reference = struct {
    FWG_to_XYZ_D65: Matrix,
    FWG_to_XYZ_D50: Matrix,
    XYZ_D65_to_FWG: Matrix,
    XYZ_D50_to_FWG: Matrix,
    to_FWG: Matrices,
    from_FWG: Matrices,
    gamut_compression: struct { vectors_FWG_to_destination: []const struct { destination: []const u8, linear: [3]f64, compressed: [3]f64 } },
    log: struct { vectors_linear_to_V: []const [2]f64 },

    const Matrices = struct {
        @"sRGB / Rec.709": Matrix,
        @"Display P3": Matrix,
        @"Adobe RGB": Matrix,
        @"Rec.2020": Matrix,
        @"ProPhoto RGB": Matrix,
        ACEScg: Matrix,
    };
};

fn reference() !std.json.Parsed(Reference) {
    return std.json.parseFromSlice(Reference, std.testing.allocator, @embedFile("fwg_reference"), .{ .ignore_unknown_fields = true });
}

const spaces = [_]struct { []const u8, Space }{
    .{ "sRGB / Rec.709", srgb }, .{ "Display P3", display_p3 }, .{ "Adobe RGB", adobe_rgb },
    .{ "Rec.2020", rec2020 },    .{ "ProPhoto RGB", prophoto }, .{ "ACEScg", acescg },
};

fn same(want: Matrix, got: Matrix) !void {
    for (want, got) |a, b| for (a, b) |x, y| try near(x, y, 1e-12);
}

test "matrices are those of the reference" {
    const parsed = try reference();
    defer parsed.deinit();
    const want = &parsed.value;
    try same(want.FWG_to_XYZ_D65, to_xyz_d65);
    try same(want.FWG_to_XYZ_D50, to_xyz_d50);
    try same(want.XYZ_D65_to_FWG, inverse(to_xyz_d65));
    try same(want.XYZ_D50_to_FWG, inverse(to_xyz_d50));
    inline for (spaces) |s| {
        try same(@field(want.to_FWG, s[0]), into(s[1]));
        try same(@field(want.from_FWG, s[0]), outOf(s[1]));
        // It holds all of the space, and white is white.
        for (into(s[1])) |row| for (row) |x| try expect(x >= 0);
        for (times(comptime into(s[1]), @splat(1))) |x| try near(1, x, 1e-6);
        var state: std.Random.DefaultPrng = .init(1);
        const random = state.random();
        for (0..10_000) |_| {
            const v = [3]f32{ random.float(f32), random.float(f32), random.float(f32) };
            const back = times(comptime outOf(s[1]), times(comptime into(s[1]), v));
            for (v, back) |x, y| try near(x, y, 2e-6 * @max(v[0], v[1], v[2]));
        }
    }
}

test "greys stay grey out of Oklab" {
    for (0..101) |i| {
        const l = @as(f32, @floatFromInt(i)) / 100;
        for (fromOklab(l, 0, 0)) |x| try near(l * l * l, x, 1e-6);
        try near(0, chroma(@splat(l * l * l)), 1e-5);
        if (l > 0.2) try near(0.1, chroma(fromOklab(l, 0.06, -0.08)), 1e-4);
    }
}

test "log" {
    const parsed = try reference();
    defer parsed.deinit();
    for (parsed.value.log.vectors_linear_to_V) |v| try near(v[1], toLog(@floatCast(v[0])), 5e-7);
    for (0..200_001) |i| {
        const x = std.math.pow(f32, 10, -6 + @as(f32, @floatFromInt(i)) / 20_000);
        for ([_]f32{ x, -x }) |v| try std.testing.expectApproxEqRel(v, fromLog(toLog(v)), 5e-6);
    }
    // Every number around where the formulas meet.
    for ([_]f32{ 0.125 * knee, 4096 * knee }) |join| try rises(toLog, join);
    try rises(fromLog, 0.5 / per_unit);
}

fn rises(comptime f: fn (f32) f32, around: f32) !void {
    const middle: u32 = @bitCast(around);
    var last: f32 = 0;
    for (middle - 50_000..middle + 50_000) |i| {
        const got = f(@bitCast(@as(u32, @intCast(i))));
        try expect(got >= last);
        last = got;
    }
}

test "compressing into a smaller space" {
    const parsed = try reference();
    defer parsed.deinit();
    for (parsed.value.gamut_compression.vectors_FWG_to_destination) |v| {
        const c: Compressor = if (std.mem.startsWith(u8, v.destination, "sRGB")) .to_srgb else if (std.mem.eql(u8, v.destination, "Display P3")) .to_display_p3 else if (std.mem.eql(u8, v.destination, "Adobe RGB")) .to_adobe_rgb else .to_rec2020;
        const got = c.apply(.{ @floatCast(v.linear[0]), @floatCast(v.linear[1]), @floatCast(v.linear[2]) });
        for (v.compressed, got) |x, y| try near(x, y, 2e-6);
    }
    try std.testing.expectEqual([3]f32{ 0, 0, 0 }, Compressor.to_srgb.apply(.{ 0, 0, 0 }));
}
