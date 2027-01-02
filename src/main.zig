//! Entry point and the C callbacks the platform layer drives us with.
const std = @import("std");
const c = @import("c");
const Split = @import("core/memory.zig").Split;
const App = @import("app/app.zig").App;
const settings = @import("document/settings.zig");
const models = @import("platform/models.zig");
const stocks = @import("pipeline/color/film_look/stocks.zig");
const paths = @import("app/paths.zig");
const preferences = @import("app/preferences.zig");
const color_panel = @import("app/color_panel/color_panel.zig");
const headless = @import("mcp/headless.zig");
const relay = @import("mcp/relay.zig");
const Live = @import("mcp/live.zig").Live;
const profiles = @import("resources/camera_profile/library.zig");
const scripts = @import("app/script.zig");

const shaders = @import("platform/shaders.zig").source;

pub var app: App = undefined;
/// Steps of a script are for the window on the other screen.
pub var script_second = false;
/// Only in the app with a window.
var live: ?Live = null;

pub const panic = std.debug.FullPanic(struct {
    fn panic(message: []const u8, first: ?usize) noreturn {
        headless.giveBackOutput();
        std.debug.defaultPanic(message, first);
    }
}.panic);

export fn fc_app_text(text: ?[*:0]const u8, entered: bool) void {
    app.finishText(if (text) |t| std.mem.span(t) else null, entered);
}
export fn fc_app_event(e: *const c.FcEvent) void {
    app.event(e.*);
}
export fn fc_app_render(second: bool, w: f32, h: f32, scale: f32) void {
    app.followInspector();
    app.render(second or script_second, w, h, scale);
    color_panel.show(app.panelLights());
}
export fn fc_app_video(w: u32, h: u32, image: *c.FcImageView, own_before: *bool) bool {
    const p = app.videoPicture(@floatFromInt(w), @floatFromInt(h)) orelse return false;
    image.* = p.image;
    own_before.* = p.own_before;
    return true;
}
export fn fc_app_open(path: [*:0]const u8) void {
    app.openNew(std.mem.span(path));
}
export fn fc_app_command(cmd: c_int) void {
    const was = app.enter(app.keys_bare);
    defer app.leave(was);
    app.command(cmd);
}
export fn fc_app_second_has_keys(has: bool) void {
    app.keys_bare = has and app.second;
}
export fn fc_app_command_enabled(cmd: c_int) bool {
    return app.commandEnabled(cmd);
}
/// What was done on the color panel since. It counts only while the window can
/// take it, so that nothing changes behind a dialog or another program.
pub fn followColorPanel() void {
    const was = app.enter(app.keys_bare);
    defer app.leave(was);
    while (color_panel.next()) |e| app.panelEvent(e, c.fc_window_listens());
}
export fn fc_app_wake() void {
    followColorPanel();
    app.poll();
    if (live) |*l| l.poll();
}
export fn fc_app_export(folder: [*:0]const u8, options: *const c.FcExportOptions) void {
    app.exportChosen(std.mem.span(folder), .fromC(options.*));
}
export fn fc_app_existing(existing: c_int, all: bool) void {
    app.existingChosen(std.enums.fromInt(@import("output/export/naming.zig").Existing, existing), all);
}
export fn fc_app_export_token(i: usize, name: *[*:0]const u8, what: *[*:0]const u8) bool {
    const tokens = @import("output/export/naming.zig").tokens;
    if (i >= tokens.len) return false;
    name.* = tokens[i].name.ptr;
    what.* = tokens[i].what.ptr;
    return true;
}
export fn fc_app_export_example(options: *const c.FcExportOptions, out: [*]u8, size: usize) bool {
    return app.exportExample(.fromC(options.*), out[0..size]);
}
export fn fc_app_export_preset(name: [*:0]const u8, options: ?*const c.FcExportOptions, replace: bool) ?[*:0]const u8 {
    return app.changeExportPreset(std.mem.span(name), if (options) |o| .fromC(o.*) else null, replace);
}
export fn fc_app_field(field: usize, value: [*:0]const u8) bool {
    return app.fillIn(@fromBackingInt(@intCast(field)), std.mem.span(value));
}
export fn fc_app_field_back(field: usize) void {
    app.takeBack(@fromBackingInt(@intCast(field)));
}
export fn fc_app_fields_done(ok: bool) void {
    app.finishInfo(ok);
}
export fn fc_app_menu(cmd: c_int, value: ?[*:0]const u8) void {
    app.menu(cmd, if (value) |v| std.mem.span(v) else "");
}
export fn fc_app_left_fullscreen() void {
    app.leftFullscreen();
}
export fn fc_app_folder_changed() void {
    app.browser.lookAgain();
}
export fn fc_app_save() void {
    app.save();
}
export fn fc_app_quit() void {
    color_panel.end(app.io);
    if (live) |*l| l.deinit();
    app.quit();
}
pub export fn fc_app_preferences_changed() void {
    usePreferences();
}
export fn fc_app_paths(kind: c_int, out: [*]c.FcPath, most: usize) usize {
    return paths.list(&app, @fromBackingInt(@intCast(kind)), out[0..most]);
}
export fn fc_app_add_path(kind: c_int, path: [*:0]const u8) bool {
    return paths.add(&app, @fromBackingInt(@intCast(kind)), std.mem.span(path));
}
export fn fc_app_remove_path(kind: c_int, path: [*:0]const u8) void {
    paths.remove(&app, @fromBackingInt(@intCast(kind)), std.mem.span(path));
}
export fn fc_app_model_path(model: c_int) [*:0]const u8 {
    return models.path(@intCast(model)).ptr;
}
export fn fc_app_model_changed() void {
    app.modelChanged();
}
export fn fc_app_colors_chosen() void {
    app.measureIn(preferences.measuredColors());
    app.exportIn(preferences.exportColors());
}
export fn fc_app_color_panel_look() void {
    color_panel.look();
}
export fn fc_app_color_panel_use() void {
    if (live != null) color_panel.set(preferences.colorPanel()); // script runs leave it alone
}
export fn fc_app_color_panel() c.FcColorPanel {
    const choice = preferences.colorPanel();
    var out: c.FcColorPanel = .{ .on = choice.on, .light = choice.light, .least = color_panel.min_light, .most = color_panel.max_light, .reverse = preferences.reversesBalls() };
    const state = color_panel.state();
    out.state[state.describe(choice.on, out.state[0 .. out.state.len - 1]).len] = 0;
    out.battery = if (state.charge()) |percent| percent else -1;
    out.charging = state.charging;
    return out;
}

/// What the Settings window chose for the Zig side to start with.
fn usePreferences() void {
    const strip = preferences.stripStart();
    app.strip.steps = strip.steps;
    app.strip.step = strip.step;
    app.screen_colors = preferences.screenColors();
    app.showScopes(preferences.scopes());
    app.measureIn(preferences.measuredColors());
    app.exportIn(preferences.exportColors());
    if (live) |*l| l.set(preferences.letsAssistants());
}

var memory: Split = undefined;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1 and std.mem.eql(u8, args[1], "--mcp")) return relay.run(init.gpa, init.io);
    memory = .{ .small = init.gpa };
    app = .init(memory.allocator(), init.io);
    app.begin();
    defer app.deinit();
    var model_folder: [4096]u8 = @splat(0);
    c.fc_support_folder("Models", &model_folder, model_folder.len);
    models.setFolder(init.io, std.mem.sliceTo(&model_folder, 0));
    var stock_folder: [4096]u8 = @splat(0);
    c.fc_resource_folder("Film Looks", &stock_folder, stock_folder.len);
    stocks.setFolder(init.gpa, init.io, std.mem.sliceTo(&stock_folder, 0));
    defer stocks.close();
    if (args.len > 2 and std.mem.eql(u8, args[1], "--script")) return scripts.script(init.io, args[2..]);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--mcp-headless")) {
        if (!c.fc_headless_init(shaders)) return error.NoGpu;
        return headless.serve(&app, init.io, args[2..]);
    }
    c.fc_keep_settings();
    var layout: [320]u8 = @splat(0);
    c.fc_get_setting("panels", &layout, layout.len);
    app.panels = .parse(std.mem.sliceTo(&layout, 0));
    var copy: [1024]u8 = @splat(0);
    c.fc_get_setting("copy", &copy, copy.len);
    app.copy_parts = settings.parse(std.mem.sliceTo(&copy, 0), settings.usual);
    app.loadRecent();
    live = .init(&app, init.io);
    scripts.waits = false;
    app.gradual = true;
    usePreferences();
    fc_app_color_panel_use();
    app.loadFlats();
    app.loadPapers();
    app.print.load();
    var presets: [4096]u8 = @splat(0);
    c.fc_support_folder("Presets", &presets, presets.len);
    app.setPresetFolder(std.mem.sliceTo(&presets, 0));
    var processes: [4096]u8 = @splat(0);
    c.fc_support_folder("Processes", &processes, processes.len);
    profiles.setFolder(app.gpa, init.io, std.mem.sliceTo(&processes, 0));
    var cache: [4096]u8 = @splat(0);
    c.fc_cache_folder(&cache, cache.len);
    app.browser.cache = std.mem.sliceTo(&cache, 0);
    app.browser.library.keepIn(app.browser.cache);
    var roots: [32 << 10]u8 = undefined;
    roots[0] = 0;
    c.fc_get_setting("library", &roots, roots.len);
    app.browser.library.setRoots(std.mem.sliceTo(&roots, 0));
    var shown: [8]u8 = @splat(0);
    c.fc_get_setting("browser", &shown, shown.len);
    app.browser.shown = shown[0] != '0';
    var page: [8]u8 = @splat(0);
    c.fc_get_setting("page", &page, page.len);
    if (page[0] == 'g') app.page = .grid;
    if (page[0] == 'p') app.page = .print;
    for (std.enums.values(paths.Kind)) |kind| paths.load(&app, kind);
    if (profiles.library()) |l| l.preload();
    var last_folder: [4096]u8 = @splat(0);
    c.fc_get_setting("folder", &last_folder, last_folder.len);
    var last_file: [1024]u8 = @splat(0);
    c.fc_get_setting("file", &last_file, last_file.len);
    app.browser.restore(std.mem.sliceTo(&last_folder, 0), std.mem.sliceTo(&last_file, 0));
    // Options starting with a dash are for AppKit, such as -AppleLanguages.
    if (args.len > 1 and !std.mem.startsWith(u8, args[1], "-")) {
        var full: [std.c.PATH_MAX]u8 = undefined;
        app.openNew(if (std.c.realpath(args[1].ptr, &full)) |p| std.mem.span(p) else args[1]);
    }
    c.fc_run(shaders);
}

/// Of the window that isn't there: its width, height and pixels per point.
pub const usual_size: [3]f32 = .{ 1440, 900, 2 };

test {
    _ = @import("app/browser/library.zig");
    _ = @import("app/browser/listing.zig");
    _ = @import("app/browser/thumbnail.zig");
    _ = @import("app/by_name.zig");
    _ = @import("app/color_panel/color_panel.zig");
    _ = @import("app/color_panel/dials.zig");
    _ = @import("app/catalogs.zig");
    _ = @import("app/paths.zig");
    _ = @import("app/preferences.zig");
    _ = @import("core/color_science/fwg.zig");
    _ = @import("core/color_science/icc.zig");
    _ = @import("core/color_science/srgb.zig");
    _ = @import("core/color_science/white_balance.zig");
    _ = @import("core/fft.zig");
    _ = @import("core/files.zig");
    _ = @import("core/geometry/geometry.zig");
    _ = @import("core/geometry/perspective.zig");
    _ = @import("core/memory.zig");
    _ = @import("core/natural.zig");
    _ = @import("core/parallel.zig");
    _ = @import("core/simd.zig");
    _ = @import("document/bypass.zig");
    _ = @import("document/document.zig");
    _ = @import("document/edits/edit.zig");
    _ = @import("document/edits/imported.zig");
    _ = @import("document/edits/paste.zig");
    _ = @import("document/edits/presets.zig");
    _ = @import("document/modes.zig");
    _ = @import("document/roll/colors.zig");
    _ = @import("document/roll/development.zig");
    _ = @import("document/roll/roll.zig");
    _ = @import("document/settings.zig");
    _ = @import("document/sidecar.zig");
    _ = @import("mcp/guide.zig");
    _ = @import("mcp/live.zig");
    _ = @import("mcp/patch.zig");
    _ = @import("mcp/tools.zig");
    _ = @import("output/export/export.zig");
    _ = @import("output/export/finish.zig");
    _ = @import("output/export/gain.zig");
    _ = @import("output/export/naming.zig");
    _ = @import("output/export/presets.zig");
    _ = @import("output/export/tags.zig");
    _ = @import("output/print/print.zig");
    _ = @import("output/print/proof.zig");
    _ = @import("output/print/sheet.zig");
    _ = @import("output/stack/stack.zig");
    _ = @import("output/stitch/dng.zig");
    _ = @import("output/stitch/stitch.zig");
    _ = @import("pipeline/analysis/color_scopes.zig");
    _ = @import("pipeline/analysis/exposed_frame.zig");
    _ = @import("pipeline/analysis/film_range.zig");
    _ = @import("pipeline/analysis/holder.zig");
    _ = @import("pipeline/analysis/scopes.zig");
    _ = @import("pipeline/color/color_tests.zig");
    _ = @import("pipeline/color/demoire.zig");
    _ = @import("pipeline/color/film.zig");
    _ = @import("pipeline/color/film_look/film_look.zig");
    _ = @import("pipeline/color/film_look/glow.zig");
    _ = @import("pipeline/color/film_look/grain.zig");
    _ = @import("pipeline/color/film_look/stocks.zig");
    _ = @import("pipeline/color/noise/calm.zig");
    _ = @import("pipeline/color/noise/denoiser.zig");
    _ = @import("pipeline/color/noise/noise.zig");
    _ = @import("pipeline/color/slices.zig");
    _ = @import("pipeline/detail/detail.zig");
    _ = @import("pipeline/masks/found.zig");
    _ = @import("pipeline/masks/hues.zig");
    _ = @import("pipeline/masks/masks.zig");
    _ = @import("pipeline/monochrome/fog.zig");
    _ = @import("pipeline/monochrome/mottle.zig");
    _ = @import("pipeline/monochrome/toning.zig");
    _ = @import("pipeline/repair/drying.zig");
    _ = @import("pipeline/repair/dust.zig");
    _ = @import("pipeline/repair/edge.zig");
    _ = @import("pipeline/repair/heal.zig");
    _ = @import("pipeline/repair/inpaint.zig");
    _ = @import("pipeline/repair/patch.zig");
    _ = @import("pipeline/repair/residue.zig");
    _ = @import("pipeline/repair/scratches.zig");
    _ = @import("pipeline/repair/spill.zig");
    _ = @import("pipeline/repair/stains.zig");
    _ = @import("pipeline/smart_looks/crowd.zig");
    _ = @import("pipeline/smart_looks/features.zig");
    _ = @import("pipeline/smart_looks/finder.zig");
    _ = @import("pipeline/smart_looks/looks.zig");
    _ = @import("pipeline/smart_looks/people.zig");
    _ = @import("pipeline/smart_looks/sky.zig");
    _ = @import("pipeline/stack/align.zig");
    _ = @import("pipeline/stack/fuse.zig");
    _ = @import("pipeline/stitch/blend.zig");
    _ = @import("pipeline/stitch/layout.zig");
    _ = @import("pipeline/stitch/match.zig");
    _ = @import("pipeline/stitch/seams.zig");
    _ = @import("pipeline/stitch/solve.zig");
    _ = @import("pipeline/stitch/turn.zig");
    _ = @import("pipeline/tone/curve.zig");
    _ = @import("pipeline/tone/hdr.zig");
    _ = @import("pipeline/tone/strip.zig");
    _ = @import("pipeline/tone/tone.zig");
    _ = @import("pipeline/tone/vignette.zig");
    _ = @import("platform/models.zig");
    _ = @import("platform/shaders.zig");
    _ = @import("resources/camera_profile/camera.zig");
    _ = @import("resources/camera_profile/camera_profile.zig");
    _ = @import("resources/camera_profile/chart.zig");
    _ = @import("resources/camera_profile/cube.zig");
    _ = @import("resources/camera_profile/dcp.zig");
    _ = @import("resources/camera_profile/hasselblad.zig");
    _ = @import("resources/camera_profile/leaf.zig");
    _ = @import("resources/camera_profile/library.zig");
    _ = @import("resources/camera_profile/process.zig");
    _ = @import("resources/camera_profile/xmp.zig");
    _ = @import("resources/flat_field/flat.zig");
    _ = @import("resources/flat_field/gain_map.zig");
    _ = @import("resources/lens/bend.zig");
    _ = @import("resources/lens/correction.zig");
    _ = @import("resources/lens/lcp.zig");
    _ = @import("resources/lens/library.zig");
    _ = @import("resources/lens/original.zig");
    _ = @import("resources/catalog/capture_one.zig");
    _ = @import("resources/catalog/lightroom.zig");
    _ = @import("resources/catalog/moved.zig");
    _ = @import("resources/metadata/camera_names.zig");
    _ = @import("resources/metadata/metadata.zig");
    _ = @import("resources/metadata/recent.zig");
    _ = @import("resources/raw/finished.zig");
    _ = @import("resources/raw/inspect.zig");
    _ = @import("resources/raw/linear.zig");
    _ = @import("resources/raw/scanned.zig");
    _ = @import("resources/raw/together.zig");
    _ = @import("resources/sensor/lmmse.zig");
    _ = @import("resources/sensor/source.zig");
    _ = @import("ui/browser/browser.zig");
    _ = @import("ui/keys.zig");
    _ = @import("ui/panels.zig");
    _ = @import("ui/process_form.zig");
    _ = @import("ui/tips.zig");
    _ = @import("ui/ui.zig");
}
