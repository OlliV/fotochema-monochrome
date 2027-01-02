//! The line below the picture, which also says what the tool in hand does.
const std = @import("std");
const c = @import("c");
const curve = @import("../pipeline/tone/curve.zig");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const document = @import("../document/document.zig");
const masks = @import("../pipeline/masks/masks.zig");
const perspective = @import("../core/geometry/perspective.zig");
const Vignette = @import("../pipeline/tone/vignette.zig").Vignette;
const strip_mod = @import("../pipeline/tone/strip.zig");
const keys = @import("keys.zig");
const browser = @import("browser/browser.zig");
const fwg = @import("../core/color_science/fwg.zig");
const modes = @import("../document/modes.zig");
const color = @import("../pipeline/color/color.zig");
const App = @import("../app/app.zig").App;
const app_mod = @import("../app/app.zig");
const Curves = @import("../pipeline/monochrome/curves.zig").Curves;
const Document = document.Document;
const cap = keys.cap;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Vec = geo.Vec;

/// The current picture's rating.
pub fn currentRating(a: *const App) ?u8 {
    if (a.browser.current()) |i| return a.browser.listing.?.items[i].rating;
    return if (a.doc) |d| d.rating else null;
}

fn currentRejected(a: *const App) bool {
    if (a.browser.current()) |i| return a.browser.listing.?.items[i].rejected;
    return if (a.doc) |d| d.rejected else false;
}

pub fn statusBar(a: *App, opening: ?browser.Browser.Opening) void {
    const u = &a.ui;
    const left = a.viewer().x0;
    const bar = rect(left, a.size.y - app_mod.status_h, a.right() - left, app_mod.status_h);
    u.box(bar, theme.panel, 0);
    u.box(rect(left, bar.y0, bar.width(), 1), theme.line, 0);
    var progress: [1200]u8 = undefined;
    const exporting: ?[]const u8 = if (a.batch) |b| b.status(&progress) else if (a.stitching) |j| j.status(&progress) else if (a.pasting) |p| p.status(&progress) else null;
    const searched: ?f32 = if (a.stitching) |j| j.progress.share() else if (a.finding) |f| f.progress.share() else if (a.fogging) |f| f.progress.share() else if (a.denoising) |j| j.progress.share() else if (a.demoireing) |j| j.progress.share() else null;
    if (searched != null) c.fc_request_redraw_in(0.1);
    const repaired: ?f32 = if (a.mend) |m| m.job.share() else a.remade;
    const switched: ?f32 = if (a.switching) |t| if (t.prepared orelse false) 0.6 else 0.15 else null;
    const finished: ?[2]usize = if (a.batch) |b| .{ b.at.load(.acquire), b.paths.len } else if (a.pasting) |p| .{ p.at, p.paths.len } else null;
    if (if (finished) |f| @as(f32, @floatFromInt(@min(f[0], f[1]))) / @as(f32, @floatFromInt(@max(1, f[1]))) else (if (a.stitching != null) searched else null) orelse switched orelse repaired orelse searched) |part| {
        u.box(rect(left, bar.y0, bar.width(), 2), theme.control, 0);
        if (part > 0) u.box(rect(left, bar.y0, bar.width() * part, 2), theme.accent, 0);
    } else if (opening) |o| u.progress(rect(left, bar.y0, bar.width(), 2), o.share, o.phase);
    if (a.page == .print) return a.printStatus(bar);
    if (a.inGrid()) {
        if (exporting orelse if (a.notice[0] != 0) std.mem.sliceTo(&a.notice, 0) else null) |text| return u.label(.{ .x0 = left + 12, .y0 = bar.y0, .x1 = bar.x1, .y1 = bar.y1 }, text, .body, theme.dim, .left);
        // Names alone may be the same in every folder.
        const l = a.browser.listing;
        if (l != null and l.?.found) if (a.browser.current()) |i| {
            var short: [1100]u8 = undefined;
            var whole: [1100]u8 = undefined;
            const folder = std.fmt.bufPrint(&whole, "/{s}", .{std.fs.path.dirname(l.?.items[i].name) orelse ""}) catch "";
            return u.label(.{ .x0 = left + 12, .y0 = bar.y0, .x1 = bar.x1, .y1 = bar.y1 }, u.shortened(&short, .body, folder, bar.width() - 24), .body, theme.dim, .left);
        };
        const hint = "`0` – `5` rate · " ++ cap(.reject) ++ " reject · " ++ cap(.look) ++ " look closer · `⇧` or `⌘` click to select several · " ++ cap(.overview) ++ " all keys · pinch to resize";
        return u.rich(left + 12, (bar.y0 + bar.y1) / 2, u.richFit(hint, bar.width() - 24), theme.dim);
    }
    const refused = currentRejected(a);
    if (refused) u.label(.{ .x0 = bar.x1 - 70, .y0 = bar.y0, .x1 = bar.x1 - 12, .y1 = bar.y1 }, "Rejected", .body, theme.accent, .right);
    const stars_x = bar.x1 - 12 - Ui.stars_width(12) - @as(f32, if (refused) 66 else 0);
    if (a.currentRating()) |now| if (u.stars(stars_x, (bar.y0 + bar.y1) / 2, 12, now, ui_mod.id("rating"), true)) |n| a.rate(null, n);
    const d = a.doc orelse return;
    if (a.page == .loupe) a.versionButtons(rect(stars_x - 226, bar.y0 + 3, 210, 20));
    const room = (if (a.page == .loupe) stars_x - 226 else stars_x) - left - 24;
    var repairs: [64]u8 = undefined;
    const message: ?[]const u8 = exporting orelse if (opening) |o| o.text else if (a.switching) |t| (if (modes.of(t.to).channels == .three) "Switching to color…" else "Switching…") else if (repaired) |part| std.fmt.bufPrint(&repairs, "Repairing… {d:.0}%", .{100 * part}) catch "" else if (a.message[0] != 0) std.mem.sliceTo(&a.message, 0) else if (a.notice[0] != 0) std.mem.sliceTo(&a.notice, 0) else if (a.fogging) |f| std.fmt.bufPrint(&repairs, "Looking for fog and bands… {d:.0}%", .{100 * f.progress.share()}) catch "" else null;
    if (message) |text| {
        var short: [1200]u8 = undefined;
        u.label(.{ .x0 = left + 12, .y0 = bar.y0, .x1 = bar.x1, .y1 = bar.y1 }, u.shortened(&short, .body, text, room), .body, theme.dim, .left);
    } else {
        // Leaves the densitometer its place, so that nothing changes when
        // the pointer gets to the picture.
        const all = toolHint(a, d);
        const colors: f32 = if (!App.inColor(d)) 0 else if (modes.of(d.edit.medium).film) 30 else 170;
        var part = u.richFit(all, room - colors - @as(f32, if (a.printed() != null) 330 else 250));
        if (part.len == 0 and !a.viewer().contains(u.mouse)) part = u.richFit(all, room);
        u.rich(left + 12, (bar.y0 + bar.y1) / 2, part, theme.dim);
    }

    // Densitometer under the pointer.
    if (!a.viewer().contains(u.mouse)) return;
    // It measures the edited picture.
    if (a.printed() == null) if (a.splitArea()) |r| if (u.mouse.x < std.math.lerp(a.viewer().x0, a.viewer().x1, a.splitIn(r))) return;
    const t = a.sampleAt(u.mouse) orelse return;
    if (App.inColor(d)) {
        const p = a.sourceAt(u.mouse);
        var look = a.finishedLook(d);
        if (a.tool == .strip and !a.compare) look = a.bandLook(&look, a.strip.band(a.rectToScreen(look.geometry.crop), u.mouse));
        const rgb = d.finishedColor(&look, .srgb, p.x, p.y) orelse return;
        const exported = d.finishedColor(&look, a.export_colors, p.x, p.y) orelse return;
        const edges = (if (a.compare) Vignette{} else look.vignette).over(look.geometry.crop);
        const shade = struct {
            fn each(app: *const App, tones: [3]f32, place: Vec, around: anytype) [3]f32 {
                var out: [3]f32 = undefined;
                for (&out, tones) |*o, v| o.* = app.curves.finished(null, null, color.asLight(v), place, .{}, around, app.toFrame(app.ui.mouse));
                return out;
            }
        }.each;
        var in_light: [48]u8 = undefined;
        const light = if (modes.of(d.edit.medium).film) "" else stopsFromWhite(&in_light, d.stopsOfColors(&look, p.x, p.y) orelse return);
        const tone_ = shade(a, @splat(color.greyOf(rgb)), p, &edges)[0];
        const out = shade(a, exported, p, &edges);
        var in_print: [32]u8 = undefined;
        const print = if (a.printed() != null) std.fmt.bufPrint(&in_print, "   Printed {d:.0}%", .{a.color_proof.?.lightOf(shade(a, rgb, p, &edges)) * 100}) catch "" else "";
        var line: [160]u8 = undefined;
        const s = std.fmt.bufPrint(&line, "{s}{s}Tone {d:.0}%   R{d:.0}  G{d:.0}  B{d:.0} ({s}){s}", .{ light, if (light.len > 0) "   " else "", tone_ * 100, out[0] * 100, out[1] * 100, out[2] * 100, nameOf(a.export_colors), print }) catch return;
        return u.label(.{ .x0 = 0, .y0 = bar.y0, .x1 = stars_x - 16, .y1 = bar.y1 }, s, .body, theme.text, .right);
    }
    var buf: [128]u8 = undefined;
    const density = d.edit.tone.base - @log10(@max(t, 1e-6));
    const coarse = a.layers.coarse();
    const look = a.shown(d);
    const edges = (if (a.compare) Vignette{} else look.vignette).over(look.geometry.crop);
    // In a band of the test strip, as it shows.
    var band: Curves.Band = .{};
    if (a.tool == .strip and !a.compare) {
        const i = a.strip.band(a.rectToScreen(look.geometry.crop), u.mouse);
        const each = a.curves.count + 1;
        switch (a.strip.tests) {
            .exposure => band.shift = strip_mod.shift(a.strip.offset(i), look.tone.invert),
            .grade => if (a.shown_grades) |g| if (i < g.len) {
                band.tables = a.strip_tables[i * each ..][0..each];
            },
        }
    }
    const value = a.curves.finished(&a.raster, &coarse, t, a.sourceAt(u.mouse), band, &edges, a.toFrame(u.mouse));
    var in_print: [32]u8 = undefined;
    const print = if (a.printed() != null) std.fmt.bufPrint(&in_print, "   Printed {d:.0}%", .{a.proof_table.?.lightOf(value) * 100}) catch "" else "";
    if (a.marks == .zones) a.pointer_zone = @round(curve.zone(value));
    // Film adds density to its base; a sensor is full at white.
    var in_light: [48]u8 = undefined;
    const light = if (modes.of(d.edit.medium).film)
        std.fmt.bufPrint(&in_light, "Density {d:.2} above base", .{density}) catch ""
    else
        stopsFromWhite(&in_light, -density / @log10(2.0));
    const s = std.fmt.bufPrint(&buf, "{s}   Tone {d:.0}%   Zone {s}{s}", .{ light, value * 100, curve.zoneName(value), print }) catch return;
    u.label(.{ .x0 = 0, .y0 = bar.y0, .x1 = stars_x - 16, .y1 = bar.y1 }, s, .body, theme.text, .right);
}

/// Light in words, from how many stops it is above white.
fn stopsFromWhite(buf: []u8, stops: f32) []const u8 {
    return std.fmt.bufPrint(buf, "{d:.1} stops {s} white", .{ @abs(stops), if (stops > 0) "above" else "below" }) catch "";
}

pub fn nameOf(gamut: fwg.Gamut) []const u8 {
    return switch (gamut) {
        .srgb => "sRGB",
        .display_p3 => "Display P3",
    };
}

/// What can be done now, the most useful first, as the rest is left out when
/// the window is narrow.
fn toolHint(a: *const App, d: *const Document) []const u8 {
    const sizes = cap(.smaller) ++ " " ++ cap(.larger) ++ " size · ";
    const finish = cap(.done) ++ " done";
    return switch (a.tool) {
        .view => if (a.page == .loupe)
            "`0` – `5` rate · `←` `→` next picture · " ++ cap(.back) ++ " grid · " ++ cap(.edit) ++ " edit · " ++ cap(.overview) ++ " all keys"
        else if (a.bypassed)
            "The picture before editing · it comes back when you change something or press " ++ cap(.scan) ++ " · exports are not affected"
        else if (a.hidden.count() + a.hidden_masks.count() + a.hidden_looks.count() + a.hiddenInMasks() > 0 and a.page == .edit)
            "Hidden tools are only hidden here · exports still use them"
        else if (a.marked() == .clipping)
            (if (App.inColor(d)) "Pure black in blue, full red, green or blue in red · exports are not affected · " ++ cap(.clipping) ++ " back to normal" else "Pure black in blue, pure white in red · exports are not affected · " ++ cap(.clipping) ++ " back to normal")
        else if (a.marked() == .zones)
            "Each zone in its own grey, the one under the pointer in red · exports are not affected · " ++ cap(.zones) ++ " back to normal"
        else if (a.printed() != null)
            "As in print · exports are not affected · " ++ cap(.proof) ++ " back to normal · " ++ cap(.split) ++ " side by side"
        else
            cap(.overview) ++ " all keys · " ++ cap(.split) ++ " before and after · double-click for 1:1 · scroll to pan · pinch to zoom",
        .crop => if (a.leveling or a.level_from != null)
            "Draw along something that should be level or upright · `Esc` cancel"
        else
            "Drag a handle to resize · outside to rotate · " ++ cap(.straighten) ++ " drag a line to straighten · " ++ finish,
        .people => if (a.look == .darker_background)
            "Click the people who stay as they are · everyone else gets darker with the background · " ++ finish
        else
            "Click the people this look is for, and again to leave them out · " ++ finish,
        .pick_base => if (d.edit.tone.invert) "Click clear, unexposed film" else "Click the brightest white",
        .pick_white => if (d.edit.tone.invert) "Click the densest highlight" else "Click the darkest black",
        .area => if (a.measured == null)
            "Drag over what the scopes should measure · " ++ cap(.area) ++ " or " ++ cap(.done) ++ " done"
        else
            "Drag the box to move it, or outside it for another · click outside it or press " ++ cap(.area) ++ " for the whole picture · " ++ cap(.done) ++ " keep it and go on",
        .pick_wb => "Click something that should be neutral",
        .chart => if (a.chart_at == null) "Drag from one corner patch of the chart to the opposite one · `Esc` cancel" else "Drag the corners until each square lies inside its patch · `Enter` match · `Esc` cancel",
        .mask => a.maskHint(),
        .pick_tone => "Click the tone that the mask should keep to",
        .pick_color => "Click the color that the mask should keep to, or drag over several · `Esc` cancel",
        .strip => switch (a.strip.tests) {
            .exposure => "Click a step to use its exposure · drag across the picture from dark to light to lay the strip · " ++ finish,
            .grade => "Click a step to use its paper grade · drag across the picture from soft to hard to lay the strip · " ++ finish,
        },
        .guide => if (a.guide_count < 2) "Draw along two or more lines that should be upright or level" else if (a.guide_count < perspective.most_guides) "Draw up to four lines, or drag their ends · " ++ cap(.guide_remove) ++ " remove the last · " ++ finish else "Drag the ends of a line to adjust · " ++ cap(.guide_remove) ++ " remove the last · " ++ finish,
        .heal => if (a.finding != null)
            switch (a.healing) {
                .drying => "Looking for drying marks · go on editing meanwhile · `Esc` stop",
                .spill, .edge => "Looking for spills · go on editing meanwhile · `Esc` stop",
                else => "Looking for dust · go on editing meanwhile · `Esc` stop",
            }
        else if (a.dust != null)
            cap(.repair_dust) ++ " repair what is outlined in red · click one to leave it alone · `Esc` forget them"
        else if (a.heal_side != null)
            "Move to the opposite side and click · hold `Shift` for a square · `Esc` start over"
        else if (a.selectedHeal() != null and a.selectedCopy() == null)
            cap(.heal_remove) ++ " remove · " ++ sizes ++ finish
        else if (a.healing == .patch and a.selectedHeal() == null)
            "Drag from the middle of a round patch to its edge · " ++ cap(.drying) ++ " rectangles · " ++ finish ++ " · click an outline to select it"
        else if (a.healsWithAi() and a.selectedHeal() == null)
            "Paint over all of what should go, and a little around it · " ++ sizes ++ cap(.drying) ++ " dust · " ++ finish ++ " · click a repair to select it"
        else if (a.healing == .moire and a.selectedHeal() == null)
            "Paint over colored bands in cloth and other fine patterns · " ++ sizes ++ cap(.drying) ++ " AI · " ++ finish ++ " · click an outline to select it"
        else if (a.healing == .rectangle and a.selectedHeal() == null and d.edit.medium == .color_digital)
            "Drag along one side of a rectangular patch, from corner to corner · " ++ cap(.drying) ++ " moiré · " ++ finish ++ " · click an outline to select it"
        else if (a.healing == .rectangle and a.selectedHeal() == null)
            "Drag along one side of a rectangular patch, from corner to corner · " ++ cap(.drying) ++ " dust · " ++ finish ++ " · click an outline to select it"
        else if (a.healing == .drying and a.selectedHeal() == null)
            "Click a spot or paint along a line left by drying · " ++ cap(.find_dust) ++ " find them · " ++ sizes ++ cap(.drying) ++ " spills · " ++ finish ++ " · click a repair to select it"
        else if (a.healing == .spill and a.selectedHeal() == null)
            "Paint over spills and some of the film around them, one or many at once · " ++ cap(.find_dust) ++ " find them · " ++ sizes ++ cap(.drying) ++ " their edges · " ++ finish ++ " · click an outline to select it"
        else if (a.healing == .edge and a.selectedHeal() == null)
            "Paint along the edge of a spill too large to paint over · " ++ cap(.find_dust) ++ " find them · " ++ sizes ++ cap(.drying) ++ " patches · " ++ finish ++ " · click an outline to select it"
        else if (a.selectedHeal() == null and !modes.of(d.edit.medium).repairs.get(.drying))
            "Click a speck or paint along a hair · " ++ cap(.find_dust) ++ " find dust · " ++ cap(.drying) ++ " patches · " ++ sizes ++ finish ++ " · click a repair to select it"
        else if (a.selectedHeal() == null)
            "Click a speck or paint along a hair · " ++ cap(.find_dust) ++ " find dust · " ++ cap(.drying) ++ " drying marks · " ++ sizes ++ finish ++ " · click a repair to select it"
        else
            "Drag the outline to copy from elsewhere · " ++ sizes ++ cap(.other_film) ++ " another place · " ++ cap(.heal_remove) ++ " remove · " ++ finish,
    };
}
