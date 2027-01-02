//! What is measured in an open document when it is asked for: levels, the frame, and lines.
const std = @import("std");
const geo = @import("../core/geometry/geometry.zig");
const analysis = @import("../pipeline/analysis/film_range.zig");
const modes = @import("modes.zig");
const flat = @import("../resources/flat_field/flat.zig");
const perspective = @import("../core/geometry/perspective.zig");
const bend = @import("../resources/lens/bend.zig");
const lens_default = @import("../resources/lens/default.zig");
const Measured = @import("../pipeline/color/film_levels.zig").Measured;
const Finish = @import("../pipeline/color/finish.zig").Finish;
const holders = @import("../pipeline/analysis/holder.zig");
const Window = @import("../pipeline/analysis/exposed_frame.zig").Window;
const exposed = @import("../pipeline/analysis/exposed_frame.zig");
const Edit = @import("edits/edit.zig").Edit;
const ratios = @import("../core/geometry/aspects.zig");
const Document = @import("document.zig").Document;

pub fn autoLevels(d: *Document) !void {
    try d.measureLevels(&d.edit);
}

pub fn measureLevels(d: *Document, e: *Edit) !void {
    if (modes.of(e.medium).levels == .each) return d.measureColors(e);
    d.renderAs(e.rendered());
    if (e.medium == .color_digital) {
        e.tone.base = try analysis.brightest(d.gpa, &d.proxy, e.view()) orelse return;
        return;
    }
    const film = try analysis.measureFilm(d.gpa, &d.proxy, e.view()) orelse return;
    e.tone.base = film.base;
    e.tone.range = film.range;
    if (e.tone.invert or !modes.of(e.medium).film) return;
    // The white of a slide in a mount is not the light that passes by it.
    const mount = try Window.find(d.gpa, &d.proxy) orelse return;
    mount.deinit();
    var inside = e.view();
    inside.geometry.crop = try exposed.slideFrame(d.gpa, &d.proxy, inside);
    if (try analysis.brightest(d.gpa, &d.proxy, inside)) |top| e.tone.base = top;
}

/// Say whether the film is a negative. Levels that were measured are
/// measured again, but not those the user has set.
pub fn setInvert(d: *Document, invert: bool) !void {
    const e = &d.edit;
    if (e.tone.invert == invert) return;
    var then = e.*;
    if (e.medium == .film) d.measureLevels(&then) catch {};
    const each = modes.of(e.medium).levels == .each;
    const set = e.colors;
    const measured = each or then.tone.base == e.tone.base and then.tone.range == e.tone.range;
    e.tone.invert = invert;
    // In color, a slide begins and ends elsewhere, and needs no balance.
    if (measured) try d.measureLevels(e);
    if (each and set.by_hand) {
        e.colors.gain = set.gain;
        e.colors.levels.low = set.levels.low;
        e.colors.levels.high = set.levels.high;
        e.colors.by_hand = true;
    }
}

/// Make an end of color film what is at a place in the source. Returns whether there
/// was anything.
pub fn pickEnd(d: *Document, end: Measured.End, x: f32, y: f32) !bool {
    const e = &d.edit;
    if (!e.colors.measured) return false;
    const s = try d.scanColors(e, .{});
    const i = s.small[0].index(x, y) orelse return false;
    const f: Finish = .from(&d.source, e, s.held.?.wb);
    e.colors.pick(end, f.scanned(e, .{ s.small[0].data[i], s.small[1].data[i], s.small[2].data[i] }));
    return true;
}

/// Change the light a picture is corrected for. Levels that were measured
/// are measured again, but not those the user has set.
pub fn relight(d: *Document, e: *Edit, new: flat.Settings) !void {
    if (std.meta.eql(e.flat.use(), new.use())) {
        e.flat = new;
        return;
    }
    // White is what the sensor makes of it, whatever the light.
    if (!modes.of(e.medium).film) {
        e.flat = new;
        return;
    }
    if (modes.of(e.medium).levels == .each) {
        e.flat = new;
        if (!e.colors.by_hand) try d.measureColors(e);
        return;
    }
    var then = e.*;
    var measured = then.tone.base == d.initial.tone.base and then.tone.range == d.initial.tone.range;
    if (!measured) {
        try d.measureLevels(&then);
        measured = then.tone.base == e.tone.base and then.tone.range == e.tone.range;
    }
    e.flat = new;
    if (measured) try d.measureLevels(e);
}

pub fn setFlat(d: *Document, new: flat.Settings) !void {
    try d.relight(&d.edit, new);
    d.renderSource();
}

/// Straighten by the edges of the film holder or the mount of a slide, if
/// there is any to be seen, and crop to the film, trimmed to the listed ratio it comes closest to.
pub fn cropToFilm(d: *Document) !void {
    d.renderSource();
    // Its edges are straight where the lens of the camera has no part in it.
    var view = d.edit.scanView();
    const tilted = view.geometry.perspective;
    view.geometry.tilt(.{});
    // A slide is in a mount, which is not to be taken for the film.
    const mount = if (!d.edit.tone.invert) try Window.find(d.gpa, &d.proxy) else null;
    defer if (mount) |m| m.deinit();
    const turned = if (mount) |*m| try m.tilt(view.warp) else try holders.holderTilt(d.gpa, &d.proxy, view.warp);
    if (turned) |tilt| view.geometry.turnAround(if (view.geometry.mirror) tilt else -tilt);
    const frame = if (mount) |*m| try m.frame(view) else (try analysis.measureFilm(d.gpa, &d.proxy, view) orelse return).frame;
    if (frame.width() <= 64 or frame.height() <= 64) return;
    const g = &d.edit.geometry;
    g.perspective = .{};
    g.punch = 1;
    const aspect = ratios.nearestAspect(frame);
    g.straighten(view.geometry.angle, frame);
    if (ratios.aspects[aspect].ratio) |r| g.setAspect(if (g.crop.width() >= g.crop.height()) r else 1 / r);
    g.tilt(tilted);
}

/// Distance of the lens from the film when it was exposed, in diagonals of
/// the scan. Null unless the metadata tell.
pub fn filmFocal(d: *const Document) ?f32 {
    const mm = d.edit.info.focal;
    if (!modes.of(d.edit.medium).film) {
        const focal = if (mm > 0) mm else d.source.info.focal;
        const diagonal = d.source.info.sensor_diagonal;
        return if (focal > 0 and diagonal > 0) focal / diagonal else null;
    }
    // That of the lens the scan was made with is of no use.
    if (mm <= 0 or @abs(mm - d.source.info.focal) < 0.5) return null;
    var o = d.edit.original;
    if (!o.isPlaced()) o.film = (exposed.findFrame(d.gpa, &d.proxy, d.edit.scanView()) catch null) orelse return null;
    const size = o.actualFormat().size();
    const g = d.edit.geometry;
    return mm / std.math.hypot(size[0], size[1]) * std.math.hypot(o.film.size[0], o.film.size[1]) / std.math.hypot(g.src_w, g.src_h);
}

/// Work out from the lines in the picture how the camera was tilted. Null if
/// there are too few. `g` says where to look.
pub fn findTilt(d: *Document, g: geo.Geometry, mode: perspective.Mode) !?geo.Perspective {
    d.renderSource();
    var view = d.edit.view();
    view.geometry = g;
    const lines = try perspective.findLines(d.gpa, &d.proxy, view);
    defer d.gpa.free(lines);
    var p = try perspective.solve(d.gpa, lines, std.math.hypot(g.src_w, g.src_h), mode, d.filmFocal()) orelse return null;
    p.aspect = d.edit.geometry.perspective.aspect;
    return p.besides(g.angle);
}

/// Work out from the lines in the picture how the taking lens bent them.
/// Null if there are too few.
pub fn findBend(d: *Document) !?bend.Found {
    const bows = try d.measureBend();
    defer d.gpa.free(bows);
    return bend.vote(d.gpa, &.{bows});
}

/// The same for one of several pictures. The caller frees it.
pub fn measureBend(d: *Document) ![]bend.Bow {
    d.renderSource();
    const g = d.edit.geometry;
    // A frame that was found is known to have its edges left out.
    const crop = if (g.isCropped() and d.edit.original.film.found != .frame) g else null;
    return bend.measure(d.gpa, &d.proxy, &d.edit.original, d.edit.scanView().warp, crop);
}

/// Find out where the film is and what its lens did there, after `e` got
/// other settings for it. Looks for the film again only if told to.
pub fn settleOriginal(d: *const Document, io: std.Io, e: *Edit, again: bool) void {
    const o = &e.original;
    if (!o.enabled or !modes.of(e.medium).has(.original)) return;
    const g = e.geometry;
    if (again or !o.isPlaced()) o.film = (exposed.findFrame(d.gpa, &d.proxy, e.scanView()) catch null) orelse .whole(g.src_w, g.src_h);
    lens_default.refitOriginal(d.gpa, io, o, &e.info);
}
