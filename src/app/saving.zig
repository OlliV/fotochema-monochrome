//! Saving and exporting.
const std = @import("std");
const c = @import("c");
const sensor = @import("../resources/sensor/source.zig");
const Edit = @import("../document/edits/edit.zig").Edit;
const exporter = @import("../output/export/export.zig");
const library = @import("../resources/lens/library.zig");
const thumbnail = @import("browser/thumbnail.zig");
const sidecar = @import("../document/sidecar.zig");
const batch = @import("../output/export/batch.zig");
const naming = @import("../output/export/naming.zig");
const App = @import("app.zig").App;
const Batch = batch.Batch;

/// One export in flight. Holds its own copy of the edit.
pub const Export = struct {
    thread: std.Thread,
    path: []u8,
    edit: Edit,
    options: exporter.Options,
    size: usize = 0,
    failed: ?anyerror = null,
    done: std.atomic.Value(bool) = .init(false),
};

/// An export of the open picture that waits to hear what to do about a file
/// that is there already.
pub const Asked = struct {
    folder: []u8,
    options: exporter.Options,
    path: []u8,
};

pub fn showFolder(a: *App, folder: []const u8) void {
    if (folder.len == 0) return;
    std.Io.Dir.cwd().createDirPath(a.io, folder) catch return a.notify("{s} can’t be made", .{folder});
    const z = a.gpa.dupeSentinel(u8, folder, 0) catch return;
    defer a.gpa.free(z);
    c.fc_show_in_finder(&[_][*c]const u8{z.ptr}, 1);
}

pub fn showLensProfiles(a: *App) void {
    const home = std.c.getenv("HOME") orelse return;
    const folder = std.mem.concat(a.gpa, u8, &.{ std.mem.span(home), library.own }) catch return;
    defer a.gpa.free(folder);
    a.showFolder(folder);
}

/// Write the sidecar if the edit changed since it was last written.
pub fn save(a: *App) void {
    const d = a.doc orelse return;
    d.save(a.io) catch |e| {
        a.notify("Edits could not be saved next to the RAW ({s})", .{@errorName(e)});
        c.fc_request_redraw();
    };
}

/// Keep the open document's thumbnail for when it is no longer open.
pub fn storeThumb(a: *App) void {
    const d = a.doc orelse return;
    // Hidden tools are missing from the pixels, but not from the thumbnail.
    if (a.thumb_stale) {
        d.renderSource();
        if (App.inColor(d)) d.drawColors(&d.edit, .{}, .srgb) catch {};
    }
    a.updateThumb();
    // Edits that could not be saved would be filed under the wrong ones.
    if (d.needsSaving()) return;
    const stamp = thumbnail.Stamp.of(d.path, sidecar.summary(a.gpa, a.io, d.path).look) orelse return;
    thumbnail.store(a.gpa, a.io, a.browser.cache, d.path, a.browser.cacheStamp(stamp), &a.thumb) catch {}; // only a cache
}

pub fn updateThumb(a: *App) void {
    const d = a.doc orelse return;
    if (!a.thumb_stale or !std.meta.eql(d.rendered, d.edit.rendered())) return;
    if (App.inColor(d)) {
        if (!d.showsColors(&d.edit)) return;
        // Not in what the scopes measure; `refresh` draws it in that again.
        d.drawColors(&d.edit, .{}, .srgb) catch return;
    }
    thumbnail.fromDocument(a.gpa, &a.thumb, d, if (a.raster.shows(&d.edit.drawn().masks, d.edit.tone)) &a.raster else null) catch return;
    a.browser.update(d.path, &a.thumb);
    a.thumb_stale = !a.browser.has(d.path);
}

pub fn exportTo(a: *App, path: []const u8, options: exporter.Options) void {
    const d = a.doc orelse return;
    if (a.exporting != null) return;
    // Scripts say where themselves.
    var to: [4096]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&to, "{s}", .{path}, 0) catch return;
    if (std.Io.Dir.cwd().access(a.io, z, .{})) {
        if (naming.isOriginal(a.io, z, &.{d.path})) return a.notify("{s} is an original, so it was not replaced. Choose another name.", .{std.fs.path.basename(path)});
    } else |_| {}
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

fn runExport(a: *App, source: *const sensor.Source, e: *Export) void {
    if (exporter.run(a.gpa, a.io, source, e.edit, e.path, e.options)) |size| e.size = size else |err| e.failed = err;
    e.done.store(true, .release);
    c.fc_wake();
}

pub fn finishExport(a: *App) void {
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

/// Save a way of exporting, or delete it. Only `replace` changes one that
/// is there. Returns what is wrong, if anything.
pub fn changeExportPreset(a: *App, name: []const u8, options: ?exporter.Options, replace: bool) ?[*:0]const u8 {
    const p = &a.export_presets;
    defer p.show();
    const o = options orelse {
        const file = p.fileOf(name) orelse return null;
        const gone = if (a.trash_folder.len > 0) blk: {
            var to: [4096]u8 = undefined;
            const path = std.fmt.bufPrint(&to, "{s}/{s}", .{ a.trash_folder, std.fs.path.basename(file) }) catch break :blk false;
            const cwd = std.Io.Dir.cwd();
            cwd.rename(file, cwd, path, a.io) catch break :blk false;
            break :blk true;
        } else c.fc_trash(file.ptr, null, 0);
        p.load();
        return if (gone) null else "The preset could not be moved to the Trash.";
    };
    const trimmed = std.mem.trim(u8, name, " ");
    p.add(trimmed, o, replace) catch |e| return switch (e) {
        error.NameTaken => "Choose another name. This one belongs to a preset that can’t be changed.",
        error.Exists => if (std.fmt.bufPrintSentinel(&a.preset_problem, "There is already a preset called “{s}”. Choose another name, or Update “{s}” in the menu to change it.", .{ trimmed, trimmed }, 0)) |why| why.ptr else |_| "There is already a preset of that name.",
        else => "The preset could not be saved.",
    };
    return null;
}

pub fn showExport(a: *App) void {
    const d = a.doc orelse return;
    if (a.exporting != null or a.asked != null) return;
    var dir: [4096]u8 = undefined;
    const dir_z = std.fmt.bufPrintSentinel(&dir, "{s}", .{std.fs.path.dirname(d.path) orelse "."}, 0) catch return;
    a.export_open = true;
    c.fc_show_export_dialog(dir_z.ptr, "");
}

/// Answer to the export dialog.
pub fn exportChosen(a: *App, folder: []const u8, options: exporter.Options) void {
    if (a.export_open) a.exportOpen(folder, options) else a.exportAll(folder, options);
    a.export_open = false;
}

/// Export the open picture where `options` say. `folder` is the one asked
/// for after them, if it was.
pub fn exportOpen(a: *App, folder: []const u8, options: exporter.Options) void {
    const d = a.doc orelse return;
    if (a.exporting != null or a.asked != null) return;
    var buf: [4096]u8 = undefined;
    const found = batch.target(&buf, a.io, d, options, folder, 1, null, &.{d.path}) catch |e| {
        if (e != error.Exists) return a.notify("Export could not start ({s})", .{@errorName(e)});
        const path = std.mem.sliceTo(&buf, 0);
        const folder_copy = a.gpa.dupe(u8, folder) catch return;
        const path_copy = a.gpa.dupe(u8, path) catch return a.gpa.free(folder_copy);
        a.asked = .{ .folder = folder_copy, .options = options, .path = path_copy };
        return a.askExisting(path, false);
    };
    const to = found orelse return a.notify("{s} is there already, so it was left alone", .{std.fs.path.basename(std.mem.sliceTo(&buf, 0))});
    a.exportTo(to, options);
}

/// Ask what to do about `path`, which is there already. `several` if there
/// are more pictures to come. Leads to `existingChosen`.
pub fn askExisting(a: *App, path: []const u8, several: bool) void {
    if (a.scripted_answer) |s| {
        std.debug.print("Asked about {s}{s}\n", .{ std.fs.path.basename(path), if (several) ", with more to come" else "" });
        return a.existingChosen(s.existing, s.all);
    }
    var buf: [4096]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return a.existingChosen(null, false);
    c.fc_ask_existing(z.ptr, a.batch != null, several);
}

/// The answer, null to stop.
pub fn existingChosen(a: *App, existing: ?naming.Existing, all: bool) void {
    if (a.batch) |b| return if (existing) |x| b.answer(x, all) else b.stop();
    const asked = a.asked orelse return;
    a.asked = null;
    defer a.forgetAsked(asked);
    const d = a.doc orelse return;
    var o = asked.options;
    o.existing = existing orelse return;
    if (o.existing == .replace) {
        // Only the file that was asked about, should the picture have
        // changed its name since, such as by going to another version.
        var buf: [4096]u8 = undefined;
        const to = (batch.target(&buf, a.io, d, o, asked.folder, 1, null, &.{d.path}) catch null) orelse "";
        if (!std.mem.eql(u8, to, asked.path)) o.existing = .ask;
    }
    a.exportOpen(asked.folder, o);
}

pub fn forgetAsked(a: *App, asked: Asked) void {
    a.gpa.free(asked.folder);
    a.gpa.free(asked.path);
}

/// Where the first picture the export dialog is for would go, for it to
/// show. False and why if the options can't be used.
pub fn exportExample(a: *App, o: exporter.Options, out: []u8) bool {
    var why: [96]u8 = undefined;
    if (naming.check(o.pattern.slice())) |p| return say(out, naming.describe(&why, p), false);
    if (o.place == .folder and o.folder.len == 0) return say(out, "Choose the folder", false);
    if (o.in_subfolder and std.mem.trim(u8, o.subfolder.slice(), " /.").len == 0) return say(out, "Name the subfolder", false);
    const first: naming.Picture = blk: {
        if (a.doc) |d| {
            if (a.export_open or a.to_export.len == 0) break :blk batch.picture(d, 1);
            for (a.to_export, 1..) |p, i| if (std.mem.eql(u8, p, d.path)) break :blk batch.picture(d, i);
        }
        if (a.to_export.len == 0) return say(out, "", true);
        break :blk .{ .path = a.to_export[0] };
    };
    var name_buf: [256]u8 = undefined;
    const name = naming.fileName(&name_buf, o.pattern.slice(), first) catch return say(out, "", false);
    // Shown as it is, so that it reads the same for any picture.
    const base = if (o.place == .folder) o.folder.slice() else ".";
    var dir_buf: [4096]u8 = undefined;
    const dir = naming.folder(&dir_buf, .folder, base, if (o.in_subfolder) o.subfolder.slice() else null, first.path, "") catch return say(out, "", false);
    var path_buf: [4096]u8 = undefined;
    var path: []const u8 = std.fmt.bufPrint(&path_buf, "{s}/{s}{s}", .{ dir, name, o.format.extension() }) catch return say(out, "", false);
    var there: []const u8 = "";
    if (o.place != .later) {
        var real_buf: [4096]u8 = undefined;
        const real = naming.folder(&real_buf, o.place, o.folder.slice(), if (o.in_subfolder) o.subfolder.slice() else null, first.path, "") catch return say(out, "", false);
        var to_buf: [4096]u8 = undefined;
        var own_buf: [4096]u8 = undefined;
        const own = std.fmt.bufPrintSentinel(&own_buf, "{s}", .{first.path}, 0) catch return say(out, "", false);
        if (naming.destination(&to_buf, a.io, real, name, o.format.extension(), o.existing, null, &.{own})) |found| {
            if (found) |to| {
                path = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ dir, std.fs.path.basename(to) }) catch path;
            } else there = " · is there already, so it is skipped";
        } else |e| if (e == error.Exists) {
            there = " · is there already, so you will be asked";
        }
    }
    if (std.mem.startsWith(u8, path, "./")) path = path[2..];
    const home = std.c.getenv("HOME");
    const tilde = if (home) |h| std.mem.startsWith(u8, path, std.mem.span(h)) and std.mem.span(h).len > 1 else false;
    const rest = if (tilde) path[std.mem.span(home.?).len..] else path;
    _ = std.fmt.bufPrintSentinel(out, "{s}{s}{s}{s}", .{
        if (tilde) "~" else "",
        rest,
        switch (o.place) {
            .later => ", in the folder you choose next",
            .beside => ", next to the RAW",
            .folder => "",
        },
        there,
    }, 0) catch return say(out, "", true);
    return true;
}

fn say(out: []u8, text: []const u8, ok: bool) bool {
    _ = std.fmt.bufPrintSentinel(out, "{s}", .{text[0..@min(text.len, out.len - 1)]}, 0) catch {};
    return ok;
}

pub fn showBatch(a: *App) void {
    if (a.batch != null or a.stitching != null or a.exporting != null or a.asked != null or a.pasting != null) return;
    const paths = a.targets() catch return;
    const n = paths.len;
    a.freePaths(a.to_export);
    a.to_export = paths;
    if (n == 0) return;
    var offline: usize = 0;
    for (a.browser.tiles, 0..) |t, i| {
        if (t.state == .offline and a.isMeant(i, a.browser.picked() > 0)) offline += 1;
    }
    var text: [256]u8 = undefined;
    const s = if (n == 1) "" else "s";
    const message = if (offline > 0)
        std.fmt.bufPrintSentinel(&text, "Export {d} picture{s}. {d} only in the cloud will be downloaded first.", .{ n, s, offline }, 0) catch return
    else
        std.fmt.bufPrintSentinel(&text, "Export {d} picture{s}.", .{ n, s }, 0) catch return;
    const z = a.gpa.dupeSentinel(u8, a.browser.folder, 0) catch return;
    defer a.gpa.free(z);
    a.export_open = false;
    c.fc_show_export_dialog(z.ptr, message.ptr);
}

pub fn exportAll(a: *App, folder: []const u8, options: exporter.Options) void {
    if (a.batch != null or a.stitching != null or a.exporting != null or a.pasting != null) return;
    a.save();
    const paths = if (a.to_export.len > 0) a.to_export else a.targets() catch return;
    a.to_export = &.{};
    if (paths.len == 0) return a.freePaths(paths);
    a.batch = Batch.start(a.gpa, a.io, paths, folder, options, &a.start) catch {
        a.freePaths(paths);
        return a.notify("Export could not start", .{});
    };
    a.notice[0] = 0;
}

pub fn finishBatch(a: *App) void {
    const b = a.batch orelse return;
    b.thread.join();
    const done = b.written;
    var skipped: [64]u8 = undefined;
    const left = if (b.skipped == 0) "" else std.fmt.bufPrint(&skipped, ", and left {d} that {s} there already", .{ b.skipped, if (b.skipped == 1) "was" else "were" }) catch "";
    const first = std.mem.sliceTo(&b.first_written, 0);
    if (b.failed > 0) {
        a.notify("Exported {d} of {d}. {d} failed, the first was {s}", .{ done, b.paths.len, b.failed, std.fs.path.basename(b.paths[b.first_failed]) });
    } else if (done + b.skipped < b.paths.len) {
        a.notify("Stopped after {d} of {d}", .{ done + b.skipped, b.paths.len });
    } else if (done == 0) {
        a.notify("Exported nothing{s}", .{left});
    } else a.notify("Exported {d} {s} to {s}{s}", .{ done, if (done == 1) "picture" else "pictures", std.fs.path.basename(std.fs.path.dirname(first) orelse first), left });
    a.batch = null;
    a.freePaths(b.paths);
    b.destroy();
}

/// Finishes the picture being written, and no more.
pub fn stopBatch(a: *App) void {
    if (a.batch) |b| b.stop();
    a.finishBatch();
}
