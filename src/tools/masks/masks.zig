//! Local adjustments: where they apply, and how they are graded.
//!
//! A mask is a gradient, an ellipse or nothing to begin with, and brush strokes
//! that add to or erase from that. It is kept in source pixels, so it stays on
//! the subject whatever is done to the frame. Coverage is drawn into a raster
//! that the viewer, the scopes, thumbnails and exports all read.
const std = @import("std");
const tone = @import("../../tone.zig");
const geo = @import("../frame/geometry.zig");
const parallel = @import("../../parallel.zig");
const local = @import("../detail.zig");
const fog = @import("fog.zig");
const Found = @import("found.zig").Found;
const Sampler = @import("found.zig").Sampler;
const hues = @import("hues.zig");
const Field = @import("../vignette.zig").Field;
const simd = @import("../../simd.zig");
const color = @import("../../color.zig");
const slices = @import("../slices.zig");
const Vec = geo.Vec;

/// How many the user can have.
pub const most = 16;
/// How many can be drawn: those, and those of Smart looks (`Edit.drawn`).
pub const max = most + 12;

/// Added to the grade of the whole picture where the mask covers it.
pub const Grade = struct {
    exposure: f32 = 0,
    contrast: f32 = 0,
    lift: f32 = 0,
    gamma: f32 = 0,
    gain: f32 = 0,
    shadows: f32 = 0,
    highlights: f32 = 0,
    texture: f32 = 0,
    clarity: f32 = 0,
    dehaze: f32 = 0,
    sharpen: f32 = 0,
    blur: f32 = 0,
    /// Density that stray light gave to clear film.
    fog: f32 = 0,
    /// Printed on another grade of paper than the rest, if any.
    printing: ?tone.Printing = null,
    /// Only in color, where `color.Finish.masked` adds all of it up.
    wheels: color.Wheels = .{},
    chroma: color.Chroma = .{},
    /// On top of those of the picture, see `slices.Rings`.
    slices: slices.Slices = .{},

    pub fn mix(g: Grade) local.Mix {
        return .{ .sharpen = g.sharpen, .blur = g.blur, .texture = g.texture, .clarity = g.clarity, .dehaze = g.dehaze };
    }

    pub fn addTo(g: Grade, p: tone.Params) tone.Params {
        var r = p;
        r.exposure += g.exposure;
        if (g.printing) |printing| r.printing = printing;
        r.contrast = std.math.clamp(p.contrast + g.contrast, -2, 2);
        r.gamma = std.math.clamp(p.gamma + g.gamma, -2, 2);
        // Beyond these the curve would turn back on itself.
        inline for (.{ "lift", "gain", "shadows", "highlights" }) |name| {
            @field(r, name) = std.math.clamp(@field(p, name) + @field(g, name), -1, 1);
        }
        return r;
    }

    pub fn isNeutral(g: Grade) bool {
        return std.meta.eql(g, .{});
    }
};

/// What a mask does, in the tools that the same is in for the picture. They have the
/// names of those in `settings.Section`.
pub const Tool = enum {
    grade,
    slices,
    presence,
    detail,

    fn of(comptime field: []const u8) Tool {
        const known = .{ .slices = .slices, .texture = .presence, .clarity = .presence, .dehaze = .presence, .sharpen = .detail, .blur = .detail };
        return if (@hasField(@TypeOf(known), field)) @field(known, field) else .grade;
    }

    pub fn reset(t: Tool, g: *Grade) void {
        const usual: Grade = .{};
        inline for (comptime std.meta.fieldNames(Grade)) |name| if (of(name) == t) {
            @field(g, name) = @field(usual, name);
        };
    }

    pub fn differs(t: Tool, a: *const Grade, b: *const Grade) bool {
        inline for (comptime std.meta.fieldNames(Grade)) |name| if (of(name) == t and !std.meta.eql(@field(a, name), @field(b, name))) return true;
        return false;
    }
};

test "the tools of a mask are set back on their own" {
    const all: Grade = .{ .exposure = 1, .fog = 0.1, .chroma = .{ .hue = 20 }, .slices = .{ .blue = .{ .hue = 1 } }, .dehaze = 0.2, .blur = 0.3 };
    var g = all;
    for (std.enums.values(Tool)) |t| {
        var one = all;
        t.reset(&one);
        for (std.enums.values(Tool)) |other| try std.testing.expectEqual(t == other, other.differs(&one, &all));
        t.reset(&g);
    }
    try std.testing.expect(g.isNeutral());
}

pub const Linear = struct {
    /// Full effect up to here,
    from: Vec = .{ .x = 0, .y = 0 },
    /// and none from here on.
    to: Vec = .{ .x = 0, .y = 1 },

    fn cover(l: Linear, p: Vec) f32 {
        const d = sub(l.to, l.from);
        return 1 - smooth(dot(sub(p, l.from), d) / @max(1e-3, dot(d, d)));
    }
};

pub const Radial = struct {
    center: Vec = .{ .x = 0, .y = 0 },
    /// From the centre to the edge along one axis.
    axis: Vec = .{ .x = 1, .y = 0 },
    /// Radius along the other one.
    other: f32 = 1,
    /// Share of the radius over which the effect fades.
    feather: f32 = 0.5,

    /// From the centre to the edge along the other axis.
    pub fn second(r: Radial) Vec {
        const k = r.other / @max(1e-3, length(r.axis));
        return .{ .x = -r.axis.y * k, .y = r.axis.x * k };
    }

    fn cover(r: Radial, p: Vec) f32 {
        const q = sub(p, r.center);
        const b = r.second();
        const u = dot(q, r.axis) / @max(1e-3, dot(r.axis, r.axis));
        const v = dot(q, b) / @max(1e-3, dot(b, b));
        const feather = std.math.clamp(r.feather, 0.005, 1);
        return 1 - smooth((@sqrt(u * u + v * v) - (1 - feather)) / feather);
    }
};

/// Whole pixels, saved as one line of text rather than thousands.
pub const Points = struct {
    xy: []const [2]i32 = &.{},

    pub fn jsonStringify(p: *const Points, writer: anytype) !void {
        try writer.beginWriteRaw();
        try writer.writer.writeByte('"');
        for (p.xy, 0..) |q, i| try writer.writer.print("{s}{d},{d}", .{ if (i > 0) " " else "", q[0], q[1] });
        try writer.writer.writeByte('"');
        writer.endWriteRaw();
    }

    pub fn jsonParse(arena: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Points {
        const text = try std.json.innerParse([]const u8, arena, source, options);
        var list: std.ArrayList([2]i32) = .empty;
        var it = std.mem.tokenizeScalar(u8, text, ' ');
        while (it.next()) |pair| {
            const comma = std.mem.findScalar(u8, pair, ',') orelse return error.InvalidCharacter;
            try list.append(arena, .{
                std.fmt.parseInt(i32, pair[0..comma], 10) catch return error.InvalidCharacter,
                std.fmt.parseInt(i32, pair[comma + 1 ..], 10) catch return error.InvalidCharacter,
            });
        }
        return .{ .xy = list.items };
    }
};

/// How hard a pen was pressed at each point, 0 to 255. Saved as two hexadecimal
/// digits each.
pub const Pressure = struct {
    levels: []const u8 = &.{},

    pub fn jsonStringify(p: *const Pressure, writer: anytype) !void {
        try writer.beginWriteRaw();
        try writer.writer.print("\"{x}\"", .{p.levels});
        writer.endWriteRaw();
    }

    pub fn jsonParse(arena: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Pressure {
        const text = try std.json.innerParse([]const u8, arena, source, options);
        const levels = try arena.alloc(u8, text.len / 2);
        return .{ .levels = std.fmt.hexToBytes(levels, text) catch return error.InvalidCharacter };
    }
};

/// From places in one scan to those in a scan of another size.
pub const Fit = struct {
    k: f32,
    x: f32,
    y: f32,

    pub fn init(from: Vec, to: Vec) Fit {
        const k = to.x / from.x;
        return .{ .k = k, .x = (to.x - from.x * k) / 2, .y = (to.y - from.y * k) / 2 };
    }
    fn point(f: Fit, p: Vec) Vec {
        return .{ .x = p.x * f.k + f.x, .y = p.y * f.k + f.y };
    }
    pub fn points(f: Fit, arena: std.mem.Allocator, p: Points) !Points {
        const xy = try arena.alloc([2]i32, p.xy.len);
        for (xy, p.xy) |*out, q| {
            const v = f.point(vec(q));
            out.* = .{ @intFromFloat(@round(v.x)), @intFromFloat(@round(v.y)) };
        }
        return .{ .xy = xy };
    }
};

pub const Stroke = struct {
    erase: bool = false,
    radius: f32 = 100,
    /// Share of the radius over which it fades.
    feather: f32 = 0.5,
    opacity: f32 = 1,
    points: Points = .{},
    /// What `opacity` is multiplied by along the way. Empty if it was painted
    /// with a mouse.
    pressure: Pressure = .{},

    /// One for each point, if there are any.
    fn levels(s: *const Stroke) ?[]const u8 {
        const l = s.pressure.levels;
        return if (l.len > 0 and l.len == s.points.xy.len) l else null;
    }
};

pub const Shape = union(enum) {
    linear: Linear,
    radial: Radial,
    /// Only what is painted.
    brush: struct {},
    /// Fog or a band at the edges, as `fog.find` saw it.
    found: Found,
};

/// What the user calls a mask: UTF-8, then zeros, so that it compares as plain
/// data. Empty for the usual name.
pub const Name = struct {
    bytes: [64]u8 = @splat(0),

    /// Cut off between characters if it is too long.
    pub fn of(s: []const u8) Name {
        var n: Name = .{};
        const t = std.mem.trim(u8, s[0 .. std.mem.findScalar(u8, s, 0) orelse s.len], " \t\r\n");
        if (!std.unicode.utf8ValidateSlice(t)) return n;
        var len = @min(t.len, n.bytes.len);
        while (len > 0 and len < t.len and t[len] & 0xc0 == 0x80) len -= 1;
        @memcpy(n.bytes[0..len], t[0..len]);
        return n;
    }
    pub fn slice(n: *const Name) []const u8 {
        return std.mem.sliceTo(&n.bytes, 0);
    }
    pub fn jsonStringify(n: *const Name, writer: anytype) !void {
        try writer.write(n.slice());
    }
    pub fn jsonParse(arena: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Name {
        return .of(try std.json.innerParse([]const u8, arena, source, options));
    }
};

/// Keeps a mask to some of the tones. They are counted before grading, from 0
/// for black to 1 for white, so that it stays on the same things whatever is
/// done to the picture afterwards.
pub const Tones = struct {
    on: bool = false,
    /// Full effect from here
    from: f32 = 0,
    /// to here. 0 and 1 are without a limit.
    to: f32 = 1,
    /// How much further it takes to fade.
    soft: f32 = 0.1,

    /// Those close to one that was picked. Near black or white there is no
    /// limit on that side.
    pub fn around(x: f32) Tones {
        const near = 0.08;
        return .{
            .on = true,
            .from = if (x < 2 * near) 0 else @min(x, 1) - near,
            .to = if (x > 1 - 2 * near) 1 else @max(x, 0) + near,
        };
    }

    pub fn cover(t: Tones, x: f32) f32 {
        const soft = @max(t.soft, 0.005);
        var v: f32 = 1;
        if (t.from > 0) v = smooth((x - t.from) / soft + 1);
        if (t.to < 1) v *= smooth((t.to - x) / soft + 1);
        return v;
    }
};

/// What tones and colors there are where, for masks that are limited to some.
pub const Reading = struct {
    /// Empty if none of the masks needs it. The raster frees it.
    guide: local.Guide = .{},
    tone: tone.Params = .{},
    /// Counts up whenever the guide changes.
    stamp: u32 = 0,
    /// The same for colors. Always empty in monochrome.
    hues: hues.Guide = .{},
    hues_stamp: u32 = 0,

    /// Takes over the guide.
    pub fn setHues(r: *Reading, gpa: std.mem.Allocator, new: hues.Guide) void {
        r.hues.deinit(gpa);
        r.hues = new;
        r.hues_stamp +%= 1;
    }
    fn huesKey(r: *const Reading) ?u32 {
        return if (r.hues.isEmpty()) null else r.hues_stamp;
    }

    fn at(r: *const Reading, p: Vec) f32 {
        return tone.ungraded(r.tone, r.guide.at(p));
    }

    const Key = struct { invert: bool, base: f32, range: f32, stamp: u32 };
    fn key(r: *const Reading, p: tone.Params) Key {
        return .{ .invert = p.invert, .base = p.base, .range = p.range, .stamp = r.stamp };
    }
};

pub const Mask = struct {
    name: Name = .{},
    shape: Shape = .{ .brush = .{} },
    /// Never changed once made, only replaced, so that copies of an edit can
    /// share them. They belong to the document.
    strokes: []const Stroke = &.{},
    /// Everything but what is covered.
    invert: bool = false,
    tones: Tones = .{},
    /// Only in color. In monochrome a mask limited to some covers nothing, as
    /// it would be all over the picture without.
    colors: hues.Limit = .{},
    grade: Grade = .{},

    /// Whether it is nowhere but where the tones or colors say.
    pub fn onlyLimits(m: *const Mask) bool {
        return (m.tones.on or m.colors.on) and m.invert and m.shape == .brush and m.strokes.len == 0;
    }

    /// Whether it covers the same places, whatever the grade.
    fn sameCover(a: Mask, b: Mask) bool {
        return a.invert == b.invert and std.meta.eql(a.tones, b.tones) and std.meta.eql(a.colors, b.colors) and std.meta.eql(a.shape, b.shape) and sameStrokes(a.strokes, b.strokes);
    }

    /// Whether the picture looks the same with either.
    pub fn sameLook(a: Mask, b: Mask) bool {
        return a.sameCover(b) and std.meta.eql(a.grade, b.grade);
    }

    /// Somewhere to show that it is there.
    pub fn anchor(m: *const Mask) ?Vec {
        return switch (m.shape) {
            .linear => |l| .{ .x = (l.from.x + l.to.x) / 2, .y = (l.from.y + l.to.y) / 2 },
            .radial => |r| r.center,
            // There is no middle to a band around the picture.
            .found => null,
            .brush => if (m.strokes.len > 0 and m.strokes[0].points.xy.len > 0) vec(m.strokes[0].points.xy[0]) else null,
        };
    }
};

/// Masks in the order they were added. Unused places hold the default, so that
/// lists can be compared as plain data.
pub const List = struct {
    items: [max]Mask = @splat(.{}),
    len: usize = 0,

    pub fn slice(l: *const List) []const Mask {
        return l.items[0..l.len];
    }
    /// Whether any goes by the tones of the picture.
    pub fn readsTones(l: *const List) bool {
        for (l.slice()) |m| if (m.tones.on) return true;
        return false;
    }
    pub fn readsColors(l: *const List) bool {
        for (l.slice()) |m| if (m.colors.on) return true;
        return false;
    }
    pub fn sameLook(a: *const List, b: *const List) bool {
        if (a.len != b.len) return false;
        for (a.slice(), b.slice()) |x, y| if (!x.sameLook(y)) return false;
        return true;
    }
    pub fn append(l: *List, m: Mask) ?usize {
        if (l.len >= most) return null;
        l.items[l.len] = m;
        l.len += 1;
        return l.len - 1;
    }
    /// One more on top, only to be drawn.
    pub fn lay(l: *List, m: Mask) void {
        l.items[l.len] = m;
        l.len += 1;
    }
    pub fn remove(l: *List, i: usize) void {
        std.mem.copyForwards(Mask, l.items[i .. l.len - 1], l.items[i + 1 .. l.len]);
        l.len -= 1;
        l.items[l.len] = .{};
    }

    /// Move a mask to just before the one now at `gap`, or to the end if `gap`
    /// is `len`. As they add up, the picture stays the same. Returns for each
    /// place where its mask came from.
    pub fn move(l: *List, from: usize, gap: usize) [max]usize {
        var origin: [max]usize = undefined;
        for (&origin, 0..) |*o, i| o.* = i;
        const to = if (gap > from) gap - 1 else gap;
        const first = @min(from, to);
        const end = @max(from, to) + 1;
        const by = if (to > from) 1 else from - to;
        std.mem.rotate(Mask, l.items[first..end], by);
        std.mem.rotate(usize, origin[first..end], by);
        return origin;
    }

    /// A copy for a picture of another size, with the middles matched up.
    pub fn fitted(l: *const List, arena: std.mem.Allocator, from: Vec, to: Vec) !List {
        const f: Fit = .init(from, to);
        var out = l.*;
        for (out.items[0..out.len]) |*m| {
            switch (m.shape) {
                .linear => |*s| s.* = .{ .from = f.point(s.from), .to = f.point(s.to) },
                .radial => |*s| {
                    s.center = f.point(s.center);
                    s.axis = .{ .x = s.axis.x * f.k, .y = s.axis.y * f.k };
                    s.other *= f.k;
                },
                .found => |*s| {
                    const a = f.point(.{ .x = s.box.x0, .y = s.box.y0 });
                    const b = f.point(.{ .x = s.box.x1, .y = s.box.y1 });
                    s.box = .{ .x0 = a.x, .y0 = a.y, .x1 = b.x, .y1 = b.y };
                },
                .brush => {},
            }
            if (m.strokes.len == 0) continue;
            const strokes = try arena.dupe(Stroke, m.strokes);
            for (strokes) |*s| {
                s.radius *= f.k;
                s.points = try f.points(arena, s.points);
                s.pressure.levels = try arena.dupe(u8, s.pressure.levels);
            }
            m.strokes = strokes;
        }
        return out;
    }

    pub fn jsonStringify(l: *const List, writer: anytype) !void {
        try writer.write(l.slice());
    }
    pub fn jsonParse(arena: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !List {
        const items = try std.json.innerParse([]const Mask, arena, source, options);
        if (items.len > most) return error.LengthMismatch;
        var l: List = .{ .len = items.len };
        @memcpy(l.items[0..items.len], items);
        return l;
    }
};

/// How much each mask covers, at a fraction of the size of the source.
pub const Raster = struct {
    /// Source pixels per sample for the viewer and exports.
    pub const detail = 4;

    gpa: std.mem.Allocator,
    w: usize = 0,
    h: usize = 0,
    factor: f32 = detail,
    layers: [max]Layer = @splat(.{}),
    reading: Reading = .{},

    const Layer = struct {
        /// 0 to 65535; enough steps for a faint gradient across the picture.
        cover: []u16 = &.{},
        /// What `cover` shows, if anything.
        mask: ?Mask = null,
        /// What the tones were read from, if it goes by them.
        read: ?Reading.Key = null,
        read_hues: ?u32 = null,
        live: bool = false,
        /// The strokes so far turn a coverage c into c * keep + add.
        keep: []f16 = &.{},
        add: []f16 = &.{},
        painted: []const Stroke = &.{},
        /// Distance to one stroke, squared, and how many of its points count.
        /// With pressure it is what the stroke leaves uncovered. Either way 1 is
        /// out of its reach, and the least one counts.
        stroke: []f32 = &.{},
        drawn: usize = 0,
    };

    pub fn init(gpa: std.mem.Allocator, src_w: usize, src_h: usize, factor: usize) Raster {
        return .{
            .gpa = gpa,
            .w = (src_w + factor - 1) / factor,
            .h = (src_h + factor - 1) / factor,
            .factor = @floatFromInt(factor),
        };
    }

    pub fn deinit(r: *Raster) void {
        r.reading.guide.deinit(r.gpa);
        r.reading.hues.deinit(r.gpa);
        for (&r.layers) |*l| {
            r.gpa.free(l.cover);
            r.gpa.free(l.keep);
            r.gpa.free(l.add);
            r.gpa.free(l.stroke);
            l.* = .{};
        }
    }

    pub fn drawAll(r: *Raster, list: *const List) !void {
        for (list.slice(), 0..) |m, i| _ = try r.draw(i, m, null);
    }

    /// Whether `drawAll` with the same list would change nothing, for a picture
    /// with this film base and range.
    pub fn shows(r: *const Raster, list: *const List, p: tone.Params) bool {
        for (list.slice(), r.layers[0..list.len]) |m, l| {
            if (l.live or l.mask == null or !l.mask.?.sameCover(m)) return false;
            if (m.tones.on and !std.meta.eql(l.read, r.reading.key(p))) return false;
            if (m.colors.on and l.read_hues != r.reading.huesKey()) return false;
        }
        return true;
    }

    /// Bring one layer up to date, with a stroke still being painted on top.
    /// Between calls that one may only grow. Returns whether anything changed.
    pub fn draw(r: *Raster, index: usize, m: Mask, live: ?Stroke) !bool {
        const l = &r.layers[index];
        const n = r.w * r.h;
        const read: ?Reading.Key = if (m.tones.on) r.reading.key(r.reading.tone) else null;
        const read_hues: ?u32 = if (m.colors.on) r.reading.huesKey() else null;
        const same = l.mask != null and l.mask.?.sameCover(m) and std.meta.eql(l.read, read) and l.read_hues == read_hues;
        if (same and !l.live and live == null) return false;
        if (same and l.live and live != null and l.drawn == live.?.points.xy.len) return false;
        l.mask = null; // in case this fails halfway
        if (l.cover.len == 0) l.cover = try r.gpa.alloc(u16, n);
        if (m.strokes.len > 0 or live != null) {
            if (l.keep.len == 0) l.keep = try r.gpa.alloc(f16, n);
            if (l.add.len == 0) {
                l.add = try r.gpa.alloc(f16, n);
                l.painted = &.{};
                @memset(l.keep, 1);
                @memset(l.add, 0);
            }
            if (l.stroke.len == 0) l.stroke = try r.gpa.alloc(f32, n);
        }
        if (l.add.len > 0) {
            // Usually one was added; anything else starts over.
            if (l.painted.len > m.strokes.len or !sameStrokes(l.painted, m.strokes[0..l.painted.len])) {
                l.painted = &.{};
                @memset(l.keep, 1);
                @memset(l.add, 0);
            }
            for (m.strokes[l.painted.len..]) |s| {
                @memset(l.stroke, 1);
                r.paint(l.stroke, s, 0);
                parallel.rows(r.h, Combine{ .r = r, .l = l, .tip = .of(r, s), .erase = s.erase }, Combine.run);
            }
            if (l.painted.len != m.strokes.len) l.live = false; // the buffer was used
            l.painted = m.strokes;
        }
        if (live) |s| {
            if (!l.live) {
                @memset(l.stroke, 1);
                l.drawn = 0;
            }
            r.paint(l.stroke, s, l.drawn);
            l.drawn = s.points.xy.len;
        }
        l.live = live != null;
        parallel.rows(r.h, Finish{ .r = r, .l = l, .m = m, .found = (if (m.shape == .found) m.shape.found else Found{}).sampler(), .tip = if (live) |s| .of(r, s) else null, .erase = if (live) |s| s.erase else false }, Finish.run);
        l.mask = m;
        l.read = read;
        l.read_hues = read_hues;
        return true;
    }

    /// Draw the part of a stroke after its first `done` points.
    fn paint(r: *const Raster, out: []f32, s: Stroke, done: usize) void {
        parallel.rows(r.h, Paint{ .r = r, .out = out, .s = s, .done = done }, Paint.run);
    }

    const Paint = struct {
        r: *const Raster,
        out: []f32,
        s: Stroke,
        done: usize,

        fn run(p: Paint, y0: usize, y1: usize) void {
            const r = p.r;
            const radius = r.reach(p.s);
            const xy = p.s.points.xy;
            const levels = p.s.levels();
            const fade: f32 = Tip.of(r, p.s).feather;
            for (p.done..xy.len) |i| {
                const b = vec(xy[i]);
                const a = if (i > 0) vec(xy[i - 1]) else b;
                const d = sub(b, a);
                const top = @max(y0, r.row(@min(a.y, b.y) - radius, r.h));
                const bottom = @min(y1, r.row(@max(a.y, b.y) + radius, r.h) + 1);
                const left = r.row(@min(a.x, b.x) - radius, r.w);
                const end = @min(r.w, r.row(@max(a.x, b.x) + radius, r.w) + 1);
                if (top >= bottom) continue;
                const n = 8;
                const V = @Vector(n, f32);
                const ramp: V = std.simd.iota(f32, n);
                const len2 = @max(1e-3, dot(d, d));
                const unit = 1 / (radius * radius);
                const to: f32 = if (levels) |l| @as(f32, @floatFromInt(l[i])) / 255 else 1;
                // Pressed harder on the spot, that counts at once.
                const from: f32 = if (levels) |l| (if (dot(d, d) < 1) to else @as(f32, @floatFromInt(l[i - 1])) / 255) else 1;
                // Distances are only compared here, as every place is passed
                // many times; how much that covers is worked out once.
                for (top..bottom) |y| {
                    const start = r.position(left, y);
                    const qy: V = @splat(start.y - a.y);
                    var x = left;
                    while (x < end) : (x += n) {
                        const qx = @as(V, @splat(start.x - a.x + @as(f32, @floatFromInt(x - left)) * r.factor)) + ramp * @as(V, @splat(r.factor));
                        const along = (qx * @as(V, @splat(d.x)) + qy * @as(V, @splat(d.y))) / @as(V, @splat(len2));
                        const t = @min(@max(along, @as(V, @splat(0))), @as(V, @splat(1)));
                        const ox = qx - t * @as(V, @splat(d.x));
                        const oy = qy - t * @as(V, @splat(d.y));
                        const off2 = (ox * ox + oy * oy) * @as(V, @splat(unit));
                        const off: [n]f32 = if (levels == null) off2 else blk: {
                            const one: V = @splat(1);
                            const s = @min(@max((@sqrt(off2) - @as(V, @splat(1 - fade))) / @as(V, @splat(fade)), @as(V, @splat(0))), one);
                            const level = @as(V, @splat(from)) + t * @as(V, @splat(to - from));
                            break :blk one - level * (one - s * s * (@as(V, @splat(3)) - @as(V, @splat(2)) * s));
                        };
                        const line = p.out[y * r.w + x ..][0..@min(n, r.w - x)];
                        if (line.len == n) {
                            line[0..n].* = @min(@as(V, line[0..n].*), @as(V, off));
                        } else for (line, off[0..line.len]) |*o, v| {
                            o.* = @min(o.*, v);
                        }
                    }
                }
            }
        }
    };

    /// How much a stroke covers at a distance, given squared and as a share of
    /// its radius. Going over a place again in one stroke does not add up.
    const Tip = struct {
        feather: f32,
        opacity: f32,
        pressed: bool,

        fn of(r: *const Raster, s: Stroke) Tip {
            // Even a hard edge is as wide as a sample, so as not to be jagged.
            return .{ .feather = std.math.clamp(@max(s.feather, r.factor / r.reach(s)), 0, 1), .opacity = s.opacity, .pressed = s.levels() != null };
        }
        inline fn cover(t: Tip, off2: f32) f32 {
            if (off2 >= 1) return 0;
            if (t.pressed) return t.opacity * (1 - off2);
            return t.opacity * (1 - smooth((@sqrt(off2) - (1 - t.feather)) / t.feather));
        }
    };
    fn reach(r: *const Raster, s: Stroke) f32 {
        return @max(s.radius, r.factor / 2);
    }

    const Combine = struct {
        r: *const Raster,
        l: *Layer,
        tip: Tip,
        erase: bool,

        fn run(j: Combine, y0: usize, y1: usize) void {
            const w = j.r.w;
            for (j.l.keep[y0 * w .. y1 * w], j.l.add[y0 * w .. y1 * w], j.l.stroke[y0 * w .. y1 * w]) |*k, *a, off2| {
                if (off2 >= 1) continue;
                const s: f16 = @floatCast(j.tip.cover(off2));
                k.* *= 1 - s;
                a.* = a.* * (1 - s) + if (j.erase) 0 else s;
            }
        }
    };

    const Finish = struct {
        r: *const Raster,
        l: *Layer,
        m: Mask,
        found: Sampler,
        /// Of the stroke being painted, if there is one.
        tip: ?Tip,
        erase: bool,

        fn run(j: Finish, y0: usize, y1: usize) void {
            const r = j.r;
            for (y0..y1) |y| for (0..r.w) |x| {
                const i = y * r.w + x;
                var v: f32 = switch (j.m.shape) {
                    .linear => |s| s.cover(r.position(x, y)),
                    .radial => |s| s.cover(r.position(x, y)),
                    .found => j.found.cover(r.position(x, y)),
                    .brush => 0,
                };
                if (j.l.add.len > 0) v = v * j.l.keep[i] + j.l.add[i];
                if (j.tip) |tip| {
                    const s = tip.cover(j.l.stroke[i]);
                    v = v * (1 - s) + if (j.erase) 0 else s;
                }
                if (j.m.invert) v = 1 - v;
                if (j.m.tones.on and v > 0 and r.reading.guide.data.len > 0) v *= j.m.tones.cover(r.reading.at(r.position(x, y)));
                if (j.m.colors.on and v > 0) v *= if (r.reading.hues.isEmpty()) 0 else j.m.colors.cover(r.reading.hues.at(r.position(x, y)));
                j.l.cover[i] = @intFromFloat(std.math.clamp(v, 0, 1) * 65535 + 0.5);
            };
        }
    };

    fn position(r: *const Raster, x: usize, y: usize) Vec {
        return .{ .x = (@as(f32, @floatFromInt(x)) + 0.5) * r.factor, .y = (@as(f32, @floatFromInt(y)) + 0.5) * r.factor };
    }
    fn row(r: *const Raster, v: f32, count: usize) usize {
        return @intFromFloat(std.math.clamp(v / r.factor - 0.5, 0, @as(f32, @floatFromInt(count - 1))));
    }

    /// 0 to 1 at a position in source pixels.
    pub fn sample(r: *const Raster, index: usize, p: Vec) f32 {
        const data = r.layers[index].cover;
        if (data.len == 0) return 0;
        const fx = std.math.clamp(p.x / r.factor - 0.5, 0, @as(f32, @floatFromInt(r.w - 1)));
        const fy = std.math.clamp(p.y / r.factor - 0.5, 0, @as(f32, @floatFromInt(r.h - 1)));
        const x: usize = @intFromFloat(fx);
        const y: usize = @intFromFloat(fy);
        const right = @min(x + 1, r.w - 1);
        const below = @min(y + 1, r.h - 1);
        const tx = fx - @floor(fx);
        const ty = fy - @floor(fy);
        const upper = std.math.lerp(value(data[y * r.w + x]), value(data[y * r.w + right]), tx);
        const lower = std.math.lerp(value(data[below * r.w + x]), value(data[below * r.w + right]), tx);
        return std.math.lerp(upper, lower, ty) / 65535;
    }
    inline fn value(v: u16) f32 {
        return @floatFromInt(v);
    }

    /// `sample` along a row, at `x` and `y`.
    pub fn sampleLanes(r: *const Raster, index: usize, x: simd.F, y: f32) simd.F {
        const data = r.layers[index].cover;
        if (data.len == 0) return @splat(0);
        const fx = simd.clamp(x / simd.splat(r.factor) - simd.splat(0.5), 0, @floatFromInt(r.w - 1));
        const fy = std.math.clamp(y / r.factor - 0.5, 0, @as(f32, @floatFromInt(r.h - 1)));
        const ix: simd.U = @intFromFloat(fx);
        const iy: usize = @intFromFloat(fy);
        const right = @min(ix + @as(simd.U, @splat(1)), @as(simd.U, @splat(@intCast(r.w - 1))));
        const below = @min(iy + 1, r.h - 1);
        const tx = fx - @floor(fx);
        const ty = simd.splat(fy - @floor(fy));
        const upper_row = data[iy * r.w ..][0..r.w];
        const lower_row = data[below * r.w ..][0..r.w];
        const upper = simd.lerp(simd.gather(u16, upper_row, ix), simd.gather(u16, upper_row, right), tx);
        const lower = simd.lerp(simd.gather(u16, lower_row, ix), simd.gather(u16, lower_row, right), tx);
        return simd.lerp(upper, lower, ty) / simd.splat(65535);
    }
};

/// The tone curve of the whole picture, then one for each mask. Every one
/// starts from the scan, so a mask can bring back what the first one clips.
/// Must match image_fragment in shaders.metal.
pub const Curves = struct {
    tables: [max + 1]tone.Lut = @splat(.{}),
    count: usize = 0,
    /// Local contrast and sharpness, the same way: overall, then what each mask adds.
    mixes: [max + 1]local.Mix = @splat(.{}),
    shape: local.Shape = .{},
    /// Whether there is any.
    any_local: bool = false,
    /// Exposure each mask takes away, see `fog.clear`.
    fogs: [max]f32 = @splat(0),
    any_fog: bool = false,

    pub fn bake(c: *Curves, p: tone.Params, d: local.Detail, presence: local.Presence, list: *const List) void {
        c.mixes[0] = .of(d, presence);
        c.shape = .init(d, p.invert, p.base, p.range);
        c.any_local = !c.mixes[0].isNone();
        for (list.slice(), c.mixes[1..][0..list.len]) |m, *x| {
            x.* = m.grade.mix();
            c.any_local = c.any_local or !x.isNone();
        }
        c.any_fog = false;
        for (list.slice(), c.fogs[0..list.len]) |m, *f| {
            f.* = if (p.invert) fog.exposure(m.grade.fog) else 0;
            c.any_fog = c.any_fog or f.* != 0;
        }
        bakeTables(c.tables[0 .. list.len + 1], p, list);
        c.count = list.len;
    }

    /// The table of the whole picture, then one for each mask.
    pub fn bakeTables(tables: []tone.Lut, p: tone.Params, list: *const List) void {
        tables[0].bake(p);
        for (list.slice(), tables[1..]) |m, *t| {
            if (m.grade.isNeutral()) t.* = tables[0] else t.bake(m.grade.addTo(p));
        }
    }

    /// What a band of the test strip does differently.
    pub const Band = struct {
        /// Added to log2 of the light just before the tone tables, after
        /// detail and fog. That is where more exposure acts, see `strip.shift`.
        shift: f32 = 0,
        /// Tables to use for its grade of paper, from `bakeTables`.
        tables: ?[]const tone.Lut = null,
    };

    /// `at` is the position in source pixels. Where masks overlap, what they
    /// do adds up.
    pub fn eval(c: *const Curves, raster: ?*const Raster, layers: ?*const local.Layers, transmittance: f32, at: Vec) f32 {
        return c.evalBand(raster, layers, transmittance, at, .{});
    }

    /// The same in a band of the test strip.
    pub fn evalBand(c: *const Curves, raster: ?*const Raster, layers: ?*const local.Layers, transmittance: f32, at: Vec, band: Band) f32 {
        var pos = c.graded(raster, layers, transmittance, at);
        if (band.shift != 0) pos = tone.Lut.positionOf(tone.Lut.lightAt(pos) + band.shift);
        const tables = band.tables orelse &c.tables;
        const plain = tables[0].at(pos);
        const r = raster orelse return plain;
        if (c.count == 0) return plain;
        var v = plain;
        for (tables[1..][0..c.count], 0..) |*t, i| v += r.sample(i, at) * (t.at(pos) - plain);
        return std.math.clamp(v, 0, 1);
    }

    /// Where the light is in the tone tables, after detail and fog.
    pub fn graded(c: *const Curves, raster: ?*const Raster, layers: ?*const local.Layers, transmittance: f32, at: Vec) f32 {
        var pos = tone.Lut.position(transmittance);
        if (c.any_local) if (layers) |l| {
            var m = c.mixes[0];
            if (raster) |r| for (c.mixes[1..][0..c.count], 0..) |x, i| if (!x.isNone()) m.add(x, r.sample(i, at));
            if (!m.isNone()) pos = tone.Lut.positionOf(local.apply(@log2(@max(transmittance, 1e-7)), m, c.shape, l.sample(at)));
        };
        if (c.any_fog) if (raster) |r| {
            var f: f32 = 0;
            for (c.fogs[0..c.count], 0..) |x, i| f += if (x != 0) x * r.sample(i, at) else 0;
            pos = tone.Lut.positionOf(fog.clear(tone.Lut.lightAt(pos), f, c.shape.base));
        };
        return pos;
    }

    /// `eval` of a row of pixels, `light[i]` at `x0 + i` in row `y`, into `out`.
    pub fn evalRow(c: *const Curves, raster: ?*const Raster, layers: ?*const local.Layers, light: []const f16, x0: usize, y: usize, out: []f32) void {
        const at_y = @as(f32, @floatFromInt(y)) + 0.5;
        var i: usize = 0;
        while (i + simd.n <= out.len) : (i += simd.n) {
            const t: simd.F = @floatCast(@as(@Vector(simd.n, f16), light[i..][0..simd.n].*));
            out[i..][0..simd.n].* = c.evalLanes(raster, layers, t, simd.middles(x0 + i), at_y);
        }
        for (out[i..], light[i..out.len], x0 + i..) |*o, t, x| o.* = c.eval(raster, layers, t, .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = at_y });
    }

    /// `eval` at `x` and `y`, step by step the same.
    pub fn evalLanes(c: *const Curves, raster: ?*const Raster, layers: ?*const local.Layers, transmittance: simd.F, x: simd.F, y: f32) simd.F {
        // Each mask, where it is, read once rather than for every use.
        var cover: [max]simd.F = undefined;
        if (raster) |r| for (cover[0..c.count], 0..) |*v, i| {
            v.* = r.sampleLanes(i, x, y);
        };
        var pos = tone.Lut.positionLanes(transmittance);
        if (c.any_local) if (layers) |l| {
            var m: local.MixLanes = .of(c.mixes[0]);
            if (raster != null) for (c.mixes[1..][0..c.count], cover[0..c.count]) |mix, k| if (!mix.isNone()) m.add(mix, k);
            const none = m.isNone();
            if (!@reduce(.And, none)) {
                const lg = simd.log2(@max(transmittance, simd.splat(1e-7)));
                pos = @select(f32, none, pos, tone.Lut.positionOfLanes(local.applyLanes(lg, m, c.shape, l.sampleLanes(x, y))));
            }
        };
        if (c.any_fog) if (raster != null) {
            var f: simd.F = @splat(0);
            for (c.fogs[0..c.count], cover[0..c.count]) |amount, k| f += if (amount != 0) simd.splat(amount) * k else simd.splat(0);
            pos = tone.Lut.positionOfLanes(fog.clearLanes(tone.Lut.lightAtLanes(pos), f, c.shape.base));
        };
        const plain = c.tables[0].atLanes(pos);
        if (raster == null or c.count == 0) return plain;
        var v = plain;
        for (c.tables[1..][0..c.count], cover[0..c.count]) |*t, k| v += k * (t.atLanes(pos) - plain);
        return simd.clamp(v, 0, 1);
    }

    /// The finished tone, before toning: `eval` at `at` in source pixels,
    /// then the vignette at `place` in the frame. The scopes, the tone under
    /// the pointer and thumbnails all go through this, so that a new step on
    /// the finished tones is added here once. Exports interpolate between the
    /// two, so `src/export/export.zig` has its own, and the shader too.
    /// `band` is that of the test strip, if there is one.
    pub fn finished(c: *const Curves, raster: ?*const Raster, layers: ?*const local.Layers, transmittance: f32, at: Vec, band: Band, edges: *const Field, place: Vec) f32 {
        return edges.apply(std.math.clamp(c.evalBand(raster, layers, transmittance, at, band), 0, 1), place);
    }
};

fn sameStrokes(a: []const Stroke, b: []const Stroke) bool {
    if (a.len != b.len) return false;
    if (a.ptr == b.ptr) return true;
    for (a, b) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}

pub fn vec(p: [2]i32) Vec {
    return .{ .x = @floatFromInt(p[0]), .y = @floatFromInt(p[1]) };
}
pub fn sub(a: Vec, b: Vec) Vec {
    return .{ .x = a.x - b.x, .y = a.y - b.y };
}
pub fn dot(a: Vec, b: Vec) f32 {
    return a.x * b.x + a.y * b.y;
}
pub fn length(a: Vec) f32 {
    return @sqrt(dot(a, a));
}
fn smooth(t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    return x * x * (3 - 2 * x);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn p2(x: f32, y: f32) Vec {
    return .{ .x = x, .y = y };
}

test "shapes cover what they should" {
    var r: Raster = .init(testing.allocator, 800, 600, 4);
    defer r.deinit();
    var list: List = .{};
    _ = list.append(.{ .shape = .{ .linear = .{ .from = p2(0, 200), .to = p2(0, 400) } } });
    _ = list.append(.{ .shape = .{ .radial = .{ .center = p2(400, 300), .axis = p2(0, 200), .other = 100, .feather = 0.2 } } });
    _ = list.append(.{ .shape = .{ .radial = .{ .center = p2(400, 300), .axis = p2(0, 200), .other = 100 } }, .invert = true });
    try r.drawAll(&list);
    try testing.expectApproxEqAbs(1, r.sample(0, p2(500, 100)), 1e-3);
    try testing.expectApproxEqAbs(0.5, r.sample(0, p2(20, 300)), 1e-3);
    try testing.expectApproxEqAbs(0, r.sample(0, p2(500, 500)), 1e-3);
    // Taller than wide.
    try testing.expectApproxEqAbs(1, r.sample(1, p2(400, 440)), 1e-3);
    try testing.expectApproxEqAbs(0, r.sample(1, p2(540, 300)), 1e-3);
    try testing.expectApproxEqAbs(0, r.sample(2, p2(400, 300)), 1e-3);
    try testing.expectApproxEqAbs(1, r.sample(2, p2(700, 300)), 1e-3);
}

test "strokes add and erase, and painting live gives the same" {
    const line: Stroke = .{ .radius = 40, .feather = 0.2, .opacity = 0.5, .points = .{ .xy = &.{ .{ 100, 100 }, .{ 300, 100 }, .{ 300, 300 } } } };
    const hole: Stroke = .{ .radius = 30, .feather = 0.2, .erase = true, .points = .{ .xy = &.{.{ 200, 100 }} } };
    var a: Raster = .init(testing.allocator, 800, 600, 4);
    defer a.deinit();
    var m: Mask = .{ .strokes = &.{line} };
    try testing.expect(try a.draw(0, m, null));
    try testing.expect(!try a.draw(0, m, null));
    // Crossing itself at the corner does not add up.
    for ([_]Vec{ p2(150, 100), p2(300, 100), p2(300, 250) }) |p| try testing.expectApproxEqAbs(0.5, a.sample(0, p), 2e-3);
    try testing.expectEqual(0, a.sample(0, p2(600, 400)));
    m.strokes = &.{ line, hole };
    _ = try a.draw(0, m, null);
    try testing.expectApproxEqAbs(0, a.sample(0, p2(200, 100)), 1e-3);
    try testing.expectApproxEqAbs(0.5, a.sample(0, p2(120, 100)), 2e-3);

    var b: Raster = .init(testing.allocator, 800, 600, 4);
    defer b.deinit();
    for (1..line.points.xy.len + 1) |n| {
        var part = line;
        part.points.xy = line.points.xy[0..n];
        try testing.expect(try b.draw(0, .{}, part));
    }
    var list: List = .{};
    _ = list.append(.{});
    try testing.expect(!b.shows(&list, .{}));
    m.strokes = &.{line};
    _ = try a.draw(0, m, null); // back to one, as undo does
    for (a.layers[0].cover, b.layers[0].cover) |x, y| try testing.expectApproxEqAbs(@as(f32, @floatFromInt(x)), @as(f32, @floatFromInt(y)), 40); // 16-bit floats
}

test "pressure sets how much a stroke covers" {
    const pen: Stroke = .{ .radius = 40, .feather = 0.2, .opacity = 0.8, .points = .{ .xy = &.{ .{ 100, 100 }, .{ 300, 100 }, .{ 500, 100 }, .{ 501, 100 }, .{ 501, 100 } } }, .pressure = .{ .levels = &.{ 0, 255, 51, 51, 153 } } };
    var a: Raster = .init(testing.allocator, 800, 200, 4);
    defer a.deinit();
    _ = try a.draw(0, .{ .strokes = &.{pen} }, null);
    try testing.expectApproxEqAbs(0.8, a.sample(0, p2(300, 100)), 0.02);
    try testing.expectApproxEqAbs(0.4, a.sample(0, p2(200, 130)), 0.06);
    try testing.expectApproxEqAbs(0.48, a.sample(0, p2(520, 100)), 0.01); // harder on the spot
    try testing.expectApproxEqAbs(0, a.sample(0, p2(300, 150)), 1e-3);

    var b: Raster = .init(testing.allocator, 800, 200, 4);
    defer b.deinit();
    for (1..pen.points.xy.len + 1) |n| {
        var part = pen;
        part.points.xy = pen.points.xy[0..n];
        part.pressure.levels = pen.pressure.levels[0..n];
        try testing.expect(try b.draw(0, .{}, part));
    }
    for (a.layers[0].cover, b.layers[0].cover) |x, y| try testing.expectApproxEqAbs(@as(f32, @floatFromInt(x)), @as(f32, @floatFromInt(y)), 40);

    // Pressed fully it is the same as a mouse.
    var full = pen;
    full.pressure.levels = &@as([5]u8, @splat(255));
    var plain = pen;
    plain.pressure = .{};
    _ = try a.draw(0, .{ .strokes = &.{full} }, null);
    _ = try b.draw(0, .{ .strokes = &.{plain} }, null);
    for (a.layers[0].cover, b.layers[0].cover) |x, y| try testing.expectApproxEqAbs(@as(f32, @floatFromInt(x)), @as(f32, @floatFromInt(y)), 40);
}

test "masks grade from the scan and add up" {
    var list: List = .{};
    const whole: Mask = .{ .invert = true }; // everything but nothing
    var up = whole;
    up.grade.exposure = -1;
    _ = list.append(up);
    _ = list.append(whole);
    const p: tone.Params = .{ .base = 0, .range = 1, .exposure = 2, .shoulder = 0, .toe = 0 };
    const c = try testing.allocator.create(Curves);
    defer testing.allocator.destroy(c);
    c.* = .{};
    c.bake(p, .{}, .{}, &list);
    var r: Raster = .init(testing.allocator, 80, 60, 4);
    defer r.deinit();
    try r.drawAll(&list);
    const t = std.math.pow(f32, 10, -0.75);
    try testing.expectEqual(1, c.eval(null, null, t, p2(40, 30))); // clipped
    var less = p;
    less.exposure = 1;
    try testing.expectApproxEqAbs(tone.apply(less, t), c.eval(&r, null, t, p2(40, 30)), 1e-3);
    list.items[1].grade.exposure = -1.5;
    c.bake(p, .{}, .{}, &list);
    try testing.expect(c.eval(&r, null, t, p2(40, 30)) < tone.apply(less, t));
}

test "fog is taken away inside its mask, and only in negatives" {
    var list: List = .{};
    _ = list.append(.{ .shape = .{ .linear = .{ .from = p2(0, 0), .to = p2(80, 0) } }, .grade = .{ .fog = 0.3 } });
    var r: Raster = .init(testing.allocator, 80, 60, 1);
    defer r.deinit();
    try r.drawAll(&list);
    const p: tone.Params = .{ .invert = true, .base = -0.6, .range = 1.4 };
    var c: Curves = .{};
    c.bake(p, .{}, .{}, &list);
    try testing.expect(c.any_fog and !c.any_local);
    const t = std.math.pow(f32, 10, -0.6 - 0.35);
    const at = p2(0, 30);
    const f = r.sample(0, at) * fog.exposure(0.3);
    const cleared = @exp2(fog.clear(@log2(t), f, @log2(@as(f32, 10)) * p.base));
    try testing.expectApproxEqAbs(tone.apply(p, cleared), c.eval(&r, null, t, at), 3e-3);
    try testing.expect(c.eval(&r, null, t, at) < tone.apply(p, t) - 0.03);
    try testing.expectApproxEqAbs(tone.apply(p, t), c.eval(&r, null, t, p2(79.5, 30)), 2e-3);
    var q = p;
    q.invert = false;
    c.bake(q, .{}, .{}, &list);
    try testing.expect(!c.any_fog);
}

test "shifted light is more exposure, also where fog and dehaze are taken away" {
    var list: List = .{};
    _ = list.append(.{ .invert = true, .grade = .{ .fog = 0.2, .dehaze = -0.5 } });
    var r: Raster = .init(testing.allocator, 80, 60, 4);
    defer r.deinit();
    try r.drawAll(&list);
    var layers: local.Layers = .{ .gpa = testing.allocator };
    defer layers.deinit();
    const p: tone.Params = .{ .invert = true, .base = -0.6, .range = 1.4 };
    const c = try testing.allocator.create(Curves);
    defer testing.allocator.destroy(c);
    const brighter = try testing.allocator.create(Curves);
    defer testing.allocator.destroy(brighter);
    c.* = .{};
    brighter.* = .{};
    c.bake(p, .{}, .{}, &list);
    var q = p;
    q.exposure += 1.5;
    brighter.bake(q, .{}, .{}, &list);
    // A negative gets denser with more exposure, as `strip.shift` says.
    const shift = -1.5 * tone.film_gamma;
    for ([_]f32{ -0.7, -1.0, -1.4 }) |d| {
        const t = std.math.pow(f32, 10, d);
        try testing.expectApproxEqAbs(brighter.eval(&r, &layers, t, p2(40, 30)), c.evalBand(&r, &layers, t, p2(40, 30), .{ .shift = shift }), 2e-3);
    }
}

test "a band with another grade is the picture on that grade, but for masks with their own" {
    var list: List = .{};
    _ = list.append(.{ .shape = .{ .linear = .{ .from = p2(0, 0), .to = p2(80, 0) } }, .grade = .{ .exposure = -1 } });
    _ = list.append(.{ .shape = .{ .linear = .{ .from = p2(0, 0), .to = p2(0, 60) } }, .grade = .{ .printing = .{ .grade = 0 } } });
    var r: Raster = .init(testing.allocator, 80, 60, 1);
    defer r.deinit();
    try r.drawAll(&list);
    const p: tone.Params = .{ .invert = true, .base = -0.6, .range = 1.4, .printing = .{ .split = true } };
    var q = p;
    q.printing = .{ .grade = 4 };
    const c = try testing.allocator.create(Curves);
    defer testing.allocator.destroy(c);
    const harder = try testing.allocator.create(Curves);
    defer testing.allocator.destroy(harder);
    c.* = .{};
    harder.* = .{};
    c.bake(p, .{}, .{}, &list);
    harder.bake(q, .{}, .{}, &list);
    const tables = try testing.allocator.alloc(tone.Lut, list.len + 1);
    defer testing.allocator.free(tables);
    Curves.bakeTables(tables, q, &list);
    for ([_]f32{ -0.7, -1.0, -1.4 }) |d| for ([_]f32{ 5, 40, 75 }) |x| {
        const t = std.math.pow(f32, 10, d);
        try testing.expectEqual(harder.eval(&r, null, t, p2(x, 20)), c.evalBand(&r, null, t, p2(x, 20), .{ .tables = tables }));
    };
}

test "a found map covers and moves to a scan of another size" {
    const json =
        \\{"box":{"x0":0,"y0":0,"x1":80,"y1":60},"map":"AQACAAIAAAD//wAA//8="}
    ;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const found = try std.json.parseFromSliceLeaky(Found, arena.allocator(), json, .{});
    var list: List = .{};
    _ = list.append(.{ .shape = .{ .found = found } });
    var r: Raster = .init(testing.allocator, 80, 60, 1);
    defer r.deinit();
    try r.drawAll(&list);
    try testing.expectApproxEqAbs(0.25, r.sample(0, p2(20, 30)), 0.02);
    try testing.expectApproxEqAbs(1, r.sample(0, p2(79, 30)), 0.02);
    try testing.expect(r.shows(&list, .{}));
}

test "removing keeps lists comparable" {
    var l: List = .{};
    _ = l.append(.{ .invert = true });
    const one = l;
    _ = l.append(.{ .grade = .{ .gain = 1 } });
    l.remove(1);
    try testing.expect(std.meta.eql(one, l));
    l.remove(0);
    try testing.expect(std.meta.eql(List{}, l));
}

test "moving a mask takes the others along" {
    var list: List = .{};
    for ([_]f32{ 0, 1, 2, 3 }) |x| _ = list.append(.{ .grade = .{ .exposure = x } });
    const start = list;
    for ([_]struct { usize, usize, [4]f32 }{
        .{ 0, 4, .{ 1, 2, 3, 0 } },
        .{ 3, 0, .{ 3, 0, 1, 2 } },
        .{ 1, 3, .{ 0, 2, 1, 3 } },
        .{ 2, 1, .{ 0, 2, 1, 3 } },
        .{ 2, 2, .{ 0, 1, 2, 3 } },
        .{ 2, 3, .{ 0, 1, 2, 3 } },
    }) |case| {
        list = start;
        const origin = list.move(case[0], case[1]);
        for (list.slice(), origin[0..4], case[2]) |m, from, x| {
            try testing.expectEqual(x, m.grade.exposure);
            try testing.expectEqual(x, @as(f32, @floatFromInt(from)));
        }
    }
}

test "names are trimmed and cut between characters" {
    const n: Name = .of("  Sky – öinen taivas \n");
    try std.testing.expectEqualStrings("Sky – öinen taivas", n.slice());
    const long: Name = .of("aöööööööööööööööööööööööööööööööööööööööö");
    try std.testing.expectEqual(63, long.slice().len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(long.slice()));
    try std.testing.expectEqualStrings("", (Name.of(" ")).slice());
}

test "a mask can be kept to some tones" {
    const t: Tones = .{ .on = true, .from = 0.5, .to = 0.7, .soft = 0.1 };
    for ([_][2]f32{ .{ 0.3, 0 }, .{ 0.45, 0.5 }, .{ 0.5, 1 }, .{ 0.7, 1 }, .{ 0.75, 0.5 }, .{ 0.9, 0 } }) |v| try testing.expectApproxEqAbs(v[1], t.cover(v[0]), 1e-4);
    // Without limits at the ends, even beyond the range of the film.
    try testing.expectEqual(1, (Tones{ .on = true, .from = 0.5 }).cover(1.4));
    try testing.expectEqual(1, (Tones{ .on = true, .to = 0.5 }).cover(-0.4));

    // Clear film on the left and dense film on the right, both grainy.
    const w = 800;
    const pixels = try testing.allocator.alloc(f16, w * 600);
    defer testing.allocator.free(pixels);
    var random: std.Random.DefaultPrng = .init(1);
    for (pixels, 0..) |*v, i| v.* = @floatCast(@as(f32, if (i % w < w / 2) 0.5 else 0.05) * @exp2(0.4 * random.random().floatNorm(f32)));
    var r: Raster = .init(testing.allocator, w, 600, 4);
    defer r.deinit();
    r.reading = .{ .guide = try .of(testing.allocator, pixels, w), .tone = .{ .base = -0.3, .range = 1.25 } };
    var list: List = .{};
    _ = list.append(.{ .invert = true, .tones = .{ .on = true, .from = 0.5 } });
    try testing.expect(list.items[0].onlyLimits());
    _ = list.append(.{ .shape = .{ .linear = .{ .from = p2(0, 200), .to = p2(0, 400) } }, .tones = .{ .on = true, .to = 0.4 } });
    try r.drawAll(&list);
    // Grain leaves no holes, and the contour stays where it is.
    for (0..100) |i| {
        const y: f32 = @floatFromInt(20 + 5 * i);
        try testing.expectEqual(0, r.sample(0, p2(380, y)));
        try testing.expectApproxEqAbs(1, r.sample(0, p2(420, y)), 1e-3);
    }
    // Both the shape and the tones have to agree.
    try testing.expectApproxEqAbs(1, r.sample(1, p2(200, 100)), 1e-3);
    try testing.expectEqual(0, r.sample(1, p2(600, 100)));
    try testing.expectEqual(0, r.sample(1, p2(200, 500)));

    // The grade makes no difference, but the film base and range do.
    var p = r.reading.tone;
    p.exposure = 1;
    try testing.expect(r.shows(&list, p));
    p.range = 2;
    try testing.expect(!r.shows(&list, p));
    try testing.expect(!try r.draw(0, list.items[0], null));
    r.reading.tone = p;
    try testing.expect(try r.draw(0, list.items[0], null));
    r.reading.stamp += 1;
    try testing.expect(try r.draw(0, list.items[0], null));
}

test "tones are the same as those the picture is made from" {
    for ([_]bool{ true, false }) |invert| {
        const p: tone.Params = .{ .invert = invert, .base = -0.2, .range = 1.3, .toe = 0, .shoulder = 0 };
        for ([_]f32{ 0.05, 0.1, 0.3, 0.6 }) |t| try testing.expectApproxEqAbs(tone.apply(p, t), tone.ungraded(p, @log2(t)), 1e-5);
        for ([_]f32{ 0.1, 0.5, 0.9 }) |x| try testing.expectApproxEqAbs(x, tone.ungraded(p, tone.lightOf(p, x)), 1e-5);
    }
}

test "a mask can be kept to some colors" {
    var r: Raster = .init(testing.allocator, 64, 32, 4);
    defer r.deinit();
    var list: List = .{};
    _ = list.append(.{ .invert = true, .colors = .{ .on = true, .hue = 90, .width = 40 } });
    try testing.expect(list.items[0].onlyLimits() and list.readsColors());
    // Without colors, as in monochrome, there is nothing in it.
    try r.drawAll(&list);
    try testing.expectEqual(0, r.sample(0, p2(10, 10)));
    // Green on the right, and red on the left.
    var guide: hues.Guide = .{ .w = 16, .h = 8, .factor = 4 };
    for (&guide.data) |*plane| plane.* = try testing.allocator.alloc(f32, 16 * 8);
    for (guide.data[0], guide.data[1], 0..) |*a, *b, i| {
        a.* = if (i % 16 < 8) 0.1 else 0;
        b.* = if (i % 16 < 8) 0 else 0.1;
    }
    r.reading.setHues(testing.allocator, guide);
    try testing.expect(!r.shows(&list, .{}));
    try r.drawAll(&list);
    try testing.expect(r.shows(&list, .{}));
    try testing.expectEqual(0, r.sample(0, p2(10, 10)));
    try testing.expectApproxEqAbs(1, r.sample(0, p2(54, 10)), 1e-3);
}
