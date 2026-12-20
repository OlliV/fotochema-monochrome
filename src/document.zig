//! An open scan: the pixels, the edit applied to them, and its undo history.
const std = @import("std");
const c = @import("c");
const mono = @import("mono.zig");
const tone = @import("tone.zig");
const geo = @import("geometry.zig");
const analysis = @import("analysis.zig");
const sidecar = @import("sidecar.zig");
const lens = @import("lens/correction.zig");
const masks = @import("masks.zig");
const heal = @import("heal.zig");
const settings = @import("settings.zig");
const lens_default = @import("lens/default.zig");

/// What the pixels depend on.
pub const Rendered = struct { source: mono.Settings, optics: lens.Optics, heal: heal.List };

/// Everything the user can change. Plain data, so undo is a list of copies. Only
/// the brush strokes and repairs are elsewhere, where they stay as long as the document.
pub const Edit = struct {
    source: mono.Settings = .{},
    tone: tone.Params = .{},
    geometry: geo.Geometry = .{},
    lens: lens.Settings = .{},
    vignette: lens.Vignette = .{},
    masks: masks.List = .{},
    /// In the order they are made.
    heal: heal.List = heal.none,

    /// Everything done to the light before tone.
    pub fn optics(e: *const Edit) lens.Optics {
        var o = e.lens.optics();
        e.vignette.addTo(&o, e.tone.invert);
        return o;
    }

    pub fn rendered(e: *const Edit) Rendered {
        return .{ .source = e.source, .optics = e.optics(), .heal = e.heal };
    }

    pub fn view(e: *const Edit) geo.View {
        return .{ .geometry = e.geometry, .warp = e.lens.warp(e.geometry.src_w, e.geometry.src_h) };
    }
};

pub const Document = struct {
    gpa: std.mem.Allocator,
    path: [:0]u8,
    source: mono.Source,
    pixels: []f16,
    /// The settings `pixels` was made with.
    rendered: Rendered,
    /// Whether `pixels` holds anything yet.
    drawn: bool = false,
    /// The repairs that were made in `pixels`.
    patches: std.ArrayList(heal.Patch) = .empty,
    /// The part of `pixels` that changed since `takeChanged`.
    changed: heal.Area = .{},
    proxy: mono.Proxy,
    edit: Edit,
    /// The untouched starting point, with the measured film values.
    initial: Edit,
    /// What the sidecar holds (or `initial` while there is none).
    saved: Edit,
    /// 0 to 5 stars. Kept in the sidecar, but no part of the edit or its undo.
    rating: u8 = 0,
    /// A sidecar exists that could not be read.
    foreign_sidecar: bool = false,
    /// Holds the brush strokes of every edit in the history.
    arena: std.heap.ArenaAllocator,
    history: std.ArrayList(Edit) = .empty,
    position: usize = 0,

    /// Decodes and prepares a scan. Slow; runs on a worker thread. On failure
    /// the reason is written to `err`. Without `lenses` no lens is corrected
    /// unless the saved edits say so.
    pub fn open(gpa: std.mem.Allocator, io: std.Io, path: []const u8, lenses: ?*lens_default.Defaults, err: *[256]u8) !*Document {
        @memset(err, 0);
        const owned = try gpa.dupeSentinel(u8, path, 0);
        errdefer gpa.free(owned);
        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        if (c.fc_raw_open(owned.ptr, &raw, &info, err, err.len) != 0) return error.Unreadable;
        var source: mono.Source = .init(info, raw);
        errdefer source.deinit();

        const pixels = try gpa.alloc(f16, @as(usize, info.width) * info.height);
        errdefer gpa.free(pixels);
        var proxy: mono.Proxy = try .init(gpa, info.width, info.height);
        errdefer proxy.deinit(gpa);

        var geometry: geo.Geometry = .init(@floatFromInt(info.width), @floatFromInt(info.height), @intCast(info.orientation & 3));
        // Negatives are normally copied emulsion side up, which mirrors them.
        geometry.mirror = true;
        const start: Edit = .{
            .source = .{ .wb_r = source.gain_r, .wb_b = source.gain_b },
            .geometry = geometry,
            .lens = if (lenses) |l| l.settingsFor(&source.info) else .{},
        };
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
            .saved = start,
        };
        d.renderSource();
        try d.autoLevels();
        d.initial = d.edit;
        switch (try sidecar.load(d.arena.allocator(), io, path, geometry.src_w, geometry.src_h)) {
            .none => {},
            .saved => |loaded| {
                d.rating = loaded.rating;
                var e = loaded.edit orelse d.edit;
                e.lens.coefficients = e.lens.coefficients.sane();
                d.edit = e;
                d.renderSource();
            },
            .unreadable => d.foreign_sidecar = true,
        }
        d.saved = d.edit;
        try d.history.append(gpa, d.edit);
        return d;
    }

    pub fn close(d: *Document) void {
        const gpa = d.gpa;
        d.history.deinit(gpa);
        d.dropPatches(0);
        d.patches.deinit(gpa);
        d.arena.deinit();
        d.proxy.deinit(gpa);
        gpa.free(d.pixels);
        d.source.deinit();
        gpa.free(d.path);
        gpa.destroy(d);
    }

    pub fn renderSource(d: *Document) void {
        d.renderAs(d.edit.rendered());
    }

    /// Render with other settings than the edit's, to look at.
    pub fn renderAs(d: *Document, want: Rendered) void {
        if (std.meta.eql(d.rendered, want) and d.drawn) return;
        if (!d.drawn or !std.meta.eql(d.rendered.source, want.source) or !std.meta.eql(d.rendered.optics, want.optics)) {
            d.dropPatches(0);
            d.source.render(d.gpa, want.source, want.optics, d.pixels) catch {
                // Only CA correction needs memory of its own; go on without it.
                var rest = want.optics;
                rest.ca = false;
                d.source.render(d.gpa, want.source, rest, d.pixels) catch unreachable;
            };
            d.changed = .{ .x1 = d.source.info.width, .y1 = d.source.info.height };
        }
        d.repair(want.heal);
        d.rendered = want;
        d.drawn = true;
        d.proxy.update(d.pixels, d.source.info.width, d.changed.y0, d.changed.y1);
    }

    /// Take back repairs up to where the lists differ, and go on from there.
    fn repair(d: *Document, list: heal.List) void {
        var keep: usize = 0;
        while (keep < @min(list.len, d.patches.items.len) and std.meta.eql(list[keep], d.patches.items[keep].spot)) keep += 1;
        d.dropPatches(keep);
        for (list[keep..]) |spot| {
            d.patches.ensureUnusedCapacity(d.gpa, 1) catch return;
            const patch = heal.apply(d.gpa, d.pixels, d.source.info.width, spot) catch return;
            d.patches.appendAssumeCapacity(patch);
            d.changed = d.changed.join(patch.area);
        }
    }

    fn dropPatches(d: *Document, keep: usize) void {
        while (d.patches.items.len > keep) {
            const patch = d.patches.pop().?;
            patch.undo(d.pixels, d.source.info.width);
            patch.deinit(d.gpa);
            d.changed = d.changed.join(patch.area);
        }
    }

    /// What has to be sent to the GPU again.
    pub fn takeChanged(d: *Document) heal.Area {
        defer d.changed = .{};
        return d.changed;
    }

    /// Repair a speck, or along a line. Returns whether film was found to do
    /// it with.
    pub fn addHeal(d: *Document, radius: f32, points: []const [2]i32) !bool {
        const arena = d.arena.allocator();
        var rest = points;
        while (true) {
            const n = heal.pieceLength(rest);
            var spot: heal.Spot = .{ .radius = radius, .points = .{ .xy = rest[0..n] } };
            d.renderSource(); // with the repairs so far
            spot.from = try heal.findSource(d.gpa, d.pixels, d.source.info.width, spot, &.{}) orelse return false;
            spot.points.xy = try arena.dupe([2]i32, spot.points.xy);
            const list = try arena.alloc(heal.Spot, d.edit.heal.len + 1);
            @memcpy(list[0 .. list.len - 1], d.edit.heal);
            list[list.len - 1] = spot;
            d.edit.heal = list;
            if (n == rest.len) return true;
            rest = rest[n - 1 ..];
        }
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

    /// Film for a repair that is not in `tried`.
    pub fn otherSource(d: *Document, index: usize, tried: []const [2]i32) !?[2]i32 {
        // As the picture was when it was made.
        var want = d.edit.rendered();
        want.heal = want.heal[0..index];
        d.renderAs(want);
        return heal.findSource(d.gpa, d.pixels, d.source.info.width, d.edit.heal[index], tried);
    }

    pub fn autoLevels(d: *Document) !void {
        d.renderSource();
        const film = try analysis.measureFilm(d.gpa, &d.proxy, d.edit.view()) orelse return;
        d.edit.tone.base = film.base;
        d.edit.tone.range = film.range;
    }

    /// Crop to the film, trimmed to the listed ratio it comes closest to.
    /// Returns which of `geo.aspects` that was.
    pub fn cropToFilm(d: *Document) !?usize {
        d.renderSource();
        const film = try analysis.measureFilm(d.gpa, &d.proxy, d.edit.view()) orelse return null;
        if (film.frame.width() <= 64 or film.frame.height() <= 64) return null;
        const g = &d.edit.geometry;
        const aspect = geo.nearestAspect(film.frame);
        g.crop = film.frame;
        if (geo.aspects[aspect].ratio) |r| g.setAspect(if (g.crop.width() >= g.crop.height()) r else 1 / r);
        return aspect;
    }

    /// Add a finished brush stroke to a mask.
    pub fn addStroke(d: *Document, index: usize, stroke: masks.Stroke) !void {
        const arena = d.arena.allocator();
        const m = &d.edit.masks.items[index];
        const all = try arena.alloc(masks.Stroke, m.strokes.len + 1);
        @memcpy(all[0..m.strokes.len], m.strokes);
        all[m.strokes.len] = stroke;
        all[m.strokes.len].points.xy = try arena.dupe([2]i32, stroke.points.xy);
        m.strokes = all;
    }

    /// Take over some settings of another picture.
    pub fn paste(d: *Document, io: std.Io, from: *const Edit, parts: settings.Set) !void {
        var e = d.edit;
        try settings.transfer(d.arena.allocator(), &e, from, parts);
        // The profile is the same, but not necessarily the aperture.
        if (parts.contains(.lens_profile)) lens_default.refit(d.gpa, io, &e.lens, &d.source.info);
        d.edit = e;
    }

    pub fn needsSaving(d: *const Document) bool {
        return !std.meta.eql(d.edit, d.saved);
    }

    pub fn save(d: *Document, io: std.Io) !void {
        if (!d.needsSaving()) return;
        if (d.foreign_sidecar) try sidecar.setAside(d.gpa, io, d.path);
        d.foreign_sidecar = false;
        try sidecar.save(d.gpa, io, d.path, .{ .rating = d.rating, .edit = d.edit });
        d.saved = d.edit;
    }

    /// The sidecar was deleted; start over.
    pub fn forgetEdits(d: *Document) void {
        d.edit = d.initial;
        d.saved = d.initial;
        d.rating = 0;
        d.foreign_sidecar = false;
        d.history.items.len = 1;
        d.history.items[0] = d.initial;
        d.position = 0;
    }

    /// Record the current edit as an undo step, if it changed.
    pub fn commit(d: *Document) void {
        if (std.meta.eql(d.edit, d.history.items[d.position])) return;
        d.history.shrinkRetainingCapacity(d.position + 1);
        d.history.append(d.gpa, d.edit) catch return;
        d.position += 1;
    }
    pub fn canUndo(d: *const Document) bool {
        return d.position > 0;
    }
    pub fn canRedo(d: *const Document) bool {
        return d.position + 1 < d.history.items.len;
    }
    pub fn undo(d: *Document) void {
        if (!d.canUndo()) return;
        d.position -= 1;
        d.edit = d.history.items[d.position];
    }
    pub fn redo(d: *Document) void {
        if (!d.canRedo()) return;
        d.position += 1;
        d.edit = d.history.items[d.position];
    }
};
