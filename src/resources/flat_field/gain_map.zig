//! The light that is kept in a DNG itself. Lightroom's *Flat-Field Correction* measures a
//! picture of the light, and writes into the DNGs it corrects what every part of them is to
//! be multiplied by, for each color. It is a `GainMap` in the tag `OpcodeList3`, as in Adobe's
//! DNG specification: a grid of about a hundred points each way. Programs that don't know it
//! show the picture uneven.
const std = @import("std");
const Field = @import("flat.zig").Field;
const Surface = @import("flat.zig").Surface;

const id_of_gain_map = 9;
/// Points of a `Surface` each way.
const fewest = 3;
const most = 512;

/// One grid of gains.
const Map = struct {
    /// The first color it is for, and how many there are.
    plane: u32,
    planes: u32,
    down: Axis,
    across: Axis,
    /// Gains at each point. The last is for all colors after it as well.
    channels: u32,
    /// Floats, big-endian.
    gains: []const u8,

    /// Where the points are, from 0 to 1 over the whole picture.
    const Axis = struct {
        n: u32,
        step: f64,
        from: f64,

        fn isSound(a: Axis) bool {
            return a.n > 0 and std.math.isFinite(a.from) and (a.n == 1 or std.math.isFinite(a.step) and a.step > 0);
        }

        /// The point before a place, and how far it is to the next. Past the ends it stays as it is there.
        fn at(a: Axis, p: f64) struct { usize, f32 } {
            if (a.n == 1) return .{ 0, 0 };
            const q = std.math.clamp((p - a.from) / a.step, 0, @as(f64, @floatFromInt(a.n - 1)));
            const i: usize = @min(a.n - 2, @as(usize, @intFromFloat(q)));
            return .{ i, @floatCast(q - @as(f64, @floatFromInt(i))) };
        }
    };

    fn gain(m: *const Map, x: usize, y: usize, channel: usize) f32 {
        const i = ((@min(y, m.down.n - 1) * m.across.n + @min(x, m.across.n - 1)) * m.channels + channel) * 4;
        return @bitCast(std.mem.readInt(u32, m.gains[i..][0..4], .big));
    }

    fn at(m: *const Map, color: usize, x: f64, y: f64) f32 {
        if (color < m.plane or color - m.plane >= m.planes) return 1;
        const channel = @min(color - m.plane, m.channels - 1);
        const i, const tx = m.across.at(x);
        const j, const ty = m.down.at(y);
        return std.math.lerp(
            std.math.lerp(m.gain(i, j, channel), m.gain(i + 1, j, channel), tx),
            std.math.lerp(m.gain(i, j + 1, channel), m.gain(i + 1, j + 1, channel), tx),
            ty,
        );
    }
};

const Reader = struct {
    bytes: []const u8,

    fn take(r: *Reader, n: usize) ![]const u8 {
        if (r.bytes.len < n) return error.Damaged;
        defer r.bytes = r.bytes[n..];
        return r.bytes[0..n];
    }
    // Whatever the order in the rest of the file is.
    fn int(r: *Reader) !u32 {
        return std.mem.readInt(u32, (try r.take(4))[0..4], .big);
    }
    fn float(r: *Reader) !f64 {
        return @bitCast(std.mem.readInt(u64, (try r.take(8))[0..8], .big));
    }
};

fn readMap(bytes: []const u8, w: u32, h: u32) !Map {
    var r: Reader = .{ .bytes = bytes };
    const top = try r.int();
    const left = try r.int();
    const bottom = try r.int();
    const right = try r.int();
    const plane = try r.int();
    const planes = try r.int();
    const row_pitch = try r.int();
    const column_pitch = try r.int();
    const points_down = try r.int();
    const points_across = try r.int();
    const step_down = try r.float();
    const step_across = try r.float();
    const from_down = try r.float();
    const from_across = try r.float();
    const channels = try r.int();
    // For a part of the picture, or for some photosites, it is something else than the light. The
    // edges may be counted a little differently.
    if (top > h / 100 or left > w / 100 or bottom < h - h / 100 or right < w - w / 100) return error.Unsupported;
    if (row_pitch != 1 or column_pitch != 1) return error.Unsupported;
    const m: Map = .{
        .plane = plane,
        .planes = planes,
        .down = .{ .n = points_down, .step = step_down, .from = from_down },
        .across = .{ .n = points_across, .step = step_across, .from = from_across },
        .channels = channels,
        .gains = r.bytes,
    };
    if (planes == 0 or channels == 0 or !m.down.isSound() or !m.across.isSound()) return error.Damaged;
    const points = std.math.mul(usize, points_down, points_across) catch return error.Damaged;
    const size = std.math.mul(usize, points, std.math.mul(usize, channels, 4) catch return error.Damaged) catch return error.Damaged;
    if (r.bytes.len < size) return error.Damaged;
    var i: usize = 0;
    while (i < size) : (i += 4) {
        const v: f32 = @bitCast(std.mem.readInt(u32, r.bytes[i..][0..4], .big));
        if (!std.math.isFinite(v) or v <= 0) return error.Damaged;
    }
    return m;
}

/// The light from the bytes of `OpcodeList3`, for a picture of `w` by `h`. `single` if it has
/// only one channel. Null if the list says nothing about the light.
///
/// The gains stay as they are in the file, where the brightest part has about 1. So what is
/// white stays white, and the picture gets as bright as in Lightroom.
pub fn read(gpa: std.mem.Allocator, bytes: []const u8, w: u32, h: u32, single: bool) !?Field {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var maps: std.ArrayList(Map) = .empty;
    var r: Reader = .{ .bytes = bytes };
    for (0..try r.int()) |_| {
        const id = try r.int();
        _ = try r.take(8); // the version of DNG it takes, and whether it can be left out
        const data = try r.take(try r.int());
        if (id == id_of_gain_map) try maps.append(a, try readMap(data, w, h));
    }
    if (maps.items.len == 0) {
        arena.deinit();
        return null;
    }
    var across: usize = fewest;
    var down: usize = fewest;
    for (maps.items) |m| {
        across = @max(across, @min(m.across.n, most));
        down = @max(down, @min(m.down.n, most));
    }
    var shade: [3]Surface = undefined;
    for (&shade) |*s| s.* = .{ .w = across, .h = down, .v = try a.alloc(f32, across * down) };
    for (0..down) |y| for (0..across) |x| {
        const px = @as(f64, @floatFromInt(x)) / @as(f64, @floatFromInt(across - 1));
        const py = @as(f64, @floatFromInt(y)) / @as(f64, @floatFromInt(down - 1));
        var stops: [3]f32 = @splat(0);
        for (&stops, 0..) |*s, color| for (maps.items) |*m| {
            s.* -= @log2(m.at(if (single) 0 else color, px, py));
        };
        const i = y * across + x;
        shade[0].v[i] = stops[1];
        shade[1].v[i] = stops[0] - stops[1];
        shade[2].v[i] = stops[2] - stops[1];
    };
    return .{ .arena = arena, .w = w, .h = h, .shade = shade };
}

// ---------------------------------------------------------------- tests

/// Lists as Lightroom writes them.
pub const Sample = struct {
    w: u32 = 800,
    h: u32 = 600,
    down: u32 = 24,
    across: u32 = 32,
    channels: u32 = 3,
    pitch: u32 = 1,
    left: u32 = 0,

    pub fn gainAt(channel: usize, x: f64, y: f64) f64 {
        return switch (channel) {
            0 => 1 + 0.8 * x,
            1 => 1 + 0.5 * x + 0.3 * y,
            else => 1.2 + 0.6 * y,
        };
    }

    /// After another operation, which has nothing to do with the light.
    pub fn bytes(s: Sample, gpa: std.mem.Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        const put = struct {
            fn put(l: *std.ArrayList(u8), al: std.mem.Allocator, v: anytype) !void {
                const I = if (@TypeOf(v) == f64) u64 else u32;
                var b: [@sizeOf(I)]u8 = undefined;
                std.mem.writeInt(I, &b, @bitCast(v), .big);
                try l.appendSlice(al, &b);
            }
        }.put;
        for ([_]u32{ 2, 1, 0x01_03_00_00, 1, 4, 0xffff_ffff }) |v| try put(&out, gpa, v);
        for ([_]u32{ id_of_gain_map, 0x01_03_00_00, 0, 76 + s.down * s.across * s.channels * 4 }) |v| try put(&out, gpa, v);
        for ([_]u32{ 0, s.left, s.h, s.w, 0, 3, s.pitch, s.pitch, s.down, s.across }) |v| try put(&out, gpa, v);
        const step_down = 1 / @as(f64, @floatFromInt(s.down));
        const step_across = 1 / @as(f64, @floatFromInt(s.across));
        for ([_]f64{ step_down, step_across, 0, 0 }) |v| try put(&out, gpa, v);
        try put(&out, gpa, s.channels);
        for (0..s.down) |y| for (0..s.across) |x| for (0..s.channels) |k| {
            const v = gainAt(k, @as(f64, @floatFromInt(x)) * step_across, @as(f64, @floatFromInt(y)) * step_down);
            try put(&out, gpa, @as(f32, @floatCast(v)));
        };
        return out.toOwnedSlice(gpa);
    }
};

test "the light in a DNG is what its gains make up for, also once it is saved" {
    const gpa = std.testing.allocator;
    const bytes = try (Sample{}).bytes(gpa);
    defer gpa.free(bytes);
    var first = (try read(gpa, bytes, 800, 600, false)).?;
    defer first.deinit();
    const text = try first.encode(gpa);
    defer gpa.free(text);
    var f = try Field.decode(gpa, text);
    defer f.deinit();
    for ([_][2]f32{ .{ 0, 0 }, .{ 0.13, 0.4 }, .{ 0.5, 0.5 }, .{ 0.77, 0.21 }, .{ 0.9, 0.9 } }) |p| for (0..3) |color| {
        try std.testing.expectApproxEqAbs(Sample.gainAt(color, p[0], p[1]), @exp2(-f.shadeAt(color, p[0], p[1])), 0.004);
    };
    // Past the last point it goes on as it is there.
    const last = 31.0 / 32.0;
    try std.testing.expectApproxEqAbs(Sample.gainAt(0, last, 0), @exp2(-f.shadeAt(0, 1, 0)), 0.002);
}

test "one gain may be for all colors, or for the only one there is" {
    const gpa = std.testing.allocator;
    for ([_]Sample{ .{ .channels = 1 }, .{} }, [_]bool{ false, true }) |sample, single| {
        const bytes = try sample.bytes(gpa);
        defer gpa.free(bytes);
        var f = (try read(gpa, bytes, 800, 600, single)).?;
        defer f.deinit();
        for (0..3) |color| try std.testing.expectApproxEqAbs(Sample.gainAt(0, 0.5, 0.5), @exp2(-f.shadeAt(color, 0.5, 0.5)), 0.002);
    }
}

test "lists without the light, for part of a picture, or damaged are not used" {
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(null, try read(gpa, &.{ 0, 0, 0, 0 }, 800, 600, false));
    try std.testing.expectError(error.Damaged, read(gpa, "", 800, 600, false));
    for ([_]Sample{ .{ .pitch = 2 }, .{ .left = 400 } }) |sample| {
        const bytes = try sample.bytes(gpa);
        defer gpa.free(bytes);
        try std.testing.expectError(error.Unsupported, read(gpa, bytes, 800, 600, false));
    }
    const bytes = try (Sample{}).bytes(gpa);
    defer gpa.free(bytes);
    for ([_]usize{ 3, 20, 30, 60, 110, bytes.len - 1 }) |n| try std.testing.expectError(error.Damaged, read(gpa, bytes[0..n], 800, 600, false));
    @memset(bytes[bytes.len - 4 ..], 0xff); // not a number
    try std.testing.expectError(error.Damaged, read(gpa, bytes, 800, 600, false));
    // More points than there can be.
    @memset(bytes[40 + 32 ..][0..8], 0xff);
    try std.testing.expectError(error.Damaged, read(gpa, bytes, 800, 600, false));
}
