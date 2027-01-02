//! Tests of the pipeline in color. They share their samples, and most are about several
//! of its files.
const std = @import("std");
const c = @import("c");
const sensor = @import("../../resources/sensor/source.zig");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const grading = @import("../tone/tone.zig");
const film = @import("film.zig");
const dcp = @import("../../resources/camera_profile/dcp.zig");
const curve = @import("../tone/curve.zig");
const detail = @import("../detail/detail.zig");
const calming = @import("noise/calm.zig");
const masks = @import("../masks/masks.zig");
const slices = @import("slices.zig");
const simd = @import("../../core/simd.zig");
const Edit = @import("../../document/edits/edit.zig").Edit;
const color_table = @import("../../resources/camera_profile/table.zig");
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const Matrix = @import("../../core/color_science/matrix.zig").Matrix;
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");
const Choice = @import("../../output/print/paper.zig").Choice;
const color = @import("color.zig");
const Chroma = @import("wheels.zig").Chroma;
const Curves = @import("curves.zig").Curves;
const stocks = @import("film_look/stocks.zig");
const Stock = stocks.Stock;
const film_look = @import("film_look/film_look.zig");
const Finish = @import("finish.zig").Finish;
const Measured = @import("film_levels.zig").Measured;
const RollOff = @import("grade.zig").RollOff;
const Scan = @import("color.zig").Scan;
const Tables = @import("pixels.zig").Tables;
const Wheel = @import("wheels.zig").Wheel;
const grades = @import("grade.zig");
const finishes = @import("finish.zig");
const InColors = @import("../detail/in_colors.zig").InColors;

const testing = std.testing;

const sample_film: Measured = .{ .measured = true, .gain = 1.4, .levels = .{ .low = .{ 0.2, 0.15, 0.1 }, .high = .{ 0.9, 0.6, 0.45 }, .mean = 0.5 } };

test "the ends of film move by density, and colors stay balanced" {
    var m = sample_film;
    const first = m.ends();
    const base = m.base();
    const range = m.range();
    m.setBase(base + 0.3);
    try testing.expect(m.by_hand);
    try testing.expectApproxEqAbs(base + 0.3, m.base(), 1e-4);
    try testing.expectApproxEqAbs(range, m.range(), 1e-4);
    for (first.thin, m.ends().thin) |a, b| try testing.expectApproxEqAbs(0.3, @log10(a / b), 1e-3);
    try testing.expect(!m.isNear(&sample_film));
    m.setBase(base);
    try testing.expect(m.isNear(&sample_film));
    m.setRange(range * 1.5);
    try testing.expectApproxEqAbs(base, m.base(), 1e-4);
    const now = m.ends();
    for (first.thin, first.dense, now.dense) |thin, a, b| try testing.expectApproxEqAbs(1.5 * @log10(thin / a), @log10(thin / b), 1e-3);
}

test "film thinner than what was measured makes the scan darker rather than being lost" {
    var m = sample_film;
    m.setBase(m.base() - 0.4);
    try testing.expectApproxEqAbs(sample_film.base() - 0.4, m.base(), 1e-4);
    try testing.expectApproxEqAbs(sample_film.range(), m.range(), 1e-4);
    try testing.expect(m.gain < sample_film.gain);
    for (m.levels.high) |v| try testing.expect(v <= 1);
}

test "what is picked becomes black or white without a color" {
    const settings: film.Settings = .{ .blacks = 0, .whites = 0 };
    inline for (.{ film.Kind.negative, film.Kind.positive }) |kind| {
        var s = settings;
        s.kind = kind;
        var m = sample_film;
        const thin = [3]f32{ 0.8, 0.4, 0.2 }; // above what counted as white in red
        const dense = [3]f32{ 0.05, 0.02, 0.015 };
        m.pick(.thin, thin);
        m.pick(.dense, dense);
        const d: film.Development = .of(m.levels, &s, .{});
        inline for (.{ .{ thin, 1 }, .{ dense, 0 } }) |case| {
            var light = case[0];
            for (&light) |*v| v.* *= m.gain;
            const want: f32 = if (kind == .negative) 1 - case[1] else case[1];
            for (d.finish(film.codesOf(light))) |v| try testing.expectApproxEqAbs(want, v, 2e-3);
        }
    }
    // The wrong way round there is still some range left.
    var m = sample_film;
    m.pick(.dense, .{ 1, 1, 1 });
    try testing.expectApproxEqAbs(Measured.least, m.range(), 1e-3);
    m.pick(.thin, @splat(0));
    try testing.expect(m.range() > 0.09);
    for (m.levels.low, m.levels.high) |low, high| try testing.expect(high > low);
}

test "lift, gamma and gain are those of Resolve" {
    // Read from the tables it exports.
    const measured = [_][5]f32{
        .{ 0.25, 0, 1, 0, 0.25 },         .{ 0.25, 0, 1, 0.5, 0.625 },     .{ -0.25, 0, 1, 0.5, 0.375 },
        .{ 0, 0, 1.5, 0.25, 0.375 },      .{ 0, 0, 0.5, 0.75, 0.375 },     .{ 0, 0.25, 1, 0.5, 0.574 },
        .{ 0, 1, 1, 0.25, 0.5 },          .{ 0, -0.5, 1, 0.5, 0.354 },     .{ 0.1, 0.25, 1.5, 0, 0.211 },
        .{ 0.1, 0.25, 1.5, 0.25, 0.541 }, .{ 0.1, 0.25, 1.5, 0.5, 0.825 },
    };
    for (measured) |m| try testing.expectApproxEqAbs(m[4], grades.levelled(m[0], m[1], m[2], m[3]), 6e-4);
}

test "lift keeps white, gain keeps black, and tones stay in order" {
    const flat_ends: grading.Params = .{ .toe = 0, .shoulder = 0 };
    for ([_]f32{ -1, -0.4, 0.3, 1 }) |v| {
        var p = flat_ends;
        p.lift = v;
        try testing.expectApproxEqAbs(1, grades.graded(p, .{}, 1), 1e-4);
        p = flat_ends;
        p.gain = v;
        try testing.expectApproxEqAbs(0, grades.graded(p, .{}, 0), 1e-5);
        p = .{ .toe = 0, .shoulder = 0, .lift = v, .gamma = v, .gain = -v, .contrast = v };
        var last: f32 = 0;
        for (0..257) |i| {
            const y = grades.graded(p, .{}, @as(f32, @floatFromInt(i)) / 256);
            try testing.expect(y >= last - 1e-5);
            last = y;
        }
    }
}

test "a wheel moves its dot and keeps the level" {
    var w: Wheel = .{ .red = 0.1, .green = 0.1, .blue = 0.1 };
    try testing.expectApproxEqAbs(0, w.place()[0], 1e-6);
    w.push(.{ 0.3, -0.2 }, 1);
    try testing.expectApproxEqAbs(0.3, w.place()[0], 1e-5);
    try testing.expectApproxEqAbs(-0.2, w.place()[1], 1e-5);
    try testing.expectApproxEqAbs(0.3, w.red + w.green + w.blue, 1e-5);
    // Up is red and right is blue, and it stops at the edge.
    w = .{};
    w.push(.{ 0, 3 }, 1);
    try testing.expect(w.red > w.green and w.red > w.blue);
    try testing.expectApproxEqAbs(1, std.math.hypot(w.place()[0], w.place()[1]), 1e-5);
    w = .{};
    w.push(.{ 1, 0 }, 1);
    try testing.expect(w.blue > w.red and w.blue > w.green);
}

fn testSource() sensor.Source {
    var info = std.mem.zeroes(@FieldType(sensor.Source, "info"));
    info.to_srgb = .{ 1.6, -0.5, -0.1, -0.2, 1.5, -0.3, 0, -0.6, 1.6 };
    // The same camera, the other way.
    const to_srgb: Matrix = .{ .{ 1.6, -0.5, -0.1 }, .{ -0.2, 1.5, -0.3 }, .{ 0, -0.6, 1.6 } };
    const from_xyz = matrices.product(matrices.inverse(to_srgb), matrices.product(fwg.outOf(color_spaces.srgb), matrices.inverse(fwg.to_xyz_d65)));
    for (&info.from_xyz) |*m| for (m, 0..) |*v, i| {
        v.* = @floatCast(from_xyz[i / 3][i % 3]);
    };
    return .{ .info = info };
}

test "greys of a digital picture stay grey, and white is where the sensor is full" {
    const source = testSource();
    var e: Edit = .{ .medium = .color_digital, .source = .{ .wb_r = 2, .wb_b = 1.5 }, .tone = .{ .invert = false, .toe = 0, .shoulder = 0 }, .roll_off = 0 };
    const f: Finish = .of(&source, &e);
    for ([_]f32{ 0, 0.01, 0.18, 0.5, 1 }) |v| {
        for (f.pixel(@splat(v), &.{})) |tone| try testing.expectApproxEqAbs(srgb.toTone(v), tone, 0.002);
    }
    // Green is full there, and the others only seem brighter.
    for (f.pixel(.{ 2, 1, 1.5 }, &.{})) |tone| try testing.expectApproxEqAbs(1, tone, 0.002);
    e.tone.base = -@log10(2.0);
    const lighter: Finish = .of(&source, &e);
    for (lighter.pixel(@splat(0.25), &.{})) |tone| try testing.expectApproxEqAbs(srgb.toTone(0.5), tone, 0.002);
    // And red is red.
    const red = f.pixel(.{ 0.4, 0.1, 0.1 }, &.{});
    try testing.expect(red[0] > red[1] + 0.2 and red[0] > red[2] + 0.2);
}

test "colors that sRGB doesn't have are eased into it, not cut off" {
    const source = testSource();
    const f: Finish = .of(&source, &.{ .medium = .color_digital, .tone = .{ .invert = false, .toe = 0, .shoulder = 0 } });
    // Two reds outside it, one further than the other, stay apart.
    const less = f.pixel(.{ 0.55, 0.115, 0.13 }, &.{});
    const more = f.pixel(.{ 0.55, 0.105, 0.13 }, &.{});
    try testing.expect(more[1] > 0 and less[1] > more[1]);
}

/// Edits that go through everything there is.
const samples = [_]Edit{
    .{ .medium = .color_digital, .tone = .{ .invert = false, .toe = 0, .shoulder = 0 } },
    .{ .medium = .color_digital, .source = .{ .wb_r = 2, .wb_b = 1.5 }, .tone = .{ .invert = false, .exposure = -1, .contrast = 0.4, .shadows = 0.5, .shoulder = 0.5 }, .wheels = .{ .gain = .{ .red = 0.5, .blue = -0.2 } }, .chroma = .{ .saturation = 0.4, .boost = 0.7 } },
    .{ .medium = .color_film, .colors = .{ .measured = true, .gain = 1.4, .levels = sample_levels, .balance = .{ .green = 9, .blue = 22 } }, .tone = .{ .toe = 0, .shoulder = 0 } },
    .{ .medium = .color_film, .colors = .{ .measured = true, .gain = 1.4, .levels = sample_levels, .balance = .{ .green = 9, .blue = 22 } }, .filtration = .{ .magenta = 10 }, .tone = .{ .exposure = 0.7, .lift = -0.1, .gamma = 0.2, .highlights = -0.5, .printing = .{ .grade = 3 } }, .wheels = .{ .lift = .{ .red = 0.2 }, .gamma = .{ .green = -0.3, .blue = 0.1 }, .gain = .{ .blue = -0.4 } }, .chroma = .{ .saturation = -0.3, .boost = -0.6 } },
    .{ .medium = .color_film, .tone = .{ .invert = false, .toe = 0, .shoulder = 0 }, .colors = .{ .measured = true, .gain = 0.9, .levels = sample_levels } },
    .{ .medium = .color_film },
    .{ .medium = .color_digital, .tone = .{ .invert = false, .toe = 0 }, .channel_curves = sample_curves },
    masked_sample,
    sliced_sample,
    sliced_masks_sample,
};
const sliced_sample: Edit = blk: {
    var e: Edit = .{ .medium = .color_digital, .tone = .{ .invert = false, .toe = 0 }, .chroma = .{ .hue = -40, .boost = 0.3 }, .slices = sample_slices };
    e.masks.items[0].grade = .{ .chroma = .{ .hue = 170 } };
    e.masks.items[1].grade = .{ .chroma = .{ .hue = -90, .saturation = 0.3 } };
    e.masks.len = 2;
    break :blk e;
};
/// Slices in some masks only.
const sliced_masks_sample: Edit = blk: {
    var e: Edit = .{ .medium = .color_digital, .tone = .{ .invert = false, .toe = 0 } };
    e.masks.items[0].grade = .{ .exposure = 0.3, .slices = sample_slices };
    e.masks.items[2].grade = .{ .slices = .{ .cyan = .{ .hue = 1, .density = 0.7 }, .yellow = .{ .hue = -0.5, .center = 1, .saturation = 0.5 } } };
    e.masks.len = 3;
    break :blk e;
};
const sample_slices: slices.Slices = .{
    .red = .{ .hue = -0.6, .density = 0.8 },
    .skin = .{ .saturation = 0.4 },
    .green = .{ .center = -0.7, .hue = -1, .saturation = -0.5, .density = 0.4 },
    .blue = .{ .density = -1, .saturation = 0.6 },
    .magenta = .{ .hue = 1, .saturation = -1 },
};
const sample_curves: curve.Channels = blk: {
    var out: curve.Channels = .{};
    _ = out.red.insert(.{ 0.4, 0.55 });
    _ = out.blue.insert(.{ 0.3, 0.2 });
    out.blue.move(0, .{ 0, 0.1 });
    break :blk out;
};
const masked_sample: Edit = blk: {
    var e: Edit = .{ .medium = .color_digital, .source = .{ .wb_r = 2, .wb_b = 1.5 }, .tone = .{ .invert = false, .exposure = 0.4, .toe = 0 }, .chroma = .{ .saturation = 0.2 } };
    e.channel_curves = sample_curves;
    e.masks.items[0].grade = .{ .exposure = 1.5, .contrast = 0.3, .wheels = .{ .gamma = .{ .red = 0.6, .blue = -0.4 } }, .chroma = .{ .saturation = 0.5 } };
    e.masks.items[1].grade = .{ .exposure = -2, .lift = 0.4, .gamma = -0.3, .gain = -0.5, .shadows = 0.4, .highlights = -0.6, .chroma = .{ .saturation = -0.9, .boost = 0.8 } };
    e.masks.items[2] = .{};
    e.masks.len = 3;
    break :blk e;
};
const sample_levels: film.Levels = .{ .low = .{ 0.21, 0.12, 0.09 }, .high = .{ 0.83, 0.55, 0.41 }, .mean = 0.45 };

/// Mostly dark, and some far outside what sRGB has.
fn sampleColor(r: std.Random, i: usize) [3]f32 {
    var camera: [3]f32 = undefined;
    for (&camera) |*v| v.* = std.math.pow(f32, r.float(f32), if (i % 2 == 0) 3 else 1);
    return camera;
}

/// As `color_test` in the shader has it: every other mask is there where the rest
/// aren't.
fn sampleCover(k: f32) [masks.max]f32 {
    var out: [masks.max]f32 = undefined;
    for (&out, 0..) |*v, i| v.* = if (i % 2 == 0) k else 1 - k;
    return out;
}

test "the tables give the colors of the exact maths" {
    const source = testSource();
    var random: std.Random.DefaultPrng = .init(1);
    const curves = try testing.allocator.alloc(Curves, 1 + masks.max);
    defer testing.allocator.free(curves);
    for (samples) |e| for (std.enums.values(fwg.Gamut)) |gamut| {
        var f: Finish = .of(&source, &e);
        f.gamut = gamut;
        for (curves[0 .. 1 + f.masks.len], 0..) |*o, i| o.bakeOne(&f, i);
        const tables: Tables = .of(&f, curves[0 .. 1 + f.masks.len]);
        for (0..20_000) |i| {
            const camera = sampleColor(random.random(), i);
            const cover = sampleCover(random.random().float(f32));
            for (f.pixel(camera, cover[0..f.masks.len]), tables.pixel(&f, camera, cover[0..f.masks.len], .{})) |exact, v| try testing.expectApproxEqAbs(exact, v, 0.5 / 255.0);
        }
    };
}

test "eight pixels at once are what they are one at a time" {
    const source = testSource();
    var random: std.Random.DefaultPrng = .init(3);
    const r = random.random();
    const curves = try testing.allocator.alloc(Curves, 1 + masks.max);
    defer testing.allocator.free(curves);
    for (samples) |e| for (std.enums.values(fwg.Gamut)) |gamut| {
        var f: Finish = .of(&source, &e);
        f.gamut = gamut;
        const own = curves[0 .. 1 + f.masks.len];
        Curves.bakeAll(own, &f);
        const tables: Tables = .of(&f, own);
        for (0..4000) |round| {
            var camera: [3]simd.F = undefined;
            var cover: [masks.max]simd.F = undefined;
            inline for (0..simd.n) |i| {
                for (&camera, sampleColor(r, round + i)) |*o, v| o[i] = if (round == 0 and i == 0) 0 else v;
                for (&cover, sampleCover(if (r.boolean()) r.float(f32) else 0)) |*o, v| o[i] = v;
            }
            const all = tables.pixels(&f, camera, cover[0..f.masks.len], null);
            inline for (0..simd.n) |i| {
                var under: [masks.max]f32 = undefined;
                for (&under, cover) |*o, v| o.* = v[i];
                const one = tables.pixel(&f, .{ camera[0][i], camera[1][i], camera[2][i] }, under[0..f.masks.len], .{});
                for (one, all) |want, v| try testing.expectApproxEqAbs(want, v[i], 1e-6);
            }
        }
    };
}

test "how light colors are, by tables" {
    const gpa = testing.allocator;
    var random: std.Random.DefaultPrng = .init(4);
    var done: [3]Proxy = undefined;
    for (&done) |*p| p.* = try .init(gpa, 8 * 101, 8 * 7);
    defer for (&done) |*p| p.deinit(gpa);
    var out: Proxy = try .init(gpa, 8 * 101, 8 * 7);
    defer out.deinit(gpa);
    for (&done) |*p| for (p.data, 0..) |*v, i| {
        v.* = if (i < 3) 0 else std.math.pow(f32, random.random().float(f32), 3);
    };
    color.see(&done, .srgb, &out);
    for (out.data, 0..) |v, i| {
        const want = color.greyOf(.{ done[0].data[i], done[1].data[i], done[2].data[i] });
        try testing.expectApproxEqAbs(want, std.math.pow(f32, v, 1.0 / 2.2), 0.2 / 255.0);
    }
    // The same colors are as light in Display P3, which has all of those in sRGB.
    for (0..done[0].data.len) |i| {
        var light: [3]f32 = undefined;
        for (&light, &done) |*o, *p| o.* = srgb.toLight(p.data[i]);
        const wide = matrices.times(comptime matrices.product(fwg.outOf(color_spaces.display_p3), matrices.inverse(fwg.outOf(color_spaces.srgb))), light);
        for (&done, wide) |*p, v| p.data[i] = srgb.toTone(std.math.clamp(v, 0, 1));
    }
    const before = try gpa.dupe(f32, out.data);
    defer gpa.free(before);
    color.see(&done, .display_p3, &out);
    for (out.data, before) |v, want| try testing.expectApproxEqAbs(std.math.pow(f32, want, 1.0 / 2.2), std.math.pow(f32, v, 1.0 / 2.2), 0.5 / 255.0);
}

test "the shader gives the colors of the exact maths" {
    const unproofed: [4]f32 = @splat(0);
    const gpa = testing.allocator;
    const n = 5000;
    const source = testSource();
    const curves = try gpa.alloc(Curves, 1 + masks.max);
    defer gpa.free(curves);
    const in = try gpa.alloc([4]f32, n);
    defer gpa.free(in);
    const out = try gpa.alloc([4]f32, n);
    defer gpa.free(out);
    var random: std.Random.DefaultPrng = .init(2);
    // A process whose table mixes the colors, on a grid that isn't the whole range.
    const grid = try gpa.alloc([3]f32, 9 * 9 * 9);
    defer gpa.free(grid);
    for (grid, 0..) |*rgb, i| {
        const r = @as(f32, @floatFromInt(i / 81)) / 8;
        const g = @as(f32, @floatFromInt(i / 9 % 9)) / 8;
        const b = @as(f32, @floatFromInt(i % 9)) / 8;
        rgb.* = .{ r * 0.8 + g * g * 0.2, @sqrt(g) * 0.7 + b * 0.3, b * (1 - 0.4 * r) + 0.05 };
    }
    var table: color_table.Table = .init(grid, 9, .adobe, .g2_2);
    table.high = .{ 0.9, 1, 1 };
    const packed_table = try table.forShader(gpa);
    defer gpa.free(packed_table);
    // And profiles of Lightroom, in some light, without their tone curve and with it.
    var made: std.heap.ArenaAllocator = .init(gpa);
    defer made.deinit();
    var profile = try dcp.read(gpa, try dcp.sample(made.allocator()));
    defer profile.deinit();
    const packed_profile = try profile.forShader(gpa);
    defer gpa.free(packed_profile);
    const mixes = [_]detail.Mix{ .{}, .{ .sharpen = 0.7, .blur = 0.5, .texture = -0.4, .clarity = 0.8, .dehaze = 0.6 }, .{ .texture = 0.5, .clarity = -0.6 }, .{ .dehaze = -0.5 } };
    const shape = InColors.shapeOf(.{ .masking = 0.3, .keep_edges = 0.4 });
    var beyond: usize = 0;
    for (0..mixes.len * samples.len + 6) |s| for (std.enums.values(fwg.Gamut)) |gamut| {
        const with_table = s >= mixes.len * samples.len;
        const e = samples[s % samples.len];
        const mix = mixes[if (with_table) 0 else s / samples.len];
        var view = std.mem.zeroes(c.FcImageView);
        view.detail = .{ shape.masking, shape.keep_edges, 1, if (mix.isNone()) 0 else 1 };
        view.detail_tone = .{ shape.base, shape.range, 1, 1 };
        view.mix_a[0] = .{ mix.sharpen, mix.blur, mix.texture, mix.clarity };
        view.mix_b[0][0] = mix.dehaze;
        // As while the white balance is dragged.
        var f: Finish = .from(&source, &e, .{ e.source.wb_r * 1.1, e.source.wb_b * 0.8 });
        const with_profile = s >= mixes.len * samples.len + 2;
        if (with_profile) {
            f.look = .{ .dcp = .{ .profile = &profile, .cool = 0.3, .tone_curve = s % 2 == 0 } };
        } else if (with_table) f.look = .{ .table = &table };
        f.gamut = gamut;
        // Clipping is marked in another one, by the brightest channel there.
        f.measured = if (gamut == .srgb) .display_p3 else .srgb;
        var other = f;
        other.gamut = f.measured;
        const look: []const f32 = if (with_profile) packed_profile else if (with_table) packed_table else &color_table.Table.none;
        const all = curves[0 .. 1 + f.masks.len];
        for (all, 0..) |*o, i| o.bakeOne(&f, i);
        const tables: Tables = .of(&f, all);
        const other_tables: Tables = .of(&other, all);
        for (in, 0..) |*v, i| v.* = sampleColor(random.random(), i) ++ .{random.random().float(f32)};
        const finish = f.forShader(1, .window);
        switch (c.fc_test_colors(@import("../../platform/shaders.zig").source, &view, &finish, &curves[0].channels[0], all.len * Curves.floats, look.ptr, look.len, &Stock.none, Stock.none.len, &unproofed, unproofed.len, &in[0], &out[0], n)) {
            0 => {},
            // Where tests run without a GPU.
            1 => return error.SkipZigTest,
            else => return error.Shader,
        }
        for (in, out) |v, got| {
            var light = v[0..3].*;
            if (!mix.isNone()) {
                const k = v[3];
                // The layers that `color_test` makes up.
                const made_up: detail.SampleLanes = .{ .texture = @splat(k - 0.5), .clarity = @splat(0.5 - k), .veil = @splat(0.6 * k), .edge = @splat(0.5 * k), .fine = @splat(0.4 * k - 0.2) };
                var lanes: [3]simd.F = undefined;
                for (&lanes, light, f.scale) |*o, one, by| o.* = @splat(one * by);
                InColors.applyTo(&lanes, .of(mix), shape, &f.tones(), f.full, made_up, .{ @splat(k - 0.5), @splat(0.3 * k), @splat(-0.2 * k) });
                for (&light, lanes, f.scale) |*o, one, by| o.* = one[0] / by;
            }
            const cover = sampleCover(v[3]);
            // What exports make of it.
            for (tables.pixel(&f, light, cover[0..f.masks.len], .{}), got[0..3].*) |exported, x| try testing.expectApproxEqAbs(exported, x, 0.5 / 255.0);
            try testing.expectApproxEqAbs(std.mem.max(f32, &other_tables.pixel(&other, light, cover[0..f.masks.len], .{})), got[3], 0.5 / 255.0);
            // Where a curve begins steeply in the deepest shadows, the steps of the tables show.
            var off: f32 = 0;
            for (f.pixel(light, cover[0..f.masks.len]), got[0..3].*) |exact, x| off = @max(off, @abs(exact - x));
            try testing.expect(off <= 2.0 / 255.0);
            if (off > 1.0 / 255.0) beyond += 1;
        }
    };
    try testing.expect(beyond * 10_000 <= (mixes.len * samples.len + 2) * 2 * n);
}

/// Pictures with something above white, with HDR on.
fn brightSamples() [11]Edit {
    var negative = masked_sample;
    negative.medium = .color_film;
    negative.colors = samples[2].colors;
    negative.tone.invert = true;
    var out = [_]Edit{ samples[0], samples[1], samples[6], masked_sample, sliced_sample, sliced_masks_sample, samples[2], samples[3], negative, samples[4], samples[4] };
    for (&out) |*e| {
        e.tone.exposure += 2;
        e.hdr = .{ .enabled = true, .stops = 2 };
    }
    out[2].roll_off = 0;
    for (out[6..]) |*e| e.tone.exposure -= 2;
    out[7].hdr.color = 1;
    out[7].hdr.start = 0.6;
    out[8].hdr.color = 0.2;
    out[10].hdr.slide_color = 0.7;
    return out;
}

test "the shader shows colors in HDR as the exact maths has them" {
    const gpa = testing.allocator;
    const n = 5000;
    const source = testSource();
    const tables = try gpa.alloc(Curves, 2 * (1 + masks.max));
    defer gpa.free(tables);
    const in = try gpa.alloc([4]f32, n);
    defer gpa.free(in);
    const out = try gpa.alloc([4]f32, n);
    defer gpa.free(out);
    var random: std.Random.DefaultPrng = .init(8);
    for (in, 0..) |*v, i| v.* = sampleColor(random.random(), i) ++ .{random.random().float(f32)};
    const unproofed: [4]f32 = @splat(0);
    var brightest: f32 = 0;
    for (brightSamples()) |e| for (std.enums.values(fwg.Gamut)) |gamut| for ([_]f32{ 0, 0.7, 2, 4 }) |room| {
        var f: Finish = .from(&source, &e, .{ e.source.wb_r * 1.1, e.source.wb_b * 0.8 });
        f.gamut = gamut;
        const each = 1 + f.masks.len;
        for (tables[0..each], tables[each..][0..each], 0..) |*normal, *above, i| {
            normal.bakeOne(&f, i);
            above.bakeAbove(&f, i);
        }
        var view = std.mem.zeroes(c.FcImageView);
        view.hdr[2] = room;
        view.hdr_smooth[0] = 0.6;
        const finish = f.forShader(1, .window);
        switch (c.fc_test_colors(@import("../../platform/shaders.zig").source, &view, &finish, &tables[0].channels[0], 2 * each * Curves.floats, &color_table.Table.none, color_table.Table.none.len, &Stock.none, Stock.none.len, &unproofed, unproofed.len, &in[0], &out[0], n)) {
            0 => {},
            1 => return error.SkipZigTest,
            else => return error.Shader,
        }
        for (in, out) |v, got| {
            const cover = sampleCover(v[3]);
            // The grain that `color_test` makes up.
            var texel: [4]f32 = .{ v[3] - 0.5, 0.2, 0.3 * v[3], v[3] };
            for (texel[0..3], v[0..3]) |*o, one| o.* += @log2(@max(one, 1e-7));
            var calm = v[0..3].*;
            for (&calm, calming.calming(texel, calm, 0.6)) |*o, by| o.* *= by;
            for (f.pixelAboveBy(v[0..3].*, calm, cover[0..f.masks.len], room), got[0..3].*) |exact, x| {
                try testing.expectApproxEqAbs(exact, x, 3.0 / 255.0);
                // What is added before comparing makes it a little more in between.
                try testing.expect(x <= srgb.toTone(@exp2(@min(room, 2))) + 5e-3);
                brightest = @max(brightest, x);
            }
        }
    };
    try testing.expect(brightest > srgb.toTone(3.5));
}

test "exports in HDR are what the screen shows with all the room" {
    const gpa = testing.allocator;
    const source = testSource();
    const w = 200;
    const h = 20;
    var planes: [3][]f16 = undefined;
    var out: [3][]f32 = undefined;
    for (&planes, &out) |*p, *o| {
        p.* = try gpa.alloc(f16, w * h);
        o.* = try gpa.alloc(f32, w * h);
    }
    defer for (planes, out) |p, o| {
        gpa.free(p);
        gpa.free(o);
    };
    var random: std.Random.DefaultPrng = .init(10);
    for (0..w * h) |i| for (planes, sampleColor(random.random(), i)) |p, v| {
        p[i] = @floatCast(v);
    };
    for (brightSamples()) |e| for (std.enums.values(fwg.Gamut)) |gamut| {
        var f: Finish = .of(&source, &e);
        f.gamut = gamut;
        try f.runAbove(gpa, f16, .{ planes[0], planes[1], planes[2] }, w, 0, 0, out, w, .{}, null);
        for (0..w * h) |i| {
            const camera: [3]f32 = .{ planes[0][i], planes[1][i], planes[2][i] };
            for (f.pixelAbove(camera, &.{}, f.hdr_stops), out) |want, o| try testing.expectApproxEqAbs(want, srgb.toTone(srgb.toLight(o[i]) * @exp2(f.hdr_stops)), 3.0 / 255.0);
        }
        // With masks as well.
        if (f.masks.len == 0) continue;
        const each = 1 + f.masks.len;
        const curves = try gpa.alloc(Curves, 2 * each);
        defer gpa.free(curves);
        Curves.bakeAll(curves[0..each], &f);
        for (curves[each..], 0..) |*o, i| o.bakeAbove(&f, i);
        const tables: Tables = .of(&f, curves[0..each]);
        for (0..1000) |i| {
            const camera: [3]f32 = .{ planes[0][i], planes[1][i], planes[2][i] };
            const cover = sampleCover(random.random().float(f32));
            const got = tables.pixelAbove(curves[each..], &f, camera, camera, cover[0..f.masks.len], .{});
            for (f.pixelAbove(camera, cover[0..f.masks.len], f.hdr_stops), got) |want, o| try testing.expectApproxEqAbs(want, srgb.toTone(srgb.toLight(o) * @exp2(f.hdr_stops)), 3.0 / 255.0);
        }
    };
}

test "HDR leaves what is below the knee, and a full sensor is white" {
    const source = testSource();
    var random: std.Random.DefaultPrng = .init(9);
    for (brightSamples()[0..3]) |e| {
        const f: Finish = .of(&source, &e);
        try testing.expect(f.goesAbove());
        const knee = srgb.toTone(fwg.fromLog(f.ends.white.knee * grades.paper));
        var below: usize = 0;
        for (0..5000) |i| {
            const camera = sampleColor(random.random(), i);
            const normal = f.pixel(camera, &.{});
            try testing.expectEqual(normal, f.pixelAbove(camera, &.{}, 0));
            const wide = f.light(camera);
            var top: f32 = 0;
            for (wide, 0..) |v, k| top = @max(top, grades.balanced(f.gradeFor(k), f.ends.lift, fwg.toLog(@max(0, v) * @exp2(f.grade.exposure)) / grades.paper));
            if (srgb.toTone(fwg.fromLog(top * grades.paper)) >= knee) continue;
            below += 1;
            for (normal, f.pixelAbove(camera, &.{}, 2)) |want, got| {
                // What only another space cuts off at white goes on in HDR.
                if (want > 0.9999 and got > want) continue;
                try testing.expectApproxEqAbs(want, got, 1e-4);
            }
        }
        try testing.expect(below > 50);
        // Also under a grade that tints white.
        const sun = f.pixelAbove(@splat(f.full), &.{}, 2);
        for (sun) |v| try testing.expectApproxEqAbs(sun[0], v, 2e-3);
        try testing.expect(sun[0] > srgb.toTone(2));
    }
    // Nothing is above white in an untouched picture, nor in HDR.
    var e = samples[0];
    e.hdr.enabled = true;
    const f: Finish = .of(&source, &e);
    try testing.expect(!f.goesAbove());
    for (0..101) |i| for (f.pixelAbove(@splat(f.full * @as(f32, @floatFromInt(i)) / 100), &.{}, 2)) |v| try testing.expect(v <= 1.001);
    // But a mask can take it there.
    e.masks.items[0].grade.exposure = 1;
    e.masks.len = 1;
    try testing.expect(Finish.of(&source, &e).goesAbove());
}

test "film in color gets brighter where it was light, and stays as it is below that" {
    const source = testSource();
    var random: std.Random.DefaultPrng = .init(12);
    for ([_]Edit{ samples[2], samples[4] }) |sample| for ([_]f32{ 0, 0.5, 1 }) |share| {
        var e = sample;
        e.hdr = .{ .enabled = true };
        // Each kind goes by its own.
        if (e.tone.invert) e.hdr.color = share else e.hdr.slide_color = share;
        const f: Finish = .of(&source, &e);
        try testing.expect(f.goesAbove());
        var below: usize = 0;
        var above: usize = 0;
        for (0..5000) |i| {
            const camera = sampleColor(random.random(), i);
            const normal = f.pixel(camera, &.{});
            const got = f.pixelAbove(camera, &.{}, 2);
            try testing.expectEqual(normal, f.pixelAbove(camera, &.{}, 0));
            const top = @max(normal[0], normal[1], normal[2]);
            if (top < 0.7) {
                below += 1;
                for (normal, got) |want, v| try testing.expectApproxEqAbs(want, v, 1e-4);
            } else for (got) |v| {
                if (v > 1.01) above += 1;
                try testing.expect(v <= srgb.toTone(4) + 1e-3);
            }
        }
        try testing.expect(below > 50 and above > 50);
    };
}

test "at 0% of Highlight color, slides keep the colors of their highlights" {
    const source = testSource();
    var e = samples[4];
    e.hdr = .{ .enabled = true };
    const f: Finish = .of(&source, &e);
    try testing.expectEqual(0, f.shine.?.color);
    const d = &f.film.?;
    var random: std.Random.DefaultPrng = .init(13);
    var bright: usize = 0;
    for (0..5000) |i| {
        const wide = f.light(sampleColor(random.random(), i));
        const got = f.shine.?.gains(f.shine.?.each(d, wide), @splat(1));
        for (got) |v| try testing.expectEqual(got[0], v);
        if (got[0] > 1.5) bright += 1;
    }
    try testing.expect(bright > 50);
    // A negative starts with some of it.
    e.tone.invert = true;
    try testing.expectEqual(0.5, Finish.of(&source, &e).shine.?.color);
}

test "colors in Display P3 are the same but for what sRGB lacks" {
    const source = testSource();
    var e = samples[1];
    e.wheels = .{};
    e.chroma = .{};
    const f: Finish = .of(&source, &e);
    var wide = f;
    wide.gamut = .display_p3;
    // Out of P3, as light, into sRGB: what the window does.
    const back = wide.forShader(1, .window).window;
    var random: std.Random.DefaultPrng = .init(3);
    var beyond: usize = 0;
    var i: usize = 0;
    while (i < 5000) : (i += 1) {
        const camera = sampleColor(random.random(), i);
        const want = f.pixel(camera, &.{});
        const got = wide.pixel(camera, &.{});
        var light: [3]f32 = undefined;
        for (&light, got) |*o, v| o.* = srgb.toLight(v);
        var shown: [3]f32 = undefined;
        for (&shown, back) |*o, row| o.* = row[0] * light[0] + row[1] * light[1] + row[2] * light[2];
        if (@min(shown[0], shown[1], shown[2]) < 0) beyond += 1;
        // Only colors far from grey are eased in differently, and white cuts off others.
        const top = @max(want[0], want[1], want[2]);
        const least = srgb.toLight(@min(want[0], want[1], want[2])) / @max(srgb.toLight(top), 1e-6);
        if (least > 0.25 and top < 0.98) for (want, shown) |a, b| try testing.expectApproxEqAbs(a, srgb.toTone(@max(b, 0)), 0.002);
    }
    try testing.expect(beyond > 100);
    for (f.pixel(@splat(0.2), &.{}), wide.pixel(@splat(0.2), &.{})) |a, b| try testing.expectApproxEqAbs(a, b, 1e-4);
}

test "an untouched grade changes nothing, and any grade keeps greys grey" {
    const source = testSource();
    for (samples) |e| {
        var plainly = e;
        plainly.tone = .{ .invert = e.tone.invert, .toe = color.soft_end, .shoulder = color.soft_end };
        plainly.wheels = .{};
        plainly.channel_curves = .{};
        const f: Finish = .of(&source, &plainly);
        for ([_]f32{ 0, 0.02, 0.3, 0.9 }) |v| {
            const want = if (f.film) |*d| d.apply(@splat(v)) else @as([3]f32, @splat(v));
            for (want, f.finished(@splat(v))) |a, b| try testing.expectApproxEqAbs(a, b, 1e-4);
        }
    }
    // Digital, as film has a balance of its own.
    var alike = samples[1];
    alike.wheels = .{};
    alike.tone.lift = 0.3;
    alike.chroma = .{ .saturation = 1, .boost = 1, .hue = 100 };
    alike.slices = sample_slices;
    const f: Finish = .of(&source, &alike);
    for ([_]f32{ 0.01, 0.1, 0.3 }) |v| {
        const rgb = f.pixel(@splat(v), &.{});
        for (rgb) |x| try testing.expectApproxEqAbs(rgb[0], x, 0.002);
    }
}

test "the curve of a channel changes that one only, after the curve for all" {
    const source = testSource();
    var e: Edit = .{ .medium = .color_digital, .tone = .{ .invert = false, .toe = 0, .shoulder = 0 } };
    _ = e.tone.curve.insert(.{ 0.5, 0.4 });
    const before = Finish.of(&source, &e);
    _ = e.channel_curves.red.insert(.{ 0.4, 0.6 });
    const after = Finish.of(&source, &e);
    for ([_]f32{ 0, 0.05, 0.2, 0.6, 1 }) |v| {
        const a = finishes.tonesOf(before.finished(@splat(v)));
        const b = finishes.tonesOf(after.finished(@splat(v)));
        try testing.expectApproxEqAbs(e.channel_curves.red.eval(a[0]), b[0], 1e-5);
        try testing.expectEqual(a[1..3].*, b[1..3].*);
    }
}

test "how strong colors are" {
    const near = testing.expectApproxEqAbs;
    const weak: [3]f32 = .{ 0.22, 0.2, 0.19 };
    const strong: [3]f32 = .{ 0.5, 0.1, 0.15 };
    for ([_][3]f32{ weak, strong }) |rgb| {
        // Twice as strong, and grey as light as the color was.
        try near(2 * fwg.chroma(rgb), fwg.chroma((Chroma{ .saturation = 1 }).apply(&.{}, &.{}, rgb)), 1e-4);
        const grey = (Chroma{ .saturation = -1 }).apply(&.{}, &.{}, rgb);
        for (grey) |v| try near(grey[0], v, 1e-5);
    }
    const boost: Chroma = .{ .boost = 1 };
    const more = [2]f32{ fwg.chroma(boost.apply(&.{}, &.{}, weak)) / fwg.chroma(weak), fwg.chroma(boost.apply(&.{}, &.{}, strong)) / fwg.chroma(strong) };
    try testing.expect(more[0] > 1.9 and more[1] > 1 and more[1] < 1.4);
    // The order of colors stays, at both ends.
    for ([_]f32{ -1, 1 }) |v| {
        var last: f32 = -1;
        for (0..60) |i| {
            const now = fwg.chroma((Chroma{ .boost = v }).apply(&.{}, &.{}, fwg.fromOklab(0.6, 0, @as(f32, @floatFromInt(i)) * 0.005)));
            try testing.expect(now > last);
            last = now;
        }
    }
}

test "hues turn, and nothing else" {
    const near = testing.expectApproxEqAbs;
    const rgb = fwg.fromOklab(0.6, 0.1, 0.02);
    for ([_]f32{ 90, -90, 180 }, [_][2]f32{ .{ -0.02, 0.1 }, .{ 0.02, -0.1 }, .{ -0.1, -0.02 } }) |hue, to| {
        for (fwg.fromOklab(0.6, to[0], to[1]), (Chroma{ .hue = hue }).apply(&.{}, &.{}, rgb)) |want, v| try near(want, v, 1e-5);
    }
    for ((Chroma{ .hue = 77, .saturation = 0.5 }).apply(&.{}, &.{}, @splat(0.3))) |v| try near(0.3, v, 1e-5);
}

test "a slice changes its own colors, and density the stronger ones more" {
    const near = testing.expectApproxEqAbs;
    const Of = struct {
        fn color(n: slices.Name, strength: f32) [3]f32 {
            const hue = std.math.degreesToRadians(n.hue());
            return fwg.fromOklab(0.6, strength * @cos(hue), strength * @sin(hue));
        }
    };
    const ring: slices.Rings = .of(.{ .blue = .{ .hue = 1, .saturation = 0.5 }, .red = .{ .density = 1 } }, &.{});
    const none: Chroma = .{};
    for (Of.color(.magenta, 0.15), none.apply(&ring, &.{}, Of.color(.blue, 0.1))) |want, v| try near(want, v, 1e-4);
    for ([_]slices.Name{ .skin, .yellow, .green, .cyan, .magenta }) |n| {
        for (Of.color(n, 0.1), none.apply(&ring, &.{}, Of.color(n, 0.1))) |want, v| try near(want, v, 1e-4);
    }
    for (none.apply(&ring, &.{}, @splat(0.3))) |v| try near(0.3, v, 1e-4);
    var last: f32 = 1;
    for ([_]f32{ 0.02, 0.06, 0.15, 0.25 }) |strength| {
        const from = Of.color(.red, strength);
        const to = none.apply(&ring, &.{}, from);
        // All channels alike, so that it is the same color with less light.
        for (from, to) |a, b| try near(to[0] / from[0], b / a, 1e-2);
        try testing.expect(to[0] / from[0] < last);
        last = to[0] / from[0];
    }
    try testing.expect(last < 0.4 and last > 0.25);
}

test "rolling off keeps the detail above white, and tones that don't need it" {
    const near = testing.expectApproxEqAbs;
    try testing.expect(!RollOff.of(1, 1).bends() and !RollOff.of(1.4, 0).bends());
    for ([_]f32{ 1.0001, 1.1, 1.5, 3 }) |top| for ([_]f32{ 0.01, 0.5, 1 }) |amount| {
        const r: RollOff = .of(top, amount);
        try near(1, r.apply(top), 1e-4);
        try testing.expectEqual(r.knee * 0.99, r.apply(r.knee * 0.99));
        var last = r.apply(0);
        for (1..101) |i| {
            const now = r.apply(top * @as(f32, @floatFromInt(i)) / 100);
            try testing.expect(now > last);
            last = now;
        }
    };
    // In a picture: two bright greys that were both white are apart again.
    const source = testSource();
    var e: Edit = .{ .medium = .color_digital, .tone = .{ .invert = false, .exposure = 1, .toe = 0 }, .roll_off = 0 };
    const cut: Finish = .of(&source, &e);
    try testing.expectEqual(cut.pixel(@splat(0.6), &.{}), cut.pixel(@splat(0.9), &.{}));
    e.roll_off = 0.5;
    const eased: Finish = .of(&source, &e);
    try testing.expect(eased.pixel(@splat(0.9), &.{})[1] > eased.pixel(@splat(0.6), &.{})[1] + 0.02);
    try near(1, eased.pixel(@splat(1), &.{})[1], 0.003);
    try near(cut.pixel(@splat(0.05), &.{})[1], eased.pixel(@splat(0.05), &.{})[1], 1e-4);
}

test "lift never makes all of the picture white, unless it is to be cut off" {
    const source = testSource();
    for ([_]f32{ 0.02, 0.5, 1 }) |amount| {
        const r: RollOff = .ofLift(amount);
        // As in Resolve up to 100, from the usual amount on.
        if (amount >= 0.5) try testing.expectEqual(0.5, r.apply(0.5));
        var last: f32 = -3;
        for (0..81) |i| {
            const now = r.apply(@as(f32, @floatFromInt(i)) / 20 - 2);
            try testing.expect(now > last and now < 1);
            last = now;
        }
    }
    var e: Edit = .{ .medium = .color_digital, .tone = .{ .invert = false, .toe = 0, .lift = 2 }, .wheels = .{ .lift = .{ .red = 2 } } };
    const eased: Finish = .of(&source, &e);
    for (eased.finished(@splat(0.01)), eased.finished(@splat(0.5))) |dark, light| try testing.expect(light > dark * 1.2 and light < 1);
    for (eased.finished(@splat(1))) |v| try testing.expectApproxEqAbs(1, v, 1e-3);
    e.roll_off = 0;
    const cut: Finish = .of(&source, &e);
    for (cut.finished(@splat(0.01))) |v| try testing.expectApproxEqAbs(1, v, 1e-3);
}

test "no lift, gamma and gain turn tones around" {
    // Up to the ends of a wheel and of one of its colors together.
    const all = [_]f32{ -4, -2, -0.5, 0, 0.5, 2, 4 };
    for (all) |lift| for (all) |gamma| for (all) |gain| {
        const p: grading.Params = .{ .toe = 0, .shoulder = 0, .lift = lift, .gamma = gamma, .gain = gain };
        var last = grades.graded(p, .{ .lift = .ofLift(0.5) }, 0);
        for (1..51) |i| {
            const now = grades.graded(p, .{ .lift = .ofLift(0.5) }, @as(f32, @floatFromInt(i)) / 50);
            try testing.expect(std.math.isFinite(now) and now >= last - 1e-5);
            last = now;
        }
    };
}

test "exposure brings back what is above white, and leaves the ends of film" {
    const source = testSource();
    var e: Edit = .{ .medium = .color_digital, .tone = .{ .invert = false, .base = -0.6, .exposure = -1.5, .toe = 0, .shoulder = 0 } };
    const f: Finish = .of(&source, &e);
    for (f.pixel(@splat(0.25), &.{})) |x| try testing.expectApproxEqAbs(srgb.toTone(0.25 * 3.981 / 2.828), x, 0.002);
    e = samples[2];
    e.tone.exposure = 2;
    const lighter: Finish = .of(&source, &e);
    const usual: Finish = .of(&source, &samples[2]);
    for (0..3) |k| {
        try testing.expect(lighter.finished(@splat(0.15))[k] >= usual.finished(@splat(0.15))[k]);
        try testing.expect(lighter.finished(@splat(1))[k] < 0.02);
    }
}

test "another white balance only scales the scan" {
    const source = testSource();
    var e: Edit = .{ .medium = .color_digital, .source = .{ .wb_r = 1.5, .wb_b = 2 }, .tone = .{ .invert = false } };
    const f: Finish = .from(&source, &e, .{ 2, 1.5 });
    for (Finish.of(&source, &e).pixel(.{ 0.225, 0.2, 0.1 * 2.0 / 1.5 }, &.{}), f.pixel(.{ 0.3, 0.2, 0.1 }, &.{})) |want, got| try testing.expectApproxEqAbs(want, got, 1e-4);
    const now: Scan = .of(&e);
    e.source.wb_r = 2;
    try testing.expect(now.isNear(&.of(&e)));
    e.lens.manual = .{ .amount = 0.5 };
    try testing.expect(!now.isNear(&.of(&e)));
}

test "finished tones pass through the tone of a plain edit" {
    const e = color.plain(.{ .medium = .color_film, .tone = .{ .contrast = 0.5 } });
    for ([_]f32{ 0, 0.1, 0.5, 0.9, 1 }) |v| {
        try testing.expectApproxEqAbs(v, grading.apply(e.tone, color.asLight(v)), 0.002);
        try testing.expectApproxEqAbs(v, color.greyOf(@splat(v)), 1e-4);
    }
}

test "stops are counted from the white point, by the fullest channel" {
    const source = testSource();
    var e: Edit = .{ .medium = .color_digital, .tone = .{ .invert = false, .base = 0 } };
    const full = Finish.of(&source, &e).full;
    try testing.expectApproxEqAbs(0, Finish.of(&source, &e).stops(@splat(full)), 1e-4);
    try testing.expectApproxEqAbs(-2, Finish.of(&source, &e).stops(.{ full / 16, full / 4, full / 8 }), 1e-4);
    // More than full is no more than full.
    try testing.expectApproxEqAbs(0, Finish.of(&source, &e).stops(.{ full * 2, full, full }), 1e-4);
    // White two stops lower.
    e.tone.base = -2 * @log10(2.0);
    try testing.expectApproxEqAbs(2, Finish.of(&source, &e).stops(@splat(full)), 1e-4);
}

test "a mask grades where it is, brings back what was clipped, and does nothing by itself" {
    const source = testSource();
    var e: Edit = .{ .medium = .color_digital, .tone = .{ .invert = false, .exposure = 2, .toe = 0, .shoulder = 0 }, .roll_off = 0 };
    e.masks.len = 1;
    const m = &e.masks.items[0];
    const bright: [3]f32 = @splat(0.6);
    {
        const f: Finish = .of(&source, &e);
        for (f.pixel(bright, &.{}), f.pixel(bright, &.{1})) |a, b| try testing.expectApproxEqAbs(a, b, 1e-5);
    }
    m.grade.exposure = -2;
    const f: Finish = .of(&source, &e);
    try testing.expectEqual(f.pixel(bright, &.{}), f.pixel(bright, &.{0}));
    for (f.pixel(bright, &.{0})) |v| try testing.expectApproxEqAbs(1, v, 1e-3);
    // As if the picture had never been made lighter.
    for (f.pixel(bright, &.{1})) |v| try testing.expectApproxEqAbs(srgb.toTone(0.6), v, 0.002);
    const half = f.pixel(bright, &.{0.5})[0];
    try testing.expect(half < 0.97 and half > srgb.toTone(0.6) + 0.03);
    // Its colors, and only there.
    m.grade = .{ .chroma = .{ .saturation = -1 } };
    const grey: Finish = .of(&source, &e);
    const red: [3]f32 = .{ 0.1, 0.03, 0.03 };
    const without = grey.pixel(red, &.{1});
    try testing.expectApproxEqAbs(without[0], without[1], 0.002);
    try testing.expect(grey.pixel(red, &.{0})[0] > without[0] + 0.05);
}

test "masks go by the colors of the finished picture without its grade" {
    const source = testSource();
    var random: std.Random.DefaultPrng = .init(3);
    for ([_]usize{ 0, 2, 4 }) |which| {
        var e = samples[which];
        e.roll_off = 0;
        const f: Finish = .of(&source, &e);
        var graded_one = e;
        graded_one.tone.exposure = 1;
        graded_one.tone.lift = 0.4;
        graded_one.wheels.gain.red = 0.8;
        const other: Finish = .of(&source, &graded_one);
        for (0..200) |i| {
            const camera = sampleColor(random.random(), i);
            const now = f.ungraded(camera);
            try testing.expectEqual(now, other.ungraded(camera));
            for (finishes.tonesOf(now), finishes.tonesOf(f.finished(f.light(camera)))) |a, b| try testing.expectApproxEqAbs(b, a, 0.003);
        }
    }
}

test "the shader shows colors on paper as the table says" {
    const gpa = testing.allocator;
    const proof = @import("../../output/print/proof.zig");
    const n = 5000;
    const source = testSource();
    const curves = try gpa.create(Curves);
    defer gpa.destroy(curves);
    const in = try gpa.alloc([4]f32, n);
    defer gpa.free(in);
    const out = try gpa.alloc([4]f32, n);
    defer gpa.free(out);
    var choice: Choice = .{ .paper = .{ .kind = .profile } };
    choice.paper.path = @TypeOf(choice.paper.path).from("/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc").?;
    const papers: *proof.InColors = try .of(gpa, &choice);
    defer gpa.destroy(papers);
    var random: std.Random.DefaultPrng = .init(8);
    for (std.enums.values(fwg.Gamut)) |gamut| {
        var f: Finish = .of(&source, &samples[0]);
        f.gamut = gamut;
        curves.bakeOne(&f, 0);
        for (in, 0..) |*v, i| v.* = sampleColor(random.random(), i) ++ .{0};
        const finish = f.forShader(1, .window);
        var view = std.mem.zeroes(c.FcImageView);
        var finished: [n][4]f32 = undefined;
        // Without paper first, as what goes in must be the very same.
        for ([_]f32{ 0, 1 }, [_][]([4]f32){ &finished, out }) |on, to| {
            view.proof[0] = on;
            switch (c.fc_test_colors(@import("../../platform/shaders.zig").source, &view, &finish, &curves.channels[0], Curves.floats, &color_table.Table.none, color_table.Table.none.len, &Stock.none, Stock.none.len, &papers.grids[0][0][0], papers.grids.len * proof.InColors.nodes * 4, &in[0], &to[0], n)) {
                0 => {},
                1 => return error.SkipZigTest,
                else => return error.Shader,
            }
        }
        for (finished, out) |before, got| for (papers.apply(gamut, before[0..3].*), got) |want, x| try testing.expectApproxEqAbs(want, x, 0.002);
    }
}

/// What `color_test` in the shader makes up for the pixel `i` of a picture, by its fourth value.
fn placeOf(f: *const Finish, i: usize, k: f32) [2]film_look.Here {
    const noise = f.film_look.size.lanes(@splat(@as(f32, @floatFromInt(i % 97)) * 1.5 + 0.5), @splat(@as(f32, @floatFromInt(i / 97)) * 1.5 + 0.5), 1.5);
    var out: [2]film_look.Here = undefined;
    for (&out, [_][3]f32{ .{ 0.02, 0.008, -0.003 }, .{ 0.05, 0.02, -0.01 } }) |*o, glow| {
        o.noise = noise;
        o.spread = f.film_look.size.spreadAt(1.5);
        for (&o.glow, glow) |*v, g| v.* = @splat(k * g);
    }
    return out;
}

test "the shader gives pictures the film look that exports have, in HDR as well" {
    const gpa = testing.allocator;
    stocks.setFolder(gpa, testing.io, stocks.for_tests);
    defer stocks.close();
    const n = 3000;
    const source = testSource();
    const tables = try gpa.alloc(Curves, 2 * (1 + masks.max));
    defer gpa.free(tables);
    const in = try gpa.alloc([4]f32, n);
    defer gpa.free(in);
    const out = try gpa.alloc([4]f32, n);
    defer gpa.free(out);
    var random: std.Random.DefaultPrng = .init(21);
    for (in, 0..) |*v, i| v.* = sampleColor(random.random(), i) ++ .{random.random().float(f32)};
    const unproofed: [4]f32 = @splat(0);
    const settings = [_]film_look.Settings{
        .{ .stock = .balanced },
        .{ .stock = .rich, .amount = 0.6, .grain = 0.5, .grain_style = 0, .bleach = 0.3 },
        .{ .stock = .tungsten, .grain = 1, .halation = 1, .bloom = 1 },
        .{ .halation = 0.7, .grain_size = 1, .grain = 0.3, .grain_style = 1, .bleach = 0 },
        .{ .stock = .faded, .grain = 0.6, .grain_style = 0.2, .bloom = 1, .halation_radius = 1 },
    };
    const bright = brightSamples();
    // Compiling the shader takes the most time, so not every one with every other. Masks,
    // film in color, a negative and a slide are among the pictures.
    for (settings, 0..) |s, turn| for ([_]usize{ 0, 3, 6, 8, 9 }, 0..) |which, other| for ([_]f32{ 0, 4 }) |room| {
        if ((turn + other) % 2 == 1) continue;
        const gamut: fwg.Gamut = if (turn % 2 == 0) .srgb else .display_p3;
        var e = bright[which];
        e.film_look = s;
        e.geometry.src_w = 6000;
        e.geometry.src_h = 4000;
        var f: Finish = .of(&source, &e);
        f.gamut = gamut;
        const each = 1 + f.masks.len;
        for (tables[0..each], tables[each..][0..each], 0..) |*normal, *above, i| {
            normal.bakeOne(&f, i);
            above.bakeAbove(&f, i);
        }
        const t: Tables = .of(&f, tables[0..each]);
        var view = std.mem.zeroes(c.FcImageView);
        view.hdr[2] = room;
        const finish = f.forShader(1, .window);
        const stock = if (f.film_look.stock) |of| try of.forShader(gpa) else try gpa.dupe(f32, &Stock.none);
        defer gpa.free(stock);
        switch (c.fc_test_colors(@import("../../platform/shaders.zig").source, &view, &finish, &tables[0].channels[0], 2 * each * Curves.floats, &color_table.Table.none, color_table.Table.none.len, stock.ptr, stock.len, &unproofed, unproofed.len, &in[0], &out[0], n)) {
            0 => {},
            1 => return error.SkipZigTest,
            else => return error.Shader,
        }
        for (in, out, 0..) |v, got, i| {
            const cover = sampleCover(v[3]);
            const places = placeOf(&f, i, v[3]);
            const here: Tables.Places = .{ .normal = if (f.film_look.isLocal()) &places[0] else null, .above = if (f.film_look.isLocal()) &places[1] else null };
            const camera = v[0..3].*;
            if (room == 0) {
                for (t.pixel(&f, camera, cover[0..f.masks.len], here), got[0..3]) |want, x| try testing.expectApproxEqAbs(want, x, 1.0 / 255.0);
                continue;
            }
            for (t.pixelAbove(tables[each..][0..each], &f, camera, camera, cover[0..f.masks.len], here), got[0..3]) |want, x| {
                try testing.expectApproxEqAbs(srgb.toTone(srgb.toLight(want) * @exp2(f.hdr_stops)), x, 4.0 / 255.0);
            }
        }
    };
}

test "eight pixels with a film look are what they are one at a time" {
    stocks.setFolder(testing.allocator, testing.io, stocks.for_tests);
    defer stocks.close();
    const source = testSource();
    var e = masked_sample;
    e.film_look = .{ .stock = .cool, .amount = 0.8, .bleach = 0.4, .grain = 0.4, .grain_style = 0.1, .halation = 0.5, .bloom = 0.5 };
    e.geometry.src_w = 3000;
    e.geometry.src_h = 2000;
    const f: Finish = .of(&source, &e);
    const curves = try testing.allocator.alloc(Curves, 1 + f.masks.len);
    defer testing.allocator.free(curves);
    Curves.bakeAll(curves, &f);
    const t: Tables = .of(&f, curves);
    var random: std.Random.DefaultPrng = .init(22);
    for (0..500) |round| {
        var camera: [3]simd.F = undefined;
        var cover: [masks.max]simd.F = undefined;
        inline for (0..simd.n) |i| {
            for (&camera, sampleColor(random.random(), round + i)) |*o, v| o[i] = v;
            for (&cover, sampleCover(random.random().float(f32))) |*o, v| o[i] = v;
        }
        const here: film_look.Here = .{ .noise = f.film_look.size.lanes(simd.middles(round), @splat(3.5), 1), .glow = .{ @splat(0.01), simd.middles(0) * simd.splat(0.001), @splat(-0.002) } };
        const all = t.pixels(&f, camera, cover[0..f.masks.len], &here);
        inline for (0..simd.n) |i| {
            var under: [masks.max]f32 = undefined;
            for (&under, cover) |*o, v| o.* = v[i];
            const one = t.pixel(&f, .{ camera[0][i], camera[1][i], camera[2][i] }, under[0..f.masks.len], .{ .normal = &here, .lane = i });
            for (one, all) |want, v| try testing.expectApproxEqAbs(want, v[i], 2e-6);
        }
    }
}

test "a part of a picture glows and has grain as all of it does, and HDR leaves the normal one alone" {
    const gpa = testing.allocator;
    const source = testSource();
    const w = 320;
    const h = 240;
    var e = samples[0];
    e.tone.exposure = 1;
    e.film_look = .{ .grain = 0.5, .halation = 1, .bloom = 1 };
    e.geometry.src_w = w;
    e.geometry.src_h = h;
    const all = try gpa.alloc(f16, 3 * w * h);
    defer gpa.free(all);
    @memset(all, 0.05);
    for (0..3) |k| for (100..120) |y| @memset(all[k * w * h + y * w + 140 ..][0..20], 1);
    const planes: [3][]const f16 = .{ all[0 .. w * h], all[w * h ..][0 .. w * h], all[2 * w * h ..] };
    var small: [3]Proxy = undefined;
    for (&small, planes) |*p, plane| {
        p.* = try .init(gpa, w, h);
        p.update(plane, w, 0, h);
    }
    defer for (&small) |*p| p.deinit(gpa);
    var made: [2][]f32 = undefined;
    for (&made, [_]bool{ false, true }) |*o, on| {
        e.hdr = .{ .enabled = on, .stops = 2 };
        var f: Finish = .of(&source, &e);
        const curves = try gpa.alloc(Curves, 1);
        defer gpa.free(curves);
        Curves.bakeAll(curves, &f);
        var glows = (try f.glowsOf(gpa, curves, .{ small[0].data, small[1].data, small[2].data }, small[0].w, .{ .step = Proxy.factor })).?;
        defer glows.deinit(gpa);
        try testing.expectEqual(on, glows.above.w > 0);
        f.glows = &glows;
        o.* = try gpa.alloc(f32, 3 * w * h);
        try f.run(gpa, f16, f32, planes, w, 0, 0, .{ o.*[0 .. w * h], o.*[w * h ..][0 .. w * h], o.*[2 * w * h ..] }, w, .{});
        // 100 by 60 pixels of it, from 90, 80.
        const part = try gpa.alloc(f32, 3 * 100 * 60);
        defer gpa.free(part);
        try f.run(gpa, f16, f32, planes, w, 90, 80, .{ part[0..6000], part[6000..12000], part[12000..] }, 100, .{});
        for (0..3) |k| for (0..60) |y| for (0..100) |x| {
            try testing.expectApproxEqAbs(o.*[k * w * h + (80 + y) * w + 90 + x], part[k * 6000 + y * 100 + x], 1e-6);
        };
    }
    defer for (made) |m| gpa.free(m);
    try testing.expectEqualSlices(f32, made[0], made[1]);
}
