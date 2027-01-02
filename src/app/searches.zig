//! What is looked for in the background while the picture is open: noise, dust, fog and
//! what Smart looks are for. Also taking moiré away where that takes long. And making repairs of what was found.
const std = @import("std");
const c = @import("c");
const sensor = @import("../resources/sensor/source.zig");
const noise = @import("../pipeline/color/noise/noise.zig");
const denoiser = @import("../pipeline/color/noise/denoiser.zig");
const models = @import("../platform/models.zig");
const finder = @import("../pipeline/smart_looks/finder.zig");
const smart = @import("../pipeline/smart_looks/looks.zig");
const tone = @import("../pipeline/tone/tone.zig");
const document = @import("../document/document.zig");
const masks = @import("../pipeline/masks/masks.zig");
const heal = @import("../pipeline/repair/heal.zig");
const demoire = @import("../pipeline/color/demoire.zig");
const dust = @import("../pipeline/repair/dust.zig");
const residue = @import("../pipeline/repair/residue.zig");
const stains = @import("../pipeline/repair/stains.zig");
const fog = @import("../pipeline/monochrome/fog.zig");
const Progress = @import("../core/progress.zig").Progress;
const preferences = @import("preferences.zig");
const Proxy = @import("../resources/sensor/proxy.zig").Proxy;
const editing = @import("../document/edits/edit.zig");
const App = @import("app.zig").App;
const Dust = @import("app.zig").Dust;
const View = @import("../core/geometry/warp.zig").View;
const Document = document.Document;

/// Finding the noise of the open picture, in the background. It reads the RAW, so the
/// document has to stay until it is over.
pub const Denoising = struct {
    /// Null if it was waited for.
    thread: ?std.Thread = null,
    source: *const sensor.Source,
    want: noise.Use,
    progress: Progress = .{},
    found: anyerror!?noise.Found = null,
    done: std.atomic.Value(bool) = .init(false),

    fn run(j: *Denoising, gpa: std.mem.Allocator) void {
        j.found = denoiser.find(gpa, j.source, j.want, &j.progress);
        j.done.store(true, .release);
        c.fc_wake();
    }
};

/// Taking moiré away for a large repair, in the background, in a copy of that part.
pub const Demoireing = struct {
    /// Null if it was waited for.
    thread: ?std.Thread = null,
    region: demoire.Region,
    progress: Progress = .{},
    solved: error{ OutOfMemory, Stopped }!demoire.Solved = error.Stopped,
    done: std.atomic.Value(bool) = .init(false),

    fn run(j: *Demoireing, gpa: std.mem.Allocator) void {
        j.solved = j.region.solve(gpa, &j.progress);
        j.done.store(true, .release);
        c.fc_wake();
    }
};

/// Finding something for the Smart looks, in the background, in copies.
pub const LookSearch = struct {
    /// Null if it was waited for.
    thread: ?std.Thread = null,
    target: smart.Target,
    ask: *finder.Ask,
    answer: finder.Answer = .failed,
    done: std.atomic.Value(bool) = .init(false),

    fn run(s: *LookSearch, gpa: std.mem.Allocator) void {
        s.answer = finder.find(gpa, s.ask, s.target);
        s.done.store(true, .release);
        c.fc_wake();
    }
};

/// A search for them that goes on in the background, in a copy of the scan.
pub const Finding = struct {
    /// Null if it was waited for.
    thread: ?std.Thread = null,
    kind: heal.Spot.Kind,
    along: dust.Along,
    pixels: []f16,
    w: usize,
    arena: std.heap.ArenaAllocator,
    scan: editing.Rendered,
    progress: Progress = .{},
    specks: ?[]dust.Speck = null,
    done: std.atomic.Value(bool) = .init(false),

    fn run(f: *Finding, gpa: std.mem.Allocator) void {
        const arena = f.arena.allocator();
        f.specks = switch (f.kind) {
            .drying => residue.find(gpa, arena, f.pixels, f.w, &f.progress),
            .spill, .edge => stains.find(gpa, arena, f.pixels, f.w, &f.progress),
            else => dust.find(gpa, arena, f.pixels, f.w, f.along, &f.progress),
        } catch null;
        f.done.store(true, .release);
        c.fc_wake();
    }
};

/// A search for fog and bands in the background, in a copy of the small picture.
pub const FogSearch = struct {
    thread: ?std.Thread = null,
    proxy: Proxy,
    of: Of,
    /// Null without enough memory.
    faults: ?[]const fog.Fault = null,
    progress: Progress = .{},
    done: std.atomic.Value(bool) = .init(false),

    /// What the result depends on, but for repairs.
    const Of = struct { scan: editing.Rendered, view: View, base: f32, range: f32 };

    fn run(f: *FogSearch, gpa: std.mem.Allocator) void {
        f.faults = fog.find(gpa, &f.proxy, f.of.view, f.of.base, f.of.range, &f.progress) catch null;
        f.done.store(true, .release);
        c.fc_wake();
    }
};

/// What was found, unless the scan has changed since.
pub fn foundDust(a: *App) ?*Dust {
    const f = if (a.dust) |*f| f else return null;
    const d = a.doc orelse return null;
    return if (sameScan(d.edit.rendered(), f.scan)) f else null;
}

pub fn healSense(a: *App) *f32 {
    return switch (a.healing) {
        .drying => &a.drying_sense,
        .spill, .edge => &a.spill_sense,
        else => &a.dust_sense,
    };
}

pub fn toggleDust(a: *App) void {
    if (a.finding != null or a.foundDust() != null) a.forgetDust() else findDust(a);
}

pub fn forgetDust(a: *App) void {
    if (a.finding) |f| {
        f.progress.stop();
        dropFinding(a, f);
    }
    if (a.dust) |*f| f.arena.deinit();
    a.dust = null;
}

/// Waits for the search to end, which it soon does once stopped.
fn dropFinding(a: *App, f: *Finding) void {
    if (f.thread) |t| t.join();
    f.arena.deinit();
    a.gpa.free(f.pixels);
    a.gpa.destroy(f);
    a.finding = null;
}

pub fn finishFinding(a: *App, f: *Finding) void {
    defer dropFinding(a, f);
    const specks = stillThere(a, f.specks orelse return a.notify("Not enough memory", .{}), f.scan.heal);
    const left = f.arena.allocator().alloc(bool, specks.len) catch return a.notify("Not enough memory", .{});
    @memset(left, false);
    a.dust = .{ .arena = f.arena, .specks = specks, .left = left, .scan = f.scan };
    f.arena = .init(a.gpa); // the other one is still needed
}

/// Drops those that are gone since there were only the repairs `then`. A stroke over
/// many may well leave some.
fn stillThere(a: *const App, specks: []dust.Speck, then: heal.List) []dust.Speck {
    const d = a.doc orelse return specks;
    d.renderSource();
    var kept: usize = 0;
    next: for (specks) |s| {
        const q = s.spots[0];
        made: for (d.edit.heal) |r| {
            if (r.kind != q.kind) continue;
            for (then) |o| if (o.points.xy.ptr == r.points.xy.ptr) continue :made;
            var under: usize = 0;
            for (q.points.xy) |p| under += @intFromBool(r.distance(masks.vec(p), false) <= r.radius);
            if (2 * under > q.points.xy.len and (!q.kind.isSpill() or !stains.shows(a.gpa, d.pixels, d.source.info.width, q))) continue :next;
        }
        specks[kept] = s;
        kept += 1;
    }
    return specks[0..kept];
}

fn findBehind(a: *App, d: *const Document) !void {
    const f = try a.gpa.create(Finding);
    errdefer a.gpa.destroy(f);
    const pixels = try a.gpa.dupe(f16, d.pixels);
    errdefer a.gpa.free(pixels);
    const w = d.source.info.width;
    f.* = .{ .kind = a.healing, .along = filmAlong(w, pixels.len / w), .pixels = pixels, .w = w, .arena = .init(a.gpa), .scan = d.edit.rendered() };
    // Scripts only have to wait for spills, which take many seconds.
    if (!a.gradual and !a.healing.isSpill()) {
        f.run(a.gpa);
        a.finding = f;
        return a.finishFinding(f);
    }
    f.thread = try std.Thread.spawn(.{}, Finding.run, .{ f, a.gpa });
    a.finding = f;
}

/// Whether two are of the same scan. Repairs made meanwhile don't matter.
pub fn sameScan(p: editing.Rendered, q: editing.Rendered) bool {
    var other = p;
    other.heal = q.heal;
    return std.meta.eql(other, q);
}

fn findDust(a: *App) void {
    const d = a.doc orelse return;
    if (a.tool != .heal) a.setTool(.heal);
    a.forgetDust();
    a.selectHeal(null);
    d.renderSource();
    findBehind(a, d) catch a.notify("The search could not start", .{});
}

/// Which way the film runs in the scan, as set in the Settings window.
fn filmAlong(w: usize, h: usize) dust.Along {
    return switch (preferences.filmRuns()) {
        .either => .either,
        .long => if (w >= h) .rows else .columns,
        .short => if (w >= h) .columns else .rows,
    };
}

pub fn repairDust(a: *App) void {
    const f = a.foundDust() orelse return;
    const d = a.doc.?;
    var spots: std.ArrayList(heal.Spot) = .empty;
    for (f.specks, f.left) |s, left| if (!left and a.showsDust(s)) spots.appendSlice(a.gpa, s.spots) catch {
        spots.deinit(a.gpa);
        return a.notify("Not enough memory", .{});
    };
    const job = d.startMending(spots.items) catch {
        spots.deinit(a.gpa);
        return a.notify("Not enough memory", .{});
    };
    a.mend = .{ .job = job, .spots = spots, .found = a.dust.?, .film = a.healing == .film };
    a.dust = null;
    a.selectHeal(null);
    if (!a.gradual) a.finishMend();
}

pub fn finishMend(a: *App) void {
    a.stepMend(null);
}

pub fn stepMend(a: *App, until: ?document.Until) void {
    const m = if (a.mend) |*m| m else return;
    const d = a.doc.?;
    const done = d.mendSome(&m.job, until) catch null;
    if (done == false) return;
    defer {
        d.dropMending(&m.job);
        m.spots.deinit(a.gpa);
        m.found.arena.deinit();
        a.mend = null;
    }
    if (done == null) return a.notify("Not enough memory", .{});
    d.finishMending(&m.job) catch return a.notify("Not enough memory", .{});
    // What was taken away with another mark is no loss.
    if (m.job.made < m.spots.items.len and m.film) a.notify("No film nearby to repair {d} of them with", .{m.spots.items.len - m.job.made});
    a.commit();
}

/// Look for fog and bands at the edges of the film, and make masks that
/// correct them. They replace those made before.
pub fn findFog(a: *App) void {
    const d = a.doc orelse return;
    const t = d.edit.tone;
    if (!t.invert) return a.notify("Fog and bands can only be found in negatives", .{});
    d.renderSource();
    a.stopFog();
    fogBehind(a, d) catch a.notify("The search could not start", .{});
}

pub fn fogOf(d: *const Document) FogSearch.Of {
    return .{ .scan = d.edit.rendered(), .view = d.edit.view(), .base = d.edit.tone.base, .range = d.edit.tone.range };
}

pub fn sameFog(p: FogSearch.Of, q: FogSearch.Of) bool {
    var other = p;
    other.scan.heal = q.scan.heal;
    return std.meta.eql(other, q);
}

fn fogBehind(a: *App, d: *const Document) !void {
    const f = try a.gpa.create(FogSearch);
    errdefer a.gpa.destroy(f);
    var proxy = d.proxy;
    proxy.data = try a.gpa.dupe(f32, d.proxy.data);
    errdefer a.gpa.free(proxy.data);
    f.* = .{ .proxy = proxy, .of = fogOf(d) };
    if (a.gradual) f.thread = try std.Thread.spawn(.{}, FogSearch.run, .{ f, a.gpa }) else f.run(a.gpa);
    a.fogging = f;
    a.pollFog();
}

/// Has the noise found if the edit needs it, and stops if it no longer does.
pub fn seekNoise(a: *App, d: *Document, dragging: bool) void {
    const needed = d.lacksNoise(&d.edit);
    const wanted = d.edit.grain();
    if (a.denoising) |j| if (!needed or !j.want.isAlike(wanted) and !dragging) a.stopNoise();
    if (!dragging) a.askForModel(d);
    if (!needed or dragging or a.denoising != null) return;
    const j = a.gpa.create(Denoising) catch return;
    j.* = .{ .source = &d.source, .want = wanted };
    if (a.gradual) j.thread = std.Thread.spawn(.{}, Denoising.run, .{ j, a.gpa }) catch null;
    if (j.thread == null) j.run(a.gpa);
    a.denoising = j;
    if (j.thread == null) a.pollNoise();
}

/// Waits for it to end, which it soon does once stopped.
pub fn stopNoise(a: *App) void {
    const j = a.denoising orelse return;
    j.progress.stop();
    if (j.thread) |t| t.join();
    if (j.found) |found| {
        if (found) |f| f.deinit();
    } else |_| {}
    a.gpa.destroy(j);
    a.denoising = null;
}

pub fn pollNoise(a: *App) void {
    const j = a.denoising orelse return;
    if (!j.done.load(.acquire)) return;
    defer a.stopNoise();
    const d = a.doc orelse return;
    const found = j.found catch {
        d.setNoise(null); // or it would try again at once
        return a.notify("Not enough memory to reduce noise", .{});
    };
    j.found = null; // the document has it now
    d.setNoise(found);
    if (found == null) a.notify("The noise of this picture can’t be measured", .{});
}

/// Starts what the repairs wait for, and stops what they no longer do.
pub fn seekMoire(a: *App, d: *Document) void {
    const colors = if (d.colors) |*s| s else return a.stopMoire();
    const waiting = if (colors.repairs.waiting) |*w| w else return a.stopMoire();
    if (a.demoireing) |j| {
        if (j.region.key == waiting.key) return;
        a.stopMoire();
    }
    const region = waiting.region orelse return;
    const j = a.gpa.create(Demoireing) catch return;
    j.* = .{ .region = region };
    waiting.region = null;
    a.demoireing = j;
    j.thread = std.Thread.spawn(.{}, Demoireing.run, .{ j, a.gpa }) catch null;
    if (j.thread == null) j.run(a.gpa);
}

/// Waits for it to end, which it soon does once stopped.
pub fn stopMoire(a: *App) void {
    const j = a.demoireing orelse return;
    j.progress.stop();
    if (j.thread) |t| t.join();
    if (j.solved) |s| s.deinit(a.gpa) else |_| {}
    j.region.deinit(a.gpa);
    a.gpa.destroy(j);
    a.demoireing = null;
}

/// Gives the repairs what they wait for. The picture is drawn with it next.
pub fn pollMoire(a: *App) void {
    const j = a.demoireing orelse return;
    if (!j.done.load(.acquire)) return;
    defer a.stopMoire();
    const d = a.doc orelse return;
    const colors = if (d.colors) |*s| s else return;
    const solved = j.solved catch blk: {
        a.notify("Not enough memory to take moiré away", .{});
        break :blk demoire.Solved{ .key = j.region.key }; // or it would try again at once
    };
    j.solved = error.Stopped; // the document has it now
    colors.repairs.take(d.gpa, solved) catch {};
    c.fc_request_redraw();
}

/// Finds what the looks lack, one after the other, unless that was done. What is needed of
/// the picture is copied, so it can be worked on meanwhile.
pub fn seekParts(a: *App, d: *Document) void {
    for (smart.Target.all) |target| {
        if (!d.edit.smart.lacks(target)) continue;
        if (a.seen_parts.get(target)) |now| switch (now) {
            .found => |f| {
                d.setFound(target, f.place);
                // How much light a face has room for changes with the picture.
                if (target == .faces) a.seen_parts.set(target, null);
                a.flashLook();
                c.fc_request_redraw();
            },
            else => {},
        } else seekPart(a, d, target);
    }
}

fn seekPart(a: *App, d: *Document, target: smart.Target) void {
    if (a.look_search != null) return;
    if (finder.model(target)) |m| if (!models.ready[m]) return;
    // It has to be drawn, and will be soon.
    if (a.mend != null or a.remade != null or !d.drawn or a.gradual and a.ui.down) return;
    if (App.inColor(d) and d.finished() == null) return;
    const ask = finder.askOf(a.gpa, d, target.isFeature()) catch {
        a.seen_parts.set(target, .failed);
        return a.notify("Not enough memory to look for it", .{});
    };
    const s = a.gpa.create(LookSearch) catch return ask.deinit(a.gpa);
    s.* = .{ .target = target, .ask = ask };
    if (a.gradual) s.thread = std.Thread.spawn(.{}, LookSearch.run, .{ s, a.gpa }) catch null;
    if (s.thread == null) s.run(a.gpa);
    a.look_search = s;
    if (s.thread == null) a.pollParts();
}

fn stopSearch(a: *App) void {
    const s = a.look_search orelse return;
    if (s.thread) |t| t.join();
    s.ask.deinit(a.gpa);
    a.gpa.destroy(s);
    a.look_search = null;
}

pub fn forgetParts(a: *App) void {
    stopSearch(a);
    a.seen_parts = .initFill(null);
}

/// Looks again for what wasn't there.
pub fn forgetMisses(a: *App) void {
    stopSearch(a);
    for (&a.seen_parts.values) |*v| if (v.*) |now| if (now != .found) {
        v.* = null;
    };
}

pub fn pollParts(a: *App) void {
    const s = a.look_search orelse return;
    if (!s.done.load(.acquire)) return;
    a.seen_parts.set(s.target, s.answer);
    stopSearch(a);
    // Somebody waits for it, and maybe for something else.
    a.seekParts(a.doc orelse return);
    c.fc_request_redraw();
}

pub fn stopFog(a: *App) void {
    const f = a.fogging orelse return;
    f.progress.stop();
    if (f.thread) |t| t.join();
    if (f.faults) |list| a.gpa.free(list);
    f.proxy.deinit(a.gpa);
    a.gpa.destroy(f);
    a.fogging = null;
}

/// Takes what was found, once the mouse is let go: a stroke may be going on in one
/// of the masks.
pub fn pollFog(a: *App) void {
    const search = a.fogging orelse return;
    if (!search.done.load(.acquire) or a.gradual and a.ui.down) return;
    defer a.stopFog();
    const d = a.doc orelse return;
    if (!sameFog(fogOf(d), search.of)) return;
    const faults = search.faults orelse return a.notify("Not enough memory", .{});
    if (faults.len == 0) return a.notify("No fog or bands stand out at the edges", .{});
    var list = d.edit.masks;
    var i = list.len;
    while (i > 0) {
        i -= 1;
        // What a look was for isn’t fog.
        if (list.items[i].shape == .found and !list.items[i].shape.found.map.isPacked()) list.remove(i);
    }
    if (list.len + faults.len > masks.most) return a.notify("{d} masks is the most a picture can have", .{masks.most});
    for (faults) |f| _ = list.append(.{
        .name = .of(switch (f.kind) {
            .leak => "Light leak",
            .dense => "Dense edges",
            .thin => "Thin edges",
        }),
        .shape = .{ .found = f.where },
        .grade = if (f.kind == .leak) .{ .fog = f.amount } else .{ .exposure = -f.amount / tone.stop },
    });
    // Their places in the list may have changed.
    if (a.tool == .mask or !a.gradual) a.setTool(.view);
    a.mask = null;
    d.edit.masks = list;
    a.reveal(.masks);
    a.commit();
}
