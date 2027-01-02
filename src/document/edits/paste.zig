//! Doing the same to several pictures that are not open: pasting settings,
//! applying a preset, starting a new version with one, or measuring them as
//! one roll and giving each the film base, and maybe the range, of the roll, with
//! its balance for color negatives, or
//! the distortion of the lens they were taken with, or what a catalog of another program says
//! was done to each.
//!
//! One after the other: a worker thread reads the RAW, because what is not
//! replaced may have to be measured first, and the main thread writes the
//! sidecar. So nothing is written while the interface is in the middle of
//! rating or opening the same picture.
const std = @import("std");
const c = @import("c");
const settings = @import("../settings.zig");
const modes = @import("../modes.zig");
const sidecar = @import("../sidecar.zig");
const lens_default = @import("../../resources/lens/default.zig");
const Filled = @import("../../resources/metadata/metadata.zig").Filled;
const Start = @import("start.zig").Start;
const Change = @import("../document.zig").Change;
const Document = @import("../document.zig").Document;
const roll = @import("../roll/roll.zig");
const colors = @import("../roll/colors.zig");
const development = @import("../roll/development.zig");
const bend = @import("../../resources/lens/bend.zig");
const imported = @import("imported.zig");
const catalog = @import("../../resources/catalog/catalog.zig");

/// Measuring pictures as one roll: first all are measured, then each is given
/// its share.
pub const Rolling = struct {
    /// The range as well as the film base.
    range: bool,
    measuring: bool = true,
    /// What each picture measured, by the order of `paths`.
    frames: []?roll.Frame,
    found: ?roll.Roll = null,
    /// The same for color negatives, which are a roll of their own.
    color_frames: []?colors.Frame,
    found_colors: ?colors.Roll = null,
    /// Pictures that could not be measured, or compared with the others.
    left: usize = 0,
    /// Only judging how the film was exposed and developed, changing nothing:
    /// what each picture measured for that.
    judging: ?[]?development.Frame = null,
    /// Finding the distortion of the lens that took them all, instead of the
    /// film base: what each picture measured for that.
    bending: ?[]?Bent = null,
    bend: ?bend.Found = null,
    /// The picture that has the profile most of them have.
    like: usize = 0,

    const Bent = struct {
        bows: []const bend.Bow,
        /// The distortion adds to that of a profile, so it is only the same for
        /// pictures with the same one.
        profile: []const u8,
        strength: f32,

        fn alike(a: Bent, b: Bent) bool {
            return std.mem.eql(u8, a.profile, b.profile) and (a.profile.len == 0 or a.strength == b.strength);
        }
    };

    fn give(r: *const Rolling, io: std.Io, d: *Document, at: usize) void {
        const e = &d.edit;
        if (r.bend) |f| {
            e.original.enabled = true;
            d.settleOriginal(io, e, false);
            e.original.bend = f.bend;
            return;
        }
        if (r.colorsFor(at)) |m| {
            e.colors = m;
            return;
        }
        const l = r.found.?.levelsFor(r.frames[at].?).?;
        e.tone.base = l.base;
        if (r.range) e.tone.range = l.range;
    }

    /// Whether the picture gets anything.
    fn gets(r: *const Rolling, at: usize) bool {
        if (r.bending) |all| return if (all[at]) |b| b.alike(all[r.like].?) else false;
        if (r.colorsFor(at) != null) return true;
        const found = r.found orelse return false;
        return found.levelsFor(r.frames[at] orelse return false) != null;
    }

    fn colorsFor(r: *const Rolling, at: usize) ?@import("../../pipeline/color/film_levels.zig").Measured {
        const found = if (r.found_colors) |*f| f else return null;
        return found.levelsFor(if (r.color_frames[at]) |*f| f else return null);
    }
};

pub const ImportOptions = struct {
    parts: catalog.Parts = .{},
    /// RAWs that are only in the cloud.
    download: bool = false,
};

/// Taking over what was done in another program. Stars and captions only go where there are none,
/// and edits into versions of their own.
pub const Importing = struct {
    program: catalog.Program,
    /// By the order of `paths`.
    pictures: []const catalog.Picture,
    /// Download those that are only in the cloud, as long as there is room.
    download: bool = false,
    /// Pictures whose edits wait until the file was downloaded,
    waiting: usize = 0,
    /// that were imported before, or had nothing new,
    left: usize = 0,
    /// and those without their crop or white balance.
    incomplete: usize = 0,
    // Of the picture whose turn it is, from the worker.
    partly: bool = false,
    offline: bool = false,
    /// There was no room for a download. Also of an earlier picture.
    full: bool = false,
    /// To say so meanwhile.
    downloading: std.atomic.Value(bool) = .init(false),

    /// What downloads leave free on a disk, for everything else that needs some.
    pub const reserve = 5_000_000_000;

    pub fn fits(size: u64, free: u64) bool {
        return free >= reserve and size <= free - reserve;
    }
};

/// What a picture was like before, to be able to undo it.
const Done = struct {
    path: [:0]const u8,
    before: sidecar.Saved,
    /// It had no stars, and got these.
    rated: u8 = 0,
    /// Identifies the versions that were written.
    after: u64,
};

pub const Paste = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    start: ?*Start,
    /// Holds everything below. The worker uses it only while it runs.
    arena: std.heap.ArenaAllocator,
    paths: []const [:0]const u8,
    change: Change,
    /// What to call it: the name of a preset or, if pasted, of a picture.
    name: []const u8,
    pasted: bool,
    rolling: ?Rolling = null,
    importing: ?Importing = null,

    at: usize = 0,
    cancel: bool = false,
    failed: usize = 0,
    /// Kept what depends on the kind of sensor.
    partly: usize = 0,
    first_failed: usize = 0,
    done: std.ArrayList(Done) = .empty,

    thread: ?std.Thread = null,
    finished: std.atomic.Value(bool) = .init(false),
    // From the worker.
    before: sidecar.Saved = .{},
    after: anyerror!sidecar.Saved = error.NotRead,
    /// Identifies the saved versions it started from.
    stamp: u64 = 0,

    pub fn create(gpa: std.mem.Allocator, io: std.Io, change: Change, name: []const u8, pasted: bool, paths: []const [:0]u8, start: ?*Start) !*Paste {
        const p = try gpa.create(Paste);
        p.* = .{ .gpa = gpa, .io = io, .start = start, .arena = .init(gpa), .paths = undefined, .change = change, .name = "", .pasted = pasted };
        errdefer p.destroy();
        const arena = p.arena.allocator();
        p.name = try arena.dupe(u8, name);
        if (change.from) |from| {
            const copy = try arena.create(@TypeOf(from.*));
            copy.* = try settings.dupe(arena, from.*);
            p.change.from = copy;
        }
        if (change.info) |filled| {
            const copy = try arena.create(Filled);
            copy.* = filled.*;
            p.change.info = copy;
        }
        const list = try arena.alloc([:0]const u8, paths.len);
        for (list, paths) |*to, path| to.* = try arena.dupeSentinel(u8, path, 0);
        p.paths = list;
        return p;
    }

    /// Measure `paths` as one roll, then change them. Takes the range along
    /// if `range`.
    pub fn createRoll(gpa: std.mem.Allocator, io: std.Io, range: bool, paths: []const [:0]u8, start: ?*Start) !*Paste {
        const p = try create(gpa, io, .{}, "", false, paths, start);
        errdefer p.destroy();
        const frames = try p.arena.allocator().alloc(?roll.Frame, paths.len);
        @memset(frames, null);
        const color_frames = try p.arena.allocator().alloc(?colors.Frame, paths.len);
        @memset(color_frames, null);
        p.rolling = .{ .range = range, .frames = frames, .color_frames = color_frames };
        return p;
    }

    /// Measure `paths` to judge how they were exposed and developed, without
    /// changing them.
    pub fn createJudging(gpa: std.mem.Allocator, io: std.Io, paths: []const [:0]u8, start: ?*Start) !*Paste {
        const p = try createRoll(gpa, io, false, paths, start);
        const frames = try p.arena.allocator().alloc(?development.Frame, paths.len);
        @memset(frames, null);
        p.rolling.?.judging = frames;
        return p;
    }

    /// Measure `paths`, taken with the same lens, to find its distortion, then
    /// correct it in all of them.
    pub fn createBending(gpa: std.mem.Allocator, io: std.Io, paths: []const [:0]u8, start: ?*Start) !*Paste {
        const p = try createRoll(gpa, io, false, paths, start);
        errdefer p.destroy();
        const frames = try p.arena.allocator().alloc(?Rolling.Bent, paths.len);
        @memset(frames, null);
        p.rolling.?.bending = frames;
        return p;
    }

    /// Give `pictures` what a catalog says about them, which is copied.
    pub fn createImport(gpa: std.mem.Allocator, io: std.Io, program: catalog.Program, pictures: []const catalog.Picture, options: ImportOptions, start: ?*Start) !*Paste {
        const p = try create(gpa, io, .{}, "", false, &.{}, start);
        errdefer p.destroy();
        const arena = p.arena.allocator();
        const list = try arena.dupe(catalog.Picture, pictures);
        const paths = try arena.alloc([:0]const u8, list.len);
        for (list, paths) |*it, *path| {
            it.path = try arena.dupeSentinel(u8, it.path, 0);
            path.* = it.path;
            it.caption = try arena.dupe(u8, it.caption);
            const looks = try arena.dupe(catalog.Look, it.looks);
            for (looks) |*l| {
                l.name = try arena.dupe(u8, l.name);
                if (!options.parts.look) l.rendering = null;
                if (!options.parts.negative_lab) l.film = null;
            }
            it.looks = looks;
        }
        p.paths = paths;
        p.importing = .{ .program = program, .pictures = list, .download = options.download };
        return p;
    }

    fn measuring(p: *const Paste) bool {
        return if (p.rolling) |r| r.measuring else false;
    }

    pub fn destroy(p: *Paste) void {
        if (p.thread) |t| t.join();
        p.arena.deinit();
        p.gpa.destroy(p);
    }

    pub fn status(p: *const Paste, buf: []u8) []const u8 {
        const i = @min(p.at, p.paths.len - 1);
        const file = std.fs.path.basename(p.paths[i]);
        if (p.rolling) |r| return (if (r.judging != null)
            std.fmt.bufPrint(buf, "Measuring the film {d} of {d} · {s}", .{ i + 1, p.paths.len, file })
        else if (r.bending != null)
            (if (r.measuring)
                std.fmt.bufPrint(buf, "Looking for straight lines {d} of {d} · {s}", .{ i + 1, p.paths.len, file })
            else
                std.fmt.bufPrint(buf, "Correcting the distortion {d} of {d} · {s}", .{ i + 1, p.paths.len, file }))
        else if (r.measuring)
            std.fmt.bufPrint(buf, "Measuring as one roll {d} of {d} · {s}", .{ i + 1, p.paths.len, file })
        else
            std.fmt.bufPrint(buf, "Giving the film base of the roll {d} of {d} · {s}", .{ i + 1, p.paths.len, file })) catch "Working…";
        if (p.importing) |*m| return std.fmt.bufPrint(buf, "{s} from {s} {d} of {d} · {s}", .{ if (m.downloading.load(.acquire)) "Downloading and importing" else "Importing", m.program.name(), i + 1, p.paths.len, file }) catch "Working…";
        return (if (p.change.add)
            std.fmt.bufPrint(buf, "Starting new versions {d} of {d} · {s}", .{ i + 1, p.paths.len, file })
        else if (p.pasted)
            std.fmt.bufPrint(buf, "Pasting {d} of {d} · {s}", .{ i + 1, p.paths.len, file })
        else
            std.fmt.bufPrint(buf, "Applying {s} {d} of {d} · {s}", .{ p.name, i + 1, p.paths.len, file })) catch "Working…";
    }

    /// Go as far as possible without waiting. `live` is the open picture, which
    /// is changed in place. Returns whether all is done.
    pub fn advance(p: *Paste, live: ?*Document) bool {
        while (true) {
            if (p.thread) |t| {
                if (!p.finished.load(.acquire)) return false;
                t.join();
                p.thread = null;
                if (p.measuring()) {
                    p.at += 1;
                    continue;
                }
                // It may have been opened or edited since it was read.
                if (p.isLive(live) or sidecar.summary(p.gpa, p.io, p.paths[p.at]).all != p.stamp) continue;
                p.next(p.write());
            } else {
                if (p.cancel) return true;
                if (p.at == p.paths.len) {
                    if (!p.measuring()) return true;
                    if (!p.settle()) return true;
                    continue;
                }
                if (p.rolling) |*r| if (!r.measuring and !r.gets(p.at)) {
                    r.left += 1;
                    p.at += 1;
                    continue;
                };
                if (!p.measuring() and p.isLive(live)) {
                    p.next(p.inPlace(live.?));
                    continue;
                }
                p.finished.store(false, .release);
                p.thread = std.Thread.spawn(.{}, work, .{p}) catch |e| {
                    p.next(e);
                    continue;
                };
            }
        }
    }

    fn isLive(p: *const Paste, live: ?*Document) bool {
        return if (live) |d| std.mem.eql(u8, d.path, p.paths[p.at]) else false;
    }

    fn next(p: *Paste, result: anyerror!void) void {
        result catch {
            if (p.failed == 0) p.first_failed = p.at;
            p.failed += 1;
        };
        p.at += 1;
    }

    /// All have been measured: work out the roll, and go on to change them if
    /// there is one.
    fn settle(p: *Paste) bool {
        const r = &p.rolling.?;
        r.measuring = false;
        if (r.judging != null) {
            p.at = p.paths.len;
            return false;
        }
        if (r.bending) |all| {
            r.bend = p.commonBend(all) catch null;
            p.at = if (r.bend == null) p.paths.len else 0;
            return r.bend != null;
        }
        r.found = roll.combine(p.arena.allocator(), r.frames) catch null;
        r.found_colors = colors.combine(p.gpa, r.color_frames, r.range) catch null;
        const any = r.found != null or r.found_colors != null;
        p.at = if (any) 0 else p.paths.len;
        return any;
    }

    /// The distortion the pictures agree on, if it is clear.
    fn commonBend(p: *Paste, all: []const ?Rolling.Bent) !?bend.Found {
        var most: usize = 0;
        for (all, 0..) |one, i| {
            const b = one orelse continue;
            var n: usize = 0;
            for (all) |other| n += @intFromBool(if (other) |o| o.alike(b) else false);
            if (n > most) {
                most = n;
                p.rolling.?.like = i;
            }
        }
        if (most == 0) return null;
        const arena = p.arena.allocator();
        var list: std.ArrayList([]const bend.Bow) = .empty;
        for (all, 0..) |one, i| if (p.rolling.?.gets(i)) try list.append(arena, one.?.bows);
        const f = try bend.vote(p.gpa, list.items) orelse return null;
        return if (f.isClear()) f else null;
    }

    fn work(p: *Paste) void {
        if (p.rolling) |r| if (r.bending) |all| if (r.measuring) {
            all[p.at] = p.measureBend() catch null;
            p.finished.store(true, .release);
            c.fc_wake();
            return;
        };
        if (p.rolling) |r| if (r.judging) |j| {
            j[p.at] = p.measureFilm() catch null;
            p.finished.store(true, .release);
            c.fc_wake();
            return;
        };
        if (p.measuring()) {
            p.measure() catch {};
            p.finished.store(true, .release);
            c.fc_wake();
            return;
        }
        p.after = p.read();
        p.finished.store(true, .release);
        c.fc_wake();
    }

    /// Only negatives: the base of a positive is its white. Those in color are
    /// compared on their own.
    fn isComparable(d: *const Document) bool {
        return d.edit.tone.invert and modes.of(d.edit.medium).comparesFilm();
    }

    fn measure(p: *Paste) !void {
        var err: [256]u8 = undefined;
        const d = try Document.open(p.gpa, p.io, p.paths[p.at], p.start, &err);
        defer d.close();
        const r = &p.rolling.?;
        if (isComparable(d)) {
            r.frames[p.at] = try roll.measure(d);
        } else if (d.edit.tone.invert and modes.of(d.edit.medium).film) {
            r.color_frames[p.at] = try colors.measure(p.arena.allocator(), d);
        }
    }

    fn measureFilm(p: *Paste) !?development.Frame {
        var err: [256]u8 = undefined;
        const d = try Document.open(p.gpa, p.io, p.paths[p.at], p.start, &err);
        defer d.close();
        if (!isComparable(d)) return null;
        return development.measure(d);
    }

    fn measureBend(p: *Paste) !Rolling.Bent {
        var err: [256]u8 = undefined;
        const d = try Document.open(p.gpa, p.io, p.paths[p.at], p.start, &err);
        defer d.close();
        if (!modes.of(d.edit.medium).has(.original)) return error.NotFilm;
        d.edit.original.enabled = true;
        d.settleOriginal(p.io, &d.edit, false);
        const bows = try d.measureBend();
        defer p.gpa.free(bows);
        const arena = p.arena.allocator();
        const o = &d.edit.original;
        return .{ .bows = try arena.dupe(bend.Bow, bows), .profile = try arena.dupe(u8, o.path.slice()), .strength = o.distortion };
    }

    fn read(p: *Paste) !sidecar.Saved {
        const path = p.paths[p.at];
        const arena = p.arena.allocator();
        p.stamp = sidecar.summary(p.gpa, p.io, path).all;
        if (p.importing != null) return p.readImport(arena, path, null);
        if (p.rolling == null) if (try p.withoutRaw(arena, path)) |after| return after;
        var err: [256]u8 = undefined;
        const d = try Document.open(p.gpa, p.io, path, p.start, &err);
        defer d.close();
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        const filled = p.filledHere();
        p.before = if (d.has_edits) try settings.dupe(arena, try d.snapshot(arena)) else .{};
        try d.apply(p.io, p.changeHere(&filled));
        if (p.rolling) |*r| r.give(p.io, d, p.at);
        return settings.dupe(arena, try d.snapshot(arena));
    }

    /// Saved edits with what the catalog says. Reads the RAW only if it has to, and not if
    /// it is open as `live`.
    fn readImport(p: *Paste, arena: std.mem.Allocator, path: []const u8, live: ?*Document) !sidecar.Saved {
        const m = &p.importing.?;
        const pic = &m.pictures[p.at];
        m.partly = false;
        m.offline = false;
        const before = sidecar.peek(arena, p.io, path) orelse if (sidecar.summary(p.gpa, p.io, path).exists) return error.UnreadableSidecar else sidecar.Saved{};
        p.before = before;
        if (imported.isImported(&before, m.program)) return before;
        const edits = pic.needsRaw(.{}) or pic.caption.len > 0 and before.versions.len == 0;
        if (!edits) return try imported.captioned(arena, &before, pic.caption) orelse before;
        // It may have been downloaded since the catalog was read, or be gone from this Mac.
        var modified: i64 = 0;
        var size: u64 = 0;
        if (c.fc_file_info(pic.path.ptr, &modified, &size, &m.offline) and m.offline) {
            if (!m.download) return before;
            var total: u64 = 0;
            var left: u64 = 0;
            c.fc_disk_space(pic.path.ptr, &total, &left);
            if (!Importing.fits(size, left)) {
                m.full = true;
                return before;
            }
            // Reading it does the rest.
            m.offline = false;
            m.downloading.store(true, .release);
        }
        defer m.downloading.store(false, .release);
        var err: [256]u8 = undefined;
        const d = live orelse try Document.openToRender(p.gpa, p.io, path, p.start, &err);
        defer if (live == null) d.close();
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        const got = try imported.added(arena, d, &before, pic, m.program) orelse return before;
        m.partly = got.partly;
        return got.saved;
    }

    fn countImport(p: *Paste, changed: bool) void {
        const m = &p.importing.?;
        m.incomplete += @intFromBool(m.partly);
        m.waiting += @intFromBool(m.offline);
        m.left += @intFromBool(!changed and !m.offline);
    }

    /// Save `after` and the stars, if there is anything new. `live` is the picture if it is open.
    fn writeImport(p: *Paste, after: sidecar.Saved, live: ?*Document) !void {
        const path = p.paths[p.at];
        const new = after.versions.ptr != p.before.versions.ptr;
        const stars = p.importing.?.pictures[p.at].rating;
        // The user may have rated it meanwhile.
        const rated = if (sidecar.summary(p.gpa, p.io, path).rating == 0) stars else 0;
        try p.done.ensureUnusedCapacity(p.arena.allocator(), 1);
        if (new) {
            try sidecar.setVersions(p.gpa, p.io, path, after);
            if (live) |d| {
                try d.restore(after);
                d.markSaved(true);
            }
        }
        // To be undone even if the stars fail.
        if (new or rated > 0) p.done.appendAssumeCapacity(.{ .path = path, .before = p.before, .after = sidecar.summary(p.gpa, p.io, path).all });
        if (rated > 0) {
            try sidecar.setMark(p.gpa, p.io, path, .{ .rating = rated });
            p.done.items[p.done.items.len - 1].rated = rated;
            if (live) |d| d.rating = rated;
        }
        p.countImport(new or rated > 0);
    }

    /// The metadata for the picture whose turn it is: frames are numbered.
    fn filledHere(p: *const Paste) ?Filled {
        return if (p.change.info) |f| f.at(p.at) else null;
    }

    fn changeHere(p: *const Paste, filled: *const ?Filled) Change {
        var out = p.change;
        out.info = if (filled.*) |*f| f else null;
        return out;
    }

    /// Metadata alone can be changed without decoding the RAW, which takes most
    /// of the time. Null if it is needed after all: for a picture without
    /// edits, or to find the frame the lens exposed.
    fn withoutRaw(p: *Paste, arena: std.mem.Allocator, path: []const u8) !?sidecar.Saved {
        const filled = p.filledHere() orelse return null;
        if (p.change.from != null or p.change.add or p.change.base != .current) return null;
        const saved = sidecar.peek(arena, p.io, path) orelse return null;
        const old = saved.edit() orelse return null;
        var e = old.*;
        filled.put(&e.info);
        if (modes.of(e.medium).has(.original) and e.original.enabled and e.info.setsLens(&old.info)) {
            if (!e.original.isPlaced()) return null;
            lens_default.refitOriginal(p.gpa, p.io, &e.original, &e.info);
        }
        const versions = try arena.dupe(sidecar.Version, saved.versions);
        for (versions) |*v| if (v.number == saved.current) {
            v.edit = e;
        };
        p.before = saved;
        var after = saved;
        after.versions = versions;
        return after;
    }

    fn countPartly(p: *Paste, e: *const @import("edit.zig").Edit) void {
        const from = p.change.from orelse return;
        // A scan without colors stays in monochrome, which its edit doesn't tell.
        const refused = p.change.parts.contains(.medium) and from.medium != e.medium;
        p.partly += @intFromBool(refused or settings.unfit(from, e, p.change.parts).count() > 0);
    }

    fn write(p: *Paste) !void {
        const path = p.paths[p.at];
        const after = try p.after;
        if (p.importing != null) return p.writeImport(after, null);
        try p.done.ensureUnusedCapacity(p.arena.allocator(), 1);
        try sidecar.setVersions(p.gpa, p.io, path, after);
        p.done.appendAssumeCapacity(.{ .path = path, .before = p.before, .after = sidecar.summary(p.gpa, p.io, path).all });
        if (after.edit()) |e| p.countPartly(e);
    }

    fn inPlace(p: *Paste, d: *Document) !void {
        if (d.foreign_sidecar) return error.UnreadableSidecar;
        const arena = p.arena.allocator();
        try d.save(p.io);
        if (p.importing != null) return p.writeImport(try p.readImport(arena, d.path, d), d);
        const before: sidecar.Saved = if (d.has_edits) try settings.dupe(arena, try d.snapshot(arena)) else .{};
        try p.done.ensureUnusedCapacity(arena, 1);
        const filled = p.filledHere();
        try d.apply(p.io, p.changeHere(&filled));
        if (p.rolling) |*r| r.give(p.io, d, p.at);
        d.commit();
        // Even if nothing changed, the picture has edits from now on.
        d.versions_changed = true;
        try d.save(p.io);
        p.done.appendAssumeCapacity(.{ .path = p.paths[p.at], .before = before, .after = sidecar.summary(p.gpa, p.io, d.path).all });
        p.countPartly(&d.edit);
    }

    /// Put the edits back. Pictures that were changed since are left alone, and
    /// counted in the result.
    pub fn undo(p: *Paste, live: ?*Document) usize {
        var kept: usize = 0;
        for (p.done.items) |it| p.restore(it, live) catch {
            kept += 1;
        };
        return kept;
    }

    fn restore(p: *Paste, it: Done, live: ?*Document) !void {
        const doc: ?*Document = if (live) |d| if (std.mem.eql(u8, d.path, it.path)) d else null else null;
        if (doc) |d| if (d.needsSaving()) return error.Changed;
        const now = sidecar.summary(p.gpa, p.io, it.path);
        if (now.all != it.after or it.rated > 0 and now.rating != it.rated) return error.Changed;
        if (doc) |d| try d.restore(it.before);
        errdefer if (doc) |d| {
            d.versions_changed = true; // saves what is on the screen later
        };
        if (it.rated > 0) {
            try sidecar.setMark(p.gpa, p.io, it.path, .{ .rating = 0 });
            if (doc) |d| d.rating = 0;
        }
        try sidecar.setVersions(p.gpa, p.io, it.path, it.before);
        if (doc) |d| d.markSaved(it.before.versions.len > 0);
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// Do all of it, as the app does each time it is woken.
fn finish(p: *Paste) !void {
    while (!p.advance(null)) try testing.io.sleep(.fromMilliseconds(1), .awake);
}

test "metadata of several pictures changes without their RAWs, and can be undone" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var e: @import("edit.zig").Edit = .{ .geometry = .init(800, 600, 1) };
    e.info.iso = 400;
    try testing.expect(e.info.set(.title, "One"));
    var other = e;
    try testing.expect(other.info.set(.title, "Two"));
    var paths: [3][:0]u8 = undefined;
    for (&paths, 0..) |*path, i| path.* = try std.fmt.allocPrintSentinel(arena, ".zig-cache/tmp/{s}/{d}.3FR", .{ tmp.sub_path, i }, 0);
    try sidecar.save(gpa, io, paths[0], .{ .rating = 3, .versions = &.{.{ .edit = e }} });
    try sidecar.save(gpa, io, paths[1], .{ .rejected = true, .current = 2, .versions = &.{ .{ .edit = e }, .{ .number = 2, .edit = other } } });
    // The third has no edits, so its RAW is needed, and isn't there.
    const before = [_]sidecar.Summary{ sidecar.summary(gpa, io, paths[0]), sidecar.summary(gpa, io, paths[1]) };

    var filled: Filled = .{ .fields = .initMany(&.{ .film, .frame }) };
    try testing.expect(filled.values.set(.frame, "36-"));
    try testing.expect(filled.values.set(.film, "Ilford HP5 Plus 400"));
    const p: *Paste = try .create(gpa, io, .{ .info = &filled }, "the metadata", false, &paths, null);
    defer p.destroy();
    try finish(p);
    try testing.expectEqual(2, p.done.items.len);
    try testing.expectEqual(1, p.failed);

    const one = sidecar.peek(arena, io, paths[0]).?;
    try testing.expectEqual(3, one.rating);
    try testing.expectEqualStrings("Ilford HP5 Plus 400", one.edit().?.info.film.slice());
    try testing.expectEqualStrings("One", one.edit().?.info.title.slice());
    try testing.expectEqual(400, one.edit().?.info.iso);
    const two = sidecar.peek(arena, io, paths[1]).?;
    try testing.expect(two.rejected and two.versions[0].edit.info.film.len == 0);
    try testing.expectEqualStrings("Ilford HP5 Plus 400", two.edit().?.info.film.slice());
    try testing.expectEqualStrings("Two", two.edit().?.info.title.slice());
    try testing.expectEqualStrings("36", one.edit().?.info.frame.slice());
    try testing.expectEqualStrings("35", two.edit().?.info.frame.slice());
    // It is saved, but nothing has to be drawn again.
    for (before, paths[0..2]) |was, path| {
        const now = sidecar.summary(gpa, io, path);
        try testing.expectEqual(was.look, now.look);
        try testing.expect(was.edits != now.edits and was.all != now.all);
    }

    // One that was changed since is left alone.
    other.tone.shadows = -0.3;
    try sidecar.setVersions(gpa, io, paths[1], .{ .versions = &.{.{ .edit = other }} });
    try testing.expectEqual(1, p.undo(null));
    try testing.expectEqual(before[0].all, sidecar.summary(gpa, io, paths[0]).all);
    try testing.expectEqual(-0.3, sidecar.peek(arena, io, paths[1]).?.edit().?.tone.shadows);
}

test "downloads leave room on the disk" {
    try testing.expect(Importing.fits(100, Importing.reserve + 100));
    try testing.expect(!Importing.fits(101, Importing.reserve + 100) and !Importing.fits(0, 0));
}

test "importing from Lightroom adds versions and stars, once, and can be undone" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const data = try @import("../../resources/raw/scanned.zig").file(arena, "Converter", 3, "");
    for ([_][]const u8{ "new.dng", "rated.dng", "old.dng", "starred.dng" }) |name| try tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
    var paths: [4][:0]const u8 = undefined;
    for (&paths, [_][]const u8{ "new.dng", "rated.dng", "old.dng", "starred.dng" }) |*path, name| path.* = try tmp.dir.realPathFileAlloc(io, name, arena);
    // Edits the user has, and stars.
    var own: @import("edit.zig").Edit = .{ .medium = .color_digital, .geometry = .init(64, 48, 0) };
    own.tone.shadows = -0.3;
    try sidecar.save(gpa, io, paths[2], .{ .versions = &.{.{ .number = 4, .edit = own }}, .current = 4 });
    try sidecar.save(gpa, io, paths[3], .{ .rating = 2 });

    const warm: catalog.Look = .{ .light = .{ .kelvin = 3000, .tint = 10 } };
    const pictures = [_]catalog.Picture{
        .{ .path = paths[0], .rating = 5, .caption = "Hello", .looks = &.{ warm, .{ .name = "Copy 1" } } },
        .{ .path = paths[1], .rating = 3, .looks = &.{.{}} },
        .{ .path = paths[2], .looks = &.{warm} },
        .{ .path = paths[3], .rating = 4, .looks = &.{.{}} },
    };
    const p: *Paste = try .createImport(gpa, io, .lightroom, &pictures, .{}, null);
    defer p.destroy();
    try finish(p);
    try testing.expectEqual(0, p.failed);
    try testing.expectEqual(3, p.done.items.len);
    try testing.expectEqual(1, p.importing.?.left);

    const new = sidecar.peek(arena, io, paths[0]).?;
    try testing.expect(new.rating == 5 and new.versions.len == 2 and new.current == 1);
    try testing.expectEqualStrings("Lightroom", new.versions[0].name.slice());
    try testing.expectEqualStrings("Lightroom Copy 1", new.versions[1].name.slice());
    try testing.expectEqualStrings("Hello", new.versions[1].edit.info.caption.slice());
    try testing.expect(new.versions[0].edit.source.wb_r != new.versions[1].edit.source.wb_r);
    const rated = sidecar.peek(arena, io, paths[1]).?;
    try testing.expect(rated.rating == 3 and rated.versions.len == 0);
    // What the user had stays as it was, and in use.
    const old = sidecar.peek(arena, io, paths[2]).?;
    try testing.expect(old.versions.len == 2 and old.current == 4 and old.edit().?.tone.shadows == -0.3);
    try testing.expectEqual(2, sidecar.peek(arena, io, paths[3]).?.rating);

    const again: *Paste = try .createImport(gpa, io, .lightroom, &pictures, .{}, null);
    defer again.destroy();
    try finish(again);
    try testing.expect(again.failed == 0 and again.done.items.len == 0 and again.importing.?.left == 4);

    // Parts can be left out.
    const bright: catalog.Look = .{ .rendering = .{ .tones = .{}, .changed = true } };
    const film: catalog.Look = .{ .film = .{ .color = false, .negative = true, .tones = @splat(.{}), .thin = @splat(0.5) } };
    for ([_]catalog.Look{ bright, film }, 0..) |look, i| for ([_]bool{ true, false }) |with| {
        const one = [_]catalog.Picture{.{ .path = paths[3], .looks = &.{look} }};
        const parts: catalog.Parts = .{ .look = i != 0 or with, .negative_lab = i != 1 or with };
        const q: *Paste = try .createImport(gpa, io, .lightroom, &one, .{ .parts = parts }, null);
        defer q.destroy();
        try testing.expectEqual(with, one[0].needsRaw(parts));
        try testing.expectEqual(with, q.importing.?.pictures[0].needsRaw(.{}));
    };

    try testing.expectEqual(0, p.undo(null));
    for (paths[0..2]) |path| try testing.expect(!sidecar.summary(gpa, io, path).exists);
    try testing.expectEqual(1, sidecar.peek(arena, io, paths[2]).?.versions.len);
}
