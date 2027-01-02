//! How much of each mask there is at each place, drawn in small.
const std = @import("std");
const tone = @import("../tone/tone.zig");
const geo = @import("../../core/geometry/geometry.zig");
const parallel = @import("../../core/parallel.zig");
const Found = @import("found.zig").Found;
const Sampler = @import("found.zig").Sampler;
const simd = @import("../../core/simd.zig");
const masks = @import("masks.zig");
const List = @import("masks.zig").List;
const Mask = @import("masks.zig").Mask;
const Reading = @import("masks.zig").Reading;
const Stroke = @import("masks.zig").Stroke;
const Vec = geo.Vec;

/// How much each mask covers, at a fraction of the size of the source.
pub const Raster = struct {
    /// Source pixels per sample for the viewer and exports.
    pub const detail = 4;

    gpa: std.mem.Allocator,
    w: usize = 0,
    h: usize = 0,
    factor: f32 = detail,
    layers: [masks.max]Layer = @splat(.{}),
    reading: Reading = .{},

    const Layer = struct {
        /// 0 to 65535; enough steps for a faint gradient across the picture.
        cover: []u16 = &.{},
        /// What `cover` shows, if anything.
        mask: ?Mask = null,
        /// What the tones were read from, if it goes by them.
        read: ?Reading.Key = null,
        read_hues: ?u32 = null,
        live: bool = false,
        /// The strokes so far turn a coverage c into c * keep + add.
        keep: []f16 = &.{},
        add: []f16 = &.{},
        painted: []const Stroke = &.{},
        /// Distance to one stroke, squared, and how many of its points count.
        /// With pressure it is what the stroke leaves uncovered. Either way 1 is
        /// out of its reach, and the least one counts.
        stroke: []f32 = &.{},
        drawn: usize = 0,
    };

    pub fn init(gpa: std.mem.Allocator, src_w: usize, src_h: usize, factor: usize) Raster {
        return .{
            .gpa = gpa,
            .w = (src_w + factor - 1) / factor,
            .h = (src_h + factor - 1) / factor,
            .factor = @floatFromInt(factor),
        };
    }

    pub fn deinit(r: *Raster) void {
        r.reading.guide.deinit(r.gpa);
        r.reading.hues.deinit(r.gpa);
        for (&r.layers) |*l| {
            r.gpa.free(l.cover);
            r.gpa.free(l.keep);
            r.gpa.free(l.add);
            r.gpa.free(l.stroke);
            l.* = .{};
        }
    }

    pub fn drawAll(r: *Raster, list: *const List) !void {
        for (list.slice(), 0..) |m, i| _ = try r.draw(i, m, null);
    }

    /// Whether `drawAll` with the same list would change nothing, for a picture
    /// with this film base and range.
    pub fn shows(r: *const Raster, list: *const List, p: tone.Params) bool {
        for (list.slice(), r.layers[0..list.len]) |m, l| {
            if (l.live or l.mask == null or !l.mask.?.sameCover(m)) return false;
            if (m.tones.on and !std.meta.eql(l.read, r.reading.key(p))) return false;
            if (m.colors.on and l.read_hues != r.reading.huesKey()) return false;
        }
        return true;
    }

    /// Bring one layer up to date, with a stroke still being painted on top.
    /// Between calls that one may only grow. Returns whether anything changed.
    pub fn draw(r: *Raster, index: usize, m: Mask, live: ?Stroke) !bool {
        const l = &r.layers[index];
        const n = r.w * r.h;
        const read: ?Reading.Key = if (m.tones.on) r.reading.key(r.reading.tone) else null;
        const read_hues: ?u32 = if (m.colors.on) r.reading.huesKey() else null;
        const same = l.mask != null and l.mask.?.sameCover(m) and std.meta.eql(l.read, read) and l.read_hues == read_hues;
        if (same and !l.live and live == null) return false;
        if (same and l.live and live != null and l.drawn == live.?.points.xy.len) return false;
        l.mask = null; // in case this fails halfway
        if (l.cover.len == 0) l.cover = try r.gpa.alloc(u16, n);
        if (m.strokes.len > 0 or live != null) {
            if (l.keep.len == 0) l.keep = try r.gpa.alloc(f16, n);
            if (l.add.len == 0) {
                l.add = try r.gpa.alloc(f16, n);
                l.painted = &.{};
                @memset(l.keep, 1);
                @memset(l.add, 0);
            }
            if (l.stroke.len == 0) l.stroke = try r.gpa.alloc(f32, n);
        }
        if (l.add.len > 0) {
            // Usually one was added; anything else starts over.
            if (l.painted.len > m.strokes.len or !masks.sameStrokes(l.painted, m.strokes[0..l.painted.len])) {
                l.painted = &.{};
                @memset(l.keep, 1);
                @memset(l.add, 0);
            }
            for (m.strokes[l.painted.len..]) |s| {
                @memset(l.stroke, 1);
                r.paint(l.stroke, s, 0);
                parallel.rows(r.h, Combine{ .r = r, .l = l, .tip = .of(r, s), .erase = s.erase }, Combine.run);
            }
            if (l.painted.len != m.strokes.len) l.live = false; // the buffer was used
            l.painted = m.strokes;
        }
        if (live) |s| {
            if (!l.live) {
                @memset(l.stroke, 1);
                l.drawn = 0;
            }
            r.paint(l.stroke, s, l.drawn);
            l.drawn = s.points.xy.len;
        }
        l.live = live != null;
        parallel.rows(r.h, Finish{ .r = r, .l = l, .m = m, .found = (if (m.shape == .found) m.shape.found else Found{}).sampler(), .tip = if (live) |s| .of(r, s) else null, .erase = if (live) |s| s.erase else false }, Finish.run);
        l.mask = m;
        l.read = read;
        l.read_hues = read_hues;
        return true;
    }

    /// Draw the part of a stroke after its first `done` points.
    fn paint(r: *const Raster, out: []f32, s: Stroke, done: usize) void {
        parallel.rows(r.h, Paint{ .r = r, .out = out, .s = s, .done = done }, Paint.run);
    }

    const Paint = struct {
        r: *const Raster,
        out: []f32,
        s: Stroke,
        done: usize,

        fn run(p: Paint, y0: usize, y1: usize) void {
            const r = p.r;
            const radius = r.reach(p.s);
            const xy = p.s.points.xy;
            const levels = p.s.levels();
            const fade: f32 = Tip.of(r, p.s).feather;
            for (p.done..xy.len) |i| {
                const b = masks.vec(xy[i]);
                const a = if (i > 0) masks.vec(xy[i - 1]) else b;
                const d = masks.sub(b, a);
                const top = @max(y0, r.row(@min(a.y, b.y) - radius, r.h));
                const bottom = @min(y1, r.row(@max(a.y, b.y) + radius, r.h) + 1);
                const left = r.row(@min(a.x, b.x) - radius, r.w);
                const end = @min(r.w, r.row(@max(a.x, b.x) + radius, r.w) + 1);
                if (top >= bottom) continue;
                const n = 8;
                const V = @Vector(n, f32);
                const ramp: V = std.simd.iota(f32, n);
                const len2 = @max(1e-3, masks.dot(d, d));
                const unit = 1 / (radius * radius);
                const to: f32 = if (levels) |l| @as(f32, @floatFromInt(l[i])) / 255 else 1;
                // Pressed harder on the spot, that counts at once.
                const from: f32 = if (levels) |l| (if (masks.dot(d, d) < 1) to else @as(f32, @floatFromInt(l[i - 1])) / 255) else 1;
                // Distances are only compared here, as every place is passed
                // many times; how much that covers is worked out once.
                for (top..bottom) |y| {
                    const start = r.position(left, y);
                    const qy: V = @splat(start.y - a.y);
                    var x = left;
                    while (x < end) : (x += n) {
                        const qx = @as(V, @splat(start.x - a.x + @as(f32, @floatFromInt(x - left)) * r.factor)) + ramp * @as(V, @splat(r.factor));
                        const along = (qx * @as(V, @splat(d.x)) + qy * @as(V, @splat(d.y))) / @as(V, @splat(len2));
                        const t = @min(@max(along, @as(V, @splat(0))), @as(V, @splat(1)));
                        const ox = qx - t * @as(V, @splat(d.x));
                        const oy = qy - t * @as(V, @splat(d.y));
                        const off2 = (ox * ox + oy * oy) * @as(V, @splat(unit));
                        const off: [n]f32 = if (levels == null) off2 else blk: {
                            const one: V = @splat(1);
                            const s = @min(@max((@sqrt(off2) - @as(V, @splat(1 - fade))) / @as(V, @splat(fade)), @as(V, @splat(0))), one);
                            const level = @as(V, @splat(from)) + t * @as(V, @splat(to - from));
                            break :blk one - level * (one - s * s * (@as(V, @splat(3)) - @as(V, @splat(2)) * s));
                        };
                        const line = p.out[y * r.w + x ..][0..@min(n, r.w - x)];
                        if (line.len == n) {
                            line[0..n].* = @min(@as(V, line[0..n].*), @as(V, off));
                        } else for (line, off[0..line.len]) |*o, v| {
                            o.* = @min(o.*, v);
                        }
                    }
                }
            }
        }
    };

    /// How much a stroke covers at a distance, given squared and as a share of
    /// its radius. Going over a place again in one stroke does not add up.
    const Tip = struct {
        feather: f32,
        opacity: f32,
        pressed: bool,

        fn of(r: *const Raster, s: Stroke) Tip {
            // Even a hard edge is as wide as a sample, so as not to be jagged.
            return .{ .feather = std.math.clamp(@max(s.feather, r.factor / r.reach(s)), 0, 1), .opacity = s.opacity, .pressed = s.levels() != null };
        }
        inline fn cover(t: Tip, off2: f32) f32 {
            if (off2 >= 1) return 0;
            if (t.pressed) return t.opacity * (1 - off2);
            return t.opacity * (1 - masks.smooth((@sqrt(off2) - (1 - t.feather)) / t.feather));
        }
    };
    fn reach(r: *const Raster, s: Stroke) f32 {
        return @max(s.radius, r.factor / 2);
    }

    const Combine = struct {
        r: *const Raster,
        l: *Layer,
        tip: Tip,
        erase: bool,

        fn run(j: Combine, y0: usize, y1: usize) void {
            const w = j.r.w;
            for (j.l.keep[y0 * w .. y1 * w], j.l.add[y0 * w .. y1 * w], j.l.stroke[y0 * w .. y1 * w]) |*k, *a, off2| {
                if (off2 >= 1) continue;
                const s: f16 = @floatCast(j.tip.cover(off2));
                k.* *= 1 - s;
                a.* = a.* * (1 - s) + if (j.erase) 0 else s;
            }
        }
    };

    const Finish = struct {
        r: *const Raster,
        l: *Layer,
        m: Mask,
        found: Sampler,
        /// Of the stroke being painted, if there is one.
        tip: ?Tip,
        erase: bool,

        fn run(j: Finish, y0: usize, y1: usize) void {
            const r = j.r;
            for (y0..y1) |y| for (0..r.w) |x| {
                const i = y * r.w + x;
                var v: f32 = switch (j.m.shape) {
                    .linear => |s| s.cover(r.position(x, y)),
                    .radial => |s| s.cover(r.position(x, y)),
                    .found => j.found.cover(r.position(x, y)),
                    .brush => 0,
                };
                if (j.l.add.len > 0) v = v * j.l.keep[i] + j.l.add[i];
                if (j.tip) |tip| {
                    const s = tip.cover(j.l.stroke[i]);
                    v = v * (1 - s) + if (j.erase) 0 else s;
                }
                if (j.m.invert) v = 1 - v;
                if (j.m.tones.on and v > 0 and r.reading.guide.data.len > 0) v *= j.m.tones.cover(r.reading.at(r.position(x, y)));
                if (j.m.colors.on and v > 0) v *= if (r.reading.hues.isEmpty()) 0 else j.m.colors.cover(r.reading.hues.at(r.position(x, y)));
                j.l.cover[i] = @intFromFloat(std.math.clamp(v, 0, 1) * 65535 + 0.5);
            };
        }
    };

    fn position(r: *const Raster, x: usize, y: usize) Vec {
        return .{ .x = (@as(f32, @floatFromInt(x)) + 0.5) * r.factor, .y = (@as(f32, @floatFromInt(y)) + 0.5) * r.factor };
    }
    fn row(r: *const Raster, v: f32, count: usize) usize {
        return @intFromFloat(std.math.clamp(v / r.factor - 0.5, 0, @as(f32, @floatFromInt(count - 1))));
    }

    /// 0 to 1 at a position in source pixels.
    pub fn sample(r: *const Raster, index: usize, p: Vec) f32 {
        const data = r.layers[index].cover;
        if (data.len == 0) return 0;
        const fx = std.math.clamp(p.x / r.factor - 0.5, 0, @as(f32, @floatFromInt(r.w - 1)));
        const fy = std.math.clamp(p.y / r.factor - 0.5, 0, @as(f32, @floatFromInt(r.h - 1)));
        const x: usize = @intFromFloat(fx);
        const y: usize = @intFromFloat(fy);
        const right = @min(x + 1, r.w - 1);
        const below = @min(y + 1, r.h - 1);
        const tx = fx - @floor(fx);
        const ty = fy - @floor(fy);
        const upper = std.math.lerp(value(data[y * r.w + x]), value(data[y * r.w + right]), tx);
        const lower = std.math.lerp(value(data[below * r.w + x]), value(data[below * r.w + right]), tx);
        return std.math.lerp(upper, lower, ty) / 65535;
    }
    inline fn value(v: u16) f32 {
        return @floatFromInt(v);
    }

    /// `sample` along a row, at `x` and `y`.
    pub fn sampleLanes(r: *const Raster, index: usize, x: simd.F, y: f32) simd.F {
        const data = r.layers[index].cover;
        if (data.len == 0) return @splat(0);
        const fx = simd.clamp(x / simd.splat(r.factor) - simd.splat(0.5), 0, @floatFromInt(r.w - 1));
        const fy = std.math.clamp(y / r.factor - 0.5, 0, @as(f32, @floatFromInt(r.h - 1)));
        const ix: simd.U = @intFromFloat(fx);
        const iy: usize = @intFromFloat(fy);
        const right = @min(ix + @as(simd.U, @splat(1)), @as(simd.U, @splat(@intCast(r.w - 1))));
        const below = @min(iy + 1, r.h - 1);
        const tx = fx - @floor(fx);
        const ty = simd.splat(fy - @floor(fy));
        const upper_row = data[iy * r.w ..][0..r.w];
        const lower_row = data[below * r.w ..][0..r.w];
        const upper = simd.lerp(simd.gather(u16, upper_row, ix), simd.gather(u16, upper_row, right), tx);
        const lower = simd.lerp(simd.gather(u16, lower_row, ix), simd.gather(u16, lower_row, right), tx);
        return simd.lerp(upper, lower, ty) / simd.splat(65535);
    }
};
