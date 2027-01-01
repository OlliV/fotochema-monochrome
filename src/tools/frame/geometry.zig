//! Orientation, straightening and crop.
//!
//! Three coordinate spaces, all in full-resolution pixels:
//!   source   the sensor, origin top left
//!   oriented after quarter turns and mirroring, origin at the image centre
//!   frame    oriented, with the perspective corrected and rotated by the
//!            straighten angle; the crop rectangle is axis-aligned here, and so
//!            is the screen
const std = @import("std");
const simd = @import("../../simd.zig");

pub const Vec = struct {
    x: f32,
    y: f32,
    pub fn lerp(a: Vec, b: Vec, t: f32) Vec {
        return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
    }
};

pub const Rect = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,

    pub fn width(r: Rect) f32 {
        return r.x1 - r.x0;
    }
    pub fn height(r: Rect) f32 {
        return r.y1 - r.y0;
    }
    pub fn center(r: Rect) Vec {
        return .{ .x = (r.x0 + r.x1) / 2, .y = (r.y0 + r.y1) / 2 };
    }
    pub fn centered(w: f32, h: f32) Rect {
        return .{ .x0 = -w / 2, .y0 = -h / 2, .x1 = w / 2, .y1 = h / 2 };
    }
    /// Moved by `p`.
    pub fn at(r: Rect, p: Vec) Rect {
        return .{ .x0 = r.x0 + p.x, .y0 = r.y0 + p.y, .x1 = r.x1 + p.x, .y1 = r.y1 + p.y };
    }
    pub fn contains(r: Rect, p: Vec) bool {
        return p.x >= r.x0 and p.x < r.x1 and p.y >= r.y0 and p.y < r.y1;
    }
    /// What both have in common, if anything.
    pub fn overlap(a: Rect, b: Rect) ?Rect {
        const r: Rect = .{ .x0 = @max(a.x0, b.x0), .y0 = @max(a.y0, b.y0), .x1 = @min(a.x1, b.x1), .y1 = @min(a.y1, b.y1) };
        return if (r.x1 > r.x0 and r.y1 > r.y0) r else null;
    }
    pub fn lerp(a: Rect, b: Rect, t: f32) Rect {
        const l = std.math.lerp;
        return .{ .x0 = l(a.x0, b.x0, t), .y0 = l(a.y0, b.y0, t), .x1 = l(a.x1, b.x1, t), .y1 = l(a.y1, b.y1, t) };
    }
};

/// Moves, turns, scales and tilts: p' = (a*x + b*y + tx, c*x + d*y + ty) / (gx*x + gy*y + w)
pub const Projection = struct {
    a: f32 = 1,
    b: f32 = 0,
    tx: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    ty: f32 = 0,
    gx: f32 = 0,
    gy: f32 = 0,
    w: f32 = 1,

    pub inline fn apply(m: Projection, p: Vec) Vec {
        const w = m.gx * p.x + m.gy * p.y + m.w;
        // Behind the horizon there is nothing.
        if (w <= 1e-4 * m.w) return .{ .x = 1e9, .y = 1e9 };
        return .{ .x = (m.a * p.x + m.b * p.y + m.tx) / w, .y = (m.c * p.x + m.d * p.y + m.ty) / w };
    }
    /// `apply` for several points, step by step the same.
    pub inline fn applyLanes(m: Projection, p: simd.Vec) simd.Vec {
        const sp = simd.splat;
        const w = sp(m.gx) * p.x + sp(m.gy) * p.y + sp(m.w);
        const behind = w <= sp(1e-4 * m.w);
        return .{
            .x = @select(f32, behind, sp(1e9), (sp(m.a) * p.x + sp(m.b) * p.y + sp(m.tx)) / w),
            .y = @select(f32, behind, sp(1e9), (sp(m.c) * p.x + sp(m.d) * p.y + sp(m.ty)) / w),
        };
    }
    /// The map that applies `first`, then `m`.
    pub fn after(m: Projection, first: Projection) Projection {
        return .fromRows(multiply(m.rows(), first.rows()));
    }
    /// The opposite.
    pub fn inverse(p: Projection) Projection {
        const m = p.rows();
        var out: [3][3]f32 = undefined;
        for (&out, 0..) |*row, i| for (row, 0..) |*v, j| {
            // The cofactor, with i and j exchanged.
            const r0 = (j + 1) % 3;
            const r1 = (j + 2) % 3;
            const c0 = (i + 1) % 3;
            const c1 = (i + 2) % 3;
            v.* = m[r0][c0] * m[r1][c1] - m[r0][c1] * m[r1][c0];
        };
        const det = m[0][0] * out[0][0] + m[0][1] * out[1][0] + m[0][2] * out[2][0];
        // Exact where it can be: something that isn't tilted stays so.
        const k = if (p.gx == 0 and p.gy == 0 and p.w == 1) det else out[2][2];
        for (&out) |*row| for (row) |*v| {
            v.* /= k;
        };
        return .fromRows(out);
    }
    fn rows(m: Projection) [3][3]f32 {
        return .{ .{ m.a, m.b, m.tx }, .{ m.c, m.d, m.ty }, .{ m.gx, m.gy, m.w } };
    }
    fn fromRows(m: [3][3]f32) Projection {
        return .{ .a = m[0][0], .b = m[0][1], .tx = m[0][2], .c = m[1][0], .d = m[1][1], .ty = m[1][2], .gx = m[2][0], .gy = m[2][1], .w = m[2][2] };
    }
};

fn multiply(a: [3][3]f32, b: [3][3]f32) [3][3]f32 {
    var out: [3][3]f32 = undefined;
    for (&out, 0..) |*row, i| for (row, 0..) |*v, j| {
        v.* = a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j];
    };
    return out;
}

/// As if the camera had been turned towards the subject, in degrees. Makes
/// converging lines parallel.
pub const Perspective = struct {
    /// How far the camera looked up,
    vertical: f32 = 0,
    /// and to the side,
    horizontal: f32 = 0,
    /// and was leaning over. Positive turns the picture clockwise.
    rotate: f32 = 0,
    /// Wider, or narrower: -1 to 1.
    aspect: f32 = 0,
    /// Distance of the lens from the film, in diagonals of the picture. Only
    /// found out when there are lines enough.
    focal: f32 = 1,

    pub const most = 45;

    pub fn isNone(p: Perspective) bool {
        return p.vertical == 0 and p.horizontal == 0 and p.rotate == 0 and p.aspect == 0;
    }

    /// From a direction in the corrected picture to one in the camera.
    fn turning(p: Perspective) [3][3]f32 {
        // Not beyond where the picture would reach the horizon.
        const focal = std.math.clamp(p.focal, 0.4, 10);
        const limit = 80 - std.math.radiansToDegrees(std.math.atan(0.5 / focal));
        const k = std.math.degreesToRadians(@min(1, limit / @max(1e-3, std.math.hypot(p.vertical, p.horizontal))));
        const r = std.math.degreesToRadians(p.rotate);
        const cv = @cos(p.vertical * k);
        const sv = @sin(p.vertical * k);
        const ch = @cos(p.horizontal * k);
        const sh = @sin(p.horizontal * k);
        return multiply(
            .{ .{ @cos(r), @sin(r), 0 }, .{ -@sin(r), @cos(r), 0 }, .{ 0, 0, 1 } },
            multiply(.{ .{ 1, 0, 0 }, .{ 0, cv, sv }, .{ 0, -sv, cv } }, .{ .{ ch, 0, sh }, .{ 0, 1, 0 }, .{ -sh, 0, ch } }),
        );
    }

    /// From the corrected picture to the one that was taken. The middle stays
    /// where it is, and as large.
    pub fn projection(p: Perspective, diagonal: f32) Projection {
        if (p.isNone()) return .{};
        const f = std.math.clamp(p.focal, 0.4, 10) * diagonal;
        const m = p.turning();
        const x = m[2][0] / m[2][2];
        const y = m[2][1] / m[2][2];
        const size = std.math.pow(f32, m[2][2], -1.5) / f;
        const wide = @exp2(p.aspect / 2);
        const all = multiply(m, .{ .{ size / wide, 0, x }, .{ 0, size * wide, y }, .{ 0, 0, 1 } });
        var out: Projection = .fromRows(all);
        inline for (.{ "a", "b", "tx", "c", "d", "ty" }) |name| @field(out, name) *= f;
        return out;
    }

    fn mirrored(p: Perspective) Perspective {
        var out = p;
        out.horizontal = -p.horizontal;
        out.rotate = -p.rotate;
        return out;
    }

    /// The same with the picture turned clockwise.
    fn turned(p: Perspective) Perspective {
        var out = p;
        out.aspect = -p.aspect;
        if (p.vertical == 0 and p.horizontal == 0) return out;
        const t: [3][3]f32 = .{ .{ 0, -1, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 } };
        const back: [3][3]f32 = .{ .{ 0, 1, 0 }, .{ -1, 0, 0 }, .{ 0, 0, 1 } };
        out.setTurning(multiply(t, multiply(p.turning(), back)));
        return out;
    }

    /// For a picture that is also straightened: the same in the end as `p` without.
    pub fn besides(p: Perspective, angle: f32) Perspective {
        if (angle == 0) return p;
        const r = std.math.degreesToRadians(-angle);
        var out = p;
        out.setTurning(multiply(p.turning(), .{ .{ @cos(r), @sin(r), 0 }, .{ -@sin(r), @cos(r), 0 }, .{ 0, 0, 1 } }));
        return out;
    }

    fn setTurning(out: *Perspective, m: [3][3]f32) void {
        out.vertical = std.math.radiansToDegrees(std.math.asin(std.math.clamp(-m[2][1], -1, 1)));
        out.horizontal = std.math.radiansToDegrees(std.math.atan2(-m[2][0], m[2][2]));
        out.rotate = std.math.radiansToDegrees(std.math.atan2(m[0][1], m[1][1]));
    }
};

/// Lens distortion in source pixels: maps where a point would be without
/// distortion to where the lens actually put it.
pub const Warp = struct {
    active: bool = false,
    middle: Vec = .{ .x = 0, .y = 0 }, // of the image
    center: Vec = .{ .x = 0, .y = 0 }, // of the lens
    /// Enlargement that makes the corrected picture just fill the frame, so
    /// correction never brings in empty corners.
    fill: f32 = 1,
    k: [3]f32 = @splat(0), // for radii in half diagonals
    inv_r2: f32 = 0,
    /// Squared radius from which on it only scales, as the polynomial means
    /// nothing far outside the picture it is for.
    limit: f32 = 1e6,

    pub fn fit(w: f32, h: f32, center: [2]f32, k: [3]f32) Warp {
        var m: Warp = .{
            .active = true,
            .middle = .{ .x = w / 2, .y = h / 2 },
            .center = .{ .x = w * center[0], .y = h * center[1] },
            .k = k,
            .inv_r2 = 4 / (w * w + h * h),
        };
        m.grow(.{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h });
        return m;
    }

    /// For a lens whose picture is only `r`, somewhere in the image.
    pub fn fitIn(r: Rect, center: Vec, k: [3]f32) Warp {
        const w = r.width();
        const h = r.height();
        var m: Warp = .{
            .active = true,
            .middle = r.center(),
            .center = center,
            .k = k,
            .inv_r2 = 4 / @max(1, w * w + h * h),
        };
        const x = w / 2 + @abs(center.x - m.middle.x);
        const y = h / 2 + @abs(center.y - m.middle.y);
        m.limit = 1.1 * (x * x + y * y) * m.inv_r2;
        // Profiles used beyond what they were made for may fold the picture.
        for (1..101) |i| {
            const r2 = m.limit * @as(f32, @floatFromInt(i)) / 100;
            if (1 + r2 * (3 * k[0] + r2 * (5 * k[1] + r2 * 7 * k[2])) > 0.4) continue;
            m.limit = m.limit * @as(f32, @floatFromInt(i - 1)) / 100;
            break;
        }
        m.grow(r);
        return m;
    }

    fn grow(m: *Warp, r: Rect) void {
        var lo: f32 = 0.7;
        var hi: f32 = 1.4;
        for (0..20) |_| {
            m.fill = (lo + hi) / 2;
            if (m.fills(r)) lo = m.fill else hi = m.fill;
        }
        m.fill = lo;
    }

    /// Does every point on the border come from inside it?
    fn fills(m: Warp, r: Rect) bool {
        const n = 24;
        for (0..n + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / n;
            const x = std.math.lerp(r.x0, r.x1, t);
            const y = std.math.lerp(r.y0, r.y1, t);
            for ([_]Vec{ .{ .x = x, .y = r.y0 }, .{ .x = x, .y = r.y1 }, .{ .x = r.x0, .y = y }, .{ .x = r.x1, .y = y } }) |p| {
                const q = m.apply(p);
                if (q.x < r.x0 or q.y < r.y0 or q.x > r.x1 or q.y > r.y1) return false;
            }
        }
        return true;
    }

    pub inline fn apply(m: Warp, p: Vec) Vec {
        if (!m.active) return p;
        const x = (p.x - m.middle.x) * m.fill + m.middle.x - m.center.x;
        const y = (p.y - m.middle.y) * m.fill + m.middle.y - m.center.y;
        const r2 = @min((x * x + y * y) * m.inv_r2, m.limit);
        const f = 1 + r2 * (m.k[0] + r2 * (m.k[1] + r2 * m.k[2]));
        return .{ .x = m.center.x + x * f, .y = m.center.y + y * f };
    }
    /// `apply` for several points, step by step the same.
    pub inline fn applyLanes(m: Warp, p: simd.Vec) simd.Vec {
        if (!m.active) return p;
        const sp = simd.splat;
        const x = (p.x - sp(m.middle.x)) * sp(m.fill) + sp(m.middle.x) - sp(m.center.x);
        const y = (p.y - sp(m.middle.y)) * sp(m.fill) + sp(m.middle.y) - sp(m.center.y);
        const r2 = @min((x * x + y * y) * sp(m.inv_r2), sp(m.limit));
        const f = sp(1) + r2 * (sp(m.k[0]) + r2 * (sp(m.k[1]) + r2 * sp(m.k[2])));
        return .{ .x = sp(m.center.x) + x * f, .y = sp(m.center.y) + y * f };
    }

    /// The opposite of `apply`, for points in and around the image.
    pub fn undo(m: Warp, p: Vec) Vec {
        if (!m.active) return p;
        const x = p.x - m.center.x;
        const y = p.y - m.center.y;
        // It only changes the distance from the centre.
        const there = @sqrt((x * x + y * y) * m.inv_r2);
        var lo: f32 = 0;
        var hi = there / 4;
        for (0..6) |_| {
            if (m.moved(hi) >= there) break;
            lo = hi;
            hi *= 2;
        }
        for (0..24) |_| {
            const r = (lo + hi) / 2;
            if (m.moved(r) < there) lo = r else hi = r;
        }
        const f = if (there > 0) (lo + hi) / 2 / there else 1;
        return .{
            .x = m.middle.x + (m.center.x - m.middle.x + x * f) / m.fill,
            .y = m.middle.y + (m.center.y - m.middle.y + y * f) / m.fill,
        };
    }

    /// Where something at this distance from the centre came from.
    fn moved(m: Warp, r: f32) f32 {
        const r2 = @min(r * r, m.limit);
        return r * (1 + r2 * (m.k[0] + r2 * (m.k[1] + r2 * m.k[2])));
    }
};

/// Everything between the picture on screen and the sensor.
pub const View = struct {
    geometry: Geometry,
    /// Of the lens that made the scan, next to the sensor.
    warp: Warp = .{},
    /// Of the lens that exposed the film.
    film: Warp = .{},

    pub fn mapping(v: View) Mapping {
        return .{ .frame = v.geometry.frameToSource(), .warp = v.warp, .film = v.film };
    }
    pub fn toSource(v: View, p: Vec) Vec {
        return v.warp.apply(v.film.apply(v.geometry.toSource(p)));
    }
    pub fn toFrame(v: View, p: Vec) Vec {
        return v.geometry.toFrame(v.film.undo(v.warp.undo(p)));
    }
};

pub const Mapping = struct {
    frame: Projection,
    warp: Warp,
    film: Warp,

    pub inline fn apply(m: Mapping, p: Vec) Vec {
        return m.warp.apply(m.film.apply(m.frame.apply(p)));
    }
    pub inline fn applyLanes(m: Mapping, p: simd.Vec) simd.Vec {
        return m.warp.applyLanes(m.film.applyLanes(m.frame.applyLanes(p)));
    }
};

pub const Aspect = struct { name: []const u8, ratio: ?f32 };

/// Ratios to crop to. All are landscape; portrait is the inverse.
pub const aspects = [_]Aspect{
    .{ .name = "Free", .ratio = null },
    .{ .name = "1:1", .ratio = 1.0 },
    .{ .name = "4:5", .ratio = 5.0 / 4.0 },
    .{ .name = "6:7", .ratio = 7.0 / 6.0 },
    .{ .name = "3:4", .ratio = 4.0 / 3.0 },
    .{ .name = "5:7", .ratio = 7.0 / 5.0 },
    .{ .name = "2:3", .ratio = 3.0 / 2.0 },
};

/// The listed ratio closest to that of `r`, or 0 (free) if it is like none of
/// them, as a panorama is.
pub fn nearestAspect(r: Rect) usize {
    const tolerance = 0.08; // just over half the widest gap between two ratios
    const ratio = @max(r.width(), r.height()) / @max(1e-6, @min(r.width(), r.height()));
    var best: usize = 0;
    var off: f32 = tolerance;
    for (aspects, 0..) |aspect, i| {
        const d = @abs(@log(ratio / (aspect.ratio orelse continue)));
        if (d < off) {
            off = d;
            best = i;
        }
    }
    return best;
}

/// The listed ratio that `r` has been cropped to, or 0 (free).
pub fn exactAspect(r: Rect) usize {
    const i = nearestAspect(r);
    const ratio = @max(r.width(), r.height()) / @max(1e-6, @min(r.width(), r.height()));
    return if (@abs(ratio / (aspects[i].ratio orelse return 0) - 1) < 0.001) i else 0;
}

pub const Geometry = struct {
    src_w: f32 = 1,
    src_h: f32 = 1,
    /// Clockwise quarter turns, applied first.
    turns: u2 = 0,
    /// Left-right mirror, applied after the turns.
    mirror: bool = false,
    perspective: Perspective = .{},
    /// Straighten angle in degrees; positive turns the picture clockwise.
    angle: f32 = 0,
    crop: Rect = .centered(1, 1),
    /// How far the crop is punched in, from 1. `crop` has it applied already;
    /// this is for going back.
    punch: f32 = 1,

    /// Either way, in degrees.
    pub const most_angle = 45;
    pub const most_punch = 4;
    /// Of either side of a crop.
    pub const least_crop = 64;

    pub fn init(w: f32, h: f32, turns: u2) Geometry {
        var g: Geometry = .{ .src_w = w, .src_h = h, .turns = turns };
        g.crop = g.full();
        return g;
    }

    pub fn orientedSize(g: Geometry) Vec {
        return if (g.turns & 1 == 1) .{ .x = g.src_h, .y = g.src_w } else .{ .x = g.src_w, .y = g.src_h };
    }

    /// The whole picture, or what is left of it as a rectangle once its
    /// perspective is corrected.
    pub fn full(g: Geometry) Rect {
        const s = g.orientedSize();
        if (g.perspective.isNone()) return .centered(s.x, s.y);
        var level = g;
        level.angle = 0;
        return level.largestIn(g.corners(), s.x / s.y);
    }

    /// Of the image, in source pixels.
    fn corners(g: Geometry) [4]Vec {
        return .{ .{ .x = 0, .y = 0 }, .{ .x = g.src_w, .y = 0 }, .{ .x = g.src_w, .y = g.src_h }, .{ .x = 0, .y = g.src_h } };
    }

    /// The largest rectangle of the given aspect (w/h) between four points of
    /// the source.
    fn largestIn(g: Geometry, points: [4]Vec, aspect: f32) Rect {
        var p: [4]Vec = undefined;
        var mid: Vec = .{ .x = 0, .y = 0 };
        for (&p, points) |*q, s| {
            q.* = g.toFrame(s);
            mid.x += q.x / 4;
            mid.y += q.y / 4;
        }
        // For every side, how far a rectangle of height 2 reaches towards it.
        var sides: [4]struct { x: f32, y: f32, at: f32, reach: f32 } = undefined;
        for (&sides, p, 0..) |*s, q, i| {
            const r = p[(i + 1) % 4];
            var x = q.y - r.y;
            var y = r.x - q.x;
            if (x * (mid.x - q.x) + y * (mid.y - q.y) > 0) {
                x = -x;
                y = -y;
            }
            s.* = .{ .x = x, .y = y, .at = x * q.x + y * q.y, .reach = @max(1e-6, @abs(x) * aspect + @abs(y)) };
        }
        const Fit = struct {
            fn size(all: anytype, x: f32, y: f32) f32 {
                var most: f32 = std.math.inf(f32);
                for (all) |s| most = @min(most, (s.at - s.x * x - s.y * y) / s.reach);
                return most;
            }
            fn bestY(all: anytype, x: f32, from: f32, to: f32) f32 {
                var lo = from;
                var hi = to;
                for (0..36) |_| {
                    const a = lo + (hi - lo) / 3;
                    const b = hi - (hi - lo) / 3;
                    if (size(all, x, a) < size(all, x, b)) lo = a else hi = b;
                }
                return (lo + hi) / 2;
            }
        };
        var r: Rect = .{ .x0 = p[0].x, .x1 = p[0].x, .y0 = p[0].y, .y1 = p[0].y };
        for (p[1..]) |q| r = .{ .x0 = @min(r.x0, q.x), .x1 = @max(r.x1, q.x), .y0 = @min(r.y0, q.y), .y1 = @max(r.y1, q.y) };
        // It only gets smaller on the way from the best middle, in any direction.
        var lo = r.x0;
        var hi = r.x1;
        for (0..36) |_| {
            const a = lo + (hi - lo) / 3;
            const b = hi - (hi - lo) / 3;
            if (Fit.size(sides, a, Fit.bestY(sides, a, r.y0, r.y1)) < Fit.size(sides, b, Fit.bestY(sides, b, r.y0, r.y1))) lo = a else hi = b;
        }
        const x = (lo + hi) / 2;
        const y = Fit.bestY(sides, x, r.y0, r.y1);
        const h = @max(0.5, Fit.size(sides, x, y) * 0.9999);
        return .{ .x0 = x - h * aspect, .x1 = x + h * aspect, .y0 = y - h, .y1 = y + h };
    }

    /// Correct the perspective. The crop becomes the largest of its shape that
    /// shows nothing it did not show before.
    pub fn tilt(g: *Geometry, perspective: Perspective) void {
        if (std.meta.eql(g.perspective, perspective)) return;
        const old = g.*;
        g.perspective = perspective;
        if (std.meta.eql(old.crop, old.full())) {
            g.crop = g.full();
            return;
        }
        const r = old.crop;
        g.crop = g.largestIn(.{
            old.toSource(.{ .x = r.x0, .y = r.y0 }),
            old.toSource(.{ .x = r.x1, .y = r.y0 }),
            old.toSource(.{ .x = r.x1, .y = r.y1 }),
            old.toSource(.{ .x = r.x0, .y = r.y1 }),
        }, r.width() / r.height());
    }

    pub fn isCropped(g: Geometry) bool {
        return g.angle != 0 or !std.meta.eql(g.crop, g.full());
    }

    /// Bounding box of the whole rotated image in frame space.
    pub fn bounds(g: Geometry) Rect {
        const s = g.orientedSize();
        if (!g.perspective.isNone()) {
            // Not all of one that nearly reaches the horizon.
            const far = 3 * std.math.hypot(s.x, s.y);
            var b: Rect = .centered(1, 1);
            for (g.corners()) |corner| {
                const p = g.toFrame(corner);
                b = .{ .x0 = @max(-far, @min(b.x0, p.x)), .y0 = @max(-far, @min(b.y0, p.y)), .x1 = @min(far, @max(b.x1, p.x)), .y1 = @min(far, @max(b.y1, p.y)) };
            }
            return b;
        }
        const r = std.math.degreesToRadians(g.angle);
        const co = @abs(@cos(r));
        const si = @abs(@sin(r));
        return .centered(s.x * co + s.y * si, s.x * si + s.y * co);
    }

    fn frameToOriented(g: Geometry, p: Vec) Vec {
        const r = std.math.degreesToRadians(g.angle);
        const co = @cos(r);
        const si = @sin(r);
        const q: Vec = .{ .x = co * p.x + si * p.y, .y = -si * p.x + co * p.y };
        return if (g.perspective.isNone()) q else g.perspective.projection(g.diagonal()).apply(q);
    }

    fn diagonal(g: Geometry) f32 {
        return std.math.hypot(g.src_w, g.src_h);
    }

    /// Where a point of the source is, seen the right way round and from the
    /// middle, but with its perspective as it was.
    pub fn toOriented(g: Geometry, p: Vec) Vec {
        var plain: Geometry = .init(g.src_w, g.src_h, g.turns);
        plain.mirror = g.mirror;
        return plain.toFrame(p);
    }

    fn orientedToSource(g: Geometry, q: Vec) Vec {
        const p: Vec = .{ .x = if (g.mirror) -q.x else q.x, .y = q.y };
        const u: Vec = switch (g.turns) {
            0 => p,
            1 => .{ .x = p.y, .y = -p.x },
            2 => .{ .x = -p.x, .y = -p.y },
            3 => .{ .x = -p.y, .y = p.x },
        };
        return .{ .x = u.x + g.src_w / 2, .y = u.y + g.src_h / 2 };
    }

    pub fn toSource(g: Geometry, p: Vec) Vec {
        return g.orientedToSource(g.frameToOriented(p));
    }

    /// The opposite of `toSource`.
    pub fn toFrame(g: Geometry, p: Vec) Vec {
        return g.frameToSource().inverse().apply(p);
    }

    /// The upright box around what `r` in the frame of `from` holds of the scan.
    pub fn carried(g: Geometry, r: Rect, from: Geometry) Rect {
        if (std.meta.eql(g, from)) return r;
        var out: Rect = .{ .x0 = std.math.inf(f32), .y0 = std.math.inf(f32), .x1 = -std.math.inf(f32), .y1 = -std.math.inf(f32) };
        for ([_]Vec{ .{ .x = r.x0, .y = r.y0 }, .{ .x = r.x1, .y = r.y0 }, .{ .x = r.x1, .y = r.y1 }, .{ .x = r.x0, .y = r.y1 } }) |corner| {
            const p = g.toFrame(from.toSource(corner));
            out = .{ .x0 = @min(out.x0, p.x), .y0 = @min(out.y0, p.y), .x1 = @max(out.x1, p.x), .y1 = @max(out.y1, p.y) };
        }
        return out;
    }

    pub fn frameToSource(g: Geometry) Projection {
        const r = std.math.degreesToRadians(g.angle);
        const turn: Projection = .{ .a = @cos(r), .b = @sin(r), .c = -@sin(r), .d = @cos(r) };
        const o = g.orientedToSource(.{ .x = 0, .y = 0 });
        const x = g.orientedToSource(.{ .x = 1, .y = 0 });
        const y = g.orientedToSource(.{ .x = 0, .y = 1 });
        const orient: Projection = .{ .a = x.x - o.x, .b = y.x - o.x, .c = x.y - o.y, .d = y.y - o.y, .tx = o.x, .ty = o.y };
        return orient.after(if (g.perspective.isNone()) turn else g.perspective.projection(g.diagonal()).after(turn));
    }

    // Orientation edits are expressed as what the user sees, and carry the
    // crop along so the same part of the picture stays selected.

    pub fn flipHorizontal(g: *Geometry) void {
        g.mirror = !g.mirror;
        g.angle = -g.angle;
        g.perspective = g.perspective.mirrored();
        const r = g.crop; // fields are written one by one, so not from itself
        g.crop = .{ .x0 = -r.x1, .x1 = -r.x0, .y0 = r.y0, .y1 = r.y1 };
    }

    pub fn flipVertical(g: *Geometry) void {
        g.flipHorizontal();
        g.rotateClockwise();
        g.rotateClockwise();
    }

    pub fn rotateClockwise(g: *Geometry) void {
        // A turn on screen happens after the mirror, which reverses its sense.
        g.turns = if (g.mirror) g.turns -% 1 else g.turns +% 1;
        g.perspective = g.perspective.turned();
        const r = g.crop;
        g.crop = .{ .x0 = -r.y1, .x1 = -r.y0, .y0 = r.x0, .y1 = r.x1 };
    }

    pub fn rotateCounterClockwise(g: *Geometry) void {
        const p = g.perspective;
        for (0..3) |_| g.rotateClockwise();
        // Without adding up what was rounded.
        g.perspective = p.mirrored().turned().mirrored();
    }

    pub fn cropFits(g: Geometry, r: Rect) bool {
        const s = g.orientedSize();
        const eps = 0.05;
        for ([_]Vec{ .{ .x = r.x0, .y = r.y0 }, .{ .x = r.x1, .y = r.y0 }, .{ .x = r.x0, .y = r.y1 }, .{ .x = r.x1, .y = r.y1 } }) |corner| {
            const p = g.frameToOriented(corner);
            if (@abs(p.x) > s.x / 2 + eps or @abs(p.y) > s.y / 2 + eps) return false;
        }
        return true;
    }

    /// Move the crop towards `want`, stopping at the edge of the image.
    pub fn dragCrop(g: *Geometry, want: Rect) void {
        // The image is convex, so the valid part of the path is one interval.
        g.crop = .lerp(g.crop, want, g.furthest(g.crop, want));
    }

    /// Set the angle, shrinking `reference` only as much as needed to keep
    /// empty corners out. Passing the same reference throughout a drag lets
    /// the crop grow back when the angle returns.
    pub fn straighten(g: *Geometry, angle: f32, reference: Rect) void {
        g.angle = angle;
        const c = reference.center();
        const point: Rect = .{ .x0 = c.x, .x1 = c.x, .y0 = c.y, .y1 = c.y };
        // If even the centre fell outside, pull towards the image centre.
        const from: Rect = if (g.cropFits(point)) point else .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
        g.crop = .lerp(from, reference, g.furthest(from, reference));
    }

    /// The angle at which a line drawn in the frame becomes level or upright,
    /// whichever is nearer.
    pub fn angleAlong(g: Geometry, from: Vec, to: Vec) f32 {
        const slope = std.math.radiansToDegrees(std.math.atan2(to.y - from.y, to.x - from.x));
        const off = slope - 90 * @round(slope / 90);
        return std.math.clamp(g.angle - off, -most_angle, most_angle);
    }

    /// Punch in to `amount`, or back out, keeping the shape and the middle.
    /// Where a crop that grows would stick out of the image it moves inwards,
    /// and gets smaller only if it fits nowhere. `from` is the frame at the
    /// start of a drag, so that going back and forth changes nothing.
    pub fn punchIn(g: *Geometry, amount: f32, from: Geometry) void {
        const w = from.crop.width();
        const h = from.crop.height();
        g.crop = from.crop;
        g.punch = @min(amount, from.punch * @max(1, @min(w, h) / least_crop));
        if (g.punch == from.punch) return;
        const k = from.punch / g.punch;
        const whole = g.full();
        const c = from.crop.center();
        const m = whole.center();
        const want = Rect.centered(w * k, h * k).at(c);
        if (g.cropFits(want)) g.crop = want else {
            const middle = Rect.centered(w * k, h * k).at(m);
            const point = Rect.centered(0, 0).at(m);
            g.crop = .lerp(point, middle, g.furthest(point, middle));
            // One axis at a time, so it stays as close as it can.
            const size: Rect = .centered(g.crop.width(), g.crop.height());
            g.dragCrop(size.at(.{ .x = c.x, .y = m.y }));
            g.dragCrop(size.at(.{ .x = g.crop.center().x, .y = c.y }));
        }
        // Without what was rounded, or it would count as cropped.
        const r = g.crop;
        if (@max(@abs(r.x0 - whole.x0), @abs(r.x1 - whole.x1), @abs(r.y0 - whole.y0), @abs(r.y1 - whole.y1)) < 0.5 and g.cropFits(whole)) g.crop = whole;
    }

    /// Set the angle without changing what is at the centre of the crop, which
    /// grows to hold all it did before. It may stick out of the image.
    pub fn turnAround(g: *Geometry, angle: f32) void {
        const old = g.*;
        g.angle = angle;
        var r: Rect = .{ .x0 = std.math.inf(f32), .y0 = std.math.inf(f32), .x1 = -std.math.inf(f32), .y1 = -std.math.inf(f32) };
        for ([_]Vec{ .{ .x = old.crop.x0, .y = old.crop.y0 }, .{ .x = old.crop.x1, .y = old.crop.y0 }, .{ .x = old.crop.x0, .y = old.crop.y1 }, .{ .x = old.crop.x1, .y = old.crop.y1 } }) |corner| {
            const p = g.toFrame(old.toSource(corner));
            r = .{ .x0 = @min(r.x0, p.x), .y0 = @min(r.y0, p.y), .x1 = @max(r.x1, p.x), .y1 = @max(r.y1, p.y) };
        }
        g.crop = r;
    }

    pub const Parts = struct { orientation: bool = false, straighten: bool = false, crop: bool = false, perspective: bool = false };

    /// Take over parts of the frame of another picture. Whatever is left alone
    /// stays on the same part of this one.
    pub fn take(g: *Geometry, other: Geometry, parts: Parts) void {
        var from = other;
        const k = g.src_w / other.src_w;
        from.src_w = g.src_w;
        from.src_h = g.src_h;
        from.crop = if (!other.isCropped()) from.full() else .{ .x0 = k * other.crop.x0, .y0 = k * other.crop.y0, .x1 = k * other.crop.x1, .y1 = k * other.crop.y1 };
        if (parts.orientation) g.orientLike(from) else from.orientLike(g.*);
        const perspective = if (parts.perspective) from.perspective else g.perspective;
        if (!parts.crop) g.tilt(perspective);
        if (!parts.straighten and !parts.crop) return;

        const angle = if (parts.straighten) from.angle else g.angle;
        const same = std.meta.eql(perspective, from.perspective);
        g.perspective = perspective;
        var want = if (!parts.crop) g.crop else if (other.isCropped()) from.crop else g.full();
        if (parts.crop and other.isCropped() and (angle != from.angle or !same)) {
            const middle = from.toSource(want.center());
            g.angle = angle;
            const c = g.toFrame(middle);
            const r: Rect = .centered(want.width(), want.height());
            want = .{ .x0 = r.x0 + c.x, .y0 = r.y0 + c.y, .x1 = r.x1 + c.x, .y1 = r.y1 + c.y };
        }
        if (parts.crop) g.punch = from.punch;
        g.straighten(angle, want);
        if (g.cropFits(want)) g.crop = want; // without rounding
    }

    fn orientLike(g: *Geometry, other: Geometry) void {
        if (g.mirror != other.mirror) g.flipHorizontal();
        while (g.turns != other.turns) g.rotateClockwise();
    }

    fn furthest(g: Geometry, from: Rect, to: Rect) f32 {
        if (g.cropFits(to)) return 1;
        var lo: f32 = 0;
        var hi: f32 = 1;
        for (0..24) |_| {
            const mid = (lo + hi) / 2;
            if (g.cropFits(.lerp(from, to, mid))) lo = mid else hi = mid;
        }
        return lo;
    }

    /// Largest rectangle of the given aspect (w/h) inside the current crop.
    pub fn setAspect(g: *Geometry, aspect: f32) void {
        g.punch = 1;
        const c = g.crop.center();
        const w = @min(g.crop.width(), g.crop.height() * aspect);
        const h = w / aspect;
        g.crop = .{ .x0 = c.x - w / 2, .x1 = c.x + w / 2, .y0 = c.y - h / 2, .y1 = c.y + h / 2 };
    }
};

// ---------------------------------------------------------------- tests

fn expectVec(want: Vec, got: Vec) !void {
    try std.testing.expectApproxEqAbs(want.x, got.x, 0.02);
    try std.testing.expectApproxEqAbs(want.y, got.y, 0.02);
}

test "orientation edits do what they look like on screen" {
    // Exhaustive: every starting orientation, with a straighten angle and an
    // off-centre crop, must keep showing the same picture content.
    for ([_]bool{ false, true }) |tilted| for (0..8) |start| {
        var g: Geometry = .init(600, 400, @intCast(start & 3));
        g.mirror = start & 4 != 0;
        g.angle = 7;
        g.perspective = if (tilted) .{ .vertical = 14, .horizontal = 9, .rotate = -2, .aspect = 0.2 } else .{};
        g.crop = .{ .x0 = -50, .y0 = -80, .x1 = 90, .y1 = 30 };
        const p: Vec = .{ .x = 33, .y = -21 };
        const before = g.toSource(p);

        var h = g;
        h.flipHorizontal();
        try expectVec(before, h.toSource(.{ .x = -p.x, .y = p.y }));
        try std.testing.expectEqual(Rect{ .x0 = -90, .y0 = -80, .x1 = 50, .y1 = 30 }, h.crop);
        var v = g;
        v.flipVertical();
        try expectVec(before, v.toSource(.{ .x = p.x, .y = -p.y }));
        try std.testing.expectEqual(@as(f32, 80), v.crop.y1);
        var r = g;
        r.rotateClockwise();
        try expectVec(before, r.toSource(.{ .x = -p.y, .y = p.x }));
        r.rotateCounterClockwise();
        if (tilted) try std.testing.expectApproxEqAbs(g.perspective.vertical, r.perspective.vertical, 1e-3) else try std.testing.expectEqual(g, r);
    };
}

test "a box stays on the same part of the scan when the frame turns" {
    const from: Geometry = .init(600, 400, 0);
    const box: Rect = .{ .x0 = -250, .y0 = -150, .x1 = -50, .y1 = -50 };
    try std.testing.expectEqual(box, from.carried(box, from));
    var g = from;
    g.rotateClockwise();
    const turned = g.carried(box, from);
    // The top left is at the top right now.
    for ([_]f32{ 50, -250, 150, -50 }, [_]f32{ turned.x0, turned.y0, turned.x1, turned.y1 }) |want, got| try std.testing.expectApproxEqAbs(want, got, 0.01);
    g.rotateCounterClockwise();
    g.flipHorizontal();
    const mirrored = g.carried(box, from);
    for ([_]f32{ 50, -150, 250, -50 }, [_]f32{ mirrored.x0, mirrored.y0, mirrored.x1, mirrored.y1 }) |want, got| try std.testing.expectApproxEqAbs(want, got, 0.01);
    try std.testing.expectEqual(null, box.overlap(mirrored));
}

test "punching in keeps the shape and can be taken back" {
    var g: Geometry = .init(800, 600, 0);
    const whole = g;
    g.punchIn(1.7, whole);
    try std.testing.expectApproxEqRel(800.0 / 1.7, g.crop.width(), 1e-4);
    try std.testing.expectApproxEqRel(800.0 / 600.0, g.crop.width() / g.crop.height(), 1e-4);
    const before = g;
    g.punchIn(1, before);
    try std.testing.expectEqual(whole, g);
    g.punchIn(1.7, before);
    try std.testing.expectEqual(before, g);

    // Moved into a corner, it has to come back from there.
    g.dragCrop(g.crop.at(.{ .x = 1000, .y = 0 }));
    g.dragCrop(g.crop.at(.{ .x = 0, .y = 1000 }));
    const corner = g;
    g.punchIn(1.3, corner);
    try std.testing.expect(g.cropFits(g.crop));
    try std.testing.expectApproxEqAbs(400, g.crop.x1, 0.2);
    try std.testing.expectApproxEqAbs(300, g.crop.y1, 0.2);
    try std.testing.expectApproxEqRel(800.0 / 1.3, g.crop.width(), 1e-3);
    g.punchIn(1, corner);
    try std.testing.expectEqual(whole.crop, g.crop);

    // Turned, the whole does not fit any more.
    g = before;
    g.straighten(8, g.crop);
    const turned = g;
    g.punchIn(1, turned);
    try std.testing.expect(g.cropFits(g.crop) and g.crop.width() > turned.crop.width() and g.crop.width() < 800);
    try std.testing.expectApproxEqRel(800.0 / 600.0, g.crop.width() / g.crop.height(), 1e-3);

    // Not down to nothing.
    g = .init(800, 600, 0);
    g.crop = .centered(150, 100);
    const small = g;
    g.punchIn(4, small);
    try std.testing.expectApproxEqAbs(64, g.crop.height(), 0.01);
}

test "straightening keeps the crop inside and is reversible" {
    var g: Geometry = .init(800, 600, 0);
    const ref = g.crop;
    g.straighten(12, ref);
    try std.testing.expect(g.cropFits(g.crop));
    try std.testing.expect(g.crop.width() < ref.width());
    try std.testing.expectApproxEqRel(ref.width() / ref.height(), g.crop.width() / g.crop.height(), 1e-3);
    g.straighten(0, ref);
    try std.testing.expectEqual(ref, g.crop);
}

test "a line drawn in the picture becomes level or upright" {
    const eql = std.testing.expectApproxEqAbs;
    var start: Geometry = .init(800, 600, 1);
    start.flipHorizontal();
    for ([_]Perspective{ .{}, .{ .vertical = 5, .rotate = 1 } }) |p| for ([_]f32{ 0, 4, -11 }) |angle| {
        start.perspective = p;
        start.straighten(angle, start.full());
        for ([_]f32{ -176, -100, -87, -20, -3, 0, 8, 30, 85, 95, 172 }) |way| {
            const r = std.math.degreesToRadians(way);
            const from: Vec = .{ .x = 20, .y = -30 };
            const to: Vec = .{ .x = from.x + 90 * @cos(r), .y = from.y + 90 * @sin(r) };
            var g = start;
            g.straighten(start.angleAlong(from, to), start.crop);
            const a = g.toFrame(start.toSource(from));
            const b = g.toFrame(start.toSource(to));
            const upright = @abs(@sin(r)) > @abs(@cos(r));
            try eql(0, if (upright) b.x - a.x else b.y - a.y, 0.05);
            // The nearer of the two, so never turned over.
            try std.testing.expect(@abs(g.angle - start.angle) <= 45);
            try std.testing.expect(g.cropFits(g.crop));
        }
    };
    // No further than the slider goes.
    start.angle = 40;
    try eql(45, start.angleAlong(.{ .x = 0, .y = 0 }, .{ .x = 100, .y = -30 }), 1e-4);
}

test "turning around the crop keeps its middle and its corners" {
    var g: Geometry = .init(800, 600, 1);
    g.mirror = true;
    g.angle = 2;
    g.crop = .{ .x0 = -100, .y0 = -50, .x1 = 200, .y1 = 150 };
    const old = g;
    g.turnAround(2);
    try std.testing.expectApproxEqAbs(old.crop.x1, g.crop.x1, 0.01);
    g.turnAround(-5);
    try std.testing.expectEqual(@as(f32, -5), g.angle);
    try expectVec(old.toSource(old.crop.center()), g.toSource(g.crop.center()));
    const p = g.toFrame(old.toSource(.{ .x = 200, .y = -50 }));
    try std.testing.expect(p.x < g.crop.x1 + 0.01 and p.y > g.crop.y0 - 0.01);
}

test "a frame taken from another picture shows the same part of it" {
    var from: Geometry = .init(600, 400, 1);
    from.mirror = true;
    from.angle = 4;
    from.crop = .{ .x0 = -60, .y0 = -90, .x1 = 80, .y1 = 100 };
    const middle = from.toSource(from.crop.center());
    for (0..8) |start| {
        var g: Geometry = .init(600, 400, @intCast(start & 3));
        g.mirror = start & 4 != 0;
        const was = g;

        var all = g;
        all.take(from, .{ .orientation = true, .straighten = true, .crop = true });
        try std.testing.expectEqual(from, all);

        // Upright as it was, yet the same piece of film.
        var crop = g;
        crop.take(from, .{ .straighten = true, .crop = true });
        try std.testing.expect(crop.turns == was.turns and crop.mirror == was.mirror);
        try expectVec(middle, crop.toSource(crop.crop.center()));
        var only = g;
        only.take(from, .{ .crop = true });
        try std.testing.expectEqual(@as(f32, 0), only.angle);
        try expectVec(middle, only.toSource(only.crop.center()));
        try std.testing.expect(only.cropFits(only.crop));

        g.crop = .{ .x0 = -100, .y0 = -20, .x1 = -10, .y1 = 60 };
        const kept = g.toSource(g.crop.center());
        g.take(from, .{ .orientation = true });
        try std.testing.expect(g.turns == 1 and g.mirror and g.angle == 0);
        try expectVec(kept, g.toSource(g.crop.center()));
    }
    // Uncropped stays uncropped, whatever the shape of the sensor.
    var wide: Geometry = .init(900, 400, 0);
    wide.crop = .{ .x0 = -10, .y0 = -10, .x1 = 10, .y1 = 10 };
    wide.take(.init(600, 400, 0), .{ .crop = true });
    try std.testing.expect(!wide.isCropped());
}

test "distortion correction fills the frame without empty corners" {
    const w = 800;
    const h = 600;
    for ([_][3]f32{ .{ -0.08, 0, 0 }, .{ 0.06, 0, 0 }, .{ 0.1, -0.15, 0.02 } }) |k| {
        const m: Warp = .fit(w, h, .{ 0.5, 0.5 }, k);
        try std.testing.expect(m.fills(.{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }));
        var more = m;
        more.fill *= 1.002; // any larger and it would not
        try std.testing.expect(!more.fills(.{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }));
        try expectVec(.{ .x = 400, .y = 300 }, m.apply(.{ .x = 400, .y = 300 }));
    }
    // Along the diagonal, the radius follows the polynomial.
    const m: Warp = .fit(w, h, .{ 0.5, 0.5 }, .{ -0.08, 0, 0 });
    const r = m.fill * 0.5;
    const got = m.apply(.{ .x = 600, .y = 450 });
    try std.testing.expectApproxEqAbs(400 + 400 * r * (1 - 0.08 * r * r), got.x, 0.01);
}

test "the matrix matches the direct mapping" {
    var g: Geometry = .init(800, 600, 1);
    g.mirror = true;
    g.angle = -3.5;
    const m = g.frameToSource();
    try expectVec(g.toSource(.{ .x = 120, .y = -75 }), m.apply(.{ .x = 120, .y = -75 }));
}

test "source to frame and back" {
    var g: Geometry = .init(300, 200, 1);
    g.mirror = true;
    g.angle = 12;
    const v: View = .{ .geometry = g, .warp = .fit(300, 200, .{ 0.5, 0.5 }, .{ -0.05, 0.01, 0 }) };
    try expectVec(.{ .x = 80, .y = -60 }, v.toFrame(v.toSource(.{ .x = 80, .y = -60 })));
    const p = g.toFrame(g.toSource(.{ .x = 31, .y = -17 }));
    try std.testing.expectApproxEqAbs(31, p.x, 1e-3);
    try std.testing.expectApproxEqAbs(-17, p.y, 1e-3);
}

test "correcting perspective keeps the middle and can be undone" {
    var g: Geometry = .init(800, 600, 0);
    g.perspective = .{ .vertical = 20, .horizontal = -12, .rotate = 3, .aspect = 0.3, .focal = 0.8 };
    try expectVec(.{ .x = 400, .y = 300 }, g.toSource(.{ .x = 0, .y = 0 }));
    // As large in the middle.
    const x = g.toSource(.{ .x = 1, .y = 0 });
    const y = g.toSource(.{ .x = 0, .y = 1 });
    try std.testing.expectApproxEqAbs(1, (x.x - 400) * (y.y - 300) - (x.y - 300) * (y.x - 400), 0.01);
    for ([_]Vec{ .{ .x = 10, .y = 590 }, .{ .x = 790, .y = 5 } }) |p| {
        const back = g.toSource(g.toFrame(p));
        try std.testing.expectApproxEqAbs(p.x, back.x, 0.05);
        try std.testing.expectApproxEqAbs(p.y, back.y, 0.05);
    }
    // Looking up makes lines lean inwards at the top; upright ones come from such.
    const up: Geometry = .{ .src_w = 800, .src_h = 600, .perspective = .{ .vertical = 15 } };
    const top = up.toSource(.{ .x = 200, .y = -200 });
    const bottom = up.toSource(.{ .x = 200, .y = 200 });
    try std.testing.expect(top.x < bottom.x - 20);
    // Far off there is nothing, rather than something mirrored.
    try std.testing.expect(up.toSource(.{ .x = 0, .y = 1e7 }).x > 1e8);
}

test "perspective goes together with straightening" {
    const p: Perspective = .{ .vertical = 12, .horizontal = 5, .rotate = 2 };
    const a: Geometry = .{ .src_w = 800, .src_h = 600, .perspective = p };
    const b: Geometry = .{ .src_w = 800, .src_h = 600, .angle = 4, .perspective = p.besides(4) };
    try expectVec(a.toSource(.{ .x = 100, .y = -150 }), b.toSource(.{ .x = 100, .y = -150 }));
}

test "a corrected picture is cropped to what there is" {
    var g: Geometry = .init(800, 600, 1);
    const start = g;
    g.tilt(.{ .vertical = 18, .horizontal = 10 });
    try std.testing.expect(!g.isCropped() and g.cropFits(g.crop));
    try std.testing.expectApproxEqRel(0.75, g.crop.width() / g.crop.height(), 1e-3);
    // No larger one fits around the same middle.
    const c = g.crop.center();
    const r: Rect = .centered(g.crop.width() * 1.01, g.crop.height() * 1.01);
    try std.testing.expect(!g.cropFits(.{ .x0 = r.x0 + c.x, .x1 = r.x1 + c.x, .y0 = r.y0 + c.y, .y1 = r.y1 + c.y }));
    g.tilt(.{});
    try std.testing.expectEqual(start, g);
    // Nothing cropped away comes back.
    g.crop = .{ .x0 = -200, .y0 = -100, .x1 = 100, .y1 = 300 };
    const old = g;
    g.tilt(.{ .vertical = -10, .rotate = 2 });
    for ([_]Vec{ .{ .x = g.crop.x0, .y = g.crop.y0 }, .{ .x = g.crop.x1, .y = g.crop.y1 } }) |p| {
        const q = old.toFrame(g.toSource(p));
        try std.testing.expect(q.x > -200.1 and q.x < 100.1 and q.y > -100.1 and q.y < 300.1);
    }
    try std.testing.expect(g.crop.width() > 200);
}

test "the nearest ratio is found either way up" {
    const name = struct {
        fn of(w: f32, h: f32) []const u8 {
            return aspects[nearestAspect(.centered(w, h))].name;
        }
    }.of;
    try std.testing.expectEqualStrings("1:1", name(56, 54));
    try std.testing.expectEqualStrings("6:7", name(60, 71));
    try std.testing.expectEqualStrings("4:5", name(120, 95));
    try std.testing.expectEqualStrings("2:3", name(24, 36.5));
    try std.testing.expectEqualStrings("Free", name(65, 24));
}

test "a crop tells which ratio it was made with" {
    for (aspects, 0..) |a, i| {
        const ratio = a.ratio orelse continue;
        var g: Geometry = .init(8278, 6208, 0);
        g.setAspect(ratio);
        g.straighten(3, g.crop);
        g.punchIn(1.37, g);
        try std.testing.expectEqual(i, exactAspect(g.crop));
        g.rotateClockwise();
        try std.testing.expectEqual(i, exactAspect(g.crop));
    }
    try std.testing.expectEqual(0, exactAspect(.centered(4000, 3950)));
    try std.testing.expectEqual(0, exactAspect(.centered(4000, 1300)));
}

test "strong corrections can be undone" {
    for ([_]f32{ -0.4, 0.5 }) |k| for ([_]Vec{ .{ .x = 100, .y = 100 }, .{ .x = 3100, .y = 100 }, .{ .x = 1600, .y = 1100 }, .{ .x = 0, .y = 2300 } }) |p| {
        const m: Warp = .fitIn(.{ .x0 = 100, .y0 = 100, .x1 = 3100, .y1 = 2100 }, .{ .x = 2500, .y = 1500 }, .{ k, 0.05, 0 });
        const back = m.undo(m.apply(p));
        try std.testing.expectApproxEqAbs(p.x, back.x, 0.5);
        try std.testing.expectApproxEqAbs(p.y, back.y, 0.5);
    };
}
