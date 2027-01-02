//! Changing several pictures at once: copying and pasting, rolls, and undoing that.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const settings = @import("../document/settings.zig");
const sidecar = @import("../document/sidecar.zig");
const clipboard = @import("../ui/clipboard.zig");
const modes = @import("../document/modes.zig");
const Paste = @import("../document/edits/paste.zig").Paste;
const development = @import("../document/roll/development.zig");
const preferences = @import("preferences.zig");
const Change = @import("../document/document.zig").Change;
const lightroom = @import("lightroom.zig");
const App = @import("app.zig").App;

/// Choose which settings of the open picture, or the current one in the grid,
/// to copy or to save. `preset` is the one to replace, if any.
pub fn showForm(a: *App, purpose: @FieldType(clipboard.Form, "purpose"), preset: []const u8) void {
    if (a.asking()) return;
    if (a.solo) a.setSolo(false);
    const old: ?*clipboard.Clip = switch (purpose) {
        .copy => null,
        .preset => if (a.presets.find(preset)) |i| a.presets.list.items[i] else null,
        .default => a.start.preset,
    };
    const parts = if (old) |o| o.parts else if (purpose == .copy) a.copy_parts else settings.look;
    const clip = a.gather(parts) catch |e| return switch (e) {
        error.Opening => a.notify("Wait until the picture has been opened", .{}),
        error.NoEdits => a.notify("{s} has no saved edits to take settings from", .{std.fs.path.basename(if (a.aim.len > 0) a.aim else a.browser.selected)}),
        error.OutOfMemory => a.notify("Not enough memory", .{}),
    };
    clip.parts = clip.parts.intersectWith(clip.offered());
    if (clip.changed) |*set| set.* = set.intersectWith(clip.offered());
    a.form = .{ .clip = clip, .purpose = purpose, .name = .of(preset), .taken = preset.len > 0 and old != null, .typing = purpose == .preset and preset.len == 0 };
}

pub fn gather(a: *App, parts: settings.Set) !*clipboard.Clip {
    const b = &a.browser;
    var buf: [4096]u8 = undefined;
    const path: ?[]const u8 = if (a.aim.len > 0) a.aim else if (!a.inGrid()) null else if (b.current()) |i| b.pathOf(i, &buf) else return error.NoEdits;
    if (path == null and a.loader != null) return error.Opening;
    if (a.doc) |d| if (path == null or std.mem.eql(u8, path.?, d.path)) {
        return clipboard.Clip.create(a.gpa, &d.edit, std.fs.path.basename(d.path), parts, settings.differences(&d.edit, d.origin()));
    };
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const saved = sidecar.peek(arena.allocator(), a.io, path orelse return error.NoEdits) orelse return error.NoEdits;
    // Without opening it there is no telling what was measured.
    return clipboard.Clip.create(a.gpa, saved.edit() orelse return error.NoEdits, std.fs.path.basename(path.?), parts, null);
}

pub fn answerForm(a: *App, answer: clipboard.Answer) void {
    const form = a.form orelse return;
    if (answer == .yes and form.unseen) {
        a.form.?.unseen = false;
        return;
    }
    if (answer == .yes and !form.isReady()) return;
    a.form = null;
    const clip = form.clip;
    if (answer == .cancel) return clip.destroy();
    switch (form.purpose) {
        .copy => {
            if (a.copied) |old| old.destroy();
            a.copied = clip;
            // Ticks that couldn't be seen are for other pictures.
            a.copy_parts = clip.parts.unionWith(a.copy_parts.differenceWith(clip.offered()));
            var text: [1024]u8 = undefined;
            c.fc_set_setting("copy", settings.format(a.copy_parts, &text).ptr);
            a.notify("Copied from {s} · Cmd V to paste", .{clip.name});
        },
        .preset => {
            a.savePreset(clip, form.name) catch |e| {
                clip.destroy();
                return a.notify("The preset could not be saved ({s})", .{@errorName(e)});
            };
            a.notify("Saved the preset {s}", .{form.name.slice()});
        },
        .default => {
            a.presets.storeDefault(clip) catch |e| {
                clip.destroy();
                return a.notify("The default could not be saved ({s})", .{@errorName(e)});
            };
            a.changeDefault(clip);
            a.notify("Pictures without saved edits now start with these settings", .{});
        },
    }
}

/// Measure the pictures selected in the grid as one roll, asking what they
/// share unless the Settings say.
pub fn askRoll(a: *App) void {
    if (!a.inGrid() or a.browser.picked() < 2) return a.notify("Select the pictures of the roll in the grid", .{});
    switch (preferences.rollChoice()) {
        .both => a.measureRoll(true),
        .base => a.measureRoll(false),
        .ask => {
            var buf: [96]u8 = undefined;
            const title = std.fmt.bufPrintSentinel(&buf, "Measure {d} pictures as one roll?", .{a.browser.picked()}, 0) catch return;
            c.fc_choose(title.ptr, "They all get the film base of the roll, and color negatives its color balance. With the range as well, they print alike, as at one time and grade under an enlarger: thin and dense negatives then print darker or lighter. Settings can answer this for you.", c.FC_CMD_ROLL_SHARE, "Base and Range", "both", "Base Only", "base");
        },
    }
}

pub fn measureRoll(a: *App, range: bool) void {
    if (a.pasting != null or a.batch != null or a.stitching != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
    // What is measured is what was saved.
    a.save();
    const paths = a.targets() catch return;
    defer a.freePaths(paths);
    if (paths.len < 2) return a.notify("Select the pictures of the roll in the grid", .{});
    a.pasting = Paste.createRoll(a.gpa, a.io, range, paths, &a.start) catch return a.notify("Not enough memory", .{});
    a.notice[0] = 0;
    a.advancePaste();
}

/// Judge how the selected pictures, or the open one, were exposed and
/// developed, changing nothing.
pub fn judgeDevelopment(a: *App) void {
    if (a.pasting != null or a.batch != null or a.stitching != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
    // What is measured is what was saved.
    a.save();
    const paths = a.targets() catch return;
    defer a.freePaths(paths);
    if (paths.len == 0) return a.notify("Select the pictures of the roll in the grid", .{});
    a.pasting = Paste.createJudging(a.gpa, a.io, paths, &a.start) catch return a.notify("Not enough memory", .{});
    a.notice[0] = 0;
    a.advancePaste();
}

/// Find the distortion of the lens that took the selected pictures from all
/// of them together, and correct it in each.
pub fn bendAll(a: *App) void {
    if (a.pasting != null or a.batch != null or a.stitching != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
    // What is measured is what was saved.
    a.save();
    const paths = a.targets() catch return;
    defer a.freePaths(paths);
    if (paths.len == 0) return a.notify("Select pictures taken with the same lens in the grid", .{});
    a.pasting = Paste.createBending(a.gpa, a.io, paths, &a.start) catch return a.notify("Not enough memory", .{});
    a.notice[0] = 0;
    a.advancePaste();
}

fn showJudgement(a: *App, p: *Paste, frames: []const ?development.Frame) void {
    defer p.destroy();
    if (p.cancel) return a.notify("Stopped measuring", .{});
    const report = (development.judge(a.gpa, frames) catch return a.notify("Not enough memory", .{})) orelse
        return a.notify("{s}", .{if (p.paths.len == 1) "No film to measure: is it a monochrome negative?" else "No film to measure in these: are they monochrome negatives?"});
    defer a.gpa.free(report.each);
    const names = a.gpa.alloc([]const u8, p.paths.len) catch return a.notify("Not enough memory", .{});
    defer a.gpa.free(names);
    for (names, p.paths) |*n, path| n.* = std.fs.path.stem(std.fs.path.basename(path));
    var text: std.Io.Writer.Allocating = .init(a.gpa);
    defer text.deinit();
    development.describe(&text.writer, report, names) catch return a.notify("Not enough memory", .{});
    text.writer.writeByte(0) catch return a.notify("Not enough memory", .{});
    var buf: [96]u8 = undefined;
    const title = (if (report.frames == 1)
        std.fmt.bufPrintSentinel(&buf, "Exposure and development of {s}", .{names[
            for (report.each, 0..) |j, i| {
                if (j != null) break i;
            } else 0
        ]}, 0)
    else
        std.fmt.bufPrintSentinel(&buf, "Exposure and development of {d} frames", .{report.frames}, 0)) catch return;
    c.fc_inform(title.ptr, text.written().ptr);
}

pub fn paste(a: *App) void {
    const clip = a.copied orelse return a.notify("Nothing has been copied yet", .{});
    a.change(.{ .from = &clip.edit, .parts = clip.parts }, clip.name, true);
}

/// Do something to the open picture, or to what is selected in the grid.
pub fn change(a: *App, what: Change, name: []const u8, pasted: bool) void {
    if (a.inGrid() or a.aim.len > 0) return a.changeAll(what, name, pasted);
    // The picture on the screen may already be on its way out.
    if (a.loader != null) return a.notify("Wait until the picture has been opened", .{});
    const d = a.doc orelse return;
    const frame = d.edit.geometry;
    const unfit: settings.Set = if (what.from) |from| d.unfit(&d.edit, from, what.parts) else .empty;
    d.apply(a.io, what) catch return a.notify("Not enough memory", .{});
    a.afterReplacing(frame);
    if (what.add) {
        a.other_paper = false;
        a.notify("This is version {d} now", .{d.version().number});
    } else if (unfit.count() > 0) {
        const from = what.from.?;
        const kind = if (from.medium != d.edit.medium) modes.of(from.medium).pictures else switch (from.source.sensor) {
            .color => "a color sensor",
            .mono => "a monochrome sensor",
            .scan => "a scanner",
            .finished => "an ordinary TIFF",
        };
        if (unfit.eql(what.parts)) a.notify("What is in {s} only suits {s}", .{ name, kind }) //
        else a.notify("{s} {s}, except what only suits {s}", .{ if (pasted) "Pasted from" else "Applied", name, kind });
    } else if (pasted) a.notify("Pasted from {s}", .{name}) else a.notify("Applied {s}", .{name});
    a.commit();
}

/// The open picture has other settings all at once.
pub fn afterReplacing(a: *App, before: geo.Geometry) void {
    a.setTool(.view);
    a.mask = null;
    a.renaming = null;
    if (!std.meta.eql(before, a.doc.?.edit.geometry)) a.fitBoth();
}

pub fn changeAll(a: *App, what: Change, name: []const u8, pasted: bool) void {
    if (a.pasting != null or a.batch != null or a.stitching != null or a.exporting != null) return a.notify("Wait until the files have been read or written", .{});
    const paths = a.targets() catch return;
    defer a.freePaths(paths);
    a.changeThese(paths, what, name, pasted);
}

pub fn changeThese(a: *App, paths: []const [:0]u8, what: Change, name: []const u8, pasted: bool) void {
    if (paths.len == 0) return;
    a.pasting = Paste.create(a.gpa, a.io, what, name, pasted, paths, &a.start) catch return a.notify("Not enough memory", .{});
    a.notice[0] = 0;
    a.advancePaste();
}

pub fn advancePaste(a: *App) void {
    const p = a.pasting orelse return;
    // A picture being opened may have read its old edits already.
    if (a.loader != null) return;
    const at = p.at;
    const finished = p.advance(a.doc);
    if (p.at != at) a.browser.refresh();
    if (!finished) return;
    a.pasting = null;
    const undo = if (a.inGrid()) "Cmd Z to undo" else "Cmd Z in the grid to undo";
    if (p.importing != null) {
        lightroom.tell(a, p, undo);
        return keepPasted(a, p);
    }
    if (p.rolling) |r| if (r.judging) |frames| return showJudgement(a, p, frames);
    if (p.rolling) |r| if (r.bending != null) {
        const f = r.bend orelse {
            a.notify("{s}", .{if (p.cancel) "Stopped measuring" else "Too few long straight lines in these pictures to go by. Add more from the same lens"});
            return p.destroy();
        };
        if (p.failed == 0 and !p.cancel) {
            var left: [96]u8 = undefined;
            const others = if (r.left > 0) std.fmt.bufPrint(&left, " · {d} left alone, with another lens profile or unreadable", .{r.left}) catch "" else "";
            a.notify("Set Distortion to {s}{d:.1}%, give or take {d:.1}, in {d} {s}, by the lines in {d}{s} · {s}", .{ if (f.bend < 0) "−" else "+", @abs(f.bend) * 100, @max(0.1, f.spread * 100), p.done.items.len, if (p.done.items.len == 1) "picture" else "pictures", f.pictures, others, undo });
            return keepPasted(a, p);
        }
    };
    if (p.rolling) |r| if (r.bending == null) {
        if (r.found == null and r.found_colors == null) {
            a.notify("{s}", .{if (p.cancel) "Stopped measuring" else "Fewer than two of these are negatives with film to measure, both in monochrome or both in color"});
            return p.destroy();
        }
        if (p.failed == 0 and !p.cancel) {
            var left: [96]u8 = undefined;
            const others = if (r.left > 0) std.fmt.bufPrint(&left, " · {d} left alone, without film to measure", .{r.left}) catch "" else "";
            if (r.found_colors != null) {
                a.notify("Gave {d} pictures the film base{s} balance of the roll{s} · {s}", .{ p.done.items.len, if (r.range) ", range, and" else " and", others, undo });
            } else if (r.range) {
                a.notify("Gave {d} pictures the film base and range of the roll, {d:.2} D{s} · {s}", .{ p.done.items.len, r.found.?.range, others, undo });
            } else a.notify("Gave {d} pictures the film base of the roll{s} · {s}", .{ p.done.items.len, others, undo });
            return keepPasted(a, p);
        }
    };
    if (p.failed > 0) {
        a.notify("Changed {d} of {d}. {d} could not be changed, the first was {s}", .{ p.done.items.len, p.paths.len, p.failed, std.fs.path.basename(p.paths[p.first_failed]) });
    } else if (p.done.items.len < p.paths.len) {
        a.notify("Stopped after {d} of {d} · {s}", .{ p.done.items.len, p.paths.len, undo });
    } else if (p.change.add) {
        a.notify("Started a new version of {d} {s} · {s}", .{ p.done.items.len, if (p.done.items.len == 1) "picture" else "pictures", undo });
    } else if (p.partly > 0) {
        a.notify("{s} {s} to {d} {s}. {d} kept what depends on the sensor or scanner, which is of another kind · {s}", .{ if (p.pasted) "Pasted from" else "Applied", p.name, p.done.items.len, if (p.done.items.len == 1) "picture" else "pictures", p.partly, undo });
    } else a.notify("{s} {s} to {d} {s} · {s}", .{ if (p.pasted) "Pasted from" else "Applied", p.name, p.done.items.len, if (p.done.items.len == 1) "picture" else "pictures", undo });
    keepPasted(a, p);
}

/// For Cmd Z in the grid.
fn keepPasted(a: *App, p: *Paste) void {
    if (p.done.items.len == 0) return p.destroy();
    if (a.pasted) |old| old.destroy();
    a.pasted = p;
}

pub fn undoPaste(a: *App) void {
    if (a.loader != null) return a.notify("Wait until the picture has been opened", .{});
    const p = a.pasted orelse return;
    a.pasted = null;
    defer p.destroy();
    // Unsaved changes would not be noticed.
    a.save();
    const kept = p.undo(a.doc);
    if (kept > 0) {
        a.notify("Undone, except on {d} changed since", .{kept});
    } else a.notify("Undone", .{});
    a.browser.refresh();
}
