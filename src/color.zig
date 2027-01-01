//! Pictures in color: from the RAW to finished tones of red, green and blue.
//!
//! Apart from the pipeline for monochrome, which knows nothing of it, but made
//! of the same parts wherever they work on one plane at a time: decoding, light
//! falloff, reframing, resizing. The three colors are planes of their own for
//! that reason.
//!
//! The steps: demosaic and white balance (`mono.Source.renderColors`), the
//! camera's colors to Fotochema Wide Gamut (by `camera_profile` for a digital
//! picture), then `color_film` for film, or the white point and a table if there
//! is one for a digital picture, then the grade and the curve on each channel of
//! that, how strong the colors are, and last sRGB. The planes hold the scan, up to the white balance. The
//! rest is `Finish`: on the GPU for the screen, and here for exports and small
//! copies. Both go by the same tables.
const std = @import("std");
const c = @import("c");
const mono = @import("mono.zig");
const modes = @import("modes.zig");
const fwg = @import("fwg.zig");
const srgb = @import("srgb.zig");
const grading = @import("tone.zig");
const film = @import("color_film.zig");
const white = @import("white.zig");
const camera_profile = @import("camera_profile.zig");
const dcp = @import("dcp.zig");
const flat = @import("tools/flat/flat.zig");
const lens = @import("tools/lens/correction.zig");
const curve = @import("tools/curve.zig");
const detail = @import("tools/detail.zig");
const calming = @import("tools/calm.zig");
const hdr = @import("hdr.zig");
const heal = @import("tools/heal/heal.zig");
const masks = @import("tools/masks/masks.zig");
const noise = @import("tools/noise.zig");
const slices = @import("tools/slices.zig");
const simd = @import("simd.zig");
const geo = @import("tools/frame/geometry.zig");
const parallel = @import("parallel.zig");
const Edit = @import("document.zig").Edit;

pub const Planes = [3][]f16;
pub const Filters = film.Filters;

/// What was measured in a scan of color film. Saved with the edit, so that
/// cropping doesn't change the colors.
pub const Measured = struct {
    /// Without it the scan is shown as it is.
    measured: bool = false,
    /// What makes the scan as light as `color_film` wants it.
    gain: f32 = 1,
    levels: film.Levels = .{ .low = @splat(0), .high = @splat(1), .mean = 0.5 },
    balance: film.Balance = .{},
    /// Those that an enlarger would need for it, as far as that can be told.
    filters: Filters = .{ .magenta = 50, .yellow = 50, .density = 50 },
    /// The user has set the levels, so they aren't measured again along with something else.
    by_hand: bool = false,

    /// An end of the film: the thinnest is black in a negative and white in a slide.
    pub const End = enum { thin, dense };

    /// The least density between the two ends of a channel.
    const least = 0.1;

    /// The light of both ends in each channel, where 1 is where the sensor is full, or about.
    const Span = struct { thin: [3]f32, dense: [3]f32 };

    fn ends(m: *const Measured) Span {
        var out: Span = undefined;
        for (&out.thin, &out.dense, film.lightAt(m.levels.high), film.lightAt(m.levels.low)) |*thin, *dense, high, low| {
            thin.* = @max(1e-5, @as(f32, @floatCast(high))) / m.gain;
            dense.* = @max(1e-5, @as(f32, @floatCast(low))) / m.gain;
        }
        return out;
    }

    /// Takes these as the ends. Everything else that was measured stays, such as the balance.
    fn setEnds(m: *Measured, to: Span) void {
        // What is above the highest code is lost, so the scan may have to be darker.
        const most = @max(to.thin[0], to.thin[1], to.thin[2]) * film.codes_per_light;
        m.gain = @min(m.gain, 1 / most);
        for (&m.levels.high, &m.levels.low, to.thin, to.dense) |*high, *low, thin, dense| {
            high.* = @min(1, film.codeOf(thin * m.gain));
            low.* = film.codeOf(dense * m.gain);
        }
        m.by_hand = true;
    }

    /// The density of the thinnest film, as the mean of the channels.
    pub fn base(m: *const Measured) f32 {
        var out: f32 = 0;
        for (m.ends().thin) |v| out -= @log10(v) / 3;
        return out;
    }

    /// How much denser the densest film is, as the mean of the channels.
    pub fn range(m: *const Measured) f32 {
        const e = m.ends();
        var out: f32 = 0;
        for (e.thin, e.dense) |thin, dense| out += @log10(thin / dense) / 3;
        return out;
    }

    /// Moves both ends by the same density in each channel, so that colors stay balanced.
    pub fn setBase(m: *Measured, density: f32) void {
        const by = std.math.pow(f32, 10, m.base() - density);
        var e = m.ends();
        for (&e.thin, &e.dense) |*thin, *dense| {
            thin.* *= by;
            dense.* *= by;
        }
        m.setEnds(e);
    }

    /// Moves the dense end, in each channel by its share, as the layers of film
    /// differ in contrast.
    pub fn setRange(m: *Measured, density: f32) void {
        const by = density / @max(1e-3, m.range());
        var e = m.ends();
        for (e.thin, &e.dense) |thin, *dense| dense.* = thin * std.math.pow(f32, dense.* / thin, by);
        m.setEnds(e);
    }

    /// Makes an end what was found somewhere in the scan, in light as `Finish.scanned`
    /// has it, so that it gets no color there. The other end stays where it is.
    pub fn pick(m: *Measured, end: End, light: [3]f32) void {
        var e = m.ends();
        const apart = comptime std.math.pow(f32, 10, -least);
        for (light, &e.thin, &e.dense) |v, *thin, *dense| switch (end) {
            .thin => {
                thin.* = @max(1e-5, v);
                dense.* = @min(dense.*, thin.* * apart);
            },
            .dense => dense.* = std.math.clamp(v, 1e-5, thin.* * apart),
        };
        m.setEnds(e);
    }

    /// The same levels but for rounding, as after dials went back to where they were.
    pub fn isNear(m: *const Measured, other: *const Measured) bool {
        const a = m.ends();
        const b = other.ends();
        for (a.thin ++ a.dense, b.thin ++ b.dense) |x, y| if (@abs(@log10(x / y)) > 1e-3) return false;
        return true;
    }
};

/// *Toe* and *Shoulder* of an untouched picture. In monochrome they ease in
/// what is outside the range of the film; here nothing is, and they would only
/// make black and white grey.
pub const soft_end: f32 = 0;

/// Without the grade of the paper, which is only for monochrome.
fn gradeOf(e: *const Edit) grading.Params {
    var out = e.tone;
    if (!modes.of(e.medium).grades) out.printing = .{};
    // *Roll-off* is there instead.
    out.shoulder = 0;
    return out;
}

/// What a wheel adds to each color of *Lift*, *Gamma* or *Gain*, in the units of
/// those: -2..2.
pub const Wheel = struct {
    red: f32 = 0,
    green: f32 = 0,
    blue: f32 = 0,

    /// At the edge of the wheel.
    const full = 0.5;

    /// Where the three lie on it, to the right and up. They are 120 degrees
    /// apart, and within 5 of where `wheel_color` in `shaders.metal` has them.
    const ways: [3][2]f32 = blk: {
        var out: [3][2]f32 = undefined;
        for (&out, 0..) |*w, i| {
            const hue = std.math.degreesToRadians(25.0 + 120.0 * @as(f32, i));
            w.* = .{ -@sin(hue), @cos(hue) };
        }
        break :blk out;
    };

    fn of(w: Wheel) [3]f32 {
        return .{ w.red, w.green, w.blue };
    }

    /// Where the dot is. What the three have in common doesn't move it.
    pub fn place(w: Wheel) [2]f32 {
        var out: [2]f32 = @splat(0);
        for (w.of(), ways) |v, way| for (&out, way) |*o, k| {
            o.* += v * k * (2.0 / 3.0 / @as(f32, full));
        };
        return out;
    }

    /// Moves the dot, no further than the edge, and keeps what the three have
    /// in common. `most` is as far as each may go.
    pub fn push(w: *Wheel, by: [2]f32, most: f32) void {
        const from = w.place();
        var to: [2]f32 = .{ from[0] + by[0], from[1] + by[1] };
        const n = std.math.hypot(to[0], to[1]);
        if (n > 1) to = .{ to[0] / n, to[1] / n };
        for ([_]*f32{ &w.red, &w.green, &w.blue }, ways) |v, way| {
            v.* = std.math.clamp(v.* + full * ((to[0] - from[0]) * way[0] + (to[1] - from[1]) * way[1]), -most, most);
        }
    }
};

pub const Wheels = struct {
    lift: Wheel = .{},
    gamma: Wheel = .{},
    gain: Wheel = .{},
};

/// How strong the colors are and which hues they have, after the grade. All are 0
/// for no change, and work on the distance from grey in Oklab and the way around it,
/// so that how light a color is stays. Greys stay grey.
pub const Chroma = struct {
    saturation: f32 = 0, // -1..1: from grey to twice as strong
    /// The same, but less the stronger a color is already.
    boost: f32 = 0, // -1..1
    /// How far all hues turn, in degrees from red towards yellow.
    hue: f32 = 0, // -180..180

    /// The strength at which *Color boost* does half of what it does near grey.
    const half = 0.1;

    /// The strength, as a share of how light a color is, at which the density of a
    /// slice does half of what it says.
    const half_dense = 0.12;

    /// Together with what there is for some hues only, which go by the color as it
    /// was before any of this.
    fn apply(s: Chroma, rings: *const slices.Rings, cover: []const f32, wide: [3]f32) [3]f32 {
        const sliced = rings.on(cover);
        if (std.meta.eql(s, .{}) and !sliced) return wide;
        var roots = fwg.times(fwg.to_cones, wide);
        for (&roots) |*v| v.* = std.math.cbrt(v.*);
        const lab = fwg.times(fwg.oklab_of_roots, roots);
        const square = lab[1] * lab[1] + lab[2] * lab[2];
        const own = if (sliced) rings.change(cover, std.math.atan2(lab[2], lab[1])) else slices.Change{};
        // Never lets a weaker color overtake a stronger one.
        const by = (1 + s.saturation) * (1 + s.boost / (1 + square / (half * half))) * (1 + own.saturation);
        const turn = std.math.degreesToRadians(s.hue) + own.turn;
        const x = by * @cos(turn);
        const y = by * @sin(turn);
        roots = fwg.times(fwg.roots_of_oklab, .{ lab[0], x * lab[1] - y * lab[2], y * lab[1] + x * lab[2] });
        // Less light of all kinds, by the cube root of it. Greys have none to lose.
        const grey = half_dense * lab[0];
        const dim = @exp2(-own.stops / 3 * square / (square + grey * grey + 1e-12));
        for (&roots) |*v| v.* = fwg.cube(dim * v.*);
        return fwg.times(fwg.of_cones, roots);
    }
};

/// Lift, gamma and gain as Resolve has them, measured in version 21.2.2: lift
/// leaves 1 where it is, gain leaves 0, and gamma both. There, 0, 0 and 1 do
/// nothing. Low lift and high gain together would send white to infinity, so there
/// is an end to that.
fn levelled(lift: f32, gamma: f32, gain: f32, x: f32) f32 {
    const out = (x * (1 - lift) + lift) * gain / @max(0.2, 1 + lift * (gain - 1));
    if (out <= 0) return out;
    return std.math.pow(f32, out, if (gamma > 0) 1 / (1 + gamma) else 1 - gamma);
}

/// The grade of one channel, from tone to tone. Lift, gamma, gain and contrast
/// work in FWG Log, where a stop is as much in the shadows as in the lights,
/// with black at 0 and the white of the paper at 1. The rest shapes the finished
/// tones, as in monochrome.
fn graded(p: grading.Params, ends: Ends, in: f32) f32 {
    const touched = p.lift != 0 or p.gamma != 0 or p.gain != 0 or p.contrast != 0;
    if (!touched and !ends.white.bends()) return grading.shape(p, in);
    var x = fwg.toLog(srgb.toLight(in)) / paper;
    if (touched) x = balanced(p, ends.lift, x);
    return grading.shape(p, srgb.toTone(fwg.fromLog(ends.white.apply(x) * paper)));
}

const paper = fwg.toLog(1);

/// The part of `graded` in FWG Log.
fn balanced(p: grading.Params, end: RollOff, in: f32) f32 {
    // At 1 all is white, and beyond that light and dark would change places.
    const x = levelled(@min(1, end.apply(p.lift * 0.5)), p.gamma, 1 + p.gain * 0.2, in);
    const pivot = fwg.toLog(srgb.toLight(p.pivot)) / paper;
    return pivot + (x - pivot) * @exp2(p.contrast * 1.5);
}

/// What *Roll-off* does to a picture.
const Ends = struct {
    white: RollOff = .{},
    lift: RollOff = .{},
    /// Instead of `white` in HDR.
    above: RollOff = .{},
    /// Where the brightest light goes, white being 1.
    top: f32 = 1,
};

/// Eases what the grade has pushed above white back under it, as the shoulder of
/// film does, rather than cutting it off. In FWG Log with white at 1. Tones below
/// the knee stay, and so does everything if nothing is above white. The three
/// colors share it, so that bright ones run into white one after the other.
const RollOff = struct {
    knee: f32 = 1,
    /// How fast it bends, 0 for not at all.
    bend: f32 = 0,

    /// How far below white the knee is at most.
    const longest = 0.36;

    /// `top` is where the brightest white has gone, and `amount` 0..1.
    fn of(top: f32, amount: f32) RollOff {
        if (!(top > 1) or amount <= 0) return .{};
        return .between(1 - longest * @min(1, amount), top, 1);
    }

    /// For lift itself. White stays where it is, but black would come up to it
    /// until all is white. So lift slows down, beyond 100 on the slider if
    /// `amount` is half or more, and some of the picture is always left.
    fn ofLift(amount: f32) RollOff {
        if (amount <= 0) return .{};
        // 2 is all of a wheel and of one of its colors together.
        return .between(@max(0.5, 1 - amount), 2, 1 - 0.3 * @min(1, amount));
    }

    /// Takes `from` to `to`, and leaves what is below `knee`.
    fn between(knee: f32, from: f32, to: f32) RollOff {
        const far = from - knee;
        return .{ .knee = knee, .bend = (far / (to - knee) - 1) / far };
    }

    fn bends(r: RollOff) bool {
        return r.bend > 0;
    }

    fn apply(r: RollOff, x: f32) f32 {
        const over = x - r.knee;
        return if (over <= 0 or r.bend <= 0) x else r.knee + over / (1 + r.bend * over);
    }
};

/// All that the planes with the scan depend on.
pub const Scan = struct {
    wb: [2]f32,
    flat: flat.Use,
    optics: lens.Optics,
    noise: noise.Use = .{},
    demosaic: mono.Demosaic = .linear,

    pub fn of(e: *const Edit) Scan {
        return .{ .wb = .{ e.source.wb_r, e.source.wb_b }, .flat = e.flat.use(), .optics = e.optics(), .noise = e.grain(), .demosaic = e.source.demosaic };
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
    /// By where it is, as it stays there. Null as well if its file is missing.
    table: ?*const camera_profile.Table,
    chart: ?*const camera_profile.Chart,
    dcp: ?*const dcp.Profile,
    tone_curve: bool,
    film: bool,
    measured: Measured,
    filters: film.Filters,
    grade: grading.Params,
    wheels: Wheels,
    channel_curves: curve.Channels,
    chroma: Chroma,
    slices: slices.Slices,
    roll_off: f32,
    presence: detail.Presence,
    masks: masks.List,
    heal: heal.List,

    pub fn of(e: *const Edit) Key {
        var local = e.masks;
        for (local.items[0..local.len]) |*m| m.name = .{};
        const process: camera_profile.Settings = if (modes.of(e.medium).film) .{} else e.camera_profile;
        return .{ .scan = .of(e), .process = process.kind, .table = camera_profile.tableFor(&process), .chart = camera_profile.chartFor(&process), .dcp = camera_profile.dcpFor(&process), .tone_curve = process.tone_curve, .film = modes.of(e.medium).film, .measured = e.colors, .filters = e.filtration, .grade = gradeOf(e), .wheels = e.wheels, .channel_curves = e.channel_curves, .chroma = e.chroma, .slices = e.slices, .roll_off = e.roll_off, .presence = e.presence, .masks = local, .heal = e.rendered().heal };
    }
};

/// All that the colors before grading depend on, which masks may go by.
pub const Origin = struct {
    /// What the planes were made for, and what is wanted.
    held: Scan,
    scan: Scan,
    process: camera_profile.Settings.Kind,
    table: ?*const camera_profile.Table,
    chart: ?*const camera_profile.Chart,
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
        return .{ .held = held, .scan = k.scan, .process = k.process, .table = k.table, .chart = k.chart, .dcp = k.dcp, .tone_curve = k.tone_curve, .film = k.film, .measured = k.measured, .filters = k.filters, .base = e.tone.base, .invert = e.tone.invert, .heal = k.heal };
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

/// Which layers `Detail` and `Presence` need, those of masks too.
pub fn layersFor(e: *const Edit) detail.Need {
    var need: detail.Need = .{};
    need.include(e.detail, mixOf(e, null));
    for (0..e.masks.len) |m| need.include(e.detail, mixOf(e, m));
    return need;
}

/// How much of them the picture has, or a mask adds.
pub fn mixOf(e: *const Edit, mask: ?usize) detail.Mix {
    return if (mask) |m| e.masks.items[m].grade.mix() else .of(e.detail, e.presence);
}

/// Whether the picture or a mask has any `name` of a `Mix`.
fn anywhere(e: *const Edit, comptime name: []const u8) bool {
    for (0..e.masks.len) |m| if (@field(mixOf(e, m), name) != 0) return true;
    return @field(mixOf(e, null), name) != 0;
}

/// What the layers for haze go by, null if none is taken away or added.
pub fn tonesFor(f: *const Finish, e: *const Edit) ?detail.InColors.Tones {
    return if (anywhere(e, "dehaze")) f.tones() else null;
}

/// Whether there is contrast between areas to change, which shows from afar too.
pub fn hasPresence(e: *const Edit) bool {
    return anywhere(e, "texture") or anywhere(e, "clarity") or anywhere(e, "dehaze");
}

/// An area of the scan, or of a small copy of it, in its own pixels.
pub const Area = struct { x0: usize = 0, y0: usize = 0, x1: usize, y1: usize };

/// Does what `Detail` and `Presence` do to an area of the scan itself. Until then the
/// masks have to be drawn, as they go by what it was. The shader does it to each pixel
/// it draws.
pub fn applyDetail(gpa: std.mem.Allocator, planes: Planes, w: usize, f: *const Finish, e: *const Edit, raster: *const masks.Raster, area: Area) !void {
    const need = layersFor(e);
    if (!need.any) return;
    var layers: detail.InColors = .init(gpa);
    defer layers.deinit();
    _ = try layers.update(.{ planes[0], planes[1], planes[2] }, f.full, w, need, tonesFor(f, e), true);
    changeArea(f16, planes, &layers, w, f, e, .{ .raster = raster }, area);
}

pub fn changeArea(comptime T: type, planes: [3][]T, layers: *const detail.InColors, w: usize, f: *const Finish, e: *const Edit, cover: Cover, area: Area) void {
    const Work = struct {
        planes: [3][]T,
        layers: *const detail.InColors,
        full: f32,
        tones: detail.InColors.Tones,
        w: usize,
        e: *const Edit,
        cover: Cover,
        area: Area,
        fn rows(j: *const @This(), first: usize, last: usize) void {
            const main: detail.MixLanes = .of(mixOf(j.e, null));
            const shape = detail.InColors.shapeOf(j.e.detail);
            for (j.area.y0 + first..j.area.y0 + last) |y| {
                var x = j.area.x0;
                while (x < j.area.x1) : (x += simd.n) {
                    var mix = main;
                    for (0..j.e.masks.len) |m| mix.add(mixOf(j.e, m), j.cover.lanes(m, x, y));
                    if (@reduce(.And, mix.isNone())) continue;
                    const n = @min(simd.n, j.area.x1 - x);
                    var v: [3]simd.F = @splat(@splat(0));
                    for (&v, j.planes) |*o, plane| {
                        var some: [simd.n]f32 = @splat(0);
                        for (some[0..n], plane[y * j.w + x ..][0..n]) |*s, p| s.* = p;
                        o.* = some;
                    }
                    j.layers.change(&v, mix, shape, &j.tones, j.full, x, y, j.cover.step);
                    for (v, j.planes) |o, plane| {
                        const some: [simd.n]f32 = o;
                        for (some[0..n], plane[y * j.w + x ..][0..n]) |s, *p| p.* = @floatCast(s);
                    }
                }
            }
        }
    };
    const work: Work = .{ .planes = planes, .layers = layers, .full = f.full, .tones = f.tones(), .w = w, .e = e, .cover = cover, .area = area };
    parallel.balanced(area.y1 - area.y0, &work, Work.rows);
}

/// The same for one pixel, at a place in the source.
pub fn changePixel(light: *[3]f32, layers: *const detail.InColors, f: *const Finish, e: *const Edit, cover: []const f32, place: geo.Vec) void {
    var mix: detail.MixLanes = .of(mixOf(e, null));
    for (cover, 0..) |k, m| mix.add(mixOf(e, m), @splat(k));
    var v: [3]simd.F = undefined;
    for (&v, light) |*o, one| o.* = @splat(one);
    const sample = layers.base.sampleLanes(@splat(place.x), place.y);
    detail.InColors.applyTo(&v, mix, detail.InColors.shapeOf(e.detail), &f.tones(), f.full, sample, @splat(@splat(0)));
    for (light, v) |*o, all| o.* = all[0];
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
pub fn scan(gpa: std.mem.Allocator, source: *const mono.Source, e: *const Edit, out: Planes) void {
    var optics = e.optics();
    source.renderColors(gpa, e.source, optics, out) catch {
        // Only this needs memory of its own; go on without it.
        optics.ca = false;
        source.renderColors(gpa, e.source, optics, out) catch unreachable;
    };
}

/// How strong the noise is in the finished picture: the root of the mean square, in tones.
/// Goes by the small copy of the scan. Black and white have none to be seen.
pub fn visibleNoise(f: *const Finish, model: *const noise.Model, source: *const mono.Source, small: *const [3]mono.Proxy) f32 {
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

/// Where the shader draws. To the window go tones in sRGB, beyond 0 and 1 for what only
/// Display P3 has, and to video light with the primaries of the monitor.
pub const Output = enum { window, video, hdr_video };

/// From the camera's colors to finished tones in sRGB or Display P3. What the shader makes of
/// `forShader` and `Curves` has to match `pixel`; a test runs it.
pub const Finish = struct {
    /// For planes with another white balance than that of the edit.
    scale: [3]f32 = @splat(1),
    /// Where the first channel is full, with white balance. More than that has
    /// lost its color.
    full: f32,
    /// Camera to FWG, relative to white.
    matrix: [3][3]f32,
    film: ?film.Development,
    /// For digital pictures only.
    look: ?camera_profile.Look,
    grade: grading.Params,
    wheels: Wheels,
    channel_curves: curve.Channels,
    chroma: Chroma,
    rings: slices.Rings = .{},
    ends: Ends = .{},
    roll_off: f32,
    /// How many stops above white the picture goes in HDR, 0 for no HDR.
    hdr_stops: f32 = 0,
    /// The same of film, whose density says it, rather than the grade.
    shine: ?Shine = null,
    /// The brightest light there is before the grade: white where the sensor is
    /// full, or where the paper is.
    top: f32 = 1,
    /// The light of the camera that white is, if it isn't film that was measured.
    white: f32 = 1,
    /// Those of the edit, which has to stay for as long.
    masks: []const masks.Mask,
    /// What it is finished in.
    gamut: fwg.Gamut = .srgb,
    /// What the shader marks clipping in.
    measured: fwg.Gamut = .srgb,

    pub fn of(source: *const mono.Source, e: *const Edit) Finish {
        const m = &e.colors;
        const is_film = modes.of(e.medium).film;
        var out: Finish = .{
            .full = fullAt(e, .{ e.source.wb_r, e.source.wb_b }),
            .matrix = if (is_film) toWide(source.info.to_srgb) else camera_profile.matrixFor(&source.info, .{ e.source.wb_r, e.source.wb_b }, &e.camera_profile),
            .film = null,
            .look = if (is_film) null else camera_profile.lookFor(&e.camera_profile, &source.info, .{ e.source.wb_r, e.source.wb_b }),
            .grade = gradeOf(e),
            .wheels = e.wheels,
            .channel_curves = e.channel_curves,
            .chroma = e.chroma,
            .rings = .of(e.slices, e.masks.slice()),
            .roll_off = e.roll_off,
            .hdr_stops = if (modes.of(e.medium).has(.hdr) and e.hdr.enabled) std.math.clamp(e.hdr.stops, 0, 8) else 0,
            .masks = e.masks.slice(),
        };
        var gain: f32 = 1;
        if (!is_film) {
            gain = std.math.pow(f32, 10, -e.tone.base) / out.full;
        } else if (m.measured) {
            gain = m.gain;
            const kind: film.Kind = if (e.tone.invert) .negative else .positive;
            const settings: film.Settings = .of(kind, &.{ .levels = m.levels, .balance = m.balance });
            out.film = .of(m.levels, &settings, e.filtration);
        }
        for (&out.matrix) |*row| for (row) |*v| {
            v.* *= gain;
        };
        if (!is_film) out.top = @min(16, gain * out.full);
        if (out.film == null) out.white = 1 / gain;
        out.rollOff();
        if (out.film) |*d| if (out.hdr_stops > 0) {
            out.shine = .of(&out, d, &e.hdr);
        };
        // Film that wasn't measured has none.
        if (is_film and out.shine == null) out.hdr_stops = 0;
        return out;
    }

    /// How many stops brighter a color on film gets in HDR. A negative goes on recording
    /// above the density that gets white, or nearly, in the normal picture. A slide does
    /// so only a little, see `hdr.slide_stop`.
    const Shine = struct {
        /// By the developed code of a channel, 0 to 1.
        stops: [steps + 1]f32,
        /// `color` or `slide_color` of hdr.Settings.
        color: f32,
        start: f32,

        const steps = 512;

        fn of(f: *const Finish, d: *const film.Development, s: *const hdr.Settings) Shine {
            const negative = d.kind == .negative;
            // The mean density of film that is grey with each code, or for slides how thin it
            // is, so that it rises with the light in either.
            var density: [steps + 1]f32 = @splat(0);
            var next: [3]usize = @splat(0);
            const fine = 4 * steps;
            for (0..fine + 1) |j| {
                const x = @as(f32, @floatFromInt(j)) / fine;
                var codes: [3]f32 = undefined;
                for (&codes, d.levels.low, d.levels.high) |*v, low, high| v.* = if (negative) high - x * (high - low) else low + x * (high - low);
                for (&next, d.finish(codes), codes) |*i, got, code| {
                    while (i.* <= steps and (@as(f32, @floatFromInt(i.*)) / steps <= got or j == fine)) : (i.* += 1) density[i.*] -= std.math.log10(@max(srgb.toLight(code), 1e-5)) / @as(f32, if (negative) 3 else -3);
                }
            }
            var out: Shine = .{ .stops = @splat(0), .color = std.math.clamp(if (negative) s.color else s.slide_color, 0, 1), .start = s.start };
            const more = @exp2(f.grade.exposure);
            const begin = for (density, 0..) |v, i| {
                const u = @as(f32, @floatFromInt(i)) / steps;
                if (f.channel_curves.of()[1].eval(graded(f.gradeFor(1), f.ends, u * more / (1 + u * (more - 1)))) >= s.start) break v;
            } else return out;
            for (&out.stops, density) |*o, v| o.* = hdr.rise(.{ begin, if (negative) grading.stop else hdr.slide_stop, f.hdr_stops, s.start }, v);
            return out;
        }

        /// For each color by itself. `wide` is the light of the scan in FWG.
        fn each(s: *const Shine, d: *const film.Development, wide: [3]f32) [3]f32 {
            var out = d.finish(film.codesOf(wide));
            for (&out) |*v| v.* = at(&s.stops, v.*);
            return out;
        }

        /// What light is multiplied by, from `each`, where the normal picture has the
        /// tones `normal`. What was made darker by a mask is left alone.
        fn gains(s: *const Shine, own: [3]f32, normal: [3]f32) [3]f32 {
            const most = @max(own[0], own[1], own[2]);
            const share = ramp(@max(normal[0], normal[1], normal[2]), s.start - 0.15, s.start);
            var out: [3]f32 = undefined;
            for (&out, own) |*o, v| o.* = @exp2(share * std.math.lerp(most, v, s.color));
            return out;
        }
    };

    /// Black and white in each channel of the scan, before the grade.
    fn tones(f: *const Finish) detail.InColors.Tones {
        const d = if (f.film) |*d| d else return .{ .base = @splat(@log2(f.white)) };
        var matrix: fwg.Matrix = undefined;
        for (&matrix, f.matrix) |*to, row| for (to, row) |*o, v| {
            o.* = v;
        };
        const back = fwg.inverse(matrix);
        const thin = fwg.column(back, film.lightAt(d.levels.high));
        const dense = fwg.column(back, film.lightAt(d.levels.low));
        var out: detail.InColors.Tones = .{ .invert = d.kind == .negative };
        for (&out.base, &out.range, thin, dense) |*base, *range, clear, dark| {
            base.* = @log2(@as(f32, @floatCast(@max(clear, 1e-5))));
            // The levels of three channels together may be no color the camera can see.
            range.* = std.math.clamp(base.* - @log2(@as(f32, @floatCast(@max(dark, 1e-7)))), 0.5, 12);
        }
        return out;
    }

    /// Finds the ends, which go by the rest of the grade.
    fn rollOff(f: *Finish) void {
        const full = if (f.film != null) 1 else f.top * @exp2(f.grade.exposure);
        f.ends.lift = .ofLift(f.roll_off);
        var top: f32 = 0;
        for (0..3) |k| top = @max(top, balanced(f.gradeFor(k), f.ends.lift, fwg.toLog(full) / paper));
        f.ends.white = .of(top, f.roll_off);
        f.ends.top = top;
        // From the same knee, so that what is below it is the same in HDR.
        const to = fwg.toLog(@exp2(f.hdr_stops)) / paper;
        f.ends.above = if (f.ends.white.bends() and top > to) .between(f.ends.white.knee, top, to) else .{};
    }

    /// Whether the grade, or that of a mask, takes anything above white, which is all that HDR can show.
    pub fn goesAbove(f: *const Finish) bool {
        if (f.shine) |*s| return s.stops[Shine.steps] > 0.01;
        if (f.film != null) return false;
        if (f.ends.top > 1.001) return true;
        for (f.masks) |*m| if (f.masked(m).ends.top > 1.001) return true;
        return false;
    }

    /// The same with what a mask adds to the grade, where it covers all.
    fn masked(f: *const Finish, m: *const masks.Mask) Finish {
        const g = &m.grade;
        var out = f.*;
        out.grade.exposure += g.exposure;
        inline for (.{ .{ "contrast", 2 }, .{ "lift", 2 }, .{ "gamma", 2 }, .{ "gain", 2 }, .{ "shadows", 1 }, .{ "highlights", 1 } }) |of_one| {
            const v = &@field(out.grade, of_one[0]);
            v.* = std.math.clamp(v.* + @field(g, of_one[0]), -of_one[1], of_one[1]);
        }
        inline for (comptime std.meta.fieldNames(Wheels)) |level| inline for (comptime std.meta.fieldNames(Wheel)) |one| {
            const v = &@field(@field(out.wheels, level), one);
            v.* = std.math.clamp(v.* + @field(@field(g.wheels, level), one), -2, 2);
        };
        out.rollOff();
        return out;
    }

    /// How strong the colors are and how far they turn where the masks cover this much.
    fn chromaUnder(f: *const Finish, cover: []const f32) Chroma {
        var out = f.chroma;
        for (f.masks[0..cover.len], cover) |*m, k| {
            out.saturation += k * m.grade.chroma.saturation;
            out.boost += k * m.grade.chroma.boost;
            out.hue += k * m.grade.chroma.hue;
        }
        return .{ .saturation = std.math.clamp(out.saturation, -1, 1), .boost = std.math.clamp(out.boost, -1, 1), .hue = std.math.clamp(out.hue, -180, 180) };
    }

    /// The same for planes that were made with the white balance `wb`.
    pub fn from(source: *const mono.Source, e: *const Edit, wb: [2]f32) Finish {
        var out: Finish = .of(source, e);
        out.scale = .{ e.source.wb_r / wb[0], 1, e.source.wb_b / wb[1] };
        return out;
    }

    /// How many stops the fullest channel of the scan is above white, or below if negative.
    /// For digital pictures, where white is the white point.
    pub fn stops(f: *const Finish, camera: [3]f32) f32 {
        var most: f32 = 1e-6;
        for (camera, f.scale) |v, by| most = @max(most, @min(v * by, f.full));
        return @log2(most / f.white);
    }

    /// Linear light in FWG, relative to white, with the table of the process.
    fn light(f: *const Finish, camera: [3]f32) [3]f32 {
        var out: [3]f32 = @splat(0);
        for (&out, f.matrix) |*o, row| for (row, camera, f.scale) |k, v, by| {
            o.* += k * @min(v * by, f.full);
        };
        return if (f.look) |*look| look.apply(out) else out;
    }

    /// The light of film as it was scanned, before anything that was measured, for
    /// `Measured.pick`.
    pub fn scanned(f: *const Finish, e: *const Edit, camera: [3]f32) [3]f32 {
        var out = f.light(camera);
        if (e.colors.measured) for (&out) |*v| {
            v.* /= e.colors.gain;
        };
        return out;
    }

    /// The colors of the picture before grading, with film developed: what masks
    /// may go by. Linear light in FWG.
    pub fn ungraded(f: *const Finish, camera: [3]f32) [3]f32 {
        var out = f.light(camera);
        if (f.film) |*d| {
            out = d.finish(film.codesOf(out));
            for (&out) |*v| v.* = srgb.toLight(std.math.clamp(v.*, 0, 1));
        }
        return out;
    }

    /// Film, exposure, grade and curve, on each channel by itself, so that
    /// greys stay grey but for the wheels. Linear light in FWG, and again after it, up to 1.
    fn finished(f: *const Finish, wide: [3]f32) [3]f32 {
        var out: [3]f32 = undefined;
        const more = @exp2(f.grade.exposure);
        if (f.film) |*d| {
            // Like more light in the enlarger: black and white stay.
            out = d.finish(film.codesOf(wide));
            for (&out) |*v| v.* = v.* * more / (1 + v.* * (more - 1));
        } else for (&out, wide) |*o, v| {
            o.* = srgb.toTone(@max(0, v) * more);
        }
        for (&out, f.channel_curves.of(), 0..) |*v, own, k| v.* = srgb.toLight(own.eval(graded(f.gradeFor(k), f.ends, v.*)));
        return out;
    }

    /// As `finished` for a digital picture in HDR: the same grade, but it runs into
    /// what is `hdr_stops` above white rather than into white. Linear light, up to
    /// 2 to the power of `hdr_stops`.
    fn finishedAbove(f: *const Finish, wide: [3]f32) [3]f32 {
        const more = @exp2(f.grade.exposure);
        const most = @exp2(f.hdr_stops);
        var out: [3]f32 = undefined;
        for (&out, wide, f.channel_curves.of(), 0..) |*o, v, own, k| {
            const p = f.gradeFor(k);
            const x = f.ends.above.apply(balanced(p, f.ends.lift, fwg.toLog(@max(0, v) * more) / paper));
            const l = @min(most, fwg.fromLog(x * paper));
            // The rest of the grade ends at white, and goes on from there in proportion.
            o.* = srgb.toLight(own.eval(grading.shape(p, srgb.toTone(@min(1, l))))) * @max(1, l);
        }
        return out;
    }

    /// Exactly, but slowly: finished tones in HDR, above 1 where they are brighter than
    /// white. `room` is how many stops above white can be shown. With less than `hdr_stops`
    /// it is between the normal picture, which is `pixel`, and the one in HDR, as
    /// programs do it with the gain map of a file.
    pub fn pixelAbove(f: *const Finish, camera: [3]f32, cover: []const f32, room: f32) [3]f32 {
        return f.pixelAboveBy(camera, camera, cover, room);
    }

    /// The same where a color negative is brightened by the scan `calm`, without grain.
    fn pixelAboveBy(f: *const Finish, camera: [3]f32, calm: [3]f32, cover: []const f32, room: f32) [3]f32 {
        const normal = f.pixel(camera, cover);
        const share = @min(1, room / f.hdr_stops);
        if (!(f.hdr_stops > 0) or share <= 0) return normal;
        const wide = f.light(camera);
        const most = @exp2(f.hdr_stops);
        var plain_light = f.finished(wide);
        var above = f.finishedAbove(wide);
        if (anyOf(cover)) {
            var sums = [2][3]f32{ tonesOf(plain_light), undefined };
            for (&sums[1], above) |*t, v| t.* = srgb.toTone(v);
            const plainly = sums;
            for (f.masks[0..cover.len], cover) |*m, k| {
                const own = f.masked(m);
                for (&sums[0], plainly[0], tonesOf(own.finished(wide))) |*v, a, b| v.* += k * (b - a);
                for (&sums[1], plainly[1], own.finishedAbove(wide)) |*v, a, b| v.* += k * (srgb.toTone(b) - a);
            }
            for (&plain_light, sums[0]) |*v, t| v.* = srgb.toLight(std.math.clamp(t, 0, 1));
            for (&above, sums[1]) |*v, t| v.* = srgb.toLight(std.math.clamp(t, 0, srgb.toTone(most)));
        }
        if (f.shine) |*s| {
            above = plain_light;
            for (&above, s.gains(s.each(&f.film.?, f.light(calm)), normal)) |*v, by| v.* *= by;
        }
        const chroma = f.chromaUnder(cover);
        plain_light = chroma.apply(&f.rings, cover, plain_light);
        above = chroma.apply(&f.rings, cover, above);
        // Where all channels of the sensor are full there is no color to go by, and a
        // grade would tint the sun. Only as far as it is brighter than normally.
        var least: f32 = 1;
        for (camera, f.scale) |v, by| least = @min(least, v * by / f.full);
        const top = @max(above[0], above[1], above[2]);
        const gain = @log2(@max(top, 1e-6) / @max(plain_light[0], plain_light[1], plain_light[2], 1e-6));
        const blank = if (f.shine != null) 0 else ramp(least, blank_from, blank_to) * ramp(gain, 0, 1);
        for (&above) |*v| v.* = std.math.lerp(v.*, top, blank);
        var rgb = f.gamut.compressor().apply(f.gamut.of(above));
        // Another space can need more of one color than there may be.
        const fit = @min(1, most / @max(rgb[0], rgb[1], rgb[2], 1e-6));
        for (&rgb, normal) |*v, t| {
            const usual = srgb.toLight(t) + gain_offset;
            const most_light = @max(0, v.* * fit) + gain_offset;
            v.* = srgb.toTone(@max(0, usual * std.math.pow(f32, most_light / usual, share) - gain_offset));
        }
        return rgb;
    }

    /// As `light`, for several pixels.
    fn lightLanes(f: *const Finish, camera: [3]simd.F) [3]simd.F {
        var out: [3]simd.F = @splat(@splat(0));
        for (&out, f.matrix) |*o, row| for (row, camera, f.scale) |k, v, by| {
            o.* += simd.splat(k) * @min(v * simd.splat(by), simd.splat(f.full));
        };
        if (f.look) |*look| inline for (0..simd.n) |i| {
            for (&out, look.apply(.{ out[0][i], out[1][i], out[2][i] })) |*o, v| o[i] = v;
        };
        return out;
    }

    /// As `chromaUnder` and `Chroma.apply`.
    fn chromaLanes(f: *const Finish, cover: []const simd.F, wide: [3]simd.F) [3]simd.F {
        const sp = simd.splat;
        var saturation = sp(f.chroma.saturation);
        var boost = sp(f.chroma.boost);
        var hue = sp(f.chroma.hue);
        for (f.masks[0..cover.len], cover) |*m, k| {
            saturation += k * sp(m.grade.chroma.saturation);
            boost += k * sp(m.grade.chroma.boost);
            hue += k * sp(m.grade.chroma.hue);
        }
        saturation = simd.clamp(saturation, -1, 1);
        boost = simd.clamp(boost, -1, 1);
        hue = simd.clamp(hue, -180, 180);
        var sliced: simd.B = @splat(f.rings.picture.on);
        if (f.rings.masked) for (f.rings.masks[0..cover.len], cover) |*ring, k| if (ring.on) {
            sliced |= k != sp(0);
        };
        const changed = sliced | (saturation != sp(0)) | (boost != sp(0)) | (hue != sp(0));
        if (!@reduce(.Or, changed)) return wide;
        var roots = timesLanes(fwg.to_cones, wide);
        for (&roots) |*v| inline for (0..simd.n) |i| {
            v[i] = std.math.cbrt(v[i]);
        };
        const lab = timesLanes(fwg.oklab_of_roots, roots);
        const square = lab[1] * lab[1] + lab[2] * lab[2];
        var by = (sp(1) + saturation) * (sp(1) + boost / (sp(1) + square / sp(Chroma.half * Chroma.half)));
        var turn = hue * sp(std.math.rad_per_deg);
        var dim = sp(1);
        if (@reduce(.Or, sliced)) {
            var less: [simd.n]f32 = @splat(0);
            inline for (0..simd.n) |i| if (sliced[i]) {
                var under: [masks.max]f32 = undefined;
                for (under[0..cover.len], cover) |*k, all| k.* = all[i];
                const own = f.rings.change(under[0..cover.len], std.math.atan2(lab[2][i], lab[1][i]));
                by[i] *= 1 + own.saturation;
                turn[i] += own.turn;
                less[i] = own.stops;
            };
            const grey = sp(Chroma.half_dense) * lab[0];
            dim = @exp2(-@as(simd.F, less) / sp(3) * square / (square + grey * grey + sp(1e-12)));
        }
        const x = by * @cos(turn);
        const y = by * @sin(turn);
        roots = timesLanes(fwg.roots_of_oklab, .{ lab[0], x * lab[1] - y * lab[2], y * lab[1] + x * lab[2] });
        for (&roots) |*v| {
            const r = dim * v.*;
            v.* = r * r * r;
        }
        var out = timesLanes(fwg.of_cones, roots);
        for (&out, wide) |*o, v| o.* = @select(f32, changed, o.*, v);
        return out;
    }

    /// The tones of the three channels after the grade and the curves, without masks.
    pub fn channelsOf(f: *const Finish, camera: [3]f32) [3]f32 {
        return tonesOf(f.finished(f.light(camera)));
    }

    /// With what the wheels add for one of the colors.
    fn gradeFor(f: *const Finish, k: usize) grading.Params {
        var own = f.grade;
        own.lift += f.wheels.lift.of()[k];
        own.gamma += f.wheels.gamma.of()[k];
        own.gain += f.wheels.gain.of()[k];
        return own;
    }

    /// Exactly, but slowly. What several masks do adds up in tones, each measured
    /// from the picture without any, as in monochrome. `run` goes by tables of it. `cover` is how much of
    /// each mask there is, 0 to 1, or empty for the picture without any.
    pub fn pixel(f: *const Finish, camera: [3]f32, cover: []const f32) [3]f32 {
        const wide = f.light(camera);
        var done = f.finished(wide);
        if (anyOf(cover)) {
            const plainly = tonesOf(done);
            var sum = plainly;
            for (f.masks[0..cover.len], cover) |*m, k| {
                for (&sum, plainly, tonesOf(f.masked(m).finished(wide))) |*v, a, b| v.* += k * (b - a);
            }
            for (&done, sum) |*v, t| v.* = srgb.toLight(std.math.clamp(t, 0, 1));
        }
        done = f.chromaUnder(cover).apply(&f.rings, cover, done);
        var out = f.gamut.compressor().apply(f.gamut.of(done));
        for (&out) |*v| v.* = srgb.toTone(std.math.clamp(v.*, 0, 1));
        return out;
    }

    /// The part of the planes `in`, `w` wide, that starts at `x0`, `y0`, into
    /// planes of `out_w`. They may be the same if it is all of them.
    pub fn run(f: *const Finish, gpa: std.mem.Allocator, comptime In: type, comptime T: type, in: [3][]const In, w: usize, x0: usize, y0: usize, out: [3][]T, out_w: usize, cover: Cover) !void {
        const curves = try gpa.alloc(Curves, 1 + f.masks.len);
        defer gpa.free(curves);
        Curves.bakeAll(curves, f);
        f.runWith(curves, In, T, in, w, x0, y0, out, out_w, cover);
    }

    /// The same with tables that are there already.
    pub fn runWith(f: *const Finish, curves: []const Curves, comptime In: type, comptime T: type, in: [3][]const In, w: usize, x0: usize, y0: usize, out: [3][]T, out_w: usize, cover: Cover) void {
        const tables: Tables = .of(f, curves);
        const Work = struct {
            f: *const Finish,
            tables: *const Tables,
            in: [3][]const In,
            w: usize,
            x0: usize,
            y0: usize,
            out: [3][]T,
            out_w: usize,
            cover: Cover,
            fn rows(j: *const @This(), first: usize, last: usize) void {
                const count = j.f.masks.len;
                var under: [masks.max]simd.F = undefined;
                for (first..last) |y| {
                    var x: usize = 0;
                    while (x < j.out_w) : (x += simd.n) {
                        for (under[0..count], 0..) |*v, m| v.* = j.cover.lanes(m, j.x0 + x, j.y0 + y);
                        const n = @min(simd.n, j.out_w - x);
                        const begin = (j.y0 + y) * j.w + j.x0 + x;
                        var camera: [3]simd.F = undefined;
                        for (&camera, j.in) |*o, plane| {
                            var some: [simd.n]f32 = @splat(0);
                            for (some[0..n], plane[begin..][0..n]) |*s, v| s.* = @floatCast(v);
                            o.* = some;
                        }
                        for (j.out, j.tables.pixels(j.f, camera, under[0..count])) |plane, v| {
                            const some: [simd.n]f32 = v;
                            for (plane[y * j.out_w + x ..][0..n], some[0..n]) |*o, s| o.* = @floatCast(s);
                        }
                    }
                }
            }
        };
        const work: Work = .{ .f = f, .tables = &tables, .in = in, .w = w, .x0 = x0, .y0 = y0, .out = out, .out_w = out_w, .cover = cover };
        parallel.balanced(out[0].len / out_w, &work, Work.rows);
    }

    /// How HDR of a color negative leaves out grain.
    pub const Grain = struct {
        calm: *const calming.Calm,
        /// The scan it was made from, before *Detail*.
        planes: [3][]const f16,
        smooth: f32,

        fn calmingAt(g: *const Grain, w: usize, x: usize, y: usize) [3]f32 {
            var camera: [3]f32 = undefined;
            for (&camera, g.planes) |*v, plane| v.* = plane[y * w + x];
            return calming.calming(g.calm.sample(@as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5), camera, g.smooth);
        }
    };

    /// As `run`, but what `pixelAbove` makes of it with all the room, for exports. The
    /// light is divided by 2 to the power of `hdr_stops` to fit into tones.
    pub fn runAbove(f: *const Finish, gpa: std.mem.Allocator, comptime In: type, in: [3][]const In, w: usize, x0: usize, y0: usize, out: [3][]f32, out_w: usize, cover: Cover, grain: ?Grain) !void {
        const each = 1 + f.masks.len;
        const curves = try gpa.alloc(Curves, 2 * each);
        defer gpa.free(curves);
        Curves.bakeAll(curves[0..each], f);
        for (curves[each..], 0..) |*o, i| o.bakeAbove(f, i);
        const tables: Tables = .of(f, curves[0..each]);
        const Work = struct {
            f: *const Finish,
            tables: *const Tables,
            above: []const Curves,
            in: [3][]const In,
            w: usize,
            x0: usize,
            y0: usize,
            out: [3][]f32,
            out_w: usize,
            cover: Cover,
            grain: ?Grain,
            fn rows(j: *const @This(), first: usize, last: usize) void {
                const count = j.f.masks.len;
                var under: [masks.max][simd.n]f32 = undefined;
                var own: [masks.max]f32 = undefined;
                for (first..last) |y| for (0..j.out_w) |x| {
                    const lane = x % simd.n;
                    if (lane == 0) for (under[0..count], 0..) |*v, m| {
                        v.* = j.cover.lanes(m, j.x0 + x, j.y0 + y);
                    };
                    for (own[0..count], under[0..count]) |*v, lanes| v.* = lanes[lane];
                    var camera: [3]f32 = undefined;
                    for (&camera, j.in) |*v, plane| v.* = @floatCast(plane[(j.y0 + y) * j.w + j.x0 + x]);
                    var calm = camera;
                    if (j.grain) |*g| for (&calm, g.calmingAt(j.w, j.x0 + x, j.y0 + y)) |*v, by| {
                        v.* *= by;
                    };
                    for (j.out, j.tables.pixelAbove(j.above, j.f, camera, calm, own[0..count])) |plane, v| plane[y * j.out_w + x] = v;
                };
            }
        };
        const work: Work = .{ .f = f, .tables = &tables, .above = curves[each..], .in = in, .w = w, .x0 = x0, .y0 = y0, .out = out, .out_w = out_w, .cover = cover, .grain = grain };
        parallel.balanced(out[0].len / out_w, &work, Work.rows);
    }

    /// What the shader needs besides the `Curves`, which are, for each of the
    /// `bands`, those of the picture and then of each mask. With `hdr_stops`, those by
    /// `bakeAbove` follow in the same order.
    pub fn forShader(f: *const Finish, bands: usize, to: Output) c.FcColorFinish {
        const gamut: fwg.Gamut = switch (to) {
            .window => f.gamut,
            .video => .srgb, // which has the primaries of Rec. 709
            .hdr_video => .display_p3, // about what monitors for HDR can show
        };
        const target = switch (to) {
            .window, .video => fwg.srgb,
            .hdr_video => fwg.rec2020,
        };
        const knee = gamut.compressor().knees();
        var out: c.FcColorFinish = .{
            .camera = undefined,
            .screen = byRows(gamut.matrix()),
            .window = byRows(fwg.product(fwg.outOf(target), fwg.inverse(gamut.matrix()))),
            .scale = .{ f.scale[0], f.scale[1], f.scale[2], f.full },
            .knee = .{ knee[0], knee[1], knee[2], @floatFromInt(bands) },
            .bend = .{ fwg.Compressor.threshold, fwg.Compressor.power, Curves.reachOf(f), if (to != .window) 2 else if (gamut == .srgb) 0 else 1 },
            .to_cones = byRows(fwg.to_cones),
            .of_cones = byRows(fwg.of_cones),
            .oklab = byRows(fwg.oklab_of_roots),
            .chroma = .{ f.chroma.saturation, f.chroma.boost, Chroma.half, @floatFromInt(f.masks.len) },
            .mask_chroma = @splat(@splat(0)),
            .from_oklab = byRows(fwg.roots_of_oklab),
            .turn = .{ f.chroma.hue, if (f.rings.picture.on) 1 else 0, Chroma.half_dense, if (f.rings.masked) 1 else 0 },
            .slices = @splat(@splat(0)),
            .tone_base = undefined,
            .tone_range = undefined,
            .profile = if (f.look) |*look| look.numbers() else @splat(0),
            .measured = byRows(f.measured.matrix()),
            .above = .{ f.hdr_stops, blank_from, blank_to, gain_offset },
            .shine = if (f.shine) |*s| .{ 1, s.color, s.start, 0 } else @splat(0),
        };
        const ends = f.tones();
        out.tone_base = ends.base ++ .{@as(f32, if (ends.invert) 1 else 0)};
        out.tone_range = ends.range ++ .{@as(f32, @floatFromInt(@backingInt(gamut)))};
        for (out.mask_chroma[0..f.masks.len], f.masks) |*o, *m| o.* = .{ m.grade.chroma.saturation, m.grade.chroma.boost, m.grade.chroma.hue, 0 };
        for (0..1 + f.masks.len) |i| {
            const ring = if (i == 0) &f.rings.picture else &f.rings.masks[i - 1];
            if (!ring.on) continue;
            if (i > 0) out.mask_chroma[i - 1][3] = 1;
            for (out.slices[i * ring.at.len ..][0..ring.at.len], ring.at, ring.changes) |*o, place, v| o.* = .{ place, v.turn, v.saturation, v.stops };
        }
        for (&out.camera, f.matrix) |*o, row| o.* = .{ row[0], row[1], row[2], 0 };
        return out;
    }
};

/// From how full the least full channel of the sensor is, the light above white loses
/// its color. Any narrower and the sun gets a hard edge.
const blank_from = 0.3;
const blank_to = 0.97;
/// Added to light before comparing, as in `src/export/gain.zig`.
const gain_offset = 1.0 / 64.0;

fn ramp(x: f32, from: f32, to: f32) f32 {
    const t = std.math.clamp((x - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

fn anyOf(cover: []const f32) bool {
    for (cover) |k| if (k != 0) return true;
    return false;
}

fn tonesOf(light: [3]f32) [3]f32 {
    var out = light;
    for (&out) |*v| v.* = srgb.toTone(std.math.clamp(v.*, 0, 1));
    return out;
}

/// Where the masks are. A pixel of the planes is `step` pixels of the scan wide.
pub const Cover = struct {
    raster: ?*const masks.Raster = null,
    step: f32 = 1,

    fn lanes(s: Cover, index: usize, x: usize, y: usize) [simd.n]f32 {
        const r = s.raster orelse return @splat(0);
        return r.sampleLanes(index, simd.middles(x) * simd.splat(s.step), (@as(f32, @floatFromInt(y)) + 0.5) * s.step);
    }
};

fn byRows(m: fwg.Matrix) [3][4]f32 {
    var out: [3][4]f32 = undefined;
    for (&out, m) |*o, row| o.* = .{ @floatCast(row[0]), @floatCast(row[1]), @floatCast(row[2]), 0 };
    return out;
}

/// `Finish.finished` as a table for each channel, for the shader as well. By the
/// root of the light, as dark tones need the finest steps.
pub const Curves = struct {
    channels: [3][size + 1]f32,

    pub const size = 4096;
    pub const floats = 3 * (size + 1);
    comptime {
        std.debug.assert(@sizeOf(Curves) == floats * @sizeOf(f32));
    }

    /// The root of the brightest light in the tables. Film has none above 1.
    /// Digital pictures keep four stops above white, to get back with *Exposure*.
    fn reachOf(f: *const Finish) f32 {
        return if (f.film != null) 1 else 4;
    }

    /// Tables are made in this many parts, on several cores.
    pub const parts = 16;

    /// That of the picture, then those of the masks.
    pub fn bakeAll(out: []Curves, f: *const Finish) void {
        const Work = struct {
            f: *const Finish,
            out: []Curves,
            fn rows(b: @This(), from: usize, to: usize) void {
                for (from..to) |i| b.out[i / parts].bakePart(b.f, i / parts, i % parts);
            }
        };
        parallel.balanced(out.len * parts, Work{ .f = f, .out = out }, Work.rows);
    }

    pub fn bakeOne(out: *Curves, f: *const Finish, i: usize) void {
        for (0..parts) |part| out.bakePart(f, i, part);
    }

    /// Of the one for the picture, if `i` is 0, or for the mask before that. Those of
    /// masks have tones rather than light, as that is what is added up.
    pub fn bakePart(out: *Curves, f: *const Finish, i: usize, part: usize) void {
        const own = if (i == 0) f.* else f.masked(&f.masks[i - 1]);
        const reach = reachOf(f);
        for (part * (size + 1) / parts..(part + 1) * (size + 1) / parts) |k| {
            const root = @as(f32, @floatFromInt(k)) / size * reach;
            for (&out.channels, own.finished(@splat(root * root))) |*table, v| table[k] = if (i == 0) v else srgb.toTone(v);
        }
    }

    /// The same for HDR, which the shader needs as well if `f.hdr_stops` isn't 0. Of a
    /// color negative it is how many stops brighter each color gets, and only the first counts.
    pub fn bakeAbove(out: *Curves, f: *const Finish, i: usize) void {
        if (f.shine) |*s| {
            for (0..size + 1) |k| {
                const root = @as(f32, @floatFromInt(k)) / size * reachOf(f);
                for (&out.channels, s.each(&f.film.?, @splat(root * root))) |*table, v| table[k] = v;
            }
            return;
        }
        const own = if (i == 0) f.* else f.masked(&f.masks[i - 1]);
        const reach = reachOf(f);
        for (0..size + 1) |k| {
            const root = @as(f32, @floatFromInt(k)) / size * reach;
            for (&out.channels, own.finishedAbove(@splat(root * root))) |*table, v| table[k] = if (i == 0) v else srgb.toTone(v);
        }
    }

    /// As `apply`.
    fn lanes(t: *const Curves, wide: [3]simd.F, reach: f32) [3]simd.F {
        var out = wide;
        for (&out, &t.channels) |*v, *table| v.* = atLanes(table, @min(simd.splat(1), @sqrt(@max(simd.splat(0), v.*)) / simd.splat(reach)));
        return out;
    }

    fn apply(t: *const Curves, wide: [3]f32, reach: f32) [3]f32 {
        var out = wide;
        for (&out, &t.channels) |*v, *table| v.* = at(table, @min(1, @sqrt(@max(0, v.*)) / reach));
        return out;
    }
};

/// The value at `x`, 0 to 1, of a table over that.
fn at(table: anytype, x: f32) f32 {
    const size = table.len - 1;
    const f = x * @as(f32, @floatFromInt(size));
    const i: usize = @min(size - 1, @as(usize, @intFromFloat(f)));
    return table[i] + (f - @as(f32, @floatFromInt(i))) * (table[i + 1] - table[i]);
}

/// As `at`, for several.
fn atLanes(table: []const f32, x: simd.F) simd.F {
    const f = x * simd.splat(@floatFromInt(table.len - 1));
    const i = @min(@as(simd.U, @splat(@intCast(table.len - 2))), @as(simd.U, @intFromFloat(f)));
    const a = simd.gather(f32, table, i);
    return a + (f - @as(simd.F, @floatFromInt(i))) * (simd.gather(f32, table, i + @as(simd.U, @splat(1))) - a);
}

/// As `fwg.times`.
fn timesLanes(comptime m: fwg.Matrix, v: [3]simd.F) [3]simd.F {
    var out: [3]simd.F = undefined;
    inline for (&out, m) |*o, r| o.* = simd.splat(@floatCast(r[0])) * v[0] + simd.splat(@floatCast(r[1])) * v[1] + simd.splat(@floatCast(r[2])) * v[2];
    return out;
}

/// How light finished colors are, for `Document.seen`: `asLight` of `greyOf`, by tables.
/// `gamut` is what they are in.
pub fn see(done: *const [3]mono.Proxy, gamut: fwg.Gamut, out: *mono.Proxy) void {
    const size = 4096;
    const Work = struct {
        done: *const [3]mono.Proxy,
        out: *mono.Proxy,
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
                    sum += simd.splat(k) * atLanes(&j.light, simd.clamp(some, 0, 1));
                }
                const some: [simd.n]f32 = atLanes(&j.seen, @sqrt(simd.clamp(sum, 0, 1)));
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

/// What `Finish.pixel` does to one value at a time, worked out beforehand, as a
/// picture has many millions of them. Matrices are all that is left for each pixel.
const Tables = struct {
    /// Of the picture, then of each mask.
    curves: []const Curves,
    reach: f32,
    /// How far a color is from grey, beyond where compressing begins, to how far
    /// it is after that, for each channel.
    closer: [3]Table,
    compressor: fwg.Compressor,
    /// From the root of the light to tones, and from tones to light.
    tone: Table,
    light: Table,

    const size = 2048;
    const Table = [size + 1]f32;
    /// Colors further from grey than this are rare enough to calculate.
    const far_off = 4;

    fn of(f: *const Finish, curves: []const Curves) Tables {
        var out: Tables = undefined;
        out.curves = curves;
        out.reach = Curves.reachOf(f);
        out.compressor = f.gamut.compressor();
        for (0..size + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / size;
            out.tone[i] = srgb.toTone(t * t);
            out.light[i] = srgb.toLight(t);
            for (&out.closer, 0..) |*table, k| {
                // Of a color whose lightest channel is 1.
                var rgb: [3]f32 = @splat(1);
                rgb[k] = 1 - t * far_off;
                table[i] = 1 - out.compressor.apply(rgb)[k];
            }
        }
        return out;
    }

    /// Eight at once. Does what `pixel` does, step by step; a test checks it.
    fn pixels(t: *const Tables, f: *const Finish, camera: [3]simd.F, cover: []const simd.F) [3]simd.F {
        const sp = simd.splat;
        const zero = sp(0);
        const wide = f.lightLanes(camera);
        var done = t.curves[0].lanes(wide, t.reach);
        var any: simd.B = @splat(false);
        for (cover) |k| any |= k != zero;
        if (@reduce(.Or, any)) {
            var plainly = done;
            for (&plainly) |*v| v.* = atLanes(&t.tone, @sqrt(simd.clamp(v.*, 0, 1)));
            var sum = plainly;
            for (t.curves[1..][0..cover.len], cover) |*own, k| if (@reduce(.Or, k != zero)) {
                for (&sum, plainly, own.lanes(wide, t.reach)) |*v, a, b| v.* += k * (b - a);
            };
            for (&done, sum) |*v, x| v.* = @select(f32, any, atLanes(&t.light, simd.clamp(x, 0, 1)), v.*);
        }
        const wanted = f.chromaLanes(cover, done);
        const rgb = switch (f.gamut) {
            inline else => |gamut| timesLanes(comptime gamut.matrix(), wanted),
        };
        const top = @max(rgb[0], rgb[1], rgb[2]);
        const far = top * sp(fwg.Compressor.threshold);
        const lit = top > zero;
        const some = @select(f32, lit, top, sp(1)); // nothing is divided by 0
        const rare = lit & (top - @min(rgb[0], rgb[1], rgb[2]) > sp(far_off) * top);
        var out = rgb;
        for (&out, &t.closer) |*v, *table| {
            const eased = top - top * atLanes(table, simd.clamp((top - v.*) / (some * sp(far_off)), 0, 1));
            v.* = @select(f32, lit & (top - v.* > far), eased, v.*);
        }
        if (@reduce(.Or, rare)) inline for (0..simd.n) |i| if (rare[i]) {
            for (&out, t.compressor.apply(.{ rgb[0][i], rgb[1][i], rgb[2][i] })) |*v, x| v[i] = x;
        };
        for (&out) |*v| v.* = atLanes(&t.tone, @sqrt(simd.clamp(v.*, 0, 1)));
        return out;
    }

    fn pixel(t: *const Tables, f: *const Finish, camera: [3]f32, cover: []const f32) [3]f32 {
        var out = t.fitted(f, t.gradedBy(t.curves, f, f.light(camera), cover));
        for (&out) |*v| v.* = at(&t.tone, @sqrt(std.math.clamp(v.*, 0, 1)));
        return out;
    }

    /// `Finish.pixelAbove` with all the room, its light divided by the most there is.
    /// `above` are the tables for HDR.
    /// `calm` is as for `Finish.pixelAboveBy`.
    fn pixelAbove(t: *const Tables, above: []const Curves, f: *const Finish, camera: [3]f32, calm: [3]f32, cover: []const f32) [3]f32 {
        const most = @exp2(f.hdr_stops);
        const wide = f.light(camera);
        var bright = if (f.shine) |*s| blk: {
            var v = t.beforeChroma(t.curves, f, wide, cover);
            const normal = t.pixel(f, camera, cover);
            for (&v, s.gains(above[0].apply(f.light(calm), t.reach), normal)) |*x, by| x.* *= by;
            break :blk f.chromaUnder(cover).apply(&f.rings, cover, v);
        } else t.gradedBy(above, f, wide, cover);
        var least: f32 = if (f.shine != null) 0 else 1;
        for (camera, f.scale) |v, by| least = @min(least, v * by / f.full);
        if (least > blank_from) {
            const usual = t.gradedBy(t.curves, f, wide, cover);
            const top = @max(bright[0], bright[1], bright[2]);
            const gain = @log2(@max(top, 1e-6) / @max(usual[0], usual[1], usual[2], 1e-6));
            const blank = ramp(least, blank_from, blank_to) * ramp(gain, 0, 1);
            for (&bright) |*v| v.* = std.math.lerp(v.*, top, blank);
        }
        var out = t.fitted(f, bright);
        const by = 1 / @max(out[0], out[1], out[2], most);
        for (&out) |*v| v.* = at(&t.tone, @sqrt(std.math.clamp(v.* * by, 0, 1)));
        return out;
    }

    /// Light after the grade by `curves`, masks and chroma.
    fn gradedBy(t: *const Tables, curves: []const Curves, f: *const Finish, wide: [3]f32, cover: []const f32) [3]f32 {
        return f.chromaUnder(cover).apply(&f.rings, cover, t.beforeChroma(curves, f, wide, cover));
    }

    /// The same without chroma.
    fn beforeChroma(t: *const Tables, curves: []const Curves, f: *const Finish, wide: [3]f32, cover: []const f32) [3]f32 {
        var done = curves[0].apply(wide, t.reach);
        if (anyOf(cover)) {
            // Normal light ends at 1, which the tables are for.
            const normal = curves.ptr == t.curves.ptr;
            var plainly = done;
            for (&plainly) |*v| v.* = if (normal) at(&t.tone, @sqrt(std.math.clamp(v.*, 0, 1))) else srgb.toTone(v.*);
            var sum = plainly;
            for (curves[1..][0..cover.len], cover) |*own, k| if (k != 0) {
                for (&sum, plainly, own.apply(wide, t.reach)) |*v, a, b| v.* += k * (b - a);
            };
            const most = srgb.toTone(@exp2(f.hdr_stops));
            for (&done, sum) |*v, x| v.* = if (normal) at(&t.light, std.math.clamp(x, 0, 1)) else srgb.toLight(std.math.clamp(x, 0, most));
        }
        return done;
    }

    /// Light in the space of the picture, with what that lacks eased into it.
    fn fitted(t: *const Tables, f: *const Finish, light: [3]f32) [3]f32 {
        const rgb = f.gamut.of(light);
        const top = @max(rgb[0], rgb[1], rgb[2]);
        var out = rgb;
        if (top > 0) {
            const far = top * fwg.Compressor.threshold;
            const rare = top - @min(rgb[0], rgb[1], rgb[2]) > far_off * top;
            if (rare) out = t.compressor.apply(rgb) else for (&out, &t.closer) |*v, *table| {
                if (top - v.* > far) v.* = top - top * at(table, (top - v.*) / (top * far_off));
            }
        }
        return out;
    }
};

pub fn toWide(to_srgb: [9]f32) [3][3]f32 {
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
pub fn whiteOf(source: *const mono.Source, wb: [2]f32) [3]f32 {
    return if (source.info.scanner) @splat(1) else white.againstPanel(&.of(&source.info), wb);
}

/// Linear light in FWG at `n` times `n` places inside `frame`, without the share
/// `margin` at each side.
pub fn sampleFilm(source: *const mono.Source, small: *const [3]mono.Proxy, view: geo.View, frame: geo.Rect, out: [][3]f32, n: usize, margin: f32) void {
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
    const rgb = fwg.times(comptime fwg.outOf(fwg.srgb), wide);
    return @max(rgb[0], rgb[1], rgb[2]);
}

/// What makes a scan whose lightest film has this peak as light as any other,
/// however it was exposed.
pub fn gainFor(peak: f32) f32 {
    return 0.7 / peak;
}

// ---------------------------------------------------------------- tests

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
    for (measured) |m| try testing.expectApproxEqAbs(m[4], levelled(m[0], m[1], m[2], m[3]), 6e-4);
}

test "lift keeps white, gain keeps black, and tones stay in order" {
    const flat_ends: grading.Params = .{ .toe = 0, .shoulder = 0 };
    for ([_]f32{ -1, -0.4, 0.3, 1 }) |v| {
        var p = flat_ends;
        p.lift = v;
        try testing.expectApproxEqAbs(1, graded(p, .{}, 1), 1e-4);
        p = flat_ends;
        p.gain = v;
        try testing.expectApproxEqAbs(0, graded(p, .{}, 0), 1e-5);
        p = .{ .toe = 0, .shoulder = 0, .lift = v, .gamma = v, .gain = -v, .contrast = v };
        var last: f32 = 0;
        for (0..257) |i| {
            const y = graded(p, .{}, @as(f32, @floatFromInt(i)) / 256);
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

fn testSource() mono.Source {
    var info = std.mem.zeroes(@FieldType(mono.Source, "info"));
    info.to_srgb = .{ 1.6, -0.5, -0.1, -0.2, 1.5, -0.3, 0, -0.6, 1.6 };
    // The same camera, the other way.
    const to_srgb: fwg.Matrix = .{ .{ 1.6, -0.5, -0.1 }, .{ -0.2, 1.5, -0.3 }, .{ 0, -0.6, 1.6 } };
    const from_xyz = fwg.product(fwg.inverse(to_srgb), fwg.product(fwg.outOf(fwg.srgb), fwg.inverse(fwg.to_xyz_d65)));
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
            for (f.pixel(camera, cover[0..f.masks.len]), tables.pixel(&f, camera, cover[0..f.masks.len])) |exact, v| try testing.expectApproxEqAbs(exact, v, 0.5 / 255.0);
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
            const all = tables.pixels(&f, camera, cover[0..f.masks.len]);
            inline for (0..simd.n) |i| {
                var under: [masks.max]f32 = undefined;
                for (&under, cover) |*o, v| o.* = v[i];
                const one = tables.pixel(&f, .{ camera[0][i], camera[1][i], camera[2][i] }, under[0..f.masks.len]);
                for (one, all) |want, v| try testing.expectApproxEqAbs(want, v[i], 1e-6);
            }
        }
    };
}

test "how light colors are, by tables" {
    const gpa = testing.allocator;
    var random: std.Random.DefaultPrng = .init(4);
    var done: [3]mono.Proxy = undefined;
    for (&done) |*p| p.* = try .init(gpa, 8 * 101, 8 * 7);
    defer for (&done) |*p| p.deinit(gpa);
    var out: mono.Proxy = try .init(gpa, 8 * 101, 8 * 7);
    defer out.deinit(gpa);
    for (&done) |*p| for (p.data, 0..) |*v, i| {
        v.* = if (i < 3) 0 else std.math.pow(f32, random.random().float(f32), 3);
    };
    see(&done, .srgb, &out);
    for (out.data, 0..) |v, i| {
        const want = greyOf(.{ done[0].data[i], done[1].data[i], done[2].data[i] });
        try testing.expectApproxEqAbs(want, std.math.pow(f32, v, 1.0 / 2.2), 0.2 / 255.0);
    }
    // The same colors are as light in Display P3, which has all of those in sRGB.
    for (0..done[0].data.len) |i| {
        var light: [3]f32 = undefined;
        for (&light, &done) |*o, *p| o.* = srgb.toLight(p.data[i]);
        const wide = fwg.times(comptime fwg.product(fwg.outOf(fwg.display_p3), fwg.inverse(fwg.outOf(fwg.srgb))), light);
        for (&done, wide) |*p, v| p.data[i] = srgb.toTone(std.math.clamp(v, 0, 1));
    }
    const before = try gpa.dupe(f32, out.data);
    defer gpa.free(before);
    see(&done, .display_p3, &out);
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
    var table: camera_profile.Table = .init(grid, 9, .adobe, .g2_2);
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
    const shape = detail.InColors.shapeOf(.{ .masking = 0.3, .keep_edges = 0.4 });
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
        const look: []const f32 = if (with_profile) packed_profile else if (with_table) packed_table else &camera_profile.Table.none;
        const all = curves[0 .. 1 + f.masks.len];
        for (all, 0..) |*o, i| o.bakeOne(&f, i);
        const tables: Tables = .of(&f, all);
        const other_tables: Tables = .of(&other, all);
        for (in, 0..) |*v, i| v.* = sampleColor(random.random(), i) ++ .{random.random().float(f32)};
        const finish = f.forShader(1, .window);
        switch (c.fc_test_colors(@import("platform/shaders.zig").source, &view, &finish, &curves[0].channels[0], all.len * Curves.floats, look.ptr, look.len, &unproofed, unproofed.len, &in[0], &out[0], n)) {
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
                detail.InColors.applyTo(&lanes, .of(mix), shape, &f.tones(), f.full, made_up, .{ @splat(k - 0.5), @splat(0.3 * k), @splat(-0.2 * k) });
                for (&light, lanes, f.scale) |*o, one, by| o.* = one[0] / by;
            }
            const cover = sampleCover(v[3]);
            // What exports make of it.
            for (tables.pixel(&f, light, cover[0..f.masks.len]), got[0..3].*) |exported, x| try testing.expectApproxEqAbs(exported, x, 0.5 / 255.0);
            try testing.expectApproxEqAbs(std.mem.max(f32, &other_tables.pixel(&other, light, cover[0..f.masks.len])), got[3], 0.5 / 255.0);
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
        switch (c.fc_test_colors(@import("platform/shaders.zig").source, &view, &finish, &tables[0].channels[0], 2 * each * Curves.floats, &camera_profile.Table.none, camera_profile.Table.none.len, &unproofed, unproofed.len, &in[0], &out[0], n)) {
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
            const got = tables.pixelAbove(curves[each..], &f, camera, camera, cover[0..f.masks.len]);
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
        const knee = srgb.toTone(fwg.fromLog(f.ends.white.knee * paper));
        var below: usize = 0;
        for (0..5000) |i| {
            const camera = sampleColor(random.random(), i);
            const normal = f.pixel(camera, &.{});
            try testing.expectEqual(normal, f.pixelAbove(camera, &.{}, 0));
            const wide = f.light(camera);
            var top: f32 = 0;
            for (wide, 0..) |v, k| top = @max(top, balanced(f.gradeFor(k), f.ends.lift, fwg.toLog(@max(0, v) * @exp2(f.grade.exposure)) / paper));
            if (srgb.toTone(fwg.fromLog(top * paper)) >= knee) continue;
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
        plainly.tone = .{ .invert = e.tone.invert, .toe = soft_end, .shoulder = soft_end };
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
        const a = tonesOf(before.finished(@splat(v)));
        const b = tonesOf(after.finished(@splat(v)));
        try testing.expectApproxEqAbs(e.channel_curves.red.eval(a[0]), b[0], 1e-5);
        try testing.expectEqual(a[1..3].*, b[1..3].*);
    }
}

test Chroma {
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
        var last = graded(p, .{ .lift = .ofLift(0.5) }, 0);
        for (1..51) |i| {
            const now = graded(p, .{ .lift = .ofLift(0.5) }, @as(f32, @floatFromInt(i)) / 50);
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
    const e = plain(.{ .medium = .color_film, .tone = .{ .contrast = 0.5 } });
    for ([_]f32{ 0, 0.1, 0.5, 0.9, 1 }) |v| {
        try testing.expectApproxEqAbs(v, grading.apply(e.tone, asLight(v)), 0.002);
        try testing.expectApproxEqAbs(v, greyOf(@splat(v)), 1e-4);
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
            for (tonesOf(now), tonesOf(f.finished(f.light(camera)))) |a, b| try testing.expectApproxEqAbs(b, a, 0.003);
        }
    }
}

test "the shader shows colors on paper as the table says" {
    const gpa = testing.allocator;
    const proof = @import("proof.zig");
    const n = 5000;
    const source = testSource();
    const curves = try gpa.create(Curves);
    defer gpa.destroy(curves);
    const in = try gpa.alloc([4]f32, n);
    defer gpa.free(in);
    const out = try gpa.alloc([4]f32, n);
    defer gpa.free(out);
    var choice: proof.Choice = .{ .paper = .{ .kind = .profile } };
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
            switch (c.fc_test_colors(@import("platform/shaders.zig").source, &view, &finish, &curves.channels[0], Curves.floats, &camera_profile.Table.none, camera_profile.Table.none.len, &papers.grids[0][0][0], papers.grids.len * proof.InColors.nodes * 4, &in[0], &to[0], n)) {
                0 => {},
                1 => return error.SkipZigTest,
                else => return error.Shader,
            }
        }
        for (finished, out) |before, got| for (papers.apply(gamut, before[0..3].*), got) |want, x| try testing.expectApproxEqAbs(want, x, 0.002);
    }
}
