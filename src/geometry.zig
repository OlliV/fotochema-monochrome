//! Orientation, straightening and crop.
//!
//! Three coordinate spaces, all in full-resolution pixels:
//!   source   the sensor, origin top left
//!   oriented after quarter turns and mirroring, origin at the image centre
//!   frame    oriented, rotated by the straighten angle; the crop rectangle is
//!            axis-aligned here, and so is the screen
const std = @import("std");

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
    pub fn contains(r: Rect, p: Vec) bool {
        return p.x >= r.x0 and p.x < r.x1 and p.y >= r.y0 and p.y < r.y1;
    }
    pub fn lerp(a: Rect, b: Rect, t: f32) Rect {
        const l = std.math.lerp;
        return .{ .x0 = l(a.x0, b.x0, t), .y0 = l(a.y0, b.y0, t), .x1 = l(a.x1, b.x1, t), .y1 = l(a.y1, b.y1, t) };
    }
};

/// p' = (a*x + b*y + tx, c*x + d*y + ty)
pub const Affine = struct {
    a: f32,
    b: f32,
    c: f32,
    d: f32,
    tx: f32,
    ty: f32,

    pub fn apply(m: Affine, p: Vec) Vec {
        return .{ .x = m.a * p.x + m.b * p.y + m.tx, .y = m.c * p.x + m.d * p.y + m.ty };
    }
    /// The map that applies `first`, then `m`.
    pub fn after(m: Affine, first: Affine) Affine {
        const o = m.apply(.{ .x = first.tx, .y = first.ty });
        return .{
            .a = m.a * first.a + m.b * first.c,
            .b = m.a * first.b + m.b * first.d,
            .c = m.c * first.a + m.d * first.c,
            .d = m.c * first.b + m.d * first.d,
            .tx = o.x,
            .ty = o.y,
        };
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
        return .{ .affine = v.geometry.frameToSource(), .warp = v.warp, .film = v.film };
    }
    pub fn toSource(v: View, p: Vec) Vec {
        return v.warp.apply(v.film.apply(v.geometry.toSource(p)));
    }
    pub fn toFrame(v: View, p: Vec) Vec {
        return v.geometry.toFrame(v.film.undo(v.warp.undo(p)));
    }
};

pub const Mapping = struct {
    affine: Affine,
    warp: Warp,
    film: Warp,

    pub inline fn apply(m: Mapping, p: Vec) Vec {
        return m.warp.apply(m.film.apply(m.affine.apply(p)));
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

pub const Geometry = struct {
    src_w: f32 = 1,
    src_h: f32 = 1,
    /// Clockwise quarter turns, applied first.
    turns: u2 = 0,
    /// Left-right mirror, applied after the turns.
    mirror: bool = false,
    /// Straighten angle in degrees; positive turns the picture clockwise.
    angle: f32 = 0,
    crop: Rect = .centered(1, 1),

    pub fn init(w: f32, h: f32, turns: u2) Geometry {
        var g: Geometry = .{ .src_w = w, .src_h = h, .turns = turns };
        g.crop = g.full();
        return g;
    }

    pub fn orientedSize(g: Geometry) Vec {
        return if (g.turns & 1 == 1) .{ .x = g.src_h, .y = g.src_w } else .{ .x = g.src_w, .y = g.src_h };
    }

    pub fn full(g: Geometry) Rect {
        const s = g.orientedSize();
        return .centered(s.x, s.y);
    }

    pub fn isCropped(g: Geometry) bool {
        return g.angle != 0 or !std.meta.eql(g.crop, g.full());
    }

    /// Bounding box of the whole rotated image in frame space.
    pub fn bounds(g: Geometry) Rect {
        const s = g.orientedSize();
        const r = std.math.degreesToRadians(g.angle);
        const co = @abs(@cos(r));
        const si = @abs(@sin(r));
        return .centered(s.x * co + s.y * si, s.x * si + s.y * co);
    }

    fn frameToOriented(g: Geometry, p: Vec) Vec {
        const r = std.math.degreesToRadians(g.angle);
        const co = @cos(r);
        const si = @sin(r);
        return .{ .x = co * p.x + si * p.y, .y = -si * p.x + co * p.y };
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
        const m = g.frameToSource();
        const det = m.a * m.d - m.b * m.c;
        const x = p.x - m.tx;
        const y = p.y - m.ty;
        return .{ .x = (m.d * x - m.b * y) / det, .y = (m.a * y - m.c * x) / det };
    }

    pub fn frameToSource(g: Geometry) Affine {
        const o = g.toSource(.{ .x = 0, .y = 0 });
        const x = g.toSource(.{ .x = 1, .y = 0 });
        const y = g.toSource(.{ .x = 0, .y = 1 });
        return .{ .a = x.x - o.x, .b = y.x - o.x, .c = x.y - o.y, .d = y.y - o.y, .tx = o.x, .ty = o.y };
    }

    // Orientation edits are expressed as what the user sees, and carry the
    // crop along so the same part of the picture stays selected.

    pub fn flipHorizontal(g: *Geometry) void {
        g.mirror = !g.mirror;
        g.angle = -g.angle;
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
        const r = g.crop;
        g.crop = .{ .x0 = -r.y1, .x1 = -r.y0, .y0 = r.x0, .y1 = r.x1 };
    }

    pub fn rotateCounterClockwise(g: *Geometry) void {
        for (0..3) |_| g.rotateClockwise();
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

    pub const Parts = struct { orientation: bool = false, straighten: bool = false, crop: bool = false };

    /// Take over parts of the frame of another picture. Whatever is left alone
    /// stays on the same part of this one.
    pub fn take(g: *Geometry, other: Geometry, parts: Parts) void {
        var from = other;
        const k = g.src_w / other.src_w;
        from.src_w = g.src_w;
        from.src_h = g.src_h;
        from.crop = if (!other.isCropped()) from.full() else .{ .x0 = k * other.crop.x0, .y0 = k * other.crop.y0, .x1 = k * other.crop.x1, .y1 = k * other.crop.y1 };
        if (parts.orientation) g.orientLike(from) else from.orientLike(g.*);
        if (!parts.straighten and !parts.crop) return;

        const angle = if (parts.straighten) from.angle else g.angle;
        var want = if (parts.crop) from.crop else g.crop;
        if (parts.crop and angle != from.angle) {
            const middle = from.toSource(want.center());
            g.angle = angle;
            const c = g.toFrame(middle);
            const r: Rect = .centered(want.width(), want.height());
            want = .{ .x0 = r.x0 + c.x, .y0 = r.y0 + c.y, .x1 = r.x1 + c.x, .y1 = r.y1 + c.y };
        }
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
    for (0..8) |start| {
        var g: Geometry = .init(600, 400, @intCast(start & 3));
        g.mirror = start & 4 != 0;
        g.angle = 7;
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
        try std.testing.expectEqual(g, r);
    }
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

test "affine matches the direct mapping" {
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

test "strong corrections can be undone" {
    for ([_]f32{ -0.4, 0.5 }) |k| for ([_]Vec{ .{ .x = 100, .y = 100 }, .{ .x = 3100, .y = 100 }, .{ .x = 1600, .y = 1100 }, .{ .x = 0, .y = 2300 } }) |p| {
        const m: Warp = .fitIn(.{ .x0 = 100, .y0 = 100, .x1 = 3100, .y1 = 2100 }, .{ .x = 2500, .y = 1500 }, .{ k, 0.05, 0 });
        const back = m.undo(m.apply(p));
        try std.testing.expectApproxEqAbs(p.x, back.x, 0.5);
        try std.testing.expectApproxEqAbs(p.y, back.y, 0.5);
    };
}
