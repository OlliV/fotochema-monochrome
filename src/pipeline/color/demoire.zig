//! Takes the false color away that fine patterns leave, such as the weave of cloth, when they
//! are as fine as the photosites: color moiré. Red and blue are measured at only every
//! fourth photosite, so a pattern that green still resolves comes out of them as slow waves.
//!
//! Such a wave goes both ways around the color that is really there. So how much red and
//! blue there is for each green is averaged over a few waves, and what is light and dark
//! stays as green has it. Where the color changes for real the average stops, by what the
//! color and the light are like. The waves are still in that the first time, so it is done
//! again, going by what came out.
//!
//! Waves in light and dark are left alone: nothing tells them from a real pattern.
//!
//! It is a repair (heal.zig) for what was painted over. A large one takes a second, so the
//! slow part, `Region.solve`, works on a copy and can be done in another thread. How much of
//! the result to use, `Spot.amount`, only matters in `Solved.blend`, which is quick.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const filters = @import("../detail/filters.zig");
const heal = @import("../repair/heal.zig");
const masks = @import("../masks/masks.zig");
const Progress = @import("../../core/progress.zig").Progress;
const Spot = heal.Spot;
const Area = heal.Area;

/// The colors are averaged in a copy this much smaller.
const scale = 4;
/// In pixels of that copy: how far the average goes, every how many it takes, and the
/// radius of what decides where it stops.
const reach = 16;
const stride = 2;
const calm = 1;
/// Stops by which a color and a light are another one.
const Limits = struct { color: f32, light: f32 };
/// With the waves, and when they are gone.
const first: Limits = .{ .color = 0.22, .light = 0.6 };
const second: Limits = .{ .color = 0.07, .light = 0.5 };
/// Differences in color, in stops, from which on they are taken for real.
const real = [2]f32{ 0.6, 1.1 };
/// Of full. Darker than this there is no telling colors apart.
const floor = 0.0004;
/// How far around a pixel, in pixels of the scan, anything can matter to it: both averages,
/// what decides where they stop, and blending between places of the copy.
const margin = (2 * reach + calm + 2) * scale;

/// The part of a scan that a repair depends on.
pub const Region = struct {
    /// The same for the same colors and stroke, whatever the amount. The picture is worked
    /// out again only when it is another.
    key: u64,
    spot: Spot,
    /// What the repair may change, and what was copied around it, both in the scan.
    area: Area,
    from: Area,
    planes: [3][]f16,

    /// Of whole cells of the copy, counted from the corner of the scan, so that a place
    /// comes out the same in any stroke.
    pub fn take(gpa: std.mem.Allocator, scan: [3][]const f16, w: usize, spot: Spot) !Region {
        const h = scan[0].len / w;
        const area: Area = .around(spot, spot.size(), w, h);
        const wide: Area = .around(spot, spot.size() + margin, w, h);
        const from: Area = if (area.isEmpty()) .{} else .{ .x0 = wide.x0 / scale * scale, .y0 = wide.y0 / scale * scale, .x1 = @min(w, std.mem.alignForward(usize, wide.x1, scale)), .y1 = @min(h, std.mem.alignForward(usize, wide.y1, scale)) };
        const n = from.width() * from.height();
        const all = try gpa.alloc(f16, 3 * n);
        var out: Region = .{ .key = 0, .spot = spot, .area = area, .from = from, .planes = .{ all[0..n], all[n..][0..n], all[2 * n ..] } };
        var hash: std.hash.Wyhash = .init(from.x0 +% from.y0 *% w);
        hash.update(std.mem.asBytes(&spot.radius));
        hash.update(std.mem.sliceAsBytes(spot.points.xy));
        for (&out.planes, scan) |to, plane| for (from.y0..from.y1, 0..) |y, i| {
            const row = to[i * from.width() ..][0..from.width()];
            @memcpy(row, plane[y * w + from.x0 ..][0..row.len]);
            hash.update(std.mem.sliceAsBytes(row));
        };
        out.key = hash.final();
        return out;
    }

    pub fn deinit(r: *const Region, gpa: std.mem.Allocator) void {
        gpa.free(r.planes[0].ptr[0 .. 3 * r.planes[0].len]);
    }

    /// Whether it is done before anybody notices.
    pub fn isSmall(r: *const Region) bool {
        return r.planes[0].len <= 1_000_000;
    }

    /// The slow part. Changes `planes`.
    pub fn solve(r: *const Region, gpa: std.mem.Allocator, progress: *Progress) error{ OutOfMemory, Stopped }!Solved {
        if (r.area.isEmpty()) return .{ .key = r.key };
        const width = r.from.width();
        const height = r.from.height();
        const w = (width + scale - 1) / scale;
        const h = (height + scale - 1) / scale;
        const n = w * h;
        const buffer = try gpa.alloc(f32, 10 * n);
        defer gpa.free(buffer);
        var part: [10][]f32 = undefined;
        for (&part, 0..) |*p, i| p.* = buffer[i * n ..][0..n];
        var work: Work = .{
            .region = r,
            .width = width,
            .height = height,
            .w = w,
            .h = h,
            .limits = first,
            .color = part[0..2].*,
            .light = part[2],
            .calm_color = part[3..5].*,
            .calm_light = part[5],
            .found = part[6..8].*,
            .far = part[8],
            .within = r.spot.size() + margin,
            .progress = progress,
        };
        try progress.stage(50, 1);
        parallel.balanced(h, &work, Work.reduce);
        for ([3][]f32{ work.color[0], work.color[1], work.light }, [3][]f32{ work.calm_color[0], work.calm_color[1], work.calm_light }) |from, to| filters.box(from, to, part[9], w, h, calm);
        try progress.stage(500, h);
        parallel.balanced(h, &work, Work.average);
        for (work.found, work.calm_color) |from, to| @memcpy(to, from);
        work.limits = second;
        // Only the places between which the pixels are.
        work.within = r.spot.size() + 2 * scale;
        try progress.stage(900, h);
        parallel.balanced(h, &work, Work.average);
        try progress.stage(1000, 1);
        parallel.balanced(height, &work, Work.apply);
        const size = r.area.width() * r.area.height();
        const all = try gpa.alloc(f16, 2 * size);
        const out: Solved = .{ .key = r.key, .area = r.area, .full = .{ all[0..size], all[size..] } };
        for (out.full, [2]usize{ 0, 2 }) |to, channel| for (0..r.area.height()) |y| {
            const at = (y + r.area.y0 - r.from.y0) * width + r.area.x0 - r.from.x0;
            @memcpy(to[y * r.area.width() ..][0..r.area.width()], r.planes[channel][at..][0..r.area.width()]);
        };
        return out;
    }
};

/// Red and blue as they are with all of the false color gone. Without any pixels if
/// nothing is to be done.
pub const Solved = struct {
    key: u64,
    area: Area = .{},
    full: [2][]f16 = .{ &.{}, &.{} },

    pub fn deinit(s: *const Solved, gpa: std.mem.Allocator) void {
        if (s.full[0].len > 0) gpa.free(s.full[0].ptr[0 .. 2 * s.full[0].len]);
    }
    pub fn size(s: *const Solved) usize {
        return 2 * @sizeOf(f16) * s.full[0].len;
    }

    /// Makes the repair in the planes. Green never changes, so there is nothing to keep of it.
    pub fn blend(s: *const Solved, gpa: std.mem.Allocator, planes: [3][]f16, w: usize, spot: Spot) ![3]heal.Patch {
        const n = s.area.width();
        const much = std.math.clamp(spot.amount, 0, 1);
        const red = try gpa.alloc(f16, s.full[0].len);
        errdefer gpa.free(red);
        const blue = try gpa.alloc(f16, s.full[0].len);
        for ([2][]f16{ red, blue }, s.full, [2]usize{ 0, 2 }) |before, full, channel| {
            for (s.area.y0..s.area.y1, 0..) |y, i| {
                const row = planes[channel][y * w + s.area.x0 ..][0..n];
                @memcpy(before[i * n ..][0..n], row);
                for (row, full[i * n ..][0..n]) |*v, to| v.* = @floatCast(std.math.lerp(@as(f32, v.*), @as(f32, to), much));
            }
        }
        return .{ .{ .spot = spot, .area = s.area, .before = red }, .{ .spot = spot, .area = .{}, .before = &.{} }, .{ .spot = spot, .area = s.area, .before = blue } };
    }
};

/// Makes one repair, all at once.
pub fn apply(gpa: std.mem.Allocator, planes: [3][]f16, w: usize, spot: Spot) ![3]heal.Patch {
    const region: Region = try .take(gpa, .{ planes[0], planes[1], planes[2] }, w, spot);
    defer region.deinit(gpa);
    const solved = try solveNow(gpa, &region);
    defer solved.deinit(gpa);
    return solved.blend(gpa, planes, w, spot);
}

pub fn solveNow(gpa: std.mem.Allocator, region: *const Region) error{OutOfMemory}!Solved {
    var progress: Progress = .{};
    return region.solve(gpa, &progress) catch |e| switch (e) {
        error.Stopped => unreachable,
        error.OutOfMemory => error.OutOfMemory,
    };
}

const Work = struct {
    region: *const Region,
    width: usize,
    height: usize,
    w: usize,
    h: usize,
    limits: Limits,
    /// Stops of red and of blue above green, and of green.
    color: [2][]f32,
    light: []f32,
    calm_color: [2][]f32,
    calm_light: []f32,
    /// The average of `color` over what is alike.
    found: [2][]f32,
    /// How far each place is from the middle of the stroke, in pixels of the scan, and up to
    /// where the average is needed.
    far: []f32,
    within: f32,
    progress: *Progress,

    fn reduce(j: *const Work, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..j.w) |x| {
            var sums: [3]f32 = @splat(0);
            for (&sums, j.region.planes) |*sum, plane| for (0..scale) |dy| {
                const row = @min(y * scale + dy, j.height - 1) * j.width;
                for (0..scale) |dx| sum.* += plane[row + @min(x * scale + dx, j.width - 1)];
            };
            for (&sums) |*sum| sum.* = @log2(sum.* / (scale * scale) + floor);
            const i = y * j.w + x;
            j.light[i] = sums[1];
            j.color[0][i] = sums[0] - sums[1];
            j.color[1][i] = sums[2] - sums[1];
            j.far[i] = j.distance(x, y);
        };
    }

    /// To the middle of the stroke, where it is near enough to matter.
    fn distance(j: *const Work, x: usize, y: usize) f32 {
        const p: @import("../../core/geometry/geometry.zig").Vec = .{ .x = @floatFromInt(j.region.from.x0 + x * scale + scale / 2), .y = @floatFromInt(j.region.from.y0 + y * scale + scale / 2) };
        const xy = j.region.spot.points.xy;
        var best = std.math.inf(f32);
        for (xy, 0..) |q, i| best = @min(best, heal.toSegment(p, masks.vec(xy[i -| 1]), masks.vec(q)));
        return @sqrt(best);
    }

    fn average(j: *const Work, y0: usize, y1: usize) void {
        const V = @Vector(4, f32);
        const per: V = .{ 1 / j.limits.color, 1 / j.limits.color, 1 / j.limits.light, 0 };
        for (y0..y1) |y| if (j.progress.next()) for (0..j.w) |x| {
            const i = y * j.w + x;
            if (j.far[i] > j.within) {
                for (j.found, j.calm_color) |out, v| out[i] = v[i];
                continue;
            }
            const here: V = .{ j.calm_color[0][i], j.calm_color[1][i], j.calm_light[i], 0 };
            var sum: V = @splat(0);
            var dy: isize = -reach;
            while (dy <= reach) : (dy += stride) {
                const yy = @as(isize, @intCast(y)) + dy;
                if (yy < 0 or yy >= j.h) continue;
                var dx: isize = -reach;
                while (dx <= reach) : (dx += stride) {
                    const xx = @as(isize, @intCast(x)) + dx;
                    if (xx < 0 or xx >= j.w) continue;
                    const far = @as(f32, @floatFromInt(dx * dx + dy * dy)) / (reach * reach);
                    if (far >= 1) continue;
                    const k = @as(usize, @intCast(yy)) * j.w + @as(usize, @intCast(xx));
                    const there: V = .{ j.calm_color[0][k], j.calm_color[1][k], j.calm_light[k], 0 };
                    const d = (there - here) * per;
                    const unlike = @reduce(.Add, d * d);
                    // Falls to nothing at twice the limits, and smoothly.
                    const near = @max(0, 1 - unlike / 4);
                    const weight = (1 - far) * (1 - far) * near * near;
                    sum += @as(V, .{ j.color[0][k], j.color[1][k], 1, 0 }) * @as(V, @splat(weight));
                }
            }
            // Never nothing, as the place itself counts.
            const sums: [4]f32 = sum;
            for (j.found, sums[0..2]) |out, v| out[i] = v / sums[2];
        };
    }

    fn apply(j: *const Work, y0: usize, y1: usize) void {
        const planes = j.region.planes;
        const radius = j.region.spot.size();
        const fade = std.math.clamp(radius * 0.25, 2, 64);
        for (y0..y1) |y| {
            const fy = @max(0, (@as(f32, @floatFromInt(y)) + 0.5) / scale - 0.5);
            const ya: usize = @intFromFloat(fy);
            const yb = @min(j.h - 1, ya + 1);
            const ty = fy - @floor(fy);
            for (0..j.width) |x| {
                const at = y * j.width + x;
                const fx = @max(0, (@as(f32, @floatFromInt(x)) + 0.5) / scale - 0.5);
                const xa: usize = @intFromFloat(fx);
                const xb = @min(j.w - 1, xa + 1);
                const tx = fx - @floor(fx);
                const corners = [4]usize{ ya * j.w + xa, ya * j.w + xb, yb * j.w + xa, yb * j.w + xb };
                const weights = [4]f32{ (1 - tx) * (1 - ty), tx * (1 - ty), (1 - tx) * ty, tx * ty };
                var far: f32 = 0;
                for (corners, weights) |k, weight| far += j.far[k] * weight;
                if (!(far < radius)) continue;
                const green: f32 = planes[1][at];
                const light = @log2(green + floor);
                const own = [2]f32{ @log2(planes[0][at] + floor) - light, @log2(planes[2][at] + floor) - light };
                // Where two colors meet, the one that is more like what is here.
                var wanted: [2]f32 = @splat(0);
                var around: [2]f32 = @splat(0);
                var sum: f32 = 0;
                for (corners, weights) |k, weight| {
                    const off = [2]f32{ j.found[0][k] - own[0], j.found[1][k] - own[1] };
                    const like = weight / (0.02 + off[0] * off[0] + off[1] * off[1]);
                    sum += like;
                    for (0..2) |c| {
                        wanted[c] += j.found[c][k] * like;
                        around[c] += j.color[c][k] * weight;
                    }
                }
                for (&wanted) |*v| v.* /= sum;
                // Something small in a color of its own, such as a button.
                const apart = @max(@abs(wanted[0] - around[0]), @abs(wanted[1] - around[1]));
                var much = @min(1, (radius - far) / fade) * (1 - ramp(apart, real[0], real[1]));
                // What is full has no color to go by, and becomes white later.
                much *= 1 - ramp(@max(planes[0][at], green, planes[2][at]), 0.8, 0.95);
                if (much <= 0) continue;
                for ([2]usize{ 0, 2 }, wanted) |channel, stops| {
                    const v = &planes[channel][at];
                    const now: f32 = v.*;
                    const better = @max(0, (green + floor) * @exp2(stops) - floor);
                    v.* = @floatCast(now + (better - now) * much);
                }
            }
        }
    }
};

fn ramp(v: f32, from: f32, to: f32) f32 {
    const t = std.math.clamp((v - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;
const raw = @import("c");
const Source = @import("../../resources/sensor/source.zig").Source;
const Demosaic = @import("../../resources/sensor/demosaic.zig").Demosaic;

const Scan = struct {
    const w = 512;
    const h = 384;
    const n = w * h;
    all: []f16,
    planes: [3][]f16,

    fn init() !Scan {
        const all = try testing.allocator.alloc(f16, 3 * n);
        return .{ .all = all, .planes = .{ all[0..n], all[n..][0..n], all[2 * n ..] } };
    }
    fn deinit(s: Scan) void {
        testing.allocator.free(s.all);
    }

    /// Grey rays from one point, so fine that they can't be resolved near it. What has any
    /// color there is false.
    fn rays(s: Scan, way: Demosaic) !void {
        const data = try testing.allocator.alloc(u16, n);
        defer testing.allocator.free(data);
        for (data, 0..) |*v, i| {
            const x = @as(f32, @floatFromInt(i % w)) + 40;
            const y = @as(f32, @floatFromInt(i / w)) - h / 2 + 0.5;
            v.* = @intFromFloat(20000 + 12000 * @sin(std.math.atan2(y, x) * 400));
        }
        var info = std.mem.zeroes(raw.FcRawInfo);
        info.width = w;
        info.height = h;
        info.stride = w;
        info.data = data.ptr;
        info.cfa = .{ 0, 1, 1, 2 };
        info.white = 65535;
        const source: Source = .{ .info = info };
        try source.renderColors(testing.allocator, .{ .mode = .color, .demosaic = way }, .{}, s.planes);
    }
    fn falseColor(s: Scan) f32 {
        var sum: f32 = 0;
        for (s.planes[0], s.planes[1], s.planes[2]) |r, g, b| sum += @abs(@as(f32, r) - g) + @abs(@as(f32, b) - g);
        return sum / n;
    }
};

const everywhere: Spot = .{ .kind = .moire, .radius = 500, .points = .{ .xy = &.{.{ Scan.w / 2, Scan.h / 2 }} } };

fn drop(patches: [3]heal.Patch) void {
    for (patches) |p| p.deinit(testing.allocator);
}

test "fine grey lines lose their false color, and keep their light" {
    const s: Scan = try .init();
    defer s.deinit();
    for (std.enums.values(Demosaic)) |way| {
        try s.rays(way);
        const green = try testing.allocator.dupe(f16, s.planes[1]);
        defer testing.allocator.free(green);
        const before = s.falseColor();
        drop(try apply(testing.allocator, s.planes, Scan.w, everywhere));
        try testing.expect(s.falseColor() < before / 3);
        try testing.expectEqualSlices(f16, green, s.planes[1]);
    }
}

test "the amount goes evenly from nothing to all of it" {
    const s: Scan = try .init();
    defer s.deinit();
    try s.rays(.lmmse);
    const before = try testing.allocator.dupe(f16, s.all);
    defer testing.allocator.free(before);
    const region: Region = try .take(testing.allocator, .{ s.planes[0], s.planes[1], s.planes[2] }, Scan.w, everywhere);
    defer region.deinit(testing.allocator);
    const solved = try solveNow(testing.allocator, &region);
    defer solved.deinit(testing.allocator);
    var last = s.falseColor();
    for ([_]f32{ 0, 0.5, 1 }) |amount| {
        @memcpy(s.all, before);
        var spot = everywhere;
        spot.amount = amount;
        const patches = try solved.blend(testing.allocator, s.planes, Scan.w, spot);
        defer drop(patches);
        if (amount == 0) try testing.expectEqualSlices(f16, before, s.all) else try testing.expect(s.falseColor() < 0.8 * last);
        last = s.falseColor();
        for (patches, s.planes) |p, plane| p.undo(plane, Scan.w);
        try testing.expectEqualSlices(f16, before, s.all);
    }
}

test "only what was painted over changes, and comes out as in a larger stroke" {
    const s: Scan = try .init();
    defer s.deinit();
    try s.rays(.lmmse);
    const before = try testing.allocator.dupe(f16, s.all);
    defer testing.allocator.free(before);
    drop(try apply(testing.allocator, s.planes, Scan.w, everywhere));
    const whole = try testing.allocator.dupe(f16, s.all);
    defer testing.allocator.free(whole);
    @memcpy(s.all, before);
    const spot: Spot = .{ .kind = .moire, .radius = 40, .points = .{ .xy = &.{ .{ 201, 180 }, .{ 262, 203 } } } };
    drop(try apply(testing.allocator, s.planes, Scan.w, spot));
    var changed: usize = 0;
    for (s.all, before, whole, 0..) |now, was, all, i| {
        const far = spot.distance(.{ .x = @floatFromInt(i % Scan.n % Scan.w), .y = @floatFromInt(i % Scan.n / Scan.w) }, false);
        if (far > 42) try testing.expectEqual(was, now);
        // Well inside of where it fades out.
        if (far < 25) try testing.expectEqual(all, now);
        changed += @intFromBool(now != was);
    }
    try testing.expect(changed > 1000);
}

test "real colors stay, up to where they meet" {
    const s: Scan = try .init();
    defer s.deinit();
    const colors = [2][3]f32{ .{ 0.3, 0.2, 0.1 }, .{ 0.1, 0.2, 0.35 } };
    for (0..Scan.n) |i| for (s.planes, 0..) |plane, channel| {
        plane[i] = @floatCast(colors[@intFromBool(i % Scan.w >= Scan.w / 2)][channel]);
    };
    drop(try apply(testing.allocator, s.planes, Scan.w, everywhere));
    for (0..Scan.n) |i| {
        const x = i % Scan.w;
        if (@abs(@as(i32, @intCast(x)) - Scan.w / 2) < 8) continue;
        for (s.planes, colors[@intFromBool(x >= Scan.w / 2)]) |plane, want| try testing.expectApproxEqRel(want, @as(f32, plane[i]), 0.01);
    }
}

test "damaged strokes do no harm" {
    const s: Scan = try .init();
    defer s.deinit();
    try s.rays(.linear);
    const big = std.math.maxInt(i32);
    for ([_]Spot{
        .{ .kind = .moire },
        .{ .kind = .moire, .points = .{ .xy = &.{.{ big, -big }} } },
        .{ .kind = .moire, .radius = -5, .amount = 9, .points = .{ .xy = &.{.{ 10, 10 }} } },
        .{ .kind = .moire, .radius = 1e9, .points = .{ .xy = &.{ .{ 10, 10 }, .{ -big, big } } } },
    }) |spot| drop(try apply(testing.allocator, s.planes, Scan.w, spot));
    for (s.all) |v| try testing.expect(std.math.isFinite(v));
}
