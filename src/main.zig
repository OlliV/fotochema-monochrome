//! Entry point and the C callbacks the platform layer drives us with.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const settings = @import("settings.zig");
const camera_profile = @import("camera_profile.zig");
const models = @import("models.zig");
const paths = @import("paths.zig");
const preferences = @import("preferences.zig");
const color_panel = @import("color_panel.zig");
const exporter = @import("export/export.zig");
const by_name = @import("by_name.zig");
const headless = @import("mcp/headless.zig");
const relay = @import("mcp/relay.zig");
const Live = @import("mcp/live.zig").Live;

const shaders = @import("platform/shaders.zig").source;

var app: App = undefined;
/// Steps of a script are for the window on the other screen.
var script_second = false;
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
fn followColorPanel() void {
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
    app.existingChosen(std.enums.fromInt(@import("export/naming.zig").Existing, existing), all);
}
export fn fc_app_export_token(i: usize, name: *[*:0]const u8, what: *[*:0]const u8) bool {
    const tokens = @import("export/naming.zig").tokens;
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
export fn fc_app_preferences_changed() void {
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

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1 and std.mem.eql(u8, args[1], "--mcp")) return relay.run(init.gpa, init.io);
    app = .init(init.gpa, init.io);
    app.begin();
    defer app.deinit();
    var model_folder: [4096]u8 = @splat(0);
    c.fc_support_folder("Models", &model_folder, model_folder.len);
    models.setFolder(init.io, std.mem.sliceTo(&model_folder, 0));
    if (args.len > 2 and std.mem.eql(u8, args[1], "--script")) return script(init.io, args[2..]);
    if (args.len > 1 and std.mem.eql(u8, args[1], "--mcp-headless")) {
        if (!c.fc_headless_init(shaders)) return error.NoGpu;
        return headless.serve(&app, init.io, args[2..]);
    }
    c.fc_keep_settings();
    var layout: [256]u8 = @splat(0);
    c.fc_get_setting("panels", &layout, layout.len);
    app.panels = .parse(std.mem.sliceTo(&layout, 0));
    var copy: [1024]u8 = @splat(0);
    c.fc_get_setting("copy", &copy, copy.len);
    app.copy_parts = settings.parse(std.mem.sliceTo(&copy, 0), settings.usual);
    app.loadRecent();
    live = .init(&app, init.io);
    waits = false;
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
    camera_profile.setFolder(app.gpa, init.io, std.mem.sliceTo(&processes, 0));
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
    if (camera_profile.library()) |l| l.preload();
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

/// Drives the real interface without a window, for automated checks:
///   --script open:a.3fr click:100,200 drag:100,200,150,200 key:c shot:out.png
fn script(io: std.Io, steps: []const [:0]const u8) !void {
    if (!c.fc_headless_init(shaders)) return error.NoGpu;
    app.ui.record = .{ .arena = .init(app.gpa) };
    var size = usual_size;
    for (steps) |s| try step(io, &size, s);
}

/// Of the window that isn't there: its width, height and pixels per point.
pub const usual_size: [3]f32 = .{ 1440, 900, 2 };

/// Whether a step waits for what it started. Not in a window, which has to go on.
var waits = true;

fn wait(io: std.Io) !bool {
    if (!waits) return false;
    try io.sleep(.fromMilliseconds(5), .awake);
    app.poll();
    return true;
}

/// Wait for background work, for no longer than `most` milliseconds. Returns
/// whether all of it is done.
pub fn settle(io: std.Io, size: *const [3]f32, most: ?usize) !bool {
    var quiet: usize = 0;
    var left = most orelse std.math.maxInt(usize);
    while (quiet < 2) {
        _ = c.fc_headless_render(null, size[0], size[1], 1);
        quiet = if (app.isBusy()) 0 else quiet + 1;
        if (left < 5) return false;
        left -= 5;
        try io.sleep(.fromMilliseconds(5), .awake);
        app.poll();
    }
    return true;
}

/// Open the window with what is written in the RAW, and wait until it is read.
fn inspect(io: std.Io) !void {
    app.command(c.FC_CMD_INSPECT);
    while (app.reading != null) if (!try wait(io)) return;
}

/// One step of a script, as in docs/development.md. What it says goes to stderr.
/// `step_text` has to stay for as long as the app runs, which keeps parts of it.
pub fn step(io: std.Io, size: *[3]f32, step_text: [:0]const u8) !void {
    const colon = std.mem.findScalar(u8, step_text, ':') orelse return error.BadStep;
    const verb = step_text[0..colon];
    const arg = step_text[colon + 1 ..];
    var n: [7]f32 = @splat(0);
    if (!std.mem.startsWith(u8, verb, "open") and !std.mem.eql(u8, verb, "panel") and !std.mem.eql(u8, verb, "window") and !std.mem.eql(u8, verb, "shot") and !std.mem.eql(u8, verb, "video") and !std.mem.eql(u8, verb, "clip") and !std.mem.eql(u8, verb, "key") and !std.mem.eql(u8, verb, "text") and !std.mem.eql(u8, verb, "save") and !std.mem.startsWith(u8, verb, "lens") and !std.mem.eql(u8, verb, "panels") and !std.mem.eql(u8, verb, "browse") and !std.mem.eql(u8, verb, "library") and !std.mem.eql(u8, verb, "search") and !std.mem.eql(u8, verb, "cache") and !std.mem.eql(u8, verb, "presets") and !std.mem.startsWith(u8, verb, "model") and !std.mem.startsWith(u8, verb, "process") and !std.mem.eql(u8, verb, "menu") and !std.mem.eql(u8, verb, "trash") and !std.mem.startsWith(u8, verb, "export") and !std.mem.startsWith(u8, verb, "info") and !std.mem.startsWith(u8, verb, "inspect") and !std.mem.eql(u8, verb, "settingsshot") and !std.mem.eql(u8, verb, "setting") and !std.mem.startsWith(u8, verb, "sheet") and !std.mem.eql(u8, verb, "cmd") and !std.mem.eql(u8, verb, "controls") and !std.mem.eql(u8, verb, "press") and !std.mem.eql(u8, verb, "slide")) {
        var it = std.mem.splitScalar(u8, arg, ',');
        for (&n) |*v| v.* = try std.fmt.parseFloat(f32, it.next() orelse break);
    }
    if (std.mem.eql(u8, verb, "open")) {
        app.open(arg);
        while (app.loader != null) {
            try io.sleep(.fromMilliseconds(5), .awake);
            app.poll();
        }
        if (app.message[0] != 0) std.debug.print("{s}\n", .{std.mem.sliceTo(&app.message, 0)});
    } else if (std.mem.eql(u8, verb, "lenses")) { // lenses:[extra folder]
        app.setLensFolders(arg);
        while (app.scanner != null) {
            try io.sleep(.fromMilliseconds(5), .awake);
            app.poll();
        }
        std.debug.print("{d} lens profiles, match: {s}\n", .{ app.library.?.items.len, if (app.lens_match) |m| m.title() else "none" });
    } else if (std.mem.eql(u8, verb, "lens")) { // lens:profile.lcp, or lens:auto
        if (std.mem.eql(u8, arg, "auto")) app.menu(c.FC_CMD_LENS_AUTO, "") else app.menu(c.FC_CMD_LENS_PROFILE, arg);
    } else if (std.mem.eql(u8, verb, "cache")) { // cache:folder for thumbnails
        app.browser.cache = arg;
        app.browser.library.keepIn(arg);
    } else if (std.mem.eql(u8, verb, "library")) { // library:/folder to search in, for this run
        if (!app.browser.library.addRoot(arg)) return error.BadStep;
    } else if (std.mem.eql(u8, verb, "search")) { // search:words in the library, or nothing for the folder again
        app.setPage(.grid);
        app.browser.search(arg);
        while (app.browser.busy()) if (!try wait(io)) break;
    } else if (std.mem.eql(u8, verb, "presets")) { // presets:folder to keep presets in
        app.setPresetFolder(arg);
    } else if (std.mem.eql(u8, verb, "processes")) { // processes:folder to keep imported processes in; before opening anything
        camera_profile.setFolder(app.gpa, io, arg);
    } else if (std.mem.eql(u8, verb, "models")) { // models:folder with the models for AI, or to download them to
        models.setFolder(io, arg);
        app.modelChanged();
    } else if (std.mem.eql(u8, verb, "model")) { // model:download, model:remove or model: for how the newest for noise is; model:lama-big,download for another
        const comma = std.mem.findScalar(u8, arg, ',');
        const what = if (comma) |i| arg[i + 1 ..] else arg;
        const model: c_int = @intCast(if (comma) |i| models.named(arg[0..i]) orelse return error.NoSuchModel else models.newest(.noise));
        if (std.mem.eql(u8, what, "download")) c.fc_model_download(model) else if (std.mem.eql(u8, what, "remove")) c.fc_model_remove(model);
        while (c.fc_model_state(model).loading) try io.sleep(.fromMilliseconds(50), .awake);
        app.modelChanged();
        const state = c.fc_model_state(model);
        std.debug.print("model {s} {s}\n", .{ if (state.there) "there" else "missing", std.mem.sliceTo(&state.problem, 0) });
    } else if (std.mem.eql(u8, verb, "process")) { // process:look.cube imports a process and uses it
        app.menu(c.FC_CMD_PROCESS_FILE, arg);
    } else if (std.mem.eql(u8, verb, "menu")) { // menu:command,value as if chosen from a popup menu
        const comma = std.mem.findScalar(u8, arg, ',') orelse arg.len;
        app.menu(by_name.command(arg[0..comma]) orelse return error.NoSuchCommand, arg[@min(comma + 1, arg.len)..]);
    } else if (std.mem.eql(u8, verb, "openstart")) { // openstart:scan.3FR goes on while it is being opened; settle:0 waits for it
        app.open(arg);
    } else if (std.mem.eql(u8, verb, "openflat")) { // openflat:light.3fr evens out the light by that
        app.menu(c.FC_CMD_FLAT_FILE, arg);
        while (app.measuring != null) {
            try io.sleep(.fromMilliseconds(5), .awake);
            app.poll();
        }
        if (app.notice[0] != 0) std.debug.print("{s}\n", .{std.mem.sliceTo(&app.notice, 0)});
    } else if (std.mem.eql(u8, verb, "trash")) { // trash:folder to move deleted files to
        app.trash_folder = arg;
    } else if (std.mem.eql(u8, verb, "exportall")) { // exportall:folder[,preset name], as JPEG without one
        const comma = std.mem.findScalar(u8, arg, ',') orelse arg.len;
        app.exportAll(arg[0..comma], app.export_presets.get(arg[@min(comma + 1, arg.len)..]) orelse .{ .format = .jpeg });
        while (app.batch != null) if (!try wait(io)) return;
        std.debug.print("{s}\n", .{std.mem.sliceTo(&app.notice, 0)});
    } else if (std.mem.eql(u8, verb, "exportto")) { // exportto:folder[,preset name] the open picture, named as the preset says
        const comma = std.mem.findScalar(u8, arg, ',') orelse arg.len;
        app.exportOpen(arg[0..comma], app.export_presets.get(arg[@min(comma + 1, arg.len)..]) orelse .{ .format = .jpeg });
        while (app.exporting != null or app.asked != null) if (!try wait(io)) return;
        if (app.notice[0] != 0) std.debug.print("{s}\n", .{std.mem.sliceTo(&app.notice, 0)});
    } else if (std.mem.eql(u8, verb, "exportexample")) { // exportexample:preset name prints where it would go
        var out: [512]u8 = undefined;
        const ok = app.exportExample(app.export_presets.get(arg) orelse .{ .format = .jpeg }, &out);
        std.debug.print("{s}{s}\n", .{ if (ok) "" else "Not usable: ", std.mem.sliceTo(&out, 0) });
    } else if (std.mem.eql(u8, verb, "exportsave")) { // exportsave:format,resize,size,name saves a preset
        var it = std.mem.splitScalar(u8, arg, ',');
        var o: c.FcExportOptions = (exporter.Options{ .format = .tiff }).toC();
        o.format = try std.fmt.parseInt(c_int, it.first(), 10);
        o.resize = try std.fmt.parseInt(c_int, it.next() orelse return error.BadStep, 10);
        o.size = try std.fmt.parseFloat(f32, it.next() orelse return error.BadStep);
        if (app.changeExportPreset(it.rest(), .fromC(o), false)) |why| std.debug.print("{s}\n", .{why});
    } else if (std.mem.eql(u8, verb, "exportshot")) { // exportshot:out.png[,preset name] of the options
        const comma = std.mem.findScalar(u8, arg, ',') orelse arg.len;
        var path: [1024]u8 = undefined;
        const out = try std.fmt.bufPrintSentinel(&path, "{s}", .{arg[0..comma]}, 0);
        if (!c.fc_headless_export(out.ptr, arg[@min(comma + 1, arg.len)..].ptr)) return error.RenderFailed;
    } else if (std.mem.eql(u8, verb, "exportanswer")) { // exportanswer:number|replace|skip|stop[,all] when a file is there and the preset says to ask
        var it = std.mem.splitScalar(u8, arg, ',');
        const word = it.first();
        const existing = std.meta.stringToEnum(@import("export/naming.zig").Existing, word);
        if (existing == .ask or existing == null and !std.mem.eql(u8, word, "stop")) return error.BadStep;
        app.scripted_answer = .{ .existing = existing, .all = it.next() != null };
    } else if (std.mem.eql(u8, verb, "exportaskshot")) { // exportaskshot:out.png[,batch] of that question
        const comma = std.mem.findScalar(u8, arg, ',') orelse arg.len;
        var path: [1024]u8 = undefined;
        const out = try std.fmt.bufPrintSentinel(&path, "{s}", .{arg[0..comma]}, 0);
        if (!c.fc_headless_ask_existing(out.ptr, comma < arg.len)) return error.RenderFailed;
    } else if (std.mem.eql(u8, verb, "sheetpdf")) { // sheetpdf:out.pdf saves the pages of the Print page
        var path: [1024]u8 = undefined;
        app.menu(c.FC_CMD_SAVE_PDF, try std.fmt.bufPrint(&path, "{s}", .{arg}));
        while (app.print.waiting != null) {
            _ = c.fc_headless_render(null, size[0], size[1], 1);
            try io.sleep(.fromMilliseconds(5), .awake);
            app.poll();
        }
        if (app.notice[0] != 0) std.debug.print("{s}\n", .{std.mem.sliceTo(&app.notice, 0)});
    } else if (std.mem.eql(u8, verb, "sheet")) { // sheet:columns=4 kind=single … sets the layout of the Print page
        var l = app.print.layout;
        var buf: [256]u8 = undefined;
        const now = l.encode(&buf);
        var joined: [512]u8 = undefined;
        l = .decode(try std.fmt.bufPrint(&joined, "{s} {s}", .{ now, arg }));
        app.print.setLayout(l);
    } else if (std.mem.eql(u8, verb, "browse")) { // browse:/folder
        app.browser.shown = true;
        app.browser.go(arg, "");
    } else if (std.mem.eql(u8, verb, "settle")) { // settle:0 waits for all background work
        _ = try settle(io, size, null);
    } else if (std.mem.eql(u8, verb, "panels")) { // panels:source,-film,… or nothing to print it
        var buf: [256]u8 = undefined;
        if (arg.len > 0) app.panels = .parse(arg) else std.debug.print("{s}\n", .{app.panels.format(&buf)});
    } else if (std.mem.eql(u8, verb, "wait")) { // wait:milliseconds, such as for a tooltip
        try io.sleep(.fromMilliseconds(@intFromFloat(n[0])), .awake);
    } else if (std.mem.eql(u8, verb, "gradual")) { // gradual:1 makes long repairs between redraws, as in a window
        app.gradual = n[0] != 0;
    } else if (std.mem.eql(u8, verb, "tips")) { // tips:1 prints controls in the side panel without a tooltip
        app.ui.check_tips = n[0] != 0;
    } else if (std.mem.eql(u8, verb, "save")) {
        app.save();
    } else if (std.mem.eql(u8, verb, "info")) { // info:lens=Planar as if typed into the metadata window
        const is = std.mem.findScalar(u8, arg, '=') orelse return error.BadStep;
        const field = std.meta.stringToEnum(@import("metadata.zig").Field, arg[0..is]) orelse return error.BadStep;
        if (!app.fillIn(field, arg[is + 1 ..])) std.debug.print("{s}\n", .{std.mem.sliceTo(&app.notice, 0)});
    } else if (std.mem.eql(u8, verb, "frame")) { // frame:0 prints where the exposed frame is, as parts of the scan
        const d = app.doc orelse return error.BadStep;
        d.edit.original.enabled = true;
        d.settleOriginal(io, &d.edit, true);
        const film = d.edit.original.film;
        const gw = d.edit.geometry.src_w;
        const gh = d.edit.geometry.src_h;
        std.debug.print("{s} {s}: {s}, centre {d:.4} {d:.4}, size {d:.4} {d:.4}, ratio {d:.3}\n", .{ std.fs.path.basename(d.path), @tagName(film.found), @tagName(d.edit.original.actualFormat()), film.center[0] / gw, film.center[1] / gh, film.size[0] / gw, film.size[1] / gh, @max(film.size[0], film.size[1]) / @min(film.size[0], film.size[1]) });
    } else if (std.mem.eql(u8, verb, "bend")) { // bend:0 prints the distortion of the taking lens found from the picture, on top of its profile; bend:1 without the profile
        const d = app.doc orelse return error.BadStep;
        d.edit.original.enabled = true;
        d.settleOriginal(io, &d.edit, false);
        if (n[0] != 0) d.edit.original.distortion = 0;
        if (try d.findBend()) |f| {
            std.debug.print("{s} bend {d:.4}, give or take {d:.4}, by {d} contours, {s}\n", .{ std.fs.path.basename(d.path), f.bend, f.spread, f.count, if (f.isClear()) "clear" else "unclear" });
        } else std.debug.print("{s} bend: nothing to go by\n", .{std.fs.path.basename(d.path)});
    } else if (std.mem.eql(u8, verb, "axis")) { // axis:1 keeps the frame and the centre of its lens in sight
        app.keep_axis = n[0] != 0;
    } else if (std.mem.eql(u8, verb, "infodone")) { // infodone:ok or infodone:cancel after cmd opened the window
        c.fc_close_fields();
        app.finishInfo(std.mem.eql(u8, arg, "ok"));
    } else if (std.mem.eql(u8, verb, "infoback")) { // infoback:film as if its dot was clicked
        app.takeBack(std.meta.stringToEnum(@import("metadata.zig").Field, arg) orelse return error.BadStep);
    } else if (std.mem.eql(u8, verb, "infomenu")) { // infomenu:creator prints what the window suggests for a field
        const field = std.meta.stringToEnum(@import("metadata.zig").Field, arg) orelse return error.BadStep;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        for (try app.suggestions(arena.allocator(), field)) |text| std.debug.print("{s}\n", .{text});
    } else if (std.mem.eql(u8, verb, "infoshot")) { // infoshot:out.png of the metadata window
        if (app.info == null) app.command(c.FC_CMD_INFO);
        if (!c.fc_headless_fields(arg.ptr)) return error.RenderFailed;
    } else if (std.mem.eql(u8, verb, "inspect")) { // inspect:words prints what is written in the RAW, but for tags without them
        try inspect(io);
        for (app.inspectorRows()) |r| {
            if (arg.len == 0 or std.ascii.findIgnoreCase(r.name, arg) != null or std.ascii.findIgnoreCase(r.value, arg) != null or std.ascii.findIgnoreCase(r.group, arg) != null) std.debug.print("{s} · {s}: {s}\n", .{ r.group, r.name, r.value });
        }
    } else if (std.mem.eql(u8, verb, "inspectshot")) { // inspectshot:out.png of the window for it
        if (!c.fc_inspector_open()) try inspect(io);
        if (!c.fc_headless_inspector(arg.ptr)) return error.RenderFailed;
    } else if (std.mem.eql(u8, verb, "setting")) { // setting:film=long for this run only, as if chosen in the Settings window
        const eq = std.mem.findScalar(u8, arg, '=') orelse return error.BadStep;
        var key: [64]u8 = undefined;
        var value: [4096]u8 = undefined;
        c.fc_set_setting_for_run((try std.fmt.bufPrintSentinel(&key, "{s}", .{arg[0..eq]}, 0)).ptr, (try std.fmt.bufPrintSentinel(&value, "{s}", .{arg[eq + 1 ..]}, 0)).ptr);
        fc_app_preferences_changed();
        for (std.enums.values(paths.Kind)) |kind| if (std.mem.eql(u8, arg[0..eq], kind.setting())) paths.load(&app, kind);
        while (app.scanner != null) if (!try wait(io)) break;
    } else if (std.mem.eql(u8, verb, "settingsshot")) { // settingsshot:out.png[,tab] of the Settings window
        const comma = std.mem.findScalar(u8, arg, ',') orelse arg.len;
        var path: [1024]u8 = undefined;
        const out = try std.fmt.bufPrintSentinel(&path, "{s}", .{arg[0..comma]}, 0);
        if (!c.fc_headless_settings(out.ptr, arg[@min(comma + 1, arg.len)..].ptr)) return error.RenderFailed;
    } else if (std.mem.eql(u8, verb, "export")) { // export:out.jxl[,quality|,lossless[,metadata bits[,resize,size[,medium,strength[,color[,hdr[,color space]]]]]]] or export:out.jpg,preset name
        var it = std.mem.splitScalar(u8, arg, ',');
        const path = it.first();
        const format = exporter.Format.fromPath(path) orelse return error.BadStep;
        if (app.export_presets.get(it.rest())) |preset| {
            app.exportTo(path, preset);
        } else {
            const q = it.next() orelse "90";
            const lossless = std.mem.eql(u8, q, "lossless");
            var o: c.FcExportOptions = (exporter.Options{ .format = format, .lossless = lossless }).toC();
            if (!lossless) o.quality = try std.fmt.parseFloat(f32, q);
            if (it.next()) |v| o.include = try std.fmt.parseInt(c_int, v, 10);
            if (it.next()) |v| o.resize = try std.fmt.parseInt(c_int, v, 10);
            if (it.next()) |v| o.size = try std.fmt.parseFloat(f32, v);
            if (it.next()) |v| o.sharpen = try std.fmt.parseInt(c_int, v, 10);
            if (it.next()) |v| o.strength = try std.fmt.parseInt(c_int, v, 10);
            if (it.next()) |v| o.color = try std.fmt.parseInt(c_int, v, 10);
            if (it.next()) |v| {
                o.hdr = !std.mem.eql(u8, v, "0");
                o.jxl_hdr = try std.fmt.parseInt(c_int, v, 10); // 1 with a gain map, 2 in HDR only
            }
            if (it.next()) |v| o.gamut = try std.fmt.parseInt(c_int, v, 10); // 1 is Display P3
            app.exportTo(path, .fromC(o));
        }
        while (app.exporting != null) {
            try io.sleep(.fromMilliseconds(5), .awake);
            app.poll();
        }
        std.debug.print("{s}\n", .{std.mem.sliceTo(&app.notice, 0)});
    } else if (std.mem.eql(u8, verb, "window")) { // window:second sends the mouse and keys to the window on the other screen from here on, and takes shots of it; window:main goes back. setting:pictureScreen=any and cmd:fullscreen open it
        script_second = std.mem.eql(u8, arg, "second");
        app.keys_bare = script_second and app.second;
    } else if (std.mem.eql(u8, verb, "size")) {
        size.* = n[0..3].*;
    } else if (std.mem.eql(u8, verb, "shot")) {
        if (!c.fc_headless_render(arg.ptr, size[0], size[1], size[2])) return error.RenderFailed;
    } else if (std.mem.eql(u8, verb, "video")) { // video:out.v210,1920,1080[,gamma 0 2.2 or 2.4[,nits for HDR]] or out.r210: a frame as a video monitor gets it
        var it = std.mem.splitScalar(u8, arg, ',');
        const file = it.first();
        var v = std.mem.zeroes(c.FcVideo);
        v.width = try std.fmt.parseInt(u32, it.next() orelse return error.BadStep, 10);
        v.height = try std.fmt.parseInt(u32, it.next() orelse return error.BadStep, 10);
        v.gamma = try std.fmt.parseFloat(f32, it.next() orelse "2.4");
        v.peak = try std.fmt.parseFloat(f32, it.next() orelse "0");
        v.rgb = @intFromBool(std.mem.endsWith(u8, file, ".r210"));
        var path: [1024]u8 = undefined;
        if (!c.fc_headless_render(null, size[0], size[1], size[2])) return error.RenderFailed;
        if (!c.fc_headless_video((try std.fmt.bufPrintSentinel(&path, "{s}", .{file}, 0)).ptr, v)) return error.RenderFailed;
    } else if (std.mem.eql(u8, verb, "dim")) { // dim:2 makes screenshots that many stops darker, with room for HDR
        c.fc_headless_dim(n[0]);
    } else if (std.mem.eql(u8, verb, "clip")) { // clip:out.png saves the picture that was copied
        if (!c.fc_headless_clip(arg.ptr)) return error.NothingCopied;
    } else if (std.mem.eql(u8, verb, "cmd")) {
        app.command(by_name.command(arg) orelse return error.NoSuchCommand);
    } else if (std.mem.eql(u8, verb, "controls")) { // controls:[section] prints the names of what can be pressed or slid
        by_name.list(&app, size.*, arg);
    } else if (std.mem.eql(u8, verb, "press")) { // press:Crop or press:Grade/Reset clicks what has that name
        try by_name.press(&app, size.*, arg);
    } else if (std.mem.eql(u8, verb, "slide")) { // slide:Grade/Contrast=20 drags a slider to where it shows that
        const eq = std.mem.findScalarLast(u8, arg, '=') orelse return error.BadStep;
        try by_name.slide(&app, size.*, arg[0..eq], try std.fmt.parseFloat(f32, arg[eq + 1 ..]));
    } else if (std.mem.eql(u8, verb, "panel")) { // panel:contrast=36000,10 turns a knob or ring by that much in each of 10 reports, and panel:right_ball=36000,-36000,10 rolls a ball; panel:undo presses, panel:+shift_up holds and panel:-shift_up lets go; panel:lights prints the colored ones that are lit
        try panelStep(io, size.*, arg);
    } else if (std.mem.eql(u8, verb, "text")) { // text:what was typed into the open text field
        c.fc_type_text(arg.ptr);
    } else if (std.mem.eql(u8, verb, "key")) {
        const k: u32 = if (std.mem.eql(u8, arg, "up")) c.FC_KEY_UP else if (std.mem.eql(u8, arg, "down")) c.FC_KEY_DOWN else if (std.mem.eql(u8, arg, "left")) c.FC_KEY_LEFT else if (std.mem.eql(u8, arg, "right")) c.FC_KEY_RIGHT else if (std.mem.eql(u8, arg, "enter")) c.FC_KEY_ENTER else if (std.mem.eql(u8, arg, "escape")) c.FC_KEY_ESCAPE else arg[0];
        // A capital letter is that key with Shift, as the window sends it.
        const shifted = arg.len == 1 and std.ascii.isUpper(arg[0]);
        send(.{ .type = c.FC_EVENT_KEY, .key = if (shifted) std.ascii.toLower(arg[0]) else k, .mods = if (shifted) c.FC_MOD_SHIFT else 0, .x = app.ui.mouse.x, .y = app.ui.mouse.y });
    } else if (std.mem.eql(u8, verb, "move")) {
        send(.{ .type = c.FC_EVENT_MOVE, .x = n[0], .y = n[1] });
    } else if (std.mem.eql(u8, verb, "scroll")) {
        send(.{ .type = c.FC_EVENT_SCROLL, .x = n[0], .y = n[1], .dx = n[2], .dy = n[3] });
    } else if (std.mem.eql(u8, verb, "click") or std.mem.eql(u8, verb, "double")) { // click:x,y[,modifiers]
        const clicks: c_int = if (verb[0] == 'd') 2 else 1;
        const mods: u32 = @intFromFloat(n[2]);
        send(.{ .type = c.FC_EVENT_DOWN, .x = n[0], .y = n[1], .clicks = clicks, .mods = mods });
        send(.{ .type = c.FC_EVENT_UP, .x = n[0], .y = n[1], .mods = mods });
    } else if (std.mem.eql(u8, verb, "context")) { // context:x,y clicks with the right button and prints the menu
        send(.{ .type = c.FC_EVENT_MENU, .x = n[0], .y = n[1] });
    } else if (std.mem.eql(u8, verb, "drag") or std.mem.eql(u8, verb, "hold")) { // drag:x0,y0,x1,y1[,modifiers]; hold keeps the button down
        const mods: u32 = @intFromFloat(n[4]);
        send(.{ .type = c.FC_EVENT_DOWN, .x = n[0], .y = n[1], .clicks = 1, .mods = mods });
        for (1..9) |i| {
            const t = @as(f32, @floatFromInt(i)) / 8;
            send(.{ .type = c.FC_EVENT_MOVE, .x = std.math.lerp(n[0], n[2], t), .y = std.math.lerp(n[1], n[3], t), .mods = mods });
        }
        if (verb[0] == 'd') send(.{ .type = c.FC_EVENT_UP, .x = n[2], .y = n[3], .mods = mods });
    } else if (std.mem.eql(u8, verb, "pen")) { // pen:x0,y0,x1,y1,from,to[,1] draws with a pen, pressed from 0 to 1, or with its eraser
        for (0..17) |i| {
            const t = @as(f32, @floatFromInt(i)) / 16;
            send(.{ .type = if (i == 0) c.FC_EVENT_DOWN else c.FC_EVENT_MOVE, .clicks = 1, .x = std.math.lerp(n[0], n[2], t), .y = std.math.lerp(n[1], n[3], t), .pen = true, .eraser = n[6] != 0, .pressure = std.math.lerp(n[4], n[5], t) });
        }
        send(.{ .type = c.FC_EVENT_UP, .x = n[2], .y = n[3], .pen = true, .eraser = n[6] != 0 });
    } else if (std.mem.eql(u8, verb, "release")) { // release:ms[,late] lets go of a held button after that long, which the app only gets to know `late` ms after that, as if it was busy
        try io.sleep(.fromMilliseconds(@intFromFloat(n[0] + n[1])), .awake);
        const now: f64 = @floatFromInt(std.Io.Timestamp.now(io, .awake).toMilliseconds());
        send(.{ .type = c.FC_EVENT_UP, .x = app.ui.mouse.x, .y = app.ui.mouse.y, .at = (now - n[1]) / 1000 });
    } else return error.BadStep;
}

/// Goes the way of a real panel from its reports on. For script runs, which have
/// the window in front, as it were.
fn panelStep(io: std.Io, size: [3]f32, arg: []const u8) !void {
    var buf: [65]u8 = undefined;
    if (std.mem.findScalar(u8, arg, '=')) |eq| {
        const dial = std.meta.stringToEnum(color_panel.Dial, arg[0..eq]) orelse return error.NoSuchControl;
        var it = std.mem.splitScalar(u8, arg[eq + 1 ..], ',');
        const by = try std.fmt.parseInt(i32, it.first(), 10);
        const what: color_panel.Event.What = if (dial.isBall())
            .{ .roll = .{ .dial = dial, .x = by, .y = try std.fmt.parseInt(i32, it.next() orelse return error.BadStep, 10) } }
        else
            .{ .turn = .{ .dial = dial, .by = by } };
        const reports = try std.fmt.parseInt(usize, it.next() orelse "1", 10);
        for (0..reports) |i| {
            if (i > 0 and waits) try io.sleep(.fromMilliseconds(20), .awake);
            color_panel.receive(color_panel.encode(what, &buf));
            followColorPanel();
            if (waits) _ = c.fc_headless_render(null, size[0], size[1], 1);
        }
        return;
    }
    if (std.mem.eql(u8, arg, "lights")) {
        const on = app.panelLights();
        inline for (@typeInfo(color_panel.Lights).@"struct".field_names) |f| if (f[0] != '_' and @field(on, f)) std.debug.print("{s} ", .{f});
        return std.debug.print("lit\n", .{});
    }
    const held = app.panel_held;
    const name = std.mem.trimStart(u8, arg, "+-");
    const bit = (std.meta.stringToEnum(color_panel.Button, name) orelse return error.NoSuchControl).bit();
    if (arg[0] != '-') color_panel.receive(color_panel.encode(.{ .buttons = held | bit }, &buf));
    if (arg[0] != '+') color_panel.receive(color_panel.encode(.{ .buttons = held & ~bit }, &buf));
    followColorPanel();
}

fn send(e: c.FcEvent) void {
    var to = e;
    to.second = script_second;
    app.event(to);
}

test {
    _ = @import("mono.zig");
    _ = @import("demosaic.zig");
    _ = @import("tools/flat/flat.zig");
    _ = @import("tools/masks/fog.zig");
    _ = @import("tools/masks/found.zig");
    _ = @import("document.zig");
    _ = @import("tone.zig");
    _ = @import("tools/masks/hues.zig");
    _ = @import("tools/masks/masks.zig");
    _ = @import("tools/heal/heal.zig");
    _ = @import("tools/heal/drying.zig");
    _ = @import("tools/heal/patch.zig");
    _ = @import("tools/heal/edge.zig");
    _ = @import("tools/heal/spill.zig");
    _ = @import("tools/heal/stains.zig");
    _ = @import("modes.zig");
    _ = @import("color.zig");
    _ = @import("color_scopes.zig");
    _ = @import("white.zig");
    _ = @import("camera_profile.zig");
    _ = @import("paths.zig");
    _ = @import("dcp.zig");
    _ = @import("tools/chart.zig");
    _ = @import("tools/mottle.zig");
    _ = @import("tools/denoiser.zig");
    _ = @import("models.zig");
    _ = @import("tools/heal/inpaint.zig");
    _ = @import("tools/smart_looks/sky.zig");
    _ = @import("tools/smart_looks/people.zig");
    _ = @import("tools/smart_looks/crowd.zig");
    _ = @import("tools/smart_looks/finder.zig");
    _ = @import("tools/smart_looks/looks.zig");
    _ = @import("tools/noise.zig");
    _ = @import("tools/heal/dust.zig");
    _ = @import("tools/heal/residue.zig");
    _ = @import("tools/frame/geometry.zig");
    _ = @import("analysis.zig");
    _ = @import("roll/roll.zig");
    _ = @import("roll/colors.zig");
    _ = @import("roll/development.zig");
    _ = @import("tools/frame/perspective.zig");
    _ = @import("tools/calm.zig");
    _ = @import("tools/detail.zig");
    _ = @import("tools/curve.zig");
    _ = @import("tools/slices.zig");
    _ = @import("tools/toning.zig");
    _ = @import("srgb.zig");
    _ = @import("fwg.zig");
    _ = @import("color_film.zig");
    _ = @import("proof.zig");
    _ = @import("hdr.zig");
    _ = @import("export/icc.zig");
    _ = @import("export/gain.zig");
    _ = @import("ui.zig");
    _ = @import("by_name.zig");
    _ = @import("mcp/tools.zig");
    _ = @import("mcp/protocol.zig");
    _ = @import("mcp/live.zig");
    _ = @import("tips.zig");
    _ = @import("tools/vignette.zig");
    _ = @import("strip.zig");
    _ = @import("keys.zig");
    _ = @import("sidecar.zig");
    _ = @import("panels.zig");
    _ = @import("bypass.zig");
    _ = @import("settings.zig");
    _ = @import("print/sheet.zig");
    _ = @import("print/print.zig");
    _ = @import("preferences.zig");
    _ = @import("color_panel.zig");
    _ = @import("dials.zig");
    _ = @import("edits/presets.zig");
    _ = @import("edits/paste.zig");
    _ = @import("metadata.zig");
    _ = @import("cameras.zig");
    _ = @import("tools/lens/original.zig");
    _ = @import("tools/lens/bend.zig");
    _ = @import("recent.zig");
    _ = @import("export/tags.zig");
    _ = @import("export/finish.zig");
    _ = @import("export/presets.zig");
    _ = @import("natural.zig");
    _ = @import("files.zig");
    _ = @import("browser/thumbnail.zig");
    _ = @import("browser/listing.zig");
    _ = @import("browser/library.zig");
    _ = @import("browser/browser.zig");
    _ = @import("export/batch.zig");
    _ = @import("export/naming.zig");
    _ = @import("tools/lens/lcp.zig");
    _ = @import("tools/lens/library.zig");
    _ = @import("tools/lens/default.zig");
    _ = @import("tools/lens/correction.zig");
    _ = @import("export/export.zig");
    _ = @import("platform/shaders.zig");
    _ = @import("simd.zig");
    _ = @import("parallel.zig");
    _ = @import("raw/together.zig");
    _ = @import("raw/scanned.zig");
    _ = @import("raw/linear.zig");
    _ = @import("raw/finished.zig");
    _ = @import("raw/inspect.zig");
}
