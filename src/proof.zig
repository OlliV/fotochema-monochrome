//! Soft proofing: what the finished picture would look like on paper. Only for
//! the screen: the edit, and so saving and exporting, never goes through here.
//!
//! Every tone has one colour once it is toned, so all that a paper does to the
//! picture fits in a table of the same kind as that of toning. Colours need a table with
//! three sides, `InColors`.
const std = @import("std");
const c = @import("c");
const toning = @import("tools/toning.zig");
const srgb = @import("srgb.zig");
const fwg = @import("fwg.zig");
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
            const white = try throughProfile(paper, paper.intent, .srgb, &seen, &relative);
            for (&absolute, relative) |*a, r| a.* = onPaper(&to_xyz, &from_xyz, r, white);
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

/// What paper makes of each finished colour: for a grid of them what is seen in print,
/// display-encoded like they are, with what lies between worked out by the shader.
pub const InColors = struct {
    /// Colours along each side.
    pub const size = 33;
    pub const nodes = size * size * size;
    /// The fourth is above 0 for colours that the paper can't show: shadows that look like
    /// its black, and colours it has no ink for.
    pub const Grid = [nodes][4]f32;

    /// For pictures finished in each `fwg.Gamut`, one after the other.
    grids: [std.enums.values(fwg.Gamut).len]Grid,
    /// What to surround the picture with, in sRGB.
    paper: [3]f32,
    /// How much light the paper has of a perfect white, if it is shown without that.
    hidden_white: f32,

    /// The lightest tone that counts as black already, and gets no warning.
    pub const black = 12.92 / 903.3;
    /// How far off a colour may be in print, as the eye sees it (CIE94). Profiles are about
    /// half of that off for colours that fit.
    const far_off = 4;

    /// Fails if the profile is gone or can't be used.
    pub fn of(gpa: std.mem.Allocator, choice: *const Choice) error{ BadProfile, OutOfMemory }!*InColors {
        const out = try gpa.create(InColors);
        errdefer gpa.destroy(out);
        const room = try gpa.alloc([3]f32, 4 * nodes);
        defer gpa.free(room);
        for (std.enums.values(fwg.Gamut), &out.grids) |gamut, *grid| try out.make(choice, gamut, grid, room);
        for (&out.paper, out.grids[@backingInt(fwg.Gamut.srgb)][nodes - 1][0..3]) |*p, v| p.* = v;
        return out;
    }

    fn make(t: *InColors, choice: *const Choice, gamut: fwg.Gamut, grid: *Grid, room: [][3]f32) error{BadProfile}!void {
        const seen = room[0..nodes];
        const relative = room[nodes..][0..nodes];
        const wanted = room[2 * nodes ..][0..nodes];
        const got = room[3 * nodes ..][0..nodes];
        for (seen, 0..) |*rgb, i| rgb.* = .{ toneAt(i / (size * size)), toneAt(i / size % size), toneAt(i % size) };
        const into = spaceOf(gamut);
        const back = narrow(fwg.inverse(widen(into)));
        const paper = &choice.paper;
        var white: [3]f32 = undefined;
        if (paper.kind == .profile) {
            @memcpy(wanted, seen);
            white = try throughProfile(paper, paper.intent, gamut, seen, relative);
            // Whether the paper has a colour shows when it isn't fitted into those it has.
            _ = try throughProfile(paper, .relative, gamut, wanted, got);
        } else {
            const s = sheet(paper.kind);
            // That is in sRGB.
            const xyz = times(to_xyz, s.white);
            const sheet_white = times(back, xyz);
            for (&white, xyz, times(to_xyz, .{ 1, 1, 1 })) |*w, v, perfect| w.* = v / perfect;
            for (relative, seen) |*r, rgb| for (r, rgb, sheet_white) |*x, v, w| {
                x.* = (s.black + (w - s.black) * srgb.toLight(v)) / w;
            };
        }
        t.hidden_white = if (choice.white) 1 else white[1];
        const darkest = labOf(times(into, onPaper(&into, &back, relative[0], white)));
        for (grid, relative, wanted, got) |*o, r, want, is| {
            const absolute = onPaper(&into, &back, r, white);
            for (o[0..3], if (choice.white) absolute else r) |*v, x| v.* = encode(x);
            var lost = 1 - distance(labOf(times(into, absolute)), darkest);
            if (paper.kind == .profile) lost = @max(lost, differs(labOf(times(into, decode(want))), labOf(times(into, is))) / far_off - 1);
            o[3] = lost;
        }
    }

    fn toneAt(i: usize) f32 {
        return @as(f32, @floatFromInt(i)) / (size - 1);
    }

    /// A finished colour in print. Must match `on_paper` in shaders.metal.
    pub fn apply(t: *const InColors, gamut: fwg.Gamut, rgb: [3]f32) [4]f32 {
        const grid = &t.grids[@backingInt(gamut)];
        var part: [3]f32 = undefined;
        var corner: usize = 0;
        const strides = [3]usize{ size * size, size, 1 };
        for (&part, rgb, strides) |*p, v, stride| {
            const x = std.math.clamp(v, 0, 1) * (size - 1);
            const i = @min(@as(usize, @intFromFloat(x)), size - 2);
            p.* = x - @as(f32, @floatFromInt(i));
            corner += i * stride;
        }
        // From the channel that is furthest on to the one that is least.
        var order = [3]usize{ 0, 1, 2 };
        if (part[order[0]] < part[order[1]]) std.mem.swap(usize, &order[0], &order[1]);
        if (part[order[1]] < part[order[2]]) std.mem.swap(usize, &order[1], &order[2]);
        if (part[order[0]] < part[order[1]]) std.mem.swap(usize, &order[0], &order[1]);
        var now = grid[corner];
        var out = now;
        for (order) |k| {
            corner += strides[k];
            const next = grid[corner];
            for (&out, now, next) |*o, a, b| o.* += part[k] * (b - a);
            now = next;
        }
        return out;
    }

    /// How light a finished colour in sRGB is in print, as `Table.lightOf`.
    pub fn lightOf(t: *const InColors, rgb: [3]f32) f32 {
        return encode(t.hidden_white * toning.lightOf(decode(t.apply(.srgb, rgb)[0..3].*)));
    }
};

/// Linear light of a space to XYZ adapted to D50.
fn spaceOf(gamut: fwg.Gamut) [3][3]f32 {
    if (gamut == .srgb) return to_xyz;
    return narrow(fwg.product(widen(to_xyz), fwg.product(fwg.outOf(fwg.srgb), fwg.inverse(gamut.matrix()))));
}
fn widen(m: [3][3]f32) fwg.Matrix {
    var out: fwg.Matrix = undefined;
    for (&out, m) |*to, row| for (to, row) |*o, v| {
        o.* = v;
    };
    return out;
}
fn narrow(m: fwg.Matrix) [3][3]f32 {
    var out: [3][3]f32 = undefined;
    for (&out, m) |*to, row| for (to, row) |*o, v| {
        o.* = @floatCast(v);
    };
    return out;
}

/// CIE Lab of XYZ adapted to D50.
fn labOf(xyz: [3]f32) [3]f32 {
    var f: [3]f32 = undefined;
    for (&f, xyz, d50) |*o, v, w| o.* = (lightness(@max(v / w, 0)) + 16) / 116;
    return .{ 116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2]) };
}
fn distance(a: [3]f32, b: [3]f32) f32 {
    return @sqrt((a[0] - b[0]) * (a[0] - b[0]) + (a[1] - b[1]) * (a[1] - b[1]) + (a[2] - b[2]) * (a[2] - b[2]));
}
/// How different two colours look, by CIE94: strong ones may differ more.
fn differs(a: [3]f32, b: [3]f32) f32 {
    const l = a[0] - b[0];
    const strong = std.math.hypot(a[1], a[2]);
    const chroma = strong - std.math.hypot(b[1], b[2]);
    const all = distance(a, b);
    const hue = @max(0, all * all - l * l - chroma * chroma);
    const by_chroma = chroma / (1 + 0.045 * strong);
    const by_hue = 1 + 0.015 * strong;
    return @sqrt(l * l + by_chroma * by_chroma + hue / (by_hue * by_hue));
}

/// Colours with the tone curve of sRGB through the paper and back. With the relative
/// intent `in` becomes what was asked of the paper, its black being the darkest.
/// Returns the white of the paper as XYZ relative to a perfect one.
fn throughProfile(paper: *const Paper, intent: Intent, gamut: fwg.Gamut, in: [][3]f32, out: [][3]f32) error{BadProfile}![3]f32 {
    var buf: [1025]u8 = @splat(0);
    const path = paper.path.slice();
    if (path.len == 0) return error.BadProfile;
    @memcpy(buf[0..path.len], path);
    const relative = intent == .relative;
    const wide = gamut == .display_p3;
    var white: [3]f32 = undefined;
    if (relative) {
        // Black point compensation: black becomes the black of the paper, and
        // the rest moves along. ColorSync has it too, but gets white wrong when
        // it goes on to the screen.
        var black: [1][3]f32 = .{.{ 0, 0, 0 }};
        if (!c.fc_proof(&buf, true, wide, &black[0], 1, &black[0], &white)) return error.BadProfile;
        const least = std.math.clamp(toning.lightOf(decode(black[0])), 0, 0.5);
        for (in) |*rgb| for (rgb) |*x| {
            x.* = srgb.toTone(least + (1 - least) * srgb.toLight(x.*));
        };
    }
    if (!c.fc_proof(&buf, relative, wide, &in[0], in.len, &out[0], &white)) return error.BadProfile;
    for (out) |*rgb| {
        for (rgb) |x| if (!std.math.isFinite(x)) return error.BadProfile;
        rgb.* = decode(rgb.*);
    }
    for (&white, d50) |*w, p| w.* /= p;
    // Some profiles have nonsense there.
    if (!(white[1] > 0.3 and white[1] < 1.1)) white = @splat(1);
    return white;
}

const d50 = [3]f32{ 0.9642, 1, 0.8249 };

// Linear sRGB to XYZ adapted to D50, and back.
const to_xyz = [3][3]f32{ .{ 0.4360747, 0.3850649, 0.1430804 }, .{ 0.2225045, 0.7168786, 0.0606169 }, .{ 0.0139322, 0.0971045, 0.7141733 } };
const from_xyz = [3][3]f32{ .{ 3.1338561, -1.6168667, -0.4906146 }, .{ -0.9787684, 1.9161415, 0.0334540 }, .{ 0.0719453, -0.2289914, 1.4052427 } };

fn times(m: [3][3]f32, v: [3]f32) [3]f32 {
    var out: [3]f32 = undefined;
    for (&out, m) |*o, r| o.* = r[0] * v[0] + r[1] * v[1] + r[2] * v[2];
    return out;
}

fn onPaper(into: *const [3][3]f32, back: *const [3][3]f32, rgb: [3]f32, white: [3]f32) [3]f32 {
    var xyz = times(into.*, rgb);
    for (&xyz, white) |*x, w| x.* *= w;
    return times(back.*, xyz);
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

test "colours on papers without a profile are those of the tones" {
    for ([_]Kind{ .matte, .glossy, .baryta }) |kind| for ([_]bool{ true, false }) |white| {
        const choice: Choice = .{ .paper = .{ .kind = kind }, .white = white };
        const t: *InColors = try .of(std.testing.allocator, &choice);
        defer std.testing.allocator.destroy(t);
        const grey: Table = try .of(.{ .choice = choice, .toning = .{} });
        for (t.paper, grey.paper) |a, b| try std.testing.expectApproxEqAbs(b, a, 1e-4);
        for (0..Table.size) |i| {
            const v = @as(f32, @floatFromInt(i)) / (Table.size - 1);
            const got = t.apply(.srgb, @splat(v));
            for (got[0..3], grey.data[i][0..3]) |a, d| try std.testing.expectApproxEqAbs(v + d, a, 1.0 / 255.0);
            try std.testing.expectApproxEqAbs(grey.printed[i], t.lightOf(@splat(v)), 1.0 / 255.0);
            // One tone more or less at the edge can't be seen.
            if (v > InColors.black and (i < 2 or grey.lost[i - 1] == grey.lost[i]) and grey.lost[i + @intFromBool(i + 1 < Table.size)] == grey.lost[i]) try expect((got[3] > 0) == grey.lost[i]);
        }
    };
}

test "colours through a printer profile, and those it has no ink for" {
    const gpa = std.testing.allocator;
    var choice: Choice = .{ .paper = .{ .kind = .profile, .path = Text(1024).from("/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc").? } };
    for (std.enums.values(Intent)) |intent| {
        choice.paper.intent = intent;
        const t: *InColors = try .of(gpa, &choice);
        defer gpa.destroy(t);
        // What lies between is close to what the profile says itself.
        var random: std.Random.DefaultPrng = .init(4);
        for (std.enums.values(fwg.Gamut)) |gamut| {
            const into = spaceOf(gamut);
            const back = narrow(fwg.inverse(widen(into)));
            var colours: [2000][3]f32 = undefined;
            for (&colours) |*rgb| for (rgb) |*v| {
                v.* = random.random().float(f32);
            };
            var asked = colours;
            var out: [colours.len][3]f32 = undefined;
            const white = try throughProfile(&choice.paper, intent, gamut, &asked, &out);
            var sum: f32 = 0;
            for (colours, out) |rgb, r| for (t.apply(gamut, rgb)[0..3], onPaper(&into, &back, r, white)) |a, b| {
                sum += @abs(a - encode(b));
                try std.testing.expectApproxEqAbs(encode(b), a, 0.05);
            };
            try expect(sum / (3 * colours.len) < 1.0 / 255.0);
            for ([_]f32{ 0.3, 0.5, 0.7, 0.9 }) |v| try expect(t.apply(gamut, @splat(v))[3] <= 0);
            // No ink is as green or as blue as a screen.
            for ([_][3]f32{ .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ 0.1, 1, 0.2 } }) |rgb| try expect(t.apply(gamut, rgb)[3] > 0);
            // A skin tone is no trouble.
            try expect(t.apply(gamut, .{ 0.78, 0.6, 0.5 })[3] <= 0);
        }
        // The same colour looks the same, whatever it is finished in.
        const inside = [3]f32{ 0.6, 0.5, 0.4 };
        const wide = narrow(fwg.product(fwg.Gamut.matrix(.display_p3), fwg.inverse(fwg.Gamut.matrix(.srgb))));
        var in_p3 = times(wide, decode(inside));
        for (&in_p3) |*v| v.* = encode(v.*);
        var seen = times(narrow(fwg.product(fwg.Gamut.matrix(.srgb), fwg.inverse(fwg.Gamut.matrix(.display_p3)))), decode(t.apply(.display_p3, in_p3)[0..3].*));
        for (&seen, t.apply(.srgb, inside)[0..3]) |*v, want| try std.testing.expectApproxEqAbs(want, encode(v.*), 0.01);
    }
    choice.paper.path = Text(1024).from("/nowhere.icc").?;
    try std.testing.expectError(error.BadProfile, InColors.of(gpa, &choice));
}
