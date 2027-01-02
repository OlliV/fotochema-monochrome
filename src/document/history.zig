//! The versions of an open document, saving them, and undo.
const std = @import("std");
const sidecar = @import("sidecar.zig");
const modes = @import("modes.zig");
const settings = @import("settings.zig");
const lens_default = @import("../resources/lens/default.zig");
const Document = @import("document.zig").Document;
const Change = @import("document.zig").Change;
const Version = @import("document.zig").Version;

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
