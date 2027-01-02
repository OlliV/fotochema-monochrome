//! The metadata window.
const std = @import("std");
const c = @import("c");
const document = @import("../document/document.zig");
const lcp = @import("../resources/lens/lcp.zig");
const settings = @import("../document/settings.zig");
const metadata = @import("../resources/metadata/metadata.zig");
const cameras = @import("../resources/metadata/camera_names.zig");
const natural = @import("../core/natural.zig");
const sidecar = @import("../document/sidecar.zig");
const clipboard = @import("clipboard.zig");
const modes = @import("../document/modes.zig");
const App = @import("../app/app.zig").App;
const Document = document.Document;
const Metadata = metadata.Metadata;

pub fn openInfo(a: *App) void {
    if (a.info != null) return c.fc_attend_fields();
    if (a.loader != null) return a.notify("Wait until the picture has been opened", .{});
    a.info = (a.doc orelse return).edit.info;
    a.showInfo();
    suggestAll(a);
}

/// For what is selected in the grid, or the picture a command is aimed at.
pub fn openInfoFor(a: *App) void {
    if (a.info != null) return c.fc_attend_fields();
    if (a.loader != null) return a.notify("Wait until the picture has been opened", .{});
    if (a.pasting != null or a.batch != null or a.stitching != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
    // What the files say is what is shown.
    a.save();
    const paths = a.targets() catch return a.notify("Not enough memory", .{});
    if (paths.len == 0) return a.freePaths(paths);
    var common: metadata.Common = .of(infoOf(a, paths[0]));
    for (paths[1..]) |path| common.add(&infoOf(a, path));
    a.info = common.values;
    a.info_for = .{ .paths = paths, .was = common, .mixed = common.mixed };
    a.showInfo();
    suggestAll(a);
}

/// The metadata of a picture that need not be open.
fn infoOf(a: *App, path: []const u8) Metadata {
    if (a.doc) |d| if (std.mem.eql(u8, d.path, path)) return d.edit.info;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    if (sidecar.peek(arena.allocator(), a.io, path)) |saved| if (saved.edit()) |e| return e.info;
    // It starts with that of the default settings.
    var filled: metadata.Filled = .{};
    if (a.start.preset) |p| {
        filled.values = p.edit.info;
        for (std.enums.values(metadata.Field)) |f| if (settings.includes(p.parts, "info", @tagName(f))) filled.fields.insert(f);
    }
    var out: Metadata = .{};
    filled.put(&out);
    return out;
}

pub fn fillsInSeveral(a: *const App) bool {
    return a.info_for != null;
}

fn suggestAll(a: *App) void {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    for (std.enums.values(metadata.Field)) |f| a.suggest(arena.allocator(), f) catch {};
}

/// Whether a command has to wait for the metadata window.
pub fn waitsForInfo(a: *const App, cmd: c_int) bool {
    return a.info != null and switch (cmd) {
        c.FC_CMD_INFO, c.FC_CMD_INFO_RAW, c.FC_CMD_INFO_LENS, c.FC_CMD_INSPECT, c.FC_CMD_FIT, c.FC_CMD_ACTUAL, c.FC_CMD_ZOOM_IN, c.FC_CMD_ZOOM_OUT, c.FC_CMD_PROOF, c.FC_CMD_CLIPPING, c.FC_CMD_ZONES => false,
        else => true,
    };
}

/// Make the window say what is in `info`.
pub fn showInfo(a: *App) void {
    const now = a.info orelse return;
    var arena_state: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const fields = std.enums.values(metadata.Field);
    var list: [fields.len]c.FcField = undefined;
    for (fields, &list) |f, *out| {
        const i = f.info();
        var buf: [64]u8 = undefined;
        out.* = .{
            .label = i.label.ptr,
            .hint = if (a.info_for) |s|
                (s.hint(arena, f) catch return).ptr
            else if (i.hint.len == 0) "" else (std.fmt.allocPrintSentinel(arena, "e.g. {s}", .{i.hint}, 0) catch return).ptr,
            .group = if (i.group) |g| g.ptr else null,
            .value = (arena.dupeSentinel(u8, now.get(f, &buf), 0) catch return).ptr,
            .kind = @backingInt(i.kind),
            .mixed = if (a.info_for) |s| s.mixed.contains(f) else false,
            .changed = if (a.info_for) |s| s.filled.contains(f) else if (a.doc) |d| !metadata.Common.of(d.edit.info).isKept(&now, f) else false,
        };
        // Unknown is a choice as well.
        if (out.mixed) out.value = "";
    }
    if (a.info_for) |s| {
        const title = (if (s.paths.len == 1)
            std.fmt.allocPrintSentinel(arena, "Metadata · {s}", .{std.fs.path.basename(s.paths[0])}, 0)
        else
            std.fmt.allocPrintSentinel(arena, "Metadata · {d} pictures", .{s.paths.len}, 0)) catch return;
        const why = "Only for the open picture, in Loupe or Edit";
        const off = [_]c.FcFieldsButton{
            .{ .title = "Copy from RAW", .help = why, .command = c.FC_CMD_INFO_RAW, .enabled = false },
            .{ .title = "Copy from Taking lens", .help = why, .command = c.FC_CMD_INFO_LENS, .enabled = false },
        };
        c.fc_show_fields(title.ptr, &list, list.len, &off, off.len);
        return a.suggest(arena, .camera) catch {};
    }
    const d = a.doc orelse return;
    const title = std.fmt.allocPrintSentinel(arena, "Metadata · {s}", .{std.fs.path.basename(d.path)}, 0) catch return;
    const chosen = if (modes.of(d.edit.medium).has(.original)) d.edit.original.path.len else d.edit.lens.path.len;
    const lens = a.takingLens(d);
    const about_lens = if (lens) |p|
        std.fmt.allocPrintSentinel(arena, "Fills in the lens, and its maker and focal length if known: {s}", .{p.header.lensName()}, 0) catch return
    else if (chosen > 0) "The file of the profile in Taking lens was not found" else "Choose a lens profile in Taking lens first";
    const buttons = [_]c.FcFieldsButton{
        .{ .title = "Copy from RAW", .help = "Fills in what the camera wrote into the file, if it isn’t a copy of film", .command = c.FC_CMD_INFO_RAW, .enabled = true },
        .{ .title = "Copy from Taking lens", .help = about_lens.ptr, .command = c.FC_CMD_INFO_LENS, .enabled = lens != null },
    };
    c.fc_show_fields(title.ptr, &list, list.len, &buttons, buttons.len);
    a.suggest(arena, .camera) catch {}; // they depend on the maker
}

/// The profile chosen for the lens that took the picture, if it is still there
/// and says what lens that is.
pub fn takingLens(a: *App, d: *const Document) ?*const lcp.Profile {
    const film = modes.of(d.edit.medium).has(.original);
    const path = if (film) d.edit.original.path.slice() else d.edit.lens.path.slice();
    if (path.len == 0) return null;
    const p = a.profileAt(if (film) .original else .scan, path) orelse return null;
    return if (p.header.lensName().len > 0) p else null;
}

pub fn suggest(a: *App, arena: std.mem.Allocator, f: metadata.Field) !void {
    switch (f.info().kind) {
        .suggest, .choice, .pick => {},
        .line, .paragraph, .place => return,
    }
    const list = try a.suggestions(arena, f);
    c.fc_suggest(@backingInt(f), list.ptr, list.len);
}

/// What was used before comes first, then what the default settings and
/// the presets fill in, then what is known anyway.
pub fn suggestions(a: *const App, arena: std.mem.Allocator, f: metadata.Field) ![]const [*:0]const u8 {
    var list: std.ArrayList([*:0]const u8) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (a.recent.items.items) |it| if (it.field == f and !(try seen.getOrPut(arena, it.text)).found_existing) try list.append(arena, it.text.ptr);
    if (f.info().kind == .suggest) {
        const default: []const *clipboard.Clip = if (a.start.preset) |*p| p[0..1] else &.{};
        for ([_][]const *clipboard.Clip{ default, a.presets.list.items }) |clips| for (clips) |clip| {
            if (!settings.includes(clip.parts, "info", @tagName(f))) continue;
            var buf: [64]u8 = undefined;
            const text = clip.edit.info.get(f, &buf);
            if (text.len == 0 or seen.contains(text)) continue;
            const own = try arena.dupeSentinel(u8, text, 0);
            try seen.put(arena, own, {});
            try list.append(arena, own.ptr);
        };
    }
    const known: []const [:0]const u8 = switch (f) {
        .camera_make => &cameras.makers,
        .lens_make => &metadata.lens_makers,
        .film => &metadata.films,
        .developer => &metadata.developers,
        .shutter => &metadata.shutters,
        .aperture => &metadata.apertures,
        .status => &metadata.statuses,
        else => &.{},
    };
    for (known) |s| if (!(try seen.getOrPut(arena, s)).found_existing) try list.append(arena, s.ptr);
    if (f == .camera) {
        const info: metadata.Metadata = a.info orelse if (a.doc) |d| d.edit.info else .{};
        const maker = info.camera_make.slice();
        // Models alone say little without their maker.
        if (maker.len > 0) {
            for (cameras.of(maker)) |s| if (!(try seen.getOrPut(arena, s)).found_existing) try list.append(arena, (try arena.dupeSentinel(u8, s, 0)).ptr);
        } else for (cameras.models) |m| for (m[1]) |s| {
            const name = try cameras.fullName(arena, m[0], s);
            if (!(try seen.getOrPut(arena, name)).found_existing) try list.append(arena, name.ptr);
        };
    }
    if (f == .lens) if (a.library) |l| {
        var names: std.ArrayList([]const u8) = .empty;
        for (l.items) |*item| {
            const name = item.lensName();
            // Phones and tablets, of which there are many.
            if (std.mem.find(u8, name, " camera ") != null) continue;
            if (name.len > 0 and !(try seen.getOrPut(arena, name)).found_existing) try names.append(arena, name);
        }
        std.mem.sort([]const u8, names.items, {}, natural.lessThan);
        for (names.items) |name| try list.append(arena, (try arena.dupeSentinel(u8, name, 0)).ptr);
    };
    return list.items;
}

/// A field of the window was filled in. False if it makes no sense. Without
/// the window, the picture is changed at once.
pub fn fillIn(a: *App, f: metadata.Field, text: []const u8) bool {
    const at_once = a.info == null;
    if (at_once) a.info = (a.doc orelse return false).edit.info;
    a.notice[0] = 0;
    if (a.info_for) |*s| if (f == .frame) if (metadata.Count.parse(std.mem.trim(u8, text, " "))) |count| {
        var buf: [32]u8 = undefined;
        const last = count.number(s.paths.len - 1, &buf);
        if (last == null or last.?.len > 16) {
            a.notify("There are {d} pictures, too many to count from {s}", .{ s.paths.len, text });
            return false;
        }
    };
    const ok = a.info.?.set(f, text);
    if (!ok) a.notify("{s}: '{s}' is not understood{s}{s}", .{ f.info().label, text, if (f.info().hint.len > 0) ", try " else "", f.info().hint });
    if (ok) if (a.info_for) |*s| {
        s.filled.setPresent(f, !s.was.isKept(&a.info.?, f));
        s.mixed.remove(f);
    };
    if (at_once) a.finishInfo(ok) else a.showInfo();
    return ok;
}

/// Keep a field of the window as it was after all.
pub fn takeBack(a: *App, f: metadata.Field) void {
    const now = if (a.info) |*i| i else return;
    a.notice[0] = 0;
    if (a.info_for) |*s| {
        s.was.restore(now, f);
        s.filled.remove(f);
        s.mixed.setPresent(f, s.was.mixed.contains(f));
    } else metadata.Common.of((a.doc orelse return).edit.info).restore(now, f);
    a.showInfo();
}

/// The window was closed, with OK or not.
pub fn finishInfo(a: *App, ok: bool) void {
    const new = a.info orelse return;
    a.info = null;
    if (a.info_for) |s| {
        a.info_for = null;
        defer a.freePaths(s.paths);
        if (!ok or s.filled.count() == 0) return;
        const filled: metadata.Filled = .{ .values = new, .fields = s.filled };
        a.changeThese(s.paths, .{ .info = &filled }, "the metadata", false);
        return keepRecent(a, &new, s.filled);
    }
    const d = a.doc orelse return;
    if (!ok) return;
    a.notice[0] = 0;
    const old = d.edit.info;
    d.edit.info = new;
    // Profiles depend on what the lens was set to.
    if (new.setsLens(&old)) d.settleOriginal(a.io, &d.edit, false);
    a.commit();
    var changed: std.EnumSet(metadata.Field) = .empty;
    for (std.enums.values(metadata.Field)) |f| {
        var buf: [2][64]u8 = undefined;
        if (!std.mem.eql(u8, new.get(f, &buf[0]), old.get(f, &buf[1]))) changed.insert(f);
    }
    keepRecent(a, &new, changed);
}

/// Suggest what was filled in from now on.
fn keepRecent(a: *App, new: *const Metadata, fields: std.EnumSet(metadata.Field)) void {
    var it = fields.iterator();
    while (it.next()) |f| {
        var buf: [64]u8 = undefined;
        if (f.info().kind == .suggest) a.recent.add(f, new.get(f, &buf)) catch return;
    }
    const text = a.recent.format(a.gpa) catch return;
    defer a.gpa.free(text);
    c.fc_set_setting("recent", text.ptr);
}

pub fn loadRecent(a: *App) void {
    const buf = a.gpa.alloc(u8, 128 * 1024) catch return;
    defer a.gpa.free(buf);
    buf[0] = 0;
    c.fc_get_setting("recent", buf.ptr, buf.len);
    a.recent.parse(std.mem.sliceTo(buf, 0)) catch {};
}
