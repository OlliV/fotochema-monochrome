//! HDR in files. A JPEG file holds the picture as always, and after it a
//! second one that says how many stops brighter or darker each pixel is
//! in HDR: a gain map. Programs that don't know it show the picture.
//!
//! It is described twice: as ISO 21496-1, which macOS and newer browsers read,
//! and as XMP, which is how Android and Adobe began (Ultra HDR 1.1).
//!
//! In color it has three channels, as each gets brighter by itself.
//!
//! JPEG XL has a box for a gain map as well, described the first way, but macOS
//! 27 doesn't look there. So those files can also be the picture in HDR itself,
//! without the normal one.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const Image = @import("finish.zig").Image;
const Allocator = std.mem.Allocator;

/// Added to the light of both before dividing, so that black has a gain too.
pub const offset = 1.0 / 64.0;

pub const Map = struct {
    /// From 0 for `least` to 65535 for `most`. With three channels, they are
    /// beside each other, and `image.w` is still the width of the picture.
    image: Image,
    channels: u32 = 1,
    /// Stops.
    least: f32,
    most: f32,
    /// How far above white the picture goes, if that isn't `most`: a channel that
    /// was dark can gain more than that.
    stops: ?f32 = null,

    pub fn deinit(m: Map, gpa: Allocator) void {
        gpa.free(m.image.data);
    }

    /// Between two pictures of the same size, the light of `bright` being
    /// divided by 2 to the power of `limit`. Null if they are the same.
    /// Resizing overshoots next to what is far brighter, so nothing gets
    /// brighter than `limit` or darker than `dim`, both in stops.
    pub fn of(gpa: Allocator, image: Image, bright: Image, limit: f32, dim: f32) !?Map {
        const stops = try std.heap.page_allocator.alloc(f32, image.data.len);
        defer std.heap.page_allocator.free(stops);
        const table = try gpa.create([65536]f32);
        defer gpa.destroy(table);
        for (table, 0..) |*v, i| v.* = srgb.toLight(@as(f32, @floatFromInt(i)) / 65535);
        const Job = struct {
            a: []const u16,
            b: []const u16,
            table: *const [65536]f32,
            limit: f32,
            dim: f32,
            w: usize,
            stops: []f32,
            fn run(j: @This(), y0: usize, y1: usize) void {
                const from = y0 * j.w;
                const to = y1 * j.w;
                const times = @exp2(j.limit);
                for (j.stops[from..to], j.a[from..to], j.b[from..to]) |*o, a, b| {
                    o.* = std.math.clamp(@log2((j.table[b] * times + offset) / (j.table[a] + offset)), -j.dim, j.limit);
                }
            }
        };
        parallel.balanced(image.h, Job{ .a = image.data, .b = bright.data, .table = table, .limit = limit, .dim = dim, .w = image.w, .stops = stops }, Job.run);
        var least: f32 = 0;
        var most: f32 = 0;
        for (stops) |v| {
            least = @min(least, v);
            most = @max(most, v);
        }
        if (most - least < 0.02) return null;
        const data = try gpa.alloc(u16, stops.len);
        for (data, stops) |*o, v| o.* = @intFromFloat(std.math.clamp((v - least) / (most - least), 0, 1) * 65535 + 0.5);
        return .{ .image = .{ .w = image.w, .h = image.h, .data = data }, .least = least, .most = most };
    }

    /// The picture in HDR, as RGB with the PQ curve. `samples` are grey or RGB.
    pub fn apply(m: Map, gpa: Allocator, samples: []const u16) ![]u16 {
        const n = m.image.data.len / m.channels;
        const table = try gpa.create([65536]f32);
        defer gpa.destroy(table);
        for (table, 0..) |*v, i| v.* = srgb.toLight(@as(f32, @floatFromInt(i)) / 65535);
        const Job = struct {
            m: Map,
            in: []const u16,
            channels: usize,
            table: *const [65536]f32,
            out: []u16,
            fn run(j: @This(), y0: usize, y1: usize) void {
                const w: usize = j.m.image.w;
                const each = j.m.channels;
                var times: [3]f32 = undefined;
                for (y0 * w..y1 * w) |i| {
                    for (times[0..each], j.m.image.data[i * each ..][0..each]) |*t, g| t.* = @exp2(j.m.least + @as(f32, @floatFromInt(g)) / 65535 * (j.m.most - j.m.least));
                    if (each == 1) times = @splat(times[0]);
                    const to = j.out[i * 3 ..][0..3];
                    for (to[0..j.channels], j.in[i * j.channels ..][0..j.channels], times[0..j.channels]) |*o, v, by| {
                        o.* = @intFromFloat(pq(@max((j.table[v] + offset) * by - offset, 0) * white) * 65535 + 0.5);
                    }
                    if (j.channels == 1) to.* = @splat(to[0]);
                }
            }
        };
        const out = try gpa.alloc(u16, n * 3);
        parallel.balanced(m.image.h, Job{ .m = m, .in = samples, .channels = samples.len / n, .table = table, .out = out }, Job.run);
        return out;
    }

    /// The brightest there may be in it, in nits.
    pub fn peak(m: Map) f32 {
        return white * @exp2(m.stops orelse m.most);
    }

    /// How far above white a screen has to go to show all of it, in stops.
    fn capacity(m: Map) f32 {
        return m.stops orelse @max(m.most, 1);
    }
};

/// How many stops each channel of a picture in color gets brighter, an image for
/// each, before they are made smaller.
pub const Colors = struct {
    planes: [3]Image,
    /// How far above white the picture goes.
    stops: f32,

    /// The numbers for a stop, and for none.
    const unit = 2000;
    const none = 32768;

    /// From the light of the normal picture to that in HDR.
    pub fn encode(from: f32, to: f32) u16 {
        return @intFromFloat(@round(std.math.clamp(@log2((to + offset) / (from + offset)) * unit + none, 0, 65535)));
    }

    pub fn deinit(g: Colors, gpa: Allocator) void {
        for (g.planes) |p| gpa.free(p.data);
    }

    /// For the normal picture as it goes into the file. Resizing and sharpening
    /// overshoot, so no channel may get brighter than `stops`. Null if nothing changes.
    pub fn map(g: Colors, gpa: Allocator, normal: [3]Image) !?Map {
        const Job = struct {
            g: Colors,
            normal: [3]Image,
            fn run(j: @This(), y0: usize, y1: usize) void {
                const most = @exp2(j.g.stops);
                for (j.g.planes, j.normal) |p, n| for (p.data[y0 * p.w .. y1 * p.w], n.data[y0 * p.w .. y1 * p.w]) |*o, v| {
                    // What gets no brighter never goes too far.
                    if (o.* > none) o.* = @min(o.*, encode(srgb.toLight(@as(f32, @floatFromInt(v)) / 65535), most));
                };
            }
        };
        parallel.balanced(g.planes[0].h, Job{ .g = g, .normal = normal }, Job.run);
        var low: u16 = none;
        var high: u16 = none;
        for (g.planes) |p| {
            const a, const b = std.mem.minMax(u16, p.data);
            low = @min(low, a);
            high = @max(high, b);
        }
        const range = @as(f32, @floatFromInt(high - low));
        if (range < 0.02 * unit) return null;
        const data = try gpa.alloc(u16, 3 * g.planes[0].data.len);
        for (g.planes, 0..) |p, k| for (p.data, 0..) |v, i| {
            data[3 * i + k] = @intFromFloat(@as(f32, @floatFromInt(v - low)) / range * 65535 + 0.5);
        };
        return .{
            .image = .{ .w = g.planes[0].w, .h = g.planes[0].h, .data = data },
            .channels = 3,
            .least = (@as(f32, @floatFromInt(low)) - none) / unit,
            .most = (@as(f32, @floatFromInt(high)) - none) / unit,
            .stops = g.stops,
        };
    }
};

/// What white is in HDR files, in nits, by ITU-R BT.2408.
const white = 203;

/// The curve of SMPTE ST 2084, from nits to 0..1.
fn pq(nits: f32) f32 {
    const y = std.math.pow(f32, std.math.clamp(nits / 10000, 0, 1), 0.1593017578125);
    return std.math.pow(f32, (0.8359375 + 18.8515625 * y) / (1 + 18.6875 * y), 78.84375);
}

const iso_mark = "urn:iso:std:iso:ts:21496:-1\x00";
const xmp_mark = "http://ns.adobe.com/xap/1.0/\x00";

/// Put a finished JPEG and that of its map into one file.
pub fn join(arena: Allocator, picture: []const u8, encoded: []const u8, m: Map) ![]u8 {
    const map = try describe(arena, encoded, m);
    if (picture.len < 4 or !std.mem.eql(u8, picture[0..2], "\xff\xd8")) return error.BadJpeg;
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(arena, picture.len + map.len + 4096);
    try out.appendSlice(arena, picture[0..2]);
    const about = try std.fmt.allocPrint(arena,
        \\<rdf:Description rdf:about=""
        \\ xmlns:Container="http://ns.google.com/photos/1.0/container/"
        \\ xmlns:Item="http://ns.google.com/photos/1.0/container/item/"
        \\ xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/"
        \\ hdrgm:Version="1.0">
        \\<Container:Directory><rdf:Seq>
        \\<rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg"/></rdf:li>
        \\<rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="GainMap" Item:Mime="image/jpeg" Item:Length="{d}"/></rdf:li>
        \\</rdf:Seq></Container:Directory>
        \\</rdf:Description>
    , .{map.len});
    var described = false;
    var at: usize = 2;
    while (segment(picture, at)) |s| : (at += s.len) {
        // All of this has to come before the tables and the size of the
        // picture, as programs stop looking there.
        if (s[1] < 0xe0 or s[1] > 0xef) break;
        // The metadata is there already; a file has a single packet of it.
        if (s[1] == 0xe1 and std.mem.startsWith(u8, s[4..], xmp_mark)) if (std.mem.find(u8, s, "</rdf:RDF>")) |end| {
            try marked(arena, &out, 0xe1, &.{ s[4..end], about, s[end..] });
            described = true;
            continue;
        };
        try out.appendSlice(arena, s);
    }
    if (!described) try marked(arena, &out, 0xe1, &.{ xmp_mark, packet_start, about, packet_end });
    // Only says that a map follows, in version 0 of the standard.
    try marked(arena, &out, 0xe2, &.{ iso_mark, "\x00\x00\x00\x00" });
    const index_len = 4 + 4 + 82;
    const rest = picture[at..];
    const whole = out.items.len + index_len + rest.len;
    // Places are counted from after "MPF".
    const base = out.items.len + 8;
    var index: [82]u8 = undefined;
    var w: std.Io.Writer = .fixed(&index);
    try w.writeAll("MM\x00\x2a\x00\x00\x00\x08" ++ "\x00\x03" ++
        "\xb0\x00\x00\x07\x00\x00\x00\x040100" ++ // version
        "\xb0\x01\x00\x04\x00\x00\x00\x01\x00\x00\x00\x02" ++ // two pictures
        "\xb0\x02\x00\x07\x00\x00\x00\x20\x00\x00\x00\x32" ++ // listed at 50
        "\x00\x00\x00\x00");
    for ([_]u32{ 0x030000, try size(whole), 0, 0, 0, try size(map.len), try size(whole - base), 0 }) |v| try w.writeInt(u32, v, .big);
    try marked(arena, &out, 0xe2, &.{ "MPF\x00", w.buffered() });
    try out.appendSlice(arena, rest);
    std.debug.assert(out.items.len == whole);
    try out.appendSlice(arena, map);
    return out.items;
}

fn size(v: usize) !u32 {
    return std.math.cast(u32, v) orelse error.FileTooBig;
}

const packet_start = "<?xpacket begin=\"\u{feff}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>\n<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">\n";
const packet_end = "\n</rdf:RDF></x:xmpmeta>\n<?xpacket end=\"r\"?>";

/// The JPEG of the map with what it means, and nothing else.
fn describe(arena: Allocator, encoded: []const u8, m: Map) ![]u8 {
    if (encoded.len < 4 or !std.mem.eql(u8, encoded[0..2], "\xff\xd8")) return error.BadJpeg;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, encoded[0..2]);
    const about = try std.fmt.allocPrint(arena,
        \\<rdf:Description rdf:about=""
        \\ xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/"
        \\ hdrgm:Version="1.0"
        \\ hdrgm:GainMapMin="{d:.6}"
        \\ hdrgm:GainMapMax="{d:.6}"
        \\ hdrgm:Gamma="1"
        \\ hdrgm:OffsetSDR="{d}"
        \\ hdrgm:OffsetHDR="{d}"
        \\ hdrgm:HDRCapacityMin="0"
        \\ hdrgm:HDRCapacityMax="{d:.6}"
        \\ hdrgm:BaseRenditionIsHDR="False"/>
    , .{ m.least, m.most, offset, offset, m.capacity() });
    try marked(arena, &out, 0xe1, &.{ xmp_mark, packet_start, about, packet_end });
    var buf: [most_numbers]u8 = undefined;
    try marked(arena, &out, 0xe2, &.{ iso_mark, try numbers(&buf, m) });
    var at: usize = 2;
    while (segment(encoded, at)) |s| : (at += s.len) {
        // It has no colors of its own, nor metadata.
        if (s[1] >= 0xe0 and s[1] <= 0xef) continue;
        try out.appendSlice(arena, s);
    }
    try out.appendSlice(arena, encoded[at..]);
    return out.items;
}

/// What goes into the `jhgm` box of a JPEG XL file. `encoded` is the map as a
/// bare codestream.
pub fn bundle(arena: Allocator, encoded: []const u8, m: Map) ![]u8 {
    var buf: [most_numbers]u8 = undefined;
    const meaning = try numbers(&buf, m);
    // The version, then the numbers with their length, then the colors and
    // the profile of the picture in HDR, which are those of the normal one.
    return std.mem.concat(arena, u8, &.{ "\x00\x00", &.{@intCast(meaning.len)}, meaning, "\x00" ++ "\x00\x00\x00\x00", encoded });
}

const most_numbers = 5 + 8 * 17;

/// What the map means, by ISO 21496-1.
fn numbers(buf: *[most_numbers]u8, m: Map) ![]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    // Versions; one channel or three, in the colors of the picture.
    try w.writeAll("\x00\x00\x00\x00");
    try w.writeByte(if (m.channels == 3) 0xc0 else 0x40);
    // What each is for: a screen that shows only white, and one that shows it
    // all. Then for each channel least, most, gamma and what was added to the light
    // of either.
    for ([_]f32{ 0, m.capacity() }) |v| try fraction(&w, v);
    for (0..m.channels) |_| for ([_]f32{ m.least, m.most, 1, offset, offset }) |v| try fraction(&w, v);
    return w.buffered();
}

fn fraction(w: *std.Io.Writer, v: f32) !void {
    const unit = 1_000_000;
    try w.writeInt(i32, @intFromFloat(@round(@as(f64, v) * unit)), .big);
    try w.writeInt(u32, unit, .big);
}

fn marked(arena: Allocator, out: *std.ArrayList(u8), mark: u8, parts: []const []const u8) !void {
    var len: usize = 2;
    for (parts) |p| len += p.len;
    const n = std.math.cast(u16, len) orelse return error.TooMuchMetadata;
    try out.appendSlice(arena, &.{ 0xff, mark, @intCast(n >> 8), @truncate(n) });
    for (parts) |p| try out.appendSlice(arena, p);
}

const segment = @import("tags.zig").segment;

test "the map is what takes one picture to the other" {
    const gpa = std.testing.allocator;
    var a = [_]u16{ 0, 5000, 30000, 65535 };
    var b: [4]u16 = undefined;
    const stops = [_]f32{ 0, -1, 0, 1.5 };
    for (&b, a, stops) |*o, v, s| o.* = @intFromFloat(srgb.toTone(srgb.toLight(@as(f32, @floatFromInt(v)) / 65535) * @exp2(s - 2)) * 65535 + 0.5);
    const m = (try Map.of(gpa, .{ .w = 2, .h = 2, .data = &a }, .{ .w = 2, .h = 2, .data = &b }, 2, 1)).?;
    defer m.deinit(gpa);
    try std.testing.expect(m.least < 0 and m.most > 1.4 and m.most < 1.5);
    for (a, m.image.data, stops) |v, g, s| {
        const light = srgb.toLight(@as(f32, @floatFromInt(v)) / 65535);
        const gain = m.least + @as(f32, @floatFromInt(g)) / 65535 * (m.most - m.least);
        try std.testing.expectApproxEqAbs(light * @exp2(s), (light + offset) * @exp2(gain) - offset, 1e-3);
    }
    for (&b, a) |*o, v| o.* = @intFromFloat(srgb.toTone(srgb.toLight(@as(f32, @floatFromInt(v)) / 65535) / 4) * 65535 + 0.5);
    try std.testing.expectEqual(null, try Map.of(gpa, .{ .w = 2, .h = 2, .data = &a }, .{ .w = 2, .h = 2, .data = &b }, 2, 1));
}

test "the map keeps to the settings" {
    const gpa = std.testing.allocator;
    var a = [_]u16{ 20000, 20000, 65535 };
    var b = [_]u16{ 0, 20000, 65535 };
    const m = (try Map.of(gpa, .{ .w = 3, .h = 1, .data = &a }, .{ .w = 3, .h = 1, .data = &b }, 1.5, 0)).?;
    defer m.deinit(gpa);
    try std.testing.expectEqual(0, m.least);
    // Not quite 1.5, for what is added before dividing.
    try std.testing.expectApproxEqAbs(@log2((@exp2(1.5) + offset) / (1 + offset)), m.most, 1e-4);
    try std.testing.expectEqual(0, m.image.data[0]);
}

test "a whole picture in HDR" {
    try std.testing.expectApproxEqAbs(0.5081, pq(100), 1e-3);
    try std.testing.expectApproxEqAbs(1, pq(10000), 1e-5);
    const gpa = std.testing.allocator;
    var gains = [_]u16{ 0, 65535 };
    const m: Map = .{ .image = .{ .w = 2, .h = 1, .data = &gains }, .least = 0, .most = 2 };
    try std.testing.expectApproxEqAbs(812, m.peak(), 0.1);
    const grey = try m.apply(gpa, &.{ 65535, 65535 });
    defer gpa.free(grey);
    const toned = try m.apply(gpa, &.{ 65535, 0, 30000, 65535, 0, 30000 });
    defer gpa.free(toned);
    const bright = (1 + offset) * 4 - offset;
    for (grey[0..3]) |v| try std.testing.expectApproxEqAbs(pq(white), @as(f32, @floatFromInt(v)) / 65535, 1e-4);
    for (grey[3..6]) |v| try std.testing.expectApproxEqAbs(pq(white * bright), @as(f32, @floatFromInt(v)) / 65535, 1e-4);
    try std.testing.expectEqual(grey[0], toned[0]);
    try std.testing.expectEqual(grey[3], toned[3]);
    try std.testing.expect(toned[1] == 0 and toned[5] > toned[2]);
}

test "picture and map are found where the file says" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const m: Map = .{ .image = undefined, .least = -0.5, .most = 1.75 };
    const plain = "\xff\xd8\xff\xe0\x00\x04JF\xff\xc0\x00\x04sz\xff\xda\x00\x02data\xff\xd9";
    const with = "\xff\xd8\xff\xe1\x00\x33" ++ xmp_mark ++ "<rdf:RDF></rdf:RDF>" ++ "\xff\xda\x00\x02data\xff\xd9";
    for ([_][]const u8{ plain, with }) |picture| {
        const out = try join(arena, picture, plain, m);
        const base = std.mem.find(u8, out, "MPF\x00").? + 4;
        const list = out[base + 50 ..][0..32];
        const first = std.mem.readInt(u32, list[4..8], .big);
        const len = std.mem.readInt(u32, list[20..24], .big);
        const start = base + std.mem.readInt(u32, list[24..28], .big);
        try std.testing.expectEqual(first, start);
        try std.testing.expectEqual(out.len, start + len);
        try std.testing.expectEqualStrings("\xff\xd9\xff\xd8", out[start - 2 ..][0..4]);
        try std.testing.expect(base < std.mem.find(u8, out, "\xff\xda").?);
        if (std.mem.find(u8, out, "\xff\xc0")) |tables| try std.testing.expect(base < tables or tables > start);
        // One packet in each.
        try std.testing.expectEqual(1, std.mem.count(u8, out[0..start], xmp_mark));
        try std.testing.expectEqual(1, std.mem.count(u8, out[start..], xmp_mark));
        var buf: [32]u8 = undefined;
        try std.testing.expect(std.mem.find(u8, out[0..start], try std.fmt.bufPrint(&buf, "Item:Length=\"{d}\"", .{len})) != null);
        const found = out[start + std.mem.find(u8, out[start..], iso_mark).? + iso_mark.len ..];
        try std.testing.expectEqual(1_750_000, std.mem.readInt(i32, found[5 + 8 ..][0..4], .big));
        try std.testing.expectEqual(-500_000, std.mem.readInt(i32, found[5 + 16 ..][0..4], .big));
    }
}

test "the box of a JPEG XL file" {
    const gpa = std.testing.allocator;
    const box = try bundle(gpa, "codestream", .{ .image = undefined, .least = -0.5, .most = 1.75 });
    defer gpa.free(box);
    try std.testing.expectEqual(1 + 2 + 61 + 1 + 4 + "codestream".len, box.len);
    try std.testing.expectEqual(0, box[0]);
    try std.testing.expectEqual(61, std.mem.readInt(u16, box[1..3], .big));
    try std.testing.expectEqual(1_750_000, std.mem.readInt(i32, box[3 + 5 + 8 ..][0..4], .big));
    try std.testing.expect(std.mem.endsWith(u8, box, "\x00\x00\x00\x00\x00codestream"));
}

test "a map for each color" {
    const gpa = std.testing.allocator;
    // Of two pixels, one as it was and one that only gets brighter in red and green.
    const normal = [2][3]f32{ .{ 0.2, 0.1, 0.05 }, .{ 1, 0.9, 0.5 } };
    const bright = [2][3]f32{ .{ 0.2, 0.1, 0.05 }, .{ 4, 2, 0.4 } };
    var data: [3][2]u16 = undefined;
    for (&data, 0..) |*plane, k| for (plane, 0..) |*o, i| {
        o.* = Colors.encode(normal[i][k], bright[i][k]);
    };
    const g: Colors = .{ .planes = .{ .{ .w = 2, .h = 1, .data = &data[0] }, .{ .w = 2, .h = 1, .data = &data[1] }, .{ .w = 2, .h = 1, .data = &data[2] } }, .stops = 2 };
    var plain: [3][2]u16 = undefined;
    for (&plain, 0..) |*plane, k| for (plane, 0..) |*o, i| {
        o.* = @intFromFloat(srgb.toTone(normal[i][k]) * 65535 + 0.5);
    };
    const images: [3]Image = .{ .{ .w = 2, .h = 1, .data = &plain[0] }, .{ .w = 2, .h = 1, .data = &plain[1] }, .{ .w = 2, .h = 1, .data = &plain[2] } };
    const m = (try g.map(gpa, images)).?;
    defer m.deinit(gpa);
    try std.testing.expect(m.least < 0 and m.most > 1.9);
    try std.testing.expectApproxEqAbs(812, m.peak(), 0.1);
    var samples: [6]u16 = undefined;
    for (0..2) |i| for (0..3) |k| {
        samples[3 * i + k] = @intFromFloat(srgb.toTone(normal[i][k]) * 65535 + 0.5);
    };
    const made = try m.apply(gpa, &samples);
    defer gpa.free(made);
    for (0..2) |i| for (0..3) |k| try std.testing.expectApproxEqAbs(pq(bright[i][k] * white), @as(f32, @floatFromInt(made[3 * i + k])) / 65535, 1e-3);
    var buf: [most_numbers]u8 = undefined;
    const meaning = try numbers(&buf, m);
    try std.testing.expectEqual(most_numbers, meaning.len);
    try std.testing.expectEqual(0xc0, meaning[4]);
    try std.testing.expectEqual(2_000_000, std.mem.readInt(i32, meaning[5 + 8 ..][0..4], .big));
    try std.testing.expectEqualStrings(meaning[21..61], meaning[101..141]);
    // Sharpening made red lighter in the first, which must not go beyond the rest.
    data[0][0] = Colors.encode(0.2, 4);
    plain[0][0] = 65535;
    const held = (try g.map(gpa, images)).?;
    defer held.deinit(gpa);
    try std.testing.expectApproxEqAbs(@log2((4 + offset) / (1 + offset)), held.least + @as(f32, @floatFromInt(held.image.data[0])) / 65535 * (held.most - held.least), 1e-3);
    for (&data) |*plane| @memset(plane, Colors.encode(0.3, 0.3));
    try std.testing.expectEqual(null, try g.map(gpa, images));
}
