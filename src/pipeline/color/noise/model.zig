//! How strong the noise of a picture is, by the light: measured in the picture itself.
const std = @import("std");
const simd = @import("../../../core/simd.zig");
const sensor = @import("../../../resources/sensor/source.zig");
const noise = @import("noise.zig");
const Block = @import("cosines.zig").Block;
const transform = @import("cosines.zig");
const F = simd.F;

/// The photosites or pixels of a source as cells.
pub const Cells = struct {
    src: *const sensor.Source,
    w: usize,
    h: usize,
    /// Channels of a cell.
    n: usize,
    /// Which color each channel is, and the black level there.
    colors: [noise.most]u8,
    black: [noise.most]f32,

    /// Null if there are no colors.
    pub fn of(src: *const sensor.Source) ?Cells {
        const i = &src.info;
        if (!i.mono) return .{ .src = src, .w = i.width / 2, .h = i.height / 2, .n = 4, .colors = i.cfa, .black = i.black };
        if (i.colors == null) return null;
        return .{ .src = src, .w = i.width, .h = i.height, .n = 3, .colors = .{ 0, 1, 2, 0 }, .black = .{ i.colors_black[0], i.colors_black[1], i.colors_black[2], 0 } };
    }

    inline fn place(c: *const Cells, channel: usize, x: usize, y: usize) usize {
        if (c.n == 3) return (y * c.w + x) * 3 + channel;
        return (2 * y + (channel >> 1)) * c.src.info.stride + 2 * x + (channel & 1);
    }
    fn values(c: *const Cells) [*]const u16 {
        return if (c.n == 3) c.src.info.colors else c.src.info.data;
    }

    /// Eight in a row, above black.
    pub inline fn lanes(c: *const Cells, channel: usize, x: usize, y: usize) F {
        const all = c.values() + c.place(channel, x, y);
        const step: usize = if (c.n == 3) 3 else 2;
        var out: [simd.n]u16 = undefined;
        inline for (0..simd.n) |k| out[k] = all[k * step];
        return @as(F, @floatFromInt(@as(@Vector(simd.n, u16), out))) - simd.splat(c.black[channel]);
    }

    /// The first color channel each one is turned into is how light the cell is. The
    /// matrix has no scale, so noise of 1 stays noise of 1.
    pub inline fn mix(n: usize, v: [noise.most]F) [noise.most]F {
        if (n == 4) {
            const a = v[0] + v[3];
            const b = v[1] + v[2];
            return .{ (a + b) * simd.splat(0.5), (v[0] - v[3]) * simd.splat(half), (a - b) * simd.splat(0.5), (v[1] - v[2]) * simd.splat(half) };
        }
        return .{ (v[0] + v[1] + v[2]) * simd.splat(third), (v[0] - v[2]) * simd.splat(half), (v[0] + v[2] - v[1] - v[1]) * simd.splat(sixth), simd.splat(0) };
    }
    pub inline fn unmix(n: usize, v: [noise.most]F) [noise.most]F {
        if (n == 4) {
            const a = (v[0] + v[2]) * simd.splat(0.5);
            const b = (v[0] - v[2]) * simd.splat(0.5);
            const d = v[1] * simd.splat(half);
            const e = v[3] * simd.splat(half);
            return .{ a + d, b + e, b - e, a - d };
        }
        const light = v[0] * simd.splat(third);
        const d = v[1] * simd.splat(half);
        const e = v[2] * simd.splat(sixth);
        return .{ light + d + e, light - e - e, light - d + e, simd.splat(0) };
    }
    const half = 1.0 / @sqrt(2.0);
    const third = 1.0 / @sqrt(3.0);
    const sixth = 1.0 / @sqrt(6.0);
};

/// How strong the noise of a color is: its variance is `gain` times the light plus
/// `floor`, in the numbers of the file.
pub const Line = struct {
    gain: f32 = 0,
    floor: f32 = 1,

    pub fn at(l: Line, light: f32) f32 {
        return @sqrt(l.gain * @max(0, light) + l.floor);
    }
};

/// The noise of a picture, in red, green and blue.
pub const Model = struct {
    lines: [3]Line = @splat(.{}),

    /// Null without colors, or if the picture is too small or all of it is blown out.
    pub fn measure(gpa: std.mem.Allocator, src: *const sensor.Source) !?Model {
        const cells = Cells.of(src) orelse return null;
        if (cells.w < 4 * transform.side or cells.h < 4 * transform.side) return null;
        var out: Model = .{};
        var found: [3]bool = @splat(false);
        for (0..3) |color| if (try lineOf(gpa, &cells, @intCast(color))) |l| {
            out.lines[color] = l;
            found[color] = true;
        };
        // One that is all black or blown out is like another.
        const any = for (found, 0..) |f, i| {
            if (f) break i;
        } else return null;
        for (&out.lines, found) |*l, f| if (!f) {
            l.* = out.lines[if (found[1]) 1 else any];
        };
        return out;
    }

    pub const Sample = struct {
        light: f32,
        /// Contrast that may be of the picture, and that which hardly is.
        coarse: f32,
        fine: f32,

        fn darker(_: void, a: Sample, b: Sample) bool {
            return a.light < b.light;
        }
        fn calmer(_: void, a: Sample, b: Sample) bool {
            return a.coarse < b.coarse;
        }
    };
    const bins = 40;

    fn lineOf(gpa: std.mem.Allocator, cells: *const Cells, color: u8) !?Line {
        const range = cells.src.info.white;
        const wanted = 120_000;
        const step = @max(transform.side, @as(usize, @intFromFloat(@sqrt(@as(f64, @floatFromInt(cells.w * cells.h)) / wanted))));
        var samples: std.ArrayList(Sample) = .empty;
        defer samples.deinit(gpa);
        for (0..cells.n) |channel| {
            if (cells.colors[channel] != color) continue;
            const black = cells.black[channel];
            const top = (range - black) * 0.9;
            var y: usize = 0;
            while (y + transform.side <= cells.h) : (y += step) {
                var x: usize = 0;
                while (x + transform.side <= cells.w) : (x += step) {
                    var block: Block = undefined;
                    var hi = -std.math.inf(f32);
                    var lo = std.math.inf(f32);
                    for (&block, 0..) |*row, k| {
                        row.* = cells.lanes(channel, x, y + k);
                        hi = @max(hi, @reduce(.Max, row.*));
                        lo = @min(lo, @reduce(.Min, row.*));
                    }
                    // Cut off at either end, the noise would seem weaker.
                    if (hi >= top or lo <= -black) continue;
                    try samples.append(gpa, sampleOf(&block));
                }
            }
        }
        const all = samples.items;
        if (all.len < 200) return null;
        std.mem.sort(Sample, all, {}, Sample.darker);
        const count = @min(bins, all.len / 50);
        var light: [bins]f32 = undefined;
        var power: [bins]f32 = undefined;
        for (0..count) |i| {
            const some = all[all.len * i / count .. all.len * (i + 1) / count];
            light[i] = 0;
            for (some) |s| light[i] += s.light / @as(f32, @floatFromInt(some.len));
            power[i] = calmest(some);
        }
        return fit(light[0..count], power[0..count]);
    }

    /// What is fine in the places with the least of what is coarse. Noise has as much of
    /// either, each by itself, so that choosing by one leaves the other as it is.
    pub fn calmest(some: []Sample) f32 {
        std.mem.sort(Sample, some, {}, Sample.calmer);
        const n = @max(@min(some.len, 12), some.len / 12);
        var sum: f64 = 0;
        for (some[0..n]) |s| sum += s.fine;
        return @floatCast(sum / @as(f64, @floatFromInt(n)));
    }

    pub fn sampleOf(block: *const Block) Sample {
        var b = block.*;
        transform.forward(&b);
        var coarse: f32 = 0;
        var fine: f32 = 0;
        for (b, 0..) |row, i| {
            const all = row * row;
            const is_fine = fine_mask[i];
            fine += @reduce(.Add, @select(f32, is_fine, all, simd.splat(0)));
            coarse += @reduce(.Add, @select(f32, is_fine, simd.splat(0), all));
        }
        const dc = b[0][0];
        return .{ .light = dc / transform.side, .coarse = coarse - dc * dc, .fine = fine / fine_count };
    }
    const fine_from = 9;
    const fine_mask: [transform.side]simd.B = blk: {
        var out: [transform.side]simd.B = undefined;
        for (&out, 0..) |*row, i| {
            var r: [transform.side]bool = undefined;
            for (&r, 0..) |*v, j| v.* = i + j >= fine_from;
            row.* = r;
        }
        break :blk out;
    };
    const fine_count = 21.0;

    /// A line through them. Where all of the picture is full of detail it is in the
    /// noise as well, so what is above counts less and less.
    fn fit(light: []const f32, power: []const f32) Line {
        var out: Line = .{};
        var weight: [bins]f64 = undefined;
        for (weight[0..power.len], power) |*w, v| w.* = 1 / @max(1e-6, @as(f64, v) * v);
        for (0..12) |_| {
            var s: [5]f64 = @splat(0);
            for (light, power, weight[0..power.len]) |x_, y, w| {
                const x: f64 = @max(0, x_);
                for (&s, [5]f64{ 1, x, x * x, y, x * y }) |*o, v| o.* += w * v;
            }
            const det = s[0] * s[2] - s[1] * s[1];
            var gain = if (det > 1e-12 * s[0] * s[2]) (s[0] * s[4] - s[1] * s[3]) / det else 0;
            var base = (s[3] - gain * s[1]) / s[0];
            if (gain < 0) {
                gain = 0;
                base = s[3] / s[0];
            } else if (base < 0) {
                base = 0;
                gain = s[4] / @max(1e-12, s[2]);
            }
            out = .{ .gain = @floatCast(gain), .floor = @floatCast(base) };
            for (light, power, weight[0..power.len]) |x, y, *w| {
                const line = @max(1e-6, gain * @max(0, x) + base);
                const over = y / line;
                w.* = 1 / (line * line) / (if (over > 1.05) std.math.pow(f64, over / 1.05, 6) else 1);
            }
        }
        // Whole numbers alone make a little, and the curve needs some slope at black.
        out.floor = @max(out.floor, 1.0 / 12.0, out.gain * out.gain / 4);
        return out;
    }
};

/// Bends the light of a color so that noise is 1 everywhere, and back.
pub const Curve = struct {
    line: Line,
    /// Value at black, and what each unit below it adds.
    zero: f32,
    slope: f32,
    /// What to add on the way back to what had its noise taken away: the mean of bent
    /// values isn't the bent mean.
    shift: [size + 2]f32,
    step: f32,

    const size = 1024;

    pub fn of(line: Line, white: f32) Curve {
        var c: Curve = .{ .line = line, .zero = 0, .slope = 1 / @sqrt(line.floor), .shift = undefined, .step = 1 };
        if (line.gain > 0) c.zero = 2 / line.gain * @sqrt(line.floor);
        const top = c.bend(white);
        c.step = (top - c.zero) / size;
        for (&c.shift, 0..) |*s, i| {
            const want = c.zero + c.step * @as(f32, @floatFromInt(i));
            // Find the light whose noisy values have this mean.
            var x = c.unbend(want);
            for (0..8) |_| x += (want - c.mean(x)) * line.at(x);
            s.* = x - c.unbend(want);
        }
        return c;
    }

    fn mean(c: *const Curve, x: f32) f32 {
        var sum: f32 = 0;
        var all: f32 = 0;
        var t: f32 = -4;
        while (t <= 4) : (t += 0.25) {
            const w = @exp(-t * t / 2);
            sum += w * c.bend(x + t * c.line.at(x));
            all += w;
        }
        return sum / all;
    }

    fn bend(c: *const Curve, x: f32) f32 {
        return c.bendLanes(simd.splat(x))[0];
    }
    fn unbend(c: *const Curve, v: f32) f32 {
        return c.unbendLanes(simd.splat(v))[0];
    }
    pub inline fn bendLanes(c: *const Curve, x: F) F {
        const below = simd.splat(c.zero) + @min(x, simd.splat(0)) * simd.splat(c.slope);
        if (c.line.gain <= 0) return x * simd.splat(c.slope);
        const above = simd.splat(2 / c.line.gain) * @sqrt(@max(x, simd.splat(0)) * simd.splat(c.line.gain) + simd.splat(c.line.floor));
        return @select(f32, x < simd.splat(0), below, above);
    }
    pub inline fn unbendLanes(c: *const Curve, v: F) F {
        const below = (v - simd.splat(c.zero)) / simd.splat(c.slope);
        if (c.line.gain <= 0) return below;
        const k = v * simd.splat(c.line.gain / 2);
        const above = (k * k - simd.splat(c.line.floor)) / simd.splat(c.line.gain);
        return @select(f32, v < simd.splat(c.zero), below, above);
    }
    pub inline fn shiftLanes(c: *const Curve, v: F) F {
        const at = simd.clamp((v - simd.splat(c.zero)) / simd.splat(c.step), 0, size);
        const i: simd.U = @intFromFloat(at);
        const t = at - @as(F, @floatFromInt(i));
        return simd.lerp(simd.gather(f32, &c.shift, i), simd.gather(f32, &c.shift, i + @as(simd.U, @splat(1))), t);
    }
};
