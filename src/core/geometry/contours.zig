//! Contours in the picture: groups of neighbouring pixels where the light
//! changes in about the same direction. What is made of them is up to those who
//! ask, for the tilt of the camera or the distortion of its lens.
const std = @import("std");
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;

pub const Contours = struct {
    w: usize,
    /// How steeply the light changes at each pixel, in stops,
    strength: []f32,
    /// and which way.
    angle: []f32,
    /// Pixels by strength, the strongest first.
    order: []u32,
    /// Those that change less are left out.
    weakest: f32,
    used: []bool,
    seed: usize = 0,
    region: std.ArrayList(u32) = .empty,

    /// `arena` keeps everything. The picture has to be at least 16 pixels wide
    /// and high.
    pub fn init(arena: std.mem.Allocator, proxy: *const Proxy) !Contours {
        const w = proxy.w;
        const h = proxy.h;
        const n = w * h;
        const logs = try arena.alloc(f32, n);
        for (logs, proxy.data) |*o, v| o.* = @log2(@max(v, 1e-6));
        const strength = try arena.alloc(f32, n);
        const angle = try arena.alloc(f32, n);
        @memset(strength, 0);
        var counts: [256]u32 = @splat(0);
        const top = 2.0;
        for (1..h - 1) |y| for (1..w - 1) |x| {
            const i = y * w + x;
            // Sobel: smoothed along the contour.
            const dx = (logs[i - w + 1] + 2 * logs[i + 1] + logs[i + w + 1] - logs[i - w - 1] - 2 * logs[i - 1] - logs[i + w - 1]) / 4;
            const dy = (logs[i + w - 1] + 2 * logs[i + w] + logs[i + w + 1] - logs[i - w - 1] - 2 * logs[i - w] - logs[i - w + 1]) / 4;
            strength[i] = @sqrt(dx * dx + dy * dy);
            angle[i] = std.math.atan2(dy, dx);
            counts[bucket(strength[i], top)] += 1;
        };
        // The strongest first, as far as they stand out from the rest.
        var starts: [257]u32 = @splat(0);
        for (0..256) |k| starts[k + 1] = starts[k] + counts[255 - k];
        const order = try arena.alloc(u32, starts[256]);
        var at = starts;
        for (1..h - 1) |y| for (1..w - 1) |x| {
            const i = y * w + x;
            const k = 255 - bucket(strength[i], top);
            order[at[k]] = @intCast(i);
            at[k] += 1;
        };
        const used = try arena.alloc(bool, n);
        @memset(used, false);
        return .{ .w = w, .strength = strength, .angle = angle, .order = order, .weakest = @max(0.06, strength[order[order.len / 4]] * 0.8), .used = used };
    }

    /// The pixels of another contour, valid until the next call.
    pub fn next(c: *Contours, arena: std.mem.Allocator) !?[]const u32 {
        const w = c.w;
        const alike = @cos(std.math.degreesToRadians(20.0));
        while (c.seed < c.order.len) {
            const seed = c.order[c.seed];
            if (c.strength[seed] < c.weakest) return null;
            c.seed += 1;
            if (c.used[seed]) continue;
            c.region.clearRetainingCapacity();
            try c.region.append(arena, seed);
            c.used[seed] = true;
            var sx = @cos(c.angle[seed]);
            var sy = @sin(c.angle[seed]);
            var done: usize = 0;
            while (done < c.region.items.len) : (done += 1) {
                const i = c.region.items[done];
                const len = @sqrt(sx * sx + sy * sy);
                for ([_]usize{ i - w - 1, i - w, i - w + 1, i - 1, i + 1, i + w - 1, i + w, i + w + 1 }) |j| {
                    if (c.used[j] or c.strength[j] < c.weakest) continue;
                    const cx = @cos(c.angle[j]);
                    const cy = @sin(c.angle[j]);
                    if ((cx * sx + cy * sy) < alike * len) continue;
                    c.used[j] = true;
                    sx += cx;
                    sy += cy;
                    try c.region.append(arena, @intCast(j));
                }
            }
            return c.region.items;
        }
        return null;
    }
};

fn bucket(v: f32, top: f32) usize {
    return @intFromFloat(std.math.clamp(@sqrt(v / top), 0, 1) * 255);
}

/// The straight line that fits a group of pixels best.
pub const Fit = struct {
    /// Its middle, in pixels,
    x: f32,
    y: f32,
    /// and direction.
    c: f32,
    s: f32,
    /// How far the pixels reach along it, from the middle.
    lo: f32,
    hi: f32,
    /// How far they lie beside it, on average.
    thick: f32,

    pub fn of(region: []const u32, strength: []const f32, w: usize) Fit {
        var sum: f32 = 0;
        var mx: f32 = 0;
        var my: f32 = 0;
        for (region) |i| {
            mx += strength[i] * @as(f32, @floatFromInt(i % w));
            my += strength[i] * @as(f32, @floatFromInt(i / w));
            sum += strength[i];
        }
        mx /= sum;
        my /= sum;
        var xx: f32 = 0;
        var xy: f32 = 0;
        var yy: f32 = 0;
        for (region) |i| {
            const x = @as(f32, @floatFromInt(i % w)) - mx;
            const y = @as(f32, @floatFromInt(i / w)) - my;
            xx += strength[i] * x * x;
            xy += strength[i] * x * y;
            yy += strength[i] * y * y;
        }
        const t = std.math.atan2(2 * xy, xx - yy) / 2;
        const c = @cos(t);
        const s = @sin(t);
        const thick = @sqrt(@max(0, (xx * s * s - 2 * xy * c * s + yy * c * c) / sum));
        var lo: f32 = 0;
        var hi: f32 = 0;
        for (region) |i| {
            const along = (@as(f32, @floatFromInt(i % w)) - mx) * c + (@as(f32, @floatFromInt(i / w)) - my) * s;
            lo = @min(lo, along);
            hi = @max(hi, along);
        }
        return .{ .x = mx, .y = my, .c = c, .s = s, .lo = lo, .hi = hi, .thick = thick };
    }

    pub fn length(f: Fit) f32 {
        return f.hi - f.lo;
    }
};
