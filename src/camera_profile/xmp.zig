//! Reads the table of colors out of a profile of Lightroom and Camera Raw (`.xmp`).
const std = @import("std");
const color_table = @import("table.zig");
const Error = @import("table.zig").Error;
const Table = @import("table.zig").Table;
const camera_profile = @import("camera_profile.zig");
const testing = std.testing;

/// A profile of Lightroom and Camera Raw. Only its table of colors is used: the
/// app has no counterpart for sliders that a profile may move as well.
pub fn readXmp(gpa: std.mem.Allocator, bytes: []const u8) Error!Table {
    const id = property(bytes, "crs:RGBTable") orelse return error.NoTable;
    var name: [128]u8 = undefined;
    const text = property(bytes, std.fmt.bufPrint(&name, "crs:Table_{s}", .{id}) catch return error.Damaged) orelse return error.NoTable;
    const packed_ = try fromBase85(gpa, text);
    defer gpa.free(packed_);
    if (packed_.len < 8) return error.Damaged;
    const size = std.mem.readInt(u32, packed_[0..4], .little);
    if (size > 16 + 6 * color_table.most_steps * color_table.most_steps * color_table.most_steps + 64) return error.Unsupported;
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
    if (version != 1 or dimensions != 3 or n < 2 or n > color_table.most_steps) return error.Unsupported;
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
pub fn property(xml: []const u8, name: []const u8) ?[]const u8 {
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
pub fn nameIn(buf: []u8, xml: []const u8) ?[]const u8 {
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

// ---------------------------------------------------------------- tests

fn expectNear(want: [3]f32, got: [3]f32, by: f32) !void {
    for (want, got) |a, b| try testing.expectApproxEqAbs(a, b, by);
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
    try testing.expectEqual(camera_profile.small_adobe, t.in);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("Warm & soft", nameIn(&buf, xml.items).?);
    try testing.expectError(error.NoTable, readXmp(testing.allocator, "<x crs:Exposure=\"1\">"));
}
