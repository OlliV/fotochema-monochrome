//! What the knobs and rings of the color panel change: the same settings as the
//! sliders in the side panel, within the same limits, which are here for both.
//! See docs/color-panel.md for the whole list.
const std = @import("std");
const Slider = @import("../../ui/ui.zig").Ui.Slider;
const Dial = @import("color_panel.zig").Dial;
const Edit = @import("../../document/edits/edit.zig").Edit;
const Medium = @import("../../document/edits/edit.zig").Medium;
const modes = @import("../../document/modes.zig");
const color = @import("../../pipeline/color/color.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const toning = @import("../../pipeline/monochrome/toning.zig");
const geo = @import("../../core/geometry/geometry.zig");
const Wheel = @import("../../pipeline/color/wheels.zig").Wheel;

// ---- the limits

pub const part: Slider = .{ .min = -1, .max = 1, .default = 0, .scale = 100, .decimals = 0, .signed = true };
/// Of *Lift*, *Gamma* and *Gain* in color, together and for each color.
pub const wheel: Slider = .{ .min = -2, .max = 2, .default = 0, .scale = 100, .decimals = 0, .signed = true };
pub const exposure: Slider = .{ .min = -3, .max = 3, .default = 0, .signed = true };
pub const pivot: Slider = .{ .min = 0.1, .max = 0.9, .default = 0.5, .scale = 100, .decimals = 0, .unit = "%" };
pub const soft_end: Slider = .{ .min = 0, .max = 1, .default = 0.1, .scale = 100, .decimals = 0 };
/// Of *Toe* and *Shoulder*, which start elsewhere in color.
pub fn softEnd(medium: Medium) Slider {
    var out = soft_end;
    if (modes.of(medium).channels == .three) out.default = color.soft_end;
    return out;
}
/// How far all hues turn, in color.
pub const hue_shift: Slider = .{ .min = -180, .max = 180, .default = 0, .decimals = 0, .signed = true, .unit = "°" };
/// In color, in place of *Shoulder*.
pub const roll_off: Slider = .{ .min = 0, .max = 1, .default = 0.5, .scale = 100, .decimals = 0 };
pub const sharpening: Slider = .{ .min = 0, .max = 1.5, .default = 0, .scale = 100, .decimals = 0 };
pub const amount: Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0 };
pub const blending: Slider = .{ .min = 0, .max = 1, .default = 0.5, .scale = 100, .decimals = 0 };
pub const midtone_blending: Slider = .{ .min = 0, .max = 1, .default = 1, .scale = 100, .decimals = 0 };
pub const hue: Slider = .{ .min = 0, .max = 360, .default = 0, .decimals = 0, .unit = "°" };

/// Of the color head for film, in hundredths of density. The value is how far
/// it is from what was measured.
pub fn filter(measured: f32) Slider {
    return .{ .min = -measured, .max = color.Filters.most - measured, .default = 0, .zero = measured, .decimals = 0 };
}

/// Of the film base, which is `-base`.
pub fn density(initial_base: f32) Slider {
    return .{ .min = 0, .max = 3, .default = -initial_base, .unit = " D" };
}
/// The same of color film, where light of one color can be above white.
pub fn densityOfColors(initial: f32) Slider {
    return .{ .min = -0.5, .max = 3, .default = initial, .unit = " D" };
}
pub fn range(initial: f32) Slider {
    return .{ .min = 0.1, .max = 3.5, .default = initial, .unit = " D" };
}

/// Of the frame.
pub const straighten: Slider = .{ .min = -geo.Geometry.most_angle, .max = geo.Geometry.most_angle, .default = 0, .signed = true, .unit = "°" };
pub const punch: Slider = .{ .min = 1, .max = geo.Geometry.most_punch, .default = 1, .unit = "×" };
pub const tilt: Slider = .{ .min = -geo.Perspective.most, .max = geo.Perspective.most, .default = 0, .decimals = 1, .signed = true, .unit = "°" };

/// Keeps apart what has the same name in the side panel.
pub const mask_salt = 1;
/// For the first of the color slices, and for the first of those of masks; the others follow.
pub const slice_salt = 10;
pub const mask_slice_salt = 20;

pub fn salted(s: Slider, salt: u64) Slider {
    var r = s;
    r.salt = salt;
    return r;
}

// ---- which is which

/// Held while turning or pressing.
pub const Shift = enum { none, up, down };

pub const Value = struct {
    name: []const u8,
    value: *f32,
    limits: Slider,
    /// How far the panel moves it in the time others go from end to end, if
    /// it has to be set more finely.
    span: ?f32 = null,

    pub fn reach(v: Value) f32 {
        return v.span orelse v.limits.max - v.limits.min;
    }
};

pub const Target = union(enum) {
    slider: Value,
    /// Kept as a tone, but shown as density, which goes the other way.
    film_base: Value,
    paper_grade,
    toning_amount: *toning.Toning,
    toning_hue: *toning.Toning,
    tints: struct { of: *toning.Toning, part: Part },
    /// Of the grade in color. The name is that of its ring.
    wheel: struct { name: []const u8, of: *Wheel, most: f32 = wheel.max },
    /// Why nothing happens, for the status bar.
    nothing: []const u8,
};

/// Which tints a ball changes. `both` are the shadows and the highlights, which
/// color all of the picture alike without the midtones.
pub const Part = enum {
    shadows,
    midtones,
    highlights,
    both,

    pub fn has(p: Part, one: Part) bool {
        return p == one or p == .both and one != .midtones;
    }
};

/// The tint of one part.
pub fn tintOf(t: *toning.Toning, one: Part) *toning.Tint {
    return switch (one) {
        .shadows => &t.shadows,
        .midtones => &t.midtones,
        .highlights => &t.highlights,
        .both => unreachable,
    };
}
pub const parts = [_]Part{ .shadows, .midtones, .highlights };

/// `mask` is the grade of the chosen mask, if that is what is to be changed.
/// `offset` is the untouched picture, if the rings are for its film base,
/// range and exposure.
pub fn target(dial: Dial, shift: Shift, e: *Edit, mask: ?*masks.Grade, offset: ?*const Edit) Target {
    const mode = modes.of(e.medium);
    if (mode.channels == .three) if (mask) |g| return ofMaskInColor(dial, shift, g, offset != null);
    if (mode.light == .filters) switch (dial) {
        .y_lift => return plain(shift, "Cyan", &e.filtration.cyan, filter(e.colors.filters.cyan)),
        .y_gamma => return plain(shift, "Magenta", &e.filtration.magenta, filter(e.colors.filters.magenta)),
        .y_gain => return plain(shift, "Yellow", &e.filtration.yellow, filter(e.colors.filters.yellow)),
        else => {},
    };
    // What these change can't be seen there.
    if (mode.channels == .three) switch (dial) {
        .left_ball, .middle_ball, .right_ball => {
            if (offset != null) return .{ .nothing = "Does nothing together with Offset" };
            if (shift != .none) return none;
            const w = &e.wheels;
            return .{ .wheel = switch (dial) {
                .left_ball => .{ .name = "Lift", .of = &w.lift },
                .middle_ball => .{ .name = "Gamma", .of = &w.gamma },
                else => .{ .name = "Gain", .of = &w.gain },
            } };
        },
        // As fast as in monochrome, though it goes further.
        .y_lift => return ofWheel(shift, "Lift", &e.tone.lift, 0),
        .y_gamma => return ofWheel(shift, "Gamma", &e.tone.gamma, 0),
        .y_gain => return ofWheel(shift, "Gain", &e.tone.gain, 0),
        .left_ring => if (offset == null) return ofWheel(shift, "Lift", &e.tone.lift, 0) else if (mode.film) return .{ .nothing = no_base },
        .middle_ring => if (offset == null) return ofWheel(shift, "Gamma", &e.tone.gamma, 0) else if (mode.film) return .{ .nothing = no_base },
        .right_ring => if (offset == null) return ofWheel(shift, "Gain", &e.tone.gain, 0),
        .color_boost => return plain(shift, "Color boost", &e.chroma.boost, part),
        .saturation => return plain(shift, "Saturation", &e.chroma.saturation, part),
        .highlights => if (shift == .up) return slider("Roll-off", &e.roll_off, roll_off),
        .hue => return plain(shift, "Hue shift", &e.chroma.hue, hue_shift),
        .contrast => if (shift == .up) return .{ .nothing = "Color paper has no grades" },
        else => {},
    };
    if (offset) |initial| if (ofOffset(dial, e, mask, initial)) |found| return if (shift == .none) found else none;
    if (mask) |g| return ofMask(dial, shift, g);
    const t = &e.tone;
    return switch (dial) {
        .y_lift, .left_ring => plain(shift, "Lift", &t.lift, part),
        .y_gamma, .middle_ring => plain(shift, "Gamma", &t.gamma, part),
        .y_gain, .right_ring => plain(shift, "Gain", &t.gain, part),
        .contrast => switch (shift) {
            .none => slider("Contrast", &t.contrast, part),
            .up => .paper_grade,
            .down => none,
        },
        .pivot => plain(shift, "Pivot", &t.pivot, pivot),
        .mid_detail => switch (shift) {
            .none => slider("Clarity", &e.presence.clarity, part),
            .up => slider("Texture", &e.presence.texture, part),
            .down => slider("Sharpening", &e.detail.sharpen, sharpening),
        },
        .color_boost => switch (shift) {
            .none => slider("Balance", &e.toning.balance, part),
            .up => slider("Blending", &e.toning.blending, blending),
            .down => if (e.toning.mode == .tritone)
                slider("Mid blending", &e.toning.midtone_blending, midtone_blending)
            else
                .{ .nothing = "Only Tritone has a tint for the midtones" },
        },
        .shadows => switch (shift) {
            .none => slider("Shadows", &t.shadows, part),
            .up => slider("Toe", &t.toe, softEnd(e.medium)),
            .down => none,
        },
        .highlights => switch (shift) {
            .none => slider("Highlights", &t.highlights, part),
            .up => slider("Shoulder", &t.shoulder, softEnd(e.medium)),
            .down => none,
        },
        .saturation => if (shift == .none) .{ .toning_amount = &e.toning } else none,
        .hue => if (shift == .none) .{ .toning_hue = &e.toning } else none,
        .lum_mix => plain(shift, "Exposure", &t.exposure, exposure),
        .left_ball => tints(shift, &e.toning, .shadows),
        .middle_ball => tints(shift, &e.toning, if (e.toning.mode == .tritone) .midtones else .both),
        .right_ball => tints(shift, &e.toning, .highlights),
    };
}

/// Null where it is as always.
fn ofOffset(dial: Dial, e: *Edit, mask: ?*masks.Grade, initial: *const Edit) ?Target {
    const t = &e.tone;
    if (mask) |g| return switch (dial) {
        .left_ring => .{ .nothing = "Masks have no film base of their own" },
        .middle_ring => .{ .nothing = "Masks have no range of their own" },
        .right_ring => slider("Exposure", &g.exposure, salted(exposure, mask_salt)),
        else => null,
    };
    return switch (dial) {
        .left_ring => .{ .film_base = .{ .name = if (t.invert) "Film base" else "White point", .value = &t.base, .limits = density(initial.tone.base), .span = 1 } },
        .middle_ring => if (t.invert) .{ .slider = .{ .name = "Range", .value = &t.range, .limits = range(initial.tone.range), .span = 1.2 } } else .{ .nothing = "Only negatives have a range" },
        .right_ring => slider("Exposure", &t.exposure, exposure),
        .left_ball, .middle_ball => .{ .nothing = "Does nothing together with Offset" },
        .right_ball => tints(.none, &e.toning, .both),
        else => null,
    };
}

fn ofMask(dial: Dial, shift: Shift, g: *masks.Grade) Target {
    const p = salted(part, mask_salt);
    return switch (dial) {
        .y_lift, .left_ring => plain(shift, "Lift", &g.lift, p),
        .y_gamma, .middle_ring => plain(shift, "Gamma", &g.gamma, p),
        .y_gain, .right_ring => plain(shift, "Gain", &g.gain, p),
        .contrast => switch (shift) {
            .none => slider("Contrast", &g.contrast, p),
            .up => .paper_grade,
            .down => none,
        },
        .mid_detail => switch (shift) {
            .none => slider("Clarity", &g.clarity, p),
            .up => slider("Texture", &g.texture, p),
            .down => slider("Sharpness", &g.sharpen, p),
        },
        .shadows => if (shift == .up) .{ .nothing = "Masks have no toe of their own" } else plain(shift, "Shadows", &g.shadows, p),
        .highlights => if (shift == .up) .{ .nothing = "Masks have no shoulder of their own" } else plain(shift, "Highlights", &g.highlights, p),
        .lum_mix => plain(shift, "Exposure", &g.exposure, salted(exposure, mask_salt)),
        .pivot => .{ .nothing = "Masks have no pivot of their own" },
        .color_boost, .saturation, .hue, .left_ball, .middle_ball, .right_ball => .{ .nothing = "Masks have no toning of their own" },
    };
}

/// The Y knobs too, as a mask has no filters of its own.
fn ofMaskInColor(dial: Dial, shift: Shift, g: *masks.Grade, offset: bool) Target {
    if (offset) switch (dial) {
        .left_ring => return .{ .nothing = "Masks have no film base of their own" },
        .middle_ring => return .{ .nothing = "Masks have no range of their own" },
        .right_ring => return plain(shift, "Exposure", &g.exposure, salted(exposure, mask_salt)),
        .left_ball, .middle_ball, .right_ball => return .{ .nothing = "Does nothing together with Offset" },
        else => {},
    };
    const p = salted(part, mask_salt);
    return switch (dial) {
        .y_lift, .left_ring => ofWheel(shift, "Lift", &g.lift, mask_salt),
        .y_gamma, .middle_ring => ofWheel(shift, "Gamma", &g.gamma, mask_salt),
        .y_gain, .right_ring => ofWheel(shift, "Gain", &g.gain, mask_salt),
        .left_ball => if (shift == .none) .{ .wheel = .{ .name = "Lift", .of = &g.wheels.lift } } else none,
        .middle_ball => if (shift == .none) .{ .wheel = .{ .name = "Gamma", .of = &g.wheels.gamma } } else none,
        .right_ball => if (shift == .none) .{ .wheel = .{ .name = "Gain", .of = &g.wheels.gain } } else none,
        .color_boost => plain(shift, "Color boost", &g.chroma.boost, p),
        .saturation => plain(shift, "Saturation", &g.chroma.saturation, p),
        .contrast => if (shift == .up) .{ .nothing = "Color paper has no grades" } else plain(shift, "Contrast", &g.contrast, p),
        .highlights => if (shift == .up) .{ .nothing = "Masks have no roll-off of their own" } else plain(shift, "Highlights", &g.highlights, p),
        .hue => plain(shift, "Hue shift", &g.chroma.hue, salted(hue_shift, mask_salt)),
        .shadows, .lum_mix, .pivot, .mid_detail => ofMask(dial, shift, g),
    };
}

const no_base = "Color film has a base and a range for each color";
const none: Target = .{ .nothing = "Does nothing together with Shift" };

fn slider(name: []const u8, value: *f32, limits: Slider) Target {
    return .{ .slider = .{ .name = name, .value = value, .limits = limits } };
}
fn ofWheel(shift: Shift, name: []const u8, value: *f32, salt: u64) Target {
    return if (shift == .none) .{ .slider = .{ .name = name, .value = value, .limits = salted(wheel, salt), .span = part.max - part.min } } else none;
}
fn plain(shift: Shift, name: []const u8, value: *f32, limits: Slider) Target {
    return if (shift == .none) slider(name, value, limits) else none;
}

fn tints(shift: Shift, t: *toning.Toning, which: Part) Target {
    return if (shift == .none) .{ .tints = .{ .of = t, .part = which } } else none;
}

// ---- toning, which one knob changes for all of the picture

/// Pushes tints towards a color, `by` to the right and away from the user.
/// The colors lie as on a vectorscope and the wheels in Resolve: red up and a
/// little to the left, yellow left, green down left, blue right. That is Oklab
/// turned by 90 degrees, give or take 35.
pub fn push(t: *toning.Toning, which: Part, by: [2]f32) void {
    for (parts) |p| if (which.has(p)) pushTint(tintOf(t, p), by);
}

/// Where a tint is on its wheel, to the right and away from the user.
pub fn place(t: toning.Tint) [2]f32 {
    const h = std.math.degreesToRadians(t.hue);
    return .{ -t.amount * @sin(h), t.amount * @cos(h) };
}

pub fn pushTint(t: *toning.Tint, by: [2]f32) void {
    const p = place(t.*);
    const a = p[1] + by[1];
    const b = -(p[0] + by[0]);
    const n = @sqrt(a * a + b * b);
    t.amount = @min(n, 1);
    if (n > 1e-4) t.hue = @mod(std.math.radiansToDegrees(std.math.atan2(b, a)), 360) + 0.0; // never -0
}

test push {
    var t: toning.Toning = .{};
    // Left is yellow, however the hue stood while there was no color.
    push(&t, .shadows, .{ -0.3, 0 });
    try std.testing.expectApproxEqAbs(90, t.shadows.hue, 0.01);
    try std.testing.expectApproxEqAbs(0.3, t.shadows.amount, 1e-4);
    try std.testing.expectEqual(0, t.highlights.amount);
    // Straight across the middle to blue, and no further than the edge.
    push(&t, .shadows, .{ 0.5, 0 });
    try std.testing.expectApproxEqAbs(270, t.shadows.hue, 0.01);
    try std.testing.expectApproxEqAbs(0.2, t.shadows.amount, 1e-4);
    push(&t, .shadows, .{ 5, 0 });
    try std.testing.expectEqual(1, t.shadows.amount);
    push(&t, .both, .{ 0, 0.4 });
    try std.testing.expectApproxEqAbs(0, t.highlights.hue, 0.01);
    try std.testing.expect(t.shadows.hue > 270);
    try std.testing.expectEqual(0, t.midtones.amount);
    push(&t, .midtones, .{ 0.2, 0 });
    try std.testing.expectApproxEqAbs(270, t.midtones.hue, 0.01);
    try std.testing.expectApproxEqAbs(0.4, t.highlights.amount, 1e-4);
}

/// Of the midtones only if they have a tint already, as it comes on top.
pub fn turnAmount(t: *toning.Toning, by: f32) void {
    if (t.hasMidtones()) t.midtones.amount = std.math.clamp(t.midtones.amount + by, 0, 1);
    for ([_]*f32{ &t.shadows.amount, &t.highlights.amount }) |v| v.* = std.math.clamp(v.* + by, 0, 1);
}

/// All the way round and on. Without an amount choosing a color would show nothing.
pub fn turnHue(t: *toning.Toning, by: f32) void {
    for (parts) |p| if (p != .midtones or t.mode == .tritone) {
        const v = &tintOf(t, p).hue;
        v.* = @mod(v.* + by * 360, 360);
    };
    if (t.isNeutral()) for ([_]*f32{ &t.shadows.amount, &t.highlights.amount }) |v| {
        v.* = 0.25;
    };
}

// ---- the shape of a mask, in pixels of the scan

const Vec = @FieldType(masks.Radial, "center");
const smallest = 8;

/// A gradient between two points is `k` times as long, and stays in its place.
fn stretched(l: masks.Linear, k: f32) masks.Linear {
    const m: Vec = .{ .x = (l.from.x + l.to.x) / 2, .y = (l.from.y + l.to.y) / 2 };
    const h: Vec = .{ .x = (l.to.x - l.from.x) / 2 * k, .y = (l.to.y - l.from.y) / 2 * k };
    return .{ .from = .{ .x = m.x - h.x, .y = m.y - h.y }, .to = .{ .x = m.x + h.x, .y = m.y + h.y } };
}

/// `k`, as far as something of this length can be that much longer.
fn within(k: f32, now: f32, most: f32) f32 {
    const n = @max(now, 1e-3);
    return std.math.clamp(k, @min(1, smallest / n), @max(1, most / n));
}

pub fn resize(s: *masks.Shape, k: f32, most: f32) void {
    switch (s.*) {
        .radial => |*r| {
            const size = masks.length(r.axis);
            const f = if (k < 1) within(k, @min(size, r.other), most) else within(k, @max(size, r.other), most);
            r.axis = .{ .x = r.axis.x * f, .y = r.axis.y * f };
            r.other *= f;
        },
        .linear => |l| s.* = .{ .linear = stretched(l, within(k, masks.length(masks.sub(l.to, l.from)), most)) },
        .brush, .found => {},
    }
}

/// `wide` times as wide and `high` times as high. `across` is what is level on
/// the screen; the axis that is closer to it counts as the width.
pub fn proportion(s: *masks.Shape, across: Vec, wide: f32, high: f32, most: f32) void {
    const r = if (s.* == .radial) &s.radial else return;
    const level = isLevel(r.*, across);
    const f = within(if (level) wide else high, masks.length(r.axis), most);
    r.axis = .{ .x = r.axis.x * f, .y = r.axis.y * f };
    r.other *= within(if (level) high else wide, r.other, most);
}

pub fn isLevel(r: masks.Radial, across: Vec) bool {
    return @abs(masks.dot(r.axis, across)) >= @abs(masks.dot(r.second(), across));
}

/// Round its own middle, from x to y.
pub fn rotate(s: *masks.Shape, angle: f32) void {
    switch (s.*) {
        .radial => |*r| r.axis = rotated(r.axis, angle),
        .linear => |*l| {
            const m: Vec = .{ .x = (l.from.x + l.to.x) / 2, .y = (l.from.y + l.to.y) / 2 };
            const h = rotated(masks.sub(l.to, m), angle);
            l.* = .{ .from = .{ .x = m.x - h.x, .y = m.y - h.y }, .to = .{ .x = m.x + h.x, .y = m.y + h.y } };
        },
        .brush, .found => {},
    }
}

fn rotated(v: Vec, angle: f32) Vec {
    const co = @cos(angle);
    const si = @sin(angle);
    return .{ .x = v.x * co - v.y * si, .y = v.x * si + v.y * co };
}

pub fn move(s: *masks.Shape, by: Vec) void {
    switch (s.*) {
        .radial => |*r| r.center = .{ .x = r.center.x + by.x, .y = r.center.y + by.y },
        .linear => |*l| for ([_]*Vec{ &l.from, &l.to }) |p| {
            p.* = .{ .x = p.x + by.x, .y = p.y + by.y };
        },
        .brush, .found => {},
    }
}

test "shaping masks" {
    var s: masks.Shape = .{ .radial = .{ .center = .{ .x = 100, .y = 100 }, .axis = .{ .x = 50, .y = 0 }, .other = 20 } };
    resize(&s, 2, 1000);
    try std.testing.expectApproxEqAbs(100, s.radial.axis.x, 0.01);
    try std.testing.expectApproxEqAbs(40, s.radial.other, 0.01);
    // Neither too large nor too small, and in proportion.
    resize(&s, 100, 1000);
    try std.testing.expectApproxEqAbs(1000, s.radial.axis.x, 0.1);
    resize(&s, 0.0001, 1000);
    try std.testing.expectApproxEqAbs(smallest, s.radial.other, 0.01);
    try std.testing.expectApproxEqAbs(smallest * 2.5, s.radial.axis.x, 0.01);
    // The width stays the width once it was turned upright.
    const across: Vec = .{ .x = 1, .y = 0 };
    rotate(&s, std.math.pi / 2.0);
    try std.testing.expectApproxEqAbs(smallest * 2.5, s.radial.axis.y, 0.01);
    proportion(&s, across, 3, 1, 1000);
    try std.testing.expectApproxEqAbs(smallest * 3, s.radial.other, 0.01);
    try std.testing.expectApproxEqAbs(smallest * 2.5, s.radial.axis.y, 0.01);

    var l: masks.Shape = .{ .linear = .{ .from = .{ .x = 0, .y = 0 }, .to = .{ .x = 0, .y = 100 } } };
    resize(&l, 0.5, 1000);
    try std.testing.expectApproxEqAbs(25, l.linear.from.y, 0.01);
    try std.testing.expectApproxEqAbs(75, l.linear.to.y, 0.01);
    rotate(&l, std.math.pi);
    try std.testing.expectApproxEqAbs(75, l.linear.from.y, 0.01);
    move(&l, .{ .x = 5, .y = -5 });
    try std.testing.expectApproxEqAbs(70, l.linear.from.y, 0.01);
    try std.testing.expectApproxEqAbs(5, l.linear.to.x, 0.01);
}

test "the three knobs on the left are the filters for color film" {
    var e: Edit = .{ .medium = .color_film };
    const dialled = [_]struct { Dial, *f32 }{ .{ .y_lift, &e.filtration.cyan }, .{ .y_gamma, &e.filtration.magenta }, .{ .y_gain, &e.filtration.yellow } };
    for (dialled) |d| {
        // Also with OFFSET, which is for the rings.
        for ([_]?*const Edit{ null, &e }) |offset| {
            const found = target(d[0], .none, &e, null, offset).slider;
            try std.testing.expectEqual(d[1], found.value);
            try std.testing.expectEqual(d[1].*, found.limits.default);
        }
        try std.testing.expect(target(d[0], .up, &e, null, null) == .nothing);
    }
    // The rings still have the grade.
    try std.testing.expectEqual(&e.tone.lift, target(.left_ring, .none, &e, null, null).slider.value);
    try std.testing.expectEqual(0, target(.shadows, .up, &e, null, null).slider.limits.default);
    try std.testing.expectEqual(&e.chroma.hue, target(.hue, .none, &e, null, null).slider.value);
    try std.testing.expectEqual(&e.presence.clarity, target(.mid_detail, .none, &e, null, null).slider.value);
    try std.testing.expectEqual(&e.detail.sharpen, target(.mid_detail, .down, &e, null, null).slider.value);
    for ([_]Dial{ .left_ring, .middle_ring }) |d| try std.testing.expect(target(d, .none, &e, null, &e) == .nothing);
    try std.testing.expect(target(.contrast, .up, &e, null, null) == .nothing);
    try std.testing.expectEqual(&e.chroma.saturation, target(.saturation, .none, &e, null, null).slider.value);
    try std.testing.expectEqual(&e.chroma.boost, target(.color_boost, .none, &e, null, null).slider.value);
    for ([_]Dial{ .left_ring, .middle_ring, .right_ring }) |d| {
        const found = target(d, .none, &e, null, null).slider;
        try std.testing.expectEqual(2, found.reach());
        try std.testing.expectEqual(2, found.limits.max);
    }
    try std.testing.expectEqual(&e.roll_off, target(.highlights, .up, &e, null, null).slider.value);
    // The balls have the color of what their rings have the level of.
    try std.testing.expectEqual(&e.wheels.gamma, target(.middle_ball, .none, &e, null, null).wheel.of);
    try std.testing.expect(target(.middle_ball, .none, &e, null, &e) == .nothing);
    e.medium = .color_digital;
    try std.testing.expectEqual(&e.tone.lift, target(.y_lift, .none, &e, null, null).slider.value);
    try std.testing.expect(target(.left_ring, .none, &e, null, &e) == .film_base);
}

test "in color the panel grades the chosen mask, and nothing of the picture" {
    var e: Edit = .{ .medium = .color_film };
    var g: masks.Grade = .{};
    try std.testing.expectEqual(&g.wheels.gain, target(.right_ball, .none, &e, &g, null).wheel.of);
    try std.testing.expectEqual(&g.lift, target(.y_lift, .none, &e, &g, null).slider.value);
    try std.testing.expectEqual(&g.exposure, target(.right_ring, .none, &e, &g, &e).slider.value);
    try std.testing.expectEqual(&g.chroma.saturation, target(.saturation, .none, &e, &g, null).slider.value);
    try std.testing.expectEqual(&g.chroma.hue, target(.hue, .none, &e, &g, null).slider.value);
    const first = @intFromPtr(&g);
    for (std.enums.values(Dial)) |d| for (std.enums.values(Shift)) |s| for ([_]?*const Edit{ null, &e }) |offset| {
        const at = switch (target(d, s, &e, &g, offset)) {
            .slider => |v| @intFromPtr(v.value),
            .wheel => |w| @intFromPtr(w.of),
            .nothing => continue,
            else => return error.OfThePicture,
        };
        try std.testing.expect(at >= first and at < first + @sizeOf(masks.Grade));
    };
}

test "the rings with OFFSET" {
    var e: Edit = .{};
    var initial: Edit = .{};
    initial.tone.base = -0.6;
    var g: masks.Grade = .{};
    const base = target(.left_ring, .none, &e, null, &initial).film_base;
    try std.testing.expectApproxEqAbs(0.6, base.limits.default, 1e-6);
    try std.testing.expectEqual(&e.tone.exposure, target(.right_ring, .none, &e, null, &initial).slider.value);
    try std.testing.expectEqual(&g.exposure, target(.right_ring, .none, &e, &g, &initial).slider.value);
    try std.testing.expect(target(.left_ring, .none, &e, &g, &initial) == .nothing);
    // The knobs stay as they are.
    try std.testing.expectEqual(&e.tone.lift, target(.y_lift, .none, &e, null, &initial).slider.value);
    e.tone.invert = false;
    try std.testing.expect(target(.middle_ring, .none, &e, null, &initial) == .nothing);
}

test target {
    var e: Edit = .{};
    var g: masks.Grade = .{};
    try std.testing.expectEqual(&e.tone.exposure, target(.lum_mix, .none, &e, null, null).slider.value);
    try std.testing.expectEqual(&g.exposure, target(.lum_mix, .none, &e, &g, null).slider.value);
    try std.testing.expectEqual(&e.tone.lift, target(.left_ring, .none, &e, null, null).slider.value);
    try std.testing.expectEqual(&e.presence.texture, target(.mid_detail, .up, &e, null, null).slider.value);
    try std.testing.expect(target(.pivot, .none, &e, &g, null) == .nothing);
    try std.testing.expectEqual(&e.toning.blending, target(.color_boost, .up, &e, null, null).slider.value);
    try std.testing.expect(target(.color_boost, .down, &e, null, null) == .nothing);
    e.toning.mode = .tritone;
    try std.testing.expectEqual(&e.toning.midtone_blending, target(.color_boost, .down, &e, null, null).slider.value);
    // A reset goes to what a picture starts with.
    for (std.enums.values(Dial)) |d| for (std.enums.values(Shift)) |s| switch (target(d, s, &e, null, null)) {
        .slider => |v| try std.testing.expectEqual(v.value.*, v.limits.default),
        else => {},
    };
}

test turnHue {
    var t: toning.Toning = .{};
    turnHue(&t, 0.05);
    try std.testing.expectApproxEqAbs(8, t.shadows.hue, 0.01);
    try std.testing.expectApproxEqAbs(93, t.highlights.hue, 0.01);
    try std.testing.expectEqual(0.25, t.shadows.amount);
    turnAmount(&t, 0.1);
    try std.testing.expectEqual(0, t.midtones.amount);
    t.midtones.amount = 0.2;
    turnAmount(&t, 0.1);
    try std.testing.expectEqual(0.2, t.midtones.amount); // out of use
    t.mode = .tritone;
    turnAmount(&t, 0.1);
    try std.testing.expectApproxEqAbs(0.3, t.midtones.amount, 1e-5);
    turnAmount(&t, -1);
    try std.testing.expect(t.isNeutral());
}
