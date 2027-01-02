//! *Source* and *White balance*: how the photosites are read, the white balance, and the process
//! of digital pictures in color.
const std = @import("std");
const c = @import("c");
const sensor = @import("../../resources/sensor/source.zig");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const dials = @import("../../app/color_panel/dials.zig");
const modes = @import("../../document/modes.zig");
const camera_profile = @import("../../resources/camera_profile/camera_profile.zig");
const chart = @import("../../resources/camera_profile/chart.zig");
const kelvins = @import("../../core/color_science/white_balance.zig");
const profiles = @import("../../resources/camera_profile/library.zig");
const Camera = @import("../../resources/camera_profile/camera.zig").Camera;
const camera_colors = @import("../../resources/camera_profile/camera.zig");
const leaf = @import("../../resources/camera_profile/leaf.zig");
const Demosaic = @import("../../resources/sensor/demosaic.zig").Demosaic;
const App = @import("../../app/app.zig").App;
const draw = @import("../drawing.zig");
const Column = @import("../column.zig").Column;
const Menu = @import("../menu.zig").Menu;
const process_form = @import("../process_form.zig");
const Document = document.Document;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Rect = geo.Rect;
const Vec = geo.Vec;

fn showProcessMenu(a: *App, d: *const Document, at: Rect) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    buildProcessMenu(arena.allocator(), d, at) catch a.notify("Not enough memory for the menu", .{});
}

fn buildProcessMenu(arena: std.mem.Allocator, d: *const Document, at: Rect) !void {
    var m: Menu = .{ .arena = arena };
    const now = &d.edit.camera_profile;
    try m.add("Embedded", c.FC_CMD_PROCESS, "embedded", null, now.kind == .embedded);
    if (camera_profile.hasFilm(&d.source.info)) try m.add("Film", c.FC_CMD_PROCESS, "film", null, now.kind == .film);
    const l = profiles.library();
    const names: []const []const u8 = if (l) |x| try x.list(arena) else &.{};
    var any = false;
    for (names) |name| {
        // Those for other cameras would only be in the way.
        if (!l.?.suitsCamera(name, &d.source.info)) continue;
        if (!any) try m.separator();
        any = true;
        try m.add(std.fs.path.stem(name), c.FC_CMD_PROCESS, name, null, now.kind == .file and std.mem.eql(u8, name, now.file.slice()));
    }
    try m.separator();
    try m.add("New Process…", c.FC_CMD_PROCESS_NEW, "", null, false);
    try m.add("Import…", c.FC_CMD_PROCESS_FILE, "", null, false);
    if (names.len > 0) try m.add("Show in Finder", c.FC_CMD_PROCESS_FOLDER, "", null, false);
    try m.add("Profile Folders…", c.FC_CMD_PATHS, "", null, false);
    m.show(at);
}

fn processRow(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const now = &d.edit.camera_profile;
    const base = now.base();
    const own = camera_profile.processFor(now);
    const row = col.row(24);
    u.label(row, "Process", .body, theme.dim, .left);
    const at = rect(row.x0 + 60, row.y0, row.width() - 60, 24);
    var short: [256]u8 = undefined;
    var buf: [300]u8 = undefined;
    const name = std.fmt.bufPrint(&buf, "{s} ▾", .{u.shortened(&short, .body, now.title(), at.width() - 34)}) catch "Process ▾";
    u.explain(at, "Process");
    if (u.button(at, name, .{})) showProcessMenu(a, d, at);
    var note: [200]u8 = undefined;
    const problem: []const u8 = if (camera_profile.isMissing(now)) "Its file is gone or can’t be read" //
        else if (base.kind == .film and !camera_profile.hasFilm(&d.source.info)) "Not made for this camera" //
        else if (camera_profile.suits(now, &d.source.info)) "" //
        else if (camera_profile.chartFor(now) != null) "The chart was taken with another camera" //
        else if (profiles.library().?.cameraOf(base.file.slice())) |camera| std.fmt.bufPrint(&note, "Only for {s}", .{camera}) catch "Only for another camera" //
        else if (own) |p| (if (p.colors == .raw) "This RAW file has no matrix of its own" else if (p.colors == .libraw) "LibRaw doesn’t know this camera" else "") //
        else "";
    if (problem.len > 0) {
        const line = col.row(20);
        u.label(line, u.shortened(&short, .body, problem, line.width()), .body, theme.accent, .left);
    }
    if (own) |p| {
        const line = col.row(20);
        const what = std.fmt.bufPrint(&buf, "{s} · {s}", .{ process_form.demosaicTitle(p.demosaic), process_form.colorsTitle(p.colors, p.file) }) catch "";
        u.label(line, u.shortened(&short, .body, what, line.width()), .body, theme.dim, .left);
    }
    if (now.hasGamma() and problem.len == 0) {
        col.y += 4;
        const line = col.row(24);
        u.label(line, "Made for", .body, theme.dim, .left);
        if (u.segmented(rect(line.x0 + 60, line.y0, line.width() - 60, 24), &.{ "Gamma 2.4", "Rec. 709" }, @backingInt(now.gamma))) |i| now.gamma = @fromBackingInt(@intCast(i));
    }
    if (camera_profile.dcpFor(now)) |p| if (problem.len == 0) {
        if (p.curve != null) {
            const line = col.row(22);
            if (u.checkbox(line, "Tone curve", now.tone_curve)) now.tone_curve = !now.tone_curve;
        }
    };
    col.y += 4;
    if (a.tool == .chart) {
        const b = Column.cells(col.row(24), 2);
        if (u.button(b[0], "Match", .{ .enabled = a.chart_at != null })) a.matchChart();
        if (u.button(b[1], "Cancel", .{})) a.setTool(.view);
    } else if (u.button(col.row(24), "Match color chart", .{})) a.setTool(.chart);
    col.y += 6;
}

/// Drag across the chart, then its corners into place.
pub fn chartPane(a: *App, v: Rect, who: ui_mod.Id) void {
    const u = &a.ui;
    const d = a.doc.?;
    if (!App.hasTool(d, .chart)) return a.setTool(.view);
    const view = a.shown(d).view();
    const here = view.toSource(a.toFrame(u.mouse));
    var near: ?usize = null;
    if (a.chart_at) |q| for (q.corners, 0..) |p, i| {
        if (masks.length(masks.sub(a.toScreen(view.toFrame(p)), u.mouse)) < 11) near = i;
    };
    const inside = if (a.chart_at) |q| q.contains(here) else false;
    if (u.hot(v, who)) u.cursor = if (near != null or inside) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;
    if (u.grab(v, who)) {
        a.chart_drag = if (near) |i| .{ .corner = i } else if (inside) .{ .all = here } else .{ .new = u.mouse };
    } else if (u.active == who) if (a.chart_drag) |*drag| {
        switch (drag.*) {
            .corner => |i| a.chart_at.?.corners[i] = here,
            .all => |*from| {
                const by = masks.sub(here, from.*);
                for (&a.chart_at.?.corners) |*p| p.* = draw.add(p.*, by);
                from.* = here;
            },
            // A click draws nothing.
            .new => |from| if (@min(@abs(u.mouse.x - from.x), @abs(u.mouse.y - from.y)) > 10) {
                const to = u.mouse;
                var q: chart.Quad = undefined;
                for (&q.corners, [4]Vec{ from, .{ .x = to.x, .y = from.y }, to, .{ .x = from.x, .y = to.y } }) |*o, p| o.* = view.toSource(a.toFrame(p));
                a.chart_at = q;
            },
        }
        if (u.in.released) a.chart_drag = null;
    };
    const q = a.chart_at orelse return;
    const sound = q.isSound();
    const on: ui_mod.Color = if (sound) draw.pale else theme.accent;
    var corners: [4]Vec = undefined;
    for (&corners, q.corners) |*o, p| o.* = a.toScreen(view.toFrame(p));
    for (corners, 0..) |p, i| draw.outline(u, p, corners[(i + 1) % 4], 1, on);
    if (sound) for (0..chart.count) |patch| {
        var square = q.along().middle(patch);
        for (&square) |*p| p.* = a.toScreen(view.toFrame(p.*));
        for (square, 0..) |p, i| draw.outline(u, p, square[(i + 1) % 4], 0.8, on);
    };
    for (corners) |p| draw.drawPin(u, p, false);
}

pub fn sourceSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.source;
    if (d.source.info.mono and modes.of(d.edit.medium).channels == .one) return u.label(col.row(18), if (d.source.info.finished) (if (d.source.info.rgb) "A TIFF in color. Its colors are mixed." else "A TIFF in greyscale. Nothing to convert.") else if (d.source.info.rgb) (if (d.source.info.scanner) "Scanned in color. The colors are averaged." else "Already demosaiced. The colors are averaged.") else if (d.source.info.scanner) "Scanned in greyscale. Nothing to convert." else "Monochrome sensor. Nothing to convert.", .body, theme.dim, .left);
    const mode = modes.of(d.edit.medium);
    const monochrome = mode.monochrome;
    defer demosaicRow(a, col, d);
    if (mode.light == .kelvin) processRow(a, col, d);
    if (mode.light == .filters) {
        const f = &d.edit.filtration;
        const start = d.edit.colors.filters;
        _ = u.slider(col.row(24), "Cyan", &f.cyan, dials.filter(start.cyan));
        _ = u.slider(col.row(24), "Magenta", &f.magenta, dials.filter(start.magenta));
        _ = u.slider(col.row(24), "Yellow", &f.yellow, dials.filter(start.yellow));
        _ = u.slider(col.row(24), "Density", &f.density, dials.filter(start.density));
        return;
    }
    if (monochrome) if (u.segmented(col.row(26), &.{ "Every photosite", "Channel mix" }, @backingInt(s.mode))) |i| {
        s.mode = @fromBackingInt(@intCast(i));
        if (s.mode == .neutral and a.tool == .pick_wb) a.tool = .view;
    };
    if (monochrome) col.y += 6;
    if (s.mode == .neutral) {
        var buf: [96]u8 = undefined;
        const t = std.fmt.bufPrint(&buf, "No demosaic. Measured gain: R ×{d:.2}, B ×{d:.2}", .{ d.source.gain_r, d.source.gain_b }) catch "";
        u.label(col.row(18), t, .body, theme.dim, .left);
    } else {
        const b = Column.cells(col.row(24), 3);
        if (u.button(b[0], "Pick neutral", .{ .on = a.tool == .pick_wb })) a.setTool(.pick_wb);
        // Of film, which has no colors of its own.
        if (monochrome and u.button(b[1], "Measured", .{})) {
            s.wb_r = d.source.gain_r;
            s.wb_b = d.source.gain_b;
        }
        if (mode.light == .kelvin and !leaf.isMeasured(&d.source.info)) {
            if (u.button(b[1], "Daylight", .{})) s.wb_r, s.wb_b = camera_colors.startOf(&d.source.info);
        } else if (u.button(b[if (monochrome) 2 else 1], "As shot", .{})) {
            s.wb_r = d.source.info.as_shot[0];
            s.wb_b = d.source.info.as_shot[2];
        }
        col.y += 4;
        if (mode.light == .kelvin) return kelvin(a, col, d);
        _ = u.slider(col.row(24), "WB red", &s.wb_r, .{ .min = 0.3, .max = 6, .default = d.origin().source.wb_r });
        _ = u.slider(col.row(24), "WB blue", &s.wb_b, .{ .min = 0.3, .max = 6, .default = d.origin().source.wb_b });
        const defaults: sensor.Settings = .{};
        inline for (.{ "Red mix", "Green mix", "Blue mix" }, 0..) |name, i| {
            _ = u.slider(col.row(24), name, &s.mix[i], .{ .min = 0, .max = 1, .default = defaults.mix[i], .scale = 100, .decimals = 0, .unit = "%" });
        }
    }
}

/// Only for pictures that were edited before there was a better one.
fn demosaicRow(a: *App, col: *Column, d: *Document) void {
    const s = &d.edit.source;
    if (d.source.info.mono or s.demosaic == Demosaic.newest) return;
    const mode = modes.of(d.edit.medium);
    if (mode.channels == .one and s.mode == .neutral) return;
    // One that the user has made says how.
    if (mode.light == .kelvin and camera_profile.processFor(&d.edit.camera_profile) != null) return;
    col.y += 6;
    const at = col.row(24);
    a.ui.explain(at, "Update demosaic");
    if (a.ui.button(at, "Update demosaic", .{})) s.demosaic = .newest;
}

/// Another way to show and set the strengths of red and blue.
fn kelvin(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.source;
    const camera: Camera = .of(&d.source.info);
    const first = d.origin().source;
    const start = kelvins.lightOf(&camera, .{ first.wb_r, first.wb_b });
    // Some strong tints look like another light. While one is dialled in, what was
    // dialled counts, or the sliders would jump.
    const gains = [2]f32{ s.wb_r, s.wb_b };
    var now = if (a.dialled) |x| (if (std.meta.eql(x.gains, gains) and std.meta.eql(x.camera, camera)) x.light else kelvins.lightOf(&camera, gains)) else kelvins.lightOf(&camera, gains);
    const warmer = u.slider(col.row(24), "Temp", &now.kelvin, .{ .min = 2000, .max = 12000, .default = start.kelvin, .decimals = 0, .unit = " K" });
    const pinker = u.slider(col.row(24), "Tint", &now.tint, .{ .min = -150, .max = 150, .default = start.tint, .decimals = 0, .signed = true });
    if (!warmer and !pinker) return;
    // Exactly, or there would still be something to reset.
    s.wb_r, s.wb_b = if (std.meta.eql(now, start)) .{ first.wb_r, first.wb_b } else kelvins.gainsOf(&camera, now);
    a.dialled = .{ .gains = .{ s.wb_r, s.wb_b }, .camera = camera, .light = now };
}
