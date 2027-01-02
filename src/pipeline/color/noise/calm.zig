//! What HDR of film in color goes by instead of every grain: the scan with its grain
//! calmed. Only the brightening goes by it. The picture itself keeps its grain.
//!
//! What varies more than the calmest light places do is detail, such as sparks, and stays. In
//! the rest, such as sky, some of the texture that the three colors share stays too, or it
//! would no longer look like film. Most of what they don't share is colored speckle.
const std = @import("std");
const detail = @import("../../detail/detail.zig");
const parallel = @import("../../../core/parallel.zig");

pub const Calm = struct {
    /// For each place log2 of the light of the three channels without grain, and how
    /// much there is detail, 0 to 1.
    texels: [][4]f32 = &.{},
    w: usize = 0,
    h: usize = 0,
    /// Source pixels per texel.
    factor: f32 = 1,

    /// `negative` says at which end the highlights are.
    pub fn of(gpa: std.mem.Allocator, planes: [3][]const f16, src_w: usize, negative: bool) !Calm {
        var guides: [3]detail.Guide = @splat(.{});
        defer for (&guides) |*g| g.deinit(gpa);
        for (&guides, planes) |*g, plane| g.* = try .of(gpa, plane, src_w);
        const w = guides[0].w;
        const h = guides[0].h;
        const squares = try gpa.alloc(f32, w * h);
        defer gpa.free(squares);
        const rough = try gpa.alloc(f32, w * h);
        defer gpa.free(rough);
        const texels = try gpa.alloc([4]f32, w * h);
        errdefer gpa.free(texels);
        const work: Work = .{ .planes = planes, .src_w = src_w, .guides = &guides, .w = w, .h = h, .squares = squares, .rough = rough, .texels = texels };
        parallel.balanced(h, &work, Work.measure);
        parallel.balanced(h, &work, Work.spread);
        const grain = try grainOf(gpa, &guides[1], rough, negative);
        for (texels, rough, 0..) |*t, r, i| t.* = .{ guides[0].data[i], guides[1].data[i], guides[2].data[i], ramp(r / grain, 1.3, 2.2) };
        return .{ .texels = texels, .w = w, .h = h, .factor = guides[0].factor };
    }

    pub fn deinit(c: *Calm, gpa: std.mem.Allocator) void {
        gpa.free(c.texels);
        c.* = .{};
    }

    /// Between the texels, as the GPU does it, at a position in source pixels.
    pub fn sample(c: *const Calm, px: f32, py: f32) [4]f32 {
        const x = std.math.clamp(px / c.factor - 0.5, 0, @as(f32, @floatFromInt(c.w - 1)));
        const y = std.math.clamp(py / c.factor - 0.5, 0, @as(f32, @floatFromInt(c.h - 1)));
        const x0: usize = @intFromFloat(x);
        const y0: usize = @intFromFloat(y);
        const x1 = @min(x0 + 1, c.w - 1);
        const y1 = @min(y0 + 1, c.h - 1);
        const fx: @Vector(4, f32) = @splat(x - @floor(x));
        const fy: @Vector(4, f32) = @splat(y - @floor(y));
        const upper = std.math.lerp(@as(@Vector(4, f32), c.texels[y0 * c.w + x0]), @as(@Vector(4, f32), c.texels[y0 * c.w + x1]), fx);
        const lower = std.math.lerp(@as(@Vector(4, f32), c.texels[y1 * c.w + x0]), @as(@Vector(4, f32), c.texels[y1 * c.w + x1]), fx);
        return std.math.lerp(upper, lower, fy);
    }
};

/// What the light of a pixel is multiplied by to calm it. `camera` is the scan as it
/// was for `Calm.of`, and `smooth` is 0 to 1. Must match `calming` in shaders.metal.
pub fn calming(texel: [4]f32, camera: [3]f32, smooth: f32) [3]f32 {
    var off: [3]f32 = undefined;
    for (&off, camera, texel[0..3]) |*o, v, even| o.* = @log2(@max(v, 1e-7)) - even;
    const shared = (off[0] + off[1] + off[2]) / 3;
    const less = smooth * (1 - texel[3]);
    // Speckle bothers sooner than texture.
    const less_color = @min(1, 2 * smooth) * (0.85 - 0.45 * texel[3]);
    var out: [3]f32 = undefined;
    for (&out, off) |*v, o| v.* = @exp2(-shared * less - (o - shared) * less_color);
    return out;
}

const Work = struct {
    planes: [3][]const f16,
    src_w: usize,
    guides: *const [3]detail.Guide,
    w: usize,
    h: usize,
    squares: []f32,
    rough: []f32,
    texels: [][4]f32,

    /// How far the texture that the colors share is from the even picture, squared.
    fn measure(j: *const Work, first: usize, last: usize) void {
        const k: usize = @intFromFloat(j.guides[0].factor);
        const src_h = j.planes[0].len / j.src_w;
        for (first..last) |v| for (0..j.w) |u| {
            var sum: f32 = 0;
            for (0..k) |dy| for (0..k) |dx| {
                const x = @min(u * k + dx, j.src_w - 1);
                const y = @min(v * k + dy, src_h - 1);
                var all: f32 = 0;
                for (j.planes, j.guides) |plane, *g| all += @log2(@max(@as(f32, plane[y * j.src_w + x]), 1e-7)) - g.sample(.{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 });
                sum += all * all / 9;
            };
            j.squares[v * j.w + u] = sum / @as(f32, @floatFromInt(k * k));
        };
    }

    /// The root of their average over about 9 pixels each way.
    fn spread(j: *const Work, first: usize, last: usize) void {
        for (first..last) |v| for (0..j.w) |u| {
            var sum: f32 = 0;
            var n: f32 = 0;
            for (v -| 1..@min(j.h, v + 2)) |y| for (u -| 1..@min(j.w, u + 2)) |x| {
                const share = (if (x == u) @as(f32, 1) else 0.625) * (if (y == v) @as(f32, 1) else 0.625);
                sum += share * j.squares[y * j.w + x];
                n += share;
            };
            j.rough[v * j.w + u] = @sqrt(sum / n);
        };
    }
};

/// How rough the calmest places are where HDR is: among the densest film of a negative,
/// or the thinnest of a slide.
/// Without the edges, where there may be no picture.
fn grainOf(gpa: std.mem.Allocator, green: *const detail.Guide, rough: []const f32, negative: bool) !f32 {
    const least = 1e-5;
    var light: std.ArrayList(f32) = .empty;
    defer light.deinit(gpa);
    var some: std.ArrayList(f32) = .empty;
    defer some.deinit(gpa);
    const step = 4;
    for ([_]bool{ false, true }) |second| {
        const twentieth = light.items.len / 20;
        const limit = if (!second) 0 else if (negative) light.items[twentieth] + 0.3 else light.items[light.items.len - 1 - twentieth] - 0.3;
        var y = green.h / 10;
        while (y < green.h - green.h / 10) : (y += step) {
            var x = green.w / 10;
            while (x < green.w - green.w / 10) : (x += step) {
                const i = y * green.w + x;
                if (!second) try light.append(gpa, green.data[i]) else if (if (negative) green.data[i] <= limit else green.data[i] >= limit) try some.append(gpa, rough[i]);
            }
        }
        if (!second) std.mem.sort(f32, light.items, {}, std.sort.asc(f32));
    }
    std.mem.sort(f32, some.items, {}, std.sort.asc(f32));
    return @max(least, some.items[some.items.len / 10]);
}

fn ramp(x: f32, from: f32, to: f32) f32 {
    const t = std.math.clamp((x - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

test "grain is calmed, and sparks are not" {
    const gpa = std.testing.allocator;
    const w = 400;
    const h = 240;
    var planes: [3][]f16 = undefined;
    for (&planes) |*p| p.* = try gpa.alloc(f16, w * h);
    defer for (planes) |p| gpa.free(p);
    var random: std.Random.DefaultPrng = .init(3);
    const r = random.random();
    for (0..w * h) |i| {
        const shared = 0.05 * r.floatNorm(f32);
        // Thin lines of denser film on the right.
        const spark: f32 = if (i % w > 300 and (i % w + i / w) % 11 == 0) -0.8 else 0;
        for (planes) |p| p[i] = @floatCast(0.1 * @exp2(shared + 0.03 * r.floatNorm(f32) + spark));
    }
    var calm: Calm = try .of(gpa, .{ planes[0], planes[1], planes[2] }, w, true);
    defer calm.deinit(gpa);
    var before: f32 = 0;
    var after: f32 = 0;
    var kept: f32 = 0;
    var sparks: f32 = 0;
    for (40..h - 40) |y| for (40..w - 20) |x| {
        if (x > 280 and x < 320) continue;
        const camera: [3]f32 = .{ planes[0][y * w + x], planes[1][y * w + x], planes[2][y * w + x] };
        const t = calm.sample(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5);
        const by = calming(t, camera, 0.5);
        if (x < 280) {
            const off = @log2(camera[1]) - t[1];
            before += off * off;
            after += (off + @log2(by[1])) * (off + @log2(by[1]));
        } else if ((x + y) % 11 == 0) {
            kept += @abs(@log2(by[1]));
            sparks += 1;
        }
        // Not at all without it.
        try std.testing.expectEqual([3]f32{ 1, 1, 1 }, calming(t, camera, 0));
    };
    try std.testing.expect(after < 0.45 * before);
    try std.testing.expect(after > 0.1 * before);
    try std.testing.expect(kept / sparks < 0.05);
}

test "the grain of a slide is that of its thin film" {
    const gpa = std.testing.allocator;
    const w = 400;
    const h = 240;
    const plane = try gpa.alloc(f16, w * h);
    defer gpa.free(plane);
    var random: std.Random.DefaultPrng = .init(4);
    // Coarse grain in the dark half, fine in the light one.
    for (plane, 0..) |*v, i| {
        const dark = i % w < w / 2;
        v.* = @floatCast(@as(f32, if (dark) 0.02 else 0.6) * @exp2(@as(f32, if (dark) 0.2 else 0.03) * random.random().floatNorm(f32)));
    }
    const at = [2]usize{ 30, 20 };
    for ([_]bool{ true, false }) |negative| {
        var calm: Calm = try .of(gpa, @splat(plane), w, negative);
        defer calm.deinit(gpa);
        // What is coarser than the grain it goes by is taken for detail.
        try std.testing.expectEqual(@as(f32, if (negative) 0 else 1), @round(calm.texels[at[1] * calm.w + at[0]][3]));
        try std.testing.expectEqual(0, @round(calm.texels[at[1] * calm.w + calm.w - at[0]][3]));
    }
}
