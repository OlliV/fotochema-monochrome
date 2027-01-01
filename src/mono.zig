//! Photosites -> linear transmittance: a single channel, or red, green and blue
//! for the modes in color.
//!
//! A silver negative on a light panel is colorless: every photosite, whatever
//! its filter, measures the same film density up to a constant channel gain.
//! So in `neutral` mode there is nothing to demosaic. We equalise the channel
//! gains and use every photosite as a true luminance sample, at full sensor
//! resolution and with no interpolation or color artefacts.
//!
//! The gains are measured from the scan itself. They vary by about a percent
//! across the frame (lens and panel color cast), so they are fitted as a
//! coarse grid rather than as one global white balance.
//!
//! `color` mode is for film that is NOT neutral (pyro stain, tinted base): a
//! real demosaic followed by white balance and a channel mix.
//!
//! A monochrome sensor has no filters, so there are neither gains nor colors:
//! its photosites are what `neutral` mode makes of the others. They count as
//! green here, which is the color everything else is measured against.
//!
//! A film scanner's file has red, green and blue at every pixel. Their average
//! is used like a monochrome sensor's photosites, and the modes in color take
//! the three as they are, without a demosaic.
const std = @import("std");
const c = @import("c");
const parallel = @import("parallel.zig");
const Optics = @import("tools/lens/correction.zig").Optics;
const Light = @import("tools/lens/original.zig").Light;
const flat = @import("tools/flat/flat.zig");
const lmmse = @import("demosaic.zig");

pub const Mode = enum { neutral, color };

/// What the photosites of a camera can tell apart. A scanner's file counts as a
/// kind of its own, as the light and the lens were the scanner's business. So does
/// an ordinary TIFF, which is a finished picture of any of them.
pub const Sensor = enum { color, mono, scan, finished };

/// How the colors that a photosite didn't measure are found. Pictures keep the way
/// they were edited with.
pub const Demosaic = enum {
    /// Malvar-He-Cutler, which doesn't follow edges. The only one there was at first.
    linear,
    /// See `demosaic.zig`.
    lmmse,

    /// What new pictures start with.
    pub const newest: Demosaic = .lmmse;
};

pub const Settings = struct {
    /// Not a setting, but what the others were made for. They mean nothing for
    /// the other kind.
    sensor: Sensor = .color,
    /// Always neutral for a monochrome sensor, whatever this says.
    mode: Mode = .neutral,
    /// White balance multipliers relative to green (color mode).
    wb_r: f32 = 1,
    wb_b: f32 = 1,
    /// Channel mix (color mode), normalised by its sum.
    mix: [3]f32 = .{ 0.3, 0.5, 0.2 },
    /// Only for color filters, and not for the neutral mode. As in files without it.
    demosaic: Demosaic = .linear,
};

const tiles_x = 16;
const tiles_y = 12;
const Grid = [tiles_y][tiles_x][2]f32;

pub const Source = struct {
    info: c.FcRawInfo,
    raw: ?*c.FcRaw = null,
    /// Equalisation gains {R, B} relative to green, on a coarse grid.
    gains: Grid = @splat(@splat(.{ 1, 1 })),
    /// Average of the above; a good starting white balance.
    gain_r: f32 = 1,
    gain_b: f32 = 1,

    pub fn init(info: c.FcRawInfo, raw: ?*c.FcRaw) Source {
        var s: Source = .{ .info = info, .raw = raw };
        s.fitGains();
        return s;
    }

    pub fn deinit(s: *Source) void {
        if (s.raw) |r| c.fc_raw_close(r);
        s.raw = null;
    }

    pub fn sensor(s: *const Source) Sensor {
        return if (s.info.finished) .finished else if (s.info.scanner) .scan else if (s.hasColors()) .color else .mono;
    }

    /// Whether there is anything for the modes in color: color filters, or a file with
    /// all three colors at every pixel.
    pub fn hasColors(s: *const Source) bool {
        return !s.info.mono or s.info.colors != null;
    }

    inline fn value(s: *const Source, x: usize, y: usize) f32 {
        const i = (y & 1) * 2 + (x & 1);
        return @as(f32, @floatFromInt(s.info.data[y * s.info.stride + x])) - s.info.black[i];
    }

    inline fn color(s: *const Source, x: usize, y: usize) u8 {
        return s.info.cfa[(y & 1) * 2 + (x & 1)];
    }

    /// Scale that maps black-subtracted values to 0..1.
    fn scale(s: *const Source) f32 {
        return 1 / @max(1, s.info.white - s.info.black[0]);
    }

    /// Sum of each channel over well-exposed 2x2 cells in a region, or pixels if they
    /// have all three.
    const Sums = struct { rgb: [3]f64 = @splat(0), cells: usize = 0 };

    fn sumRegion(s: *const Source, x0: usize, y0: usize, x1: usize, y1: usize, step: usize) Sums {
        // Very dark cells are the film holder or flare and carry their own
        // color; clipped cells have lost theirs.
        const range = s.info.white - s.info.black[0];
        const lo = range * 0.004;
        const hi = range * 0.95;
        var out: Sums = .{};
        if (s.info.mono and s.info.colors != null) {
            var y = y0;
            while (y < y1) : (y += step) {
                var x = x0;
                while (x < x1) : (x += step) {
                    var rgb: [3]f32 = undefined;
                    for (&rgb, s.info.colors[(y * s.info.width + x) * 3 ..][0..3], s.info.colors_black) |*o, v, black| o.* = @as(f32, @floatFromInt(v)) - black;
                    if (rgb[1] < lo or @max(rgb[0], rgb[1], rgb[2]) > hi) continue;
                    for (&out.rgb, rgb) |*o, v| o.* += v;
                    out.cells += 1;
                }
            }
            return out;
        }
        var y = y0 & ~@as(usize, 1);
        while (y + 1 < y1) : (y += step) {
            var x = x0 & ~@as(usize, 1);
            while (x + 1 < x1) : (x += step) {
                var rgb: [3]f32 = @splat(0);
                var peak: f32 = 0;
                for (0..4) |i| {
                    const v = s.value(x + (i & 1), y + (i >> 1));
                    const k = s.info.cfa[i];
                    rgb[k] += if (k == 1) v * 0.5 else v;
                    peak = @max(peak, v);
                }
                if (rgb[1] < lo or peak > hi) continue;
                for (&out.rgb, rgb) |*o, v| o.* += v;
                out.cells += 1;
            }
        }
        return out;
    }

    fn fitGains(s: *Source) void {
        if (s.info.mono) return; // nothing to equalise
        const w: usize = s.info.width;
        const h: usize = s.info.height;
        var total: Sums = .{};
        var valid: [tiles_y][tiles_x]bool = @splat(@splat(false));
        for (0..tiles_y) |ty| for (0..tiles_x) |tx| {
            const sums = s.sumRegion(w * tx / tiles_x, h * ty / tiles_y, w * (tx + 1) / tiles_x, h * (ty + 1) / tiles_y, 4);
            for (&total.rgb, sums.rgb) |*t, v| t.* += v;
            total.cells += sums.cells;
            if (sums.cells < 200 or sums.rgb[0] <= 0 or sums.rgb[2] <= 0) continue;
            valid[ty][tx] = true;
            s.gains[ty][tx] = .{ @floatCast(sums.rgb[1] / sums.rgb[0]), @floatCast(sums.rgb[1] / sums.rgb[2]) };
        };
        if (total.rgb[0] > 0 and total.rgb[2] > 0) {
            s.gain_r = @floatCast(total.rgb[1] / total.rgb[0]);
            s.gain_b = @floatCast(total.rgb[1] / total.rgb[2]);
        } else {
            s.gain_r = s.info.as_shot[0];
            s.gain_b = s.info.as_shot[2];
        }
        for (&s.gains, valid) |*row, vrow| for (row, vrow) |*g, ok| {
            const global: [2]f32 = .{ s.gain_r, s.gain_b };
            for (g, global) |*v, ref| {
                // A tile that disagrees strongly is seeing something that
                // isn't film, so don't let it bend the field.
                v.* = if (ok) std.math.clamp(v.*, ref * 0.94, ref * 1.06) else ref;
            }
        };
        for (0..2) |_| s.gains = smooth(s.gains);
    }

    fn smooth(g: Grid) Grid {
        var out = g;
        for (0..tiles_y) |y| for (0..tiles_x) |x| for (0..2) |k| {
            var sum: f32 = 0;
            var n: f32 = 0;
            for (y -| 1..@min(tiles_y, y + 2)) |yy| for (x -| 1..@min(tiles_x, x + 2)) |xx| {
                sum += g[yy][xx][k];
                n += 1;
            };
            out[y][x][k] = sum / n;
        };
        return out;
    }

    /// White balance that makes a patch neutral, from photosites around a
    /// point given in source pixels. Null if the patch is unusable.
    pub fn pickWhiteBalance(s: *const Source, x: f32, y: f32) ?[2]f32 {
        const w: f32 = @floatFromInt(s.info.width);
        const h: f32 = @floatFromInt(s.info.height);
        if (x < 0 or y < 0 or x >= w or y >= h) return null;
        const r = 24;
        const sums = s.sumRegion(
            @intFromFloat(@max(0, x - r)),
            @intFromFloat(@max(0, y - r)),
            @intFromFloat(@min(w, x + r)),
            @intFromFloat(@min(h, y + r)),
            2,
        );
        if (sums.cells < 16 or sums.rgb[0] <= 0 or sums.rgb[2] <= 0) return null;
        return .{ @floatCast(sums.rgb[1] / sums.rgb[0]), @floatCast(sums.rgb[1] / sums.rgb[2]) };
    }

    /// Render to full-resolution linear transmittance (1 = sensor saturation),
    /// with light falloff and lateral color error corrected.
    pub fn render(s: *const Source, gpa: std.mem.Allocator, settings: Settings, optics: Optics, out: []f16) !void {
        return s.renderTo(1, gpa, settings, optics, .{out});
    }

    /// The same for red, green and blue apart: the camera's own, with white
    /// balance. Only for a source that `hasColors`.
    pub fn renderColors(s: *const Source, gpa: std.mem.Allocator, settings: Settings, optics: Optics, out: [3][]f16) !void {
        std.debug.assert(s.hasColors());
        return s.renderTo(3, gpa, settings, optics, out);
    }

    fn renderTo(s: *const Source, comptime channels: usize, gpa: std.mem.Allocator, settings: Settings, optics: Optics, out: [channels][]f16) !void {
        const count = @as(usize, s.info.width) * s.info.height;
        for (out) |plane| std.debug.assert(plane.len == count);
        if (optics.ca and !s.info.mono) {
            // Realign the red and blue photosites first; everything after that
            // works on the mosaic as if the lens had no color error.
            const aligned = try gpa.alloc(u16, count);
            defer gpa.free(aligned);
            parallel.rows(s.info.height, Align{ .src = s, .optics = optics, .out = aligned }, Align.run);
            var copy = s.*;
            copy.info.data = aligned.ptr;
            copy.info.stride = s.info.width;
            copy.convert(channels, settings, out);
        } else s.convert(channels, settings, out);
        // Light falls off alike in all colors.
        for (out) |plane| {
            if (optics.vignetting != 0 or optics.manual != 0) parallel.rows(s.info.height, Falloff.init(optics, s.info.width, s.info.height, plane), Falloff.run);
            if (optics.film.active) parallel.rows(s.info.height, FilmFalloff.init(optics.film, s.info.width, plane), FilmFalloff.run);
        }
    }

    /// The same scan as if the light had been even. Null if there is nothing to
    /// do. Better before anything else: the colors are evened out as well.
    pub fn flatten(s: *const Source, gpa: std.mem.Allocator, use: flat.Use) !?Flattened {
        if (use.light.text.len == 0) return null;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const field = try flat.Field.decode(arena.allocator(), use.light.text);
        const map: flat.Map = try .init(arena.allocator(), &field, s.info.width, s.info.height, use.spots);
        // Straight from the system, as it is large.
        const data = try std.heap.page_allocator.alloc(u16, @as(usize, s.info.width) * s.info.height);
        parallel.rows(s.info.height, Even{ .src = s, .map = &map, .out = data }, Even.run);
        var out: Flattened = .{ .source = .{ .info = s.info }, .data = data };
        out.source.info.data = data.ptr;
        out.source.info.stride = s.info.width;
        if (s.info.mono and s.info.colors != null) {
            errdefer std.heap.page_allocator.free(data);
            const colors = try std.heap.page_allocator.alloc(u16, data.len * 3);
            parallel.rows(s.info.height, EvenColors{ .src = s, .map = &map, .out = colors }, EvenColors.run);
            out.colors = colors;
            out.source.info.colors = colors.ptr;
        }
        out.source.fitGains();
        return out;
    }

    /// For measuring the light.
    pub fn mosaic(s: *const Source) flat.Mosaic {
        return .{ .data = s.info.data, .stride = s.info.stride, .w = s.info.width, .h = s.info.height, .mono = s.info.mono, .cfa = s.info.cfa, .black = s.info.black, .white = s.info.white, .electrons = 45_000 * 100 / @max(100, s.info.iso) };
    }

    fn convert(s: *const Source, comptime channels: usize, settings: Settings, out: [channels][]f16) void {
        const J = Job(channels);
        const job: J = .{ .src = s, .set = settings, .out = out };
        if (channels == 3) return if (s.info.mono) parallel.rows(s.info.height, job, J.scanned) else job.colored();
        switch (if (s.info.mono) .neutral else settings.mode) {
            .neutral => parallel.rows(s.info.height, job, J.neutral),
            .color => job.colored(),
        }
    }
};

/// Position relative to the lens centre, in half diagonals.
/// A scan with pixels of its own.
pub const Flattened = struct {
    source: Source,
    data: []u16,
    /// Of a file with all three colors at every pixel.
    colors: []u16 = &.{},

    pub fn deinit(f: Flattened) void {
        std.heap.page_allocator.free(f.colors);
        std.heap.page_allocator.free(f.data);
    }
};

const Even = struct {
    src: *const Source,
    map: *const flat.Map,
    out: []u16,

    fn run(e: Even, y0: usize, y1: usize) void {
        const s = e.src;
        const w: usize = s.info.width;
        var rows: flat.Rows = .{ .map = e.map };
        var gains: [3][flat.Rows.widest * 4 + 4]f32 = undefined;
        for (y0..y1) |y| {
            rows.row(y, &.{ gains[0][0..w], gains[1][0..w], gains[2][0..w] });
            for (e.out[y * w ..][0..w], 0..) |*o, x| {
                const black = s.info.black[(y & 1) * 2 + (x & 1)];
                o.* = @intFromFloat(std.math.clamp(@round(black + s.value(x, y) * gains[s.color(x, y)][x]), 0, 65535));
            }
        }
    }
};

const EvenColors = struct {
    src: *const Source,
    map: *const flat.Map,
    out: []u16,

    fn run(e: EvenColors, y0: usize, y1: usize) void {
        const info = &e.src.info;
        const w: usize = info.width;
        var rows: flat.Rows = .{ .map = e.map };
        var gains: [3][flat.Rows.widest * 4 + 4]f32 = undefined;
        for (y0..y1) |y| {
            rows.row(y, &.{ gains[0][0..w], gains[1][0..w], gains[2][0..w] });
            for (&gains, info.colors_black, 0..) |*gain, black, k| for (gain[0..w], 0..) |g, x| {
                const i = (y * w + x) * 3 + k;
                e.out[i] = @intFromFloat(std.math.clamp(@round(black + (@as(f32, @floatFromInt(info.colors[i])) - black) * g), 0, 65535));
            };
        }
    }
};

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

const Falloff = struct {
    radius: Radius,
    w: usize,
    out: []f16,
    /// Gain over the squared radius, so that each pixel is only a lookup.
    table: [@as(usize, size) + 2]f32,
    reach: f32,

    const size = 2048.0;

    fn init(o: Optics, w: usize, h: usize, out: []f16) Falloff {
        var f: Falloff = .{ .radius = .init(o, w, h), .w = w, .out = out, .table = undefined, .reach = o.reach };
        for (&f.table, 0..) |*t, i| t.* = o.gain(@as(f32, @floatFromInt(i)) * o.reach / size);
        return f;
    }

    fn run(f: Falloff, y0: usize, y1: usize) void {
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
const FilmFalloff = struct {
    light: Light,
    w: usize,
    out: []f16,
    table: [@as(usize, size) + 2]f32,

    const size = 2048.0;
    const reach = 3.0; // squared; a shifted lens can be far off the middle

    fn init(light: Light, w: usize, out: []f16) FilmFalloff {
        var f: FilmFalloff = .{ .light = light, .w = w, .out = out, .table = undefined };
        for (&f.table, 0..) |*t, i| t.* = light.gain(@as(f32, @floatFromInt(i)) * reach / size);
        return f;
    }

    fn run(f: FilmFalloff, y0: usize, y1: usize) void {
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
const Align = struct {
    src: *const Source,
    optics: Optics,
    out: []u16,

    fn run(a: Align, y0: usize, y1: usize) void {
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

/// For one plane, mixed from the colors or not, or for three of them.
fn Job(comptime channels: usize) type {
    return struct {
        src: *const Source,
        set: Settings,
        out: [channels][]f16,
        const Planar = @This();

        fn neutral(j: Planar, y0: usize, y1: usize) void {
            const s = j.src;
            const w: usize = s.info.width;
            const k = s.scale();
            for (y0..y1) |y| {
                // Bilinear gain field: interpolate in y once per row, then in x.
                const fy = gridPos(y, s.info.height, tiles_y);
                var row: [tiles_x][2]f32 = undefined;
                for (&row, 0..) |*r, tx| for (r, 0..) |*v, ch| {
                    v.* = std.math.lerp(s.gains[fy.i][tx][ch], s.gains[fy.i + 1][tx][ch], fy.t);
                };
                const line = j.out[0][y * w ..][0..w];
                for (0..2) |phase| {
                    const ch = s.color(phase, y);
                    var x = phase;
                    while (x < w) : (x += 2) {
                        var v = s.value(x, y) * k;
                        if (ch != 1) {
                            const fx = gridPos(x, w, tiles_x);
                            const i: usize = if (ch == 0) 0 else 1;
                            v *= std.math.lerp(row[fx.i][i], row[fx.i + 1][i], fx.t);
                        }
                        line[x] = @floatCast(v);
                    }
                }
            }
        }

        const GridPos = struct { i: usize, t: f32 };
        inline fn gridPos(p: usize, size: usize, comptime n: usize) GridPos {
            const f = (@as(f32, @floatFromInt(p)) + 0.5) / @as(f32, @floatFromInt(size)) * n - 0.5;
            const g = std.math.clamp(f, 0, @as(f32, n) - 1.0001);
            const i: usize = @intFromFloat(g);
            return .{ .i = i, .t = g - @as(f32, @floatFromInt(i)) };
        }

        fn colored(j: Planar) void {
            switch (j.set.demosaic) {
                .linear => parallel.rows(j.src.info.height, j, color),
                .lmmse => parallel.balanced(lmmse.units(j.src.info.height), j, estimated),
            }
        }

        fn estimated(j: Planar, first: usize, last: usize) void {
            lmmse.run(Balanced.init(j), first, last) catch {
                // Without memory for a single tile.
                j.color(first * lmmse.unit, @min(j.src.info.height, last * lmmse.unit));
            };
        }

        /// The photosites in white balance, for `lmmse`, which is best at colors
        /// that are nearly grey.
        const Balanced = struct {
            job: Planar,
            gain: [3]f32,
            /// What becomes of each color in the end.
            weight: [3]f32,

            fn init(j: Planar) Balanced {
                const wb = [3]f32{ j.set.wb_r, 1, j.set.wb_b };
                const top = @max(1, wb[0], wb[2]);
                var out: Balanced = .{ .job = j, .gain = undefined, .weight = @splat(top) };
                for (&out.gain, wb) |*g, k| g.* = k * j.src.scale() / top;
                if (channels == 1) for (&out.weight, j.set.mix) |*k, part| {
                    k.* *= part / j.total();
                };
                return out;
            }
            pub inline fn width(b: Balanced) usize {
                return b.job.src.info.width;
            }
            pub inline fn height(b: Balanced) usize {
                return b.job.src.info.height;
            }
            pub inline fn color(b: Balanced, x: usize, y: usize) u8 {
                return b.job.src.color(x, y);
            }
            pub inline fn value(b: Balanced, x: usize, y: usize) f32 {
                return b.job.src.value(x, y) * b.gain[b.job.src.color(x, y)];
            }
            pub inline fn put(b: Balanced, x: usize, y: usize, found: [3]f32) void {
                var rgb = found;
                rgb[b.color(x, y)] = b.value(x, y);
                const i = y * b.width() + x;
                if (channels == 3) {
                    for (b.job.out, rgb, b.weight) |plane, v, k| plane[i] = @floatCast(@max(0, v * k));
                } else b.job.out[0][i] = @floatCast(@max(0, rgb[0] * b.weight[0] + rgb[1] * b.weight[1] + rgb[2] * b.weight[2]));
            }
        };

        /// What the mix is divided by.
        fn total(j: Planar) f32 {
            const sum = j.set.mix[0] + j.set.mix[1] + j.set.mix[2];
            return if (@abs(sum) < 0.05) 0.05 else sum;
        }

        /// Malvar-He-Cutler gradient-corrected demosaic, mixed on the fly unless
        /// the colors are kept.
        fn color(j: Planar, y0: usize, y1: usize) void {
            const s = j.src;
            const w: usize = s.info.width;
            if (channels == 3) {
                const weight = [3]f32{ j.set.wb_r * s.scale(), s.scale(), j.set.wb_b * s.scale() };
                for (y0..y1) |y| for (0..w) |x| {
                    for (j.out, j.demosaic(x, y), weight) |plane, v, k| plane[y * w + x] = @floatCast(@max(0, v * k));
                };
                return;
            }
            const mix = j.set.mix;
            const norm = s.scale() / j.total();
            const weight = [3]f32{ mix[0] * j.set.wb_r * norm, mix[1] * norm, mix[2] * j.set.wb_b * norm };
            for (y0..y1) |y| for (0..w) |x| {
                const rgb = j.demosaic(x, y);
                j.out[0][y * w + x] = @floatCast(@max(0, rgb[0] * weight[0] + rgb[1] * weight[1] + rgb[2] * weight[2]));
            };
        }

        /// A scan that has all three at every pixel.
        fn scanned(j: Planar, y0: usize, y1: usize) void {
            if (channels != 3) unreachable;
            const s = j.src;
            const w: usize = s.info.width;
            for (j.out, s.info.colors_black, [3]f32{ j.set.wb_r, 1, j.set.wb_b }, 0..) |plane, black, wb, channel| {
                const k = wb / @max(1, s.info.white - black);
                for (y0 * w..y1 * w) |i| {
                    const v: f32 = @floatFromInt(s.info.colors[i * 3 + channel]);
                    plane[i] = @floatCast(@max(0, (v - black) * k));
                }
            }
        }

        inline fn at(j: Planar, x: usize, y: usize, comptime dx: isize, comptime dy: isize) f32 {
            return j.src.value(mirror(x, dx, j.src.info.width), mirror(y, dy, j.src.info.height));
        }

        /// Reflect at the borders; reflection preserves Bayer parity.
        inline fn mirror(p: usize, comptime d: isize, size: usize) usize {
            const q = @as(isize, @intCast(p)) + d;
            const last = @as(isize, @intCast(size)) - 1;
            return @intCast(if (q < 0) -q else if (q > last) 2 * last - q else q);
        }

        inline fn demosaic(j: Planar, x: usize, y: usize) [3]f32 {
            const o = j.at(x, y, 0, 0);
            const n1 = j.at(x, y, 0, -1) + j.at(x, y, 0, 1);
            const e1 = j.at(x, y, -1, 0) + j.at(x, y, 1, 0);
            const n2 = j.at(x, y, 0, -2) + j.at(x, y, 0, 2);
            const e2 = j.at(x, y, -2, 0) + j.at(x, y, 2, 0);
            const diag = j.at(x, y, -1, -1) + j.at(x, y, 1, -1) + j.at(x, y, -1, 1) + j.at(x, y, 1, 1);
            const here = j.src.color(x, y);
            var rgb: [3]f32 = undefined;
            rgb[here] = o;
            if (here == 1) {
                const horizontal = (5 * o + 4 * e1 - diag - e2 + 0.5 * n2) / 8;
                const vertical = (5 * o + 4 * n1 - diag - n2 + 0.5 * e2) / 8;
                const side = j.src.color(x ^ 1, y);
                rgb[side] = horizontal;
                rgb[2 - side] = vertical;
            } else {
                rgb[1] = (4 * o + 2 * (n1 + e1) - (n2 + e2)) / 8;
                rgb[2 - here] = (6 * o + 2 * diag - 1.5 * (n2 + e2)) / 8;
            }
            return rgb;
        }
    };
}

/// Box-averaged small copy used by the scopes and automatic analysis.
pub const Proxy = struct {
    pub const factor = 8;
    w: usize,
    h: usize,
    data: []f32,

    pub fn init(gpa: std.mem.Allocator, width: usize, height: usize) !Proxy {
        const w = @max(1, width / factor);
        const h = @max(1, height / factor);
        return .{ .w = w, .h = h, .data = try gpa.alloc(f32, w * h) };
    }

    pub fn deinit(p: *Proxy, gpa: std.mem.Allocator) void {
        gpa.free(p.data);
    }

    /// Bring the part made from these rows up to date.
    pub fn update(p: *Proxy, full: []const f16, width: usize, from: usize, to: usize) void {
        const first = @min(p.h, from / factor);
        const last = @min(p.h, (to + factor - 1) / factor);
        if (first >= last) return;
        const Ctx = struct {
            p: *Proxy,
            full: []const f16,
            width: usize,
            first: usize,
            fn run(ctx: @This(), y0: usize, y1: usize) void {
                for (ctx.first + y0..ctx.first + y1) |y| for (0..ctx.p.w) |x| {
                    var sum: f32 = 0;
                    for (0..factor) |dy| {
                        const line = ctx.full[(y * factor + dy) * ctx.width + x * factor ..][0..factor];
                        const v: @Vector(factor, f16) = line.*;
                        sum += @reduce(.Add, @as(@Vector(factor, f32), @floatCast(v)));
                    }
                    ctx.p.data[y * ctx.p.w + x] = sum / (factor * factor);
                };
            }
        };
        parallel.rows(last - first, Ctx{ .p = p, .full = full, .width = width, .first = first }, Ctx.run);
    }

    /// Nearest sample at a position in full-resolution source pixels.
    pub fn sample(p: *const Proxy, x: f32, y: f32) ?f32 {
        const i = p.index(x, y) orelse return null;
        return p.data[i];
    }

    pub fn index(p: *const Proxy, x: f32, y: f32) ?usize {
        if (x < 0 or y < 0) return null;
        const ix: usize = @intFromFloat(x / factor);
        const iy: usize = @intFromFloat(y / factor);
        if (ix >= p.w or iy >= p.h) return null;
        return iy * p.w + ix;
    }
};

// ---------------------------------------------------------------- tests

const TestScan = struct {
    const w = 256;
    const h = 192;
    data: [w * h]u16 = undefined,

    /// `tint` is the R and B sensitivity relative to green.
    fn fill(t: *TestScan, tint: [2]f32) c.FcRawInfo {
        var info = std.mem.zeroes(c.FcRawInfo);
        info.width = w;
        info.height = h;
        info.stride = w;
        info.data = &t.data;
        info.cfa = .{ 0, 1, 1, 2 };
        info.black = @splat(256);
        info.white = 65535;
        info.as_shot = .{ 1, 1, 1 };
        for (0..h) |y| for (0..w) |x| {
            const gain = switch (info.cfa[(y & 1) * 2 + (x & 1)]) {
                0 => tint[0],
                2 => tint[1],
                else => 1,
            };
            t.data[y * w + x] = @intFromFloat(@round(256 + gain * 65279 * truth(x, y)));
        };
        return info;
    }

    fn truth(x: usize, y: usize) f32 {
        return 0.1 + 0.3 * @as(f32, @floatFromInt(x)) / w + 0.2 * @as(f32, @floatFromInt(y)) / h;
    }
};

test "neutral mode recovers density at every photosite" {
    var scan: TestScan = .{};
    const src: Source = .init(scan.fill(.{ 0.325, 0.67 }), null);
    try std.testing.expectApproxEqRel(@as(f32, 1.0 / 0.325), src.gain_r, 0.01);
    var out: [TestScan.w * TestScan.h]f16 = undefined;
    try src.render(std.testing.allocator, .{}, .{}, &out);
    for (0..TestScan.h) |y| for (0..TestScan.w) |x|
        try std.testing.expectApproxEqRel(TestScan.truth(x, y), @as(f32, out[y * TestScan.w + x]), 0.01);
}

test "a monochrome sensor is used as it is, whatever the settings say" {
    var scan: TestScan = .{};
    var info = scan.fill(.{ 1, 1 });
    info.mono = true;
    info.cfa = @splat(1);
    const src: Source = .init(info, null);
    try std.testing.expectEqual([2]f32{ 1, 1 }, .{ src.gain_r, src.gain_b });
    const optics: Optics = .{ .ca = true, .red = .{ 1.01, 0, 0, 0 }, .blue = .{ 0.99, 0, 0, 0 } };
    var out: [TestScan.w * TestScan.h]f16 = undefined;
    for ([_]Settings{ .{}, .{ .mode = .color, .wb_r = 3, .wb_b = 2 } }) |set| {
        try src.render(std.testing.allocator, set, optics, &out);
        for (0..TestScan.h) |y| for (0..TestScan.w) |x|
            try std.testing.expectApproxEqRel(TestScan.truth(x, y), @as(f32, out[y * TestScan.w + x]), 0.001);
    }
}

test "color mode with matching white balance agrees on neutral film" {
    var scan: TestScan = .{};
    const src: Source = .init(scan.fill(.{ 0.5, 0.8 }), null);
    var out: [TestScan.w * TestScan.h]f16 = undefined;
    try src.render(std.testing.allocator, .{ .mode = .color, .wb_r = 2, .wb_b = 1.25 }, .{}, &out);
    for (2..TestScan.h - 2) |y| for (2..TestScan.w - 2) |x|
        try std.testing.expectApproxEqRel(TestScan.truth(x, y), @as(f32, out[y * TestScan.w + x]), 0.01);
    const wb = src.pickWhiteBalance(100, 100).?;
    try std.testing.expectApproxEqRel(@as(f32, 2), wb[0], 0.02);
    try std.testing.expectApproxEqRel(@as(f32, 1.25), wb[1], 0.02);
}

test "in color, each channel is what a mix of it alone gives" {
    for (std.enums.values(Demosaic)) |way| try eachChannelAlone(way);
}

fn eachChannelAlone(way: Demosaic) !void {
    var scan: TestScan = .{};
    const src: Source = .init(scan.fill(.{ 0.5, 0.8 }), null);
    const n = TestScan.w * TestScan.h;
    const S = struct {
        var planes: [3][n]f16 = undefined;
        var alone: [n]f16 = undefined;
    };
    const optics: Optics = .{ .vignette = .{ -0.4, 0, 0 }, .vignetting = 1 };
    var set: Settings = .{ .mode = .color, .wb_r = 1.7, .wb_b = 1.25, .demosaic = way };
    try src.renderColors(std.testing.allocator, set, optics, .{ &S.planes[0], &S.planes[1], &S.planes[2] });
    for (&S.planes, 0..) |*plane, channel| {
        set.mix = @splat(0);
        set.mix[channel] = 1;
        try src.render(std.testing.allocator, set, optics, &S.alone);
        for (plane, S.alone) |a, b| try std.testing.expectApproxEqRel(@as(f32, b), @as(f32, a), 0.002);
    }
}

test "a scan in color keeps its three colors, and is their average in monochrome" {
    const w = 6;
    const h = 4;
    var three: [w * h * 3]u16 = undefined;
    var one: [w * h]u16 = undefined;
    for (&one, 0..) |*v, i| {
        for (three[i * 3 ..][0..3], [3]u16{ 1100, 2200, 3300 }) |*o, first| o.* = @intCast(first + 300 * i);
        v.* = three[i * 3 + 1];
    }
    var info = std.mem.zeroes(c.FcRawInfo);
    info.width = w;
    info.height = h;
    info.stride = w;
    info.data = &one;
    info.colors = &three;
    info.colors_black = .{ 100, 200, 300 };
    info.black = @splat(200);
    info.white = 20200;
    info.cfa = @splat(1);
    info.mono = true;
    var src: Source = .init(info, null);
    try std.testing.expect(src.hasColors());
    var out: [3][w * h]f16 = undefined;
    try src.renderColors(std.testing.allocator, .{ .sensor = .scan, .wb_r = 2, .wb_b = 1 }, .{ .ca = true }, .{ &out[0], &out[1], &out[2] });
    for (0..w * h) |i| for (&out, [3]f32{ 2, 1, 1 }, 0..) |*plane, wb, channel| {
        const black = info.colors_black[channel];
        const want = wb * (@as(f32, @floatFromInt(three[i * 3 + channel])) - black) / (info.white - black);
        try std.testing.expectApproxEqRel(want, @as(f32, plane[i]), 0.002);
    };
    try src.render(std.testing.allocator, .{ .sensor = .scan, .mode = .color, .wb_r = 2 }, .{}, &out[0]);
    for (out[0], out[1]) |mono, green| try std.testing.expectApproxEqRel(@as(f32, green), @as(f32, mono), 0.002);
    src.info.colors = null;
    try std.testing.expect(!src.hasColors());
}

test "lateral CA is realigned and falloff undone" {
    const w = TestScan.w;
    const h = TestScan.h;
    // Red magnified by 1%, blue shrunk by 1%, over a pattern fine enough to
    // show it, with the light falling off towards the corners.
    const optics: Optics = .{ .ca = true, .red = .{ 1.01, 0, 0, 0 }, .blue = .{ 0.99, 0, 0, 0 }, .vignette = .{ -0.4, 0, 0 }, .vignetting = 1 };
    const scene = struct {
        fn at(x: f32, y: f32) f32 {
            return 0.4 + 0.1 * @sin(x / 9) * @cos(y / 11);
        }
    };
    var scan: TestScan = .{};
    var info = scan.fill(.{ 1, 1 });
    for (0..h) |y| for (0..w) |x| {
        const scales = [3]f32{ 1.01, 1, 0.99 };
        const scale = scales[info.cfa[(y & 1) * 2 + (x & 1)]];
        const dx = (@as(f32, @floatFromInt(x)) + 0.5 - w / 2) / scale;
        const dy = (@as(f32, @floatFromInt(y)) + 0.5 - h / 2) / scale;
        // Falloff goes by the ray, as in the profiles: it is measured in green.
        const r2 = (dx * dx + dy * dy) * 4 / (w * w + h * h);
        scan.data[y * w + x] = @intFromFloat(256 + 65279 * (1 - 0.4 * r2) * scene.at(dx, dy));
    };
    info.data = &scan.data;
    var src: Source = .init(info, null);
    src.gains = @splat(@splat(.{ 1, 1 }));
    var out: [w * h]f16 = undefined;
    const worst = struct {
        fn of(pixels: []const f16) f32 {
            var e: f32 = 0;
            for (4..h - 4) |y| for (4..w - 4) |x| {
                const want = scene.at(@as(f32, @floatFromInt(x)) + 0.5 - w / 2, @as(f32, @floatFromInt(y)) + 0.5 - h / 2);
                e = @max(e, @abs(pixels[y * w + x] / want - 1));
            };
            return e;
        }
    };
    try src.render(std.testing.allocator, .{}, optics, &out);
    try std.testing.expect(worst.of(&out) < 0.006);
    var without = optics;
    without.ca = false;
    try src.render(std.testing.allocator, .{}, without, &out);
    try std.testing.expect(worst.of(&out) > 0.02);
}
