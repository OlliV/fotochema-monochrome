//! Finds the sky in a picture, for Smart looks.
//!
//! A neural network (src/platform/skyseg.m) sees the whole picture at 320 by 320 pixels
//! and says where the sky is. That is too coarse for roofs and branches, so its edges are
//! then moved to those of the picture, with a guided filter (He and others, 2010). What is
//! found is kept in the edit, and never worked out again.
//!
//! Everything it needs is copied first, so that the picture can change meanwhile.
const std = @import("std");
const c = @import("c");
const Sampler = @import("../masks/found.zig").Sampler;
const crowd = @import("crowd.zig");
const geo = @import("../../core/geometry/geometry.zig");
const models = @import("../../platform/models.zig");
const parallel = @import("../../core/parallel.zig");
const tone = @import("../tone/tone.zig");
const modes = @import("../../document/modes.zig");
const settings = @import("../../document/settings.zig");
const toning = @import("../monochrome/toning.zig");
const thumbnail = @import("../../app/browser/thumbnail.zig");
const Document = @import("../../document/document.zig").Document;
const Edit = @import("../../document/edits/edit.zig").Edit;
const Projection = @import("../../core/geometry/warp.zig").Projection;
const Rect = geo.Rect;

/// The one that looks, which is the newest there is. Older ones stay known, as edits name them.
pub fn model() usize {
    return models.newest(.sky);
}
pub const side: comptime_int = c.FC_SKY_SIDE;

/// Values along the longer side of the map. Finer than that the raster of masks isn't
/// for most cameras either.
const long = 1536;
/// How far the edges are moved at most, as a part of that.
const reach = 0.016;
/// How much contrast, squared, makes an edge.
const faint = 2e-3;

pub const Answer = union(enum) {
    found: struct {
        place: crowd.Place,
        /// How much of the picture it is.
        share: f32,
    },
    none,
    /// So dark that the network sees sky anywhere.
    dark,
    failed,
};

/// Darker on average than this, as shown on a screen, is too dark.
const darkest = 0.03;
/// Less than this part of the picture is most likely something else.
const least = 0.015;
/// The network is sure of nearly all of a real sky. With more than this that it isn't sure of,
/// for each part that it is, it has only seen something like one.
const doubt = 0.35;

/// A picture to look at, for the sky or for people (people.zig).
pub const Ask = struct {
    /// Red, green and blue, as on a screen, of `frame`, which is upright.
    picture: [3 * side * side]f32,
    frame: Rect,
    /// The same picture with its own proportions, and as it is now, with all that was done to it.
    shown: thumbnail.Thumb,
    now: thumbnail.Thumb,
    /// From places in the source to those in the frame.
    to_frame: Projection,
    /// How light it is in more detail, with the middles of the first and last in the corners
    /// of `box`, in the source.
    guide: []f32,
    w: usize,
    h: usize,
    box: Rect,
    /// For features of faces, which are small.
    fine: ?Fine = null,

    pub fn deinit(a: *Ask, gpa: std.mem.Allocator) void {
        if (a.fine) |*f| f.deinit(gpa);
        gpa.free(a.guide);
        gpa.destroy(a);
    }

    fn brightness(a: *const Ask) f32 {
        var sum: f64 = 0;
        for (0..side * side) |i| sum += 0.2126 * a.picture[i] + 0.7152 * a.picture[side * side + i] + 0.0722 * a.picture[2 * side * side + i];
        return @floatCast(sum / (side * side));
    }
};

/// The picture in more detail, in linear light. In greys all three planes are the same.
pub const Fine = struct {
    planes: [3][]const f32,
    w: usize,
    h: usize,
    /// As for `Ask.guide`.
    box: Rect,
    /// Source pixels for one of these.
    step: f32,

    const long = 3072;

    fn deinit(f: *const Fine, gpa: std.mem.Allocator) void {
        gpa.free(f.planes[0]);
        if (f.planes[1].ptr != f.planes[0].ptr) for (f.planes[1..]) |p| gpa.free(p);
    }

    fn of(gpa: std.mem.Allocator, d: *const Document, e: *const Edit, area: Rect) !Fine {
        const mode = modes.of(e.medium);
        const src_w = d.source.info.width;
        if (mode.channels == .one) {
            const g = try smaller(gpa, d.pixels, src_w, mode.film and e.tone.invert, area, Fine.long);
            return .{ .planes = @splat(g.data), .w = g.w, .h = g.h, .box = g.box, .step = @floatFromInt(g.step) };
        }
        const from = d.cameraPlanes() orelse return error.NotDrawn;
        var planes: [3][]f32 = undefined;
        var n: usize = 0;
        errdefer for (planes[0..n]) |p| gpa.free(p);
        var last: Smaller = undefined;
        for (&planes, from) |*p, plane| {
            last = try smaller(gpa, plane, src_w, false, area, Fine.long);
            p.* = last.data;
            n += 1;
        }
        try d.finishPlain(gpa, e, planes, last.w);
        return .{ .planes = .{ planes[0], planes[1], planes[2] }, .w = last.w, .h = last.h, .box = last.box, .step = @floatFromInt(last.step) };
    }
};

const Smaller = struct { data: []f32, w: usize, h: usize, box: Rect, step: usize };

/// The light in `area` of the scan, as tones from 0 at its darkest to 1, for `Ask.guide`.
pub fn guideOf(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize, negative: bool, area: Rect) !Smaller {
    const out = try smaller(gpa, pixels, src_w, negative, area, long);
    errdefer gpa.free(out.data);
    try stretch(gpa, out.data);
    return out;
}

/// That light as it is, with at most `side_long` values along the longer side.
fn smaller(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize, negative: bool, area: Rect, side_long: usize) !Smaller {
    const src_h = pixels.len / src_w;
    const x0: usize = @intFromFloat(std.math.clamp(area.x0, 0, @as(f32, @floatFromInt(src_w - 2))));
    const y0: usize = @intFromFloat(std.math.clamp(area.y0, 0, @as(f32, @floatFromInt(src_h - 2))));
    const x1: usize = @intFromFloat(std.math.clamp(area.x1, @as(f32, @floatFromInt(x0 + 2)), @as(f32, @floatFromInt(src_w))));
    const y1: usize = @intFromFloat(std.math.clamp(area.y1, @as(f32, @floatFromInt(y0 + 2)), @as(f32, @floatFromInt(src_h))));
    // No larger than leaves two each way.
    const step = @max(1, @min(std.math.divCeil(usize, @max(x1 - x0, y1 - y0), side_long) catch unreachable, @min(x1 - x0, y1 - y0) / 2));
    const w = (x1 - x0) / step;
    const h = (y1 - y0) / step;
    const data = try gpa.alloc(f32, w * h);
    errdefer gpa.free(data);
    const Work = struct {
        pixels: []const f16,
        src_w: usize,
        x0: usize,
        y0: usize,
        step: usize,
        w: usize,
        data: []f32,
        negative: bool,
        fn rows(j: *const @This(), from: usize, to: usize) void {
            for (from..to) |y| for (j.data[y * j.w ..][0..j.w], 0..) |*o, x| {
                var sum: f32 = 0;
                for (0..j.step) |k| for (j.pixels[(j.y0 + y * j.step + k) * j.src_w + j.x0 + x * j.step ..][0..j.step]) |v| {
                    sum += v;
                };
                const light = @max(1e-5, sum / @as(f32, @floatFromInt(j.step * j.step)));
                // The scene gave film its density.
                o.* = if (j.negative) std.math.pow(f32, light, -1.0 / tone.film_gamma) else light;
            };
        }
    };
    parallel.balanced(h, &Work{ .pixels = pixels, .src_w = src_w, .x0 = x0, .y0 = y0, .step = step, .w = w, .data = data, .negative = negative }, Work.rows);
    const middle = @as(f32, @floatFromInt(step)) / 2;
    const fx: f32 = @floatFromInt(x0);
    const fy: f32 = @floatFromInt(y0);
    return .{ .data = data, .w = w, .h = h, .step = step, .box = .{
        .x0 = fx + middle,
        .y0 = fy + middle,
        .x1 = fx + @as(f32, @floatFromInt(w * step)) - middle,
        .y1 = fy + @as(f32, @floatFromInt(h * step)) - middle,
    } };
}

/// Light to tones that fill the range, whatever the exposure, with dark ones further apart.
fn stretch(gpa: std.mem.Allocator, data: []f32) !void {
    const few = try gpa.alloc(f32, @min(data.len, 20000));
    defer gpa.free(few);
    for (few, 0..) |*o, i| o.* = data[i * data.len / few.len];
    std.mem.sort(f32, few, {}, std.sort.asc(f32));
    const root = struct {
        fn root(v: f32) f32 {
            return std.math.pow(f32, v, 1.0 / 2.4);
        }
    }.root;
    const top = @max(1e-9, few[(few.len - 1) * 99 / 100]);
    const lo = root(few[few.len / 100] / top);
    const range = @max(0.02, 1 - lo);
    for (data) |*v| v.* = std.math.pow(f32, std.math.clamp((root(v.* / top) - lo) / range, 0, 1), 0.6);
}

/// Scales one plane to fill `side` by `side`, averaging what becomes one pixel.
pub fn squeeze(out: *[side * side]f32, in: []const f32, w: usize, h: usize) void {
    for (0..side) |y| for (0..side) |x| {
        const wx = Window.of(x, w);
        const wy = Window.of(y, h);
        var sum: f32 = 0;
        var all: f32 = 0;
        for (wy.from..wy.to) |j| for (wx.from..wx.to) |i| {
            const k = wx.weight(i) * wy.weight(j);
            sum += k * in[j * w + i];
            all += k;
        };
        out[y * side + x] = sum / all;
    };
}
const Window = struct {
    middle: f32,
    half: f32,
    from: usize,
    to: usize,

    fn of(i: usize, n: usize) Window {
        const k = @as(f32, @floatFromInt(n)) / side;
        const middle = (@as(f32, @floatFromInt(i)) + 0.5) * k;
        const half = @max(1, k);
        return .{
            .middle = middle,
            .half = half,
            .from = @intFromFloat(@max(0, @round(middle - half))),
            .to = @intFromFloat(std.math.clamp(@round(middle + half), 1, @as(f32, @floatFromInt(n)))),
        };
    }
    fn weight(s: Window, i: usize) f32 {
        return @max(1e-4, 1 - @abs(@as(f32, @floatFromInt(i)) + 0.5 - s.middle) / s.half);
    }
};

/// For pictures without toning.
pub fn greys() @TypeOf(toning.Table.of(.{}).palette()) {
    return toning.Table.of(.{}).palette();
}

/// Copies what it takes to find something in an open picture, which has to be drawn. The
/// picture is as it was before it was worked on, but for exposure, and straight as the
/// camera or the film was held. `fine` is for the features of faces.
pub fn askOf(gpa: std.mem.Allocator, d: *const Document, fine: bool) !*Ask {
    var e = settings.before(&d.edit, d.origin());
    e.tone.exposure = d.edit.tone.exposure;
    e.lens.enabled = false;
    e.original.enabled = false;
    const mode = modes.of(e.medium);
    const g = &e.geometry;
    g.angle = 0;
    g.punch = 1;
    g.perspective = .{};
    g.crop = g.full();
    // The holder and the edge of the film aren't part of the picture.
    if (mode.film and d.edit.geometry.isCropped()) {
        const all = g.crop;
        const r = g.carried(d.edit.geometry.crop, d.edit.geometry);
        const inside: Rect = .{ .x0 = @max(r.x0, all.x0), .y0 = @max(r.y0, all.y0), .x1 = @min(r.x1, all.x1), .y1 = @min(r.y1, all.y1) };
        if (inside.width() > 16 and inside.height() > 16) g.crop = inside;
    }
    const out = try gpa.create(Ask);
    errdefer gpa.destroy(out);
    const shown = &out.shown;
    try thumbnail.sketch(gpa, shown, d, &e);
    var now = d.edit;
    now.smart = .{};
    now.geometry = e.geometry;
    now.original = e.original;
    now.lens = e.lens;
    try thumbnail.sketch(gpa, &out.now, d, &now);
    const plane = try gpa.alloc(f32, shown.w * shown.h);
    defer gpa.free(plane);
    const a = g.toSource(.{ .x = g.crop.x0, .y = g.crop.y0 });
    const b = g.toSource(.{ .x = g.crop.x1, .y = g.crop.y1 });
    const area: Rect = .{ .x0 = @min(a.x, b.x), .y0 = @min(a.y, b.y), .x1 = @max(a.x, b.x), .y1 = @max(a.y, b.y) };
    const guide = try guideOf(gpa, d.pixels, d.source.info.width, mode.film and e.tone.invert, area);
    errdefer gpa.free(guide.data);
    out.fine = if (fine) try .of(gpa, d, &e, area) else null;
    out.frame = g.crop;
    out.to_frame = g.frameToSource().inverse();
    out.guide = guide.data;
    out.w = guide.w;
    out.h = guide.h;
    out.box = guide.box;
    for (0..3) |k| {
        for (plane, 0..) |*v, i| v.* = shown.rgb(&greys()[0], i % shown.w, i / shown.w)[k] / 255;
        squeeze(out.picture[k * side * side ..][0 .. side * side], plane, shown.w, shown.h);
    }
    return out;
}

/// What to call the model that found something. Null if only a newer version of the app
/// knows it, or if none did.
pub fn nameOf(id: []const u8) ?[]const u8 {
    return std.mem.span(models.about(models.known(.sky, id) orelse return null).name);
}

/// Any thread.
pub fn find(gpa: std.mem.Allocator, ask: *const Ask) Answer {
    if (ask.brightness() < darkest) return .dark;
    const at = models.path(model());
    if (at.len == 0) return .failed;
    const net = c.fc_sky_open(@intCast(model()), at.ptr) orelse return .failed;
    defer c.fc_sky_close(net);
    const seen = gpa.alloc(f32, side * side) catch return .failed;
    defer gpa.free(seen);
    if (!c.fc_sky_run(net, &ask.picture, seen.ptr)) return .failed;
    return judge(gpa, ask, seen) catch .failed;
}

fn judge(gpa: std.mem.Allocator, ask: *const Ask, seen: []const f32) !Answer {
    var sure: f32 = 0;
    var unsure: f32 = 0;
    for (seen) |v| {
        if (v > 0.5) sure += 1;
        if (v > 0.1 and v < 0.9) unsure += 1;
    }
    if (sure < least * @as(f32, side * side) or unsure > doubt * sure) return .none;
    const cover = try refined(gpa, ask, seen);
    defer gpa.free(cover);
    var sum: f64 = 0;
    for (cover) |v| sum += v;
    const share: f32 = @floatCast(sum / @as(f64, @floatFromInt(cover.len)));
    if (share < least) return .none;
    return .{ .found = .{ .place = .{ .where = .{ .box = ask.box, .map = try .pack(gpa, ask.w, ask.h, cover), .model = models.nameOf(model()) } }, .share = share } };
}

fn refined(gpa: std.mem.Allocator, ask: *const Ask, seen: []const f32) ![]f32 {
    const n = ask.w * ask.h;
    const all = try gpa.alloc(f32, 5 * n);
    defer gpa.free(all);
    const rough, const light, const both, const square, const room = .{ all[0..n], all[n..][0..n], all[2 * n ..][0..n], all[3 * n ..][0..n], all[4 * n ..][0..n] };
    const out = try gpa.alloc(f32, n);
    errdefer gpa.free(out);
    const size = ask.w;
    const radius: usize = @max(2, @as(usize, @intFromFloat(@round(reach * @as(f32, @floatFromInt(@max(ask.w, ask.h)))))));
    for (0..ask.h) |y| for (0..size) |x| {
        const i = y * size + x;
        const p = ask.to_frame.apply(.{
            .x = std.math.lerp(ask.box.x0, ask.box.x1, @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(size - 1))),
            .y = std.math.lerp(ask.box.y0, ask.box.y1, @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(ask.h - 1))),
        });
        const v = sample(seen, (p.x - ask.frame.x0) / ask.frame.width(), (p.y - ask.frame.y0) / ask.frame.height());
        const g = ask.guide[i];
        rough[i] = v;
        light[i] = g;
        both[i] = g * v;
        square[i] = g * g;
    };
    for ([_][]f32{ rough, light, both, square }) |plane| blur(plane, room, size, radius);
    // In each window the sky is a line over how light it is.
    for (rough, light, both, square) |*r, *l, b, s| {
        const k = (b - l.* * r.*) / (s - l.* * l.* + faint);
        r.* -= k * l.*;
        l.* = k;
    }
    blur(rough, room, size, radius);
    blur(light, room, size, radius);
    // The filter leaves a faint veil on both sides.
    for (out, light, rough, ask.guide) |*o, k, b, g| o.* = std.math.clamp((k * g + b - 0.1) / 0.8, 0, 1);
    return out;
}

fn sample(seen: []const f32, u: f32, v: f32) f32 {
    const x = std.math.clamp(u * side - 0.5, 0, side - 1);
    const y = std.math.clamp(v * side - 0.5, 0, side - 1);
    const i: usize = @min(side - 2, @as(usize, @intFromFloat(x)));
    const j: usize = @min(side - 2, @as(usize, @intFromFloat(y)));
    const t = x - @as(f32, @floatFromInt(i));
    const upper = std.math.lerp(seen[j * side + i], seen[j * side + i + 1], t);
    const lower = std.math.lerp(seen[(j + 1) * side + i], seen[(j + 1) * side + i + 1], t);
    return std.math.lerp(upper, lower, y - @as(f32, @floatFromInt(j)));
}

/// The mean of what is within `radius` each way, as far as there is anything.
pub fn blur(data: []f32, room: []f32, w: usize, radius: usize) void {
    const h = data.len / w;
    const Work = struct {
        in: []const f32,
        out: []f32,
        w: usize,
        h: usize,
        radius: usize,
        fn across(j: *const @This(), from: usize, to: usize) void {
            for (from..to) |y| line(j.in[y * j.w ..], j.out[y * j.w ..], j.w, 1, j.radius);
        }
        fn down(j: *const @This(), from: usize, to: usize) void {
            for (from..to) |x| line(j.in[x..], j.out[x..], j.h, j.w, j.radius);
        }
        fn line(in: []const f32, out: []f32, n: usize, step: usize, r: usize) void {
            var sum: f64 = 0;
            for (0..@min(r, n)) |i| sum += in[i * step];
            for (0..n) |i| {
                if (i + r < n) sum += in[(i + r) * step];
                if (i > r) sum -= in[(i - r - 1) * step];
                out[i * step] = @floatCast(sum / @as(f64, @floatFromInt(@min(n, i + r + 1) - (i -| r))));
            }
        }
    };
    parallel.balanced(h, &Work{ .in = data, .out = room, .w = w, .h = h, .radius = radius }, Work.across);
    parallel.balanced(w, &Work{ .in = room, .out = data, .w = w, .h = h, .radius = radius }, Work.down);
}

// ------------------------------------------------------------------ tests

const testing = std.testing;

/// A skyline: bright above, dark below, with a tower. The network saw it coarsely.
pub fn testAsk(gpa: std.mem.Allocator, turned: bool) !*Ask {
    const w = 600;
    const h = 400;
    const pixels = try gpa.alloc(f16, w * h);
    defer gpa.free(pixels);
    for (pixels, 0..) |*v, i| {
        const x = if (turned) w - 1 - i % w else i % w;
        const y = if (turned) h - 1 - i / w else i / w;
        v.* = if (y < 200 and !(x >= 300 and x < 330 and y > 80)) 0.6 else 0.05;
    }
    const a = try gpa.create(Ask);
    errdefer gpa.destroy(a);
    const g = try guideOf(gpa, pixels, w, false, .{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h });
    const geometry: geo.Geometry = .init(w, h, if (turned) 2 else 0);
    a.* = .{ .shown = .{ .w = 60, .h = 40, .pixels = @splat(128) }, .now = .{ .w = 60, .h = 40, .pixels = @splat(128) }, .picture = @splat(0.5), .frame = geometry.full(), .to_frame = geometry.frameToSource().inverse(), .guide = g.data, .w = g.w, .h = g.h, .box = g.box };
    return a;
}

test "the edges of the sky are those of the picture, whichever way up the scan is" {
    const gpa = testing.allocator;
    const seen = try gpa.alloc(f32, side * side);
    defer gpa.free(seen);
    // Without the tower, and off by a few pixels.
    for (seen, 0..) |*v, i| v.* = std.math.clamp((166 - @as(f32, @floatFromInt(i / side))) / 8, 0, 1);
    for ([_]bool{ false, true }) |turned| {
        const ask = try testAsk(gpa, turned);
        defer ask.deinit(gpa);
        const found = (try judge(gpa, ask, seen)).found;
        try testing.expectApproxEqAbs(0.49, found.share, 0.02);
        // The edit says which model it was, by a name that never changes.
        try testing.expectEqualStrings("skyseg-1", found.place.where.model.slice());
        try testing.expectEqualStrings("Skyseg 1", nameOf(found.place.where.model.slice()).?);
        try testing.expectEqual(null, nameOf("skyseg-99"));
        const s = found.place.where.sampler();
        const at = struct {
            fn at(of: Sampler, over: bool, x: f32, y: f32) f32 {
                return of.cover(if (over) .{ .x = 600 - x, .y = 400 - y } else .{ .x = x, .y = y });
            }
        }.at;
        try testing.expect(at(s, turned, 100, 50) > 0.97);
        try testing.expect(at(s, turned, 100, 194) > 0.9);
        // It fades out over a few pixels.
        try testing.expect(at(s, turned, 100, 212) < 0.1);
        try testing.expect(at(s, turned, 100, 380) < 0.03);
    }
}

test "what only looks a little like sky is none" {
    const gpa = testing.allocator;
    const ask = try testAsk(gpa, false);
    defer ask.deinit(gpa);
    const seen = try gpa.alloc(f32, side * side);
    defer gpa.free(seen);
    @memset(seen, 0);
    try testing.expect(try judge(gpa, ask, seen) == .none);
    @memset(seen[0 .. 40 * side], 0.7);
    try testing.expect(try judge(gpa, ask, seen) == .none);
    @memset(seen[0 .. 40 * side], 1);
    try testing.expect(try judge(gpa, ask, seen) == .found);
    // Too dark to even ask, and without the model.
    try testing.expect(find(gpa, ask) == .failed);
    @memset(&ask.picture, 0.01);
    try testing.expect(find(gpa, ask) == .dark);
}

test "a plane is scaled evenly" {
    var out: [side * side]f32 = undefined;
    var in: [500 * 333]f32 = undefined;
    for (&in, 0..) |*v, i| v.* = @as(f32, @floatFromInt(i % 500)) / 500;
    squeeze(&out, &in, 500, 333);
    for (2..side - 2) |x| try testing.expectApproxEqAbs(@as(f32, @floatFromInt(x)) / side, out[100 * side + x], 0.003);
}
