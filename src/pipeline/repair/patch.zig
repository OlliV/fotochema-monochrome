//! Takes away patches, round or rectangular, where the film came out lighter or
//! darker.
//!
//! The window in the back of the camera, or a drop, can leave a disc with an edge.
//! Often all it did is to change the density by much the same amount everywhere
//! inside, over a picture that is still all there.
//! So nothing is copied from elsewhere: the step at the edge is measured, and
//! taken away from everything inside, which leaves the grain and the picture where
//! they are.
//!
//! The difficulty is to tell the edge from the picture, whose contrast may be ten
//! times that of the step. The film around the edge is laid out straight, by angle
//! and distance from the middle. What is just inside is compared with what is just
//! outside not straight across, but along the lines of the picture where they cross
//! the edge, so that they cancel out. Where they run along the edge instead, that
//! can't be done, and those places count for little. The outline is then the oval,
//! close to the circle that was drawn, along which the same step explains the most.
//!
//! Rectangles, at any angle, are done the same way, only that the film is laid out
//! along each side, by the distance from it.
const std = @import("std");
const heal = @import("heal.zig");
const masks = @import("../masks/masks.zig");
const parallel = @import("../../core/parallel.zig");
const Vec = @import("../../core/geometry/geometry.zig").Vec;
const Bands = @import("patch_film.zig").Bands;
const Film = @import("patch_film.zig").Film;
const Fit = @import("patch_film.zig").Fit;
const Oval = @import("patch_film.zig").Oval;
const Scan = @import("patch_film.zig").Scan;
const Tally = @import("patch_film.zig").Tally;
const Trying = @import("patch_film.zig").Trying;
const Rim = @import("patch_rim.zig").Rim;
const Taking = @import("patch_rim.zig").Taking;

/// How many points an outline is saved as, not counting its middle.
const outline_points = 96;
/// Smallest and largest circle that can be drawn.
const smallest = 24;
const largest = 3000;
/// How many points each side of a rectangle is saved as, the first being a corner.
const side_points = 16;
/// Rows a side is laid out for beyond its corners.
pub const beyond = 20;
/// How far around the drawn circle to look, as a share of its radius.
pub const nearest = 0.5;
pub const farthest = 1.55;
/// The share of the edge that has to show the step, from -1 to 1, and the smallest
/// step. Patches that can be seen get 0.3 or more, even over stripes; most places
/// without one stay below, though not all.
const clear = 0.29;
const faintest = 0.035;
/// The same for a side of a rectangle on its own, and for all that pass that.
const side_clear = 0.3;
const sides_clear = 0.42;
/// Stops from which on there is hardly a picture left inside to even out.
pub const strongest = 0.8;

pub const Found = union(enum) { none, too_strong, patch: heal.Spot };

/// Find the patch near a circle. `radius` of the repair is how soft its edge is, and
/// its points are the middle and then the outline, evenly by angle. The points
/// belong to `arena`.
pub fn find(gpa: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, middle: Vec, radius: f32) !Found {
    if (!(radius >= smallest and radius <= largest)) return .none;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const film: Film = try .init(a, .{ .pixels = pixels, .w = w, .h = pixels.len / w }, middle, radius);
    if (film.isOpaque(radius)) return .too_strong;

    // A rough circle first, then ever finer, letting it become an oval.
    const unit = radius / film.cell;
    var oval: Oval = .{ (radius - film.first) / film.cell, 0, 0, 0, 0 };
    var fit: Fit = .{};
    {
        const start = oval[0];
        // Up to a quarter off, as the middle may be hard to guess.
        const tries = 15;
        var fits: [tries * tries * tries]Fit = undefined;
        var ovals: [fits.len]Oval = undefined;
        for (&ovals, 0..) |*o, i| {
            const at = [3]usize{ i / (tries * tries), i / tries % tries, i % tries };
            o.* = .{ start, 0, 0, 0, 0 };
            for (at, 0..) |k, n| o[n] += (@as(f32, @floatFromInt(k)) - tries / 2) * 0.035 * unit;
        }
        parallel.rows(fits.len, Trying{ .film = &film, .ovals = &ovals, .fits = &fits }, Trying.run);
        fit.gain = -std.math.inf(f32);
        for (fits, ovals) |f, o| if (f.gain > fit.gain) {
            fit = f;
            oval = o;
        };
    }
    for ([_]struct { step: f32, bands: Bands }{
        .{ .step = 0.02, .bands = .{ .gap = 3, .wide = 14 } },
        .{ .step = 0.01, .bands = .{ .gap = 3, .wide = 12 } },
        .{ .step = 0.005, .bands = .{ .gap = 2, .wide = 10 } },
        .{ .step = 0.0025, .bands = .{ .gap = 2, .wide = 10 } },
    }) |pass| {
        fit = film.fitting(oval, pass.bands, 2);
        for (0..30) |_| {
            var better = false;
            for (0..oval.len) |k| for ([_]f32{ -2, -1, 1, 2 }) |by| {
                var next = oval;
                next[k] += by * pass.step * unit;
                if (@max(@abs(next[3]), @abs(next[4])) > 0.08 * unit) continue;
                const f = film.fitting(next, pass.bands, 2);
                if (f.gain <= fit.gain + 1e-6) continue;
                fit = f;
                oval = next;
                better = true;
            };
            if (!better) break;
        }
    }
    if (fit.clear < clear or @abs(fit.step) < faintest) return .none;

    const line = try film.follow(a, oval, fit.step);
    const xy = try arena.alloc([2]i32, outline_points + 1);
    xy[0] = whole(middle);
    for (xy[1..], 0..) |*p, i| {
        const turn = @as(f32, @floatFromInt(i)) / outline_points;
        const r = film.first + around(line, turn) * film.cell;
        p.* = whole(.{ .x = middle.x + r * @cos(turn * std.math.tau), .y = middle.y + r * @sin(turn * std.math.tau) });
    }
    return .{ .patch = .{ .kind = .patch, .radius = try Film.softness(a, &.{film}, &.{line}) * film.cell, .points = .{ .xy = xy } } };
}

/// Find the rectangle near the one that was drawn, whose corners may be `loose` pixels
/// off. Straight lines are common in pictures, so the less, the better. The points are `side_points` for each side in turn, starting at a corner.
pub fn findBox(gpa: std.mem.Allocator, arena: std.mem.Allocator, pixels: []const f16, w: usize, drawn: Box, loose: f32) !Found {
    if (!drawn.isUsable() or !(loose >= 0)) return .none;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const scan: Scan = .{ .pixels = pixels, .w = w, .h = pixels.len / w };
    var box = drawn;
    const slack = std.math.clamp(loose / box.narrow(), 0.04, 0.25);
    var sides: Sides = try .init(a, scan, box, slack);
    var opaque_rows: Film.Opaque = .{};
    for (&sides.films) |*f| f.countOpaque(-0.45 * box.narrow(), -0.25 * box.narrow(), 0.25 * box.narrow(), 0.45 * box.narrow(), &opaque_rows);
    if (opaque_rows.isMost()) return .too_strong;

    var fit: Fit = .{};
    var at = sides.search(slack);
    sides.settle(&at, .{ .gap = 4, .wide = 20 });
    box = sides.moved(box, at);
    for ([_][2]f32{ .{ 0.02, 0.01 }, .{ 0.005, 0.0025 } }, 0..) |steps, i| {
        // Laid out anew along what was found so far.
        if (!box.isUsable()) return .none;
        const shows = sides.shows;
        sides = try .init(a, scan, box, 0);
        sides.shows = shows;
        at = @splat(0);
        for (steps) |step| fit = sides.refine(&at, step, .{ .gap = if (i == 0) 3 else 2, .wide = if (i == 0) 13 else 10 });
        if (i == 0) box = sides.moved(box, at);
    }
    if (fit.clear < sides_clear or @abs(fit.step) < faintest or sides.showing() < 2) return .none;

    var lines: [4][]const f32 = undefined;
    for (&sides.films, &lines, sides.shows, 0..) |*f, *line, shown, i| {
        const edge = sides.line(i, at);
        if (shown) {
            line.* = try f.follow(a, edge, fit.step);
            continue;
        }
        const straight = try a.alloc(f32, f.turns);
        for (straight, 0..) |*o, t| o.* = f.edge(edge, t);
        line.* = straight;
    }
    const xy = try arena.alloc([2]i32, 4 * side_points);
    for (0..4) |i| for (0..side_points) |j| {
        const part = @as(f32, @floatFromInt(j)) / side_points;
        var q = box.on(i, part, sides.off(i, lines[i], part));
        if (j == 0) {
            const last = (i + 3) % 4;
            const n = box.outward(last);
            const by = sides.off(last, lines[last], 1);
            q = .{ .x = q.x + n.x * by, .y = q.y + n.y * by };
        }
        xy[i * side_points + j] = whole(q);
    };
    return .{ .patch = .{ .kind = .rectangle, .radius = try Film.softness(a, &sides.films, &lines) * sides.films[0].cell, .points = .{ .xy = xy } } };
}

/// Take away the patch inside the outline of `s`. Returns false, with nothing
/// changed, if there is no step there. `area` holds all of it and `before` a copy.
pub fn apply(gpa: std.mem.Allocator, pixels: []f16, w: usize, s: heal.Spot, area: heal.Area, before: []const f16) !bool {
    if (area.isEmpty()) return false;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const soft = std.math.clamp(s.radius, 0.5, 200);
    const scan: Scan = .{ .pixels = pixels, .w = w, .h = pixels.len / w };
    const shape = try Shape.of(a, s) orelse return false;
    const added = switch (shape) {
        .ring => |r| blk: {
            const film: Film = try .init(a, scan, r.middle, r.radius);
            const line = try a.alloc(f32, film.turns);
            for (line, 0..) |*o, t| o.* = (around(r.radii, film.turn(t)) - film.first) / film.cell;
            break :blk try Film.measure(a, &.{film}, &.{line}, soft / film.cell);
        },
        .box => |b| blk: {
            const sides: Sides = try .init(a, scan, b.box, 0);
            var lines: [4][]f32 = undefined;
            for (&sides.films, &lines, 0..) |*f, *line, i| {
                line.* = try a.alloc(f32, f.turns);
                for (line.*, 0..) |*o, t| o.* = (b.bend(i, f.partOf(t)) - f.first) / f.cell;
            }
            break :blk try Film.measure(a, &sides.films, &.{ lines[0], lines[1], lines[2], lines[3] }, soft / sides.films[0].cell);
        },
    } orelse return false;
    parallel.rows(area.height(), Taking{
        .pixels = pixels,
        .before = before,
        .w = w,
        .area = area,
        .shape = shape,
        .soft = soft,
        .added = added,
    }, Taking.run);
    try Rim.even(a, pixels, w, area, shape, added);
    return true;
}

/// How far a place is from the outline.
pub fn distance(s: heal.Spot, p: Vec) f32 {
    const xy = s.points.xy;
    if (xy.len < 2) return std.math.inf(f32);
    var best = std.math.inf(f32);
    const line = outline(s);
    for (line, 0..) |b, i| best = @min(best, heal.toSegment(p, masks.vec(line[if (i == 0) line.len - 1 else i - 1]), masks.vec(b)));
    return @sqrt(best);
}

/// The points around a patch, the last joined to the first.
pub fn outline(s: heal.Spot) []const [2]i32 {
    const xy = s.points.xy;
    return if (s.kind == .rectangle or xy.len == 0) xy else xy[1..];
}

/// A rectangle at any angle.
pub const Box = struct {
    middle: Vec,
    /// Along its first side, of length 1.
    along: Vec,
    /// Half as long as that side, and half as long as the next.
    half: [2]f32,

    /// With one side from `a` to `b`, reaching as far as `c`.
    pub fn through(a: Vec, b: Vec, c: Vec) Box {
        const d = masks.sub(b, a);
        const len = @max(1e-3, masks.length(d));
        const along: Vec = .{ .x = d.x / len, .y = d.y / len };
        const wide = masks.dot(masks.sub(c, a), .{ .x = -along.y, .y = along.x });
        return .{
            .middle = .{ .x = (a.x + b.x - along.y * wide) / 2, .y = (a.y + b.y + along.x * wide) / 2 },
            .along = along,
            .half = .{ len / 2, @abs(wide) / 2 },
        };
    }
    pub fn corners(b: Box) [4]Vec {
        var out: [4]Vec = undefined;
        for (&out, 0..) |*o, i| o.* = b.on(i, 0, 0);
        return out;
    }

    pub fn narrow(b: Box) f32 {
        return @min(b.half[0], b.half[1]);
    }
    /// About the radius of a circle as large.
    pub fn size(b: Box) f32 {
        return @sqrt(b.half[0] * b.half[1]);
    }
    fn isUsable(b: Box) bool {
        return b.narrow() >= smallest and @max(b.half[0], b.half[1]) <= 2 * largest and
            std.math.isFinite(b.middle.x) and std.math.isFinite(b.middle.y) and @abs(masks.length(b.along) - 1) < 0.01;
    }
    /// The way side `i` goes. Each starts where the one before it ends.
    pub fn way(b: Box, i: usize) Vec {
        const d = b.along;
        return switch (i % 4) {
            0 => d,
            1 => .{ .x = -d.y, .y = d.x },
            2 => .{ .x = -d.x, .y = -d.y },
            else => .{ .x = d.y, .y = -d.x },
        };
    }
    pub fn outward(b: Box, i: usize) Vec {
        const d = b.way(i);
        return .{ .x = d.y, .y = -d.x };
    }
    /// A place on side `i`, `part` of the way along it and `off` outwards.
    pub fn on(b: Box, i: usize, part: f32, off: f32) Vec {
        const d = b.way(i);
        const n = b.outward(i);
        const s = (2 * part - 1) * b.half[i % 2];
        const o = b.half[(i + 1) % 2] + off;
        return .{ .x = b.middle.x + s * d.x + o * n.x, .y = b.middle.y + s * d.y + o * n.y };
    }
    /// From the middle, where the sides are 1 away.
    pub fn within(b: Box, p: Vec) Vec {
        const d = masks.sub(p, b.middle);
        return .{ .x = masks.dot(d, b.way(0)) / b.half[0], .y = masks.dot(d, b.way(1)) / b.half[1] };
    }
};

/// What is inside an outline that was saved.
pub const Shape = union(enum) {
    ring: struct { middle: Vec, radii: []const f32, radius: f32 },
    box: struct {
        box: Box,
        /// How far outwards each side is from the rectangle, all along it.
        off: [4][side_points + 1]f32,

        fn bend(b: *const @This(), i: usize, part: f32) f32 {
            const at = std.math.clamp(part, 0, 1) * side_points;
            const j: usize = @min(side_points - 1, @as(usize, @intFromFloat(at)));
            return std.math.lerp(b.off[i][j], b.off[i][j + 1], at - @as(f32, @floatFromInt(j)));
        }
    },

    /// Null if it is damaged, or too small or large.
    fn of(arena: std.mem.Allocator, s: heal.Spot) !?Shape {
        const xy = s.points.xy;
        if (s.kind == .rectangle) {
            if (xy.len != 4 * side_points) return null;
            var q: [4]Vec = undefined;
            for (&q, 0..) |*o, i| o.* = masks.vec(xy[i * side_points]);
            const d = masks.sub(add(q[1], q[2]), add(q[0], q[3]));
            const len = masks.length(d);
            if (!(len >= 1)) return null;
            var box: Box = .{
                .middle = .{ .x = (q[0].x + q[1].x + q[2].x + q[3].x) / 4, .y = (q[0].y + q[1].y + q[2].y + q[3].y) / 4 },
                .along = .{ .x = d.x / len, .y = d.y / len },
                .half = undefined,
            };
            box.half = .{ len / 4, masks.dot(masks.sub(add(q[2], q[3]), add(q[0], q[1])), box.way(1)) / 4 };
            if (!box.isUsable()) return null;
            var out: Shape = .{ .box = .{ .box = box, .off = undefined } };
            for (&out.box.off, 0..) |*side, i| for (side, 0..) |*o, j| {
                const p = masks.vec(xy[(i * side_points + j) % xy.len]);
                o.* = masks.dot(masks.sub(p, box.middle), box.outward(i)) - box.half[(i + 1) % 2];
            };
            return out;
        }
        if (xy.len < 9) return null;
        const middle = masks.vec(xy[0]);
        const radii = try arena.alloc(f32, xy.len - 1);
        var radius: f32 = 0;
        for (radii, xy[1..]) |*r, p| {
            r.* = masks.length(masks.sub(masks.vec(p), middle));
            radius += r.* / @as(f32, @floatFromInt(radii.len));
        }
        if (!(radius >= smallest * nearest and radius <= largest * farthest)) return null;
        return .{ .ring = .{ .middle = middle, .radii = radii, .radius = radius } };
    }

    /// How far outside the outline.
    pub fn outwards(s: *const Shape, p: Vec) f32 {
        switch (s.*) {
            .ring => |*r| {
                const d = masks.sub(p, r.middle);
                return masks.length(d) - around(r.radii, turnOf(d));
            },
            .box => |*b| {
                const q = b.box.within(p);
                const ways = [4]f32{ -q.y, q.x, q.y, -q.x };
                const parts = [4]f32{ q.x, q.y, -q.x, -q.y };
                var most = -std.math.inf(f32);
                for (ways, parts, 0..) |v, part, i| most = @max(most, (v - 1) * b.box.half[(i + 1) % 2] - b.bend(i, (part + 1) / 2));
                return most;
            },
        }
    }
    /// From the middle, 1 long at the outline and outside it.
    pub fn within(s: *const Shape, p: Vec) Vec {
        switch (s.*) {
            .ring => |*r| {
                const d = masks.sub(p, r.middle);
                const k = @min(1 / @max(1, around(r.radii, turnOf(d))), 1 / @max(1, masks.length(d)));
                return .{ .x = d.x * k, .y = d.y * k };
            },
            .box => |*b| {
                const q = b.box.within(p);
                const len = masks.length(q);
                if (len < 1e-6) return .{ .x = 0, .y = 0 };
                const k = @min(1, @max(@abs(q.x), @abs(q.y))) / len;
                return .{ .x = q.x * k, .y = q.y * k };
            },
        }
    }
    /// Straight across the nearest edge.
    pub fn normal(s: *const Shape, p: Vec) Vec {
        switch (s.*) {
            .ring => |*r| {
                const d = masks.sub(p, r.middle);
                const len = @max(1, masks.length(d));
                return .{ .x = d.x / len, .y = d.y / len };
            },
            .box => |*b| {
                const q = b.box.within(p);
                const x = (@abs(q.x) - 1) * b.box.half[0];
                const y = (@abs(q.y) - 1) * b.box.half[1];
                return b.box.way(if (x > y) 0 else 1);
            },
        }
    }
    pub fn center(s: *const Shape) Vec {
        return switch (s.*) {
            .ring => |r| r.middle,
            .box => |b| b.box.middle,
        };
    }
    pub fn size(s: *const Shape) f32 {
        return switch (s.*) {
            .ring => |r| r.radius,
            .box => |b| b.box.size(),
        };
    }
    /// From the middle to the farthest place on the outline.
    pub fn longest(s: *const Shape) f32 {
        switch (s.*) {
            .ring => |r| {
                var most: f32 = 0;
                for (r.radii) |v| most = @max(most, v);
                return most;
            },
            .box => |b| return masks.length(.{ .x = b.box.half[0], .y = b.box.half[1] }),
        }
    }
    /// How far to either side of the outline marks are looked for.
    pub fn rim(s: *const Shape) f32 {
        return Rim.widthOf(switch (s.*) {
            .ring => s.longest(),
            .box => |b| b.box.narrow(),
        });
    }
};

fn add(a: Vec, b: Vec) Vec {
    return .{ .x = a.x + b.x, .y = a.y + b.y };
}

/// The film along all four sides.
const Sides = struct {
    films: [4]Film,
    /// Half the shorter sides, in pixels.
    narrow: f32,
    /// Sides whose edge can be told from the picture. The others stay where they were
    /// drawn, which is a better guess than any line nearby.
    shows: [4]bool = @splat(true),

    /// How far each side moves outwards, and how far the rectangle turns, all in
    /// cells: for the turning, over a distance of `unit`.
    const At = [5]f32;

    fn init(arena: std.mem.Allocator, scan: Scan, b: Box, slack: f32) !Sides {
        var s: Sides = .{ .films = undefined, .narrow = b.narrow() };
        for (&s.films, 0..) |*f, i| f.* = try .initSide(arena, scan, b, i, slack);
        return s;
    }

    /// Cells in the longer half of it.
    fn unit(s: *const Sides) f32 {
        return @floatFromInt(@max(s.films[0].turns, s.films[1].turns) / 2 - beyond);
    }

    fn line(s: *const Sides, i: usize, at: At) Oval {
        return .{ at[i] - s.films[i].first / s.films[i].cell, -at[4] / s.unit(), 0, 0, 0 };
    }
    /// Outwards from side `i` as it was laid out, in pixels.
    fn off(s: *const Sides, i: usize, v: []const f32, part: f32) f32 {
        const f = &s.films[i];
        const t = beyond + part * @as(f32, @floatFromInt(f.turns - 2 * beyond));
        return f.first + f.cell * v[@min(v.len - 1, @as(usize, @intFromFloat(t)))];
    }

    fn moved(s: *const Sides, b: Box, at: At) Box {
        const cell = s.films[0].cell;
        const turned = at[4] / s.unit();
        const d = b.along;
        const len = @sqrt(1 + turned * turned);
        const x = (at[1] - at[3]) / 2 * cell;
        const y = (at[2] - at[0]) / 2 * cell;
        const n = b.way(1);
        return .{
            .middle = .{ .x = b.middle.x + x * d.x + y * n.x, .y = b.middle.y + x * d.y + y * n.y },
            .along = .{ .x = (d.x - turned * d.y) / len, .y = (d.y + turned * d.x) / len },
            .half = .{ b.half[0] + (at[1] + at[3]) / 2 * cell, b.half[1] + (at[0] + at[2]) / 2 * cell },
        };
    }

    /// Along the sides that show.
    fn fitting(s: *const Sides, at: At, bands: Bands, every: usize) Fit {
        var tally: Tally = .{};
        for (&s.films, s.shows, 0..) |*f, shown, i| if (shown) f.tally(s.line(i, at), bands, every, &tally);
        return tally.best();
    }

    fn showing(s: *const Sides) usize {
        var n: usize = 0;
        for (s.shows) |x| n += @intFromBool(x);
        return n;
    }

    /// Put the sides that hardly show back.
    fn settle(s: *Sides, at: *At, bands: Bands) void {
        const step = s.fitting(at.*, bands, 4).step;
        for (&s.films, &s.shows, 0..) |*f, *shown, i| {
            var t: Tally = .{};
            f.tally(s.line(i, at.*), bands, 4, &t);
            shown.* = t.all > 0.05 * t.tried and t.of(step) > side_clear * @abs(step) * t.all;
            if (!shown.*) at[i] = 0;
        }
    }

    /// Roughly where it is, with sides up to `slack` off, as a share of the narrow half.
    /// For a given angle and step, each side can be placed on
    /// its own.
    fn search(s: *const Sides, slack: f32) At {
        const tries = 15;
        var tallies: [tries * 4 * tries]Tally = @splat(.{});
        const Work = struct {
            sides: *const Sides,
            tallies: []Tally,
            /// In cells.
            most: f32,

            fn at(q: @This(), i: usize) At {
                var out: At = @splat(0);
                out[i / tries % 4] = (@as(f32, @floatFromInt(i % tries)) / (tries / 2) - 1) * q.most;
                out[4] = (@as(f32, @floatFromInt(i / (4 * tries))) / (tries / 2) - 1) * q.most;
                return out;
            }
            fn run(q: @This(), from: usize, to: usize) void {
                for (from..to) |i| {
                    const side = i / tries % 4;
                    q.sides.films[side].tally(q.sides.line(side, q.at(i)), .{ .gap = 4, .wide = 20 }, 4, &q.tallies[i]);
                }
            }
        };
        const value = struct {
            /// Of a side in one place. Where it was drawn is the best guess.
            fn value(own: []const Tally, j: usize, k: usize) f32 {
                const far = @as(f32, @floatFromInt(j)) / (tries / 2) - 1;
                return own[j].gains[k] - 0.5 * far * far * @abs(Tally.stepOf(k)) * own[j].all;
            }
        }.value;
        const work: Work = .{ .sides = s, .tallies = &tallies, .most = slack * s.narrow / s.films[0].cell };
        parallel.rows(tallies.len, work, Work.run);
        var best: At = @splat(0);
        var most = -std.math.inf(f32);
        for (0..tries) |turn| for (0..Tally.steps) |k| {
            var sum: f32 = 0;
            var at: At = work.at(turn * 4 * tries);
            for (0..4) |side| {
                const own = tallies[(turn * 4 + side) * tries ..][0..tries];
                var top: usize = tries / 2;
                for (0..tries) |j| if (value(own, j, k) > value(own, top, k)) {
                    top = j;
                };
                sum += value(own, top, k);
                at[side] = work.at((turn * 4 + side) * tries + top)[side];
            }
            if (sum <= most) continue;
            most = sum;
            best = at;
        };
        return best;
    }

    fn refine(s: *const Sides, at: *At, share_of_it: f32, bands: Bands) Fit {
        const step = @max(0.5, share_of_it * s.narrow / s.films[0].cell);
        var fit = s.fitting(at.*, bands, 2);
        for (0..30) |_| {
            var better = false;
            for (0..at.len) |k| if (k == 4 or s.shows[k]) for ([_]f32{ -2, -1, 1, 2 }) |by| {
                var next = at.*;
                next[k] += by * step;
                const f = s.fitting(next, bands, 2);
                if (f.gain <= fit.gain + 1e-6) continue;
                fit = f;
                at.* = next;
                better = true;
            };
            if (!better) break;
        }
        return fit;
    }
};

pub fn whole(p: Vec) [2]i32 {
    const limit = 1e6;
    return .{ @intFromFloat(@round(std.math.clamp(p.x, -limit, limit))), @intFromFloat(@round(std.math.clamp(p.y, -limit, limit))) };
}

/// Between values that go once around. `turn` is 0 to 1.
fn around(v: []const f32, turn: f32) f32 {
    const at = turn * @as(f32, @floatFromInt(v.len));
    const i: usize = @intFromFloat(@max(0, at));
    return std.math.lerp(v[i % v.len], v[(i + 1) % v.len], at - @as(f32, @floatFromInt(i)));
}

fn turnOf(d: Vec) f32 {
    const turn = std.math.atan2(d.y, d.x) / std.math.tau;
    return if (turn < 0) turn + 1 else turn;
}

pub fn mean(v: []const f32) f32 {
    var sum: f32 = 0;
    for (v) |x| sum += x;
    return sum / @as(f32, @floatFromInt(@max(1, v.len)));
}

/// How much of the step there is at a distance outwards from the edge.
pub fn share(d: f32) f32 {
    return 1 / (1 + @exp(std.math.clamp(d, -40, 40)));
}

/// How far from the outline anything outside it changes.
pub fn reachBeyond(s: heal.Spot) f32 {
    if (s.points.xy.len < 2) return 0;
    var radius: f32 = 0;
    // For a rectangle that is more than its size, which does no harm.
    for (s.points.xy[1..]) |p| radius = @max(radius, masks.length(masks.sub(masks.vec(p), masks.vec(s.points.xy[0]))));
    return @max(reachOf(s.radius), Rim.widthOf(radius));
}
pub fn reachOf(soft: f32) f32 {
    return 6 * std.math.clamp(soft, 0.5, 200);
}

// ---------------------------------------------------------------- tests

const TestFilm = struct {
    const w = 700;
    const h = 600;
    const middle: Vec = .{ .x = 340, .y = 310 };
    const radius = 170;

    /// Stripes with many times the contrast of the patch, soft at their edges.
    fn stripes(x: f32, y: f32) f32 {
        return -4.8 + 0.4 * std.math.clamp(3 * @sin((y + 0.1 * x) / 11), -1, 1);
    }
    fn sky(x: f32, y: f32) f32 {
        return -6 + 0.0004 * x - 0.0003 * y;
    }
    fn inside(x: f32, y: f32) f32 {
        // Not quite round.
        const d = masks.sub(.{ .x = x, .y = y }, middle);
        return share((masks.length(.{ .x = d.x * 1.02, .y = d.y * 0.98 }) - radius) / 2);
    }
    fn make(gpa: std.mem.Allocator, picture: fn (f32, f32) f32, step: f32) ![]f16 {
        const pixels = try gpa.alloc(f16, w * h);
        var random: std.Random.DefaultPrng = .init(3);
        for (pixels, 0..) |*p, i| {
            const x: f32 = @floatFromInt(i % w);
            const y: f32 = @floatFromInt(i / w);
            p.* = @floatCast(@exp2(picture(x, y) + step * inside(x, y) + 0.1 * random.random().floatNorm(f32)));
        }
        return pixels;
    }
    /// Mean difference to another picture between two distances from the middle.
    fn left(a: []const f16, b: []const f16, from: f32, to: f32) f32 {
        var sum: f32 = 0;
        var n: f32 = 0;
        for (a, b, 0..) |p, q, i| {
            const d = masks.length(masks.sub(.{ .x = @floatFromInt(i % w), .y = @floatFromInt(i / w) }, middle));
            if (d < from or d >= to) continue;
            sum += @log2(@as(f32, p) / @as(f32, q));
            n += 1;
        }
        return sum / n;
    }
};

test "a patch over stripes is taken away, and the stripes stay" {
    const gpa = std.testing.allocator;
    inline for (.{ TestFilm.stripes, TestFilm.sky }) |picture| for ([_]f32{ -0.13, 0.13 }) |step| {
        const clean = try TestFilm.make(gpa, picture, 0);
        defer gpa.free(clean);
        const pixels = try TestFilm.make(gpa, picture, step);
        defer gpa.free(pixels);
        const marked = try gpa.dupe(f16, pixels);
        defer gpa.free(marked);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        // Drawn by hand, so neither the middle nor the size is right.
        const s = (try find(gpa, arena.allocator(), pixels, TestFilm.w, .{ .x = 352, .y = 301 }, 182)).patch;
        for (s.points.xy[1..]) |p| {
            const d = masks.length(masks.sub(masks.vec(p), TestFilm.middle));
            try std.testing.expect(@abs(d - TestFilm.radius) < 12);
        }
        const done = try heal.apply(gpa, pixels, TestFilm.w, s);
        defer done.deinit(gpa);
        try std.testing.expect(done.found);
        try std.testing.expectApproxEqAbs(0, TestFilm.left(pixels, clean, 0, 150), 0.02);
        try std.testing.expectApproxEqAbs(0, TestFilm.left(pixels, clean, 150, 162), 0.03);
        try std.testing.expectApproxEqAbs(0, TestFilm.left(pixels, clean, 190, 230), 0.005);
        // Nothing is moved or smoothed: every pixel only gets lighter or darker, and
        // away from the edge by no more than the step.
        for (pixels, marked, 0..) |p, m, i| {
            const d = masks.length(masks.sub(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) }, TestFilm.middle));
            if (@abs(d - TestFilm.radius) > 30) try std.testing.expect(@abs(@log2(@as(f32, p) / @as(f32, m)) + step / 2) < @abs(step));
        }
        done.undo(pixels, TestFilm.w);
        try std.testing.expectEqualSlices(f16, marked, pixels);
    };
}

test "smudges along the edge go as well" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const clean = try TestFilm.make(gpa, TestFilm.stripes, 0);
    defer gpa.free(clean);
    const pixels = try TestFilm.make(gpa, TestFilm.stripes, 0.13);
    defer gpa.free(pixels);
    // At both sides, each inside a stripe. Right where two stripes meet, too little
    // is known of how light it should be.
    const places = [_]Vec{ .{ .x = 340 + 167, .y = 316 }, .{ .x = 340 - 167, .y = 311 } };
    for (pixels, 0..) |*p, i| for (places) |q| {
        const d = masks.length(masks.sub(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) }, q));
        p.* = @floatCast(@as(f32, p.*) * @exp2(-0.12 * @exp(-d * d / 50)));
    };
    const s = (try find(gpa, arena.allocator(), pixels, TestFilm.w, .{ .x = 345, .y = 305 }, 176)).patch;
    (try heal.apply(gpa, pixels, TestFilm.w, s)).deinit(gpa);
    for (places) |q| {
        var left: f32 = 0;
        var n: f32 = 0;
        for (pixels, clean, 0..) |p, c, i| {
            if (masks.length(masks.sub(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) }, q)) > 5) continue;
            left += @log2(@as(f32, p) / @as(f32, c));
            n += 1;
        }
        try std.testing.expect(@abs(left / n) < 0.05);
    }
}

test "where there is no patch, none is found" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    inline for (.{ TestFilm.stripes, TestFilm.sky }) |picture| {
        const pixels = try TestFilm.make(gpa, picture, 0);
        defer gpa.free(pixels);
        for ([_]f32{ 40, 100, 180 }) |r| try std.testing.expectEqual(Found.none, try find(gpa, arena.allocator(), pixels, TestFilm.w, TestFilm.middle, r));
    }
}

test "what is nearly opaque is left alone" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const pixels = try TestFilm.make(gpa, TestFilm.sky, -2);
    defer gpa.free(pixels);
    try std.testing.expectEqual(Found.too_strong, try find(gpa, arena.allocator(), pixels, TestFilm.w, TestFilm.middle, 175));
}

test "a rectangle at any angle is taken away, and the stripes stay" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    inline for (.{ TestFilm.stripes, TestFilm.sky }) |picture| for ([_]f32{ 0.5, 1.3, 3.5 }) |angle| {
        const clean = try TestFilm.make(gpa, picture, 0);
        defer gpa.free(clean);
        const box: Box = .{ .middle = .{ .x = 345, .y = 300 }, .along = .{ .x = @cos(angle), .y = @sin(angle) }, .half = .{ 190, 110 } };
        const shape: Shape = .{ .box = .{ .box = box, .off = @splat(@splat(0)) } };
        const pixels = try gpa.dupe(f16, clean);
        defer gpa.free(pixels);
        for (pixels, 0..) |*p, i| {
            const off = shape.outwards(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) });
            p.* = @floatCast(@as(f32, p.*) * @exp2(0.13 * share(off / 2)));
        }
        const marked = try gpa.dupe(f16, pixels);
        defer gpa.free(marked);
        // Drawn the other way round, and not quite along the side.
        const q = box.corners();
        const drawn: Box = .through(.{ .x = q[1].x + 6, .y = q[1].y - 5 }, .{ .x = q[0].x + 4, .y = q[0].y + 6 }, .{ .x = q[3].x - 7, .y = q[3].y + 3 });
        const s = (try findBox(gpa, arena.allocator(), pixels, TestFilm.w, drawn, 15)).patch;
        for (s.points.xy) |p| try std.testing.expect(@abs(shape.outwards(masks.vec(p))) < 9);
        const done = try heal.apply(gpa, pixels, TestFilm.w, s);
        defer done.deinit(gpa);
        try std.testing.expect(done.found);
        var sums: [2]f32 = @splat(0);
        var counts: [2]f32 = @splat(0);
        for (pixels, clean, 0..) |p, c, i| {
            const off = shape.outwards(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) });
            if (@abs(off) < 14) continue;
            const k: usize = if (off < 0) 0 else 1;
            sums[k] += @log2(@as(f32, p) / @as(f32, c));
            counts[k] += 1;
        }
        try std.testing.expectApproxEqAbs(0, sums[0] / counts[0], 0.02);
        try std.testing.expectApproxEqAbs(0, sums[1] / counts[1], 0.002);
        done.undo(pixels, TestFilm.w);
        try std.testing.expectEqualSlices(f16, marked, pixels);
    };
}

test "a rectangle where there is none, or a solid one, is left alone" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const box: Box = .{ .middle = TestFilm.middle, .along = .{ .x = 0.8, .y = 0.6 }, .half = .{ 170, 120 } };
    const shape: Shape = .{ .box = .{ .box = box, .off = @splat(@splat(0)) } };
    inline for (.{ TestFilm.stripes, TestFilm.sky }) |picture| {
        const pixels = try TestFilm.make(gpa, picture, 0);
        defer gpa.free(pixels);
        try std.testing.expectEqual(Found.none, try findBox(gpa, arena.allocator(), pixels, TestFilm.w, box, 20));
        for (pixels, 0..) |*p, i| {
            const off = shape.outwards(.{ .x = @floatFromInt(i % TestFilm.w), .y = @floatFromInt(i / TestFilm.w) });
            p.* = @floatCast(@as(f32, p.*) * @exp2(-2.5 * share(off / 2)));
        }
        try std.testing.expectEqual(Found.too_strong, try findBox(gpa, arena.allocator(), pixels, TestFilm.w, box, 20));
    }
}

test "damaged values do no harm" {
    const gpa = std.testing.allocator;
    const pixels = try TestFilm.make(gpa, TestFilm.sky, 0.1);
    defer gpa.free(pixels);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const nan = std.math.nan(f32);
    for ([_]f32{ -1, 0, 1, 1e9, nan }) |r| try std.testing.expectEqual(Found.none, try find(gpa, arena.allocator(), pixels, TestFilm.w, TestFilm.middle, r));
    // Hardly any of it is in the picture.
    _ = try find(gpa, arena.allocator(), pixels, TestFilm.w, .{ .x = -300, .y = 0 }, 310);
    for ([_]Box{
        .{ .middle = .{ .x = nan, .y = 0 }, .along = .{ .x = 1, .y = 0 }, .half = .{ 100, 100 } },
        .{ .middle = .{ .x = 300, .y = 300 }, .along = .{ .x = 1, .y = 0 }, .half = .{ 100, 3 } },
        .{ .middle = .{ .x = 300, .y = 300 }, .along = .{ .x = 1, .y = 0 }, .half = .{ 1e9, 100 } },
        .through(.{ .x = 5, .y = 5 }, .{ .x = 5, .y = 5 }, .{ .x = 5, .y = 5 }),
    }) |b| try std.testing.expectEqual(Found.none, try findBox(gpa, arena.allocator(), pixels, TestFilm.w, b, 20));
    // Only a corner of it is in the picture.
    _ = try findBox(gpa, arena.allocator(), pixels, TestFilm.w, .{ .middle = .{ .x = -100, .y = -100 }, .along = .{ .x = 0.6, .y = 0.8 }, .half = .{ 200, 200 } }, 20);
    const big = std.math.maxInt(i32);
    var wild: [4 * side_points][2]i32 = @splat(.{ big, -big });
    wild[side_points] = .{ -big, 5 };
    var odd: [12][2]i32 = @splat(.{ big, -big });
    @memset(odd[6..], .{ -big, 5 });
    var spread: [12][2]i32 = @splat(.{ 300, 300 });
    for (spread[1..], 0..) |*p, i| p.* = .{ 300 + 900 * @as(i32, @intCast(i % 2)), 100 };
    for ([_]heal.Spot{
        .{ .kind = .patch },
        .{ .kind = .patch, .points = .{ .xy = &.{.{ 10, 10 }} } },
        .{ .kind = .patch, .points = .{ .xy = &odd } },
        .{ .kind = .patch, .radius = 1e9, .points = .{ .xy = &spread } },
        .{ .kind = .patch, .radius = -1, .points = .{ .xy = &spread } },
        .{ .kind = .rectangle },
        .{ .kind = .rectangle, .points = .{ .xy = &spread } },
        .{ .kind = .rectangle, .points = .{ .xy = &wild } },
    }) |s| (try heal.apply(gpa, pixels, TestFilm.w, s)).deinit(gpa);
    for (pixels) |p| try std.testing.expect(std.math.isFinite(p));
}
