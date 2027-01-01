//! The folder being browsed, or what a search found in many: the pane on the left with its subfolders and
//! pictures, and the culling grid with larger ones. Reading happens on worker threads; everything else, including
//! taking over their results, on the main thread.
const std = @import("std");
const c = @import("c");
const geo = @import("../tools/frame/geometry.zig");
const ui_mod = @import("../ui.zig");
const sidecar = @import("../sidecar.zig");
const thumbnail = @import("thumbnail.zig");
const toning = @import("../tools/toning.zig");
const Start = @import("../edits/start.zig").Start;
const Listing = @import("listing.zig").Listing;
const Item = @import("listing.zig").Item;
const Library = @import("library.zig").Library;
const Document = @import("../document.zig").Document;
const modes = @import("../modes.zig");
const Thumb = thumbnail.Thumb;
const Ui = ui_mod.Ui;
const Rect = geo.Rect;
const theme = ui_mod.theme;
const rect = ui_mod.rect;

pub const width = 236;
const header_h = 40;
const filter_h = 28;
const folder_h = 24;
pub const columns = 2;
const pad = 10;
const gap = 8;
const star_size = 9;
/// Below the picture: its name and its stars.
const caption_h = 34;
/// Thumbnails held in memory, before the least recently seen are dropped.
const keep_thumbs = 600;

pub const Action = union(enum) {
    /// Absolute path of a RAW; only valid until the next call.
    open: []const u8,
    /// The same, to look at it on its own.
    look: []const u8,
    choose_folder,
    folder_menu: Rect,
    /// Stars clicked on an item.
    rate: struct { item: usize, rating: u8 },
    /// The context menu of an item, at the pointer.
    menu: usize,
};

pub const Filter = struct {
    min: u8 = 0,
    unrated: bool = false,

    pub fn passes(f: Filter, rating: u8) bool {
        return if (f.unrated) rating == 0 else rating >= f.min;
    }
    pub fn active(f: Filter) bool {
        return f.unrated or f.min > 0;
    }
};

/// What is known about one item, kept while its folder is shown.
const Tile = struct {
    state: enum { wanted, loading, ready, failed, offline } = .wanted,
    thumb: ?*Thumb = null,
    /// Drawn from the RAW by the editor's own renderer, not from its preview.
    real: bool = false,
    /// Place in the GPU's atlas.
    slot: ?u16 = null,
    used: u64 = 0,
    /// Selected in the grid, for doing something with several pictures.
    picked: bool = false,
};

/// A scrolling arrangement of folders and pictures.
const Area = struct {
    body: Rect = rect(0, 0, 0, 0),
    scroll: f32 = 0,
    columns: usize = columns,
    tile_w: f32 = 0,
    picture_h: f32 = 0,
    folders: usize = 0,
    /// Scroll to the item named `reveal` at the next opportunity.
    reveal: bool = false,

    fn fit(r: *Area, body: Rect, across: usize) void {
        r.body = body;
        r.columns = across;
        const n: f32 = @floatFromInt(across);
        r.tile_w = @floor((body.width() - 2 * pad - gap * (n - 1)) / n);
        r.picture_h = @floor(r.tile_w * 0.76);
    }
    fn folder(r: *const Area, i: usize) Rect {
        return rect(r.body.x0 + 4, r.body.y0 + 4 - r.scroll + folder_h * @as(f32, @floatFromInt(i)), r.body.width() - 8, folder_h);
    }
    fn picture(r: *const Area, i: usize) Rect {
        const below: f32 = if (r.folders > 0) r.folder(r.folders).y0 + 4 else r.body.y0 + pad - r.scroll;
        return rect(
            r.body.x0 + pad + (r.tile_w + gap) * @as(f32, @floatFromInt(i % r.columns)),
            below + (r.picture_h + caption_h + gap) * @as(f32, @floatFromInt(i / r.columns)),
            r.tile_w,
            r.picture_h + caption_h,
        );
    }
    fn show(r: *Area, item: Rect) void {
        if (item.y0 < r.body.y0) r.scroll -= r.body.y0 - item.y0 + gap;
        if (item.y1 > r.body.y1) r.scroll += item.y1 - r.body.y1 + gap;
    }
    /// Follow the scroll wheel, within `pictures` and the folders.
    fn wheel(r: *Area, u: *const Ui, pictures: usize) void {
        if (u.hovering(r.body)) r.scroll -= u.in.scroll.y;
        const end = r.height(pictures);
        r.scroll = std.math.clamp(r.scroll, 0, @max(0, end - r.body.height()));
    }
    pub fn height(r: *const Area, pictures: usize) f32 {
        const last = if (pictures > 0) r.picture(pictures - 1) else if (r.folders > 0) r.folder(r.folders - 1) else return 0;
        return last.y1 + r.scroll + pad - r.body.y0;
    }
    fn bar(r: *const Area, u: *Ui, pictures: usize) void {
        const all = r.height(pictures);
        const h = r.body.height();
        if (all <= h) return;
        const size = @max(24, h * h / all);
        u.box(rect(r.body.x1 - 6, r.body.y0 + (h - size) * r.scroll / (all - h), 3, size), theme.line, 1.5);
    }
};

const Job = struct {
    thread: std.Thread,
    browser: *Browser,
    path: [:0]u8,
    stamp: thumbnail.Stamp,
    thumb: *Thumb,
    /// Draw it with the editor's renderer, which takes much longer.
    real: bool,
    generation: usize,
    /// It was in the cache, which only holds real ones.
    cached: bool = false,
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
    /// What is being searched for in all folders of the library. Empty while a
    /// folder is shown.
    query: []u8 = &.{},
    library: Library,
    /// The library has been looked through since the search began. What is
    /// found then stays, even if it is changed so that it no longer fits.
    settled: bool = false,
    tiles: []Tile = &.{},
    /// Items in `listing` before the first picture.
    folders: usize = 0,
    filter: Filter = .{},
    /// The pictures that pass the filter.
    visible: std.ArrayList(usize) = .empty,
    /// The current picture: the one that is open, or was last.
    selected: []u8 = &.{},
    /// Where a range selection starts.
    anchor: usize = 0,
    /// Path of the open document. Its thumbnail is drawn live.
    live: []u8 = &.{},
    /// The look of pictures without saved edits.
    first: ?*Start = null,
    /// Counts changes to that, to tell which thumbnails are out of date.
    generation: usize = 0,
    reveal: []u8 = &.{},
    side: Area = .{},
    grid: Area = .{},
    /// Preferred width of a picture in the grid.
    cell: f32 = 210,
    /// Replace previews with real renderings.
    refine: bool = false,

    scanner: ?std.Thread = null,
    scanned: std.atomic.Value(bool) = .init(false),
    scan_path: []u8 = &.{},
    /// Pictures to read instead of a folder.
    scan_found: ?std.heap.ArenaAllocator = null,
    scan_paths: []const []const u8 = &.{},
    /// Counts what is shown, to tell which scans are for something else.
    place: usize = 0,
    scan_place: usize = 0,
    scan_result: ?*Listing = null,
    scan_again: bool = false,
    /// Ratings changed after the scan read them.
    scan_outdated: bool = false,
    jobs: [4]?*Job = @splat(null),

    /// Which item each atlas slot holds, and the frame it was last drawn in.
    /// `other` is the key of a picture that isn't a tile, or 0.
    slots: [c.FC_THUMB_SLOTS]struct { tile: ?usize = null, other: u64 = 0, used: u64 = 0 } = @splat(.{}),
    frame: u64 = 1,

    pub fn deinit(b: *Browser) void {
        if (b.scanner) |t| t.join();
        if (b.scan_result) |l| l.destroy();
        if (b.scan_found) |*a| a.deinit();
        b.library.deinit();
        for (&b.jobs) |*slot| if (slot.*) |j| b.finish(j);
        b.clearTiles();
        if (b.listing) |l| l.destroy();
        for ([_][]u8{ b.folder, b.title, b.selected, b.reveal, b.scan_path, b.live, b.query }) |s| b.gpa.free(s);
        b.visible.deinit(b.gpa);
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
        b.side.reveal = item.len > 0;
        b.grid.reveal = item.len > 0;
        const searched = b.query.len > 0;
        b.assign(&b.query, "");
        if (searched or !std.mem.eql(u8, folder, b.folder)) {
            b.assign(&b.folder, folder);
            b.assign(&b.title, "");
            if (b.gpa.dupeSentinel(u8, std.fs.path.basename(folder), 0)) |z| {
                defer b.gpa.free(z);
                var buf: [1024]u8 = undefined;
                c.fc_display_name(z.ptr, &buf, buf.len);
                const name = std.mem.sliceTo(&buf, 0);
                b.assign(&b.title, if (name.len > 0) name else "/");
            } else |_| {}
            b.leave();
            if (b.gpa.dupeSentinel(u8, folder, 0)) |z| {
                defer b.gpa.free(z);
                c.fc_watch_folder(z.ptr);
                c.fc_set_setting("folder", z.ptr);
            } else |_| {}
            b.refresh();
        }
    }

    /// Forget what is shown, for something else.
    fn leave(b: *Browser) void {
        b.clearTiles();
        if (b.listing) |l| l.destroy();
        b.listing = null;
        b.applyFilter();
        b.side.scroll = 0;
        b.grid.scroll = 0;
        b.place += 1;
    }

    /// Show the pictures of the library that have all these words, or the folder
    /// again without any.
    pub fn search(b: *Browser, text: []const u8) void {
        const wanted = b.gpa.dupe(u8, std.mem.trim(u8, text, " \t\r\n")) catch return;
        defer b.gpa.free(wanted);
        if (wanted.len == 0) return b.endSearch();
        b.assign(&b.query, wanted);
        b.settled = false;
        b.leave();
        b.library.refresh();
        b.refresh();
    }

    pub fn endSearch(b: *Browser) void {
        if (b.query.len == 0) return;
        const folder = b.gpa.dupe(u8, b.folder) catch return;
        defer b.gpa.free(folder);
        const name = b.gpa.dupe(u8, std.fs.path.basename(b.selected)) catch return;
        defer b.gpa.free(name);
        b.assign(&b.selected, name);
        if (folder.len > 0) return b.go(folder, name);
        b.assign(&b.query, "");
        b.leave();
    }

    /// Follow a file that is being opened, wherever it was opened from.
    pub fn select(b: *Browser, path: []const u8) void {
        const folder = std.fs.path.dirname(path) orelse return;
        if (!std.fs.path.isAbsolute(path)) return;
        if (b.query.len > 0) if (b.indexOf(path)) |i| {
            b.assign(&b.selected, b.listing.?.items[i].name);
            b.assign(&b.reveal, b.selected);
            b.side.reveal = true;
            b.grid.reveal = true;
            return;
        };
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

    /// Which document is open, or "".
    pub fn setLive(b: *Browser, path: []const u8) void {
        b.assign(&b.live, path);
    }

    /// The visible picture to go to when those at `paths` are gone.
    pub fn survivor(b: *const Browser, paths: []const [:0]u8) ?usize {
        const from = b.current() orelse return null;
        var best: ?usize = null;
        outer: for (b.visible.items) |i| {
            for (paths) |p| if (b.indexOf(p) == i) continue :outer;
            best = i;
            if (i > from) break;
        }
        return best;
    }

    fn up(b: *Browser) void {
        if (b.query.len > 0) return b.endSearch();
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

    /// Make an item of the listing current, without opening it.
    pub fn setCurrent(b: *Browser, i: usize) void {
        var buf: [4096]u8 = undefined;
        b.select(b.pathOf(i, &buf) orelse return);
    }

    pub fn pathOf(b: *const Browser, i: usize, buf: []u8) ?[:0]const u8 {
        const l = b.listing orelse return null;
        return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ if (l.path.len == 1) "" else l.path, l.items[i].name }, 0) catch null;
    }

    /// The item with this path, if it is among those shown.
    pub fn indexOf(b: *const Browser, path: []const u8) ?usize {
        return (b.listing orelse return null).at(path);
    }

    pub fn current(b: *const Browser) ?usize {
        return (b.listing orelse return null).find(b.selected);
    }

    /// The visible picture `by` places from the current one, which need not be
    /// visible itself.
    pub fn neighbour(b: *const Browser, by: isize) ?usize {
        const from = b.current() orelse return if (b.visible.items.len > 0) b.visible.items[0] else null;
        var at: isize = 0;
        for (b.visible.items) |i| at += @intFromBool(i < from);
        const here = at < b.visible.items.len and b.visible.items[@intCast(at)] == from;
        const to = at + by - @as(isize, if (!here and by > 0) 1 else 0);
        if (to < 0 or to >= b.visible.items.len) return null;
        return b.visible.items[@intCast(to)];
    }

    // ---- choosing

    pub fn isVisible(b: *const Browser, i: usize) bool {
        return std.mem.findScalar(usize, b.visible.items, i) != null;
    }

    pub fn setFilter(b: *Browser, f: Filter) void {
        b.filter = f;
        b.applyFilter();
        b.assign(&b.reveal, b.selected);
        b.side.reveal = true;
        b.grid.reveal = true;
    }

    pub fn applyFilter(b: *Browser) void {
        b.visible.clearRetainingCapacity();
        b.folders = 0;
        const l = b.listing orelse return;
        for (l.items, b.tiles, 0..) |item, *tile, i| {
            if (item.folder) {
                b.folders += 1;
                continue;
            }
            if (b.filter.passes(item.rating)) b.visible.append(b.gpa, i) catch return else tile.picked = false;
        }
    }

    pub fn picked(b: *const Browser) usize {
        var n: usize = 0;
        for (b.tiles) |t| n += @intFromBool(t.picked);
        return n;
    }
    pub fn pickNone(b: *Browser) void {
        for (b.tiles) |*t| t.picked = false;
    }
    pub fn pickAll(b: *Browser) void {
        for (b.visible.items) |i| b.tiles[i].picked = true;
    }
    fn pickRange(b: *Browser, to: usize) void {
        for (b.visible.items) |i| b.tiles[i].picked = i >= @min(b.anchor, to) and i <= @max(b.anchor, to);
    }

    /// Move through the grid with the arrow keys.
    pub fn move(b: *Browser, by: isize, extend: bool) void {
        if (b.picked() == 0) b.anchor = b.current() orelse 0;
        const to = b.neighbour(by) orelse return;
        if (extend) b.pickRange(to) else b.pickNone();
        if (!extend) b.anchor = to;
        b.setCurrent(to);
    }

    /// The pictures that a command in the grid applies to: those picked, or
    /// else the current one.
    pub fn isTarget(b: *const Browser, i: usize, any_picked: bool) bool {
        return if (any_picked) b.tiles[i].picked else std.mem.eql(u8, b.listing.?.items[i].name, b.selected) and b.isVisible(i);
    }

    /// Note a rating or reject flag that has been written to disk.
    pub fn noteMark(b: *Browser, i: usize, mark: sidecar.Mark) void {
        switch (mark) {
            .rating => |n| b.listing.?.items[i].rating = n,
            .rejected => |yes| b.listing.?.items[i].rejected = yes,
        }
        b.listing.?.items[i].sidecar = true;
        b.scan_outdated = b.scanner != null;
    }

    // ---- reading

    /// Read the folder again; its contents may have changed.
    pub fn refresh(b: *Browser) void {
        if (b.folder.len == 0 and b.query.len == 0) return;
        if (b.scanner != null) {
            b.scan_again = true;
            return;
        }
        if (b.scan_found) |*a| a.deinit();
        b.scan_found = null;
        if (b.query.len > 0) {
            b.scan_found = .init(b.gpa);
            b.scan_paths = b.matches(b.scan_found.?.allocator()) catch return;
            if (!b.library.busy()) b.settled = true;
        }
        b.assign(&b.scan_path, b.folder);
        b.scan_place = b.place;
        b.scanned.store(false, .release);
        b.scanner = std.Thread.spawn(.{}, scan, .{b}) catch return;
    }

    fn scan(b: *Browser) void {
        b.scan_result = (if (b.scan_found != null) Listing.of(b.gpa, b.io, b.scan_paths) else Listing.read(b.gpa, b.io, b.scan_path)) catch null;
        b.scanned.store(true, .release);
        c.fc_wake();
    }

    /// The paths to show for the search.
    fn matches(b: *const Browser, arena: std.mem.Allocator) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        if (b.library.index) |x| try out.appendSlice(arena, try x.search(arena, b.query));
        const l = b.listing orelse return out.items;
        if (!b.settled) return out.items;
        var known: std.StringHashMapUnmanaged(void) = .empty;
        for (out.items) |path| try known.put(arena, path, {});
        for (l.items) |item| {
            const path = try std.fmt.allocPrint(arena, "/{s}", .{item.name});
            if (!known.contains(path)) try out.append(arena, path);
        }
        return out.items;
    }

    /// Files may have changed while the app was away.
    pub fn lookAgain(b: *Browser) void {
        if (b.query.len > 0) b.library.refresh();
        b.refresh();
    }

    pub fn busy(b: *const Browser) bool {
        if (b.scanner != null or b.library.busy()) return true;
        for (b.jobs) |j| if (j != null) return true;
        return false;
    }

    /// Adopt finished work.
    pub fn poll(b: *Browser) void {
        for (&b.jobs) |*slot| if (slot.*) |j| if (j.done.load(.acquire)) {
            b.finish(j);
            slot.* = null;
        };
        if (b.library.poll() and b.query.len > 0) b.refresh();
        if (b.scanner == null or !b.scanned.load(.acquire)) return;
        b.scanner.?.join();
        b.scanner = null;
        if (b.scan_result) |l| {
            b.scan_result = null;
            if (!b.scan_outdated and b.scan_place == b.place) b.adopt(l) else l.destroy();
        }
        if (b.scan_again or b.scan_outdated) {
            b.scan_outdated = false;
            b.scan_again = false;
            b.refresh();
        }
    }

    fn adopt(b: *Browser, l: *Listing) void {
        const tiles = b.gpa.alloc(Tile, l.items.len) catch return l.destroy();
        @memset(tiles, .{});
        if (b.listing) |old| {
            // Keep what is known about files that are still the same.
            for (old.items, b.tiles) |item, *tile| {
                const i = l.find(item.name) orelse continue;
                tiles[i].picked = tile.picked;
                if (tile.thumb == null or !b.isLive(old, item.name) and !std.meta.eql(item.stamp, l.items[i].stamp)) continue;
                tiles[i] = .{ .state = .ready, .thumb = tile.thumb, .real = tile.real, .used = tile.used, .picked = tile.picked };
                tile.thumb = null;
            }
            b.clearTiles();
            old.destroy();
        }
        b.listing = l;
        b.tiles = tiles;
        b.applyFilter();
        // Pictures have moved if files came or went above them.
        b.anchor = @min(b.anchor, l.items.len);
    }

    fn isLive(b: *const Browser, l: *const Listing, name: []const u8) bool {
        if (l.found) return b.live.len > 0 and std.mem.eql(u8, b.live[1..], name);
        return std.mem.eql(u8, std.fs.path.basename(b.live), name) and std.mem.eql(u8, std.fs.path.dirname(b.live) orelse "", l.path);
    }

    fn clearTiles(b: *Browser) void {
        for (b.tiles) |t| if (t.thumb) |p| b.gpa.destroy(p);
        b.gpa.free(b.tiles);
        b.tiles = &.{};
        for (&b.slots) |*s| s.tile = null;
    }

    fn start(b: *Browser, i: usize, real: bool) void {
        var free: ?*?*Job = null;
        for (&b.jobs) |*s| {
            // One at a time: each uses every core and a few hundred megabytes.
            if (s.*) |j| if (real and j.real) return;
            if (s.* == null) free = s;
        }
        const slot = free orelse return;
        const j = b.gpa.create(Job) catch return;
        var buf: [4096]u8 = undefined;
        const path = b.pathOf(i, &buf) orelse return b.gpa.destroy(j);
        j.* = .{ .thread = undefined, .browser = b, .path = undefined, .stamp = b.listing.?.items[i].stamp, .thumb = undefined, .real = real, .generation = b.generation };
        j.thumb = b.gpa.create(Thumb) catch return b.gpa.destroy(j);
        j.path = b.gpa.dupeSentinel(u8, path, 0) catch {
            b.gpa.destroy(j.thumb);
            return b.gpa.destroy(j);
        };
        j.thread = std.Thread.spawn(.{}, load, .{j}) catch {
            b.gpa.free(j.path);
            b.gpa.destroy(j.thumb);
            return b.gpa.destroy(j);
        };
        slot.* = j;
        if (!real) b.tiles[i].state = .loading;
    }

    fn load(j: *Job) void {
        j.result = if (j.real) render(j) else preview(j);
        j.done.store(true, .release);
        c.fc_wake();
    }

    /// Pictures without saved edits look different from now on.
    pub fn startChanged(b: *Browser) void {
        b.generation += 1;
        const l = b.listing orelse return;
        for (b.tiles, l.items) |*t, item| if (!item.folder and item.stamp.edits == 0 and !b.isLive(l, item.name)) {
            b.release(t);
            if (t.thumb) |thumb| b.gpa.destroy(thumb);
            t.* = .{ .picked = t.picked };
        };
    }

    /// Without saved edits the rendering depends on the lens profiles and the
    /// default preset instead.
    /// Slow while those are being indexed.
    pub fn cacheStamp(b: *const Browser, stamp: thumbnail.Stamp) thumbnail.Stamp {
        var s = stamp;
        if (s.edits == 0) if (b.first) |f| {
            s.edits = f.stamp();
        };
        return s;
    }

    fn preview(j: *Job) @FieldType(Tile, "state") {
        const b = j.browser;
        if (thumbnail.fetch(b.gpa, b.io, b.cache, j.path, b.cacheStamp(j.stamp), j.thumb)) {
            j.cached = true;
            return .ready;
        }
        // Reading a file that is only in the cloud would download all of it.
        var offline = false;
        var modified: i64 = 0;
        var size: u64 = 0;
        if (!c.fc_file_info(j.path.ptr, &modified, &size, &offline)) return .failed;
        if (offline) return .offline;
        thumbnail.fromPreview(b.gpa, b.io, j.path, b.first, j.thumb) catch return .failed;
        return .ready;
    }

    fn render(j: *Job) @FieldType(Tile, "state") {
        const b = j.browser;
        var err: [256]u8 = undefined;
        // Before opening it, as the default preset may change meanwhile.
        const stamp = b.cacheStamp(j.stamp);
        const d = Document.open(b.gpa, b.io, j.path, b.first, &err) catch return .failed;
        defer d.close();
        if (modes.of(d.edit.medium).channels == .three) d.drawColors(&d.edit, false, .srgb) catch return .failed;
        thumbnail.fromDocument(b.gpa, j.thumb, d, null) catch return .failed;
        thumbnail.store(b.gpa, b.io, b.cache, j.path, stamp, j.thumb) catch {}; // only a cache
        return .ready;
    }

    fn finish(b: *Browser, j: *Job) void {
        j.thread.join();
        defer {
            b.gpa.free(j.path);
            b.gpa.destroy(j);
        }
        if (b.indexOf(j.path)) |i| {
            const tile = &b.tiles[i];
            const valid = j.stamp.edits != 0 or j.generation == b.generation;
            // The listing may have been read again, or the file opened, since.
            if (valid and !tile.real and std.meta.eql(j.stamp, b.listing.?.items[i].stamp)) {
                if (j.result == .ready) {
                    if (tile.thumb) |old| b.gpa.destroy(old);
                    b.release(tile);
                    tile.* = .{ .state = .ready, .thumb = j.thumb, .real = j.real or j.cached, .used = b.frame, .picked = tile.picked };
                    return;
                }
                // Without a preview there is still the RAW, and the reverse.
                if (tile.thumb == null) tile.state = j.result;
                if (j.real) tile.real = true;
            } else if (tile.state == .loading) tile.state = .wanted;
        }
        b.gpa.destroy(j.thumb);
    }

    fn release(b: *Browser, tile: *Tile) void {
        if (tile.slot) |s| b.slots[s].tile = null;
        tile.slot = null;
    }

    /// Forget the thumbnails that have gone unseen the longest.
    fn trim(b: *Browser) void {
        var n: usize = 0;
        for (b.tiles) |t| n += @intFromBool(t.thumb != null);
        while (n > keep_thumbs) : (n -= 1) {
            var oldest: ?*Tile = null;
            for (b.tiles) |*t| if (t.thumb != null and t.used + 1 < b.frame and (oldest == null or t.used < oldest.?.used)) {
                oldest = t;
            };
            const t = oldest orelse return;
            b.release(t);
            b.gpa.destroy(t.thumb.?);
            t.* = .{ .picked = t.picked };
        }
    }

    /// Replace a thumbnail with one drawn from the open document.
    pub fn update(b: *Browser, path: []const u8, t: *const Thumb) void {
        const i = b.indexOf(path) orelse return;
        const tile = &b.tiles[i];
        if (tile.thumb == null) tile.thumb = b.gpa.create(Thumb) catch return;
        tile.thumb.?.* = t.*;
        tile.state = .ready;
        tile.real = true;
        b.release(tile);
    }

    /// The grid's thumbnail of a picture in this folder, in the atlas to draw,
    /// once it has one.
    pub fn thumbOf(b: *Browser, path: []const u8) ?struct { slot: usize, thumb: *const Thumb } {
        const i = b.indexOf(path) orelse return null;
        // Out of sight in the pane, or with the pane hidden: make one.
        if (b.tiles[i].state == .wanted) b.start(i, false);
        if (b.tiles[i].state != .ready) return null;
        const slot = b.upload(i) orelse return null;
        return .{ .slot = slot, .thumb = b.tiles[i].thumb.? };
    }

    /// Whether there is a tile that `update` would change.
    pub fn has(b: *const Browser, path: []const u8) bool {
        return b.indexOf(path) != null;
    }

    // ---- drawing

    /// Keeps the named item in view, once it is known where things are.
    fn settle(b: *Browser, area: *Area) void {
        if (!area.reveal) return;
        const i = b.listing.?.find(b.reveal) orelse return;
        area.reveal = false;
        if (i < b.folders) {
            if (i < area.folders) area.show(area.folder(i));
        } else if (std.mem.findScalar(usize, b.visible.items, i)) |at| area.show(area.picture(at));
    }

    /// Call once for each layout, before the panes.
    pub fn tick(b: *Browser) void {
        b.frame += 1;
        b.trim();
    }

    /// What the pane on the left does with pictures.
    pub const Pictures = enum {
        /// None: the grid next to it has them.
        none,
        /// Clicking one opens it.
        open,
        /// Clicking one selects it, as in the grid, to print.
        pick,
    };

    /// The selected picture, while its file is being read.
    pub const Opening = struct {
        text: []const u8,
        /// Null if it can't be told.
        share: ?f32,
        /// For what moves meanwhile, from 0 to 1 over and over.
        phase: f32,
    };

    /// The pane on the left.
    pub fn pane(b: *Browser, u: *Ui, r: Rect, mode: Pictures, opening: ?Opening) ?Action {
        const pictures = mode != .none;
        u.box(r, theme.panel, 0);
        u.box(.{ .x0 = r.x1 - 1, .x1 = r.x1, .y0 = r.y0, .y1 = r.y1 }, theme.line, 0);
        var action: ?Action = null;

        if (b.folder.len == 0 and b.query.len == 0) {
            u.label(rect(r.x0, r.y0 + 60, width, 20), "Pick a folder to browse", .body, theme.dim, .center);
            return if (u.button(rect(r.x0 + width / 2 - 64, r.y0 + 90, 128, 26), "Choose Folder…", .{})) .choose_folder else null;
        }

        const back = rect(r.x0 + pad, r.y0 + 8, 24, 24);
        const can_go_up = b.query.len > 0 or std.fs.path.dirname(b.folder) != null;
        const searched = b.query.len > 0;
        u.called(back, if (searched) "Back to the folder" else "Folder above");
        const go_up = u.button(back, "", .{ .enabled = can_go_up });
        const m = back.center();
        const ink = if (can_go_up) theme.text else theme.faint;
        u.line(.{ .x = m.x + 2, .y = m.y - 4 }, .{ .x = m.x - 2, .y = m.y }, ink, 1.5);
        u.line(.{ .x = m.x - 2, .y = m.y }, .{ .x = m.x + 2, .y = m.y + 4 }, ink, 1.5);
        const name = rect(back.x1 + 6, back.y0, width - 2 * pad - 31, 24);
        var short: [1100]u8 = undefined;
        var title: [1110]u8 = undefined;
        const text = std.fmt.bufPrint(&title, "{s} ▾", .{u.shortened(&short, .body, if (searched) b.query else b.title, name.width() - 30)}) catch "▾";
        u.called(name, "Folder");
        if (u.button(name, text, .{})) action = .{ .folder_menu = name };

        const y = r.y0 + header_h + filter_h / 2 - 3;
        if (u.stars(r.x0 + pad + 1, y, 13, b.filter.min, ui_mod.id("filter"), true)) |n| b.setFilter(.{ .min = n });
        u.label(rect(r.x0 + pad + 82, y - 10, 60, 20), if (b.filter.min == 0) "any" else if (b.filter.min == 5) "only" else "and up", .body, theme.dim, .left);
        if (u.button(rect(r.x1 - pad - 63, y - 10, 62, 20), "Unrated", .{ .on = b.filter.unrated })) b.setFilter(.{ .unrated = !b.filter.unrated });

        const area = &b.side;
        area.fit(.{ .x0 = r.x0, .x1 = r.x1 - 1, .y0 = r.y0 + header_h + filter_h, .y1 = r.y1 }, columns);
        area.folders = b.folders;
        u.box(rect(r.x0, area.body.y0 - 1, width - 1, 1), theme.line, 0);

        const l = b.listing orelse {
            if (go_up) b.up();
            return action;
        };
        const shown = if (pictures) b.visible.items else &.{};
        if (shown.len == 0 and (pictures or l.failed or b.folders == 0)) {
            const why = if (searched and l.items.len > 0 and !pictures) "Pictures from the library" else if (l.failed) "This folder can’t be opened" else if (!pictures and !searched) "No folders inside" else b.emptyText();
            u.label(rect(r.x0, area.folder(b.folders).y0 + 16, width, 20), why, .body, theme.dim, .center);
        }

        u.clip = area.body;
        b.settle(area);
        area.wheel(u, shown.len);
        var enter: ?usize = null;
        for (l.items[0..b.folders], 0..) |item, i| {
            const f = area.folder(i);
            if (f.y1 < area.body.y0 or f.y0 > area.body.y1) continue;
            const who = ui_mod.id(item.name) ^ ui_mod.id("browser");
            u.note(.{ .kind = .folder, .name = item.name, .at = f });
            _ = u.grab(f, who);
            const hot = u.hot(f, who);
            if (hot) u.box(f, theme.control, 4);
            folderIcon(u, f.x0 + 8, (f.y0 + f.y1) / 2, if (hot) theme.text else theme.dim);
            u.label(.{ .x0 = f.x0 + 30, .x1 = f.x1, .y0 = f.y0, .y1 = f.y1 }, u.shortened(&short, .body, item.label, f.width() - 36), .body, theme.text, .left);
            if (hot and u.active == who and u.in.released) enter = i;
            if (hot and u.in.menu) action = .{ .menu = i };
        }
        for (shown, 0..) |i, at| {
            const place = area.picture(at);
            if (place.y1 < area.body.y0 or place.y0 > area.body.y1) continue;
            const who = tileId(l.items[i]);
            if (b.drawTile(u, i, place, area.picture_h, false, mode == .pick, opening)) |n| action = .{ .rate = .{ .item = i, .rating = n } };
            if (mode == .pick) {
                if (u.hot(place, who) and u.in.menu) {
                    if (!b.tiles[i].picked) b.pickOnly(i) else b.setCurrent(i);
                    action = .{ .menu = i };
                }
                if (!u.grab(place, who)) continue;
                // Choosing what to print: a click takes that picture alone.
                if (u.in.shift or u.in.cmd) b.click(i, u.in.shift, u.in.cmd) else b.pickOnly(i);
                continue;
            }
            _ = u.grab(place, who);
            if (u.hot(place, who) and u.active == who and u.in.released) {
                if (b.arenaPath(i)) |path| action = .{ .open = path };
            }
            if (u.hot(place, who) and u.in.menu) action = .{ .menu = i };
        }
        // Beside the pictures: none chosen, which prints them all on a sheet.
        if (mode == .pick and u.grab(area.body, ui_mod.id("pick none"))) b.pickNone();
        b.ahead(area, shown);
        u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };
        area.bar(u, shown.len);

        // These replace the listing, so they come last.
        if (go_up) b.up() else if (enter) |i| {
            var buf: [4096]u8 = undefined;
            if (b.pathOf(i, &buf)) |path| b.go(path, "");
        }
        return action;
    }

    /// The culling page: every picture that passes the filter.
    pub fn gridPane(b: *Browser, u: *Ui, r: Rect) ?Action {
        u.box(r, theme.viewer, 0);
        var action: ?Action = null;
        const area = &b.grid;
        if (u.hovering(r) and u.in.magnify != 0) b.resizeCells(1 + u.in.magnify);
        area.fit(r, @intFromFloat(@max(1, @floor((r.width() - 2 * pad + gap) / (b.cell + gap)))));
        const l = b.listing orelse {
            if (b.folder.len == 0 and b.query.len == 0) {
                const m = r.center();
                u.label(rect(r.x0, m.y - 40, r.width(), 24), "Pick a folder to browse", .title, theme.text, .center);
                if (u.button(rect(m.x - 64, m.y, 128, 28), "Choose Folder…", .{})) action = .choose_folder;
            }
            return action;
        };
        const shown = b.visible.items;
        if (shown.len == 0) u.label(rect(r.x0, r.center().y - 20, r.width(), 30), if (l.failed) "This folder can’t be opened" else b.emptyText(), .title, theme.dim, .center);

        u.clip = area.body;
        b.settle(area);
        area.wheel(u, shown.len);
        for (shown, 0..) |i, at| {
            const place = area.picture(at);
            if (place.y1 < area.body.y0 or place.y0 > area.body.y1) continue;
            const who = tileId(l.items[i]);
            if (b.drawTile(u, i, place, area.picture_h, true, true, null)) |n| action = .{ .rate = .{ .item = i, .rating = n } };
            if (u.hot(place, who) and u.in.menu) {
                // One that is selected stands for all of them.
                if (!b.tiles[i].picked) b.click(i, false, false) else b.setCurrent(i);
                action = .{ .menu = i };
            }
            if (!u.grab(place, who)) continue;
            if (u.in.clicks >= 2) {
                b.pickNone();
                if (b.arenaPath(i)) |path| action = .{ .look = path };
            } else b.click(i, u.in.shift, u.in.cmd);
        }
        // A click beside the pictures clears the selection.
        if (u.grab(r, ui_mod.id("grid"))) b.pickNone();
        b.ahead(area, shown);
        u.clip = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 };
        area.bar(u, shown.len);
        return action;
    }

    /// Select this picture and no other.
    fn pickOnly(b: *Browser, i: usize) void {
        b.pickNone();
        b.tiles[i].picked = true;
        b.anchor = i;
        b.setCurrent(i);
    }

    fn click(b: *Browser, i: usize, shift: bool, cmd: bool) void {
        if (shift) {
            if (b.picked() == 0) b.anchor = b.current() orelse i;
            b.pickRange(i);
        } else if (cmd) {
            // The current picture counts as selected until something else is.
            if (b.picked() == 0) if (b.current()) |now| if (now != i and b.isVisible(now)) {
                b.tiles[now].picked = true;
            };
            b.tiles[i].picked = !b.tiles[i].picked;
            b.anchor = i;
        } else {
            b.pickNone();
            b.anchor = i;
        }
        b.setCurrent(i);
    }

    pub fn resizeCells(b: *Browser, by: f32) void {
        b.cell = std.math.clamp(b.cell * by, 120, 480);
        b.assign(&b.reveal, b.selected);
        b.grid.reveal = true;
    }

    fn emptyText(b: *const Browser) []const u8 {
        for (b.listing.?.items) |item| if (!item.folder) return "Nothing with this rating";
        if (b.query.len > 0) return if (b.library.busy()) "Searching…" else "Nothing found";
        return "No RAW files here";
    }

    fn arenaPath(b: *Browser, i: usize) ?[]const u8 {
        var buf: [4096]u8 = undefined;
        return b.listing.?.arena.allocator().dupe(u8, b.pathOf(i, &buf) orelse return null) catch null;
    }

    fn tileId(item: Item) ui_mod.Id {
        return ui_mod.id(item.name) ^ ui_mod.id("browser");
    }

    /// Start work on what is in view, then on a screenful either side, so that
    /// scrolling finds it ready.
    fn ahead(b: *Browser, area: *const Area, shown: []const usize) void {
        for ([_]f32{ 0, 1 }) |screens| {
            const more = area.body.height() * screens;
            for (shown, 0..) |i, at| {
                const place = area.picture(at);
                if (place.y1 < area.body.y0 - more or place.y0 > area.body.y1 + more) continue;
                const t = &b.tiles[i];
                if (t.state == .wanted) b.start(i, false);
            }
        }
        if (!b.refine) return;
        for ([_]f32{ 0, 1 }) |screens| {
            const more = area.body.height() * screens;
            for (shown, 0..) |i, at| {
                const place = area.picture(at);
                if (place.y1 < area.body.y0 - more or place.y0 > area.body.y1 + more) continue;
                const t = &b.tiles[i];
                if (!t.real and (t.state == .ready or t.state == .failed)) return b.start(i, true);
            }
        }
    }

    fn folderIcon(u: *Ui, x: f32, y: f32, color: ui_mod.Color) void {
        u.box(rect(x, y - 6, 6, 4), color, 1);
        u.box(rect(x, y - 4, 14, 10), color, 1.5);
    }

    /// Returns a rating if one was clicked.
    /// `marks`: show which are selected.
    fn drawTile(b: *Browser, u: *Ui, i: usize, r: Rect, picture_h: f32, in_grid: bool, marks: bool, opening: ?Opening) ?u8 {
        const item = b.listing.?.items[i];
        const tile = &b.tiles[i];
        const hot = u.hot(r, tileId(item));
        const now = std.mem.eql(u8, item.name, b.selected);
        u.note(.{ .kind = .picture, .name = item.name, .at = r, .text = if (item.rejected) "rejected" else if (item.stamp.edits != 0) "edited" else "", .on = if (marks) tile.picked else now });
        const frame = rect(r.x0, r.y0, r.width(), picture_h);
        const marked = marks and tile.picked;
        u.box(if (marked) r else frame, if (marked) theme.line else if (hot) theme.control else theme.well, 4);
        const margin: f32 = if (in_grid) 16 else 8;
        if (b.upload(i)) |slot| {
            const t = tile.thumb.?;
            const w: f32 = @floatFromInt(t.w);
            const h: f32 = @floatFromInt(t.h);
            const k = @min((frame.width() - margin) / w, (frame.height() - margin) / h);
            const m = frame.center();
            drawSlot(u, rect(m.x - w * k / 2, m.y - h * k / 2, w * k, h * k), slot, t);
        } else u.label(frame, switch (tile.state) {
            .failed => "No preview",
            .offline => "In the cloud",
            else => "",
        }, .body, theme.faint, .center);
        if (item.rejected) {
            u.box(frame, .{ 0, 0, 0, 0.6 }, 4);
            const m: geo.Vec = .{ .x = frame.x0 + 14, .y = frame.y0 + 14 };
            u.box(rect(m.x - 9, m.y - 9, 18, 18), .{ 0, 0, 0, 0.65 }, 4);
            u.line(.{ .x = m.x - 4, .y = m.y - 4 }, .{ .x = m.x + 4, .y = m.y + 4 }, theme.text, 2);
            u.line(.{ .x = m.x - 4, .y = m.y + 4 }, .{ .x = m.x + 4, .y = m.y - 4 }, theme.text, 2);
        }
        if (opening) |o| if (now) {
            u.box(frame, .{ 0, 0, 0, 0.55 }, 4);
            u.label(frame, o.text, .body, theme.text, .center);
            u.progress(rect(frame.x0 + 8, frame.y1 - 11, frame.width() - 16, 3), o.share, o.phase);
        };
        if (item.versions > 1) {
            var number: [16]u8 = undefined;
            const text = std.fmt.bufPrint(&number, "v{d}", .{item.version}) catch "";
            const w = u.textWidth(.body, text) + 10;
            const chip = rect(frame.x1 - w - 4, frame.y1 - 20, w, 16);
            u.box(chip, .{ 0, 0, 0, 0.65 }, 4);
            u.label(chip, text, .body, theme.text, .center);
        }
        // Choosing what to print, the selection is what counts.
        if (now and (!marks or in_grid or marked)) u.border(if (marked) r else frame, theme.accent, 4, if (in_grid) 2 else 1.5);
        var buf: [1100]u8 = undefined;
        const name = rect(r.x0, frame.y1 + 2, r.width(), 16);
        // The same name may be in several folders.
        var both: [1100]u8 = undefined;
        const full = if (in_grid and b.listing.?.found)
            std.fmt.bufPrint(&both, "{s} · {s}", .{ item.label, item.home }) catch item.label
        else
            item.label;
        const label = u.shortened(&buf, .body, full, r.width() - 12);
        u.label(name, label, .body, if (now or marked) theme.text else theme.dim, .center);
        // Has saved edits.
        if (item.stamp.edits != 0) u.box(rect(@min(r.x1 - 4, name.center().x + u.textWidth(.body, label) / 2 + 4), name.center().y - 2, 4, 4), theme.accent, 2);
        return u.stars(name.center().x - Ui.stars_width(star_size) / 2, name.y1 + 6, star_size, item.rating, tileId(item) ^ ui_mod.id("stars"), hot);
    }

    /// The atlas slot with a picture that isn't one of the tiles, uploaded if it
    /// isn't there. `key` is never 0, and another picture gets another key.
    /// Null while every slot is in use for this frame.
    pub fn uploadOther(b: *Browser, key: u64, t: *const Thumb) ?usize {
        for (&b.slots, 0..) |*s, k| if (s.other == key) {
            s.used = b.frame;
            return k;
        };
        const oldest = b.oldestSlot() orelse return null;
        c.fc_upload_thumbnail(@intCast(oldest), &t.pixels, t.w, t.h, &toning.Table.of(t.toning).palette()[0], t.colors());
        b.slots[oldest] = .{ .other = key, .used = b.frame };
        return oldest;
    }

    fn oldestSlot(b: *const Browser) ?usize {
        var oldest: usize = 0;
        for (b.slots, 0..) |s, k| {
            if (s.used < b.slots[oldest].used) oldest = k;
        }
        return if (b.slots[oldest].used == b.frame) null else oldest;
    }

    /// The atlas slot with this tile's picture, or null if it has none yet.
    fn upload(b: *Browser, i: usize) ?usize {
        const tile = &b.tiles[i];
        tile.used = b.frame;
        const t = tile.thumb orelse return null;
        if (tile.slot) |s| if (b.slots[s].tile == i) {
            b.slots[s].used = b.frame;
            return s;
        };
        const oldest = b.oldestSlot() orelse return null;
        c.fc_upload_thumbnail(@intCast(oldest), &t.pixels, t.w, t.h, &toning.Table.of(t.toning).palette()[0], t.colors());
        b.slots[oldest] = .{ .tile = i, .used = b.frame };
        tile.slot = @intCast(oldest);
        return oldest;
    }
};

/// Draw the picture in atlas `slot` over `r`.
pub fn drawSlot(u: *Ui, r: Rect, slot: usize, t: *const Thumb) void {
    const w: f32 = @floatFromInt(t.w);
    const h: f32 = @floatFromInt(t.h);
    const across: usize = c.FC_THUMB_ACROSS;
    const sx: f32 = @floatFromInt(slot % across);
    const sy: f32 = @floatFromInt(slot / across);
    // Stay half a texel inside, or the neighbouring picture shows.
    const s: f32 = thumbnail.side;
    const n: f32 = c.FC_THUMB_ACROSS;
    u.thumbnail(r, .{ (sx + 0.5 / s) / n, (sy + 0.5 / s) / n, (sx + (w - 0.5) / s) / n, (sy + (h - 0.5) / s) / n });
}

test "a filter shows one rating and up, or what has none" {
    const up: Filter = .{ .min = 3 };
    try std.testing.expect(up.passes(3) and up.passes(5) and !up.passes(2) and !up.passes(0));
    const none: Filter = .{ .unrated = true };
    try std.testing.expect(none.passes(0) and !none.passes(1));
    try std.testing.expect(!(Filter{}).active() and (Filter{}).passes(0));
}
