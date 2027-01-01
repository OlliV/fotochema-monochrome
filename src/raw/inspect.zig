//! What is written in the original file about itself, for people to read: every tag
//! that LibRaw comes across, and the XMP.
const std = @import("std");
const c = @import("c");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// Everything belongs to the arena it was read into.
pub const Row = struct { group: [:0]const u8, name: [:0]const u8, value: [:0]const u8 };

/// How many numbers of a long value to show.
const most_numbers = 64;
/// How many bytes of what is no text.
const most_bytes = 32;
/// How much of a text, as some makers keep whole files in one.
const most_text = 2048;

const Gathering = struct {
    arena: Allocator,
    rows: std.ArrayList(Row) = .empty,
    /// Files have copies of their tags in the previews, and LibRaw may read some twice.
    seen: std.AutoHashMapUnmanaged(u64, void) = .empty,
    failed: ?anyerror = null,

    fn onTag(context: ?*anyopaque, tag: [*c]const c.FcRawTag) callconv(.c) void {
        const g: *Gathering = @ptrCast(@alignCast(context.?));
        g.add(@ptrCast(tag)) catch |e| {
            g.failed = e;
        };
    }

    fn add(g: *Gathering, t: *const c.FcRawTag) !void {
        const v: Value = .of(t);
        var hash: std.hash.Wyhash = .init(0);
        for ([_]u32{ @intCast(t.set), t.directory, t.tag, t.type, t.count }) |n| hash.update(std.mem.asBytes(&n));
        hash.update(v.bytes);
        if ((try g.seen.getOrPut(g.arena, hash.final())).found_existing) return;

        const group: [:0]const u8 = switch (t.set) {
            c.FC_TAGS_IMAGE => try std.fmt.allocPrintSentinel(g.arena, "Directory {d}", .{t.directory + 1}, 0),
            c.FC_TAGS_EXIF => "Exif",
            c.FC_TAGS_GPS => "GPS",
            c.FC_TAGS_INTEROP => "Interoperability",
            c.FC_TAGS_MAKER => "Maker notes",
            c.FC_TAGS_PANASONIC => "Panasonic RAW",
            else => "Kodak",
        };
        const name: [:0]const u8 = nameOf(t.set, t.tag) orelse try std.fmt.allocPrintSentinel(g.arena, "0x{x:0>4}", .{t.tag}, 0);
        var out: Writer.Allocating = .init(g.arena);
        try v.write(&out.writer, t.set, t.tag);
        try g.rows.append(g.arena, .{ .group = group, .name = name, .value = try g.arena.dupeSentinel(u8, out.written(), 0) });
    }

    fn onXmp(context: ?*anyopaque, name: [*c]const u8, value: [*c]const u8) callconv(.c) void {
        const g: *Gathering = @ptrCast(@alignCast(context.?));
        g.addXmp(std.mem.span(name), std.mem.span(value)) catch |e| {
            g.failed = e;
        };
    }

    fn addXmp(g: *Gathering, name: []const u8, value: []const u8) !void {
        try g.rows.append(g.arena, .{ .group = "XMP", .name = try g.arena.dupeSentinel(u8, name, 0), .value = try g.arena.dupeSentinel(u8, value, 0) });
    }
};

/// Any thread. Rows of one group follow each other.
pub fn read(arena: Allocator, path: [:0]const u8) ![]const Row {
    var g: Gathering = .{ .arena = arena };
    var xmp: [*c]u8 = null;
    var size: usize = 0;
    const ok = c.fc_raw_tags(path.ptr, Gathering.onTag, &g, &xmp, &size);
    defer std.c.free(xmp);
    if (!ok) return error.Unreadable;
    if (xmp != null) c.fc_xmp_tags(xmp, size, Gathering.onXmp, &g);
    if (g.failed) |e| return e;
    return gathered(arena, g.rows.items);
}

/// What is about the picture comes first, then the rest in the order of the file,
/// where a directory can be interrupted by what it refers to.
fn gathered(arena: Allocator, rows: []const Row) ![]const Row {
    var groups: std.StringArrayHashMapUnmanaged(std.ArrayList(Row)) = .empty;
    for ([_][]const u8{ "Directory 1", "Exif", "GPS" }) |first| try groups.put(arena, first, .empty);
    for (rows) |r| {
        const g = try groups.getOrPutValue(arena, r.group, .empty);
        try g.value_ptr.append(arena, r);
    }
    var out: std.ArrayList(Row) = .empty;
    for (groups.values()) |g| try out.appendSlice(arena, g.items);
    return out.items;
}

const Kind = enum { text, bytes, unsigned, signed, fraction, signed_fraction, real };

const Value = struct {
    kind: Kind,
    /// Bytes of each number.
    each: usize,
    /// How many there are in the file, of which `bytes` may have fewer.
    count: usize,
    bytes: []const u8,
    endian: std.builtin.Endian,

    fn of(t: *const c.FcRawTag) Value {
        const kind: Kind, const each: usize = switch (t.type) {
            2, 129 => .{ .text, 1 },
            1 => .{ .unsigned, 1 },
            3 => .{ .unsigned, 2 },
            4, 13 => .{ .unsigned, 4 },
            16, 18 => .{ .unsigned, 8 },
            6 => .{ .signed, 1 },
            8 => .{ .signed, 2 },
            9 => .{ .signed, 4 },
            17 => .{ .signed, 8 },
            5 => .{ .fraction, 8 },
            10 => .{ .signed_fraction, 8 },
            11 => .{ .real, 4 },
            12 => .{ .real, 8 },
            else => .{ .bytes, 1 },
        };
        return .{ .kind = kind, .each = each, .count = t.count, .bytes = if (t.size > 0) t.bytes[0..t.size] else "", .endian = if (t.big_endian) .big else .little };
    }

    fn len(v: Value) usize {
        return v.bytes.len / v.each;
    }

    fn whole(v: Value, i: usize) i128 {
        const at = v.bytes[i * v.each ..];
        return switch (v.each) {
            1 => if (v.kind == .signed) @as(i8, @bitCast(at[0])) else at[0],
            2 => if (v.kind == .signed) std.mem.readInt(i16, at[0..2], v.endian) else std.mem.readInt(u16, at[0..2], v.endian),
            4 => if (v.kind == .signed) std.mem.readInt(i32, at[0..4], v.endian) else std.mem.readInt(u32, at[0..4], v.endian),
            else => if (v.kind == .signed) std.mem.readInt(i64, at[0..8], v.endian) else std.mem.readInt(u64, at[0..8], v.endian),
        };
    }

    /// Above and below the line.
    fn parts(v: Value, i: usize) [2]i64 {
        const at = v.bytes[i * 8 ..];
        return if (v.kind == .signed_fraction)
            .{ std.mem.readInt(i32, at[0..4], v.endian), std.mem.readInt(i32, at[4..8], v.endian) }
        else
            .{ std.mem.readInt(u32, at[0..4], v.endian), std.mem.readInt(u32, at[4..8], v.endian) };
    }

    /// Null if it is none, as 0/0 is for what is not known.
    fn number(v: Value, i: usize) ?f64 {
        if (i >= v.len()) return null;
        const x: f64 = switch (v.kind) {
            .text, .bytes => return null,
            .unsigned, .signed => @floatFromInt(v.whole(i)),
            .fraction, .signed_fraction => blk: {
                const p = v.parts(i);
                if (p[1] == 0) return null;
                break :blk @as(f64, @floatFromInt(p[0])) / @as(f64, @floatFromInt(p[1]));
            },
            .real => if (v.each == 4) @as(f32, @bitCast(std.mem.readInt(u32, v.bytes[i * 4 ..][0..4], v.endian))) else @bitCast(std.mem.readInt(u64, v.bytes[i * 8 ..][0..8], v.endian)),
        };
        return if (std.math.isFinite(x)) x else null;
    }

    fn write(v: Value, w: *Writer, set: c_int, tag: u32) !void {
        // The same numbers mean something else in the other sets.
        const exif = set == c.FC_TAGS_EXIF or set == c.FC_TAGS_IMAGE;
        if (exif and try v.writeKnown(w, tag)) return;
        if (set == c.FC_TAGS_GPS and try v.writePlace(w, tag)) return;
        // Pictures, tables of them, and whole files.
        if (exif and v.count > most_bytes and (tag == 700 or tag == 37500 or tag == 34675 or tag == 50740)) return writeSize(w, v.count * v.each);
        switch (v.kind) {
            .text => {
                try text(w, v.bytes[0..@min(v.bytes.len, most_text)]);
                if (v.count > most_text) try w.print(" … ({d} bytes)", .{v.count});
            },
            .bytes => try v.writeBytes(w),
            else => {
                if (v.each == 1 and v.len() > most_numbers) return v.writeBytes(w);
                const n = @min(v.len(), most_numbers);
                for (0..n) |i| {
                    if (i > 0) try w.writeByte(' ');
                    try v.writeNumber(w, i);
                }
                if (v.count > n) try w.print(" … ({d} values)", .{v.count});
            },
        }
    }

    fn writeNumber(v: Value, w: *Writer, i: usize) !void {
        if (v.kind == .unsigned or v.kind == .signed) return w.print("{d}", .{v.whole(i)});
        const x = v.number(i) orelse {
            if (v.kind == .real) return w.writeAll("not a number");
            const p = v.parts(i);
            return w.print("{d}/{d}", .{ p[0], p[1] });
        };
        try decimal(w, x, 6);
    }

    fn writeBytes(v: Value, w: *Writer) !void {
        const words = std.mem.trimEnd(u8, v.bytes, "\x00 ");
        if (v.count == v.bytes.len and words.len > 1 and words.len < 1024 and isText(words)) return text(w, words);
        if (v.count > most_bytes) return writeSize(w, v.count);
        for (v.bytes, 0..) |b, i| try w.print("{s}{x:0>2}", .{ if (i > 0) " " else "", b });
    }

    /// Tags of Exif and TIFF that are not clear from their number alone.
    fn writeKnown(v: Value, w: *Writer, tag: u32) !bool {
        if (v.count == 1 and (v.kind == .unsigned or v.kind == .bytes) and v.len() == 1) {
            const n: u32 = if (v.each <= 4) @intCast(v.whole(0)) else return false;
            if (tag == 0x9209) {
                try w.print("{s} ({d})", .{ if (n & 1 != 0) "Fired" else if (n & 32 != 0) "No flash on the camera" else "Did not fire", n });
                return true;
            }
            if (meaning(tag, n)) |s| {
                try w.print("{s} ({d})", .{ s, n });
                return true;
            }
        }
        if (tag == 0x9286 and v.bytes.len > 8) { // a comment, after the name of its encoding
            const rest = std.mem.trim(u8, v.bytes[8..], "\x00 ");
            if (!isText(rest)) return false;
            try text(w, rest);
            return true;
        }
        const x = v.number(0) orelse return false;
        switch (tag) {
            0x829a => if (x > 0 and x < 0.3) {
                try w.writeAll("1/");
                try decimal(w, 1 / x, if (1 / x < 10) 1 else 0);
                try w.writeAll(" s");
            } else {
                try decimal(w, x, 1);
                try w.writeAll(" s");
            },
            0x829d => {
                try w.writeAll("f/");
                try decimal(w, x, 2);
            },
            0x9204 => {
                if (x > 0) try w.writeByte('+');
                try decimal(w, x, 2);
                try w.writeAll(" EV");
            },
            0x920a, 0xa405 => {
                try decimal(w, x, 2);
                try w.writeAll(" mm");
            },
            0x9206 => {
                try decimal(w, x, 2);
                try w.writeAll(" m");
            },
            else => return false,
        }
        return true;
    }

    fn writePlace(v: Value, w: *Writer, tag: u32) !bool {
        switch (tag) {
            2, 4, 20, 22 => { // degrees, minutes, seconds
                if (v.len() != 3) return false;
                for (0..3, [_][]const u8{ "° ", "′ ", "″" }) |i, unit| {
                    try decimal(w, v.number(i) orelse 0, if (i == 2) 3 else 4);
                    try w.writeAll(unit);
                }
            },
            6 => {
                try decimal(w, v.number(0) orelse return false, 2);
                try w.writeAll(" m");
            },
            7 => {
                if (v.len() != 3) return false;
                for (0..3) |i| if (v.number(i) == null) return false;
                try w.print("{d:0>2.0}:{d:0>2.0}:{d:0>2.0}", .{ v.number(0).?, v.number(1).?, @floor(v.number(2).?) });
            },
            else => return false,
        }
        return true;
    }
};

/// Without zeros at the end.
fn decimal(w: *Writer, x: f64, places: usize) !void {
    if (@abs(x) >= 1e15 or (x != 0 and @abs(x) < 1e-4)) return w.print("{e:.4}", .{x});
    var buf: [64]u8 = undefined;
    const all = std.fmt.bufPrint(&buf, "{d:.[1]}", .{ x, places }) catch return w.print("{e}", .{x});
    const short = if (std.mem.findScalar(u8, all, '.') != null) std.mem.trimEnd(u8, std.mem.trimEnd(u8, all, "0"), ".") else all;
    try w.writeAll(if (std.mem.eql(u8, short, "-0")) "0" else short);
}

fn writeSize(w: *Writer, bytes: usize) !void {
    try w.print("{d} bytes", .{bytes});
}

fn isText(s: []const u8) bool {
    for (s) |b| if (b < ' ' and b != '\n' and b != '\r' and b != '\t') return false;
    return std.unicode.utf8ValidateSlice(s);
}

/// Several texts can be in one, with zeros between them. Old programs wrote Latin-1.
fn text(w: *Writer, all: []const u8) !void {
    const s = std.mem.trim(u8, all, "\x00 \r\n\t");
    const utf8 = std.unicode.utf8ValidateSlice(s);
    var gap = false;
    for (s) |b| {
        if (b < ' ' or b == 0x7f) {
            gap = true;
            continue;
        }
        if (gap) try w.writeByte(' ');
        gap = false;
        if (b < 0x80 or utf8) try w.writeByte(b) else if (b >= 0xa0) try w.print("{u}", .{@as(u21, b)}) else try w.print("{u}", .{@as(u21, 0xfffd)});
    }
}

const Named = struct { u32, [:0]const u8 };

fn find(list: []const Named, n: u32) ?[:0]const u8 {
    for (list) |it| if (it[0] == n) return it[1];
    return null;
}

fn nameOf(set: c_int, tag: u32) ?[:0]const u8 {
    return switch (set) {
        c.FC_TAGS_IMAGE, c.FC_TAGS_EXIF => find(&names, tag),
        c.FC_TAGS_GPS => find(&gps_names, tag),
        c.FC_TAGS_INTEROP => find(&.{ .{ 1, "InteroperabilityIndex" }, .{ 2, "InteroperabilityVersion" }, .{ 0x1001, "RelatedImageWidth" }, .{ 0x1002, "RelatedImageLength" } }, tag),
        else => null, // known to their makers
    };
}

/// What a number stands for.
fn meaning(tag: u32, n: u32) ?[:0]const u8 {
    return find(switch (tag) {
        254 => &.{ .{ 0, "Full picture" }, .{ 1, "Preview" }, .{ 4, "Transparency mask" }, .{ 8, "Depth map" }, .{ 16, "Enhanced picture" }, .{ 65537, "Other preview" } },
        259 => &.{ .{ 1, "None" }, .{ 5, "LZW" }, .{ 6, "JPEG, old style" }, .{ 7, "JPEG" }, .{ 8, "Deflate" }, .{ 32767, "Sony ARW" }, .{ 32770, "Samsung" }, .{ 32773, "PackBits" }, .{ 34713, "Nikon NEF" }, .{ 34892, "Lossy JPEG" }, .{ 52546, "JPEG XL" }, .{ 65535, "Pentax PEF" } },
        262 => &.{ .{ 0, "White is zero" }, .{ 1, "Black is zero" }, .{ 2, "RGB" }, .{ 3, "Palette" }, .{ 5, "CMYK" }, .{ 6, "YCbCr" }, .{ 8, "CIE Lab" }, .{ 32803, "Color filters" }, .{ 34892, "Linear RAW" } },
        274 => &.{ .{ 1, "Upright" }, .{ 2, "Mirrored" }, .{ 3, "Turned by 180°" }, .{ 4, "Upside down, mirrored" }, .{ 5, "Mirrored, turn 90° left" }, .{ 6, "Turn 90° right" }, .{ 7, "Mirrored, turn 90° right" }, .{ 8, "Turn 90° left" } },
        284 => &.{ .{ 1, "Together" }, .{ 2, "In planes" } },
        296, 0xa210 => &.{ .{ 1, "None" }, .{ 2, "Inch" }, .{ 3, "Centimetre" } },
        0x8822 => &.{ .{ 0, "Not defined" }, .{ 1, "Manual" }, .{ 2, "Program" }, .{ 3, "Aperture priority" }, .{ 4, "Shutter priority" }, .{ 5, "Creative program" }, .{ 6, "Action program" }, .{ 7, "Portrait" }, .{ 8, "Landscape" }, .{ 9, "Bulb" } },
        0x8830 => &.{ .{ 0, "Unknown" }, .{ 1, "Standard output sensitivity" }, .{ 2, "Recommended exposure index" }, .{ 3, "ISO speed" } },
        0x9207 => &.{ .{ 0, "Unknown" }, .{ 1, "Average" }, .{ 2, "Center-weighted" }, .{ 3, "Spot" }, .{ 4, "Several spots" }, .{ 5, "Pattern" }, .{ 6, "Partial" }, .{ 255, "Other" } },
        0x9208, 50778, 50779, 52529 => &.{ .{ 0, "Unknown" }, .{ 1, "Daylight" }, .{ 2, "Fluorescent" }, .{ 3, "Tungsten" }, .{ 4, "Flash" }, .{ 9, "Fine weather" }, .{ 10, "Cloudy" }, .{ 11, "Shade" }, .{ 12, "Daylight fluorescent" }, .{ 13, "Day white fluorescent" }, .{ 14, "Cool white fluorescent" }, .{ 15, "White fluorescent" }, .{ 16, "Warm white fluorescent" }, .{ 17, "Standard light A" }, .{ 18, "Standard light B" }, .{ 19, "Standard light C" }, .{ 20, "D55" }, .{ 21, "D65" }, .{ 22, "D75" }, .{ 23, "D50" }, .{ 24, "Studio tungsten" }, .{ 255, "Other" } },
        0xa001 => &.{ .{ 1, "sRGB" }, .{ 2, "Adobe RGB" }, .{ 65535, "Uncalibrated" } },
        0xa217 => &.{ .{ 1, "Not defined" }, .{ 2, "One-chip color" }, .{ 3, "Two-chip color" }, .{ 4, "Three-chip color" }, .{ 5, "Color sequential" }, .{ 7, "Trilinear" }, .{ 8, "Color sequential linear" } },
        0xa300 => &.{ .{ 1, "Film scanner" }, .{ 2, "Print scanner" }, .{ 3, "Digital camera" } },
        0xa401 => &.{ .{ 0, "Normal" }, .{ 1, "Custom" } },
        0xa402 => &.{ .{ 0, "Auto" }, .{ 1, "Manual" }, .{ 2, "Auto bracket" } },
        0xa403 => &.{ .{ 0, "Auto" }, .{ 1, "Manual" } },
        0xa406 => &.{ .{ 0, "Standard" }, .{ 1, "Landscape" }, .{ 2, "Portrait" }, .{ 3, "Night" } },
        else => return null,
    }, n);
}

/// As the standards call them: TIFF 6, Exif 3, DNG 1.7.
const names = [_]Named{
    .{ 11, "ProcessingSoftware" },            .{ 254, "NewSubfileType" },                 .{ 255, "SubfileType" },
    .{ 256, "ImageWidth" },                   .{ 257, "ImageLength" },                    .{ 258, "BitsPerSample" },
    .{ 259, "Compression" },                  .{ 262, "PhotometricInterpretation" },      .{ 270, "ImageDescription" },
    .{ 271, "Make" },                         .{ 272, "Model" },                          .{ 273, "StripOffsets" },
    .{ 274, "Orientation" },                  .{ 277, "SamplesPerPixel" },                .{ 278, "RowsPerStrip" },
    .{ 279, "StripByteCounts" },              .{ 280, "MinSampleValue" },                 .{ 281, "MaxSampleValue" },
    .{ 282, "XResolution" },                  .{ 283, "YResolution" },                    .{ 284, "PlanarConfiguration" },
    .{ 285, "PageName" },                     .{ 296, "ResolutionUnit" },                 .{ 297, "PageNumber" },
    .{ 301, "TransferFunction" },             .{ 305, "Software" },                       .{ 306, "DateTime" },
    .{ 315, "Artist" },                       .{ 316, "HostComputer" },                   .{ 317, "Predictor" },
    .{ 318, "WhitePoint" },                   .{ 319, "PrimaryChromaticities" },          .{ 320, "ColorMap" },
    .{ 322, "TileWidth" },                    .{ 323, "TileLength" },                     .{ 324, "TileOffsets" },
    .{ 325, "TileByteCounts" },               .{ 330, "SubIFDs" },                        .{ 338, "ExtraSamples" },
    .{ 339, "SampleFormat" },                 .{ 347, "JPEGTables" },                     .{ 513, "JPEGInterchangeFormat" },
    .{ 514, "JPEGInterchangeFormatLength" },  .{ 529, "YCbCrCoefficients" },              .{ 530, "YCbCrSubSampling" },
    .{ 531, "YCbCrPositioning" },             .{ 532, "ReferenceBlackWhite" },            .{ 700, "XMP" },
    .{ 18246, "Rating" },                     .{ 18249, "RatingPercent" },                .{ 33421, "CFARepeatPatternDim" },
    .{ 33422, "CFAPattern" },                 .{ 33432, "Copyright" },                    .{ 33434, "ExposureTime" },
    .{ 33437, "FNumber" },                    .{ 33723, "IPTC" },                         .{ 34377, "PhotoshopSettings" },
    .{ 34665, "ExifIFD" },                    .{ 34675, "ICCProfile" },                   .{ 34850, "ExposureProgram" },
    .{ 34852, "SpectralSensitivity" },        .{ 34853, "GPSInfoIFD" },                   .{ 34855, "PhotographicSensitivity" },
    .{ 34856, "OECF" },                       .{ 34864, "SensitivityType" },              .{ 34865, "StandardOutputSensitivity" },
    .{ 34866, "RecommendedExposureIndex" },   .{ 34867, "ISOSpeed" },                     .{ 34868, "ISOSpeedLatitudeyyy" },
    .{ 34869, "ISOSpeedLatitudezzz" },        .{ 36864, "ExifVersion" },                  .{ 36867, "DateTimeOriginal" },
    .{ 36868, "DateTimeDigitized" },          .{ 36880, "OffsetTime" },                   .{ 36881, "OffsetTimeOriginal" },
    .{ 36882, "OffsetTimeDigitized" },        .{ 37121, "ComponentsConfiguration" },      .{ 37122, "CompressedBitsPerPixel" },
    .{ 37377, "ShutterSpeedValue" },          .{ 37378, "ApertureValue" },                .{ 37379, "BrightnessValue" },
    .{ 37380, "ExposureBiasValue" },          .{ 37381, "MaxApertureValue" },             .{ 37382, "SubjectDistance" },
    .{ 37383, "MeteringMode" },               .{ 37384, "LightSource" },                  .{ 37385, "Flash" },
    .{ 37386, "FocalLength" },                .{ 37393, "ImageNumber" },                  .{ 37396, "SubjectArea" },
    .{ 37398, "TIFF/EPStandardID" },          .{ 37500, "MakerNote" },                    .{ 37510, "UserComment" },
    .{ 37520, "SubSecTime" },                 .{ 37521, "SubSecTimeOriginal" },           .{ 37522, "SubSecTimeDigitized" },
    .{ 37888, "Temperature" },                .{ 37889, "Humidity" },                     .{ 37890, "Pressure" },
    .{ 37892, "Acceleration" },               .{ 37893, "CameraElevationAngle" },         .{ 40960, "FlashpixVersion" },
    .{ 40961, "ColorSpace" },                 .{ 40962, "PixelXDimension" },              .{ 40963, "PixelYDimension" },
    .{ 40964, "RelatedSoundFile" },           .{ 40965, "InteroperabilityIFD" },          .{ 41483, "FlashEnergy" },
    .{ 41486, "FocalPlaneXResolution" },      .{ 41487, "FocalPlaneYResolution" },        .{ 41488, "FocalPlaneResolutionUnit" },
    .{ 41492, "SubjectLocation" },            .{ 41493, "ExposureIndex" },                .{ 41495, "SensingMethod" },
    .{ 41728, "FileSource" },                 .{ 41729, "SceneType" },                    .{ 41730, "CFAPattern" },
    .{ 41985, "CustomRendered" },             .{ 41986, "ExposureMode" },                 .{ 41987, "WhiteBalance" },
    .{ 41988, "DigitalZoomRatio" },           .{ 41989, "FocalLengthIn35mmFilm" },        .{ 41990, "SceneCaptureType" },
    .{ 41991, "GainControl" },                .{ 41992, "Contrast" },                     .{ 41993, "Saturation" },
    .{ 41994, "Sharpness" },                  .{ 41995, "DeviceSettingDescription" },     .{ 41996, "SubjectDistanceRange" },
    .{ 42016, "ImageUniqueID" },              .{ 42032, "CameraOwnerName" },              .{ 42033, "BodySerialNumber" },
    .{ 42034, "LensSpecification" },          .{ 42035, "LensMake" },                     .{ 42036, "LensModel" },
    .{ 42037, "LensSerialNumber" },           .{ 42080, "CompositeImage" },               .{ 42240, "Gamma" },
    .{ 50341, "PrintImageMatching" },         .{ 50706, "DNGVersion" },                   .{ 50707, "DNGBackwardVersion" },
    .{ 50708, "UniqueCameraModel" },          .{ 50709, "LocalizedCameraModel" },         .{ 50710, "CFAPlaneColor" },
    .{ 50711, "CFALayout" },                  .{ 50712, "LinearizationTable" },           .{ 50713, "BlackLevelRepeatDim" },
    .{ 50714, "BlackLevel" },                 .{ 50715, "BlackLevelDeltaH" },             .{ 50716, "BlackLevelDeltaV" },
    .{ 50717, "WhiteLevel" },                 .{ 50718, "DefaultScale" },                 .{ 50719, "DefaultCropOrigin" },
    .{ 50720, "DefaultCropSize" },            .{ 50721, "ColorMatrix1" },                 .{ 50722, "ColorMatrix2" },
    .{ 50723, "CameraCalibration1" },         .{ 50724, "CameraCalibration2" },           .{ 50725, "ReductionMatrix1" },
    .{ 50726, "ReductionMatrix2" },           .{ 50727, "AnalogBalance" },                .{ 50728, "AsShotNeutral" },
    .{ 50729, "AsShotWhiteXY" },              .{ 50730, "BaselineExposure" },             .{ 50731, "BaselineNoise" },
    .{ 50732, "BaselineSharpness" },          .{ 50733, "BayerGreenSplit" },              .{ 50734, "LinearResponseLimit" },
    .{ 50735, "CameraSerialNumber" },         .{ 50736, "LensInfo" },                     .{ 50737, "ChromaBlurRadius" },
    .{ 50738, "AntiAliasStrength" },          .{ 50739, "ShadowScale" },                  .{ 50740, "DNGPrivateData" },
    .{ 50741, "MakerNoteSafety" },            .{ 50778, "CalibrationIlluminant1" },       .{ 50779, "CalibrationIlluminant2" },
    .{ 50780, "BestQualityScale" },           .{ 50781, "RawDataUniqueID" },              .{ 50827, "OriginalRawFileName" },
    .{ 50828, "OriginalRawFileData" },        .{ 50829, "ActiveArea" },                   .{ 50830, "MaskedAreas" },
    .{ 50831, "AsShotICCProfile" },           .{ 50832, "AsShotPreProfileMatrix" },       .{ 50879, "ColorimetricReference" },
    .{ 50931, "CameraCalibrationSignature" }, .{ 50932, "ProfileCalibrationSignature" },  .{ 50933, "ExtraCameraProfiles" },
    .{ 50934, "AsShotProfileName" },          .{ 50935, "NoiseReductionApplied" },        .{ 50936, "ProfileName" },
    .{ 50937, "ProfileHueSatMapDims" },       .{ 50938, "ProfileHueSatMapData1" },        .{ 50939, "ProfileHueSatMapData2" },
    .{ 50940, "ProfileToneCurve" },           .{ 50941, "ProfileEmbedPolicy" },           .{ 50942, "ProfileCopyright" },
    .{ 50964, "ForwardMatrix1" },             .{ 50965, "ForwardMatrix2" },               .{ 50966, "PreviewApplicationName" },
    .{ 50967, "PreviewApplicationVersion" },  .{ 50968, "PreviewSettingsName" },          .{ 50969, "PreviewSettingsDigest" },
    .{ 50970, "PreviewColorSpace" },          .{ 50971, "PreviewDateTime" },              .{ 50972, "RawImageDigest" },
    .{ 50973, "OriginalRawFileDigest" },      .{ 50974, "SubTileBlockSize" },             .{ 50975, "RowInterleaveFactor" },
    .{ 50981, "ProfileLookTableDims" },       .{ 50982, "ProfileLookTableData" },         .{ 51008, "OpcodeList1" },
    .{ 51009, "OpcodeList2" },                .{ 51022, "OpcodeList3" },                  .{ 51041, "NoiseProfile" },
    .{ 51089, "OriginalDefaultFinalSize" },   .{ 51090, "OriginalBestQualityFinalSize" }, .{ 51091, "OriginalDefaultCropSize" },
    .{ 51107, "ProfileHueSatMapEncoding" },   .{ 51108, "ProfileLookTableEncoding" },     .{ 51109, "BaselineExposureOffset" },
    .{ 51110, "DefaultBlackRender" },         .{ 51111, "NewRawImageDigest" },            .{ 51112, "RawToPreviewGain" },
    .{ 51125, "DefaultUserCrop" },            .{ 52529, "CalibrationIlluminant3" },       .{ 52530, "CameraCalibration3" },
    .{ 52531, "ColorMatrix3" },               .{ 52532, "ForwardMatrix3" },
};

const gps_names = [_]Named{
    .{ 0, "GPSVersionID" },         .{ 1, "GPSLatitudeRef" },        .{ 2, "GPSLatitude" },
    .{ 3, "GPSLongitudeRef" },      .{ 4, "GPSLongitude" },          .{ 5, "GPSAltitudeRef" },
    .{ 6, "GPSAltitude" },          .{ 7, "GPSTimeStamp" },          .{ 8, "GPSSatellites" },
    .{ 9, "GPSStatus" },            .{ 10, "GPSMeasureMode" },       .{ 11, "GPSDOP" },
    .{ 12, "GPSSpeedRef" },         .{ 13, "GPSSpeed" },             .{ 14, "GPSTrackRef" },
    .{ 15, "GPSTrack" },            .{ 16, "GPSImgDirectionRef" },   .{ 17, "GPSImgDirection" },
    .{ 18, "GPSMapDatum" },         .{ 19, "GPSDestLatitudeRef" },   .{ 20, "GPSDestLatitude" },
    .{ 21, "GPSDestLongitudeRef" }, .{ 22, "GPSDestLongitude" },     .{ 23, "GPSDestBearingRef" },
    .{ 24, "GPSDestBearing" },      .{ 25, "GPSDestDistanceRef" },   .{ 26, "GPSDestDistance" },
    .{ 27, "GPSProcessingMethod" }, .{ 28, "GPSAreaInformation" },   .{ 29, "GPSDateStamp" },
    .{ 30, "GPSDifferential" },     .{ 31, "GPSHPositioningError" },
};

/// The file being read for the window, in the background.
pub const Reading = struct {
    thread: ?std.Thread = null,
    path: [:0]const u8,
    arena: std.heap.ArenaAllocator,
    rows: anyerror![]const Row = &.{},
    done: std.atomic.Value(bool) = .init(false),

    pub fn start(gpa: Allocator, path: []const u8) !*Reading {
        const r = try gpa.create(Reading);
        errdefer gpa.destroy(r);
        r.* = .{ .path = undefined, .arena = .init(gpa) };
        errdefer r.arena.deinit();
        r.path = try r.arena.allocator().dupeSentinel(u8, path, 0);
        r.thread = try std.Thread.spawn(.{}, run, .{r});
        return r;
    }

    fn run(r: *Reading) void {
        r.rows = read(r.arena.allocator(), r.path);
        r.done.store(true, .release);
        c.fc_wake();
    }

    /// Waits for it to end.
    pub fn destroy(r: *Reading, gpa: Allocator) void {
        if (r.thread) |t| t.join();
        r.arena.deinit();
        gpa.destroy(r);
    }
};

fn expectValue(want: []const u8, set: c_int, tag: u32, kind: u32, count: u32, big: bool, bytes: []const u8) !void {
    const t: c.FcRawTag = .{ .set = set, .directory = 0, .tag = tag, .type = kind, .count = count, .big_endian = big, .bytes = bytes.ptr, .size = bytes.len };
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try Value.of(&t).write(&out.writer, set, tag);
    try std.testing.expectEqualStrings(want, out.written());
}

test "values are written for people" {
    const exif = c.FC_TAGS_EXIF;
    try expectValue("1/50 s", exif, 0x829a, 5, 1, false, &.{ 1, 0, 0, 0, 50, 0, 0, 0 });
    try expectValue("2 s", exif, 0x829a, 5, 1, true, &.{ 0, 0, 0, 2, 0, 0, 0, 1 });
    try expectValue("0.4 s", exif, 0x829a, 5, 1, true, &.{ 0, 0, 0, 2, 0, 0, 0, 5 });
    try expectValue("f/6.8", exif, 0x829d, 5, 1, true, &.{ 0, 0, 0, 68, 0, 0, 0, 10 });
    try expectValue("-0.5 EV", exif, 0x9204, 10, 1, true, &.{ 0xff, 0xff, 0xff, 0xff, 0, 0, 0, 2 });
    try expectValue("Aperture priority (3)", exif, 0x8822, 3, 1, false, &.{ 3, 0 });
    try expectValue("77", exif, 0x8822, 3, 1, false, &.{ 77, 0 });
    try expectValue("0/0", exif, 0x920a, 5, 1, false, &@as([8]u8, @splat(0)));
    try expectValue("0230", exif, 0x9000, 7, 4, false, "0230");
    try expectValue("00 ff", exif, 0x9999, 7, 2, false, &.{ 0, 0xff });
    try expectValue("Hasselblad", exif, 271, 2, 12, false, "Hasselblad \x00");
    try expectValue("J\u{f6}rg", exif, 315, 2, 5, false, "J\xf6rg\x00");
    try expectValue("1 2 … (9 values)", exif, 0x9999, 3, 9, false, &.{ 1, 0, 2, 0 });
    try expectValue("", exif, 271, 2, 0, false, "");
    try expectValue("52° 30′ 1.5″", c.FC_TAGS_GPS, 2, 5, 3, true, &.{ 0, 0, 0, 52, 0, 0, 0, 1, 0, 0, 0, 30, 0, 0, 0, 1, 0, 0, 0, 15, 0, 0, 0, 10 });
    // In maker notes the numbers are someone else's.
    try expectValue("3", c.FC_TAGS_MAKER, 0x8822, 3, 1, false, &.{ 3, 0 });
}

test "each tag has one name" {
    for ([_][]const Named{ &names, &gps_names }) |list| for (list[1..], list[0 .. list.len - 1]) |a, b| try std.testing.expect(a[0] > b[0]);
}

test "tags and XMP are read from a file, once each" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const packet = "<x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description rdf:about='' xmlns:xmp='http://ns.adobe.com/xap/1.0/' xmp:Rating='4'><xmp:Label>a &amp; b</xmp:Label><xmp:Bag><rdf:Bag><rdf:li>one</rdf:li><rdf:li xmp:What='two'/></rdf:Bag></xmp:Bag></rdf:Description></rdf:RDF></x:xmpmeta>";
    const tags = [_][4]u32{
        .{ 256, 4, 1, 16 },
        .{ 257, 4, 1, 16 },
        .{ 271, 2, 4, 0x00_63_62_61 }, // abc
        .{ 274, 3, 1, 6 },
        .{ 700, 1, packet.len, 8 + 2 + 6 * 12 + 4 },
        .{ 60000, 3, 1, 7 },
    };
    var file: [8 + 2 + tags.len * 12 + 4 + packet.len]u8 = @splat(0);
    @memcpy(file[0..8], "II\x2a\x00\x08\x00\x00\x00");
    file[8] = tags.len;
    for (tags, 0..) |t, i| {
        const at = file[10 + i * 12 ..][0..12];
        std.mem.writeInt(u16, at[0..2], @intCast(t[0]), .little);
        std.mem.writeInt(u16, at[2..4], @intCast(t[1]), .little);
        std.mem.writeInt(u32, at[4..8], t[2], .little);
        std.mem.writeInt(u32, at[8..12], t[3], .little);
    }
    @memcpy(file[file.len - packet.len ..], packet);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.tif", .data = &file });
    var buf: [4096]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&buf, ".zig-cache/tmp/{s}/a.tif", .{tmp.sub_path}, 0);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const rows = try read(arena.allocator(), path);
    for ([_][3][]const u8{
        .{ "Directory 1", "ImageWidth", "16" },
        .{ "Directory 1", "Make", "abc" },
        .{ "Directory 1", "Orientation", "Turn 90° right (6)" },
        .{ "Directory 1", "0xea60", "7" },
        .{ "XMP", "xmp:Rating", "4" },
        .{ "XMP", "xmp:Label", "a & b" },
        .{ "XMP", "xmp:Bag[1]", "one" },
        .{ "XMP", "xmp:Bag[2]/xmp:What", "two" },
    }) |want| {
        var n: usize = 0;
        for (rows) |r| if (std.mem.eql(u8, r.group, want[0]) and std.mem.eql(u8, r.name, want[1])) {
            try std.testing.expectEqualStrings(want[2], r.value);
            n += 1;
        };
        if (n != 1) std.debug.print("{s} · {s} is there {d} times\n", .{ want[0], want[1], n });
        try std.testing.expectEqual(1, n);
    }
    try std.testing.expectError(error.Unreadable, read(arena.allocator(), "/nowhere.dng"));
}
