//! Tests that the files of film scanners keep their colors when they are read.
const std = @import("std");
const c = @import("c");
const Document = @import("../../document/document.zig").Document;
const Medium = @import("../../document/edits/edit.zig").Medium;
const sidecar = @import("../../document/sidecar.zig");
const Sample = @import("../flat_field/gain_map.zig").Sample;

const w = 64;
const h = 48;
const software = "VueScan 9";
const black = [3]u16{ 64, 80, 96 };

/// What the scanner saw: each color differs, and no two pixels are the same.
fn light(x: usize, y: usize, channel: usize) u16 {
    return @intCast(1000 + 200 * x + 300 * y + 5000 * channel);
}

/// A DNG with red, green and blue at every pixel, and infrared if there are four
/// channels, 16 bits each. `opcodes` is what is to be done after demosaicing, if anything.
pub fn file(gpa: std.mem.Allocator, from: []const u8, channels: u32, opcodes: []const u8) ![]u8 {
    const entries = 17;
    const extra = 8 + 2 + (entries + 1) * 12 + 4;
    const bits = extra;
    const name = bits + 8;
    const blacks = name + 32;
    const matrix = blacks + 8;
    const neutral = matrix + 12 * 8;
    const start = neutral + 4 * 8;
    const size = w * h * 2 * channels;
    const out = try gpa.alloc(u8, start + size + opcodes.len);
    @memset(out, 0);
    @memcpy(out[0..4], "II\x2a\x00");
    std.mem.writeInt(u32, out[4..8], 8, .little);
    std.mem.writeInt(u16, out[8..10], entries, .little);
    // Tag, type (1 bytes, 2 text, 3 short, 4 long, 5 and 10 fractions), count, value.
    const tags = [entries][4]u32{
        .{ 254, 4, 1, 0 },
        .{ 256, 4, 1, w },
        .{ 257, 4, 1, h },
        .{ 258, 3, channels, bits },
        .{ 259, 3, 1, 1 }, // not compressed
        .{ 262, 3, 1, 34892 }, // linear, without color filters
        .{ 273, 4, 1, start },
        .{ 277, 3, 1, channels },
        .{ 278, 4, 1, h },
        .{ 279, 4, 1, size },
        .{ 284, 3, 1, 1 },
        .{ 305, 2, @intCast(from.len + 1), name },
        .{ 50706, 1, 4, 0x00_00_04_01 }, // DNG 1.4
        .{ 50714, 3, channels, blacks },
        .{ 50717, 3, 1, 65535 },
        .{ 50721, 10, 3 * channels, matrix },
        .{ 50728, 5, channels, neutral },
    };
    for (tags, 0..) |t, i| {
        const at = out[10 + i * 12 ..][0..12];
        std.mem.writeInt(u16, at[0..2], @intCast(t[0]), .little);
        std.mem.writeInt(u16, at[2..4], @intCast(t[1]), .little);
        std.mem.writeInt(u32, at[4..8], t[2], .little);
        std.mem.writeInt(u32, at[8..12], t[3], .little);
    }
    if (opcodes.len > 0) {
        std.mem.writeInt(u16, out[8..10], entries + 1, .little);
        const at = out[10 + entries * 12 ..][0..12];
        std.mem.writeInt(u16, at[0..2], 51022, .little);
        std.mem.writeInt(u16, at[2..4], 7, .little);
        std.mem.writeInt(u32, at[4..8], @intCast(opcodes.len), .little);
        std.mem.writeInt(u32, at[8..12], start + size, .little);
        @memcpy(out[start + size ..], opcodes);
    }
    for (0..channels) |i| {
        std.mem.writeInt(u16, out[bits + i * 2 ..][0..2], 16, .little);
        std.mem.writeInt(u16, out[blacks + i * 2 ..][0..2], if (i < 3) black[i] else 0, .little);
        // Red half as strong as the others.
        std.mem.writeInt(u32, out[neutral + i * 8 ..][0..4], if (i == 0) 1 else 2, .little);
        std.mem.writeInt(u32, out[neutral + i * 8 + 4 ..][0..4], 2, .little);
    }
    @memcpy(out[name..][0..from.len], from);
    // From XYZ to Adobe RGB. Infrared is taken for another green, as by Adobe's converter.
    for ([12]i32{ 20414, -5649, -3447, -9693, 18760, 416, 134, -1184, 10154, 0, 8501, 0 }, 0..) |v, i| {
        if (i >= 3 * channels) break;
        std.mem.writeInt(i32, out[matrix + i * 8 ..][0..4], v, .little);
        std.mem.writeInt(i32, out[matrix + i * 8 + 4 ..][0..4], 10000, .little);
    }
    for (0..h) |y| for (0..w) |x| for (0..channels) |channel| {
        std.mem.writeInt(u16, out[start + ((y * w + x) * channels + channel) * 2 ..][0..2], if (channel < 3) light(x, y, channel) else 50000, .little);
    };
    return out;
}

test "a scanner's file has its three colors, and their average" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var without: [9]f32 = undefined;
    for ([_][]const u8{ software, "Converter", software }, [_]u32{ 3, 3, 4 }) |from, channels| {
        const data = try file(gpa, from, channels, "");
        defer gpa.free(data);
        try tmp.dir.writeFile(io, .{ .sub_path = "scan.dng", .data = data });
        const path = try tmp.dir.realPathFileAlloc(io, "scan.dng", gpa);
        defer gpa.free(path);
        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        var err: [256]u8 = @splat(0);
        try std.testing.expectEqual(0, c.fc_raw_open(path.ptr, &raw, &info, &err, err.len, null));
        defer c.fc_raw_close(raw);
        try std.testing.expect(info.mono and info.rgb and info.width == w and info.height == h);
        for (0..h) |y| for (0..w) |x| try std.testing.expectEqual(light(x, y, 1), info.data[y * info.stride + x]);
        // Only known to be a scan by who wrote it.
        const scanner = from.ptr == software.ptr;
        try std.testing.expectEqual(scanner, info.scanner);
        // Thumbnails are told the same without decoding it.
        var finished = true;
        var quick: [2]bool = undefined;
        var polarity: c_int = undefined;
        try std.testing.expect(c.fc_raw_scanned(path.ptr, &quick[0], &polarity, &quick[1], &finished) and !finished);
        try std.testing.expectEqual([2]bool{ scanner, true }, quick);
        // Only a camera saw a scene, which its matrix is made for.
        try std.testing.expectEqual(!scanner, info.from_xyz[0][0] != 0);
        for (0..h) |y| for (0..w) |x| for (0..3) |channel| {
            try std.testing.expectEqual(light(x, y, channel), info.colors[(y * w + x) * 3 + channel]);
        };
        for (info.colors_black, black) |is, want| try std.testing.expectEqual(@as(f32, @floatFromInt(want)), is);
        try std.testing.expectEqual(65535, info.white);
        try std.testing.expectApproxEqAbs(2, info.as_shot[0], 1e-3);
        // White balanced greys stay grey in sRGB, and its red is stronger than that of sRGB.
        for (0..3) |row| try std.testing.expectApproxEqAbs(1, info.to_srgb[row * 3] + info.to_srgb[row * 3 + 1] + info.to_srgb[row * 3 + 2], 0.01);
        try std.testing.expect(info.to_srgb[0] > 1.2);
        // Infrared makes no difference.
        if (channels == 3) without = info.to_srgb else for (without, info.to_srgb) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-3);
    }
}

test "a file opens as what it was made to be, but old edits stay monochrome film" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const old = std.fmt.comptimePrint(
        \\{{"version":1,"edit":{{"geometry":{{"src_w":{d},"src_h":{d},"crop":{{"x0":-5,"y0":-5,"x1":5,"y1":5}}}}}}}}
    , .{ w, h });
    const Case = struct { from: []const u8, saved: ?[]const u8 = null, medium: Medium };
    for ([_]Case{
        .{ .from = software, .medium = .color_film },
        // Demosaiced by something else.
        .{ .from = "Converter", .medium = .color_digital },
        .{ .from = software, .saved = old, .medium = .film },
        .{ .from = "Converter", .saved = old, .medium = .film },
        // Only rated, so there is no edit that could look different.
        .{ .from = software, .saved = "{\"version\":1,\"rating\":3}", .medium = .color_film },
    }) |case| {
        const data = try file(gpa, case.from, 3, "");
        defer gpa.free(data);
        try tmp.dir.writeFile(io, .{ .sub_path = "a.dng", .data = data });
        if (case.saved) |text| try tmp.dir.writeFile(io, .{ .sub_path = "a.dng" ++ sidecar.extension, .data = text });
        const path = try tmp.dir.realPathFileAlloc(io, "a.dng", gpa);
        defer gpa.free(path);
        var err: [256]u8 = undefined;
        const d = try Document.open(gpa, io, path, null, &err);
        defer d.close();
        try std.testing.expect(!d.foreign_sidecar);
        try std.testing.expectEqual(case.medium, d.edit.medium);
        // Opening alone is nothing to save.
        try std.testing.expect(!d.needsSaving());
        if (case.medium != .color_film) continue;
        // Made monochrome, it is as untouched as if it had started so, and back again.
        const was = d.edit;
        d.setMedium(&d.edit, .film);
        try std.testing.expectEqual(d.origin().*, d.edit);
        d.setMedium(&d.edit, .color_film);
        try std.testing.expectEqual(was, d.edit);
    }
}

test "a DNG that has its own light opens evened out, but saved edits stay as they were" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const list = try (Sample{ .w = w, .h = h }).bytes(gpa);
    defer gpa.free(list);
    const data = try file(gpa, "Converter", 3, list);
    defer gpa.free(data);
    try tmp.dir.writeFile(io, .{ .sub_path = "a.dng", .data = data });
    const path = try tmp.dir.realPathFileAlloc(io, "a.dng", gpa);
    defer gpa.free(path);
    var err: [256]u8 = undefined;
    {
        const d = try Document.open(gpa, io, path, null, &err);
        defer d.close();
        try std.testing.expect(d.edit.flat.enabled and d.edit.flat.from_file and !d.edit.flat.light.hasSpots());
        try std.testing.expect(!d.needsSaving());
        const even = d.evened(d.edit.flat.use());
        for ([_][2]usize{ .{ 8, 8 }, .{ 32, 24 }, .{ 50, 30 } }) |p| for (0..3) |channel| {
            const i = (p[1] * w + p[0]) * 3 + channel;
            const dark: f32 = @floatFromInt(black[channel]);
            const gain = Sample.gainAt(channel, (@as(f64, @floatFromInt(p[0])) + 0.5) / w, (@as(f64, @floatFromInt(p[1])) + 0.5) / h);
            const want = dark + (@as(f64, @floatFromInt(light(p[0], p[1], channel))) - dark) * gain;
            try std.testing.expectApproxEqRel(want, @as(f64, @floatFromInt(even.info.colors[i])), 0.01);
        };
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "a.dng" ++ sidecar.extension, .data = std.fmt.comptimePrint(
        \\{{"version":1,"edit":{{"medium":"color_digital","geometry":{{"src_w":{d},"src_h":{d},"crop":{{"x0":-5,"y0":-5,"x1":5,"y1":5}}}}}}}}
    , .{ w, h }) });
    const d = try Document.open(gpa, io, path, null, &err);
    defer d.close();
    try std.testing.expect(!d.foreign_sidecar and !d.edit.isEven());
    // It is still there to be chosen.
    try std.testing.expect(d.origin().flat.from_file);
}
