//! Pictures in color: from the RAW to finished tones of red, green and blue.
//!
//! Apart from the pipeline for monochrome, which knows nothing of it, but made
//! of the same parts wherever they work on one plane at a time: decoding, light
//! falloff, reframing, resizing. The three colors are planes of their own for
//! that reason.
//!
//! The steps: demosaic and white balance (`sensor.Source.renderColors`), the
//! camera's colors to Fotochema Wide Gamut (by `camera_profile` for a digital
//! picture), then `film.zig` for film, or the white point and a table if there
//! is one for a digital picture, then the grade and the curve on each channel of
//! that, `Film look`, how strong the colors are, and last sRGB. The planes hold the scan, up to the white balance. The
//! rest is `Finish`: on the GPU for the screen, and here for exports and small
//! copies. Both go by the same tables.
const std = @import("std");
const sensor = @import("../../resources/sensor/source.zig");
const modes = @import("../../document/modes.zig");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const grading = @import("../tone/tone.zig");
const film = @import("film.zig");
const white = @import("../../core/color_science/white_balance.zig");
const camera_profile = @import("../../resources/camera_profile/camera_profile.zig");
const Process = @import("../../resources/camera_profile/process.zig").Process;
const dcp = @import("../../resources/camera_profile/dcp.zig");
const flat = @import("../../resources/flat_field/flat.zig");
const lens = @import("../../resources/lens/correction.zig");
const curve = @import("../tone/curve.zig");
const detail = @import("../detail/detail.zig");
const heal = @import("../repair/heal.zig");
const masks = @import("../masks/masks.zig");
const noise = @import("noise/noise.zig");
const slices = @import("slices.zig");
const film_look = @import("film_look/film_look.zig");
const hdr = @import("../tone/hdr.zig");
const simd = @import("../../core/simd.zig");
const geo = @import("../../core/geometry/geometry.zig");
const parallel = @import("../../core/parallel.zig");
const Edit = @import("../../document/edits/edit.zig").Edit;
const color_table = @import("../../resources/camera_profile/table.zig");
const Chart = @import("../../resources/camera_profile/chart_file.zig").Chart;
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const Demosaic = @import("../../resources/sensor/demosaic.zig").Demosaic;
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");
const Measured = @import("film_levels.zig").Measured;
const Chroma = @import("wheels.zig").Chroma;
const Wheels = @import("wheels.zig").Wheels;
const curve_tables = @import("curves.zig");
const Finish = @import("finish.zig").Finish;
const Model = @import("noise/model.zig").Model;
const View = @import("../../core/geometry/warp.zig").View;

pub const Planes = [3][]f16;
pub const Filters = film.Filters;

/// *Toe* and *Shoulder* of an untouched picture. In monochrome they ease in
/// what is outside the range of the film; here nothing is, and they would only
/// make black and white grey.
pub const soft_end: f32 = 0;

/// Without the grade of the paper, which is only for monochrome.
pub fn gradeOf(e: *const Edit) grading.Params {
    var out = e.tone;
    if (!modes.of(e.medium).grades) out.printing = .{};
    // *Roll-off* is there instead.
    out.shoulder = 0;
    return out;
}

/// All that the planes with the scan depend on.
pub const Scan = struct {
    wb: [2]f32,
    flat: flat.Use,
    optics: lens.Optics,
    noise: noise.Use = .{},
    demosaic: Demosaic = .linear,

    pub fn of(e: *const Edit) Scan {
        return .{ .wb = .{ e.source.wb_r, e.source.wb_b }, .flat = e.flat.use(), .optics = e.optics(), .noise = e.grain(), .demosaic = e.demosaic() };
    }

    /// Whether another white balance is all that differs, which only scales
    /// the channels, or nearly, or how much noise there is.
    pub fn isNear(s: *const Scan, other: *const Scan) bool {
        return std.meta.eql(s.flat, other.flat) and std.meta.eql(s.optics, other.optics) and s.demosaic == other.demosaic;
    }
};

/// All that finished colors depend on.
pub const Key = struct {
    scan: Scan,
    process: camera_profile.Settings.Kind,
    /// Which matrix a process of the user's own asks for.
    from: Process.Colors,
    /// By where it is, as it stays there. Null as well if its file is missing.
    table: ?*const color_table.Table,
    chart: ?*const Chart,
    dcp: ?*const dcp.Profile,
    tone_curve: bool,
    film: bool,
    measured: Measured,
    filters: film.Filters,
    grade: grading.Params,
    wheels: Wheels,
    channel_curves: curve.Channels,
    chroma: Chroma,
    film_look: film_look.Settings,
    /// Only what is above white glows by it, so null if nothing glows.
    glow_above: ?hdr.Settings,
    slices: slices.Slices,
    roll_off: f32,
    presence: detail.Presence,
    masks: masks.List,
    heal: heal.List,

    pub fn of(e: *const Edit) Key {
        var local = e.masks;
        for (local.items[0..local.len]) |*m| m.name = .{};
        const process: camera_profile.Settings = if (modes.of(e.medium).film) .{} else e.camera_profile;
        return .{ .scan = .of(e), .process = process.kind, .from = if (camera_profile.processFor(&process)) |p| p.colors else .embedded, .table = camera_profile.tableFor(&process), .chart = camera_profile.chartFor(&process), .dcp = camera_profile.dcpFor(&process), .tone_curve = process.tone_curve, .film = modes.of(e.medium).film, .measured = e.colors, .filters = e.filtration, .grade = gradeOf(e), .wheels = e.wheels, .channel_curves = e.channel_curves, .chroma = e.chroma, .film_look = e.film_look, .glow_above = if (e.film_look.glows()) e.hdr else null, .slices = e.slices, .roll_off = e.roll_off, .presence = e.presence, .masks = local, .heal = e.rendered().heal };
    }
};

/// All that the colors before grading depend on, which masks may go by.
pub const Origin = struct {
    /// What the planes were made for, and what is wanted.
    held: Scan,
    scan: Scan,
    process: camera_profile.Settings.Kind,
    from: Process.Colors,
    table: ?*const color_table.Table,
    chart: ?*const Chart,
    dcp: ?*const dcp.Profile,
    tone_curve: bool,
    film: bool,
    measured: Measured,
    filters: film.Filters,
    base: f32,
    invert: bool,
    heal: heal.List,

    pub fn of(e: *const Edit, held: Scan) Origin {
        const k: Key = .of(e);
        return .{ .held = held, .scan = k.scan, .process = k.process, .from = k.from, .table = k.table, .chart = k.chart, .dcp = k.dcp, .tone_curve = k.tone_curve, .film = k.film, .measured = k.measured, .filters = k.filters, .base = e.tone.base, .invert = e.tone.invert, .heal = k.heal };
    }
};

/// The edit without the tools that color doesn't have yet, whose settings
/// are kept but do nothing, and without those that finished tones have in them.
/// These pass through its tone unchanged, if they are given as `asLight`.
pub fn plain(e: Edit) Edit {
    var out = e;
    const usual: Edit = .{};
    inline for (.{ "presence", "detail", "toning", "hdr", "mottle", "masks" }) |name| @field(out, name) = @field(usual, name);
    out.heal = heal.none;
    out.tone = .{ .invert = false, .base = 0, .toe = 0, .shoulder = 0 };
    return out;
}

/// Where the first channel is full, in planes with this white balance. For film, more
/// than half floats can hold.
pub fn fullAt(e: *const Edit, wb: [2]f32) f32 {
    return if (modes.of(e.medium).film) 1e6 else @min(1, wb[0], wb[1]);
}

/// The light that `tone.apply` makes this tone of, with the tone of `plain`.
pub fn asLight(tone: f32) f32 {
    return std.math.pow(f32, tone, 2.2);
}

/// The tone of a grey as light as these finished colors.
const grey_weights = [3]f32{ 0.2126, 0.7152, 0.0722 };
pub fn greyOf(rgb: [3]f32) f32 {
    var sum: f32 = 0;
    for (rgb, grey_weights) |v, k| sum += k * srgb.toLight(v);
    return srgb.toTone(sum);
}

/// The camera's colors with white balance and falloff corrected. `source` has
/// its light evened out already.
pub fn scan(gpa: std.mem.Allocator, source: *const sensor.Source, e: *const Edit, out: Planes) void {
    var optics = e.optics();
    var settings = e.source;
    settings.demosaic = e.demosaic();
    source.renderColors(gpa, settings, optics, out) catch {
        // Only this needs memory of its own; go on without it.
        optics.ca = false;
        source.renderColors(gpa, settings, optics, out) catch unreachable;
    };
}

/// How strong the noise is in the finished picture: the root of the mean square, in tones.
/// Goes by the small copy of the scan. Black and white have none to be seen.
pub fn visibleNoise(f: *const Finish, model: *const Model, source: *const sensor.Source, small: *const [3]Proxy) f32 {
    const info = &source.info;
    const range = @max(1, info.white - if (info.mono) info.colors_black[1] else info.black[1]);
    const n = small[0].data.len;
    const step = @max(1, n / 20_000);
    var sum: f64 = 0;
    var count: f64 = 0;
    var i: usize = 0;
    while (i < n) : (i += step) {
        // Green makes most of what is light and dark.
        const camera: [3]f32 = .{ small[0].data[i], small[1].data[i], small[2].data[i] };
        const green = @max(1e-5, camera[1]);
        const change = @min(1, model.lines[1].at(green * range) / range / green);
        const tone = greyOf(f.pixel(camera, &.{}));
        if (tone < 0.02 or tone > 0.98) continue;
        var more = camera;
        for (&more) |*v| v.* *= 1 + change / 4;
        const by = 4 * (greyOf(f.pixel(more, &.{})) - tone);
        sum += by * by;
        count += 1;
    }
    return if (count > 0) @floatCast(@sqrt(sum / count)) else 0;
}

/// How light finished colors are, for `Document.seen`: `asLight` of `greyOf`, by tables.
/// `gamut` is what they are in.
pub fn see(done: *const [3]Proxy, gamut: fwg.Gamut, out: *Proxy) void {
    const size = 4096;
    const Work = struct {
        done: *const [3]Proxy,
        out: *Proxy,
        weights: [3]f32,
        light: [size + 1]f32,
        /// From the root of the light.
        seen: [size + 1]f32,
        fn rows(j: *const @This(), from: usize, to: usize) void {
            var i = from * j.out.w;
            const end = to * j.out.w;
            while (i < end) : (i += simd.n) {
                const n = @min(simd.n, end - i);
                var sum = simd.splat(0);
                for (j.done, j.weights) |*plane, k| {
                    var some: [simd.n]f32 = @splat(0);
                    @memcpy(some[0..n], plane.data[i..][0..n]);
                    sum += simd.splat(k) * curve_tables.atLanes(&j.light, simd.clamp(some, 0, 1));
                }
                const some: [simd.n]f32 = curve_tables.atLanes(&j.seen, @sqrt(simd.clamp(sum, 0, 1)));
                @memcpy(j.out.data[i..][0..n], some[0..n]);
            }
        }
    };
    var work: Work = .{ .done = done, .out = out, .weights = gamut.weights(), .light = undefined, .seen = undefined };
    for (&work.light, &work.seen, 0..) |*light, *seen, i| {
        const t = @as(f32, @floatFromInt(i)) / size;
        light.* = srgb.toLight(t);
        seen.* = asLight(srgb.toTone(t * t));
    }
    parallel.balanced(out.h, &work, Work.rows);
}

pub fn toWide(to_srgb: [9]f32) [3][3]f32 {
    const wide = comptime fwg.into(color_spaces.srgb);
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
pub fn measure(gpa: std.mem.Allocator, source: *const sensor.Source, small: *const [3]Proxy, view: View, frame: geo.Rect, wb: [2]f32, invert: bool) !?Measured {
    const n = 480;
    const colors = try gpa.alloc([3]f32, n * n);
    defer gpa.free(colors);
    const peaks = try gpa.alloc(f32, n * n);
    defer gpa.free(peaks);
    sampleFilm(source, small, view, frame, colors, n, 0);
    for (peaks, colors) |*peak, rgb| peak.* = peakOf(rgb);
    std.mem.sort(f32, peaks, {}, std.sort.asc(f32));
    const peak = peaks[peaks.len * 999 / 1000];
    if (!(peak > 1e-4)) return null;
    const gain = gainFor(peak);
    for (colors) |*rgb| for (rgb) |*v| {
        v.* *= gain;
    };
    const kind: film.Kind = if (invert) .negative else .positive;
    const m = film.Measured.of(colors, n, kind) orelse return null;
    return .{ .measured = true, .gain = gain, .levels = m.levels, .balance = m.balance, .filters = .needed(&m, kind, whiteOf(source, wb)) };
}

/// What counts as white in a scan, for the numbers of the color head. A scanner's is
/// that of its own light, without film.
pub fn whiteOf(source: *const sensor.Source, wb: [2]f32) [3]f32 {
    return if (source.info.scanner) @splat(1) else white.againstPanel(&.of(&source.info), wb);
}

/// Linear light in FWG at `n` times `n` places inside `frame`, without the share
/// `margin` at each side.
pub fn sampleFilm(source: *const sensor.Source, small: *const [3]Proxy, view: View, frame: geo.Rect, out: [][3]f32, n: usize, margin: f32) void {
    const matrix = toWide(source.info.to_srgb);
    const map = view.mapping();
    const count: f32 = @floatFromInt(n);
    for (0..n) |iy| for (0..n) |ix| {
        const x = margin + (1 - 2 * margin) * (@as(f32, @floatFromInt(ix)) + 0.5) / count;
        const y = margin + (1 - 2 * margin) * (@as(f32, @floatFromInt(iy)) + 0.5) / count;
        const p = map.apply(.{ .x = std.math.lerp(frame.x0, frame.x1, x), .y = std.math.lerp(frame.y0, frame.y1, y) });
        const o = &out[iy * n + ix];
        o.* = @splat(0);
        if (small[0].index(p.x, p.y)) |i| for (o, matrix) |*v, row| {
            for (row, small) |k, proxy| v.* += k * proxy.data[i];
        };
    };
}

/// The fullest channel of light in FWG, as sRGB has it.
pub fn peakOf(wide: [3]f32) f32 {
    const rgb = matrices.times(comptime fwg.outOf(color_spaces.srgb), wide);
    return @max(rgb[0], rgb[1], rgb[2]);
}

/// What makes a scan whose lightest film has this peak as light as any other,
/// however it was exposed.
pub fn gainFor(peak: f32) f32 {
    return 0.7 / peak;
}
