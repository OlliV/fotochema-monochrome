//! Makes one picture that is sharp throughout of several focused at different distances. It is
//! written as a DNG next to them, as stitched ones are: light in the colors of the camera, so
//! that everything else can still be decided in it.
//!
//! The whole is as the picture that shows the least has it, pixel for pixel, so the middle
//! of the lens stays where it is, and the lens is corrected in the result like in any RAW. Only the
//! color fringes are taken away before, as that needs the photosites. A flat field is for
//! the result as well, and goes into its edits.
//!
//! Each picture is read twice: first to find where it belongs, and then to take its details.
const std = @import("std");
const c = @import("c");
const align_ = @import("../../pipeline/stack/align.zig");
const dng = @import("../stitch/dng.zig");
const flat = @import("../../resources/flat_field/flat.zig");
const fuse = @import("../../pipeline/stack/fuse.zig");
const match = @import("../../pipeline/stitch/match.zig");
const modes = @import("../../document/modes.zig");
const parallel = @import("../../core/parallel.zig");
const sensor = @import("../../resources/sensor/source.zig");
const solve = @import("../../pipeline/stitch/solve.zig");
const stitch = @import("../stitch/stitch.zig");
const correction = @import("../../resources/lens/correction.zig");
const Document = @import("../../document/document.zig").Document;
const Progress = @import("../../core/progress.zig").Progress;
const Start = @import("../../document/edits/start.zig").Start;
const Allocator = std.mem.Allocator;
pub const Reason = stitch.Reason;

/// Comparing them all takes longer with the square.
pub const most_pictures = 200;

/// Where the stages end, in thousandths.
pub const stages = struct {
    pub const read = 350;
    pub const placed = 450;
    pub const fused = 900;
};

pub const Result = struct {
    path: [:0]const u8 = "",
    w: u32 = 0,
    h: u32 = 0,
    /// How many of the pictures it is made of.
    used: usize = 0,
    /// Names of those that fit to none of the others.
    left_out: []const u8 = "",
    /// How far apart the same things still are, in pixels.
    apart: f64 = 0,
};

/// What is remembered of a picture once it is closed.
const Part = struct {
    name: []const u8,
    evidence: match.Evidence,
    flat: flat.Settings,
    source: sensor.Settings,
    optics: correction.Optics,
    clipped: bool,
    peak: f32,
    info: c.FcRawInfo,
};

/// Slow; runs on a worker thread. `arena` keeps what is in the result.
pub fn run(arena: Allocator, gpa: Allocator, io: std.Io, paths: []const [:0]const u8, first: ?*Start, progress: *Progress, reason: *Reason) !Result {
    if (paths.len < 2) return reason.say("Select at least two pictures to stack", .{});
    if (paths.len > most_pictures) return reason.say("No more than {d} pictures can be stacked", .{most_pictures});
    var parts: std.ArrayList(Part) = .empty;
    defer {
        for (parts.items) |*p| p.evidence.deinit(gpa);
        parts.deinit(gpa);
    }
    var channels: usize = 0;
    try progress.stage(stages.read, paths.len);
    for (paths) |path| {
        if (!progress.next()) return error.Stopped;
        const name = std.fs.path.basename(path);
        var err: [256]u8 = undefined;
        const d = Document.openToRender(gpa, io, path, first, &err) catch |e| return if (e == error.Unreadable) reason.say("{s} can't be read: {s}", .{ name, std.mem.sliceTo(&err, 0) }) else e;
        defer d.close();
        const info = &d.source.info;
        if (d.foreign_sidecar) return reason.say("The edits of {s} can't be read", .{name});
        if (info.finished) return reason.say("{s} is a finished picture. Only RAW files and scans can be stacked", .{name});
        if (info.incomplete) return reason.say("A part of {s} is missing", .{name});
        const mode = modes.of(d.edit.medium);
        // Film without color is as well measured without any, by all photosites alike.
        const n: usize = if (!d.source.hasColors() or (mode.film and mode.channels == .one)) 1 else 3;
        if (parts.items.len == 0) {
            channels = n;
            if (info.width < 1024 or info.height < 1024) return reason.say("{s} is too small to be stacked", .{name});
        } else {
            const other = &parts.items[0];
            if (info.width != other.info.width or info.height != other.info.height or !std.mem.eql(u8, std.mem.sliceTo(&info.camera, 0), std.mem.sliceTo(&other.info.camera, 0)))
                return reason.say("{s} is from another camera or has another size than {s}", .{ name, other.name });
            if (n != channels) return reason.say("{s} isn't the same kind of picture as {s}. All have to be in color or monochrome, and of film or digital", .{ name, other.name });
        }
        var settings = d.edit.source;
        settings.demosaic = d.edit.demosaic();
        // Undone at once, but demosaicing goes by what is neutral.
        if (channels == 3) {
            const shot = if (parts.items.len == 0) info.as_shot else parts.items[0].info.as_shot;
            settings.wb_r = shot[0];
            settings.wb_b = shot[2];
        }
        var optics = d.edit.nearLens().optics();
        optics.vignetting = 0;
        const full = stitch.fullness(&d.source);
        const evidence: match.Evidence = try .of(gpa, &d.source, null);
        errdefer evidence.deinit(gpa);
        try parts.append(gpa, .{ .name = name, .evidence = evidence, .flat = d.edit.flat, .source = settings, .optics = optics, .clipped = full.clipped, .peak = full.peak, .info = info.* });
        // What it points to is gone with the picture.
        const kept = &parts.items[parts.items.len - 1].info;
        kept.data = null;
        kept.colors = null;
        kept.opcodes = null;
    }

    const poses = try gpa.alloc(solve.Pose, parts.items.len);
    defer gpa.free(poses);
    const used = try gpa.alloc(bool, parts.items.len);
    defer gpa.free(used);
    const rest = blk: {
        const all = try gpa.alloc(match.Evidence, parts.items.len);
        defer gpa.free(all);
        for (all, parts.items) |*a, p| a.* = p.evidence;
        break :blk align_.find(gpa, all, progress, .{ 380, stages.placed }, poses, used) catch |e|
            return if (e == error.Singular) reason.say("The pictures don't show enough of the same to be stacked", .{}) else e;
    };
    for (parts.items) |*p| {
        p.evidence.deinit(gpa);
        const nothing: match.Plane = .{ .data = &.{}, .w = 0, .h = 0 };
        p.evidence = .{ .fine = nothing, .rough = nothing };
    }
    if (rest.median > 4) return reason.say("The pictures don't fit together: what they share is {d:.0} pixels apart. Only the focus may change between them, not where the camera is", .{rest.median});
    const nearest = align_.closest(poses, used);
    const camera = &parts.items[nearest].info;
    const w: usize = camera.width;
    const h: usize = camera.height;
    const middle = poses[nearest].to(.{ 0, 0 });
    for (poses, parts.items, used) |p, *part, u| {
        if (!u) continue;
        const off = p.from(middle);
        const size = poses[nearest].size() / p.size();
        if (size < 0.7 or @abs(off[0]) > 0.2 * @as(f64, @floatFromInt(w)) or @abs(off[1]) > 0.2 * @as(f64, @floatFromInt(h)))
            return reason.say("{s} shows something else than {s}. Only the focus may change between them", .{ part.name, parts.items[nearest].name });
    }

    var out: Result = .{ .apart = rest.median };
    var names: std.ArrayList([]const u8) = .empty;
    var missing: std.Io.Writer.Allocating = .init(arena);
    for (parts.items, used) |*p, u| {
        if (u) try names.append(arena, try arena.dupe(u8, p.name)) else try missing.writer.print("{s}{s}", .{ if (missing.written().len > 0) ", " else "", p.name });
    }
    out.used = names.items.len;
    out.left_out = missing.written();

    var stack: fuse.Stack = try .init(w, h, channels);
    defer stack.deinit();
    const count = w * h;
    // What is full has to stay so, or it would have a color. If nothing was, all of it fits.
    var least = std.math.inf(f32);
    var most: f32 = 0;
    {
        const room = try std.heap.page_allocator.alloc(f16, count * channels);
        defer std.heap.page_allocator.free(room);
        var planes: [3][]f16 = undefined;
        for (planes[0..channels], 0..) |*p, i| p.* = room[i * count ..][0..count];
        try progress.stage(stages.fused, out.used);
        for (0..parts.items.len) |i| {
            // The one that the others are laid on comes first.
            const k = if (i == 0) nearest else if (i <= nearest) i - 1 else i;
            if (!used[k]) continue;
            if (!progress.next()) return error.Stopped;
            const p = &parts.items[k];
            var err: [256]u8 = undefined;
            var raw: ?*c.FcRaw = null;
            var info: c.FcRawInfo = undefined;
            if (c.fc_raw_open(paths[k].ptr, &raw, &info, &err, err.len, null) != 0) return reason.say("{s} can't be read any more: {s}", .{ p.name, std.mem.sliceTo(&err, 0) });
            var source: sensor.Source = .init(info, raw);
            defer source.deinit();
            if (info.width != w or info.height != h) return reason.say("{s} was changed in the meantime", .{p.name});
            if (channels == 3) {
                try source.renderColors(gpa, p.source, p.optics, planes);
                for ([_]usize{ 0, 2 }, [_]f32{ p.source.wb_r, p.source.wb_b }) |channel, by| {
                    parallel.rows(h, stitch.Dividing{ .plane = planes[channel], .w = w, .by = by }, stitch.Dividing.run);
                }
            } else try source.render(gpa, p.source, p.optics, planes[0]);
            const gain = try stack.add(gpa, &.{ .planes = planes[0..channels], .w = w, .h = h, .pose = poses[k] }, poses[nearest]);
            if (p.clipped) least = @min(least, gain);
            most = @max(most, gain * p.peak);
        }
    }
    const scale = if (least < std.math.inf(f32)) 1 / least else 1 / @max(1, most);
    const data = try std.heap.page_allocator.alloc(u16, count * channels);
    defer std.heap.page_allocator.free(data);
    parallel.rows(h, Writing{ .planes = stack.finish(), .w = w, .scale = scale, .out = data }, Writing.run);

    const name = try std.fmt.allocPrint(arena, "{s}-Stacked", .{std.fs.path.stem(paths[0])});
    out.path = try dng.write(arena, io, std.fs.path.dirname(paths[0]) orelse ".", name, &.{
        .data = data,
        .w = @intCast(w),
        .h = @intCast(h),
        .channels = channels,
        .black = Writing.black,
        .white = Writing.white,
        .camera = camera,
        .sources = names.items,
        .panorama = false,
    }, progress, 1000);
    // As it is seen, which is on its side in the file if the camera was held upright.
    out.w, out.h = if (camera.orientation & 1 == 1) .{ @intCast(h), @intCast(w) } else .{ @intCast(w), @intCast(h) };
    const light = parts.items[nearest].flat;
    if (light.use().light.text.len > 0) try even(gpa, io, out.path, light, first);
    return out;
}

/// Gives the new picture the flat field of those it was made of.
fn even(gpa: Allocator, io: std.Io, path: [:0]const u8, light: flat.Settings, first: ?*Start) !void {
    var err: [256]u8 = undefined;
    const d = try Document.openToRender(gpa, io, path, first, &err);
    defer d.close();
    var new = light;
    new.from_file = false;
    try d.setFlat(new);
    d.commit();
    try d.save(io);
}

const Writing = struct {
    planes: []const []f16,
    w: usize,
    scale: f32,
    out: []u16,

    /// What stands for no light, with room below it for noise, and for the most.
    const black = 512;
    const white = 65535;

    fn run(j: Writing, y0: usize, y1: usize) void {
        const n = j.planes.len;
        for (j.planes, 0..) |plane, channel| for (y0 * j.w..y1 * j.w) |i| {
            j.out[i * n + channel] = @intFromFloat(@round(std.math.clamp(black + @as(f32, plane[i]) * j.scale * (white - black), 0, white)));
        };
    }
};
