//! How the picture is drawn: what the shader needs to know for the window, for other programs
//! and for a video monitor.
const std = @import("std");
const c = @import("c");
const detail = @import("../pipeline/detail/detail.zig");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("../ui/ui.zig");
const document = @import("../document/document.zig");
const Edit = @import("../document/edits/edit.zig").Edit;
const Vignette = @import("../pipeline/tone/vignette.zig").Vignette;
const strip_mod = @import("../pipeline/tone/strip.zig");
const hdr = @import("../pipeline/tone/hdr.zig");
const contrast = @import("../pipeline/color/contrast.zig");
const App = @import("app.zig").App;
const InColors = @import("../pipeline/detail/in_colors.zig").InColors;
const Projection = @import("../core/geometry/warp.zig").Projection;
const Document = document.Document;
const theme = ui_mod.theme;
const Rect = geo.Rect;

/// How to draw the picture into `v`, in points of `k` pixels of the frame,
/// the first of them at `tx`, `ty`.
pub fn picture(a: *const App, look: *const Edit, v: Rect, k: f32, tx: f32, ty: f32) c.FcImageView {
    const g = look.geometry;
    const seen = look.view();
    const warp = seen.warp;
    const film = seen.film;
    const to_frame: Projection = .{ .a = k, .d = k, .tx = tx, .ty = ty };
    const t = g.frameToSource().after(to_frame);
    const crop: Rect = .{ .x0 = (g.crop.x0 - tx) / k, .y0 = (g.crop.y0 - ty) / k, .x1 = (g.crop.x1 - tx) / k, .y1 = (g.crop.y1 - ty) / k };
    const edges = (if (a.compare) Vignette{} else look.vignette).over(crop);
    var image: c.FcImageView = .{
        .vignette_at = .{ edges.center.x, edges.center.y, edges.scale.x, edges.scale.y },
        .vignette = .{ edges.from, edges.to, edges.stops, 0 },
        .view = .{ v.x0, v.y0, v.x1, v.y1 },
        .to_source_x = .{ t.a / g.src_w, t.b / g.src_w, t.tx / g.src_w, 0 },
        .to_source_y = .{ t.c / g.src_h, t.d / g.src_h, t.ty / g.src_h, 0 },
        .to_source_w = .{ t.gx, t.gy, t.w, 0 },
        .crop = .{ crop.x0, crop.y0, crop.x1, crop.y1 },
        .proof = .{ if (a.printed() != null) 1 else 0, if (a.proof.warnings) 1 else 0, 0, 0 },
        .marks = .{ @floatFromInt(@backingInt(a.marked())), a.pointer_zone orelse -1, 0, 0 },
        .background = if (a.printed()) |p| .{ p[0], p[1], p[2], 1 } else if (a.solo or a.bare) .{ 0, 0, 0, 1 } else theme.viewer,
        .outside = if (a.tool == .crop) 0.3 else 0,
        .nearest = if (a.scale / k >= 2) 1 else 0,
        .lens_center = .{ warp.center.x, warp.center.y, g.src_w, g.src_h },
        .lens_k = .{ warp.k[0], warp.k[1], warp.k[2], warp.fill },
        .undistort = if (warp.active) warp.limit else 0,
        .film_center = .{ film.center.x, film.center.y, film.middle.x, film.middle.y },
        .film_k = .{ film.k[0], film.k[1], film.k[2], film.fill },
        .film_r = .{ film.inv_r2, film.limit, if (film.active) 1 else 0, 0 },
        .overlay = if (a.redMask(look)) |i| @floatFromInt(i + 1) else 0,
        .mask_scale = .{ g.src_w / (@as(f32, @floatFromInt(a.raster.w)) * a.raster.factor), g.src_h / (@as(f32, @floatFromInt(a.raster.h)) * a.raster.factor) },
        .mask_count = @floatFromInt(a.curves.count),
        .split = if (a.splitArea()) |r| std.math.lerp(v.x0, v.x1, a.splitIn(r)) else -1e6,
    };
    const s = a.strip;
    // By what is on the GPU, as the strip may just have been changed.
    if (a.shown_grades) |bands| {
        image.strip_line = .{ s.from.x, s.from.y, s.to.x, s.to.y };
        image.strip = .{ @floatFromInt(bands.len), 0, @floatFromInt(a.curves.count + 1), 0 };
    } else if (a.tool == .strip and !a.compare and s.tests == .exposure) {
        image.strip_line = .{ s.from.x, s.from.y, s.to.x, s.to.y };
        image.strip = .{ @floatFromInt(s.steps), strip_mod.shift(s.step, look.tone.invert), 0, 0 };
    }
    if (a.ahead != 0) if (a.doc.?.flecks) |f| {
        const cell: f32 = @floatFromInt(f.cell);
        // Before editing is the same light unless it has pixels of its own.
        const own = a.beforeIsOwn(look);
        image.mottle = .{ a.ahead, if (own) 0 else a.ahead, g.src_w / (cell * @as(f32, @floatFromInt(f.w))), g.src_h / (cell * @as(f32, @floatFromInt(f.h))) };
    };
    // Marks are about the tones themselves, and paper is never brighter
    // than its white.
    if (!a.compare and a.marks == .none and a.printed() == null) {
        var best: f32 = 1;
        const room = c.fc_hdr_room(&best);
        image.hdr = hdr.of(&a.curves.tables[0], look.tone.invert, look.hdr, room);
        if (a.shown_grades) |bands| for (image.strip_hdr[0..bands.len], 0..) |*x, i| {
            x.* = hdr.of(&a.strip_tables[i * (a.curves.count + 1)], look.tone.invert, look.hdr, room);
        };
        const guide = &a.raster.reading.guide;
        if (a.shown_layers[c.FC_LAYER_GUIDE]) image.hdr_smooth = .{ look.hdr.smooth, 0, g.src_w / (@as(f32, @floatFromInt(guide.w)) * guide.factor), g.src_h / (@as(f32, @floatFromInt(guide.h)) * guide.factor) };
        image.hdr_smooth[1] = hdr.dimming(look.hdr, room);
        // In color the tables have the rest of it.
        if (a.doc) |d| if (App.inColor(d)) {
            const own = a.shownHdr(d);
            if (own.enabled) image.hdr[2] = @log2(@max(room, 1));
            image.hdr_smooth = .{ 0, hdr.dimming(own, room), 0, 0 };
            const calm = &a.calm;
            if (calm.w > 0) image.hdr_smooth = .{ own.smooth, hdr.dimming(own, room), g.src_w / (@as(f32, @floatFromInt(calm.w)) * calm.factor), g.src_h / (@as(f32, @floatFromInt(calm.h)) * calm.factor) };
        };
    }
    const shape = a.curves.shape;
    const l = &a.layers;
    if (a.curves.any_local and l.bands.len > 0) {
        image.detail = .{ shape.masking, shape.keep_edges, if (shape.invert) 1 else 0, 1 };
        image.detail_tone = .{ shape.base, shape.range, g.src_w / (@as(f32, @floatFromInt(l.w)) * l.factor), g.src_h / (@as(f32, @floatFromInt(l.h)) * l.factor) };
        for (a.curves.mixes[0 .. a.curves.count + 1], 0..) |x, i| {
            image.mix_a[i] = .{ x.sharpen, x.blur, x.texture, x.clarity };
            image.mix_b[i] = .{ x.dehaze, 0, 0, 0 };
        }
    }
    const b = &a.color_layers.base;
    if (b.bands.len > 0) if (a.doc) |d| if (App.inColor(d)) {
        const done = a.finishedLook(d);
        const of = InColors.shapeOf(done.detail);
        image.detail = .{ of.masking, of.keep_edges, 1, 1 };
        image.detail_tone = .{ of.base, of.range, g.src_w / (@as(f32, @floatFromInt(b.w)) * b.factor), g.src_h / (@as(f32, @floatFromInt(b.h)) * b.factor) };
        for (image.mix_a[0 .. done.masks.len + 1], image.mix_b[0 .. done.masks.len + 1], 0..) |*x, *y, i| {
            const m = contrast.mixOf(&done, if (i == 0) null else i - 1);
            x.* = .{ m.sharpen, m.blur, m.texture, m.clarity };
            y.* = .{ m.dehaze, 0, 0, 0 };
        }
    };
    if (a.curves.any_fog) {
        image.detail_tone[0] = shape.base;
        image.mix_b[0][1] = 1;
        for (a.curves.fogs[0..a.curves.count], image.mix_b[1..][0..a.curves.count]) |f, *x| x[1] = f;
    }
    return image;
}

const Whole = struct { image: c.FcImageView, w: f32, h: f32, own_before: bool };

/// The picture as it is shown, with what is marked in red, but whole and
/// without anything drawn on top. `part` is the part of it to take, in
/// fractions, and `longest` how many pixels its long side has at most.
pub fn wholePicture(a: *App, d: *const Document, part: Rect, longest: f32) Whole {
    a.refresh();
    const look = a.shown(d);
    const full = look.geometry.crop;
    const crop: Rect = .{
        .x0 = std.math.lerp(full.x0, full.x1, part.x0),
        .y0 = std.math.lerp(full.y0, full.y1, part.y0),
        .x1 = std.math.lerp(full.x0, full.x1, part.x1),
        .y1 = std.math.lerp(full.y0, full.y1, part.y1),
    };
    const k = @max(1, @max(crop.width(), crop.height()) / longest);
    const w = @max(1, @round(crop.width() / k));
    const h = @max(1, @round(crop.height() / k));
    const all: Rect = .{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h };
    var image = a.picture(&look, all, k, crop.x0, crop.y0);
    image.crop = .{ -1, -1, w + 1, h + 1 }; // rounding leaves no line at the edges
    image.outside = 0;
    image.nearest = 0;
    image.marks[1] = -1; // where the pointer happens to be
    a.moveSplit(&image, k, crop.x0);
    return .{ .image = image, .w = w, .h = h, .own_before = a.beforeIsOwn(&look) };
}

/// The same whole picture as large as it gets in the middle of a frame of
/// video. Black around it, or the color of the paper while proofing. Goes
/// by what the last `render` brought up to date.
pub fn videoPicture(a: *const App, w: f32, h: f32) ?Whole {
    const d = a.doc orelse return null;
    const look = a.shown(d);
    const crop = look.geometry.crop;
    const k = @max(crop.width() / w, crop.height() / h);
    if (!(k > 0)) return null;
    const tx = crop.center().x - w * k / 2;
    const ty = crop.center().y - h * k / 2;
    var image = a.picture(&look, .{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }, k, tx, ty);
    if (a.printed() == null) image.background = .{ 0, 0, 0, 1 };
    image.outside = 0;
    image.nearest = 0;
    image.marks[1] = -1; // where the pointer happens to be
    a.moveSplit(&image, k, tx);
    return .{ .image = image, .w = w, .h = h, .own_before = a.beforeIsOwn(&look) };
}

pub fn copyPicture(a: *App, d: *const Document) void {
    const p = a.wholePicture(d, .{ .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 }, 2048);
    if (c.fc_copy_picture(&p.image, p.own_before, @intFromFloat(p.w), @intFromFloat(p.h))) a.notify("Copied the preview, {d:.0} × {d:.0} pixels", .{ p.w, p.h }) else a.notify("The preview could not be copied", .{});
}
