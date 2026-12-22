//! Adobe lens correction profiles (.lcp), as used by Lightroom and Camera Raw.
//!
//! A profile is a list of calibrations, each made at one focal length, focus
//! distance and aperture. With u = radius / focal length, each one gives
//!   distortion    r_sensor / r_ideal  = 1 + k1 u^2 + k2 u^4 + k3 u^6
//!   lateral CA    r_channel / r_green = S (1 + k1 u^2 + k2 u^4 + k3 u^6)
//!   vignetting    brightness          = 1 + a1 u^2 + a2 u^4 + a3 u^6
const std = @import("std");

/// One radial model as written in the file.
const Model = struct {
    present: bool = false,
    k: [3]f32 = @splat(0),
    scale: f32 = 1,
    /// Focal length relative to the longer image side, if given.
    focal: ?f32 = null,
    center: [2]?f32 = .{ null, null },
};

const Kind = enum { geometry, red, green, blue, vignette };

const Entry = struct {
    focal: f32 = 0, // mm
    distance: f32 = std.math.inf(f32), // m
    aperture: f32 = 0, // APEX
    format_factor: f32 = 0, // 35 mm diagonal / sensor diagonal
    models: std.EnumArray(Kind, Model) = .initFill(.{}),
};

pub const Header = struct {
    make: []const u8 = "",
    lens: []const u8 = "",
    pretty: []const u8 = "",
    name: []const u8 = "",
    /// Made from RAW files; the others include the camera's own processing.
    raw: bool = false,
    fisheye: bool = false,
    alternates: []const []const u8 = &.{},

    /// What the lens is called, rather than the profile.
    pub fn lensName(h: *const Header) []const u8 {
        return if (h.pretty.len > 0) h.pretty else h.lens;
    }
};

pub const Sensor = struct {
    w: f32, // pixels
    h: f32,
    /// Diagonal in mm, or 0 if unknown.
    diagonal: f32 = 0,

    pub fn halfDiagonal(s: Sensor) f32 {
        return std.math.hypot(s.w, s.h) / 2;
    }
};

pub const Query = struct {
    sensor: Sensor,
    focal: f32, // mm, 0 if unknown
    aperture: f32, // APEX, 0 if unknown
    distance: f32, // m
};

/// A calibration resolved for one picture. Radii are relative to the half
/// diagonal of the image, so this no longer depends on the profile.
pub const Coefficients = struct {
    center: [2]f32 = .{ 0.5, 0.5 }, // fraction of width and height
    distortion: [3]f32 = @splat(0),
    red: [4]f32 = .{ 1, 0, 0, 0 }, // scale, k1, k2, k3
    blue: [4]f32 = .{ 1, 0, 0, 0 },
    vignette: [3]f32 = @splat(0),
    has_ca: bool = false,
    has_vignette: bool = false,

    /// Drops any part that no real lens could have. Profiles and sidecars are
    /// files from elsewhere, and a wild polynomial would fold the picture.
    pub fn sane(k: Coefficients) Coefficients {
        var out = k;
        for (out.center) |v| if (!within(v, 0.3, 0.7)) {
            out.center = .{ 0.5, 0.5 };
        };
        for (0..9) |i| {
            const r2 = @as(f32, @floatFromInt(i)) / 8;
            if (!within(1 + poly(k.distortion, r2), 0.5, 2)) out.distortion = @splat(0);
            for ([_][4]f32{ k.red, k.blue }) |ch| {
                if (!within(ch[0] * (1 + poly(ch[1..4].*, r2)), 0.95, 1.05)) out.has_ca = false;
            }
            if (!within(1 + poly(k.vignette, r2), 0.02, 4)) out.has_vignette = false;
        }
        return out;
    }
    fn poly(k: [3]f32, r2: f32) f32 {
        return r2 * (k[0] + r2 * (k[1] + r2 * k[2]));
    }
    fn within(v: f32, lo: f32, hi: f32) bool {
        return v >= lo and v <= hi; // false for NaN
    }
};

pub const Profile = struct {
    arena: std.heap.ArenaAllocator,
    header: Header,
    entries: []const Entry,

    pub fn deinit(p: *Profile) void {
        p.arena.deinit();
    }

    pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) !Profile {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        var parser: Parser = .{ .arena = arena.allocator(), .bytes = bytes };
        try parser.run(std.math.maxInt(usize));
        if (parser.header.fisheye) return error.FisheyeNotSupported;
        if (parser.entries.items.len == 0) return error.NotALensProfile;
        return .{ .arena = arena, .header = parser.header, .entries = parser.entries.items };
    }

    /// Closest and farthest calibrated focus distance.
    pub fn distances(p: *const Profile) [2]f32 {
        var lo: f32 = std.math.inf(f32);
        var hi: f32 = 0;
        for (p.entries) |e| {
            lo = @min(lo, e.distance);
            hi = @max(hi, e.distance);
        }
        return .{ lo, hi };
    }

    /// The focal length in mm, or 0 if it was measured at several, as zooms are.
    pub fn fixedFocal(p: *const Profile) f32 {
        for (p.entries) |e| if (@abs(e.focal - p.entries[0].focal) > 0.5) return 0;
        return p.entries[0].focal;
    }

    pub fn resolve(p: *const Profile, q: Query) Coefficients {
        var out: Coefficients = .{};
        // Distortion, CA and vignetting are often calibrated at different
        // settings, so each is interpolated over the entries that have it.
        if (p.interpolate(q, .geometry)) |m| {
            out.distortion = m[1..4].*;
            out.center = m[4..6].*;
        }
        const red = p.interpolate(q, .red);
        const blue = p.interpolate(q, .blue);
        if (red != null and blue != null) {
            out.red = red.?[0..4].*;
            out.blue = blue.?[0..4].*;
            out.has_ca = true;
        }
        if (p.interpolate(q, .vignette)) |m| {
            out.vignette = m[1..4].*;
            out.has_vignette = true;
        }
        return out.sane();
    }

    /// scale, k1, k2, k3, center x, center y
    const Values = @Vector(6, f32);
    const axes = 3;

    fn axisValue(e: *const Entry, axis: usize) f32 {
        return switch (axis) {
            0 => e.focal,
            1 => 1 / e.distance, // corrections are close to linear in this
            else => e.aperture,
        };
    }

    fn interpolate(p: *const Profile, q: Query, kind: Kind) ?[6]f32 {
        const target = [axes]f32{
            if (q.focal > 0) q.focal else p.entries[0].focal,
            1 / q.distance,
            if (q.aperture > 0) q.aperture else 6, // f/8
        };
        return p.along(q.sensor, kind, 0, target, .{ 0, 0, 0 }) orelse null;
    }

    /// Interpolates one axis at a time. `fixed` holds the values chosen on the
    /// axes before `axis`.
    fn along(p: *const Profile, sensor: Sensor, kind: Kind, axis: usize, target: [axes]f32, fixed: [axes]f32) ?Values {
        if (axis == axes) {
            for (p.entries) |*e| if (selected(e, kind, axes, fixed)) return values(e, kind, sensor);
            return null;
        }
        var below: ?f32 = null;
        var above: ?f32 = null;
        for (p.entries) |*e| {
            if (!selected(e, kind, axis, fixed)) continue;
            const v = axisValue(e, axis);
            if (v <= target[axis] and (below == null or v > below.?)) below = v;
            if (v >= target[axis] and (above == null or v < above.?)) above = v;
        }
        // Outside the calibrated range, use its edge rather than extrapolate.
        const lo = below orelse above orelse return null;
        const hi = above orelse lo;
        var at = fixed;
        at[axis] = lo;
        const a = p.along(sensor, kind, axis + 1, target, at) orelse return null;
        if (hi == lo) return a;
        at[axis] = hi;
        const b = p.along(sensor, kind, axis + 1, target, at) orelse return a;
        return a + (b - a) * @as(Values, @splat((target[axis] - lo) / (hi - lo)));
    }

    fn selected(e: *const Entry, kind: Kind, depth: usize, fixed: [axes]f32) bool {
        if (!e.models.get(kind).present) return false;
        for (fixed[0..depth], 0..) |v, axis| if (axisValue(e, axis) != v) return false;
        return true;
    }

    fn values(e: *const Entry, kind: Kind, sensor: Sensor) Values {
        const m = e.models.get(kind);
        const base = e.models.get(.geometry);
        const long_side = @max(sensor.w, sensor.h);
        const full_frame = 43.267;
        const profile_diagonal = if (e.format_factor > 0) full_frame / e.format_factor else sensor.diagonal;
        const diagonal = if (sensor.diagonal > 0) sensor.diagonal else if (profile_diagonal > 0) profile_diagonal else full_frame;
        // Focal length in pixels of this sensor. A relative focal length refers
        // to the sensor that was calibrated, which may be another size.
        const focal = if (m.focal orelse base.focal) |f|
            f * long_side * (if (profile_diagonal > 0) profile_diagonal / diagonal else 1)
        else
            e.focal / diagonal * sensor.halfDiagonal() * 2;
        const t = std.math.pow(f32, sensor.halfDiagonal() / @max(focal, 1), 2);
        return .{
            m.scale,                                      m.k[0] * t,
            m.k[1] * t * t,                               m.k[2] * t * t * t,
            m.center[0] orelse base.center[0] orelse 0.5, m.center[1] orelse base.center[1] orelse 0.5,
        };
    }
};

/// Reads just the first calibration, from the beginning of a file.
pub fn readHeader(arena: std.mem.Allocator, bytes: []const u8) !Header {
    var parser: Parser = .{ .arena = arena, .bytes = bytes };
    try parser.run(1);
    return parser.header;
}

/// Profiles store the same properties either as XML attributes or as child
/// elements. This flattens both into (context, name, value).
const Parser = struct {
    arena: std.mem.Allocator,
    bytes: []const u8,
    pos: usize = 0,
    stack: [32][]const u8 = undefined,
    depth: usize = 0,
    /// Stack depth of the calibration's <rdf:li>, while inside one.
    entry_depth: ?usize = null,
    entry: Entry = .{},
    entries: std.ArrayList(Entry) = .empty,
    header: Header = .{},
    alternates: std.ArrayList([]const u8) = .empty,

    fn run(p: *Parser, max_entries: usize) !void {
        defer p.header.alternates = p.alternates.items;
        while (p.entries.items.len < max_entries) {
            const open = std.mem.findScalarPos(u8, p.bytes, p.pos, '<') orelse return;
            if (p.depth > 0) try p.text(std.mem.trim(u8, p.bytes[p.pos..open], " \t\r\n"));
            const close = tagEnd(p.bytes, open) orelse return;
            const tag = p.bytes[open + 1 .. close];
            p.pos = close + 1;
            if (tag.len == 0 or tag[0] == '?' or tag[0] == '!') continue;
            if (tag[0] == '/') try p.pop() else try p.push(tag);
        }
    }

    /// Index of the '>' ending the tag, ignoring any inside quotes.
    fn tagEnd(b: []const u8, start: usize) ?usize {
        var quote: u8 = 0;
        for (b[start..], start..) |ch, i| {
            if (quote != 0) {
                if (ch == quote) quote = 0;
            } else if (ch == '"' or ch == '\'') quote = ch else if (ch == '>') return i;
        }
        return null;
    }

    fn push(p: *Parser, tag: []const u8) !void {
        const empty = tag[tag.len - 1] == '/';
        const body = if (empty) tag[0 .. tag.len - 1] else tag;
        const name_end = std.mem.findAny(u8, body, " \t\r\n") orelse body.len;
        if (p.depth == p.stack.len) return error.NotALensProfile;
        p.stack[p.depth] = localName(body[0..name_end]);
        p.depth += 1;
        const name = p.stack[p.depth - 1];
        if (p.entry_depth == null and std.mem.eql(u8, name, "li")) {
            p.entry_depth = p.depth;
            p.entry = .{};
        }
        if (p.entry_depth != null) {
            if (std.mem.eql(u8, name, "FisheyeModel")) p.header.fisheye = true;
            if (modelKind(name)) |k| p.entry.models.getPtr(k).present = true;
        }
        var rest = body[name_end..];
        while (std.mem.findScalar(u8, rest, '=')) |eq| {
            const key = localName(std.mem.trim(u8, rest[0..eq], " \t\r\n"));
            const q = std.mem.findAnyPos(u8, rest, eq, "\"'") orelse break;
            const end = std.mem.findScalarPos(u8, rest, q + 1, rest[q]) orelse break;
            try p.property(key, rest[q + 1 .. end], p.depth);
            rest = rest[end + 1 ..];
        }
        if (empty) try p.pop();
    }

    fn pop(p: *Parser) !void {
        if (p.depth == 0) return error.NotALensProfile;
        if (p.entry_depth == p.depth) {
            p.entry_depth = null;
            if (p.entry.focal > 0) try p.entries.append(p.arena, p.entry);
        }
        p.depth -= 1;
    }

    fn text(p: *Parser, s: []const u8) !void {
        if (s.len == 0) return;
        const name = p.stack[p.depth - 1];
        if (std.mem.eql(u8, name, "li")) {
            if (p.entries.items.len == 0 and p.within("AlternateLensNames")) try p.alternates.append(p.arena, try p.unescape(s));
            return;
        }
        // The element holding the text is the property; its parents the context.
        try p.property(name, s, p.depth - 1);
    }

    fn within(p: *Parser, name: []const u8) bool {
        for (p.stack[0..p.depth]) |s| if (std.mem.eql(u8, s, name)) return true;
        return false;
    }

    fn modelKind(name: []const u8) ?Kind {
        const map: std.StaticStringMap(Kind) = .initComptime(.{
            .{ "PerspectiveModel", .geometry },
            .{ "ChromaticRedGreenModel", .red },
            .{ "ChromaticGreenModel", .green },
            .{ "ChromaticBlueGreenModel", .blue },
            .{ "VignetteModel", .vignette },
        });
        return map.get(name);
    }

    const Property = enum { FocalLength, FocusDistance, ApertureValue, SensorFormatFactor, Make, Lens, LensPrettyName, ProfileName, CameraRawProfile, RadialDistortParam1, RadialDistortParam2, RadialDistortParam3, VignetteModelParam1, VignetteModelParam2, VignetteModelParam3, ScaleFactor, FocalLengthX, ImageXCenter, ImageYCenter };

    fn property(p: *Parser, name: []const u8, value: []const u8, depth: usize) !void {
        if (p.entry_depth == null) return;
        const what = std.meta.stringToEnum(Property, name) orelse return;
        const first = p.entries.items.len == 0;
        const kind: ?Kind = blk: {
            var i = depth;
            while (i > 0) {
                i -= 1;
                if (modelKind(p.stack[i])) |k| break :blk k;
            }
            break :blk null;
        };
        switch (what) {
            .FocalLength => p.entry.focal = number(value) orelse 0,
            .FocusDistance => if (number(value)) |d| {
                // Profiles write infinity as "inf" or as some huge distance.
                if (d > 0) p.entry.distance = if (d >= 1000) std.math.inf(f32) else d;
            },
            .ApertureValue => p.entry.aperture = number(value) orelse 0,
            .SensorFormatFactor => p.entry.format_factor = number(value) orelse 0,
            .Make => if (first) {
                p.header.make = try p.unescape(value);
            },
            .Lens => if (first) {
                p.header.lens = try p.unescape(value);
            },
            .LensPrettyName => if (first) {
                p.header.pretty = try p.unescape(value);
            },
            .ProfileName => if (first) {
                p.header.name = try p.unescape(value);
            },
            .CameraRawProfile => if (first) {
                p.header.raw = std.ascii.eqlIgnoreCase(value, "true");
            },
            else => {
                const m = p.entry.models.getPtr(kind orelse return);
                const v = number(value) orelse return;
                switch (what) {
                    .RadialDistortParam1, .VignetteModelParam1 => m.k[0] = v,
                    .RadialDistortParam2, .VignetteModelParam2 => m.k[1] = v,
                    .RadialDistortParam3, .VignetteModelParam3 => m.k[2] = v,
                    .ScaleFactor => m.scale = v,
                    .FocalLengthX => m.focal = if (v > 0) v else null,
                    .ImageXCenter => m.center[0] = v,
                    .ImageYCenter => m.center[1] = v,
                    else => unreachable,
                }
            },
        }
    }

    fn number(s: []const u8) ?f32 {
        const v = std.fmt.parseFloat(f32, s) catch return null;
        return if (std.math.isNan(v)) null else v;
    }

    fn localName(s: []const u8) []const u8 {
        return if (std.mem.findScalarLast(u8, s, ':')) |i| s[i + 1 ..] else s;
    }

    fn unescape(p: *Parser, s: []const u8) ![]const u8 {
        var out = try p.arena.dupe(u8, s);
        var n: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const entities = [_]struct { []const u8, u8 }{ .{ "&amp;", '&' }, .{ "&quot;", '"' }, .{ "&apos;", '\'' }, .{ "&lt;", '<' }, .{ "&gt;", '>' }, .{ "&#39;", '\'' }, .{ "&#34;", '"' } };
            var skip: usize = 1;
            out[n] = s[i];
            for (entities) |e| if (std.mem.startsWith(u8, s[i..], e[0])) {
                out[n] = e[1];
                skip = e[0].len;
            };
            n += 1;
            i += skip;
        }
        return out[0..n];
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

inline fn testEntry(comptime distance: []const u8, comptime k1: []const u8, comptime a1: []const u8) []const u8 {
    return "<rdf:li><rdf:Description stCamera:Make=\"Hasselblad\" stCamera:CameraRawProfile=\"True\" stCamera:Lens=\"XCD 45 II\"" ++
        " stCamera:LensPrettyName=\"Hasselblad XCD 4/45P &amp; co\" stCamera:SensorFormatFactor=\"0.79\" stCamera:FocalLength=\"45\"" ++
        " stCamera:FocusDistance=\"" ++ distance ++ "\" stCamera:ApertureValue=\"6\"><stCamera:AlternateLensNames><rdf:Seq><rdf:li>Other</rdf:li></rdf:Seq></stCamera:AlternateLensNames>" ++
        "<stCamera:PerspectiveModel><rdf:Description stCamera:Version=\"2\" stCamera:RadialDistortParam1=\"" ++ k1 ++ "\">" ++
        "<stCamera:VignetteModel stCamera:VignetteModelParam1=\"" ++ a1 ++ "\"/></rdf:Description></stCamera:PerspectiveModel></rdf:Description></rdf:li>";
}

const test_sensor: Sensor = .{ .w = 8278, .h = 6208, .diagonal = 54.78 };

test "attribute style, interpolated over focus distance" {
    const xml = "<x:xmpmeta><photoshop:CameraProfiles><rdf:Seq>" ++ testEntry("0.5", "0.10", "-1.0") ++ testEntry("10000", "0.02", "-2.0") ++ "</rdf:Seq></photoshop:CameraProfiles></x:xmpmeta>";
    var p: Profile = try .parse(testing.allocator, xml);
    defer p.deinit();
    try testing.expectEqual(2, p.entries.len);
    try testing.expect(p.header.raw);
    try testing.expectEqualStrings("Hasselblad XCD 4/45P & co", p.header.pretty);
    try testing.expectEqualStrings("Other", p.header.alternates[0]);
    try testing.expectEqual([2]f32{ 0.5, std.math.inf(f32) }, p.distances());
    // u at the corner is 27.39 mm / 45 mm.
    const t = (27.39 / 45.0) * (27.39 / 45.0);
    const near = p.resolve(.{ .sensor = test_sensor, .focal = 45, .aperture = 6, .distance = 0.2 });
    try testing.expectApproxEqRel(@as(f32, 0.10 * t), near.distortion[0], 1e-3);
    // One metre is half way to 0.5 m in dioptres.
    const mid = p.resolve(.{ .sensor = test_sensor, .focal = 0, .aperture = 0, .distance = 1 });
    try testing.expectApproxEqRel(@as(f32, 0.06 * t), mid.distortion[0], 1e-3);
    try testing.expectApproxEqRel(@as(f32, -1.5 * t), mid.vignette[0], 1e-3);
    try testing.expect(mid.has_vignette and !mid.has_ca);
}

test "element style with relative focal length and CA" {
    var p: Profile = try .parse(testing.allocator,
        \\<rdf:Seq><rdf:li rdf:parseType="Resource"><stCamera:FocalLength>50</stCamera:FocalLength>
        \\<stCamera:PerspectiveModel rdf:parseType="Resource"><stCamera:FocalLengthX>1.5</stCamera:FocalLengthX><stCamera:ImageXCenter>0.51</stCamera:ImageXCenter>
        \\<stCamera:RadialDistortParam1>-0.2</stCamera:RadialDistortParam1>
        \\<stCamera:ChromaticRedGreenModel rdf:parseType="Resource"><stCamera:ScaleFactor>1.0005</stCamera:ScaleFactor></stCamera:ChromaticRedGreenModel>
        \\<stCamera:ChromaticBlueGreenModel rdf:parseType="Resource"><stCamera:ScaleFactor>0.9995</stCamera:ScaleFactor></stCamera:ChromaticBlueGreenModel>
        \\</stCamera:PerspectiveModel></rdf:li></rdf:Seq>
    );
    defer p.deinit();
    const r = p.resolve(.{ .sensor = .{ .w = 4000, .h = 3000 }, .focal = 50, .aperture = 0, .distance = 1 });
    try testing.expectApproxEqRel(@as(f32, -0.2 * (2500.0 / 6000.0) * (2500.0 / 6000.0)), r.distortion[0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0.51), r.center[0], 1e-6);
    try testing.expect(r.has_ca and !r.has_vignette);
    try testing.expectApproxEqAbs(@as(f32, 1.0005), r.red[0], 1e-6);
}

test "impossible corrections are dropped" {
    const wild: Coefficients = .{ .center = .{ 9, 0.5 }, .distortion = .{ 50, 0, 0 }, .red = .{ 2, 0, 0, 0 }, .has_ca = true, .has_vignette = true, .vignette = .{ -3, 0, 0 } };
    const k = wild.sane();
    try testing.expectEqual([2]f32{ 0.5, 0.5 }, k.center);
    try testing.expectEqual([3]f32{ 0, 0, 0 }, k.distortion);
    try testing.expect(!k.has_ca and !k.has_vignette);
}

test "junk is refused" {
    try testing.expectError(error.NotALensProfile, Profile.parse(testing.allocator, "hello"));
    try testing.expectError(error.NotALensProfile, Profile.parse(testing.allocator, "</a>"));
    try testing.expectError(error.NotALensProfile, Profile.parse(testing.allocator, "<rdf:li><a b=\""));
}
