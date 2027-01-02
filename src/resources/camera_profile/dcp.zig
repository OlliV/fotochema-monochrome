//! Camera profiles of Lightroom and Camera Raw (.dcp): how one camera sees colors,
//! in a warmer and a cooler light. The DNG specification describes them.
//!
//! A matrix for the light takes the colors of the camera to real ones. Then come,
//! in linear ProPhoto RGB, a table that corrects what the matrix can't, also for the
//! light, a table for the look, and if it is wanted a tone curve. The tables turn hues and
//! make colors stronger and lighter, and leave greys alone.
//!
//! How much lighter a profile asks the picture to be isn't used, nor is
//! a third light, which few have.
const std = @import("std");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const Camera = @import("camera.zig").Camera;
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");

const Matrix = [3][3]f32;
pub const Error = error{ Damaged, Unsupported, OutOfMemory };

/// By hue, saturation and value: degrees to turn the hue, and what to multiply the
/// other two with.
pub const Map = struct {
    hues: usize,
    saturations: usize,
    values: usize,
    /// Values go by the curve of sRGB.
    encoded: bool,
    /// Saturation the fastest, then hue, then value.
    data: []const f32,

    fn entry(m: *const Map, h: usize, s: usize, v: usize) [3]f32 {
        return m.data[((v * m.hues + h) * m.saturations + s) * 3 ..][0..3].*;
    }

    /// Hue 0 to 6, and the others 0 to 1.
    fn at(m: *const Map, hsv: [3]f32) [3]f32 {
        const x = hsv[0] * @as(f32, @floatFromInt(m.hues)) / 6;
        const h0 = @min(@as(usize, @intFromFloat(x)), m.hues - 1);
        const s = step(hsv[1], m.saturations);
        const v = step(hsv[2], m.values);
        const part_h = @min(1, x - @as(f32, @floatFromInt(h0)));
        const h = [2]usize{ h0, if (h0 + 1 < m.hues) h0 + 1 else 0 };
        var out: [3]f32 = @splat(0);
        for (h, [2]f32{ 1 - part_h, part_h }) |hi, kh| for ([2]usize{ s.at, s.next }, [2]f32{ 1 - s.part, s.part }) |si, ks| {
            for ([2]usize{ v.at, v.next }, [2]f32{ 1 - v.part, v.part }) |vi, kv| {
                for (&out, m.entry(hi, si, vi)) |*o, e| o.* += kh * ks * kv * e;
            }
        };
        return out;
    }

    const Step = struct { at: usize, next: usize, part: f32 };
    fn step(v: f32, n: usize) Step {
        if (n < 2) return .{ .at = 0, .next = 0, .part = 0 };
        const x = v * @as(f32, @floatFromInt(n - 1));
        const i: usize = @min(n - 2, @as(usize, @intFromFloat(x)));
        return .{ .at = i, .next = i + 1, .part = x - @as(f32, @floatFromInt(i)) };
    }
};

/// Colors, 0 to 1, by one map or between two of the same size.
fn mapped(a: *const Map, b: *const Map, cool: f32, rgb: [3]f32) [3]f32 {
    var hsv = toHsv(rgb);
    if (a.encoded) hsv[2] = srgb.toTone(hsv[2]);
    var change = a.at(hsv);
    if (a != b and cool > 0) for (&change, b.at(hsv)) |*o, v| {
        o.* += cool * (v - o.*);
    };
    hsv[0] += change[0] / 60;
    hsv[1] = std.math.clamp(hsv[1] * change[1], 0, 1);
    hsv[2] = std.math.clamp(hsv[2] * change[2], 0, 1);
    if (a.encoded) hsv[2] = srgb.toLight(hsv[2]);
    return fromHsv(hsv);
}

/// Hue is 0 to 6, red being 0.
fn toHsv(rgb: [3]f32) [3]f32 {
    const v = @max(rgb[0], rgb[1], rgb[2]);
    const gap = v - @min(rgb[0], rgb[1], rgb[2]);
    if (!(gap > 0)) return .{ 0, 0, v };
    const h = if (rgb[0] == v) (rgb[1] - rgb[2]) / gap else if (rgb[1] == v) 2 + (rgb[2] - rgb[0]) / gap else 4 + (rgb[0] - rgb[1]) / gap;
    return .{ if (h < 0) h + 6 else h, gap / v, v };
}
fn fromHsv(hsv: [3]f32) [3]f32 {
    const h = hsv[0] - 6 * @floor(hsv[0] / 6);
    var out: [3]f32 = undefined;
    for (&out, [3]f32{ 0, 4, 2 }) |*o, from| {
        const x = h + from;
        const k = @abs((if (x >= 6) x - 6 else x) - 3) - 1;
        o.* = hsv[2] * (1 - hsv[1] * (1 - std.math.clamp(k, 0, 1)));
    }
    return out;
}

pub const Profile = struct {
    arena: std.heap.ArenaAllocator,
    /// Its matrices, for the lights they were made in.
    camera: Camera,
    /// For both lights, or the same twice.
    hues: ?[2]Map,
    look: ?Map,
    /// By the root of the light.
    curve: ?*const Curve,

    pub const steps = 2048;
    pub const Curve = [steps + 1]f32;

    pub fn deinit(p: *Profile) void {
        p.arena.deinit();
    }

    /// Whether there is anything to do after the matrix.
    pub fn hasMore(p: *const Profile, with_curve: bool) bool {
        return p.hues != null or p.look != null or (with_curve and p.curve != null);
    }

    /// Linear light in FWG, after the matrix. `cool` is how much of the cooler light
    /// there is. What is brighter than white is dimmed to white for the tables and
    /// the curve, and made as much brighter again. The shader does the same in `color_profile`.
    pub fn apply(p: *const Profile, cool: f32, with_curve: bool, wide: [3]f32) [3]f32 {
        const light = times(&into, wide);
        const over = @max(1, @max(light[0], light[1], light[2]));
        var done: [3]f32 = undefined;
        for (&done, light) |*o, v| o.* = std.math.clamp(v / over, 0, 1);
        // Colors that ProPhoto doesn't have keep what is below 0.
        var rest: [3]f32 = undefined;
        for (&rest, light, done) |*o, v, inside| o.* = v / over - inside;
        if (p.hues) |*pair| done = mapped(&pair[0], &pair[1], cool, done);
        if (p.look) |*m| done = mapped(m, m, 0, done);
        if (with_curve) if (p.curve) |curve| {
            done = toned(curve, done);
        };
        for (&done, rest) |*o, r| o.* = (o.* + r) * over;
        return times(&out_of, done);
    }

    /// The most and the least of the three go by the curve, and the other stays as
    /// far between them as it was, so that hues stay.
    fn toned(curve: *const Curve, rgb: [3]f32) [3]f32 {
        const low = @min(rgb[0], rgb[1], rgb[2]);
        const high = @max(rgb[0], rgb[1], rgb[2]);
        const to_low = at(curve, low);
        const to_high = at(curve, high);
        if (!(high > low)) return @splat(to_low);
        var out: [3]f32 = undefined;
        for (&out, rgb) |*o, v| o.* = to_low + (to_high - to_low) * (v - low) / (high - low);
        return out;
    }
    fn at(curve: *const Curve, v: f32) f32 {
        const x = @sqrt(v) * steps;
        const i: usize = @min(steps - 1, @as(usize, @intFromFloat(x)));
        return curve[i] + (x - @as(f32, @floatFromInt(i))) * (curve[i + 1] - curve[i]);
    }

    /// As `color_profile` in the shader has it: both matrices and a mark of its kind,
    /// where `Table.forShader` has its numbers, the sizes of the maps, the curve and the maps.
    pub fn forShader(p: *const Profile, gpa: std.mem.Allocator) ![]f32 {
        const hues: []const f32 = if (p.hues) |*pair| pair[0].data else &.{};
        const cooler: []const f32 = if (p.hues) |*pair| pair[1].data else &.{};
        const look: []const f32 = if (p.look) |*m| m.data else &.{};
        const out = try gpa.alloc(f32, shader_head + steps + 1 + 2 * hues.len + look.len);
        @memset(out[0..shader_head], 0);
        for (0..3) |i| {
            out[i * 4 ..][0..3].* = into[i];
            out[12 + i * 4 ..][0..3].* = out_of[i];
        }
        out[31] = 1;
        if (p.hues) |*pair| out[32..36].* = sizes(&pair[0]);
        if (p.look) |*m| out[36..40].* = sizes(m);
        var rest = out[shader_head..];
        if (p.curve) |curve| @memcpy(rest[0 .. steps + 1], curve) else @memset(rest[0 .. steps + 1], 0);
        rest = rest[steps + 1 ..];
        for ([_][]const f32{ hues, cooler, look }) |some| {
            @memcpy(rest[0..some.len], some);
            rest = rest[some.len..];
        }
        return out;
    }
    const shader_head = 40;
    fn sizes(m: *const Map) [4]f32 {
        return .{ @floatFromInt(m.hues), @floatFromInt(m.saturations), @floatFromInt(m.values), if (m.encoded) 1 else 0 };
    }
};

const into = small(fwg.outOf(color_spaces.prophoto));
const out_of = small(fwg.into(color_spaces.prophoto));
fn small(m: matrices.Matrix) Matrix {
    var out: Matrix = undefined;
    for (&out, m) |*row, from| for (row, from) |*v, x| {
        v.* = @floatCast(x);
    };
    return out;
}
fn times(m: *const Matrix, v: [3]f32) [3]f32 {
    var out: [3]f32 = undefined;
    for (&out, m) |*o, row| o.* = row[0] * v[0] + row[1] * v[1] + row[2] * v[2];
    return out;
}

// ---- files

/// The tags of the DNG specification that are used.
const Tag = enum(u16) {
    model = 50708,
    from_xyz_1 = 50721,
    from_xyz_2 = 50722,
    light_1 = 50778,
    light_2 = 50779,
    hue_sizes = 50937,
    hues_1 = 50938,
    hues_2 = 50939,
    curve = 50940,
    to_xyz_1 = 50964,
    to_xyz_2 = 50965,
    look_sizes = 50981,
    look = 50982,
    hue_encoding = 51107,
    look_encoding = 51108,
    _,
};

/// A TIFF with one directory, no picture, and a mark of its own.
const File = struct {
    bytes: []const u8,
    endian: std.builtin.Endian,
    entries: []const u8,

    const Value = struct { kind: u16, count: usize, bytes: []const u8 };

    fn open(bytes: []const u8) Error!File {
        if (bytes.len < 10) return error.Damaged;
        const endian: std.builtin.Endian = if (std.mem.eql(u8, bytes[0..2], "II")) .little else if (std.mem.eql(u8, bytes[0..2], "MM")) .big else return error.Damaged;
        if (std.mem.readInt(u16, bytes[2..4], endian) != 0x4352) return error.Damaged;
        const start: usize = std.mem.readInt(u32, bytes[4..8], endian);
        if (start > bytes.len - 2) return error.Damaged;
        const n: usize = std.mem.readInt(u16, bytes[start..][0..2], endian);
        if (bytes.len - start - 2 < n * 12) return error.Damaged;
        return .{ .bytes = bytes, .endian = endian, .entries = bytes[start + 2 ..][0 .. n * 12] };
    }

    fn find(f: *const File, tag: Tag) Error!?Value {
        var i: usize = 0;
        while (i < f.entries.len) : (i += 12) {
            const e = f.entries[i..][0..12];
            if (std.mem.readInt(u16, e[0..2], f.endian) != @backingInt(tag)) continue;
            const kind = std.mem.readInt(u16, e[2..4], f.endian);
            const count: usize = std.mem.readInt(u32, e[4..8], f.endian);
            const each: usize = switch (kind) {
                1, 2, 7 => 1,
                3 => 2,
                4, 9, 11 => 4,
                5, 10, 12 => 8,
                else => return error.Unsupported,
            };
            const size = count * each;
            if (size <= 4) return .{ .kind = kind, .count = count, .bytes = e[8..][0..size] };
            const from: usize = std.mem.readInt(u32, e[8..12], f.endian);
            if (from > f.bytes.len or size > f.bytes.len - from) return error.Damaged;
            return .{ .kind = kind, .count = count, .bytes = f.bytes[from..][0..size] };
        }
        return null;
    }

    fn number(f: *const File, v: Value, i: usize) Error!f64 {
        if (i >= v.count) return error.Damaged;
        const out: f64 = switch (v.kind) {
            3 => @floatFromInt(std.mem.readInt(u16, v.bytes[i * 2 ..][0..2], f.endian)),
            4 => @floatFromInt(std.mem.readInt(u32, v.bytes[i * 4 ..][0..4], f.endian)),
            10 => blk: {
                const below = std.mem.readInt(i32, v.bytes[i * 8 + 4 ..][0..4], f.endian);
                if (below == 0) return error.Damaged;
                break :blk @as(f64, @floatFromInt(std.mem.readInt(i32, v.bytes[i * 8 ..][0..4], f.endian))) / @as(f64, @floatFromInt(below));
            },
            11 => @as(f32, @bitCast(std.mem.readInt(u32, v.bytes[i * 4 ..][0..4], f.endian))),
            else => return error.Damaged,
        };
        return if (std.math.isFinite(out)) out else error.Damaged;
    }

    fn whole(f: *const File, tag: Tag, otherwise: u32) Error!u32 {
        const v = try f.find(tag) orelse return otherwise;
        const x = try f.number(v, 0);
        return if (x >= 0 and x < 1e6) @intFromFloat(x) else error.Damaged;
    }

    fn matrix(f: *const File, tag: Tag) Error!?matrices.Matrix {
        const v = try f.find(tag) orelse return null;
        // Some cameras have four colors.
        if (v.count != 9) return error.Unsupported;
        var out: matrices.Matrix = undefined;
        var any = false;
        for (&out, 0..) |*row, i| for (row, 0..) |*o, k| {
            o.* = try f.number(v, i * 3 + k);
            any = any or o.* != 0;
        };
        return if (any) out else null;
    }

    fn map(f: *const File, arena: std.mem.Allocator, sizes: Tag, encoding: Tag, tag: Tag) Error!?Map {
        const data = try f.find(tag) orelse return null;
        const dims = try f.find(sizes) orelse return error.Damaged;
        var n: [3]usize = .{ 0, 0, 1 };
        for (n[0..@min(3, @max(2, dims.count))], 0..) |*o, i| {
            const x = try f.number(dims, i);
            if (!(x >= 1 and x <= 1024)) return error.Unsupported;
            o.* = @intFromFloat(x);
        }
        if (n[1] < 2) return error.Unsupported;
        const how = try f.whole(encoding, 0);
        if (how > 1) return error.Unsupported;
        const floats = n[0] * n[1] * n[2] * 3;
        if (floats > 1 << 22) return error.Unsupported;
        if (data.count != floats or data.kind != 11) return error.Damaged;
        const out = try arena.alloc(f32, floats);
        for (out, 0..) |*o, i| o.* = @floatCast(try f.number(data, i));
        // Greys have no hue, and have to stay as light.
        for (0..n[0] * n[2]) |i| out[i * n[1] * 3 + 2] = 1;
        return .{ .hues = n[0], .saturations = n[1], .values = n[2], .encoded = how == 1, .data = out };
    }

    /// Through all points, and as smooth as it can be between them.
    fn curve(f: *const File, arena: std.mem.Allocator) Error!?*const Profile.Curve {
        const v = try f.find(.curve) orelse return null;
        const n = v.count / 2;
        if (v.count % 2 != 0 or n < 2 or n > 1 << 16) return error.Damaged;
        const room = try arena.alloc(f64, n * 5);
        const x = room[0..n];
        const y = room[n..][0..n];
        // By how much it bends at each point.
        const bend = room[2 * n ..][0..n];
        const a = room[3 * n ..][0..n];
        const b = room[4 * n ..][0..n];
        for (x, y, 0..) |*px, *py, i| {
            px.* = try f.number(v, i * 2);
            py.* = try f.number(v, i * 2 + 1);
            if (i > 0 and !(px.* > x[i - 1])) return error.Damaged;
        }
        @memset(a, 0);
        @memset(b, 0);
        for (1..n - 1) |i| {
            const before = x[i] - x[i - 1];
            const after = x[i + 1] - x[i];
            const d = 2 * (before + after) - before * a[i - 1];
            a[i] = after / d;
            b[i] = (6 * ((y[i + 1] - y[i]) / after - (y[i] - y[i - 1]) / before) - before * b[i - 1]) / d;
        }
        bend[n - 1] = 0;
        var i = n - 1;
        while (i > 0) {
            i -= 1;
            bend[i] = if (i == 0) 0 else b[i] - a[i] * bend[i + 1];
        }
        const out = try arena.create(Profile.Curve);
        var k: usize = 0;
        for (out, 0..) |*o, step| {
            const root = @as(f64, @floatFromInt(step)) / Profile.steps;
            const at = std.math.clamp(root * root, x[0], x[n - 1]);
            while (k < n - 2 and at > x[k + 1]) k += 1;
            const wide = x[k + 1] - x[k];
            const q = (at - x[k]) / wide;
            const p = 1 - q;
            const value = p * y[k] + q * y[k + 1] + ((p * p * p - p) * bend[k] + (q * q * q - q) * bend[k + 1]) * wide * wide / 6;
            o.* = @floatCast(std.math.clamp(value, 0, 1));
        }
        return out;
    }
};

/// Kelvin of a light source as EXIF numbers it; `kelvin_of` in src/resources/raw/libraw_shim.cpp
/// is the same. Null if it isn't known.
fn kelvinOf(source: u32) ?f64 {
    return switch (source) {
        3, 17 => 2850,
        24 => 3200,
        23 => 5000,
        1, 4, 9, 18, 20 => 5500,
        10, 19, 21 => 6500,
        11, 22 => 7500,
        12 => 6400,
        13 => 5050,
        2, 14 => 4150,
        15 => 3525,
        16 => 2925,
        else => null,
    };
}

/// The camera a file is for, as Adobe calls it, without reading the rest.
pub fn modelIn(bytes: []const u8) Error!?[]const u8 {
    const f: File = try .open(bytes);
    const v = try f.find(.model) orelse return null;
    const model = std.mem.trim(u8, std.mem.sliceTo(v.bytes, 0), " ");
    return if (model.len > 0) model else null;
}

pub fn read(gpa: std.mem.Allocator, bytes: []const u8) Error!Profile {
    const f: File = try .open(bytes);
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena_state.deinit();
    const arena = arena_state.allocator();

    const first = try f.matrix(.from_xyz_1) orelse return error.Unsupported;
    const forward = try f.matrix(.to_xyz_1);
    var camera: Camera = .one(first);
    camera.to_xyz = if (forward) |m| @splat(m) else null;
    var hues: ?[2]Map = null;
    if (try f.map(arena, .hue_sizes, .hue_encoding, .hues_1)) |m| hues = @splat(m);

    const kelvins = [2]?f64{ kelvinOf(try f.whole(.light_1, 0)), kelvinOf(try f.whole(.light_2, 0)) };
    if (try f.matrix(.from_xyz_2)) |second| if (kelvins[0]) |t1| if (kelvins[1]) |t2| if (t1 != t2) {
        camera.kelvins = .{ t1, t2 };
        camera.from_xyz[1] = second;
        if (camera.to_xyz) |*pair| pair[1] = try f.matrix(.to_xyz_2) orelse pair[0];
        if (hues) |*pair| if (try f.map(arena, .hue_sizes, .hue_encoding, .hues_2)) |m| {
            pair[1] = m;
        };
        if (t1 > t2) {
            std.mem.swap(f64, &camera.kelvins[0], &camera.kelvins[1]);
            std.mem.swap(matrices.Matrix, &camera.from_xyz[0], &camera.from_xyz[1]);
            if (camera.to_xyz) |*pair| std.mem.swap(matrices.Matrix, &pair[0], &pair[1]);
            if (hues) |*pair| std.mem.swap(Map, &pair[0], &pair[1]);
        }
    };
    const look = try f.map(arena, .look_sizes, .look_encoding, .look);
    const curve = try f.curve(arena);
    return .{ .arena = arena_state, .camera = camera, .hues = hues, .look = look, .curve = curve };
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// What a test wants in a file, in the order of the tags.
pub const Made = struct {
    bytes: std.ArrayList(u8) = .empty,
    entries: std.ArrayList(u8) = .empty,
    arena: std.mem.Allocator,

    fn add(m: *Made, tag: Tag, kind: u16, count: usize, value: []const u8) !void {
        for ([_]u16{ @backingInt(tag), kind }) |v| try m.entries.appendSlice(m.arena, &std.mem.toBytes(v));
        try m.entries.appendSlice(m.arena, &std.mem.toBytes(@as(u32, @intCast(count))));
        if (value.len <= 4) {
            var room: [4]u8 = @splat(0);
            @memcpy(room[0..value.len], value);
            return m.entries.appendSlice(m.arena, &room);
        }
        try m.entries.appendSlice(m.arena, &std.mem.toBytes(@as(u32, @intCast(8 + m.bytes.items.len))));
        try m.bytes.appendSlice(m.arena, value);
    }
    fn floats(m: *Made, tag: Tag, values: []const f32) !void {
        try m.add(tag, 11, values.len, std.mem.sliceAsBytes(values));
    }
    fn matrix(m: *Made, tag: Tag, values: [9]i32) !void {
        var out: [18]i32 = undefined;
        for (values, 0..) |v, i| out[i * 2 ..][0..2].* = .{ v, 10000 };
        try m.add(tag, 10, 9, std.mem.sliceAsBytes(&out));
    }
    fn done(m: *Made) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(m.arena, "IIRC");
        try out.appendSlice(m.arena, &std.mem.toBytes(@as(u32, @intCast(8 + m.bytes.items.len))));
        try out.appendSlice(m.arena, m.bytes.items);
        try out.appendSlice(m.arena, &std.mem.toBytes(@as(u16, @intCast(m.entries.items.len / 12))));
        try out.appendSlice(m.arena, m.entries.items);
        try out.appendSlice(m.arena, &@as([4]u8, @splat(0)));
        return out.items;
    }
};

/// A profile with all there can be, for a made-up camera.
pub fn sample(arena: std.mem.Allocator) ![]const u8 {
    var m: Made = .{ .arena = arena };
    try m.add(.model, 2, 10, "Maker One\x00");
    try m.matrix(.from_xyz_1, .{ 8000, -3000, -500, -4500, 12500, 2200, -700, 1700, 6500 });
    try m.matrix(.from_xyz_2, .{ 6700, -2000, -500, -4600, 12300, 2500, -700, 1600, 6300 });
    try m.add(.light_1, 3, 1, &std.mem.toBytes(@as(u16, 17)));
    try m.add(.light_2, 3, 1, &std.mem.toBytes(@as(u16, 21)));
    var random: std.Random.DefaultPrng = .init(5);
    const r = random.random();
    for ([_]struct { Tag, Tag, [3]u32 }{ .{ .hue_sizes, .hues_1, .{ 6, 4, 1 } }, .{ .hue_sizes, .hues_2, .{ 6, 4, 1 } }, .{ .look_sizes, .look, .{ 12, 4, 5 } } }) |one| {
        const n = one[2];
        if (one[1] != .hues_2) try m.add(one[0], 4, 3, std.mem.sliceAsBytes(&n));
        const data = try arena.alloc([3]f32, n[0] * n[1] * n[2]);
        for (data, 0..) |*o, i| o.* = .{ 20 * r.float(f32) - 10, 0.8 + 0.5 * r.float(f32), if (i % n[1] == 0) 1 else 0.8 + 0.3 * r.float(f32) };
        try m.floats(one[1], @ptrCast(data));
    }
    try m.add(.look_encoding, 4, 1, &std.mem.toBytes(@as(u32, 1)));
    try m.floats(.curve, &.{ 0, 0, 0.05, 0.03, 0.2, 0.3, 0.5, 0.72, 1, 1 });
    try m.matrix(.to_xyz_1, .{ 6500, 2000, 1143, 3000, 6800, 200, 1000, 0, 7249 });
    try m.matrix(.to_xyz_2, .{ 5400, 2600, 1643, 3100, 6400, 500, 1400, 0, 6849 });
    return m.done();
}

test "hue, saturation and value there and back" {
    for ([_][3]f32{ .{ 1, 0, 0 }, .{ 0.2, 0.9, 0.3 }, .{ 0.1, 0.2, 0.8 }, .{ 0.9, 0.1, 0.6 }, .{ 0.4, 0.4, 0.4 }, .{ 0, 0, 0 }, .{ 0.5, 0.5, 0.1 } }) |rgb| {
        for (rgb, fromHsv(toHsv(rgb))) |a, b| try testing.expectApproxEqAbs(a, b, 1e-6);
    }
    for ([_][3]f32{ .{ 0, 1, 0 }, .{ 0, 0, 1 } }, [_]f32{ 2, 4 }) |rgb, hue| try testing.expectEqual(hue, toHsv(rgb)[0]);
}

test "a profile is read, and greys stay grey" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var p = try read(testing.allocator, try sample(arena_state.allocator()));
    defer p.deinit();
    try testing.expectEqualStrings("Maker One", (try modelIn(try sample(arena_state.allocator()))).?);
    try testing.expectEqual([2]f64{ 2850, 6500 }, p.camera.kelvins);
    try testing.expectApproxEqAbs(0.54, p.camera.to_xyz.?[1][0][0], 1e-9);
    try testing.expect(!p.hues.?[0].encoded and p.look.?.encoded and p.look.?.values == 5);
    // The curve goes through its points.
    for ([_][2]f32{ .{ 0, 0 }, .{ 0.05, 0.03 }, .{ 0.2, 0.3 }, .{ 0.5, 0.72 }, .{ 1, 1 } }) |point| try testing.expectApproxEqAbs(point[1], Profile.at(p.curve.?, point[0]), 1e-4);
    for ([_]f32{ 0, 0.01, 0.2, 0.7, 1, 1.8 }) |v| {
        for (p.apply(0.4, false, @splat(v))) |x| try testing.expectApproxEqAbs(v, x, 1e-4);
        const toned = p.apply(0.4, true, @splat(v));
        try testing.expectApproxEqAbs(toned[0], toned[1], 1e-4);
        try testing.expectApproxEqAbs(toned[0], toned[2], 1e-4);
    }
    // No step where tables and curve end.
    for (p.apply(1, true, .{ 0.99999, 0.5, 0.2 }), p.apply(1, true, .{ 1.00001, 0.5, 0.2 })) |a, b| try testing.expectApproxEqAbs(a, b, 1e-3);
}

test "a map turns hues, and is blended for the light" {
    const turn = [_]f32{ 0, 1, 1, 60, 1, 1 };
    const stay = [_]f32{ 0, 1, 1, 0, 1, 0.5 };
    const a: Map = .{ .hues = 1, .saturations = 2, .values = 1, .encoded = false, .data = &turn };
    const b: Map = .{ .hues = 1, .saturations = 2, .values = 1, .encoded = false, .data = &stay };
    for ([_][3]f32{ .{ 0.8, 0.8, 0 }, .{ 0.6, 0.3, 0 }, .{ 0.4, 0, 0 } }, [_]f32{ 0, 0.5, 1 }) |want, cool| {
        for (want, mapped(&a, &b, cool, .{ 0.8, 0, 0 })) |x, y| try testing.expectApproxEqAbs(x, y, 1e-5);
    }
}

test "what isn't a whole profile is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const good = try sample(arena_state.allocator());
    try testing.expectError(error.Damaged, read(testing.allocator, "II*\x00 and more"));
    // Cut off anywhere, or with anything wrong in it, it must not crash.
    var n: usize = 0;
    while (n < good.len) : (n += 7) {
        var p = read(testing.allocator, good[0..n]) catch continue;
        p.deinit();
    }
    var random: std.Random.DefaultPrng = .init(6);
    const bad = try arena_state.allocator().dupe(u8, good);
    for (0..3000) |_| {
        @memcpy(bad, good);
        // Mostly where the directory is.
        for (0..3) |_| bad[bad.len - 1 - random.random().uintLessThan(usize, if (random.random().boolean()) 200 else bad.len)] = random.random().int(u8);
        var p = read(testing.allocator, bad) catch continue;
        for (p.apply(0.5, true, .{ 0.3, 0.6, 0.1 })) |_| {}
        p.deinit();
    }
}
