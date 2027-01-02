//! How the camera's colors become those of Fotochema Wide Gamut: what the app
//! calls the process of a digital picture in color.
//!
//! A matrix does most of it: the one that comes with the RAW, or several that
//! were measured for a camera, blended by the color of the light. A table
//! from a file can follow, for a look. Or the matrix is one that was found with a
//! picture of a color chart, from a file as well. A profile of Lightroom (`dcp.zig`)
//! has matrices and tables of its own. All of them leave greys grey. A process that
//! the user has made (`process.zig`) says which of these it is, and how to demosaic.
//!
//! `docs/fwg/spec.html` has the rules for camera matrices.
const std = @import("std");
const c = @import("c");
const fwg = @import("../../core/color_science/fwg.zig");
const white = @import("../../core/color_science/white_balance.zig");
const files = @import("../../core/files.zig");
const dcp = @import("dcp.zig");
const Text = @import("../../core/text.zig").Text;
const matrix = @import("matrix.zig");
const Matrix = @import("matrix.zig").Matrix;
const Measured = @import("matrix.zig").Measured;
const Error = @import("table.zig").Error;
const Table = @import("table.zig").Table;
const cube = @import("cube.zig");
const xmp = @import("xmp.zig");
const Chart = @import("chart_file.zig").Chart;
const Process = @import("process.zig").Process;
const profiles = @import("library.zig");
const Camera = @import("camera.zig").Camera;
const leaf = @import("leaf.zig");
const hasselblad = @import("hasselblad.zig");
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");

pub const Settings = struct {
    kind: Kind = .embedded,
    /// Name of the file in the app's folder, for `file`.
    file: Text(160) = .{},
    /// What a `.cube` file is made for, as it doesn't say so itself.
    gamma: Gamma = .g2_4,
    /// Whether the tone curve in a `.dcp` file is used.
    tone_curve: bool = false,

    pub const Kind = enum { embedded, film, file };
    pub const Gamma = enum {
        /// What grading for video is watched with.
        g2_4,
        /// The curve of video cameras.
        rec709,
    };

    /// Whether `gamma` matters.
    pub fn hasGamma(s: *const Settings) bool {
        const r = s.base();
        return r.kind == .file and isCube(r.file.slice());
    }

    /// What it is called in the app.
    pub fn title(s: *const Settings) []const u8 {
        return switch (s.kind) {
            .embedded => "Embedded",
            .film => "Film",
            .file => std.fs.path.stem(s.file.slice()),
        };
    }

    /// What a process the user has made takes its colors from; anything else is itself.
    pub fn base(s: *const Settings) Settings {
        const p = processFor(s) orelse return s.*;
        var out: Settings = .{ .gamma = s.gamma, .tone_curve = s.tone_curve };
        switch (p.colors) {
            .embedded, .raw, .libraw => {},
            .film => out.kind = .film,
            .file => {
                out.kind = .file;
                out.file = Text(160).from(p.file) orelse .{};
            },
        }
        return out;
    }
};

// ---- matrices

/// Whether there is a `film` for this camera.
pub fn hasFilm(info: *const c.FcRawInfo) bool {
    return measuredFor(info) != null;
}

fn measuredFor(info: *const c.FcRawInfo) ?*const Measured {
    const make = std.mem.sliceTo(&info.make, 0);
    const model = std.mem.sliceTo(&info.model, 0);
    for ([_]struct { []const u8, []const u8, *const Measured }{
        .{ "Hasselblad", "X1D II 50C", &hasselblad.x1d2 },
        .{ "Hasselblad", "CFV II 50C", &hasselblad.x1d2 }, // the same sensor
        .{ "Leaf", "Aptus-II 5", &leaf.aptus_ii_5 },
    }) |known| if (std.ascii.startsWithIgnoreCase(make, known[0]) and std.mem.eql(u8, model, known[1])) return known[2];
    return null;
}

/// `gains` are the strengths of red and blue that the colors have by now.
pub fn matrixFor(info: *const c.FcRawInfo, gains: [2]f32, s: *const Settings) Matrix {
    if (chartFor(s)) |chart| if (chart.suits(info)) return chart.matrix;
    if (dcpFor(s)) |p| if (suits(s, info)) return embedded(&p.camera, gains);
    const camera: Camera = .of(info);
    if (processFor(s)) |p| if (switch (p.colors) {
        .raw => Camera.ofFile(info),
        .libraw => Camera.ofLibRaw(info),
        else => null,
    }) |only| return embedded(&only, gains);
    if (s.base().kind == .film) if (measuredFor(info)) |m| return m.at(white.lightOf(&camera, gains).kelvin);
    return embedded(&camera, gains);
}

/// By what the file says, or else LibRaw. A DNG can have a matrix straight to XYZ
/// in D50, which its maker prefers. Otherwise it is the one from XYZ to the camera,
/// `ColorMatrix1`: what the camera saw goes back to XYZ, and from the white of that
/// light to D50. Of two they are blended for the light.
fn embedded(camera: *const Camera, gains: [2]f32) Matrix {
    const to_wide = comptime matrices.inverse(fwg.to_xyz_d50);
    const kelvin = white.lightOf(camera, gains).kelvin;
    if (camera.to_xyz) |*pair| {
        var m = camera.blend(pair, kelvin);
        // They are rounded, and greys should be grey.
        for (&m, color_spaces.d50) |*row, w| {
            const sum = row[0] + row[1] + row[2];
            for (row) |*v| v.* *= if (sum > 0.01) w / sum else 1;
        }
        return Table.small(matrices.product(to_wide, m));
    }
    const from_xyz = camera.blend(&camera.from_xyz, kelvin);
    const to_xyz = matrices.inverse(from_xyz);
    var neutral = white.neutralOf(gains);
    var light = matrices.column(to_xyz, neutral);
    // Strange white balances ask for light that can't be. Greys stay grey all the
    // same, with the colors as in usual light.
    const least = 0.05;
    if (@min(light[0], light[2]) < least * light[1] or light[1] <= 0) {
        light = color_spaces.d50;
        neutral = matrices.column(from_xyz, light);
    }
    const y = light[1];
    for (&light) |*v| v.* /= y;
    const m = matrices.product(to_wide, matrices.product(matrices.adaptation(light, color_spaces.d50), to_xyz));
    var out: Matrix = undefined;
    for (m, &out) |row, *to| for (row, neutral, to) |v, n, *o| {
        o.* = @floatCast(v * n / y);
    };
    return out;
}

// ---- files

/// Whether the app can use a file of this name.
pub fn isProfile(name: []const u8) bool {
    return isCube(name) or isChart(name) or isProcess(name) or isDcp(name) or std.ascii.endsWithIgnoreCase(name, ".xmp");
}
pub fn isProcess(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, Process.extension);
}
pub fn isChart(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, Chart.extension);
}
pub fn isDcp(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".dcp");
}
pub fn isCube(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".cube");
}

pub fn read(gpa: std.mem.Allocator, name: []const u8, bytes: []const u8) Error!Table {
    return if (isCube(name)) cube.readCube(gpa, bytes) else xmp.readXmp(gpa, bytes);
}

// ---- the user's own

/// The process of the user's own that `s` asks for, or null if it is something else or
/// its file is missing.
pub fn processFor(s: *const Settings) ?*const Process {
    if (s.kind != .file or !isProcess(s.file.slice())) return null;
    const is = (profiles.library() orelse return null).open(s.file.slice()) orelse return null;
    return if (is == .process) &is.process.value else null;
}

/// The table that `s` needs, or null if it needs none or there is none.
pub fn tableFor(s: *const Settings) ?*const Table {
    const r = s.base();
    if (r.kind != .file) return null;
    return (profiles.library() orelse return null).find(r.file.slice(), r.gamma);
}

/// The same for what was found with a chart, which may be for another camera.
pub fn chartFor(s: *const Settings) ?*const Chart {
    const r = s.base();
    if (r.kind != .file or !isChart(r.file.slice())) return null;
    const is = (profiles.library() orelse return null).open(r.file.slice()) orelse return null;
    return if (is == .chart) &is.chart.value else null;
}

/// Whether the process can be used with pictures of this camera, as far as its file says.
pub fn suits(s: *const Settings, info: *const c.FcRawInfo) bool {
    if (s.kind != .file) return true;
    return (profiles.library() orelse return true).suitsCamera(s.file.slice(), info);
}

/// The profile of Lightroom that `s` asks for, also if it is for another camera: see `suits`.
pub fn dcpFor(s: *const Settings) ?*const dcp.Profile {
    const r = s.base();
    if (r.kind != .file or !isDcp(r.file.slice())) return null;
    const is = (profiles.library() orelse return null).open(r.file.slice()) orelse return null;
    return if (is == .dcp) is.dcp else null;
}

/// What comes after the matrix, on linear light in FWG.
pub const Look = union(enum) {
    table: *const Table,
    dcp: struct {
        profile: *const dcp.Profile,
        /// How much of the cooler one of its two lights there is.
        cool: f32,
        tone_curve: bool,
    },

    pub fn apply(l: *const Look, wide: [3]f32) [3]f32 {
        return switch (l.*) {
            .table => |t| t.apply(wide),
            .dcp => |*d| d.profile.apply(d.cool, d.tone_curve, wide),
        };
    }
    /// The part that is large, and stays for as long as `address` does.
    pub fn forShader(l: *const Look, gpa: std.mem.Allocator) ![]f32 {
        return switch (l.*) {
            .table => |t| t.forShader(gpa),
            .dcp => |*d| d.profile.forShader(gpa),
        };
    }
    pub fn address(l: *const Look) usize {
        return switch (l.*) {
            .table => |t| @intFromPtr(t),
            .dcp => |*d| @intFromPtr(d.profile),
        };
    }
    /// The rest: how much of the cooler light, and 1 for the tone curve.
    pub fn numbers(l: *const Look) [4]f32 {
        return switch (l.*) {
            .table => @splat(0),
            .dcp => |*d| .{ d.cool, if (d.tone_curve and d.profile.curve != null) 1 else 0, 0, 0 },
        };
    }
};

/// For the white balance `gains`. Null as well if it is for another camera.
pub fn lookFor(s: *const Settings, info: *const c.FcRawInfo, gains: [2]f32) ?Look {
    if (!suits(s, info)) return null;
    if (tableFor(s)) |t| return .{ .table = t };
    const p = dcpFor(s) orelse return null;
    if (!p.hasMore(s.tone_curve)) return null;
    return .{ .dcp = .{ .profile = p, .cool = @floatCast(p.camera.coolness(white.lightOf(&p.camera, gains).kelvin)), .tone_curve = s.tone_curve } };
}

/// Whether the file is gone or can't be read.
pub fn isMissing(s: *const Settings) bool {
    return s.base().kind == .file and tableFor(s) == null and chartFor(s) == null and dcpFor(s) == null;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn expectNear(want: [3]f32, got: [3]f32, by: f32) !void {
    for (want, got) |a, b| try testing.expectApproxEqAbs(a, b, by);
}

test "the matrix of the RAW takes its white to grey, and other light to D50" {
    // Of an X1D II, as it stands in its files.
    const from_xyz: matrices.Matrix = .{ .{ 1.0887, -0.6152, 0.1034 }, .{ -0.3564, 1.2412, 0.4224 }, .{ 0.0063, 0.0626, 1.0123 } };
    const x1d: Camera = .one(from_xyz);
    for ([_][2]f32{ .{ 1, 1 }, .{ 1.713, 2.206 }, .{ 2.9, 1.25 }, .{ 0.3, 6 }, .{ 6, 0.3 } }) |gains| {
        try expectNear(@splat(1), matrix.times(&embedded(&x1d, gains), @splat(1)), 1e-5);
    }
    // In D50 nothing has to be adapted, so a color is just what the camera saw.
    const xyz = [3]f64{ 0.3, 0.2, 0.1 };
    const grey = matrices.column(from_xyz, color_spaces.d50);
    const seen = matrices.column(from_xyz, xyz);
    const gains = [2]f32{ @floatCast(grey[1] / grey[0]), @floatCast(grey[1] / grey[2]) };
    const got = matrix.times(&embedded(&x1d, gains), .{ @floatCast(seen[0] / grey[0]), @floatCast(seen[1] / grey[1]), @floatCast(seen[2] / grey[2]) });
    const want = matrices.column(comptime matrices.inverse(fwg.to_xyz_d50), xyz);
    try expectNear(.{ @floatCast(want[0]), @floatCast(want[1]), @floatCast(want[2]) }, got, 1e-4);
}

test "two matrices of a file are blended for the light, and greys stay grey" {
    const warm: matrices.Matrix = .{ .{ 1.4033, -0.9005, 0.4615 }, .{ 0.7955, 0.4964, -0.2919 }, .{ -0.1645, -0.7104, 1.7 } };
    const cool: matrices.Matrix = .{ .{ 0.8667, -0.0909, 0.1885 }, .{ 0.3786, 0.7354, -0.114 }, .{ 0.0082, -0.4355, 1.2524 } };
    var aptus: Camera = .{
        .kelvins = .{ 2850, 5500 },
        .from_xyz = .{
            .{ .{ 0.3941, 0.2002, 0.192 }, .{ -0.2742, 0.6674, 0.7236 }, .{ -0.051, 0.1923, 0.83 } },
            .{ .{ 0.2046, 0.8818, -0.1354 }, .{ -1.2994, 1.9563, 0.3596 }, .{ -0.2984, 0.4897, 0.753 } },
        },
        .to_xyz = .{ warm, cool },
    };
    const lights = [_]f32{ 2400, 2850, 4000, 5500, 9000 };
    for (lights) |t| {
        const gains = white.gainsOf(&aptus, .{ .kelvin = t, .tint = 0 });
        const m = embedded(&aptus, gains);
        try expectNear(@splat(1), matrix.times(&m, @splat(1)), 1e-5);
        const back = matrices.column(fwg.to_xyz_d50, .{ m[0][0], m[1][0], m[2][0] });
        if (t <= 2850) try testing.expectApproxEqAbs(warm[0][0], back[0], 2e-3);
        if (t >= 5500) try testing.expectApproxEqAbs(cool[0][0], back[0], 2e-3);
        if (t == 4000) try testing.expect(back[0] < warm[0][0] - 0.1 and back[0] > cool[0][0] + 0.1);
    }
    aptus.to_xyz = null;
    for (lights) |t| try expectNear(@splat(1), matrix.times(&embedded(&aptus, white.gainsOf(&aptus, .{ .kelvin = t, .tint = 0 })), @splat(1)), 1e-5);
}

test "only the camera it was measured for has Film" {
    var info = std.mem.zeroes(c.FcRawInfo);
    info.from_xyz = @splat(.{ 1.0887, -0.6152, 0.1034, -0.3564, 1.2412, 0.4224, 0.0063, 0.0626, 1.0123 });
    try testing.expectEqual(matrixFor(&info, .{ 2, 1.5 }, &.{}), matrixFor(&info, .{ 2, 1.5 }, &.{ .kind = .film }));
    @memcpy(info.make[0..10], "Hasselblad");
    @memcpy(info.model[0..10], "X1D II 50C");
    try testing.expect(hasFilm(&info));
    var back = info;
    @memcpy(back.model[0..10], "CFV II 50C");
    try testing.expect(hasFilm(&back));
    try testing.expect(!std.meta.eql(matrixFor(&info, .{ 2, 1.5 }, &.{}), matrixFor(&info, .{ 2, 1.5 }, &.{ .kind = .film })));
}

pub const small_adobe = Table.small(fwg.outOf(color_spaces.adobe_rgb));

test "what a chart told is kept, and only counts for its camera" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [1024]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    const chart: Chart = .{ .make = "Leaf", .model = "Aptus-II 5", .white_balance = .{ 1.5, 1.25 }, .matrix = .{ .{ 0.9, 0.2, -0.1 }, .{ 0, 1.25, -0.25 }, .{ 0, -0.5, 1.5 } }, .off = 1.5 };
    var info = std.mem.zeroes(c.FcRawInfo);
    @memcpy(info.make[0..4], "Leaf");
    @memcpy(info.model[0..10], "Aptus-II 5");

    profiles.setFolder(testing.allocator, testing.io, root);
    defer profiles.close();
    const l = profiles.library().?;
    try testing.expectEqualStrings("Studio chart.fcchart", try l.keepChart(arena, "Studio chart", &chart));
    const s: Settings = .{ .kind = .file, .file = Text(160).from("Studio chart.fcchart").? };
    try testing.expect(!isMissing(&s) and tableFor(&s) == null and !s.hasGamma());
    try testing.expectEqual(chart.white_balance, chartFor(&s).?.white_balance);
    try testing.expectEqual(chart.matrix, matrixFor(&info, .{ 1.5, 1.25 }, &s));
    // Another camera is shown as with *Embedded*.
    info.model[9] = '7';
    try testing.expectEqual(matrixFor(&info, .{ 1.5, 1.25 }, &.{}), matrixFor(&info, .{ 1.5, 1.25 }, &s));

    // Another one gets a name of its own.
    var other = chart;
    other.white_balance[0] = 1.6;
    try testing.expectEqualStrings("Studio chart 2.fcchart", try l.keepChart(arena, "Studio chart", &other));
    // One that turns greys into something else is of no use.
    other.matrix[0][0] = 2;
    try testing.expectError(error.Damaged, l.keepChart(arena, "Studio chart", &other));
    const broken = try std.fs.path.join(arena, &.{ root, "Broken.fcchart" });
    try files.writeAtomic(testing.io, broken, "{\"version\": 1");
    try testing.expectError(error.Damaged, l.import(arena, broken));
    try testing.expect(isMissing(&.{ .kind = .file, .file = Text(160).from("Broken.fcchart").? }));
}
