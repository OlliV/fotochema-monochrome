//! Writes light as a DNG, as it was before the colors of the camera meant anything, with what
//! is needed to make colors of it. Everything can then be done with it as with a RAW.
//!
//! Three colors are compressed as JPEG XL without loss, as DNG 1.7 allows and Lightroom does.
//! One isn't compressed, as few programs read that.
const std = @import("std");
const c = @import("c");
const files = @import("../../core/files.zig");
const parallel = @import("../../core/parallel.zig");
const tags = @import("../export/tags.zig");
const Metadata = @import("../../resources/metadata/metadata.zig").Metadata;
const Progress = @import("../../core/progress.zig").Progress;
const Allocator = std.mem.Allocator;

pub const Picture = struct {
    /// `channels` for each pixel, without gaps.
    data: []const u16,
    w: u32,
    h: u32,
    channels: usize,
    black: u16,
    white: u16,
    /// What took it, for its colors and names.
    camera: *const c.FcRawInfo,
    /// Names of the files it was made of.
    sources: []const []const u8,
    /// Made of pictures beside each other, so that its middle isn't that of the lens.
    panorama: bool = true,
};

/// Across and down.
const tile = 1024;

/// Writes a new file in `folder`, and returns its path. Never replaces one.
pub fn write(arena: Allocator, io: std.Io, folder: []const u8, name: []const u8, p: *const Picture, progress: *Progress, to: u32) ![:0]const u8 {
    const path = try files.freeName(io, arena, folder, name, ".dng");
    var f = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = false });
    defer f.deinit(io);
    // Where the first directory is gets known at the end.
    try f.file.writePositionalAll(io, "II\x2a\x00\x00\x00\x00\x00", 0);
    var at: u64 = 8;
    const compressed = p.channels == 3;
    var starts: std.ArrayList(u32) = .empty;
    var sizes: std.ArrayList(u32) = .empty;
    if (compressed) {
        const across = (p.w - 1) / tile + 1;
        const down = (p.h - 1) / tile + 1;
        try progress.stage(to, across * down);
        const made = try arena.alloc(?[]u8, across);
        for (0..down) |row| {
            @memset(made, null);
            defer for (made) |m| if (m) |bytes| std.c.free(bytes.ptr);
            parallel.balanced(across, Tiles{ .p = p, .row = row, .out = made, .progress = progress }, Tiles.run);
            if (progress.stopped.load(.monotonic)) return error.Stopped;
            for (made) |m| {
                const bytes = m orelse return error.OutOfMemory;
                try starts.append(arena, std.math.cast(u32, at) orelse return error.FileTooBig);
                try sizes.append(arena, @intCast(bytes.len));
                try f.file.writePositionalAll(io, bytes, at);
                at += bytes.len;
            }
        }
    } else {
        try progress.stage(to, 1);
        const bytes = std.mem.sliceAsBytes(p.data);
        try starts.append(arena, @intCast(at));
        try sizes.append(arena, std.math.cast(u32, bytes.len) orelse return error.FileTooBig);
        try f.file.writePositionalAll(io, bytes, at);
        at += bytes.len;
    }

    var w: tags.Writer = .{ .arena = arena, .endian = .little, .base = std.math.cast(usize, at).? };
    const first = try w.directory((try entries(arena, &w, p, starts.items, sizes.items)).items.items);
    try f.file.writePositionalAll(io, w.out.items, at);
    var head: [4]u8 = undefined;
    std.mem.writeInt(u32, &head, first, .little);
    try f.file.writePositionalAll(io, &head, 4);
    try f.link(io);
    return path;
}

const Tiles = struct {
    p: *const Picture,
    row: usize,
    out: []?[]u8,
    progress: *Progress,

    fn run(j: Tiles, from: usize, to: usize) void {
        const p = j.p;
        const pixels = std.heap.page_allocator.alloc(u16, tile * tile * 3) catch return;
        defer std.heap.page_allocator.free(pixels);
        for (from..to) |column| {
            if (!j.progress.next()) return;
            for (0..tile) |y| {
                const line = p.data[@min(p.h - 1, j.row * tile + y) * p.w * 3 ..][0 .. p.w * 3];
                const out = pixels[y * tile * 3 ..][0 .. tile * 3];
                const x0 = column * tile;
                const n: usize = @min(tile, p.w - x0);
                @memcpy(out[0 .. n * 3], line[x0 * 3 ..][0 .. n * 3]);
                // All are as large. What is beyond the edge isn't shown.
                for (n..tile) |x| @memcpy(out[x * 3 ..][0..3], line[(p.w - 1) * 3 ..][0..3]);
            }
            var len: usize = 0;
            const made = c.fc_jxl_encode(pixels.ptr, tile, tile, 3, false, 0, 100, true, null, 0, null, 0, null, 0, &len) orelse return;
            j.out[column] = made[0..len];
        }
    }
};

fn entries(arena: Allocator, w: *tags.Writer, p: *const Picture, starts: []const u32, sizes: []const u32) !tags.List {
    const info = p.camera;
    var m: Metadata = .{};
    m.takeFrom(info);
    var root = try tags.rootEntries(arena, w, &m, .{ .w = p.w, .h = p.h });
    const three = p.channels == 3;
    const n = p.channels;
    try root.ints(254, u32, .long, 1, &.{0});
    try root.ints(256, u32, .long, 1, &.{p.w});
    try root.ints(257, u32, .long, 1, &.{p.h});
    try root.ints(258, u16, .short, n, (&[3]u16{ 16, 16, 16 })[0..n]);
    try root.ints(259, u16, .short, 1, &.{if (three) 52546 else 1}); // JPEG XL, or nothing
    try root.ints(262, u16, .short, 1, &.{34892}); // light without color filters
    try root.ints(274, u16, .short, 1, &.{([4]u16{ 1, 6, 3, 8 })[@intCast(info.orientation & 3)]});
    try root.ints(277, u16, .short, 1, &.{@intCast(n)});
    try root.ints(284, u16, .short, 1, &.{1});
    try root.text(305, "Fotochema Monochrome");
    if (three) {
        try root.ints(322, u32, .long, 1, &.{tile});
        try root.ints(323, u32, .long, 1, &.{tile});
        try root.ints(324, u32, .long, starts.len, starts);
        try root.ints(325, u32, .long, sizes.len, sizes);
    } else {
        try root.ints(273, u32, .long, 1, starts);
        try root.ints(278, u32, .long, 1, &.{p.h});
        try root.ints(279, u32, .long, 1, sizes);
    }
    const packet = try xmp(arena, &m, p.sources, p.panorama);
    try root.add(700, .byte, packet.len, packet);
    try root.add(50706, .byte, 4, if (three) "\x01\x07\x00\x00" else "\x01\x04\x00\x00");
    try root.add(50707, .byte, 4, if (three) "\x01\x07\x00\x00" else "\x01\x04\x00\x00");
    // By what profiles for it are found, which LibRaw knows better than the camera.
    const unique = std.mem.sliceTo(&info.known_as[1], 0);
    try root.text(50708, if (unique.len > 0) unique else std.mem.sliceTo(&info.camera, 0));
    try root.ints(50714, u16, .short, n, (&[3]u16{ p.black, p.black, p.black })[0..n]);
    try root.ints(50717, u16, .short, n, (&[3]u16{ p.white, p.white, p.white })[0..n]);
    if (!three) return root;
    var neutral: [6]u32 = undefined;
    for (0..3) |i| {
        neutral[i * 2] = @intFromFloat(@round(1_000_000 / @max(0.01, info.as_shot[i])));
        neutral[i * 2 + 1] = 1_000_000;
    }
    try root.ints(50728, u32, .rational, 3, &neutral);
    if (std.mem.allEqual(f32, &info.from_xyz[0], 0)) return root;
    const both = info.light[0] != info.light[1];
    for (0..if (both) 2 else 1) |i| {
        try matrix(&root, if (i == 0) 50721 else 50722, &info.from_xyz[i]);
        if (!std.mem.allEqual(f32, &info.to_xyz[i], 0)) try matrix(&root, if (i == 0) 50964 else 50965, &info.to_xyz[i]);
        try root.ints(if (i == 0) 50778 else 50779, u16, .short, 1, &.{illuminant(info.light[i])});
    }
    return root;
}

fn matrix(root: *tags.List, tag: u16, m: *const [9]f32) !void {
    var out: [18]i32 = undefined;
    for (m, 0..) |v, i| {
        out[i * 2] = @intFromFloat(@round(v * 1_000_000));
        out[i * 2 + 1] = 1_000_000;
    }
    try root.ints(tag, i32, .signed_rational, 9, &out);
}

/// The EXIF number for a light, as read back by `kelvin_of` in the shim of LibRaw.
fn illuminant(kelvin: f32) u16 {
    const known = [_]struct { u16, f32 }{ .{ 17, 2850 }, .{ 24, 3200 }, .{ 23, 5000 }, .{ 20, 5500 }, .{ 21, 6500 }, .{ 22, 7500 } };
    var best = known[0];
    for (known) |k| if (@abs(k[1] - kelvin) < @abs(best[1] - kelvin)) {
        best = k;
    };
    return best[0];
}

/// With what Adobe's programs write into panoramas. The distortion of the lens isn't to be
/// corrected in them, as its middle isn't theirs.
fn xmp(arena: Allocator, m: *const Metadata, sources: []const []const u8, panorama: bool) ![]const u8 {
    const packet = try tags.xmp(arena, m);
    const end = std.mem.find(u8, packet, "</rdf:Description>").?;
    var a: std.Io.Writer.Allocating = .init(arena);
    const w = &a.writer;
    try w.writeAll(packet[0..end]);
    if (panorama) try w.writeAll("<aux:IsMergedPanorama>True</aux:IsMergedPanorama>\n");
    try w.writeAll("<dc:source>");
    for (sources, 0..) |s, i| {
        if (i > 0) try w.writeAll(", ");
        for (s) |ch| switch (ch) {
            '<' => try w.writeAll("&lt;"),
            '>' => try w.writeAll("&gt;"),
            '&' => try w.writeAll("&amp;"),
            else => try w.writeByte(ch),
        };
    }
    try w.writeAll("</dc:source>\n");
    try w.writeAll(packet[end..]);
    return a.written();
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "what is written is read again as it was" {
    const gpa = testing.allocator;
    const io = testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var camera = std.mem.zeroes(c.FcRawInfo);
    _ = try std.fmt.bufPrintSentinel(&camera.make, "Hasselblad", .{}, 0);
    _ = try std.fmt.bufPrintSentinel(&camera.model, "X1D II 50C", .{}, 0);
    _ = try std.fmt.bufPrintSentinel(&camera.camera, "Hasselblad X1D II 50C", .{}, 0);
    _ = try std.fmt.bufPrintSentinel(&camera.date, "2026-01-27 12:30:00", .{}, 0);
    camera.as_shot = .{ 1.7, 1, 1.4 };
    camera.light = .{ 2850, 6500 };
    camera.from_xyz = .{ .{ 0.5, -0.1, 0, -0.4, 1.1, 0.3, -0.1, 0.2, 0.7 }, .{ 0.4, -0.1, 0.1, -0.5, 1.2, 0.3, -0.1, 0.2, 0.6 } };
    camera.orientation = 1;
    camera.iso = 100;
    const w = 1100;
    const h = 90;
    for ([_]usize{ 1, 3 }) |channels| {
        const data = try arena.alloc(u16, w * h * channels);
        for (data, 0..) |*v, i| v.* = @intCast((i * 7919) % 65000);
        var progress: Progress = .{};
        const p: Picture = .{ .data = data, .w = w, .h = h, .channels = channels, .black = 512, .white = 65535, .camera = &camera, .sources = &.{ "a.3FR", "b & c.3FR" }, .panorama = channels == 1 };
        const path = try write(arena, io, folder, "whole", &p, &progress, 1000);
        // Another never takes its place.
        if (channels == 3) try testing.expectEqualStrings("whole-2.dng", std.fs.path.basename(path));
        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        var err: [256]u8 = @splat(0);
        try testing.expectEqual(0, c.fc_raw_open(path.ptr, &raw, &info, &err, err.len, null));
        defer c.fc_raw_close(raw);
        try testing.expectEqual(w, info.width);
        try testing.expectEqual(h, info.height);
        try testing.expect(info.mono and info.corrected == p.panorama and !info.scanner and !info.finished);
        try testing.expectEqual(1, info.orientation);
        try testing.expectEqual(100, info.iso);
        try testing.expectEqualStrings("2026-01-27 12:30:00", std.mem.sliceTo(&info.date, 0));
        try testing.expectEqualStrings("X1D II 50C", std.mem.sliceTo(&info.model, 0));
        if (channels == 1) {
            try testing.expect(info.colors == null and info.black[0] == 512 and info.white == 65535);
            for (0..h) |y| for (0..w) |x| try testing.expectEqual(data[y * w + x], info.data[y * info.stride + x]);
        } else {
            for (info.as_shot, camera.as_shot) |a, b| try testing.expectApproxEqAbs(b, a, 1e-3);
            for (0..2) |k| for (info.from_xyz[k], camera.from_xyz[k]) |a, b| try testing.expectApproxEqAbs(b, a, 1e-5);
            try testing.expectEqual(camera.light, info.light);
            for (data, 0..) |v, i| {
                const black = info.colors_black[i % 3];
                const want = (@as(f32, @floatFromInt(v)) - 512) / (65535 - 512);
                try testing.expectApproxEqAbs(want, (@as(f32, @floatFromInt(info.colors[i])) - black) / (info.white - black), 2e-5);
            }
        }
    }
}
