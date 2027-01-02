//! Folders and the pictures in them: opening and searching them, and their menus.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("../ui/ui.zig");
const App = @import("app.zig").App;
const app_mod = @import("app.zig");
const Menu = @import("../ui/menu.zig").Menu;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Rect = geo.Rect;
const Vec = geo.Vec;

/// Open another picture in the same folder.
pub fn step(a: *App, by: isize) void {
    if (a.inGrid()) return a.browser.move(by, false);
    if (a.browser.neighbour(by)) |i| a.openItem(i);
}

pub fn openItem(a: *App, i: usize) void {
    var buf: [4096]u8 = undefined;
    if (a.browser.pathOf(i, &buf)) |path| a.open(path);
}

/// Go to a folder, where it can be seen. The open picture stays open.
pub fn browse(a: *App, folder: []const u8) void {
    a.browser.go(folder, "");
    if (!a.browser.shown and !a.inGrid()) a.toggleBrowser();
}

pub fn chooseFolder(a: *App) void {
    const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
    defer a.gpa.free(z);
    c.fc_choose_folder(c.FC_CMD_FOLDER, "Choose a folder of scans to browse.", z.ptr);
}

/// Type what to search for, once there are folders to search.
pub fn startSearch(a: *App) void {
    a.setPage(.grid);
    if (a.solo) a.setSolo(false);
    if (a.browser.library.roots.items.len == 0) return a.askLibrary();
    a.typing_search = true;
}

pub fn askLibrary(a: *App) void {
    const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
    defer a.gpa.free(z);
    c.fc_choose_folder(c.FC_CMD_LIBRARY_ADD, "Choose a folder to search in. Folders inside it are included.", z.ptr);
}

pub fn addToLibrary(a: *App, folder: []const u8) void {
    const l = &a.browser.library;
    const first = l.roots.items.len == 0;
    if (!l.addRoot(folder)) return a.notify("{s} is searched already", .{std.fs.path.basename(folder)});
    libraryChanged(a);
    if (first) a.startSearch();
}

pub fn removeFromLibrary(a: *App, folder: []const u8) void {
    a.browser.library.removeRoot(folder);
    libraryChanged(a);
}

fn libraryChanged(a: *App) void {
    const b = &a.browser;
    if (b.library.rootsText(a.gpa)) |z| {
        defer a.gpa.free(z);
        c.fc_set_setting("library", z.ptr);
    } else |_| {}
    if (b.query.len == 0) return b.library.refresh();
    const query = a.gpa.dupe(u8, b.query) catch return;
    defer a.gpa.free(query);
    b.search(query);
}

fn showLibraryMenu(a: *App, at: Rect) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    buildLibraryMenu(a, arena.allocator(), at) catch a.notify("Not enough memory for the menu", .{});
}

fn buildLibraryMenu(a: *App, arena: std.mem.Allocator, at: Rect) !void {
    var m: Menu = .{ .arena = arena };
    try m.add("Add Folder…", c.FC_CMD_LIBRARY_ADD, "", null, false);
    const roots = a.browser.library.roots.items;
    if (roots.len > 0) try m.separator();
    for (roots) |root| try m.add(try std.fmt.allocPrint(arena, "Stop Searching {s}", .{std.fs.path.basename(root)}), c.FC_CMD_LIBRARY_REMOVE, root, null, false);
    m.show(at);
}

/// Above the grid.
pub fn searchBar(a: *App, bar: Rect) void {
    const u = &a.ui;
    const b = &a.browser;
    const l = &b.library;
    u.box(bar, theme.panel, 0);
    u.box(rect(bar.x0, bar.y1 - 1, bar.width(), 1), theme.line, 0);
    const field = rect(bar.x0 + 12, bar.y0 + 5, @min(300, bar.width() - 220), 24);
    const inner: Rect = .{ .x0 = field.x0 + 8, .y0 = field.y0, .x1 = field.x1 - 8, .y1 = field.y1 };
    u.called(field, "Search");
    if (u.button(field, "", .{})) a.command(c.FC_CMD_SEARCH);
    u.box(field, theme.well, 4);
    if (a.typing_search) {
        a.renaming_shown = true;
        if (a.gpa.dupeSentinel(u8, b.query, 0)) |z| {
            defer a.gpa.free(z);
            c.fc_edit_text(z.ptr, inner.x0 - 2, field.y0 + 4, inner.width() + 4, field.height() - 6);
        } else |_| {}
    } else {
        var short: [1100]u8 = undefined;
        const text = if (b.query.len > 0) u.shortened(&short, .body, b.query, inner.width()) else "Search the library";
        u.label(inner, text, .body, if (b.query.len > 0) theme.text else theme.dim, .left);
    }
    var x = field.x1 + 6;
    if (b.query.len > 0) {
        if (u.button(rect(x, field.y0, 52, 24), "Clear", .{})) return b.endSearch();
        x += 58;
    }
    const folders = rect(x, field.y0, 76, 24);
    u.called(folders, "Library folders");
    if (u.button(folders, "Folders ▾", .{})) showLibraryMenu(a, folders);

    var buf: [128]u8 = undefined;
    const n = l.roots.items.len;
    const text = if (b.query.len > 0) blk: {
        const listing = b.listing orelse break :blk "Searching…";
        const more = if (l.busy()) " so far" else "";
        const in = listing.folders();
        break :blk std.fmt.bufPrint(&buf, "{d} found in {d} {s}{s}", .{ listing.items.len, in, if (in == 1) "folder" else "folders", more }) catch "";
    } else if (n == 0) "Choose folders to search for what you have edited or rated" else if (l.index) |index|
        std.fmt.bufPrint(&buf, "{d} edited or rated pictures", .{index.count()}) catch ""
    else
        "";
    const rest: Rect = .{ .x0 = folders.x1 + 12, .y0 = field.y0, .x1 = bar.x1 - 12, .y1 = field.y1 };
    if (u.textWidth(.body, text) <= rest.width()) u.label(rest, text, .body, theme.dim, .left);
}

pub fn toggleBrowser(a: *App) void {
    a.browser.shown = !a.browser.shown;
    c.fc_set_setting("browser", if (a.browser.shown) "1" else "0");
}

/// The folders above the one being browsed, nearest first.
pub fn showFolderMenu(a: *App, at: Rect) void {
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

/// What can be done with an item of the browser, or with all that are
/// selected if it is one of them.
pub fn showItemMenu(a: *App, i: usize, at: Vec) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    buildItemMenu(a, arena.allocator(), i, at) catch a.notify("Not enough memory for the menu", .{});
}

fn buildItemMenu(a: *App, arena: std.mem.Allocator, i: usize, at: Vec) !void {
    const b = &a.browser;
    const items = (b.listing orelse return).items;
    const item = items[i];
    var buf: [4096]u8 = undefined;
    const path = b.pathOf(i, &buf) orelse return;
    var m: Menu = .{ .arena = arena };
    const place: Rect = .{ .x0 = at.x, .y0 = at.y, .x1 = at.x, .y1 = at.y - 4 };
    if (item.folder) {
        try m.add("Open", c.FC_CMD_FOLDER, path, null, false);
        try m.separator();
        try m.add("Show in Finder", c.FC_CMD_SHOW_IN_FINDER, path, null, false);
        try m.add("Copy Folder Name", c.FC_CMD_COPY_NAME, path, null, false);
        return m.show(place);
    }

    const many = if (a.inGrid()) b.picked() else 0;
    const count = if (many > 1) try std.fmt.allocPrint(arena, "{d} ", .{many}) else "";
    const s = if (many > 1) "s" else "";
    const live = if (a.doc) |d| if (std.mem.eql(u8, d.path, path)) d else null else null;
    // The files may not say yet what was just changed.
    const edited = if (live) |d| d.has_edits or d.needsSaving() else false;
    var same = true;
    var rejected = item.rejected;
    var saved = edited or item.sidecar;
    if (many > 1) for (items, b.tiles) |other, tile| if (tile.picked) {
        same = same and other.rating == item.rating;
        rejected = rejected and other.rejected;
        saved = saved or other.sidecar;
    };
    const busy = a.batch != null or a.merging != null or a.exporting != null or a.pasting != null;

    if (a.inGrid()) {
        try m.add("Edit", c.FC_CMD_EDIT, path, null, false);
    } else {
        try m.add("Open", c.FC_CMD_OPEN, path, null, false);
        m.disable(std.mem.eql(u8, item.name, b.selected));
    }
    try m.separator();
    try m.add("Show in Finder", c.FC_CMD_SHOW_IN_FINDER, path, null, false);
    try m.add(try std.fmt.allocPrint(arena, "Copy {s}File Name{s}", .{ count, s }), c.FC_CMD_COPY_NAME, path, null, false);
    try m.separator();
    for ([_][]const u8{ "None", "★", "★★", "★★★", "★★★★", "★★★★★" }, 0..) |stars, n| {
        try m.add(stars, c.FC_CMD_RATE_0 + @as(c_int, @intCast(n)), path, "Rating", same and item.rating == n);
    }
    try m.add("Rejected", c.FC_CMD_REJECT, path, null, rejected);
    try m.add("Copy Settings…", c.FC_CMD_COPY, path, null, false);
    m.disable(live == null and item.stamp.edits == 0);
    try m.add("Paste Settings", c.FC_CMD_PASTE, path, null, false);
    m.disable(a.copied == null or busy);
    if (a.inGrid() and many > 1) {
        try m.add(try std.fmt.allocPrint(arena, "Measure {d} Pictures as One Roll…", .{many}), c.FC_CMD_ROLL, path, null, false);
        m.disable(busy);
        try m.add(try std.fmt.allocPrint(arena, "Stitch {d} Pictures…", .{many}), c.FC_CMD_STITCH, path, null, false);
        m.disable(busy);
        try m.add(try std.fmt.allocPrint(arena, "Focus Stack {d} Pictures", .{many}), c.FC_CMD_STACK, path, null, false);
        m.disable(busy);
        try m.add(try std.fmt.allocPrint(arena, "Find Distortion from {d} Pictures", .{many}), c.FC_CMD_BEND, path, null, false);
        m.disable(busy);
    }
    try m.add(if (many > 1) try std.fmt.allocPrint(arena, "Metadata of {d} Pictures…", .{many}) else "Metadata…", c.FC_CMD_INFO, path, null, false);
    m.disable(busy);
    try m.add("Show RAW Metadata", c.FC_CMD_INSPECT, path, null, false);
    try m.add("Judge Exposure and Development…", c.FC_CMD_DEVELOPMENT, path, null, false);
    m.disable(busy);
    try m.separator();
    try m.add(if (many > 1) try std.fmt.allocPrint(arena, "Export {d} Pictures…", .{many}) else "Export…", c.FC_CMD_EXPORT, path, null, false);
    m.disable(busy);
    try m.separator();
    try m.add("Delete Saved Edits…", c.FC_CMD_TRASH_EDITS, path, null, false);
    m.disable(!saved);
    try m.add(if (many > 1) try std.fmt.allocPrint(arena, "Move {d} Pictures to Trash…", .{many}) else "Move to Trash…", c.FC_CMD_TRASH, path, null, false);
    m.show(place);
}

/// Carry out a choice from that menu. `path` is the item it was opened for.
pub fn commandFor(a: *App, cmd: c_int, path: []const u8) void {
    const b = &a.browser;
    const l = b.listing orelse return;
    const i = l.at(path) orelse return;
    const folder = l.items[i].folder;
    if (!folder and !a.inGrid() and !std.mem.eql(u8, l.items[i].name, b.selected)) a.aim = path;
    defer a.aim = "";
    switch (cmd) {
        c.FC_CMD_OPEN => a.open(path),
        c.FC_CMD_SHOW_IN_FINDER, c.FC_CMD_COPY_NAME => passOn(a, cmd, if (folder) i else null) catch a.notify("Not enough memory", .{}),
        c.FC_CMD_RATE_0...c.FC_CMD_RATE_5 => a.rate(i, @intCast(cmd - c.FC_CMD_RATE_0)),
        c.FC_CMD_REJECT => a.reject(i),
        c.FC_CMD_EXPORT => if (a.aim.len > 0) a.showBatch() else a.command(cmd),
        else => a.command(cmd),
    }
}

/// Show files in the Finder, or copy their names, one on each line.
fn passOn(a: *App, cmd: c_int, folder: ?usize) !void {
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const b = &a.browser;
    const any = a.inGrid() and b.picked() > 0;
    var paths: std.ArrayList([*:0]const u8) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    for (b.listing.?.items, 0..) |item, i| {
        if (if (folder) |f| i != f else !a.isMeant(i, any)) continue;
        var buf: [4096]u8 = undefined;
        const path = b.pathOf(i, &buf) orelse continue;
        try paths.append(arena, (try arena.dupeSentinel(u8, path, 0)).ptr);
        try names.append(arena, item.label);
    }
    if (names.items.len == 0) return;
    if (cmd == c.FC_CMD_SHOW_IN_FINDER) return c.fc_show_in_finder(paths.items.ptr, paths.items.len);
    c.fc_copy_text((try std.mem.joinZ(arena, "\n", names.items)).ptr);
    if (names.items.len == 1) a.notify("Copied {s}", .{names.items[0]}) else a.notify("Copied {d} file names", .{names.items.len});
}

/// What can be done with the pictures selected in the grid.
pub fn gridButtons(a: *App) void {
    const u = &a.ui;
    const n = a.targetCount();
    var buf: [64]u8 = undefined;
    const end = a.size.x - app_mod.inspector_w;
    a.copyButtons(end - 334, n > 0 and a.pasting == null);
    const presets = rect(end - 424, 8, 84, 24);
    if (u.button(presets, "Presets ▾", .{ .enabled = n > 0 and a.pasting == null })) a.showPresetMenu(presets);
    if (u.button(rect(end - 202, 8, 92, 24), "Delete Edits…", .{ .enabled = n > 0 })) a.askTrash(false);
    if (u.button(rect(end - 104, 8, 92, 24), "Delete…", .{ .enabled = n > 0 })) a.askTrash(true);
    a.exportButton(if (n > 1) std.fmt.bufPrint(&buf, "Export {d}…", .{n}) catch "Export…" else "Export…", n > 0);
    const b = &a.browser;
    var pictures: usize = 0;
    if (b.listing) |l| pictures = l.items.len - b.folders;
    const picked = b.picked();
    var text: [128]u8 = undefined;
    const all = if (b.filter.active())
        std.fmt.bufPrint(&text, "{d} of {d} pictures", .{ b.visible.items.len, pictures }) catch ""
    else
        std.fmt.bufPrint(&text, "{d} {s}", .{ pictures, if (pictures == 1) "picture" else "pictures" }) catch "";
    const all_end = 128 + u.textWidth(.strong, all);
    if (all_end > presets.x0 - 8) return;
    u.text(.strong, 128, 24, all, theme.text);
    if (picked > 0 and all_end + 100 < presets.x0) u.text(.body, 128 + u.textWidth(.strong, all) + 18, 24, std.fmt.bufPrint(&buf, "{d} selected", .{picked}) catch "", theme.dim);
}
