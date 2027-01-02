//! Where exported files go and what they are called: a folder, an optional
//! subfolder in it, and a file name made from a pattern such as
//! `{name}-{seq:3}`.
const std = @import("std");
const c = @import("c");
const listing = @import("../../app/browser/listing.zig");
const sidecar = @import("../../document/sidecar.zig");
const Metadata = @import("../../resources/metadata/metadata.zig").Metadata;

pub const Place = enum(c_int) {
    /// Asked for after the options.
    later = 0,
    /// The folder of the RAW.
    beside = 1,
    /// One folder, kept with the options.
    folder = 2,
};

/// What to do when a file of that name is already there.
pub const Existing = enum(c_int) {
    /// Add a number to the new one.
    number = 0,
    replace = 1,
    skip = 2,
    /// One of the above, asked for when it happens.
    ask = 3,
};

/// What a name can be made from.
pub const Picture = struct {
    /// Of the RAW.
    path: []const u8,
    info: ?*const Metadata = null,
    /// Of the version exported, and how many there are.
    version: u32 = 1,
    versions: usize = 1,
    /// Its place among the pictures exported together, from 1.
    seq: usize = 1,
};

pub const Token = struct { name: [:0]const u8, what: [:0]const u8 };

/// In the order the export dialog offers them.
pub const tokens = [_]Token{
    .{ .name = "name", .what = "File name of the RAW" },
    .{ .name = "folder", .what = "Folder of the RAW" },
    .{ .name = "seq", .what = "Number in this export (1)" },
    .{ .name = "seq:3", .what = "Number in this export (001)" },
    .{ .name = "version", .what = "Version number" },
    .{ .name = "date", .what = "Date taken" },
    .{ .name = "year", .what = "Year taken" },
    .{ .name = "film", .what = "Film" },
    .{ .name = "camera", .what = "Camera" },
    .{ .name = "frame", .what = "Frame on the film" },
    .{ .name = "developer", .what = "Developer" },
    .{ .name = "title", .what = "Title" },
};

pub const default_pattern = "{name}";
/// Leaves room for an extension and a number.
const longest = 200;

pub const Problem = union(enum) {
    unknown: []const u8,
    unclosed,
};

/// What is wrong with a pattern, if anything.
pub fn check(pattern: []const u8) ?Problem {
    var it: Parts = .{ .text = pattern };
    while (it.next()) |part| switch (part) {
        .text => {},
        .token => |t| if (find(t) == null) return .{ .unknown = t },
        .unclosed => return .unclosed,
    };
    return null;
}

/// Says what `check` found, for people.
pub fn describe(buf: []u8, p: Problem) []const u8 {
    return switch (p) {
        .unknown => |t| std.fmt.bufPrint(buf, "There is no {{{s}}}", .{t}) catch "Unknown name in braces",
        .unclosed => "A { has no }",
    };
}

/// The file name for `p`, without extension. Names that come out empty are
/// replaced by the RAW's. A picture with several versions gets its number,
/// if the pattern doesn't say where to put it.
pub fn fileName(buf: []u8, pattern: []const u8, p: Picture) ![]const u8 {
    var out: Out = .{ .buf = buf[0..@min(buf.len, longest)] };
    var it: Parts = .{ .text = pattern };
    var has_version = false;
    // Separators after a value that came out empty are left out, so that
    // `{film}_{seq}` without a film doesn't begin with `_`.
    var skip_separators = true;
    while (it.next()) |part| switch (part) {
        .text => |t| {
            const last = out.slice();
            const drop = skip_separators and (last.len == 0 or isSeparator(last[last.len - 1]));
            out.safe(if (drop) std.mem.trimStart(u8, t, separators) else t);
            skip_separators = false;
        },
        .token => |t| {
            const which = find(t) orelse return error.BadPattern;
            if (which.kind == .version) has_version = true;
            const before = out.len;
            value(&out, which, p);
            skip_separators = out.len == before;
        },
        .unclosed => return error.BadPattern,
    };
    if (!has_version and p.versions > 1) {
        var v: [16]u8 = undefined;
        out.append(std.fmt.bufPrint(&v, "-v{d}", .{p.version}) catch unreachable);
    }
    var name = std.mem.trim(u8, out.slice(), separators);
    // Hidden, or taken for a folder of its own.
    while (name.len > 0 and name[0] == '.') name = name[1..];
    if (name.len == 0) {
        out = .{ .buf = out.buf };
        out.safe(stem(p.path));
        name = out.slice();
    }
    // Not cut off in the middle of a character.
    if (out.full) {
        var end = name.len;
        while (end > 0 and name[end - 1] & 0xc0 == 0x80) end -= 1;
        if (end > 0 and name[end - 1] & 0xc0 == 0xc0) end -= 1;
        // A whole character after all.
        if (end < name.len and std.unicode.utf8ValidateSlice(name[end..])) end = name.len;
        name = std.mem.trimEnd(u8, name[0..end], separators);
    }
    return name;
}

/// Gives up quietly when full.
const Out = struct {
    buf: []u8,
    len: usize = 0,
    full: bool = false,

    fn slice(o: *const Out) []const u8 {
        return o.buf[0..o.len];
    }
    fn append(o: *Out, s: []const u8) void {
        for (s) |ch| o.byte(ch);
    }
    /// Without what can't be in a file name, or would make it a path.
    fn safe(o: *Out, s: []const u8) void {
        for (s) |ch| o.byte(if (ch < 32 or ch == '/' or ch == ':' or ch == 127) '-' else ch);
    }
    fn byte(o: *Out, ch: u8) void {
        if (o.len == o.buf.len) {
            o.full = true;
            return;
        }
        o.buf[o.len] = ch;
        o.len += 1;
    }
};

/// The folder exports go to. `chosen` is the one asked for afterwards, if it
/// was asked for. Not made here.
pub fn folder(buf: []u8, place: Place, kept: []const u8, subfolder: ?[]const u8, raw: []const u8, chosen: []const u8) ![]const u8 {
    const base = switch (place) {
        .later => chosen,
        .beside => std.fs.path.dirname(raw) orelse ".",
        .folder => kept,
    };
    if (base.len == 0) return error.NoFolder;
    var w: std.Io.Writer = .fixed(buf);
    try w.writeAll(std.mem.trimEnd(u8, base, "/"));
    if (w.end == 0) try w.writeByte('/');
    if (subfolder) |sub| {
        var parts = std.mem.tokenizeScalar(u8, sub, '/');
        while (parts.next()) |part| {
            const t = std.mem.trim(u8, part, " ");
            if (t.len == 0 or std.mem.eql(u8, t, ".") or std.mem.eql(u8, t, "..")) continue;
            if (w.buffered()[w.end - 1] != '/') try w.writeByte('/');
            try writeSafe(&w, t);
        }
    }
    return w.buffered();
}

/// Paths given out so far, so that pictures exported together don't land on
/// the same file even when existing files are replaced.
pub const Taken = struct {
    gpa: std.mem.Allocator,
    paths: std.StringHashMapUnmanaged(void) = .empty,

    pub fn deinit(t: *Taken) void {
        var it = t.paths.keyIterator();
        while (it.next()) |k| t.gpa.free(k.*);
        t.paths.deinit(t.gpa);
    }
    fn has(t: *const Taken, path: []const u8) bool {
        return t.paths.contains(path);
    }
    fn add(t: *Taken, path: []const u8) !void {
        const copy = try t.gpa.dupe(u8, path);
        errdefer t.gpa.free(copy);
        try t.paths.put(t.gpa, copy, {});
    }
};

/// Whether the file at `path`, which is there, is a picture to edit rather than an
/// earlier export: one of `pictures`, one with edits or a rating, or a camera's RAW.
/// TIFFs may be either, and an export must never take the place of an original.
pub fn isOriginal(io: std.Io, path: [:0]const u8, pictures: []const [:0]const u8) bool {
    if (!listing.isRaw(path)) return false; // it can't be opened
    for (pictures) |p| if (listing.isRaw(p) and c.fc_same_file(path.ptr, p.ptr)) return true;
    var buf: [4096]u8 = undefined;
    const edits = std.fmt.bufPrint(&buf, "{s}" ++ sidecar.extension, .{path}) catch return true;
    if (std.Io.Dir.cwd().access(io, edits, .{})) return true else |e| if (e != error.FileNotFound) return true;
    // To look into one that is only in the cloud would download it.
    var modified: i64 = 0;
    var size: u64 = 0;
    var offline = false;
    if (c.fc_file_info(path.ptr, &modified, &size, &offline) and offline) return true;
    return c.fc_raw_in_tiff(path.ptr);
}

/// The file to write, or null if it is there and should be left alone.
/// `error.Exists` if that has to be asked; `buf` then holds its path. `pictures` are
/// those being exported. Originals are never replaced, nor is there anything to ask
/// about them: the new file gets a number.
pub fn destination(buf: []u8, io: std.Io, dir: []const u8, name: []const u8, extension: []const u8, existing: Existing, taken: ?*Taken, pictures: []const [:0]const u8) !?[:0]const u8 {
    for (1..10000) |n| {
        const path = if (n == 1)
            try std.fmt.bufPrintSentinel(buf, "{s}/{s}{s}", .{ std.mem.trimEnd(u8, dir, "/"), name, extension }, 0)
        else
            try std.fmt.bufPrintSentinel(buf, "{s}/{s}-{d}{s}", .{ std.mem.trimEnd(u8, dir, "/"), name, n, extension }, 0);
        if (taken) |t| if (t.has(path)) continue;
        const there = if (std.Io.Dir.cwd().access(io, path, .{})) true else |e| e != error.FileNotFound;
        if (there and existing == .skip) return null;
        if (there and existing == .number) continue;
        if (there and isOriginal(io, path, pictures)) continue;
        if (there and existing == .ask) return error.Exists;
        if (taken) |t| try t.add(path);
        return path;
    }
    return error.NoFreeName;
}

// ---- making names

const separators = "-_. ";
fn isSeparator(ch: u8) bool {
    return std.mem.findScalar(u8, separators, ch) != null;
}

const Kind = enum { name, folder, seq, version, date, year, film, camera, frame, developer, title };
const Which = struct { kind: Kind, digits: u8 = 0 };

fn find(token: []const u8) ?Which {
    const t = std.mem.trim(u8, token, " ");
    const colon = std.mem.findScalar(u8, t, ':');
    const word = t[0 .. colon orelse t.len];
    var lower: [16]u8 = undefined;
    if (word.len > lower.len) return null;
    const kind = std.meta.stringToEnum(Kind, std.ascii.lowerString(&lower, word)) orelse return null;
    if (colon) |at| {
        if (kind != .seq) return null;
        const digits = std.fmt.parseInt(u8, t[at + 1 ..], 10) catch return null;
        if (digits < 1 or digits > 6) return null;
        return .{ .kind = kind, .digits = digits };
    }
    return .{ .kind = kind };
}

fn value(out: *Out, which: Which, p: Picture) void {
    const info = p.info;
    switch (which.kind) {
        .name => out.safe(stem(p.path)),
        .folder => out.safe(std.fs.path.basename(std.fs.path.dirname(p.path) orelse "")),
        .seq => {
            var b: [24]u8 = undefined;
            out.append(std.fmt.bufPrint(&b, "{d:0>[1]}", .{ p.seq, which.digits }) catch unreachable);
        },
        .version => {
            var b: [16]u8 = undefined;
            out.append(std.fmt.bufPrint(&b, "{d}", .{p.version}) catch unreachable);
        },
        // Only the day: the time has colons, and is rarely wanted in a name.
        .date => if (info) |m| out.safe(m.date.slice()[0..@min(10, m.date.len)]),
        .year => if (info) |m| out.safe(m.date.slice()[0..@min(4, m.date.len)]),
        .film => if (info) |m| out.safe(m.film.slice()),
        .camera => if (info) |m| out.safe(m.camera.slice()),
        .frame => if (info) |m| out.safe(m.frame.slice()),
        .developer => if (info) |m| out.safe(m.developer.slice()),
        .title => if (info) |m| out.safe(m.title.slice()),
    }
}

fn stem(path: []const u8) []const u8 {
    return std.fs.path.stem(path);
}

/// Without what can't be in a folder name, or would make it a path.
fn writeSafe(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |ch| try w.writeByte(if (ch < 32 or ch == '/' or ch == ':' or ch == 127) '-' else ch);
}

const Parts = struct {
    text: []const u8,
    at: usize = 0,

    const Part = union(enum) { text: []const u8, token: []const u8, unclosed };

    fn next(it: *Parts) ?Part {
        if (it.at >= it.text.len) return null;
        const rest = it.text[it.at..];
        if (rest[0] == '{') {
            const close = std.mem.findScalar(u8, rest, '}') orelse {
                it.at = it.text.len;
                return .unclosed;
            };
            it.at += close + 1;
            return .{ .token = rest[1..close] };
        }
        const open = std.mem.findScalar(u8, rest, '{') orelse rest.len;
        it.at += open;
        return .{ .text = rest[0..open] };
    }
};

// ---- tests

fn expectName(want: []const u8, pattern: []const u8, p: Picture) !void {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings(want, try fileName(&buf, pattern, p));
}

test "names are made from the pattern" {
    var m: Metadata = .{};
    m.film = @TypeOf(m.film).from("HP5 Plus").?;
    m.date = @TypeOf(m.date).from("1998-10-12 14:05").?;
    m.title = @TypeOf(m.title).from("Pier: dusk").?;
    m.frame = @TypeOf(m.frame).from("12A").?;
    m.developer = @TypeOf(m.developer).from("Rodinal 1+50").?;
    const p: Picture = .{ .path = "/scans/Roll 12/B0002669.3FR", .info = &m, .seq = 7 };
    try expectName("B0002669", "{name}", p);
    try expectName("Roll 12_007", "{folder}_{seq:3}", p);
    try expectName("1998-10-12 HP5 Plus 7", "{date} {FILM} {seq}", p);
    try expectName("12A Rodinal 1+50", "{frame} {developer}", p);
    try expectName("1998 Pier- dusk", "{year} {title}", p);
    try expectName("print B0002669 v1", "print {name} v{version}", p);
}

test "empty values take their separator with them" {
    const p: Picture = .{ .path = "/scans/B0002669.3FR", .seq = 2 };
    try expectName("B0002669_2", "{name}_{film}_{seq}", p);
    try expectName("2", "{film}_{seq}", p);
    try expectName("B0002669", "{film}-{title}", p);
    try expectName("B0002669", "../.{film}", p);
}

test "several versions are told apart" {
    const p: Picture = .{ .path = "/scans/B0002669.3FR", .version = 3, .versions = 3 };
    try expectName("B0002669-v3", "{name}", p);
    try expectName("B0002669 (3)", "{name} ({version})", p);
}

test "names can't become paths or run on" {
    const p: Picture = .{ .path = "/scans/a.3FR" };
    try expectName("x-y-z", "x/y:z", p);
    var long_buf: [300]u8 = undefined;
    for (0..150) |i| @memcpy(long_buf[2 * i ..][0..2], "é");
    const long: []const u8 = &long_buf;
    var buf: [512]u8 = undefined;
    const name = try fileName(&buf, long, p);
    try std.testing.expect(name.len <= longest);
    try std.testing.expect(std.unicode.utf8ValidateSlice(name));
}

test "patterns are checked" {
    try std.testing.expectEqual(null, check("{name}-{seq:3} {Film}"));
    try std.testing.expectEqualStrings("nmae", check("{nmae}").?.unknown);
    try std.testing.expectEqualStrings("seq:9", check("{seq:9}").?.unknown);
    try std.testing.expectEqualStrings("date:2", check("{date:2}").?.unknown);
    try std.testing.expectEqual(Problem.unclosed, check("{name").?);
    for (tokens) |t| try std.testing.expect(find(t.name) != null);
}

test "folders and files are found and made" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var raw_buf: [256]u8 = undefined;
    const raw = try std.fmt.bufPrint(&raw_buf, "{s}/a.3FR", .{root});

    var buf: [512]u8 = undefined;
    const dir = try folder(&buf, .beside, "", "../out//", raw, "");
    try std.testing.expect(std.mem.endsWith(u8, dir, "/out"));
    try std.testing.expectEqualStrings("/k/a b/c", try folder(&buf, .folder, "/k", " a b /./c", raw, "/x"));
    try std.testing.expectError(error.NoFolder, folder(&buf, .folder, "", null, raw, ""));
    try std.testing.expectEqualStrings("/x", try folder(&buf, .later, "", null, raw, "/x/"));

    var dir_buf: [512]u8 = undefined;
    const out = try folder(&dir_buf, .beside, "", "out", raw, "");
    try std.Io.Dir.cwd().createDirPath(io, out);
    var path_buf: [600]u8 = undefined;
    const first = (try destination(&path_buf, io, out, "a", ".tif", .number, null, &.{})).?;
    try tmp.dir.writeFile(io, .{ .sub_path = "out/a.tif", .data = "" });
    try std.testing.expect(std.mem.endsWith(u8, (try destination(&path_buf, io, out, "a", ".tif", .number, null, &.{})).?, "/a-2.tif"));
    try std.testing.expectEqualStrings(first, (try destination(&path_buf, io, out, "a", ".tif", .replace, null, &.{})).?);
    try std.testing.expectEqual(null, try destination(&path_buf, io, out, "a", ".tif", .skip, null, &.{}));
    try std.testing.expect(std.mem.endsWith(u8, (try destination(&path_buf, io, out, "b", ".tif", .ask, null, &.{})).?, "/b.tif"));
    try std.testing.expectError(error.Exists, destination(&path_buf, io, out, "a", ".tif", .ask, null, &.{}));
    try std.testing.expect(std.mem.endsWith(u8, std.mem.sliceTo(&path_buf, 0), "/a.tif"));

    // Two of the same name in one export are kept apart, even when replacing.
    var taken: Taken = .{ .gpa = std.testing.allocator };
    defer taken.deinit();
    try std.testing.expect(std.mem.endsWith(u8, (try destination(&path_buf, io, out, "a", ".tif", .replace, &taken, &.{})).?, "/a.tif"));
    try std.testing.expect(std.mem.endsWith(u8, (try destination(&path_buf, io, out, "a", ".tif", .replace, &taken, &.{})).?, "/a-2.tif"));
    // Nor is there anything to ask about a file this export wrote itself.
    try std.testing.expect(std.mem.endsWith(u8, (try destination(&path_buf, io, out, "a", ".tif", .ask, &taken, &.{})).?, "/a-3.tif"));
}

test "originals are never replaced" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [512]u8 = undefined;
    const dir = try std.fmt.bufPrint(&dir_buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var buf: [600]u8 = undefined;
    for ([_][]const u8{ "open.tif", "edited.tif", "edited.tif.fcm", "export.tif" }) |n| try tmp.dir.writeFile(io, .{ .sub_path = n, .data = "" });
    // A camera's: big-endian, with a directory that only says color filters.
    try tmp.dir.writeFile(io, .{ .sub_path = "raw.tif", .data = "MM\x00\x2a\x00\x00\x00\x08\x00\x01\x01\x06\x00\x03\x00\x00\x00\x01\x80\x23\x00\x00\x00\x00\x00\x00" });
    try tmp.dir.symLink(io, "open.tif", "link.tif", .{});
    var open_buf: [600]u8 = undefined;
    // However it is spelled.
    const pictures = [_][:0]const u8{try std.fmt.bufPrintSentinel(&open_buf, "{s}/./link.tif", .{dir}, 0)};
    for ([_][]const u8{ "open", "edited", "raw" }) |name| {
        for ([_]Existing{ .replace, .ask, .number }) |existing| {
            const to = (try destination(&buf, io, dir, name, ".tif", existing, null, &pictures)).?;
            try std.testing.expect(std.mem.endsWith(u8, to, "-2.tif"));
        }
        try std.testing.expectEqual(null, try destination(&buf, io, dir, name, ".tif", .skip, null, &pictures));
    }
    try std.testing.expect(std.mem.endsWith(u8, (try destination(&buf, io, dir, "export", ".tif", .replace, null, &pictures)).?, "/export.tif"));
    try std.testing.expectError(error.Exists, destination(&buf, io, dir, "export", ".tif", .ask, null, &pictures));
}
