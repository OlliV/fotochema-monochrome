//! Soft proofing: what the finished picture would look like on paper. Only for
//! the screen: the edit, and so saving and exporting, never goes through here.
//!
//! Every tone has one colour once it is toned, so all that a paper does to the
//! picture fits in a table of the same kind as that of toning.
const std = @import("std");
const c = @import("c");
const toning = @import("tools/toning.zig");
const srgb = @import("srgb.zig");
const Text = @import("tools/lens/correction.zig").Text;
const Name = @import("tools/masks/masks.zig").Name;

/// A profile, or one of the approximations for those who have none.
pub const Kind = enum { profile, matte, glossy, baryta };

/// How the tones of the picture are fitted into those of the paper.
pub const Intent = enum { perceptual, relative };

/// Saved with versions made for a paper, so the names must stay.
pub const Paper = struct {
    kind: Kind = .matte,
    /// The file and name of the profile, if it is one.
    path: Text(1024) = .{},
    name: Name = .{},
    intent: Intent = .perceptual,

    pub fn title(p: *const Paper) []const u8 {
        return switch (p.kind) {
            .profile => if (p.name.slice().len > 0) p.name.slice() else std.fs.path.basename(p.path.slice()),
            .matte => "Matte paper",
            .glossy => "Glossy paper",
            .baryta => "Baryta paper",
        };
    }

    /// Whether it is the same paper, however it is printed on.
    pub fn same(a: *const Paper, b: *const Paper) bool {
        return a.kind == b.kind and (a.kind != .profile or std.mem.eql(u8, a.path.slice(), b.path.slice()));
    }
};

/// Remembered between launches.
pub const Choice = struct {
    paper: Paper = .{},
    /// Show how dark and tinted the paper is, rather than the white of the screen.
    white: bool = true,
    /// Mark shadows that can't be told from the black of the paper.
    warnings: bool = false,
};

/// Everything the table depends on.
pub const Key = struct { choice: Choice, toning: toning.Toning };

/// The same red as masks are shown in.
const mark = [3]f32{ 0.93, 0.2, 0.12 };

/// Linear sRGB of the bare paper and of the most ink. Typical values: black is
/// at a density of 1.65 on matte paper, 2.25 on glossy and 2.35 on baryta.
const Sheet = struct { white: [3]f32, black: f32 };
fn sheet(kind: Kind) Sheet {
    return switch (kind) {
        .profile => unreachable,
        .matte => .{ .white = .{ 0.91, 0.9, 0.865 }, .black = 0.0224 },
        .glossy => .{ .white = .{ 0.895, 0.9, 0.905 }, .black = 0.0056 },
        .baryta => .{ .white = .{ 0.92, 0.91, 0.885 }, .black = 0.0045 },
    };
}

pub const Table = struct {
    pub const size = toning.Table.size;
    /// What to add to each tone to show it as printed, as in `toning.Table`.
    data: [size][4]f32,
    /// How light each tone is in print, display-encoded, where 1 is a perfect white.
    printed: [size]f32,
    /// Tones that differ in the picture, but not from black in print.
    lost: [size]bool,
    /// What to surround the picture with, display-encoded.
    paper: [3]f32,

    /// Fails if the profile is gone or can't be used.
    pub fn of(key: Key) error{BadProfile}!Table {
        const tint: toning.Table = .of(key.toning);
        var seen: [size][3]f32 = undefined;
        for (&seen, 0..) |*s, i| s.* = tint.apply(@as(f32, @floatFromInt(i)) / (size - 1));

        // Linear light in print, first with the paper as white, then as it is.
        var relative: [size][3]f32 = undefined;
        var absolute: [size][3]f32 = undefined;
        const paper = &key.choice.paper;
        if (paper.kind == .profile) {
            const white = try throughProfile(paper, &seen, &relative);
            for (&absolute, relative) |*a, r| a.* = onPaper(r, white);
        } else {
            const s = sheet(paper.kind);
            for (&relative, &absolute, seen) |*r, *a, rgb| for (r, a, rgb, s.white) |*x, *y, v, w| {
                y.* = s.black + (w - s.black) * srgb.toLight(v);
                x.* = y.* / w;
            };
        }

        const shown = if (key.choice.white) &absolute else &relative;
        var out: Table = undefined;
        for (shown[size - 1], &out.paper) |x, *p| p.* = encode(x);
        const darkest = lightness(toning.lightOf(absolute[0]));
        for (0..size) |i| {
            const v = @as(f32, @floatFromInt(i)) / (size - 1);
            const light = toning.lightOf(absolute[i]);
            out.printed[i] = encode(light);
            out.lost[i] = lightness(srgb.toLight(v)) >= 1 and lightness(light) - darkest < 1;
            const colour = if (key.choice.warnings and out.lost[i]) mark else [3]f32{ encode(shown[i][0]), encode(shown[i][1]), encode(shown[i][2]) };
            out.data[i] = .{ colour[0] - v, colour[1] - v, colour[2] - v, 0 };
        }
        return out;
    }

    /// How light a tone of the finished picture is in print.
    pub fn lightOf(t: *const Table, v: f32) f32 {
        const f = std.math.clamp(v, 0, 1) * (size - 1);
        const i: usize = @min(size - 2, @as(usize, @intFromFloat(f)));
        return std.math.lerp(t.printed[i], t.printed[i + 1], f - @as(f32, @floatFromInt(i)));
    }
};

/// Returns the white of the paper as XYZ relative to a perfect one.
fn throughProfile(paper: *const Paper, seen: *const [Table.size][3]f32, out: *[Table.size][3]f32) error{BadProfile}![3]f32 {
    var buf: [1025]u8 = @splat(0);
    const path = paper.path.slice();
    if (path.len == 0) return error.BadProfile;
    @memcpy(buf[0..path.len], path);
    const relative = paper.intent == .relative;
    var in = seen.*;
    var white: [3]f32 = undefined;
    if (relative) {
        // Black point compensation: black becomes the black of the paper, and
        // the rest moves along. ColorSync has it too, but gets white wrong when
        // it goes on to the screen.
        var black: [1][3]f32 = .{.{ 0, 0, 0 }};
        if (!c.fc_proof(&buf, true, &black[0], 1, &black[0], &white)) return error.BadProfile;
        const least = std.math.clamp(toning.lightOf(decode(black[0])), 0, 0.5);
        for (&in) |*rgb| for (rgb) |*x| {
            x.* = srgb.toTone(least + (1 - least) * srgb.toLight(x.*));
        };
    }
    if (!c.fc_proof(&buf, relative, &in[0], in.len, &out[0], &white)) return error.BadProfile;
    for (out) |*rgb| {
        for (rgb) |x| if (!std.math.isFinite(x)) return error.BadProfile;
        rgb.* = decode(rgb.*);
    }
    const perfect = [3]f32{ 0.9642, 1, 0.8249 };
    for (&white, perfect) |*w, p| w.* /= p;
    // Some profiles have nonsense there.
    if (!(white[1] > 0.3 and white[1] < 1.1)) white = @splat(1);
    return white;
}

// Linear sRGB to XYZ adapted to D50, and back.
const to_xyz = [3][3]f32{ .{ 0.4360747, 0.3850649, 0.1430804 }, .{ 0.2225045, 0.7168786, 0.0606169 }, .{ 0.0139322, 0.0971045, 0.7141733 } };
const from_xyz = [3][3]f32{ .{ 3.1338561, -1.6168667, -0.4906146 }, .{ -0.9787684, 1.9161415, 0.0334540 }, .{ 0.0719453, -0.2289914, 1.4052427 } };

fn times(m: [3][3]f32, v: [3]f32) [3]f32 {
    var out: [3]f32 = undefined;
    for (&out, m) |*o, r| o.* = r[0] * v[0] + r[1] * v[1] + r[2] * v[2];
    return out;
}

fn onPaper(rgb: [3]f32, white: [3]f32) [3]f32 {
    var xyz = times(to_xyz, rgb);
    for (&xyz, white) |*x, w| x.* *= w;
    return times(from_xyz, xyz);
}

fn encode(light: f32) f32 {
    return srgb.toTone(std.math.clamp(light, 0, 1));
}
fn decode(rgb: [3]f32) [3]f32 {
    var out: [3]f32 = undefined;
    for (&out, rgb) |*o, x| o.* = srgb.toLight(std.math.clamp(x, 0, 1));
    return out;
}

/// L* of CIE Lab.
fn lightness(y: f32) f32 {
    return if (y > 0.008856) 116 * std.math.cbrt(y) - 16 else 903.3 * y;
}

// ---------------------------------------------------------------- tests

const expect = std.testing.expect;

fn check(t: *const Table) !void {
    var last: f32 = 0;
    for (t.printed) |x| {
        try expect(x >= last - 0.004);
        last = x;
    }
    // Paper is no perfect white and ink no perfect black.
    try expect(t.printed[0] > 0.02 and t.printed[Table.size - 1] < 0.99);
    try expect(!t.lost[0] and !t.lost[128]);
}

test "papers without a profile have less contrast, matte the least" {
    var before: f32 = 1;
    for ([_]Kind{ .matte, .glossy, .baryta }) |kind| {
        const t: Table = try .of(.{ .choice = .{ .paper = .{ .kind = kind } }, .toning = .{} });
        try check(&t);
        try expect(t.printed[0] < before);
        before = t.printed[0];
        // The surround is what white looks like.
        for (t.paper, t.data[Table.size - 1][0..3]) |p, d| try std.testing.expectApproxEqAbs(p, 1 + d, 1e-5);
        const plain: Table = try .of(.{ .choice = .{ .paper = .{ .kind = kind }, .white = false }, .toning = .{} });
        for (plain.paper) |p| try std.testing.expectApproxEqAbs(1, p, 1e-4);
        try std.testing.expectEqual(t.printed, plain.printed);
    }
}

test "warnings mark the lost shadows and nothing else" {
    const quiet: Table = try .of(.{ .choice = .{}, .toning = .{} });
    const loud: Table = try .of(.{ .choice = .{ .warnings = true }, .toning = .{} });
    var n: usize = 0;
    for (quiet.data, loud.data, loud.lost, 0..) |a, b, lost, i| {
        try std.testing.expectEqual(!lost, std.meta.eql(a, b));
        if (!lost) continue;
        n += 1;
        try std.testing.expectApproxEqAbs(mark[0], b[0] + @as(f32, @floatFromInt(i)) / 255, 1e-5);
    }
    try expect(n > 0 and n < 26);
}

test "a printer profile" {
    var choice: Choice = .{ .paper = .{ .kind = .profile, .path = Text(1024).from("/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc").? } };
    for (std.enums.values(Intent)) |intent| {
        choice.paper.intent = intent;
        const t: Table = try .of(.{ .choice = choice, .toning = .{} });
        try check(&t);
        // Its paper has 73% of the light of a perfect white.
        try std.testing.expectApproxEqAbs(srgb.toTone(0.735), t.printed[Table.size - 1], 0.01);
        choice.white = false;
        const plain: Table = try .of(.{ .choice = choice, .toning = .{} });
        for (plain.paper) |p| try expect(p > 0.98);
        choice.white = true;
    }
    choice.paper.path = Text(1024).from("/nowhere.icc").?;
    try std.testing.expectError(error.BadProfile, Table.of(.{ .choice = choice, .toning = .{} }));
    // A display isn't a paper.
    choice.paper.path = Text(1024).from("/System/Library/ColorSync/Profiles/sRGB Profile.icc").?;
    try std.testing.expectError(error.BadProfile, Table.of(.{ .choice = choice, .toning = .{} }));
}
