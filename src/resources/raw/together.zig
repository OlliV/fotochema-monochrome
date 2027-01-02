//! Tests that several RAW files can be decoded at the same time.
const std = @import("std");
const c = @import("c");

/// A small DNG of 12 bits with made-up photosites, whose decoder reads them bit
/// by bit as those of most compressed files do.
const Made = struct {
    const w = 512;
    const h = 384;
    const entries = 13;
    const start = 8 + 2 + entries * 12 + 4;

    seed: u64,

    fn values(m: Made, out: *[w * h]u16) void {
        var random: std.Random.DefaultPrng = .init(m.seed);
        for (out) |*v| v.* = random.random().int(u12);
    }

    fn file(m: Made, gpa: std.mem.Allocator) ![]u8 {
        const all = try gpa.create([w * h]u16);
        defer gpa.destroy(all);
        m.values(all);
        const out = try gpa.alloc(u8, start + w * h / 2 * 3);
        errdefer gpa.free(out);
        @memset(out[0..start], 0);
        @memcpy(out[0..4], "II\x2a\x00");
        std.mem.writeInt(u32, out[4..8], 8, .little);
        std.mem.writeInt(u16, out[8..10], entries, .little);
        // Tag, type (1 bytes, 3 short, 4 long), count, value.
        const tags = [entries][4]u32{
            .{ 254, 4, 1, 0 }, // the picture itself, not a preview
            .{ 256, 4, 1, w },
            .{ 257, 4, 1, h },
            .{ 258, 3, 1, 12 },
            .{ 259, 3, 1, 1 }, // not compressed
            .{ 262, 3, 1, 32803 }, // color filters
            .{ 273, 4, 1, start },
            .{ 277, 3, 1, 1 },
            .{ 278, 4, 1, h },
            .{ 279, 4, 1, w * h / 2 * 3 },
            .{ 33421, 3, 2, 0x0002_0002 },
            .{ 33422, 1, 4, 0x02_01_01_00 }, // red, green, green, blue
            .{ 50706, 1, 4, 0x00_00_04_01 }, // DNG 1.4
        };
        for (tags, 0..) |t, i| {
            const at = out[10 + i * 12 ..][0..12];
            std.mem.writeInt(u16, at[0..2], @intCast(t[0]), .little);
            std.mem.writeInt(u16, at[2..4], @intCast(t[1]), .little);
            std.mem.writeInt(u32, at[4..8], t[2], .little);
            std.mem.writeInt(u32, at[8..12], t[3], .little);
        }
        for (0..w * h / 2) |i| {
            const pair = @as(u24, all[i * 2]) << 12 | all[i * 2 + 1];
            std.mem.writeInt(u24, out[start + i * 3 ..][0..3], pair, .big);
        }
        return out;
    }
};

const Reader = struct {
    path: [:0]const u8,
    expected: *const [Made.w * Made.h]u16,
    /// Decodes that failed or came out different.
    wrong: usize = 0,

    fn run(r: *Reader, times: usize) void {
        for (0..times) |_| r.wrong += @intFromBool(!r.same());
    }

    fn same(r: *const Reader) bool {
        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        var err: [256]u8 = @splat(0);
        if (c.fc_raw_open(r.path.ptr, &raw, &info, &err, err.len, null) != 0) return false;
        defer c.fc_raw_close(raw);
        if (info.width != Made.w or info.height != Made.h) return false;
        for (0..Made.h) |y| {
            if (!std.mem.eql(u16, info.data[y * info.stride ..][0..Made.w], r.expected[y * Made.w ..][0..Made.w])) return false;
        }
        return true;
    }
};

test "files decoded at the same time come out as they do alone" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var readers: [4]Reader = undefined;
    for (&readers, 0..) |*r, i| {
        const made: Made = .{ .seed = i };
        const name = try std.fmt.allocPrint(a, "{d}.dng", .{i});
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = try made.file(a) });
        const expected = try a.create([Made.w * Made.h]u16);
        made.values(expected);
        r.* = .{ .path = try std.fmt.allocPrintSentinel(a, ".zig-cache/tmp/{s}/{s}", .{ tmp.sub_path, name }, 0), .expected = expected };
        r.run(1);
        try std.testing.expectEqual(0, r.wrong);
    }

    var threads: [readers.len]?std.Thread = @splat(null);
    for (&threads, &readers) |*t, *r| t.* = std.Thread.spawn(.{}, Reader.run, .{ r, 20 }) catch null;
    var started: usize = 0;
    for (threads) |t| if (t) |thread| {
        thread.join();
        started += 1;
    };
    try std.testing.expectEqual(readers.len, started);
    for (readers) |r| try std.testing.expectEqual(0, r.wrong);
}

test "a RAW with color filters that is too large says so" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const made: Made = .{ .seed = 1 };
    const data = try made.file(gpa);
    defer gpa.free(data);
    std.mem.writeInt(u32, data[10 + 12 + 8 ..][0..4], c.FC_MOST_SIDE + 2, .little); // its width
    try tmp.dir.writeFile(io, .{ .sub_path = "a.dng", .data = data });
    const path = try tmp.dir.realPathFileAlloc(io, "a.dng", gpa);
    defer gpa.free(path);
    var raw: ?*c.FcRaw = null;
    var info: c.FcRawInfo = undefined;
    var err: [256]u8 = @splat(0);
    try std.testing.expect(c.fc_raw_open(path.ptr, &raw, &info, &err, err.len, null) != 0);
    try std.testing.expect(std.mem.indexOf(u8, &err, "demosaiced") != null);
}
