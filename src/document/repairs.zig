//! The repairs of an open document: making them, and keeping what was there to take them back.
const std = @import("std");
const sensor = @import("../resources/sensor/source.zig");
const geo = @import("../core/geometry/geometry.zig");
const heal = @import("../pipeline/repair/heal.zig");
const inpaint = @import("../pipeline/repair/inpaint.zig");
const models = @import("../platform/models.zig");
const patching = @import("../pipeline/repair/patch.zig");
const mottle = @import("../pipeline/monochrome/mottle.zig");
const modes = @import("modes.zig");
const flat = @import("../resources/flat_field/flat.zig");
const editing = @import("edits/edit.zig");
const Rendered = @import("edits/edit.zig").Rendered;
const Document = @import("document.zig").Document;
const Mending = @import("document.zig").Mending;
const Until = @import("document.zig").Until;

/// How much of `list` is made, while `renderSome` is not done.
pub fn repairedShare(d: *const Document, list: heal.List) f32 {
    return @min(1, @as(f32, @floatFromInt(d.patches.items.len)) / @as(f32, @floatFromInt(@max(1, list.len))));
}

/// Take away mottle from `pixels`, which hold no repairs. What was found is
/// kept, so that only the first time takes long.
pub fn evenOut(d: *Document, use_: mottle.Use) !void {
    if (use_.amount == 0) {
        if (d.mottled) |from| @memcpy(d.pixels, from);
        return;
    }
    errdefer if (d.mottled) |from| @memcpy(d.pixels, from);
    const found = try findMottle(d, use_.negative);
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
    const found = findMottle(d, use_.negative) catch return null;
    return found.stops(want.mottle.amount) - found.stops(d.rendered.mottle.amount);
}

pub fn forgetMottle(d: *Document) void {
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
pub fn evened(d: *Document, use_: flat.Use) *const sensor.Source {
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
pub fn repair(d: *Document, list: heal.List) void {
    _ = d.repairSome(list, null);
}

/// Makes at least one. Returns false if there are more to make.
pub fn repairSome(d: *Document, list: heal.List, until: ?Until) bool {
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

pub fn dropPatches(d: *Document, keep: usize) void {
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

pub fn forgetUndone(d: *Document) void {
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

/// Take false color away under a stroke.
pub fn addMoire(d: *Document, radius: f32, points: []const [2]i32, amount: f32) !void {
    _ = try d.addHeals(&.{.{ .kind = .moire, .radius = radius, .amount = amount, .points = .{ .xy = points } }});
}

/// Take away a round patch near a circle, from its middle and radius. Returns
/// what was found there.
pub fn addPatch(d: *Document, middle: geo.Vec, radius: f32) !std.meta.Tag(patching.Found) {
    d.renderSource();
    return addFound(d, try patching.find(d.gpa, d.arena.allocator(), d.pixels, d.source.info.width, middle, radius));
}

/// The same for one near a rectangle, drawn no more than `loose` pixels off.
pub fn addBox(d: *Document, box: patching.Box, loose: f32) !std.meta.Tag(patching.Found) {
    d.renderSource();
    return addFound(d, try patching.findBox(d.gpa, d.arena.allocator(), d.pixels, d.source.info.width, box, loose));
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
    d.rendered.heal = editing.unfinished;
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
            spot.from = try sourceFor(d, spot, list.items, &.{}) orelse if (w.isAi()) .{ 0, 0 } else continue :next;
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

/// How much of the false color a repair takes away.
pub fn setHealAmount(d: *Document, index: usize, amount: f32) !void {
    if (d.edit.heal[index].amount == amount) return;
    const list = try d.arena.allocator().dupe(heal.Spot, d.edit.heal);
    list[index].amount = amount;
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
    const planes = (try d.scanColors(&e, .{ .quick = true })).planes;
    return heal.findSource(d.gpa, &.{ planes[0], planes[1], planes[2] }, w, spot, tried);
}

/// Film for a repair that is not in `tried`.
pub fn otherSource(d: *Document, index: usize, tried: []const [2]i32) !?[2]i32 {
    // As the picture was when it was made.
    var want = d.edit.rendered();
    want.heal = want.heal[0..index];
    d.renderAs(want);
    return sourceFor(d, d.edit.heal[index], want.heal, tried);
}
