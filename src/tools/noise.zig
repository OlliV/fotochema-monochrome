//! Takes away the noise of the sensor, for digital pictures in color. This is the standard
//! way of finding it; the one with AI is in denoiser.zig, and only differs in `find`.
//!
//! It works on what the photosites measured, before anything else is done to it.
//! Only there is noise simple: each photosite has its own, and how strong it is
//! depends on nothing but the light and the camera's amplification. How, is measured
//! in the picture itself, so there is no table of cameras and nothing to tune.
//!
//! The steps:
//!
//! 1. `Model.measure` finds how noise grows with the light, from the calmest places.
//! 2. `Curve` bends the values so that noise is equally strong everywhere, 1.
//! 3. The mosaic is taken apart into cells of two by two, and the four values of each
//!    turned into how light the cell is and three differences in color.
//! 4. Blocks of 8 by 8 cells that look alike are found near each other, and what they
//!    have in common is kept (BM3D: Dabov and others, 2007). First roughly, to have
//!    something to go by, and then again by that.
//! 5. The same is done before in smaller copies, as blotches are larger than a block.
//!
//! The result is the noise, kept apart for light and color, so that taking away more or
//! less of either only takes a moment.
const std = @import("std");
const parallel = @import("../parallel.zig");
const simd = @import("../simd.zig");
const mono = @import("../mono.zig");
const Progress = @import("../progress.zig").Progress;
const Text = @import("lens/correction.zig").Text;
const F = simd.F;

/// Changing these is a matter of a moment, but for `detail`.
pub const Settings = struct {
    enabled: bool = false,
    /// How much of the noise in light and dark to take away, 0 to 1...
    luminance: f32 = 0.6,
    /// ...and of that in color.
    color: f32 = 1,
    /// What to do about what may be either, 0 to 1: more keeps it.
    detail: f32 = usual_detail,
    /// Whether to find the noise with a neural network (denoiser.zig), which has no use
    /// for `detail`.
    ai: bool = false,
    /// Which one, by the `id` in network.m, so that the picture stays as it is when there are
    /// newer ones. Kept while `ai` is off. Empty for the first there was.
    model: ModelName = .{},

    pub fn use(s: Settings) Use {
        const clamp = std.math.clamp;
        const out: Use = .{ .luminance = clamp(s.luminance, 0, 1), .color = clamp(s.color, 0, 1), .detail = if (s.ai) usual_detail else clamp(s.detail, 0, 1), .ai = s.ai, .model = if (s.ai) s.model else .{} };
        return if (s.enabled and (out.luminance > 0 or out.color > 0)) out else .{};
    }

    /// For noise that is this strong in the finished picture, in tones, as the root of the
    /// mean square. Some is left in light and dark, about what a clean picture has, or
    /// surfaces look like plastic. What can hardly be seen is better left alone.
    pub fn suited(visible: f32) Settings {
        const left = 0.004;
        const round = struct {
            fn round(v: f32) f32 {
                return @round(v * 20) / 20;
            }
        }.round;
        return .{
            .enabled = true,
            .luminance = round(std.math.clamp(1 - left / @max(visible, 1e-6), 0, 0.85)),
            .color = round(std.math.clamp(visible / left, 0, 1)),
        };
    }
};

/// What the scan depends on. All 0 if there is nothing to do.
pub const Use = struct {
    luminance: f32 = 0,
    color: f32 = 0,
    detail: f32 = 0,
    ai: bool = false,
    model: ModelName = .{},

    pub fn isNone(u: Use) bool {
        return u.luminance == 0 and u.color == 0;
    }
    /// Whether the same noise does for both.
    pub fn isAlike(u: Use, other: Use) bool {
        return u.detail == other.detail and u.ai == other.ai and std.mem.eql(u8, u.model.slice(), other.model.slice());
    }
};

pub const usual_detail = 0.5;
/// As it is saved. One that is too long would make the whole file unreadable.
pub const ModelName = Text(64);

/// Why the noise was found without AI though it was wanted.
pub const StandIn = enum { no_model, unknown_model, no_mosaic, failed };

/// What is there of each cell: two greens with color filters, or one.
pub const most = 4;
/// Cells along each side of a block.
const side = 8;
const Block = [side]F;
/// Most blocks that are put together.
const together = 16;
/// Blocks start this many cells apart.
const stride = 4;
/// How far to look for others like it.
const reach = 12;
/// A tile is worked on alone, with a margin that the next ones have as well.
const tile = 256;
const margin = 32;
const levels = 4;
/// What is weaker than this many times the noise is taken for noise, in the first round.
const threshold = 2.7;
/// Each smaller copy counts noise as this much weaker than the one before. At full strength
/// they take away faint colors along with the blotches.
const ease = 0.65;
/// How much blocks may differ, as the mean of squares, to be put together: in the first
/// round with the noise of both, and then without.
const alike = [2]f32{ 3.2, 0.5 };
/// How far a photosite is beyond all around it to be a broken one.
pub const spark = 4;

// ------------------------------------------------------------- the values

/// The photosites or pixels of a source as cells.
pub const Cells = struct {
    src: *const mono.Source,
    w: usize,
    h: usize,
    /// Channels of a cell.
    n: usize,
    /// Which color each channel is, and the black level there.
    colors: [most]u8,
    black: [most]f32,

    /// Null if there are no colors.
    pub fn of(src: *const mono.Source) ?Cells {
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
    pub inline fn mix(n: usize, v: [most]F) [most]F {
        if (n == 4) {
            const a = v[0] + v[3];
            const b = v[1] + v[2];
            return .{ (a + b) * simd.splat(0.5), (v[0] - v[3]) * simd.splat(half), (a - b) * simd.splat(0.5), (v[1] - v[2]) * simd.splat(half) };
        }
        return .{ (v[0] + v[1] + v[2]) * simd.splat(third), (v[0] - v[2]) * simd.splat(half), (v[0] + v[2] - v[1] - v[1]) * simd.splat(sixth), simd.splat(0) };
    }
    inline fn unmix(n: usize, v: [most]F) [most]F {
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

// ------------------------------------------------------------ measuring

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
    pub fn measure(gpa: std.mem.Allocator, src: *const mono.Source) !?Model {
        const cells = Cells.of(src) orelse return null;
        if (cells.w < 4 * side or cells.h < 4 * side) return null;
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

    const Sample = struct {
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
        const step = @max(side, @as(usize, @intFromFloat(@sqrt(@as(f64, @floatFromInt(cells.w * cells.h)) / wanted))));
        var samples: std.ArrayList(Sample) = .empty;
        defer samples.deinit(gpa);
        for (0..cells.n) |channel| {
            if (cells.colors[channel] != color) continue;
            const black = cells.black[channel];
            const top = (range - black) * 0.9;
            var y: usize = 0;
            while (y + side <= cells.h) : (y += step) {
                var x: usize = 0;
                while (x + side <= cells.w) : (x += step) {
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
    fn calmest(some: []Sample) f32 {
        std.mem.sort(Sample, some, {}, Sample.calmer);
        const n = @max(@min(some.len, 12), some.len / 12);
        var sum: f64 = 0;
        for (some[0..n]) |s| sum += s.fine;
        return @floatCast(sum / @as(f64, @floatFromInt(n)));
    }

    fn sampleOf(block: *const Block) Sample {
        var b = block.*;
        forward(&b);
        var coarse: f32 = 0;
        var fine: f32 = 0;
        for (b, 0..) |row, i| {
            const all = row * row;
            const is_fine = fine_mask[i];
            fine += @reduce(.Add, @select(f32, is_fine, all, simd.splat(0)));
            coarse += @reduce(.Add, @select(f32, is_fine, simd.splat(0), all));
        }
        const dc = b[0][0];
        return .{ .light = dc / side, .coarse = coarse - dc * dc, .fine = fine / fine_count };
    }
    const fine_from = 9;
    const fine_mask: [side]simd.B = blk: {
        var out: [side]simd.B = undefined;
        for (&out, 0..) |*row, i| {
            var r: [side]bool = undefined;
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
    inline fn unbendLanes(c: *const Curve, v: F) F {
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

// -------------------------------------------------------------- the result

/// The noise of a picture.
pub const Found = struct {
    model: Model,
    /// How it was wanted, and what was in the way of AI.
    detail: f32,
    ai: bool = false,
    model_name: ModelName = .{},
    stand_in: ?StandIn = null,
    w: usize,
    h: usize,
    n: usize,
    /// What to take away from the bent values, as `Cells.mix` has them.
    planes: [most][]f16,
    /// The largest number in the file.
    top: f32,

    pub fn deinit(f: Found) void {
        std.heap.page_allocator.free(f.planes[0].ptr[0 .. f.n * f.w * f.h]);
    }

    /// The source without the noise. It has values of its own, in a larger range if there
    /// is room, as those of the file may be too coarse for what has no noise.
    pub fn without(f: *const Found, src: *const mono.Source, use: Use) !mono.Flattened {
        const cells = Cells.of(src).?;
        const info = &src.info;
        const w: usize = info.width;
        const len = if (cells.n == 3) w * info.height * 3 else w * info.height;
        // Straight from the system, as it is large.
        const data = try std.heap.page_allocator.alloc(u16, len);
        const k = 65535 / @max(1, f.top);
        const gpa = std.heap.page_allocator;
        const curves = try gpa.create([3]Curve);
        defer gpa.destroy(curves);
        for (curves, f.model.lines) |*c, l| c.* = .of(l, f.top);
        const job: Apply = .{ .f = f, .cells = &cells, .curves = curves, .use = use, .scale = k, .out = data };
        parallel.balanced(cells.h, job, Apply.run);
        if (cells.n == 4) job.edges();
        var out: mono.Flattened = .{ .source = src.*, .data = data };
        out.source.raw = null;
        const o = &out.source.info;
        for (&o.black) |*b| b.* *= k;
        for (&o.colors_black) |*b| b.* *= k;
        o.white *= k;
        if (cells.n == 3) o.colors = data.ptr else {
            o.data = data.ptr;
            o.stride = @intCast(w);
        }
        return out;
    }
};

const Apply = struct {
    f: *const Found,
    cells: *const Cells,
    curves: *const [3]Curve,
    use: Use,
    scale: f32,
    out: []u16,

    fn run(a: Apply, y0: usize, y1: usize) void {
        const c = a.cells;
        const n = c.n;
        const step: usize = if (n == 3) 3 else 2;
        // How much of the noise is left in a photosite, of which the curve has to know.
        const left = [2]f32{ 1 - a.use.luminance, 1 - a.use.color };
        const count: f32 = @floatFromInt(n);
        const calm = 1 - (left[0] * left[0] + (count - 1) * left[1] * left[1]) / count;
        for (y0..y1) |y| {
            var at: usize = 0;
            while (at < c.w) : (at += simd.n) {
                const x = @min(at, c.w - simd.n);
                var noise: [most]F = @splat(simd.splat(0));
                for (noise[0..n], 0..) |*v, ch| {
                    const some: @Vector(simd.n, f16) = a.f.planes[ch][y * c.w + x ..][0..simd.n].*;
                    v.* = @as(F, @floatCast(some)) * simd.splat(if (ch == 0) a.use.luminance else a.use.color);
                }
                const parts = Cells.unmix(n, noise);
                for (0..n) |ch| {
                    const curve = &a.curves[c.colors[ch]];
                    const was = c.lanes(ch, x, y);
                    const v = curve.bendLanes(was) - parts[ch];
                    const clean = curve.unbendLanes(v) + curve.shiftLanes(v) * simd.splat(calm);
                    // What is full stays full, or blown highlights would get a color.
                    const full = c.src.info.white - c.black[ch];
                    // But a photosite that is full on its own is a broken one.
                    const keep = simd.clamp((was / simd.splat(full) - simd.splat(0.92)) * simd.splat(20), 0, 1) *
                        simd.clamp((clean / simd.splat(full) - simd.splat(0.4)) * simd.splat(5), 0, 1);
                    const new = (simd.lerp(clean, was, keep) + simd.splat(c.black[ch])) * simd.splat(a.scale);
                    const whole: [simd.n]u16 = @as(@Vector(simd.n, u16), @intFromFloat(simd.clamp(@round(new), 0, 65535)));
                    const first = if (n == 3) (y * c.w + x) * 3 + ch else (2 * y + (ch >> 1)) * c.src.info.width + 2 * x + (ch & 1);
                    for (whole, 0..) |v_, k| a.out[first + k * step] = v_;
                }
            }
        }
    }

    /// A last row or column that is in no cell.
    fn edges(a: Apply) void {
        const i = &a.cells.src.info;
        const w: usize = i.width;
        for (0..i.height) |y| {
            var x: usize = if (y / 2 < a.cells.h) 2 * a.cells.w else 0;
            while (x < w) : (x += 1) a.out[y * w + x] = @intFromFloat(@min(65535, @round(@as(f32, @floatFromInt(i.data[y * i.stride + x])) * a.scale)));
        }
    }
};

/// Finds the noise. Takes a few seconds for a large picture. Null if there are no colors, or
/// too little of a picture.
pub fn find(gpa: std.mem.Allocator, src: *const mono.Source, detail: f32, progress: *Progress) !?Found {
    const cells = Cells.of(src) orelse return null;
    try progress.stage(30, 1);
    const model = try Model.measure(gpa, src) orelse return null;
    const pages = std.heap.page_allocator;
    var pyramid: [levels]Level = undefined;
    var made: usize = 0;
    defer for (pyramid[0..made]) |l| pages.free(l.all);
    while (made < levels) : (made += 1) {
        const w = cells.w >> @intCast(made);
        const h = cells.h >> @intCast(made);
        if (made > 0 and @min(w, h) < 4 * side) break;
        pyramid[made] = .{ .w = w, .h = h, .n = cells.n, .all = try pages.alloc(f32, w * h * cells.n) };
    }
    const top = blk: {
        const curves = try gpa.create([3]Curve);
        defer gpa.destroy(curves);
        for (curves, model.lines) |*c, l| c.* = .of(l, 65535);
        var largest: std.atomic.Value(u32) = .init(0);
        parallel.balanced(cells.h, Load{ .cells = &cells, .curves = curves, .to = &pyramid[0], .top = &largest }, Load.run);
        break :blk largest.load(.monotonic);
    };
    for (1..made) |i| parallel.balanced(pyramid[i].h, Halve{ .from = &pyramid[i - 1], .to = &pyramid[i] }, Halve.run);

    const all = try pages.alloc(f16, cells.w * cells.h * cells.n);
    errdefer pages.free(all);
    var i = made;
    var total: usize = 0;
    for (pyramid[0..made]) |l| total += l.w * l.h;
    var before: usize = 0;
    while (i > 0) {
        i -= 1;
        const l = &pyramid[i];
        l.scales(src.info.finished, try l.strengths(gpa));
        before += l.w * l.h;
        const tiles_x = std.math.divCeil(usize, l.w, tile) catch unreachable;
        const tiles_y = std.math.divCeil(usize, l.h, tile) catch unreachable;
        try progress.stage(@intCast(30 + 970 * before / total), tiles_x * tiles_y);
        var failed: std.atomic.Value(bool) = .init(false);
        // The noise goes where the picture was, as nobody needs that afterwards. But the
        // tiles next to it still do, so that has to wait.
        const noise = if (i == 0) null else try pages.alloc(f32, l.all.len);
        errdefer if (noise) |p| pages.free(p);
        const job: Work = .{ .level = l, .coarser = if (i + 1 < made) &pyramid[i + 1] else null, .apart = if (cells.n == 4) 0.25 / @as(f32, @floatFromInt(@as(u32, 1) << @intCast(i))) else 0, .keep = strengthFor(detail) * std.math.pow(f32, ease, @floatFromInt(i)), .noise = noise orelse &.{}, .last = all, .progress = progress, .failed = &failed, .tiles_x = tiles_x };
        parallel.balanced(tiles_x * tiles_y, job, Work.run);
        if (failed.load(.monotonic)) return error.OutOfMemory;
        if (progress.stopped.load(.monotonic)) return error.Stopped;
        if (noise) |p| {
            pages.free(l.all);
            l.all = p;
        }
    }
    var out: Found = .{ .model = model, .detail = detail, .w = cells.w, .h = cells.h, .n = cells.n, .planes = @splat(&.{}), .top = @floatFromInt(@max(top, @as(u32, @intFromFloat(@min(65535, src.info.white))))) };
    for (out.planes[0..cells.n], 0..) |*p, ch| p.* = all[ch * cells.w * cells.h ..][0 .. cells.w * cells.h];
    return out;
}

/// How much stronger noise counts than it is.
fn strengthFor(detail: f32) f32 {
    return @exp2((0.5 - detail) * 1.2);
}

/// The picture in bent values, or a smaller copy. Once it is done, the noise in it.
const Level = struct {
    w: usize,
    h: usize,
    n: usize,
    all: []f32,
    /// How strong the noise of each channel is. 1 unless the file had something done to it.
    sigma: [most]f32 = @splat(1),

    fn plane(l: *const Level, ch: usize) []f32 {
        return l.all[ch * l.w * l.h ..][0 .. l.w * l.h];
    }

    fn strengths(l: *const Level, gpa: std.mem.Allocator) ![most]f32 {
        var out: [most]f32 = @splat(1);
        const step = @max(side, @as(usize, @intFromFloat(@sqrt(@as(f64, @floatFromInt(l.w * l.h)) / 60_000))));
        var samples: std.ArrayList(Model.Sample) = .empty;
        defer samples.deinit(gpa);
        for (out[0..l.n], 0..) |*o, ch| {
            samples.clearRetainingCapacity();
            const p = l.plane(ch);
            var y: usize = 0;
            while (y + side <= l.h) : (y += step) {
                var x: usize = 0;
                while (x + side <= l.w) : (x += step) {
                    var block: Block = undefined;
                    for (&block, 0..) |*row, k| row.* = p[(y + k) * l.w + x ..][0..side].*;
                    try samples.append(gpa, Model.sampleOf(&block));
                }
            }
            o.* = @sqrt(Model.calmest(samples.items));
        }
        return out;
    }

    /// The noise of a sensor is known well from the finest level. That of a finished picture
    /// may be of any size, as it was smoothed, sharpened, or made smaller.
    fn scales(l: *Level, finished: bool, measured: [most]f32) void {
        const range: [2]f32 = if (finished) .{ 0.3, 4 } else .{ 0.9, 1.15 };
        for (&l.sigma, measured) |*s, m| s.* = std.math.clamp(m, range[0], range[1]);
    }
};

const Load = struct {
    cells: *const Cells,
    curves: *const [3]Curve,
    to: *const Level,
    top: *std.atomic.Value(u32),

    fn run(j: Load, y0: usize, y1: usize) void {
        const c = j.cells;
        var top = simd.splat(0);
        for (y0..y1) |y| {
            var at: usize = 0;
            while (at < c.w) : (at += simd.n) {
                const x = @min(at, c.w - simd.n);
                var v: [most]F = @splat(simd.splat(0));
                for (v[0..c.n], 0..) |*o, ch| {
                    const light = c.lanes(ch, x, y);
                    top = @max(top, light + simd.splat(c.black[ch]));
                    o.* = j.curves[c.colors[ch]].bendLanes(light);
                }
                v = Cells.mix(c.n, v);
                for (v[0..c.n], 0..) |o, ch| j.to.plane(ch)[y * c.w + x ..][0..simd.n].* = o;
            }
        }
        _ = j.top.fetchMax(@intFromFloat(@reduce(.Max, top)), .monotonic);
    }
};

/// Half as wide and high. Values are twice the mean of four, so that noise stays 1.
const Halve = struct {
    from: *const Level,
    to: *const Level,

    fn run(j: Halve, y0: usize, y1: usize) void {
        for (0..j.to.n) |ch| {
            const from = j.from.plane(ch);
            const to = j.to.plane(ch);
            for (y0..y1) |y| {
                const a = from[2 * y * j.from.w ..][0..j.from.w];
                const b = from[(2 * y + 1) * j.from.w ..][0..j.from.w];
                for (to[y * j.to.w ..][0..j.to.w], 0..) |*o, x| o.* = (a[2 * x] + a[2 * x + 1] + b[2 * x] + b[2 * x + 1]) / 2;
            }
        }
    }
};

// ------------------------------------------------------------- the blocks

/// Cosine transform of the columns of a block, scaled so that noise stays as it is.
inline fn cosines(b: *Block) void {
    const s = simd.splat;
    const a0 = b[0] + b[7];
    const a7 = b[0] - b[7];
    const a1 = b[1] + b[6];
    const a6 = b[1] - b[6];
    const a2 = b[2] + b[5];
    const a5 = b[2] - b[5];
    const a3 = b[3] + b[4];
    const a4 = b[3] - b[4];
    const e0 = a0 + a3;
    const e3 = a0 - a3;
    const e1 = a1 + a2;
    const e2 = a1 - a2;
    b[0] = (e0 + e1) * s(c4);
    b[4] = (e0 - e1) * s(c4);
    b[2] = e3 * s(c2) + e2 * s(c6);
    b[6] = e3 * s(c6) - e2 * s(c2);
    b[1] = a7 * s(c1) + a6 * s(c3) + a5 * s(c5) + a4 * s(c7);
    b[3] = a7 * s(c3) - a6 * s(c7) - a5 * s(c1) - a4 * s(c5);
    b[5] = a7 * s(c5) - a6 * s(c1) + a5 * s(c7) + a4 * s(c3);
    b[7] = a7 * s(c7) - a6 * s(c5) + a5 * s(c3) - a4 * s(c1);
}
inline fn uncosines(b: *Block) void {
    const s = simd.splat;
    const p = (b[0] + b[4]) * s(c4);
    const q = (b[0] - b[4]) * s(c4);
    const r = b[2] * s(c2) + b[6] * s(c6);
    const t = b[2] * s(c6) - b[6] * s(c2);
    const e0 = p + r;
    const e3 = p - r;
    const e1 = q + t;
    const e2 = q - t;
    const o0 = b[1] * s(c1) + b[3] * s(c3) + b[5] * s(c5) + b[7] * s(c7);
    const o1 = b[1] * s(c3) - b[3] * s(c7) - b[5] * s(c1) - b[7] * s(c5);
    const o2 = b[1] * s(c5) - b[3] * s(c1) + b[5] * s(c7) + b[7] * s(c3);
    const o3 = b[1] * s(c7) - b[3] * s(c5) + b[5] * s(c3) - b[7] * s(c1);
    b.* = .{ e0 + o0, e1 + o1, e2 + o2, e3 + o3, e3 - o3, e2 - o2, e1 - o1, e0 - o0 };
}
const c1 = @cos(std.math.pi * 1.0 / 16.0) / 2.0;
const c2 = @cos(std.math.pi * 2.0 / 16.0) / 2.0;
const c3 = @cos(std.math.pi * 3.0 / 16.0) / 2.0;
const c4 = @cos(std.math.pi * 4.0 / 16.0) / 2.0;
const c5 = @cos(std.math.pi * 5.0 / 16.0) / 2.0;
const c6 = @cos(std.math.pi * 6.0 / 16.0) / 2.0;
const c7 = @cos(std.math.pi * 7.0 / 16.0) / 2.0;

inline fn turn(b: *Block) void {
    const lo = [8]i32{ 0, -1, 1, -2, 2, -3, 3, -4 };
    const hi = [8]i32{ 4, -5, 5, -6, 6, -7, 7, -8 };
    var a = b.*;
    // Three times the same shuffle of halves turns rows into columns.
    inline for (0..3) |_| {
        var t: Block = undefined;
        inline for (0..4) |i| {
            t[2 * i] = @shuffle(f32, a[i], a[i + 4], lo);
            t[2 * i + 1] = @shuffle(f32, a[i], a[i + 4], hi);
        }
        a = t;
    }
    b.* = a;
}

/// In both directions. The result lies on its side, which `backward` undoes.
fn forward(b: *Block) void {
    cosines(b);
    turn(b);
    cosines(b);
}
fn backward(b: *Block) void {
    uncosines(b);
    turn(b);
    uncosines(b);
}

/// Sums and differences across blocks. Twice is as before, but `count` times as large.
inline fn across(blocks: []Block) void {
    var gap: usize = 1;
    while (gap < blocks.len) : (gap *= 2) {
        var i: usize = 0;
        while (i < blocks.len) : (i += 2 * gap) for (i..i + gap) |k| {
            for (&blocks[k], &blocks[k + gap]) |*a, *b| {
                const p = a.*;
                a.* = p + b.*;
                b.* = p - b.*;
            }
        };
    }
}

/// Where to look for others, nearest first. Every place close by, and every second one
/// further away.
const offsets = blk: {
    @setEvalBranchQuota(100_000);
    var list: [(2 * reach + 1) * (2 * reach + 1)][2]i32 = undefined;
    var n: usize = 0;
    var y: i32 = -reach;
    while (y <= reach) : (y += 1) {
        var x: i32 = -reach;
        while (x <= reach) : (x += 1) {
            if (x == 0 and y == 0) continue;
            if (@max(@abs(x), @abs(y)) > 3 and (@mod(x, 2) != 0 or @mod(y, 2) != 0)) continue;
            list[n] = .{ x, y };
            n += 1;
        }
    }
    const out: [n][2]i32 = list[0..n].*;
    break :blk out;
};

/// Blocks count less at their edges when they are put together.
const window: Block = blk: {
    @setEvalBranchQuota(10_000);
    var out: Block = undefined;
    for (&out, 0..) |*row, i| {
        var r: [side]f32 = undefined;
        for (&r, 0..) |*v, j| v.* = bell(i) * bell(j);
        row.* = r;
    }
    break :blk out;
};
fn bell(i: comptime_int) f32 {
    const at = (@as(f32, i) - 3.5) / 4.0;
    return 0.35 + 0.65 * (1 - at * at);
}

/// What one thread needs for a tile.
const Room = struct {
    const wide = tile + 2 * margin;
    const Plane = [wide * wide]f32;
    noisy: [most]Plane,
    rough: [most]Plane,
    sum: [most]Plane,
    weight: [most]Plane,
    /// What was taken away from the noisy ones to line the colors up.
    moved: [most]Plane,
};

const Work = struct {
    level: *const Level,
    /// The next smaller one, which holds its noise.
    coarser: ?*const Level,
    /// How far the photosites of a cell are from its middle, in cells of this level. 0 if
    /// all are in the same place.
    apart: f32,
    /// How much stronger noise counts than it is.
    keep: f32,
    /// Where the noise goes: for the picture itself to `last`.
    noise: []f32,
    last: []f16,
    progress: *Progress,
    failed: *std.atomic.Value(bool),
    tiles_x: usize,

    fn run(j: Work, from: usize, to: usize) void {
        const room = std.heap.page_allocator.create(Room) catch return j.failed.store(true, .monotonic);
        defer std.heap.page_allocator.destroy(room);
        for (from..to) |i| {
            if (!j.progress.next()) return;
            j.one(room, i % j.tiles_x * tile, i / j.tiles_x * tile);
        }
    }

    /// A tile with its margins.
    const Part = struct { x0: usize, y0: usize, w: usize, h: usize };

    fn one(j: *const Work, room: *Room, tx: usize, ty: usize) void {
        const l = j.level;
        const x0 = tx -| margin;
        const y0 = ty -| margin;
        const p: Part = .{ .x0 = x0, .y0 = y0, .w = @min(l.w, tx + tile + margin) - x0, .h = @min(l.h, ty + tile + margin) - y0 };
        j.load(room, p);
        if (j.apart > 0) {
            soften(room, p);
            j.lineUp(room, p);
        }
        j.clean(room, p, false);
        finish(room, l.n, p, &room.rough);
        if (j.apart > 0) {
            // Again by something better. It has to be as it was for that.
            moveBack(room, p, &room.noisy);
            moveBack(room, p, &room.rough);
            j.lineUp(room, p);
            for (&room.rough, &room.moved) |*plane, *by| for (0..p.h) |y| {
                const at = y * Room.wide;
                for (plane[at..][0..p.w], by[at..][0..p.w]) |*v, m| v.* -= m;
            };
        }
        j.clean(room, p, true);
        finish(room, l.n, p, &room.sum);
        if (j.apart > 0) moveBack(room, p, &room.sum);
        for (0..l.n) |ch| {
            const was = l.plane(ch);
            for (ty..@min(l.h, ty + tile)) |y| {
                const clean_ = room.sum[ch][(y - y0) * Room.wide ..];
                for (tx..@min(l.w, tx + tile)) |x| {
                    const i = y * l.w + x;
                    const noise = was[i] - clean_[x - x0];
                    if (j.noise.len > 0) j.noise[ch * l.w * l.h + i] = noise else j.last[ch * l.w * l.h + i] = @floatCast(noise);
                }
            }
        }
    }

    /// The picture with the noise of the smaller copies taken away.
    fn load(j: *const Work, room: *Room, p: Part) void {
        const l = j.level;
        for (0..l.n) |ch| {
            const from = l.plane(ch);
            for (0..p.h) |y| {
                const row = room.noisy[ch][y * Room.wide ..][0..p.w];
                @memcpy(row, from[(p.y0 + y) * l.w + p.x0 ..][0..p.w]);
                const s = j.coarser orelse continue;
                const small = s.plane(ch);
                const fy = @max(0, (@as(f32, @floatFromInt(p.y0 + y)) - 0.5) / 2);
                const iy = @min(s.h - 1, @as(usize, @intFromFloat(fy)));
                const ty = fy - @floor(fy);
                const a = small[iy * s.w ..][0..s.w];
                const b = small[@min(s.h - 1, iy + 1) * s.w ..][0..s.w];
                for (row, 0..) |*v, x| {
                    const fx = @max(0, (@as(f32, @floatFromInt(p.x0 + x)) - 0.5) / 2);
                    const ix = @min(s.w - 1, @as(usize, @intFromFloat(fx)));
                    const ix1 = @min(s.w - 1, ix + 1);
                    const tx = fx - @floor(fx);
                    v.* -= std.math.lerp(std.math.lerp(a[ix], a[ix1], tx), std.math.lerp(b[ix], b[ix1], tx), ty) / 2;
                }
            }
        }
        if (j.noise.len == 0) calmSparks(room, l.n, p);
    }

    /// Single photosites that are far off, as hot ones are. They would pass for detail.
    /// If the others of the cell stand out as well, it is a real point of light. They come in
    /// pairs, so one of those around may be as far off.
    fn calmSparks(room: *Room, n: usize, p: Part) void {
        if (n != 4) return;
        // Back to single photosites, in `rough`, which nobody uses yet.
        for (0..p.h) |y| {
            var x: usize = 0;
            while (x < p.w) : (x += simd.n) {
                const i = y * Room.wide + @min(x, p.w -| simd.n);
                var v: [most]F = undefined;
                for (&v, &room.noisy) |*o, *plane| o.* = plane[i..][0..simd.n].*;
                v = Cells.unmix(n, v);
                for (v, &room.rough) |o, *plane| plane[i..][0..simd.n].* = o;
            }
        }
        for (1..p.h -| 1) |y| for (1..p.w -| 1) |x| {
            const i = y * Room.wide + x;
            var off: [most]f32 = undefined; // from the mean around it
            var beyond: [most]f32 = undefined; // from the range around it
            var any = false;
            for (&off, &beyond, &room.rough) |*o, *far, *plane| {
                // The lowest and highest two.
                var lo: [2]f32 = @splat(std.math.inf(f32));
                var hi: [2]f32 = @splat(-std.math.inf(f32));
                var sum: f32 = 0;
                for ([_]usize{ i - Room.wide, i, i + Room.wide }, 0..) |row, k| {
                    for (plane[row - 1 ..][0..3], 0..) |v, q| {
                        if (k == 1 and q == 1) continue;
                        lo[1] = @min(lo[1], @max(lo[0], v));
                        lo[0] = @min(lo[0], v);
                        hi[1] = @max(hi[1], @min(hi[0], v));
                        hi[0] = @max(hi[0], v);
                        sum += v;
                    }
                }
                const v = plane[i];
                o.* = v - (sum - lo[0] - hi[0]) / 6;
                far.* = if (v > hi[1] + spark) v - hi[1] else if (v < lo[1] - spark) v - lo[1] else 0;
                any = any or far.* != 0;
            }
            if (!any) continue;
            var change: [most]F = @splat(simd.splat(0));
            for (&change, beyond, 0..) |*o, far, ch| {
                if (far == 0) continue;
                var others: f32 = 0;
                for (off, 0..) |v, k| if (k != ch) {
                    others += v / 3;
                };
                if (others * std.math.sign(far) < @max(1.5, 0.4 * @abs(far))) o.* = simd.splat(off[ch]);
            }
            const all = Cells.mix(n, change);
            for (all, &room.noisy) |v, *plane| plane[i] -= v[0];
        };
    }

    /// A blurred copy of the noisy planes, in `rough`.
    fn soften(room: *Room, p: Part) void {
        const k = [5]f32{ 1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0 };
        for (&room.noisy, &room.rough, &room.sum) |*from, *to, *half| {
            for (0..p.h) |y| for (0..p.w) |x| {
                var v: f32 = 0;
                for (k, 0..) |w, i| v += w * from[y * Room.wide + @min(p.w - 1, (x + i) -| 2)];
                half[y * Room.wide + x] = v;
            };
            for (0..p.h) |y| {
                const out = to[y * Room.wide ..][0..p.w];
                @memset(out, 0);
                for (k, 0..) |w, i| for (out, half[@min(p.h - 1, (y + i) -| 2) * Room.wide ..][0..p.w]) |*o, v| {
                    o.* += w * v;
                };
            }
        }
    }

    /// The photosites of a cell are not in the same place, so where it gets lighter to one
    /// side they differ without there being any color, and that would be taken for noise. So
    /// take away what each differs from the middle of its cell, going by `rough`.
    fn lineUp(j: *const Work, room: *Room, p: Part) void {
        const wide = Room.wide;
        const near = mono.catmullRom(j.apart);
        for (0..p.h) |y| {
            const rows = [4]usize{ y -| 1, y, @min(p.h - 1, y + 1), @min(p.h - 1, y + 2) };
            const back = [4]usize{ @min(p.h - 1, y + 1), y, y -| 1, y -| 2 };
            for (0..p.w) |x| {
                const columns = [4]usize{ x -| 1, x, @min(p.w - 1, x + 1), @min(p.w - 1, x + 2) };
                const left = [4]usize{ @min(p.w - 1, x + 1), x, x -| 1, x -| 2 };
                // Every plane at each of the four places, less the middle.
                var at: [most][most]f32 = undefined;
                for (&at, &room.rough) |*o, *plane| {
                    const middle = plane[y * wide + x];
                    for (o, 0..) |*v, ch| {
                        const ys = if (ch >> 1 == 1) &rows else &back;
                        const xs = if (ch & 1 == 1) &columns else &left;
                        var sum: f32 = 0;
                        for (near, ys) |wy, r| {
                            const row = plane[r * wide ..];
                            sum += wy * (near[0] * row[xs[0]] + near[1] * row[xs[1]] + near[2] * row[xs[2]] + near[3] * row[xs[3]]);
                        }
                        v.* = sum - middle;
                    }
                }
                // From light and colors to photosites at their places, and back.
                var sites: [most]F = undefined;
                for (&sites, 0..) |*o, ch| {
                    const all = Cells.unmix(4, .{ simd.splat(at[0][ch]), simd.splat(at[1][ch]), simd.splat(at[2][ch]), simd.splat(at[3][ch]) });
                    o.* = all[ch];
                }
                const by = Cells.mix(4, sites);
                const i = y * wide + x;
                for (by, &room.moved, &room.noisy) |v, *moved, *noisy| {
                    moved[i] = v[0];
                    noisy[i] -= v[0];
                }
            }
        }
    }

    fn moveBack(room: *Room, p: Part, planes: *[most]Room.Plane) void {
        for (planes, &room.moved) |*plane, *by| for (0..p.h) |y| {
            const at = y * Room.wide;
            for (plane[at..][0..p.w], by[at..][0..p.w]) |*v, m| v.* += m;
        };
    }

    fn finish(room: *Room, n: usize, p: Part, out: *[most]Room.Plane) void {
        for (out[0..n], room.sum[0..n], room.weight[0..n]) |*o, *sum, *weight| for (0..p.h) |y| {
            const at = y * Room.wide;
            for (o[at..][0..p.w], sum[at..][0..p.w], weight[at..][0..p.w]) |*v, s, k| v.* = s / k;
        };
    }

    const Like = struct {
        at: [together]usize = undefined,
        far: [together]f32 = undefined,
        len: usize = 0,

        inline fn add(l: *Like, at: usize, far: f32) void {
            if (l.len == together and far >= l.far[together - 1]) return;
            var i = if (l.len < together) l.len else together - 1;
            if (l.len < together) l.len += 1;
            while (i > 0 and l.far[i - 1] > far) : (i -= 1) {
                l.far[i] = l.far[i - 1];
                l.at[i] = l.at[i - 1];
            }
            l.far[i] = far;
            l.at[i] = at;
        }
    };

    inline fn blockAt(plane: *const Room.Plane, at: usize) Block {
        var b: Block = undefined;
        inline for (&b, 0..) |*row, k| row.* = plane[at + k * Room.wide ..][0..side].*;
        return b;
    }

    /// How different two blocks are, as the sum of squares.
    inline fn distance(a: *const Block, plane: *const Room.Plane, at: usize) f32 {
        var sum = simd.splat(0);
        inline for (a, 0..) |row, k| {
            const d = row - @as(F, plane[at + k * Room.wide ..][0..side].*);
            sum = @mulAdd(F, d, d, sum);
        }
        return @reduce(.Add, sum);
    }

    /// Both rounds: without anything to go by, or by what the first one left in `rough`.
    fn clean(j: *const Work, room: *Room, p: Part, comptime again: bool) void {
        const n = j.level.n;
        for (room.sum[0..n], room.weight[0..n]) |*s, *w| {
            @memset(s[0 .. p.h * Room.wide], 0);
            @memset(w[0 .. p.h * Room.wide], 0);
        }
        const by = if (again) &room.rough else &room.noisy;
        // Which channels tell whether blocks are alike. Before the first round, colors are
        // mostly noise.
        const looks: usize = if (again) @min(3, n) else 1;
        const last_x = p.w - side;
        const last_y = p.h - side;
        // On the grid of the whole picture, so that tiles agree where they meet.
        var y = (stride - p.y0 % stride) % stride;
        var did_y = false;
        while (true) {
            const ry = if (y > last_y) blk: {
                if (did_y) break;
                break :blk last_y;
            } else y;
            did_y = ry == last_y;
            var x = (stride - p.x0 % stride) % stride;
            var did_x = false;
            while (true) {
                const rx = if (x > last_x) blk: {
                    if (did_x) break;
                    break :blk last_x;
                } else x;
                did_x = rx == last_x;
                j.group(room, by, looks, rx, ry, last_x, last_y, again);
                x += stride;
            }
            y += stride;
        }
    }

    inline fn group(j: *const Work, room: *Room, by: *const [most]Room.Plane, looks: usize, rx: usize, ry: usize, last_x: usize, last_y: usize, comptime again: bool) void {
        const n = j.level.n;
        const sigma = &j.level.sigma;
        const here = ry * Room.wide + rx;
        var like: Like = .{};
        like.add(here, -1);
        var own: [most]Block = undefined;
        for (own[0..looks], by[0..looks]) |*b, *plane| b.* = blockAt(plane, here);
        var limit: f32 = 0;
        for (sigma[0..looks]) |s| limit += s * s * side * side * alike[if (again) 1 else 0];
        for (offsets) |o| {
            const cx = @as(isize, @intCast(rx)) + o[0];
            const cy = @as(isize, @intCast(ry)) + o[1];
            if (cx < 0 or cy < 0 or cx > last_x or cy > last_y) continue;
            const at = @as(usize, @intCast(cy)) * Room.wide + @as(usize, @intCast(cx));
            var far: f32 = 0;
            for (own[0..looks], by[0..looks]) |*b, *plane| far += distance(b, plane, at);
            if (far < limit) like.add(at, far);
        }
        const count = std.math.floorPowerOfTwo(usize, like.len);
        const places = like.at[0..count];
        const scale = 1 / @as(f32, @floatFromInt(count));
        for (0..n) |ch| {
            const strong = j.keep * sigma[ch];
            // The sums across blocks are not scaled, so noise is larger there.
            const power = strong * strong * @as(f32, @floatFromInt(count));
            var noisy: [together]Block = undefined;
            for (noisy[0..count], places) |*b, at| {
                b.* = blockAt(&room.noisy[ch], at);
                forward(b);
            }
            across(noisy[0..count]);
            var used: f32 = 0;
            if (again) {
                var rough: [together]Block = undefined;
                for (rough[0..count], places) |*b, at| {
                    b.* = blockAt(&room.rough[ch], at);
                    forward(b);
                }
                across(rough[0..count]);
                var all = simd.splat(0);
                for (noisy[0..count], rough[0..count]) |*b, *r| for (b, r) |*v, g| {
                    const s = g * g;
                    const k = s / (s + simd.splat(power));
                    v.* *= k;
                    all += k * k;
                };
                used = @reduce(.Add, all);
            } else {
                const least = simd.splat(power * threshold * threshold);
                const mean = noisy[0][0][0];
                var all = simd.splat(0);
                for (noisy[0..count]) |*b| for (b) |*v| {
                    const big = v.* * v.* > least;
                    v.* = @select(f32, big, v.*, simd.splat(0));
                    all += @select(f32, big, simd.splat(1), simd.splat(0));
                };
                noisy[0][0][0] = mean;
                used = @reduce(.Add, all);
            }
            across(noisy[0..count]);
            const weight = 1 / @max(1, used);
            const k = simd.splat(weight * scale);
            for (noisy[0..count], places) |*b, at| {
                backward(b);
                inline for (b, window, 0..) |row, win, r| {
                    const s = room.sum[ch][at + r * Room.wide ..][0..side];
                    const w = room.weight[ch][at + r * Room.wide ..][0..side];
                    s.* = @as(F, s.*) + row * win * k;
                    w.* = @as(F, w.*) + win * simd.splat(weight);
                }
            }
        }
    }
};

const testing = std.testing;

/// A made-up picture: two halves of different light, with fine stripes in one.
const MadeUp = struct {
    const w = 384;
    const h = 256;
    clean: []f32,
    noisy: []u16,
    source: mono.Source,

    /// With three values at each pixel, or the mosaic of a sensor.
    fn init(line: Line, three: bool) !MadeUp {
        const gpa = testing.allocator;
        const n: usize = if (three) 3 else 1;
        const clean = try gpa.alloc(f32, n * w * h);
        errdefer gpa.free(clean);
        const noisy = try gpa.alloc(u16, clean.len);
        var random: std.Random.DefaultPrng = .init(7);
        for (clean, noisy, 0..) |*v, *o, i| {
            const x = i / n % w;
            const y = i / n / w;
            const color: usize = if (three) i % 3 else 2 * (y & 1) + (x & 1);
            const light: f32 = if (x < w / 2) 300 + 4 * @as(f32, @floatFromInt(y)) else if (y / 16 % 2 == 0) 5000 else 3000;
            v.* = black + light * ([4]f32{ 0.5, 1, 1, 0.7 })[if (three and color == 2) 3 else color];
            o.* = @intFromFloat(@round(@max(0, v.* + random.random().floatNorm(f32) * line.at(v.* - black))));
        }
        var info = std.mem.zeroes(@import("c").FcRawInfo);
        info.width = w;
        info.height = h;
        info.stride = w;
        info.white = 16383;
        info.black = @splat(black);
        info.cfa = .{ 0, 1, 1, 2 };
        if (three) {
            info.mono = true;
            info.colors = noisy.ptr;
            info.colors_black = @splat(black);
        } else info.data = noisy.ptr;
        return .{ .clean = clean, .noisy = noisy, .source = .{ .info = info } };
    }
    fn deinit(s: *const MadeUp) void {
        testing.allocator.free(s.clean);
        testing.allocator.free(s.noisy);
    }
    /// The mean difference from the clean picture, and the root of the mean square.
    fn off(s: *const MadeUp, values: []const u16, scale: f32) [2]f64 {
        var sum: f64 = 0;
        var square: f64 = 0;
        for (s.clean, values) |v, got| {
            const d = @as(f64, @floatFromInt(got)) / scale - v;
            sum += d;
            square += d * d;
        }
        const n: f64 = @floatFromInt(s.clean.len);
        return .{ sum / n, @sqrt(square / n) };
    }
    const black = 512;
};

test "noise is measured and taken away, and the picture stays" {
    for ([_]bool{ false, true }) |three| {
        const line: Line = .{ .gain = 4, .floor = 400 };
        const s: MadeUp = try .init(line, three);
        defer s.deinit();
        var progress: Progress = .{};
        const found = (try find(testing.allocator, &s.source, 0.5, &progress)).?;
        defer found.deinit();
        for (found.model.lines) |l| for ([_]f32{ 500, 3000 }) |light| {
            try testing.expectApproxEqRel(line.at(light), l.at(light), 0.15);
        };
        const before = s.off(s.noisy, 1);
        const all = try found.without(&s.source, .{ .luminance = 1, .color = 1, .detail = 0.5 });
        defer all.deinit();
        const scale = all.source.info.white / s.source.info.white;
        try testing.expectApproxEqRel(MadeUp.black * scale, if (three) all.source.info.colors_black[1] else all.source.info.black[1], 1e-5);
        const after = s.off(all.data, scale);
        try testing.expect(after[1] < 0.3 * before[1]);
        try testing.expect(@abs(after[0]) < 2);
        // Less takes away less, and nothing leaves it as it was.
        const some = try found.without(&s.source, .{ .luminance = 0.5, .color = 0.5, .detail = 0.5 });
        defer some.deinit();
        const between = s.off(some.data, scale)[1];
        try testing.expect(between > 1.2 * after[1] and between < 0.8 * before[1]);
        const none = try found.without(&s.source, .{ .luminance = 0, .color = 0, .detail = 0.5 });
        defer none.deinit();
        for (none.data, s.noisy) |got, was| try testing.expectApproxEqAbs(@as(f32, @floatFromInt(was)), @as(f32, @floatFromInt(got)) / scale, 1);
    }
}

test "a photosite that is full on its own goes, or a pair, and blown highlights stay" {
    const s: MadeUp = try .init(.{ .gain = 2, .floor = 100 }, false);
    defer s.deinit();
    const broken = [_]usize{ 101 * MadeUp.w + 61, 60 * MadeUp.w + 90, 62 * MadeUp.w + 90 };
    for (broken) |i| s.noisy[i] = 16383;
    for (200..240) |y| @memset(s.noisy[y * MadeUp.w + 250 ..][0..60], 16383);
    var progress: Progress = .{};
    const found = (try find(testing.allocator, &s.source, 0.5, &progress)).?;
    defer found.deinit();
    const all = try found.without(&s.source, .{ .luminance = 1, .color = 1, .detail = 0.5 });
    defer all.deinit();
    const scale = all.source.info.white / s.source.info.white;
    for (broken) |i| try testing.expectApproxEqAbs(s.clean[i], @as(f32, @floatFromInt(all.data[i])) / scale, 80);
    for (205..235) |y| for (255..305) |x| {
        try testing.expectApproxEqAbs(@as(f32, 16383), @as(f32, @floatFromInt(all.data[y * MadeUp.w + x])) / scale, 1);
    };
}

test "finding noise can be stopped, and needs colors" {
    var s: MadeUp = try .init(.{ .gain = 2, .floor = 50 }, false);
    defer s.deinit();
    var progress: Progress = .{};
    progress.stop();
    try testing.expectError(error.Stopped, find(testing.allocator, &s.source, 0.5, &progress));
    progress = .{};
    s.source.info.mono = true;
    try testing.expectEqual(null, try find(testing.allocator, &s.source, 0.5, &progress));
}

test "what can hardly be seen is left alone" {
    try testing.expectEqual(@as(f32, 0), Settings.suited(0.002).luminance);
    const some = Settings.suited(0.01);
    const much = Settings.suited(0.1);
    try testing.expect(some.luminance > 0.3 and some.luminance < much.luminance and much.luminance <= 0.85);
    try testing.expect(some.enabled and much.color == 1 and much.detail == 0.5);
    try testing.expect((Settings{}).use().isNone() and !much.use().isNone());
}
