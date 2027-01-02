//! *Film look*, for pictures in color: the colors of a film, bleach bypass, and grain, halation
//! and bloom, each on its own.
//!
//! It comes after the grade and the masks and before *Saturation*, *Hue* and *Color slices*,
//! in linear light in Fotochema Wide Gamut, and before anything is fitted into the space of
//! the screen. Nothing is limited to 0 and 1, so that the picture in HDR goes through the
//! same steps as the normal one. The order is that of light in film: the look and
//! how it is developed, halation, bloom, and grain last.
//!
//! The numbers come from measurements and samples. Once shipped they stay as they are,
//! like those of a preset, or pictures that are already edited would change.
const std = @import("std");
const fwg = @import("../../../core/color_science/fwg.zig");
const srgb = @import("../../../core/color_science/srgb.zig");
const simd = @import("../../../core/simd.zig");
const stocks = @import("stocks.zig");
const Grain = @import("grain.zig").Grain;
const Glow = @import("glow.zig").Glow;
const Stock = stocks.Stock;
const testing = std.testing;

/// What is saved. Nothing does anything as it is here.
pub const Settings = struct {
    stock: stocks.Name = .none,
    /// Of the look only. The others have one each.
    amount: f32 = 1,
    /// 1 as usual. Less leaves silver in the film, until at 0 the bleach is left out: bleach
    /// bypass. With any stock, or none.
    bleach: f32 = 1,
    grain: f32 = 0,
    halation: f32 = 0,
    bloom: f32 = 0,
    /// Both sizes go by the shorter side of the scan, so that they look the same in every file.
    grain_size: f32 = 0.5,
    /// From sand, which has no colors of its own, to colorful.
    grain_style: f32 = 0.5,
    halation_radius: f32 = 0.35,

    /// Without what depends on the place in the picture.
    pub fn onlyColors(s: Settings) Settings {
        return .{ .stock = s.stock, .amount = s.amount, .bleach = s.bleach };
    }

    pub fn glows(s: *const Settings) bool {
        return s.halation > 0 or s.bloom > 0;
    }
};

/// How much light halation moves at white, for each color: red goes furthest through the
/// film and back, and blue hardly gets there.
const halation_most = 0.459;
const halation_colors = [3]f32{ 1.0, 0.4629, -0.2065 };
/// How much light bloom adds in all.
pub const bloom_most = 0.05;
/// How strong grain is at the tone where it is strongest, as a share of the light.
const grain_most = 0.3752;

/// What *Bleach* leaves out, bleach bypass: the silver of a print stays in it, a picture in greys on top of the one in
/// color. `silver_power` is how much more contrast that gives in the shadows. What follows
/// from it keeps black, middle grey and white where they are. `silver_grey` is how much of the
/// color is lost to the greys.
const silver_power = 1.6;
const silver_grey = 0.45;
const silver_half = blk: {
    const grey = 0.18;
    const dark = @exp2(silver_power * @log2(grey));
    break :blk dark * (1 - grey) / (grey - dark);
};

/// What `Finish` does of it.
pub const Effect = struct {
    /// Null if there is none, or its amount is 0.
    stock: ?*const Stock = null,
    amount: f32 = 0,
    bleach_bypass: f32 = 0,
    halation: f32 = 0,
    bloom: f32 = 0,
    grain: f32 = 0,
    size: Grain = .{ .fine = 1, .coarse = 1 },
    /// How wide they blur, in pixels of the scan.
    halation_width: f32 = 1,
    bloom_width: f32 = 1,

    /// For a scan of `w` by `h` pixels.
    pub fn of(s: *const Settings, w: f32, h: f32) Effect {
        const short = @min(w, h);
        const amount = std.math.clamp(s.amount, 0, 1);
        return .{
            .stock = if (amount > 0) stocks.get(s.stock) else null,
            .amount = amount,
            .bleach_bypass = 1 - std.math.clamp(s.bleach, 0, 1),
            .halation = std.math.clamp(s.halation, 0, 1),
            .bloom = std.math.clamp(s.bloom, 0, 1),
            .grain = std.math.clamp(s.grain, 0, 1),
            .size = .of(std.math.clamp(s.grain_size, 0, 1), std.math.clamp(s.grain_style, 0, 1), w, h),
            // 4 pixels in 512, and a quarter of the slider doubles or halves it.
            .halation_width = 0.55 * 4.0 / 512.0 * short * @exp2(4 * (std.math.clamp(s.halation_radius, 0, 1) - 0.35)),
            .bloom_width = 0.306 * 10.0 / 512.0 * short,
        };
    }

    /// Whether it does anything that depends on the place, for which there is `lanes`.
    pub fn isLocal(e: *const Effect) bool {
        return e.glows() or e.grain > 0;
    }
    pub fn glows(e: *const Effect) bool {
        return e.halation > 0 or e.bloom > 0;
    }

    /// The colors of the film, and bleach bypass. Must match `film_look` in shaders.metal.
    pub fn look(e: *const Effect, wide: [3]f32) [3]f32 {
        var out = wide;
        if (e.stock) |s| for (&out, s.apply(wide)) |*v, to| {
            v.* += e.amount * (to - v.*);
        };
        if (e.bleach_bypass > 0) {
            var all: [3]simd.F = undefined;
            for (&all, out) |*v, x| v.* = simd.splat(x);
            for (&out, e.bypassed(all)) |*o, v| o.* = v[0];
        }
        return out;
    }

    /// The same for several pixels.
    pub fn lookLanes(e: *const Effect, wide: [3]simd.F) [3]simd.F {
        var out = wide;
        if (e.stock) |s| for (&out, s.applyLanes(wide)) |*v, to| {
            v.* += simd.splat(e.amount) * (to - v.*);
        };
        return if (e.bleach_bypass > 0) e.bypassed(out) else out;
    }

    /// The silver goes by how light a color is, and dims or lightens all three channels alike.
    /// Above white it does no more than at white, so that HDR goes on in proportion.
    fn bypassed(e: *const Effect, light: [3]simd.F) [3]simd.F {
        const sp = simd.splat;
        const norm = normLanes(light);
        const raised = simd.exp2(sp(silver_power) * simd.log2(@min(norm, sp(1))));
        const by = raised * sp(1 + silver_half) / ((raised + sp(silver_half)) * @min(norm, sp(1)));
        var out: [3]simd.F = undefined;
        for (&out, light) |*o, v| {
            const grey = v + sp(silver_grey) * (norm - v);
            o.* = v + sp(e.bleach_bypass) * (grey * by - v);
        }
        return out;
    }

    /// What a place gives away for halation: more the lighter it is, up to white.
    pub fn given(e: *const Effect, light: [3]f32) [3]f32 {
        var wide: [3]simd.F = undefined;
        for (&wide, light) |*v, x| v.* = simd.splat(x);
        var out: [3]f32 = undefined;
        for (&out, e.givenLanes(wide)) |*o, v| o.* = v[0];
        return out;
    }

    fn givenLanes(e: *const Effect, light: [3]simd.F) [3]simd.F {
        const sp = simd.splat;
        const gate = simd.clamp(normLanes(light), 0, 1);
        const by = sp(e.halation * halation_most) * gate * gate;
        var out: [3]simd.F = undefined;
        for (&out, light, halation_colors) |*o, v, k| o.* = by * sp(k) * v;
        return out;
    }

    /// Halation, bloom and grain. `here` is what `Glow` and `Grain` have for these pixels.
    /// Must match `film_local` in shaders.metal.
    pub fn lanes(e: *const Effect, light: [3]simd.F, here: *const Here) [3]simd.F {
        const sp = simd.splat;
        var out = light;
        if (e.glows()) for (&out, here.glow, e.givenLanes(light)) |*v, glow, own| {
            v.* += glow - own;
        };
        if (e.grain > 0) {
            const norm = normLanes(out);
            const sand = e.size.sand;
            if (sand == 0) {
                const by = sp(e.grain * grain_most) * norm * strengthLanes(&strengths, norm);
                for (&out, here.noise) |*v, noise| v.* += by * noise;
            } else {
                // Like sand it lightens and darkens a color without changing it, is nearly as
                // strong in the shadows as in the midtones, and has more bright specks there
                // than dark ones. The square does that, and keeps the mean.
                const strength = simd.lerp(strengthLanes(&strengths, norm), strengthLanes(&sand_strengths, norm), sp(sand));
                const specks = sp(sand * speck_most) * strengthLanes(&speck_tones, norm);
                const spread = sp(here.spread);
                const even = sp(1) / @sqrt(sp(1) + sp(2) * specks * specks * spread);
                const by = sp(e.grain * grain_most) * strength * even;
                for (&out, here.noise) |*v, noise| {
                    const light_here = norm + sp(sand) * (v.* - norm);
                    v.* += by * light_here * (noise + specks * (noise * noise - spread));
                }
            }
        }
        return out;
    }

    /// The same for one.
    pub fn one(e: *const Effect, light: [3]f32, here: *const Here, lane: usize) [3]f32 {
        var wide: [3]simd.F = undefined;
        var own: Here = .{ .spread = here.spread };
        for (&wide, light) |*v, x| v.* = simd.splat(x);
        for (&own.glow, here.glow) |*v, all| v.* = simd.splat(@as([simd.n]f32, all)[lane]);
        for (&own.noise, here.noise) |*v, all| v.* = simd.splat(@as([simd.n]f32, all)[lane]);
        var out: [3]f32 = undefined;
        for (&out, e.lanes(wide, &own)) |*o, v| o.* = v[0];
        return out;
    }
};

/// What is at the places of several pixels.
pub const Here = struct {
    glow: [3]simd.F = @splat(@splat(0)),
    noise: [3]simd.F = @splat(@splat(0)),
    /// The variance of that, by `Grain.spreadAt`.
    spread: f32 = 1,
};

/// As `fwg.positiveNorm`.
fn normLanes(v: [3]simd.F) simd.F {
    const sp = simd.splat;
    const k = fwg.norm_weights;
    return @max(sp(k[0]) * @max(v[0], sp(0)) + sp(k[1]) * @max(v[1], sp(0)) + sp(k[2]) * @max(v[2], sp(0)), sp(fwg.least_norm));
}

/// How strong grain is at each tone: none in black, most in the midtones, little in white.
const curve_tones = [_]f32{ 0, 0.08, 0.25, 0.45, 0.65, 0.82, 0.93, 1 };
const curve_strengths = [_]f32{ 0, 0.30, 0.85, 1, 0.85, 0.55, 0.28, 0.12 };
/// For grain like sand, and how many bright specks that has.
const sand_curve = [_]f32{ 0, 1.20, 1.55, 1.20, 0.65, 0.24, 0.12, 0.06 };
const speck_curve = [_]f32{ 1, 1, 1, 0.20, 0, 0, 0, 0 };
const speck_most = 0.20;
fn strengthOf(tone: f32) f32 {
    return curveAt(&curve_strengths, tone);
}
fn curveAt(curve: *const [8]f32, tone: f32) f32 {
    for (curve_tones[0 .. curve_tones.len - 1], curve_tones[1..], curve[0 .. curve_tones.len - 1], curve[1..]) |from, to, a, b| {
        if (tone <= to) return a + (b - a) * (tone - from) / (to - from);
    }
    return curve[curve.len - 1];
}

/// The same by the root of the light.
const steps = 2048;
const strengths = tableOf(&curve_strengths);
const sand_strengths = tableOf(&sand_curve);
const speck_tones = tableOf(&speck_curve);
fn tableOf(comptime curve: *const [8]f32) [steps + 1]f32 {
    @setEvalBranchQuota(4_000_000);
    comptime var out: [steps + 1]f32 = undefined;
    comptime for (&out, 0..) |*v, i| {
        const t = @as(f32, @floatFromInt(i)) / steps;
        v.* = curveAt(curve, srgb.toTone(t * t));
    };
    return out;
}
fn strengthLanes(table: []const f32, light: simd.F) simd.F {
    const x = @sqrt(simd.clamp(light, 0, 1)) * simd.splat(steps);
    const i = @min(@as(simd.U, @intFromFloat(x)), @as(simd.U, @splat(steps - 1)));
    const from = simd.gather(f32, table, i);
    return from + (x - @as(simd.F, @floatFromInt(i))) * (simd.gather(f32, table, i + @as(simd.U, @splat(1))) - from);
}

// ---------------------------------------------------------------- tests

test "as it starts it does nothing, and neither does a look without any amount" {
    stocks.setFolder(testing.allocator, testing.io, stocks.for_tests);
    defer stocks.close();
    const wide = [3]f32{ 0.3, -0.1, 2.5 };
    for ([_]Settings{ .{}, .{ .stock = .rich, .amount = 0 } }) |s| {
        const e: Effect = .of(&s, 4000, 3000);
        try testing.expect(e.stock == null and !e.isLocal());
        try testing.expectEqual(wide, e.look(wide));
        try testing.expectEqual(wide, e.one(wide, &.{ .glow = @splat(@splat(1)), .noise = @splat(@splat(1)) }, 0));
    }
    // Half of it is halfway there.
    const full = Effect.of(&.{ .stock = .rich }, 4000, 3000).look(wide);
    for (Effect.of(&.{ .stock = .rich, .amount = 0.5 }, 4000, 3000).look(wide), wide, full) |v, from, to| try testing.expectApproxEqAbs((from + to) / 2, v, 1e-5);
}

test "bleach bypass keeps black, middle grey and white, and mutes colors between deeper shadows and harder lights" {
    const e: Effect = .of(&.{ .bleach = 0 }, 4000, 3000);
    for ([_]f32{ 0, 0.18, 1, 4 }) |grey| for (e.look(@splat(grey))) |v| try testing.expectApproxEqAbs(grey, v, 2e-5);
    try testing.expect(e.look(@splat(0.04))[0] < 0.03);
    try testing.expect(e.look(@splat(0.5))[0] > 0.58);
    // Lighter stays lighter.
    var last: f32 = 0;
    for (1..400) |i| {
        const v = e.look(@splat(@as(f32, @floatFromInt(i)) / 200))[1];
        try testing.expect(v > last);
        last = v;
    }
    const color = [3]f32{ 0.5, 0.2, 0.1 };
    const muted = e.look(color);
    try testing.expect(muted[0] / muted[2] < 3 and muted[0] > muted[1] and muted[1] > muted[2]);
    // In proportion above white, and halfway with half of it.
    const bright = e.look(.{ 2, 1.5, 1.2 });
    for (e.look(.{ 6, 4.5, 3.6 }), bright) |v, w| try testing.expectApproxEqRel(3 * w, v, 1e-5);
    const half = Effect.of(&.{ .bleach = 0.5 }, 4000, 3000).look(color);
    for (half, color, muted) |v, from, to| try testing.expectApproxEqAbs((from + to) / 2, v, 1e-6);
}

test "grain goes by the light: none in black, and in proportion to the slider" {
    const size: Grain = .of(0.5, 0.5, 4000, 3000);
    for ([_]f32{ 0.15, 0.3, 0.6 }) |amount| {
        const e: Effect = .of(&.{ .grain = amount }, 4000, 3000);
        var sum: f64 = 0;
        const side = 400;
        for (0..side) |y| for (0..side / simd.n) |x| {
            const here: Here = .{ .noise = size.lanes(simd.middles(x * simd.n), simd.splat(@as(f32, @floatFromInt(y)) + 0.5), 1) };
            const off = e.lanes(@splat(@splat(0.18)), &here)[1] - simd.splat(0.18);
            sum += @reduce(.Add, off * off);
            for (e.lanes(@splat(@splat(0)), &here)) |v| try testing.expect(@reduce(.Max, @abs(v)) < 1e-9);
        };
        // Middle grey is a tone of 0.461, next to where it is strongest.
        try testing.expectApproxEqRel(amount * grain_most * 0.18 * strengthOf(srgb.toTone(0.18)), @sqrt(sum / (side * side)), 0.04);
    }
}

test "what is below 0 or far above white stays a number" {
    const e: Effect = .of(&.{ .grain = 1, .halation = 1, .bloom = 1 }, 4000, 3000);
    const here: Here = .{ .noise = @splat(@splat(-3)), .glow = @splat(@splat(0.2)) };
    for ([_][3]f32{ .{ -1, -1, -1 }, .{ -0.2, 0.1, 5 }, .{ 200, 200, 200 } }) |v| for (e.one(v, &here, 0)) |x| try testing.expect(std.math.isFinite(x));
}
