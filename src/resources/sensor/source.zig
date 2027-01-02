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
const parallel = @import("../../core/parallel.zig");
const Optics = @import("../lens/correction.zig").Optics;
const flat = @import("../flat_field/flat.zig");
const Align = @import("lens_light.zig").Align;
const Falloff = @import("lens_light.zig").Falloff;
const FilmFalloff = @import("lens_light.zig").FilmFalloff;
const Demosaic = @import("demosaic.zig").Demosaic;
const Job = @import("demosaic.zig").Job;
const Even = @import("flatten.zig").Even;
const EvenColors = @import("flatten.zig").EvenColors;
const Flattened = @import("flatten.zig").Flattened;

pub const Mode = enum { neutral, color };

/// What the photosites of a camera can tell apart. A scanner's file counts as a
/// kind of its own, as the light and the lens were the scanner's business. So does
/// an ordinary TIFF, which is a finished picture of any of them.
pub const Sensor = enum { color, mono, scan, finished };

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

pub const tiles_x = 16;
pub const tiles_y = 12;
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

    /// The width and height in the file, if the picture was made smaller to fit into the app.
    pub fn shrunk(s: *const Source) ?[2]u32 {
        if (s.info.file_width <= s.info.width and s.info.file_height <= s.info.height) return null;
        return .{ s.info.file_width, s.info.file_height };
    }

    /// Whether there is anything for the modes in color: color filters, or a file with
    /// all three colors at every pixel.
    pub fn hasColors(s: *const Source) bool {
        return !s.info.mono or s.info.colors != null;
    }

    pub inline fn value(s: *const Source, x: usize, y: usize) f32 {
        const i = (y & 1) * 2 + (x & 1);
        return @as(f32, @floatFromInt(s.info.data[y * s.info.stride + x])) - s.info.black[i];
    }

    pub inline fn color(s: *const Source, x: usize, y: usize) u8 {
        return s.info.cfa[(y & 1) * 2 + (x & 1)];
    }

    /// Scale that maps black-subtracted values to 0..1.
    pub fn scale(s: *const Source) f32 {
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
