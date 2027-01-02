//! The color wheels, and how strong colors are.
const std = @import("std");
const fwg = @import("../../core/color_science/fwg.zig");
const slices = @import("slices.zig");
const matrices = @import("../../core/color_science/matrix.zig");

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

    pub fn of(w: Wheel) [3]f32 {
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
    pub const half = 0.1;

    /// The strength, as a share of how light a color is, at which the density of a
    /// slice does half of what it says.
    pub const half_dense = 0.12;

    /// Together with what there is for some hues only, which go by the color as it
    /// was before any of this.
    pub fn apply(s: Chroma, rings: *const slices.Rings, cover: []const f32, wide: [3]f32) [3]f32 {
        const sliced = rings.on(cover);
        if (std.meta.eql(s, .{}) and !sliced) return wide;
        var roots = matrices.times(fwg.to_cones, wide);
        for (&roots) |*v| v.* = std.math.cbrt(v.*);
        const lab = matrices.times(fwg.oklab_of_roots, roots);
        const square = lab[1] * lab[1] + lab[2] * lab[2];
        const own = if (sliced) rings.change(cover, std.math.atan2(lab[2], lab[1])) else slices.Change{};
        // Never lets a weaker color overtake a stronger one.
        const by = (1 + s.saturation) * (1 + s.boost / (1 + square / (half * half))) * (1 + own.saturation);
        const turn = std.math.degreesToRadians(s.hue) + own.turn;
        const x = by * @cos(turn);
        const y = by * @sin(turn);
        roots = matrices.times(fwg.roots_of_oklab, .{ lab[0], x * lab[1] - y * lab[2], y * lab[1] + x * lab[2] });
        // Less light of all kinds, by the cube root of it. Greys have none to lose.
        const grey = half_dense * lab[0];
        const dim = @exp2(-own.stops / 3 * square / (square + grey * grey + 1e-12));
        for (&roots) |*v| v.* = fwg.cube(dim * v.*);
        return matrices.times(fwg.of_cones, roots);
    }
};
