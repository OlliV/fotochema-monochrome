//! Takes out of the photosites what lenses did to them: light that falls off to the edges,
//! and red and blue that are a little larger or smaller than green.
const std = @import("std");
const Optics = @import("../lens/correction.zig").Optics;
const Light = @import("../lens/original.zig").Light;
const Source = @import("source.zig").Source;

/// Position relative to the lens centre, in half diagonals.
const Radius = struct {
    cx: f32,
    cy: f32,
    inv_r2: f32,

    fn init(o: Optics, w: usize, h: usize) Radius {
        const fw: f32 = @floatFromInt(w);
        const fh: f32 = @floatFromInt(h);
        return .{ .cx = o.center[0] * fw, .cy = o.center[1] * fh, .inv_r2 = 4 / (fw * fw + fh * fh) };
    }
};

pub const Falloff = struct {
    radius: Radius,
    w: usize,
    out: []f16,
    /// Gain over the squared radius, so that each pixel is only a lookup.
    table: [@as(usize, size) + 2]f32,
    reach: f32,

    const size = 2048.0;

    pub fn init(o: Optics, w: usize, h: usize, out: []f16) Falloff {
        var f: Falloff = .{ .radius = .init(o, w, h), .w = w, .out = out, .table = undefined, .reach = o.reach };
        for (&f.table, 0..) |*t, i| t.* = o.gain(@as(f32, @floatFromInt(i)) * o.reach / size);
        return f;
    }

    pub fn run(f: Falloff, y0: usize, y1: usize) void {
        for (y0..y1) |y| {
            const dy = @as(f32, @floatFromInt(y)) + 0.5 - f.radius.cy;
            for (f.out[y * f.w ..][0..f.w], 0..) |*v, x| {
                const dx = @as(f32, @floatFromInt(x)) + 0.5 - f.radius.cx;
                const at = @min(size, (dx * dx + dy * dy) * f.radius.inv_r2 * (size / f.reach));
                const i: usize = @intFromFloat(at);
                const gain = std.math.lerp(f.table[i], f.table[i + 1], at - @as(f32, @floatFromInt(i)));
                v.* = @floatCast(v.* * gain);
            }
        }
    }
};

/// The same for the lens that exposed the film, which is only part of the scan.
pub const FilmFalloff = struct {
    light: Light,
    w: usize,
    out: []f16,
    table: [@as(usize, size) + 2]f32,

    const size = 2048.0;
    const reach = 3.0; // squared; a shifted lens can be far off the middle

    pub fn init(light: Light, w: usize, out: []f16) FilmFalloff {
        var f: FilmFalloff = .{ .light = light, .w = w, .out = out, .table = undefined };
        for (&f.table, 0..) |*t, i| t.* = light.gain(@as(f32, @floatFromInt(i)) * reach / size);
        return f;
    }

    pub fn run(f: FilmFalloff, y0: usize, y1: usize) void {
        const l = &f.light;
        const scale = l.scale() * (size / reach);
        for (y0..y1) |y| {
            const fy = @as(f32, @floatFromInt(y)) + 0.5;
            const dy = fy - l.axis[1];
            const below = @abs(fy - l.center[1]) - l.half[1];
            for (f.out[y * f.w ..][0..f.w], 0..) |*v, x| {
                const fx = @as(f32, @floatFromInt(x)) + 0.5;
                const part = l.part(@max(below, @abs(fx - l.center[0]) - l.half[0]));
                if (part == 0) continue;
                const dx = fx - l.axis[0];
                const at = @min(size, (dx * dx + dy * dy) * scale);
                const i: usize = @intFromFloat(at);
                const gain = std.math.lerp(f.table[i], f.table[i + 1], at - @as(f32, @floatFromInt(i)));
                v.* = @floatCast(v.* * (1 + (gain - 1) * part));
            }
        }
    }
};

/// Lateral CA: the lens images red and blue at a slightly different size than
/// green. Each red and blue photosite is replaced by what its own color shows
/// at the place where green would have been.
pub const Align = struct {
    src: *const Source,
    optics: Optics,
    out: []u16,

    pub fn run(a: Align, y0: usize, y1: usize) void {
        const s = a.src;
        const w: usize = s.info.width;
        const c0: Radius = .init(a.optics, w, s.info.height);
        for (y0..y1) |y| for (0..w) |x| {
            const raw = s.info.data[y * s.info.stride + x];
            const ch = s.color(x, y);
            a.out[y * w + x] = raw;
            if (ch == 1) continue;
            const dx = @as(f32, @floatFromInt(x)) + 0.5 - c0.cx;
            const dy = @as(f32, @floatFromInt(y)) + 0.5 - c0.cy;
            const r2 = @min((dx * dx + dy * dy) * c0.inv_r2, a.optics.known);
            const move = Optics.channelScale(if (ch == 0) a.optics.red else a.optics.blue, r2) - 1;
            // Below a fiftieth of a pixel, keep the photosite as it is.
            if (@abs(dx * move) < 0.02 and @abs(dy * move) < 0.02) continue;
            a.out[y * w + x] = @intFromFloat(std.math.clamp(a.sample(x, y, dx * move / 2, dy * move / 2), 0, 65535));
        };
    }

    /// Bicubic over the photosites of one color, which are two pixels apart.
    /// The offset is in that lattice's steps.
    fn sample(a: Align, x: usize, y: usize, ox: f32, oy: f32) f32 {
        const fx = @floor(ox);
        const fy = @floor(oy);
        const wx = catmullRom(ox - fx);
        const wy = catmullRom(oy - fy);
        const ix = @as(isize, @intCast(x)) + 2 * @as(isize, @intFromFloat(fx));
        const iy = @as(isize, @intCast(y)) + 2 * @as(isize, @intFromFloat(fy));
        var sum: f32 = 0;
        inline for (0..4) |j| {
            const row = lattice(iy + 2 * (@as(isize, j) - 1), a.src.info.height) * a.src.info.stride;
            var line: f32 = 0;
            inline for (0..4) |i| {
                const col = lattice(ix + 2 * (@as(isize, i) - 1), a.src.info.width);
                line += wx[i] * @as(f32, @floatFromInt(a.src.info.data[row + col]));
            }
            sum += wy[j] * line;
        }
        return sum + 0.5;
    }

    /// Clamp to the image in steps of two, to stay on the same color.
    inline fn lattice(p: isize, size: usize) usize {
        const parity = p & 1;
        const last = @as(isize, @intCast(size)) - 1;
        const top = last - ((last - parity) & 1);
        return @intCast(std.math.clamp(p, parity, top));
    }
};

/// Interpolation weights for the samples at -1, 0, 1 and 2.
pub inline fn catmullRom(t: f32) [4]f32 {
    return .{
        ((-0.5 * t + 1) * t - 0.5) * t,
        (1.5 * t - 2.5) * t * t + 1,
        ((-1.5 * t + 2) * t + 0.5) * t,
        (0.5 * t - 0.5) * t * t,
    };
}
