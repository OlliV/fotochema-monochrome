//! Reads the catalogs of Lightroom Classic (`.lrcat`): which pictures are in one, and
//! what was done to each, as far as the app can do the same.
//!
//! A catalog is an SQLite database. The settings of a picture are a table of Lua as text,
//! mostly compressed. Virtual copies are pictures of their own there, of the same file.
const std = @import("std");
const c = @import("c");
const Curve = @import("../../pipeline/tone/curve.zig").Curve;
const Database = @import("sqlite.zig").Database;
const types = @import("catalog.zig");
const Catalog = types.Catalog;
const Conversion = types.Conversion;
const Crop = types.Crop;
const Error = types.Error;
const Finder = @import("moved.zig").Finder;
const Light = types.Light;
const Look = types.Look;
const Orientation = types.Orientation;
const Picture = types.Picture;

/// Lightroom has two letters for each. Which is which was found with pictures in a catalog:
/// its own previews are as in the file, so they show what each has to do.
fn orientationOf(text: []const u8) ?Orientation {
    const names = [_][]const u8{ "AB", "BC", "CD", "DA", "BA", "CB", "DC", "AD" };
    for (names, 0..) |name, i| if (std.mem.eql(u8, text, name)) return .{ .turns = @intCast(i & 3), .mirror = i >= 4 };
    return null;
}

const question =
    \\select coalesce(i.masterImage, i.id_local), r.absolutePath, r.relativePathFromCatalog, d.pathFromRoot,
    \\  f.baseName, f.extension, i.rating, i.orientation, i.copyName, s.fileWidth, s.fileHeight, s.text, t.caption, f.importHash
    \\from Adobe_images i
    \\join AgLibraryFile f on f.id_local = i.rootFile
    \\join AgLibraryFolder d on d.id_local = f.folder
    \\join AgLibraryRootFolder r on r.id_local = d.rootFolder
    \\left join Adobe_imageDevelopSettings s on s.id_local = i.developSettingsIDCache
    \\left join AgLibraryIPTC t on t.image = i.id_local
    \\order by 1, i.masterImage is not null, i.id_local
;

/// Everything in the result is in `arena`. `wanted` says which files matter, by name. `home`
/// is never searched as a whole for pictures that were moved.
pub fn read(arena: std.mem.Allocator, io: std.Io, path: []const u8, wanted: *const fn ([]const u8) bool, home: []const u8) Error!Catalog {
    if (isOpen(arena, io, path) catch return error.OutOfMemory) return error.InUse;
    const db: Database = try .open(arena, path);
    defer db.close();
    const rows = try db.rows(question);
    defer rows.end();

    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    var pictures: std.ArrayList(Picture) = .empty;
    var looks: std.ArrayList(Look) = .empty;
    var finder: Finder = .{};
    var last: ?i64 = null;
    var skipping = false;
    while (try rows.next()) {
        _ = scratch.reset(.retain_capacity);
        const id = rows.integer(0) orelse continue;
        if (last == null or last.? != id) {
            if (last != null and !skipping) try finish(arena, &pictures, &looks);
            last = id;
            const name = try std.fmt.allocPrint(scratch.allocator(), "{s}.{s}", .{ rows.bytes(4), rows.bytes(5) });
            skipping = !wanted(name);
            if (skipping) continue;
            var offline = false;
            var size: u64 = 0;
            const file = try find(arena, path, rows.bytes(1), rows.bytes(2), rows.bytes(3), name, &offline, &size) orelse gone: {
                try finder.lost(arena, pictures.items.len, sizeOf(rows.bytes(13)));
                break :gone try std.mem.concatWithSentinel(arena, u8, &.{ rows.bytes(1), rows.bytes(3), name }, 0);
            };
            try finder.folders.append(arena, std.fs.path.dirname(file) orelse "/");
            const stars = rows.number(6) orelse 0;
            try pictures.append(arena, .{
                .path = file,
                .offline = offline,
                .size = size,
                .rating = @intFromFloat(std.math.clamp(if (std.math.isFinite(stars)) stars else 0, 0, 5)),
                .caption = try arena.dupe(u8, rows.bytes(12)),
                .looks = &.{},
            });
        } else if (skipping) continue;
        var look: Look = .{ .width = rows.number(9) orelse 0, .height = rows.number(10) orelse 0, .orientation = orientationOf(rows.bytes(7)) };
        // The first is the picture itself.
        if (looks.items.len > 0) look.name = try arena.dupe(u8, rows.bytes(8));
        // One that can't be read is as good as none.
        if (unpack(scratch.allocator(), rows.bytes(11))) |text| readSettings(text, &look) else |e| if (e == error.OutOfMemory) return error.OutOfMemory;
        try looks.append(arena, look);
    }
    if (last != null and !skipping) try finish(arena, &pictures, &looks);
    return finder.finish(arena, io, &pictures, home);
}

/// Of a file when it was imported: it is told as its time, name and size. 0 if it isn't.
fn sizeOf(hash: []const u8) u64 {
    const at = std.mem.findScalarLast(u8, hash, ':') orelse return 0;
    return std.fmt.parseInt(u64, hash[at + 1 ..], 10) catch 0;
}

fn finish(arena: std.mem.Allocator, pictures: *std.ArrayList(Picture), looks: *std.ArrayList(Look)) !void {
    pictures.items[pictures.items.len - 1].looks = try arena.dupe(Look, looks.items);
    looks.clearRetainingCapacity();
}

/// What was changed last is in other files while it is open.
fn isOpen(arena: std.mem.Allocator, io: std.Io, path: []const u8) !bool {
    const cwd = std.Io.Dir.cwd();
    if (cwd.access(io, try std.mem.concat(arena, u8, &.{ path, ".lock" }), .{})) |_| return true else |_| {}
    var modified: i64 = 0;
    var size: u64 = 0;
    return c.fc_file_info((try std.mem.concatWithSentinel(arena, u8, &.{ path, "-wal" }, 0)).ptr, &modified, &size, null) and size > 0;
}

/// Where the file is. A catalog that was moved along with its pictures still finds them.
fn find(arena: std.mem.Allocator, catalog: []const u8, root: []const u8, relative: []const u8, folder: []const u8, name: []const u8, offline: *bool, size: *u64) !?[:0]const u8 {
    var modified: i64 = 0;
    const there = try std.mem.concatWithSentinel(arena, u8, &.{ root, folder, name }, 0);
    if (c.fc_file_info(there.ptr, &modified, size, offline)) return there;
    if (relative.len == 0) return null;
    const near = try std.fs.path.resolve(arena, &.{ std.fs.path.dirname(catalog) orelse ".", relative, folder, name });
    const other = try arena.dupeSentinel(u8, near, 0);
    return if (c.fc_file_info(other.ptr, &modified, size, offline)) other else null;
}

/// Masks and long lists of spots take room, but not this much.
const most_text = 64 << 20;

/// The size in four bytes, then zlib. Older ones are plain text.
fn unpack(gpa: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    if (bytes.len < 6 or bytes[4] != 0x78) return bytes;
    const size = std.mem.readInt(u32, bytes[0..4], .big);
    if (size > most_text) return error.Damaged;
    const text = try gpa.alloc(u8, size);
    var from: std.Io.Reader = .fixed(bytes[4..]);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var inflate: std.compress.flate.Decompress = .init(&from, .zlib, &window);
    inflate.reader.readSliceAll(text) catch return error.Damaged;
    return text;
}

/// Goes through `s = { Name = value, … }`. Of a table inside it, the value is all from its
/// start, and what is in it is left out.
const Fields = struct {
    text: []const u8,
    at: usize = 0,
    depth: usize = 0,

    const Field = struct { name: []const u8, value: []const u8 };

    fn next(f: *Fields) ?Field {
        while (f.at < f.text.len) switch (f.text[f.at]) {
            '{' => {
                f.depth += 1;
                f.at += 1;
            },
            '}' => {
                f.depth -|= 1;
                f.at += 1;
            },
            '"' => _ = f.string(),
            'A'...'Z', 'a'...'z', '_' => {
                const name = f.word();
                f.space();
                if (f.depth != 1 or f.at >= f.text.len or f.text[f.at] != '=') continue;
                f.at += 1;
                f.space();
                if (f.at >= f.text.len) return null;
                switch (f.text[f.at]) {
                    '{' => return .{ .name = name, .value = f.text[f.at..] },
                    '"' => return .{ .name = name, .value = f.string() },
                    else => return .{ .name = name, .value = f.word() },
                }
            },
            else => f.at += 1,
        };
        return null;
    }

    fn space(f: *Fields) void {
        while (f.at < f.text.len and std.ascii.isWhitespace(f.text[f.at])) f.at += 1;
    }
    fn word(f: *Fields) []const u8 {
        const from = f.at;
        while (f.at < f.text.len and std.mem.findScalar(u8, " \t\r\n,={}\"", f.text[f.at]) == null) f.at += 1;
        return f.text[from..f.at];
    }
    /// What is between the quotes, as it is there.
    fn string(f: *Fields) []const u8 {
        f.at += 1;
        const from = f.at;
        while (f.at < f.text.len and f.text[f.at] != '"') f.at += if (f.text[f.at] == '\\') 2 else 1;
        const end = @min(f.at, f.text.len);
        f.at = end + 1;
        return f.text[from..end];
    }
};

/// The tables right inside one, each from its start.
const Tables = struct {
    fields: Fields,

    fn next(t: *Tables) ?[]const u8 {
        const f = &t.fields;
        while (f.at < f.text.len) switch (f.text[f.at]) {
            '{' => {
                f.depth += 1;
                f.at += 1;
                if (f.depth == 2) return f.text[f.at - 1 ..];
            },
            '}' => {
                f.at += 1;
                f.depth -|= 1;
                if (f.depth == 0) return null;
            },
            '"' => _ = f.string(),
            else => f.at += 1,
        };
        return null;
    }
};

/// Points of a tone curve, 0 to 255, either as numbers or as `"x,y"`.
const Points = struct {
    at: [most][2]f32 = undefined,
    len: usize = 0,

    const most = 64;

    fn from(table: []const u8) ?Points {
        var out: Points = .{};
        const end = std.mem.findScalar(u8, table, '}') orelse return null;
        var numbers = std.mem.tokenizeAny(u8, table[0..end], "{}\", \t\r\n");
        while (numbers.next()) |x| {
            if (out.len == most) return null;
            const p = [2]f32{ tone(x) orelse return null, tone(numbers.next() orelse return null) orelse return null };
            if (out.len > 0 and p[0] <= out.at[out.len - 1][0]) return null;
            out.at[out.len] = p;
            out.len += 1;
        }
        return if (out.len < 2) null else out;
    }

    fn tone(text: []const u8) ?f32 {
        const v = std.fmt.parseFloat(f32, text) catch return null;
        return if (v >= 0 and v <= 255) v / 255 else null;
    }

    fn first(p: *const Points) [2]f32 {
        return p.at[0];
    }
    fn last(p: *const Points) [2]f32 {
        return p.at[p.len - 1];
    }

    /// Straight between the points, which are close together where it bends.
    fn eval(p: *const Points, x: f32) f32 {
        if (x <= p.first()[0]) return p.first()[1];
        for (p.at[0 .. p.len - 1], p.at[1..p.len]) |a, b| {
            if (x <= b[0]) return std.math.lerp(a[1], b[1], (x - a[0]) / (b[0] - a[0]));
        }
        return p.last()[1];
    }
};

/// The curves of a conversion. In color there are two for each channel: the first only
/// turns the negative around, and the second is in a mask over all of the picture.
const Curves = struct {
    first: [3]?Points = @splat(null),
    second: [3]?Points = @splat(null),

    fn readMasks(curves: *Curves, table: []const u8) void {
        var all: Tables = .{ .fields = .{ .text = table } };
        while (all.next()) |mask| {
            var found: [3]?Points = @splat(null);
            var ours = false;
            var fields: Fields = .{ .text = mask };
            while (fields.next()) |f| {
                const Name = enum { CorrectionName, CorrectionActive, RedCurve, GreenCurve, BlueCurve };
                switch (std.meta.stringToEnum(Name, f.name) orelse continue) {
                    .CorrectionName => ours = std.mem.eql(u8, f.value, "Negative Lab Pro"),
                    .CorrectionActive => if (std.mem.eql(u8, f.value, "false")) break,
                    .RedCurve => found[0] = .from(f.value),
                    .GreenCurve => found[1] = .from(f.value),
                    .BlueCurve => found[2] = .from(f.value),
                }
            } else if (ours) curves.second = found;
        }
    }

    /// Null if the curves are not those of film.
    fn conversion(curves: *const Curves, color: bool, by_profile: bool) ?Conversion {
        var out: Conversion = .{ .color = color, .negative = undefined, .tones = undefined, .thin = undefined };
        for (&out.tones, &out.thin, curves.first, curves.second, 0..) |*tones, *thin, one, two, k| {
            const p = one orelse return null;
            const negative = p.first()[1] > p.last()[1];
            if (k > 0 and negative != out.negative) return null;
            out.negative = negative;
            // Any picture can have a curve that goes up.
            if (!negative and (!by_profile or p.len == 2 and p.first()[0] == 0 and p.last()[0] == 1)) return null;
            thin.* = p.last()[0];
            if (!(thin.* > 0.02)) return null;
            tones.* = .{ .len = tones.points.len };
            for (&tones.points, 0..) |*to, i| {
                const x = thin.* * @as(f32, @floatFromInt(i)) / (tones.points.len - 1);
                const y = p.eval(x);
                to.* = .{ x, if (two) |more| more.eval(y) else y };
            }
        }
        return out;
    }
};

/// What makes a digital picture roughly as bright as there.
const Tones = struct {
    profile: []const u8 = "",
    curve: ?Points = null,
    exposure: f32 = 0,
    // The others as on the sliders, from -100 to 100.
    contrast: f32 = 0,
    highlights: f32 = 0,
    shadows: f32 = 0,
    whites: f32 = 0,
    blacks: f32 = 0,
    saturation: f32 = 0,
    vibrance: f32 = 0,

    /// From the light of the sensor to the power of 1 / 2.2, to the tone without any edits.
    /// It depends on the camera profile. These and the sliders were fitted to 47 pictures, by
    /// comparing the tones of its previews with those of the same RAW here.
    const at = [_]f32{ 0, 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.36, 0.42, 0.5, 0.6, 0.75, 1 };
    /// Of Hasselblad.
    const camera_standard = [at.len]f32{ 0, 0.034, 0.096, 0.18, 0.28, 0.37, 0.464, 0.57, 0.654, 0.76, 0.87, 0.935, 1 };
    /// Of Leaf.
    const matrix = [at.len]f32{ 0, 0.033, 0.067, 0.12, 0.186, 0.256, 0.337, 0.438, 0.539, 0.655, 0.76, 0.866, 1 };
    /// Of any camera.
    const adobe = [at.len]f32{ 0, 0.055, 0.122, 0.213, 0.318, 0.412, 0.495, 0.588, 0.685, 0.79, 0.88, 0.938, 1 };

    /// The medium contrast that it starts with in some cases.
    const medium = [_][2]f32{ .{ 0, 0 }, .{ 22, 16 }, .{ 40, 35 }, .{ 127, 127 }, .{ 224, 230 }, .{ 240, 246 }, .{ 255, 255 } };

    fn isDrawn(t: *const Tones) bool {
        const p = &(t.curve orelse return false);
        for ([_][]const [2]f32{ &.{ .{ 0, 0 }, .{ 255, 255 } }, &medium }) |usual| {
            if (p.len != usual.len) continue;
            for (p.at[0..p.len], usual) |a, b| {
                if (@abs(a[0] * 255 - b[0]) > 0.01 or @abs(a[1] * 255 - b[1]) > 0.01) break;
            } else return false;
        }
        return true;
    }

    fn rendering(t: *const Tones, grey: bool) types.Rendering {
        const usual = if (std.mem.eql(u8, t.profile, "Camera Standard")) &camera_standard else if (std.mem.eql(u8, t.profile, "Matrix")) &matrix else &adobe;
        var out: Curve = .{ .len = at.len };
        var before: f32 = 0;
        for (out.points[0..at.len], at, usual) |*p, x, y| {
            const u = 1 - y;
            var v = y + 4 * y * u * (0.18 * t.contrast * (y - 0.5) + 0.29 * t.highlights * y + 0.15 * t.shadows * u) / 100;
            v += (0.23 * 8 * t.blacks * y * u * u * u * u + 0.185 * 2 * t.whites * y * y * y * @sqrt(u)) / 100;
            v = std.math.clamp(v, 0, 1);
            // It never makes what is brighter darker.
            before = @max(before, if (t.curve) |*drawn| drawn.eval(v) else v);
            p.* = .{ x, before };
        }
        var changed = grey or t.isDrawn();
        for ([_]f32{ t.exposure, t.contrast, t.highlights, t.shadows, t.whites, t.blacks, t.saturation, t.vibrance }) |v| changed = changed or v != 0;
        return .{ .exposure = t.exposure, .tones = out, .saturation = t.saturation / 100, .boost = t.vibrance / 100, .monochrome = grey, .changed = changed };
    }
};

fn readSettings(text: []const u8, look: *Look) void {
    var tones: Tones = .{};
    var crop: Crop = .{};
    var kelvin: ?f64 = null;
    var tint: f64 = 0;
    var as_shot = true;
    var has_crop = true;
    var by_profile = false;
    var grey = false;
    var curves: Curves = .{};
    var fields: Fields = .{ .text = text };
    while (fields.next()) |f| {
        const Name = enum { CropLeft, CropTop, CropRight, CropBottom, CropAngle, HasCrop, WhiteBalance, Temperature, Tint, PerspectiveVertical, PerspectiveHorizontal, PerspectiveRotate, PerspectiveAspect, PerspectiveX, PerspectiveY, PerspectiveScale, PerspectiveUpright, CameraProfile, ConvertToGrayscale, ToneCurvePV2012Red, ToneCurvePV2012Green, ToneCurvePV2012Blue, ToneCurvePV2012, MaskGroupBasedCorrections, Exposure2012, Contrast2012, Highlights2012, Shadows2012, Whites2012, Blacks2012, Saturation, Vibrance };
        const name = std.meta.stringToEnum(Name, f.name) orelse continue;
        switch (name) {
            .WhiteBalance => {
                as_shot = std.mem.eql(u8, f.value, "As Shot");
                continue;
            },
            .CameraProfile => {
                by_profile = std.mem.startsWith(u8, f.value, "Negative Lab");
                tones.profile = f.value;
                continue;
            },
            .ConvertToGrayscale => {
                grey = std.mem.eql(u8, f.value, "true");
                continue;
            },
            .ToneCurvePV2012Red => curves.first[0] = .from(f.value),
            .ToneCurvePV2012Green => curves.first[1] = .from(f.value),
            .ToneCurvePV2012Blue => curves.first[2] = .from(f.value),
            .ToneCurvePV2012 => tones.curve = .from(f.value),
            .MaskGroupBasedCorrections => curves.readMasks(f.value),
            .HasCrop => {
                has_crop = !std.mem.eql(u8, f.value, "false");
                continue;
            },
            else => {},
        }
        const v = std.fmt.parseFloat(f64, f.value) catch continue;
        if (!std.math.isFinite(v)) continue;
        const slider: f32 = @floatCast(std.math.clamp(v, -100, 100));
        switch (name) {
            .Exposure2012 => tones.exposure = slider,
            .Contrast2012 => tones.contrast = slider,
            .Highlights2012 => tones.highlights = slider,
            .Shadows2012 => tones.shadows = slider,
            .Whites2012 => tones.whites = slider,
            .Blacks2012 => tones.blacks = slider,
            .Saturation => tones.saturation = slider,
            .Vibrance => tones.vibrance = slider,
            .CropLeft => crop.left = v,
            .CropTop => crop.top = v,
            .CropRight => crop.right = v,
            .CropBottom => crop.bottom = v,
            .CropAngle => crop.angle = v,
            .Temperature => kelvin = v,
            .Tint => tint = v,
            .PerspectiveScale => look.transformed = look.transformed or v != 100,
            .WhiteBalance, .HasCrop, .CameraProfile, .ConvertToGrayscale => unreachable,
            .ToneCurvePV2012Red, .ToneCurvePV2012Green, .ToneCurvePV2012Blue, .ToneCurvePV2012, .MaskGroupBasedCorrections => {},
            else => look.transformed = look.transformed or v != 0,
        }
    }
    if (has_crop and !std.meta.eql(crop, Crop{})) look.crop = crop;
    look.film = curves.conversion(!grey, by_profile);
    // Negative Lab Pro balances the negative, as a part of turning it into a picture.
    if (!as_shot and !by_profile and look.film == null) if (kelvin) |k| if (k > 0) {
        look.light = .{ .kelvin = @floatCast(k), .tint = @floatCast(tint) };
    };
    if (!by_profile and look.film == null) look.rendering = tones.rendering(grey);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "only the settings themselves count, not those of masks and looks inside them" {
    var l: Look = .{};
    readSettings(
        \\s = { CropAngle = -1.5,
        \\CropLeft = 0.125,
        \\Look = { Name = "a } \" b", Parameters = { CropTop = 0.5, Temperature = 1 } },
        \\Temperature = 4350,
        \\Tint = -7,
        \\ToneCurvePV2012 = { 0, 0, 255, 255 },
        \\PerspectiveScale = 100,
        \\WhiteBalance = "Custom" }
    , &l);
    try testing.expectEqual(Crop{ .left = 0.125, .angle = -1.5 }, l.crop.?);
    try testing.expectEqual(Light{ .kelvin = 4350, .tint = -7 }, l.light.?);
    try testing.expect(!l.transformed);

    // What the camera chose is written there as well.
    var plain: Look = .{};
    readSettings("s = { Temperature = 5200, Tint = 3, WhiteBalance = \"As Shot\", PerspectiveUpright = 1 }", &plain);
    try testing.expect(plain.light == null and plain.crop == null and plain.transformed and !plain.isEdited(.{}));

    readSettings("s = { CameraProfile = \"Negative Lab v2.3\", Temperature = 3100, WhiteBalance = \"Custom\" }", &plain);
    try testing.expect(plain.light == null);

    for ([_][]const u8{ "", "s = {", "s = { CropLeft", "s = { CropLeft =", "s = { A = \"", "s = { A = \"\\", "}}}" }) |bad| readSettings(bad, &plain);
}

test "the look of a digital picture is that of its profile, sliders and curve" {
    var l: Look = .{};
    readSettings("s = { CameraProfile = \"Matrix\", ToneCurvePV2012 = { 0, 0, 22, 16, 40, 35, 127, 127, 224, 230, 240, 246, 255, 255 }, Exposure2012 = 0 }", &l);
    // As any picture starts.
    try testing.expect(!l.rendering.?.changed and !l.isEdited(.{}));
    try testing.expectApproxEqAbs(0.655, l.rendering.?.tones.eval(0.5), 0.02);
    readSettings("s = { CameraProfile = \"Camera Standard\", Exposure2012 = 0.65, Shadows2012 = 50, Vibrance = -16, ToneCurvePV2012 = { 0, 0, 255, 255 } }", &l);
    const r = l.rendering.?;
    try testing.expect(r.changed and l.isEdited(.{}) and r.exposure == 0.65 and r.boost == -0.16 and !r.monochrome);
    try testing.expect(r.tones.eval(0.2) > 0.3 and r.tones.eval(0.75) < 0.95);
    readSettings("s = { ConvertToGrayscale = true }", &l);
    try testing.expect(l.rendering.?.monochrome and l.isEdited(.{}));
    readSettings("s = { ToneCurvePV2012 = { 0, 0, 128, 64, 255, 255 } }", &l);
    try testing.expect(l.rendering.?.changed and l.rendering.?.tones.eval(0.3) < 0.3);
    // Whatever the sliders, brighter stays brighter, and the curve can be used.
    for (0..32) |i| {
        var t: Tones = .{};
        inline for (.{ "contrast", "highlights", "shadows", "whites", "blacks" }, 0..) |name, k| @field(t, name) = if (i >> k & 1 == 1) 100 else -100;
        const curve = t.rendering(false).tones;
        try testing.expect(curve.usable());
        for (curve.points[1..curve.len], curve.points[0 .. curve.len - 1]) |a, b| try testing.expect(a[1] >= b[1]);
    }
}

test "film is known by its curves" {
    var grey: Look = .{};
    readSettings(
        \\s = { CameraProfile = "Camera Standard", ConvertToGrayscale = true, Temperature = 3000, WhiteBalance = "Custom",
        \\ToneCurvePV2012Blue = { 51, 255, 153, 0 }, ToneCurvePV2012Green = { 51, 255, 153, 0 }, ToneCurvePV2012Red = { 51, 255, 153, 0 } }
    , &grey);
    const g = grey.film.?;
    try testing.expect(!g.color and g.negative and grey.isEdited(.{}) and grey.light == null);
    try testing.expectApproxEqAbs(0.6, g.thin[0], 1e-6);
    try testing.expectApproxEqAbs(0.5, g.tones[2].eval(0.4), 0.01);
    try testing.expectApproxEqAbs(1, g.tones[2].eval(0.1), 0.01);

    // In color the rest is in a mask, maybe beside others.
    var color: Look = .{};
    readSettings(
        \\s = { CameraProfile = "Negative Lab v2.3", ConvertToGrayscale = false,
        \\MaskGroupBasedCorrections = { { RedCurve = { "0,0", "255,9" }, CorrectionName = "Mask 1" },
        \\  { BlueCurve = { "0,51", "255,255" }, CorrectionActive = true, CorrectionMasks = { { What = "}" } }, CorrectionName = "Negative Lab Pro" } },
        \\ToneCurvePV2012 = { 0, 0, 255, 255 }, ToneCurvePV2012Blue = { 0, 255, 102, 0 },
        \\ToneCurvePV2012Green = { 0, 255, 102, 0 }, ToneCurvePV2012Red = { 0, 255, 102, 0 } }
    , &color);
    const f = color.film.?;
    try testing.expect(f.color and f.negative);
    try testing.expectApproxEqAbs(0, f.tones[0].eval(0.4), 1e-6);
    try testing.expectApproxEqAbs(0.2, f.tones[2].eval(0.4), 1e-6);
    try testing.expectApproxEqAbs(0.6, f.tones[2].eval(0.2), 1e-3);

    // A curve of a slide goes up, as any other may, so the profile has to tell.
    const up = "ToneCurvePV2012Blue = { 9, 0, 99, 255 }, ToneCurvePV2012Green = { 9, 0, 99, 255 }, ToneCurvePV2012Red = { 9, 0, 99, 255 } }";
    var slide: Look = .{};
    readSettings("s = { CameraProfile = \"Negative Lab v2.3\", " ++ up, &slide);
    try testing.expect(!slide.film.?.negative);
    for ([_][]const u8{
        "s = { CameraProfile = \"Adobe Color\", " ++ up,
        "s = { ToneCurvePV2012Red = { 0, 255, 255, 0 } }",
        "s = { ToneCurvePV2012Red = { 0, 255, 255",
        "s = { ToneCurvePV2012Red = { 9 }, ToneCurvePV2012Green = { a, b }, ToneCurvePV2012Blue = {} }",
        "s = { MaskGroupBasedCorrections = { { { RedCurve = {",
    }) |text| {
        var none: Look = .{};
        readSettings(text, &none);
        try testing.expect(none.film == null);
    }
}

/// As much of a catalog as is read.
pub const test_tables =
    \\create table Adobe_images (id_local integer primary key, masterImage, rootFile, rating, orientation, copyName, developSettingsIDCache);
    \\create table AgLibraryFile (id_local integer primary key, baseName, extension, folder, importHash);
    \\create table AgLibraryFolder (id_local integer primary key, pathFromRoot, rootFolder);
    \\create table AgLibraryRootFolder (id_local integer primary key, absolutePath, relativePathFromCatalog);
    \\create table Adobe_imageDevelopSettings (id_local integer primary key, fileWidth, fileHeight, text);
    \\create table AgLibraryIPTC (id_local integer primary key, image, caption);
    \\
;

fn anyDng(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".dng");
}

test "the size of a file is known from when it was imported" {
    try testing.expectEqual(107577856, sizeOf("782947142:B0000573.3FR:107577856"));
    for ([_][]const u8{ "", "abc", "1:a.dng:", "1:a.dng:-5" }) |none| try testing.expectEqual(0, sizeOf(none));
}

test "a catalog tells where its pictures are, and what was done to them" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder = buf[0..try tmp.dir.realPath(io, &buf)];
    try tmp.dir.createDirPath(io, "new");
    for ([_][]const u8{ "1.dng", "2.DNG", "new/4.dng", "new/3.dng" }, [_][]const u8{ "12345", "", "12345", "123456" }) |name, data| try tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
    // A name that means something in an address.
    const path = try std.fmt.allocPrintSentinel(arena, "{s}/A 100% #1?.lrcat", .{folder}, 0);

    const text = "s = { CropTop = 0.25, WhiteBalance = \"As Shot\" }";
    var squeezed: std.Io.Writer.Allocating = try .initCapacity(arena, 256);
    try squeezed.writer.writeInt(u32, text.len, .big);
    const packer = try arena.create(std.compress.flate.Compress);
    packer.* = try .init(&squeezed.writer, try arena.alloc(u8, std.compress.flate.max_window_len), .zlib, .default);
    try packer.writer.writeAll(text);
    try packer.finish();

    try Database.make(path, try std.fmt.allocPrintSentinel(arena, test_tables ++
        \\insert into AgLibraryRootFolder values (1, '/gone/', './'), (2, '{s}/', null);
        \\insert into AgLibraryFolder values (1, '', 1), (2, 'old/', 2);
        \\insert into AgLibraryFile values (1, '1', 'dng', 1, null), (2, '2', 'DNG', 1, '1:2.DNG:0'), (3, '3', 'dng', 2, '1:3.dng:5'), (4, '1', 'jpg', 1, null),
        \\  (5, '4', 'dng', 2, '7:4.dng:5'), (6, '1', 'dng', 2, '7:1.dng:5');
        \\insert into Adobe_imageDevelopSettings values (1, 800, 600, x'{x}'), (2, 800, 600, 's = {{ CropLeft = 0.5 }}');
        \\insert into Adobe_images values (1, null, 1, 4.0, 'BC', null, 1), (2, null, 2, null, 'AB', null, null),
        \\  (3, null, 3, 5.0, 'AB', null, null), (4, null, 4, 5.0, 'AB', null, null), (5, 1, 1, null, 'AD', 'Copy 1', 2),
        \\  (6, null, 5, 2.0, 'AB', null, null), (7, null, 6, 1.0, 'AB', null, null);
        \\insert into AgLibraryIPTC values (1, 1, 'Jyväskylä');
    , .{ folder, squeezed.written() }, 0));
    const all = try read(arena, io, path, anyDng, "");
    // 4.dng is elsewhere now. There is another 3.dng, and the 1.dng there is one of its own.
    try testing.expectEqual(2, all.missing);
    try testing.expectEqual(1, all.moved);
    try testing.expectEqual(3, all.pictures.len);
    try testing.expect(std.mem.endsWith(u8, all.pictures[2].path, "/new/4.dng") and all.pictures[2].rating == 2);
    const one = all.pictures[0];
    try testing.expectEqualStrings("1.dng", std.fs.path.basename(one.path));
    try testing.expectEqual(4, one.rating);
    try testing.expectEqualStrings("Jyväskylä", one.caption);
    try testing.expectEqual(2, one.looks.len);
    try testing.expectEqual(Crop{ .top = 0.25 }, one.looks[0].crop.?);
    try testing.expectEqual(Orientation{ .turns = 1 }, one.looks[0].orientation.?);
    try testing.expectEqualStrings("Copy 1", one.looks[1].name);
    try testing.expectEqual(Crop{ .left = 0.5 }, one.looks[1].crop.?);
    try testing.expectEqual(Orientation{ .turns = 3, .mirror = true }, one.looks[1].orientation.?);
    try testing.expect(one.needsRaw(.{}) and all.pictures[1].isEmpty(.{}));

    // It is left alone while Lightroom may be writing to it, and nothing was left beside it.
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "A 100% #1?.lrcat-shm", .{}));
    try tmp.dir.writeFile(io, .{ .sub_path = "A 100% #1?.lrcat.lock", .data = "" });
    try testing.expectError(error.InUse, read(arena, io, path, anyDng, ""));
    try testing.expectError(error.Unreadable, read(arena, io, one.path, anyDng, ""));
}
