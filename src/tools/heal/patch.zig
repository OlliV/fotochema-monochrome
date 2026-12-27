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
const median = heal.median;
const masks = @import("../masks/masks.zig");
const parallel = @import("../../parallel.zig");
const Vec = @import("../frame/geometry.zig").Vec;

/// How many points an outline is saved as, not counting its middle.
const outline_points = 96;
/// Smallest and largest circle that can be drawn.
const smallest = 24;
const largest = 3000;
/// How many points each side of a rectangle is saved as, the first being a corner.
const side_points = 16;
/// Rows a side is laid out for beyond its corners.
const beyond = 20;
/// How far around the drawn circle to look, as a share of its radius.
const nearest = 0.5;
const farthest = 1.55;
/// Film this dense, in stops, or the holder, has nothing to tell.
const opaque_film = -9;
/// Directions the step is measured in on its own.
const sectors = 48;
/// The share of the edge that has to show the step, from -1 to 1, and the smallest
/// step. Patches that can be seen get 0.3 or more, even over stripes; most places
/// without one stay below, though not all.
const clear = 0.29;
const faintest = 0.035;
/// The same for a side of a rectangle on its own, and for all that pass that.
const side_clear = 0.3;
const sides_clear = 0.42;
/// Stops from which on there is hardly a picture left inside to even out.
const strongest = 0.8;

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

    fn narrow(b: Box) f32 {
        return @min(b.half[0], b.half[1]);
    }
    /// About the radius of a circle as large.
    fn size(b: Box) f32 {
        return @sqrt(b.half[0] * b.half[1]);
    }
    fn isUsable(b: Box) bool {
        return b.narrow() >= smallest and @max(b.half[0], b.half[1]) <= 2 * largest and
            std.math.isFinite(b.middle.x) and std.math.isFinite(b.middle.y) and @abs(masks.length(b.along) - 1) < 0.01;
    }
    /// The way side `i` goes. Each starts where the one before it ends.
    fn way(b: Box, i: usize) Vec {
        const d = b.along;
        return switch (i % 4) {
            0 => d,
            1 => .{ .x = -d.y, .y = d.x },
            2 => .{ .x = -d.x, .y = -d.y },
            else => .{ .x = d.y, .y = -d.x },
        };
    }
    fn outward(b: Box, i: usize) Vec {
        const d = b.way(i);
        return .{ .x = d.y, .y = -d.x };
    }
    /// A place on side `i`, `part` of the way along it and `off` outwards.
    fn on(b: Box, i: usize, part: f32, off: f32) Vec {
        const d = b.way(i);
        const n = b.outward(i);
        const s = (2 * part - 1) * b.half[i % 2];
        const o = b.half[(i + 1) % 2] + off;
        return .{ .x = b.middle.x + s * d.x + o * n.x, .y = b.middle.y + s * d.y + o * n.y };
    }
    /// From the middle, where the sides are 1 away.
    fn within(b: Box, p: Vec) Vec {
        const d = masks.sub(p, b.middle);
        return .{ .x = masks.dot(d, b.way(0)) / b.half[0], .y = masks.dot(d, b.way(1)) / b.half[1] };
    }
};

/// What is inside an outline that was saved.
const Shape = union(enum) {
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
    fn outwards(s: *const Shape, p: Vec) f32 {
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
    fn within(s: *const Shape, p: Vec) Vec {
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
    fn normal(s: *const Shape, p: Vec) Vec {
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
    fn center(s: *const Shape) Vec {
        return switch (s.*) {
            .ring => |r| r.middle,
            .box => |b| b.box.middle,
        };
    }
    fn size(s: *const Shape) f32 {
        return switch (s.*) {
            .ring => |r| r.radius,
            .box => |b| b.box.size(),
        };
    }
    /// From the middle to the farthest place on the outline.
    fn longest(s: *const Shape) f32 {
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
    fn rim(s: *const Shape) f32 {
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

fn whole(p: Vec) [2]i32 {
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

/// Radius, how far its middle is off, and how oval it is, in cells.
const Oval = [5]f32;

/// What is compared: `wide` cells on each side, `gap` cells off the edge.
const Bands = struct { gap: usize, wide: usize };

const Fit = struct {
    /// How much smaller the differences get by taking the step away.
    gain: f32 = 0,
    step: f32 = 0,
    /// The same as a share of the most possible.
    clear: f32 = 0,
};

/// How much smaller the differences across an edge get by each of many steps. Those
/// much larger than the step can't add much to that, nor take much away, as they are
/// part of the picture.
const Tally = struct {
    /// Steps from 0.02 to 0.6 stops, both ways.
    const steps = 60;

    gains: [steps]f32 = @splat(0),
    all: f32 = 0,
    tried: f32 = 0,

    fn best(t: *const Tally) Fit {
        if (t.tried == 0) return .{};
        var top: usize = 0;
        for (t.gains, 0..) |g, k| if (g > t.gains[top]) {
            top = k;
        };
        const step = stepOf(top);
        // Half of it may be outside the picture, but not nearly all.
        const known = t.all > 0.05 * t.tried;
        return .{ .gain = t.gains[top] / t.tried, .step = step, .clear = if (known) t.gains[top] / (@abs(step) * t.all) else 0 };
    }
    /// Gain by the step closest to this.
    fn of(t: *const Tally, step: f32) f32 {
        const k = std.math.clamp(@round(@abs(step) / 0.02), 1, steps / 2);
        return t.gains[2 * (@as(usize, @intFromFloat(k)) - 1) + @intFromBool(step < 0)];
    }
    fn stepOf(k: usize) f32 {
        const v = 0.02 * @as(f32, @floatFromInt(k / 2 + 1));
        return if (k % 2 == 0) v else -v;
    }
};

const Trying = struct {
    film: *const Film,
    ovals: []const Oval,
    fits: []Fit,

    fn run(t: Trying, from: usize, to: usize) void {
        for (t.ovals[from..to], t.fits[from..to]) |o, *f| f.* = t.film.fitting(o, .{ .gap = 4, .wide = 20 }, 8);
    }
};

/// What the patch adds: a level, and waves around the edge, which fade towards the
/// middle the sooner the shorter they are, as a stretched skin would.
const Added = struct {
    const waves = 5;
    const count = 1 + 2 * waves;

    /// The level, then a pair for each wave.
    k: [count]f32 = @splat(0),

    /// `d` is from the middle, 1 at the edge.
    fn parts(d: Vec) [count]f32 {
        var out: [count]f32 = undefined;
        out[0] = 1;
        var q = d;
        for (0..waves) |i| {
            out[1 + 2 * i] = q.x;
            out[2 + 2 * i] = q.y;
            q = .{ .x = q.x * d.x - q.y * d.y, .y = q.x * d.y + q.y * d.x };
        }
        return out;
    }
    /// The step never changes its direction.
    fn at(a: Added, d: Vec) f32 {
        const v = a.sum(parts(d));
        return if (a.k[0] < 0) @min(0, v) else @max(0, v);
    }
    fn sum(a: Added, p: [count]f32) f32 {
        var v: f32 = 0;
        for (a.k, p) |k, x| v += k * x;
        return v;
    }
};

const Scan = struct {
    pixels: []const f16,
    w: usize,
    h: usize,

    fn at(s: Scan, p: Vec) f32 {
        if (!(p.x >= 0 and p.y >= 0 and p.x < @as(f32, @floatFromInt(s.w)) and p.y < @as(f32, @floatFromInt(s.h)))) return 2 * opaque_film;
        return @log2(@max(1e-4, @as(f32, s.pixels[@as(usize, @intFromFloat(p.y)) * s.w + @as(usize, @intFromFloat(p.x))])));
    }
};

/// A ring of film around the edge, laid out straight: a row for each direction, and
/// a column for each distance from the middle. In stops.
const Film = struct {
    /// Pixels per column, and per row at the radius that was drawn.
    cell: f32,
    /// Distance of the first column from the middle, in pixels.
    first: f32,
    turns: usize,
    n: usize,
    light: []f32,
    /// How many rows the lines of the picture move by for each column.
    lean: []f32,
    /// How much a place counts: less where the picture changes across the edge in
    /// a way that following its lines doesn't explain.
    trust: []f32,
    /// Where the rows start, and which way they go.
    from: union(enum) {
        /// All around this.
        middle: Vec,
        /// One after the other along a side.
        side: struct { start: Vec, way: Vec, out: Vec, within: [2]Vec },
    },
    /// Rows at both ends of a side that are too close to a corner to compare.
    ends: usize = 0,

    /// Around a circle. The columns start at a distance from its middle.
    fn init(arena: std.mem.Allocator, scan: Scan, middle: Vec, radius: f32) !Film {
        const cell = @max(1, radius / 200);
        return lay(arena, scan, .{
            .cell = cell,
            .first = nearest * radius,
            .turns = @intFromFloat(@round(std.math.tau * radius / cell)),
            .n = @intFromFloat((farthest - nearest) * radius / cell),
            .light = undefined,
            .lean = undefined,
            .trust = undefined,
            .from = .{ .middle = middle },
        });
    }

    /// Along side `i` of a rectangle, whose corners may be `slack` off, as a share of
    /// its narrow half. The columns start inside it, at a negative distance.
    fn initSide(arena: std.mem.Allocator, scan: Scan, b: Box, i: usize, slack: f32) !Film {
        const cell = @max(1, @min(b.size() / 200, b.narrow() / 60));
        const deep = 0.6 * b.narrow();
        const way = b.way(i);
        const corner = b.on(i, 0, 0);
        const rows: usize = @intFromFloat(@round(2 * b.half[i % 2] / cell));
        const near = @min(14, @as(f32, @floatFromInt(rows)) / 8) + slack * b.narrow() / cell;
        return lay(arena, scan, .{
            .cell = cell,
            .first = -deep,
            .turns = rows + 2 * beyond,
            .n = @intFromFloat(2 * deep / cell),
            .light = undefined,
            .lean = undefined,
            .trust = undefined,
            .from = .{ .side = .{
                .start = .{ .x = corner.x - beyond * cell * way.x, .y = corner.y - beyond * cell * way.y },
                .way = way,
                .out = b.outward(i),
                .within = .{ b.within(corner), b.within(b.on(i, 1, 0)) },
            } },
            .ends = beyond + @as(usize, @intFromFloat(near)),
        });
    }

    fn lay(arena: std.mem.Allocator, scan: Scan, plan: Film) !Film {
        const turns = plan.turns;
        const n = plan.n;
        const f: Film = .{
            .cell = plan.cell,
            .first = plan.first,
            .turns = turns,
            .n = n,
            .from = plan.from,
            .ends = plan.ends,
            .light = try arena.alloc(f32, turns * n),
            .lean = try arena.alloc(f32, turns * n),
            .trust = try arena.alloc(f32, turns * n),
        };
        parallel.rows(turns, Laying{ .film = &f, .scan = scan }, Laying.run);

        // How it changes along the edge and across it, without most of the grain.
        const smooth = try arena.alloc(f32, turns * n);
        for (smooth, f.light) |*o, v| o.* = @max(opaque_film, v);
        try f.blur(arena, smooth, 2);
        const along2 = try arena.alloc(f32, turns * n);
        const both = try arena.alloc(f32, turns * n);
        const across2 = try arena.alloc(f32, turns * n);
        for (0..turns) |t| for (0..n) |m| {
            const lo = m -| 1;
            const hi = @min(n - 1, m + 1);
            const along = (smooth[f.beside(t, 1) * n + m] - smooth[f.beside(t, -1) * n + m]) / 2;
            const across = (smooth[t * n + hi] - smooth[t * n + lo]) / @as(f32, @floatFromInt(hi - lo));
            const i = t * n + m;
            along2[i] = along * along;
            both[i] = along * across;
            across2[i] = across * across;
        };
        for ([_][]f32{ along2, both, across2 }) |v| try f.blur(arena, v, 8);

        // An edge of the patch changes nothing along it, so it has no part in
        // `lean`. What grain has makes that smaller, down to straight across.
        const noise = try f.grain(arena);
        const from_grain = 0.012 * noise * noise + 1e-9;
        const usual = 0.015; // stops per cell; the edge itself changes by as much
        for (f.lean, f.trust, along2, both, across2) |*lean, *trust, a, b, c| {
            lean.* = std.math.clamp(-b / (a + 4 * from_grain), -4, 4);
            const rest = @max(0, c - b * b / (a + from_grain));
            trust.* = 1 / (1 + rest / (usual * usual));
        }
        return f;
    }

    const Laying = struct {
        film: *const Film,
        scan: Scan,

        fn run(l: Laying, from: usize, to: usize) void {
            const f = l.film;
            const parts: usize = @intFromFloat(@ceil(f.cell));
            const part = 1 / @as(f32, @floatFromInt(parts));
            for (from..to) |t| {
                const row = f.light[t * f.n ..][0..f.n];
                @memset(row, 0);
                for (0..parts) |j| {
                    const along = @as(f32, @floatFromInt(t)) + (@as(f32, @floatFromInt(j)) + 0.5) * part;
                    const angle = along / @as(f32, @floatFromInt(f.turns)) * std.math.tau;
                    const start: Vec, const d: Vec = switch (f.from) {
                        .middle => |q| .{ q, .{ .x = @cos(angle), .y = @sin(angle) } },
                        .side => |s| .{ .{ .x = s.start.x + along * f.cell * s.way.x, .y = s.start.y + along * f.cell * s.way.y }, s.out },
                    };
                    for (row, 0..) |*o, m| for (0..parts) |i| {
                        const r = f.first + (@as(f32, @floatFromInt(m)) + (@as(f32, @floatFromInt(i)) + 0.5) * part) * f.cell;
                        // The middle of a pixel is at a whole number.
                        o.* += l.scan.at(.{ .x = start.x + r * d.x + 0.5, .y = start.y + r * d.y + 0.5 }) * part * part;
                    };
                }
            }
        }
    };

    fn isClosed(f: *const Film) bool {
        return f.from == .middle;
    }
    /// A row further on: around, or up to the last one along a side.
    fn beside(f: *const Film, t: usize, by: isize) usize {
        const at = @as(isize, @intCast(t)) + by;
        const n: isize = @intCast(f.turns);
        return @intCast(if (f.isClosed()) @mod(at, n) else std.math.clamp(at, 0, n - 1));
    }
    /// How far along its side a row is, 0 to 1 between the corners.
    fn partOf(f: *const Film, t: usize) f32 {
        return (@as(f32, @floatFromInt(t)) + 0.5 - beyond) / @as(f32, @floatFromInt(f.turns - 2 * beyond));
    }

    /// Of a cell from those beside it, as far as they differ by grain.
    fn grain(f: *const Film, arena: std.mem.Allocator) !f32 {
        const work = try arena.alloc(f32, f.turns * f.n);
        var count: usize = 0;
        for (0..f.turns) |t| for (0..f.n) |m| {
            const v = f.light[t * f.n + m];
            if (v < opaque_film) continue;
            work[count] = @abs(v - (f.light[f.beside(t, 1) * f.n + m] + f.light[f.beside(t, -1) * f.n + m]) / 2);
            count += 1;
        };
        return 1.48 / @sqrt(1.5) * median(work[0..count]);
    }

    /// Mean of a square, twice.
    fn blur(f: *const Film, arena: std.mem.Allocator, v: []f32, reach: usize) !void {
        const n = f.n;
        const other = try arena.alloc(f32, v.len);
        for (0..2) |_| {
            for (0..n) |m| {
                var sum: f64 = 0;
                const by: isize = @intCast(reach);
                for (0..2 * reach + 1) |k| sum += v[f.beside(k, -by) * n + m];
                for (0..f.turns) |t| {
                    other[t * n + m] = @floatCast(sum / @as(f64, @floatFromInt(2 * reach + 1)));
                    sum += @as(f64, v[f.beside(t, by + 1) * n + m]) - v[f.beside(t, -by) * n + m];
                }
            }
            for (0..f.turns) |t| {
                const row = other[t * n ..][0..n];
                var sum: f64 = 0;
                var count: f64 = 0;
                for (row[0..@min(n, reach)]) |x| {
                    sum += x;
                    count += 1;
                }
                for (v[t * n ..][0..n], 0..) |*o, m| {
                    if (m + reach < n) {
                        sum += row[m + reach];
                        count += 1;
                    }
                    if (m > reach) {
                        sum -= row[m - reach - 1];
                        count -= 1;
                    }
                    o.* = @floatCast(sum / count);
                }
            }
        }
    }

    fn turn(f: *const Film, t: usize) f32 {
        return (@as(f32, @floatFromInt(t)) + 0.5) / @as(f32, @floatFromInt(f.turns));
    }

    /// The column of the edge. For a side, `o` is where its middle is, and by how
    /// much it changes with each row.
    fn edge(f: *const Film, o: Oval, t: usize) f32 {
        if (!f.isClosed()) return o[0] + o[1] * (@as(f32, @floatFromInt(t)) + 0.5 - @as(f32, @floatFromInt(f.turns)) / 2);
        const angle = f.turn(t) * std.math.tau;
        const x = @cos(angle);
        const y = @sin(angle);
        return o[0] + o[1] * x + o[2] * y + o[3] * (x * x - y * y) + o[4] * 2 * x * y;
    }

    /// Mean of the columns from `from` to `to`, counted from the edge, along the
    /// lines of the picture. Null if that is not all on the ring.
    fn band(f: *const Film, t: usize, at: f32, from: i32, to: i32) ?f32 {
        const last: f32 = @floatFromInt(f.n);
        const a = @round(at + @as(f32, @floatFromInt(from)));
        const b = @round(at + @as(f32, @floatFromInt(to)));
        if (!(a >= 0 and b <= last and b > a and at >= 0 and at < last - 0.5)) return null;
        const lean = f.lean[t * f.n + @as(usize, @intFromFloat(@round(at)))];
        const all: f32 = @floatFromInt(f.turns);
        var sum: f32 = 0;
        for (@intFromFloat(a)..@intFromFloat(b)) |m| {
            // Far round a small circle, but never more than once.
            const off = std.math.clamp(lean * (@as(f32, @floatFromInt(m)) + 0.5 - at), -all / 4, all / 4);
            const to_row = @as(f32, @floatFromInt(t)) + (if (f.isClosed()) all else 0) + off;
            // Round a corner is something else.
            if (!f.isClosed() and !(to_row >= beyond and to_row < all - beyond - 1)) return null;
            const i: usize = @intFromFloat(to_row);
            sum += std.math.lerp(f.light[i % f.turns * f.n + m], f.light[(i + 1) % f.turns * f.n + m], to_row - @floor(to_row));
        }
        return sum / (b - a);
    }

    /// Whether nearly everywhere around, the film well inside differs so much from
    /// that well outside that it can't be the picture, nor be evened out.
    fn isOpaque(f: *const Film, radius: f32) bool {
        var o: Opaque = .{};
        f.countOpaque(0.52 * radius, 0.72 * radius, 1.3 * radius, 1.5 * radius, &o);
        return o.isMost();
    }
    const Opaque = struct {
        rows: usize = 0,
        known: usize = 0,
        lighter: usize = 0,
        denser: usize = 0,

        fn isMost(o: Opaque) bool {
            return 4 * o.known > o.rows and 10 * @max(o.lighter, o.denser) > 9 * o.known;
        }
    };
    /// Compares the film between two distances with that between two others.
    fn countOpaque(f: *const Film, in0: f32, in1: f32, out0: f32, out1: f32, o: *Opaque) void {
        var at: [4]usize = undefined;
        for (&at, [_]f32{ in0, in1, out0, out1 }) |*v, r| v.* = @intFromFloat(std.math.clamp((r - f.first) / f.cell, 0, @as(f32, @floatFromInt(f.n))));
        for (f.ends..@max(f.ends, f.turns -| f.ends)) |t| {
            o.rows += 1;
            const cells = f.light[t * f.n ..][0..f.n];
            const in = mean(cells[at[0]..at[1]]);
            const out = mean(cells[at[2]..at[3]]);
            // Dense film inside is just what this looks for.
            if (out < opaque_film) continue;
            o.known += 1;
            o.lighter += @intFromBool(in - out > strongest);
            o.denser += @intFromBool(out - in > strongest);
        }
    }

    const Jump = struct { by: f32, trust: f32 };

    /// How much lighter it is just inside than just outside.
    fn jump(f: *const Film, t: usize, at: f32, bands: Bands) ?Jump {
        if (t < f.ends or t + f.ends >= f.turns) return null;
        const gap: i32 = @intCast(bands.gap);
        // A small patch has no room for wide ones.
        const wide: i32 = @intCast(@max(3, @min(bands.wide, f.n / 6)));
        const in = f.band(t, at, -gap - wide, -gap) orelse return null;
        const out = f.band(t, at, gap, gap + wide) orelse return null;
        if (in < opaque_film or out < opaque_film) return null;
        return .{ .by = in - out, .trust = f.trust[t * f.n + @as(usize, @intFromFloat(@round(at)))] };
    }

    /// How well a single step all along an outline explains the differences
    /// across it.
    fn fitting(f: *const Film, o: Oval, bands: Bands, every: usize) Fit {
        var t: Tally = .{};
        f.tally(o, bands, every, &t);
        return t.best();
    }
    /// Pictures are full of straight lines, though seldom of arcs. A jump many times
    /// the step is one of those, and says nothing about a side.
    fn likely(times: f32) f32 {
        return std.math.clamp(2 - @abs(times - 1) / 1.5, 0, 1);
    }
    fn tally(f: *const Film, o: Oval, bands: Bands, every: usize, to: *Tally) void {
        const straight = !f.isClosed();
        var t = f.ends;
        while (t + f.ends < f.turns) : (t += every) {
            to.tried += 1;
            const j = f.jump(t, f.edge(o, t), bands) orelse continue;
            to.all += j.trust;
            for (&to.gains, 0..) |*g, k| g.* += j.trust * (@abs(j.by) - @abs(j.by - Tally.stepOf(k))) * (if (straight) likely(j.by / Tally.stepOf(k)) else 1);
        }
    }

    /// The outline for each row: the oval, moved a few cells to where the edge is.
    fn follow(f: *const Film, arena: std.mem.Allocator, o: Oval, step: f32) ![]f32 {
        const reach = 8;
        const w = 2 * reach + 1;
        const every = 4;
        const n = f.turns / every;
        const gains = try arena.alloc([w]f32, n);
        for (gains, 0..) |*own, i| for (own, 0..) |*g, k| {
            const off = @as(f32, @floatFromInt(k)) - reach;
            g.* = -0.004 * off * off;
            for (0..every) |j| {
                const t = i * every + j;
                const v = f.jump(t, f.edge(o, t) + off, .{ .gap = 1, .wide = 7 }) orelse continue;
                g.* += v.trust * (@abs(v.by) - @abs(v.by - step)) / @abs(step) / every;
            }
        };
        // The best way around. Twice, so that the middle of it is a closed line.
        const length = if (f.isClosed()) 2 * n else n;
        const best = try arena.alloc([w]f32, length);
        const from = try arena.alloc([w]usize, length);
        for (best, from, 0..) |*own, *back, i| for (own, back, 0..) |*b, *way, k| {
            b.* = gains[i % n][k];
            way.* = k;
            if (i == 0) continue;
            var top = -std.math.inf(f32);
            for ([_]usize{ k, k -| 1, @min(w - 1, k + 1) }) |q| {
                const v = best[i - 1][q] - @as(f32, if (q == k) 0 else 0.5);
                if (v > top) {
                    top = v;
                    way.* = q;
                }
            }
            b.* += top;
        };
        var k: usize = 0;
        for (best[length - 1], 0..) |b, i| if (b > best[length - 1][k]) {
            k = i;
        };
        const offs = try arena.alloc(f32, n);
        const skipped = (length - n) / 2;
        var i = length;
        while (i > 0) {
            i -= 1;
            if (i >= skipped and i < skipped + n) offs[i % n] = @as(f32, @floatFromInt(k)) - reach;
            k = from[i][k];
        }
        const line = try arena.alloc(f32, f.turns);
        for (line, 0..) |*v, t| {
            var sum: f32 = 0;
            var weight: f32 = 0;
            for (0..25) |j| {
                const d = @as(f32, @floatFromInt(j)) - 12;
                const g = @exp(-d * d / 32);
                const at = @min(n - 1, t / every);
                sum += g * offs[if (f.isClosed()) (at + 12 * n + j - 12) % n else @min(n - 1, (at + j) -| 12)];
                weight += g;
            }
            v.* = f.edge(o, t) + sum / weight;
        }
        return line;
    }

    /// How gradual the edge is, in cells, as `share` counts it.
    fn softness(arena: std.mem.Allocator, films: []const Film, lines: []const []const f32) !f32 {
        const reach = 12;
        var rows: usize = 0;
        for (films) |f| rows += f.turns;
        const work = try arena.alloc(f32, rows);
        var profile: [2 * reach]f32 = undefined;
        for (&profile, 0..) |*o, i| {
            const d = @as(i32, @intCast(i)) - reach;
            var n: usize = 0;
            for (films, lines) |*f, line| for (line, 0..) |at, t| {
                const j = f.jump(t, at, .{ .gap = 3, .wide = 12 }) orelse continue;
                if (j.trust < 0.5) continue;
                const out = f.band(t, at, 6, reach) orelse continue;
                const in = f.band(t, at, -reach, -6) orelse continue;
                work[n] = (f.band(t, at, d, d + 1) orelse continue) - (in + out) / 2;
                n += 1;
            };
            o.* = median(work[0..n]);
        }
        var best: f32 = 1;
        var least = std.math.inf(f32);
        var soft: f32 = 0.3;
        while (soft < 8) : (soft *= 1.2) {
            var mm: f32 = 0;
            var mv: f32 = 0;
            var vv: f32 = 0;
            for (profile, 0..) |v, i| {
                const m = share((@as(f32, @floatFromInt(i)) + 0.5 - reach) / soft) - 0.5;
                mm += m * m;
                mv += m * v;
                vv += v * v;
            }
            const left = vv - mv * mv / mm;
            if (left < least) {
                least = left;
                best = soft;
            }
        }
        return best;
    }

    /// The step along an outline, as it goes around. `soft` is in cells.
    fn measure(arena: std.mem.Allocator, films: []const Film, lines: []const []const f32, soft: f32) !?Added {
        const bands: Bands = .{ .gap = 3, .wide = 12 };
        // A soft edge reaches into what is compared, so that shows less than all of it.
        var seen: f32 = 0;
        for (0..bands.wide) |i| {
            const d = (@as(f32, @floatFromInt(bands.gap + i)) + 0.5) / soft;
            seen += (share(-d) - share(d)) / @as(f32, @floatFromInt(bands.wide));
        }
        seen = @max(0.5, seen);
        var rows: usize = 0;
        for (films) |f| rows += f.turns - 2 * f.ends;
        const work = try arena.alloc(f32, rows);
        // Rounded up for each side.
        var steps: [sectors + 4]struct { x: f32, y: f32, by: f32, weight: f32 } = undefined;
        var known: usize = 0;
        for (films, lines) |*f, line| {
            const own = f.turns - 2 * f.ends;
            const count = std.math.divCeil(usize, sectors * own, rows) catch return null;
            for (0..count) |s| {
                const from = f.ends + s * own / count;
                const to = f.ends + (s + 1) * own / count;
                var n: usize = 0;
                var weight: f32 = 0;
                for (from..to) |t| {
                    const j = f.jump(t, line[t], bands) orelse continue;
                    work[n] = j.by;
                    n += 1;
                    weight += j.trust;
                }
                // Partly outside the film: what is left is its border, not the picture.
                if (n == 0 or 5 * n < 4 * (to - from)) continue;
                const d = f.towards(@as(f32, @floatFromInt(from + to)) / 2);
                steps[known] = .{ .x = d.x, .y = d.y, .by = median(work[0..n]) / seen, .weight = weight / @as(f32, @floatFromInt(to - from)) };
                known += 1;
            }
        }
        if (known < sectors / 6) return null;

        // A few sectors may have got it wrong, and must not matter.
        var added: Added = .{};
        added.k[0] = weighted(steps[0..known]);
        if (@abs(added.k[0]) < 0.005) return null;
        const n = Added.count;
        for (0..20) |_| {
            var m: [n][n + 1]f64 = @splat(@splat(0));
            var all: f64 = 0;
            for (steps[0..known]) |s| {
                const p = Added.parts(.{ .x = s.x, .y = s.y });
                const weight = s.weight / @max(0.02, @abs(s.by - added.sum(p)));
                all += weight;
                for (0..n) |i| {
                    for (0..n) |j| m[i][j] += weight * p[i] * p[j];
                    m[i][n] += weight * p[i] * s.by;
                }
            }
            // No more unevenness than there is reason for, least of all in short waves.
            for (1..n) |i| {
                const wave: f64 = @floatFromInt((i + 1) / 2);
                m[i][i] += 0.03 * wave * wave * all;
            }
            for (0..n) |i| for (i + 1..n) |k| {
                const by = m[k][i] / m[i][i];
                for (i..n + 1) |j| m[k][j] -= by * m[i][j];
            };
            var i: usize = n;
            while (i > 0) {
                i -= 1;
                var v = m[i][n];
                for (i + 1..n) |j| v -= m[i][j] * added.k[j];
                added.k[i] = @floatCast(v / m[i][i]);
            }
        }
        for (added.k) |k| if (!std.math.isFinite(k)) return null;
        return added;
    }

    /// Where the edge is at a row, as `Added` wants it.
    fn towards(f: *const Film, at: f32) Vec {
        switch (f.from) {
            .middle => {
                const angle = at / @as(f32, @floatFromInt(f.turns)) * std.math.tau;
                return .{ .x = @cos(angle), .y = @sin(angle) };
            },
            .side => |s| {
                const k = (at - beyond) / @as(f32, @floatFromInt(f.turns - 2 * beyond));
                const q: Vec = .{ .x = std.math.lerp(s.within[0].x, s.within[1].x, k), .y = std.math.lerp(s.within[0].y, s.within[1].y, k) };
                const len = masks.length(q);
                return .{ .x = q.x / len, .y = q.y / len };
            },
        }
    }

    /// The middle one, counting each by its weight. Sorts them.
    fn weighted(steps: anytype) f32 {
        const Step = @TypeOf(steps[0]);
        std.mem.sortUnstable(Step, steps, {}, struct {
            fn less(_: void, a: Step, b: Step) bool {
                return a.by < b.by;
            }
        }.less);
        var all: f32 = 0;
        for (steps) |s| all += s.weight;
        var sum: f32 = 0;
        for (steps) |s| {
            sum += s.weight;
            if (2 * sum >= all) return s.by;
        }
        return 0;
    }
};

fn mean(v: []const f32) f32 {
    var sum: f32 = 0;
    for (v) |x| sum += x;
    return sum / @as(f32, @floatFromInt(@max(1, v.len)));
}

/// How much of the step there is at a distance outwards from the edge.
fn share(d: f32) f32 {
    return 1 / (1 + @exp(std.math.clamp(d, -40, 40)));
}

const Taking = struct {
    pixels: []f16,
    before: []const f16,
    w: usize,
    area: heal.Area,
    shape: Shape,
    soft: f32,
    added: Added,

    fn run(t: Taking, from: usize, to: usize) void {
        const n = t.area.width();
        for (from..to) |j| {
            const y = t.area.y0 + j;
            for (t.pixels[y * t.w + t.area.x0 ..][0..n], t.before[j * n ..][0..n], t.area.x0..) |*o, v, x| {
                const p: Vec = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
                const off = t.shape.outwards(p);
                if (off > reachOf(t.soft)) continue;
                const by = t.added.at(t.shape.within(p)) * share(off / t.soft);
                o.* = @floatCast(@as(f32, v) * @exp2(-by));
            }
        }
    }
};

/// How far from the outline anything outside it changes.
pub fn reachBeyond(s: heal.Spot) f32 {
    if (s.points.xy.len < 2) return 0;
    var radius: f32 = 0;
    // For a rectangle that is more than its size, which does no harm.
    for (s.points.xy[1..]) |p| radius = @max(radius, masks.length(masks.sub(masks.vec(p), masks.vec(s.points.xy[0]))));
    return @max(reachOf(s.radius), Rim.widthOf(radius));
}
fn reachOf(soft: f32) f32 {
    return 6 * std.math.clamp(soft, 0.5, 200);
}

/// What gathered along the edge: smudges and lines, which would still show where the
/// patch was. From each place near the edge, the lines of the picture are followed
/// both ways until they are clear of it. The film there says how light it should be;
/// what differs, without the grain, is taken away.
const Rim = struct {
    cell: f32,
    x0: f32,
    y0: f32,
    w: usize,
    h: usize,
    shape: Shape,
    /// To either side of the outline.
    width: f32,
    /// The step that was taken away. Much more than that is part of the picture.
    step: f32,
    light: []f32,
    smooth: []f32,
    /// Along the lines of the picture.
    along: []Vec,
    over: []f32,

    fn widthOf(radius: f32) f32 {
        return std.math.clamp(0.07 * radius, 6, 40);
    }

    fn even(arena: std.mem.Allocator, pixels: []f16, w: usize, area: heal.Area, shape: Shape, added: Added) !void {
        const h = pixels.len / w;
        const cell: usize = @intFromFloat(@max(2, @round(shape.size() / 250)));
        const all: heal.Area = .around(.{ .points = .{ .xy = &.{whole(shape.center())} } }, 1.4 * shape.longest() + 60, w, h);
        var r: Rim = .{
            .cell = @floatFromInt(cell),
            .x0 = @floatFromInt(all.x0),
            .y0 = @floatFromInt(all.y0),
            .w = all.width() / cell,
            .h = all.height() / cell,
            .shape = shape,
            .width = shape.rim(),
            .step = @abs(added.k[0]),
            .light = undefined,
            .smooth = undefined,
            .along = undefined,
            .over = undefined,
        };
        if (r.w < 40 or r.h < 40) return;
        const n = r.w * r.h;
        r.light = try arena.alloc(f32, n);
        for (0..r.h) |y| for (0..r.w) |x| {
            var sum: f32 = 0;
            for (0..cell) |j| for (pixels[(all.y0 + y * cell + j) * w + all.x0 + x * cell ..][0..cell]) |v| {
                sum += @log2(@max(1e-4, @as(f32, v)));
            };
            r.light[y * r.w + x] = @max(opaque_film, sum / (r.cell * r.cell));
        };
        r.smooth = try arena.dupe(f32, r.light);
        const other = try arena.alloc(f32, n);
        r.blur(r.smooth, other, 2);

        const xx = try arena.alloc(f32, n);
        const xy = try arena.alloc(f32, n);
        const yy = try arena.alloc(f32, n);
        for (0..r.h) |y| for (0..r.w) |x| {
            const i = y * r.w + x;
            const dx = (r.smooth[y * r.w + @min(r.w - 1, x + 1)] - r.smooth[y * r.w + (x -| 1)]) / 2;
            const dy = (r.smooth[@min(r.h - 1, y + 1) * r.w + x] - r.smooth[(y -| 1) * r.w + x]) / 2;
            xx[i] = dx * dx;
            xy[i] = dx * dy;
            yy[i] = dy * dy;
        };
        for ([_][]f32{ xx, xy, yy }) |v| r.blur(v, other, 8);
        // Where there are no lines to follow, go straight across the edge.
        const some = 0.004 * 0.004;
        r.along = try arena.alloc(Vec, n);
        for (r.along, 0..) |*o, i| {
            const d = shape.normal(r.place(i % r.w, i / r.w));
            const t: Vec = .{ .x = -d.y, .y = d.x };
            const a = xx[i] + some * t.x * t.x;
            const b = xy[i] + some * t.x * t.y;
            const c = yy[i] + some * t.y * t.y;
            // The direction it changes most in, turned by a quarter.
            const angle = 0.5 * std.math.atan2(2 * b, a - c);
            o.* = .{ .x = -@sin(angle), .y = @cos(angle) };
        }

        r.over = try arena.alloc(f32, n);
        parallel.rows(r.h, &r, across);
        r.blur(r.over, other, 1);

        for (area.y0..area.y1) |y| for (area.x0..area.x1) |x| {
            const p: Vec = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
            const off = @abs(r.shape.outwards(p)) / r.width;
            if (off >= 1) continue;
            const by = r.at(r.over, p) * @min(1, 2.5 * (1 - off));
            const o = &pixels[y * w + x];
            o.* = @floatCast(@as(f32, o.*) * @exp2(-by));
        };
    }

    fn place(r: *const Rim, x: usize, y: usize) Vec {
        return .{
            .x = r.x0 + (@as(f32, @floatFromInt(x)) + 0.5) * r.cell - 0.5,
            .y = r.y0 + (@as(f32, @floatFromInt(y)) + 0.5) * r.cell - 0.5,
        };
    }
    fn inside(r: *const Rim, p: Vec) bool {
        return p.x >= r.x0 and p.y >= r.y0 and p.x < r.x0 + r.cell * @as(f32, @floatFromInt(r.w)) - 1 and p.y < r.y0 + r.cell * @as(f32, @floatFromInt(r.h)) - 1;
    }
    fn at(r: *const Rim, v: []const f32, p: Vec) f32 {
        const x = std.math.clamp((p.x + 0.5 - r.x0) / r.cell - 0.5, 0, @as(f32, @floatFromInt(r.w)) - 1.001);
        const y = std.math.clamp((p.y + 0.5 - r.y0) / r.cell - 0.5, 0, @as(f32, @floatFromInt(r.h)) - 1.001);
        const i: usize = @intFromFloat(x);
        const j: usize = @intFromFloat(y);
        const fx = x - @floor(x);
        const row = v[j * r.w + i ..];
        return std.math.lerp(std.math.lerp(row[0], row[1], fx), std.math.lerp(row[r.w], row[r.w + 1], fx), y - @floor(y));
    }
    fn blur(r: *const Rim, v: []f32, other: []f32, by: usize) void {
        for (0..2) |_| {
            for (0..r.h) |y| line(v[y * r.w ..], other[y * r.w ..], 1, r.w, by);
            for (0..r.w) |x| line(other[x..], v[x..], r.w, r.h, by);
        }
    }
    fn line(from: []const f32, to: []f32, stride: usize, n: usize, by: usize) void {
        var sum: f64 = 0;
        for (0..@min(by, n)) |i| sum += from[i * stride];
        for (0..n) |i| {
            if (i + by < n) sum += from[(i + by) * stride];
            if (i > by) sum -= from[(i - by - 1) * stride];
            to[i * stride] = @floatCast(sum / @as(f64, @floatFromInt(@min(n, i + by + 1) - (i -| by))));
        }
    }

    const End = struct { light: f32, far: f32 };

    /// Light where a line comes clear of the edge, and how far that is.
    fn follow(r: *const Rim, from: Vec, sign: f32) ?End {
        const span = 24;
        var p = from;
        var way: Vec = .{ .x = 0, .y = 0 };
        var sum: f32 = 0;
        var n: f32 = 0;
        var far: f32 = 0;
        for (0..400) |step| {
            const x: usize = @intFromFloat((p.x + 0.5 - r.x0) / r.cell);
            const y: usize = @intFromFloat((p.y + 0.5 - r.y0) / r.cell);
            var d = r.along[@min(r.h - 1, y) * r.w + @min(r.w - 1, x)];
            const turned = if (step == 0) sign < 0 else masks.dot(d, way) < 0;
            if (turned) d = .{ .x = -d.x, .y = -d.y };
            way = d;
            p = .{ .x = p.x + d.x * r.cell, .y = p.y + d.y * r.cell };
            if (!r.inside(p)) break;
            if (@abs(r.shape.outwards(p)) < r.width) {
                if (n > 0) break;
                continue;
            }
            const v = r.at(r.light, p);
            if (v <= opaque_film + 0.5) break;
            if (n == 0) far = @as(f32, @floatFromInt(step + 1));
            sum += v;
            n += 1;
            if (n == span) break;
        }
        return if (n >= span / 2) .{ .light = sum / n, .far = far + n / 2 } else null;
    }

    fn across(r: *const Rim, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (r.over[y * r.w ..][0..r.w], 0..) |*o, x| {
            o.* = 0;
            const p = r.place(x, y);
            if (@abs(r.shape.outwards(p)) >= r.width + 2 * r.cell) continue;
            const a = r.follow(p, 1) orelse continue;
            const b = r.follow(p, -1) orelse continue;
            // Different things at the two ends: that line can't be trusted.
            if (@abs(a.light - b.light) > 2 * r.step) continue;
            const v = r.smooth[y * r.w + x] - std.math.lerp(a.light, b.light, a.far / (a.far + b.far));
            o.* = v * std.math.clamp(2 - @abs(v) / (1.5 * r.step), 0, 1);
        };
    }
};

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
