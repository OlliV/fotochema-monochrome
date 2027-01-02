//! Putting the pictures together. Each is resampled once, straight into the whole, and only
//! where the seams say that it is used; next to them it fades into its neighbour within a cell.
//!
//! That is sharp, but not enough where clouds moved or the light changed. So what is coarser than
//! a cell fades over a longer way, the longer the coarser it is, as in Burt and Adelson's "A
//! multiresolution spline with application to image mosaics" (1983). It is done to the small
//! copies, and what it changes in them is then made to the pictures, as stops.
const std = @import("std");
const layout = @import("layout.zig");
const match = @import("match.zig");
const parallel = @import("../../core/parallel.zig");
const seams = @import("seams.zig");
const Box = layout.Box;
const Canvas = layout.Canvas;
const Grid = layout.Grid;
const Pose = @import("solve.zig").Pose;
const Place = @import("turn.zig").Place;
const View = seams.View;
const Allocator = std.mem.Allocator;

/// How coarse what is treated alike is, as the sigma of a blur in cells. Each goes up to the
/// next, and the last has all the rest.
const sizes = [_]f32{ 0, 1.5, 3, 6 };
/// How far these fade, likewise.
const ways = [_]f32{ 1.5, 3, 6, 16 };
/// Stops at most.
const most = 1.5;

/// How much lighter to make each picture, in stops for each color and for each cell of its
/// view.
pub fn corrections(gpa: Allocator, g: Grid, views: []const View, labels: []const u16) ![][][3]f32 {
    const out = try gpa.alloc([][3]f32, views.len);
    for (out) |*o| o.* = &.{};
    errdefer free(gpa, out);
    // What is left of each to be treated, and a part of that.
    const left = try gpa.alloc([][3]f32, views.len);
    for (left) |*o| o.* = &.{};
    defer free(gpa, left);
    const part = try gpa.alloc([][3]f32, views.len);
    for (part) |*o| o.* = &.{};
    defer free(gpa, part);
    for (views, out, left, part) |*v, *o, *l, *p| {
        o.* = try gpa.alloc([3]f32, v.light.len);
        @memset(o.*, @splat(0));
        l.* = try gpa.alloc([3]f32, v.light.len);
        p.* = try gpa.alloc([3]f32, v.light.len);
    }
    const sum = try gpa.alloc([4]f32, g.w * g.h);
    defer gpa.free(sum);
    for (ways, 0..) |way, level| {
        @memset(sum, @splat(0));
        for (views, left, part, 0..) |*v, all, now, k| {
            const w = v.box.width();
            const h = v.box.height();
            if (level == 0) for (all, v.light) |*a, l| for (a, l) |*x, y| {
                x.* = @log2(@max(0, y) + 0.001);
            };
            @memcpy(now, all);
            if (level + 1 < sizes.len) {
                // Blurred only with itself, so that nothing comes in from outside or from dark corners.
                const share = try gpa.alloc(f32, w * h);
                defer gpa.free(share);
                for (share, 0..) |*p, i| p.* = @max(1e-4, trust(v, i, 1));
                const count = try gpa.dupe(f32, share);
                defer gpa.free(count);
                try match.blur(gpa, count, w, h, sizes[level + 1]);
                const values = try gpa.alloc(f32, w * h);
                defer gpa.free(values);
                for (0..3) |channel| {
                    for (values, share, v.light) |*x, p, l| x.* = p * @log2(@max(0, l[channel]) + 0.001);
                    try match.blur(gpa, values, w, h, sizes[level + 1]);
                    for (now, all, values, count) |*to, *rest, x, n| {
                        to[channel] = rest[channel] - x / n;
                        rest[channel] = x / n;
                    }
                }
            }
            // How much the whole goes by it, which ends before it does.
            const weight = try gpa.alloc(f32, w * h);
            defer gpa.free(weight);
            for (weight, 0..) |*x, i| x.* = if (labels[(v.box.y0 + i / w) * g.w + v.box.x0 + i % w] == k) 1 else 0;
            try match.blur(gpa, weight, w, h, way);
            for (weight, now, 0..) |x, l, i| {
                const by = (x + 1e-5) * trust(v, i, way);
                const to = &sum[(v.box.y0 + i / w) * g.w + v.box.x0 + i % w];
                for (to[0..3], l) |*t, a| t.* += by * a;
                to[3] += by;
            }
        }
        for (views, out, part) |*v, o, now| for (o, now, 0..) |*to, own, i| {
            const s = sum[(v.box.y0 + i / v.box.width()) * g.w + v.box.x0 + i % v.box.width()];
            if (s[3] > 1e-9) for (to, own, s[0..3]) |*x, l, t| {
                x.* += t / s[3] - l;
            };
        };
    }
    for (out) |o| for (o) |*to| for (to) |*x| {
        x.* = std.math.clamp(x.*, -most, most);
    };
    return out;
}

pub fn free(gpa: Allocator, all: [][][3]f32) void {
    for (all) |a| gpa.free(a);
    gpa.free(all);
}

/// 0 at the edge of a picture and next to nothing where it is dark, and 1 from `cells` further in.
fn trust(v: *const View, i: usize, cells: f32) f32 {
    const in = smooth((v.depth[i] - layout.rim + layout.cell / 2) / (cells * layout.cell));
    // Not quite, or a dark cloud that is shown after all would be made as light as in pictures that
    // are used elsewhere.
    return in * @max(0.002, 1 - smooth((v.darker[i] - seams.shaded / 2) / (seams.shaded / 2)));
}

fn smooth(x: f32) f32 {
    const t = std.math.clamp(x, 0, 1);
    return t * t * (3 - 2 * t);
}

/// The whole as light in the colors of the camera, `channels` of them to a pixel.
pub const Whole = struct {
    canvas: Canvas,
    channels: usize,
    data: []u16,

    /// What stands for no light, with room below it for noise, and for the most.
    pub const black = 512;
    pub const white = 65535;

    /// Straight from the system, as it is large.
    pub fn init(canvas: Canvas, channels: usize) !Whole {
        const data = try std.heap.page_allocator.alloc(u16, @as(usize, canvas.w) * canvas.h * channels);
        // Each picture adds its part.
        @memset(data, 0);
        return .{ .canvas = canvas, .channels = channels, .data = data };
    }
    pub fn deinit(w: Whole) void {
        std.heap.page_allocator.free(w.data);
    }
};

pub const Picture = struct {
    planes: []const []const f16,
    w: usize,
    h: usize,
    pose: Place,
    /// What its light is multiplied with.
    gain: f32,
    box: Box,
    correction: []const [3]f32,
};

/// Adds picture `k` where `labels` say so.
pub fn add(gpa: Allocator, whole: *const Whole, g: Grid, labels: []const u16, k: u16, p: *const Picture) !void {
    const taps: Taps = try .init(gpa, 1 / (whole.canvas.scale * p.pose.size()));
    defer taps.deinit(gpa);
    parallel.balanced(whole.canvas.h, Adding{ .whole = whole, .g = g, .labels = labels, .k = k, .p = p, .taps = &taps }, Adding.rows);
}

/// Black where there is no picture.
pub fn addNowhere(whole: *const Whole, g: Grid, labels: []const u16) void {
    parallel.balanced(whole.canvas.h, Adding{ .whole = whole, .g = g, .labels = labels, .k = seams.nowhere, .p = undefined, .taps = undefined }, Adding.rows);
}

/// Catmull and Rom's, made wider where the picture becomes smaller.
const Taps = struct {
    /// Rounded up to whole `lanes`; the ones beyond are 0.
    n: usize,
    /// From the one before the place to the first.
    back: isize,
    table: []f32,

    const lanes = 8;
    const phases = 256;

    fn init(gpa: Allocator, step_: f64) !Taps {
        const step = @max(1, step_);
        const reach: usize = @intFromFloat(@ceil(2 * step));
        const n = std.mem.alignForward(usize, 2 * reach, lanes);
        const table = try gpa.alloc(f32, n * (phases + 1));
        for (0..phases + 1) |phase| {
            const at = @as(f64, @floatFromInt(phase)) / phases;
            var sum: f64 = 0;
            for (0..n) |i| sum += kernel((@as(f64, @floatFromInt(i)) - @as(f64, @floatFromInt(reach - 1)) - at) / step);
            for (table[phase * n ..][0..n], 0..) |*t, i| {
                t.* = @floatCast(kernel((@as(f64, @floatFromInt(i)) - @as(f64, @floatFromInt(reach - 1)) - at) / step) / sum);
            }
        }
        return .{ .n = n, .back = @intCast(reach - 1), .table = table };
    }
    fn deinit(t: Taps, gpa: Allocator) void {
        gpa.free(t.table);
    }

    fn kernel(x_: f64) f64 {
        const x = @abs(x_);
        if (x >= 2) return 0;
        return if (x < 1) (1.5 * x - 2.5) * x * x + 1 else ((-0.5 * x + 2.5) * x - 4) * x + 2;
    }

    const At = struct { from: isize, weights: []const f32 };
    fn of(t: *const Taps, v: f64) At {
        const whole = @floor(v);
        const phase: usize = @intFromFloat(@round((v - whole) * phases));
        return .{ .from = @as(isize, @intFromFloat(whole)) - t.back, .weights = t.table[phase * t.n ..][0..t.n] };
    }
};

const Adding = struct {
    whole: *const Whole,
    g: Grid,
    labels: []const u16,
    k: u16,
    p: *const Picture,
    taps: *const Taps,

    const V = @Vector(Taps.lanes, f32);

    fn rows(j: Adding, y0: usize, y1: usize) void {
        for (y0..y1) |y| j.row(y);
    }

    /// 1 if the cell is this picture's. Those outside are as the nearest.
    fn has(j: *const Adding, x: isize, y: isize) f32 {
        const cx: usize = @intCast(std.math.clamp(x, 0, @as(isize, @intCast(j.g.w - 1))));
        const cy: usize = @intCast(std.math.clamp(y, 0, @as(isize, @intCast(j.g.h - 1))));
        return if (j.labels[cy * j.g.w + cx] == j.k) 1 else 0;
    }

    fn row(j: *const Adding, y: usize) void {
        const c = &j.whole.canvas;
        const channels = j.whole.channels;
        const out = j.whole.data[y * c.w * channels ..][0 .. c.w * channels];
        const wy = c.y + (@as(f64, @floatFromInt(y)) + 0.5) / c.scale;
        const gy = (wy - j.g.y) / layout.cell - 0.5;
        const row_cell: isize = @intFromFloat(@floor(gy));
        const fy: f32 = @floatCast(gy - @floor(gy));
        var x: usize = 0;
        while (x < c.w) {
            // All pixels between the middles of the same cells.
            const gx0 = (c.x + (@as(f64, @floatFromInt(x)) + 0.5) / c.scale - j.g.x) / layout.cell - 0.5;
            const column: isize = @intFromFloat(@floor(gx0));
            const end_at = ((@as(f64, @floatFromInt(column)) + 1.5) * layout.cell + j.g.x - c.x) * c.scale - 0.5;
            const end: usize = @min(c.w, @max(x + 1, @as(usize, @intFromFloat(@max(0, @ceil(end_at))))));
            defer x = end;
            const a = std.math.lerp(j.has(column, row_cell), j.has(column, row_cell + 1), fy);
            const b = std.math.lerp(j.has(column + 1, row_cell), j.has(column + 1, row_cell + 1), fy);
            if (a == 0 and b == 0) continue;
            for (x..end) |px| {
                const wx = c.x + (@as(f64, @floatFromInt(px)) + 0.5) / c.scale;
                const fx: f32 = @floatCast((wx - j.g.x) / layout.cell - 0.5 - @as(f64, @floatFromInt(column)));
                const weight = std.math.lerp(a, b, fx);
                if (weight <= 1e-5) continue;
                const to = out[px * channels ..][0..channels];
                if (j.k == seams.nowhere) {
                    for (to) |*o| o.* +|= @intFromFloat(@round(weight * Whole.black));
                } else j.pixel(to, weight, wx, wy);
            }
        }
    }

    fn pixel(j: *const Adding, to: []u16, weight: f32, wx: f64, wy: f64) void {
        const p = j.p;
        const at = p.pose.from(.{ wx, wy });
        const tx = j.taps.of(at[0] + @as(f64, @floatFromInt(p.w)) / 2 - 0.5);
        const ty = j.taps.of(at[1] + @as(f64, @floatFromInt(p.h)) / 2 - 0.5);
        var light: [3]f32 = undefined;
        for (light[0..to.len], p.planes) |*l, plane| l.* = j.sample(plane, tx, ty);
        const stops = j.correction(wx, wy);
        // What has no more to give stays white.
        var peak: f32 = 0;
        for (light[0..to.len]) |l| peak = @max(peak, l);
        const full = smooth((peak - 0.85) / 0.1);
        for (to, light[0..to.len], 0..) |*o, l, i| {
            const s = if (to.len == 1) (stops[0] + 2 * stops[1] + stops[2]) / 4 else stops[i];
            const v = l * p.gain * @exp2(std.math.lerp(s, @max(0, s), full));
            const whole = std.math.clamp(Whole.black + v * (Whole.white - Whole.black), 0, Whole.white);
            o.* +|= @intFromFloat(@round(weight * whole));
        }
    }

    fn sample(j: *const Adding, plane: []const f16, tx: Taps.At, ty: Taps.At) f32 {
        const p = j.p;
        const n = j.taps.n;
        const inside = tx.from >= 0 and @as(usize, @intCast(tx.from)) + n <= p.w;
        var sum: V = @splat(0);
        var low: V = @splat(std.math.inf(f32));
        var high: V = @splat(-std.math.inf(f32));
        for (ty.weights, 0..) |wy, i| {
            if (wy == 0) continue;
            const y: usize = @intCast(std.math.clamp(ty.from + @as(isize, @intCast(i)), 0, @as(isize, @intCast(p.h - 1))));
            const line = plane[y * p.w ..][0..p.w];
            var k: usize = 0;
            while (k < n) : (k += Taps.lanes) {
                const wx: V = tx.weights[k..][0..Taps.lanes].*;
                var v: @Vector(Taps.lanes, f16) = undefined;
                if (inside) {
                    v = line[@as(usize, @intCast(tx.from)) + k ..][0..Taps.lanes].*;
                } else inline for (0..Taps.lanes) |lane| {
                    v[lane] = line[@intCast(std.math.clamp(tx.from + @as(isize, @intCast(k + lane)), 0, @as(isize, @intCast(p.w - 1))))];
                }
                const f: V = @floatCast(v);
                sum = @mulAdd(V, wx * @as(V, @splat(wy)), f, sum);
                const used = wx != @as(V, @splat(0));
                low = @select(f32, used, @min(low, f), low);
                high = @select(f32, used, @max(high, f), high);
            }
        }
        // No halos around what is very light, where light rings more than the eye forgives.
        return std.math.clamp(@reduce(.Add, sum), @reduce(.Min, low), @reduce(.Max, high));
    }

    fn correction(j: *const Adding, wx: f64, wy: f64) [3]f32 {
        const b = j.p.box;
        const w = b.width();
        const x = std.math.clamp((wx - j.g.x) / layout.cell - 0.5 - @as(f64, @floatFromInt(b.x0)), 0, @as(f64, @floatFromInt(w - 1)));
        const y = std.math.clamp((wy - j.g.y) / layout.cell - 0.5 - @as(f64, @floatFromInt(b.y0)), 0, @as(f64, @floatFromInt(b.height() - 1)));
        const x0: usize = @intFromFloat(x);
        const y0: usize = @intFromFloat(y);
        const x1 = @min(w - 1, x0 + 1);
        const y1 = @min(b.height() - 1, y0 + 1);
        const fx: @Vector(3, f32) = @splat(@floatCast(x - @floor(x)));
        const fy: @Vector(3, f32) = @splat(@floatCast(y - @floor(y)));
        const all = j.p.correction;
        const top = std.math.lerp(@as(@Vector(3, f32), all[y0 * w + x0]), @as(@Vector(3, f32), all[y0 * w + x1]), fx);
        const bottom = std.math.lerp(@as(@Vector(3, f32), all[y1 * w + x0]), @as(@Vector(3, f32), all[y1 * w + x1]), fx);
        return std.math.lerp(top, bottom, fy);
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// What the lens shows, by the place in the whole.
fn scene(x: f64, y: f64) f32 {
    return @floatCast(0.3 + 0.05 * @sin(x / 5) * @cos(y / 4) + 0.0002 * x);
}

test "pieces of a picture make the picture again" {
    const gpa = testing.allocator;
    const w = 640;
    const h = 480;
    const size = [2]f64{ w, h };
    // The second is larger and turned, and half as light.
    const poses = [2]Pose{ .{}, .{ .a = 1.004, .b = 0.002, .x = 300.4, .y = 20.7 } };
    const g: Grid = .around(&poses, size);
    for ([_]?f64{ null, 0.4 }) |scale| {
        var views: [2]View = undefined;
        var planes: [2][]f16 = undefined;
        for (&planes, &views, poses, 0..) |*plane, *v, p, k| {
            plane.* = try gpa.alloc(f16, w * h);
            const light = try gpa.alloc([3]f32, w / 16 * h / 16);
            defer gpa.free(light);
            @memset(light, @splat(0));
            for (0..h) |y| for (0..w) |x| {
                const at = p.to(.{ @as(f64, @floatFromInt(x)) + 0.5 - w / 2, @as(f64, @floatFromInt(y)) + 0.5 - h / 2 });
                const value = scene(at[0], at[1]);
                plane.*[y * w + x] = @floatCast(if (k == 1) value / 2 else value);
                for (&light[y / 16 * (w / 16) + x / 16]) |*l| l.* += value / 256;
            };
            v.* = try seams.view(gpa, g, &.{ .light = light, .w = w / 16, .h = h / 16 }, p, size);
        }
        defer for (planes, views) |plane, v| {
            gpa.free(plane);
            v.deinit(gpa);
        };
        try seams.compare(gpa, g, &views);
        const labels = try gpa.alloc(u16, g.w * g.h);
        defer gpa.free(labels);
        try seams.find(gpa, g, &views, labels);
        const full = try gpa.alloc(bool, labels.len);
        defer gpa.free(full);
        for (full, labels) |*f, l| f.* = l != seams.nowhere;
        const fix = try corrections(gpa, g, &views, labels);
        defer free(gpa, fix);
        try seams.spread(gpa, labels, g.w);
        const canvas: Canvas = .of(g, try layout.inside(gpa, full, g.w), .{ .scale = scale });
        const whole: Whole = try .init(canvas, 1);
        defer whole.deinit();
        for (planes, poses, views, fix, 0..) |plane, p, v, f, k| {
            try add(gpa, &whole, g, labels, @intCast(k), &.{ .planes = &.{plane}, .w = w, .h = h, .pose = .{ .shift = p }, .gain = if (k == 1) 2 else 1, .box = v.box, .correction = f });
        }
        addNowhere(&whole, g, labels);
        try testing.expect(canvas.w > 850 * canvas.scale and canvas.h > 400 * canvas.scale);
        for (0..canvas.h) |y| for (0..canvas.w) |x| {
            const want = scene(canvas.x + (@as(f64, @floatFromInt(x)) + 0.5) / canvas.scale, canvas.y + (@as(f64, @floatFromInt(y)) + 0.5) / canvas.scale);
            const got = (@as(f32, @floatFromInt(whole.data[y * canvas.w + x])) - Whole.black) / (Whole.white - Whole.black);
            try testing.expectApproxEqAbs(want, got, @as(f32, if (scale == null) 0.006 else 0.012));
        };
    }
}
