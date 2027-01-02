//! An open scan: the pixels, the edit applied to them, and its undo history.
const std = @import("std");
const c = @import("c");
const sensor = @import("../resources/sensor/source.zig");
const color = @import("../pipeline/color/color.zig");
const tone = @import("../pipeline/tone/tone.zig");
const geo = @import("../core/geometry/geometry.zig");
const sidecar = @import("sidecar.zig");
const masks = @import("../pipeline/masks/masks.zig");
const heal = @import("../pipeline/repair/heal.zig");
const mottle = @import("../pipeline/monochrome/mottle.zig");
const noise = @import("../pipeline/color/noise/noise.zig");
const modes = @import("modes.zig");
const flat = @import("../resources/flat_field/flat.zig");
const flat_file = @import("../resources/flat_field/flat_file.zig");
const settings = @import("settings.zig");
const Start = @import("edits/start.zig").Start;
const Name = masks.Name;
const Filled = @import("../resources/metadata/metadata.zig").Filled;
const Paper = @import("../output/print/paper.zig").Paper;
const camera_colors = @import("../resources/camera_profile/camera.zig");
const Proxy = @import("../resources/sensor/proxy.zig").Proxy;
const Flattened = @import("../resources/sensor/flatten.zig").Flattened;
const editing = @import("edits/edit.zig");
const Edit = @import("edits/edit.zig").Edit;
const Medium = @import("edits/edit.zig").Medium;
const Rendered = @import("edits/edit.zig").Rendered;
const Colors = @import("colors.zig").Colors;
const coloring = @import("coloring.zig");
const repairs = @import("repairs.zig");
const measures = @import("measuring.zig");
const histories = @import("history.zig");

/// When to stop for now, and let the app go on.
pub const Until = struct {
    io: std.Io,
    /// Milliseconds on the clock that only runs while awake.
    at: i64,

    pub fn in(io: std.Io, milliseconds: i64) Until {
        return .{ .io = io, .at = std.Io.Timestamp.now(io, .awake).toMilliseconds() + milliseconds };
    }
    pub fn passed(u: Until) bool {
        return std.Io.Timestamp.now(u.io, .awake).toMilliseconds() >= u.at;
    }
};

/// How far a file has got that is being opened, for other threads to read.
pub const Opening = struct {
    /// In thousandths. None until the first of the file is there.
    done: std.atomic.Value(u32) = .init(0),

    /// What reading and decoding take of it. The rest is for repairs, if any.
    const decoding = 0.7;

    pub fn share(o: *const Opening) ?f32 {
        const n = o.done.load(.monotonic);
        if (n == 0) return null;
        // Repairs go on where decoding ended.
        return if (n <= 1000) decoding * @as(f32, @floatFromInt(n)) / 1000 else decoding + (1 - decoding) * @as(f32, @floatFromInt(@min(n, 2000) - 1000)) / 1000;
    }
};

/// Repairs being added to the edit, which only gets them once all are made.
pub const Mending = struct {
    wanted: heal.List,
    /// The repairs of the edit, and those made so far.
    list: std.ArrayList(heal.Spot) = .empty,
    had: usize,
    at: usize = 0,
    made: usize = 0,

    pub fn share(m: Mending) f32 {
        return @as(f32, @floatFromInt(m.at)) / @as(f32, @floatFromInt(@max(1, m.wanted.len)));
    }
};

/// A version of an open picture. Each has its own undo history.
pub const Version = struct {
    number: u32 = 1,
    name: Name = .{},
    /// What it is made to be printed on.
    paper: ?Paper = null,
    /// Out of date for the version being used; that is `Document.edit`.
    edit: Edit,
    history: std.ArrayList(Edit) = .empty,
    position: usize = 0,
};

/// Something to do to a picture in one go.
pub const Change = struct {
    /// What it starts from: the edit as it is, or the picture as if it was
    /// opened for the first time, but framed and repaired as it is now.
    base: enum { current, fresh } = .current,
    /// Then settings of another picture, or of a preset.
    from: ?*const Edit = null,
    parts: settings.Set = .empty,
    /// Then some of the metadata.
    info: ?*const Filled = null,
    /// In a new version, rather than to the one being used.
    add: bool = false,
    name: Name = .{},
    paper: ?Paper = null,
};

pub const Document = struct {
    gpa: std.mem.Allocator,
    path: [:0]u8,
    source: sensor.Source,
    /// `source` as if the light had been even, and what light that is for.
    flattened: ?Flattened = null,
    flattened_for: flat.Use = .{},
    pixels: []f16,
    /// The settings `pixels` was made with.
    rendered: Rendered,
    /// Whether `pixels` holds anything yet.
    drawn: bool = false,
    /// `pixels` with neither mottle taken away nor repairs made, and the mottle
    /// that was found in it. Only there once some is taken away.
    mottled: ?[]f16 = null,
    flecks: ?mottle.Field = null,
    /// Changes whenever `flecks` holds something new.
    flecks_stamp: u32 = 0,
    /// The repairs that were made in `pixels`.
    patches: std.ArrayList(heal.Patch) = .empty,
    /// Repairs that were taken back, the next one to make last. They hold the
    /// repaired film, so that showing hidden repairs again takes no time. Only
    /// good for the pixels as they are.
    undone: std.ArrayList(heal.Patch) = .empty,
    /// The part of `pixels` that changed since `takeChanged`.
    changed: heal.Area = .{},
    proxy: Proxy,
    /// Only once it was looked at in color.
    colors: ?Colors = null,
    /// The noise of the sensor, once it was found, and whether that can't be done. Until
    /// then the picture is shown with it.
    noise: ?noise.Found = null,
    noiseless: bool = false,
    edit: Edit,
    /// The factory settings, with the measured film values, and those for a
    /// picture that isn't of film. Use `origin`.
    initial: Edit,
    digital: Edit,
    /// The same in color. The film is measured once it is needed.
    color_film: Edit,
    color_digital: Edit,
    /// The one of these that suits the file, or that the user's default preset
    /// asks for, with the rest of that preset.
    start: Edit,
    start_info: Start.Applied = .{},
    versions: std.ArrayList(Version) = .empty,
    /// Which of them is being used.
    current: usize = 0,
    /// What the sidecar holds for it (or `start` while there is none).
    saved: Edit,
    /// Versions came, went or were switched since saving.
    versions_changed: bool = false,
    /// The sidecar holds edits.
    has_edits: bool = false,
    /// 0 to 5 stars. Kept in the sidecar, but no part of the edit or its undo.
    rating: u8 = 0,
    /// Marked to be deleted. Kept like the rating.
    rejected: bool = false,
    /// A sidecar exists that could not be read.
    foreign_sidecar: bool = false,
    /// Holds the brush strokes of every edit in the history.
    arena: std.heap.ArenaAllocator,

    // in coloring.zig
    pub const drawColors = coloring.drawColors;
    pub const sketch = coloring.sketch;
    pub const cameraPlanes = coloring.cameraPlanes;
    pub const finishPlain = coloring.finishPlain;
    pub const setFound = coloring.setFound;
    pub const scanColors = coloring.scanColors;
    pub const huesOf = coloring.huesOf;
    pub const toneOfColors = coloring.toneOfColors;
    pub const stopsOfColors = coloring.stopsOfColors;
    pub const finishedColor = coloring.finishedColor;
    pub const matchChart = coloring.matchChart;
    pub const toneOfChannel = coloring.toneOfChannel;
    pub const seen = coloring.seen;
    pub const showsColors = coloring.showsColors;
    pub const scanWithout = coloring.scanWithout;
    pub const lacksNoise = coloring.lacksNoise;
    pub const setNoise = coloring.setNoise;
    pub const retryNoise = coloring.retryNoise;
    pub const measureNoise = coloring.measureNoise;
    pub const finished = coloring.finished;
    pub const measureOrigin = coloring.measureOrigin;
    pub const measureColors = coloring.measureColors;
    pub const measureFilmColors = coloring.measureFilmColors;

    // in repairs.zig
    pub const repairedShare = repairs.repairedShare;
    pub const evenOut = repairs.evenOut;
    pub const mottleAhead = repairs.mottleAhead;
    pub const forgetMottle = repairs.forgetMottle;
    pub const develop = repairs.develop;
    pub const evened = repairs.evened;
    pub const repair = repairs.repair;
    pub const repairSome = repairs.repairSome;
    pub const dropPatches = repairs.dropPatches;
    pub const forgetUndone = repairs.forgetUndone;
    pub const takeChanged = repairs.takeChanged;
    pub const addHeal = repairs.addHeal;
    pub const addDrying = repairs.addDrying;
    pub const addSpill = repairs.addSpill;
    pub const addEdge = repairs.addEdge;
    pub const addMoire = repairs.addMoire;
    pub const setHealAmount = repairs.setHealAmount;
    pub const addPatch = repairs.addPatch;
    pub const addBox = repairs.addBox;
    pub const addHeals = repairs.addHeals;
    pub const startMending = repairs.startMending;
    pub const dropMending = repairs.dropMending;
    pub const finishMending = repairs.finishMending;
    pub const mendSome = repairs.mendSome;
    pub const removeHeal = repairs.removeHeal;
    pub const setHealSource = repairs.setHealSource;
    pub const changeHealModels = repairs.changeHealModels;
    pub const retryHeal = repairs.retryHeal;
    pub const otherSource = repairs.otherSource;

    // in measuring.zig
    pub const autoLevels = measures.autoLevels;
    pub const measureLevels = measures.measureLevels;
    pub const setInvert = measures.setInvert;
    pub const pickEnd = measures.pickEnd;
    pub const relight = measures.relight;
    pub const setFlat = measures.setFlat;
    pub const cropToFilm = measures.cropToFilm;
    pub const filmFocal = measures.filmFocal;
    pub const findTilt = measures.findTilt;
    pub const findBend = measures.findBend;
    pub const measureBend = measures.measureBend;
    pub const settleOriginal = measures.settleOriginal;

    // in history.zig
    pub const version = histories.version;
    pub const apply = histories.apply;
    pub const use = histories.use;
    pub const removeVersion = histories.removeVersion;
    pub const snapshot = histories.snapshot;
    pub const restore = histories.restore;
    pub const needsSaving = histories.needsSaving;
    pub const markSaved = histories.markSaved;
    pub const save = histories.save;
    pub const forgetEdits = histories.forgetEdits;
    pub const commit = histories.commit;
    pub const canUndo = histories.canUndo;
    pub const canRedo = histories.canRedo;
    pub const undo = histories.undo;
    pub const redo = histories.redo;

    /// Decodes and prepares a scan. Slow; runs on a worker thread. On failure
    /// the reason is written to `err`. Without `start` no lens is corrected
    /// and no default preset used unless the saved edits say so.
    pub fn open(gpa: std.mem.Allocator, io: std.Io, path: []const u8, first: ?*Start, err: *[256]u8) !*Document {
        return openAnd(gpa, io, path, first, err, true, null);
    }

    /// As `open`, but tells how far it has got.
    pub fn openShown(gpa: std.mem.Allocator, io: std.Io, path: []const u8, first: ?*Start, err: *[256]u8, progress: *Opening) !*Document {
        return openAnd(gpa, io, path, first, err, true, progress);
    }

    /// As `open`, but without drawing the edited picture into `pixels` and
    /// `proxy` at the end: for exports and prints, which render it again from
    /// `source` and `edit`.
    pub fn openToRender(gpa: std.mem.Allocator, io: std.Io, path: []const u8, first: ?*Start, err: *[256]u8) !*Document {
        return openAnd(gpa, io, path, first, err, false, null);
    }

    fn openAnd(gpa: std.mem.Allocator, io: std.Io, path: []const u8, first: ?*Start, err: *[256]u8, draw: bool, progress: ?*Opening) !*Document {
        @memset(err, 0);
        const owned = try gpa.dupeSentinel(u8, path, 0);
        errdefer gpa.free(owned);
        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        if (c.fc_raw_open(owned.ptr, &raw, &info, err, err.len, if (progress) |p| &p.done.raw else null) != 0) return error.Unreadable;
        var source: sensor.Source = .init(info, raw);
        errdefer source.deinit();

        const pixels = try gpa.alloc(f16, @as(usize, info.width) * info.height);
        errdefer gpa.free(pixels);
        var proxy: Proxy = try .init(gpa, info.width, info.height);
        errdefer proxy.deinit(gpa);

        var geometry: geo.Geometry = .init(@floatFromInt(info.width), @floatFromInt(info.height), @intCast(info.orientation & 3));
        // Negatives are normally copied emulsion side up, which mirrors them.
        // Scanners turn them the right way round themselves, and a TIFF is as it
        // was wanted.
        geometry.mirror = !info.scanner and !info.finished;
        // Nor does its lens need to be corrected again.
        const lenses = if (info.finished or info.corrected) null else if (first) |f| &f.lenses else null;
        var start: Edit = .{
            .source = .{ .sensor = source.sensor(), .wb_r = source.gain_r, .wb_b = source.gain_b, .demosaic = .newest },
            .geometry = geometry,
            .hdr = .starting,
            .lens = if (lenses) |l| l.settingsFor(&source.info, .film) else .{},
            .flat = flat_file.own(gpa, path, &source.info),
        };
        editing.filmFromFile(&start, info.polarity);
        const d = try gpa.create(Document);
        errdefer gpa.destroy(d);
        errdefer d.arena.deinit();
        d.* = .{
            .gpa = gpa,
            .arena = .init(gpa),
            .path = owned,
            .source = source,
            .pixels = pixels,
            .rendered = start.rendered(),
            .proxy = proxy,
            .edit = start,
            .initial = start,
            .digital = start,
            .color_film = start,
            .color_digital = start,
            .start = start,
            .saved = start,
        };
        d.renderSource();
        try d.autoLevels();
        d.initial = d.edit;
        d.digital = digitalFrom(&d.initial, &d.source);
        if (lenses) |l| d.digital.lens = l.settingsFor(&d.source.info, .digital);
        d.color_film = d.initial;
        d.color_film.medium = .color_film;
        d.color_film.source = d.digital.source;
        d.color_digital = d.digital;
        d.color_digital.medium = .color_digital;
        d.color_digital.source.wb_r, d.color_digital.source.wb_b = camera_colors.startOf(&d.source.info);
        for ([_]*Edit{ &d.color_film, &d.color_digital }) |e| {
            e.tone.toe = color.soft_end;
            e.tone.shoulder = color.soft_end;
        }
        errdefer if (d.colors) |*s| s.deinit(gpa);
        try d.findStart(first);
        errdefer d.freeVersions();
        var has_edits = false;
        switch (try sidecar.load(d.arena.allocator(), io, path, geometry.src_w, geometry.src_h)) {
            .none => {},
            .saved => |loaded| {
                d.rating = loaded.rating;
                d.rejected = loaded.rejected;
                has_edits = loaded.versions.len > 0;
                try d.restore(loaded);
            },
            .unreadable => d.foreign_sidecar = true,
        }
        if (d.versions.items.len == 0) try d.restore(.{});
        // Those that were pasted without opening the picture lack it.
        if (modes.of(d.edit.medium).levels == .each) {
            try d.measureOrigin();
            if (!d.edit.colors.measured) try d.measureColors(&d.edit);
        }
        d.markSaved(has_edits);
        if (progress) |p| {
            while (!d.renderSome(d.edit.rendered(), .in(io, 30))) {
                p.done.store(1000 + @as(u32, @intFromFloat(1000 * d.repairedShare(d.edit.heal))), .monotonic);
            }
            // Here rather than in the window, which would stand still.
            if (modes.of(d.edit.medium).channels == .three) d.drawColors(&d.edit, .{}, .srgb) catch {};
        } else if (draw) d.renderSource();
        return d;
    }

    /// Work out what the picture looks like without edits.
    fn findStart(d: *Document, first: ?*Start) !void {
        const wanted = if (first) |f| f.medium() else null;
        d.start = d.originFor(modes.first(wanted, d.source.sensor() == .scan, d.source.hasColors())).*;
        if (first) |f| {
            d.start_info = try f.applyTo(d.arena.allocator(), &d.start, &d.source);
            if (d.start_info.parts.contains(.flat) and !d.start_info.parts.contains(.levels)) {
                const new = d.start.flat;
                d.start.flat = .{};
                try d.relight(&d.start, new);
            }
            d.settleOriginal(f.io, &d.start, false);
        }
        // What the scanner was told about the film outweighs a default. What is measured
        // depends on it.
        editing.filmFromFile(&d.start, d.source.info.polarity);
        if (modes.of(d.start.medium).levels == .each) try d.measureColors(&d.start);
    }

    /// The untouched starting point of the picture as it is being used now, as
    /// film or not.
    pub fn origin(d: *const Document) *const Edit {
        return d.originFor(d.edit.medium);
    }
    pub fn originFor(d: *const Document, m: Medium) *const Edit {
        return switch (m) {
            .film => &d.initial,
            .digital => &d.digital,
            .color_film => &d.color_film,
            .color_digital => &d.color_digital,
        };
    }

    pub fn allows(d: *const Document, m: Medium) bool {
        return modes.possible(m, d.source.sensor() == .scan, d.source.hasColors());
    }

    /// Those of `parts` that can't go from `from` to this picture. An edit doesn't
    /// say whether a scan has colors, so `settings.unfit` alone isn't enough.
    pub fn unfit(d: *const Document, e: *const Edit, from: *const Edit, parts: settings.Set) settings.Set {
        const fitting = d.possible(from, parts);
        return settings.unfit(from, e, fitting).unionWith(parts.differenceWith(fitting));
    }

    pub fn possible(d: *const Document, from: *const Edit, parts: settings.Set) settings.Set {
        var out = parts;
        if (!d.allows(from.medium)) out.remove(.medium);
        return out;
    }

    /// Say whether `e` is of film. What depends on it starts anew: how it
    /// becomes grey, polarity, and levels. Without film the lens is another one, so
    /// it starts as the file says, if there is a profile for it. Otherwise the
    /// lens and which way round it is only start anew if they were not changed.
    /// The rest stays.
    pub fn setMedium(d: *Document, e: *Edit, to: Medium) void {
        if (e.medium == to or !d.allows(to)) return;
        if (modes.of(to).levels == .each) d.measureOrigin() catch {};
        const from = d.originFor(e.medium);
        const new = d.originFor(to);
        // They start elsewhere in color.
        if (!settings.differences(e, from).contains(.toe_shoulder)) settings.keep(e, new, .initOne(.toe_shoulder));
        if (modes.of(e.medium).film == modes.of(to).film) {
            // Only in color or not. Each has levels of its own.
            if (!modes.of(to).film and !settings.differences(e, from).contains(.white_balance)) settings.keep(e, new, .initOne(.white_balance));
            // What was only measured for color is not a change. It is known again when going back.
            if (modes.of(to).levels == .one and std.meta.eql(e.colors, from.colors)) e.colors = new.colors;
            settings.keep(e, new, .initOne(.medium));
            if (modes.of(to).film) settings.keep(e, new, .initMany(&.{ .method, .white_balance }));
            if (modes.of(to).levels == .each and !e.colors.measured) d.measureColors(e) catch {};
            return;
        }
        const lens_changed = settings.differences(e, from).contains(.lens_profile);
        const as_it_was = e.geometry.mirror == from.geometry.mirror;
        settings.keep(e, new, .initMany(&.{ .medium, .method, .white_balance, .polarity, .levels }));
        const from_file = !modes.of(to).has(.original) and new.lens.path.len > 0;
        if (!lens_changed or from_file) settings.keep(e, new, .initOne(.lens_profile));
        if (as_it_was and from.geometry.mirror != new.geometry.mirror) e.geometry.flipHorizontal();
        // The levels were measured with the light as the file has it.
        if (modes.of(to).film and !std.meta.eql(e.flat.use(), new.flat.use())) d.measureLevels(e) catch {};
    }

    /// The edit with one tool set back.
    pub fn withReset(d: *const Document, s: settings.Section) Edit {
        var e = d.edit;
        settings.reset(&e, d.origin(), s);
        // What the scanner was told about the film is not the user's doing.
        if (s == .film) editing.filmFromFile(&e, d.source.info.polarity);
        return e;
    }

    /// The default preset may have changed. Returns whether the picture did.
    pub fn restart(d: *Document, first: *Start) bool {
        if (d.start_info.version == first.version) return false;
        d.findStart(first) catch return false;
        if (d.has_edits or d.foreign_sidecar or d.needsSaving()) return false;
        const rating, const rejected = .{ d.rating, d.rejected };
        d.forgetEdits();
        d.rating = rating;
        d.rejected = rejected;
        return true;
    }

    pub fn freeVersions(d: *Document) void {
        for (d.versions.items) |*v| v.history.deinit(d.gpa);
        d.versions.deinit(d.gpa);
    }

    pub fn close(d: *Document) void {
        const gpa = d.gpa;
        d.freeVersions();
        d.dropPatches(0);
        d.patches.deinit(gpa);
        d.forgetUndone();
        d.undone.deinit(gpa);
        d.forgetMottle();
        if (d.noise) |f| f.deinit();
        if (d.colors) |*s| s.deinit(gpa);
        d.arena.deinit();
        d.proxy.deinit(gpa);
        gpa.free(d.pixels);
        if (d.flattened) |f| f.deinit();
        d.source.deinit();
        gpa.free(d.path);
        gpa.destroy(d);
    }

    /// Frees what is only there to be shown, for exports and prints: they go by `source` and
    /// `edit`. Nothing can be drawn or measured after this.
    pub fn dropDrawing(d: *Document) void {
        if (d.colors) |*s| s.deinit(d.gpa);
        d.colors = null;
        d.dropPatches(0);
        d.forgetUndone();
        d.forgetMottle();
        d.gpa.free(d.pixels);
        d.pixels = &.{};
        d.drawn = false;
    }

    pub fn renderSource(d: *Document) void {
        d.renderAs(d.edit.rendered());
    }

    /// Render with other settings than the edit's, to look at.
    pub fn renderAs(d: *Document, want: Rendered) void {
        _ = d.renderSome(want, null);
    }

    /// The same, but stops between two repairs when the time is up. Returns whether
    /// all is done; until then, `proxy` and `takeChanged` are of no use.
    pub fn renderSome(d: *Document, want: Rendered, until: ?Until) bool {
        if (std.meta.eql(d.rendered, want) and d.drawn) return true;
        const again = !d.drawn or !std.meta.eql(d.rendered.source, want.source) or !std.meta.eql(d.rendered.flat, want.flat) or !std.meta.eql(d.rendered.optics, want.optics);
        if (again or !std.meta.eql(d.rendered.mottle, want.mottle)) {
            d.dropPatches(0);
            d.forgetUndone();
            if (again) {
                d.forgetMottle();
                d.develop(want, d.pixels);
            }
            // Without enough memory it stays.
            d.evenOut(want.mottle) catch {};
            d.changed = .{ .x1 = d.source.info.width, .y1 = d.source.info.height };
        }
        const all = d.repairSome(want.heal, until);
        d.rendered = want;
        d.drawn = true;
        if (!all) {
            d.rendered.heal = editing.unfinished;
            return false;
        }
        d.proxy.update(d.pixels, d.source.info.width, d.changed.y0, d.changed.y1);
        return true;
    }

    /// Do beforehand what takes long the first time in `setMedium`.
    pub fn prepare(d: *Document, to: Medium) void {
        if (modes.of(to).levels == .each and d.allows(to)) d.measureOrigin() catch {};
    }

    /// Add a finished brush stroke to a mask.
    pub fn addStroke(d: *Document, index: usize, stroke: masks.Stroke) !void {
        const arena = d.arena.allocator();
        const m = &d.edit.masks.items[index];
        const all = try arena.alloc(masks.Stroke, m.strokes.len + 1);
        @memcpy(all[0..m.strokes.len], m.strokes);
        all[m.strokes.len] = stroke;
        all[m.strokes.len].points.xy = try arena.dupe([2]i32, stroke.points.xy);
        all[m.strokes.len].pressure.levels = try arena.dupe(u8, stroke.pressure.levels);
        m.strokes = all;
    }
};

/// How a picture that isn't of film starts: in the colors the camera saw, the
/// right way round, and white where the sensor is full.
fn digitalFrom(film: *const Edit, source: *const sensor.Source) Edit {
    var e = film.*;
    e.medium = .digital;
    // Photosites of different colors only agree on film without any.
    e.source.mode = .color;
    e.source.wb_r = source.info.as_shot[0];
    e.source.wb_b = source.info.as_shot[2];
    const usual: tone.Params = .{};
    e.tone.invert = false;
    e.tone.base = usual.base;
    e.tone.range = usual.range;
    e.geometry.mirror = false;
    return e;
}

// ---------------------------------------------------------------- tests

test "switching to color and back changes nothing else" {
    var d: Document = undefined;
    d.source = .{ .info = std.mem.zeroes(c.FcRawInfo) };
    d.source.info.as_shot = .{ 2, 1, 1.5 };
    d.initial = .{ .geometry = .init(300, 200, 0) };
    d.digital = digitalFrom(&d.initial, &d.source);
    d.color_digital = d.digital;
    d.color_digital.medium = .color_digital;
    d.color_digital.tone.toe = color.soft_end;
    d.color_digital.tone.shoulder = color.soft_end;
    var e = d.digital;
    e.tone.contrast = 0.3;
    e.tone.base = -0.2;
    e.source.wb_r = 1.8;
    e.source.mix = .{ 1, 0, 0 };
    const was = e;
    d.setMedium(&e, .color_digital);
    try std.testing.expect(e.medium == .color_digital and e.source.wb_r == 1.8 and e.tone.base == -0.2);
    try std.testing.expect(e.tone.toe == color.soft_end and e.tone.contrast == 0.3);
    d.setMedium(&e, .digital);
    try std.testing.expectEqual(was, e);
    // Neither a scanner nor a monochrome sensor has colors to show.
    d.source.info.mono = true;
    d.setMedium(&e, .color_digital);
    try std.testing.expectEqual(.digital, e.medium);
}

test "a picture that isn't of film starts anew where that matters" {
    // Only what `setMedium` needs.
    var d: Document = undefined;
    d.source = .{ .info = std.mem.zeroes(c.FcRawInfo) };
    d.source.info.as_shot = .{ 2, 1, 1.5 };
    d.initial = .{ .geometry = .init(300, 200, 1), .tone = .{ .base = -0.4, .range = 1.2 }, .source = .{ .wb_r = 1.1 } };
    d.initial.geometry.mirror = true;
    d.digital = digitalFrom(&d.initial, &d.source);
    d.digital.lens.distance = 100;

    var e = d.initial;
    e.tone.exposure = 1;
    e.original = .{ .enabled = true, .edges = 1, .bend = 0.05, .film = .whole(300, 200) };
    e.mottle.amount = 0.5;
    try std.testing.expect(e.optics().film.active and e.view().film.active and e.rendered().mottle.amount == 0.5);
    const film = e;
    d.setMedium(&e, .digital);
    try std.testing.expect(e.medium == .digital and !e.tone.invert and !e.geometry.mirror and e.source.mode == .color);
    try std.testing.expectEqual(@as(f32, 2), e.source.wb_r);
    try std.testing.expectEqual(@as(f32, 0), e.tone.base);
    try std.testing.expectEqual(@as(f32, 100), e.lens.distance);
    try std.testing.expectEqual(@as(f32, 1), e.tone.exposure);
    // Kept, but of no effect.
    try std.testing.expect(e.original.enabled and !e.optics().film.active and !e.view().film.active);
    try std.testing.expect(e.mottle.amount == 0.5 and e.rendered().mottle.amount == 0);
    d.setMedium(&e, .film);
    try std.testing.expectEqual(film, e);

    // A lens is only shifted in front of the picture itself.
    e.medium = .digital;
    e.lens.manual.amount = 1;
    e.lens.offset = .{ 5, 0 };
    e.lens.measure(50);
    try std.testing.expect(e.optics().center[0] > 0.55);
    e.medium = .film;
    try std.testing.expectEqual(@as(f32, 0.5), e.optics().center[0]);
    e = film;

    // What the user chose for the frame stays, and for the lens if the file
    // doesn't say.
    e.lens.distance = 2;
    e.geometry.flipHorizontal();
    d.setMedium(&e, .digital);
    try std.testing.expectEqual(@as(f32, 2), e.lens.distance);
    try std.testing.expect(!e.geometry.mirror);

    // The lens of the scan is not the one in the camera.
    d.digital.lens.path = @TypeOf(e.lens.path).from("file.lcp").?;
    d.digital.lens.enabled = true;
    e = d.initial;
    e.lens.path = @TypeOf(e.lens.path).from("chosen.lcp").?;
    d.setMedium(&e, .digital);
    try std.testing.expect(e.lens.enabled);
    try std.testing.expectEqualStrings("file.lcp", e.lens.path.slice());

    d.source.info.scanner = true;
    d.source.info.mono = true;
    var scan = d.initial;
    for ([_]Medium{ .digital, .color_digital, .color_film }) |to| d.setMedium(&scan, to);
    try std.testing.expectEqual(.film, scan.medium);
    // Unless the scan has colors, which are still of film.
    const three: [3]u16 = @splat(0);
    d.source.info.colors = &three;
    try std.testing.expect(d.allows(.color_film) and !d.allows(.color_digital) and !d.allows(.digital));
    // Of those that are pasted, one without them keeps its mode, and what goes with it.
    scan.source.sensor = .scan;
    var from = scan;
    from.medium = .color_film;
    const wanted: settings.Set = .initMany(&.{ .medium, .contrast });
    try std.testing.expectEqual(settings.Set.empty, d.unfit(&scan, &from, wanted));
    d.source.info.colors = null;
    try std.testing.expectEqual(settings.Set.initOne(.medium), d.unfit(&scan, &from, wanted));
}

test "repairs shown again are the ones that were hidden" {
    const gpa = std.testing.allocator;
    const w = 200;
    const film = try gpa.alloc(f16, w * 200);
    defer gpa.free(film);
    var random: std.Random.DefaultPrng = .init(1);
    for (film) |*p| p.* = @floatCast(0.4 + 0.1 * random.random().float(f32));
    const pixels = try gpa.dupe(f16, film);
    defer gpa.free(pixels);

    // Only what `repair` needs.
    var d: Document = undefined;
    d.gpa = gpa;
    d.pixels = pixels;
    d.source.info.width = w;
    d.patches = .empty;
    d.undone = .empty;
    d.changed = .{};
    defer {
        d.dropPatches(0);
        d.patches.deinit(gpa);
        d.forgetUndone();
        d.undone.deinit(gpa);
    }
    // They overlap, so the order matters.
    const at = [_][1][2]i32{ .{.{ 80, 80 }}, .{.{ 86, 80 }}, .{.{ 92, 84 }} };
    var list: [3]heal.Spot = undefined;
    for (&list, &at) |*s, *xy| s.* = .{ .radius = 8, .from = .{ 40, 30 }, .points = .{ .xy = xy } };
    d.repair(&list);
    const repaired = try gpa.dupe(f16, pixels);
    defer gpa.free(repaired);
    const kept = d.patches.items[2].before.ptr;

    d.repair(heal.none);
    try std.testing.expectEqualSlices(f16, film, pixels);
    d.repair(&list);
    try std.testing.expectEqualSlices(f16, repaired, pixels);
    try std.testing.expectEqual(kept, d.patches.items[2].before.ptr); // not made anew

    // Without the first, the others have to be made on other film.
    d.repair(list[1..]);
    const others = try gpa.dupe(f16, pixels);
    defer gpa.free(others);
    try std.testing.expectEqual(0, d.undone.items.len);
    d.repair(heal.none);
    d.forgetUndone();
    d.repair(list[1..]);
    try std.testing.expectEqualSlices(f16, others, pixels);
}
