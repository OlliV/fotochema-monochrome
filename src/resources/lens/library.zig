//! Index of the lens profiles on this Mac, and matching them to a RAW.
const std = @import("std");
const lcp = @import("lcp.zig");
const natural = @import("../../core/natural.zig");

/// Whose folder a profile is in: the app's own, one added in Settings › Paths, or
/// one of Adobe's, where the user or the installer put it.
pub const Origin = enum { own, extra, user, builtin };

pub const Folder = struct { path: []const u8, origin: Origin };

pub const Item = struct {
    path: []const u8,
    origin: Origin,
    /// Its folder, and how many are looked in before that.
    folder: []const u8 = "",
    place: usize = 0,
    header: lcp.Header,

    /// The profile's own name. For showing it, see `label`.
    pub fn title(i: *const Item) []const u8 {
        return if (i.header.name.len > 0) i.header.name else std.fs.path.stem(i.path);
    }

    /// What the lens is called, rather than the profile.
    pub fn lensName(i: *const Item) []const u8 {
        return i.header.lensName();
    }
};

/// A profile's name as it is shown, with the lens first: "Adobe (XCD 45P) v2"
/// becomes "XCD 45P v2 (Adobe)". Only for the makers that name them like that,
/// as in a name that somebody typed the brackets can mean anything.
pub fn label(buf: *[256]u8, name: []const u8) []const u8 {
    for ([_][]const u8{ "Adobe", "Phocus" }) |source| {
        if (!std.mem.startsWith(u8, name, source)) continue;
        const rest = name[source.len..];
        if (!std.mem.startsWith(u8, rest, " (")) continue;
        // The lens can have brackets of its own.
        const end = std.mem.findScalarLast(u8, rest, ')') orelse continue;
        if (end <= 2) continue;
        return std.fmt.bufPrint(buf, "{s}{s} ({s})", .{ rest[2..end], rest[end + 1 ..], source }) catch name;
    }
    return name;
}

const adobe = "/Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0";
/// Used when Camera Raw's shared folder is missing; it has the same contents.
const lightroom = "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app/Contents/Resources/LensProfiles/1.0";

/// Where the user can put profiles for this app alone.
pub const own = "/Library/Application Support/Fotochema Monochrome/Lens Profiles";

/// Where to look, in that order: what an earlier one has for a lens wins. `extra`
/// has one folder per line.
pub fn folders(arena: std.mem.Allocator, io: std.Io, home: []const u8, extra: []const u8) ![]const Folder {
    var out: std.ArrayList(Folder) = .empty;
    try out.append(arena, .{ .path = try std.mem.concat(arena, u8, &.{ home, own }), .origin = .own });
    var it = std.mem.tokenizeScalar(u8, extra, '\n');
    while (it.next()) |path| try out.append(arena, .{ .path = path, .origin = .extra });
    try out.append(arena, .{ .path = try std.mem.concat(arena, u8, &.{ home, adobe }), .origin = .user });
    const shared = if (std.Io.Dir.cwd().access(io, adobe, .{})) true else |_| false;
    const inside = if (std.Io.Dir.cwd().access(io, lightroom, .{})) true else |_| false;
    try out.append(arena, .{ .path = if (!shared and inside) lightroom else adobe, .origin = .builtin });
    return out.items;
}

pub const Library = struct {
    arena: std.heap.ArenaAllocator,
    items: []Item = &.{},
    /// The first of the extra folders that could not be opened.
    missing: ?[]const u8 = null,

    /// Reads the start of every profile. Takes a moment; runs on a worker.
    pub fn scan(gpa: std.mem.Allocator, io: std.Io, home: []const u8, extra: []const u8) !*Library {
        const l = try gpa.create(Library);
        l.* = .{ .arena = .init(gpa) };
        errdefer l.destroy();
        const arena = l.arena.allocator();
        var items: std.ArrayList(Item) = .empty;
        for (try folders(arena, io, home, try arena.dupe(u8, extra)), 0..) |folder, place| {
            const there = try addFolder(arena, io, &items, folder, place);
            if (!there and folder.origin == .extra and l.missing == null) l.missing = folder.path;
        }
        std.mem.sort(Item, items.items, {}, before);
        l.items = items.items;
        return l;
    }

    pub fn destroy(l: *Library) void {
        const gpa = l.arena.child_allocator;
        l.arena.deinit();
        gpa.destroy(l);
    }

    /// By folder, and then by name, with those Adobe's software installs by make first.
    fn before(_: void, a: Item, b: Item) bool {
        if (a.place != b.place) return a.place < b.place;
        if (a.origin == .builtin) switch (std.ascii.orderIgnoreCase(a.header.make, b.header.make)) {
            .lt => return true,
            .gt => return false,
            .eq => {},
        };
        return natural.less(a.title(), b.title());
    }

    fn addFolder(arena: std.mem.Allocator, io: std.Io, items: *std.ArrayList(Item), folder: Folder, place: usize) !bool {
        var dir = std.Io.Dir.cwd().openDir(io, folder.path, .{ .iterate = true }) catch return false;
        defer dir.close(io);
        var walker = try dir.walk(arena);
        defer walker.deinit();
        const buffer = try arena.alloc(u8, 16 * 1024);
        while (walker.next(io) catch null) |entry| {
            if (!std.ascii.endsWithIgnoreCase(entry.basename, ".lcp") or entry.basename[0] == '.') continue;
            const start = entry.dir.readFile(io, entry.basename, buffer) catch continue;
            const header = lcp.readHeader(arena, start) catch continue;
            if (!header.raw or header.fisheye) continue;
            try items.append(arena, .{
                .path = try std.fs.path.join(arena, &.{ folder.path, entry.path }),
                .origin = folder.origin,
                .folder = folder.path,
                .place = place,
                .header = header,
            });
        }
        return true;
    }

    /// The profile for the lens a RAW names, or null. The folder that
    /// is looked in first wins, and of several versions in it the last one.
    pub fn match(l: *const Library, make: []const u8, lens: []const u8) ?*const Item {
        if (l.matchExactly(make, lens)) |item| return item;
        if (sameMake(make, "Nikon")) return l.matchSpec(make, lens);
        if (!sameMake(make, "Hasselblad")) return null;
        var buf: [128]u8 = undefined;
        return l.matchExactly(make, withoutPosition(&buf, lens));
    }

    fn matchExactly(l: *const Library, make: []const u8, lens: []const u8) ?*const Item {
        var buf: [128]u8 = undefined;
        const want = key(&buf, make, lens);
        if (want.len < 3) return null;
        var best: ?*const Item = null;
        for (l.items) |*item| {
            if (!sameMake(item.header.make, make) or !names(item, make, want)) continue;
            if (best) |b| if (item.place > b.place) continue;
            best = item;
        }
        return best;
    }

    /// For a Nikon lens that the file names by little more than what it is, as in "85mm f/1.4G",
    /// which Adobe calls "Nikon AF-S NIKKOR 85mm f/1.4G". Null if it could be several lenses, such
    /// as the two 35mm f/1.8G, as the wrong profile is worse than none.
    fn matchSpec(l: *const Library, make: []const u8, lens: []const u8) ?*const Item {
        const want = Spec.of(lens) orelse return null;
        var best: ?*const Item = null;
        var several = false;
        for (l.items) |*item| {
            if (!sameMake(item.header.make, make)) continue;
            const name = item.lensName();
            const spec = Spec.of(name) orelse continue;
            if (!std.meta.eql(want.numbers, spec.numbers) or want.letter != spec.letter) continue;
            // A converter changes the lens, so it has to be in both or in neither.
            if ((std.mem.findScalar(u8, name, '+') == null) != (std.mem.findScalar(u8, lens, '+') == null)) continue;
            if (!hasWords(name, want.before) or !hasWords(name, want.after)) continue;
            if (best) |b| {
                if (item.place > b.place) continue;
                if (item.place < b.place) several = false else if (!std.ascii.eqlIgnoreCase(b.lensName(), name)) several = true;
            }
            best = item;
        }
        return if (several) null else best;
    }

    fn names(item: *const Item, make: []const u8, want: []const u8) bool {
        var buf: [128]u8 = undefined;
        if (std.mem.eql(u8, want, key(&buf, make, item.header.lens))) return true;
        if (std.mem.eql(u8, want, key(&buf, make, item.header.pretty))) return true;
        for (item.header.alternates) |name| if (std.mem.eql(u8, want, key(&buf, make, name))) return true;
        return false;
    }

    /// "NIKON CORPORATION" and "Nikon" are the same make.
    fn sameMake(a: []const u8, b: []const u8) bool {
        return std.ascii.eqlIgnoreCase(firstWord(a), firstWord(b));
    }
    fn firstWord(s: []const u8) []const u8 {
        return s[0 .. std.mem.findScalar(u8, s, ' ') orelse s.len];
    }
};

/// What a lens is, from the middle of its name: "85mm f/1.4G". The letter is Nikon's for the
/// generation, and often all that tells an old lens from a new one.
const Spec = struct {
    /// Shortest and longest focal length, and the largest aperture at each.
    numbers: [4]f32,
    letter: u8,
    before: []const u8,
    after: []const u8,

    fn of(name: []const u8) ?Spec {
        const mm = std.mem.find(u8, name, "mm") orelse return null;
        const end = std.mem.trimEnd(u8, name[0..mm], " ").len;
        var start = end;
        while (start > 0 and inRange(name[start - 1])) start -= 1;
        const focal = range(name[start..end]) orelse return null;

        var i = mm + 2;
        while (i < name.len and name[i] == ' ') i += 1;
        if (i == name.len or std.ascii.toLower(name[i]) != 'f') return null;
        i += 1;
        if (i < name.len and name[i] == '/') i += 1;
        const from = i;
        while (i < name.len and inRange(name[i])) i += 1;
        const stop = range(name[from..i]) orelse return null;
        if (i == name.len or !std.ascii.isAlphabetic(name[i])) return null;
        if (i + 1 < name.len and name[i + 1] != ' ') return null;
        return .{
            .numbers = focal ++ stop,
            .letter = std.ascii.toUpper(name[i]),
            .before = name[0..start],
            .after = name[i + 1 ..],
        };
    }

    fn inRange(ch: u8) bool {
        return std.ascii.isDigit(ch) or ch == '.' or ch == '-';
    }

    fn range(s: []const u8) ?[2]f32 {
        const dash = std.mem.findScalar(u8, s, '-') orelse s.len;
        const a = std.fmt.parseFloat(f32, s[0..dash]) catch return null;
        if (dash == s.len) return .{ a, a };
        return .{ a, std.fmt.parseFloat(f32, s[dash + 1 ..]) catch return null };
    }
};

fn hasWords(name: []const u8, words: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, words, ' ');
    next: while (it.next()) |word| {
        var in = std.mem.tokenizeScalar(u8, name, ' ');
        while (in.next()) |w| if (std.ascii.eqlIgnoreCase(w, word)) continue :next;
        return false;
    }
    return true;
}

/// Hasselblad's zooms say where they stood, as in "HC 50-110@50", but have one
/// profile for all of it. A converter after that stays, as it has profiles of
/// its own.
fn withoutPosition(buf: *[128]u8, lens: []const u8) []const u8 {
    const at = std.mem.findScalar(u8, lens, '@') orelse return lens;
    var end = at + 1;
    while (end < lens.len and (std.ascii.isDigit(lens[end]) or lens[end] == '.')) end += 1;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ lens[0..at], lens[end..] }) catch lens;
}

/// Reduces the spellings of a lens name to one: "XCD 45P" in a RAW is
/// "Hasselblad XCD 4/45P" in Adobe's profile. Drops the make, the maximum
/// aperture in front of a slash, "mm", case and punctuation.
fn key(buf: *[128]u8, make: []const u8, name: []const u8) []const u8 {
    var s = std.mem.trim(u8, name, " ");
    const brand = Library.firstWord(make);
    if (brand.len > 0 and std.ascii.startsWithIgnoreCase(s, brand)) s = s[brand.len..];
    var n: usize = 0;
    var number_start: usize = 0; // where the current run like "3,5-4,5" began
    for (s, 0..) |ch, i| {
        const numeric = std.ascii.isDigit(ch) or ((ch == '.' or ch == ',' or ch == '-') and n > number_start);
        if (ch == '/') {
            if (i > 0 and std.ascii.isDigit(s[i - 1])) n = number_start;
            continue;
        }
        if (!numeric) number_start = n;
        const unit = (ch == 'm' or ch == 'M') and i > 0 and
            (std.ascii.isDigit(s[i - 1]) and i + 1 < s.len and (s[i + 1] | 32) == 'm' or
                i > 1 and (s[i - 1] | 32) == 'm' and std.ascii.isDigit(s[i - 2]));
        if (unit or !(std.ascii.isAlphanumeric(ch) or ch == '+' or ch == '-')) continue;
        if (n == buf.len) break;
        buf[n] = std.ascii.toLower(ch);
        n += 1;
        if (!numeric) number_start = n;
    }
    return buf[0..n];
}

// ---------------------------------------------------------------- tests

test "spellings of a lens reduce to one" {
    var a: [128]u8 = undefined;
    const hb = "Hasselblad";
    const cases = [_][2][]const u8{
        .{ "XCD 45P", "Hasselblad XCD 4/45P" },
        .{ "XCD 45", "Hasselblad XCD 3,5/45mm" },
        .{ "XCD 35-75", "Hasselblad XCD 3,5-4,5/35-75mm" },
        .{ "HC 80+0.8x", "Hasselblad HC 2,8/80 + 0,8x" },
    };
    for (cases) |pair| {
        var b: [128]u8 = undefined;
        try std.testing.expectEqualStrings(key(&a, hb, pair[0]), key(&b, hb, pair[1]));
    }
    var b: [128]u8 = undefined;
    try std.testing.expect(!std.mem.eql(u8, key(&a, hb, "XCD 45P"), key(&b, hb, "XCD 45")));
}

test "labels start with the lens" {
    const cases = [_][2][]const u8{
        .{ "Adobe (Canon EF 35mm f/2 IS USM)", "Canon EF 35mm f/2 IS USM (Adobe)" },
        .{ "Adobe (Hasselblad XCD 2,5/90V) v2", "Hasselblad XCD 2,5/90V v2 (Adobe)" },
        .{ "Adobe (Apple iPad Pro (11-inch) (4th generation) back camera)", "Apple iPad Pro (11-inch) (4th generation) back camera (Adobe)" },
        .{ "Phocus (CF 120) f8", "CF 120 f8 (Phocus)" },
        .{ "HERO5 Black - Wide FOV", "HERO5 Black - Wide FOV" },
        .{ "My lens (second try)", "My lens (second try)" },
        .{ "Adobe ()", "Adobe ()" },
        .{ "Adobe (", "Adobe (" },
        .{ "", "" },
    };
    var buf: [256]u8 = undefined;
    for (cases) |pair| try std.testing.expectEqualStrings(pair[1], label(&buf, pair[0]));
    const lens: [300]u8 = @splat('x');
    const long = "Adobe (" ++ lens ++ ")";
    try std.testing.expectEqualStrings(long, label(&buf, long));
}

test "the first folder wins, then the newest version" {
    var items = [_]Item{
        .{ .path = "1", .origin = .builtin, .header = .{ .make = "Hasselblad", .lens = "XCD 45", .name = "a" } },
        .{ .path = "2", .origin = .builtin, .header = .{ .make = "Hasselblad", .lens = "XCD 45", .name = "a v2" } },
        .{ .path = "3", .origin = .builtin, .header = .{ .make = "Canon", .lens = "XCD 45" } },
    };
    var l: Library = .{ .arena = .init(std.testing.allocator), .items = &items };
    try std.testing.expectEqualStrings("2", l.match("Hasselblad", "XCD 45").?.path);
    items[1].place = 1;
    try std.testing.expectEqualStrings("1", l.match("Hasselblad", "XCD 45").?.path);
    try std.testing.expectEqual(null, l.match("Hasselblad", "XCD 90"));
    try std.testing.expectEqual(null, l.match("Hasselblad", ""));
}

test "extra folders come after the app's own and before Adobe's" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const list = try folders(arena.allocator(), std.testing.io, "/home", "/b\n/a\n");
    try std.testing.expectEqual(5, list.len);
    for (list, [_]Origin{ .own, .extra, .extra, .user, .builtin }) |f, origin| try std.testing.expectEqual(origin, f.origin);
    try std.testing.expectEqualStrings("/home" ++ own, list[0].path);
    try std.testing.expectEqualStrings("/b", list[1].path);
    try std.testing.expectEqualStrings("/a", list[2].path);
}

test "a zoom is found wherever it stood" {
    var items = [_]Item{
        .{ .path = "zoom", .origin = .builtin, .header = .{ .make = "Hasselblad", .lens = "HC 50-110" } },
        .{ .path = "converter", .origin = .builtin, .header = .{ .make = "Hasselblad", .lens = "HC 50-110+0.8x" } },
        .{ .path = "at 60", .origin = .builtin, .header = .{ .make = "Hasselblad", .lens = "FE 60-120 @60" } },
    };
    const l: Library = .{ .arena = .init(std.testing.allocator), .items = &items };
    for ([_][]const u8{ "HC 50-110", "HC 50-110@50", "HC 50-110@110" }) |name| try std.testing.expectEqualStrings("zoom", l.match("Hasselblad", name).?.path);
    try std.testing.expectEqualStrings("converter", l.match("Hasselblad", "HC 50-110@75+0.8x").?.path);
    try std.testing.expectEqualStrings("at 60", l.match("Hasselblad", "FE 60-120 @60").?.path);
    try std.testing.expectEqual(null, l.match("Hasselblad", "FE 60-120 @80"));
    try std.testing.expectEqual(null, l.match("Canon", "HC 50-110@50"));
    try std.testing.expectEqual(null, l.match("Hasselblad", "@50"));
}

test "a Nikon lens is found by what it is, if only one is that" {
    const make = "NIKON CORPORATION";
    const names = [_][2][]const u8{
        .{ "85.0 mm f/1.4", "Nikon AF NIKKOR 85mm f/1.4D IF" },
        .{ "85.0 mm f/1.4", "Nikon AF-S NIKKOR 85mm f/1.4G" },
        .{ "35.0 mm f/1.8", "Nikon AF-S DX NIKKOR 35mm f/1.8G" },
        .{ "35.0 mm f/1.8", "Nikon AF-S NIKKOR 35mm f/1.8G ED" },
        .{ "400.0 mm f/2.8", "Nikon AF-S NIKKOR 400mm f2.8E FL ED VR" },
        .{ "18.0-105.0 mm f/3.5-5.6", "Nikon AF-S DX NIKKOR 18-105mm f/3.5-5.6G ED VR" },
        .{ "500.0 mm f/5.6", "Nikon AF-S NIKKOR 500mm f/5.6E PF ED VR" },
        .{ "500.0 mm f/5.6", "Nikon AF-S NIKKOR 500mm f/5.6E PF ED VR + 1.4x" },
        .{ "85.0 mm f/1.4", "Nikon AF-S NIKKOR 85mm f/1.4G" },
    };
    var items: [names.len]Item = undefined;
    for (&items, names) |*item, n| item.* = .{ .path = n[1], .origin = .builtin, .header = .{ .make = make, .lens = n[0], .pretty = n[1] } };
    var l: Library = .{ .arena = .init(std.testing.allocator), .items = &items };

    const found = [_]struct { []const u8, ?usize }{
        .{ "85mm f/1.4G", 8 }, // the newest of two versions
        .{ "85mm f/1.4D", 0 },
        .{ "85mm f/1.4E", null },
        .{ "85mm f/1.8G", null },
        .{ "35mm f/1.8G", null }, // two lenses
        .{ "DX 35mm f/1.8G", 2 },
        .{ "VR 400mm f/2.8E", 4 },
        .{ "VR 85mm f/1.4G", null },
        .{ "18-105mm f/3.5-5.6G", 5 },
        .{ "500mm f/5.6E", 6 },
        .{ "85mm", null },
        .{ "mm f/", null },
        .{ "-mm f/-G", null },
    };
    for (found) |f| try std.testing.expectEqual(if (f[1]) |i| &items[i] else null, l.match(make, f[0]));
    try std.testing.expectEqual(null, l.match("Canon", "85mm f/1.4G"));

    // What is in a folder that is looked in first wins, also over several behind it.
    for (items[0..8]) |*item| item.place = 1;
    items[8].header.pretty = "Nikon 35mm f/1.8G";
    try std.testing.expectEqual(&items[8], l.match(make, "35mm f/1.8G"));
}
