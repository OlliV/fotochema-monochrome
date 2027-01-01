//! The lens correction belonging to one edit.
const std = @import("std");
const lcp = @import("lcp.zig");
const geo = @import("../frame/geometry.zig");
const Light = @import("original.zig").Light;

/// Text stored inline, so that an edit stays plain data. Saved as a string.
pub fn Text(comptime capacity: usize) type {
    return struct {
        bytes: [capacity]u8 = @splat(0),
        len: u16 = 0,

        const Self = @This();

        pub fn from(s: []const u8) ?Self {
            if (s.len > capacity) return null;
            var t: Self = .{ .len = @intCast(s.len) };
            @memcpy(t.bytes[0..s.len], s);
            return t;
        }
        pub fn slice(t: *const Self) []const u8 {
            return t.bytes[0..t.len];
        }
        pub fn jsonStringify(t: *const Self, writer: anytype) !void {
            try writer.write(t.slice());
        }
        pub fn jsonParse(gpa: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Self {
            return from(try std.json.innerParse([]const u8, gpa, source, options)) orelse error.LengthMismatch;
        }
        pub fn jsonParseFromValue(_: std.mem.Allocator, v: std.json.Value, _: std.json.ParseOptions) !Self {
            if (v != .string) return error.UnexpectedToken;
            return from(v.string) orelse error.LengthMismatch;
        }
    };
}

pub const Settings = struct {
    enabled: bool = false,
    /// The profile file, to resolve it again for another focus distance.
    path: Text(1024) = .{},
    name: Text(160) = .{},
    /// Metres; 0 stands for infinity, which JSON cannot hold.
    distance: f32 = 0,
    /// Strength, 1 = as measured.
    distortion: f32 = 1,
    vignetting: f32 = 1,
    ca: bool = true,
    /// Works with or without a profile.
    manual: Falloff = .{},
    /// From the middle of the sensor to where the axis of the lens met it, in
    /// millimetres and in the directions of the sensor. For cameras on which the
    /// lens can be shifted. Works with or without a profile.
    offset: [2]f32 = .{ 0, 0 },
    /// Diagonal of the sensor in millimetres, which makes sense of the offset.
    /// 0 without one.
    sensor: f32 = 0,
    /// Resolved from the profile. Kept with the edit so that it looks the same
    /// even if the profile is later changed or removed.
    coefficients: lcp.Coefficients = .{},

    /// What happens to the light: vignetting and lateral CA.
    pub fn optics(s: *const Settings) Optics {
        if (!s.enabled) return .{};
        const k = s.coefficients;
        return .{
            .center = k.center,
            .vignette = k.vignette,
            .vignetting = if (k.has_vignette) s.vignetting else 0,
            .ca = k.has_ca and s.ca,
            .red = k.red,
            .blue = k.blue,
        };
    }

    /// What happens to the shape: distortion.
    pub fn warp(s: *const Settings, w: f32, h: f32) geo.Warp {
        if (!s.enabled or s.distortion == 0) return .{};
        var k = s.coefficients.distortion;
        for (&k) |*v| v.* *= s.distortion;
        if (std.mem.allEqual(f32, &k, 0)) return .{};
        const center = s.coefficients.center;
        if (!s.isShifted()) return .fit(w, h, center, k);
        const by = s.shift(w, h);
        // Reaches further out than the profile was made for.
        return .fitIn(.{ .x0 = 0, .y0 = 0, .x1 = w, .y1 = h }, .{ .x = w * center[0] + by[0], .y = h * center[1] + by[1] }, k);
    }

    pub fn isShifted(s: *const Settings) bool {
        return s.sensor > 0 and (s.offset[0] != 0 or s.offset[1] != 0);
    }

    /// The offset in pixels.
    fn shift(s: *const Settings, w: f32, h: f32) [2]f32 {
        if (!s.isShifted()) return .{ 0, 0 };
        const diagonal = std.math.hypot(w, h);
        var out: [2]f32 = undefined;
        for (&out, s.offset) |*o, mm| o.* = std.math.clamp(mm / s.sensor, -1, 1) * diagonal;
        return out;
    }

    /// Where the axis of the lens met the sensor, in source pixels.
    pub fn axis(s: *const Settings, w: f32, h: f32) geo.Vec {
        const center: [2]f32 = if (s.enabled) s.coefficients.center else .{ 0.5, 0.5 };
        const by = s.shift(w, h);
        return .{ .x = w * center[0] + by[0], .y = h * center[1] + by[1] };
    }

    /// Take what happens to the light along with the lens.
    pub fn shiftLight(s: *const Settings, o: *Optics, w: f32, h: f32) void {
        // Without anything to do the centre changes nothing, so don't let it
        // cause a new rendering.
        if (!s.isShifted() or (o.vignetting == 0 and o.manual == 0 and !o.ca)) return;
        o.known = Optics.farthest(o.center, w, h);
        const at = s.axis(w, h);
        o.center = .{ at.x / w, at.y / h };
        o.reach = @max(o.reach, Optics.farthest(o.center, w, h));
    }

    /// Note the size of the sensor, after the offset was set or came from
    /// another picture. Few files say it; then it is taken for full frame.
    pub fn measure(s: *Settings, diagonal: f32) void {
        s.sensor = if (s.offset[0] == 0 and s.offset[1] == 0) 0 else if (diagonal > 0) diagonal else full_frame;
    }
};

pub const full_frame = 43.27;

/// Edge brightness set by hand, for an uneven light panel or a lens without a
/// profile.
pub const Falloff = struct {
    /// Stops of scan light at the corners. Positive always means lighter edges
    /// in the picture, whether the scan is a negative or a positive.
    amount: f32 = 0,
    /// Radius where the effect begins, 1 = the corners.
    midpoint: f32 = 0.2,

    /// Whether the picture looks the same with either.
    pub fn sameLook(a: *const Falloff, b: *const Falloff) bool {
        return a.amount == b.amount and (a.amount == 0 or a.midpoint == b.midpoint);
    }

    pub fn addTo(v: Falloff, o: *Optics, inverted: bool) void {
        const stops = std.math.clamp(v.amount, -2, 2);
        o.manual = if (inverted) -stops else stops;
        // Without an amount the midpoint changes nothing, so don't let it
        // cause a new rendering.
        o.midpoint = if (stops == 0) 0 else std.math.clamp(v.midpoint, 0, 0.9);
    }
};

pub const Optics = struct {
    center: [2]f32 = .{ 0.5, 0.5 },
    vignette: [3]f32 = @splat(0),
    vignetting: f32 = 0, // strength
    manual: f32 = 0, // stops at the corners
    midpoint: f32 = 0,
    ca: bool = false,
    red: [4]f32 = .{ 1, 0, 0, 0 },
    blue: [4]f32 = .{ 1, 0, 0, 0 },
    /// Squared radius up to which there is something to correct...
    reach: f32 = 1.5,
    /// ...and up to which the profile knows the lens. A shifted one shows more
    /// of its picture, where the polynomials mean nothing: it is corrected there
    /// like at the edge of what is known.
    known: f32 = 1e6,
    /// Of the lens that exposed the film.
    film: Light = .{},

    /// The squared radius of the corner farthest from a centre.
    fn farthest(center: [2]f32, w: f32, h: f32) f32 {
        const x = w * (0.5 + @abs(center[0] - 0.5));
        const y = h * (0.5 + @abs(center[1] - 0.5));
        return 4 * (x * x + y * y) / (w * w + h * h);
    }

    /// Gain that undoes light falloff; `r2` is the squared radius relative to
    /// the half diagonal.
    pub inline fn gain(o: *const Optics, r2: f32) f32 {
        const a = o.vignette;
        const p2 = @min(r2, o.known);
        // The polynomial is only meaningful inside the calibrated circle.
        const brightness = @max(0.1, 1 + p2 * (a[0] + p2 * (a[1] + p2 * a[2])));
        const profile = @max(0, 1 + (1 / brightness - 1) * o.vignetting);
        if (o.manual == 0) return profile;
        const t = std.math.clamp((@sqrt(r2) - o.midpoint) / (1 - o.midpoint), 0, 1);
        return profile * @exp2(o.manual * t * t);
    }

    pub inline fn channelScale(k: [4]f32, r2: f32) f32 {
        return k[0] * (1 + r2 * (k[1] + r2 * (k[2] + r2 * k[3])));
    }
};

test "falloff is undone, and strength 0 changes nothing" {
    const o: Optics = .{ .vignette = .{ -0.5, 0, 0 }, .vignetting = 1 };
    try std.testing.expectApproxEqAbs(@as(f32, 1), o.gain(0), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 2), o.gain(1), 1e-6);
    const off: Optics = .{};
    try std.testing.expectEqual(@as(f32, 1), off.gain(1));
}

test "manual vignetting lightens the picture's edges either way round" {
    const v: Falloff = .{ .amount = 1, .midpoint = 0.5 };
    var negative: Optics = .{};
    v.addTo(&negative, true);
    var positive: Optics = .{};
    v.addTo(&positive, false);
    // Less light through a negative is a lighter picture.
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), negative.gain(1), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 2), positive.gain(1), 1e-6);
    try std.testing.expectEqual(@as(f32, 1), positive.gain(0.25)); // up to the midpoint
    // It comes on top of a profile.
    positive.vignette = .{ -0.5, 0, 0 };
    positive.vignetting = 1;
    try std.testing.expectApproxEqAbs(@as(f32, 4), positive.gain(1), 1e-6);
}

test "a shifted lens is corrected around where it was" {
    const t = std.testing;
    // 1 mm is 100 pixels.
    var s: Settings = .{ .enabled = true, .offset = .{ 5, -10 } };
    s.coefficients = .{ .distortion = .{ -0.05, 0, 0 }, .vignette = .{ -0.5, 0, 0 }, .has_vignette = true };
    var plain = s;
    plain.offset = .{ 0, 0 };
    s.measure(50);
    plain.measure(50);
    try t.expectEqual(@as(f32, 0), plain.sensor);
    const w = 4000;
    const h = 3000;
    const m = s.warp(w, h);
    const there = m.apply(.{ .x = 2500, .y = 500 });
    try t.expectApproxEqAbs(@as(f32, 2500), m.center.x, 0.01);
    try t.expectApproxEqAbs(@as(f32, 500), m.center.y, 0.01);
    // Nothing moves there, but for the fill.
    try t.expectApproxEqAbs(m.middle.x + 500 * m.fill, there.x, 1);
    // The light goes with it, and nothing is made up beyond what is known.
    var o = s.optics();
    s.shiftLight(&o, w, h);
    try t.expectApproxEqAbs(@as(f32, 0.625), o.center[0], 1e-5);
    try t.expectApproxEqAbs(@as(f32, 1) / 6.0, o.center[1], 1e-5);
    try t.expectApproxEqAbs(@as(f32, 2), o.reach, 1e-3); // (2500, 2500) of 2500
    try t.expectApproxEqAbs(o.gain(1), o.gain(2), 1e-5);
    // Without a profile, by hand.
    s.enabled = false;
    o = s.optics();
    s.shiftLight(&o, w, h);
    try t.expectEqual(Optics{}, o);
    s.manual.amount = 1;
    s.manual.addTo(&o, false);
    s.shiftLight(&o, w, h);
    try t.expectApproxEqAbs(@as(f32, 0.625), o.center[0], 1e-5);
    // Without an offset it is what it always was.
    o = plain.optics();
    plain.shiftLight(&o, w, h);
    try t.expectEqual(plain.optics(), o);
    try t.expectEqual(geo.Warp.fit(w, h, .{ 0.5, 0.5 }, .{ -0.05, 0, 0 }), plain.warp(w, h));
    // Full frame unless the file says otherwise.
    s.measure(0);
    try t.expectEqual(@as(f32, full_frame), s.sensor);
}

test "settings survive JSON" {
    const gpa = std.testing.allocator;
    var s: Settings = .{ .enabled = true, .path = Text(1024).from("/a \"b\"/c.lcp").?, .name = Text(160).from("Phocus (CF 120) f8").? };
    s.coefficients.red[2] = 0.25;
    const bytes = try std.json.Stringify.valueAlloc(gpa, s, .{});
    defer gpa.free(bytes);
    const back = try std.json.parseFromSlice(Settings, gpa, bytes, .{});
    defer back.deinit();
    try std.testing.expectEqual(s, back.value);
}
