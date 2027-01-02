//! Makes one large picture of several that overlap, taken by turning the camera or by moving the
//! back behind a lens that stays where it is. It is written as a DNG next to them: light in the colors of the camera,
//! so that everything else can still be decided in it.
//!
//! Of the edits of the pictures only the flat field counts, how they are demosaiced, and if the
//! camera was turned the lens correction of the first, as only then the lens did the same to all.
//! Light that is evened out first fits together at the seams. All else would have to be the same
//! in all of them, and is better done to the whole.
//!
//! Each picture is read twice, as all of them don't fit into memory: first to find where it
//! belongs, and then to put it there.
const std = @import("std");
const c = @import("c");
const blend = @import("../../pipeline/stitch/blend.zig");
const dng = @import("dng.zig");
const editing = @import("../../document/edits/edit.zig");
const flat = @import("../../resources/flat_field/flat.zig");
const layout = @import("../../pipeline/stitch/layout.zig");
const match = @import("../../pipeline/stitch/match.zig");
const modes = @import("../../document/modes.zig");
const parallel = @import("../../core/parallel.zig");
const seams = @import("../../pipeline/stitch/seams.zig");
const sensor = @import("../../resources/sensor/source.zig");
const solve = @import("../../pipeline/stitch/solve.zig");
const turning = @import("../../pipeline/stitch/turn.zig");
const correction = @import("../../resources/lens/correction.zig");
const Document = @import("../../document/document.zig").Document;
const Progress = @import("../../core/progress.zig").Progress;
const Start = @import("../../document/edits/start.zig").Start;
const Allocator = std.mem.Allocator;

/// More than this was never tried, and how much there is to compare grows with the square.
pub const most_pictures = 100;

pub const Options = struct {
    /// Everything that was photographed, with black where nothing was, rather than the largest
    /// rectangle inside.
    everything: bool = false,
    limits: layout.Limits = .{},
};

pub const Result = struct {
    path: [:0]const u8 = "",
    w: u32 = 0,
    h: u32 = 0,
    /// Its size without the limits.
    ideal: [2]u32 = .{ 0, 0 },
    /// The camera was turned, and not only its back moved.
    turned_camera: bool = false,
    /// How far apart the same things still are, in pixels.
    apart: f64 = 0,
    /// The most that one is larger or smaller than they are on average, and turned in radians.
    grown: f64 = 0,
    turned: f64 = 0,
    /// How many stops the lightest was from the darkest.
    stops: f64 = 0,
};

/// The reason why it can't be done, for the user.
pub const Reason = struct {
    buf: [400]u8 = undefined,
    text: []const u8 = "",

    pub fn say(r: *Reason, comptime format: []const u8, args: anytype) error{Impossible} {
        r.text = std.fmt.bufPrint(&r.buf, format, args) catch "The pictures can't be stitched";
        return error.Impossible;
    }
};

/// What is remembered of a picture once it is closed.
const Part = struct {
    name: []const u8,
    evidence: match.Evidence,
    /// As it is if the camera was turned.
    rolled: ?match.Evidence,
    /// A flat field has evened out the light already.
    even: bool,
    small: seams.Small,
    use: flat.Use,
    source: sensor.Settings,
    /// The most light in it, of 1, and whether there is more of that than a few sparks.
    peak: f32,
    clipped: bool,

    /// What is only needed to find its place.
    fn forget(p: *Part, gpa: Allocator) void {
        const nothing: match.Plane = .{ .data = &.{}, .w = 0, .h = 0 };
        p.evidence.deinit(gpa);
        p.evidence = .{ .fine = nothing, .rough = nothing };
        if (p.rolled) |r| r.deinit(gpa);
        p.rolled = null;
    }
    fn deinit(p: *Part, gpa: Allocator) void {
        p.forget(gpa);
        p.small.deinit(gpa);
    }
};

/// Slow; runs on a worker thread. `arena` keeps what is in the result.
pub fn run(arena: Allocator, gpa: Allocator, io: std.Io, paths: []const [:0]const u8, options: Options, first: ?*Start, progress: *Progress, reason: *Reason) !Result {
    if (paths.len < 2) return reason.say("Select at least two pictures to stitch", .{});
    if (paths.len > most_pictures) return reason.say("No more than {d} pictures can be stitched", .{most_pictures});
    var parts: std.ArrayList(Part) = .empty;
    defer {
        for (parts.items) |*p| p.deinit(gpa);
        parts.deinit(gpa);
    }
    var camera: c.FcRawInfo = undefined;
    var channels: usize = 0;
    // As the first picture has it, since one lens took them all.
    var lens: ?turning.Lens = null;
    var optics: correction.Optics = .{};
    try progress.stage(450, paths.len);
    for (paths, 0..) |path, i| {
        if (!progress.next()) return error.Stopped;
        const name = std.fs.path.basename(path);
        var err: [256]u8 = undefined;
        const d = Document.openToRender(gpa, io, path, first, &err) catch |e| return if (e == error.Unreadable) reason.say("{s} can't be read: {s}", .{ name, std.mem.sliceTo(&err, 0) }) else e;
        defer d.close();
        const info = &d.source.info;
        if (d.foreign_sidecar) return reason.say("The edits of {s} can't be read", .{name});
        if (info.finished) return reason.say("{s} is a finished picture. Only RAW files and scans can be stitched", .{name});
        if (info.corrected) return reason.say("{s} was stitched already", .{name});
        if (info.incomplete) return reason.say("A part of {s} is missing", .{name});
        const mode = modes.of(d.edit.medium);
        // Film without color is as well measured without any, by all photosites alike.
        const n: usize = if (!d.source.hasColors() or (mode.film and mode.channels == .one)) 1 else 3;
        if (i == 0) {
            camera = info.*;
            channels = n;
            if (info.width < 1024 or info.height < 1024) return reason.say("{s} is too small to be stitched", .{name});
        } else {
            if (info.width != camera.width or info.height != camera.height or !std.mem.eql(u8, std.mem.sliceTo(&info.camera, 0), std.mem.sliceTo(&camera.camera, 0)))
                return reason.say("{s} is from another camera or has another size than {s}", .{ name, parts.items[0].name });
            if (n != channels) return reason.say("{s} isn't the same kind of picture as {s}. All have to be in color or monochrome, and of film or digital", .{ name, parts.items[0].name });
        }
        if (i == 0) {
            lens = lensOf(d, !mode.film);
            const near = d.edit.nearLens();
            optics = near.optics();
            near.manual.addTo(&optics, false);
            near.shiftLight(&optics, @floatFromInt(info.width), @floatFromInt(info.height));
        } else if (@abs(info.focal - camera.focal) > 0.01 * camera.focal) lens = null;
        const use = d.edit.flat.use();
        const even = try d.source.flatten(gpa, use);
        defer if (even) |e| e.deinit();
        const source = if (even) |*e| &e.source else &d.source;
        const full = fullness(&d.source);
        var settings = d.edit.source;
        settings.demosaic = d.edit.demosaic();
        // Undone at once, but demosaicing goes by what is neutral.
        if (channels == 3) {
            settings.wb_r = camera.as_shot[0];
            settings.wb_b = camera.as_shot[2];
        }
        const evidence: match.Evidence = try .of(gpa, source, null);
        errdefer evidence.deinit(gpa);
        const rolled: ?match.Evidence = if (lens) |*l| try .of(gpa, source, l) else null;
        errdefer if (rolled) |r| r.deinit(gpa);
        const small = try shrink(gpa, source);
        errdefer small.deinit(gpa);
        try parts.append(gpa, .{ .name = name, .evidence = evidence, .rolled = rolled, .even = d.edit.isEven(), .small = small, .use = use, .source = settings, .peak = full.peak, .clipped = full.clipped });
    }
    // What it points to is gone with the picture.
    camera.data = null;
    camera.colors = null;
    camera.opcodes = null;

    var out: Result = .{};
    const poses = try gpa.alloc(turning.Place, parts.items.len);
    defer gpa.free(poses);
    try find(gpa, parts.items, if (lens) |*l| l else null, poses, progress, reason, &out);
    for (parts.items) |*p| {
        p.forget(gpa);
        if (out.turned_camera) lighten(&p.small, opticsFor(&optics, p));
    }

    const size = [2]f64{ @floatFromInt(camera.width), @floatFromInt(camera.height) };
    const g: layout.Grid = .around(poses, size);
    const views = try gpa.alloc(seams.View, parts.items.len);
    defer gpa.free(views);
    var made: usize = 0;
    defer for (views[0..made]) |v| v.deinit(gpa);
    for (views, parts.items, poses) |*v, *p, pose| {
        v.* = try seams.view(gpa, g, &p.small, pose, size);
        made += 1;
    }
    try progress.stage(560, 1);
    const gains = try expose(gpa, parts.items, views, &out);
    defer gpa.free(gains);
    try seams.compare(gpa, g, views);
    const labels = try gpa.alloc(u16, g.w * g.h);
    defer gpa.free(labels);
    try seams.find(gpa, g, views, labels);
    const fix = try blend.corrections(gpa, g, views, labels);
    defer blend.free(gpa, fix);

    var part: layout.Box = .{ .x1 = g.w, .y1 = g.h };
    if (!options.everything) {
        const full = try gpa.alloc(bool, labels.len);
        defer gpa.free(full);
        for (full, labels) |*f, l| f.* = l != seams.nowhere;
        part = try layout.inside(gpa, full, g.w);
        try seams.spread(gpa, labels, g.w);
    }
    const canvas: layout.Canvas = .of(g, part, options.limits);
    const whole: blend.Whole = try .init(canvas, channels);
    defer whole.deinit();
    const count = @as(usize, camera.width) * camera.height;
    const room = try std.heap.page_allocator.alloc(f16, count * channels);
    defer std.heap.page_allocator.free(room);
    var planes: [3][]f16 = undefined;
    for (planes[0..channels], 0..) |*p, i| p.* = room[i * count ..][0..count];
    try progress.stage(900, paths.len);
    for (paths, parts.items, poses, views, fix, gains, 0..) |path, *p, pose, *v, f, gain, k| {
        if (!progress.next()) return error.Stopped;
        // Some are only there for what the others don't show.
        if (std.mem.findScalar(u16, labels, @intCast(k)) == null) continue;
        var err: [256]u8 = undefined;
        var raw: ?*c.FcRaw = null;
        var info: c.FcRawInfo = undefined;
        if (c.fc_raw_open(path.ptr, &raw, &info, &err, err.len, null) != 0) return reason.say("{s} can't be read any more: {s}", .{ p.name, std.mem.sliceTo(&err, 0) });
        var source: sensor.Source = .init(info, raw);
        defer source.deinit();
        if (info.width != camera.width or info.height != camera.height) return reason.say("{s} was changed in the meantime", .{p.name});
        const even = try source.flatten(gpa, p.use);
        defer if (even) |e| e.deinit();
        const from = if (even) |*e| &e.source else &source;
        // Where only the back moves, each picture shows another part of what the lens does.
        const light: correction.Optics = if (out.turned_camera) opticsFor(&optics, p) else .{};
        if (channels == 3) {
            try from.renderColors(gpa, p.source, light, planes);
            for ([_]usize{ 0, 2 }, [_]f32{ p.source.wb_r, p.source.wb_b }) |channel, by| {
                parallel.rows(camera.height, Dividing{ .plane = planes[channel], .w = camera.width, .by = by }, Dividing.run);
            }
        } else try from.render(gpa, p.source, light, planes[0]);
        try blend.add(gpa, &whole, g, labels, @intCast(k), &.{ .planes = planes[0..channels], .w = camera.width, .h = camera.height, .pose = pose, .gain = gain, .box = v.box, .correction = f });
    }
    blend.addNowhere(&whole, g, labels);

    const names = try arena.alloc([]const u8, paths.len);
    for (names, paths) |*n, path| n.* = std.fs.path.basename(path);
    const name = try std.fmt.allocPrint(arena, "{s}-Stitched", .{std.fs.path.stem(paths[0])});
    out.path = try dng.write(arena, io, std.fs.path.dirname(paths[0]) orelse ".", name, &.{
        .data = whole.data,
        .w = canvas.w,
        .h = canvas.h,
        .channels = channels,
        .black = blend.Whole.black,
        .white = blend.Whole.white,
        .camera = &camera,
        .sources = names,
    }, progress, 1000);
    out.w = canvas.w;
    out.h = canvas.h;
    out.ideal = canvas.ideal;
    // As it is seen, which is on its side in the file if the camera was held upright.
    if (camera.orientation & 1 == 1) {
        std.mem.swap(u32, &out.w, &out.h);
        std.mem.swap(u32, &out.ideal[0], &out.ideal[1]);
    }
    return out;
}

pub const Dividing = struct {
    plane: []f16,
    w: usize,
    by: f32,
    pub fn run(j: Dividing, y0: usize, y1: usize) void {
        for (j.plane[y0 * j.w .. y1 * j.w]) |*v| v.* = @floatCast(@as(f32, v.*) / j.by);
    }
};

/// Pairs have to share this much before the details are compared.
const least_share = 0.12;
/// As seen in pictures that do overlap, with what others have by chance well below.
const least_alike = 0.13;
/// A pair needs this many places that agree.
const least_places = 4;

/// What a camera that was turned needs to be known of, or null where the file doesn't say it.
fn lensOf(d: *const Document, taken: bool) ?turning.Lens {
    const info = &d.source.info;
    // That of film was another lens.
    if (!taken or info.focal <= 0 or info.sensor_diagonal <= 0) return null;
    const w: f32 = @floatFromInt(info.width);
    const h: f32 = @floatFromInt(info.height);
    const near = d.edit.nearLens();
    const axis = near.axis(w, h);
    var warp = near.warp(w, h);
    warp.fill = 1;
    var lens: turning.Lens = .{
        .focal = info.focal / info.sensor_diagonal * std.math.hypot(w, h),
        .size = .{ w, h },
        .sideways = info.orientation & 1 == 1,
        .middle = .{ axis.x - w / 2, axis.y - h / 2 },
        .warp = warp,
    };
    lens.measure();
    return lens;
}

fn opticsFor(optics: *const correction.Optics, p: *const Part) correction.Optics {
    var o = optics.*;
    if (p.even) o.vignetting = 0;
    return o;
}

/// Undoes falloff in the small copy, as is done to the picture later.
fn lighten(s: *const seams.Small, o: correction.Optics) void {
    if (o.vignetting == 0 and o.manual == 0) return;
    const w: f32 = @floatFromInt(s.w);
    const h: f32 = @floatFromInt(s.h);
    for (0..s.h) |y| for (0..s.w) |x| {
        const dx = @as(f32, @floatFromInt(x)) + 0.5 - w * o.center[0];
        const dy = @as(f32, @floatFromInt(y)) + 0.5 - h * o.center[1];
        const gain = o.gain(4 * (dx * dx + dy * dy) / (w * w + h * h));
        for (&s.light[y * s.w + x]) |*v| v.* *= gain;
    };
}

/// Where each picture lies. Nothing says how they were taken, so both ways are tried where the
/// focal length is known, and the one that explains more of what they share is right.
fn find(gpa: Allocator, parts: []const Part, lens: ?*turning.Lens, places: []turning.Place, progress: *Progress, reason: *Reason, out: *Result) !void {
    const poses = try gpa.alloc(solve.Pose, parts.len);
    defer gpa.free(poses);
    const moved: ?solve.Rest = findMoved(gpa, parts, poses, progress, if (lens == null) .{ 500, 550 } else .{ 475, 500 }, reason, out) catch |e| if (e == error.Impossible and lens != null) null else return e;
    for (places, poses) |*p, q| p.* = .{ .shift = q };
    const l = lens orelse return;
    const turns = try gpa.alloc(turning.Turn, parts.len);
    defer gpa.free(turns);
    const turned = findTurned(gpa, parts, l, turns, progress, .{ 525, 550 }, reason) catch |e| if (e == error.Impossible and moved != null) return else return e;
    if (moved) |m| if (agreement(m) >= agreement(turned)) return;
    for (places, turns) |*p, t| p.* = .{ .turn = t };
    out.turned_camera = true;
    out.apart = turned.median;
    out.grown = 0;
    out.turned = 0;
}

/// How many of the matches agree, and more so the closer.
fn agreement(r: solve.Rest) f64 {
    return @as(f64, @floatFromInt(r.good)) / (1 + r.median);
}

/// The places by the small copies alone, and which pairs are worth a closer look.
fn roughly(gpa: Allocator, parts: []const Part, evidence: []const match.Evidence, groups: *Groups, poses: []solve.Pose, progress: *Progress, to: u32, reason: *Reason) ![][2]u16 {
    const links = try match.links(gpa, evidence, progress, to);
    defer gpa.free(links);
    std.mem.sort(match.Link, links, {}, struct {
        fn before(_: void, a: match.Link, b: match.Link) bool {
            return a.weight() > b.weight();
        }
    }.before);
    // The surest first, as long as they connect something new.
    @memset(poses, .{});
    for (links) |l| {
        if (l.weight() < least_alike) break;
        const a = groups.of[l.pair[0]];
        const b = groups.of[l.pair[1]];
        if (a == b) continue;
        // All of the second's group comes along.
        const dx = poses[l.pair[0]].x + l.by[0] - poses[l.pair[1]].x;
        const dy = poses[l.pair[0]].y + l.by[1] - poses[l.pair[1]].y;
        for (groups.of, poses) |q, *p| if (q == b) {
            p.x += dx;
            p.y += dy;
        };
        groups.join(l.pair);
    }
    try connected(groups, parts, reason);
    var pairs: std.ArrayList([2]u16) = .empty;
    errdefer pairs.deinit(gpa);
    const w: f64 = @floatFromInt(evidence[0].fine.w * match.fine);
    const h: f64 = @floatFromInt(evidence[0].fine.h * match.fine);
    for (0..parts.len) |i| for (i + 1..parts.len) |k| {
        const share = @max(0, 1 - @abs(poses[i].x - poses[k].x) / w) * @max(0, 1 - @abs(poses[i].y - poses[k].y) / h);
        if (share >= least_share) try pairs.append(gpa, .{ @intCast(i), @intCast(k) });
    };
    return pairs.toOwnedSlice(gpa);
}

/// As if only the back of the camera was moved.
fn findMoved(gpa: Allocator, parts: []const Part, poses: []solve.Pose, progress: *Progress, to: [2]u32, reason: *Reason, out: *Result) !solve.Rest {
    const evidence = try gpa.alloc(match.Evidence, parts.len);
    defer gpa.free(evidence);
    for (evidence, parts) |*e, p| e.* = p.evidence;
    var groups: Groups = try .init(gpa, parts.len);
    defer groups.deinit(gpa);
    const pairs = try roughly(gpa, parts, evidence, &groups, poses, progress, to[0], reason);
    defer gpa.free(pairs);
    const all = try match.matches(gpa, evidence, @as([]const solve.Pose, poses), pairs, progress, to[1]);
    defer gpa.free(all);
    groups.clear();
    const kept = try sure(all, false, &groups, gpa, parts.len);
    try connected(&groups, parts, reason);
    const rest = solve.place(gpa, kept, poses) catch |e| return if (e == error.Singular) reason.say(too_little, .{}) else e;
    // Once more, by what agreed.
    groups.clear();
    _ = try sure(kept, true, &groups, gpa, parts.len);
    try connected(&groups, parts, reason);
    for (poses, parts) |p, *from| {
        const grown = @abs(p.size() - 1);
        const turned = @abs(p.turn());
        if (grown > 0.03 or turned > 0.035) return reason.say("{s} doesn't fit: the camera seems to have been turned or moved, and not only its back. Turned ones need the focal length, which the file doesn't say", .{from.name});
        out.grown = @max(out.grown, grown);
        out.turned = @max(out.turned, turned);
    }
    if (rest.median > 4) return reason.say("The pictures don't fit together: what they share is {d:.0} pixels apart. Either the lens has to stay where it is while the back moves, or the focal length has to be in the file", .{rest.median});
    out.apart = rest.median;
    return rest;
}

const too_little = "The pictures have too little in common to be stitched";

/// As if the camera was turned around its lens.
fn findTurned(gpa: Allocator, parts: []const Part, lens: *turning.Lens, turns: []turning.Turn, progress: *Progress, to: [2]u32, reason: *Reason) !solve.Rest {
    const evidence = try gpa.alloc(match.Evidence, parts.len);
    defer gpa.free(evidence);
    for (evidence, parts) |*e, p| e.* = p.rolled.?;
    const poses = try gpa.alloc(solve.Pose, parts.len);
    defer gpa.free(poses);
    const own = try gpa.alloc(turning.Own, parts.len);
    defer gpa.free(own);
    var groups: Groups = try .init(gpa, parts.len);
    defer groups.deinit(gpa);
    const pairs = try roughly(gpa, parts, evidence, &groups, poses, progress, to[0], reason);
    defer gpa.free(pairs);
    for (turns, poses) |*t, p| t.* = turning.guess(lens, .{ p.x - poses[0].x, p.y - poses[0].y });
    // What is on the cylinders that the pictures were laid on, whatever is found later.
    const said = lens.*;
    var rest: solve.Rest = .{};
    // A second time from where they really are, as those that are tilted don't move straight.
    for (0..2) |round| {
        const half = to[0] + (to[1] - to[0]) / 2;
        const all = if (round == 0)
            try match.matches(gpa, evidence, @as([]const solve.Pose, poses), pairs, progress, half)
        else
            try match.matches(gpa, evidence, @as([]const turning.Own, own), pairs, progress, to[1]);
        defer gpa.free(all);
        const alone: turning.Turn = .{ .lens = &said };
        for (all) |*m| for (&m.at) |*at| {
            at.* = said.straight(alone.from(at.*));
        };
        groups.clear();
        const kept = try sure(all, false, &groups, gpa, parts.len);
        try connected(&groups, parts, reason);
        rest = turning.place(gpa, lens, kept, turns) catch |e| return if (e == error.Singular) reason.say(too_little, .{}) else e;
        groups.clear();
        _ = try sure(kept, true, &groups, gpa, parts.len);
        try connected(&groups, parts, reason);
        for (own, turns) |*o, t| o.* = .{ .turn = t, .rolled = &said };
    }
    if (rest.median > 4) return reason.say("The pictures don't fit together: what they share is {d:.0} pixels apart. The camera has to turn around its lens, or stay where it is while only its back moves", .{rest.median});
    const lowest = [2]f64{ -said.size[0] / 2, -said.size[1] / 2 };
    for (turns, parts) |t, *p| for ([4][2]f64{ lowest, .{ -lowest[0], lowest[1] }, .{ lowest[0], -lowest[1] }, .{ -lowest[0], -lowest[1] } }) |corner| {
        const at = t.to(corner);
        if (@abs(if (said.sideways) at[0] else at[1]) > 2.2 * lens.focal) return reason.say("{s} looks too far up or down to be part of a panorama", .{p.name});
    };
    return rest;
}

/// Moves the matches of pairs that have enough of them to the front, and returns those.
fn sure(all: []solve.Match, good: bool, groups: *Groups, gpa: Allocator, n: usize) ![]solve.Match {
    const count = try gpa.alloc(u32, n * n);
    defer gpa.free(count);
    @memset(count, 0);
    for (all) |m| if (m.good or !good) {
        count[@as(usize, m.pair[0]) * n + m.pair[1]] += 1;
    };
    var len: usize = 0;
    for (all) |m| {
        if (count[@as(usize, m.pair[0]) * n + m.pair[1]] < least_places) continue;
        groups.join(m.pair);
        all[len] = m;
        len += 1;
    }
    return all[0..len];
}

const Groups = struct {
    of: []u16,

    fn init(gpa: Allocator, n: usize) !Groups {
        const g: Groups = .{ .of = try gpa.alloc(u16, n) };
        g.clear();
        return g;
    }
    fn deinit(g: Groups, gpa: Allocator) void {
        gpa.free(g.of);
    }
    fn clear(g: Groups) void {
        for (g.of, 0..) |*o, i| o.* = @intCast(i);
    }
    fn join(g: Groups, pair: [2]u16) void {
        const to = g.of[pair[0]];
        const from = g.of[pair[1]];
        if (to == from) return;
        for (g.of) |*o| if (o.* == from) {
            o.* = to;
        };
    }
};

/// Says which pictures are left over, if they aren't all connected.
fn connected(groups: *const Groups, parts: []const Part, reason: *Reason) !void {
    var largest: u16 = 0;
    var most: usize = 0;
    for (0..parts.len) |i| {
        const n = std.mem.countScalar(u16, groups.of, @intCast(i));
        if (n > most) {
            most = n;
            largest = @intCast(i);
        }
    }
    if (most == parts.len) return;
    var buf: [200]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var named: usize = 0;
    for (groups.of, parts) |g, *p| {
        if (g == largest) continue;
        if (named == 4) {
            w.print(" and {d} more", .{parts.len - most - named}) catch {};
            break;
        }
        w.print("{s}{s}", .{ if (named > 0) ", " else "", p.name }) catch {};
        named += 1;
    }
    return reason.say("No overlap with the others was found for {s}. Leave out what doesn't belong to them", .{w.buffered()});
}

/// What the light of each is multiplied with, so that they agree and nothing that isn't full
/// becomes so. The views are changed as well.
fn expose(gpa: Allocator, parts: []const Part, views: []seams.View, out: *Result) ![]f32 {
    var pairs: std.ArrayList(solve.Lighter) = .empty;
    defer pairs.deinit(gpa);
    for (views, 0..) |*a, i| for (views[i + 1 ..], i + 1..) |*b, k| {
        const l = try seams.lighter(gpa, a, b, 0.9) orelse continue;
        try pairs.append(gpa, .{ .pair = .{ @intCast(i), @intCast(k) }, .stops = l.stops, .weight = @floatFromInt(l.cells) });
    };
    const stops = try gpa.alloc(f64, parts.len);
    defer gpa.free(stops);
    @memset(stops, 0);
    if (pairs.items.len > 0) try solve.even(gpa, pairs.items, stops);
    const gains = try gpa.alloc(f32, parts.len);
    errdefer gpa.free(gains);
    var low = std.math.inf(f64);
    var high = -std.math.inf(f64);
    for (gains, stops, views) |*g, s, *v| {
        g.* = @floatCast(@exp2(s));
        low = @min(low, s);
        high = @max(high, s);
        for (v.light) |*l| for (l) |*x| {
            x.* *= g.*;
        };
    }
    out.stops = high - low;
    // What was full has to be so afterwards, or it would have a color. If nothing was, all of it
    // fits, and as light as in the pictures that had the most of it.
    var least = std.math.inf(f32);
    var most: f32 = 0;
    for (gains, parts) |g, *p| {
        if (p.clipped) least = @min(least, g);
        most = @max(most, g * p.peak);
    }
    const all = if (least < std.math.inf(f32)) 1 / least else @min(1 / std.mem.min(f32, gains), 1 / @max(1e-3, most));
    for (gains) |*g| g.* *= all;
    return gains;
}

/// How much light there is at most.
pub fn fullness(s: *const sensor.Source) struct { peak: f32, clipped: bool } {
    const scale = s.scale();
    var levels: [1024]usize = @splat(0);
    var full: usize = 0;
    var n: usize = 0;
    var y: usize = 0;
    // Three rows apart, so that all filters are seen.
    while (y < s.info.height) : (y += 3) for (0..s.info.width) |x| {
        const v = if (s.info.colors) |all| blk: {
            const p = all[(y * s.info.width + x) * 3 ..][0..3];
            break :blk (@as(f32, @floatFromInt(@max(p[0], p[1], p[2]))) - s.info.colors_black[1]) * scale;
        } else s.value(x, y) * scale;
        levels[@intFromFloat(std.math.clamp(v, 0, 1) * (levels.len - 1))] += 1;
        full += @intFromBool(v > 0.98);
        n += 1;
    };
    // A photosite that is always full says nothing.
    var top: usize = levels.len - 1;
    var above = levels[top];
    while (top > 0 and above * 100_000 <= n) above += levels[
        blk: {
            top -= 1;
            break :blk top;
        }
    ];
    return .{ .peak = @as(f32, @floatFromInt(top + 1)) / levels.len, .clipped = full * 100_000 > n };
}

/// The light averaged over cells, without what is between the colors.
fn shrink(gpa: Allocator, s: *const sensor.Source) !seams.Small {
    const w = s.info.width / layout.cell;
    const h = s.info.height / layout.cell;
    const out: seams.Small = .{ .light = try gpa.alloc([3]f32, @as(usize, w) * h), .w = w, .h = h };
    const Job = struct {
        s: *const sensor.Source,
        out: seams.Small,
        fn run(j: @This(), y0: usize, y1: usize) void {
            const scale = j.s.scale();
            for (y0..y1) |cy| for (0..j.out.w) |cx| {
                var sum: [3]f32 = @splat(0);
                var n: [3]f32 = @splat(0);
                for (0..layout.cell) |dy| for (0..layout.cell) |dx| {
                    const x = cx * layout.cell + dx;
                    const y = cy * layout.cell + dy;
                    if (j.s.info.colors) |all| {
                        for (&sum, &n, all[(y * j.s.info.width + x) * 3 ..][0..3], j.s.info.colors_black) |*o, *k, v, black| {
                            o.* += @as(f32, @floatFromInt(v)) - black;
                            k.* += 1;
                        }
                    } else {
                        sum[j.s.color(x, y)] += j.s.value(x, y);
                        n[j.s.color(x, y)] += 1;
                    }
                };
                for (&j.out.light[cy * j.out.w + cx], sum, n) |*o, v, k| o.* = if (k > 0) v / k * scale else sum[1] / @max(1, n[1]) * scale;
            };
        }
    };
    parallel.rows(h, Job{ .s = s, .out = out }, Job.run);
    return out;
}
