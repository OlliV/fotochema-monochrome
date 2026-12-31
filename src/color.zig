//! Pictures in colour: from the RAW to finished tones of red, green and blue.
//!
//! Apart from the pipeline for monochrome, which knows nothing of it, but made
//! of the same parts wherever they work on one plane at a time: decoding, light
//! falloff, reframing, resizing. The three colours are planes of their own for
//! that reason.
//!
//! The steps: demosaic and white balance (`mono.Source.renderColors`), the
//! camera's colours to Fotochema Wide Gamut, then `color_film` for film, or
//! only the white point for a digital picture, and last sRGB. All of it runs
//! on the CPU, for the screen as well as for exports; the shader only reframes
//! and adds the vignette.
const std = @import("std");
const mono = @import("mono.zig");
const modes = @import("modes.zig");
const fwg = @import("fwg.zig");
const srgb = @import("srgb.zig");
const film = @import("color_film.zig");
const white = @import("white.zig");
const flat = @import("tools/flat/flat.zig");
const lens = @import("tools/lens/correction.zig");
const heal = @import("tools/heal/heal.zig");
const geo = @import("tools/frame/geometry.zig");
const parallel = @import("parallel.zig");
const Edit = @import("document.zig").Edit;

pub const Planes = [3][]f16;
pub const Filters = film.Filters;

/// What was measured in a scan of colour film. Saved with the edit, so that
/// cropping doesn't change the colours.
pub const Measured = struct {
    /// Without it the scan is shown as it is.
    measured: bool = false,
    /// What makes the scan as light as `color_film` wants it.
    gain: f32 = 1,
    levels: film.Levels = .{ .low = @splat(0), .high = @splat(1), .mean = 0.5 },
    balance: film.Balance = .{},
    /// Those that an enlarger would need for it, as far as that can be told.
    filters: Filters = .{ .magenta = 50, .yellow = 50, .density = 50 },
};

/// All that finished colours depend on.
pub const Key = struct {
    wb: [2]f32,
    flat: flat.Use,
    optics: lens.Optics,
    film: bool,
    invert: bool,
    base: f32,
    measured: Measured,
    filters: film.Filters,

    pub fn of(e: *const Edit) Key {
        return .{ .wb = .{ e.source.wb_r, e.source.wb_b }, .flat = e.flat.use(), .optics = e.optics(), .film = modes.of(e.medium).film, .invert = e.tone.invert, .base = e.tone.base, .measured = e.colors, .filters = e.filtration };
    }
};

/// The edit without the tools that colour doesn't have yet, whose settings
/// are kept but do nothing. Tones that are finished pass through its tone unchanged,
/// if they are given as `asLight`.
pub fn plain(e: Edit) Edit {
    var out = e;
    const usual: Edit = .{};
    inline for (.{ "presence", "detail", "toning", "hdr", "mottle", "masks" }) |name| @field(out, name) = @field(usual, name);
    out.heal = heal.none;
    out.tone = .{ .invert = false, .base = 0, .toe = 0, .shoulder = 0 };
    return out;
}

/// The light that `tone.apply` makes this tone of, with the tone of `plain`.
pub fn asLight(tone: f32) f32 {
    return std.math.pow(f32, tone, 2.2);
}

/// The tone of a grey as light as these finished colours.
pub fn greyOf(rgb: [3]f32) f32 {
    const weights = [3]f32{ 0.2126, 0.7152, 0.0722 };
    var sum: f32 = 0;
    for (rgb, weights) |v, k| sum += k * srgb.toLight(v);
    return srgb.toTone(sum);
}

/// The camera's colours with white balance and falloff corrected. `source` has
/// its light evened out already.
pub fn scan(gpa: std.mem.Allocator, source: *const mono.Source, e: *const Edit, out: Planes) void {
    var optics = e.optics();
    source.renderColors(gpa, e.source, optics, out) catch {
        // Only this needs memory of its own; go on without it.
        optics.ca = false;
        source.renderColors(gpa, e.source, optics, out) catch unreachable;
    };
}

/// From the camera's colours to finished tones in sRGB.
pub const Finish = struct {
    /// Camera to FWG.
    matrix: [3][3]f32,
    /// Where the first channel is full, with white balance. More than that has
    /// lost its colour.
    full: f32,
    gain: f32,
    film: ?film.Development,

    pub fn of(source: *const mono.Source, e: *const Edit) Finish {
        const m = &e.colors;
        const is_film = modes.of(e.medium).film;
        var out: Finish = .{
            .matrix = toWide(source.info.to_srgb),
            .full = if (is_film) std.math.inf(f32) else @min(1, e.source.wb_r, e.source.wb_b),
            .gain = 1,
            .film = null,
        };
        if (is_film) {
            if (!m.measured) return out;
            out.gain = m.gain;
            const kind: film.Kind = if (e.tone.invert) .negative else .positive;
            const settings: film.Settings = .of(kind, &.{ .levels = m.levels, .balance = m.balance });
            out.film = .of(m.levels, &settings, e.filtration);
        } else out.gain = std.math.pow(f32, 10, -e.tone.base) / out.full;
        return out;
    }

    /// Linear light in FWG, relative to white.
    fn light(f: *const Finish, camera: [3]f32) [3]f32 {
        var out: [3]f32 = @splat(0);
        for (&out, f.matrix) |*o, row| for (row, camera) |k, v| {
            o.* += k * @min(v, f.full) * f.gain;
        };
        return out;
    }

    /// Exactly, but slowly: `run` goes by tables of it.
    fn pixel(f: *const Finish, camera: [3]f32) [3]f32 {
        const wide = f.light(camera);
        const done = if (f.film) |*d| d.apply(wide) else wide;
        var out = fwg.Compressor.to_srgb.apply(fwg.times(comptime fwg.outOf(fwg.srgb), done));
        for (&out) |*v| v.* = srgb.toTone(std.math.clamp(v.*, 0, 1));
        return out;
    }

    /// The part of the planes `in`, `w` wide, that starts at `x0`, `y0`, into
    /// planes of `out_w`. They may be the same if it is all of them.
    pub fn run(f: *const Finish, comptime T: type, in: Planes, w: usize, x0: usize, y0: usize, out: [3][]T, out_w: usize) void {
        const tables: Tables = .of(f);
        const Work = struct {
            f: *const Finish,
            tables: *const Tables,
            in: Planes,
            w: usize,
            x0: usize,
            y0: usize,
            out: [3][]T,
            out_w: usize,
            fn rows(j: @This(), from: usize, to: usize) void {
                for (from..to) |y| for (0..j.out_w) |x| {
                    const i = (j.y0 + y) * j.w + j.x0 + x;
                    const rgb = j.tables.pixel(j.f, .{ j.in[0][i], j.in[1][i], j.in[2][i] });
                    for (j.out, rgb) |plane, v| plane[y * j.out_w + x] = @floatCast(v);
                };
            }
        };
        parallel.balanced(out[0].len / out_w, Work{ .f = f, .tables = &tables, .in = in, .w = w, .x0 = x0, .y0 = y0, .out = out, .out_w = out_w }, Work.rows);
    }
};

/// A quarter of the size each way, to follow a control while it is dragged. The
/// scan is kept, with the white balance it had, so that another one only scales it.
pub const Rough = struct {
    w: usize,
    h: usize,
    scan: Planes,
    /// The same with finished tones.
    done: Planes,
    wb: [2]f32,
    flat: flat.Use,
    optics: lens.Optics,

    pub const factor = 4;

    pub fn init(gpa: std.mem.Allocator, width: usize, height: usize) !Rough {
        const w = @max(1, width / factor);
        const h = @max(1, height / factor);
        const n = w * h;
        const all = try gpa.alloc(f16, 6 * n);
        return .{ .w = w, .h = h, .scan = .{ all[0..n], all[n..][0..n], all[2 * n ..][0..n] }, .done = .{ all[3 * n ..][0..n], all[4 * n ..][0..n], all[5 * n ..][0..n] }, .wb = undefined, .flat = undefined, .optics = undefined };
    }
    pub fn deinit(r: *Rough, gpa: std.mem.Allocator) void {
        gpa.free(r.scan[0].ptr[0 .. 6 * r.w * r.h]);
    }

    /// Whether only the finish has to be done again for this edit.
    pub fn fits(r: *const Rough, e: *const Edit) bool {
        return std.meta.eql(r.flat, e.flat.use()) and std.meta.eql(r.optics, e.optics());
    }

    /// `full` is what `scan` gave for `e`, `width` wide.
    pub fn take(r: *Rough, full: Planes, width: usize, e: *const Edit) void {
        r.wb = .{ e.source.wb_r, e.source.wb_b };
        r.flat = e.flat.use();
        r.optics = e.optics();
        const Work = struct {
            r: *Rough,
            full: Planes,
            width: usize,
            fn rows(j: @This(), from: usize, to: usize) void {
                for (j.r.scan, j.full) |plane, in| for (from..to) |y| for (0..j.r.w) |x| {
                    var sum: f32 = 0;
                    for (0..factor) |dy| {
                        const line: @Vector(factor, f16) = in[(y * factor + dy) * j.width + x * factor ..][0..factor].*;
                        sum += @reduce(.Add, @as(@Vector(factor, f32), @floatCast(line)));
                    }
                    plane[y * j.r.w + x] = @floatCast(sum / (factor * factor));
                };
            }
        };
        parallel.balanced(r.h, Work{ .r = r, .full = full, .width = width }, Work.rows);
    }

    pub fn finish(r: *Rough, source: *const mono.Source, e: *const Edit) void {
        const by = [3]f32{ e.source.wb_r / r.wb[0], 1, e.source.wb_b / r.wb[1] };
        for (r.done, r.scan, by) |out, in, k| for (out, in) |*o, v| {
            o.* = @floatCast(k * v);
        };
        Finish.of(source, e).run(f16, r.done, r.w, 0, 0, r.done, r.w);
    }
};

/// How light finished colours are, for `Document.seen`.
pub fn see(small: *const [3]mono.Proxy, out: *mono.Proxy) void {
    const Work = struct {
        small: *const [3]mono.Proxy,
        out: *mono.Proxy,
        fn rows(j: @This(), from: usize, to: usize) void {
            for (from * j.out.w..to * j.out.w) |i| {
                j.out.data[i] = asLight(greyOf(.{ j.small[0].data[i], j.small[1].data[i], j.small[2].data[i] }));
            }
        }
    };
    parallel.balanced(out.h, Work{ .small = small, .out = out }, Work.rows);
}

/// What `Finish.pixel` does to one value at a time, worked out beforehand, as a
/// picture has many millions of them. Matrices are all that is left for each pixel.
const Tables = struct {
    /// From the light of the scan to that of the finished picture, for each
    /// channel.
    film: [3]Table,
    /// How far a colour is from grey, beyond where compressing begins, to how far
    /// it is after that, for each channel.
    closer: [3]Table,
    tone: Table,

    const size = 2048;
    const Table = [size + 1]f32;
    /// Colours further from grey than this are rare enough to calculate.
    const reach = 4;
    const compressor: fwg.Compressor = .to_srgb;

    fn of(f: *const Finish) Tables {
        var out: Tables = undefined;
        for (0..size + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / size;
            out.tone[i] = srgb.toTone(t * t);
            if (f.film) |*d| for (&out.film, d.apply(@splat(t * t))) |*table, v| {
                table[i] = v;
            };
            for (&out.closer, 0..) |*table, k| {
                // Of a colour whose lightest channel is 1.
                var rgb: [3]f32 = @splat(1);
                rgb[k] = 1 - t * reach;
                table[i] = 1 - compressor.apply(rgb)[k];
            }
        }
        return out;
    }

    fn at(table: *const Table, t: f32) f32 {
        const x = t * size;
        const i: usize = @min(size - 1, @as(usize, @intFromFloat(x)));
        return table[i] + (x - @as(f32, @floatFromInt(i))) * (table[i + 1] - table[i]);
    }
    /// By the root, as the dark tones need the finest steps.
    fn root(table: *const Table, v: f32) f32 {
        return at(table, @sqrt(@min(1, @max(0, v))));
    }

    fn pixel(t: *const Tables, f: *const Finish, camera: [3]f32) [3]f32 {
        var wide = f.light(camera);
        if (f.film != null) {
            for (&wide, &t.film) |*v, *table| v.* = root(table, v.*);
        }
        const rgb = fwg.times(comptime fwg.outOf(fwg.srgb), wide);
        const top = @max(rgb[0], rgb[1], rgb[2]);
        var out = rgb;
        if (top > 0) {
            const far = top * fwg.Compressor.threshold;
            const rare = top - @min(rgb[0], rgb[1], rgb[2]) > reach * top;
            if (rare) out = compressor.apply(rgb) else for (&out, &t.closer) |*v, *table| {
                if (top - v.* > far) v.* = top - top * at(table, (top - v.*) / (top * reach));
            }
        }
        for (&out) |*v| v.* = root(&t.tone, v.*);
        return out;
    }
};

fn toWide(to_srgb: [9]f32) [3][3]f32 {
    const wide = comptime fwg.into(fwg.srgb);
    var out: [3][3]f32 = undefined;
    // A camera that LibRaw doesn't know counts as one that sees sRGB.
    const known = !std.mem.allEqual(f32, &to_srgb, 0);
    for (&out, wide) |*row, k| for (row, 0..) |*v, column| {
        var sum: f64 = 0;
        for (k, 0..) |a, i| sum += a * if (known) to_srgb[i * 3 + column] else @as(f32, if (i == column) 1 else 0);
        v.* = @floatCast(sum);
    };
    return out;
}

/// Measure the film inside `frame`, from small copies of the planes of `scan`.
/// Null if there is nothing to go by.
pub fn measure(gpa: std.mem.Allocator, source: *const mono.Source, small: *const [3]mono.Proxy, view: geo.View, frame: geo.Rect, wb: [2]f32, invert: bool) !?Measured {
    const n = 480;
    const colors = try gpa.alloc([3]f32, n * n);
    defer gpa.free(colors);
    const peaks = try gpa.alloc(f32, n * n);
    defer gpa.free(peaks);
    const matrix = toWide(source.info.to_srgb);
    const map = view.mapping();
    for (0..n) |iy| for (0..n) |ix| {
        const p = map.apply(.{
            .x = std.math.lerp(frame.x0, frame.x1, (@as(f32, @floatFromInt(ix)) + 0.5) / n),
            .y = std.math.lerp(frame.y0, frame.y1, (@as(f32, @floatFromInt(iy)) + 0.5) / n),
        });
        const o = &colors[iy * n + ix];
        o.* = @splat(0);
        if (small[0].index(p.x, p.y)) |i| for (o, matrix) |*v, row| {
            for (row, small) |k, proxy| v.* += k * proxy.data[i];
        };
        const rgb = fwg.times(comptime fwg.outOf(fwg.srgb), o.*);
        peaks[iy * n + ix] = @max(rgb[0], rgb[1], rgb[2]);
    };
    // However the scan was exposed.
    std.mem.sort(f32, peaks, {}, std.sort.asc(f32));
    const peak = peaks[peaks.len * 999 / 1000];
    if (!(peak > 1e-4)) return null;
    const gain = 0.7 / peak;
    for (colors) |*rgb| for (rgb) |*v| {
        v.* *= gain;
    };
    const kind: film.Kind = if (invert) .negative else .positive;
    const m = film.Measured.of(colors, n, kind) orelse return null;
    return .{ .measured = true, .gain = gain, .levels = m.levels, .balance = m.balance, .filters = .needed(&m, kind, white.againstPanel(source.info.from_xyz, wb)) };
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn testSource() mono.Source {
    var info = std.mem.zeroes(@FieldType(mono.Source, "info"));
    info.to_srgb = .{ 1.6, -0.5, -0.1, -0.2, 1.5, -0.3, 0, -0.6, 1.6 };
    return .{ .info = info };
}

test "greys of a digital picture stay grey, and white is where the sensor is full" {
    const source = testSource();
    var e: Edit = .{ .medium = .color_digital, .source = .{ .wb_r = 2, .wb_b = 1.5 }, .tone = .{ .invert = false } };
    const f: Finish = .of(&source, &e);
    for ([_]f32{ 0, 0.01, 0.18, 0.5, 1 }) |v| {
        for (f.pixel(@splat(v))) |tone| try testing.expectApproxEqAbs(srgb.toTone(v), tone, 0.002);
    }
    // Green is full there, and the others only seem brighter.
    for (f.pixel(.{ 2, 1, 1.5 })) |tone| try testing.expectApproxEqAbs(1, tone, 0.002);
    e.tone.base = -@log10(2.0);
    const lighter: Finish = .of(&source, &e);
    for (lighter.pixel(@splat(0.25))) |tone| try testing.expectApproxEqAbs(srgb.toTone(0.5), tone, 0.002);
    // And red is red.
    const red = f.pixel(.{ 0.4, 0.1, 0.1 });
    try testing.expect(red[0] > red[1] + 0.2 and red[0] > red[2] + 0.2);
}

test "colours that sRGB doesn't have are eased into it, not cut off" {
    const source = testSource();
    const f: Finish = .of(&source, &.{ .medium = .color_digital, .tone = .{ .invert = false } });
    // Two reds outside it, one further than the other, stay apart.
    const less = f.pixel(.{ 0.55, 0.115, 0.13 });
    const more = f.pixel(.{ 0.55, 0.105, 0.13 });
    try testing.expect(more[1] > 0 and less[1] > more[1]);
}

test "the tables give the colours of the exact maths" {
    const source = testSource();
    var random: std.Random.DefaultPrng = .init(1);
    const r = random.random();
    const levels: film.Levels = .{ .low = .{ 0.21, 0.12, 0.09 }, .high = .{ 0.83, 0.55, 0.41 }, .mean = 0.45 };
    for ([_]Edit{
        .{ .medium = .color_digital, .tone = .{ .invert = false } },
        .{ .medium = .color_film, .colors = .{ .measured = true, .gain = 1.4, .levels = levels, .balance = .{ .green = 9, .blue = 22 } } },
        .{ .medium = .color_film, .tone = .{ .invert = false }, .colors = .{ .measured = true, .gain = 0.9, .levels = levels } },
        .{ .medium = .color_film },
    }) |e| {
        const f: Finish = .of(&source, &e);
        const tables: Tables = .of(&f);
        for (0..20_000) |i| {
            // Mostly dark, and some far outside what sRGB has.
            var camera: [3]f32 = undefined;
            for (&camera) |*v| v.* = std.math.pow(f32, r.float(f32), if (i % 2 == 0) 3 else 1);
            for (f.pixel(camera), tables.pixel(&f, camera)) |exact, v| try testing.expectApproxEqAbs(exact, v, 0.5 / 255.0);
        }
    }
}

test "the sketch has the colours of the picture with another white balance" {
    const gpa = testing.allocator;
    const source = testSource();
    const w = 8 * Rough.factor + 1;
    const h = 5 * Rough.factor + 3;
    const all = try gpa.alloc(f16, 3 * w * h);
    defer gpa.free(all);
    const full: Planes = .{ all[0 .. w * h], all[w * h ..][0 .. w * h], all[2 * w * h ..] };
    for (full, [3]f16{ 0.3, 0.2, 0.1 }) |plane, v| @memset(plane, v);
    var e: Edit = .{ .medium = .color_digital, .source = .{ .wb_r = 2, .wb_b = 1.5 }, .tone = .{ .invert = false } };
    var r: Rough = try .init(gpa, w, h);
    defer r.deinit(gpa);
    r.take(full, w, &e);
    e.source.wb_r = 1.5;
    e.source.wb_b = 2;
    try testing.expect(r.fits(&e));
    r.finish(&source, &e);
    const want = Finish.of(&source, &e).pixel(.{ 0.225, 0.2, 0.1 * 2.0 / 1.5 });
    for (r.done, want) |plane, v| for (plane) |got| try testing.expectApproxEqAbs(v, got, 0.003);
    e.lens.manual = .{ .amount = 0.5 };
    try testing.expect(!r.fits(&e));
}

test "finished tones pass through the tone of a plain edit" {
    const tone = @import("tone.zig");
    const e = plain(.{ .medium = .color_film, .tone = .{ .contrast = 0.5 } });
    for ([_]f32{ 0, 0.1, 0.5, 0.9, 1 }) |v| {
        try testing.expectApproxEqAbs(v, tone.apply(e.tone, asLight(v)), 0.002);
        try testing.expectApproxEqAbs(v, greyOf(@splat(v)), 1e-4);
    }
}
