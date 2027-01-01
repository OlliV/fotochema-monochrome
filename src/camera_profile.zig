//! How the camera's colors become those of Fotochema Wide Gamut: what the app
//! calls the process of a digital picture in color.
//!
//! A matrix does most of it: the one that comes with the RAW, or several that
//! were measured for a camera, blended by the color of the light. A table
//! from a file can follow, for a look. Or the matrix is one that was found with a
//! picture of a color chart, from a file as well. A profile of Lightroom (`dcp.zig`)
//! has matrices and tables of its own. All of them leave greys grey.
//!
//! `docs/fwg/spec.html` has the rules for camera matrices.
const std = @import("std");
const c = @import("c");
const fwg = @import("fwg.zig");
const srgb = @import("srgb.zig");
const white = @import("white.zig");
const files = @import("files.zig");
const natural = @import("natural.zig");
const dcp = @import("dcp.zig");
const Text = @import("tools/lens/correction.zig").Text;

/// Row by row, for camera colors with white balance.
pub const Matrix = [3][3]f32;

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
        return s.kind == .file and isCube(s.file.slice());
    }

    /// What it is called in the app.
    pub fn title(s: *const Settings) []const u8 {
        return switch (s.kind) {
            .embedded => "Embedded",
            .film => "Film",
            .file => std.fs.path.stem(s.file.slice()),
        };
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
        .{ "Hasselblad", "X1D II 50C", &x1d2 },
        .{ "Hasselblad", "CFV II 50C", &x1d2 }, // the same sensor
        .{ "Leaf", "Aptus-II 5", &aptus_ii_5 },
    }) |known| if (std.ascii.startsWithIgnoreCase(make, known[0]) and std.mem.eql(u8, model, known[1])) return known[2];
    return null;
}

/// `gains` are the strengths of red and blue that the colors have by now.
pub fn matrixFor(info: *const c.FcRawInfo, gains: [2]f32, s: *const Settings) Matrix {
    if (chartFor(s)) |chart| if (chart.suits(info)) return chart.matrix;
    if (dcpFor(s)) |p| if (suits(s, info)) return embedded(&p.camera, gains);
    const camera: white.Camera = .of(info);
    if (s.kind == .film) if (measuredFor(info)) |m| return m.at(white.lightOf(&camera, gains).kelvin);
    return embedded(&camera, gains);
}

/// By what the file says, or else LibRaw. A DNG can have a matrix straight to XYZ
/// in D50, which its maker prefers. Otherwise it is the one from XYZ to the camera,
/// `ColorMatrix1`: what the camera saw goes back to XYZ, and from the white of that
/// light to D50. Of two they are blended for the light.
fn embedded(camera: *const white.Camera, gains: [2]f32) Matrix {
    const to_wide = comptime fwg.inverse(fwg.to_xyz_d50);
    const kelvin = white.lightOf(camera, gains).kelvin;
    if (camera.to_xyz) |*pair| {
        var m = camera.blend(pair, kelvin);
        // They are rounded, and greys should be grey.
        for (&m, fwg.d50) |*row, w| {
            const sum = row[0] + row[1] + row[2];
            for (row) |*v| v.* *= if (sum > 0.01) w / sum else 1;
        }
        return Table.small(fwg.product(to_wide, m));
    }
    const from_xyz = camera.blend(&camera.from_xyz, kelvin);
    const to_xyz = fwg.inverse(from_xyz);
    var neutral = white.neutralOf(gains);
    var light = fwg.column(to_xyz, neutral);
    // Strange white balances ask for light that can't be. Greys stay grey all the
    // same, with the colors as in usual light.
    const least = 0.05;
    if (@min(light[0], light[2]) < least * light[1] or light[1] <= 0) {
        light = fwg.d50;
        neutral = fwg.column(from_xyz, light);
    }
    const y = light[1];
    for (&light) |*v| v.* /= y;
    const m = fwg.product(to_wide, fwg.product(fwg.adaptation(light, fwg.d50), to_xyz));
    var out: Matrix = undefined;
    for (m, &out) |row, *to| for (row, neutral, to) |v, n, *o| {
        o.* = @floatCast(v * n / y);
    };
    return out;
}

/// Matrices of one camera, each measured in light of another kelvin.
const Measured = struct {
    kelvins: []const f32,
    matrices: []const Matrix,

    /// Blended by 1/T, as the spec says, and the nearest one outside.
    fn at(m: *const Measured, kelvin: f32) Matrix {
        const last = m.kelvins.len - 1;
        if (!(kelvin > m.kelvins[0])) return m.matrices[0];
        for (m.kelvins[0..last], m.kelvins[1..], m.matrices[0..last], m.matrices[1..]) |t1, t2, a, b| {
            if (kelvin > t2) continue;
            const w = (1 / t1 - 1 / kelvin) / (1 / t1 - 1 / t2);
            var out: Matrix = undefined;
            for (&out, a, b) |*row, ra, rb| for (row, ra, rb) |*v, x, y| {
                v.* = (1 - w) * x + w * y;
            };
            return out;
        }
        return m.matrices[last];
    }
};

/// Hasselblad X1D II 50C, used for the CFV II 50C as well
const x1d2: Measured = .{
    .kelvins = &.{ 2100, 2950, 5650, 9200 },
    .matrices = &.{
        .{
            .{ 0.641526372, 0.334590284, 0.023883344 },
            .{ -0.115969737, 0.964887331, 0.151082406 },
            .{ 0.163547846, -0.598560668, 1.435012822 },
        },
        .{
            .{ 0.761397514, 0.249371878, -0.010769393 },
            .{ -0.040629070, 1.038083270, 0.002545800 },
            .{ 0.157164796, -0.409715839, 1.252551043 },
        },
        .{
            .{ 0.966659225, 0.152521991, -0.119181216 },
            .{ 0.050303694, 1.171713178, -0.222016872 },
            .{ 0.129274431, -0.216777706, 1.087503275 },
        },
        .{
            .{ 1.030455340, 0.059257813, -0.089713153 },
            .{ 0.119901411, 1.124140626, -0.244042037 },
            .{ 0.119215082, -0.112698684, 0.993483602 },
        },
    },
};

/// Leaf Aptus-II 5. Only measured with flash, a Godox AD200 Pro II of about
/// 5800 K, so it is the same in any light.
/// To add one, put its kelvin and matrix in order beside this.
///
/// The matrix the back writes into MOS files, which is `ForwardMatrix2` in DNGs
/// made of them, and then what a color chart was matched with; a test has both.
const aptus_ii_5: Measured = .{
    .kelvins = &.{5800},
    .matrices = &.{
        .{
            .{ 1.003967771, 0.060704397, -0.064672168 },
            .{ 0.075750308, 1.159000845, -0.234751152 },
            .{ 0.135511358, -0.748953950, 1.613442592 },
        },
    },
};

// ---- charts

/// What a picture of a color chart told about a camera in one light. Saved as JSON.
pub const Chart = struct {
    version: u32 = 1,
    make: []const u8,
    model: []const u8,
    /// The strengths of red and blue that make its greys grey.
    white_balance: [2]f32,
    /// The camera's colors, with that white balance, to linear light in FWG.
    matrix: Matrix,
    /// How far the patches are off on average, in CIEDE2000.
    off: f32 = 0,

    pub const extension = ".fcchart";

    /// Each camera sees colors in its own way.
    pub fn suits(chart: *const Chart, info: *const c.FcRawInfo) bool {
        return std.mem.eql(u8, chart.make, std.mem.sliceTo(&info.make, 0)) and std.mem.eql(u8, chart.model, std.mem.sliceTo(&info.model, 0));
    }

    /// Whether greys stay grey and nothing is absurd.
    fn isSound(chart: *const Chart) bool {
        for (chart.white_balance) |v| if (!(v >= 0.05 and v <= 20)) return false;
        for (chart.matrix) |row| {
            for (row) |v| if (!(@abs(v) < 20)) return false;
            if (@abs(row[0] + row[1] + row[2] - 1) > 1e-3) return false;
        }
        return true;
    }
};

fn readChart(arena: std.mem.Allocator, bytes: []const u8) Error!Chart {
    const chart = std.json.parseFromSliceLeaky(Chart, arena, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.Damaged;
    if (chart.version != 1) return error.Unsupported;
    return if (chart.isSound()) chart else error.Damaged;
}

// ---- tables

/// A three-dimensional table of colors, from a file.
pub const Table = struct {
    /// Colors at even steps, blue the fastest and red the slowest.
    grid: []const [3]f32,
    n: usize,
    /// What the ends of the table stand for.
    low: [3]f32 = @splat(0),
    high: [3]f32 = @splat(1),
    /// FWG to the space the table is made in, and back.
    in: Matrix,
    out: Matrix,
    /// By the root of the light, and by the code.
    encode: Curve,
    decode: Curve,

    pub const steps = 2048;
    const Curve = [steps + 1]f32;

    /// In the order they are counted in Adobe's tables.
    pub const Primaries = enum(u32) { srgb, adobe, prophoto, p3, rec2020 };
    pub const Gamma = enum(u32) {
        linear,
        srgb,
        g1_8,
        g2_2,
        rec2020,
        /// Not one of Adobe's: what grading for video is watched with.
        video,

        fn toCode(g: Gamma, v: f32) f32 {
            return switch (g) {
                .linear => v,
                .srgb => srgb.toTone(v),
                .g1_8 => std.math.pow(f32, v, 1.0 / 1.8),
                .g2_2 => std.math.pow(f32, v, 256.0 / 563.0),
                .rec2020 => if (v < 0.018054) 4.5 * v else 1.099297 * std.math.pow(f32, v, 0.45) - 0.099297,
                .video => std.math.pow(f32, v, 1.0 / 2.4),
            };
        }
        fn toLight(g: Gamma, v: f32) f32 {
            return switch (g) {
                .linear => v,
                .srgb => srgb.toLight(v),
                .g1_8 => std.math.pow(f32, v, 1.8),
                .g2_2 => std.math.pow(f32, v, 563.0 / 256.0),
                .rec2020 => if (v < 0.081243) v / 4.5 else std.math.pow(f32, (v + 0.099297) / 1.099297, 1.0 / 0.45),
                .video => std.math.pow(f32, v, 2.4),
            };
        }
    };

    pub fn init(grid: []const [3]f32, n: usize, primaries: Primaries, gamma: Gamma) Table {
        const space = switch (primaries) {
            .srgb => fwg.srgb,
            .adobe => fwg.adobe_rgb,
            .prophoto => fwg.prophoto,
            .p3 => fwg.display_p3,
            .rec2020 => fwg.rec2020,
        };
        var t: Table = .{ .grid = grid, .n = n, .in = small(fwg.outOf(space)), .out = small(fwg.into(space)), .encode = undefined, .decode = undefined };
        for (&t.encode, &t.decode, 0..) |*e, *d, i| {
            const v = @as(f32, @floatFromInt(i)) / steps;
            e.* = gamma.toCode(v * v);
            d.* = gamma.toLight(v);
        }
        return t;
    }

    /// As `ColorLook` in the shader has it: the numbers, both curves, and the grid.
    pub fn forShader(t: *const Table, gpa: std.mem.Allocator) ![]f32 {
        const out = try gpa.alloc(f32, shader_head + 2 * (steps + 1) + 3 * t.grid.len);
        for (0..3) |i| {
            out[i * 4 ..][0..4].* = t.in[i] ++ .{0};
            out[12 + i * 4 ..][0..4].* = t.out[i] ++ .{0};
        }
        out[24..28].* = t.low ++ .{@as(f32, @floatFromInt(t.n))};
        out[28..32].* = t.high ++ .{0};
        @memcpy(out[shader_head..][0 .. steps + 1], &t.encode);
        @memcpy(out[shader_head + steps + 1 ..][0 .. steps + 1], &t.decode);
        @memcpy(out[shader_head + 2 * (steps + 1) ..], @as([]const f32, @ptrCast(t.grid)));
        return out;
    }
    pub const shader_head = 32;
    /// What the shader gets for no table: one of no steps.
    pub const none: [shader_head]f32 = @splat(0);

    fn small(m: fwg.Matrix) Matrix {
        var out: Matrix = undefined;
        for (&out, m) |*row, from| for (row, from) |*v, x| {
            v.* = @floatCast(x);
        };
        return out;
    }

    /// Linear light in FWG. What the table has no room for, such as highlights
    /// above white, keeps its distance from what it has.
    pub fn apply(t: *const Table, wide: [3]f32) [3]f32 {
        const light = times(&t.in, wide);
        var inside: [3]f32 = undefined;
        var codes: [3]f32 = undefined;
        for (&inside, &codes, light) |*i, *code, v| {
            i.* = @min(1, @max(0, v));
            code.* = at(&t.encode, @sqrt(i.*));
        }
        var done = t.look(codes);
        for (&done, light, inside) |*v, l, i| v.* = at(&t.decode, @min(1, @max(0, v.*))) + l - i;
        return times(&t.out, done);
    }

    fn at(curve: *const Curve, v: f32) f32 {
        const x = v * steps;
        const i: usize = @min(steps - 1, @as(usize, @intFromFloat(x)));
        return curve[i] + (x - @as(f32, @floatFromInt(i))) * (curve[i + 1] - curve[i]);
    }

    /// Between the four corners of a tetrahedron, one edge of which is where
    /// greys are, so that they stay as the table has them.
    fn look(t: *const Table, codes: [3]f32) [3]f32 {
        const strides = [3]usize{ t.n * t.n, t.n, 1 };
        var corner: usize = 0;
        var part: [3]f32 = undefined;
        for (&part, codes, t.low, t.high, strides) |*p, v, low, high, stride| {
            const x = @min(1, @max(0, (v - low) / (high - low))) * @as(f32, @floatFromInt(t.n - 1));
            const i: usize = @min(t.n - 2, @as(usize, @intFromFloat(x)));
            p.* = x - @as(f32, @floatFromInt(i));
            corner += i * stride;
        }
        // From the channel that is furthest on to the one that is least.
        var order = [3]usize{ 0, 1, 2 };
        if (part[order[0]] < part[order[1]]) std.mem.swap(usize, &order[0], &order[1]);
        if (part[order[1]] < part[order[2]]) std.mem.swap(usize, &order[1], &order[2]);
        if (part[order[0]] < part[order[1]]) std.mem.swap(usize, &order[0], &order[1]);
        var out = t.grid[corner];
        for (order) |k| {
            const next = corner + strides[k];
            for (&out, t.grid[corner], t.grid[next]) |*o, a, b| o.* += part[k] * (b - a);
            corner = next;
        }
        return out;
    }
};

pub fn times(m: *const Matrix, v: [3]f32) [3]f32 {
    var out: [3]f32 = undefined;
    for (&out, m) |*o, r| o.* = r[0] * v[0] + r[1] * v[1] + r[2] * v[2];
    return out;
}

// ---- files

pub const Error = error{ NoTable, Damaged, Unsupported, OutOfMemory };
/// Steps each way. Adobe's go up to 32, others to 65 and rarely more.
const most_steps = 129;

/// Whether the app can use a file of this name.
pub fn isProfile(name: []const u8) bool {
    return isCube(name) or isChart(name) or isDcp(name) or std.ascii.endsWithIgnoreCase(name, ".xmp");
}
fn isChart(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, Chart.extension);
}
fn isDcp(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".dcp");
}
fn isCube(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".cube");
}

fn read(gpa: std.mem.Allocator, name: []const u8, bytes: []const u8) Error!Table {
    return if (isCube(name)) readCube(gpa, bytes) else readXmp(gpa, bytes);
}

/// As Resolve and others write them. The file doesn't say what colors they are
/// for: they are taken to be those of Rec.709, in and out. `Settings.gamma` has
/// the curve.
fn readCube(gpa: std.mem.Allocator, bytes: []const u8) Error!Table {
    var n: usize = 0;
    var low: [3]f32 = @splat(0);
    var high: [3]f32 = @splat(1);
    var grid: []([3]f32) = &.{};
    errdefer gpa.free(grid);
    var count: usize = 0;
    var lines = std.mem.tokenizeAny(u8, bytes, "\r\n");
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const word = words.next() orelse continue;
        if (word[0] == '#' or std.mem.eql(u8, word, "TITLE")) continue;
        if (std.mem.eql(u8, word, "LUT_3D_SIZE")) {
            if (n > 0) return error.Damaged;
            n = std.fmt.parseInt(usize, words.next() orelse "", 10) catch return error.Damaged;
            if (n < 2 or n > most_steps) return error.Unsupported;
            grid = try gpa.alloc([3]f32, n * n * n);
        } else if (std.mem.eql(u8, word, "DOMAIN_MIN")) {
            low = try three(words.next() orelse "", &words);
        } else if (std.mem.eql(u8, word, "DOMAIN_MAX")) {
            high = try three(words.next() orelse "", &words);
        } else if (std.mem.eql(u8, word, "LUT_3D_INPUT_RANGE")) {
            low = @splat(try number(words.next() orelse ""));
            high = @splat(try number(words.next() orelse ""));
        } else if (std.mem.startsWith(u8, word, "LUT_1D")) {
            return error.Unsupported;
        } else if (std.ascii.isAlphabetic(word[0]) and !std.ascii.eqlIgnoreCase(word, "nan") and !std.ascii.eqlIgnoreCase(word, "inf")) {
            continue; // some program's own
        } else {
            if (count >= grid.len) return if (n == 0) error.NoTable else error.Damaged;
            // Red is the fastest there.
            const i = (count % n) * n * n + (count / n % n) * n + count / (n * n);
            grid[i] = try three(word, &words);
            count += 1;
        }
    }
    if (n == 0) return error.NoTable;
    if (count != grid.len) return error.Damaged;
    for (low, high) |a, b| if (!(b > a)) return error.Damaged;
    var out: Table = .init(grid, n, .srgb, .video);
    out.low = low;
    out.high = high;
    return out;
}

fn number(word: []const u8) Error!f32 {
    const v = std.fmt.parseFloat(f32, word) catch return error.Damaged;
    return if (std.math.isFinite(v)) v else error.Damaged;
}
fn three(first: []const u8, rest: anytype) Error![3]f32 {
    var out = [3]f32{ try number(first), 0, 0 };
    for (out[1..]) |*v| v.* = try number(rest.next() orelse return error.Damaged);
    return out;
}

/// A profile of Lightroom and Camera Raw. Only its table of colors is used: the
/// app has no counterpart for sliders that a profile may move as well.
fn readXmp(gpa: std.mem.Allocator, bytes: []const u8) Error!Table {
    const id = property(bytes, "crs:RGBTable") orelse return error.NoTable;
    var name: [128]u8 = undefined;
    const text = property(bytes, std.fmt.bufPrint(&name, "crs:Table_{s}", .{id}) catch return error.Damaged) orelse return error.NoTable;
    const packed_ = try fromBase85(gpa, text);
    defer gpa.free(packed_);
    if (packed_.len < 8) return error.Damaged;
    const size = std.mem.readInt(u32, packed_[0..4], .little);
    if (size > 16 + 6 * most_steps * most_steps * most_steps + 64) return error.Unsupported;
    const raw = try gpa.alloc(u8, size);
    defer gpa.free(raw);
    var from: std.Io.Reader = .fixed(packed_[4..]);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var inflate: std.compress.flate.Decompress = .init(&from, .zlib, &window);
    inflate.reader.readSliceAll(raw) catch return error.Damaged;
    return readTable(gpa, raw);
}

/// `dng_rgb_table` of Adobe's DNG SDK.
fn readTable(gpa: std.mem.Allocator, raw: []const u8) Error!Table {
    var r: std.Io.Reader = .fixed(raw);
    const kind = r.takeInt(u32, .little) catch return error.Damaged;
    const version = r.takeInt(u32, .little) catch return error.Damaged;
    const dimensions = r.takeInt(u32, .little) catch return error.Damaged;
    const n: usize = r.takeInt(u32, .little) catch return error.Damaged;
    if (kind != 1) return error.Damaged;
    if (version != 1 or dimensions != 3 or n < 2 or n > most_steps) return error.Unsupported;
    const grid = try gpa.alloc([3]f32, n * n * n);
    errdefer gpa.free(grid);
    for (grid, 0..) |*rgb, i| for (rgb, [3]usize{ i / (n * n), i / n % n, i % n }) |*v, at| {
        // Kept as the difference to a table that changes nothing.
        const same: u16 = @truncate((at * 0xffff + n / 2) / (n - 1));
        const more = r.takeInt(u16, .little) catch return error.Damaged;
        v.* = @as(f32, @floatFromInt(same +% more)) / 0xffff;
    };
    const primaries = r.takeInt(u32, .little) catch return error.Damaged;
    const gamma = r.takeInt(u32, .little) catch return error.Damaged;
    if (gamma > @backingInt(Table.Gamma.rec2020)) return error.Unsupported;
    return .init(grid, n, std.enums.fromInt(Table.Primaries, primaries) orelse return error.Unsupported, std.enums.fromInt(Table.Gamma, gamma).?);
}

/// The value of an attribute, or of an element, which XMP may use as well.
fn property(xml: []const u8, name: []const u8) ?[]const u8 {
    var from: usize = 0;
    while (std.mem.findPos(u8, xml, from, name)) |at| {
        from = at + name.len;
        if (at == 0 or from >= xml.len) continue;
        const rest = std.mem.trimStart(u8, xml[from..], " \t\r\n");
        if (rest.len > 0 and rest[0] == '=' and std.ascii.isWhitespace(xml[at - 1])) {
            const value = std.mem.trimStart(u8, rest[1..], " \t\r\n");
            if (value.len == 0 or (value[0] != '"' and value[0] != '\'')) continue;
            return value[1..][0 .. std.mem.findScalar(u8, value[1..], value[0]) orelse continue];
        }
        if (rest.len > 0 and rest[0] == '>' and xml[at - 1] == '<') {
            return std.mem.trim(u8, rest[1..][0 .. std.mem.findScalar(u8, rest[1..], '<') orelse continue], " \t\r\n");
        }
    }
    return null;
}

/// Adobe's own: five characters for four bytes, the lowest first.
fn fromBase85(gpa: std.mem.Allocator, text: []const u8) Error![]u8 {
    const alphabet = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?`'|()[]{}@%$#";
    const values = comptime blk: {
        var v: [256]u8 = @splat(0xff);
        for (alphabet, 0..) |ch, i| v[ch] = i;
        break :blk v;
    };
    var out: std.ArrayList(u8) = try .initCapacity(gpa, text.len / 5 * 4 + 4);
    errdefer out.deinit(gpa);
    var sum: u64 = 0;
    var by: u64 = 1;
    var n: usize = 0;
    for (text) |ch| {
        if (std.ascii.isWhitespace(ch)) continue;
        if (values[ch] == 0xff) return error.Damaged;
        sum += by * values[ch];
        by *= 85;
        n += 1;
        if (n < 5) continue;
        if (sum > 0xffff_ffff) return error.Damaged;
        out.appendSliceAssumeCapacity(&std.mem.toBytes(std.mem.nativeToLittle(u32, @intCast(sum))));
        sum = 0;
        by = 1;
        n = 0;
    }
    if (n > 1) out.appendSliceAssumeCapacity(std.mem.toBytes(std.mem.nativeToLittle(u32, @truncate(sum)))[0 .. n - 1]);
    return out.toOwnedSlice(gpa);
}

/// What a profile calls itself, with the entities of XML turned back.
fn nameIn(buf: []u8, xml: []const u8) ?[]const u8 {
    const start = std.mem.find(u8, xml, "<crs:Name>") orelse return null;
    const end = std.mem.findPos(u8, xml, start, "</crs:Name>") orelse return null;
    const text = property(xml[start..end], "rdf:li xml:lang=\"x-default\"") orelse return null;
    var w: std.Io.Writer = .fixed(buf);
    var i: usize = 0;
    while (i < text.len) {
        for ([_]struct { []const u8, u8 }{ .{ "&amp;", '&' }, .{ "&lt;", '<' }, .{ "&gt;", '>' }, .{ "&quot;", '"' }, .{ "&apos;", '\'' } }) |e| {
            if (!std.mem.startsWith(u8, text[i..], e[0])) continue;
            w.writeByte(e[1]) catch return null;
            i += e[0].len;
            break;
        } else {
            w.writeByte(text[i]) catch return null;
            i += 1;
        }
    }
    return if (w.end == 0) null else w.buffered();
}

// ---- the user's own

/// The files in the app's folder. Pictures are made on several threads, which all
/// need them, so there is one of these for the whole app.
pub const Library = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// Where imported ones are kept. Empty to have none.
    folder: []const u8,
    /// More to look in after that, one per line. What an earlier one has wins.
    extra: []const u8 = "",
    /// The files in all of them and in the folders inside, by name. Null until needed.
    index: ?Index = null,
    mutex: std.Io.Mutex = .init,
    /// Once read a table stays, as somebody may be using it. Null if it can't be
    /// read.
    known: std.ArrayList(Known) = .empty,
    /// The cameras that files are for, null if for any. Only of those that could be read.
    cameras: std.ArrayList(struct { name: []const u8, path: []const u8, camera: ?[]const u8 }) = .empty,

    /// Without a name it is no longer found, but may still be in use.
    /// Reads the cameras ahead of time: see `preload`.
    reader: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),

    const Known = struct { name: []const u8, path: []const u8, is: ?Is };
    const Is = union(enum) { table: *const Tables, chart: *const std.json.Parsed(Chart), dcp: *dcp.Profile };

    /// One for each `Settings.Gamma`, of the same grid.
    const Tables = std.EnumArray(Settings.Gamma, Table);

    const max_size = 128 << 20;

    pub fn deinit(l: *Library) void {
        l.stopReading();
        for (l.known.items) |k| {
            if (k.is) |is| l.free(is);
            l.gpa.free(k.name);
            l.gpa.free(k.path);
        }
        l.known.deinit(l.gpa);
        for (l.cameras.items) |k| {
            if (k.camera) |camera| l.gpa.free(camera);
            l.gpa.free(k.name);
            l.gpa.free(k.path);
        }
        l.cameras.deinit(l.gpa);
        l.gpa.free(l.folder);
        l.gpa.free(l.extra);
        l.forgetIndex();
    }

    /// Look in these besides the app's folder, one per line. What pictures use by now
    /// stays as it is, unless another folder comes first for a file of that name.
    pub fn setExtra(l: *Library, text: []const u8) !void {
        const copy = try l.gpa.dupe(u8, text);
        {
            l.mutex.lockUncancelable(l.io);
            defer l.mutex.unlock(l.io);
            l.gpa.free(l.extra);
            l.extra = copy;
            l.forgetIndex();
            for (l.known.items) |*k| if (k.is != null) l.retire(k);
            for (l.cameras.items) |*k| l.retire(k);
        }
        l.forgetMissing();
    }
    fn retire(l: *Library, k: anytype) void {
        if (k.name.len == 0) return;
        const now = l.locate(k.name) catch null;
        defer if (now) |path| l.gpa.free(path);
        if (now) |path| if (std.mem.eql(u8, path, k.path)) return;
        l.gpa.free(k.name);
        k.name = &.{};
    }

    /// All folders, the app's first.
    const Folders = struct {
        own: ?[]const u8,
        extra: std.mem.TokenIterator(u8, .scalar),

        fn next(f: *Folders) ?[]const u8 {
            defer f.own = null;
            return f.own orelse f.extra.next();
        }
    };
    fn folders(l: *const Library) Folders {
        return .{ .own = l.folder, .extra = std.mem.tokenizeScalar(u8, l.extra, '\n') };
    }

    const Index = struct {
        arena: std.heap.ArenaAllocator,
        paths: std.StringArrayHashMapUnmanaged([]const u8) = .empty,

        /// Of a name that is there more than once, what an earlier folder has counts,
        /// and then what is the least deep inside it.
        fn read(l: *const Library) !Index {
            var x: Index = .{ .arena = .init(l.gpa) };
            errdefer x.arena.deinit();
            const arena = x.arena.allocator();
            var all = l.folders();
            while (all.next()) |folder| {
                var dir = std.Io.Dir.cwd().openDir(l.io, folder, .{ .iterate = true }) catch continue;
                defer dir.close(l.io);
                var walker = try dir.walk(l.gpa);
                defer walker.deinit();
                var inside: std.ArrayList([]const u8) = .empty;
                while (walker.next(l.io) catch null) |entry| {
                    const name = entry.basename;
                    if (entry.kind == .directory or name[0] == '.' or !isProfile(name) or Text(160).from(name) == null) continue;
                    try inside.append(arena, try arena.dupe(u8, entry.path));
                }
                std.mem.sort([]const u8, inside.items, {}, struct {
                    fn before(_: void, a: []const u8, b: []const u8) bool {
                        const deep = [2]usize{ std.mem.countScalar(u8, a, '/'), std.mem.countScalar(u8, b, '/') };
                        return if (deep[0] != deep[1]) deep[0] < deep[1] else std.mem.lessThan(u8, a, b);
                    }
                }.before);
                for (inside.items) |path| {
                    const slot = try x.paths.getOrPut(arena, std.fs.path.basename(path));
                    if (!slot.found_existing) slot.value_ptr.* = try std.fs.path.join(arena, &.{ folder, path });
                }
            }
            return x;
        }
    };
    fn forgetIndex(l: *Library) void {
        if (l.index) |*x| x.arena.deinit();
        l.index = null;
    }

    /// The path of the first file of this name. Only while `mutex` is held.
    fn locate(l: *Library, name: []const u8) ![]const u8 {
        if (l.index == null) l.index = try .read(l);
        if (l.index.?.paths.get(name)) |path| if (std.Io.Dir.cwd().access(l.io, path, .{})) return l.gpa.dupe(u8, path) else |_| {};
        // Put there since, or written with other capitals.
        var it = l.folders();
        while (it.next()) |folder| {
            const path = try std.fs.path.join(l.gpa, &.{ folder, name });
            if (std.Io.Dir.cwd().access(l.io, path, .{})) return path else |_| l.gpa.free(path);
        }
        return error.FileNotFound;
    }

    fn free(l: *Library, is: Is) void {
        switch (is) {
            .table => |t| {
                l.gpa.free(t.values[0].grid);
                l.gpa.destroy(t);
            },
            .chart => |chart| {
                chart.deinit();
                l.gpa.destroy(chart);
            },
            .dcp => |p| {
                p.deinit();
                l.gpa.destroy(p);
            },
        }
    }

    fn find(l: *Library, name: []const u8, gamma: Settings.Gamma) ?*const Table {
        const is = l.open(name) orelse return null;
        return if (is == .table) is.table.getPtrConst(if (isCube(name)) gamma else .g2_4) else null;
    }

    fn open(l: *Library, name: []const u8) ?Is {
        if (l.folder.len == 0 or name.len == 0) return null;
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        for (l.known.items) |k| if (std.mem.eql(u8, k.name, name)) return k.is;
        const key = l.gpa.dupe(u8, name) catch return null;
        // Out of a file somebody else may have made.
        const sound = std.mem.findAny(u8, name, "/\\") == null and isProfile(name);
        const path: []const u8 = if (sound) l.locate(name) catch &.{} else &.{};
        const is = if (path.len > 0) l.load(name, path) catch null else null;
        l.known.append(l.gpa, .{ .name = key, .path = path, .is = is }) catch {
            l.gpa.free(key);
            l.gpa.free(path);
            if (is) |x| l.free(x);
            return null;
        };
        return is;
    }

    fn load(l: *Library, name: []const u8, path: []const u8) !Is {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(l.io, path, l.gpa, .limited(max_size));
        defer l.gpa.free(bytes);
        if (isChart(name)) {
            const chart = try l.gpa.create(std.json.Parsed(Chart));
            errdefer l.gpa.destroy(chart);
            const arena = try l.gpa.create(std.heap.ArenaAllocator);
            arena.* = .init(l.gpa);
            chart.arena = arena;
            errdefer chart.deinit();
            chart.value = try readChart(arena.allocator(), bytes);
            return .{ .chart = chart };
        }
        if (isDcp(name)) {
            const p = try l.gpa.create(dcp.Profile);
            errdefer l.gpa.destroy(p);
            p.* = try dcp.read(l.gpa, bytes);
            return .{ .dcp = p };
        }
        const t = try l.gpa.create(Tables);
        errdefer l.gpa.destroy(t);
        const table = try read(l.gpa, name, bytes);
        t.* = .initFill(table);
        if (isCube(name)) {
            // The curve of Rec.2020 is that of Rec.709, with more digits.
            const other: Table = .init(table.grid, table.n, .srgb, .rec2020);
            const to = t.getPtr(.rec709);
            to.encode = other.encode;
            to.decode = other.decode;
        }
        return .{ .table = t };
    }

    /// Those that couldn't be read are tried again.
    fn forgetMissing(l: *Library) void {
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        var i: usize = 0;
        while (i < l.known.items.len) if (l.known.items[i].is == null) {
            const k = l.known.swapRemove(i);
            l.gpa.free(k.name);
            l.gpa.free(k.path);
        } else {
            i += 1;
        };
    }

    /// The camera that a file is for, if it says so. Only its name is read, as there
    /// may be many files. It stays for as long as the library.
    pub fn cameraOf(l: *Library, name: []const u8) ?[]const u8 {
        if (l.folder.len == 0 or name.len == 0 or std.mem.findAny(u8, name, "/\\") != null or isCube(name) or isChart(name) or !isProfile(name)) return null;
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        for (l.cameras.items) |k| if (std.mem.eql(u8, k.name, name)) return k.camera;
        return l.findCamera(name) catch null;
    }
    fn findCamera(l: *Library, name: []const u8) !?[]const u8 {
        const path = try l.locate(name);
        errdefer l.gpa.free(path);
        // The start of a `.dcp` usually has it, and there can be thousands of them.
        var start: [16 << 10]u8 = undefined;
        var whole: []const u8 = &.{};
        defer l.gpa.free(whole);
        const found = blk: {
            if (isDcp(name)) if (dcp.modelIn(try std.Io.Dir.cwd().readFile(l.io, path, &start))) |model| break :blk model else |_| {};
            whole = try std.Io.Dir.cwd().readFileAlloc(l.io, path, l.gpa, .limited(max_size));
            break :blk if (isDcp(name)) try dcp.modelIn(whole) else property(whole, "crs:CameraModelRestriction");
        };
        try l.cameras.ensureUnusedCapacity(l.gpa, 1);
        const key = try l.gpa.dupe(u8, name);
        errdefer l.gpa.free(key);
        const camera = if (found) |x| (if (x.len > 0) try l.gpa.dupe(u8, x) else null) else null;
        l.cameras.appendAssumeCapacity(.{ .name = key, .path = path, .camera = camera });
        return camera;
    }

    /// Find out in the background which cameras the files are for, so that the first
    /// menu doesn't have to. Again after the folders have changed. The library has to
    /// stay where it is.
    pub fn preload(l: *Library) void {
        l.stopReading();
        l.reader = std.Thread.spawn(.{}, readCameras, .{l}) catch null;
    }
    fn stopReading(l: *Library) void {
        const thread = l.reader orelse return;
        l.stop.store(true, .release);
        thread.join();
        l.stop.store(false, .release);
        l.reader = null;
    }
    fn readCameras(l: *Library) void {
        var arena: std.heap.ArenaAllocator = .init(l.gpa);
        defer arena.deinit();
        // The lock is only held for one file at a time, so nobody waits for long.
        for (l.list(arena.allocator()) catch return) |name| {
            if (l.stop.load(.acquire)) return;
            _ = l.cameraOf(name);
        }
    }

    /// Whether a file is of use for pictures of this camera: made for it, or for any.
    pub fn suitsCamera(l: *Library, name: []const u8, info: *const c.FcRawInfo) bool {
        if (isChart(name)) {
            const is = l.open(name) orelse return true;
            return is != .chart or is.chart.value.suits(info);
        }
        return isCalled(info, l.cameraOf(name) orelse return true);
    }

    /// The names of all files, sorted, also of those in folders inside.
    pub fn list(l: *Library, arena: std.mem.Allocator) ![]const []const u8 {
        l.forgetMissing();
        var out: std.ArrayList([]const u8) = .empty;
        if (l.folder.len == 0) return out.items;
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        l.forgetIndex();
        l.index = try .read(l);
        for (l.index.?.paths.keys()) |name| try out.append(arena, try arena.dupe(u8, name));
        std.mem.sort([]const u8, out.items, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return natural.less(a, b);
            }
        }.before);
        return out.items;
    }

    /// Copy a file into the folder, if it is of any use. Returns what it is called
    /// there. The same file again stays the one it is.
    pub fn import(l: *Library, arena: std.mem.Allocator, path: []const u8) ![]const u8 {
        if (l.folder.len == 0) return error.NoFolder;
        if (!isProfile(path)) return error.NoTable;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(l.io, path, arena, .limited(max_size));
        if (isChart(path)) {
            _ = try readChart(arena, bytes);
        } else if (isDcp(path)) {
            var p = try dcp.read(l.gpa, bytes);
            p.deinit();
        } else {
            const table = try read(l.gpa, path, bytes);
            l.gpa.free(table.grid);
        }
        var buf: [120]u8 = undefined;
        var stem: []const u8 = std.fs.path.stem(path);
        if (std.ascii.endsWithIgnoreCase(path, ".xmp")) if (nameIn(&buf, bytes)) |own| {
            for (buf[0..own.len]) |*ch| if (ch.* == '/' or ch.* == ':' or ch.* == '\\' or ch.* < ' ') {
                ch.* = '-';
            };
            if (own[0] != '.') stem = own;
        };
        if (stem.len > 120) stem = path[0..0];
        if (stem.len == 0) stem = "Profile";
        return l.keep(arena, stem, if (isCube(path)) ".cube" else if (isChart(path)) Chart.extension else if (isDcp(path)) ".dcp" else ".xmp", bytes);
    }

    /// Save what was found with a chart. Returns what it is called in the folder.
    pub fn keepChart(l: *Library, arena: std.mem.Allocator, stem: []const u8, chart: *const Chart) ![]const u8 {
        if (l.folder.len == 0) return error.NoFolder;
        if (!chart.isSound()) return error.Damaged;
        return l.keep(arena, stem[0..@min(stem.len, 120)], Chart.extension, try std.json.Stringify.valueAlloc(arena, chart.*, .{ .whitespace = .indent_2 }));
    }

    fn keep(l: *Library, arena: std.mem.Allocator, stem: []const u8, extension: []const u8, bytes: []const u8) ![]const u8 {
        try std.Io.Dir.cwd().createDirPath(l.io, l.folder);
        defer l.forgetMissing();
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        l.forgetIndex();
        for (1..1000) |i| {
            const name = if (i == 1) try std.mem.concat(arena, u8, &.{ stem, extension }) else try std.fmt.allocPrint(arena, "{s} {d}{s}", .{ stem, i, extension });
            // Pictures only know the name, so one in another folder counts as well.
            const found = l.locate(name) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory else null;
            defer if (found) |path| l.gpa.free(path);
            const to = found orelse try std.fs.path.join(arena, &.{ l.folder, name });
            const there = std.Io.Dir.cwd().readFileAlloc(l.io, to, arena, .limited(max_size)) catch |err| switch (err) {
                error.FileNotFound => {
                    try files.writeAtomic(l.io, to, bytes);
                    l.forgetIndex();
                    return name;
                },
                else => continue,
            };
            if (std.mem.eql(u8, there, bytes)) return name;
        }
        return error.NoFolder;
    }
};

var shared: ?Library = null;

/// Before anything needs it, or in scripts while nothing does.
pub fn setFolder(gpa: std.mem.Allocator, io: std.Io, folder: []const u8) void {
    close();
    shared = .{ .gpa = gpa, .io = io, .folder = gpa.dupe(u8, folder) catch return };
}
pub fn close() void {
    if (shared) |*l| l.deinit();
    shared = null;
}
pub fn library() ?*Library {
    return if (shared) |*l| l else null;
}

/// The table that `s` needs, or null if it needs none or there is none.
pub fn tableFor(s: *const Settings) ?*const Table {
    if (s.kind != .file) return null;
    return (library() orelse return null).find(s.file.slice(), s.gamma);
}

/// The same for what was found with a chart, which may be for another camera.
pub fn chartFor(s: *const Settings) ?*const Chart {
    if (s.kind != .file or !isChart(s.file.slice())) return null;
    const is = (library() orelse return null).open(s.file.slice()) orelse return null;
    return if (is == .chart) &is.chart.value else null;
}

/// Whether the process can be used with pictures of this camera, as far as its file says.
pub fn suits(s: *const Settings, info: *const c.FcRawInfo) bool {
    if (s.kind != .file) return true;
    return (library() orelse return true).suitsCamera(s.file.slice(), info);
}

/// Whether a profile means this camera by `name`. Makers, LibRaw and Adobe write the
/// same name with other spaces, capitals, or the maker twice.
fn isCalled(info: *const c.FcRawInfo, name: []const u8) bool {
    const make = std.mem.sliceTo(&info.make, 0);
    const model = std.mem.sliceTo(&info.model, 0);
    // Hasselblad's are named by sensor and coating. LibRaw adds what came after it, like
    // "-II", but has the same colors for these. Adobe has one profile for all.
    var sensor: []const u8 = std.mem.sliceTo(&info.known_as[0], 0);
    if (std.mem.find(u8, sensor, "-Coated")) |i| {
        if (std.mem.findScalarPos(u8, sensor, i + 1, '-')) |end| sensor = sensor[0..end];
    }
    if (name.len == 0) return false;
    for ([_][2][]const u8{
        .{ make, model },
        .{ "", model },
        .{ "", std.mem.sliceTo(&info.camera, 0) },
        .{ "", sensor },
        .{ "", std.mem.sliceTo(&info.known_as[1], 0) },
    }) |own| {
        var a: Letters = .{ .text = name };
        var first: Letters = .{ .text = own[0] };
        var second: Letters = .{ .text = own[1] };
        while (true) {
            const x = a.next();
            if (x != (first.next() orelse second.next())) break;
            if (x == null) return true;
        }
    }
    return false;
}
const Letters = struct {
    text: []const u8,
    i: usize = 0,
    fn next(l: *Letters) ?u8 {
        while (l.i < l.text.len) {
            defer l.i += 1;
            if (l.text[l.i] > ' ') return std.ascii.toLower(l.text[l.i]);
        }
        return null;
    }
};

/// The profile of Lightroom that `s` asks for, also if it is for another camera: see `suits`.
pub fn dcpFor(s: *const Settings) ?*const dcp.Profile {
    if (s.kind != .file or !isDcp(s.file.slice())) return null;
    const is = (library() orelse return null).open(s.file.slice()) orelse return null;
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
    return s.kind == .file and tableFor(s) == null and chartFor(s) == null and dcpFor(s) == null;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn expectNear(want: [3]f32, got: [3]f32, by: f32) !void {
    for (want, got) |a, b| try testing.expectApproxEqAbs(a, b, by);
}

test "the matrix of the RAW takes its white to grey, and other light to D50" {
    // Of an X1D II, as it stands in its files.
    const from_xyz: fwg.Matrix = .{ .{ 1.0887, -0.6152, 0.1034 }, .{ -0.3564, 1.2412, 0.4224 }, .{ 0.0063, 0.0626, 1.0123 } };
    const hasselblad: white.Camera = .one(from_xyz);
    for ([_][2]f32{ .{ 1, 1 }, .{ 1.713, 2.206 }, .{ 2.9, 1.25 }, .{ 0.3, 6 }, .{ 6, 0.3 } }) |gains| {
        try expectNear(@splat(1), times(&embedded(&hasselblad, gains), @splat(1)), 1e-5);
    }
    // In D50 nothing has to be adapted, so a color is just what the camera saw.
    const xyz = [3]f64{ 0.3, 0.2, 0.1 };
    const grey = fwg.column(from_xyz, fwg.d50);
    const seen = fwg.column(from_xyz, xyz);
    const gains = [2]f32{ @floatCast(grey[1] / grey[0]), @floatCast(grey[1] / grey[2]) };
    const got = times(&embedded(&hasselblad, gains), .{ @floatCast(seen[0] / grey[0]), @floatCast(seen[1] / grey[1]), @floatCast(seen[2] / grey[2]) });
    const want = fwg.column(comptime fwg.inverse(fwg.to_xyz_d50), xyz);
    try expectNear(.{ @floatCast(want[0]), @floatCast(want[1]), @floatCast(want[2]) }, got, 1e-4);
}

test "two matrices of a file are blended for the light, and greys stay grey" {
    const warm: fwg.Matrix = .{ .{ 1.4033, -0.9005, 0.4615 }, .{ 0.7955, 0.4964, -0.2919 }, .{ -0.1645, -0.7104, 1.7 } };
    const cool: fwg.Matrix = .{ .{ 0.8667, -0.0909, 0.1885 }, .{ 0.3786, 0.7354, -0.114 }, .{ 0.0082, -0.4355, 1.2524 } };
    var leaf: white.Camera = .{
        .kelvins = .{ 2850, 5500 },
        .from_xyz = .{
            .{ .{ 0.3941, 0.2002, 0.192 }, .{ -0.2742, 0.6674, 0.7236 }, .{ -0.051, 0.1923, 0.83 } },
            .{ .{ 0.2046, 0.8818, -0.1354 }, .{ -1.2994, 1.9563, 0.3596 }, .{ -0.2984, 0.4897, 0.753 } },
        },
        .to_xyz = .{ warm, cool },
    };
    const lights = [_]f32{ 2400, 2850, 4000, 5500, 9000 };
    for (lights) |t| {
        const gains = white.gainsOf(&leaf, .{ .kelvin = t, .tint = 0 });
        const m = embedded(&leaf, gains);
        try expectNear(@splat(1), times(&m, @splat(1)), 1e-5);
        const back = fwg.column(fwg.to_xyz_d50, .{ m[0][0], m[1][0], m[2][0] });
        if (t <= 2850) try testing.expectApproxEqAbs(warm[0][0], back[0], 2e-3);
        if (t >= 5500) try testing.expectApproxEqAbs(cool[0][0], back[0], 2e-3);
        if (t == 4000) try testing.expect(back[0] < warm[0][0] - 0.1 and back[0] > cool[0][0] + 0.1);
    }
    leaf.to_xyz = null;
    for (lights) |t| try expectNear(@splat(1), times(&embedded(&leaf, white.gainsOf(&leaf, .{ .kelvin = t, .tint = 0 })), @splat(1)), 1e-5);
}

test "the measured matrices are met, blended by 1/T, and kept at the ends" {
    // Worked out apart from this code.
    const want = [_][3]f32{ .{ 0.390069577, 0.150100838, 0.105563072 }, .{ 0.429496193, 0.187556699, 0.121894335 }, .{ 0.501915889, 0.237292795, 0.130032002 }, .{ 0.518107917, 0.260374627, 0.136416165 } };
    for (x1d2.kelvins, want) |t, w| try expectNear(w, times(&x1d2.at(t), .{ 0.5, 0.2, 0.1 }), 2e-6);
    try testing.expectEqual(x1d2.matrices[0], x1d2.at(1500));
    try testing.expectEqual(x1d2.matrices[3], x1d2.at(12000));
    // Half way in 1/T.
    const half = x1d2.at(2.0 / (1.0 / 2950.0 + 1.0 / 5650.0));
    try testing.expectApproxEqAbs((x1d2.matrices[1][0][0] + x1d2.matrices[2][0][0]) / 2, half[0][0], 1e-5);
    var t: f32 = 1900;
    while (t < 10000) : (t += 130) try expectNear(@splat(1), times(&x1d2.at(t), @splat(1)), 2e-6);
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

test "the matrix of the Aptus is that of the back and then the one for flash" {
    // What a color chart was matched with in Resolve is a matrix of linear light
    // in Rec. 709. It made greys warmer and lighter as well, for the white balance
    // and exposure of that one picture, which is left out here.
    const aptus_flash: fwg.Matrix = .{ .{ 1.062313, 0.116835, -0.179148 }, .{ -0.012168, 1.147161, -0.134993 }, .{ 0.016843, -0.202061, 1.185218 } };
    const forward: fwg.Matrix = .{ .{ 0.8667, -0.0909, 0.1885 }, .{ 0.3786, 0.7354, -0.114 }, .{ 0.0082, -0.4355, 1.2524 } };
    const to_srgb = fwg.product(fwg.outOf(fwg.srgb), fwg.product(fwg.inverse(fwg.to_xyz_d50), forward));
    const want = fwg.product(fwg.into(fwg.srgb), fwg.product(aptus_flash, to_srgb));
    for (want, aptus_ii_5.matrices[0]) |a, b| for (a, b) |x, y| try testing.expectApproxEqAbs(x, y, 5e-4);
    // Greys stay grey, in any light.
    for ([_]f32{ 2000, 5500, 9000 }) |t| try expectNear(@splat(1), times(&aptus_ii_5.at(t), @splat(1)), 1e-6);

    var info = std.mem.zeroes(c.FcRawInfo);
    @memcpy(info.make[0..4], "Leaf");
    @memcpy(info.model[0..10], "Aptus-II 5");
    try testing.expectEqual(aptus_ii_5.matrices[0], matrixFor(&info, .{ 1.2, 1.4 }, &.{ .kind = .film }));
    info.model[9] = '6';
    try testing.expect(!hasFilm(&info));
}

test "a table that changes nothing changes nothing, and highlights pass it" {
    const cube =
        \\TITLE "Same"
        \\# a comment
        \\LUT_3D_SIZE 2
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\1 1 0
        \\0 0 1
        \\1 0 1
        \\0 1 1
        \\1 1 1
    ;
    const t = try readCube(testing.allocator, cube);
    defer testing.allocator.free(t.grid);
    for ([_][3]f32{ .{ 0.18, 0.18, 0.18 }, .{ 0.5, 0.2, 0.1 }, .{ 0, 0.4, 0.02 }, .{ 2, 1.5, 1.1 } }) |v| try expectNear(v, t.apply(v), 1e-4);
}

test "red is the fastest in a cube, and what isn't one is refused" {
    // Only full red is another color.
    const t = try readCube(testing.allocator, "LUT_3D_SIZE 2\r\n0 0 0\r\n0.5 0.25 0\r\n0 1 0\r\n1 1 0\r\n0 0 1\r\n1 0 1\r\n0 1 1\r\n1 1 1\r\n");
    defer testing.allocator.free(t.grid);
    try expectNear(.{ 0.5, 0.25, 0 }, t.look(.{ 1, 0, 0 }), 1e-6);
    try expectNear(.{ 0.25, 0.125, 0 }, t.look(.{ 0.5, 0, 0 }), 1e-6);
    try testing.expectError(error.Damaged, readCube(testing.allocator, "LUT_3D_SIZE 2\n0 0 0\n"));
    try testing.expectError(error.NoTable, readCube(testing.allocator, "TITLE \"x\"\n"));
    try testing.expectError(error.NoTable, readCube(testing.allocator, "0 0 0\n"));
    try testing.expectError(error.Unsupported, readCube(testing.allocator, "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n"));
    try testing.expectError(error.Damaged, readCube(testing.allocator, "LUT_3D_SIZE 2\n0 0 nan\n"));
}

test "a table of Lightroom is read out of its profile" {
    // Three steps each way, in Adobe RGB, with full blue made a little red.
    const head = "<x:xmpmeta><rdf:Description\n crs:RGBTable=\"AB12\"\n crs:Table_AB12=\"";
    var raw: [16 + 27 * 6 + 28]u8 = @splat(0);
    for ([_]u32{ 1, 1, 3, 3 }, 0..) |v, i| std.mem.writeInt(u32, raw[i * 4 ..][0..4], v, .little);
    std.mem.writeInt(u16, raw[16 + 2 * 6 ..][0..2], 0x4000, .little);
    std.mem.writeInt(u32, raw[178..182], 1, .little);
    std.mem.writeInt(u32, raw[182..186], 3, .little);
    // Stored rather than compressed.
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    try bytes.appendSlice(testing.allocator, &std.mem.toBytes(std.mem.nativeToLittle(u32, raw.len)));
    try bytes.appendSlice(testing.allocator, &.{ 0x78, 0x01, 0x01, raw.len, 0, 0xff - raw.len, 0xff });
    try bytes.appendSlice(testing.allocator, &raw);
    var sum: std.hash.Adler32 = .{};
    sum.update(&raw);
    try bytes.appendSlice(testing.allocator, &std.mem.toBytes(std.mem.nativeToBig(u32, sum.adler)));
    var xml: std.ArrayList(u8) = .empty;
    defer xml.deinit(testing.allocator);
    try xml.appendSlice(testing.allocator, head);
    const alphabet = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?`'|()[]{}@%$#";
    var i: usize = 0;
    while (i < bytes.items.len) : (i += 4) {
        const some = bytes.items[i..@min(i + 4, bytes.items.len)];
        var four: [4]u8 = @splat(0);
        @memcpy(four[0..some.len], some);
        var v = std.mem.readInt(u32, &four, .little);
        for (0..some.len + 1) |_| {
            try xml.append(testing.allocator, alphabet[v % 85]);
            v /= 85;
        }
    }
    try xml.appendSlice(testing.allocator, "\"><crs:Name><rdf:Alt><rdf:li xml:lang=\"x-default\">Warm &amp; soft</rdf:li></rdf:Alt></crs:Name></rdf:Description>");
    const t = try readXmp(testing.allocator, xml.items);
    defer testing.allocator.free(t.grid);
    try expectNear(.{ 0.25, 0, 1 }, t.look(.{ 0, 0, 1 }), 1e-4);
    try expectNear(.{ 1, 1, 1 }, t.look(.{ 1, 1, 1 }), 1e-6);
    try testing.expectEqual(small_adobe, t.in);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("Warm & soft", nameIn(&buf, xml.items).?);
    try testing.expectError(error.NoTable, readXmp(testing.allocator, "<x crs:Exposure=\"1\">"));
}
const small_adobe = Table.small(fwg.outOf(fwg.adobe_rgb));

test "files are kept once, under a name of their own" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [1024]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    const cube = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
    const a = try std.fs.path.join(arena, &.{ root, "Look.cube" });
    try files.writeAtomic(testing.io, a, cube);
    var l: Library = .{ .gpa = testing.allocator, .io = testing.io, .folder = try std.fs.path.join(testing.allocator, &.{ root, "Processes" }) };
    defer l.deinit();
    try testing.expect(l.find("Look.cube", .g2_4) == null);
    try testing.expectEqualStrings("Look.cube", try l.import(arena, a));
    try testing.expectEqualStrings("Look.cube", try l.import(arena, a));
    try testing.expect(l.find("Look.cube", .g2_4) != null);
    const two = [_]*const Table{ l.find("Look.cube", .g2_4).?, l.find("Look.cube", .rec709).? };
    try testing.expect(two[0] != two[1] and two[0].grid.ptr == two[1].grid.ptr);
    // Halfway in light is 0.749 by 2.4 and 0.705 by Rec.709.
    try testing.expectApproxEqAbs(0.7492, two[0].encode[@round(Table.steps * 0.70710678)], 1e-3);
    try testing.expectApproxEqAbs(0.7055, two[1].encode[@round(Table.steps * 0.70710678)], 1e-3);
    try files.writeAtomic(testing.io, a, cube ++ "# other\n");
    try testing.expectEqualStrings("Look 2.cube", try l.import(arena, a));
    try testing.expectEqual(2, (try l.list(arena)).len);
    try testing.expect(l.find("../Look.cube", .g2_4) == null);
    try files.writeAtomic(testing.io, a, "nothing");
    try testing.expectError(error.NoTable, l.import(arena, a));
}

test "files in extra folders are found by name, and the first folder wins" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [1024]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    const cube = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n";
    const own = try std.fs.path.join(arena, &.{ root, "Processes" });
    const a = try std.fs.path.join(arena, &.{ root, "a" });
    const b = try std.fs.path.join(arena, &.{ root, "b" });
    for ([_][]const u8{ own, a, b }) |folder| try std.Io.Dir.cwd().createDirPath(testing.io, folder);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ a, "Look.cube" }), cube);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ b, "Look.cube" }), cube ++ "# other\n");
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ b, "More.cube" }), cube);

    var l: Library = .{ .gpa = testing.allocator, .io = testing.io, .folder = try testing.allocator.dupe(u8, own) };
    defer l.deinit();
    try testing.expect(l.find("Look.cube", .g2_4) == null);
    try l.setExtra(a);
    const first = l.find("Look.cube", .g2_4).?;
    // One more after it changes nothing for what is in use.
    try l.setExtra(try std.mem.join(arena, "\n", &.{ a, b }));
    try testing.expectEqual(first, l.find("Look.cube", .g2_4).?);
    try testing.expectEqual(2, (try l.list(arena)).len);
    // Before it, the other file counts. The old one may still be in use.
    try l.setExtra(try std.mem.join(arena, "\n", &.{ b, a }));
    try testing.expect(l.find("Look.cube", .g2_4).? != first);
    try testing.expectEqual(2, first.n);
    // Importing doesn't take the place of a file that pictures may use.
    const c_ = try std.fs.path.join(arena, &.{ root, "Look.cube" });
    try files.writeAtomic(testing.io, c_, cube ++ "# third\n");
    try testing.expectEqualStrings("Look 2.cube", try l.import(arena, c_));
    // Folders inside count too, but what lies further out comes first.
    const deep = try std.fs.path.join(arena, &.{ own, "Studio", "2026" });
    try std.Io.Dir.cwd().createDirPath(testing.io, deep);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ deep, "Deep.cube" }), cube);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ deep, "Look 2.cube" }), "nothing");
    try testing.expectEqual(4, (try l.list(arena)).len);
    try testing.expect(l.find("Deep.cube", .g2_4) != null and l.find("Look 2.cube", .g2_4) != null);
    try testing.expectEqualStrings("Deep.cube", try l.import(arena, try std.fs.path.join(arena, &.{ deep, "Deep.cube" })));
    try l.setExtra("");
    try testing.expect(l.find("Look.cube", .g2_4) == null and l.find("Look 2.cube", .g2_4) != null);
}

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

    setFolder(testing.allocator, testing.io, root);
    defer close();
    const l = library().?;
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

test "cameras are known by all of their names" {
    var info = std.mem.zeroes(c.FcRawInfo);
    @memcpy(info.make[0..10], "Hasselblad");
    @memcpy(info.model[0..10], "X1D II 50C");
    @memcpy(info.known_as[0][0..27], "Hasselblad 50-15-Coated5-II");
    try testing.expect(isCalled(&info, "Hasselblad X1D II 50C") and isCalled(&info, "hasselblad 50-15-coated5"));
    for ([_][]const u8{ "", "Hasselblad", "Hasselblad X1D", "Hasselblad 50-Coated5", "Hasselblad 50-15-Coated", "Canon EOS R" }) |other| try testing.expect(!isCalled(&info, other));
}

test "a profile that is dropped into the folder is there without importing it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [1024]u8 = undefined;
    const root = buf[0..try tmp.dir.realPath(testing.io, &buf)];
    setFolder(testing.allocator, testing.io, root);
    defer close();
    var info = std.mem.zeroes(c.FcRawInfo);
    @memcpy(info.make[0..5], "MAKER");
    @memcpy(info.model[0..3], "One");
    const other = std.mem.zeroes(c.FcRawInfo);
    var s: Settings = .{ .kind = .file, .file = Text(160).from("Maker One Standard.DCP").? };
    try testing.expect(isMissing(&s) and lookFor(&s, &info, .{ 2, 1.5 }) == null);
    try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ root, "Maker One Standard.DCP" }), try dcp.sample(arena));
    // Reading ahead finds its camera, and can be started again at any time.
    library().?.preload();
    library().?.preload();
    library().?.reader.?.join();
    library().?.reader = null;
    try testing.expectEqual(1, library().?.cameras.items.len);
    // Opening the menu looks again.
    try testing.expectEqualStrings("Maker One Standard.DCP", (try library().?.list(arena))[0]);
    try testing.expect(!isMissing(&s) and tableFor(&s) == null);
    const plain = lookFor(&s, &info, .{ 2, 1.5 }).?;
    s.tone_curve = true;
    const toned = lookFor(&s, &info, .{ 2, 1.5 }).?;
    try testing.expectEqual(plain.address(), toned.address());
    try testing.expect(plain.numbers()[1] == 0 and toned.numbers()[1] == 1 and plain.numbers()[0] == toned.numbers()[0]);
    // Its matrix, for whatever light, leaves greys grey.
    for ([_][2]f32{ .{ 2, 1.5 }, .{ 1.3, 2.4 } }) |gains| for (matrixFor(&info, gains, &s)) |row| try testing.expectApproxEqAbs(1, row[0] + row[1] + row[2], 1e-3);
    // With another camera it does nothing.
    try testing.expect(suits(&s, &info) and !suits(&s, &other) and lookFor(&s, &other, .{ 2, 1.5 }) == null);
    try testing.expectEqual(matrixFor(&other, .{ 2, 1.5 }, &.{}), matrixFor(&other, .{ 2, 1.5 }, &s));
    // Looks may be for one as well, or for any.
    for ([_][]const u8{ "", "Maker One", "Maker Two" }, [_]bool{ true, true, false }) |camera, fits| {
        const name = try std.fmt.allocPrint(arena, "For {s}.xmp", .{camera});
        try files.writeAtomic(testing.io, try std.fs.path.join(arena, &.{ root, name }), try std.fmt.allocPrint(arena, "<a crs:CameraModelRestriction=\"{s}\"/>", .{camera}));
        try testing.expectEqual(fits, library().?.suitsCamera(name, &info));
    }
}
