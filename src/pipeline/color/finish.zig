//! The finish of a picture in color: from the scan to tones of red, green and blue.
const std = @import("std");
const c = @import("c");
const sensor = @import("../../resources/sensor/source.zig");
const modes = @import("../../document/modes.zig");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const grading = @import("../tone/tone.zig");
const film = @import("film.zig");
const camera_profile = @import("../../resources/camera_profile/camera_profile.zig");
const curve = @import("../tone/curve.zig");
const detail = @import("../detail/detail.zig");
const calming = @import("noise/calm.zig");
const hdr = @import("../tone/hdr.zig");
const masks = @import("../masks/masks.zig");
const slices = @import("slices.zig");
const simd = @import("../../core/simd.zig");
const parallel = @import("../../core/parallel.zig");
const Edit = @import("../../document/edits/edit.zig").Edit;
const Matrix = @import("../../core/color_science/matrix.zig").Matrix;
const matrices = @import("../../core/color_science/matrix.zig");
const color_spaces = @import("../../core/color_science/spaces.zig");
const Chroma = @import("wheels.zig").Chroma;
const Wheel = @import("wheels.zig").Wheel;
const Wheels = @import("wheels.zig").Wheels;
const grades = @import("grade.zig");
const Ends = @import("grade.zig").Ends;
const curve_tables = @import("curves.zig");
const Curves = @import("curves.zig").Curves;
const by_tables = @import("pixels.zig");
const Tables = @import("pixels.zig").Tables;
const color = @import("color.zig");
const InColors = @import("../detail/in_colors.zig").InColors;
const Raster = @import("../masks/raster.zig").Raster;
const film_look = @import("film_look/film_look.zig");
const Glow = @import("film_look/glow.zig").Glow;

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
    /// After the grade and before `chroma`.
    film_look: film_look.Effect,
    /// What `glowsOf` made, while they are drawn with.
    glows: ?*const Glows = null,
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

    pub fn of(source: *const sensor.Source, e: *const Edit) Finish {
        const m = &e.colors;
        const is_film = modes.of(e.medium).film;
        var out: Finish = .{
            .full = color.fullAt(e, .{ e.source.wb_r, e.source.wb_b }),
            .matrix = if (is_film) color.toWide(source.info.to_srgb) else camera_profile.matrixFor(&source.info, .{ e.source.wb_r, e.source.wb_b }, &e.camera_profile),
            .film = null,
            .look = if (is_film) null else camera_profile.lookFor(&e.camera_profile, &source.info, .{ e.source.wb_r, e.source.wb_b }),
            .grade = color.gradeOf(e),
            .wheels = e.wheels,
            .channel_curves = e.channel_curves,
            .chroma = e.chroma,
            .film_look = if (modes.of(e.medium).has(.film_look)) .of(&e.film_look, e.geometry.src_w, e.geometry.src_h) else .{},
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
                if (f.channel_curves.of()[1].eval(grades.graded(f.gradeFor(1), f.ends, u * more / (1 + u * (more - 1)))) >= s.start) break v;
            } else return out;
            for (&out.stops, density) |*o, v| o.* = hdr.rise(.{ begin, if (negative) grading.stop else hdr.slide_stop, f.hdr_stops, s.start }, v);
            return out;
        }

        /// For each color by itself. `wide` is the light of the scan in FWG.
        pub fn each(s: *const Shine, d: *const film.Development, wide: [3]f32) [3]f32 {
            var out = d.finish(film.codesOf(wide));
            for (&out) |*v| v.* = curve_tables.at(&s.stops, v.*);
            return out;
        }

        /// What light is multiplied by, from `each`, where the normal picture has the
        /// tones `normal`. What was made darker by a mask is left alone.
        pub fn gains(s: *const Shine, own: [3]f32, normal: [3]f32) [3]f32 {
            const most = @max(own[0], own[1], own[2]);
            const share = ramp(@max(normal[0], normal[1], normal[2]), s.start - 0.15, s.start);
            var out: [3]f32 = undefined;
            for (&out, own) |*o, v| o.* = @exp2(share * std.math.lerp(most, v, s.color));
            return out;
        }
    };

    /// Black and white in each channel of the scan, before the grade.
    pub fn tones(f: *const Finish) InColors.Tones {
        const d = if (f.film) |*d| d else return .{ .base = @splat(@log2(f.white)) };
        var matrix: Matrix = undefined;
        for (&matrix, f.matrix) |*to, row| for (to, row) |*o, v| {
            o.* = v;
        };
        const back = matrices.inverse(matrix);
        const thin = matrices.column(back, film.lightAt(d.levels.high));
        const dense = matrices.column(back, film.lightAt(d.levels.low));
        var out: InColors.Tones = .{ .invert = d.kind == .negative };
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
        for (0..3) |k| top = @max(top, grades.balanced(f.gradeFor(k), f.ends.lift, fwg.toLog(full) / grades.paper));
        f.ends.white = .of(top, f.roll_off);
        f.ends.top = top;
        // From the same knee, so that what is below it is the same in HDR.
        const to = fwg.toLog(@exp2(f.hdr_stops)) / grades.paper;
        f.ends.above = if (f.ends.white.bends() and top > to) .between(f.ends.white.knee, top, to) else .{};
    }

    /// Whether the grade, or that of a mask, takes anything above white, which is all that HDR can show.
    pub fn goesAbove(f: *const Finish) bool {
        if (f.shine) |*s| return s.stops[Shine.steps] > 0.01;
        if (f.film != null) return false;
        if (f.ends.top > 1.001) return true;
        // Some looks make white brighter in one of the colors, and bloom adds light to it.
        if (f.film_look.bloom > 0) return true;
        if (f.film_look.stock != null) {
            const white = f.gamut.of(f.film_look.look(@splat(@min(1, fwg.fromLog(f.ends.top * grades.paper)))));
            if (@max(white[0], white[1], white[2]) > 1.001) return true;
        }
        for (f.masks) |*m| if (f.masked(m).ends.top > 1.001) return true;
        return false;
    }

    /// The same with what a mask adds to the grade, where it covers all.
    pub fn masked(f: *const Finish, m: *const masks.Mask) Finish {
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
    pub fn chromaUnder(f: *const Finish, cover: []const f32) Chroma {
        var out = f.chroma;
        for (f.masks[0..cover.len], cover) |*m, k| {
            out.saturation += k * m.grade.chroma.saturation;
            out.boost += k * m.grade.chroma.boost;
            out.hue += k * m.grade.chroma.hue;
        }
        return .{ .saturation = std.math.clamp(out.saturation, -1, 1), .boost = std.math.clamp(out.boost, -1, 1), .hue = std.math.clamp(out.hue, -180, 180) };
    }

    /// The same for planes that were made with the white balance `wb`.
    pub fn from(source: *const sensor.Source, e: *const Edit, wb: [2]f32) Finish {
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
    pub fn light(f: *const Finish, camera: [3]f32) [3]f32 {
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
    pub fn finished(f: *const Finish, wide: [3]f32) [3]f32 {
        var out: [3]f32 = undefined;
        const more = @exp2(f.grade.exposure);
        if (f.film) |*d| {
            // Like more light in the enlarger: black and white stay.
            out = d.finish(film.codesOf(wide));
            for (&out) |*v| v.* = v.* * more / (1 + v.* * (more - 1));
        } else for (&out, wide) |*o, v| {
            o.* = srgb.toTone(@max(0, v) * more);
        }
        for (&out, f.channel_curves.of(), 0..) |*v, own, k| v.* = srgb.toLight(own.eval(grades.graded(f.gradeFor(k), f.ends, v.*)));
        return out;
    }

    /// As `finished` for a digital picture in HDR: the same grade, but it runs into
    /// what is `hdr_stops` above white rather than into white. Linear light, up to
    /// 2 to the power of `hdr_stops`.
    pub fn finishedAbove(f: *const Finish, wide: [3]f32) [3]f32 {
        const more = @exp2(f.grade.exposure);
        const most = @exp2(f.hdr_stops);
        var out: [3]f32 = undefined;
        for (&out, wide, f.channel_curves.of(), 0..) |*o, v, own, k| {
            const p = f.gradeFor(k);
            const x = f.ends.above.apply(grades.balanced(p, f.ends.lift, fwg.toLog(@max(0, v) * more) / grades.paper));
            const l = @min(most, fwg.fromLog(x * grades.paper));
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
    pub fn pixelAboveBy(f: *const Finish, camera: [3]f32, calm: [3]f32, cover: []const f32, room: f32) [3]f32 {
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
        plain_light = f.film_look.look(plain_light);
        above = f.film_look.look(above);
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
    pub fn lightLanes(f: *const Finish, camera: [3]simd.F) [3]simd.F {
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
    pub fn chromaLanes(f: *const Finish, cover: []const simd.F, wide: [3]simd.F) [3]simd.F {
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
        var roots = by_tables.timesLanes(fwg.to_cones, wide);
        for (&roots) |*v| inline for (0..simd.n) |i| {
            v[i] = std.math.cbrt(v[i]);
        };
        const lab = by_tables.timesLanes(fwg.oklab_of_roots, roots);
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
        roots = by_tables.timesLanes(fwg.roots_of_oklab, .{ lab[0], x * lab[1] - y * lab[2], y * lab[1] + x * lab[2] });
        for (&roots) |*v| {
            const r = dim * v.*;
            v.* = r * r * r;
        }
        var out = by_tables.timesLanes(fwg.of_cones, roots);
        for (&out, wide) |*o, v| o.* = @select(f32, changed, o.*, v);
        return out;
    }

    /// The tones of the three channels after the grade and the curves, without masks.
    pub fn channelsOf(f: *const Finish, camera: [3]f32) [3]f32 {
        return tonesOf(f.finished(f.light(camera)));
    }

    /// With what the wheels add for one of the colors.
    pub fn gradeFor(f: *const Finish, k: usize) grading.Params {
        var own = f.grade;
        own.lift += f.wheels.lift.of()[k];
        own.gamma += f.wheels.gamma.of()[k];
        own.gain += f.wheels.gain.of()[k];
        return own;
    }

    /// Exactly, but slowly. What several masks do adds up in tones, each measured
    /// from the picture without any, as in monochrome. `run` goes by tables of it, and adds
    /// what depends on the place: halation, bloom and grain of *Film look*. `cover` is how much of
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
        done = f.film_look.look(done);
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
                        var place: film_look.Here = undefined;
                        const here = j.f.hereAt(.normal, j.cover.step, j.x0 + x, j.y0 + y, &place);
                        for (j.out, j.tables.pixels(j.f, camera, under[0..count], here)) |plane, v| {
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

    /// What *Halation* and *Bloom* add to the normal picture, and to the one in HDR.
    pub const Glows = struct {
        normal: Glow,
        above: Glow = .{},

        pub fn deinit(g: *Glows, gpa: std.mem.Allocator) void {
            g.normal.deinit(gpa);
            g.above.deinit(gpa);
        }
    };

    /// Made of a small copy of the scan, `w` wide, with what *Presence* and *Detail* did to
    /// it, and the `curves` of the picture. Null if nothing glows.
    pub fn glowsOf(f: *const Finish, gpa: std.mem.Allocator, curves: []const Curves, small: [3][]const f32, w: usize, cover: Cover) !?Glows {
        if (!f.film_look.glows()) return null;
        const n = small[0].len;
        const all = try gpa.alloc(f32, 3 * n);
        defer gpa.free(all);
        const planes: [3][]f32 = .{ all[0..n], all[n..][0..n], all[2 * n ..] };
        const tables: Tables = .of(f, curves);
        const Work = struct {
            f: *const Finish,
            tables: *const Tables,
            /// For HDR.
            above: ?[]const Curves,
            small: [3][]const f32,
            out: [3][]f32,
            w: usize,
            cover: Cover,
            fn rows(j: *const @This(), first: usize, last: usize) void {
                var under: [masks.max][simd.n]f32 = undefined;
                var own: [masks.max]f32 = undefined;
                const count = j.f.masks.len;
                for (first..last) |y| for (0..j.w) |x| {
                    const lane = x % simd.n;
                    if (lane == 0) for (under[0..count], 0..) |*v, m| {
                        v.* = j.cover.lanes(m, x, y);
                    };
                    for (own[0..count], under[0..count]) |*v, lanes| v.* = lanes[lane];
                    const i = y * j.w + x;
                    const camera: [3]f32 = .{ j.small[0][i], j.small[1][i], j.small[2][i] };
                    for (j.out, j.tables.glowing(j.above, j.f, camera, own[0..count])) |plane, v| plane[i] = v;
                };
            }
        };
        var work: Work = .{ .f = f, .tables = &tables, .above = null, .small = small, .out = planes, .w = w, .cover = cover };
        parallel.balanced(n / w, &work, Work.rows);
        var out: Glows = .{ .normal = try .of(gpa, &f.film_look, planes, w, cover.step) };
        errdefer out.deinit(gpa);
        if (f.hdr_stops > 0) {
            const above = try gpa.alloc(Curves, curves.len);
            defer gpa.free(above);
            for (above, 0..) |*o, i| o.bakeAbove(f, i);
            work.above = above;
            parallel.balanced(n / w, &work, Work.rows);
            out.above = try .of(gpa, &f.film_look, planes, w, cover.step);
        }
        return out;
    }

    const Side = enum { normal, above };

    /// What *Film look* goes by at eight pixels of planes each of which is `step` pixels of
    /// the scan wide. Null if it has nothing that depends on the place.
    fn hereAt(f: *const Finish, side: Side, step: f32, x: usize, y: usize, room: *film_look.Here) ?*const film_look.Here {
        if (!f.film_look.isLocal()) return null;
        room.* = .{ .glow = f.glowAt(side, step, x, y) };
        if (f.film_look.grain > 0) room.noise = f.film_look.size.lanes(simd.middles(x) * simd.splat(step), simd.splat((@as(f32, @floatFromInt(y)) + 0.5) * step), step);
        room.spread = f.film_look.size.spreadAt(step);
        return room;
    }

    fn glowAt(f: *const Finish, side: Side, step: f32, x: usize, y: usize) [3]simd.F {
        const g = f.glows orelse return @splat(@splat(0));
        const of_side = if (side == .above) &g.above else &g.normal;
        if (of_side.w == 0) return @splat(@splat(0));
        return of_side.lanes(simd.middles(x) * simd.splat(step), (@as(f32, @floatFromInt(y)) + 0.5) * step);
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
                var places: [2]film_look.Here = undefined;
                var here: [2]?*const film_look.Here = @splat(null);
                for (first..last) |y| for (0..j.out_w) |x| {
                    const lane = x % simd.n;
                    if (lane == 0) {
                        for (under[0..count], 0..) |*v, m| v.* = j.cover.lanes(m, j.x0 + x, j.y0 + y);
                        here[0] = j.f.hereAt(.normal, j.cover.step, j.x0 + x, j.y0 + y, &places[0]);
                        if (here[0] != null) {
                            places[1] = .{ .noise = places[0].noise, .spread = places[0].spread, .glow = j.f.glowAt(.above, j.cover.step, j.x0 + x, j.y0 + y) };
                            here[1] = &places[1];
                        }
                    }
                    for (own[0..count], under[0..count]) |*v, lanes| v.* = lanes[lane];
                    var camera: [3]f32 = undefined;
                    for (&camera, j.in) |*v, plane| v.* = @floatCast(plane[(j.y0 + y) * j.w + j.x0 + x]);
                    var calm = camera;
                    if (j.grain) |*g| for (&calm, g.calmingAt(j.w, j.x0 + x, j.y0 + y)) |*v, by| {
                        v.* *= by;
                    };
                    for (j.out, j.tables.pixelAbove(j.above, j.f, camera, calm, own[0..count], .{ .normal = here[0], .above = here[1], .lane = lane })) |plane, v| plane[y * j.out_w + x] = v;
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
            .window, .video => color_spaces.srgb,
            .hdr_video => color_spaces.rec2020,
        };
        const knee = gamut.compressor().knees();
        var out: c.FcColorFinish = .{
            .camera = undefined,
            .screen = byRows(gamut.matrix()),
            .window = byRows(matrices.product(fwg.outOf(target), matrices.inverse(gamut.matrix()))),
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
            .film_look = undefined,
            .film_grain = undefined,
            .film_silver = .{ f.film_look.bleach_bypass, 0, 0, 0 },
            .film_style = .{ f.film_look.size.own, f.film_look.size.own_coarse, f.film_look.size.sand, 0 },
        };
        const e = &f.film_look;
        // The bands of the test strip would each need a glow of their own.
        const halation = if (bands > 1) 0 else e.halation;
        out.film_look = .{ if (e.stock != null) e.amount else 0, halation, if (bands == 1 and e.glows()) 1 else 0, e.grain };
        out.film_grain = .{ e.size.fine, e.size.coarse, e.size.middle[0], e.size.middle[1] };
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
pub const blank_from = 0.3;
pub const blank_to = 0.97;
/// Added to light before comparing, as in `src/output/export/gain.zig`.
const gain_offset = 1.0 / 64.0;

pub fn ramp(x: f32, from: f32, to: f32) f32 {
    const t = std.math.clamp((x - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

pub fn anyOf(cover: []const f32) bool {
    for (cover) |k| if (k != 0) return true;
    return false;
}

pub fn tonesOf(light: [3]f32) [3]f32 {
    var out = light;
    for (&out) |*v| v.* = srgb.toTone(std.math.clamp(v.*, 0, 1));
    return out;
}

/// Where the masks are. A pixel of the planes is `step` pixels of the scan wide.
pub const Cover = struct {
    raster: ?*const Raster = null,
    step: f32 = 1,

    pub fn lanes(s: Cover, index: usize, x: usize, y: usize) [simd.n]f32 {
        const r = s.raster orelse return @splat(0);
        return r.sampleLanes(index, simd.middles(x) * simd.splat(s.step), (@as(f32, @floatFromInt(y)) + 0.5) * s.step);
    }
};

fn byRows(m: Matrix) [3][4]f32 {
    var out: [3][4]f32 = undefined;
    for (&out, m) |*o, row| o.* = .{ @floatCast(row[0]), @floatCast(row[1]), @floatCast(row[2]), 0 };
    return out;
}
