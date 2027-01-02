//! Scopes for pictures in color, like those of DaVinci Resolve: a waveform of red,
//! green and blue, next to each other or on top of one another, and a vectorscope.
//! From ScopesCore of https://github.com/OlliV/lrc-scopes, for eight samples at once.
//!
//! They measure the finished tones as they are in exports. Unlike the
//! previews of Lightroom these aren't in steps of 8 bits, so nothing is dithered.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const simd = @import("../../core/simd.zig");
const parallel = @import("../../core/parallel.zig");
const Vignette = @import("../tone/vignette.zig").Vignette;
const Field = @import("../tone/vignette.zig").Field;
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const Mapping = @import("../../core/geometry/warp.zig").Mapping;
const View = @import("../../core/geometry/warp.zig").View;

/// What the panel shows of pictures in color: setting `scopes`.
pub const Shown = struct {
    wave: Wave = .parade,
    /// The vectorscope in place of the histogram.
    vectors: bool = true,
    /// The middle of the vectorscope at twice the size.
    zoomed: bool = false,
    /// How bright the traces are, 1 being the usual.
    intensity: f32 = 1,

    pub const min_intensity = 0.1;
    pub const max_intensity = 2.5;

    /// `grey` is the waveform that monochrome has.
    pub const Wave = enum { parade, rgb, grey };

    pub fn parse(text: []const u8) Shown {
        var out: Shown = .{};
        var it = std.mem.splitScalar(u8, text, ',');
        out.wave = std.meta.stringToEnum(Wave, it.first()) orelse return out;
        out.vectors = !std.mem.eql(u8, it.next() orelse return out, "histogram");
        out.zoomed = std.mem.eql(u8, it.next() orelse return out, "2");
        const percent = std.fmt.parseInt(u16, it.next() orelse return out, 10) catch return out;
        out.intensity = std.math.clamp(@as(f32, @floatFromInt(percent)) / 100, min_intensity, max_intensity);
        return out;
    }

    pub fn format(s: Shown, buf: *[32]u8) [:0]const u8 {
        return std.fmt.bufPrintSentinel(buf, "{t},{s},{s},{d:.0}", .{ s.wave, if (s.vectors) "vectorscope" else "histogram", if (s.zoomed) "2" else "1", s.intensity * 100 }, 0) catch unreachable;
    }
};

/// BT.709 on tones, as for video.
const kr = 0.2126;
const kg = 0.7152;
const kb = 0.0722;

/// Cb and Cr, from -0.5 to 0.5.
pub fn chromaOf(rgb: [3]f32) [2]f32 {
    const y = kr * rgb[0] + kg * rgb[1] + kb * rgb[2];
    return .{ (rgb[2] - y) / (2 * (1 - kb)), (rgb[0] - y) / (2 * (1 - kr)) };
}

/// The colors of bars for testing, which scopes have marks for.
pub const Target = struct { name: []const u8, rgb: [3]f32 };
pub const targets = [_]Target{
    .{ .name = "R", .rgb = .{ 1, 0, 0 } },
    .{ .name = "Mg", .rgb = .{ 1, 0, 1 } },
    .{ .name = "B", .rgb = .{ 0, 0, 1 } },
    .{ .name = "Cy", .rgb = .{ 0, 1, 1 } },
    .{ .name = "G", .rgb = .{ 0, 1, 0 } },
    .{ .name = "Yl", .rgb = .{ 1, 1, 0 } },
};

/// Where skin of any color lies, in degrees from +Cb towards +Cr.
pub const skin_angle = 123.0;

/// How far from grey the edge of the vectorscope is. Green and magenta, the
/// furthest there are, are at 0.595.
pub fn reach(zoomed: bool) f32 {
    return if (zoomed) 0.34 else 0.68;
}

pub const Traces = struct {
    /// Pixels in RGBA, the first row on top.
    wave: [wave_h][wave_w]u32,
    vectors: [side][side]u32,
    parts: [cores]Part,

    pub const wave_w = 576;
    pub const wave_h = 256;
    pub const side = 384;
    const lines = 400;
    const cores = 4;
    /// Columns of samples for each column of the parade.
    const merged = 3;
    comptime {
        std.debug.assert(wave_w % (merged * simd.n) == 0 and side % simd.n == 0);
    }

    /// Counted by one core.
    const Part = struct {
        /// How many samples of red, green and blue there are at each tone.
        waves: [3][wave_h][wave_w]u16,
        /// The sum of the colors in each place, and how many they are.
        vectors: [side][side]@Vector(4, f32),
    };

    /// Of what is inside `area`, in the frame. `done` is the finished picture in
    /// small but for the vignette.
    pub fn update(t: *Traces, done: *const [3]Proxy, view: View, area: geo.Rect, vignette: Vignette, shown: Shown) void {
        const job: Job = .{
            .traces = t,
            .done = done,
            .area = area,
            .map = view.mapping(),
            .edges = vignette.over(view.geometry.crop),
            .shown = shown,
        };
        // Pieces are never smaller than two rows.
        parallel.rows(cores * 2, job, Job.count);
        if (shown.wave != .grey) parallel.rows(wave_h, job, Job.drawWave);
        if (shown.vectors) parallel.rows(side, job, Job.drawVectors);
    }

    const Job = struct {
        traces: *Traces,
        done: *const [3]Proxy,
        area: geo.Rect,
        map: Mapping,
        edges: Field,
        shown: Shown,

        fn count(j: Job, from: usize, to: usize) void {
            for (from / 2..to / 2) |i| {
                const part = &j.traces.parts[i];
                if (j.shown.wave != .grey) part.waves = @splat(@splat(@splat(0)));
                if (j.shown.vectors) part.vectors = @splat(@splat(@splat(0)));
                for (lines * i / cores..lines * (i + 1) / cores) |y| {
                    var x: usize = 0;
                    while (x < wave_w) : (x += simd.n) j.countLanes(part, x, y);
                }
            }
        }

        inline fn countLanes(j: *const Job, part: *Part, x: usize, y: usize) void {
            const sp = simd.splat;
            const at: simd.Vec = .{
                .x = simd.lerp(sp(j.area.x0), sp(j.area.x1), simd.middles(x) / sp(wave_w)),
                .y = sp(std.math.lerp(j.area.y0, j.area.y1, (@as(f32, @floatFromInt(y)) + 0.5) / lines)),
            };
            const p = j.map.applyLanes(at);
            const small = &j.done[0];
            const px = p.x / sp(Proxy.factor);
            const py = p.y / sp(Proxy.factor);
            const w: f32 = @floatFromInt(small.w);
            const h: f32 = @floatFromInt(small.h);
            const inside = (px >= sp(0)) & (py >= sp(0)) & (px < sp(w)) & (py < sp(h));
            if (!@reduce(.Or, inside)) return;
            const ix: simd.U = @intFromFloat(simd.clamp(px, 0, w - 1));
            const iy: simd.U = @intFromFloat(simd.clamp(py, 0, h - 1));
            const i = iy * @as(simd.U, @splat(@intCast(small.w))) + ix;
            var rgb: [3]simd.F = undefined;
            for (&rgb, j.done) |*v, *channel| v.* = simd.clamp(j.edges.applyLanes(simd.gather(f32, channel.data, i), at), 0, 1);

            if (j.shown.wave != .grey) {
                var rows: [3]simd.U = undefined;
                for (&rows, rgb) |*o, v| o.* = @as(simd.U, @splat(wave_h - 1)) - @as(simd.U, @intFromFloat(v * sp(wave_h - 1) + sp(0.5)));
                inline for (0..simd.n) |k| if (inside[k]) {
                    const col = if (j.shown.wave == .parade) (x + k) / merged else x + k;
                    for (&part.waves, rows) |*wave, row| wave[row[k]][col] += 1;
                };
            }
            if (j.shown.vectors) {
                const luma = sp(kr) * rgb[0] + sp(kg) * rgb[1] + sp(kb) * rgb[2];
                const cb = (rgb[2] - luma) / sp(2 * (1 - kb));
                const cr = (rgb[0] - luma) / sp(2 * (1 - kr));
                const edge = reach(j.shown.zoomed);
                const half = side / 2.0;
                const within = inside & (cb * cb + cr * cr < sp(edge * edge));
                const col: simd.U = @intFromFloat(simd.clamp(sp(half) + cb * sp(half / edge), 0, side - 1));
                const row: simd.U = @intFromFloat(simd.clamp(sp(half) - cr * sp(half / edge), 0, side - 1));
                inline for (0..simd.n) |k| if (within[k]) {
                    part.vectors[row[k]][col[k]] += .{ rgb[0][k], rgb[1][k], rgb[2][k], 1 };
                };
            }
        }

        fn drawWave(j: Job, from: usize, to: usize) void {
            const parade = j.shown.wave == .parade;
            const across: usize = if (parade) wave_w / merged else wave_w;
            // One when samples are spread evenly over all tones of the parade. On top of one
            // another they are as bright, or they would be white all over.
            const norm = wave_h / @as(f32, lines * merged);
            for (j.traces.wave[from..to], from..) |*out, y| {
                out.* = @splat(opaque_black);
                var x: usize = 0;
                while (x < across) : (x += simd.n) {
                    var sum: [3]simd.F = @splat(@splat(0));
                    for (tints, 0..) |tint, c| {
                        var n: @Vector(simd.n, u16) = @splat(0);
                        for (&j.traces.parts) |*part| n += part.waves[c][y][x..][0..simd.n].*;
                        if (@reduce(.Max, n) == 0) continue;
                        const v = glow(@floatFromInt(n), norm, j.shown.intensity);
                        if (parade) {
                            out[c * across + x ..][0..simd.n].* = pixels(.{ v * simd.splat(tint[0]), v * simd.splat(tint[1]), v * simd.splat(tint[2]) });
                        } else for (&sum, tint) |*s, k| {
                            s.* += v * simd.splat(k);
                        }
                    }
                    if (!parade) out[x..][0..simd.n].* = pixels(sum);
                }
            }
        }

        fn drawVectors(j: Job, from: usize, to: usize) void {
            const sp = simd.splat;
            // One when they are spread evenly over a sixteenth of it, as in a busy picture.
            const norm = side * side / 16.0 / @as(f32, wave_w * lines);
            for (j.traces.vectors[from..to], from..) |*out, y| {
                var x: usize = 0;
                while (x < side) : (x += simd.n) {
                    var sum: [4]simd.F = undefined;
                    inline for (0..simd.n) |k| {
                        var all: @Vector(4, f32) = @splat(0);
                        for (&j.traces.parts) |*part| all += part.vectors[y][x + k];
                        inline for (0..4) |c| sum[c][k] = all[c];
                    }
                    if (@reduce(.Max, sum[3]) == 0) {
                        out[x..][0..simd.n].* = @splat(opaque_black);
                        continue;
                    }
                    // The color there as light as it gets, so that dark ones show as well,
                    // with some white.
                    const top = @max(sum[0], sum[1], sum[2]);
                    const dark = top <= sum[3] * sp(1e-4);
                    const v = glow(sum[3], norm, j.shown.intensity);
                    var rgb: [3]simd.F = undefined;
                    for (&rgb, sum[0..3]) |*o, s| o.* = @select(f32, dark, sp(1), sp(0.25) + sp(0.75) * s / @select(f32, dark, sp(1), top)) * v;
                    out[x..][0..simd.n].* = pixels(rgb);
                }
            }
        }
    };

    const opaque_black = 0xff000000;
    /// Not pure colors: pure blue is too dark to read.
    const tints = [3][3]f32{ .{ 1, 0.22, 0.20 }, .{ 0.25, 1, 0.25 }, .{ 0.30, 0.45, 1 } };

    /// How bright a place with `n` samples is. The root lifts single ones, as on a scope
    /// with a tube, and many get close to 1 without reaching it.
    inline fn glow(n: simd.F, norm: f32, intensity: f32) simd.F {
        const gain = 1.6 * intensity;
        return simd.splat(1) - simd.exp2(simd.splat(-gain * @as(f32, std.math.log2e)) * @sqrt(n * simd.splat(norm)));
    }

    inline fn pixels(rgb: [3]simd.F) simd.U {
        var out: simd.U = @splat(opaque_black);
        inline for (rgb, 0..) |v, c| out |= @as(simd.U, @intFromFloat(simd.clamp(v, 0, 1) * simd.splat(255) + simd.splat(0.5))) << @splat(8 * c);
        return out;
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

const TestPicture = struct {
    small: [3]Proxy,
    view: View,

    /// 200 × 120 samples, made by `colorAt`.
    fn init(colorAt: fn (usize) [3]f32) !TestPicture {
        var t: TestPicture = undefined;
        const f = Proxy.factor;
        for (&t.small) |*s| s.* = try .init(testing.allocator, 200 * f, 120 * f);
        for (0..t.small[0].data.len) |i| for (&t.small, colorAt(i)) |*s, v| {
            s.data[i] = v;
        };
        t.view = .{ .geometry = .{ .src_w = 200 * f, .src_h = 120 * f, .crop = .centered(200 * f, 120 * f) } };
        return t;
    }
    fn deinit(t: *TestPicture) void {
        for (&t.small) |*s| s.deinit(testing.allocator);
    }
};

fn anyColor(i: usize) [3]f32 {
    var random: std.Random.DefaultPrng = .init(i);
    const r = random.random();
    return .{ r.float(f32), r.float(f32), r.float(f32) };
}

test "eight samples at once are counted like one at a time" {
    var t: TestPicture = try .init(anyColor);
    defer t.deinit();
    // Turned, so that some samples are off the scan, and cropped.
    t.view.geometry.angle = 7;
    t.view.geometry.crop.x1 *= 0.9;
    const vignette: Vignette = .{ .edges = -1.5 };
    const traces = try testing.allocator.create(Traces);
    defer testing.allocator.destroy(traces);
    const waves = try testing.allocator.create([3][Traces.wave_h][Traces.wave_w]u32);
    defer testing.allocator.destroy(waves);
    const vectors = try testing.allocator.create([Traces.side][Traces.side]u32);
    defer testing.allocator.destroy(vectors);

    for ([_]Shown{ .{ .wave = .parade }, .{ .wave = .rgb, .zoomed = true } }) |shown| {
        waves.* = @splat(@splat(@splat(0)));
        vectors.* = @splat(@splat(0));
        const g = t.view.geometry;
        // All of it, and a part.
        const area: geo.Rect = if (shown.wave == .parade) g.crop else .lerp(g.crop, .{ .x0 = g.crop.x0, .y0 = g.crop.y0, .x1 = g.crop.x0, .y1 = g.crop.y0 }, 0.6);
        const map = t.view.mapping();
        const edges = vignette.over(g.crop);
        var off: usize = 0;
        for (0..Traces.lines) |y| for (0..Traces.wave_w) |x| {
            const at: geo.Vec = .{
                .x = std.math.lerp(area.x0, area.x1, (@as(f32, @floatFromInt(x)) + 0.5) / Traces.wave_w),
                .y = std.math.lerp(area.y0, area.y1, (@as(f32, @floatFromInt(y)) + 0.5) / Traces.lines),
            };
            const p = map.apply(at);
            var rgb: [3]f32 = undefined;
            for (&rgb, &t.small, waves) |*v, *s, *wave| {
                v.* = edges.apply(s.sample(p.x, p.y) orelse break, at);
                const row = Traces.wave_h - 1 - @as(usize, @intFromFloat(v.* * (Traces.wave_h - 1) + 0.5));
                wave[row][if (shown.wave == .parade) x / Traces.merged else x] += 1;
            } else {
                const c = chromaOf(rgb);
                const edge = reach(shown.zoomed);
                if (c[0] * c[0] + c[1] * c[1] >= edge * edge) continue;
                const half = Traces.side / 2.0;
                vectors[@intFromFloat(half - c[1] * (half / edge))][@intFromFloat(half + c[0] * (half / edge))] += 1;
                continue;
            }
            off += 1;
        };
        try testing.expect(off > 1000);

        traces.update(&t.small, t.view, area, vignette, shown);
        for (waves, 0..) |*wave, c| for (wave, 0..) |*row, y| for (row, 0..) |want, x| {
            var got: u32 = 0;
            for (&traces.parts) |*part| got += part.waves[c][y][x];
            try testing.expectEqual(want, got);
        };
        for (vectors, 0..) |*row, y| for (row, 0..) |want, x| {
            var got: f32 = 0;
            for (&traces.parts) |*part| got += part.vectors[y][x][3];
            try testing.expectEqual(@as(f32, @floatFromInt(want)), got);
        };
    }
}

fn redBars(i: usize) [3]f32 {
    return if (i % 2 == 0) .{ 0.75, 0, 0 } else .{ 0.5, 0.5, 0.5 };
}

test "colors show where the marks are" {
    var t: TestPicture = try .init(redBars);
    defer t.deinit();
    const traces = try testing.allocator.create(Traces);
    defer testing.allocator.destroy(traces);
    traces.update(&t.small, t.view, t.view.geometry.crop, .{}, .{});
    const red = chromaOf(.{ 0.75, 0, 0 });
    // Red is above grey and a bit to the left.
    try testing.expect(red[0] < 0 and red[1] > 0);
    const half = Traces.side / 2;
    const dot = traces.vectors[@intFromFloat(half - red[1] * (half / reach(false)))][@intFromFloat(half + red[0] * (half / reach(false)))];
    try testing.expect(dot & 0xff > 200 and dot >> 8 & 0xff < 100);
    try testing.expect(traces.vectors[half][half] & 0xff > 200);
    var lit: usize = 0;
    for (&traces.vectors) |*row| for (row) |v| {
        if (v != Traces.opaque_black) lit += 1;
    };
    try testing.expectEqual(2, lit);
    // Of the parade, red has its tones in the first third and the others none of them there.
    const level = Traces.wave_h - 1 - @as(usize, @intFromFloat(0.75 * (Traces.wave_h - 1) + 0.5));
    try testing.expect(traces.wave[level][50] & 0xff > 150);
    try testing.expectEqual(Traces.opaque_black, traces.wave[level][Traces.wave_w / 2]);
    try testing.expect(traces.wave[Traces.wave_h - 1][Traces.wave_w / 2] != Traces.opaque_black);
}

test "intensity makes the traces brighter, and black stays black" {
    var t: TestPicture = try .init(anyColor);
    defer t.deinit();
    const traces = try testing.allocator.create(Traces);
    defer testing.allocator.destroy(traces);
    var last = [2]u64{ 0, 0 };
    var lit = [2]usize{ 0, 0 };
    for ([_]f32{ Shown.min_intensity, 1, Shown.max_intensity }, 0..) |intensity, i| {
        traces.update(&t.small, t.view, t.view.geometry.crop, .{}, .{ .intensity = intensity });
        var sum = [2]u64{ 0, 0 };
        var n = [2]usize{ 0, 0 };
        for ([_][]const u32{ @ptrCast(&traces.wave), @ptrCast(&traces.vectors) }, &sum, &n) |all, *s, *count| for (all) |v| {
            s.* += (v & 0xff) + (v >> 8 & 0xff) + (v >> 16 & 0xff);
            if (v != Traces.opaque_black) count.* += 1;
        };
        for (sum, last) |now, before| try testing.expect(now > before);
        // The same places, only brighter.
        if (i > 0) try testing.expectEqual(lit, n);
        last = sum;
        lit = n;
    }
}

test "what is shown is remembered" {
    var buf: [32]u8 = undefined;
    for (std.enums.values(Shown.Wave)) |wave| for ([_]bool{ false, true }) |a| for ([_]bool{ false, true }) |b| {
        const s: Shown = .{ .wave = wave, .vectors = a, .zoomed = b };
        try testing.expectEqual(s, Shown.parse(s.format(&buf)));
    };
    for ([_]f32{ Shown.min_intensity, 0.57, Shown.max_intensity }) |v| {
        const s: Shown = .{ .intensity = v };
        try testing.expectApproxEqAbs(v, Shown.parse(s.format(&buf)).intensity, 0.001);
    }
    // As it was saved before there was an intensity, and one out of range.
    try testing.expectEqual(Shown{ .wave = .rgb, .zoomed = true }, Shown.parse("rgb,vectorscope,2"));
    try testing.expectEqual(Shown{ .intensity = Shown.max_intensity }, Shown.parse("parade,vectorscope,1,900"));
    for ([_][]const u8{ "", "what", "what,histogram" }) |text| try testing.expectEqual(Shown{}, Shown.parse(text));
}
