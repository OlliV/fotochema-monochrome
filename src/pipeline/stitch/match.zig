//! Finding the same things in two pictures that overlap, in two steps. Small copies are
//! correlated at every shift at once, which says about where each picture lies. Then pieces
//! of the larger ones are looked for right around there, to a small part of a pixel.
//!
//! Only contours and texture count, as the logarithm of the light without what changes slowly,
//! so neither the exposure nor falloff of the lens matters.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const fft = @import("../../core/fft.zig");
const simd = @import("../../core/simd.zig");
const Source = @import("../../resources/sensor/source.zig").Source;
const Progress = @import("../../core/progress.zig").Progress;
const solve = @import("solve.zig");
const turn = @import("turn.zig");
const Pose = solve.Pose;
const Match = solve.Match;
const Allocator = std.mem.Allocator;

/// Pixels of the picture across one of `Evidence.fine`.
pub const fine = 2;
/// And across one of `Evidence.rough`.
pub const rough = 16;

pub const Plane = struct {
    data: []f16,
    w: usize,
    h: usize,

    fn init(gpa: Allocator, w: usize, h: usize) !Plane {
        return .{ .data = try gpa.alloc(f16, w * h), .w = w, .h = h };
    }
    fn deinit(p: Plane, gpa: Allocator) void {
        gpa.free(p.data);
    }
};

/// What is kept of a picture to find its place with.
pub const Evidence = struct {
    fine: Plane,
    rough: Plane,

    /// `lens` if the camera may have been turned: then the picture is taken as it is on its own
    /// cylinder.
    pub fn of(gpa: Allocator, source: *const Source, lens: ?*const turn.Lens) !Evidence {
        const w = source.info.width / fine;
        const h = source.info.height / fine;
        // Light as its logarithm, with as little noise as half the size allows.
        const light = try gpa.alloc(f32, w * h);
        defer gpa.free(light);
        parallel.rows(h, Halving{ .source = source, .w = w, .out = light }, Halving.run);
        if (lens) |l| {
            const flat = try gpa.dupe(f32, light);
            defer gpa.free(flat);
            parallel.balanced(h, Rolling{ .lens = l, .from = flat, .w = w, .h = h, .out = light }, Rolling.run);
        }
        const each = rough / fine;
        const small_w = w / each;
        const small_h = h / each;
        const small = try gpa.alloc(f32, small_w * small_h);
        defer gpa.free(small);
        for (0..small_h) |y| for (0..small_w) |x| {
            var sum: f32 = 0;
            for (0..each) |k| {
                for (light[(y * each + k) * w + x * each ..][0..each]) |v| sum += v;
            }
            small[y * small_w + x] = sum / (each * each);
        };
        const near: Plane = try .init(gpa, w, h);
        errdefer near.deinit(gpa);
        try band(gpa, light, w, h, 1, 8, near.data);
        const far: Plane = try .init(gpa, small_w, small_h);
        errdefer far.deinit(gpa);
        try band(gpa, small, small_w, small_h, 0, 6, far.data);
        return .{ .fine = near, .rough = far };
    }

    pub fn deinit(e: Evidence, gpa: Allocator) void {
        e.fine.deinit(gpa);
        e.rough.deinit(gpa);
    }
};

const Halving = struct {
    source: *const Source,
    w: usize,
    out: []f32,

    fn run(j: Halving, y0: usize, y1: usize) void {
        const s = j.source;
        const scale = s.scale();
        for (y0..y1) |y| for (j.out[y * j.w ..][0..j.w], 0..) |*o, x| {
            var sum: f32 = 0;
            var n: f32 = 0;
            for (0..4) |i| {
                const px = x * 2 + (i & 1);
                const py = y * 2 + (i >> 1);
                if (s.color(px, py) != 1) continue;
                sum += s.value(px, py);
                n += 1;
            }
            // With a floor, or the noise of deep shadows would count most.
            o.* = @log2(@max(0, sum / n * scale) + 0.001);
        };
    }
};

/// Lays a picture on its own cylinder. What is outside goes on as the edge.
const Rolling = struct {
    lens: *const turn.Lens,
    from: []const f32,
    w: usize,
    h: usize,
    out: []f32,

    fn run(j: Rolling, y0: usize, y1: usize) void {
        const own: turn.Turn = .{ .lens = j.lens };
        const middle = [2]f64{ @as(f64, @floatFromInt(j.w)) / 2, @as(f64, @floatFromInt(j.h)) / 2 };
        for (y0..y1) |y| for (j.out[y * j.w ..][0..j.w], 0..) |*o, x| {
            const at = own.from(.{ (@as(f64, @floatFromInt(x)) + 0.5 - middle[0]) * fine, (@as(f64, @floatFromInt(y)) + 0.5 - middle[1]) * fine });
            const px = std.math.clamp(at[0] / fine + middle[0] - 0.5, 0, @as(f64, @floatFromInt(j.w - 1)));
            const py = std.math.clamp(at[1] / fine + middle[1] - 0.5, 0, @as(f64, @floatFromInt(j.h - 1)));
            const left: usize = @intFromFloat(px);
            const top: usize = @intFromFloat(py);
            const right = @min(j.w - 1, left + 1);
            const bottom = @min(j.h - 1, top + 1);
            const fx: f32 = @floatCast(px - @floor(px));
            const fy: f32 = @floatCast(py - @floor(py));
            o.* = std.math.lerp(
                std.math.lerp(j.from[top * j.w + left], j.from[top * j.w + right], fx),
                std.math.lerp(j.from[bottom * j.w + left], j.from[bottom * j.w + right], fx),
                fy,
            );
        };
    }
};

/// Without what is finer than `from` and coarser than `to`, both as the sigma of a blur.
fn band(gpa: Allocator, in: []const f32, w: usize, h: usize, from: f32, to: f32, out: []f16) !void {
    const a = try gpa.dupe(f32, in);
    defer gpa.free(a);
    const b = try gpa.dupe(f32, in);
    defer gpa.free(b);
    if (from > 0) try blur(gpa, a, w, h, from);
    try blur(gpa, b, w, h, to);
    for (out, a, b) |*o, p, q| o.* = @floatCast(std.math.clamp(p - q, -2, 2));
}

/// A Gaussian blur, which goes on past the edges as they are.
pub fn blur(gpa: Allocator, data: []f32, w: usize, h: usize, sigma: f32) !void {
    const reach: usize = @intFromFloat(@ceil(3 * sigma));
    const weights = try gpa.alloc(f32, reach * 2 + 1);
    defer gpa.free(weights);
    var sum: f32 = 0;
    for (weights, 0..) |*v, i| {
        const d = (@as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(reach))) / sigma;
        v.* = @exp(-0.5 * d * d);
        sum += v.*;
    }
    for (weights) |*v| v.* /= sum;
    const room = try gpa.alloc(f32, data.len);
    defer gpa.free(room);
    const Job = struct {
        from: []const f32,
        to: []f32,
        w: usize,
        h: usize,
        reach: usize,
        weights: []const f32,

        fn across(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| {
                const row = j.from[y * j.w ..][0..j.w];
                for (j.to[y * j.w ..][0..j.w], 0..) |*o, x| {
                    var v: f32 = 0;
                    if (x >= j.reach and x + j.reach < j.w) {
                        v = dot(row[x - j.reach ..][0..j.weights.len], j.weights);
                    } else for (j.weights, 0..) |k, i| v += k * row[@min(j.w - 1, (x + i) -| j.reach)];
                    o.* = v;
                }
            }
        }
        fn down(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| {
                const row = j.to[y * j.w ..][0..j.w];
                @memset(row, 0);
                for (j.weights, 0..) |k, i| {
                    const from = j.from[@min(j.h - 1, (y + i) -| j.reach) * j.w ..][0..j.w];
                    for (row, from) |*o, v| o.* += k * v;
                }
            }
        }
    };
    parallel.rows(h, Job{ .from = data, .to = room, .w = w, .h = h, .reach = reach, .weights = weights }, Job.across);
    parallel.rows(h, Job{ .from = room, .to = data, .w = w, .h = h, .reach = reach, .weights = weights }, Job.down);
}

fn dot(a: []const f32, b: []const f32) f32 {
    var sum: simd.F = @splat(0);
    var i: usize = 0;
    while (i + simd.n <= a.len) : (i += simd.n) sum = @mulAdd(simd.F, a[i..][0..simd.n].*, b[i..][0..simd.n].*, sum);
    var out = @reduce(.Add, sum);
    while (i < a.len) : (i += 1) out += a[i] * b[i];
    return out;
}

/// How two pictures lie to each other, going by the small copies.
pub const Link = struct {
    pair: [2]u16,
    /// Where the second begins in the first, in pixels.
    by: [2]f64,
    /// How alike they are there, up to 1, and how much of them that is.
    alike: f32,
    share: f32,

    /// Small overlaps are often alike by chance.
    pub fn weight(l: Link) f32 {
        return l.alike * @sqrt(l.share);
    }
};

/// Less overlap than this is not looked at.
const least_share = 0.04;

/// The best shift of every picture against every other.
pub fn links(gpa: Allocator, all: []const Evidence, progress: *Progress, to: u32) ![]Link {
    const w = all[0].rough.w;
    const h = all[0].rough.h;
    // Wraps around, but only where the overlap is too small to count.
    const plan_w = try std.math.ceilPowerOfTwo(usize, w * 19 / 10);
    const plan_h = try std.math.ceilPowerOfTwo(usize, h * 19 / 10);
    var plan: fft.Plan = try .init(gpa, plan_w, plan_h);
    defer plan.deinit(gpa);
    const n = plan_w * plan_h;
    const spectra = try gpa.alloc(fft.Complex, n * all.len);
    defer gpa.free(spectra);
    // How much there is in each part, as sums from the corner.
    const sums = try gpa.alloc(f64, (w + 1) * (h + 1) * all.len);
    defer gpa.free(sums);
    const out = try gpa.alloc(Link, all.len * (all.len - 1) / 2);
    errdefer gpa.free(out);
    try progress.stage(to, out.len);
    var failed: std.atomic.Value(bool) = .init(false);
    const job: Linking = .{ .gpa = gpa, .all = all, .plan = &plan, .spectra = spectra, .sums = sums, .out = out, .progress = progress, .failed = &failed };
    parallel.balanced(all.len, job, Linking.transform);
    parallel.balanced(out.len, job, Linking.run);
    if (failed.load(.monotonic)) return error.OutOfMemory;
    if (progress.stopped.load(.monotonic)) return error.Stopped;
    return out;
}

const Linking = struct {
    gpa: Allocator,
    all: []const Evidence,
    plan: *const fft.Plan,
    spectra: []fft.Complex,
    sums: []f64,
    out: []Link,
    progress: *Progress,
    failed: *std.atomic.Value(bool),

    fn transform(j: Linking, from: usize, to: usize) void {
        const n = j.plan.w * j.plan.h;
        const room = j.gpa.alloc(fft.Complex, n) catch return j.failed.store(true, .monotonic);
        defer j.gpa.free(room);
        for (from..to) |i| {
            const p = j.all[i].rough;
            const spectrum = j.spectra[i * n ..][0..n];
            const sums = j.sums[i * (p.w + 1) * (p.h + 1) ..];
            @memset(spectrum, .{ .re = 0, .im = 0 });
            @memset(sums[0 .. p.w + 1], 0);
            for (0..p.h) |y| {
                var row: f64 = 0;
                sums[(y + 1) * (p.w + 1)] = 0;
                for (0..p.w) |x| {
                    const v = std.math.clamp(@as(f32, p.data[y * p.w + x]), -1, 1);
                    spectrum[y * j.plan.w + x].re = v;
                    row += v * v;
                    sums[(y + 1) * (p.w + 1) + x + 1] = sums[y * (p.w + 1) + x + 1] + row;
                }
            }
            j.plan.run(spectrum, room, false);
        }
    }

    fn inside(j: Linking, i: usize, x0: usize, y0: usize, w: usize, h: usize) f64 {
        const p = j.all[i].rough;
        const s = j.sums[i * (p.w + 1) * (p.h + 1) ..];
        const across = p.w + 1;
        return s[(y0 + h) * across + x0 + w] - s[y0 * across + x0 + w] - s[(y0 + h) * across + x0] + s[y0 * across + x0];
    }

    fn run(j: Linking, from: usize, to: usize) void {
        const n = j.plan.w * j.plan.h;
        const both = j.gpa.alloc(fft.Complex, n * 2) catch return j.failed.store(true, .monotonic);
        defer j.gpa.free(both);
        const w = j.all[0].rough.w;
        const h = j.all[0].rough.h;
        for (from..to) |k| {
            if (!j.progress.next()) return;
            // The k-th pair.
            var i: usize = 0;
            var left = k;
            while (left >= j.all.len - 1 - i) : (i += 1) left -= j.all.len - 1 - i;
            const other = i + 1 + left;
            for (both[0..n], j.spectra[i * n ..][0..n], j.spectra[other * n ..][0..n]) |*o, p, q| {
                o.* = .{ .re = p.re * q.re + p.im * q.im, .im = p.im * q.re - p.re * q.im };
            }
            j.plan.run(both[0..n], both[n..], true);
            var best: Link = .{ .pair = .{ @intCast(i), @intCast(other) }, .by = .{ 0, 0 }, .alike = 0, .share = 0 };
            const count: f64 = @floatFromInt(n);
            const area: f64 = @floatFromInt(w * h);
            for (0..j.plan.h) |py| for (0..j.plan.w) |px| {
                const x = signed(px, j.plan.w);
                const y = signed(py, j.plan.h);
                if (@abs(x) >= w or @abs(y) >= h) continue;
                const ow = w - @abs(x);
                const oh = h - @abs(y);
                const share = @as(f64, @floatFromInt(ow * oh)) / area;
                if (share < least_share) continue;
                const v: f64 = both[py * j.plan.w + px].re / count;
                if (v <= 0) continue;
                const first = j.inside(i, @intCast(@max(0, x)), @intCast(@max(0, y)), ow, oh);
                const second = j.inside(other, @intCast(@max(0, -x)), @intCast(@max(0, -y)), ow, oh);
                const alike = v / @sqrt(@max(first * second, 1e-4 * area));
                const now: Link = .{ .pair = best.pair, .by = .{ @floatFromInt(x * rough), @floatFromInt(y * rough) }, .alike = @floatCast(alike), .share = @floatCast(share) };
                if (now.weight() > best.weight()) best = now;
            };
            j.out[k] = best;
        }
    }

    fn signed(i: usize, n: usize) isize {
        return if (i < n / 2) @intCast(i) else @as(isize, @intCast(i)) - @as(isize, @intCast(n));
    }
};

/// Across a piece, in pixels of `Evidence.fine`.
const piece = 128;
/// How far from where it should be it is looked for.
const search = 48;
/// The first look is this much coarser.
const coarser = 4;
/// Pieces across and down an overlap.
const columns = 10;
const lines = 8;
/// A piece has to have this much texture, and to be this much alike.
const least_texture = 0.015;
const least_alike = 0.7;

/// The same things in both pictures of each pair of `pairs`, whose poses are about right.
pub fn matches(gpa: Allocator, all: []const Evidence, poses: anytype, pairs: []const [2]u16, progress: *Progress, to: u32) ![]Match {
    const found = try gpa.alloc(?Match, pairs.len * columns * lines);
    defer gpa.free(found);
    @memset(found, null);
    try progress.stage(to, pairs.len);
    parallel.balanced(pairs.len, Matching(@TypeOf(poses)){ .all = all, .poses = poses, .pairs = pairs, .out = found, .progress = progress }, Matching(@TypeOf(poses)).run);
    if (progress.stopped.load(.monotonic)) return error.Stopped;
    var out: std.ArrayList(Match) = .empty;
    errdefer out.deinit(gpa);
    for (found) |f| if (f) |m| try out.append(gpa, m);
    return out.toOwnedSlice(gpa);
}

fn Matching(comptime Poses: type) type {
    return struct {
        const Self = @This();

        all: []const Evidence,
        poses: Poses,
        pairs: []const [2]u16,
        out: []?Match,
        progress: *Progress,

        fn run(j: Self, from: usize, to: usize) void {
            for (from..to) |k| {
                if (!j.progress.next()) return;
                j.pair(j.pairs[k], j.out[k * columns * lines ..][0 .. columns * lines]);
            }
        }

        fn pair(j: Self, which: [2]u16, out: []?Match) void {
            const a = &j.all[which[0]].fine;
            const b = &j.all[which[1]].fine;
            const middle = [2]f64{ @as(f64, @floatFromInt(a.w)) / 2, @as(f64, @floatFromInt(a.h)) / 2 };
            const shift = j.poses[which[0]].from(j.poses[which[1]].to(.{ 0, 0 }));
            // The part of the first that the second has too.
            var low: [2]f64 = undefined;
            var size: [2]f64 = undefined;
            for (&low, &size, shift, [2]usize{ a.w, a.h }) |*l, *s, by, n| {
                l.* = @max(0, by / fine) + search;
                s.* = @as(f64, @floatFromInt(n)) - @abs(by / fine) - piece - 2 * search;
                if (s.* < 0) return;
            }
            for (0..lines) |row| for (0..columns) |column| {
                const x: usize = @intFromFloat(low[0] + size[0] * @as(f64, @floatFromInt(column)) / (columns - 1));
                const y: usize = @intFromFloat(low[1] + size[1] * @as(f64, @floatFromInt(row)) / (lines - 1));
                const at = [2]f64{ (@as(f64, @floatFromInt(x + piece / 2)) - middle[0]) * fine, (@as(f64, @floatFromInt(y + piece / 2)) - middle[1]) * fine };
                const there = j.poses[which[1]].from(j.poses[which[0]].to(at));
                const tx: isize = @intFromFloat(@round(there[0] / fine + middle[0] - piece / 2));
                const ty: isize = @intFromFloat(@round(there[1] / fine + middle[1] - piece / 2));
                const found = Piece.look(a, b, x, y, tx, ty) orelse continue;
                out[row * columns + column] = .{ .pair = which, .at = .{ at, .{ (found[0] + piece / 2 - middle[0]) * fine, (found[1] + piece / 2 - middle[1]) * fine } } };
            };
        }
    };
}

const Piece = struct {
    /// Where the piece at `x`, `y` of `a` is in `b`, near `tx`, `ty`.
    fn look(a: *const Plane, b: *const Plane, x: usize, y: usize, tx: isize, ty: isize) ?[2]f64 {
        var from: [piece * piece]f32 = undefined;
        if (!Cut.take(a, @intCast(x), @intCast(y), piece, piece, &from)) return null;
        const wide = piece + 2 * search;
        var around: [wide * wide]f32 = undefined;
        if (!Cut.take(b, tx - search, ty - search, wide, wide, &around)) return null;
        // Coarsely first, everywhere.
        const small = piece / coarser;
        const small_wide = wide / coarser;
        var few: [small * small]f32 = undefined;
        Cut.reduce(&from, piece, &few);
        var few_around: [small_wide * small_wide]f32 = undefined;
        Cut.reduce(&around, wide, &few_around);
        if (Cut.centre(&from) < least_texture) return null;
        _ = Cut.centre(&few);
        var best: f32 = 0;
        var at: [2]usize = .{ 0, 0 };
        for (0..small_wide - small + 1) |sy| for (0..small_wide - small + 1) |sx| {
            const v = Cut.alike(&few, small, few_around[sy * small_wide + sx ..], small_wide);
            if (v > best) {
                best = v;
                at = .{ sx * coarser, sy * coarser };
            }
        };
        if (best < least_alike - 0.2) return null;
        // Then to the pixel, with one more around it to go on from there.
        const near = coarser + 1;
        const side = 2 * near + 1;
        var scores: [side * side]f32 = @splat(-1);
        best = 0;
        var top: [2]usize = .{ 0, 0 };
        for (0..side) |sy| for (0..side) |sx| {
            const px = at[0] + sx;
            const py = at[1] + sy;
            if (px < near or py < near or px - near > 2 * search or py - near > 2 * search) continue;
            const v = Cut.alike(&from, piece, around[(py - near) * wide + px - near ..], wide);
            scores[sy * side + sx] = v;
            if (v > best) {
                best = v;
                top = .{ sx, sy };
            }
        };
        if (best < least_alike or top[0] == 0 or top[1] == 0 or top[0] == side - 1 or top[1] == side - 1) return null;
        const i = top[1] * side + top[0];
        const beside = [4]f32{ scores[i - 1], scores[i + 1], scores[i - side], scores[i + side] };
        if (@min(beside[0], beside[1], beside[2], beside[3]) < 0) return null;
        const dx = peak(beside[0], best, beside[1]);
        const dy = peak(beside[2], best, beside[3]);
        return .{
            @as(f64, @floatFromInt(tx - search + @as(isize, @intCast(at[0] + top[0])) - near)) + dx,
            @as(f64, @floatFromInt(ty - search + @as(isize, @intCast(at[1] + top[1])) - near)) + dy,
        };
    }

    /// The top of a parabola through three values, from the middle one.
    fn peak(before: f32, at: f32, after: f32) f64 {
        const bend = 2 * at - before - after;
        return if (bend < 1e-6) 0 else std.math.clamp((after - before) / (2 * bend), -0.5, 0.5);
    }
};

/// Small squares of a plane.
const Cut = struct {
    fn take(p: *const Plane, x: isize, y: isize, w: usize, h: usize, out: []f32) bool {
        if (x < 0 or y < 0 or @as(usize, @intCast(x)) + w > p.w or @as(usize, @intCast(y)) + h > p.h) return false;
        for (0..h) |row| {
            const from = p.data[(@as(usize, @intCast(y)) + row) * p.w + @as(usize, @intCast(x)) ..][0..w];
            for (out[row * w ..][0..w], from) |*o, v| o.* = v;
        }
        return true;
    }

    fn reduce(from: []const f32, w: usize, to: []f32) void {
        const n = w / coarser;
        for (0..n) |y| for (0..n) |x| {
            var sum: f32 = 0;
            for (0..coarser) |k| for (from[(y * coarser + k) * w + x * coarser ..][0..coarser]) |v| {
                sum += v;
            };
            to[y * n + x] = sum / (coarser * coarser);
        };
    }

    /// Makes the mean 0 and the sum of the squares 1. Returns how much it varied.
    fn centre(a: []f32) f32 {
        const n: f32 = @floatFromInt(a.len);
        var mean: f32 = 0;
        for (a) |v| mean += v;
        mean /= n;
        var square: f32 = 0;
        for (a) |*v| {
            v.* -= mean;
            square += v.* * v.*;
        }
        const k = 1 / @sqrt(@max(square, 1e-12));
        for (a) |*v| v.* *= k;
        return @sqrt(square / n);
    }

    /// The correlation of `a`, which is centred, with a square as large.
    fn alike(a: []const f32, n: usize, b: []const f32, stride: usize) f32 {
        var both: simd.F = @splat(0);
        var sum: simd.F = @splat(0);
        var square: simd.F = @splat(0);
        for (0..n) |y| {
            const p = a[y * n ..][0..n];
            const q = b[y * stride ..][0..n];
            var i: usize = 0;
            while (i < n) : (i += simd.n) {
                const v: simd.F = q[i..][0..simd.n].*;
                both = @mulAdd(simd.F, p[i..][0..simd.n].*, v, both);
                sum += v;
                square = @mulAdd(simd.F, v, v, square);
            }
        }
        const mean = @reduce(.Add, sum);
        const left = @reduce(.Add, square) - mean * mean / @as(f32, @floatFromInt(n * n));
        return @reduce(.Add, both) / @sqrt(@max(left, 1e-9));
    }
};

test "finds where a picture lies in another" {
    const gpa = std.testing.allocator;
    const w = 512;
    const h = 384;
    const each = rough / fine;
    // A large picture of soft noise, and two windows on it.
    const large_w = w + 160;
    const large_h = h + 40;
    const large = try gpa.alloc(f32, large_w * large_h);
    defer gpa.free(large);
    var random: std.Random.DefaultPrng = .init(7);
    for (large) |*v| v.* = (random.random().float(f32) - 0.5) * 8;
    try blur(gpa, large, large_w, large_h, 3);
    const corners = [2][2]usize{ .{ 0, 24 }, .{ 160, 0 } };
    var all: [2]Evidence = undefined;
    for (&all, corners) |*e, corner| {
        e.* = .{ .fine = try .init(gpa, w, h), .rough = try .init(gpa, w / each, h / each) };
        for (0..h) |y| for (0..w) |x| {
            e.fine.data[y * w + x] = @floatCast(large[(y + corner[1]) * large_w + x + corner[0]]);
        };
        for (0..h / each) |y| for (0..w / each) |x| {
            var sum: f32 = 0;
            for (0..each) |k| for (e.fine.data[(y * each + k) * w + x * each ..][0..each]) |v| {
                sum += v;
            };
            e.rough.data[y * (w / each) + x] = @floatCast(sum / (each * each));
        };
    }
    defer for (all) |e| e.deinit(gpa);
    var progress: Progress = .{};
    const found = try links(gpa, &all, &progress, 1);
    defer gpa.free(found);
    try std.testing.expectEqual([2]f64{ 320, -48 }, found[0].by);
    try std.testing.expect(found[0].alike > 0.9);
    // From a place that is only about right.
    const poses = [2]Pose{ .{}, .{ .x = 330, .y = -40 } };
    const same = try matches(gpa, &all, &poses, &.{.{ 0, 1 }}, &progress, 2);
    defer gpa.free(same);
    try std.testing.expect(same.len > 40);
    for (same) |m| {
        try std.testing.expectApproxEqAbs(320, m.at[0][0] - m.at[1][0], 0.2);
        try std.testing.expectApproxEqAbs(-48, m.at[0][1] - m.at[1][1], 0.2);
    }
}
