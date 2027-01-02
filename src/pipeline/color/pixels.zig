//! Finishing pixels by the tables, one or eight at once.
const std = @import("std");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const simd = @import("../../core/simd.zig");
const Matrix = @import("../../core/color_science/matrix.zig").Matrix;
const curve_tables = @import("curves.zig");
const Curves = @import("curves.zig").Curves;
const color = @import("color.zig");
const Finish = @import("finish.zig").Finish;
const finishes = @import("finish.zig");
const Here = @import("film_look/film_look.zig").Here;

/// As `matrices.times`.
pub fn timesLanes(comptime m: Matrix, v: [3]simd.F) [3]simd.F {
    var out: [3]simd.F = undefined;
    inline for (&out, m) |*o, r| o.* = simd.splat(@floatCast(r[0])) * v[0] + simd.splat(@floatCast(r[1])) * v[1] + simd.splat(@floatCast(r[2])) * v[2];
    return out;
}

/// What `Finish.pixel` does to one value at a time, worked out beforehand, as a
/// picture has many millions of them. Matrices are all that is left for each pixel.
pub const Tables = struct {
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

    pub fn of(f: *const Finish, curves: []const Curves) Tables {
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

    /// Eight at once. Does what `pixel` does, step by step; a test checks it. `here` is for
    /// what *Film look* does by the place, or null for a picture without.
    pub fn pixels(t: *const Tables, f: *const Finish, camera: [3]simd.F, cover: []const simd.F, here: ?*const Here) [3]simd.F {
        const sp = simd.splat;
        const zero = sp(0);
        const wide = f.lightLanes(camera);
        var done = t.curves[0].lanes(wide, t.reach);
        var any: simd.B = @splat(false);
        for (cover) |k| any |= k != zero;
        if (@reduce(.Or, any)) {
            var plainly = done;
            for (&plainly) |*v| v.* = curve_tables.atLanes(&t.tone, @sqrt(simd.clamp(v.*, 0, 1)));
            var sum = plainly;
            for (t.curves[1..][0..cover.len], cover) |*own, k| if (@reduce(.Or, k != zero)) {
                for (&sum, plainly, own.lanes(wide, t.reach)) |*v, a, b| v.* += k * (b - a);
            };
            for (&done, sum) |*v, x| v.* = @select(f32, any, curve_tables.atLanes(&t.light, simd.clamp(x, 0, 1)), v.*);
        }
        done = f.film_look.lookLanes(done);
        if (here) |p| done = f.film_look.lanes(done, p);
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
            const eased = top - top * curve_tables.atLanes(table, simd.clamp((top - v.*) / (some * sp(far_off)), 0, 1));
            v.* = @select(f32, lit & (top - v.* > far), eased, v.*);
        }
        if (@reduce(.Or, rare)) inline for (0..simd.n) |i| if (rare[i]) {
            for (&out, t.compressor.apply(.{ rgb[0][i], rgb[1][i], rgb[2][i] })) |*v, x| v[i] = x;
        };
        for (&out) |*v| v.* = curve_tables.atLanes(&t.tone, @sqrt(simd.clamp(v.*, 0, 1)));
        return out;
    }

    /// One of eight places, for the normal picture and the one in HDR.
    pub const Places = struct { normal: ?*const Here = null, above: ?*const Here = null, lane: usize = 0 };

    pub fn pixel(t: *const Tables, f: *const Finish, camera: [3]f32, cover: []const f32, places: Places) [3]f32 {
        var out = t.fitted(f, t.gradedBy(t.curves, f, f.light(camera), cover, places));
        for (&out) |*v| v.* = curve_tables.at(&t.tone, @sqrt(std.math.clamp(v.*, 0, 1)));
        return out;
    }

    /// `Finish.pixelAbove` with all the room, its light divided by the most there is.
    /// `above` are the tables for HDR.
    /// `calm` is as for `Finish.pixelAboveBy`.
    pub fn pixelAbove(t: *const Tables, above: []const Curves, f: *const Finish, camera: [3]f32, calm: [3]f32, cover: []const f32, places: Places) [3]f32 {
        const most = @exp2(f.hdr_stops);
        const wide = f.light(camera);
        var bright = if (f.shine) |*s| blk: {
            var v = t.beforeChroma(t.curves, f, wide, cover);
            const normal = t.pixel(f, camera, cover, places);
            for (&v, s.gains(above[0].apply(f.light(calm), t.reach), normal)) |*x, by| x.* *= by;
            if (places.above) |p| v = f.film_look.one(v, p, places.lane);
            break :blk f.chromaUnder(cover).apply(&f.rings, cover, v);
        } else t.gradedBy(above, f, wide, cover, places);
        var least: f32 = if (f.shine != null) 0 else 1;
        for (camera, f.scale) |v, by| least = @min(least, v * by / f.full);
        if (least > finishes.blank_from) {
            const usual = t.gradedBy(t.curves, f, wide, cover, places);
            const top = @max(bright[0], bright[1], bright[2]);
            const gain = @log2(@max(top, 1e-6) / @max(usual[0], usual[1], usual[2], 1e-6));
            const blank = finishes.ramp(least, finishes.blank_from, finishes.blank_to) * finishes.ramp(gain, 0, 1);
            for (&bright) |*v| v.* = std.math.lerp(v.*, top, blank);
        }
        var out = t.fitted(f, bright);
        const by = 1 / @max(out[0], out[1], out[2], most);
        for (&out) |*v| v.* = curve_tables.at(&t.tone, @sqrt(std.math.clamp(v.* * by, 0, 1)));
        return out;
    }

    /// Light after the grade by `curves`, masks, *Film look* and chroma.
    fn gradedBy(t: *const Tables, curves: []const Curves, f: *const Finish, wide: [3]f32, cover: []const f32, places: Places) [3]f32 {
        var v = t.beforeChroma(curves, f, wide, cover);
        const here = if (curves.ptr == t.curves.ptr) places.normal else places.above;
        if (here) |p| v = f.film_look.one(v, p, places.lane);
        return f.chromaUnder(cover).apply(&f.rings, cover, v);
    }

    /// What glows: light after the colors of the film, and in HDR, for which `above` are the
    /// tables, with what that adds.
    pub fn glowing(t: *const Tables, above: ?[]const Curves, f: *const Finish, camera: [3]f32, cover: []const f32) [3]f32 {
        const wide = f.light(camera);
        const own = above orelse return t.beforeChroma(t.curves, f, wide, cover);
        const s = if (f.shine) |*s| s else return t.beforeChroma(own, f, wide, cover);
        var v = t.beforeChroma(t.curves, f, wide, cover);
        for (&v, s.gains(own[0].apply(wide, t.reach), t.pixel(f, camera, cover, .{}))) |*x, by| x.* *= by;
        return v;
    }

    /// The same without chroma and what depends on the place.
    fn beforeChroma(t: *const Tables, curves: []const Curves, f: *const Finish, wide: [3]f32, cover: []const f32) [3]f32 {
        var done = curves[0].apply(wide, t.reach);
        if (finishes.anyOf(cover)) {
            // Normal light ends at 1, which the tables are for.
            const normal = curves.ptr == t.curves.ptr;
            var plainly = done;
            for (&plainly) |*v| v.* = if (normal) curve_tables.at(&t.tone, @sqrt(std.math.clamp(v.*, 0, 1))) else srgb.toTone(v.*);
            var sum = plainly;
            for (curves[1..][0..cover.len], cover) |*own, k| if (k != 0) {
                for (&sum, plainly, own.apply(wide, t.reach)) |*v, a, b| v.* += k * (b - a);
            };
            const most = srgb.toTone(@exp2(f.hdr_stops));
            for (&done, sum) |*v, x| v.* = if (normal) curve_tables.at(&t.light, std.math.clamp(x, 0, 1)) else srgb.toLight(std.math.clamp(x, 0, most));
        }
        return f.film_look.look(done);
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
                if (top - v.* > far) v.* = top - top * curve_tables.at(table, (top - v.*) / (top * far_off));
            }
        }
        return out;
    }
};
