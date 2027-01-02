//! What was measured in a scan of color film, and moving it by hand.
const std = @import("std");
const film = @import("film.zig");
const Filters = @import("color.zig").Filters;

/// What was measured in a scan of color film. Saved with the edit, so that
/// cropping doesn't change the colors.
pub const Measured = struct {
    /// Without it the scan is shown as it is.
    measured: bool = false,
    /// What makes the scan as light as `film.zig` wants it.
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
    pub const least = 0.1;

    /// The light of both ends in each channel, where 1 is where the sensor is full, or about.
    const Span = struct { thin: [3]f32, dense: [3]f32 };

    pub fn ends(m: *const Measured) Span {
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
