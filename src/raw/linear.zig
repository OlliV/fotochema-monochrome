//! Tests that DNGs are read which have red, green and blue at every pixel, compressed as
//! JPEG XL, as Lightroom writes panoramas.
const std = @import("std");
const c = @import("c");
const sensor = @import("../sensor/source.zig");

const w = 150;
const h = 100;
const tile_w = 80;
const tile_h = 64;
const across = 2;
const tiles = 4;
const black = [3]u16{ 1772, 2700, 2105 };
/// From what is saved to light, as in Lightroom's files.
const curve = [4]f64{ 0, 0.0625, 0, 0.9375 };

fn saved(x: usize, y: usize, channel: usize) u16 {
    return @intCast(1000 + 300 * x + 90 * y + 3000 * channel);
}

/// The light that stands for, before it is rounded.
fn light(x: usize, y: usize, channel: usize) f64 {
    const b: f64 = @floatFromInt(black[channel]);
    const v = (@as(f64, @floatFromInt(saved(x, y, channel))) - b) / (65535 - b);
    return v * (curve[1] + v * v * curve[3]);
}

const Written = struct { data: []u8, starts: [tiles]usize };

fn file(gpa: std.mem.Allocator, lossless: bool, xmp: []const u8) !Written {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const entries = 20;
    const extra = 8 + 2 + entries * 12 + 4;
    const bits = extra;
    const blacks = bits + 8;
    const matrix = blacks + 8;
    const neutral = matrix + 9 * 8;
    const starts = neutral + 3 * 8;
    const sizes = starts + tiles * 4;
    const whites = sizes + tiles * 4;
    const codes = whites + 8;
    const codes_len = 4 + 3 * (16 + 36 + 4 * 8);
    const text = codes + codes_len;
    try out.appendNTimes(gpa, 0, text + xmp.len);
    var written: Written = .{ .data = &.{}, .starts = undefined };
    for (0..tiles) |t| {
        var pixels: [tile_w * tile_h * 3]u16 = undefined;
        for (&pixels, 0..) |*v, i| {
            // Those at the right and the bottom are as large, with the last ones again.
            const x = @min(w - 1, t % across * tile_w + i / 3 % tile_w);
            const y = @min(h - 1, t / across * tile_h + i / 3 / tile_w);
            v.* = saved(x, y, i % 3);
        }
        var len: usize = 0;
        const made = c.fc_jxl_encode(&pixels, tile_w, tile_h, 3, false, 0, 99, lossless, null, 0, null, 0, null, 0, &len) orelse return error.OutOfMemory;
        defer std.c.free(made);
        written.starts[t] = out.items.len;
        std.mem.writeInt(u32, out.items[starts + t * 4 ..][0..4], @intCast(out.items.len), .little);
        std.mem.writeInt(u32, out.items[sizes + t * 4 ..][0..4], @intCast(len), .little);
        try out.appendSlice(gpa, made[0..len]);
    }
    const o = out.items;
    @memcpy(o[0..4], "II\x2a\x00");
    std.mem.writeInt(u32, o[4..8], 8, .little);
    std.mem.writeInt(u16, o[8..10], entries, .little);
    const tags = [entries][4]u32{
        .{ 254, 4, 1, 0 },
        .{ 256, 4, 1, w },
        .{ 257, 4, 1, h },
        .{ 258, 3, 3, bits },
        .{ 259, 3, 1, 52546 }, // JPEG XL
        .{ 262, 3, 1, 34892 }, // linear, without color filters
        .{ 277, 3, 1, 3 },
        .{ 284, 3, 1, 1 },
        .{ 322, 4, 1, tile_w },
        .{ 323, 4, 1, tile_h },
        .{ 324, 4, tiles, starts },
        .{ 325, 4, tiles, sizes },
        .{ 700, 1, @intCast(xmp.len), text },
        .{ 50706, 1, 4, 0x00_00_07_01 }, // DNG 1.7
        .{ 50714, 3, 3, blacks },
        .{ 50717, 3, 3, whites },
        .{ 50721, 10, 9, matrix },
        .{ 50728, 5, 3, neutral },
        .{ 50778, 3, 1, 21 },
        .{ 51009, 7, codes_len, codes },
    };
    for (tags, 0..) |t, i| {
        const at = o[10 + i * 12 ..][0..12];
        std.mem.writeInt(u16, at[0..2], @intCast(t[0]), .little);
        std.mem.writeInt(u16, at[2..4], @intCast(t[1]), .little);
        std.mem.writeInt(u32, at[4..8], t[2], .little);
        std.mem.writeInt(u32, at[8..12], t[3], .little);
    }
    for (0..3) |i| {
        std.mem.writeInt(u16, o[bits + i * 2 ..][0..2], 16, .little);
        std.mem.writeInt(u16, o[blacks + i * 2 ..][0..2], black[i], .little);
        std.mem.writeInt(u16, o[whites + i * 2 ..][0..2], 65535, .little);
        std.mem.writeInt(u32, o[neutral + i * 8 ..][0..4], if (i == 0) 1 else 2, .little);
        std.mem.writeInt(u32, o[neutral + i * 8 + 4 ..][0..4], 2, .little);
    }
    for ([9]i32{ 5002, -878, 111, -4856, 11929, 3338, -1183, 2041, 7022 }, 0..) |v, i| {
        std.mem.writeInt(i32, o[matrix + i * 8 ..][0..4], v, .little);
        std.mem.writeInt(i32, o[matrix + i * 8 + 4 ..][0..4], 10000, .little);
    }
    // Always big-endian.
    std.mem.writeInt(u32, o[codes..][0..4], 3, .big);
    for (0..3) |channel| {
        const at = codes + 4 + channel * (16 + 36 + 32);
        const words = [13]u32{ 8, 0x01_03_00_00, 0, 36 + 32, 0, 0, h, w, @intCast(channel), 1, 1, 1, 3 };
        for (words, 0..) |v, i| std.mem.writeInt(u32, o[at + i * 4 ..][0..4], v, .big);
        for (curve, 0..) |k, i| std.mem.writeInt(u64, o[at + 52 + i * 8 ..][0..8], @bitCast(k), .big);
    }
    @memcpy(o[text..][0..xmp.len], xmp);
    written.data = try out.toOwnedSlice(gpa);
    return written;
}

const Opened = struct {
    raw: ?*c.FcRaw = null,
    info: c.FcRawInfo = undefined,
    failed: bool,

    fn of(tmp: *std.testing.TmpDir, data: []const u8) !Opened {
        const io = std.testing.io;
        const gpa = std.testing.allocator;
        try tmp.dir.writeFile(io, .{ .sub_path = "pano.dng", .data = data });
        const path = try tmp.dir.realPathFileAlloc(io, "pano.dng", gpa);
        defer gpa.free(path);
        var out: Opened = .{ .failed = false };
        var err: [256]u8 = @splat(0);
        var done: u32 = 0;
        out.failed = c.fc_raw_open(path.ptr, &out.raw, &out.info, &err, err.len, &done) != 0;
        if (out.failed) try std.testing.expect(err[0] != 0) else try std.testing.expectEqual(1000, done);
        return out;
    }
};

test "a DNG compressed as JPEG XL has its light back, and its colors" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    for ([_]bool{ true, false }) |lossless| {
        const made = try file(gpa, lossless, if (lossless) "<a aux:IsMergedPanorama=\"True\"/>" else "<a aux:IsMergedPanorama=\"False\"/>");
        defer gpa.free(made.data);
        const o: Opened = try .of(&tmp, made.data);
        try std.testing.expect(!o.failed);
        defer c.fc_raw_close(o.raw);
        const info = &o.info;
        try std.testing.expect(info.width == w and info.height == h and info.mono and info.rgb and !info.scanner and !info.incomplete);
        try std.testing.expectEqual(lossless, info.corrected);
        try std.testing.expectApproxEqAbs(2, info.as_shot[0], 1e-3);
        try std.testing.expectApproxEqAbs(0.5002, info.from_xyz[0][0], 1e-4);
        const range = info.white - info.colors_black[0];
        for (0..h) |y| for (0..w) |x| {
            var sum: f64 = 0;
            for (0..3) |channel| {
                const got = (@as(f64, @floatFromInt(info.colors[(y * w + x) * 3 + channel])) - info.colors_black[channel]) / range;
                const want = light(x, y, channel);
                sum += got / 3;
                // Rounded once, or compressed with a loss that can't be seen.
                try std.testing.expectApproxEqAbs(want, got, @as(f64, if (lossless) 0.6 / 65535.0 else 0.02));
            }
            const both = (@as(f64, @floatFromInt(info.data[y * info.stride + x])) - info.black[0]) / range;
            try std.testing.expectApproxEqAbs(sum, both, 1.1 / 65535.0);
        };
        // Below black as well, which the first pixel is.
        try std.testing.expect(light(0, 0, 0) < 0 and @as(f32, @floatFromInt(info.colors[0])) < info.colors_black[0]);
        const source: sensor.Source = .init(o.info, null);
        try std.testing.expect(source.hasColors() and source.sensor() == .color);
    }
}

test "a neutral place is found in a file without color filters" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const made = try file(gpa, true, "-");
    defer gpa.free(made.data);
    const o: Opened = try .of(&tmp, made.data);
    try std.testing.expect(!o.failed);
    defer c.fc_raw_close(o.raw);
    const source: sensor.Source = .init(o.info, null);
    const wb = source.pickWhiteBalance(75, 50).?;
    try std.testing.expectApproxEqRel(light(75, 50, 1) / light(75, 50, 0), wb[0], 0.05);
    try std.testing.expectApproxEqRel(light(75, 50, 1) / light(75, 50, 2), wb[1], 0.05);
}

test "one that was cut short is black where it ends, and a damaged one doesn't open" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const made = try file(gpa, true, "-");
    defer gpa.free(made.data);
    {
        const o: Opened = try .of(&tmp, made.data[0 .. made.starts[3] + 40]);
        try std.testing.expect(!o.failed);
        defer c.fc_raw_close(o.raw);
        try std.testing.expect(o.info.incomplete);
        for (o.info.colors[(h * w - 1) * 3 ..][0..3], o.info.colors_black) |v, b| try std.testing.expectEqual(b, @as(f32, @floatFromInt(v)));
        try std.testing.expect(@as(f32, @floatFromInt(o.info.colors[(50 * w + 50) * 3])) > o.info.colors_black[0]);
    }
    try std.testing.expect((try Opened.of(&tmp, made.data[0 .. made.starts[0] + 40])).failed);
    @memset(made.data[made.starts[1]..][0..200], 0x55);
    try std.testing.expect((try Opened.of(&tmp, made.data)).failed);
}
