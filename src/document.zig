//! An open scan: the pixels, the edit applied to them, and its undo history.
const std = @import("std");
const c = @import("c");
const mono = @import("mono.zig");
const color = @import("color.zig");
const white = @import("white.zig");
const camera_profile = @import("camera_profile.zig");
const chart = @import("tools/chart.zig");
const tone = @import("tone.zig");
const geo = @import("tools/frame/geometry.zig");
const analysis = @import("analysis.zig");
const sidecar = @import("sidecar.zig");
const lens = @import("tools/lens/correction.zig");
const masks = @import("tools/masks/masks.zig");
const hues = @import("tools/masks/hues.zig");
const curve = @import("tools/curve.zig");
const slices = @import("tools/slices.zig");
const fwg = @import("fwg.zig");
const srgb = @import("srgb.zig");
const detail = @import("tools/detail.zig");
const heal = @import("tools/heal/heal.zig");
const inpaint = @import("tools/heal/inpaint.zig");
const models = @import("models.zig");
const patching = @import("tools/heal/patch.zig");
const mottle = @import("tools/mottle.zig");
const noise = @import("tools/noise.zig");
const smart = @import("tools/smart_looks/looks.zig");
const crowd = @import("tools/smart_looks/crowd.zig");
const modes = @import("modes.zig");
const flat = @import("tools/flat/flat.zig");
const perspective = @import("tools/frame/perspective.zig");
const bend = @import("tools/lens/bend.zig");
const settings = @import("settings.zig");
const Vignette = @import("tools/vignette.zig").Vignette;
const lens_default = @import("tools/lens/default.zig");
const Start = @import("edits/start.zig").Start;
const Original = @import("tools/lens/original.zig").Original;
const Name = masks.Name;
const Metadata = @import("metadata.zig").Metadata;
const Filled = @import("metadata.zig").Filled;
const Paper = @import("proof.zig").Paper;
const hdr = @import("hdr.zig");

/// What the pixels depend on.
pub const Rendered = struct { source: mono.Settings, flat: flat.Use, optics: lens.Optics, mottle: mottle.Use, heal: heal.List };

/// Stands for the repairs in `rendered` while they are not all made. Never the same
/// as those of an edit.
const unfinished: heal.List = &.{.{ .radius = 0, .points = .{ .xy = &.{} } }};

/// When to stop for now, and let the app go on.
pub const Until = struct {
    io: std.Io,
    /// Milliseconds on the clock that only runs while awake.
    at: i64,

    pub fn in(io: std.Io, milliseconds: i64) Until {
        return .{ .io = io, .at = std.Io.Timestamp.now(io, .awake).toMilliseconds() + milliseconds };
    }
    fn passed(u: Until) bool {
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

/// Everything the user can change. Plain data, so undo is a list of copies. Only
/// the brush strokes and repairs are elsewhere, where they stay as long as the document.
const Toning = @import("tools/toning.zig").Toning;

/// What the camera took the picture of: film, to be turned into the picture on
/// it, or the scene itself. The last two are in color. The names are saved.
pub const Medium = enum { film, digital, color_film, color_digital };

pub const Edit = struct {
    /// Files from before there was a choice are all of film.
    medium: Medium = .film,
    source: mono.Settings = .{},
    /// What makes colors of what the camera saw, in digital pictures in color. The
    /// app calls it the process.
    camera_profile: camera_profile.Settings = .{},
    flat: flat.Settings = .{},
    tone: tone.Params = .{},
    /// What was measured in color film. Monochrome has `tone.base` and `tone.range`.
    colors: color.Measured = .{},
    /// How far the filters for color film are from those in `colors`.
    filtration: color.Filters = .{},
    /// On top of `tone.lift`, `gamma` and `gain`, for each color. Only in color.
    wheels: color.Wheels = .{},
    /// After `tone.curve`, for each color. Only in color.
    channel_curves: curve.Channels = .{},
    /// How strong the colors are. Only in color.
    chroma: color.Chroma = .{},
    /// Hue, saturation and density of some hues. Only in color.
    slices: slices.Slices = .{},
    /// How gently what the grade pushes above white runs into it, 0..1. Only in
    /// color, in place of `tone.shoulder`.
    roll_off: f32 = 0.5,
    geometry: geo.Geometry = .{},
    /// Of the lens that made the scan...
    lens: lens.Settings = .{},
    /// ...and of the one that exposed the film.
    original: Original = .{},
    vignette: Vignette = .{},
    toning: Toning = .{},
    /// After all the rest, on the screen only for now.
    hdr: hdr.Settings = .{},
    presence: detail.Presence = .{},
    detail: detail.Detail = .{},
    masks: masks.List = .{},
    /// Drawn on top of those, see `drawn`.
    smart: smart.List = .{},
    /// Evened out before the repairs, which may copy from anywhere.
    mottle: mottle.Settings = .{},
    /// That of the sensor. Only in digital pictures in color.
    noise: noise.Settings = .{},
    /// In the order they are made.
    heal: heal.List = heal.none,
    info: Metadata = .{},

    /// As it is to be drawn: with each of the Smart looks as one more mask. Nothing if that was done already.
    pub fn drawn(e: *const Edit) Edit {
        var out = e.*;
        out.smart = .{};
        const mode = modes.of(e.medium);
        if (!mode.has(.smart)) return out;
        for (e.smart.slice()) |*look| if (look.mask(mode.channels == .three)) |m| out.masks.lay(m);
        return out;
    }

    /// Everything done to the light before tone.
    pub fn optics(e: *const Edit) lens.Optics {
        var o = e.lens.optics();
        // The same lens made the picture of the light.
        if (e.isEven()) o.vignetting = 0;
        e.lens.manual.addTo(&o, e.tone.invert);
        e.nearLens().shiftLight(&o, e.geometry.src_w, e.geometry.src_h);
        if (modes.of(e.medium).has(.original)) o.film = e.original.light(e.geometry.src_w, e.geometry.src_h, e.tone.invert);
        return o;
    }

    /// Whether a flat field takes care of uneven light.
    pub fn isEven(e: *const Edit) bool {
        return e.flat.use().light.text.len > 0;
    }

    pub fn rendered(e: *const Edit) Rendered {
        var source = e.source;
        // In color this is only for masks that go by tones, and the neutral mode has no demosaic.
        if (modes.of(e.medium).channels == .three or source.mode == .neutral) source.demosaic = .linear;
        return .{ .source = source, .flat = e.flat.use(), .optics = e.optics(), .mottle = e.flecks(), .heal = if (modes.of(e.medium).has(.heal)) e.heal else heal.none };
    }

    /// The mottle to take away.
    pub fn flecks(e: *const Edit) mottle.Use {
        return if (modes.of(e.medium).has(.defects)) .of(e.mottle, e.tone.invert) else .{};
    }

    /// The noise to take away.
    pub fn grain(e: *const Edit) noise.Use {
        return if (modes.of(e.medium).has(.noise)) e.noise.use() else .{};
    }

    /// Which layers it takes to show this.
    pub fn layers(e: *const Edit) detail.Need {
        var need: detail.Need = .{ .invert = e.tone.invert };
        need.include(e.detail, .of(e.detail, e.presence));
        for (e.masks.slice()) |m| need.include(e.detail, m.grade.mix());
        return need;
    }

    pub fn view(e: *const Edit) geo.View {
        var v = e.scanView();
        if (modes.of(e.medium).has(.original)) v.film = e.original.warp(v.warp, e.geometry.src_w, e.geometry.src_h);
        return v;
    }

    /// With the film as it lies there, only the scan corrected.
    pub fn scanView(e: *const Edit) geo.View {
        return .{ .geometry = e.geometry, .warp = e.nearLens().warp(e.geometry.src_w, e.geometry.src_h) };
    }

    /// The lens next to the sensor, as far as it can be set in this mode.
    pub fn nearLens(e: *const Edit) lens.Settings {
        var out = e.lens;
        if (!modes.of(e.medium).shifts) out.offset = .{ 0, 0 };
        return out;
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

/// The picture in color, next to `Document.pixels`, which stay monochrome for
/// all that looks for film, lines and the like.
const Colors = struct {
    /// The scan in the colors of the camera, for the GPU to finish.
    planes: color.Planes,
    /// What it was made for.
    held: ?color.Scan = null,
    /// Changes whenever `planes` do.
    stamp: u32 = 0,
    /// Those in `planes`.
    repairs: heal.InColors = .{},
    /// The scan in small, the same finished, and how light that is, as
    /// `color.asLight` of its tones.
    small: [3]mono.Proxy,
    done: [3]mono.Proxy,
    seen: mono.Proxy,
    /// What `done` was made for.
    drawn: ?color.Key = null,
    /// What `done` and `seen` are in.
    drawn_in: fwg.Gamut = .srgb,
    /// Where the masks are, as large as `small`, and what those that go by tones
    /// were read from.
    raster: masks.Raster,
    read: ?Rendered = null,
    read_hues: ?color.Origin = null,
    /// Contrast between areas of `small`, if there is any to change.
    layers: ?detail.InColors = null,
    /// The scan they were made from, by `stamp`.
    layers_of: u32 = 0,
    /// The tables `done` was made with, for the GPU as well.
    curves: []color.Curves = &.{},

    fn init(gpa: std.mem.Allocator, w: usize, h: usize) !Colors {
        // Straight from the system, as they are large.
        const all = try std.heap.page_allocator.alloc(f16, w * h * 3);
        errdefer std.heap.page_allocator.free(all);
        var proxies: [7]mono.Proxy = undefined;
        var n: usize = 0;
        errdefer for (proxies[0..n]) |*p| p.deinit(gpa);
        for (&proxies) |*p| {
            p.* = try .init(gpa, w, h);
            n += 1;
        }
        return .{ .planes = .{ all[0 .. w * h], all[w * h ..][0 .. w * h], all[2 * w * h ..] }, .small = proxies[0..3].*, .done = proxies[3..6].*, .seen = proxies[6], .raster = .init(gpa, w, h, mono.Proxy.factor) };
    }
    /// How much of each mask there is at a place in the source.
    fn coverAt(s: *const Colors, e: *const Edit, room: *[masks.max]f32, x: f32, y: f32) []const f32 {
        for (room[0..e.masks.len], 0..) |*v, m| v.* = s.raster.sample(m, .{ .x = x, .y = y });
        return room[0..e.masks.len];
    }
    /// The scan there, at `i` in `small`, with what changes contrast between areas.
    fn lightAt(s: *const Colors, e: *const Edit, f: *const color.Finish, cover: []const f32, i: usize, x: f32, y: f32) [3]f32 {
        var light: [3]f32 = .{ s.small[0].data[i], s.small[1].data[i], s.small[2].data[i] };
        if (s.layers) |*l| color.changePixel(&light, l, f, e, cover, .{ .x = x, .y = y });
        return light;
    }

    /// What finished colors depend on, with the noise as it was taken away.
    fn keyOf(s: *const Colors, e: *const Edit) color.Key {
        var out: color.Key = .of(e);
        out.scan.noise = s.held.?.noise;
        return out;
    }

    fn deinit(s: *Colors, gpa: std.mem.Allocator) void {
        std.heap.page_allocator.free(s.planes[0].ptr[0 .. s.planes[0].len * 3]);
        for (&s.small, &s.done) |*p, *q| {
            p.deinit(gpa);
            q.deinit(gpa);
        }
        s.seen.deinit(gpa);
        s.raster.deinit();
        if (s.layers) |*l| l.deinit();
        gpa.free(s.curves);
        s.repairs.deinit(gpa);
    }
};

pub const Document = struct {
    gpa: std.mem.Allocator,
    path: [:0]u8,
    source: mono.Source,
    /// `source` as if the light had been even, and what light that is for.
    flattened: ?mono.Flattened = null,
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
    proxy: mono.Proxy,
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
        var source: mono.Source = .init(info, raw);
        errdefer source.deinit();

        const pixels = try gpa.alloc(f16, @as(usize, info.width) * info.height);
        errdefer gpa.free(pixels);
        var proxy: mono.Proxy = try .init(gpa, info.width, info.height);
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
        };
        filmFromFile(&start, info.polarity);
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
        d.color_digital.source.wb_r, d.color_digital.source.wb_b = white.startOf(&d.source.info);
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
            if (modes.of(d.edit.medium).channels == .three) d.drawColors(&d.edit, false, .srgb) catch {};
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
        filmFromFile(&d.start, d.source.info.polarity);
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

    fn possible(d: *const Document, from: *const Edit, parts: settings.Set) settings.Set {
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
        // The levels were measured without a flat field.
        if (modes.of(to).film and e.isEven()) d.measureLevels(e) catch {};
    }

    /// The edit with one tool set back.
    pub fn withReset(d: *const Document, s: settings.Section) Edit {
        var e = d.edit;
        settings.reset(&e, d.origin(), s);
        // What the scanner was told about the film is not the user's doing.
        if (s == .film) filmFromFile(&e, d.source.info.polarity);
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

    fn freeVersions(d: *Document) void {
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
            d.rendered.heal = unfinished;
            return false;
        }
        d.proxy.update(d.pixels, d.source.info.width, d.changed.y0, d.changed.y1);
        return true;
    }

    /// Bring `colors` up to date for an edit of such a mode. `quick` is for while a
    /// control is dragged: then another white balance only scales the scan.
    /// Thumbnails need sRGB, and the scopes what exports are in.
    pub fn drawColors(d: *Document, edit: *const Edit, quick: bool, gamut: fwg.Gamut) !void {
        const e = &edit.drawn();
        const s = try d.scanColors(e, quick);
        const key = s.keyOf(e);
        if (s.drawn) |now| if (s.drawn_in == gamut and std.meta.eql(now, key)) return;
        var in: [3][]const f32 = undefined;
        var out: [3][]f32 = undefined;
        for (&in, &out, &s.small, &s.done) |*i, *o, *small, *done| {
            i.* = small.data;
            o.* = done.data;
        }
        s.drawn = null; // in case this fails halfway
        if (e.masks.readsTones() and (s.read == null or !std.meta.eql(s.read.?, d.rendered))) {
            const r = &s.raster.reading;
            s.read = null;
            r.guide.deinit(d.gpa);
            r.stamp +%= 1;
            r.guide = try .fromSmall(d.gpa, d.proxy.data, d.proxy.w, @floatFromInt(d.source.info.width));
            s.read = d.rendered;
        }
        if (e.masks.readsColors()) {
            const from: color.Origin = .of(e, s.held.?);
            if (s.read_hues == null or !std.meta.eql(s.read_hues.?, from)) {
                s.raster.reading.setHues(d.gpa, try .of(d.gpa, &.from(&d.source, e, s.held.?.wb), f32, in, s.small[0].w, 1, mono.Proxy.factor));
                s.read_hues = from;
            }
        }
        s.raster.reading.tone = e.tone;
        try s.raster.drawAll(&e.masks);
        const cover: color.Cover = .{ .raster = &s.raster, .step = mono.Proxy.factor };
        var finish: color.Finish = .from(&d.source, e, s.held.?.wb);
        finish.gamut = gamut;
        const n = s.small[0].data.len;
        var changed: []f32 = &.{};
        defer d.gpa.free(changed);
        const present = color.hasPresence(e);
        const tones = color.tonesFor(&finish, e);
        if (s.layers) |*l| if (!present or s.layers_of != s.stamp or !std.meta.eql(l.tones, tones)) {
            l.deinit();
            s.layers = null;
        };
        if (present) {
            changed = try d.gpa.alloc(f32, 3 * n);
            var own: [3][]f32 = undefined;
            for (&own, &in, 0..) |*o, *i, k| {
                o.* = changed[k * n ..][0..n];
                @memcpy(o.*, i.*);
            }
            if (s.layers == null) {
                s.layers = try .fromSmall(d.gpa, in, finish.full, s.small[0].w, @floatFromInt(d.source.info.width), tones);
                s.layers_of = s.stamp;
            }
            color.changeArea(f32, own, &s.layers.?, s.small[0].w, &finish, e, cover, .{ .x1 = s.small[0].w, .y1 = s.small[0].h });
            for (&in, own) |*i, o| i.* = o;
        }
        if (s.curves.len != 1 + e.masks.len) {
            d.gpa.free(s.curves);
            s.curves = &.{};
            s.curves = try d.gpa.alloc(color.Curves, 1 + e.masks.len);
        }
        color.Curves.bakeAll(s.curves, &finish);
        finish.runWith(s.curves, f32, f32, in, s.small[0].w, 0, 0, out, s.small[0].w, cover);
        color.see(&s.done, gamut, &s.seen);
        s.drawn = key;
        s.drawn_in = gamut;
    }

    /// Another edit of the picture in color, drawn from every so many pixels of the small
    /// copy, so that its longer side has about `long`. For as long as the scan stays as it is.
    pub fn sketch(d: *const Document, gpa: std.mem.Allocator, edit: *const Edit, long: usize) !Sketch {
        const e = &edit.drawn();
        const s = if (d.colors) |*s| s else return error.NotDrawn;
        const held = s.held orelse return error.NotDrawn;
        const src_w = d.source.info.width;
        const step = @max(1, @max(s.small[0].w, s.small[0].h) / long);
        const w = @max(2, s.small[0].w / step);
        const h = @max(2, s.small[0].h / step);
        const n = w * h;
        const all = try gpa.alloc(f32, 3 * n);
        defer gpa.free(all);
        var in: [3][]f32 = undefined;
        for (&in, &s.small, 0..) |*o, *p, k| {
            o.* = all[k * n ..][0..n];
            for (o.*, 0..) |*v, i| {
                const x0 = @min(p.w - 1, i % w * step);
                const y0 = @min(p.h - 1, i / w * step);
                const x1 = @min(p.w, x0 + step);
                const y1 = @min(p.h, y0 + step);
                var sum: f32 = 0;
                for (y0..y1) |y| for (p.data[y * p.w + x0 .. y * p.w + x1]) |u| {
                    sum += u;
                };
                v.* = sum / @as(f32, @floatFromInt((x1 - x0) * (y1 - y0)));
            }
        }
        const factor = mono.Proxy.factor * step;
        const finish: color.Finish = .from(&d.source, e, held.wb);
        var raster: masks.Raster = .init(gpa, src_w, d.source.info.height, factor);
        defer raster.deinit();
        raster.reading.tone = e.tone;
        if (e.masks.readsTones()) raster.reading.guide = try .fromSmall(gpa, d.proxy.data, d.proxy.w, @floatFromInt(src_w));
        if (e.masks.readsColors()) raster.reading.setHues(gpa, try .of(gpa, &finish, f32, in, w, 1, @floatFromInt(factor)));
        try raster.drawAll(&e.masks);
        const cover: color.Cover = .{ .raster = &raster, .step = @floatFromInt(factor) };
        if (color.hasPresence(e)) {
            var layers: detail.InColors = try .fromSmall(gpa, in, finish.full, w, @floatFromInt(w * factor), color.tonesFor(&finish, e));
            defer layers.deinit();
            color.changeArea(f32, in, &layers, w, &finish, e, cover, .{ .x1 = w, .y1 = h });
        }
        const curves = try gpa.alloc(color.Curves, 1 + e.masks.len);
        defer gpa.free(curves);
        color.Curves.bakeAll(curves, &finish);
        var out: Sketch = .{ .planes = undefined, .scale = 1 / @as(f32, @floatFromInt(step)) };
        const done = try gpa.alloc(f32, 3 * n);
        var to: [3][]f32 = undefined;
        for (&to, &out.planes, 0..) |*o, *p, k| {
            o.* = done[k * n ..][0..n];
            p.* = .{ .w = w, .h = h, .data = o.* };
        }
        finish.runWith(curves, f32, f32, in, w, 0, 0, to, w, cover);
        return out;
    }

    /// The scan in the colors of the camera, if it is there.
    pub fn cameraPlanes(d: *const Document) ?[3][]const f16 {
        const s = if (d.colors) |*s| s else return null;
        if (s.held == null) return null;
        return .{ s.planes[0], s.planes[1], s.planes[2] };
    }

    /// From those colors, made smaller, to linear light on a screen, for an edit without its
    /// masks or anything that goes by what is around a place.
    pub fn finishPlain(d: *const Document, gpa: std.mem.Allocator, edit: *const Edit, planes: [3][]f32, w: usize) !void {
        const held = (d.colors orelse return error.NotDrawn).held orelse return error.NotDrawn;
        var e = edit.*;
        e.masks = .{};
        const finish: color.Finish = .from(&d.source, &e, held.wb);
        var raster: masks.Raster = .init(gpa, 8, 8, 8);
        defer raster.deinit();
        try raster.drawAll(&e.masks);
        const curves = try gpa.alloc(color.Curves, 1);
        defer gpa.free(curves);
        color.Curves.bakeAll(curves, &finish);
        finish.runWith(curves, f32, f32, .{ planes[0], planes[1], planes[2] }, w, 0, 0, planes, w, .{ .raster = &raster, .step = 1 });
        for (planes) |p| for (p) |*v| {
            v.* = srgb.toLight(std.math.clamp(v.*, 0, 1));
        };
    }

    pub const Sketch = struct {
        planes: [3]mono.Proxy,
        /// From pixels of the usual small copy to its own.
        scale: f32,

        pub fn deinit(s: *const Sketch, gpa: std.mem.Allocator) void {
            gpa.free(s.planes[0].data.ptr[0 .. 3 * s.planes[0].data.len]);
        }
    };

    /// Keeps where something is for the looks that need it, without a step to undo, as it is what was asked for before.
    pub fn setFound(d: *Document, target: smart.Target, where: crowd.Place) void {
        const v = d.version();
        const same = std.meta.eql(d.edit, v.history.items[v.position]);
        d.edit.smart.tell(target, where);
        if (same) v.history.items[v.position] = d.edit;
    }

    /// The scan in color with its repairs, unless it is there.
    fn scanColors(d: *Document, e: *const Edit, quick: bool) !*Colors {
        const w = d.source.info.width;
        const h = d.source.info.height;
        if (d.colors == null) d.colors = try .init(d.gpa, w, h);
        const s = &d.colors.?;
        var want: color.Scan = .of(e);
        want.noise = d.removable(want.noise);
        const there = if (s.held) |*now| std.meta.eql(now.*, want) or quick and now.isNear(&want) else false;
        if (!there) {
            d.scanWithout(e, &want.noise, s.planes);
            s.held = want;
            s.repairs.restart(d.gpa, w, h);
        }
        const r = &s.repairs;
        // Whatever was done until it failed shows.
        defer if (!r.for_small.isEmpty()) {
            s.drawn = null;
            s.stamp +%= 1;
            for (&s.small, s.planes) |*p, plane| p.update(plane, w, r.for_small.y0, r.for_small.y1);
            r.for_small = .{};
        };
        try r.bring(d.gpa, s.planes, w, e.rendered().heal);
        return s;
    }

    /// The colors that masks go by, for an edit that was drawn.
    pub fn huesOf(d: *const Document, gpa: std.mem.Allocator, e: *const Edit) !hues.Guide {
        const s = &d.colors.?;
        const step = masks.Raster.detail;
        return .of(gpa, &.from(&d.source, e, s.held.?.wb), f16, .{ s.planes[0], s.planes[1], s.planes[2] }, d.source.info.width, step, 1);
    }

    /// The finished tone, as light as the colors are, at a place in the source,
    /// for an edit that may be another than the one drawn. Null in monochrome.
    pub fn toneOfColors(d: *const Document, e: *const Edit, x: f32, y: f32) ?f32 {
        return color.greyOf(d.finishedColor(e, .srgb, x, y) orelse return null);
    }

    /// How far the scan there is above the white point, in stops, or below if negative.
    /// Null in monochrome.
    pub fn stopsOfColors(d: *const Document, e: *const Edit, x: f32, y: f32) ?f32 {
        const s = if (d.colors) |*s| s else return null;
        const i = s.small[0].index(x, y) orelse return null;
        const f: color.Finish = .from(&d.source, e, (s.held orelse return null).wb);
        return f.stops(.{ s.small[0].data[i], s.small[1].data[i], s.small[2].data[i] });
    }

    /// The finished color there, in sRGB or Display P3.
    pub fn finishedColor(d: *const Document, e: *const Edit, gamut: fwg.Gamut, x: f32, y: f32) ?[3]f32 {
        const s = if (d.colors) |*s| s else return null;
        const i = s.small[0].index(x, y) orelse return null;
        var f: color.Finish = .from(&d.source, e, (s.held orelse return null).wb);
        f.gamut = gamut;
        var room: [masks.max]f32 = undefined;
        const cover = s.coverAt(e, &room, x, y);
        return f.pixel(s.lightAt(e, &f, cover, i, x, y), cover);
    }

    /// Find the white balance and the matrix with a chart that is in this place in the
    /// source. Null while there is no scan in color.
    pub fn matchChart(d: *const Document, quad: chart.Quad) ?chart.Error!chart.Match {
        const s = if (d.colors) |*s| s else return null;
        const held = s.held orelse return null;
        return chart.match(.{ s.planes[0], s.planes[1], s.planes[2] }, d.source.info.width, held.wb, quad);
    }

    /// The tone that the curve of one channel gets at a place in the source, 0 being red, for
    /// an edit without that curve. Of masks only what they do to the scan, as their grades
    /// come later.
    pub fn toneOfChannel(d: *const Document, e: *const Edit, x: f32, y: f32, channel: usize) ?f32 {
        const s = if (d.colors) |*s| s else return null;
        const i = s.small[0].index(x, y) orelse return null;
        const f: color.Finish = .from(&d.source, e, (s.held orelse return null).wb);
        var room: [masks.max]f32 = undefined;
        return f.channelsOf(s.lightAt(e, &f, s.coverAt(e, &room, x, y), i, x, y))[channel];
    }

    /// What the picture in color looks like from afar, for scopes and
    /// thumbnails: to be shown with `color.plain`. Null in monochrome.
    pub fn seen(d: *const Document) ?*const mono.Proxy {
        if (modes.of(d.edit.medium).channels == .one) return null;
        return if (d.colors) |*s| &s.seen else null;
    }

    /// Do beforehand what takes long the first time in `setMedium`.
    pub fn prepare(d: *Document, to: Medium) void {
        if (modes.of(to).levels == .each and d.allows(to)) d.measureOrigin() catch {};
    }

    /// Whether the picture in color is drawn as this edit has it.
    pub fn showsColors(d: *const Document, edit: *const Edit) bool {
        const e = &edit.drawn();
        const s = if (d.colors) |*s| s else return false;
        const held = s.held orelse return false;
        // Noise can't be seen from afar, and may still have to be found.
        var want: color.Scan = .of(e);
        want.noise = held.noise;
        return std.meta.eql(s.drawn, @as(?color.Key, s.keyOf(e))) and std.meta.eql(held, want);
    }

    /// What of the noise can be taken away as yet.
    fn removable(d: *const Document, wanted: noise.Use) noise.Use {
        if (wanted.isNone()) return .{};
        const found = if (d.noise) |*f| f else return .{};
        var out = wanted;
        out.detail = found.detail; // another has to be found first
        out.ai = found.ai;
        out.model = found.model_name;
        return out;
    }

    /// The scan in color, without repairs.
    pub fn scanWithout(d: *Document, e: *const Edit, use_: *const noise.Use, out: color.Planes) void {
        const even = e.flat.use();
        if (!use_.isNone()) quiet: {
            const clean = d.noise.?.without(&d.source, use_.*) catch break :quiet;
            defer clean.deinit();
            const flattened = clean.source.flatten(d.gpa, even) catch break :quiet;
            defer if (flattened) |f| f.deinit();
            return color.scan(d.gpa, if (flattened) |*f| &f.source else &clean.source, e, out);
        }
        color.scan(d.gpa, d.evened(even), e, out);
    }

    /// Whether the noise has to be found first, to show this as it is.
    pub fn lacksNoise(d: *const Document, e: *const Edit) bool {
        const want = e.grain();
        if (want.isNone() or d.noiseless) return false;
        return if (d.noise) |*f| !want.isAlike(.{ .detail = f.detail, .ai = f.ai, .model = f.model_name }) else true;
    }

    /// Takes what `denoiser.find` found. Null if there is nothing it could go by.
    pub fn setNoise(d: *Document, found: ?noise.Found) void {
        d.noiseless = found == null;
        if (found == null) return;
        if (d.noise) |f| f.deinit();
        d.noise = found;
        if (d.colors) |*s| if (s.held) |*held| {
            // What it was made with is gone.
            if (!held.noise.isNone()) held.noise.detail = -1;
        };
    }

    /// Has it found again with AI if something stood in for that, as a model came.
    pub fn retryNoise(d: *Document) void {
        if (d.noise) |*f| if (f.stand_in) |why| if (why != .no_mosaic) {
            f.ai = false;
        };
    }

    /// Settings for as much noise as there is to be seen in the picture as it is graded.
    /// Null if it can't be measured.
    pub fn measureNoise(d: *Document, e: *const Edit) !?noise.Settings {
        const model = if (d.noise) |*f| f.model else try noise.Model.measure(d.gpa, &d.source) orelse return null;
        const s = try d.scanColors(e, false);
        const finish: color.Finish = .from(&d.source, e, s.held.?.wb);
        var out: noise.Settings = .suited(color.visibleNoise(&finish, &model, &d.source, &s.small));
        out.detail = e.noise.detail;
        out.ai = e.noise.ai;
        out.model = e.noise.model;
        return out;
    }

    /// The finished picture in small, one copy for each color. Null in
    /// monochrome, or if it isn't drawn.
    pub fn finished(d: *const Document) ?*const [3]mono.Proxy {
        if (modes.of(d.edit.medium).channels == .one) return null;
        return if (d.colors) |*s| if (s.drawn != null) &s.done else null else null;
    }

    fn measureOrigin(d: *Document) !void {
        if (!d.color_film.colors.measured) try d.measureColors(&d.color_film);
    }

    /// The levels and balance of color film, inside the crop.
    fn measureColors(d: *Document, e: *Edit) !void {
        // The start of a picture has often been measured just before.
        const known = &d.color_film;
        if (known.colors.measured and std.meta.eql(known.geometry, e.geometry) and std.meta.eql(known.rendered(), e.rendered())) {
            if (known.tone.invert == e.tone.invert) {
                e.colors = known.colors;
                return;
            }
        }
        const frame = try d.filmFrame(e) orelse return;
        const s = try d.scanColors(e, false);
        e.colors = try color.measure(d.gpa, &d.source, &s.small, e.view(), frame, .{ e.source.wb_r, e.source.wb_b }, e.tone.invert) orelse return;
    }

    /// Where the film is inside the crop, in color. Null if none can be found.
    fn filmFrame(d: *Document, e: *const Edit) !?geo.Rect {
        d.renderAs(e.rendered());
        if (!e.tone.invert) return try analysis.slideFrame(d.gpa, &d.proxy, e.view());
        return (try analysis.measureFilm(d.gpa, &d.proxy, e.view()) orelse return null).frame;
    }

    /// The film in the picture as it is now, whatever levels it was given, with
    /// light at `n` times `n` places of it in `sample`. Null if there is none.
    pub fn measureFilmColors(d: *Document, sample: [][3]f32, n: usize) !?color.Measured {
        var e = d.edit;
        e.colors.measured = false;
        try d.measureColors(&e);
        if (!e.colors.measured) return null;
        const frame = try d.filmFrame(&e) orelse return null;
        // Without the edges, as when measuring.
        color.sampleFilm(&d.source, &(try d.scanColors(&e, false)).small, e.view(), frame, sample, n, 0.05);
        return e.colors;
    }

    /// How much of `list` is made, while `renderSome` is not done.
    pub fn repairedShare(d: *const Document, list: heal.List) f32 {
        return @min(1, @as(f32, @floatFromInt(d.patches.items.len)) / @as(f32, @floatFromInt(@max(1, list.len))));
    }

    /// Take away mottle from `pixels`, which hold no repairs. What was found is
    /// kept, so that only the first time takes long.
    fn evenOut(d: *Document, use_: mottle.Use) !void {
        if (use_.amount == 0) {
            if (d.mottled) |from| @memcpy(d.pixels, from);
            return;
        }
        errdefer if (d.mottled) |from| @memcpy(d.pixels, from);
        const found = try d.findMottle(use_.negative);
        try mottle.apply(d.gpa, found, use_.amount, d.mottled.?, d.pixels, d.source.info.width);
    }

    /// Without changing `pixels`. They may hold repairs.
    fn findMottle(d: *Document, negative: bool) !mottle.Field {
        if (d.mottled == null) {
            const bare = try d.gpa.dupe(f16, d.pixels);
            var i = d.patches.items.len;
            while (i > 0) {
                i -= 1;
                d.patches.items[i].undo(bare, d.source.info.width);
            }
            d.mottled = bare;
        }
        if (d.flecks) |f| {
            if (f.negative == negative) return f;
            f.deinit(d.gpa);
            d.flecks = null;
        }
        const found = try mottle.find(d.gpa, d.mottled.?, d.source.info.width, negative);
        d.flecks = found;
        d.flecks_stamp +%= 1;
        return found;
    }

    /// How many stops to add to `pixels`, for each stop of mottle, so that they
    /// look nearly as if rendered with other settings. Null if more than the
    /// amount of mottle to take away is different. Much quicker than `renderAs`,
    /// for while the amount is being changed; repairs stay as they are.
    pub fn mottleAhead(d: *Document, want: Rendered) ?f32 {
        var same = d.rendered;
        same.mottle = want.mottle;
        if (!d.drawn or !std.meta.eql(same, want)) return null;
        const use_ = if (want.mottle.amount > 0) want.mottle else d.rendered.mottle;
        if (use_.amount == 0) return null;
        const found = d.findMottle(use_.negative) catch return null;
        return found.stops(want.mottle.amount) - found.stops(d.rendered.mottle.amount);
    }

    fn forgetMottle(d: *Document) void {
        if (d.mottled) |p| d.gpa.free(p);
        if (d.flecks) |f| f.deinit(d.gpa);
        d.mottled = null;
        d.flecks = null;
    }

    /// Everything but evening out mottle and the repairs, into `out`.
    pub fn develop(d: *Document, want: Rendered, out: []f16) void {
        const source = d.evened(want.flat);
        source.render(d.gpa, want.source, want.optics, out) catch {
            // Only CA correction needs memory of its own; go on without it.
            var rest = want.optics;
            rest.ca = false;
            source.render(d.gpa, want.source, rest, out) catch unreachable;
        };
    }

    /// The scan with the light evened out.
    pub fn evened(d: *Document, use_: flat.Use) *const mono.Source {
        if (use_.light.text.len == 0) return &d.source;
        if (!std.meta.eql(d.flattened_for, use_)) {
            if (d.flattened) |f| f.deinit();
            d.flattened = null;
            d.flattened_for = use_;
            d.flattened = d.source.flatten(d.gpa, use_) catch null;
        }
        return if (d.flattened) |*f| &f.source else &d.source;
    }

    /// Take back repairs up to where the lists differ, and go on from there.
    fn repair(d: *Document, list: heal.List) void {
        _ = d.repairSome(list, null);
    }

    /// Makes at least one. Returns false if there are more to make.
    fn repairSome(d: *Document, list: heal.List, until: ?Until) bool {
        var keep: usize = 0;
        while (keep < @min(list.len, d.patches.items.len) and std.meta.eql(list[keep], d.patches.items[keep].spot)) keep += 1;
        d.dropPatches(keep);
        for (list[keep..]) |spot| {
            d.patches.ensureUnusedCapacity(d.gpa, 1) catch return true;
            if (d.undone.getLastOrNull()) |next| if (std.meta.eql(next.spot, spot)) {
                next.swap(d.pixels, d.source.info.width);
                d.patches.appendAssumeCapacity(next);
                _ = d.undone.pop();
                d.changed = d.changed.join(next.area);
                continue;
            };
            // The others were made on top of another one.
            d.forgetUndone();
            const patch = heal.apply(d.gpa, d.pixels, d.source.info.width, spot) catch return true;
            d.patches.appendAssumeCapacity(patch);
            d.changed = d.changed.join(patch.area);
            if (until) |u| if (d.patches.items.len < list.len and u.passed()) return false;
        }
        return true;
    }

    fn dropPatches(d: *Document, keep: usize) void {
        while (d.patches.items.len > keep) {
            const patch = d.patches.pop().?;
            patch.swap(d.pixels, d.source.info.width);
            d.changed = d.changed.join(patch.area);
            d.undone.append(d.gpa, patch) catch {
                patch.deinit(d.gpa);
                d.forgetUndone();
            };
        }
    }

    fn forgetUndone(d: *Document) void {
        for (d.undone.items) |p| p.deinit(d.gpa);
        d.undone.clearRetainingCapacity();
    }

    /// What has to be sent to the GPU again.
    pub fn takeChanged(d: *Document) heal.Area {
        defer d.changed = .{};
        return d.changed;
    }

    /// Repair a speck, or along a line. Returns whether film was found to do
    /// it with.
    /// `model` is the one to fill it with, or empty to copy.
    pub fn addHeal(d: *Document, radius: f32, points: []const [2]i32, model: models.Name) !bool {
        return try d.addHeals(&.{.{ .radius = radius, .model = model, .points = .{ .xy = points } }}) == 1;
    }

    /// Take away what drying left along a line. Returns false if there is no line
    /// to be seen under the stroke.
    pub fn addDrying(d: *Document, radius: f32, points: []const [2]i32) !bool {
        return try d.addHeals(&.{.{ .kind = .drying, .radius = radius, .points = .{ .xy = points } }}) == 1;
    }

    /// Take away what was spilled under a stroke. Returns false if nothing stands out.
    pub fn addSpill(d: *Document, radius: f32, points: []const [2]i32) !bool {
        return try d.addHeals(&.{.{ .kind = .spill, .radius = radius, .points = .{ .xy = points } }}) == 1;
    }

    /// Take away the edge under a stroke. Returns false if there is none.
    pub fn addEdge(d: *Document, radius: f32, points: []const [2]i32) !bool {
        return try d.addHeals(&.{.{ .kind = .edge, .radius = radius, .points = .{ .xy = points } }}) == 1;
    }

    /// Take away a round patch near a circle, from its middle and radius. Returns
    /// what was found there.
    pub fn addPatch(d: *Document, middle: geo.Vec, radius: f32) !std.meta.Tag(patching.Found) {
        d.renderSource();
        return d.addFound(try patching.find(d.gpa, d.arena.allocator(), d.pixels, d.source.info.width, middle, radius));
    }

    /// The same for one near a rectangle, drawn no more than `loose` pixels off.
    pub fn addBox(d: *Document, box: patching.Box, loose: f32) !std.meta.Tag(patching.Found) {
        d.renderSource();
        return d.addFound(try patching.findBox(d.gpa, d.arena.allocator(), d.pixels, d.source.info.width, box, loose));
    }

    fn addFound(d: *Document, found: patching.Found) !std.meta.Tag(patching.Found) {
        const arena = d.arena.allocator();
        if (found != .patch) return found;
        const spot = found.patch;
        errdefer d.repair(d.edit.heal);
        const list = try arena.alloc(heal.Spot, d.edit.heal.len + 1);
        @memcpy(list[0..d.edit.heal.len], d.edit.heal);
        list[list.len - 1] = spot;
        d.repair(list);
        if (d.patches.items.len < list.len) return error.OutOfMemory;
        if (!d.patches.getLast().found) {
            d.repair(d.edit.heal);
            return .none;
        }
        d.edit.heal = list;
        return .patch;
    }

    /// Make several repairs, whose sources are still to be found. Returns how
    /// many could be made: there has to be film for them, or something to take away.
    pub fn addHeals(d: *Document, wanted: heal.List) !usize {
        var m = try d.startMending(wanted);
        defer d.dropMending(&m);
        _ = try d.mendSome(&m, null);
        try d.finishMending(&m);
        return m.made;
    }

    /// Do what `addHeals` does a little at a time: call `mendSome` until it returns
    /// true, then `finishMending`. `wanted` has to stay, and the repairs of the edit have
    /// to stay as they are. In any case, `dropMending` comes last.
    pub fn startMending(d: *Document, wanted: heal.List) !Mending {
        var m: Mending = .{ .wanted = wanted, .had = d.edit.heal.len };
        try m.list.appendSlice(d.gpa, d.edit.heal);
        return m;
    }

    pub fn dropMending(d: *Document, m: *Mending) void {
        m.list.deinit(d.gpa);
    }

    pub fn finishMending(d: *Document, m: *const Mending) !void {
        if (m.list.items.len > m.had) d.edit.heal = try d.arena.allocator().dupe(heal.Spot, m.list.items);
    }

    pub fn mendSome(d: *Document, m: *Mending, until: ?Until) !bool {
        const arena = d.arena.allocator();
        // Others may have looked at the picture with something hidden meanwhile.
        var now = d.rendered;
        now.heal = d.edit.heal;
        if (m.at == 0 or !std.meta.eql(now, d.edit.rendered())) d.renderSource();
        // Undo what was done to the pixels only.
        errdefer d.repair(d.edit.heal);
        const list = &m.list;
        d.repair(list.items);
        // If nothing could be repaired, all is as it was.
        const whole = m.at == 0;
        d.rendered.heal = unfinished;
        next: for (m.wanted[m.at..]) |w| {
            if (until) |u| if (m.at > 0 and u.passed()) return false;
            m.at += 1;
            if (w.kind != .film) {
                var spot = w;
                spot.points.xy = try arena.dupe([2]i32, w.points.xy);
                try list.append(d.gpa, spot);
                d.repair(list.items);
                if (d.patches.items.len < list.items.len) return error.OutOfMemory;
                if (d.patches.getLast().found) m.made += 1 else {
                    _ = list.pop();
                    d.repair(list.items);
                }
                continue;
            }
            var rest = w.points.xy;
            while (true) {
                const n = heal.pieceLength(rest, if (w.isAi()) inpaint.longest else heal.longest);
                var spot: heal.Spot = .{ .radius = w.radius, .model = w.model, .points = .{ .xy = rest[0..n] } };
                spot.from = try d.sourceFor(spot, list.items, &.{}) orelse if (w.isAi()) .{ 0, 0 } else continue :next;
                spot.points.xy = try arena.dupe([2]i32, spot.points.xy);
                try list.append(d.gpa, spot);
                d.repair(list.items); // the next one may copy from it
                if (n == rest.len) break;
                rest = rest[n - 1 ..];
            }
            m.made += 1;
        }
        if (whole and list.items.len == m.had) d.rendered.heal = d.edit.heal;
        return true;
    }

    pub fn removeHeal(d: *Document, index: usize) !void {
        const old = d.edit.heal;
        if (old.len == 1) {
            d.edit.heal = heal.none;
            return;
        }
        const list = try d.arena.allocator().alloc(heal.Spot, old.len - 1);
        @memcpy(list[0..index], old[0..index]);
        @memcpy(list[index..], old[index + 1 ..]);
        d.edit.heal = list;
    }

    /// Make a repair with other film.
    pub fn setHealSource(d: *Document, index: usize, from: [2]i32) !void {
        if (std.meta.eql(d.edit.heal[index].from, from)) return;
        const list = try d.arena.allocator().dupe(heal.Spot, d.edit.heal);
        list[index].from = from;
        d.edit.heal = list;
    }

    /// Have all repairs with AI made with this model.
    pub fn changeHealModels(d: *Document, model: models.Name) !void {
        const list = try d.arena.allocator().dupe(heal.Spot, d.edit.heal);
        for (list) |*s| if (s.isAi()) {
            s.model = model;
        };
        d.edit.heal = list;
    }

    /// Has repairs with AI made again, as a model came or went.
    pub fn retryHeal(d: *Document) void {
        for (d.edit.heal) |*s| if (s.isAi()) {
            if (d.colors) |*k| k.held = null;
            return;
        };
    }

    /// Where to copy from for a repair made after those in `before`, which `pixels` have
    /// already. In color it goes by the colors.
    fn sourceFor(d: *Document, spot: heal.Spot, before: heal.List, tried: []const [2]i32) !?[2]i32 {
        const w = d.source.info.width;
        if (modes.of(d.edit.medium).channels == .one) return heal.findSource(d.gpa, &.{d.pixels}, w, spot, tried);
        var e = d.edit;
        e.heal = before;
        const planes = (try d.scanColors(&e, true)).planes;
        return heal.findSource(d.gpa, &.{ planes[0], planes[1], planes[2] }, w, spot, tried);
    }

    /// Film for a repair that is not in `tried`.
    pub fn otherSource(d: *Document, index: usize, tried: []const [2]i32) !?[2]i32 {
        // As the picture was when it was made.
        var want = d.edit.rendered();
        want.heal = want.heal[0..index];
        d.renderAs(want);
        return d.sourceFor(d.edit.heal[index], want.heal, tried);
    }

    pub fn autoLevels(d: *Document) !void {
        try d.measureLevels(&d.edit);
    }

    fn measureLevels(d: *Document, e: *Edit) !void {
        if (modes.of(e.medium).levels == .each) return d.measureColors(e);
        d.renderAs(e.rendered());
        if (e.medium == .color_digital) {
            e.tone.base = try analysis.brightest(d.gpa, &d.proxy, e.view()) orelse return;
            return;
        }
        const film = try analysis.measureFilm(d.gpa, &d.proxy, e.view()) orelse return;
        e.tone.base = film.base;
        e.tone.range = film.range;
        if (e.tone.invert or !modes.of(e.medium).film) return;
        // The white of a slide in a mount is not the light that passes by it.
        const mount = try analysis.Window.find(d.gpa, &d.proxy) orelse return;
        mount.deinit();
        var inside = e.view();
        inside.geometry.crop = try analysis.slideFrame(d.gpa, &d.proxy, inside);
        if (try analysis.brightest(d.gpa, &d.proxy, inside)) |top| e.tone.base = top;
    }

    /// Say whether the film is a negative. Levels that were measured are
    /// measured again, but not those the user has set.
    pub fn setInvert(d: *Document, invert: bool) !void {
        const e = &d.edit;
        if (e.tone.invert == invert) return;
        var then = e.*;
        if (e.medium == .film) d.measureLevels(&then) catch {};
        const each = modes.of(e.medium).levels == .each;
        const set = e.colors;
        const measured = each or then.tone.base == e.tone.base and then.tone.range == e.tone.range;
        e.tone.invert = invert;
        // In color, a slide begins and ends elsewhere, and needs no balance.
        if (measured) try d.measureLevels(e);
        if (each and set.by_hand) {
            e.colors.gain = set.gain;
            e.colors.levels.low = set.levels.low;
            e.colors.levels.high = set.levels.high;
            e.colors.by_hand = true;
        }
    }

    /// Make an end of color film what is at a place in the source. Returns whether there
    /// was anything.
    pub fn pickEnd(d: *Document, end: color.Measured.End, x: f32, y: f32) !bool {
        const e = &d.edit;
        if (!e.colors.measured) return false;
        const s = try d.scanColors(e, false);
        const i = s.small[0].index(x, y) orelse return false;
        const f: color.Finish = .from(&d.source, e, s.held.?.wb);
        e.colors.pick(end, f.scanned(e, .{ s.small[0].data[i], s.small[1].data[i], s.small[2].data[i] }));
        return true;
    }

    /// Change the light a picture is corrected for. Levels that were measured
    /// are measured again, but not those the user has set.
    fn relight(d: *Document, e: *Edit, new: flat.Settings) !void {
        if (std.meta.eql(e.flat.use(), new.use())) {
            e.flat = new;
            return;
        }
        // White is what the sensor makes of it, whatever the light.
        if (!modes.of(e.medium).film) {
            e.flat = new;
            return;
        }
        if (modes.of(e.medium).levels == .each) {
            e.flat = new;
            if (!e.colors.by_hand) try d.measureColors(e);
            return;
        }
        var then = e.*;
        var measured = then.tone.base == d.initial.tone.base and then.tone.range == d.initial.tone.range;
        if (!measured) {
            try d.measureLevels(&then);
            measured = then.tone.base == e.tone.base and then.tone.range == e.tone.range;
        }
        e.flat = new;
        if (measured) try d.measureLevels(e);
    }

    pub fn setFlat(d: *Document, new: flat.Settings) !void {
        try d.relight(&d.edit, new);
        d.renderSource();
    }

    /// Straighten by the edges of the film holder or the mount of a slide, if
    /// there is any to be seen, and crop to the film, trimmed to the listed ratio it comes closest to.
    pub fn cropToFilm(d: *Document) !void {
        d.renderSource();
        // Its edges are straight where the lens of the camera has no part in it.
        var view = d.edit.scanView();
        const tilted = view.geometry.perspective;
        view.geometry.tilt(.{});
        // A slide is in a mount, which is not to be taken for the film.
        const mount = if (!d.edit.tone.invert) try analysis.Window.find(d.gpa, &d.proxy) else null;
        defer if (mount) |m| m.deinit();
        const turned = if (mount) |*m| try m.tilt(view.warp) else try analysis.holderTilt(d.gpa, &d.proxy, view.warp);
        if (turned) |tilt| view.geometry.turnAround(if (view.geometry.mirror) tilt else -tilt);
        const frame = if (mount) |*m| try m.frame(view) else (try analysis.measureFilm(d.gpa, &d.proxy, view) orelse return).frame;
        if (frame.width() <= 64 or frame.height() <= 64) return;
        const g = &d.edit.geometry;
        g.perspective = .{};
        g.punch = 1;
        const aspect = geo.nearestAspect(frame);
        g.straighten(view.geometry.angle, frame);
        if (geo.aspects[aspect].ratio) |r| g.setAspect(if (g.crop.width() >= g.crop.height()) r else 1 / r);
        g.tilt(tilted);
    }

    /// Distance of the lens from the film when it was exposed, in diagonals of
    /// the scan. Null unless the metadata tell.
    pub fn filmFocal(d: *const Document) ?f32 {
        const mm = d.edit.info.focal;
        if (!modes.of(d.edit.medium).film) {
            const focal = if (mm > 0) mm else d.source.info.focal;
            const diagonal = d.source.info.sensor_diagonal;
            return if (focal > 0 and diagonal > 0) focal / diagonal else null;
        }
        // That of the lens the scan was made with is of no use.
        if (mm <= 0 or @abs(mm - d.source.info.focal) < 0.5) return null;
        var o = d.edit.original;
        if (!o.isPlaced()) o.film = (analysis.findFrame(d.gpa, &d.proxy, d.edit.scanView()) catch null) orelse return null;
        const size = o.actualFormat().size();
        const g = d.edit.geometry;
        return mm / std.math.hypot(size[0], size[1]) * std.math.hypot(o.film.size[0], o.film.size[1]) / std.math.hypot(g.src_w, g.src_h);
    }

    /// Work out from the lines in the picture how the camera was tilted. Null if
    /// there are too few. `g` says where to look.
    pub fn findTilt(d: *Document, g: geo.Geometry, mode: perspective.Mode) !?geo.Perspective {
        d.renderSource();
        var view = d.edit.view();
        view.geometry = g;
        const lines = try perspective.findLines(d.gpa, &d.proxy, view);
        defer d.gpa.free(lines);
        var p = try perspective.solve(d.gpa, lines, std.math.hypot(g.src_w, g.src_h), mode, d.filmFocal()) orelse return null;
        p.aspect = d.edit.geometry.perspective.aspect;
        return p.besides(g.angle);
    }

    /// Work out from the lines in the picture how the taking lens bent them.
    /// Null if there are too few.
    pub fn findBend(d: *Document) !?bend.Found {
        const bows = try d.measureBend();
        defer d.gpa.free(bows);
        return bend.vote(d.gpa, &.{bows});
    }

    /// The same for one of several pictures. The caller frees it.
    pub fn measureBend(d: *Document) ![]bend.Bow {
        d.renderSource();
        const g = d.edit.geometry;
        // A frame that was found is known to have its edges left out.
        const crop = if (g.isCropped() and d.edit.original.film.found != .frame) g else null;
        return bend.measure(d.gpa, &d.proxy, &d.edit.original, d.edit.scanView().warp, crop);
    }

    /// Find out where the film is and what its lens did there, after `e` got
    /// other settings for it. Looks for the film again only if told to.
    pub fn settleOriginal(d: *const Document, io: std.Io, e: *Edit, again: bool) void {
        const o = &e.original;
        if (!o.enabled or !modes.of(e.medium).has(.original)) return;
        const g = e.geometry;
        if (again or !o.isPlaced()) o.film = (analysis.findFrame(d.gpa, &d.proxy, e.scanView()) catch null) orelse .whole(g.src_w, g.src_h);
        lens_default.refitOriginal(d.gpa, io, o, &e.info);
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

    // ---- versions

    pub fn version(d: *const Document) *Version {
        return &d.versions.items[d.current];
    }

    /// Do something to the version being used, or in a new one.
    pub fn apply(d: *Document, io: std.Io, change: Change) !void {
        var e = d.edit;
        if (change.base == .fresh) {
            e = d.start;
            d.setMedium(&e, d.edit.medium);
            settings.keep(&e, &d.edit, settings.film.differenceWith(d.start_info.parts));
        }
        if (change.from) |from| {
            if (change.parts.contains(.medium)) d.setMedium(&e, from.medium);
            const light = e.flat;
            try settings.transfer(d.arena.allocator(), &e, from, d.possible(from, change.parts));
            if (!change.parts.contains(.levels)) {
                const new = e.flat;
                e.flat = light;
                try d.relight(&e, new);
            }
            // The profile is the same, but not necessarily the aperture.
            if (change.parts.contains(.lens_profile)) lens_default.refit(d.gpa, io, &e.lens, &d.source.info);
            e.lens.measure(d.source.info.sensor_diagonal);
            d.settleOriginal(io, &e, false);
        }
        if (change.info) |filled| {
            const old = e.info;
            filled.put(&e.info);
            if (e.info.setsLens(&old)) d.settleOriginal(io, &e, false);
        }
        if (change.add) {
            var number: u32 = 0;
            for (d.versions.items) |v| number = @max(number, v.number);
            try d.versions.ensureUnusedCapacity(d.gpa, 1);
            var new: Version = .{ .number = number + 1, .name = change.name, .paper = change.paper, .edit = e };
            try new.history.append(d.gpa, e);
            d.versions.appendAssumeCapacity(new);
            d.use(d.versions.items.len - 1);
        } else d.edit = e;
    }

    /// Go on with another version.
    pub fn use(d: *Document, i: usize) void {
        if (i == d.current) return;
        d.commit();
        d.version().edit = d.edit;
        d.current = i;
        d.edit = d.version().edit;
        d.versions_changed = true;
    }

    /// Remove the version being used, and go on with the one before it.
    pub fn removeVersion(d: *Document) void {
        if (d.versions.items.len == 1) return;
        var old = d.versions.orderedRemove(d.current);
        old.history.deinit(d.gpa);
        d.current -|= 1;
        d.edit = d.version().edit;
        d.versions_changed = true;
    }

    /// All versions, for saving. The list is made in `arena`.
    pub fn snapshot(d: *const Document, arena: std.mem.Allocator) !sidecar.Saved {
        const list = try arena.alloc(sidecar.Version, d.versions.items.len);
        for (list, d.versions.items, 0..) |*to, v, i| to.* = .{ .number = v.number, .name = v.name, .paper = v.paper, .edit = if (i == d.current) d.edit else v.edit };
        return .{ .rating = d.rating, .rejected = d.rejected, .current = d.version().number, .versions = list };
    }

    /// Have the versions in `saved`, or an untouched one if it has none.
    /// Those that are there already can still undo what they could before.
    pub fn restore(d: *Document, saved: sidecar.Saved) !void {
        const arena = d.arena.allocator();
        const wanted: []const sidecar.Version = if (saved.versions.len > 0) saved.versions else &.{.{ .number = saved.current, .edit = d.start }};
        if (d.versions.items.len > 0) {
            d.commit();
            d.version().edit = d.edit;
        }
        var list: std.ArrayList(Version) = .empty;
        errdefer {
            for (list.items) |*v| v.history.deinit(d.gpa);
            list.deinit(d.gpa);
        }
        var current: usize = 0;
        for (wanted, 0..) |w, i| {
            if (w.number == saved.current) current = i;
            var v: Version = .{ .number = w.number, .name = w.name, .paper = w.paper, .edit = try settings.dupe(arena, w.edit) };
            v.edit.source.sensor = d.source.sensor();
            v.edit.hdr = v.edit.hdr.orStarting();
            // The file may have been replaced by one without colors.
            if (!d.source.hasColors()) v.edit.medium = modes.find(modes.of(v.edit.medium).film, false);
            v.edit.lens.coefficients = v.edit.lens.coefficients.sane();
            v.edit.original.coefficients = v.edit.original.coefficients.sane();
            for (d.versions.items) |old| if (old.number == w.number) {
                try v.history.appendSlice(d.gpa, old.history.items[0 .. old.position + 1]);
            };
            try list.ensureUnusedCapacity(d.gpa, 1);
            v.history.append(d.gpa, v.edit) catch |e| {
                v.history.deinit(d.gpa);
                return e;
            };
            v.position = v.history.items.len - 1;
            list.appendAssumeCapacity(v);
        }
        d.freeVersions();
        d.versions = list;
        d.current = current;
        d.edit = d.version().edit;
        d.versions_changed = true;
    }

    // ---- saving

    pub fn needsSaving(d: *const Document) bool {
        return d.versions_changed or !std.meta.eql(d.edit, d.saved);
    }

    /// `has_edits`: whether there is a sidecar with edits now.
    pub fn markSaved(d: *Document, has_edits: bool) void {
        d.saved = d.edit;
        d.versions_changed = false;
        d.has_edits = has_edits;
    }

    pub fn save(d: *Document, io: std.Io) !void {
        if (!d.needsSaving()) return;
        if (d.foreign_sidecar) try sidecar.setAside(d.gpa, io, d.path);
        d.foreign_sidecar = false;
        var arena: std.heap.ArenaAllocator = .init(d.gpa);
        defer arena.deinit();
        try sidecar.save(d.gpa, io, d.path, try d.snapshot(arena.allocator()));
        d.markSaved(true);
    }

    /// The sidecar was deleted; start over.
    pub fn forgetEdits(d: *Document) void {
        for (d.versions.items[1..]) |*v| v.history.deinit(d.gpa);
        d.versions.items.len = 1;
        const v = &d.versions.items[0];
        v.* = .{ .edit = d.start, .history = v.history };
        v.history.items.len = 1;
        v.history.items[0] = d.start;
        d.current = 0;
        d.edit = d.start;
        d.rating = 0;
        d.rejected = false;
        d.foreign_sidecar = false;
        d.markSaved(false);
    }

    // ---- undo

    /// Record the current edit as an undo step, if it changed.
    pub fn commit(d: *Document) void {
        const v = d.version();
        if (std.meta.eql(d.edit, v.history.items[v.position])) return;
        v.history.shrinkRetainingCapacity(v.position + 1);
        v.history.append(d.gpa, d.edit) catch return;
        v.position += 1;
    }
    pub fn canUndo(d: *const Document) bool {
        return d.version().position > 0;
    }
    pub fn canRedo(d: *const Document) bool {
        return d.version().position + 1 < d.version().history.items.len;
    }
    pub fn undo(d: *Document) void {
        if (!d.canUndo()) return;
        const v = d.version();
        v.position -= 1;
        d.edit = v.history.items[v.position];
    }
    pub fn redo(d: *Document) void {
        if (!d.canRedo()) return;
        const v = d.version();
        v.position += 1;
        d.edit = v.history.items[v.position];
    }
};

/// How a picture that isn't of film starts: in the colors the camera saw, the
/// right way round, and white where the sensor is full.
fn digitalFrom(film: *const Edit, source: *const mono.Source) Edit {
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

/// Whether the film is a negative, if the scanner that made the file says so.
pub fn filmFromFile(e: *Edit, polarity: c_int) void {
    switch (polarity) {
        c.FC_NEGATIVE => e.tone.invert = true,
        c.FC_POSITIVE => e.tone.invert = false,
        else => {},
    }
}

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

test "only new pictures start with the newer demosaic, and only where it is seen" {
    try std.testing.expectEqual(.linear, (Edit{}).source.demosaic);
    var e: Edit = .{ .medium = .digital, .source = .{ .mode = .color, .demosaic = .newest } };
    try std.testing.expectEqual(.lmmse, e.rendered().source.demosaic);
    e.source.mode = .neutral;
    try std.testing.expectEqual(.linear, e.rendered().source.demosaic);
    e.source.mode = .color;
    e.medium = .color_digital;
    try std.testing.expectEqual(.linear, e.rendered().source.demosaic);
    try std.testing.expectEqual(.lmmse, color.Scan.of(&e).demosaic);
}
