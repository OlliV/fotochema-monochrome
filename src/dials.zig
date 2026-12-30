//! What the knobs and rings of the color panel change: the same settings as the
//! sliders in the side panel, within the same limits, which are here for both.
//! See docs/color-panel.md for the whole list.
const std = @import("std");
const Slider = @import("ui.zig").Ui.Slider;
const Dial = @import("color_panel.zig").Dial;
const Edit = @import("document.zig").Edit;
const masks = @import("tools/masks/masks.zig");
const toning = @import("tools/toning.zig");

// ---- the limits

pub const part: Slider = .{ .min = -1, .max = 1, .default = 0, .scale = 100, .decimals = 0, .signed = true };
pub const exposure: Slider = .{ .min = -3, .max = 3, .default = 0, .signed = true };
pub const pivot: Slider = .{ .min = 0.1, .max = 0.9, .default = 0.5, .scale = 100, .decimals = 0, .unit = "%" };
pub const soft_end: Slider = .{ .min = 0, .max = 1, .default = 0.1, .scale = 100, .decimals = 0 };
pub const sharpening: Slider = .{ .min = 0, .max = 1.5, .default = 0, .scale = 100, .decimals = 0 };
pub const amount: Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0 };
pub const hue: Slider = .{ .min = 0, .max = 360, .default = 0, .decimals = 0, .unit = "°", .paint = toning.swatch };

/// Keeps apart what has the same name in the side panel.
pub const mask_salt = 1;
pub const shadow_salt = 3;
pub const highlight_salt = 4;

pub fn salted(s: Slider, salt: u64) Slider {
    var r = s;
    r.salt = salt;
    return r;
}

// ---- which is which

/// Held while turning or pressing.
pub const Shift = enum { none, up, down };

pub const Target = union(enum) {
    slider: struct { name: []const u8, value: *f32, limits: Slider },
    paper_grade,
    toning_amount: *toning.Toning,
    toning_hue: *toning.Toning,
    /// Why nothing happens, for the status bar.
    nothing: []const u8,
};

/// `mask` is the grade of the chosen mask, if that is what is to be changed.
pub fn target(dial: Dial, shift: Shift, e: *Edit, mask: ?*masks.Grade) Target {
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
        .color_boost => plain(shift, "Balance", &e.toning.balance, part),
        .shadows => switch (shift) {
            .none => slider("Shadows", &t.shadows, part),
            .up => slider("Toe", &t.toe, soft_end),
            .down => none,
        },
        .highlights => switch (shift) {
            .none => slider("Highlights", &t.highlights, part),
            .up => slider("Shoulder", &t.shoulder, soft_end),
            .down => none,
        },
        .saturation => if (shift == .none) .{ .toning_amount = &e.toning } else none,
        .hue => if (shift == .none) .{ .toning_hue = &e.toning } else none,
        .lum_mix => plain(shift, "Exposure", &t.exposure, exposure),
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
        .color_boost, .saturation, .hue => .{ .nothing = "Masks have no toning of their own" },
    };
}

const none: Target = .{ .nothing = "Does nothing together with Shift" };

fn slider(name: []const u8, value: *f32, limits: Slider) Target {
    return .{ .slider = .{ .name = name, .value = value, .limits = limits } };
}
fn plain(shift: Shift, name: []const u8, value: *f32, limits: Slider) Target {
    return if (shift == .none) slider(name, value, limits) else none;
}

// ---- toning, which one knob changes for the shadows and the highlights

pub fn turnAmount(t: *toning.Toning, by: f32) void {
    for ([_]*f32{ &t.shadows.amount, &t.highlights.amount }) |v| v.* = std.math.clamp(v.* + by, 0, 1);
}

/// All the way round and on. Without an amount choosing a colour would show nothing.
pub fn turnHue(t: *toning.Toning, by: f32) void {
    for ([_]*f32{ &t.shadows.hue, &t.highlights.hue }) |v| v.* = @mod(v.* + by * 360, 360);
    if (t.isNeutral()) for ([_]*f32{ &t.shadows.amount, &t.highlights.amount }) |v| {
        v.* = 0.25;
    };
}

test target {
    var e: Edit = .{};
    var g: masks.Grade = .{};
    try std.testing.expectEqual(&e.tone.exposure, target(.lum_mix, .none, &e, null).slider.value);
    try std.testing.expectEqual(&g.exposure, target(.lum_mix, .none, &e, &g).slider.value);
    try std.testing.expectEqual(&e.tone.lift, target(.left_ring, .none, &e, null).slider.value);
    try std.testing.expectEqual(&e.presence.texture, target(.mid_detail, .up, &e, null).slider.value);
    try std.testing.expect(target(.pivot, .none, &e, &g) == .nothing);
    // A reset goes to what a picture starts with.
    for (std.enums.values(Dial)) |d| for (std.enums.values(Shift)) |s| switch (target(d, s, &e, null)) {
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
    turnAmount(&t, -1);
    try std.testing.expect(t.isNeutral());
}
