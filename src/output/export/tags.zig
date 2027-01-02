//! Writing metadata into files: as EXIF, which is a small TIFF file, and as XMP,
//! which is RDF in XML. EXIF has no place for the film, so that goes into XMP
//! the way AnalogExif does it, and into the keywords, which programs search.
const std = @import("std");
const meta = @import("../../resources/metadata/metadata.zig");
const Metadata = meta.Metadata;
const Allocator = std.mem.Allocator;

/// What made the file, as it says itself.
const software = "Fotochema Monochrome " ++ @import("about").version;

pub const Size = struct { w: u32, h: u32 };

pub const Type = enum(u16) { byte = 1, ascii = 2, short = 3, long = 4, rational = 5, undefined = 7, signed_rational = 10 };

const Entry = struct {
    tag: u16,
    type: u16,
    count: u32,
    /// In the file's byte order. With `placed`, the four bytes from an existing
    /// directory, whatever they mean.
    data: []const u8,
    placed: bool = false,

    fn before(_: void, a: Entry, b: Entry) bool {
        return a.tag < b.tag;
    }
};

/// Makes directories that will be at `base` in a file.
pub const Writer = struct {
    arena: Allocator,
    endian: std.builtin.Endian,
    base: usize,
    out: std.ArrayList(u8) = .empty,

    fn int(w: *Writer, comptime T: type, v: T) !void {
        var b: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &b, v, w.endian);
        try w.out.appendSlice(w.arena, &b);
    }

    /// Returns where in the file it starts.
    pub fn directory(w: *Writer, entries: []Entry) !u32 {
        std.mem.sort(Entry, entries, {}, Entry.before);
        if ((w.base + w.out.items.len) % 2 == 1) try w.out.append(w.arena, 0);
        const start = w.base + w.out.items.len;
        var after = start + 2 + entries.len * 12 + 4;
        try w.int(u16, @intCast(entries.len));
        for (entries) |e| {
            try w.int(u16, e.tag);
            try w.int(u16, e.type);
            try w.int(u32, e.count);
            if (e.placed or e.data.len <= 4) {
                var b: [4]u8 = @splat(0);
                @memcpy(b[0..e.data.len], e.data);
                try w.out.appendSlice(w.arena, &b);
            } else {
                try w.int(u32, std.math.cast(u32, after) orelse return error.FileTooBig);
                after += std.mem.alignForward(usize, e.data.len, 2);
            }
        }
        try w.int(u32, 0); // no next one
        for (entries) |e| if (!e.placed and e.data.len > 4) {
            try w.out.appendSlice(w.arena, e.data);
            if (e.data.len % 2 == 1) try w.out.append(w.arena, 0);
        };
        return std.math.cast(u32, start) orelse error.FileTooBig;
    }
};

pub const List = struct {
    arena: Allocator,
    endian: std.builtin.Endian,
    items: std.ArrayList(Entry) = .empty,

    pub fn add(l: *List, tag: u16, t: Type, count: usize, data: []const u8) !void {
        try l.items.append(l.arena, .{ .tag = tag, .type = @backingInt(t), .count = @intCast(count), .data = data });
    }
    pub fn text(l: *List, tag: u16, s: []const u8) !void {
        if (s.len == 0) return;
        try l.add(tag, .ascii, s.len + 1, try std.mem.concat(l.arena, u8, &.{ s, "\x00" }));
    }
    pub fn ints(l: *List, tag: u16, comptime T: type, t: Type, count: usize, values: []const T) !void {
        const bytes = try l.arena.alloc(u8, values.len * @sizeOf(T));
        for (values, 0..) |v, i| std.mem.writeInt(T, bytes[i * @sizeOf(T) ..][0..@sizeOf(T)], v, l.endian);
        try l.add(tag, t, count, bytes);
    }
    fn rational(l: *List, tag: u16, v: f32) !void {
        if (v == 0) return;
        const n: u32 = @intFromFloat(@round(v * 1000));
        const d = std.math.gcd(n, 1000);
        try l.ints(tag, u32, .rational, 1, &.{ n / d, 1000 / d });
    }
};

/// The entries for the first directory. Others are written to `w`.
pub fn rootEntries(arena: Allocator, w: *Writer, m: *const Metadata, size: Size) !List {
    var exif: List = .{ .arena = arena, .endian = w.endian };
    try exif.add(0x9000, .undefined, 4, "0232");
    try exif.ints(0xa002, u32, .long, 1, &.{size.w});
    try exif.ints(0xa003, u32, .long, 1, &.{size.h});
    if (m.shutter.num > 0) try exif.ints(0x829a, u32, .rational, 1, &.{ m.shutter.num, m.shutter.den });
    try exif.rational(0x829d, m.aperture);
    if (m.iso > 0) {
        try exif.ints(0x8827, u16, .short, 1, &.{std.math.lossyCast(u16, m.iso)});
        try exif.ints(0x8830, u16, .short, 1, &.{3}); // the number is an ISO speed
        try exif.ints(0x8833, u32, .long, 1, &.{m.iso});
    }
    // EXIF has no partial dates, except that the time may be unknown.
    if (m.date.len >= 10) {
        var date = "    :  :     :  :  ".*;
        const known = m.date.slice();
        @memcpy(date[0..known.len], known);
        date[4] = ':';
        date[7] = ':';
        if (known.len == 16) @memcpy(date[17..19], "00");
        try exif.text(0x9003, &date);
    }
    try exif.rational(0x920a, m.focal);
    if (m.film.len > 0) try exif.add(0xa300, .undefined, 1, "\x01"); // film scanner
    try exif.text(0xa433, m.lens_make.slice());
    try exif.text(0xa434, m.lens.slice());

    var root: List = .{ .arena = arena, .endian = w.endian };
    try root.text(0x010e, if (m.caption.len > 0) m.caption.slice() else m.title.slice());
    try root.text(0x010f, m.camera_make.slice());
    try root.text(0x0110, m.camera.slice());
    try root.text(0x0131, software);
    try root.text(0x013b, m.creator.slice());
    try root.text(0x8298, m.copyright.slice());
    try root.ints(0x8769, u32, .long, 1, &.{try w.directory(exif.items.items)});
    if (m.location.known) {
        var gps: List = .{ .arena = arena, .endian = w.endian };
        try gps.add(0, .byte, 4, "\x02\x03\x00\x00");
        try gps.text(1, if (m.location.latitude < 0) "S" else "N");
        try gps.ints(2, u32, .rational, 3, &sexagesimal(m.location.latitude));
        try gps.text(3, if (m.location.longitude < 0) "W" else "E");
        try gps.ints(4, u32, .rational, 3, &sexagesimal(m.location.longitude));
        try root.ints(0x8825, u32, .long, 1, &.{try w.directory(gps.items.items)});
    }
    return root;
}

/// Degrees, minutes and seconds, each over what it is divided by.
fn sexagesimal(degrees: f64) [6]u32 {
    const unit = 10000;
    const all: u64 = @intFromFloat(@round(@abs(degrees) * 3600 * unit));
    return .{ @intCast(all / (3600 * unit)), 1, @intCast(all / (60 * unit) % 60), 1, @intCast(all % (60 * unit)), unit };
}

/// A whole EXIF block, for JPEG and JPEG XL.
pub fn exifBlock(arena: Allocator, m: *const Metadata, size: Size) ![]u8 {
    var w: Writer = .{ .arena = arena, .endian = .little, .base = 0 };
    try w.out.appendSlice(arena, "II\x2a\x00\x00\x00\x00\x00");
    var root = try rootEntries(arena, &w, m, size);
    // Upright, as all exports are. In a JPEG macOS passes over a directory with little
    // more than the software unless it has this.
    try root.ints(0x0112, u16, .short, 1, &.{1});
    const at = try w.directory(root.items.items);
    std.mem.writeInt(u32, w.out.items[4..8], at, .little);
    return w.out.items;
}

/// Add metadata to a finished TIFF file: a new first directory at the end, with
/// all that was in the old one. Returns what comes after the file, which only has where
/// that is changed: it is as large as the picture, and copying it would take as much again.
pub fn addToTiff(arena: Allocator, file: []u8, m: *const Metadata, size: Size) ![]const u8 {
    if (file.len < 8) return error.BadTiff;
    const endian: std.builtin.Endian = if (std.mem.eql(u8, file[0..2], "II")) .little else if (std.mem.eql(u8, file[0..2], "MM")) .big else return error.BadTiff;
    if (std.mem.readInt(u16, file[2..4], endian) != 42) return error.BadTiff;
    const at: usize = std.mem.readInt(u32, file[4..8], endian);
    if (at + 2 > file.len) return error.BadTiff;
    const count: usize = std.mem.readInt(u16, file[at..][0..2], endian);
    const end = at + 2 + count * 12;
    // A single picture, as anything after it would be lost.
    if (end + 4 > file.len or std.mem.readInt(u32, file[end..][0..4], endian) != 0) return error.BadTiff;

    var w: Writer = .{ .arena = arena, .endian = endian, .base = file.len };
    var root = try rootEntries(arena, &w, m, size);
    const packet = try xmp(arena, m);
    try root.add(700, .byte, packet.len, packet);
    const new = root.items.items.len;
    for (0..count) |i| {
        const e = file[at + 2 + i * 12 ..][0..12];
        const tag = std.mem.readInt(u16, e[0..2], endian);
        for (root.items.items[0..new]) |r| {
            if (r.tag == tag) break;
        } else try root.items.append(arena, .{ .tag = tag, .type = std.mem.readInt(u16, e[2..4], endian), .count = std.mem.readInt(u32, e[4..8], endian), .data = e[8..12], .placed = true });
    }
    const first = try w.directory(root.items.items);
    std.mem.writeInt(u32, file[4..8], first, endian);
    return w.out.items;
}

const exif_mark = "Exif\x00\x00";
const xmp_mark = "http://ns.adobe.com/xap/1.0/\x00";

/// Add metadata to a finished JPEG file, in place of any EXIF the encoder wrote.
pub fn addToJpeg(arena: Allocator, file: []const u8, m: *const Metadata, size: Size) ![]u8 {
    if (file.len < 4 or !std.mem.eql(u8, file[0..2], "\xff\xd8")) return error.BadJpeg;
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(arena, file.len + 16384);
    try out.appendSlice(arena, file[0..2]);
    var at: usize = 2;
    // JFIF wants to be first.
    if (segment(file, at)) |s| if (file[at + 1] == 0xe0) {
        try out.appendSlice(arena, s);
        at += s.len;
    };
    for ([_][]const u8{ exif_mark, xmp_mark }, [_][]const u8{ try exifBlock(arena, m, size), try xmp(arena, m) }) |mark, data| {
        const len = std.math.cast(u16, 2 + mark.len + data.len) orelse return error.TooMuchMetadata;
        try out.appendSlice(arena, &.{ 0xff, 0xe1, @intCast(len >> 8), @truncate(len) });
        try out.appendSlice(arena, mark);
        try out.appendSlice(arena, data);
    }
    while (segment(file, at)) |s| : (at += s.len) {
        if (s[1] == 0xe1 and std.mem.startsWith(u8, s[4..], exif_mark)) continue;
        try out.appendSlice(arena, s);
    }
    try out.appendSlice(arena, file[at..]);
    return out.items;
}

/// The marker segment at `at`, unless the picture itself begins there.
pub fn segment(file: []const u8, at: usize) ?[]const u8 {
    if (at + 4 > file.len or file[at] != 0xff or file[at + 1] == 0xda) return null;
    const len = std.mem.readInt(u16, file[at + 2 ..][0..2], .big);
    return if (len >= 2 and at + 2 + len <= file.len) file[at..][0 .. 2 + @as(usize, len)] else null;
}

/// An XMP packet. Adobe's programs read all but the film from the same places.
pub fn xmp(arena: Allocator, m: *const Metadata) ![]u8 {
    var a: std.Io.Writer.Allocating = .init(arena);
    const w = &a.writer;
    try w.writeAll(
        \\<?xpacket begin="
    ++ "\u{feff}" ++
        \\" id="W5M0MpCehiHzreSzNTczkc9d"?>
        \\<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        \\<rdf:Description rdf:about=""
        \\ xmlns:dc="http://purl.org/dc/elements/1.1/"
        \\ xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        \\ xmlns:xmpRights="http://ns.adobe.com/xap/1.0/rights/"
        \\ xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
        \\ xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
        \\ xmlns:exif="http://ns.adobe.com/exif/1.0/"
        \\ xmlns:exifEX="http://cipa.jp/exif/1.0/"
        \\ xmlns:aux="http://ns.adobe.com/exif/1.0/aux/"
        \\ xmlns:AnalogExif="http://analogexif.sourceforge.net/ns/">
        \\
    );
    var buf: [64]u8 = undefined;
    try simple(w, "xmp:CreatorTool", software); // where XMP has what EXIF calls Software
    try simple(w, "tiff:Make", m.camera_make.slice());
    try simple(w, "tiff:Model", m.camera.slice());
    try simple(w, "exifEX:LensMake", m.lens_make.slice());
    try simple(w, "exifEX:LensModel", m.lens.slice());
    try simple(w, "aux:Lens", m.lens.slice());
    if (m.focal > 0) try simple(w, "exif:FocalLength", try decimal(&buf, m.focal));
    if (m.shutter.num > 0) try simple(w, "exif:ExposureTime", try std.fmt.bufPrint(&buf, "{d}/{d}", .{ m.shutter.num, m.shutter.den }));
    if (m.aperture > 0) try simple(w, "exif:FNumber", try decimal(&buf, m.aperture));
    if (m.iso > 0) try w.print("<exif:ISOSpeedRatings><rdf:Seq><rdf:li>{d}</rdf:li></rdf:Seq></exif:ISOSpeedRatings>\n", .{m.iso});
    if (m.date.len > 0) {
        // ISO 8601, which may stop after the year, the month or the day.
        var date = m.date;
        if (date.len > 10) date.bytes[10] = 'T';
        try simple(w, "photoshop:DateCreated", date.slice());
        if (date.len >= 10) try simple(w, "exif:DateTimeOriginal", date.slice());
    }
    if (m.location.known) {
        try simple(w, "exif:GPSVersionID", "2.3.0.0");
        try simple(w, "exif:GPSLatitude", try coordinate(&buf, m.location.latitude, "NS"));
        try simple(w, "exif:GPSLongitude", try coordinate(&buf, m.location.longitude, "EW"));
    }
    if (m.film.len > 0) {
        try simple(w, "exif:FileSource", "1");
        try simple(w, "AnalogExif:Film", m.film.slice());
        try wrapped(w, "dc:subject", "Bag", "", m.film.slice());
    }
    // Development in words, as AnalogExif has numbers for the time alone.
    try simple(w, "AnalogExif:ExposureNumber", m.frame.slice());
    try simple(w, "AnalogExif:Developer", m.developer.slice());
    try simple(w, "AnalogExif:DevelopProcess", m.development.slice());
    const any = " xml:lang=\"x-default\"";
    try wrapped(w, "dc:title", "Alt", any, m.title.slice());
    try wrapped(w, "dc:description", "Alt", any, m.caption.slice());
    try wrapped(w, "dc:creator", "Seq", "", m.creator.slice());
    try wrapped(w, "dc:rights", "Alt", any, m.copyright.slice());
    if (m.status != .unknown) try simple(w, "xmpRights:Marked", if (m.status == .copyrighted) "True" else "False");
    try wrapped(w, "xmpRights:UsageTerms", "Alt", any, m.usage.slice());
    try simple(w, "xmpRights:WebStatement", m.url.slice());
    try w.writeAll("</rdf:Description></rdf:RDF></x:xmpmeta>\n<?xpacket end=\"r\"?>");
    return a.written();
}

fn decimal(buf: []u8, v: f32) ![]const u8 {
    return std.fmt.bufPrint(buf, "{d}/1000", .{@as(u32, @intFromFloat(@round(v * 1000)))});
}

/// Such as "60,10.194000N".
fn coordinate(buf: []u8, v: f64, sides: *const [2]u8) ![]const u8 {
    const minutes = @round(@abs(v) * 60 * 1e6) / 1e6;
    const degrees = @floor(minutes / 60);
    return std.fmt.bufPrint(buf, "{d:.0},{d:.6}{c}", .{ degrees, minutes - degrees * 60, sides[@intFromBool(v < 0)] });
}

fn simple(w: *std.Io.Writer, name: []const u8, text: []const u8) !void {
    if (text.len == 0) return;
    try w.print("<{s}>", .{name});
    try escaped(w, text);
    try w.print("</{s}>\n", .{name});
}

fn wrapped(w: *std.Io.Writer, name: []const u8, kind: []const u8, attributes: []const u8, text: []const u8) !void {
    if (text.len == 0) return;
    try w.print("<{s}><rdf:{s}><rdf:li{s}>", .{ name, kind, attributes });
    try escaped(w, text);
    try w.print("</rdf:li></rdf:{s}></{s}>\n", .{ kind, name });
}

fn escaped(w: *std.Io.Writer, text: []const u8) !void {
    for (text) |ch| switch (ch) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '\n' => try w.writeAll("&#xA;"),
        0...9, 11...31 => {}, // not allowed in XML
        else => try w.writeByte(ch),
    };
}

// ---------------------------------------------------------------- tests

fn example() Metadata {
    var m: Metadata = .{};
    for ([_]struct { meta.Field, []const u8 }{
        .{ .camera_make, "Rolleiflex" }, .{ .shutter, "1/125" },          .{ .location, "-33.8688, 151.2093" },
        .{ .creator, "A & <B>" },        .{ .film, "Tri-X 400" },         .{ .date, "1998-10-12 14:05" },
        .{ .copyright, "© 2026" },
        .{ .frame, "12A" },              .{ .developer, "Rodinal 1+50" },
    }) |f| std.debug.assert(m.set(f[0], f[1]));
    return m;
}

/// Follows a directory, checking that all of it is inside the file.
fn find(file: []const u8, at: usize, tag: u16, endian: std.builtin.Endian) !?[]const u8 {
    const n = std.mem.readInt(u16, file[at..][0..2], endian);
    var last: u16 = 0;
    var found: ?[]const u8 = null;
    for (0..n) |i| {
        const e = file[at + 2 + i * 12 ..][0..12];
        const t = std.mem.readInt(u16, e[0..2], endian);
        if (i > 0) try std.testing.expect(t > last);
        last = t;
        const unit: usize = switch (std.mem.readInt(u16, e[2..4], endian)) {
            1, 2, 7 => 1,
            3 => 2,
            4 => 4,
            5 => 8,
            else => return error.BadType,
        };
        const len = unit * std.mem.readInt(u32, e[4..8], endian);
        const data = if (len <= 4) e[8..][0..len] else file[std.mem.readInt(u32, e[8..12], endian)..][0..len];
        if (t == tag) found = data;
    }
    return found;
}

test "metadata is added to a TIFF without losing what it had" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const m = example();
    inline for (.{ std.builtin.Endian.little, std.builtin.Endian.big }) |endian| {
        var w: Writer = .{ .arena = arena, .endian = endian, .base = 0 };
        try w.out.appendSlice(arena, if (endian == .little) "II" else "MM");
        try w.int(u16, 42);
        try w.int(u32, 0);
        var old: List = .{ .arena = arena, .endian = endian };
        try old.ints(0x100, u32, .long, 1, &.{77});
        try old.text(0x131, "Some encoder");
        try old.text(0x13c, "Some computer");
        try old.text(0x10f, "Not this");
        const at = try w.directory(old.items.items);
        std.mem.writeInt(u32, w.out.items[4..8], at, endian);
        const more = try addToTiff(arena, w.out.items, &m, .{ .w = 77, .h = 5 });
        const out = try std.mem.concat(arena, u8, &.{ w.out.items, more });
        const first = std.mem.readInt(u32, out[4..8], endian);
        try std.testing.expectEqual(@as(u32, 77), std.mem.readInt(u32, (try find(out, first, 0x100, endian)).?[0..4], endian));
        try std.testing.expectEqualStrings("Some computer\x00", (try find(out, first, 0x13c, endian)).?);
        try std.testing.expectEqualStrings(software ++ "\x00", (try find(out, first, 0x131, endian)).?);
        try std.testing.expectEqualStrings("Rolleiflex\x00", (try find(out, first, 0x10f, endian)).?);
        const exif = std.mem.readInt(u32, (try find(out, first, 0x8769, endian)).?[0..4], endian);
        try std.testing.expectEqualStrings("1998:10:12 14:05:00\x00", (try find(out, exif, 0x9003, endian)).?);
        const time = (try find(out, exif, 0x829a, endian)).?;
        try std.testing.expect(std.mem.readInt(u32, time[0..4], endian) == 1 and std.mem.readInt(u32, time[4..8], endian) == 125);
        const gps = std.mem.readInt(u32, (try find(out, first, 0x8825, endian)).?[0..4], endian);
        try std.testing.expectEqualStrings("S\x00", (try find(out, gps, 1, endian)).?);
    }
    var bad = "II*\x00\xff\xff\xff\x00".*;
    try std.testing.expectError(error.BadTiff, addToTiff(arena, &bad, &m, .{ .w = 1, .h = 1 }));
}

test "metadata is added to a JPEG in place of older EXIF" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const file = "\xff\xd8\xff\xe0\x00\x04JF\xff\xe1\x00\x0aExif\x00\x00ab\xff\xe2\x00\x04ic\xff\xda\x00\x02data\xff\xd9";
    const out = try addToJpeg(arena_state.allocator(), file, &example(), .{ .w = 1, .h = 1 });
    try std.testing.expect(std.mem.startsWith(u8, out, "\xff\xd8\xff\xe0\x00\x04JF\xff\xe1"));
    try std.testing.expect(std.mem.endsWith(u8, out, "?>\xff\xe2\x00\x04ic\xff\xda\x00\x02data\xff\xd9"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, out, exif_mark));
    try std.testing.expect(std.mem.find(u8, out, software ++ "\x00") != null);
    try std.testing.expect(std.mem.find(u8, out, "<xmp:CreatorTool>" ++ software ++ "<") != null);
    try std.testing.expect(std.mem.find(u8, out, "A &amp; &lt;B&gt;") != null);
    try std.testing.expect(std.mem.find(u8, out, "<AnalogExif:ExposureNumber>12A</AnalogExif:ExposureNumber>") != null);
    try std.testing.expect(std.mem.find(u8, out, "<AnalogExif:Developer>Rodinal 1+50<") != null);
}
