//! Bringing the picture on the GPU, and what is measured in it, up to date with the edit. Only
//! what an edit changes is made again.
const std = @import("std");
const c = @import("c");
const sensor = @import("../resources/sensor/source.zig");
const tone = @import("../pipeline/tone/tone.zig");
const detail = @import("../pipeline/detail/detail.zig");
const document = @import("../document/document.zig");
const Edit = @import("../document/edits/edit.zig").Edit;
const Rendered = @import("../document/edits/edit.zig").Rendered;
const bypass = @import("../document/bypass.zig");
const masks = @import("../pipeline/masks/masks.zig");
const heal = @import("../pipeline/repair/heal.zig");
const settings = @import("../document/settings.zig");
const Vignette = @import("../pipeline/tone/vignette.zig").Vignette;
const strip_mod = @import("../pipeline/tone/strip.zig");
const parallel = @import("../core/parallel.zig");
const toning = @import("../pipeline/monochrome/toning.zig");
const fwg = @import("../core/color_science/fwg.zig");
const modes = @import("../document/modes.zig");
const color = @import("../pipeline/color/color.zig");
const Table = @import("../resources/camera_profile/table.zig").Table;
const contrast = @import("../pipeline/color/contrast.zig");
const Curves = @import("../pipeline/color/curves.zig").Curves;
const Finish = @import("../pipeline/color/finish.zig").Finish;
const Scopes = @import("../pipeline/analysis/scopes.zig").Scopes;
const Stock = @import("../pipeline/color/film_look/stocks.zig").Stock;
const Glow = @import("../pipeline/color/film_look/glow.zig").Glow;
const Colors = @import("../document/colors.zig").Colors;
const App = @import("app.zig").App;
const searches = @import("searches.zig");
const Layers = @import("../pipeline/detail/layers.zig").Layers;
const InColors = @import("../pipeline/detail/in_colors.zig").InColors;
const mask_curves = @import("../pipeline/monochrome/curves.zig");
const Document = document.Document;
const Strip = strip_mod.Strip;
const Section = settings.Section;

/// What the tone curves on the GPU were made from.
pub const ShownTone = struct { tone: tone.Params, detail: detail.Detail, presence: detail.Presence, vignette: Vignette, count: usize = 0, grades: [masks.max]masks.Grade = @splat(.{}) };

/// Bring everything derived from the edit up to date.
pub fn refresh(a: *App) void {
    a.refreshSome(null);
}

/// The same, but if there are many repairs to make, the picture stays as it was
/// until a later call has made the last of them.
pub fn refreshSome(a: *App, until: ?document.Until) void {
    a.remade = null;
    const d = a.doc orelse return;
    // The brush may have been used on a picture in another mode.
    if (!modes.of(d.edit.medium).repairs.get(a.healing)) a.setHealing(.film);
    if (!modes.of(d.edit.medium).grades) a.strip.tests = .exposure;
    a.stepMend(until);
    if (a.seen_edit) |seen| {
        // Using a hidden tool brings it back, or nothing would happen.
        for (Section.tools) |s| if (settings.differs(s, &seen, &d.edit)) {
            a.bypassed = false;
            a.hide(s, false);
            a.thumb_stale = true;
        };
        // It belongs to no tool.
        if (seen.medium != d.edit.medium) a.thumb_stale = true;
        // It may see something else then.
        if (seen.medium != d.edit.medium or seen.tone.invert != d.edit.tone.invert) a.forgetParts();
        // Hardly anything is found in a picture on its side.
        if (seen.geometry.turns != d.edit.geometry.turns) a.forgetMisses();
        a.hidden_masks = bypass.follow(a.hidden_masks, &seen.masks, &d.edit.masks);
        a.hidden_mask_tools = bypass.followTools(&a.hidden_mask_tools, &seen.masks, &d.edit.masks);
        a.hidden_looks = bypass.followLooks(a.hidden_looks, &seen.smart, &d.edit.smart);
    }
    a.seen_edit = d.edit;
    if (a.finding) |f| if (!searches.sameScan(d.edit.rendered(), f.scan)) {
        a.forgetDust();
        a.notify("The search stopped, as the scan was changed", .{});
    };
    if (a.fogging) |f| if (!searches.sameFog(searches.fogOf(d), f.of)) {
        a.stopFog();
        a.notify("The search stopped, as the picture was changed", .{});
    };
    const look = a.shown(d);
    a.ahead = 0;
    // The GPU holds one or the other.
    if (App.inColor(d) != (a.shown_colors != null)) a.shown_source = null;
    // Another picture may need the same as the last one.
    if (!App.inColor(d) or a.shown_source == null) a.shown_colors = null;
    var stale = false;
    // Film says which way vignetting goes, but hiding it does not change
    // the light.
    var light = look;
    light.tone.invert = d.edit.tone.invert;
    if (a.compare) {
        light.heal = heal.none;
        light.mottle = .{};
    }
    var rendered = light.rendered();
    if (a.gradual and (a.ui.down or a.panel_turn != null)) rendered.source = quickest(rendered.source, d.rendered.source);
    if (dragsMottle(a, d, rendered)) |stops| {
        a.ahead = stops;
    } else if (a.mend != null) {
        // The pixels are ahead of the edit.
    } else if (a.shown_source == null or !std.meta.eql(a.shown_source.?, rendered) or !std.meta.eql(d.rendered, rendered)) render: {
        // There has to be a picture to show meanwhile.
        if (!d.renderSome(rendered, if (a.shown_source == null) null else until)) {
            a.remade = d.repairedShare(rendered.heal);
            break :render;
        }
        const part = d.takeChanged();
        const whole = part.width() == d.source.info.width and part.height() == d.source.info.height;
        if (App.inColor(d)) {
            // It gets the colors, below.
        } else if (a.shown_source == null or whole) {
            if (!c.fc_upload_image(d.pixels.ptr, d.source.info.width, d.source.info.height)) return;
        } else if (!part.isEmpty()) c.fc_update_image(d.pixels.ptr, @intCast(part.x0), @intCast(part.y0), @intCast(part.width()), @intCast(part.height()));
        a.shown_source = rendered;
        a.layers_stale = true;
        a.guide_stale = true;
        stale = true;
    }
    if (App.inColor(d)) {
        if (refreshColors(a, d)) stale = true;
        refreshColorLayers(a, d);
        refreshCalm(a, d);
    } else {
        a.forgetCalm();
        a.color_layers.deinit();
        a.color_layers_of = null;
        if (!a.compare and refreshLayers(a, d, look.layers())) stale = true;
    }
    a.refreshBefore(d, &look);
    a.seekParts(d);
    const local: masks.List = if (a.compare) .{} else look.masks;
    var params: ShownTone = .{
        .tone = a.visibleTone(&look),
        .detail = if (a.compare) .{} else look.detail,
        .presence = if (a.compare) .{} else look.presence,
        .vignette = if (a.compare) .{} else look.vignette,
        .count = local.len,
    };
    // Only the layers go by these, and not the tables or the scopes.
    params.detail.radius = 0;
    params.detail.blur_radius = 0;
    for (local.slice(), params.grades[0..local.len]) |m, *g| g.* = m.grade;
    if (a.shown_tone == null or !std.meta.eql(a.shown_tone.?, params)) {
        a.curves.bake(params.tone, params.detail, params.presence, &local);
        a.shown_tone = params;
        uploadCurves(a, &params.tone, &local, testedGrades(a, d));
        stale = true;
    } else {
        const grades = testedGrades(a, d);
        if (!std.meta.eql(a.shown_grades, grades)) uploadCurves(a, &params.tone, &local, grades);
    }
    const tint: toning.Toning = if (a.compare or look.toning.isNeutral()) .{} else look.toning;
    if (a.shown_toning == null or !std.meta.eql(a.shown_toning.?, tint)) {
        const table: toning.Table = .of(tint);
        c.fc_upload_toning(&table.data[0], toning.Table.size * 4);
        a.shown_toning = tint;
    }
    if (a.proofing) a.refreshProof(look.toning);
    // In color the tones are finished with them already, but the shader needs
    // to know where they are.
    const placed: masks.List = if (App.inColor(d)) a.finishedLook(d).masks else local;
    if (!a.compare) refreshGuide(a, d, &placed, look.hdr.enabled and look.hdr.smooth > 0);
    if (!a.compare) refreshHues(a, d, &placed);
    for (placed.slice(), 0..) |m, i| {
        const live: ?masks.Stroke = if (a.painting and a.mask == i) a.liveStroke() else null;
        if (!(a.raster.draw(i, m, live) catch continue)) continue;
        c.fc_upload_mask(@intCast(i), a.raster.layers[i].cover.ptr, @intCast(a.raster.w), @intCast(a.raster.h));
        stale = true;
    }
    const view = look.view();
    if (a.shown_view == null or !std.meta.eql(a.shown_view.?, view)) {
        a.shown_view = view;
        stale = true;
    }
    const area = a.measuredArea(view.geometry) orelse view.geometry.crop;
    if (a.shown_area == null or !std.meta.eql(a.shown_area.?, area)) {
        a.shown_area = area;
        stale = true;
    }
    if (stale) {
        const coarse = a.layers.coarse();
        a.scopes.update(d.seen() orelse &d.proxy, &a.curves, &a.raster, &coarse, view, area, params.vignette, if (App.inColor(d)) &d.colors.?.done else null);
        c.fc_upload_waveform(&a.scopes.waveform, Scopes.wave_w, Scopes.wave_h);
        a.traces_stale = true;
    }
    if (App.inColor(d)) a.refreshTraces(d, view, area, params.vignette);
}

pub fn exportIn(a: *App, gamut: fwg.Gamut) void {
    if (a.export_colors == gamut) return;
    a.export_colors = gamut;
    c.fc_request_redraw_in(0);
}

/// Returns whether the picture in color is another one now.
fn refreshColors(a: *App, d: *Document) bool {
    if (a.proofing) a.refreshColorProof();
    const dragging = a.gradual and (a.ui.down or a.panel_turn != null);
    a.seekNoise(d, dragging);
    const look = a.finishedLook(d);
    // While a slider moves, the scan can wait. Somebody who holds an eye is looking at it.
    d.drawColors(&look, .{ .quick = dragging and a.held_eye == null, .apart = a.gradual }, a.measured_colors) catch {
        a.notify("Not enough memory for color", .{});
        return false;
    };
    a.seekMoire(d);
    const s = &d.colors.?;
    var changed = false;
    const part = s.repairs.for_gpu;
    s.repairs.for_gpu = .{};
    if (a.shown_colors == null or !std.meta.eql(a.shown_colors, s.held)) {
        if (!c.fc_upload_colors(s.planes[0].ptr, s.planes[1].ptr, s.planes[2].ptr, d.source.info.width, d.source.info.height)) return false;
        a.shown_colors = s.held;
        a.shown_finish = null;
        changed = true;
    } else if (!part.isEmpty()) {
        c.fc_update_colors(s.planes[0].ptr, s.planes[1].ptr, s.planes[2].ptr, @intCast(part.x0), @intCast(part.y0), @intCast(part.width()), @intCast(part.height()));
        changed = true;
    }
    if (refreshGlows(a, s)) changed = true;
    const strip: ?Strip = if (a.tool == .strip and !a.compare) a.strip else null;
    var finished = Finish.from(&d.source, &look, s.held.?.wb);
    a.goes_above = finished.goesAbove();
    var wanted: ShownFinish = .{ .key = s.drawn.?, .strip = strip, .gamut = a.screen_colors, .measured = a.measured_colors, .stops = finished.hdr_stops, .shine = if (finished.shine) |*of| .{ of.start, of.color } else null };
    // Changes the scan, not the tables, but what the scopes show.
    const presence = wanted.key.presence;
    wanted.key.presence = .{};
    if (a.shown_presence == null or !std.meta.eql(a.shown_presence.?, presence)) changed = true;
    a.shown_presence = presence;
    if (a.shown_finish) |now| if (std.meta.eql(now, wanted)) return changed;
    // Large for the stack, and rarely needed.
    const bands = if (strip) |of| of.count() else 1;
    const normal = bands * (1 + look.masks.len);
    const above = finished.hdr_stops > 0;
    const own: []Curves = if (strip == null and !above) &.{} else a.gpa.alloc(Curves, if (above) 2 * normal else normal) catch {
        a.notify("Not enough memory for color", .{});
        return changed;
    };
    defer a.gpa.free(own);
    const curves = if (own.len == 0) s.curves else own;
    if (own.len > 0) {
        if (strip == null) @memcpy(own[0..normal], s.curves);
        const first = if (strip == null) normal else 0;
        parallel.rows(own.len - first, ColorBands{ .curves = own, .first = first, .normal = normal, .bands = bands, .app = a, .source = &d.source, .look = &look }, ColorBands.bake);
    }
    const stock_at = if (finished.film_look.stock) |t| @intFromPtr(t) else 0;
    if (a.shown_stock == null or a.shown_stock.? != stock_at) {
        if (finished.film_look.stock) |t| {
            const values = t.forShader(a.gpa) catch {
                a.notify("Not enough memory for color", .{});
                return changed;
            };
            defer a.gpa.free(values);
            c.fc_upload_film_stock(values.ptr, values.len);
        } else c.fc_upload_film_stock(&Stock.none, Stock.none.len);
        a.shown_stock = stock_at;
    }
    // A table is large, and stays while the sliders move.
    const look_at = if (finished.look) |*l| l.address() else 0;
    if (a.shown_look == null or a.shown_look.? != look_at) {
        if (finished.look) |*t| {
            const values = t.forShader(a.gpa) catch {
                a.notify("Not enough memory for color", .{});
                return changed;
            };
            defer a.gpa.free(values);
            c.fc_upload_color_look(values.ptr, values.len);
        } else c.fc_upload_color_look(&Table.none, Table.none.len);
        a.shown_look = look_at;
    }
    finished.gamut = a.screen_colors;
    finished.measured = a.measured_colors;
    const finish = finished.forShader(bands, .window);
    c.fc_upload_color_finish(&finish, &finished.forShader(bands, .video), &finished.forShader(bands, .hdr_video), @ptrCast(curves.ptr), curves.len * Curves.floats);
    a.shown_finish = wanted;
    return true;
}

/// Sends what *Halation* and *Bloom* add. Returns whether it is something else now.
fn refreshGlows(a: *App, s: *const Colors) bool {
    const wanted: ?u32 = if (s.glows != null) s.glows_stamp else null;
    if (std.meta.eql(a.shown_glows, wanted)) return false;
    for ([_]usize{ c.FC_LAYER_GLOW, c.FC_LAYER_GLOW_ABOVE }, 0..) |layer, i| {
        const g: Glow = if (s.glows) |*both| (if (i == 0) both.normal else both.above) else .{};
        sendLayer(a, layer, g.texels.ptr, g.w > 0, true, g.w, g.h);
    }
    a.shown_glows = wanted;
    return true;
}

pub const ShownFinish = struct { key: color.Key, strip: ?Strip, gamut: fwg.Gamut, measured: fwg.Gamut, stops: f32, shine: ?[2]f32 };

const ColorBands = struct {
    /// Those of the normal picture, then as many for HDR if it has that.
    curves: []Curves,
    /// The first to make.
    first: usize,
    normal: usize,
    bands: usize,
    app: *const App,
    source: *const sensor.Source,
    look: *const Edit,

    fn bake(b: ColorBands, from: usize, to: usize) void {
        const each = 1 + b.look.masks.len;
        for (b.curves[b.first..][from..to], b.first + from..) |*curves, n| {
            const i = n % b.normal;
            const look = if (b.bands > 1) b.app.bandLook(b.look, i / each) else b.look.*;
            const finish: Finish = .of(b.source, &look);
            if (n < b.normal) curves.bakeOne(&finish, i % each) else curves.bakeAbove(&finish, i % each);
        }
    }
};

/// The edit that finishes the picture in color on the screen. While
/// comparing, that is the scan as it came from the camera.
pub fn finishedLook(a: *const App, d: *const Document) Edit {
    var look = a.unhidden(d);
    if (a.compare) {
        look.colors.measured = false;
        look.masks = .{};
        look.heal = heal.none;
        look.detail = .{};
        look.presence = .{};
        look.wheels = .{};
        look.chroma = .{};
        look.film_look = .{};
        look.slices = .{};
        look.channel_curves = .{};
        look.tone = .{ .invert = look.tone.invert, .toe = color.soft_end, .shoulder = color.soft_end };
    }
    return look;
}

/// `look` as band `i` of the test strip has it.
pub fn bandLook(a: *const App, look: *const Edit, i: usize) Edit {
    var out = look.*;
    switch (a.strip.tests) {
        .exposure => out.tone.exposure += a.strip.offset(i),
        .grade => {}, // not in color
    }
    return out;
}

/// The grades of the test strip, if it is one of grades.
fn testedGrades(a: *const App, d: *const Document) ?strip_mod.Grades {
    if (a.tool != .strip or a.compare or a.strip.tests != .grade) return null;
    return a.strip.grades(d.edit.tone.printing.grade);
}

/// The tone tables for the GPU: those of the picture, or for each band of
/// the test strip those on its grade.
fn uploadCurves(a: *App, p: *const tone.Params, list: *const masks.List, grades: ?strip_mod.Grades) void {
    a.shown_grades = null;
    if (grades) |g| bands: {
        const each = list.len + 1;
        if (a.strip_tables.len != g.len * each) {
            a.gpa.free(a.strip_tables);
            a.strip_tables = &.{};
            a.strip_tables = a.gpa.alloc(tone.Lut, g.len * each) catch {
                a.notify("Not enough memory for a strip of grades", .{});
                break :bands;
            };
        }
        parallel.rows(g.len, Bands{ .tables = a.strip_tables, .each = each, .tone = p, .list = list, .grades = &g }, Bands.bake);
        c.fc_upload_curve(&a.strip_tables[0].data, a.strip_tables.len * tone.Lut.size);
        a.shown_grades = g;
        return;
    }
    c.fc_upload_curve(&a.curves.tables[0].data, (list.len + 1) * tone.Lut.size);
}

const Bands = struct {
    tables: []tone.Lut,
    each: usize,
    tone: *const tone.Params,
    list: *const masks.List,
    grades: *const strip_mod.Grades,

    fn bake(b: Bands, from: usize, to: usize) void {
        for (from..to) |i| {
            var p = b.tone.*;
            p.printing = .{ .grade = b.grades.list[i] };
            mask_curves.Curves.bakeTables(b.tables[i * b.each ..][0..b.each], p, b.list);
        }
    }
};

/// What masks limited to some tones read them from. Hiding *Film* does not
/// move such a mask.
/// The tones without grain, for masks and, if `shine`, for HDR on the GPU.
fn refreshGuide(a: *App, d: *const Document, list: *const masks.List, shine: bool) void {
    const r = &a.raster.reading;
    r.tone = d.edit.tone;
    var changed = false;
    if (!list.readsTones() and !shine) {
        r.guide.deinit(a.gpa);
    } else if (r.guide.data.len == 0 or a.guide_stale and !a.ui.down) {
        // As with the layers, the last one is good enough during a drag.
        r.guide.deinit(a.gpa);
        r.stamp +%= 1;
        a.guide_stale = false;
        changed = true;
        r.guide = detail.Guide.of(a.gpa, d.pixels, d.source.info.width) catch blk: {
            a.notify("Not enough memory to go by tones without grain", .{});
            break :blk .{};
        };
    }
    const g = &r.guide;
    const there = shine and g.data.len > 0;
    if (!there or !changed and a.shown_layers[c.FC_LAYER_GUIDE]) return sendLayer(a, c.FC_LAYER_GUIDE, g.data.ptr, there, false, g.w, g.h);
    const small = a.gpa.alloc(f16, g.data.len) catch return sendLayer(a, c.FC_LAYER_GUIDE, g.data.ptr, false, false, 0, 0);
    defer a.gpa.free(small);
    for (small, g.data) |*o, v| o.* = @floatCast(v);
    sendLayer(a, c.FC_LAYER_GUIDE, small.ptr, true, true, g.w, g.h);
}

/// The colors that masks limited to some go by.
fn refreshHues(a: *App, d: *const Document, list: *const masks.List) void {
    const r = &a.raster.reading;
    if (!App.inColor(d) or !list.readsColors()) {
        if (!r.hues.isEmpty()) r.setHues(a.gpa, .{});
        a.hues_of = null;
        return;
    }
    const s = if (d.colors) |*s| s else return;
    const look = a.finishedLook(d);
    const want: color.Origin = .of(&look, s.held orelse return);
    if (!r.hues.isEmpty()) {
        if (a.hues_of) |now| if (std.meta.eql(now, want)) return;
        // As with tones, the last ones are good enough during a drag.
        if (a.hues_of != null and (a.ui.down or a.panel_turn != null)) return;
    }
    a.hues_of = want;
    r.setHues(a.gpa, d.huesOf(a.gpa, &look) catch blk: {
        a.notify("Not enough memory to go by colors", .{});
        break :blk .{};
    });
}

/// While something is dragged that needs the demosaic again, the quick one will do. What
/// is there already stays as it is.
fn quickest(want: sensor.Settings, now: sensor.Settings) sensor.Settings {
    var out = want;
    out.demosaic = now.demosaic;
    if (!std.meta.eql(out, now)) out.demosaic = .linear;
    return out;
}

/// While the amount of mottle to take away is being changed, the GPU does it,
/// as doing it properly takes all repairs again. How much it has to add.
fn dragsMottle(a: *App, d: *Document, want: Rendered) ?f32 {
    if (!a.ui.down or a.shown_source == null or !std.meta.eql(a.shown_source.?, d.rendered)) return null;
    if (std.meta.eql(d.rendered.mottle, want.mottle)) return null;
    const stops = d.mottleAhead(want) orelse return null;
    if (a.shown_flecks == null or a.shown_flecks.? != d.flecks_stamp) {
        const f = d.flecks.?;
        const small = a.gpa.alloc(f16, f.data.len) catch return null;
        defer a.gpa.free(small);
        for (small, f.data) |*o, v| o.* = @floatCast(v);
        c.fc_upload_layer(c.FC_LAYER_MOTTLE, small.ptr, @intCast(f.w), @intCast(f.h));
        a.shown_flecks = d.flecks_stamp;
    }
    return stops;
}

/// Returns whether anything that can be seen from afar did change.
fn refreshLayers(a: *App, d: *const Document, need: detail.Need) bool {
    const l = &a.layers;
    // While something is dragged that changes the pixels a little, the
    // layers are still good enough.
    const again = a.layers_stale;
    if (again and a.ui.down and l.bands.len > 0 and l.have.invert == need.invert and a.made_radii[c.FC_LAYER_FINE] == need.sharpen and a.made_radii[c.FC_LAYER_SOFT] == need.blur) return false;
    // Those of single pixels are made on the GPU, from the picture it has.
    const did = l.update(d.pixels, d.source.info.width, .{ .any = need.any, .invert = need.invert }, again) catch blk: {
        l.deinit();
        a.notify("Not enough memory for sharpening and local contrast", .{});
        break :blk Layers.Changed{};
    };
    a.layers_stale = false;
    const there = l.bands.len > 0;
    sendLayer(a, c.FC_LAYER_BANDS, l.bands.ptr, there, did.bands, l.w, l.h);
    const radii = if (there) [2]f32{ need.sharpen, need.blur } else @as([2]f32, @splat(0));
    makeLayer(a, c.FC_LAYER_FINE, radii[0], &detail.recipe(.fine, detail.only(0), radii[0], detail.all_light), again);
    makeLayer(a, c.FC_LAYER_SOFT, radii[1], &detail.recipe(.soft, detail.only(0), radii[1], detail.all_light), again);
    for ([_]usize{ c.FC_LAYER_SOFT_GREEN, c.FC_LAYER_SOFT_BLUE }) |which| dropLayer(a, which);
    return did.bands;
}

/// The layers of a picture in color. The scopes have small ones of their own, from
/// `Document.drawColors`.
fn refreshColorLayers(a: *App, d: *const Document) void {
    const l = &a.color_layers;
    a.layers.deinit();
    a.layers_stale = true;
    const s = if (d.colors) |*s| s else return;
    const look = a.finishedLook(d);
    const need = contrast.layersFor(&look);
    const tones = contrast.tonesFor(&.of(&d.source, &look), &look);
    const again = a.color_layers_of != s.stamp;
    // As with the others, the last ones are good enough during a drag.
    if (again and a.color_layers_of != null and a.ui.down and l.base.bands.len > 0 and a.made_radii[c.FC_LAYER_FINE] == need.sharpen and a.made_radii[c.FC_LAYER_SOFT] == need.blur and (l.tones == null) == (tones == null)) return;
    const planes: [3][]const f16 = .{ s.planes[0], s.planes[1], s.planes[2] };
    const full = color.fullAt(&d.edit, s.held.?.wb);
    // Those of single pixels are made on the GPU, from the scan it has.
    const did = l.update(planes, full, d.source.info.width, .{ .any = need.any }, tones, again) catch blk: {
        a.notify("Not enough memory for detail and presence", .{});
        break :blk InColors.Changed{};
    };
    a.color_layers_of = s.stamp;
    const b = &l.base;
    sendLayer(a, c.FC_LAYER_BANDS, b.bands.ptr, b.bands.len > 0, did.base.bands, b.w, b.h);
    const radii = if (b.bands.len > 0) [2]f32{ need.sharpen, need.blur } else @as([2]f32, @splat(0));
    makeLayer(a, c.FC_LAYER_FINE, radii[0], &detail.recipe(.fine, InColors.light, radii[0], full), again);
    for ([_]usize{ c.FC_LAYER_SOFT, c.FC_LAYER_SOFT_GREEN, c.FC_LAYER_SOFT_BLUE }, 0..) |which, k| makeLayer(a, which, radii[1], &detail.recipe(.soft, detail.only(k), radii[1], full), again);
}

/// For *Smooth grain* of film in color in HDR.
fn refreshCalm(a: *App, d: *const Document) void {
    const s = if (d.colors) |*s| s else return a.forgetCalm();
    const own = a.shownHdr(d);
    if (!own.enabled or !(own.smooth > 0) or d.edit.medium != .color_film) return a.forgetCalm();
    const negative = d.edit.tone.invert;
    // As with the layers, the last one is good enough during a drag.
    if (a.calm_of == s.stamp and a.calm_negative == negative or a.calm_of != null and a.ui.down) return;
    a.calm.deinit(a.gpa);
    a.calm_of = s.stamp;
    a.calm_negative = negative;
    makeCalm(a, s.planes, d.source.info.width, negative) catch {
        a.calm.deinit(a.gpa);
        a.notify("Not enough memory for Smooth grain", .{});
    };
    sendLayer(a, c.FC_LAYER_CALM, undefined, a.calm.w > 0 and a.shown_layers[c.FC_LAYER_CALM], false, 0, 0);
}

fn makeCalm(a: *App, planes: color.Planes, w: usize, negative: bool) !void {
    a.calm = try .of(a.gpa, .{ planes[0], planes[1], planes[2] }, w, negative);
    const small = try a.gpa.alloc([4]f16, a.calm.texels.len);
    defer a.gpa.free(small);
    for (small, a.calm.texels) |*to, texel| for (to, texel) |*o, v| {
        o.* = @floatCast(v);
    };
    sendLayer(a, c.FC_LAYER_CALM, small.ptr, true, true, a.calm.w, a.calm.h);
}

pub fn forgetCalm(a: *App) void {
    a.calm.deinit(a.gpa);
    a.calm_of = null;
    dropLayer(a, c.FC_LAYER_CALM);
}

/// Has the GPU make a layer of single pixels, or drop it if the radius is 0.
fn makeLayer(a: *App, which: usize, radius: f32, recipe: *const c.FcLayerRecipe, again: bool) void {
    if (radius == 0) return dropLayer(a, which);
    if (!again and a.made_radii[which] == radius) return;
    a.made_radii[which] = radius;
    a.shown_layers[which] = true;
    if (c.fc_make_layer(@intCast(which), recipe)) return;
    dropLayer(a, which);
    a.made_radii[which] = radius; // not to try again in each frame of a drag
    a.notify("Not enough memory for sharpening and blur", .{});
}

fn dropLayer(a: *App, which: usize) void {
    a.made_radii[which] = 0;
    if (a.shown_layers[which]) c.fc_upload_layer(@intCast(which), null, 0, 0);
    a.shown_layers[which] = false;
}

fn sendLayer(a: *App, which: usize, data: *const anyopaque, there: bool, changed: bool, w: usize, h: usize) void {
    if (there and (changed or !a.shown_layers[which])) {
        c.fc_upload_layer(@intCast(which), data, @intCast(w), @intCast(h));
    } else if (!there and a.shown_layers[which]) c.fc_upload_layer(@intCast(which), null, 0, 0);
    a.shown_layers[which] = there;
}
