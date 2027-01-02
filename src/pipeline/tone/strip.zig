//! A test strip, as made under an enlarger: the picture in bands, each a step
//! of exposure or a grade of paper from the last. Only for looking; nothing of
//! it is saved.
//!
//! A step of exposure moves every tone along the same curve, so a band only
//! needs the light shifted before the tone table, and masks stay right. A
//! grade changes the curve itself, so those bands have tone tables of their own.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const tone = @import("tone.zig");

/// The most bands there can be. FC_BANDS in platform.h.
pub const max = 9;

/// The grades of the bands, from soft to hard.
pub const Grades = struct {
    list: [max]f32 = @splat(0),
    len: usize = 0,

    pub fn slice(g: *const Grades) []const f32 {
        return g.list[0..g.len];
    }
};

pub const Strip = struct {
    /// What differs between the bands.
    tests: Tests = .exposure,
    /// The darkest step, or the softest grade, as a share of the crop.
    from: geo.Vec = .{ .x = 0, .y = 0.92 },
    /// And the lightest, or the hardest; the bands cross the line between them.
    to: geo.Vec = .{ .x = 1, .y = 0.92 },
    steps: u8 = 7,
    /// Stops between the steps.
    step: f32 = 0.5,
    /// Grades between the steps.
    grade_step: f32 = 1,

    pub const Tests = enum { exposure, grade };
    pub const counts = [_]u8{ 5, 7, 9 };

    /// Which way the bands run: upright, side by side as under an enlarger,
    /// or level, one above the other.
    pub const Turn = enum { vertical, horizontal };

    /// The strip laid across the whole crop with bands that run `turn`,
    /// darkest on the left or at the top, labelled near the edge.
    pub fn laid(s: Strip, turn: Turn) Strip {
        var t = s;
        switch (turn) {
            .vertical => {
                t.from = .{ .x = 0, .y = 0.92 };
                t.to = .{ .x = 1, .y = 0.92 };
            },
            .horizontal => {
                t.from = .{ .x = 0.92, .y = 0 };
                t.to = .{ .x = 0.92, .y = 1 };
            },
        }
        return t;
    }

    /// Which way the bands run as they are seen: across the line.
    pub fn turned(s: Strip, crop: geo.Rect) Turn {
        const e = s.ends(crop);
        return if (@abs(e[1].x - e[0].x) >= @abs(e[1].y - e[0].y)) .vertical else .horizontal;
    }
    pub const sizes = [_]f32{ 1.0 / 3.0, 0.5, 1 };
    pub const grade_sizes = [_]f32{ 0.5, 1 };

    // Paper has nothing between 00, which is -1, and 0.
    const whole_grades = [_]f32{ -1, 0, 1, 2, 3, 4, 5 };
    const half_grades = [_]f32{ -1, 0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5, 5 };

    fn allGrades(s: Strip) []const f32 {
        return if (s.grade_step < 1) &half_grades else &whole_grades;
    }

    /// How many bands there are: no more than there are grades.
    pub fn count(s: Strip) usize {
        return switch (s.tests) {
            .exposure => s.steps,
            .grade => @min(s.steps, s.allGrades().len),
        };
    }

    /// The grades of the bands: those around `now`, or up to the softest or
    /// the hardest if it is near there.
    pub fn grades(s: Strip, now: f32) Grades {
        const all = s.allGrades();
        const n = @min(s.steps, all.len);
        var near: usize = 0;
        for (all, 0..) |g, i| if (@abs(g - now) < @abs(all[near] - now)) {
            near = i;
        };
        const first = @min(near -| n / 2, all.len - n);
        var out: Grades = .{ .len = n };
        @memcpy(out.list[0..n], all[first..][0..n]);
        return out;
    }

    /// Stops that band `i` adds to the exposure.
    pub fn offset(s: Strip, i: usize) f32 {
        return (@as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(s.steps - 1)) / 2) * s.step;
    }

    /// The ends of the line in the unit of `crop`.
    pub fn ends(s: Strip, crop: geo.Rect) [2]geo.Vec {
        return .{ at(crop, s.from), at(crop, s.to) };
    }

    /// Which band a point is in. Must match `strip_band` in shaders.metal.
    pub fn band(s: Strip, crop: geo.Rect, p: geo.Vec) usize {
        const e = s.ends(crop);
        const d: geo.Vec = .{ .x = e[1].x - e[0].x, .y = e[1].y - e[0].y };
        const along = ((p.x - e[0].x) * d.x + (p.y - e[0].y) * d.y) / @max(1e-6, d.x * d.x + d.y * d.y);
        const n: f32 = @floatFromInt(s.count());
        return @intFromFloat(std.math.clamp(@floor(along * n), 0, n - 1));
    }

    /// Where band `i` crosses the line, for its label.
    pub fn middle(s: Strip, crop: geo.Rect, i: usize) geo.Vec {
        const e = s.ends(crop);
        return geo.Vec.lerp(e[0], e[1], (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(s.count())));
    }

    /// The share of the crop that a point is at.
    pub fn share(crop: geo.Rect, p: geo.Vec) geo.Vec {
        return .{ .x = (p.x - crop.x0) / @max(1e-6, crop.width()), .y = (p.y - crop.y0) / @max(1e-6, crop.height()) };
    }
};

fn at(crop: geo.Rect, f: geo.Vec) geo.Vec {
    return .{ .x = std.math.lerp(crop.x0, crop.x1, f.x), .y = std.math.lerp(crop.y0, crop.y1, f.y) };
}

/// What `stops` more exposure does to log2 of the light through the film,
/// before the tone table: on a negative more exposure is denser film.
pub fn shift(stops: f32, invert: bool) f32 {
    return if (invert) -stops * tone.film_gamma else stops;
}

test "a band shows what the exposure would" {
    for ([_]bool{ true, false }) |invert| {
        const p: tone.Params = .{ .invert = invert, .base = if (invert) -0.3 else 0, .range = 1.2, .contrast = 0.3, .exposure = 0.4 };
        for ([_]f32{ -1.5, -0.5, 0.5, 1 }) |stops| {
            var q = p;
            q.exposure += stops;
            for ([_]f32{ 0.02, 0.1, 0.3, 0.6 }) |t| {
                const banded = tone.apply(p, t * @exp2(shift(stops, invert)));
                try std.testing.expectApproxEqAbs(tone.apply(q, t), banded, 1e-4);
            }
        }
    }
}

test "bands from the darkest step to the lightest" {
    const s: Strip = .{ .from = .{ .x = 0, .y = 0.5 }, .to = .{ .x = 1, .y = 0.5 } };
    const crop: geo.Rect = .{ .x0 = 100, .y0 = 0, .x1 = 800, .y1 = 400 };
    try std.testing.expectEqual(@as(usize, 0), s.band(crop, .{ .x = 0, .y = 10 }));
    try std.testing.expectEqual(@as(usize, 0), s.band(crop, .{ .x = 199, .y = 10 }));
    try std.testing.expectEqual(@as(usize, 3), s.band(crop, .{ .x = 450, .y = 390 }));
    try std.testing.expectEqual(@as(usize, 6), s.band(crop, .{ .x = 2000, .y = 10 }));
    try std.testing.expectEqual(@as(f32, -1.5), s.offset(0));
    try std.testing.expectEqual(@as(f32, 0), s.offset(3));
    try std.testing.expectEqual(@as(f32, 1.5), s.offset(6));
    // Turned: the bands are across the line as it is seen, not in shares.
    const tilted: Strip = .{ .from = .{ .x = 0, .y = 0 }, .to = .{ .x = 1, .y = 1 } };
    const b = tilted.band(crop, .{ .x = 450, .y = 200 });
    try std.testing.expectEqual(@as(usize, 3), b);
}

test "bands upright or level" {
    const crop: geo.Rect = .{ .x0 = 100, .y0 = 0, .x1 = 800, .y1 = 400 };
    const upright = (Strip{}).laid(.vertical);
    try std.testing.expectEqual(Strip.Turn.vertical, upright.turned(crop));
    try std.testing.expectEqual(@as(usize, 0), upright.band(crop, .{ .x = 120, .y = 390 }));
    try std.testing.expectEqual(@as(usize, 6), upright.band(crop, .{ .x = 790, .y = 10 }));
    const level = upright.laid(.horizontal);
    try std.testing.expectEqual(Strip.Turn.horizontal, level.turned(crop));
    try std.testing.expectEqual(@as(usize, 0), level.band(crop, .{ .x = 790, .y = 10 }));
    try std.testing.expectEqual(@as(usize, 6), level.band(crop, .{ .x = 120, .y = 390 }));
    // In a tall crop a line that is longer across in shares can still be upright.
    const tall: geo.Rect = .{ .x0 = 0, .y0 = 0, .x1 = 100, .y1 = 1000 };
    const steep: Strip = .{ .from = .{ .x = 0, .y = 0 }, .to = .{ .x = 0.5, .y = 0.2 } };
    try std.testing.expectEqual(Strip.Turn.horizontal, steep.turned(tall));
}

test "grades around the one there is, as far as paper goes" {
    var s: Strip = .{ .tests = .grade, .steps = 5 };
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, 2, 3, 4 }, s.grades(2).slice());
    try std.testing.expectEqualSlices(f32, &.{ -1, 0, 1, 2, 3 }, s.grades(-1).slice());
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4, 5 }, s.grades(5).slice());
    s.grade_step = 0.5;
    try std.testing.expectEqualSlices(f32, &.{ 2.5, 3, 3.5, 4, 4.5 }, s.grades(3.5).slice());
    try std.testing.expectEqualSlices(f32, &.{ -1, 0, 0.5, 1, 1.5 }, s.grades(0).slice());
    // There are only seven whole grades, and the bands fill the strip.
    s.grade_step = 1;
    s.steps = 9;
    try std.testing.expectEqual(7, s.count());
    try std.testing.expectEqualSlices(f32, &.{ -1, 0, 1, 2, 3, 4, 5 }, s.grades(3.5).slice());
    const crop: geo.Rect = .{ .x0 = 0, .y0 = 0, .x1 = 700, .y1 = 400 };
    try std.testing.expectEqual(6, s.band(crop, .{ .x = 650, .y = 10 }));
    try std.testing.expectApproxEqAbs(650, s.middle(crop, 6).x, 1e-3);
    for (Strip.counts) |n| try std.testing.expect(n <= max);
}
