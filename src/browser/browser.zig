//! The file browser on the left: one folder, its subfolders, and thumbnails of
//! its RAW files. Reading happens on worker threads; everything else, including
//! taking over their results, on the main thread.
const std = @import("std");
const c = @import("c");
const geo = @import("../geometry.zig");
const ui_mod = @import("../ui.zig");
const thumbnail = @import("thumbnail.zig");
const Listing = @import("listing.zig").Listing;
const Thumb = thumbnail.Thumb;
const Ui = ui_mod.Ui;
const Rect = geo.Rect;
const theme = ui_mod.theme;
const rect = ui_mod.rect;

pub const width = 236;
const header_h = 40;
const folder_h = 24;
pub const columns = 2;
const pad = 10;
const gap = 8;
const tile_w = (width - 2 * pad - gap * (columns - 1)) / columns;
const picture_h = 78;
const tile_h = picture_h + 20;

pub const Action = union(enum) {
    /// Absolute path of a RAW; only valid until the next call.
    open: []const u8,
    choose_folder,
    folder_menu: Rect,
};

/// What is known about one file's thumbnail, kept while its folder is shown.
const Tile = struct {
    state: enum { wanted, loading, ready, failed, offline } = .wanted,
    thumb: ?*Thumb = null,
    /// Place in the GPU's atlas.
    slot: ?u8 = null,
};

const Job = struct {
    thread: std.Thread,
    browser: *Browser,
    path: [:0]u8,
    stamp: thumbnail.Stamp,
    thumb: *Thumb,
    result: @FieldType(Tile, "state") = .failed,
    done: std.atomic.Value(bool) = .init(false),
};

pub const Browser = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    shown: bool = true,
    /// Where finished thumbnails are kept; empty to not keep them.
    cache: []const u8 = "",

    folder: []u8 = &.{},
    /// `folder` as it can be drawn.
    title: []u8 = &.{},
    listing: ?*Listing = null,
    tiles: []Tile = &.{},
    /// File that is open, or was last.
    selected: []u8 = &.{},
    /// Scroll to this item once the folder has been read.
    reveal: []u8 = &.{},
    scroll: f32 = 0,
    body: Rect = rect(0, 0, 0, 0),

    scanner: ?std.Thread = null,
    scanned: std.atomic.Value(bool) = .init(false),
    scan_path: []u8 = &.{},
    scan_result: ?*Listing = null,
    scan_again: bool = false,
    jobs: [4]?*Job = @splat(null),

    /// Which item each atlas slot holds, and the frame it was last drawn in.
    slots: [c.FC_THUMB_SLOTS]struct { tile: ?usize = null, used: u64 = 0 } = @splat(.{}),
    frame: u64 = 1,

    pub fn deinit(b: *Browser) void {
        if (b.scanner) |t| t.join();
        if (b.scan_result) |l| l.destroy();
        for (&b.jobs) |*slot| if (slot.*) |j| b.finish(j);
        b.clearTiles();
        if (b.listing) |l| l.destroy();
        for ([_][]u8{ b.folder, b.title, b.selected, b.reveal, b.scan_path }) |s| b.gpa.free(s);
    }

    // ---- where we are

    /// Return to where the browser was when the app last ran.
    pub fn restore(b: *Browser, folder: []const u8, file: []const u8) void {
        b.assign(&b.selected, file);
        b.go(folder, file);
    }

    /// Show a folder. `item` is scrolled into view when it is there.
    pub fn go(b: *Browser, path: []const u8, item: []const u8) void {
        if (path.len == 0) return;
        // Files are matched by folder, so it must be spelled one way.
        const trimmed = std.mem.trimEnd(u8, path, "/");
        const folder = if (trimmed.len == 0) "/" else trimmed;
        b.assign(&b.reveal, item);
        if (!std.mem.eql(u8, folder, b.folder)) {
            b.assign(&b.folder, folder);
            b.assign(&b.title, "");
            if (b.gpa.dupeSentinel(u8, std.fs.path.basename(folder), 0)) |z| {
                defer b.gpa.free(z);
                var buf: [1024]u8 = undefined;
                c.fc_display_name(z.ptr, &buf, buf.len);
                const name = std.mem.sliceTo(&buf, 0);
                b.assign(&b.title, if (name.len > 0) name else "/");
            } else |_| {}
            b.clearTiles();
            if (b.listing) |l| l.destroy();
            b.listing = null;
            b.scroll = 0;
            if (b.gpa.dupeSentinel(u8, folder, 0)) |z| {
                defer b.gpa.free(z);
                c.fc_watch_folder(z.ptr);
                c.fc_set_setting("folder", z.ptr);
            } else |_| {}
            b.refresh();
        } else if (b.listing != null) b.scrollToReveal();
    }

    /// Follow a file that is being opened, wherever it was opened from.
    pub fn select(b: *Browser, path: []const u8) void {
        const folder = std.fs.path.dirname(path) orelse return;
        if (!std.fs.path.isAbsolute(path)) return;
        // Copied, as `path` may be one of our own strings.
        const name = b.gpa.dupe(u8, std.fs.path.basename(path)) catch return;
        defer b.gpa.free(name);
        b.assign(&b.selected, name);
        b.go(folder, name);
        if (b.gpa.dupeSentinel(u8, name, 0)) |z| {
            defer b.gpa.free(z);
            c.fc_set_setting("file", z.ptr);
        } else |_| {}
    }

    fn up(b: *Browser) void {
        const parent = std.fs.path.dirname(b.folder) orelse return;
        const from = b.gpa.dupe(u8, std.fs.path.basename(b.folder)) catch return;
        defer b.gpa.free(from);
        const to = b.gpa.dupe(u8, parent) catch return;
        defer b.gpa.free(to);
        b.go(to, from);
    }

    fn assign(b: *Browser, field: *[]u8, value: []const u8) void {
        const copy = b.gpa.dupe(u8, value) catch return;
        b.gpa.free(field.*);
        field.* = copy;
    }

    /// Path of the file `by` places from the selected one.
    pub fn neighbour(b: *Browser, by: isize, buf: []u8) ?[]const u8 {
        const l = b.listing orelse return null;
        const i = l.find(b.selected) orelse return null;
        const j = std.math.add(isize, @intCast(i), by) catch return null;
        if (j < 0 or j >= l.items.len) return null;
        const item = l.items[@intCast(j)];
        if (item.folder) return null;
        return std.fmt.bufPrint(buf, "{s}/{s}", .{ l.path, item.name }) catch null;
    }

    // ---- reading

    /// Read the folder again; its contents may have changed.
    pub fn refresh(b: *Browser) void {
        if (b.folder.len == 0) return;
        if (b.scanner != null) {
            b.scan_again = true;
            return;
        }
        b.assign(&b.scan_path, b.folder);
        b.scanned.store(false, .release);
        b.scanner = std.Thread.spawn(.{}, scan, .{b}) catch return;
    }

    fn scan(b: *Browser) void {
        b.scan_result = Listing.read(b.gpa, b.io, b.scan_path) catch null;
        b.scanned.store(true, .release);
        c.fc_wake();
    }

    pub fn busy(b: *const Browser) bool {
        if (b.scanner != null) return true;
        for (b.jobs) |j| if (j != null) return true;
        return false;
    }

    /// Adopt finished work.
    pub fn poll(b: *Browser) void {
        for (&b.jobs) |*slot| if (slot.*) |j| if (j.done.load(.acquire)) {
            b.finish(j);
            slot.* = null;
        };
        if (b.scanner == null or !b.scanned.load(.acquire)) return;
        b.scanner.?.join();
        b.scanner = null;
        if (b.scan_result) |l| {
            b.scan_result = null;
            if (std.mem.eql(u8, l.path, b.folder)) b.adopt(l) else l.destroy();
        }
        if (b.scan_again) {
            b.scan_again = false;
            b.refresh();
        }
    }

    fn adopt(b: *Browser, l: *Listing) void {
        const tiles = b.gpa.alloc(Tile, l.items.len) catch return l.destroy();
        @memset(tiles, .{});
        if (b.listing) |old| {
            // Keep the thumbnails of files that are still the same.
            for (old.items, b.tiles) |item, *tile| {
                const i = l.find(item.name) orelse continue;
                // The open file's thumbnail is drawn live, so it is never old.
                const live = std.mem.eql(u8, item.name, b.selected);
                if (tile.thumb == null or !live and !std.meta.eql(item.stamp, l.items[i].stamp)) continue;
                tiles[i] = .{ .state = .ready, .thumb = tile.thumb };
                tile.thumb = null;
            }
            b.clearTiles();
            old.destroy();
        }
        b.listing = l;
        b.tiles = tiles;
        b.scrollToReveal();
    }

    fn clearTiles(b: *Browser) void {
        for (b.tiles) |t| if (t.thumb) |p| b.gpa.destroy(p);
        b.gpa.free(b.tiles);
        b.tiles = &.{};
        for (&b.slots) |*s| s.tile = null;
    }

    fn start(b: *Browser, i: usize) void {
        const slot = for (&b.jobs) |*s| {
            if (s.* == null) break s;
        } else return;
        const l = b.listing.?;
        const j = b.gpa.create(Job) catch return;
        j.* = .{ .thread = undefined, .browser = b, .path = undefined, .stamp = l.items[i].stamp, .thumb = undefined };
        j.thumb = b.gpa.create(Thumb) catch return b.gpa.destroy(j);
        j.path = std.fmt.allocPrintSentinel(b.gpa, "{s}/{s}", .{ l.path, l.items[i].name }, 0) catch {
            b.gpa.destroy(j.thumb);
            return b.gpa.destroy(j);
        };
        j.thread = std.Thread.spawn(.{}, load, .{j}) catch {
            b.gpa.free(j.path);
            b.gpa.destroy(j.thumb);
            return b.gpa.destroy(j);
        };
        slot.* = j;
        b.tiles[i].state = .loading;
    }

    fn load(j: *Job) void {
        const b = j.browser;
        j.result = blk: {
            if (thumbnail.fetch(b.gpa, b.io, b.cache, j.path, j.stamp, j.thumb)) break :blk .ready;
            // Reading a file that is only in the cloud would download all of it.
            var offline = false;
            var modified: i64 = 0;
            var size: u64 = 0;
            if (!c.fc_file_info(j.path.ptr, &modified, &size, &offline)) break :blk .failed;
            if (offline) break :blk .offline;
            thumbnail.fromPreview(b.gpa, b.io, j.path, j.thumb) catch break :blk .failed;
            break :blk .ready;
        };
        j.done.store(true, .release);
        c.fc_wake();
    }

    fn finish(b: *Browser, j: *Job) void {
        j.thread.join();
        defer {
            b.gpa.free(j.path);
            b.gpa.destroy(j);
        }
        if (b.tileAt(j.path)) |i| if (b.tiles[i].thumb == null) {
            b.tiles[i].state = j.result;
            if (j.result == .ready) {
                b.tiles[i].thumb = j.thumb;
                return;
            }
        };
        b.gpa.destroy(j.thumb);
    }

    fn tileAt(b: *const Browser, path: []const u8) ?usize {
        const l = b.listing orelse return null;
        if (!std.mem.eql(u8, std.fs.path.dirname(path) orelse "", l.path)) return null;
        return l.find(std.fs.path.basename(path));
    }

    /// Replace a thumbnail with one drawn from the open document.
    pub fn update(b: *Browser, path: []const u8, t: *const Thumb) void {
        const i = b.tileAt(path) orelse return;
        const tile = &b.tiles[i];
        if (tile.thumb == null) tile.thumb = b.gpa.create(Thumb) catch return;
        tile.thumb.?.* = t.*;
        tile.state = .ready;
        if (tile.slot) |s| b.slots[s].tile = null;
        tile.slot = null;
    }

    /// Whether there is a tile that `update` would change.
    pub fn has(b: *const Browser, path: []const u8) bool {
        return b.tileAt(path) != null;
    }

    // ---- drawing

    const Place = struct { r: Rect, folder: bool };

    fn place(b: *const Browser, i: usize) Place {
        const items = b.listing.?.items;
        var folders: usize = 0;
        while (folders < items.len and items[folders].folder) folders += 1;
        const top = b.body.y0 + 4 - b.scroll;
        if (i < folders) return .{ .folder = true, .r = rect(4, top + folder_h * @as(f32, @floatFromInt(i)), width - 9, folder_h) };
        const n = i - folders;
        const below = top + folder_h * @as(f32, @floatFromInt(folders)) + (if (folders > 0) @as(f32, 8) else 4);
        return .{ .folder = false, .r = rect(
            pad + (tile_w + gap) * @as(f32, @floatFromInt(n % columns)),
            below + (tile_h + gap) * @as(f32, @floatFromInt(n / columns)),
            tile_w,
            tile_h,
        ) };
    }

    fn scrollToReveal(b: *Browser) void {
        const l = b.listing orelse return;
        const i = l.find(b.reveal) orelse return;
        // Before the first layout the height is unknown; keep it for then.
        if (b.body.height() < 1) return;
        const r = b.place(i).r;
        if (r.y0 < b.body.y0) b.scroll -= b.body.y0 - r.y0 + gap;
        if (r.y1 > b.body.y1) b.scroll += r.y1 - b.body.y1 + gap;
        b.assign(&b.reveal, "");
    }

    /// `opening` is true while a file is being read.
    pub fn pane(b: *Browser, u: *Ui, r: Rect, opening: bool) ?Action {
        b.frame += 1;
        u.box(r, theme.panel, 0);
        u.box(.{ .x0 = r.x1 - 1, .x1 = r.x1, .y0 = r.y0, .y1 = r.y1 }, theme.line, 0);
        b.body = .{ .x0 = r.x0, .x1 = r.x1 - 1, .y0 = r.y0 + header_h, .y1 = r.y1 };
        var action: ?Action = null;

        if (b.folder.len == 0) {
            u.label(rect(r.x0, r.y0 + 60, width, 20), "Pick a folder to browse", .body, theme.dim, .center);
            return if (u.button(rect(r.x0 + width / 2 - 64, r.y0 + 90, 128, 26), "Choose Folder…", .{})) .choose_folder else null;
        }

        const back = rect(r.x0 + pad, r.y0 + 8, 24, 24);
        const can_go_up = std.fs.path.dirname(b.folder) != null;
        const go_up = u.button(back, "", .{ .enabled = can_go_up });
        const m = back.center();
        const ink = if (can_go_up) theme.text else theme.faint;
        u.line(.{ .x = m.x + 2, .y = m.y - 4 }, .{ .x = m.x - 2, .y = m.y }, ink, 1.5);
        u.line(.{ .x = m.x - 2, .y = m.y }, .{ .x = m.x + 2, .y = m.y + 4 }, ink, 1.5);
        const name = rect(back.x1 + 6, back.y0, width - 2 * pad - 31, 24);
        var short: [1100]u8 = undefined;
        var title: [1110]u8 = undefined;
        const text = std.fmt.bufPrint(&title, "{s} ▾", .{u.shortened(&short, .body, b.title, name.width() - 30)}) catch "▾";
        if (u.button(name, text, .{})) action = .{ .folder_menu = name };
        u.box(rect(r.x0, b.body.y0 - 1, width - 1, 1), theme.line, 0);

        const l = b.listing orelse {
            if (go_up) b.up();
            return action;
        };
        if (l.items.len == 0) {
            u.label(rect(r.x0, b.body.y0 + 20, width, 20), if (l.failed) "This folder can’t be opened" else "No RAW files here", .body, theme.dim, .center);
            if (go_up) b.up();
            return action;
        }
        if (b.reveal.len > 0) b.scrollToReveal();

        u.clip = b.body;
        if (u.hovering(b.body)) b.scroll -= u.in.scroll.y;
        const end = b.place(l.items.len - 1).r.y1 + b.scroll + pad;
        b.scroll = std.math.clamp(b.scroll, 0, @max(0, end - b.body.y1));

        var enter: ?usize = null;
        for (l.items, 0..) |item, i| {
            const p = b.place(i);
            if (p.r.y1 < b.body.y0 or p.r.y0 > b.body.y1) continue;
            const who = ui_mod.id(item.name) ^ ui_mod.id("browser");
            _ = u.grab(p.r, who);
            const hot = u.hot(p.r, who);
            const clicked = hot and u.active == who and u.in.released;
            if (p.folder) {
                if (hot) u.box(p.r, theme.control, 4);
                folderIcon(u, p.r.x0 + 8, (p.r.y0 + p.r.y1) / 2, if (hot) theme.text else theme.dim);
                u.label(.{ .x0 = p.r.x0 + 30, .x1 = p.r.x1, .y0 = p.r.y0, .y1 = p.r.y1 }, u.shortened(&short, .body, item.label, p.r.width() - 36), .body, theme.text, .left);
                if (clicked) enter = i;
                continue;
            }
            const selected = std.mem.eql(u8, item.name, b.selected);
            b.drawTile(u, i, p.r, hot, selected, selected and opening);
            if (clicked) if (std.fmt.allocPrint(l.arena.allocator(), "{s}/{s}", .{ l.path, item.name })) |path| {
                action = .{ .open = path };
            } else |_| {};
        }
        // Then a screenful ahead, so that scrolling finds them ready.
        for (b.tiles, 0..) |t, i| {
            if (t.state != .wanted or l.items[i].folder) continue;
            const y = b.place(i).r.y0;
            if (y > b.body.y0 - b.body.height() and y < b.body.y1 + b.body.height()) b.start(i);
        }
        u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };

        if (end - b.body.y0 > b.body.height()) {
            const h = b.body.height();
            const size = @max(24, h * h / (end - b.body.y0));
            const y = b.body.y0 + (h - size) * b.scroll / (end - b.body.y1);
            u.box(rect(r.x1 - 6, y, 3, size), theme.line, 1.5);
        }
        // These replace the listing, so they come last.
        if (go_up) b.up() else if (enter) |i| {
            const path = std.fmt.allocPrint(b.gpa, "{s}/{s}", .{ if (l.path.len == 1) "" else l.path, l.items[i].name }) catch return action;
            defer b.gpa.free(path);
            b.go(path, "");
        }
        return action;
    }

    fn folderIcon(u: *Ui, x: f32, y: f32, color: ui_mod.Color) void {
        u.box(rect(x, y - 6, 6, 4), color, 1);
        u.box(rect(x, y - 4, 14, 10), color, 1.5);
    }

    fn drawTile(b: *Browser, u: *Ui, i: usize, r: Rect, hot: bool, selected: bool, opening: bool) void {
        const item = b.listing.?.items[i];
        const tile = &b.tiles[i];
        const frame = rect(r.x0, r.y0, r.width(), picture_h);
        u.box(frame, if (hot) theme.control else theme.well, 4);
        if (tile.state == .wanted) b.start(i);
        if (b.upload(i)) |slot| {
            const t = tile.thumb.?;
            const w: f32 = @floatFromInt(t.w);
            const h: f32 = @floatFromInt(t.h);
            const k = @min((frame.width() - 8) / w, (frame.height() - 8) / h);
            const m = frame.center();
            const across: usize = c.FC_THUMB_ACROSS;
            const sx: f32 = @floatFromInt(slot % across);
            const sy: f32 = @floatFromInt(slot / across);
            // Stay half a texel inside, or the neighbouring picture shows.
            const s: f32 = thumbnail.side;
            const n: f32 = c.FC_THUMB_ACROSS;
            u.thumbnail(rect(m.x - w * k / 2, m.y - h * k / 2, w * k, h * k), .{
                (sx + 0.5 / s) / n, (sy + 0.5 / s) / n, (sx + (w - 0.5) / s) / n, (sy + (h - 0.5) / s) / n,
            });
        } else u.label(frame, switch (tile.state) {
            .failed => "No preview",
            .offline => "In the cloud",
            else => "",
        }, .body, theme.faint, .center);
        if (opening) {
            u.box(frame, .{ 0, 0, 0, 0.55 }, 4);
            u.label(frame, "Opening…", .body, theme.text, .center);
        }
        if (selected) u.border(frame, theme.accent, 4, 1.5);
        var buf: [1100]u8 = undefined;
        const edited = item.stamp.edited != 0;
        const name: Rect = .{ .x0 = r.x0, .x1 = r.x1, .y0 = frame.y1 + 3, .y1 = r.y1 };
        const label = u.shortened(&buf, .body, item.label, r.width() - 12);
        u.label(name, label, .body, if (selected) theme.text else theme.dim, .center);
        // Has saved edits.
        if (edited) u.box(rect(@min(r.x1 - 4, name.center().x + u.textWidth(.body, label) / 2 + 4), name.center().y - 2, 4, 4), theme.accent, 2);
    }

    /// The atlas slot with this tile's picture, or null if it has none yet.
    fn upload(b: *Browser, i: usize) ?usize {
        const tile = &b.tiles[i];
        const t = tile.thumb orelse return null;
        if (tile.slot) |s| if (b.slots[s].tile == i) {
            b.slots[s].used = b.frame;
            return s;
        };
        var oldest: usize = 0;
        for (b.slots, 0..) |s, k| {
            if (s.used < b.slots[oldest].used) oldest = k;
        }
        const s = &b.slots[oldest];
        if (s.used == b.frame) return null;
        c.fc_upload_thumbnail(@intCast(oldest), &t.pixels, t.w, t.h);
        s.* = .{ .tile = i, .used = b.frame };
        tile.slot = @intCast(oldest);
        return oldest;
    }
};
