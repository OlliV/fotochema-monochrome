//! From the finished frame to the place in the scan and back: turning, perspective and the
//! distortion of lenses.
const std = @import("std");
const simd = @import("../simd.zig");
const Geometry = @import("geometry.zig").Geometry;
const Rect = @import("geometry.zig").Rect;
const Vec = @import("geometry.zig").Vec;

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
    pub fn fromRows(m: [3][3]f32) Projection {
        return .{ .a = m[0][0], .b = m[0][1], .tx = m[0][2], .c = m[1][0], .d = m[1][1], .ty = m[1][2], .gx = m[2][0], .gy = m[2][1], .w = m[2][2] };
    }
};

pub fn multiply(a: [3][3]f32, b: [3][3]f32) [3][3]f32 {
    var out: [3][3]f32 = undefined;
    for (&out, 0..) |*row, i| for (row, 0..) |*v, j| {
        v.* = a[i][0] * b[0][j] + a[i][1] * b[1][j] + a[i][2] * b[2][j];
    };
    return out;
}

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
    pub fn fills(m: Warp, r: Rect) bool {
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
        // In small steps: not far outside the picture the polynomial of a profile may turn
        // around, and a place beyond that isn't the one that is looked for.
        for (0..36) |_| {
            const now = m.moved(hi);
            if (now >= there or now < m.moved(lo)) break;
            lo = hi;
            hi *= 1.1;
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

test "distortion is undone up to the corners, also where the profile means nothing beyond" {
    // Of a real lens. Twice as far out as the corners it would mirror the picture.
    const m: Warp = .fit(6064, 4040, .{ 0.5, 0.5 }, .{ -0.016886, 0.029003, -0.019794 });
    for ([_]Vec{ .{ .x = 0, .y = 0 }, .{ .x = 6064, .y = 0 }, .{ .x = 10, .y = 4040 }, .{ .x = 3000, .y = 0 }, .{ .x = 3032, .y = 2020 } }) |p| {
        const q = m.apply(m.undo(p));
        try std.testing.expectApproxEqAbs(p.x, q.x, 0.02);
        try std.testing.expectApproxEqAbs(p.y, q.y, 0.02);
    }
}
