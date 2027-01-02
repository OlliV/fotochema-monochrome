//! One picture that is sharp throughout, of several focused at different distances.
//!
//! Each is taken apart into details of different sizes, as in Burt and Adelson's "The Laplacian
//! pyramid as a compact image code" (1983), and of each size the whole gets those of the picture
//! in which they are strongest around there. What a picture shows out of focus has lost its fine
//! details, and a contour in front of something that is focused elsewhere keeps its own without
//! a blurred rim, which choosing whole pixels can't do.
//!
//! How strong a detail is, is compared with the noise, after the light was made such that noise
//! is about the same everywhere. Where there is nothing but noise, what the larger details
//! nearby say decides, or the whole would be put together from the noisiest pieces.
//!
//! Details of different pictures don't always add up, above all around what is so light that the
//! sensor was full, where they would leave rims of other colors. So nothing becomes darker or
//! lighter than it is in all of the pictures.
//!
//! Only what was photographed is used, and nothing is sharpened. Pictures are added one after
//! the other, so that two of them never have to be in memory.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const Pose = @import("../stitch/solve.zig").Pose;
const Taps = @import("../stitch/taps.zig").Taps;
const Allocator = std.mem.Allocator;
const pages = std.heap.page_allocator;

/// Each is half as large as the one before. The blur of what is far out of focus has to be
/// small in the last, which keeps the rest.
const most_levels = 8;
/// How much what is found at one size counts for the next finer one.
const trust = 0.1;
/// Strength that is noise, as a multiple of what the calmest parts have.
const noise = 2.0;
/// As wide as anything gets.
const most_side = 16384;
/// Squares of small differences times this are numbers that `f16` keeps, and those of large ones too.
const stretch = 10000.0;
/// The noise of the sensor itself is as that of this much light.
const dark = 0.0005;
/// The level whose light is compared to find the exposure: 32 pixels are one.
const exposure_level = 5;

const Level = struct {
    w: usize,
    h: usize,
    /// What was chosen so far.
    out: [3][]f16,
    /// How strong it was. Less than 0 where there is nothing yet.
    best: []f16,
    // Of the picture that is being added.
    light: [3][]f16,
    score: []f16,
};

/// A picture as its camera has it.
pub const Picture = struct {
    planes: []const []const f16,
    w: usize,
    h: usize,
    pose: Pose,
};

pub const Stack = struct {
    w: usize,
    h: usize,
    channels: usize,
    n: usize = 0,
    levels: [most_levels]Level = undefined,
    room: []f16,
    /// The least and the most light that any picture has at each place, for each channel.
    low: [3][]f16 = undefined,
    high: [3][]f16 = undefined,
    /// Light of the first at `exposure_level`, to which the others are made alike.
    first: []f16 = &.{},
    added: u16 = 0,

    pub fn init(w: usize, h: usize, channels: usize) !Stack {
        std.debug.assert(w <= most_side and h <= most_side);
        var s: Stack = .{ .w = w, .h = h, .channels = channels, .room = &.{} };
        var size = [2]usize{ w, h };
        var total: usize = 0;
        while (s.n < most_levels) {
            s.levels[s.n].w = size[0];
            s.levels[s.n].h = size[1];
            total += size[0] * size[1];
            s.n += 1;
            if (@min(size[0], size[1]) < 16) break;
            for (&size) |*v| v.* = (v.* + 1) / 2;
        }
        s.room = try pages.alloc(f16, total * (2 * channels + 2) + 2 * channels * w * h);
        errdefer pages.free(s.room);
        var at: usize = 0;
        for (s.levels[0..s.n]) |*l| {
            const n = l.w * l.h;
            var parts: [8][]f16 = undefined;
            for (parts[0 .. 2 * channels + 2]) |*p| {
                p.* = s.room[at..][0..n];
                at += n;
            }
            for (0..channels) |c| {
                l.out[c] = parts[c];
                l.light[c] = parts[channels + c];
            }
            l.best, l.score = parts[2 * channels ..][0..2].*;
            @memset(l.best, -1);
        }
        for (s.low[0..channels], s.high[0..channels]) |*low, *high| {
            low.* = s.room[at..][0 .. w * h];
            high.* = s.room[at + w * h ..][0 .. w * h];
            at += 2 * w * h;
        }
        if (s.n > exposure_level) {
            const l = &s.levels[exposure_level];
            s.first = try pages.alloc(f16, l.w * l.h * channels);
        }
        return s;
    }

    pub fn deinit(s: *Stack) void {
        pages.free(s.room);
        if (s.first.len > 0) pages.free(s.first);
    }

    /// Adds a picture that lies at `p.pose`, where the whole is at `whole`. The first has to
    /// cover all of it. Returns what its light was multiplied with to be as that of the first.
    pub fn add(s: *Stack, gpa: Allocator, p: *const Picture, whole: Pose) !f32 {
        const levels = s.levels[0..s.n];
        const taps: Taps = try .init(gpa, whole.size() / p.pose.size());
        defer taps.deinit(gpa);
        const way: Way = .of(p, whole, s.w, s.h);
        if (way.isNothing()) {
            for (levels[0].light[0..s.channels], p.planes) |to, from| @memcpy(to, from);
        } else parallel.balanced(s.h, Moving{ .s = s, .p = p, .way = way, .taps = &taps }, Moving.run);
        for (levels[1..], levels[0 .. s.n - 1]) |*to, *from| for (to.light[0..s.channels], from.light[0..s.channels]) |a, b| shrink(b, from.w, from.h, a, to.w, to.h);

        const gain = try s.expose(gpa, &way);
        if (gain != 1) for (levels) |*l| for (l.light[0..s.channels]) |plane| parallel.rows(l.h, Gaining{ .plane = plane, .w = l.w, .gain = gain }, Gaining.run);

        parallel.rows(s.h, Bounding{ .s = s, .way = way }, Bounding.run);

        var k = s.n - 1;
        while (k > 0) {
            k -= 1;
            const l = &levels[k];
            const coarser = &levels[k + 1];
            // The square of the detail, and how much there is of it around each place. What is
            // next to be chosen isn't needed yet, so there is room for it.
            const square = try pages.alloc(f16, l.w * l.h);
            defer pages.free(square);
            parallel.rows(l.h, Squaring{ .l = l, .coarser = coarser, .channels = s.channels, .out = square }, Squaring.run);
            parallel.rows(l.h, Spreading{ .from = square, .to = l.score, .w = l.w, .h = l.h }, Spreading.run);
            const calm = calmest(l.score);
            parallel.rows(l.h, Scoring{ .l = l, .coarser = if (k + 2 < s.n) coarser else null, .calm = calm }, Scoring.run);
        }
        // What is left goes by the coarsest detail.
        const last = &levels[s.n - 1];
        if (s.n > 1) shrink(levels[s.n - 2].score, levels[s.n - 2].w, levels[s.n - 2].h, last.score, last.w, last.h) else @memset(last.score, 0);
        for (0..s.n) |i| parallel.balanced(levels[i].h, Choosing{ .s = s, .level = i, .way = way, .size = .{ p.w, p.h }, .first = s.added == 0 }, Choosing.run);
        s.added += 1;
        return gain;
    }

    /// What makes the picture as light as the first, by what both show.
    fn expose(s: *Stack, gpa: Allocator, way: *const Way) !f32 {
        if (s.first.len == 0) return 1;
        const l = &s.levels[exposure_level];
        const n = l.w * l.h;
        if (s.added == 0) {
            for (l.light[0..s.channels], 0..) |plane, c| @memcpy(s.first[c * n ..][0..n], plane);
            return 1;
        }
        var stops: std.ArrayList(f32) = .empty;
        defer stops.deinit(gpa);
        for (0..l.h) |y| for (0..l.w) |x| {
            if (way.depth(x << exposure_level, y << exposure_level) < 3 << exposure_level) continue;
            for (l.light[0..s.channels], 0..) |plane, c| {
                const a: f32 = s.first[c * n + y * l.w + x];
                const b: f32 = plane[y * l.w + x];
                if (@min(a, b) < 0.002 or @max(a, b) > 0.8) continue;
                try stops.append(gpa, @log2(a / b));
            }
        };
        if (stops.items.len < 100) return 1;
        std.mem.sort(f32, stops.items, {}, std.sort.asc(f32));
        return @exp2(stops.items[stops.items.len / 2]);
    }

    /// Puts the details together. Nothing can be added any more. The light is in
    /// `levels[0].out` then.
    pub fn finish(s: *Stack) []const []f16 {
        var k = s.n - 1;
        while (k > 0) {
            k -= 1;
            for (s.levels[k].out[0..s.channels], s.levels[k + 1].out[0..s.channels]) |to, from| {
                parallel.rows(s.levels[k].h, Joining{ .to = to, .w = s.levels[k].w, .from = from, .from_w = s.levels[k + 1].w, .from_h = s.levels[k + 1].h }, Joining.run);
            }
        }
        parallel.rows(s.h, Keeping{ .s = s }, Keeping.run);
        return s.levels[0].out[0..s.channels];
    }
};

/// From pixels of the whole to those of a picture.
const Way = struct {
    a: f64,
    b: f64,
    x: f64,
    y: f64,
    w: f64,
    h: f64,

    fn of(p: *const Picture, whole: Pose, w: usize, h: usize) Way {
        const n = p.pose.a * p.pose.a + p.pose.b * p.pose.b;
        const a = (p.pose.a * whole.a + p.pose.b * whole.b) / n;
        const b = (p.pose.a * whole.b - p.pose.b * whole.a) / n;
        const corner = p.pose.from(whole.to(.{ 0.5 - @as(f64, @floatFromInt(w)) / 2, 0.5 - @as(f64, @floatFromInt(h)) / 2 }));
        const size = [2]f64{ @floatFromInt(p.w), @floatFromInt(p.h) };
        return .{ .a = a, .b = b, .x = corner[0] + size[0] / 2 - 0.5, .y = corner[1] + size[1] / 2 - 0.5, .w = size[0], .h = size[1] };
    }
    inline fn at(v: *const Way, x: usize, y: usize) [2]f64 {
        const px: f64 = @floatFromInt(x);
        const py: f64 = @floatFromInt(y);
        return .{ v.a * px - v.b * py + v.x, v.b * px + v.a * py + v.y };
    }
    /// How far inside the picture that is, in its pixels.
    inline fn depth(v: *const Way, x: usize, y: usize) f64 {
        const p = v.at(x, y);
        return @min(@min(p[0], p[1]), @min(v.w - 1 - p[0], v.h - 1 - p[1]));
    }
    fn isNothing(v: *const Way) bool {
        return @abs(v.a - 1) < 1e-9 and @abs(v.b) < 1e-9 and @abs(v.x) < 1e-6 and @abs(v.y) < 1e-6;
    }
};

const Moving = struct {
    s: *const Stack,
    p: *const Picture,
    way: Way,
    taps: *const Taps,

    fn run(j: Moving, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..j.s.w) |x| {
            const at = j.way.at(x, y);
            const tx = j.taps.of(at[0]);
            const ty = j.taps.of(at[1]);
            for (j.s.levels[0].light[0..j.s.channels], j.p.planes) |to, from| to[y * j.s.w + x] = @floatCast(j.taps.sample(from, j.p.w, j.p.h, tx, ty));
        };
    }
};

const Gaining = struct {
    plane: []f16,
    w: usize,
    gain: f32,
    fn run(j: Gaining, y0: usize, y1: usize) void {
        for (j.plane[y0 * j.w .. y1 * j.w]) |*v| v.* = @floatCast(@as(f32, v.*) * j.gain);
    }
};

const Bounding = struct {
    s: *const Stack,
    way: Way,
    fn run(j: Bounding, y0: usize, y1: usize) void {
        const w = j.s.w;
        for (j.s.levels[0].light[0..j.s.channels], j.s.low[0..j.s.channels], j.s.high[0..j.s.channels]) |light, low, high| {
            if (j.s.added == 0) {
                @memcpy(low[y0 * w .. y1 * w], light[y0 * w .. y1 * w]);
                @memcpy(high[y0 * w .. y1 * w], light[y0 * w .. y1 * w]);
            } else for (y0..y1) |y| for (light[y * w ..][0..w], low[y * w ..][0..w], high[y * w ..][0..w], 0..) |v, *a, *b, x| {
                if (v >= a.* and v <= b.*) continue;
                if (j.way.depth(x, y) < 0) continue;
                a.* = @min(a.*, v);
                b.* = @max(b.*, v);
            };
        }
    }
};

const Keeping = struct {
    s: *const Stack,
    fn run(j: Keeping, y0: usize, y1: usize) void {
        const w = j.s.w;
        for (j.s.levels[0].out[0..j.s.channels], j.s.low[0..j.s.channels], j.s.high[0..j.s.channels]) |out, low, high| {
            for (out[y0 * w .. y1 * w], low[y0 * w .. y1 * w], high[y0 * w .. y1 * w]) |*v, a, b| v.* = std.math.clamp(v.*, a, b);
        }
    }
};

/// What is finer than the next level has, squared, in all colors: letters can have another color
/// than what they are on, and be as light. It is counted as a change of the root of the light, in
/// which noise is alike everywhere.
const Squaring = struct {
    l: *const Level,
    coarser: *const Level,
    channels: usize,
    out: []f16,
    fn run(j: Squaring, y0: usize, y1: usize) void {
        var smooth: [most_side]f32 = undefined;
        var sum: [most_side]f32 = undefined;
        const w = j.l.w;
        for (y0..y1) |y| {
            @memset(sum[0..w], 0);
            for (j.l.light[0..j.channels], j.coarser.light[0..j.channels]) |light, coarser| {
                expand(coarser, j.coarser.w, j.coarser.h, y, smooth[0..w]);
                for (sum[0..w], light[y * w ..][0..w], smooth[0..w]) |*o, v, around| {
                    const d = @as(f32, v) - around;
                    o.* += d * d / (@max(0, around) + dark);
                }
            }
            for (j.out[y * w ..][0..w], sum[0..w]) |*o, v| o.* = @floatCast(@min(60000, stretch * v));
        }
    }
};

/// A blur as wide as the details are.
const Spreading = struct {
    from: []const f16,
    to: []f16,
    w: usize,
    h: usize,

    const reach = 4;
    /// Binomial, which is nearly Gaussian, with a sigma of 1.4.
    const weights = [2 * reach + 1]f32{ 1.0 / 256.0, 8.0 / 256.0, 28.0 / 256.0, 56.0 / 256.0, 70.0 / 256.0, 56.0 / 256.0, 28.0 / 256.0, 8.0 / 256.0, 1.0 / 256.0 };

    fn run(j: Spreading, y0: usize, y1: usize) void {
        var line: [most_side + 2 * reach]f32 = undefined;
        const w = j.w;
        for (y0..y1) |y| {
            const middle = line[reach..][0..w];
            @memset(middle, 0);
            for (weights, 0..) |k, i| {
                const row = j.from[@min(j.h - 1, (y + i) -| reach) * w ..][0..w];
                for (middle, row) |*o, v| o.* += k * @as(f32, v);
            }
            @memset(line[0..reach], middle[0]);
            @memset(line[reach + w ..][0..reach], middle[w - 1]);
            const to = j.to[y * w ..][0..w];
            for (to, 0..) |*o, x| {
                var sum: f32 = 0;
                inline for (weights, 0..) |k, i| sum += k * line[x + i];
                o.* = @floatCast(sum);
            }
        }
    }
};

/// What a tenth of the places have less than. Something is out of focus or plain in every picture,
/// and there it is noise.
fn calmest(plane: []const f16) f32 {
    // By its bits, which are in the order of the numbers if none is negative.
    var fine: [32 * 64]usize = @splat(0);
    const step = @max(1, plane.len / 1_000_000);
    var n: usize = 0;
    var i: usize = 0;
    while (i < plane.len) : (i += step) {
        const bits: u16 = @bitCast(@max(0, plane[i]));
        fine[@min(fine.len - 1, bits >> 4)] += 1;
        n += 1;
    }
    var sum: usize = 0;
    for (fine, 0..) |count, bits| {
        sum += count;
        if (sum * 10 >= n) return @max(1e-3, @as(f32, @as(f16, @bitCast(@as(u16, @intCast(bits << 4))))));
    }
    return 1e-3;
}

/// The strength as a multiple of the noise, with what the coarser ones have to say. As its
/// root, which `f16` has room for.
const Scoring = struct {
    l: *const Level,
    coarser: ?*const Level,
    calm: f32,
    fn run(j: Scoring, y0: usize, y1: usize) void {
        var above: [most_side]f32 = undefined;
        const w = j.l.w;
        const by = 1 / j.calm;
        @memset(above[0..w], 0);
        for (y0..y1) |y| {
            if (j.coarser) |c| expand(c.score, c.w, c.h, y, above[0..w]);
            for (j.l.score[y * w ..][0..w], above[0..w]) |*o, a| {
                o.* = @floatCast(@sqrt(@max(0, @as(f32, o.*) * by - noise) + trust * a * a));
            }
        }
    }
};

/// Takes the details that are stronger than those so far.
const Choosing = struct {
    s: *const Stack,
    level: usize,
    way: Way,
    size: [2]usize,
    first: bool,

    fn run(j: Choosing, y0: usize, y1: usize) void {
        const l = &j.s.levels[j.level];
        const coarser = if (j.level + 1 < j.s.n) &j.s.levels[j.level + 1] else null;
        const w = l.w;
        var smooth: [3][most_side]f32 = undefined;
        // Nothing that the edge of the picture has changed.
        const margin: f64 = @floatFromInt(@as(usize, 3) << @intCast(j.level));
        for (y0..y1) |y| {
            if (coarser) |c| for (smooth[0..j.s.channels], c.light[0..j.s.channels]) |*to, from| expand(from, c.w, c.h, y, to[0..w]);
            const best = l.best[y * w ..][0..w];
            for (best, l.score[y * w ..][0..w], 0..) |*b, score, x| {
                if (score <= b.*) continue;
                if (!j.first and j.way.depth(x << @intCast(j.level), y << @intCast(j.level)) < margin) continue;
                b.* = score;
                const i = y * w + x;
                for (l.out[0..j.s.channels], l.light[0..j.s.channels], 0..) |to, from, c| {
                    to[i] = if (coarser != null) @floatCast(@as(f32, from[i]) - smooth[c][x]) else from[i];
                }
            }
        }
    }
};

const Joining = struct {
    to: []f16,
    w: usize,
    from: []const f16,
    from_w: usize,
    from_h: usize,
    fn run(j: Joining, y0: usize, y1: usize) void {
        var smooth: [most_side]f32 = undefined;
        for (y0..y1) |y| {
            expand(j.from, j.from_w, j.from_h, y, smooth[0..j.w]);
            for (j.to[y * j.w ..][0..j.w], smooth[0..j.w]) |*o, v| o.* = @floatCast(@as(f32, o.*) + v);
        }
    }
};

/// Half as large, blurred first. Every second pixel stays where it is.
fn shrink(from: []const f16, w: usize, h: usize, to: []f16, to_w: usize, to_h: usize) void {
    const Job = struct {
        from: []const f16,
        w: usize,
        h: usize,
        to: []f16,
        to_w: usize,
        fn run(j: @This(), y0: usize, y1: usize) void {
            const weights = [5]f32{ 1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0 };
            var line: [most_side + 4]f32 = undefined;
            for (y0..y1) |y| {
                const middle = line[2..][0..j.w];
                @memset(middle, 0);
                for (weights, 0..) |k, i| {
                    const row = j.from[@min(j.h - 1, (2 * y + i) -| 2) * j.w ..][0..j.w];
                    for (middle, row) |*o, v| o.* += k * @as(f32, v);
                }
                @memset(line[0..2], middle[0]);
                @memset(line[2 + j.w ..][0..2], middle[j.w - 1]);
                for (j.to[y * j.to_w ..][0..j.to_w], 0..) |*o, x| {
                    const v = line[2 * x ..][0..5];
                    o.* = @floatCast((v[0] + v[4]) * weights[0] + (v[1] + v[3]) * weights[1] + v[2] * weights[2]);
                }
            }
        }
    };
    parallel.rows(to_h, Job{ .from = from, .w = w, .h = h, .to = to, .to_w = to_w }, Job.run);
}

/// Row `y` of a plane made twice as large.
fn expand(from: []const f16, w: usize, h: usize, y: usize, out: []f32) void {
    var line: [most_side / 2 + 2]f32 = undefined;
    const middle = line[1..][0..w];
    const at = y / 2;
    const b = from[at * w ..][0..w];
    const c = from[@min(h - 1, at + 1) * w ..][0..w];
    if (y % 2 == 0) {
        const a = from[(at -| 1) * w ..][0..w];
        for (middle, a, b, c) |*o, p, q, r| o.* = (@as(f32, p) + 6 * @as(f32, q) + @as(f32, r)) / 8;
    } else for (middle, b, c) |*o, q, r| {
        o.* = (@as(f32, q) + @as(f32, r)) / 2;
    }
    line[0] = middle[0];
    line[w + 1] = middle[w - 1];
    for (0..(out.len + 1) / 2) |x| out[2 * x] = (line[x] + 6 * line[x + 1] + line[x + 2]) / 8;
    for (0..out.len / 2) |x| out[2 * x + 1] = (line[x + 1] + line[x + 2]) / 2;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

/// Something to see everywhere, in two colors that are as light as each other in places.
fn scene(x: f64, y: f64, channel: usize) f32 {
    const phase: f64 = @floatFromInt(channel);
    return @floatCast(0.3 + 0.1 * @sin(x / 3 + 2 * phase) * @cos(y / 2.5) + 0.0002 * x);
}

/// The scene as it is out of focus.
fn blurred(x: f64, y: f64, channel: usize) f32 {
    _ = channel;
    _ = y;
    return @floatCast(0.3 + 0.0002 * x);
}

test "the whole is sharp where any of the pictures is" {
    const gpa = testing.allocator;
    const w = 800;
    const h = 600;
    // The second shows a little more, moved and turned, and is darker.
    const poses = [2]Pose{ .{}, .{ .a = 1.03, .b = 0.002, .x = 1.5, .y = -2.25 } };
    for ([_]usize{ 1, 3 }) |channels| {
        var stack: Stack = try .init(w, h, channels);
        defer stack.deinit();
        const room = try gpa.alloc(f16, w * h * channels);
        defer gpa.free(room);
        var planes: [3][]f16 = undefined;
        for (planes[0..channels], 0..) |*p, c| p.* = room[c * w * h ..][0 .. w * h];
        for (poses, 0..) |pose, k| {
            for (planes[0..channels], 0..) |plane, c| for (0..h) |y| for (0..w) |x| {
                const at = pose.to(.{ @as(f64, @floatFromInt(x)) + 0.5 - w / 2, @as(f64, @floatFromInt(y)) + 0.5 - h / 2 });
                const sharp = (at[0] < 0) == (k == 0);
                plane[y * w + x] = @floatCast((if (sharp) scene(at[0], at[1], c) else blurred(at[0], at[1], c)) * @as(f32, if (k == 0) 1 else 0.8));
            };
            const gain = try stack.add(gpa, &.{ .planes = planes[0..channels], .w = w, .h = h, .pose = pose }, poses[0]);
            try testing.expectApproxEqAbs(@as(f32, if (k == 0) 1 else 1.25), gain, 0.02);
        }
        const out = stack.finish();
        for (out, 0..) |plane, c| for (20..h - 20) |y| for (20..w - 20) |x| {
            const at = [2]f64{ @as(f64, @floatFromInt(x)) + 0.5 - w / 2, @as(f64, @floatFromInt(y)) + 0.5 - h / 2 };
            // Not where one begins and the other ends, which is sudden here.
            if (@abs(at[0]) < 16) continue;
            try testing.expectApproxEqAbs(scene(at[0], at[1], c), plane[y * w + x], 0.02);
        };
    }
}

test "one picture stays as it is" {
    const gpa = testing.allocator;
    // Sizes that can't be halved.
    const w = 133;
    const h = 97;
    var stack: Stack = try .init(w, h, 1);
    defer stack.deinit();
    const plane = try gpa.alloc(f16, w * h);
    defer gpa.free(plane);
    var random: std.Random.DefaultPrng = .init(3);
    for (plane) |*v| v.* = @floatCast(random.random().float(f32));
    _ = try stack.add(gpa, &.{ .planes = &.{plane}, .w = w, .h = h, .pose = .{} }, .{});
    for (plane, stack.finish()[0]) |a, b| try testing.expectApproxEqAbs(a, b, 2e-3);
}

test "where there is only noise, no picture is preferred for it" {
    const gpa = testing.allocator;
    const w = 256;
    const h = 256;
    var stack: Stack = try .init(w, h, 1);
    defer stack.deinit();
    const plane = try gpa.alloc(f16, w * h);
    defer gpa.free(plane);
    var random: std.Random.DefaultPrng = .init(5);
    for (0..6) |_| {
        for (plane) |*v| v.* = @floatCast(0.3 + 0.01 * random.random().floatNorm(f32));
        _ = try stack.add(gpa, &.{ .planes = &.{plane}, .w = w, .h = h, .pose = .{} }, .{});
    }
    var sum: f64 = 0;
    for (stack.finish()[0]) |v| sum += (@as(f64, v) - 0.3) * (@as(f64, v) - 0.3);
    const left = @sqrt(sum / (w * h));
    // Always taking the strongest would make it about half as much again.
    try testing.expect(left < 0.0125 and left > 0.008);
}

test "nothing gets lighter or darker than it is in all pictures" {
    const gpa = testing.allocator;
    const w = 256;
    const h = 200;
    var stack: Stack = try .init(w, h, 1);
    defer stack.deinit();
    const plane = try gpa.alloc(f16, w * h);
    defer gpa.free(plane);
    // A light so bright that the sensor is full, larger and softer the further it is out of focus.
    for ([_]f32{ 4, 12, 30 }) |soft| {
        for (plane, 0..) |*v, i| {
            const away = std.math.hypot(@as(f32, @floatFromInt(i % w)) - 128, @as(f32, @floatFromInt(i / w)) - 100);
            v.* = @floatCast(@min(1, 0.05 + 2 / (1 + @exp((away - 30) / soft))));
        }
        _ = try stack.add(gpa, &.{ .planes = &.{plane}, .w = w, .h = h, .pose = .{} }, .{});
    }
    const out = stack.finish()[0];
    try testing.expectEqual(1, out[100 * w + 128]);
    for (out, stack.low[0], stack.high[0]) |v, a, b| try testing.expect(v >= a and v <= b);
}
