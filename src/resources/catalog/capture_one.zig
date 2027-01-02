//! Reads the catalogs and sessions of Capture One (`.cocatalogdb`, `.cosessiondb`): which
//! pictures are in one, and what was done to each, as far as the app can do the same.
//!
//! Each is an SQLite database; a catalog is in a folder of its own, `.cocatalog`. A picture
//! has one or more variants, and each of them three layers: what the picture came with, what
//! the user changed, and both together.
const std = @import("std");
const c = @import("c");
const Database = @import("sqlite.zig").Database;
const Rows = @import("sqlite.zig").Rows;
const types = @import("catalog.zig");
const Catalog = types.Catalog;
const Error = types.Error;
const Finder = @import("moved.zig").Finder;
const Look = types.Look;
const Curve = @import("../../pipeline/tone/curve.zig").Curve;
const Picture = types.Picture;

const question =
    \\select i.Z_PK, p.ZMACROOT, p.ZRELATIVEPATH, p.ZISRELATIVE, i.ZIMAGEFILENAME, i.ZFILE_SIZE, i.ZWIDTH, i.ZHEIGHT,
    \\  m.ZBASIC_RATING, m.ZCONTENT_DESCRIPTION, a.ZCROP, a.ZROTATION, b.ZROTATION, d.ZROTATION, a.ZWHITEBALANCE, d.ZWHITEBALANCE,
    \\  coalesce(b.ZGEOMETRYKEYSTONETILTX, 0) <> 0 or coalesce(b.ZGEOMETRYKEYSTONETILTY, 0) <> 0 or coalesce(b.ZFLIP, 0) <> 0,
    \\  b.ZEXPOSURE, b.ZCONTRAST, b.ZSHADOWRECOVERY, b.ZSATURATION, b.ZBWENABLED, b.ZLEVELSSHADOW, b.ZLEVELSHIGHLIGHT, b.ZGRADATIONCURVE,
    \\  coalesce(a.ZEXPOSURE, 0) <> 0 or coalesce(a.ZCONTRAST, 0) <> 0 or coalesce(a.ZBRIGHTNESS, 0) <> 0 or coalesce(a.ZSATURATION, 0) <> 0
    \\  or coalesce(a.ZHIGHLIGHTRECOVERY, 0) <> 0 or coalesce(a.ZSHADOWRECOVERY, 0) <> 0 or coalesce(a.ZWHITERECOVERY, 0) <> 0 or coalesce(a.ZBLACKRECOVERY, 0) <> 0
    \\  or a.ZLEVELSSHADOW <> d.ZLEVELSSHADOW or a.ZLEVELSHIGHLIGHT <> d.ZLEVELSHIGHLIGHT or a.ZGRADATIONCURVE <> d.ZGRADATIONCURVE or a.ZBWENABLED <> d.ZBWENABLED
    \\from ZVARIANT v
    \\join ZIMAGE i on i.Z_PK = v.ZIMAGE
    \\join ZPATHLOCATION p on p.Z_PK = i.ZIMAGELOCATION
    \\left join ZVARIANTLAYER a on a.Z_PK = v.ZADJUSTMENTLAYER
    \\left join ZVARIANTLAYER b on b.Z_PK = v.ZCOMBINEDSETTINGS
    \\left join ZVARIANTLAYER d on d.Z_PK = v.ZDEFAULTLAYER
    \\left join ZVARIANTMETADATA m on m.ZLAYER = b.Z_PK
    \\where coalesce(i.ZISTRASHED, 0) = 0
    \\order by i.Z_PK, v.Z_PK
;

/// Everything in the result is in `arena`. `wanted` says which files matter, by name. `home`
/// is never searched as a whole for pictures that were moved.
pub fn read(arena: std.mem.Allocator, io: std.Io, given: []const u8, wanted: *const fn ([]const u8) bool, home: []const u8) Error!Catalog {
    const path = try database(arena, io, given);
    if (try isOpen(arena, path)) return error.InUse;
    const db: Database = try .open(arena, path);
    defer db.close();
    const rows = try db.rows(question);
    defer rows.end();

    var pictures: std.ArrayList(Picture) = .empty;
    var finder: Finder = .{};
    var looks: std.ArrayList(Look) = .empty;
    var last: ?i64 = null;
    var skipping = false;
    while (try rows.next()) {
        const id = rows.integer(0) orelse continue;
        if (last == null or last.? != id) {
            if (last != null and !skipping) try finish(arena, &pictures, &looks);
            last = id;
            const name = rows.bytes(4);
            skipping = !wanted(name);
            if (skipping) continue;
            const root = if ((rows.integer(3) orelse 0) != 0) std.fs.path.dirname(path) orelse "." else if (rows.bytes(1).len > 0) rows.bytes(1) else "/";
            const folder = try std.fs.path.resolve(arena, &.{ root, std.mem.trimStart(u8, rows.bytes(2), "/") });
            try finder.folders.append(arena, folder);
            var pic: Picture = .{ .path = try std.fs.path.joinZ(arena, &.{ folder, name }), .looks = &.{} };
            var modified: i64 = 0;
            if (!c.fc_file_info(pic.path.ptr, &modified, &pic.size, &pic.offline)) {
                const size = rows.integer(5) orelse 0;
                try finder.lost(arena, pictures.items.len, if (size > 0) @intCast(size) else 0);
            }
            const text = std.mem.trim(u8, rows.bytes(9), " \t\r\n");
            pic.caption = try arena.dupe(u8, text);
            try pictures.append(arena, pic);
        } else if (skipping) continue;
        const pic = &pictures.items[pictures.items.len - 1];
        const stars = rows.number(8) orelse 0;
        // Each variant has its own there.
        pic.rating = @max(pic.rating, @as(u8, @intFromFloat(std.math.clamp(if (std.math.isFinite(stars)) stars else 0, 0, 5))));
        var look = lookOf(rows);
        if (looks.items.len > 0) look.name = try std.fmt.allocPrint(arena, "{d}", .{looks.items.len + 1});
        try looks.append(arena, look);
    }
    if (last != null and !skipping) try finish(arena, &pictures, &looks);
    return finder.finish(arena, io, &pictures, home);
}

fn finish(arena: std.mem.Allocator, pictures: *std.ArrayList(Picture), looks: *std.ArrayList(Look)) !void {
    pictures.items[pictures.items.len - 1].looks = try arena.dupe(Look, looks.items);
    looks.clearRetainingCapacity();
}

/// The file itself, also if the folder that Capture One shows as one was chosen.
fn database(arena: std.mem.Allocator, io: std.Io, given: []const u8) Error![]const u8 {
    const path = std.mem.trimEnd(u8, given, "/");
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return path;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        for ([_][]const u8{ ".cocatalogdb", ".cosessiondb" }) |end| {
            if (entry.name[0] != '.' and std.ascii.endsWithIgnoreCase(entry.name, end)) return std.fs.path.join(arena, &.{ path, entry.name });
        }
    }
    return error.Unreadable;
}

/// What was changed last is in other files while it is open.
fn isOpen(arena: std.mem.Allocator, path: []const u8) !bool {
    for ([_][]const u8{ "-wal", "-journal" }) |end| {
        var modified: i64 = 0;
        var size: u64 = 0;
        if (c.fc_file_info((try std.mem.concatWithSentinel(arena, u8, &.{ path, end }, 0)).ptr, &modified, &size, null) and size > 0) return true;
    }
    return false;
}

/// Of the variant in the row.
fn lookOf(rows: Rows) Look {
    var look: Look = .{ .width = rows.number(6) orelse 0, .height = rows.number(7) orelse 0, .transformed = (rows.integer(16) orelse 0) != 0 };
    const crop = numbers(4, rows.bytes(10));
    const usual = rows.number(13) orelse 0;
    const turned = if (rows.number(11)) |r| r != usual else false;
    if (crop != null and crop.?[2] > 0 and crop.?[3] > 0) {
        const v = crop.?;
        look.placement = .{ .rotation = rows.number(12) orelse usual, .area = .{ .x = v[0], .y = v[1], .width = v[2], .height = v[3] } };
    } else if (turned) look.placement = .{ .rotation = rows.number(11).? };
    const now = numbers(3, rows.bytes(14));
    const first = numbers(3, rows.bytes(15));
    if (now != null and first != null) look.gains = gains(now.?, first.?);
    look.rendering = .{
        .exposure = slider(rows, 17, 10),
        .tones = tones(slider(rows, 18, 100) / 100, slider(rows, 19, 100) / 100, .{ allChannels(rows.bytes(22), 0), allChannels(rows.bytes(23), 1) }, &drawn(rows.bytes(24))),
        .saturation = (1 + slider(rows, 20, 100) / 100) * usual_saturation - 1,
        .monochrome = (rows.integer(21) orelse 0) != 0,
        .changed = (rows.integer(25) orelse 0) != 0,
    };
    return look;
}

/// Its colors are a little stronger than what the same tones give here.
const usual_saturation = 1.15;

fn slider(rows: Rows, column: c_int, most: f64) f32 {
    const v = rows.number(column) orelse 0;
    return if (std.math.isFinite(v)) @floatCast(std.math.clamp(v, -most, most)) else 0;
}

/// What becomes of light when nothing is changed (*Auto*), and how much the sliders do to
/// it. Found with 41 pictures, by comparing the tones of what it had exported with those of
/// the same RAW here. They are from a Sony FX30 but one, which is from a Canon EOS R.
/// *Highlight*, *White* and *Black* made hardly any difference there.
const plain = plain: {
    const at = [_][2]f32{ .{ 0, 0 }, .{ 0.04, 0.016 }, .{ 0.08, 0.056 }, .{ 0.12, 0.118 }, .{ 0.16, 0.183 }, .{ 0.2, 0.25 }, .{ 0.28, 0.4 }, .{ 0.36, 0.562 }, .{ 0.44, 0.69 }, .{ 0.52, 0.792 }, .{ 0.6, 0.863 }, .{ 0.68, 0.903 }, .{ 0.76, 0.938 }, .{ 0.88, 0.977 }, .{ 1, 1 } };
    var curve: Curve = .{ .len = at.len };
    curve.points[0..at.len].* = at;
    break :plain curve;
};

fn tones(contrast: f32, shadows: f32, levels: [2]f32, curve: *const Curve) Curve {
    var out = plain;
    for (out.points[0..out.len]) |*p| {
        const y = p[1];
        var v = (y - levels[0]) / @max(0.05, levels[1] - levels[0]);
        v += contrast * 0.35 * (y - 0.5) * y * (1 - y) * 4;
        v += shadows * 0.25 * y * (1 - y) * (1 - y) * 4;
        p[1] = curve.eval(std.math.clamp(v, 0, 1));
    }
    return out;
}

/// The one for all channels together, after red, green and blue.
fn allChannels(text: []const u8, usual: f32) f32 {
    const all = numbers(4, text) orelse return usual;
    return @floatCast(std.math.clamp(all[3], 0, 1));
}

/// A curve as `x,y;x,y`. Straight if it is anything else.
fn drawn(text: []const u8) Curve {
    var out: Curve = .{};
    var it = std.mem.splitScalar(u8, text, ';');
    while (it.next()) |point| {
        const comma = std.mem.findScalar(u8, point, ',') orelse return .{};
        if (out.len == out.points.len) return .{};
        for (&out.points[out.len], [_][]const u8{ point[0..comma], point[comma + 1 ..] }) |*v, t| v.* = std.fmt.parseFloat(f32, t) catch return .{};
        out.len += 1;
    }
    return if (out.usable()) out else .{};
}

/// Against the first ones. Null if it is the same, or makes no sense.
fn gains(now: [3]f64, first: [3]f64) ?[2]f32 {
    for (now ++ first) |v| if (!(v > 0.01 and v < 100)) return null;
    const red = now[0] / now[1] / (first[0] / first[1]);
    const blue = now[2] / now[1] / (first[2] / first[1]);
    if (@abs(red - 1) < 1e-4 and @abs(blue - 1) < 1e-4) return null;
    return .{ @floatCast(red), @floatCast(blue) };
}

/// As many as that, with semicolons between them.
fn numbers(comptime n: usize, text: []const u8) ?[n]f64 {
    var out: [n]f64 = undefined;
    var it = std.mem.splitScalar(u8, text, ';');
    for (&out) |*v| {
        v.* = std.fmt.parseFloat(f64, it.next() orelse return null) catch return null;
        if (!std.math.isFinite(v.*)) return null;
    }
    return if (it.next() == null) out else null;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// As much of a catalog as is read.
const test_tables =
    \\create table ZPATHLOCATION (Z_PK integer primary key, ZMACROOT, ZRELATIVEPATH, ZISRELATIVE);
    \\create table ZIMAGE (Z_PK integer primary key, ZIMAGELOCATION, ZIMAGEFILENAME, ZFILE_SIZE, ZWIDTH, ZHEIGHT, ZISTRASHED);
    \\create table ZVARIANT (Z_PK integer primary key, ZIMAGE, ZADJUSTMENTLAYER, ZCOMBINEDSETTINGS, ZDEFAULTLAYER);
    \\create table ZVARIANTLAYER (Z_PK integer primary key, ZCROP, ZROTATION, ZWHITEBALANCE, ZGEOMETRYKEYSTONETILTX, ZGEOMETRYKEYSTONETILTY, ZFLIP,
    \\  ZEXPOSURE, ZCONTRAST, ZBRIGHTNESS, ZSATURATION, ZHIGHLIGHTRECOVERY, ZSHADOWRECOVERY, ZWHITERECOVERY, ZBLACKRECOVERY, ZBWENABLED, ZLEVELSSHADOW, ZLEVELSHIGHLIGHT, ZGRADATIONCURVE);
    \\create table ZVARIANTMETADATA (Z_PK integer primary key, ZLAYER, ZBASIC_RATING, ZCONTENT_DESCRIPTION);
    \\
;

fn anyArw(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".arw");
}

test "a catalog tells what was done to its pictures, and moved ones are found" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder = buf[0..try tmp.dir.realPath(io, &buf)];
    for ([_][]const u8{ "My.cocatalog", "Pictures", "Pictures/2023", "Pictures/Best" }) |name| try tmp.dir.createDirPath(io, name);
    for ([_][2][]const u8{ .{ "2023/1.ARW", "one" }, .{ "Best/2.arw", "two!" }, .{ "Best/3.ARW", "not the same" } }) |f| {
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "Pictures/{s}", .{f[0]}), .data = f[1] });
    }
    const package = try std.fmt.allocPrint(arena, "{s}/My.cocatalog", .{folder});
    const path = try std.fmt.allocPrintSentinel(arena, "{s}/My.cocatalogdb", .{package}, 0);
    try Database.make(path, try std.fmt.allocPrintSentinel(arena, test_tables ++
        \\insert into ZPATHLOCATION values (1, '/', '{s}/Pictures/2023', 0);
        \\insert into ZIMAGE values (1, 1, '1.ARW', 3, 6192, 4128, 0), (2, 1, '2.ARW', 4, 6192, 4128, null),
        \\  (3, 1, '3.ARW', 4, 6192, 4128, 0), (4, 1, '1.jpg', 3, 10, 10, 0), (5, 1, '1.ARW', 3, 6192, 4128, 1);
        \\insert into ZVARIANT values (1, 1, 11, 12, 13), (2, 2, 21, 22, 23), (3, 3, 21, 22, 23), (4, 4, 21, 22, 23), (5, 5, 21, 22, 23), (6, 1, 31, 32, 33);
        \\insert into ZVARIANTLAYER (Z_PK, ZCROP, ZROTATION, ZWHITEBALANCE, ZGEOMETRYKEYSTONETILTX, ZGEOMETRYKEYSTONETILTY, ZFLIP) values (11, '3307.5;2380.0;2599.0;4817.0', null, '2.2;1.0;1.2', null, null, null), (12, '', 90.0, '', 0.0, 0.0, 0), (13, '0.0;0.0;0.0;0.0', 90.0, '2.0;1.0;1.5', null, null, null),
        \\  (21, null, 0.0, '2.0;1.0;1.5', null, null, null), (22, null, 0.0, '', 0.0, 0.0, 0), (23, null, 0.0, '2.0;1.0;1.5', null, null, null),
        \\  (31, null, -1.5, null, null, 3.0, null), (32, null, -1.5, '', 0.0, 3.0, 0), (33, null, 0.0, '2.0;1.0;1.5', null, null, null);
        \\update ZVARIANTLAYER set ZEXPOSURE = 1.25, ZSATURATION = -20.0, ZLEVELSHIGHLIGHT = '1.0;1.0;1.0;0.5' where Z_PK in (11, 12);
        \\insert into ZVARIANTMETADATA values (1, 12, 3, '  Jyväskylä  '), (2, 22, 5, '    '), (3, 32, 4, null);
    , .{folder[1..]}, 0));

    for ([_][]const u8{ package, path }) |given| {
        const all = try read(arena, io, given, anyArw, "/Users/someone");
        try testing.expectEqual(1, all.missing);
        try testing.expectEqual(1, all.moved);
        try testing.expectEqual(2, all.pictures.len);
        const one = all.pictures[0];
        try testing.expectEqual(4, one.rating);
        try testing.expectEqualStrings("Jyväskylä", one.caption);
        try testing.expectEqual(2, one.looks.len);
        const p = one.looks[0].placement.?;
        try testing.expect(p.rotation == 90 and p.area.?.x == 3307.5 and p.area.?.height == 4817);
        try testing.expectApproxEqAbs(1.1, one.looks[0].gains.?[0], 1e-5);
        try testing.expectApproxEqAbs(0.8, one.looks[0].gains.?[1], 1e-5);
        const r = one.looks[0].rendering.?;
        try testing.expect(r.changed and r.exposure == 1.25 and !r.monochrome);
        try testing.expectApproxEqAbs(0.8 * usual_saturation - 1, r.saturation, 1e-5);
        try testing.expectApproxEqAbs(0.8, r.tones.eval(0.28), 1e-5);
        try testing.expect(!one.looks[1].rendering.?.changed and std.meta.eql(plain, one.looks[1].rendering.?.tones));
        try testing.expect(!one.looks[0].transformed and one.looks[1].transformed);
        try testing.expectEqualStrings("2", one.looks[1].name);
        try testing.expect(one.looks[1].placement.?.rotation == -1.5 and one.looks[1].placement.?.area == null);
        // Found by its name and size, and only rated.
        const two = all.pictures[1];
        try testing.expect(std.mem.endsWith(u8, two.path, "/Pictures/Best/2.arw") and two.size == 4);
        try testing.expect(two.rating == 5 and two.caption.len == 0 and !two.needsRaw(.{}));
    }
    // Not among all of the user's files.
    const careful = try read(arena, io, path, anyArw, try std.fmt.allocPrint(arena, "{s}/Pictures/2023/me", .{folder}));
    try testing.expect(careful.moved == 0 and careful.missing == 2 and careful.pictures.len == 1);

    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "My.cocatalog/My.cocatalogdb-shm", .{}));
    try tmp.dir.writeFile(io, .{ .sub_path = "My.cocatalog/My.cocatalogdb-wal", .data = "new" });
    try testing.expectError(error.InUse, read(arena, io, path, anyArw, ""));
    try testing.expectError(error.Unreadable, read(arena, io, try std.fmt.allocPrint(arena, "{s}/Pictures", .{folder}), anyArw, ""));
}

test "sliders and curves change tones the right way, and damaged curves don't" {
    const same = tones(0, 0, .{ 0, 1 }, &.{});
    try testing.expectEqual(plain, same);
    try testing.expect(tones(0.5, 0, .{ 0, 1 }, &.{}).eval(0.16) < 0.183 and tones(0.5, 0, .{ 0, 1 }, &.{}).eval(0.44) > 0.69);
    try testing.expect(tones(0, 0.5, .{ 0, 1 }, &.{}).eval(0.16) > 0.2);
    for ([_]f32{ -1, 1 }) |a| for ([_]f32{ -1, 1 }) |b| {
        const t = tones(a, b, .{ 0.1, 0.9 }, &.{});
        for (t.points[1..t.len], t.points[0 .. t.len - 1]) |p, before| try testing.expect(p[1] >= before[1]);
    };
    const line = drawn("0.000,0.000;0.500,0.250;1.000,1.000");
    try testing.expectEqual(3, line.len);
    try testing.expectApproxEqAbs(0.25, line.eval(0.5), 1e-6);
    for ([_][]const u8{ "", "0,0", "0,0;1", "1,1;0,0", "0,0;1,x", "0,0;nan,1", "0,0;1,2" }) |bad| try testing.expectEqual(Curve{}, drawn(bad));
}

test "damaged numbers are left out" {
    for ([_][]const u8{ "", "1", "1;2", "1;2;3;4", "a;b;c", "1;;2", "nan;1;1" }) |bad| try testing.expectEqual(null, numbers(3, bad));
    try testing.expectEqual(null, gains(.{ 0, 1, 1 }, .{ 1, 1, 1 }));
    try testing.expectEqual(null, gains(.{ 2, 1, 1.5 }, .{ 4, 2, 3 }));
}
