//! Taking a patch away: what its soft edge adds to the film under it.
const std = @import("std");
const heal = @import("heal.zig");
const masks = @import("../masks/masks.zig");
const parallel = @import("../../core/parallel.zig");
const Vec = @import("../../core/geometry/geometry.zig").Vec;
const patch_film = @import("patch_film.zig");
const Added = @import("patch_film.zig").Added;
const patch = @import("patch.zig");
const Shape = @import("patch.zig").Shape;

pub const Taking = struct {
    pixels: []f16,
    before: []const f16,
    w: usize,
    area: heal.Area,
    shape: Shape,
    soft: f32,
    added: Added,

    pub fn run(t: Taking, from: usize, to: usize) void {
        const n = t.area.width();
        for (from..to) |j| {
            const y = t.area.y0 + j;
            for (t.pixels[y * t.w + t.area.x0 ..][0..n], t.before[j * n ..][0..n], t.area.x0..) |*o, v, x| {
                const p: Vec = .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
                const off = t.shape.outwards(p);
                if (off > patch.reachOf(t.soft)) continue;
                const by = t.added.at(t.shape.within(p)) * patch.share(off / t.soft);
                o.* = @floatCast(@as(f32, v) * @exp2(-by));
            }
        }
    }
};

/// What gathered along the edge: smudges and lines, which would still show where the
/// patch was. From each place near the edge, the lines of the picture are followed
/// both ways until they are clear of it. The film there says how light it should be;
/// what differs, without the grain, is taken away.
pub const Rim = struct {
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

    pub fn widthOf(radius: f32) f32 {
        return std.math.clamp(0.07 * radius, 6, 40);
    }

    pub fn even(arena: std.mem.Allocator, pixels: []f16, w: usize, area: heal.Area, shape: Shape, added: Added) !void {
        const h = pixels.len / w;
        const cell: usize = @intFromFloat(@max(2, @round(shape.size() / 250)));
        const all: heal.Area = .around(.{ .points = .{ .xy = &.{patch.whole(shape.center())} } }, 1.4 * shape.longest() + 60, w, h);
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
            r.light[y * r.w + x] = @max(patch_film.opaque_film, sum / (r.cell * r.cell));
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
            if (v <= patch_film.opaque_film + 0.5) break;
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
