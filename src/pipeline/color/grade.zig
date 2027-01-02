//! The grade of one channel: lift, gamma, gain and contrast in FWG Log, and *Roll-off*.
const std = @import("std");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const grading = @import("../tone/tone.zig");

/// Lift, gamma and gain as Resolve has them, measured in version 21.2.2: lift
/// leaves 1 where it is, gain leaves 0, and gamma both. There, 0, 0 and 1 do
/// nothing. Low lift and high gain together would send white to infinity, so there
/// is an end to that.
pub fn levelled(lift: f32, gamma: f32, gain: f32, x: f32) f32 {
    const out = (x * (1 - lift) + lift) * gain / @max(0.2, 1 + lift * (gain - 1));
    if (out <= 0) return out;
    return std.math.pow(f32, out, if (gamma > 0) 1 / (1 + gamma) else 1 - gamma);
}

/// The grade of one channel, from tone to tone. Lift, gamma, gain and contrast
/// work in FWG Log, where a stop is as much in the shadows as in the lights,
/// with black at 0 and the white of the paper at 1. The rest shapes the finished
/// tones, as in monochrome.
pub fn graded(p: grading.Params, ends: Ends, in: f32) f32 {
    const touched = p.lift != 0 or p.gamma != 0 or p.gain != 0 or p.contrast != 0;
    if (!touched and !ends.white.bends()) return grading.shape(p, in);
    var x = fwg.toLog(srgb.toLight(in)) / paper;
    if (touched) x = balanced(p, ends.lift, x);
    return grading.shape(p, srgb.toTone(fwg.fromLog(ends.white.apply(x) * paper)));
}

pub const paper = fwg.toLog(1);

/// The part of `graded` in FWG Log.
pub fn balanced(p: grading.Params, end: RollOff, in: f32) f32 {
    // At 1 all is white, and beyond that light and dark would change places.
    const x = levelled(@min(1, end.apply(p.lift * 0.5)), p.gamma, 1 + p.gain * 0.2, in);
    const pivot = fwg.toLog(srgb.toLight(p.pivot)) / paper;
    return pivot + (x - pivot) * @exp2(p.contrast * 1.5);
}

/// What *Roll-off* does to a picture.
pub const Ends = struct {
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
pub const RollOff = struct {
    knee: f32 = 1,
    /// How fast it bends, 0 for not at all.
    bend: f32 = 0,

    /// How far below white the knee is at most.
    const longest = 0.36;

    /// `top` is where the brightest white has gone, and `amount` 0..1.
    pub fn of(top: f32, amount: f32) RollOff {
        if (!(top > 1) or amount <= 0) return .{};
        return .between(1 - longest * @min(1, amount), top, 1);
    }

    /// For lift itself. White stays where it is, but black would come up to it
    /// until all is white. So lift slows down, beyond 100 on the slider if
    /// `amount` is half or more, and some of the picture is always left.
    pub fn ofLift(amount: f32) RollOff {
        if (amount <= 0) return .{};
        // 2 is all of a wheel and of one of its colors together.
        return .between(@max(0.5, 1 - amount), 2, 1 - 0.3 * @min(1, amount));
    }

    /// Takes `from` to `to`, and leaves what is below `knee`.
    pub fn between(knee: f32, from: f32, to: f32) RollOff {
        const far = from - knee;
        return .{ .knee = knee, .bend = (far / (to - knee) - 1) / far };
    }

    pub fn bends(r: RollOff) bool {
        return r.bend > 0;
    }

    pub fn apply(r: RollOff, x: f32) f32 {
        const over = x - r.knee;
        return if (over <= 0 or r.bend <= 0) x else r.knee + over / (1 + r.bend * over);
    }
};
