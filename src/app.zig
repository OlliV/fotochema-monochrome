//! The editor: window layout, tools and keyboard commands.
const std = @import("std");
const c = @import("c");
const mono = @import("mono.zig");
const tone = @import("tone.zig");
const geo = @import("geometry.zig");
const analysis = @import("analysis.zig");
const ui_mod = @import("ui.zig");
const Document = @import("document.zig").Document;
const Edit = @import("document.zig").Edit;
const Rendered = @import("document.zig").Rendered;
const exporter = @import("export/export.zig");
const lcp = @import("lens/lcp.zig");
const correction = @import("lens/correction.zig");
const library = @import("lens/library.zig");
const panels = @import("panels.zig");
const Section = panels.Section;
const browser = @import("browser/browser.zig");
const thumbnail = @import("browser/thumbnail.zig");

const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const inset = ui_mod.inset;
const grey = ui_mod.grey;
const alpha = ui_mod.alpha;
const Rect = geo.Rect;
const Vec = geo.Vec;

const toolbar_h = 40;
const status_h = 26;
const inspector_w = 312;

const Tool = enum { view, crop, pick_base, pick_white, pick_wb };

const Handle = packed struct(u4) { left: bool = false, right: bool = false, top: bool = false, bottom: bool = false };

const Aspect = struct { name: []const u8, ratio: ?f32 };
/// Ratios are long side / short side; the crop's own orientation decides which
/// way round they go.
const aspects = [_]Aspect{
    .{ .name = "Free", .ratio = null },
    .{ .name = "1:1", .ratio = 1.0 },
    .{ .name = "4:5", .ratio = 5.0 / 4.0 },
    .{ .name = "6:7", .ratio = 7.0 / 6.0 },
    .{ .name = "3:4", .ratio = 4.0 / 3.0 },
    .{ .name = "5:7", .ratio = 7.0 / 5.0 },
    .{ .name = "2:3", .ratio = 3.0 / 2.0 },
};

/// The last profile read in full, or the fact that it could not be.
const OpenProfile = struct { path: correction.Text(1024), profile: ?lcp.Profile };

/// One export in flight. Holds its own copy of the edit.
const Export = struct {
    thread: std.Thread,
    path: []u8,
    edit: Edit,
    options: exporter.Options,
    size: usize = 0,
    failed: ?anyerror = null,
    done: std.atomic.Value(bool) = .init(false),
};

pub const App = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    ui: Ui,
    size: Vec = .{ .x = 1440, .y = 900 },
    scale: f32 = 2,

    doc: ?*Document = null,
    lut: tone.Lut = .{},
    scopes: analysis.Scopes = .{},
    // What the GPU currently holds, to know what needs refreshing.
    shown_source: ?Rendered = null,
    shown_tone: ?tone.Params = null,
    shown_view: ?geo.View = null,

    tool: Tool = .view,
    aspect: usize = 0,
    compare: bool = false,
    space: bool = false,
    inspector_scroll: f32 = 0,
    panels: panels.Layout = .{},
    /// The section whose heading is held, and whether it is being moved yet.
    held_section: ?Section = null,
    moving_section: bool = false,

    fit: bool = true,
    /// Screen pixels per image pixel, and the frame position in the middle.
    zoom: f32 = 1,
    center: Vec = .{ .x = 0, .y = 0 },

    drag_handle: Handle = .{},
    drag_rect: Rect = .centered(0, 0),
    drag_mouse: Vec = .{ .x = 0, .y = 0 },
    drag_angle: f32 = 0,

    loader: ?std.Thread = null,
    loaded: std.atomic.Value(bool) = .init(false),
    load_result: ?*Document = null,
    load_path: ?[]u8 = null,
    next_path: ?[]u8 = null,
    message: [256]u8 = @splat(0), // why the last open failed
    exporting: ?*Export = null,
    notice: [256]u8 = @splat(0), // status line, until the next action

    browser: browser.Browser,
    /// Only the picture, in full screen.
    solo: bool = false,
    /// The open document's own thumbnail, and whether it must be drawn again.
    thumb: thumbnail.Thumb = undefined,
    thumb_stale: bool = true,

    library: ?*library.Library = null,
    /// The profile for the lens named in the open RAW.
    lens_match: ?*const library.Item = null,
    lens_profile: ?OpenProfile = null,
    lens_folder: []u8 = &.{},
    scanner: ?std.Thread = null,
    scanned: std.atomic.Value(bool) = .init(false),
    scan_result: ?*library.Library = null,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) App {
        return .{ .gpa = gpa, .io = io, .ui = .{ .gpa = gpa }, .browser = .{ .gpa = gpa, .io = io } };
    }

    // ---- loading ---------------------------------------------------------

    pub fn open(a: *App, path: []const u8) void {
        const copy = a.gpa.dupe(u8, path) catch return;
        a.browser.select(copy);
        if (a.loader != null) { // finish the current one, then take the latest
            if (a.next_path) |p| a.gpa.free(p);
            a.next_path = copy;
            return;
        }
        a.load_path = copy;
        a.message[0] = 0;
        a.loaded.store(false, .release);
        a.loader = std.Thread.spawn(.{}, load, .{a}) catch {
            a.gpa.free(copy);
            a.load_path = null;
            return;
        };
    }

    fn load(a: *App) void {
        a.load_result = Document.open(a.gpa, a.io, a.load_path.?, &a.message) catch |e| blk: {
            if (a.message[0] == 0) _ = std.fmt.bufPrint(&a.message, "{s}\x00", .{@errorName(e)}) catch {};
            break :blk null;
        };
        a.loaded.store(true, .release);
        c.fc_wake();
    }

    /// Adopt finished background work. Called on the main thread.
    pub fn poll(a: *App) void {
        a.browser.poll();
        if (a.scanner != null and a.scanned.load(.acquire)) a.finishScan();
        if (a.exporting) |e| if (e.done.load(.acquire)) a.finishExport();
        // An export reads from the open document, so let it finish first.
        if (a.exporting != null) return;
        const thread = a.loader orelse return;
        if (!a.loaded.load(.acquire)) return;
        thread.join();
        a.loader = null;
        if (a.load_result) |doc| {
            a.notice[0] = 0;
            if (doc.foreign_sidecar) a.notify("The saved edits could not be read, so this starts fresh. The old file will be kept as .bak", .{});
            a.save();
            a.storeThumb();
            if (a.doc) |old| old.close();
            a.doc = doc;
            a.thumb_stale = true;
            a.matchLens();
            a.load_result = null;
            a.shown_source = null;
            a.shown_tone = null;
            a.shown_view = null;
            a.tool = .view;
            a.fit = true;
            c.fc_set_title(std.fs.path.basename(doc.path).ptr, doc.path.ptr);
        }
        if (a.load_path) |p| a.gpa.free(p);
        a.load_path = null;
        if (a.next_path) |p| {
            a.next_path = null;
            a.open(p);
            a.gpa.free(p);
        }
    }

    fn notify(a: *App, comptime fmt: []const u8, args: anytype) void {
        @memset(&a.notice, 0);
        _ = std.fmt.bufPrint(a.notice[0 .. a.notice.len - 1], fmt, args) catch {};
    }

    // ---- lens profiles -----------------------------------------------------------

    /// Index the installed profiles plus those in `folder`, in the background.
    pub fn setLensFolder(a: *App, folder: []const u8) void {
        if (!std.mem.eql(u8, folder, a.lens_folder)) {
            const copy = a.gpa.dupe(u8, folder) catch return;
            // A running scan is still reading the old one.
            a.waitForScan();
            a.gpa.free(a.lens_folder);
            a.lens_folder = copy;
            const z = a.gpa.dupeSentinel(u8, folder, 0) catch return;
            defer a.gpa.free(z);
            c.fc_set_lens_folder(z.ptr);
        }
        if (a.scanner != null) return;
        a.scanned.store(false, .release);
        a.scanner = std.Thread.spawn(.{}, scan, .{a}) catch return;
    }

    fn scan(a: *App) void {
        const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "";
        a.scan_result = library.Library.scan(a.gpa, a.io, home, a.lens_folder) catch null;
        a.scanned.store(true, .release);
        c.fc_wake();
    }

    fn finishScan(a: *App) void {
        a.waitForScan();
        if (a.library) |l| if (l.custom_missing) a.notify("The lens profile folder {s} can’t be opened", .{a.lens_folder});
    }

    fn waitForScan(a: *App) void {
        const thread = a.scanner orelse return;
        thread.join();
        a.scanner = null;
        if (a.scan_result) |new| {
            if (a.library) |old| old.destroy();
            a.library = new;
            a.scan_result = null;
            // Files may have changed too, so read the one in use again.
            a.forgetProfile();
        }
        a.matchLens();
    }

    fn matchLens(a: *App) void {
        a.lens_match = null;
        const l = a.library orelse return;
        const d = a.doc orelse return;
        a.lens_match = l.match(std.mem.sliceTo(&d.source.info.make, 0), std.mem.sliceTo(&d.source.info.lens, 0));
    }

    fn forgetProfile(a: *App) void {
        if (a.lens_profile) |*o| if (o.profile) |*p| p.deinit();
        a.lens_profile = null;
    }

    /// The contents of a profile, or null if it cannot be read.
    fn profileAt(a: *App, path: []const u8) ?*const lcp.Profile {
        const text = correction.Text(1024).from(path) orelse return null;
        if (a.lens_profile == null or !std.mem.eql(u8, a.lens_profile.?.path.slice(), path)) {
            a.forgetProfile();
            a.lens_profile = .{ .path = text, .profile = blk: {
                const bytes = std.Io.Dir.cwd().readFileAlloc(a.io, path, a.gpa, .limited(64 << 20)) catch break :blk null;
                defer a.gpa.free(bytes);
                break :blk lcp.Profile.parse(a.gpa, bytes) catch null;
            } };
        }
        return if (a.lens_profile.?.profile) |*p| p else null;
    }

    fn useProfile(a: *App, path: []const u8) void {
        const d = a.doc orelse return;
        const p = a.profileAt(path) orelse return a.notify("{s} can’t be used as a lens profile", .{std.fs.path.basename(path)});
        const s = &d.edit.lens;
        const name = if (p.header.name.len > 0) p.header.name else std.fs.path.stem(path);
        // Cameras rarely record the distance, but a negative is always close.
        const nearest = p.distances()[0];
        s.enabled = true;
        s.path = correction.Text(1024).from(path) orelse return;
        s.name = correction.Text(160).from(name) orelse .{};
        s.distance = if (std.math.isInf(nearest)) 0 else nearest;
        s.coefficients = d.resolveLens(p, s.distance);
    }

    /// A choice from a popup menu.
    pub fn menu(a: *App, cmd: c_int, value: []const u8) void {
        a.notice[0] = 0;
        switch (cmd) {
            c.FC_CMD_LENS_AUTO => if (a.lens_match) |m| a.useProfile(m.path),
            c.FC_CMD_LENS_PROFILE => a.useProfile(value),
            // Once without a folder to ask for one, then with the answer.
            c.FC_CMD_LENS_FOLDER => if (value.len > 0) a.setLensFolder(value) else a.chooseLensFolder(),
            c.FC_CMD_FOLDER => if (value.len > 0) a.browser.go(value, "") else a.chooseFolder(),
            c.FC_CMD_LENS_NO_FOLDER => a.setLensFolder(""),
            c.FC_CMD_LENS_RELOAD => a.setLensFolder(a.lens_folder),
            else => {},
        }
        a.commit();
    }

    fn showLensMenu(a: *App, at: Rect) void {
        const l = a.library orelse return;
        const d = a.doc orelse return;
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        a.buildLensMenu(arena_state.allocator(), l, d, at) catch a.notify("Not enough memory for the menu", .{});
    }

    fn buildLensMenu(a: *App, arena: std.mem.Allocator, l: *const library.Library, d: *const Document, at: Rect) !void {
        var items: std.ArrayList(c.FcMenuItem) = .empty;
        const z = struct {
            fn z(al: std.mem.Allocator, s: []const u8) ![*:0]const u8 {
                return (try al.dupeSentinel(u8, s, 0)).ptr;
            }
        }.z;
        const separator = std.mem.zeroes(c.FcMenuItem);
        const current = d.edit.lens.path.slice();
        if (a.lens_match) |m| {
            try items.append(arena, .{
                .title = try z(arena, try std.fmt.allocPrint(arena, "Lens in the file: {s}", .{m.title()})),
                .command = c.FC_CMD_LENS_AUTO,
                .checked = std.mem.eql(u8, m.path, current),
            });
            try items.append(arena, separator);
        }
        const folder_name = try std.fmt.allocPrint(arena, "From {s}", .{std.fs.path.basename(a.lens_folder)});
        for ([_]library.Origin{ .custom, .user, .builtin }) |origin| for (l.items) |item| {
            if (item.origin != origin) continue;
            try items.append(arena, .{
                .title = try z(arena, item.title()),
                .group = switch (origin) {
                    .custom => try z(arena, folder_name),
                    .user => "My Profiles",
                    .builtin => "Adobe Profiles",
                },
                .subgroup = if (origin == .builtin) try z(arena, if (item.header.make.len > 0) item.header.make else "Other") else null,
                .value = try z(arena, item.path),
                .command = c.FC_CMD_LENS_PROFILE,
                .checked = std.mem.eql(u8, item.path, current),
            });
        };
        if (items.items.len > 0) try items.append(arena, separator);
        try items.append(arena, .{ .title = if (a.lens_folder.len > 0) "Change Profile Folder…" else "Add Profile Folder…", .command = c.FC_CMD_LENS_FOLDER });
        if (a.lens_folder.len > 0) try items.append(arena, .{
            .title = try z(arena, try std.fmt.allocPrint(arena, "Stop Using {s}", .{a.lens_folder})),
            .command = c.FC_CMD_LENS_NO_FOLDER,
        });
        try items.append(arena, .{ .title = "Reload Profiles", .command = c.FC_CMD_LENS_RELOAD });
        c.fc_popup_menu(items.items.ptr, items.items.len, at.x0, at.y1 + 4);
    }

    // ---- saving and exporting --------------------------------------------------

    /// Write the sidecar if the edit changed since it was last written.
    pub fn save(a: *App) void {
        const d = a.doc orelse return;
        d.save(a.io) catch |e| {
            a.notify("Edits could not be saved next to the RAW ({s})", .{@errorName(e)});
            c.fc_request_redraw();
        };
    }

    /// Keep the open document's thumbnail for when it is no longer open.
    fn storeThumb(a: *App) void {
        const d = a.doc orelse return;
        a.updateThumb();
        const stamp = thumbnail.Stamp.of(d.path) orelse return;
        thumbnail.store(a.gpa, a.io, a.browser.cache, d.path, stamp, &a.thumb) catch {}; // only a cache
    }

    fn updateThumb(a: *App) void {
        const d = a.doc orelse return;
        if (!a.thumb_stale) return;
        thumbnail.fromEdit(&a.thumb, &d.proxy, &d.edit);
        a.browser.update(d.path, &a.thumb);
        a.thumb_stale = !a.browser.has(d.path);
    }

    pub fn exportTo(a: *App, path: []const u8, options: exporter.Options) void {
        const d = a.doc orelse return;
        if (a.exporting != null) return;
        const e = a.gpa.create(Export) catch return;
        const copy = a.gpa.dupe(u8, path) catch return a.gpa.destroy(e);
        e.* = .{ .thread = undefined, .path = copy, .edit = d.edit, .options = options };
        a.exporting = e;
        a.notify("Exporting {s}…", .{std.fs.path.basename(path)});
        e.thread = std.Thread.spawn(.{}, runExport, .{ a, &d.source, e }) catch {
            a.exporting = null;
            a.gpa.free(copy);
            a.gpa.destroy(e);
            a.notify("Export could not start", .{});
            return;
        };
    }

    fn runExport(a: *App, source: *const mono.Source, e: *Export) void {
        if (exporter.run(a.gpa, a.io, source, e.edit, e.path, e.options)) |size| e.size = size else |err| e.failed = err;
        e.done.store(true, .release);
        c.fc_wake();
    }

    fn finishExport(a: *App) void {
        const e = a.exporting orelse return;
        e.thread.join();
        const name = std.fs.path.basename(e.path);
        if (e.failed) |err| {
            a.notify("Export of {s} failed ({s})", .{ name, @errorName(err) });
        } else a.notify("Exported {s}, {d:.1} MB", .{ name, @as(f64, @floatFromInt(e.size)) / 1e6 });
        a.exporting = null;
        a.gpa.free(e.path);
        a.gpa.destroy(e);
    }

    fn showExport(a: *App) void {
        const d = a.doc orelse return;
        if (a.exporting != null) return;
        var dir: [4096]u8 = undefined;
        var name: [1024]u8 = undefined;
        const dir_z = std.fmt.bufPrintSentinel(&dir, "{s}", .{std.fs.path.dirname(d.path) orelse "."}, 0) catch return;
        const name_z = std.fmt.bufPrintSentinel(&name, "{s}", .{std.fs.path.stem(d.path)}, 0) catch return;
        c.fc_show_export_dialog(dir_z.ptr, name_z.ptr);
    }

    /// The process is about to end.
    pub fn quit(a: *App) void {
        a.save();
        a.storeThumb();
        a.finishExport();
    }

    pub fn deinit(a: *App) void {
        a.finishExport();
        a.waitForScan();
        a.browser.deinit();
        a.forgetProfile();
        if (a.library) |l| l.destroy();
        a.gpa.free(a.lens_folder);
        while (a.loader != null) {
            a.loader.?.join();
            a.loader = null;
            if (a.load_result) |d| d.close();
            if (a.load_path) |p| a.gpa.free(p);
        }
        if (a.next_path) |p| a.gpa.free(p);
        if (a.doc) |d| d.close();
        a.ui.deinit();
    }

    // ---- input -------------------------------------------------------------

    pub fn event(a: *App, e: c.FcEvent) void {
        const u = &a.ui;
        var in: ui_mod.Input = .{
            .shift = e.mods & c.FC_MOD_SHIFT != 0,
            .cmd = e.mods & c.FC_MOD_CMD != 0,
            .alt = e.mods & c.FC_MOD_ALT != 0,
        };
        const p: Vec = .{ .x = e.x, .y = e.y };
        if (u.down) in.delta = .{ .x = p.x - u.mouse.x, .y = p.y - u.mouse.y };
        u.mouse = p;
        switch (e.type) {
            c.FC_EVENT_DOWN => {
                u.down = true;
                in.pressed = true;
                in.clicks = e.clicks;
                in.delta = .{ .x = 0, .y = 0 };
            },
            c.FC_EVENT_UP => {
                u.down = false;
                in.released = true;
            },
            c.FC_EVENT_SCROLL => in.scroll = .{ .x = e.dx, .y = e.dy },
            c.FC_EVENT_MAGNIFY => in.magnify = e.magnify,
            c.FC_EVENT_KEY => if (!in.cmd) a.key(e.key),
            c.FC_EVENT_KEY_UP => switch (e.key) {
                '\\' => a.compare = false,
                c.FC_KEY_SPACE => a.space = false,
                else => {},
            },
            c.FC_EVENT_LEAVE => if (!u.down) {
                u.mouse = .{ .x = -1, .y = -1 };
            },
            else => {},
        }
        if (in.pressed and a.exporting == null) a.notice[0] = 0;
        a.layout(in);
        if (!u.down) a.commit();
    }

    /// A completed change: remember it for undo, and save it shortly.
    fn commit(a: *App) void {
        const d = a.doc orelse return;
        d.commit();
        if (d.needsSaving()) c.fc_save_soon();
    }

    fn key(a: *App, k: u32) void {
        switch (k) {
            '\\' => a.compare = true,
            c.FC_KEY_SPACE => a.space = true,
            'c', 'r' => a.command(c.FC_CMD_CROP),
            'i' => a.command(c.FC_CMD_INVERT),
            'f' => a.command(c.FC_CMD_FIT),
            'z' => a.command(if (a.fit) c.FC_CMD_ACTUAL else c.FC_CMD_FIT),
            'b' => a.setTool(.pick_base),
            'w' => a.setTool(.pick_white),
            c.FC_KEY_LEFT => a.step(-1),
            c.FC_KEY_RIGHT => a.step(1),
            c.FC_KEY_UP => a.step(-browser.columns),
            c.FC_KEY_DOWN => a.step(browser.columns),
            c.FC_KEY_ENTER, c.FC_KEY_ESCAPE => {
                if (a.held_section != null) a.held_section = null else if (a.solo) a.setSolo(false) else a.setTool(.view);
            },
            else => {},
        }
    }

    /// Open another picture in the same folder.
    fn step(a: *App, by: isize) void {
        var buf: [4096]u8 = undefined;
        if (a.browser.neighbour(by, &buf)) |path| a.open(path);
    }

    fn chooseFolder(a: *App) void {
        const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
        defer a.gpa.free(z);
        c.fc_choose_folder(c.FC_CMD_FOLDER, "Choose a folder of scans to browse.", z.ptr);
    }

    fn chooseLensFolder(a: *App) void {
        const z = a.gpa.dupeSentinel(u8, a.lens_folder, 0) catch return;
        defer a.gpa.free(z);
        c.fc_choose_folder(c.FC_CMD_LENS_FOLDER, "Choose a folder with lens profiles (.lcp). Folders inside it are included.", z.ptr);
    }

    fn toggleBrowser(a: *App) void {
        a.browser.shown = !a.browser.shown;
        c.fc_set_setting("browser", if (a.browser.shown) "1" else "0");
    }

    /// The folders above the one being browsed, nearest first.
    fn showFolderMenu(a: *App, at: Rect) void {
        var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var items: std.ArrayList(c.FcMenuItem) = .empty;
        var path: ?[]const u8 = a.browser.folder;
        while (path) |p| : (path = std.fs.path.dirname(p)) {
            const z = arena.dupeSentinel(u8, p, 0) catch return;
            const name = std.fs.path.basename(p);
            items.append(arena, .{
                .title = (arena.dupeSentinel(u8, if (name.len > 0) name else "/", 0) catch return).ptr,
                .value = z.ptr,
                .command = c.FC_CMD_FOLDER,
                .checked = p.len == a.browser.folder.len,
            }) catch return;
        }
        items.append(arena, std.mem.zeroes(c.FcMenuItem)) catch return;
        items.append(arena, .{ .title = "Choose Folder…", .command = c.FC_CMD_FOLDER }) catch return;
        c.fc_popup_menu(items.items.ptr, items.items.len, at.x0, at.y1 + 4);
    }

    pub fn commandEnabled(a: *const App, cmd: c_int) bool {
        switch (cmd) {
            c.FC_CMD_LENS_FOLDER, c.FC_CMD_FOLDER => return true,
            c.FC_CMD_RESET_PANELS, c.FC_CMD_BROWSER => return !a.solo,
            c.FC_CMD_NEXT, c.FC_CMD_PREVIOUS => return a.browser.selected.len > 0,
            else => {},
        }
        const d = a.doc orelse return false;
        return switch (cmd) {
            c.FC_CMD_UNDO => d.canUndo(),
            c.FC_CMD_REDO => d.canRedo(),
            c.FC_CMD_EXPORT => a.exporting == null,
            else => true,
        };
    }

    pub fn command(a: *App, cmd: c_int) void {
        switch (cmd) { // what needs no open document
            c.FC_CMD_LENS_FOLDER => return a.chooseLensFolder(),
            c.FC_CMD_FOLDER => return a.chooseFolder(),
            c.FC_CMD_BROWSER => return a.toggleBrowser(),
            c.FC_CMD_NEXT => return a.step(1),
            c.FC_CMD_PREVIOUS => return a.step(-1),
            c.FC_CMD_RESET_PANELS => {
                a.panels = .{};
                return a.savePanels();
            },
            else => {},
        }
        const d = a.doc orelse return;
        const g = &d.edit.geometry;
        switch (cmd) {
            c.FC_CMD_UNDO => d.undo(),
            c.FC_CMD_REDO => d.redo(),
            c.FC_CMD_FULLSCREEN => a.setSolo(!a.solo),
            c.FC_CMD_FIT => a.fit = true,
            c.FC_CMD_ACTUAL => a.zoomTo(1, a.viewer().center()),
            c.FC_CMD_ZOOM_IN => a.zoomTo(a.zoom * 1.5, a.viewer().center()),
            c.FC_CMD_ZOOM_OUT => a.zoomTo(a.zoom / 1.5, a.viewer().center()),
            c.FC_CMD_CROP => a.setTool(if (a.tool == .crop) .view else .crop),
            c.FC_CMD_INVERT => a.setInvert(!d.edit.tone.invert),
            c.FC_CMD_FLIP_H => g.flipHorizontal(),
            c.FC_CMD_FLIP_V => g.flipVertical(),
            c.FC_CMD_ROTATE_CW => g.rotateClockwise(),
            c.FC_CMD_ROTATE_CCW => g.rotateCounterClockwise(),
            c.FC_CMD_AUTO => d.autoLevels() catch {},
            c.FC_CMD_RESET_GRADE => d.edit.tone.resetGrade(),
            c.FC_CMD_EXPORT => a.showExport(),
            else => {},
        }
        a.commit();
    }

    fn setTool(a: *App, tool: Tool) void {
        if (a.doc == null) return;
        // Tools need the panels around the picture.
        if (a.solo and tool != .view) a.setSolo(false);
        // The crop tool shows the whole scan, so refit when entering or leaving.
        if ((a.tool == .crop) != (tool == .crop)) a.fit = true;
        a.tool = tool;
    }

    fn setSolo(a: *App, on: bool) void {
        if (on == a.solo) return;
        if (on) a.setTool(.view);
        a.solo = on;
        a.fit = true;
        c.fc_set_fullscreen(on);
    }

    /// The window left full screen some other way.
    pub fn leftFullscreen(a: *App) void {
        if (a.solo) a.fit = true;
        a.solo = false;
    }

    fn setInvert(a: *App, invert: bool) void {
        a.doc.?.edit.tone.invert = invert;
    }

    // ---- view transform ------------------------------------------------------

    fn viewer(a: *const App) Rect {
        if (a.solo) return .{ .x0 = 0, .y0 = 0, .x1 = a.size.x, .y1 = a.size.y };
        return .{ .x0 = if (a.browser.shown) browser.width else 0, .y0 = toolbar_h, .x1 = a.size.x - inspector_w, .y1 = a.size.y - status_h };
    }

    fn updateFit(a: *App) void {
        const d = a.doc orelse return;
        if (!a.fit) return;
        const g = d.edit.geometry;
        const target = if (a.tool == .crop) g.bounds() else g.crop;
        const v = inset(a.viewer(), if (a.solo) 0 else if (a.tool == .crop) 36 else 20);
        a.zoom = @max(1e-4, @min(v.width() / target.width(), v.height() / target.height()) * a.scale);
        a.center = target.center();
    }

    fn zoomTo(a: *App, zoom: f32, anchor: Vec) void {
        const f = a.toFrame(anchor);
        const z = std.math.clamp(zoom, 0.02, 16);
        const k = a.zoom / z;
        a.center = .{ .x = f.x - (f.x - a.center.x) * k, .y = f.y - (f.y - a.center.y) * k };
        a.zoom = z;
        a.fit = false;
    }

    fn toFrame(a: *const App, p: Vec) Vec {
        const m = a.viewer().center();
        const k = a.scale / a.zoom;
        return .{ .x = a.center.x + (p.x - m.x) * k, .y = a.center.y + (p.y - m.y) * k };
    }
    fn toScreen(a: *const App, p: Vec) Vec {
        const m = a.viewer().center();
        const k = a.zoom / a.scale;
        return .{ .x = m.x + (p.x - a.center.x) * k, .y = m.y + (p.y - a.center.y) * k };
    }
    fn rectToScreen(a: *const App, r: Rect) Rect {
        const p = a.toScreen(.{ .x = r.x0, .y = r.y0 });
        const q = a.toScreen(.{ .x = r.x1, .y = r.y1 });
        return .{ .x0 = p.x, .y0 = p.y, .x1 = q.x, .y1 = q.y };
    }

    // ---- drawing -----------------------------------------------------------------

    pub fn render(a: *App, w: f32, h: f32, scale: f32) void {
        a.size = .{ .x = w, .y = h };
        a.scale = scale;
        a.ui.ensureFonts(scale);
        a.refresh();
        if (a.browser.shown and !a.ui.down) a.updateThumb();
        a.layout(.{});

        var frame = std.mem.zeroes(c.FcFrame);
        frame.instances = a.ui.list.items.ptr;
        frame.count = a.ui.list.items.len;
        if (a.doc) |d| {
            frame.has_image = true;
            const g = d.edit.geometry;
            const warp = d.edit.view().warp;
            const v = a.viewer();
            const k = a.scale / a.zoom;
            const m = v.center();
            const to_frame: geo.Affine = .{ .a = k, .b = 0, .c = 0, .d = k, .tx = a.center.x - m.x * k, .ty = a.center.y - m.y * k };
            const t = g.frameToSource().after(to_frame);
            const crop = a.rectToScreen(g.crop);
            frame.image = .{
                .view = .{ v.x0, v.y0, v.x1, v.y1 },
                .to_source_x = .{ t.a / g.src_w, t.b / g.src_w, t.tx / g.src_w, 0 },
                .to_source_y = .{ t.c / g.src_h, t.d / g.src_h, t.ty / g.src_h, 0 },
                .crop = .{ crop.x0, crop.y0, crop.x1, crop.y1 },
                .background = if (a.solo) .{ 0, 0, 0, 1 } else theme.viewer,
                .outside = if (a.tool == .crop) 0.3 else 0,
                .nearest = if (a.zoom >= 2) 1 else 0,
                .lens_center = .{ warp.center.x, warp.center.y, g.src_w, g.src_h },
                .lens_k = .{ warp.k[0], warp.k[1], warp.k[2], warp.fill },
                .undistort = if (warp.active) 1 else 0,
                .pad = 0,
            };
        }
        c.fc_submit(&frame);
    }

    /// Bring everything derived from the edit up to date.
    fn refresh(a: *App) void {
        const d = a.doc orelse return;
        var stale = false;
        const rendered = d.edit.rendered();
        if (a.shown_source == null or !std.meta.eql(a.shown_source.?, rendered)) {
            if (!std.meta.eql(d.rendered, rendered)) d.renderSource();
            if (!c.fc_upload_image(d.pixels.ptr, d.source.info.width, d.source.info.height)) return;
            a.shown_source = rendered;
            stale = true;
        }
        const params = a.visibleTone();
        if (a.shown_tone == null or !std.meta.eql(a.shown_tone.?, params)) {
            a.lut.bake(params);
            c.fc_upload_curve(&a.lut.data, a.lut.data.len);
            a.shown_tone = params;
            stale = true;
        }
        const view = d.edit.view();
        if (a.shown_view == null or !std.meta.eql(a.shown_view.?, view)) {
            a.shown_view = view;
            stale = true;
        }
        if (stale) {
            a.thumb_stale = true;
            a.scopes.update(&d.proxy, &a.lut, view);
            c.fc_upload_waveform(&a.scopes.waveform, analysis.Scopes.wave_w, analysis.Scopes.wave_h);
        }
    }

    /// While comparing, show the scan as it came from the camera.
    fn visibleTone(a: *const App) tone.Params {
        const p = a.doc.?.edit.tone;
        return if (a.compare) .{ .invert = false, .base = p.base, .toe = 0, .shoulder = 0 } else p;
    }

    fn layout(a: *App, in: ui_mod.Input) void {
        const u = &a.ui;
        u.begin(in);
        a.updateFit();
        if (a.doc != null) a.viewerPane() else a.emptyState();
        if (a.solo) {
            a.soloStatus();
            return u.end();
        }
        a.toolbar();
        a.statusBar();
        a.inspector();
        const action = if (a.browser.shown) a.browser.pane(u, .{ .x0 = 0, .y0 = toolbar_h, .x1 = browser.width, .y1 = a.size.y }, a.loader != null) else null;
        u.end();
        if (action) |what| switch (what) {
            .open => |path| a.open(path),
            .choose_folder => a.chooseFolder(),
            .folder_menu => |at| a.showFolderMenu(at),
        };
    }

    /// What can't wait until the status bar is back.
    fn soloStatus(a: *App) void {
        const u = &a.ui;
        const text = if (a.loader != null) "Opening…" else if (a.message[0] != 0) std.mem.sliceTo(&a.message, 0) else if (a.notice[0] != 0) std.mem.sliceTo(&a.notice, 0) else return;
        const w = u.textWidth(.body, text) + 28;
        const r = rect((a.size.x - w) / 2, a.size.y - 52, w, 28);
        u.box(r, .{ 0, 0, 0, 0.7 }, 14);
        u.label(r, text, .body, theme.text, .center);
    }

    fn emptyState(a: *App) void {
        const u = &a.ui;
        const v = a.viewer();
        u.box(v, theme.viewer, 0);
        const m = v.center();
        const loading = a.loader != null;
        const failed = !loading and a.message[0] != 0;
        u.label(rect(v.x0, m.y - 60, v.width(), 30), if (loading) "Opening…" else if (failed) "Could not open the file" else "Open a scanned negative", .title, theme.text, .center);
        const hint = if (failed) std.mem.sliceTo(&a.message, 0) else if (loading) "" else "Drop a 3FR or another RAW file here";
        u.label(rect(v.x0, m.y - 24, v.width(), 20), hint, .body, theme.dim, .center);
        if (!loading and u.button(rect(m.x - 55, m.y + 12, 110, 28), "Open…", .{})) c.fc_show_open_dialog();
    }

    fn toolbar(a: *App) void {
        const u = &a.ui;
        const bar = rect(0, 0, a.size.x, toolbar_h);
        u.box(bar, theme.panel, 0);
        u.box(rect(0, toolbar_h - 1, a.size.x, 1), theme.line, 0);
        const toggle = rect(12, 8, 30, 24);
        if (u.button(toggle, "", .{})) a.toggleBrowser();
        const icon = inset(toggle, 6);
        const ink = if (a.browser.shown) theme.text else theme.dim;
        u.border(.{ .x0 = icon.x0, .x1 = icon.x1, .y0 = icon.y0 - 0.5, .y1 = icon.y1 + 0.5 }, ink, 2, 1);
        u.box(rect(icon.x0 + 1, icon.y0, 5, icon.height()), if (a.browser.shown) ink else alpha(ink, 0.35), 0);
        if (u.button(rect(48, 8, 64, 24), "Open…", .{})) c.fc_show_open_dialog();
        const d = a.doc orelse return;

        const name = std.fs.path.basename(d.path);
        u.text(.strong, 128, 24, name, theme.text);
        var buf: [256]u8 = undefined;
        const i = d.source.info;
        const lens = std.mem.sliceTo(&i.lens, 0);
        const exposure = if (i.shutter > 0 and i.shutter < 0.6)
            std.fmt.bufPrint(buf[200..], "1/{d:.0} s", .{1 / i.shutter}) catch ""
        else
            std.fmt.bufPrint(buf[200..], "{d:.1} s", .{i.shutter}) catch "";
        const meta = std.fmt.bufPrint(buf[0..200], "{s}{s}{s}   {s}   f/{d:.1}   ISO {d:.0}", .{
            std.mem.sliceTo(&i.camera, 0),
            if (lens.len > 0) " · " else "",
            lens,
            exposure,
            i.aperture,
            i.iso,
        }) catch "";
        const meta_x = 128 + u.textWidth(.strong, name) + 18;
        const right = a.size.x - inspector_w;
        if (meta_x + u.textWidth(.body, meta) < right - 250) u.text(.body, meta_x, 24, meta, theme.dim);

        const zoom = std.fmt.bufPrint(buf[0..32], "{d:.0}%", .{a.zoom * 100}) catch "";
        u.label(rect(right - 234, 8, 54, 24), zoom, .body, theme.dim, .right);
        if (u.button(rect(right - 170, 8, 40, 24), "Fit", .{})) a.command(c.FC_CMD_FIT);
        if (u.button(rect(right - 126, 8, 40, 24), "1:1", .{})) a.command(c.FC_CMD_ACTUAL);
        const exp = rect(a.size.x - 98, 8, 84, 24);
        if (u.button(exp, if (a.exporting == null) "Export…" else "Exporting…", .{ .enabled = a.exporting == null })) a.command(c.FC_CMD_EXPORT);
        // Momentary: shows the untouched scan for as long as it is held.
        const compare = rect(right - 82, 8, 70, 24);
        _ = u.button(compare, "Compare", .{ .on = a.compare });
        if (u.in.pressed and u.hovering(compare)) a.compare = true;
        if (u.in.released) a.compare = false;
    }

    fn statusBar(a: *App) void {
        const u = &a.ui;
        const left = a.viewer().x0;
        const bar = rect(left, a.size.y - status_h, a.size.x - inspector_w - left, status_h);
        u.box(bar, theme.panel, 0);
        u.box(rect(left, bar.y0, bar.width(), 1), theme.line, 0);
        const d = a.doc orelse return;
        const hint = if (a.loader != null) "Opening…" else if (a.message[0] != 0) std.mem.sliceTo(&a.message, 0) else if (a.notice[0] != 0) std.mem.sliceTo(&a.notice, 0) else switch (a.tool) {
            .view => "Scroll to pan · pinch to zoom · double-click for 1:1 · hold \\ to see the scan",
            .crop => "Drag a handle to resize · drag outside to rotate · Enter when done",
            .pick_base => if (d.edit.tone.invert) "Click clear, unexposed film" else "Click the brightest white",
            .pick_white => "Click the densest highlight",
            .pick_wb => "Click something that should be neutral",
        };
        u.label(.{ .x0 = left + 12, .y0 = bar.y0, .x1 = bar.x1, .y1 = bar.y1 }, hint, .body, theme.dim, .left);

        // Densitometer under the pointer.
        if (!a.viewer().contains(u.mouse)) return;
        const t = a.sampleAt(u.mouse) orelse return;
        var buf: [96]u8 = undefined;
        const density = d.edit.tone.base - @log10(@max(t, 1e-6));
        const s = std.fmt.bufPrint(&buf, "Density {d:.2} above base   Tone {d:.0}%", .{ density, a.lut.eval(t) * 100 }) catch return;
        u.label(.{ .x0 = 0, .y0 = bar.y0, .x1 = bar.x1 - 12, .y1 = bar.y1 }, s, .body, theme.text, .right);
    }

    fn sampleAt(a: *const App, screen: Vec) ?f32 {
        const d = a.doc orelse return null;
        const p = d.edit.view().toSource(a.toFrame(screen));
        return d.proxy.sample(p.x, p.y);
    }

    // ---- viewer ------------------------------------------------------------------

    fn viewerPane(a: *App) void {
        const u = &a.ui;
        const v = a.viewer();
        const who = ui_mod.id("viewer");
        u.clip = v;
        defer u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };

        if (u.hovering(v)) {
            if (u.in.magnify != 0) a.zoomTo(a.zoom * (1 + u.in.magnify), u.mouse);
            if (u.in.scroll.x != 0 or u.in.scroll.y != 0) {
                if (u.in.cmd or u.in.alt) a.zoomTo(a.zoom * @exp(u.in.scroll.y * 0.005), u.mouse) else a.pan(u.in.scroll);
            }
        }
        const picking = a.tool == .pick_base or a.tool == .pick_white or a.tool == .pick_wb;
        if (a.space or a.tool == .view) {
            if (u.hot(v, who)) u.cursor = if (u.active == who) c.FC_CURSOR_GRAB else if (a.space or !a.fit) c.FC_CURSOR_HAND else c.FC_CURSOR_ARROW;
            if (u.grab(v, who) and u.in.clicks == 2 and !a.space) {
                if (a.fit) a.zoomTo(1, u.mouse) else a.fit = true;
            } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) a.pan(u.in.delta);
        } else if (picking) {
            if (u.hot(v, who)) u.cursor = c.FC_CURSOR_CROSSHAIR;
            if (u.grab(v, who)) a.pick(u.mouse);
        } else a.cropOverlay(who);
    }

    fn pan(a: *App, by: Vec) void {
        const k = a.scale / a.zoom;
        // Keep the picture reachable.
        const b = a.doc.?.edit.geometry.bounds();
        a.center.x = std.math.clamp(a.center.x - by.x * k, b.x0, b.x1);
        a.center.y = std.math.clamp(a.center.y - by.y * k, b.y0, b.y1);
        a.fit = false;
    }

    fn pick(a: *App, at: Vec) void {
        const d = a.doc.?;
        const f = a.toFrame(at);
        const p = d.edit.view().toSource(f);
        if (a.tool == .pick_wb) {
            const wb = d.source.pickWhiteBalance(p.x, p.y) orelse return;
            d.edit.source.wb_r = wb[0];
            d.edit.source.wb_b = wb[1];
        } else {
            const t = @max(1e-6, d.proxy.sample(p.x, p.y) orelse return);
            if (a.tool == .pick_base) {
                // Keep the white end where it was.
                const white = d.edit.tone.base - d.edit.tone.range;
                d.edit.tone.base = @log10(t);
                d.edit.tone.range = std.math.clamp(d.edit.tone.base - white, 0.1, 3.5);
            } else d.edit.tone.range = std.math.clamp(d.edit.tone.base - @log10(t), 0.1, 3.5);
        }
        a.tool = .view;
    }

    fn cropOverlay(a: *App, who: ui_mod.Id) void {
        const u = &a.ui;
        const g = &a.doc.?.edit.geometry;
        const s = a.rectToScreen(g.crop);

        if (u.hot(a.viewer(), who)) {
            const h = if (u.active == who) a.drag_handle else hitHandle(s, u.mouse);
            const bits: u4 = @bitCast(h);
            u.cursor = if (h.left and h.top or h.right and h.bottom) c.FC_CURSOR_NWSE //
            else if (h.right and h.top or h.left and h.bottom) c.FC_CURSOR_NESW //
            else if (h.left or h.right) c.FC_CURSOR_EW //
            else if (bits != 0) c.FC_CURSOR_NS //
            else if (s.contains(if (u.active == who) a.drag_mouse else u.mouse)) c.FC_CURSOR_HAND else c.FC_CURSOR_ROTATE;
        }
        if (u.grab(a.viewer(), who)) {
            a.drag_handle = hitHandle(s, u.mouse);
            a.drag_rect = g.crop;
            a.drag_mouse = u.mouse;
            a.drag_angle = g.angle;
        } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) a.dragCrop();

        // Redraw from the updated rectangle.
        const r = a.rectToScreen(g.crop);
        for (1..3) |i| {
            const f = @as(f32, @floatFromInt(i)) / 3;
            const x = std.math.lerp(r.x0, r.x1, f);
            const y = std.math.lerp(r.y0, r.y1, f);
            u.line(.{ .x = x, .y = r.y0 }, .{ .x = x, .y = r.y1 }, .{ 1, 1, 1, 0.22 }, 1);
            u.line(.{ .x = r.x0, .y = y }, .{ .x = r.x1, .y = y }, .{ 1, 1, 1, 0.22 }, 1);
        }
        u.border(r, grey(0.95), 0, 1);
        const m = r.center();
        for ([_]Vec{
            .{ .x = r.x0, .y = r.y0 }, .{ .x = m.x, .y = r.y0 }, .{ .x = r.x1, .y = r.y0 }, .{ .x = r.x1, .y = m.y },
            .{ .x = r.x1, .y = r.y1 }, .{ .x = m.x, .y = r.y1 }, .{ .x = r.x0, .y = r.y1 }, .{ .x = r.x0, .y = m.y },
        }) |p| {
            u.box(rect(p.x - 4.5, p.y - 4.5, 9, 9), grey(0.05), 2);
            u.box(rect(p.x - 3.5, p.y - 3.5, 7, 7), grey(0.97), 1.5);
        }
        var buf: [48]u8 = undefined;
        const size = std.fmt.bufPrint(&buf, "{d:.0} × {d:.0}", .{ g.crop.width(), g.crop.height() }) catch return;
        const tag = rect(r.x0 + 10, r.y0 + 10, u.textWidth(.body, size) + 14, 20);
        u.box(tag, .{ 0, 0, 0, 0.65 }, 4);
        u.label(tag, size, .body, theme.text, .center);
    }

    fn hitHandle(r: Rect, p: Vec) Handle {
        const reach = 10;
        if (p.x < r.x0 - reach or p.x > r.x1 + reach or p.y < r.y0 - reach or p.y > r.y1 + reach) return .{};
        const left = @abs(p.x - r.x0) < reach;
        const top = @abs(p.y - r.y0) < reach;
        return .{
            .left = left,
            .right = !left and @abs(p.x - r.x1) < reach,
            .top = top,
            .bottom = !top and @abs(p.y - r.y1) < reach,
        };
    }

    fn dragCrop(a: *App) void {
        const u = &a.ui;
        const g = &a.doc.?.edit.geometry;
        const start = a.drag_rect;
        const k = a.scale / a.zoom;
        const d: Vec = .{ .x = (u.mouse.x - a.drag_mouse.x) * k, .y = (u.mouse.y - a.drag_mouse.y) * k };
        const h = a.drag_handle;
        const on_screen = a.rectToScreen(start);

        if (@as(u4, @bitCast(h)) == 0 and !on_screen.contains(a.drag_mouse)) {
            const m = on_screen.center();
            const from = std.math.atan2(a.drag_mouse.y - m.y, a.drag_mouse.x - m.x);
            const to = std.math.atan2(u.mouse.y - m.y, u.mouse.x - m.x);
            var turn = std.math.radiansToDegrees(to - from);
            if (turn > 180) turn -= 360;
            if (turn < -180) turn += 360;
            g.straighten(std.math.clamp(a.drag_angle + turn, -45, 45), start);
            return;
        }

        g.crop = start;
        if (@as(u4, @bitCast(h)) == 0) {
            // One axis at a time, so the crop slides along the image edge.
            g.dragCrop(.{ .x0 = start.x0 + d.x, .x1 = start.x1 + d.x, .y0 = start.y0, .y1 = start.y1 });
            g.dragCrop(.{ .x0 = g.crop.x0, .x1 = g.crop.x1, .y0 = start.y0 + d.y, .y1 = start.y1 + d.y });
            return;
        }
        const min = 64;
        var want = start;
        if (h.left) want.x0 = @min(start.x0 + d.x, start.x1 - min);
        if (h.right) want.x1 = @max(start.x1 + d.x, start.x0 + min);
        if (h.top) want.y0 = @min(start.y0 + d.y, start.y1 - min);
        if (h.bottom) want.y1 = @max(start.y1 + d.y, start.y0 + min);
        if (aspects[a.aspect].ratio == null) {
            g.dragCrop(.{ .x0 = want.x0, .x1 = want.x1, .y0 = start.y0, .y1 = start.y1 });
            g.dragCrop(.{ .x0 = g.crop.x0, .x1 = g.crop.x1, .y0 = want.y0, .y1 = want.y1 });
            return;
        }
        // Locked: the dragged axis leads, the other follows around its anchor.
        const ratio = start.width() / start.height();
        const sides = h.left or h.right;
        const ends = h.top or h.bottom;
        const w = if (sides and ends) @max(want.width(), want.height() * ratio) else if (sides) want.width() else want.height() * ratio;
        const height = w / ratio;
        const c0 = start.center();
        if (h.left) want.x0 = start.x1 - w else if (h.right) want.x1 = start.x0 + w else {
            want.x0 = c0.x - w / 2;
            want.x1 = c0.x + w / 2;
        }
        if (h.top) want.y0 = start.y1 - height else if (h.bottom) want.y1 = start.y0 + height else {
            want.y0 = c0.y - height / 2;
            want.y1 = c0.y + height / 2;
        }
        g.dragCrop(want);
    }

    fn chooseAspect(a: *App, index: usize) void {
        const g = &a.doc.?.edit.geometry;
        const again = a.aspect == index;
        a.aspect = index;
        const ratio = aspects[index].ratio orelse return;
        const wide = g.crop.width() >= g.crop.height();
        // Choosing the same ratio again turns it the other way round.
        g.setAspect(if (wide != again) ratio else 1 / ratio);
    }

    // ---- inspector -----------------------------------------------------------------

    const Column = struct {
        x: f32,
        w: f32,
        y: f32,
        fn row(col: *Column, h: f32) Rect {
            const r = rect(col.x, col.y, col.w, h);
            col.y += h;
            return r;
        }
        fn cells(r: Rect, comptime n: usize) [n]Rect {
            const gap = 6;
            const w = (r.width() - gap * (n - 1)) / @as(f32, n);
            var out: [n]Rect = undefined;
            for (&out, 0..) |*o, i| o.* = rect(r.x0 + (w + gap) * @as(f32, @floatFromInt(i)), r.y0, w, r.height());
            return out;
        }
    };

    fn inspector(a: *App) void {
        const u = &a.ui;
        const x = a.size.x - inspector_w;
        const panel: Rect = .{ .x0 = x, .y0 = toolbar_h, .x1 = a.size.x, .y1 = a.size.y };
        u.box(panel, theme.panel, 0);
        u.box(rect(x, 0, 1, a.size.y), theme.line, 0);

        var top: Column = .{ .x = x + 14, .w = inspector_w - 28, .y = toolbar_h + 12 };
        a.drawHistogram(top.row(84));
        top.y += 8;
        a.drawWaveform(top.row(124));
        top.y += 12;
        u.box(rect(x, top.y, inspector_w, 1), theme.line, 0);

        const d = a.doc orelse return;
        // The scopes stay put; the controls scroll if the window is short.
        const body: Rect = .{ .x0 = x, .y0 = top.y + 1, .x1 = a.size.x, .y1 = a.size.y };
        u.clip = body;
        defer u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };
        if (u.hovering(body)) a.inspector_scroll -= u.in.scroll.y;
        var col: Column = .{ .x = top.x, .w = top.w, .y = body.y0 - a.inspector_scroll };
        // Where a section can be dropped: above each one, and at the end.
        var gaps: [panels.count + 1]f32 = undefined;
        for (a.panels.order, gaps[0..panels.count]) |s, *gap| {
            gap.* = col.y;
            const open_before = !a.panels.collapsed.contains(s);
            a.heading(&col, s, d);
            if (open_before) {
                switch (s) {
                    .source => a.sourceSection(&col, d),
                    .film => a.filmSection(&col, d),
                    .lens => a.lensSection(&col, d),
                    .frame => a.frameSection(&col, d),
                    .grade => a.gradeSection(&col, d),
                    .vignette => a.vignetteSection(&col, d),
                }
                col.y += 8;
            }
            u.box(rect(col.x, col.y, col.w, 1), theme.line, 0);
            col.y += 1;
        }
        gaps[panels.count] = col.y;
        a.moveSection(body, &gaps);
        const overflow = @max(0, col.y + a.inspector_scroll + 12 - body.y0 - body.height());
        a.inspector_scroll = std.math.clamp(a.inspector_scroll, 0, overflow);
    }

    const heading_h = 36;

    /// Click to collapse or expand, drag to reorder.
    fn heading(a: *App, col: *Column, s: Section, d: *Document) void {
        const u = &a.ui;
        const r = col.row(heading_h);
        const is_open = !a.panels.collapsed.contains(s);
        var name_color = theme.text;
        var handle = r;
        if (s == .grade and is_open) {
            const reset = rect(r.x1 - 54, r.y0 + 7, 54, 22);
            if (u.button(reset, "Reset", .{})) d.edit.tone.resetGrade();
            handle.x1 = reset.x0 - 6;
        }
        const who = ui_mod.id("section") +% @as(u64, @backingInt(s));
        if (u.grab(handle, who)) {
            a.held_section = s;
            a.moving_section = false;
            a.drag_mouse = u.mouse;
        }
        if (a.held_section == s and u.active == who) {
            if (@abs(u.mouse.y - a.drag_mouse.y) > 5) a.moving_section = true;
            if (u.in.released and !a.moving_section) {
                a.panels.collapsed.toggle(s);
                a.held_section = null;
                a.savePanels();
            }
        }
        const moving = a.held_section == s and a.moving_section;
        const hot = u.hot(handle, who);
        if (moving) name_color = theme.faint;

        const x = r.x0 + 4;
        const y = (r.y0 + r.y1) / 2;
        const arrow = if (hot) theme.text else theme.dim;
        if (is_open) {
            u.line(.{ .x = x - 3.5, .y = y - 2 }, .{ .x = x, .y = y + 2 }, arrow, 1.5);
            u.line(.{ .x = x, .y = y + 2 }, .{ .x = x + 3.5, .y = y - 2 }, arrow, 1.5);
        } else {
            u.line(.{ .x = x - 2, .y = y - 3.5 }, .{ .x = x + 2, .y = y }, arrow, 1.5);
            u.line(.{ .x = x + 2, .y = y }, .{ .x = x - 2, .y = y + 3.5 }, arrow, 1.5);
        }
        var label = r;
        label.x0 += 16;
        u.label(label, s.title(), .strong, name_color, .left);
        // A collapsed section still says that it changes the picture.
        if (!is_open and a.isChanged(s, d)) u.box(rect(r.x1 - 10, y - 3, 6, 6), theme.accent, 3);
    }

    fn isChanged(a: *const App, s: Section, d: *const Document) bool {
        _ = a;
        const e = &d.edit;
        const start = &d.initial;
        return switch (s) {
            .source => !std.meta.eql(e.source, start.source),
            .film => e.tone.invert != start.tone.invert or e.tone.base != start.tone.base or e.tone.range != start.tone.range,
            .lens => e.lens.enabled,
            .frame => !std.meta.eql(e.geometry, start.geometry),
            .grade => blk: {
                var t = e.tone;
                t.resetGrade();
                break :blk !std.meta.eql(t, e.tone);
            },
            .vignette => e.vignette.amount != 0,
        };
    }

    /// Show where the held section would go, and put it there on release.
    fn moveSection(a: *App, body: Rect, gaps: *const [panels.count + 1]f32) void {
        const u = &a.ui;
        const s = a.held_section orelse return;
        if (!u.down and !u.in.released) a.held_section = null;
        if (!a.moving_section) return;
        u.cursor = c.FC_CURSOR_GRAB;
        // Keep going when held near the top or bottom of a panel that scrolls.
        const edge = 30;
        if (u.in.delta.y != 0) {
            if (u.mouse.y < body.y0 + edge) a.inspector_scroll -= 12;
            if (u.mouse.y > body.y1 - edge) a.inspector_scroll += 12;
        }
        var gap: usize = 0;
        for (gaps, 0..) |y, i| if (@abs(y - u.mouse.y) < @abs(gaps[gap] - u.mouse.y)) {
            gap = i;
        };
        if (u.in.released) {
            a.panels.move(s, gap);
            a.held_section = null;
            a.savePanels();
            return;
        }
        const y = std.math.clamp(gaps[gap] - 1, body.y0 + 1, body.y1 - 3);
        u.box(rect(body.x0 + 8, y - 1, body.width() - 16, 3), theme.accent, 1.5);
        const tag = rect(body.x0 + 14, u.mouse.y - 14, body.width() - 28, 28);
        u.box(tag, theme.control_hot, 5);
        u.label(.{ .x0 = tag.x0 + 16, .y0 = tag.y0, .x1 = tag.x1, .y1 = tag.y1 }, s.title(), .strong, theme.text, .left);
    }

    fn savePanels(a: *App) void {
        var buf: [256]u8 = undefined;
        c.fc_set_setting("panels", a.panels.format(&buf).ptr);
    }

    fn sourceSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.source;
        if (u.segmented(col.row(26), &.{ "Every photosite", "Channel mix" }, @backingInt(s.mode))) |i| {
            s.mode = @fromBackingInt(@intCast(i));
            if (s.mode == .neutral and a.tool == .pick_wb) a.tool = .view;
        }
        col.y += 6;
        if (s.mode == .neutral) {
            var buf: [96]u8 = undefined;
            const t = std.fmt.bufPrint(&buf, "No demosaic. Measured gain: R ×{d:.2}, B ×{d:.2}", .{ d.source.gain_r, d.source.gain_b }) catch "";
            u.label(col.row(18), t, .body, theme.dim, .left);
        } else {
            const b = Column.cells(col.row(24), 3);
            if (u.button(b[0], "Pick neutral", .{ .on = a.tool == .pick_wb })) a.setTool(.pick_wb);
            if (u.button(b[1], "Measured", .{})) {
                s.wb_r = d.source.gain_r;
                s.wb_b = d.source.gain_b;
            }
            if (u.button(b[2], "As shot", .{})) {
                s.wb_r = d.source.info.as_shot[0];
                s.wb_b = d.source.info.as_shot[2];
            }
            col.y += 4;
            _ = u.slider(col.row(24), "WB red", &s.wb_r, .{ .min = 0.3, .max = 6, .default = d.source.gain_r });
            _ = u.slider(col.row(24), "WB blue", &s.wb_b, .{ .min = 0.3, .max = 6, .default = d.source.gain_b });
            const defaults: mono.Settings = .{};
            inline for (.{ "Red mix", "Green mix", "Blue mix" }, 0..) |name, i| {
                _ = u.slider(col.row(24), name, &s.mix[i], .{ .min = 0, .max = 1, .default = defaults.mix[i], .scale = 100, .decimals = 0, .unit = "%" });
            }
        }
    }

    fn lensSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const s = &d.edit.lens;
        const toggle = u.checkbox(col.row(22), "Use a lens profile", s.enabled);
        col.y += 6;
        const chooser = col.row(24);
        if (toggle) {
            if (s.enabled) s.enabled = false //
            else if (s.path.len > 0) s.enabled = true //
            else if (a.lens_match) |m| a.useProfile(m.path) //
            else a.showLensMenu(chooser);
        }
        const name = if (s.path.len > 0) s.name.slice() //
            else if (a.lens_match) |m| m.title() //
            else if (a.scanner != null) "Looking for lens profiles…" //
            else "Choose a lens profile";
        var short: [256]u8 = undefined;
        var title: [264]u8 = undefined;
        const shown = std.fmt.bufPrint(&title, "{s} ▾", .{u.shortened(&short, .body, name, chooser.width() - 34)}) catch "Choose ▾";
        if (u.button(chooser, shown, .{ .enabled = a.library != null })) a.showLensMenu(chooser);
        col.y += 2;
        const info = &d.source.info;
        const lens = std.mem.sliceTo(&info.lens, 0);
        const missing = s.enabled and a.profileAt(s.path.slice()) == null;
        const note: []const u8 = if (missing) "Profile file not found. Using the saved values." //
            else if (lens.len == 0) "The file does not name its lens" //
            else if (a.lens_match == null and s.path.len == 0 and a.library != null and a.scanner == null) "No profile matches the lens in the file" //
            else "";
        if (note.len > 0) u.label(col.row(20), note, .body, theme.dim, .left);
        if (s.enabled) {
            const k = &s.coefficients;
            const strength: Ui.Slider = .{ .min = 0, .max = 2, .default = 1, .scale = 100, .decimals = 0, .unit = "%" };
            _ = u.slider(col.row(24), "Distortion", &s.distortion, strength);
            if (k.has_vignette) _ = u.slider(col.row(24), "Vignetting", &s.vignetting, strength);
            if (a.profileAt(s.path.slice())) |p| {
                const range = p.distances();
                if (range[1] > range[0]) {
                    // Even steps in dioptres, like a focusing ring.
                    var power = if (s.distance > 0) 1 / s.distance else 0;
                    var buf: [32]u8 = undefined;
                    const text = if (power < 0.01) "∞" else std.fmt.bufPrint(&buf, "{d:.2} m", .{1 / power}) catch "";
                    if (u.slider(col.row(24), "Focused at", &power, .{ .min = 1 / range[1], .max = 1 / range[0], .default = 1 / range[0], .text = text })) {
                        s.distance = if (power < 0.01) 0 else 1 / power;
                        s.coefficients = d.resolveLens(p, s.distance);
                    }
                }
            }
            if (k.has_ca and u.checkbox(col.row(22), "Align red and blue photosites", s.ca)) s.ca = !s.ca;
        }
    }

    fn vignetteSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const v = &d.edit.vignette;
        const defaults: correction.Vignette = .{};
        _ = u.slider(col.row(24), "Edges", &v.amount, .{ .min = -2, .max = 2, .default = 0, .signed = true });
        _ = u.slider(col.row(24), "Midpoint", &v.midpoint, .{ .min = 0, .max = 0.9, .default = defaults.midpoint, .scale = 100, .decimals = 0, .unit = "%" });
    }

    fn filmSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const t = &d.edit.tone;
        if (u.segmented(col.row(26), &.{ "Negative", "Positive" }, if (t.invert) 0 else 1)) |i| a.setInvert(i == 0);
        col.y += 8;
        const b = Column.cells(col.row(24), 3);
        if (u.button(b[0], "Auto", .{})) d.autoLevels() catch {};
        if (u.button(b[1], if (t.invert) "Pick base" else "Pick white", .{ .on = a.tool == .pick_base })) a.setTool(.pick_base);
        if (t.invert and u.button(b[2], "Pick highlight", .{ .on = a.tool == .pick_white })) a.setTool(.pick_white);
        col.y += 4;
        const start = d.initial.tone;
        // Shown as density, so a larger number is darker film.
        var density = -t.base;
        if (u.slider(col.row(24), if (t.invert) "Film base" else "White point", &density, .{ .min = 0, .max = 3, .default = -start.base, .unit = " D" })) t.base = -density;
        if (t.invert) _ = u.slider(col.row(24), "Range", &t.range, .{ .min = 0.1, .max = 3.5, .default = start.range, .unit = " D" });
    }

    fn frameSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const g = &d.edit.geometry;
        if (u.checkbox(col.row(22), "Emulsion side faces the camera", g.mirror)) g.flipHorizontal();
        col.y += 6;
        const b = Column.cells(col.row(24), 4);
        if (u.button(b[0], "Flip H", .{})) g.flipHorizontal();
        if (u.button(b[1], "Flip V", .{})) g.flipVertical();
        if (u.button(b[2], "↺ 90°", .{})) g.rotateCounterClockwise();
        if (u.button(b[3], "↻ 90°", .{})) g.rotateClockwise();
        col.y += 6;
        const e = Column.cells(col.row(24), 3);
        if (u.button(e[0], if (a.tool == .crop) "Done" else "Crop", .{ .on = a.tool == .crop })) a.command(c.FC_CMD_CROP);
        if (u.button(e[1], "Crop to film", .{})) d.cropToFilm() catch {};
        if (u.button(e[2], "Reset", .{ .enabled = g.isCropped() })) {
            g.angle = 0;
            g.crop = g.full();
        }
        if (a.tool == .crop) {
            col.y += 6;
            const chips = Column.cells(col.row(24), aspects.len);
            for (aspects, chips, 0..) |aspect, r, i| {
                if (u.button(r, aspect.name, .{ .on = a.aspect == i })) a.chooseAspect(i);
            }
        }
        col.y += 4;
        const row = col.row(24);
        if (u.in.pressed and u.hovering(row)) a.drag_rect = g.crop;
        var angle = g.angle;
        if (u.slider(row, "Straighten", &angle, .{ .min = -45, .max = 45, .default = 0, .signed = true, .unit = "°" })) g.straighten(angle, a.drag_rect);
    }

    fn gradeSection(a: *App, col: *Column, d: *Document) void {
        const u = &a.ui;
        const t = &d.edit.tone;
        const pct: Ui.Slider = .{ .min = -1, .max = 1, .default = 0, .scale = 100, .decimals = 0, .signed = true };
        _ = u.slider(col.row(24), "Exposure", &t.exposure, .{ .min = -3, .max = 3, .default = 0, .signed = true });
        _ = u.slider(col.row(24), "Contrast", &t.contrast, pct);
        _ = u.slider(col.row(24), "Pivot", &t.pivot, .{ .min = 0.1, .max = 0.9, .default = 0.5, .scale = 100, .decimals = 0, .unit = "%" });
        col.y += 6;
        _ = u.slider(col.row(24), "Lift", &t.lift, pct);
        _ = u.slider(col.row(24), "Gamma", &t.gamma, pct);
        _ = u.slider(col.row(24), "Gain", &t.gain, pct);
        col.y += 6;
        _ = u.slider(col.row(24), "Shadows", &t.shadows, pct);
        _ = u.slider(col.row(24), "Highlights", &t.highlights, pct);
        _ = u.slider(col.row(24), "Toe", &t.toe, .{ .min = 0, .max = 1, .default = 0.1, .scale = 100, .decimals = 0 });
        _ = u.slider(col.row(24), "Shoulder", &t.shoulder, .{ .min = 0, .max = 1, .default = 0.1, .scale = 100, .decimals = 0 });
    }

    // ---- scopes ------------------------------------------------------------------------

    fn drawHistogram(a: *App, r: Rect) void {
        const u = &a.ui;
        u.box(r, theme.well, 4);
        const p = inset(r, 6);
        for (1..4) |i| {
            const x = std.math.lerp(p.x0, p.x1, @as(f32, @floatFromInt(i)) / 4);
            u.box(rect(x, p.y0, 1, p.height()), grey(0.14), 0);
        }
        if (a.doc == null) return;
        // One bar per point of width rather than per bin, so all are equally wide.
        const n: usize = @intFromFloat(@max(2, @floor(p.width())));
        for (0..n) |i| {
            const f = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n - 1));
            const pos = f * 255;
            const k: usize = @min(254, @as(usize, @intFromFloat(pos)));
            const v = std.math.lerp(a.scopes.histogram[k], a.scopes.histogram[k + 1], pos - @as(f32, @floatFromInt(k)));
            if (v <= 0) continue;
            // Drawn in the grey it counts, lifted to stay visible.
            const top = p.y1 - @max(0.5, v * p.height());
            u.box(rect(p.x0 + @as(f32, @floatFromInt(i)), top, 1, p.y1 - top), grey(0.34 + 0.5 * f), 0);
        }
        // Clipping lamps: more than 0.1% of the picture.
        if (a.scopes.clipped_black > 0.001) u.box(rect(r.x0 + 5, r.y0 + 5, 7, 7), theme.accent, 3.5);
        if (a.scopes.clipped_white > 0.001) u.box(rect(r.x1 - 12, r.y0 + 5, 7, 7), theme.accent, 3.5);
    }

    fn drawWaveform(a: *App, r: Rect) void {
        const u = &a.ui;
        u.box(r, theme.well, 4);
        const p: Rect = .{ .x0 = r.x0 + 28, .y0 = r.y0 + 8, .x1 = r.x1 - 6, .y1 = r.y1 - 8 };
        for ([_][]const u8{ "100", "75", "50", "25", "0" }, 0..) |name, i| {
            const y = std.math.lerp(p.y0, p.y1, @as(f32, @floatFromInt(i)) / 4);
            u.box(rect(p.x0, y - 0.5, p.width(), 1), grey(0.16), 0);
            u.label(.{ .x0 = r.x0, .x1 = p.x0 - 5, .y0 = y - 6, .y1 = y + 6 }, name, .body, theme.faint, .right);
        }
        if (a.doc != null) u.waveform(p, grey(0.92));
    }
};
