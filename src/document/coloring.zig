//! The picture in color of an open document: its scan, its finish in small, and its noise.
const std = @import("std");
const color = @import("../pipeline/color/color.zig");
const chart = @import("../resources/camera_profile/chart.zig");
const geo = @import("../core/geometry/geometry.zig");
const analysis = @import("../pipeline/analysis/film_range.zig");
const masks = @import("../pipeline/masks/masks.zig");
const hues = @import("../pipeline/masks/hues.zig");
const fwg = @import("../core/color_science/fwg.zig");
const srgb = @import("../core/color_science/srgb.zig");
const noise = @import("../pipeline/color/noise/noise.zig");
const smart = @import("../pipeline/smart_looks/looks.zig");
const crowd = @import("../pipeline/smart_looks/crowd.zig");
const modes = @import("modes.zig");
const Proxy = @import("../resources/sensor/proxy.zig").Proxy;
const Measured = @import("../pipeline/color/film_levels.zig").Measured;
const contrast = @import("../pipeline/color/contrast.zig");
const Curves = @import("../pipeline/color/curves.zig").Curves;
const Cover = @import("../pipeline/color/finish.zig").Cover;
const Finish = @import("../pipeline/color/finish.zig").Finish;
const exposed = @import("../pipeline/analysis/exposed_frame.zig");
const Edit = @import("edits/edit.zig").Edit;
const Colors = @import("colors.zig").Colors;
const InColors = @import("../pipeline/detail/in_colors.zig").InColors;
const Model = @import("../pipeline/color/noise/model.zig").Model;
const Raster = @import("../pipeline/masks/raster.zig").Raster;
const Document = @import("document.zig").Document;

/// What may wait when the scan in color is brought up to date.
pub const Waits = struct {
    /// For while a control is dragged: another white balance only scales the scan.
    quick: bool = false,
    /// Repairs that take long are left to somebody else, along with those after them;
    /// see `waiting` in `InColors` of `src/pipeline/repair/heal.zig`.
    apart: bool = false,
};

/// Bring `colors` up to date for an edit of such a mode.
/// Thumbnails need sRGB, and the scopes what exports are in.
pub fn drawColors(d: *Document, edit: *const Edit, waits: Waits, gamut: fwg.Gamut) !void {
    const e = &edit.drawn();
    const s = try d.scanColors(e, waits);
    const key = s.keyOf(e);
    if (s.drawn) |now| if (s.drawn_in == gamut and std.meta.eql(now, key)) return;
    var in: [3][]const f32 = undefined;
    var out: [3][]f32 = undefined;
    for (&in, &out, &s.small, &s.done) |*i, *o, *small, *done| {
        i.* = small.data;
        o.* = done.data;
    }
    s.drawn = null; // in case this fails halfway
    if (e.masks.readsTones() and (s.read == null or !std.meta.eql(s.read.?, d.rendered))) {
        const r = &s.raster.reading;
        s.read = null;
        r.guide.deinit(d.gpa);
        r.stamp +%= 1;
        r.guide = try .fromSmall(d.gpa, d.proxy.data, d.proxy.w, @floatFromInt(d.source.info.width));
        s.read = d.rendered;
    }
    if (e.masks.readsColors()) {
        const from: color.Origin = .of(e, s.held.?);
        if (s.read_hues == null or !std.meta.eql(s.read_hues.?, from)) {
            s.raster.reading.setHues(d.gpa, try .of(d.gpa, &.from(&d.source, e, s.held.?.wb), f32, in, s.small[0].w, 1, Proxy.factor));
            s.read_hues = from;
        }
    }
    s.raster.reading.tone = e.tone;
    try s.raster.drawAll(&e.masks);
    const cover: Cover = .{ .raster = &s.raster, .step = Proxy.factor };
    var finish: Finish = .from(&d.source, e, s.held.?.wb);
    finish.gamut = gamut;
    const n = s.small[0].data.len;
    var changed: []f32 = &.{};
    defer d.gpa.free(changed);
    const present = contrast.hasPresence(e);
    const tones = contrast.tonesFor(&finish, e);
    if (s.layers) |*l| if (!present or s.layers_of != s.stamp or !std.meta.eql(l.tones, tones)) {
        l.deinit();
        s.layers = null;
    };
    if (present) {
        changed = try d.gpa.alloc(f32, 3 * n);
        var own: [3][]f32 = undefined;
        for (&own, &in, 0..) |*o, *i, k| {
            o.* = changed[k * n ..][0..n];
            @memcpy(o.*, i.*);
        }
        if (s.layers == null) {
            s.layers = try .fromSmall(d.gpa, in, finish.full, s.small[0].w, @floatFromInt(d.source.info.width), tones);
            s.layers_of = s.stamp;
        }
        contrast.changeArea(f32, own, &s.layers.?, s.small[0].w, &finish, e, cover, .{ .x1 = s.small[0].w, .y1 = s.small[0].h });
        for (&in, own) |*i, o| i.* = o;
    }
    if (s.curves.len != 1 + e.masks.len) {
        d.gpa.free(s.curves);
        s.curves = &.{};
        s.curves = try d.gpa.alloc(Curves, 1 + e.masks.len);
    }
    Curves.bakeAll(s.curves, &finish);
    if (s.glows) |*g| g.deinit(d.gpa);
    s.glows = null;
    s.glows_stamp +%= 1;
    s.glows = try finish.glowsOf(d.gpa, s.curves, in, s.small[0].w, cover);
    if (s.glows) |*g| finish.glows = g;
    finish.runWith(s.curves, f32, f32, in, s.small[0].w, 0, 0, out, s.small[0].w, cover);
    color.see(&s.done, gamut, &s.seen);
    s.drawn = key;
    s.drawn_in = gamut;
}

/// Another edit of the picture in color, drawn from every so many pixels of the small
/// copy, so that its longer side has about `long`. For as long as the scan stays as it is.
pub fn sketch(d: *const Document, gpa: std.mem.Allocator, edit: *const Edit, long: usize) !Sketch {
    const e = &edit.drawn();
    const s = if (d.colors) |*s| s else return error.NotDrawn;
    const held = s.held orelse return error.NotDrawn;
    const src_w = d.source.info.width;
    const step = @max(1, @max(s.small[0].w, s.small[0].h) / long);
    const w = @max(2, s.small[0].w / step);
    const h = @max(2, s.small[0].h / step);
    const n = w * h;
    const all = try gpa.alloc(f32, 3 * n);
    defer gpa.free(all);
    var in: [3][]f32 = undefined;
    for (&in, &s.small, 0..) |*o, *p, k| {
        o.* = all[k * n ..][0..n];
        for (o.*, 0..) |*v, i| {
            const x0 = @min(p.w - 1, i % w * step);
            const y0 = @min(p.h - 1, i / w * step);
            const x1 = @min(p.w, x0 + step);
            const y1 = @min(p.h, y0 + step);
            var sum: f32 = 0;
            for (y0..y1) |y| for (p.data[y * p.w + x0 .. y * p.w + x1]) |u| {
                sum += u;
            };
            v.* = sum / @as(f32, @floatFromInt((x1 - x0) * (y1 - y0)));
        }
    }
    const factor = Proxy.factor * step;
    var finish: Finish = .from(&d.source, e, held.wb);
    var raster: Raster = .init(gpa, src_w, d.source.info.height, factor);
    defer raster.deinit();
    raster.reading.tone = e.tone;
    if (e.masks.readsTones()) raster.reading.guide = try .fromSmall(gpa, d.proxy.data, d.proxy.w, @floatFromInt(src_w));
    if (e.masks.readsColors()) raster.reading.setHues(gpa, try .of(gpa, &finish, f32, in, w, 1, @floatFromInt(factor)));
    try raster.drawAll(&e.masks);
    const cover: Cover = .{ .raster = &raster, .step = @floatFromInt(factor) };
    if (contrast.hasPresence(e)) {
        var layers: InColors = try .fromSmall(gpa, in, finish.full, w, @floatFromInt(w * factor), contrast.tonesFor(&finish, e));
        defer layers.deinit();
        contrast.changeArea(f32, in, &layers, w, &finish, e, cover, .{ .x1 = w, .y1 = h });
    }
    const curves = try gpa.alloc(Curves, 1 + e.masks.len);
    defer gpa.free(curves);
    Curves.bakeAll(curves, &finish);
    var glows = try finish.glowsOf(gpa, curves, in, w, cover);
    defer if (glows) |*g| g.deinit(gpa);
    if (glows) |*g| finish.glows = g;
    var out: Sketch = .{ .planes = undefined, .scale = 1 / @as(f32, @floatFromInt(step)) };
    const done = try gpa.alloc(f32, 3 * n);
    var to: [3][]f32 = undefined;
    for (&to, &out.planes, 0..) |*o, *p, k| {
        o.* = done[k * n ..][0..n];
        p.* = .{ .w = w, .h = h, .data = o.* };
    }
    finish.runWith(curves, f32, f32, in, w, 0, 0, to, w, cover);
    return out;
}

/// The scan in the colors of the camera, if it is there.
pub fn cameraPlanes(d: *const Document) ?[3][]const f16 {
    const s = if (d.colors) |*s| s else return null;
    if (s.held == null) return null;
    return .{ s.planes[0], s.planes[1], s.planes[2] };
}

/// From those colors, made smaller, to linear light on a screen, for an edit without its
/// masks or anything that goes by what is around a place.
pub fn finishPlain(d: *const Document, gpa: std.mem.Allocator, edit: *const Edit, planes: [3][]f32, w: usize) !void {
    const held = (d.colors orelse return error.NotDrawn).held orelse return error.NotDrawn;
    var e = edit.*;
    e.masks = .{};
    e.film_look = e.film_look.onlyColors();
    const finish: Finish = .from(&d.source, &e, held.wb);
    var raster: Raster = .init(gpa, 8, 8, 8);
    defer raster.deinit();
    try raster.drawAll(&e.masks);
    const curves = try gpa.alloc(Curves, 1);
    defer gpa.free(curves);
    Curves.bakeAll(curves, &finish);
    finish.runWith(curves, f32, f32, .{ planes[0], planes[1], planes[2] }, w, 0, 0, planes, w, .{ .raster = &raster, .step = 1 });
    for (planes) |p| for (p) |*v| {
        v.* = srgb.toLight(std.math.clamp(v.*, 0, 1));
    };
}

pub const Sketch = struct {
    planes: [3]Proxy,
    /// From pixels of the usual small copy to its own.
    scale: f32,

    pub fn deinit(s: *const Sketch, gpa: std.mem.Allocator) void {
        gpa.free(s.planes[0].data.ptr[0 .. 3 * s.planes[0].data.len]);
    }
};

/// Keeps where something is for the looks that need it, without a step to undo, as it is what was asked for before.
pub fn setFound(d: *Document, target: smart.Target, where: crowd.Place) void {
    const v = d.version();
    const same = std.meta.eql(d.edit, v.history.items[v.position]);
    d.edit.smart.tell(target, where);
    if (same) v.history.items[v.position] = d.edit;
}

/// The scan in color with its repairs, unless it is there.
pub fn scanColors(d: *Document, e: *const Edit, waits: Waits) !*Colors {
    const w = d.source.info.width;
    const h = d.source.info.height;
    if (d.colors == null) d.colors = try .init(d.gpa, w, h);
    const s = &d.colors.?;
    var want: color.Scan = .of(e);
    want.noise = removable(d, want.noise);
    const there = if (s.held) |*now| std.meta.eql(now.*, want) or waits.quick and now.isNear(&want) else false;
    if (!there) {
        d.scanWithout(e, &want.noise, s.planes);
        s.held = want;
        s.repairs.restart(d.gpa, w, h);
    }
    const r = &s.repairs;
    // Whatever was done until it failed shows.
    defer if (!r.for_small.isEmpty()) {
        s.drawn = null;
        s.stamp +%= 1;
        for (&s.small, s.planes) |*p, plane| p.update(plane, w, r.for_small.y0, r.for_small.y1);
        r.for_small = .{};
    };
    try r.bring(d.gpa, s.planes, w, e.rendered().heal, waits.apart);
    return s;
}

/// The colors that masks go by, for an edit that was drawn.
pub fn huesOf(d: *const Document, gpa: std.mem.Allocator, e: *const Edit) !hues.Guide {
    const s = &d.colors.?;
    const step = Raster.detail;
    return .of(gpa, &.from(&d.source, e, s.held.?.wb), f16, .{ s.planes[0], s.planes[1], s.planes[2] }, d.source.info.width, step, 1);
}

/// The finished tone, as light as the colors are, at a place in the source,
/// for an edit that may be another than the one drawn. Null in monochrome.
pub fn toneOfColors(d: *const Document, e: *const Edit, x: f32, y: f32) ?f32 {
    return color.greyOf(d.finishedColor(e, .srgb, x, y) orelse return null);
}

/// How far the scan there is above the white point, in stops, or below if negative.
/// Null in monochrome.
pub fn stopsOfColors(d: *const Document, e: *const Edit, x: f32, y: f32) ?f32 {
    const s = if (d.colors) |*s| s else return null;
    const i = s.small[0].index(x, y) orelse return null;
    const f: Finish = .from(&d.source, e, (s.held orelse return null).wb);
    return f.stops(.{ s.small[0].data[i], s.small[1].data[i], s.small[2].data[i] });
}

/// The finished color there, in sRGB or Display P3.
pub fn finishedColor(d: *const Document, e: *const Edit, gamut: fwg.Gamut, x: f32, y: f32) ?[3]f32 {
    const s = if (d.colors) |*s| s else return null;
    const i = s.small[0].index(x, y) orelse return null;
    var f: Finish = .from(&d.source, e, (s.held orelse return null).wb);
    f.gamut = gamut;
    var room: [masks.max]f32 = undefined;
    const cover = s.coverAt(e, &room, x, y);
    return f.pixel(s.lightAt(e, &f, cover, i, x, y), cover);
}

/// Find the white balance and the matrix with a chart that is in this place in the
/// source. Null while there is no scan in color.
pub fn matchChart(d: *const Document, quad: chart.Quad) ?chart.Error!chart.Match {
    const s = if (d.colors) |*s| s else return null;
    const held = s.held orelse return null;
    return chart.match(.{ s.planes[0], s.planes[1], s.planes[2] }, d.source.info.width, held.wb, quad);
}

/// The tone that the curve of one channel gets at a place in the source, 0 being red, for
/// an edit without that curve. Of masks only what they do to the scan, as their grades
/// come later.
pub fn toneOfChannel(d: *const Document, e: *const Edit, x: f32, y: f32, channel: usize) ?f32 {
    const s = if (d.colors) |*s| s else return null;
    const i = s.small[0].index(x, y) orelse return null;
    const f: Finish = .from(&d.source, e, (s.held orelse return null).wb);
    var room: [masks.max]f32 = undefined;
    return f.channelsOf(s.lightAt(e, &f, s.coverAt(e, &room, x, y), i, x, y))[channel];
}

/// What the picture in color looks like from afar, for scopes and
/// thumbnails: to be shown with `color.plain`. Null in monochrome.
pub fn seen(d: *const Document) ?*const Proxy {
    if (modes.of(d.edit.medium).channels == .one) return null;
    return if (d.colors) |*s| &s.seen else null;
}

/// Whether the picture in color is drawn as this edit has it.
pub fn showsColors(d: *const Document, edit: *const Edit) bool {
    const e = &edit.drawn();
    const s = if (d.colors) |*s| s else return false;
    const held = s.held orelse return false;
    if (s.repairs.waiting != null) return false;
    // Noise can't be seen from afar, and may still have to be found.
    var want: color.Scan = .of(e);
    want.noise = held.noise;
    return std.meta.eql(s.drawn, @as(?color.Key, s.keyOf(e))) and std.meta.eql(held, want);
}

/// What of the noise can be taken away as yet.
fn removable(d: *const Document, wanted: noise.Use) noise.Use {
    if (wanted.isNone()) return .{};
    const found = if (d.noise) |*f| f else return .{};
    var out = wanted;
    out.detail = found.detail; // another has to be found first
    out.ai = found.ai;
    out.model = found.model_name;
    return out;
}

/// The scan in color, without repairs.
pub fn scanWithout(d: *Document, e: *const Edit, use_: *const noise.Use, out: color.Planes) void {
    const even = e.flat.use();
    if (!use_.isNone()) quiet: {
        const clean = d.noise.?.without(&d.source, use_.*) catch break :quiet;
        defer clean.deinit();
        const flattened = clean.source.flatten(d.gpa, even) catch break :quiet;
        defer if (flattened) |f| f.deinit();
        return color.scan(d.gpa, if (flattened) |*f| &f.source else &clean.source, e, out);
    }
    color.scan(d.gpa, d.evened(even), e, out);
}

/// Whether the noise has to be found first, to show this as it is.
pub fn lacksNoise(d: *const Document, e: *const Edit) bool {
    const want = e.grain();
    if (want.isNone() or d.noiseless) return false;
    return if (d.noise) |*f| !want.isAlike(.{ .detail = f.detail, .ai = f.ai, .model = f.model_name }) else true;
}

/// Takes what `denoiser.find` found. Null if there is nothing it could go by.
pub fn setNoise(d: *Document, found: ?noise.Found) void {
    d.noiseless = found == null;
    if (found == null) return;
    if (d.noise) |f| f.deinit();
    d.noise = found;
    if (d.colors) |*s| if (s.held) |*held| {
        // What it was made with is gone.
        if (!held.noise.isNone()) held.noise.detail = -1;
    };
}

/// Has it found again with AI if something stood in for that, as a model came.
pub fn retryNoise(d: *Document) void {
    if (d.noise) |*f| if (f.stand_in) |why| if (why != .no_mosaic) {
        f.ai = false;
    };
}

/// Settings for as much noise as there is to be seen in the picture as it is graded.
/// Null if it can't be measured.
pub fn measureNoise(d: *Document, e: *const Edit) !?noise.Settings {
    const model = if (d.noise) |*f| f.model else try Model.measure(d.gpa, &d.source) orelse return null;
    const s = try d.scanColors(e, .{});
    const finish: Finish = .from(&d.source, e, s.held.?.wb);
    var out: noise.Settings = .suited(color.visibleNoise(&finish, &model, &d.source, &s.small));
    out.detail = e.noise.detail;
    out.ai = e.noise.ai;
    out.model = e.noise.model;
    return out;
}

/// The finished picture in small, one copy for each color. Null in
/// monochrome, or if it isn't drawn.
pub fn finished(d: *const Document) ?*const [3]Proxy {
    if (modes.of(d.edit.medium).channels == .one) return null;
    return if (d.colors) |*s| if (s.drawn != null) &s.done else null else null;
}

pub fn measureOrigin(d: *Document) !void {
    if (!d.color_film.colors.measured) try d.measureColors(&d.color_film);
}

/// The levels and balance of color film, inside the crop.
pub fn measureColors(d: *Document, e: *Edit) !void {
    // The start of a picture has often been measured just before.
    const known = &d.color_film;
    if (known.colors.measured and std.meta.eql(known.geometry, e.geometry) and std.meta.eql(known.rendered(), e.rendered())) {
        if (known.tone.invert == e.tone.invert) {
            e.colors = known.colors;
            return;
        }
    }
    const frame = try filmFrame(d, e) orelse return;
    const s = try d.scanColors(e, .{});
    e.colors = try color.measure(d.gpa, &d.source, &s.small, e.view(), frame, .{ e.source.wb_r, e.source.wb_b }, e.tone.invert) orelse return;
}

/// Where the film is inside the crop, in color. Null if none can be found.
fn filmFrame(d: *Document, e: *const Edit) !?geo.Rect {
    d.renderAs(e.rendered());
    if (!e.tone.invert) return try exposed.slideFrame(d.gpa, &d.proxy, e.view());
    return (try analysis.measureFilm(d.gpa, &d.proxy, e.view()) orelse return null).frame;
}

/// The film in the picture as it is now, whatever levels it was given, with
/// light at `n` times `n` places of it in `sample`. Null if there is none.
pub fn measureFilmColors(d: *Document, sample: [][3]f32, n: usize) !?Measured {
    var e = d.edit;
    e.colors.measured = false;
    try d.measureColors(&e);
    if (!e.colors.measured) return null;
    const frame = try filmFrame(d, &e) orelse return null;
    // Without the edges, as when measuring.
    color.sampleFilm(&d.source, &(try d.scanColors(&e, .{})).small, e.view(), frame, sample, n, 0.05);
    return e.colors;
}
