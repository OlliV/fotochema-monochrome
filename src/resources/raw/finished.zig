//! Tests that ordinary TIFFs are read as the light their colors stand for.
const std = @import("std");
const c = @import("c");
const icc = @import("../../core/color_science/icc.zig");
const fwg = @import("../../core/color_science/fwg.zig");
const Space = @import("../../core/color_science/spaces.zig").Space;
const color_spaces = @import("../../core/color_science/spaces.zig");

const w = 16;
const h = 8;

fn tone(x: usize, y: usize, channel: usize) u16 {
    return @intCast(((x * 5 + y * 3 + channel * 7) % 23) * 65535 / 22);
}

fn light(v: u16) f64 {
    const t = @as(f64, @floatFromInt(v)) / 65535;
    return if (t <= 0.04045) t / 12.92 else std.math.pow(f64, (t + 0.055) / 1.055, 2.4);
}

test "an ordinary TIFF is light by its color profile, in color and in grey" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const Case = struct { channels: usize, profile: []const u8, space: Space };
    for ([_]Case{
        .{ .channels = 3, .profile = &icc.srgb, .space = color_spaces.srgb },
        .{ .channels = 3, .profile = &icc.display_p3, .space = color_spaces.display_p3 },
        .{ .channels = 1, .profile = &icc.grey_srgb, .space = color_spaces.srgb },
    }) |case| {
        var samples: [w * h * 3]u16 = undefined;
        for (0..h) |y| for (0..w) |x| for (0..case.channels) |k| {
            samples[(y * w + x) * case.channels + k] = tone(x, y, k);
        };
        var len: usize = 0;
        const bytes = c.fc_encode_image(&samples, w, h, @intCast(case.channels), c.FC_FORMAT_TIFF, 0, case.profile.ptr, case.profile.len, &len, null);
        defer std.c.free(bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "a.tif", .data = bytes[0..len] });
        const path = try tmp.dir.realPathFileAlloc(io, "a.tif", gpa);
        defer gpa.free(path);

        var scanner = true;
        var finished = false;
        var colored = false;
        var polarity: c_int = undefined;
        try std.testing.expect(c.fc_raw_scanned(path.ptr, &scanner, &polarity, &colored, &finished));
        try std.testing.expect(finished and !scanner and colored == (case.channels == 3));
        try std.testing.expect(!c.fc_raw_in_tiff(path.ptr));

        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        var err: [256]u8 = @splat(0);
        try std.testing.expectEqual(0, c.fc_raw_open(path.ptr, &raw, &info, &err, err.len, null));
        defer c.fc_raw_close(raw);
        try std.testing.expect(info.finished and info.mono and !info.scanner and !info.incomplete and info.width == w and info.height == h);
        try std.testing.expectEqual(case.channels == 3, info.colors != null);
        if (info.colors == null) {
            for (0..h) |y| for (0..w) |x| try std.testing.expectApproxEqAbs(light(tone(x, y, 0)), @as(f64, @floatFromInt(info.data[y * w + x])) / 65535, 2e-4);
            continue;
        }
        // To FWG, by the matrix the app uses, and straight from the colors of the file.
        const got_matrix = @import("../../pipeline/color/color.zig").toWide(info.to_srgb);
        const want_matrix = fwg.into(case.space);
        for (0..h) |y| for (0..w) |x| {
            for (got_matrix, want_matrix) |got_row, want_row| {
                var got: f64 = 0;
                var want: f64 = 0;
                for (0..3) |k| {
                    got += got_row[k] * @as(f64, @floatFromInt(info.colors[(y * w + x) * 3 + k])) / 65535;
                    want += want_row[k] * light(tone(x, y, k));
                }
                try std.testing.expectApproxEqAbs(want, got, 1e-3);
            }
        };
    }
}

test "a TIFF that was cut short opens all the same, and says so" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const tags = [_][4]u32{ .{ 256, 4, 1, w }, .{ 257, 4, 1, h }, .{ 258, 3, 1, 16 }, .{ 259, 3, 1, 1 }, .{ 262, 3, 1, 1 }, .{ 273, 4, 2, 126 }, .{ 277, 3, 1, 1 }, .{ 278, 4, 1, h / 2 }, .{ 279, 4, 2, 134 } };
    const start = 142; // after the directory, and the places and sizes of two strips
    var file: [start + w * h * 2]u8 = @splat(0x80);
    @memset(file[0..start], 0);
    @memcpy(file[0..4], "II\x2a\x00");
    std.mem.writeInt(u32, file[4..8], 8, .little);
    std.mem.writeInt(u16, file[8..10], tags.len, .little);
    for (tags, 0..) |t, i| {
        const at = file[10 + i * 12 ..][0..12];
        std.mem.writeInt(u16, at[0..2], @intCast(t[0]), .little);
        std.mem.writeInt(u16, at[2..4], @intCast(t[1]), .little);
        std.mem.writeInt(u32, at[4..8], t[2], .little);
        std.mem.writeInt(u32, at[8..12], t[3], .little);
    }
    for ([_]u32{ start, start + w * h, w * h, w * h }, 0..) |v, i| std.mem.writeInt(u32, file[126 + i * 4 ..][0..4], v, .little);
    for ([_]usize{ file.len, file.len - w * 2 }) |len| {
        try tmp.dir.writeFile(io, .{ .sub_path = "a.tif", .data = file[0..len] });
        const path = try tmp.dir.realPathFileAlloc(io, "a.tif", gpa);
        defer gpa.free(path);
        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        var err: [256]u8 = @splat(0);
        try std.testing.expectEqual(0, c.fc_raw_open(path.ptr, &raw, &info, &err, err.len, null));
        defer c.fc_raw_close(raw);
        try std.testing.expectEqual(len < file.len, info.incomplete);
    }
}

test "a picture larger than the app has room for is made smaller, without rims at hard edges" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const long = 20000;
    const short = 50;
    const most = c.FC_MOST_SIDE;
    const step = @as(f64, long) / most;
    // Along the long side it gets lighter, and then it is black with a stripe of white.
    const edge = 15000;
    const stripe = 16000;
    const at = struct {
        fn at(i: usize, channel: usize) u16 {
            if (i >= edge) return if (i >= stripe and i < stripe + 500) 65535 else 2000;
            return @intCast(20000 + i * 2 + channel * 3000);
        }
    }.at;
    for ([_]usize{ 3, 1 }) |channels| for ([_]bool{ false, true }) |upright| {
        const w_: u32 = if (upright) short else long;
        const h_: u32 = if (upright) long else short;
        const samples = try gpa.alloc(u16, long * short * channels);
        defer gpa.free(samples);
        for (samples, 0..) |*v, i| v.* = at(if (upright) i / channels / short else i / channels % long, i % channels);
        const profile: []const u8 = if (channels == 3) &icc.srgb else &icc.grey_srgb;
        var len: usize = 0;
        const bytes = c.fc_encode_image(samples.ptr, w_, h_, @intCast(channels), c.FC_FORMAT_TIFF, 0, profile.ptr, profile.len, &len, null);
        defer std.c.free(bytes);
        try tmp.dir.writeFile(io, .{ .sub_path = "a.tif", .data = bytes[0..len] });
        const path = try tmp.dir.realPathFileAlloc(io, "a.tif", gpa);
        defer gpa.free(path);
        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        var err: [256]u8 = @splat(0);
        try std.testing.expectEqual(0, c.fc_raw_open(path.ptr, &raw, &info, &err, err.len, null));
        defer c.fc_raw_close(raw);
        try std.testing.expectEqual([4]u32{ w_, h_, if (upright) 41 else most, if (upright) most else 41 }, [4]u32{ info.file_width, info.file_height, info.width, info.height });
        try std.testing.expect(info.stride == info.width and (info.colors != null) == (channels == 3));

        const darkest: f64 = light(2000);
        for (0..most) |i| {
            const place = if (upright) i * info.width + 20 else 20 * info.width + i;
            const from = (@as(f64, @floatFromInt(i)) + 0.5) * step - 0.5;
            const grey = @as(f64, @floatFromInt(info.data[place])) / 65535;
            // Neither darker than black nor lighter than white next to where they meet.
            if (from > edge + 2) try std.testing.expect(grey > darkest - 3e-4);
            if (from > stripe + 2 and from < stripe + 498) try std.testing.expect(grey > 0.999);
            if (from > edge - 3) continue;
            const near: usize = @intFromFloat(@round(from));
            if (channels == 1) try std.testing.expectApproxEqAbs(light(at(near, 0)), grey, 1e-3) else {
                // Mixed the same way as the three colors are.
                const v = info.colors[place * 3 ..][0..3];
                const mixed = (@as(f64, @floatFromInt(v[0])) * 3 + @as(f64, @floatFromInt(v[1])) * 5 + @as(f64, @floatFromInt(v[2])) * 2) / 10 / 65535;
                try std.testing.expectApproxEqAbs(mixed, grey, 1e-4);
            }
        }
    };
}
