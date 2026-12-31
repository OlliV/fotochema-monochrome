//! Finds how a camera sees colours from a picture of a chart with 24 patches, such as
//! a ColorChecker or SpyderCheckr: the white balance that makes its greys grey, and the matrix that
//! brings the other patches as near as it can to what they are.
const std = @import("std");
const fwg = @import("../fwg.zig");
const geo = @import("frame/geometry.zig");
const Vec = geo.Vec;

pub const across = 6;
pub const down = 4;
pub const count = across * down;

const Chart = struct {
    /// CIELAB in D50, row by row, as published by the makers. The numbers are those
    /// that darktable has, in `src/common/colorchecker.h`.
    lab: [count][3]f64,
    /// Its greys without white, which is easily too light, and black, which is easily
    /// lit by the rest of the room.
    greys: [4]usize,

    /// In XYZ, against the greys rather than a perfect white. Those of some charts
    /// have a tint, but everybody expects them to come out grey.
    fn colours(chart: *const Chart) [count][3]f64 {
        var out: [count][3]f64 = undefined;
        for (&out, chart.lab) |*o, lab| o.* = xyzOf(lab);
        var grey: [3]f64 = @splat(0);
        for (chart.greys) |i| for (&grey, out[i]) |*o, v| {
            o.* += v;
        };
        const y = grey[1];
        for (&grey) |*v| v.* /= y;
        const to_grey = fwg.adaptation(grey, fwg.d50);
        for (&out) |*o| o.* = fwg.column(to_grey, o.*);
        return out;
    }
};

const charts = [_]Chart{
    // Datacolor SpyderCheckr 24, from white.
    .{
        .greys = .{ 1, 2, 3, 4 },
        .lab = .{
            .{ 96.04, 2.16, 2.6 },
            .{ 80.44, 1.17, 2.05 },
            .{ 65.52, 0.69, 1.86 },
            .{ 49.62, 0.58, 1.56 },
            .{ 33.55, 0.35, 1.4 },
            .{ 16.91, 1.43, -0.81 },
            .{ 47.12, -32.52, -28.75 },
            .{ 50.49, 53.45, -13.55 },
            .{ 83.61, 3.36, 87.02 },
            .{ 41.05, 60.75, 31.17 },
            .{ 54.14, -40.76, 34.75 },
            .{ 24.75, 13.78, -49.48 },
            .{ 60.94, 38.21, 61.31 },
            .{ 37.8, 7.3, -43.04 },
            .{ 49.81, 48.5, 15.76 },
            .{ 28.88, 19.36, -24.48 },
            .{ 72.45, -23.57, 60.47 },
            .{ 71.65, 23.74, 72.28 },
            .{ 70.19, -31.85, 1.98 },
            .{ 54.38, 8.84, -25.71 },
            .{ 42.03, -15.78, 22.93 },
            .{ 48.82, -5.11, -23.08 },
            .{ 65.1, 18.14, 18.68 },
            .{ 36.13, 14.15, 15.78 },
        },
    },
    // X-Rite or Calibrite ColorChecker, made since November 2014, from dark skin.
    .{
        .greys = .{ 19, 20, 21, 22 },
        .lab = .{
            .{ 37.54, 14.37, 14.92 },
            .{ 64.66, 19.27, 17.5 },
            .{ 49.32, -3.82, -22.54 },
            .{ 43.46, -12.74, 22.72 },
            .{ 54.94, 9.61, -24.79 },
            .{ 70.48, -32.26, -0.37 },
            .{ 62.73, 35.83, 56.5 },
            .{ 39.43, 10.75, -45.17 },
            .{ 50.57, 48.64, 16.67 },
            .{ 30.1, 22.54, -20.87 },
            .{ 71.77, -24.13, 58.19 },
            .{ 71.51, 18.24, 67.37 },
            .{ 28.37, 15.42, -49.8 },
            .{ 54.38, -39.72, 32.27 },
            .{ 42.43, 51.05, 28.62 },
            .{ 81.8, 2.67, 80.41 },
            .{ 50.63, 51.28, -14.12 },
            .{ 49.57, -29.71, -28.32 },
            .{ 95.19, -1.03, 2.93 },
            .{ 81.29, -0.57, 0.44 },
            .{ 66.89, -0.75, -0.06 },
            .{ 50.76, -0.13, 0.14 },
            .{ 35.63, -0.46, -0.48 },
            .{ 20.64, 0.07, -0.46 },
        },
    },
    // The same from before that.
    .{
        .greys = .{ 19, 20, 21, 22 },
        .lab = .{
            .{ 37.986, 13.555, 14.059 },
            .{ 65.711, 18.13, 17.81 },
            .{ 49.927, -4.88, -21.905 },
            .{ 43.139, -13.095, 21.905 },
            .{ 55.112, 8.844, -25.399 },
            .{ 70.719, -33.397, -0.199 },
            .{ 62.661, 36.067, 57.096 },
            .{ 40.02, 10.41, -45.964 },
            .{ 51.124, 48.239, 16.248 },
            .{ 30.325, 22.976, -21.587 },
            .{ 72.532, -23.709, 57.255 },
            .{ 71.941, 19.363, 67.857 },
            .{ 28.778, 14.179, -50.297 },
            .{ 55.261, -38.342, 31.37 },
            .{ 42.101, 53.378, 28.19 },
            .{ 81.733, 4.039, 79.819 },
            .{ 51.935, 49.986, -14.574 },
            .{ 51.038, -28.631, -28.638 },
            .{ 96.539, -0.425, 1.186 },
            .{ 81.257, -0.638, -0.335 },
            .{ 66.766, -0.734, -0.504 },
            .{ 50.867, -0.153, -0.27 },
            .{ 35.656, -0.421, -1.231 },
            .{ 20.461, -0.079, -0.973 },
        },
    },
};

/// Between two patches, as a share of one: 0.13 to 0.19, which makes no difference.
const gap = 0.16;

/// Where patches are. The corners are the outer ones of the patches at the corners
/// of the chart, in turn.
pub const Quad = struct {
    corners: [4]Vec,

    /// The same place with the long side along the rows, if it is another.
    pub fn along(q: Quad) Quad {
        const c = q.corners;
        const first = length(c[0], c[1]) + length(c[2], c[3]);
        const second = length(c[1], c[2]) + length(c[3], c[0]);
        return if (first >= second) q else q.turned(1);
    }

    fn turned(q: Quad, by: usize) Quad {
        var out: Quad = undefined;
        for (&out.corners, 0..) |*o, i| o.* = q.corners[(i + by) % 4];
        return out;
    }

    fn mirrored(q: Quad) Quad {
        const c = q.corners;
        return .{ .corners = .{ c[1], c[0], c[3], c[2] } };
    }

    /// The place at a share of the way along the rows and down, in perspective.
    fn at(q: Quad, u: f32, v: f32) Vec {
        const c = q.corners;
        const dx1 = c[1].x - c[2].x;
        const dx2 = c[3].x - c[2].x;
        const dy1 = c[1].y - c[2].y;
        const dy2 = c[3].y - c[2].y;
        const sx = c[0].x - c[1].x + c[2].x - c[3].x;
        const sy = c[0].y - c[1].y + c[2].y - c[3].y;
        const whole = dx1 * dy2 - dx2 * dy1;
        const g = if (whole == 0) 0 else (sx * dy2 - dx2 * sy) / whole;
        const h = if (whole == 0) 0 else (dx1 * sy - sx * dy1) / whole;
        const z = g * u + h * v + 1;
        return .{
            .x = ((c[1].x - c[0].x + g * c[1].x) * u + (c[3].x - c[0].x + h * c[3].x) * v + c[0].x) / z,
            .y = ((c[1].y - c[0].y + g * c[1].y) * u + (c[3].y - c[0].y + h * c[3].y) * v + c[0].y) / z,
        };
    }

    /// A place on a patch, 0 to 1 each way.
    fn on(q: Quad, patch: usize, x: f32, y: f32) Vec {
        const column: f32 = @floatFromInt(patch % across);
        const row: f32 = @floatFromInt(patch / across);
        return q.at((column * (1 + gap) + x) / (across + (across - 1) * gap), (row * (1 + gap) + y) / (down + (down - 1) * gap));
    }

    /// The part of a patch that is read, away from its edges.
    pub fn middle(q: Quad, patch: usize) [4]Vec {
        const a = inset;
        const b = 1 - inset;
        return .{ q.on(patch, a, a), q.on(patch, b, a), q.on(patch, b, b), q.on(patch, a, b) };
    }
    const inset = 0.25;

    /// Whether no side has crossed another.
    pub fn isSound(q: Quad) bool {
        var way: f32 = 0;
        for (0..4) |i| {
            const a = q.corners[i];
            const b = q.corners[(i + 1) % 4];
            const c = q.corners[(i + 2) % 4];
            const turn = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
            if (turn == 0 or turn * way < 0) return false;
            way = turn;
        }
        return true;
    }

    pub fn contains(q: Quad, p: Vec) bool {
        var way: f32 = 0;
        for (0..4) |i| {
            const a = q.corners[i];
            const b = q.corners[(i + 1) % 4];
            const turn = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
            if (turn * way < 0) return false;
            way = turn;
        }
        return true;
    }
};

fn length(a: Vec, b: Vec) f32 {
    return std.math.hypot(a.x - b.x, a.y - b.y);
}

/// What the camera saw of each patch, without white balance. Null where a channel
/// is full.
const Seen = [count]?[3]f64;

/// `planes` have a white balance of `gains`, and 1 before that is full.
fn see(planes: [3][]const f16, w: usize, gains: [2]f32, q: Quad) Error!Seen {
    const h = planes[0].len / w;
    const strengths = [3]f32{ gains[0], 1, gains[1] };
    var out: Seen = undefined;
    const n = 40;
    var values: [3][n * n]f32 = undefined;
    for (&out, 0..) |*patch, i| {
        for (0..n) |y| for (0..n) |x| {
            const inside = 1 - 2 * Quad.inset;
            const p = q.on(i, Quad.inset + inside * (@as(f32, @floatFromInt(x)) + 0.5) / n, Quad.inset + inside * (@as(f32, @floatFromInt(y)) + 0.5) / n);
            if (!(p.x >= 0 and p.y >= 0 and p.x < @as(f32, @floatFromInt(w)) and p.y < @as(f32, @floatFromInt(h)))) return error.Outside;
            const at = @as(usize, @intFromFloat(p.y)) * w + @as(usize, @intFromFloat(p.x));
            for (&values, planes, strengths) |*v, plane, k| v[y * n + x] = plane[at] / k;
        };
        var rgb: [3]f64 = undefined;
        var full = false;
        for (&rgb, &values) |*o, *v| {
            // Without dust and glints.
            std.mem.sort(f32, v, {}, std.sort.asc(f32));
            const kept = v[v.len / 5 .. v.len - v.len / 5];
            var sum: f64 = 0;
            for (kept) |x| sum += x;
            o.* = sum / @as(f64, @floatFromInt(kept.len));
            if (v[v.len * 9 / 10] > 0.97) full = true;
        }
        patch.* = if (full) null else rgb;
    }
    return out;
}

pub const Error = error{
    /// Part of the chart isn't in the picture.
    Outside,
    TooLight,
    TooDark,
    /// The patches are nothing like those of a chart.
    NoChart,
};

pub const Match = struct {
    /// The strengths of red and blue that make the greys grey.
    gains: [2]f32,
    /// The camera's colours with that white balance to FWG. Greys stay grey.
    matrix: [3][3]f32,
    /// How far the patches are off after that, in CIEDE2000: on average, and the
    /// furthest.
    off: f32,
    furthest: f32,
};

/// It doesn't matter which way up the chart is, nor which of those above it is.
pub fn match(planes: [3][]const f16, w: usize, gains: [2]f32, quad: Quad) Error!Match {
    const q = quad.along();
    var best: Error!Match = error.NoChart;
    for ([_]Quad{ q, q.turned(2), q.mirrored(), q.turned(2).mirrored() }) |one| {
        const seen = try see(planes, w, gains, one);
        for (&charts) |*chart| {
            const found = fit(chart, &seen) catch |e| {
                if (std.meta.isError(best) and e != error.NoChart) best = e;
                continue;
            };
            if (best) |b| {
                if (found.off < b.off) best = found;
            } else |_| best = found;
        }
    }
    return best;
}

/// How far off patches may be on average for it to be a chart.
const most_off = 7;

fn fit(chart: *const Chart, seen: *const Seen) Error!Match {
    const reference = chart.colours();
    var full: usize = 0;
    for (seen) |s| full += @intFromBool(s == null);
    // White alone is no loss.
    if (full > 3) return error.TooLight;
    // By the sums, so that the lighter ones, with less noise, count more.
    var sum: [3]f64 = @splat(0);
    var light: f64 = 0;
    for (chart.greys) |i| if (seen[i]) |s| {
        for (&sum, s) |*o, v| o.* += v;
        light += reference[i][1];
    };
    if (light == 0) return error.TooLight;
    if (sum[1] / light < 0.01) return error.TooDark;
    if (@min(sum[0], sum[2]) <= 0) return error.NoChart;
    const gains = [2]f64{ sum[1] / sum[0], sum[1] / sum[2] };
    if (@min(gains[0], gains[1]) < 0.05 or @max(gains[0], gains[1]) > 20) return error.NoChart;

    var patches: Patches = .{ .want = undefined, .rgb = undefined, .there = undefined };
    for (seen, 0..) |s, i| {
        patches.there[i] = s != null;
        patches.want[i] = labOf(reference[i]);
        // As light as the reference already, but for the last bit.
        if (s) |v| patches.rgb[i] = .{ v[0] * gains[0] * light / sum[1], v[1] * light / sum[1], v[2] * gains[1] * light / sum[1] };
    }
    const m = patches.solve() orelse return error.NoChart;
    var off: f64 = 0;
    var furthest: f64 = 0;
    for (0..count) |i| if (patches.there[i]) {
        const d = difference(m.lab(patches.rgb[i]), patches.want[i]);
        off += d;
        furthest = @max(furthest, d);
    };
    off /= @floatFromInt(count - full);
    if (!(off < most_off)) return error.NoChart;
    var out: Match = .{ .gains = .{ @floatCast(gains[0]), @floatCast(gains[1]) }, .matrix = undefined, .off = @floatCast(off), .furthest = @floatCast(furthest) };
    for (&out.matrix, m.matrix()) |*row, from| for (row, from) |*v, x| {
        v.* = @floatCast(x);
    };
    return out;
}

/// A matrix whose rows add up to 1, so that greys stay grey: what each channel gets
/// of the other two. And how much lighter all is.
const Model = struct {
    p: [size]f64 = @splat(0),

    const size = 7;
    const others = [3][2]usize{ .{ 1, 2 }, .{ 0, 2 }, .{ 0, 1 } };

    fn matrix(m: *const Model) fwg.Matrix {
        var out: fwg.Matrix = undefined;
        for (&out, others, 0..) |*row, other, i| {
            const a = m.p[2 * i];
            const b = m.p[2 * i + 1];
            row[i] = 1 - a - b;
            row[other[0]] = a;
            row[other[1]] = b;
        }
        return out;
    }

    fn lab(m: *const Model, rgb: [3]f64) [3]f64 {
        var wide = fwg.column(m.matrix(), rgb);
        for (&wide) |*v| v.* *= @exp(m.p[6]);
        return labOf(fwg.column(fwg.to_xyz_d50, wide));
    }
};

const Patches = struct {
    want: [count][3]f64,
    rgb: [count][3]f64,
    there: [count]bool,

    /// Lightness counts for half: a chart is hardly ever lit evenly.
    const lightness = 0.5;

    /// How far off each patch is. Strong colours are allowed more, as in CIEDE2000.
    fn miss(s: *const Patches, m: *const Model, out: *[count][3]f64) f64 {
        var sum: f64 = 0;
        for (out, s.rgb, s.there, s.want) |*o, rgb, there, b| {
            o.* = @splat(0);
            if (!there) continue;
            const a = m.lab(rgb);
            const k = 1 / (1 + 0.045 * std.math.hypot(b[1], b[2]));
            o.* = .{ lightness * (a[0] - b[0]), k * (a[1] - b[1]), k * (a[2] - b[2]) };
            for (o) |v| sum += v * v;
        }
        return sum;
    }

    /// Least squares by Levenberg and Marquardt.
    fn solve(s: *const Patches) ?Model {
        var m: Model = .{};
        var now: [count][3]f64 = undefined;
        var least = s.miss(&m, &now);
        var damping: f64 = 1e-2;
        for (0..200) |_| {
            var slopes: [Model.size][count][3]f64 = undefined;
            for (&slopes, 0..) |*slope, k| {
                const step = 1e-5;
                var to = m;
                to.p[k] += step;
                _ = s.miss(&to, slope);
                for (slope, now) |*a, b| for (a, b) |*x, y| {
                    x.* = (x.* - y) / step;
                };
            }
            var a: [Model.size][Model.size + 1]f64 = undefined;
            for (&a, &slopes, 0..) |*row, *one, i| {
                for (row[0..Model.size], &slopes) |*v, *other| v.* = dot(one, other);
                row[i] = row[i] * (1 + damping) + 1e-12;
                row[Model.size] = -dot(one, &now);
            }
            const by = eliminate(&a) orelse return null;
            var to = m;
            for (&to.p, by) |*v, d| v.* += d;
            var then: [count][3]f64 = undefined;
            const sum = s.miss(&to, &then);
            if (sum < least) {
                const done = least - sum < 1e-10 * least;
                m = to;
                now = then;
                least = sum;
                damping = @max(damping / 5, 1e-9);
                if (done) break;
            } else {
                damping *= 5;
                if (damping > 1e9) break;
            }
        }
        return m;
    }

    fn dot(a: *const [count][3]f64, b: *const [count][3]f64) f64 {
        var sum: f64 = 0;
        for (a, b) |x, y| for (x, y) |v, k| {
            sum += v * k;
        };
        return sum;
    }

    fn eliminate(a: *[Model.size][Model.size + 1]f64) ?[Model.size]f64 {
        for (0..Model.size) |i| {
            var top = i;
            for (i..Model.size) |j| if (@abs(a[j][i]) > @abs(a[top][i])) {
                top = j;
            };
            if (!(@abs(a[top][i]) > 1e-300)) return null;
            std.mem.swap([Model.size + 1]f64, &a[i], &a[top]);
            const first = a[i];
            for (a, 0..) |*row, j| if (j != i) {
                const k = row[i] / first[i];
                for (row, first) |*v, x| v.* -= k * x;
            };
        }
        var out: [Model.size]f64 = undefined;
        for (&out, 0..) |*o, i| o.* = a[i][Model.size] / a[i][i];
        return out;
    }
};

/// CIELAB of XYZ whose white is `fwg.d50`.
fn labOf(xyz: [3]f64) [3]f64 {
    var f: [3]f64 = undefined;
    for (&f, xyz, fwg.d50) |*o, v, w| {
        const t = v / w;
        o.* = if (t > 216.0 / 24389.0) std.math.cbrt(t) else (24389.0 / 27.0 * t + 16) / 116;
    }
    return .{ 116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2]) };
}

fn xyzOf(lab: [3]f64) [3]f64 {
    const y = (lab[0] + 16) / 116;
    var out = [3]f64{ y + lab[1] / 500, y, y - lab[2] / 200 };
    for (&out, fwg.d50) |*v, w| {
        const cubed = v.* * v.* * v.*;
        v.* = w * if (cubed > 216.0 / 24389.0) cubed else (116 * v.* - 16) * 27.0 / 24389.0;
    }
    return out;
}

/// CIEDE2000, how different two colours look: 1 can just be seen side by side. As in
/// Open Light Master.
fn difference(one: [3]f64, two: [3]f64) f64 {
    const wide = struct {
        /// How far a strength is on the way to strong.
        fn of(c: f64) f64 {
            const c7 = std.math.pow(f64, c, 7);
            return @sqrt(c7 / (c7 + std.math.pow(f64, 25, 7)));
        }
        fn hue(a: f64, b: f64) f64 {
            if (a == 0 and b == 0) return 0;
            return @mod(std.math.radiansToDegrees(std.math.atan2(b, a)), 360);
        }
        fn cos(degrees: f64) f64 {
            return @cos(std.math.degreesToRadians(degrees));
        }
    };
    const g = 1 + 0.5 * (1 - wide.of((std.math.hypot(one[1], one[2]) + std.math.hypot(two[1], two[2])) / 2));
    const c1 = std.math.hypot(g * one[1], one[2]);
    const c2 = std.math.hypot(g * two[1], two[2]);
    const h1 = wide.hue(g * one[1], one[2]);
    const h2 = wide.hue(g * two[1], two[2]);
    const grey = c1 * c2 == 0;
    var turn = if (grey) 0 else h1 - h2;
    if (turn > 180) turn -= 360 else if (turn < -180) turn += 360;
    const dh = 2 * @sqrt(c1 * c2) * @sin(std.math.degreesToRadians(turn / 2));
    const l = (one[0] + two[0]) / 2;
    const c = (c1 + c2) / 2;
    var h = h1 + h2;
    if (!grey) {
        if (@abs(h1 - h2) > 180) h += if (h < 360) 360 else -360;
        h /= 2;
    }
    const t = 1 - 0.17 * wide.cos(h - 30) + 0.24 * wide.cos(2 * h) + 0.32 * wide.cos(3 * h + 6) - 0.2 * wide.cos(4 * h - 63);
    const middle = (l - 50) * (l - 50);
    const dl = (one[0] - two[0]) / (1 + 0.015 * middle / @sqrt(20 + middle));
    const dc = (c1 - c2) / (1 + 0.045 * c);
    const dh_ = dh / (1 + 0.015 * c * t);
    const blue = (h - 275) / 25;
    const tilt = -@sin(std.math.degreesToRadians(60 * @exp(-blue * blue))) * 2 * wide.of(c);
    return @sqrt(@max(0, dl * dl + dc * dc + dh_ * dh_ + tilt * dc * dh_));
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "differences are those published with CIEDE2000" {
    // Sharma, Wu and Dalal, 2005.
    for ([_]struct { [3]f64, [3]f64, f64 }{
        .{ .{ 50, 2.6772, -79.7751 }, .{ 50, 0, -82.7485 }, 2.0425 },
        .{ .{ 50, 2.5, 0 }, .{ 73, 25, -18 }, 27.1492 },
        .{ .{ 50, 2.5, 0 }, .{ 50, 0, -2.5 }, 4.3065 },
        .{ .{ 60.2574, -34.0099, 36.2677 }, .{ 60.4626, -34.1751, 39.4387 }, 1.2644 },
        .{ .{ 2.0776, 0.0795, -1.1350 }, .{ 0.9033, -0.0636, -0.5514 }, 0.9082 },
    }) |v| {
        try testing.expectApproxEqAbs(v[2], difference(v[0], v[1]), 1e-4);
        try testing.expectApproxEqAbs(v[2], difference(v[1], v[0]), 1e-4);
    }
}

/// A picture of a chart by a camera with this matrix, in a light that needs these
/// strengths.
fn picture(planes: [3][]f16, w: usize, chart: *const Chart, q: Quad, matrix: fwg.Matrix, gains: [2]f64, exposure: f64) void {
    for (planes) |p| @memset(p, 0.02);
    const from_wide = fwg.product(fwg.inverse(matrix), fwg.inverse(fwg.to_xyz_d50));
    for (chart.colours(), 0..) |xyz, i| {
        const rgb = fwg.column(from_wide, xyz);
        const seen = [3]f64{ rgb[0] / gains[0], rgb[1], rgb[2] / gains[1] };
        for (0..400) |y| for (0..400) |x| {
            const p = q.on(i, @as(f32, @floatFromInt(x)) / 399, @as(f32, @floatFromInt(y)) / 399);
            const at = @as(usize, @intFromFloat(p.y)) * w + @as(usize, @intFromFloat(p.x));
            for (planes, seen) |plane, v| plane[at] = @floatCast(@min(1, v * exposure));
        };
    }
}

const camera: fwg.Matrix = .{ .{ 0.9, 0.2, -0.1 }, .{ 0.05, 1.15, -0.2 }, .{ 0.12, -0.25, 1.13 } };

test "the matrix and the light of a camera are found, whichever way the chart lies" {
    const w = 900;
    const gpa = testing.allocator;
    const all = try gpa.alloc(f16, 3 * w * 700);
    defer gpa.free(all);
    const n = all.len / 3;
    const planes: [3][]f16 = .{ all[0..n], all[n..][0..n], all[2 * n ..] };
    const seen: [3][]const f16 = .{ planes[0], planes[1], planes[2] };
    // Seen at an angle.
    const q: Quad = .{ .corners = .{ .{ .x = 100, .y = 90 }, .{ .x = 800, .y = 140 }, .{ .x = 760, .y = 560 }, .{ .x = 130, .y = 620 } } };
    try testing.expect(q.isSound());
    try testing.expect(q.contains(.{ .x = 400, .y = 300 }) and !q.contains(.{ .x = 50, .y = 300 }));
    for ([_]Quad{ q, q.turned(2), q.mirrored() }, &charts) |lies, *chart| {
        picture(planes, w, chart, lies, camera, .{ 1.9, 1.4 }, 0.6);
        for ([_]Quad{ q, q.turned(1), q.turned(3), q.mirrored() }) |drawn| {
            const m = try match(seen, w, .{ 1, 1 }, drawn);
            try testing.expectApproxEqAbs(1.9, m.gains[0], 0.02);
            try testing.expectApproxEqAbs(1.4, m.gains[1], 0.02);
            try testing.expect(m.off < 0.4);
            for (m.matrix, camera) |a, b| {
                try testing.expectApproxEqAbs(1, a[0] + a[1] + a[2], 1e-6);
                for (a, b) |x, y| try testing.expectApproxEqAbs(y, x, 0.03);
            }
        }
    }
    // White may be too light, but no more than that.
    picture(planes, w, &charts[0], q, camera, .{ 1.9, 1.4 }, 1.4);
    try testing.expect((try match(seen, w, .{ 1, 1 }, q)).off < 0.4);
    picture(planes, w, &charts[0], q, camera, .{ 1.9, 1.4 }, 8);
    try testing.expectError(error.TooLight, match(seen, w, .{ 1, 1 }, q));
    picture(planes, w, &charts[0], q, camera, .{ 1.9, 1.4 }, 0.004);
    try testing.expectError(error.TooDark, match(seen, w, .{ 1, 1 }, q));
    var out = q;
    out.corners[1].x = 950;
    try testing.expectError(error.Outside, match(seen, w, .{ 1, 1 }, out));
}

test "what is no chart is refused" {
    const w = 300;
    const all = try testing.allocator.alloc(f16, 3 * w * 200);
    defer testing.allocator.free(all);
    var random: std.Random.DefaultPrng = .init(1);
    const n = all.len / 3;
    for (0..n) |i| for (0..3) |k| {
        const cell = (i / w / 25) * 12 + (i % w) / 25;
        random.seed(cell * 3 + k);
        all[k * n + i] = 0.1 + 0.7 * @as(f16, @floatCast(random.random().float(f32)));
    };
    const q: Quad = .{ .corners = .{ .{ .x = 5, .y = 5 }, .{ .x = 295, .y = 5 }, .{ .x = 295, .y = 195 }, .{ .x = 5, .y = 195 } } };
    try testing.expectError(error.NoChart, match(.{ all[0..n], all[n..][0..n], all[2 * n ..] }, w, .{ 1, 1 }, q));
    // A corner dragged across the others.
    var crossed = q;
    std.mem.swap(Vec, &crossed.corners[0], &crossed.corners[1]);
    try testing.expect(!crossed.isSound());
}
