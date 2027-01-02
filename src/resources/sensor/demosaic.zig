//! From photosites to planes, one or three: picks the method, and gives each what it needs.
//! The methods are in files of their own: `neutral.zig`, `malvar.zig` and `lmmse.zig`.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const every_photosite = @import("neutral.zig");
const malvar = @import("malvar.zig");
const lmmse = @import("lmmse.zig");
const Settings = @import("source.zig").Settings;
const Source = @import("source.zig").Source;

/// How the colors that a photosite didn't measure are found. Pictures keep the way
/// they were edited with.
pub const Demosaic = enum {
    /// See `malvar.zig`, which doesn't follow edges. The only one there was at first.
    linear,
    /// See `lmmse.zig`, which follows edges.
    lmmse,

    /// What new pictures start with.
    pub const newest: Demosaic = .lmmse;
};

/// For one plane, mixed from the colors or not, or for three of them.
pub fn Job(comptime channels: usize) type {
    return struct {
        src: *const Source,
        set: Settings,
        out: [channels][]f16,
        const Planar = @This();

        pub fn neutral(j: Planar, y0: usize, y1: usize) void {
            every_photosite.run(j, y0, y1);
        }

        pub fn colored(j: Planar) void {
            switch (j.set.demosaic) {
                .linear => parallel.rows(j.src.info.height, j, linear),
                .lmmse => parallel.balanced(lmmse.units(j.src.info.height), j, estimated),
            }
        }

        fn linear(j: Planar, y0: usize, y1: usize) void {
            malvar.run(j, y0, y1);
        }

        fn estimated(j: Planar, first: usize, last: usize) void {
            lmmse.run(Balanced.init(j), first, last) catch {
                // Without memory for a single tile.
                j.linear(first * lmmse.unit, @min(j.src.info.height, last * lmmse.unit));
            };
        }

        /// The photosites in white balance, for `lmmse`, which is best at colors
        /// that are nearly grey.
        const Balanced = struct {
            job: Planar,
            gain: [3]f32,
            /// What becomes of each color in the end.
            weight: [3]f32,

            fn init(j: Planar) Balanced {
                const wb = [3]f32{ j.set.wb_r, 1, j.set.wb_b };
                const top = @max(1, wb[0], wb[2]);
                var out: Balanced = .{ .job = j, .gain = undefined, .weight = @splat(top) };
                for (&out.gain, wb) |*g, k| g.* = k * j.src.scale() / top;
                if (channels == 1) for (&out.weight, j.set.mix) |*k, part| {
                    k.* *= part / j.total();
                };
                return out;
            }
            pub inline fn width(b: Balanced) usize {
                return b.job.src.info.width;
            }
            pub inline fn height(b: Balanced) usize {
                return b.job.src.info.height;
            }
            pub inline fn color(b: Balanced, x: usize, y: usize) u8 {
                return b.job.src.color(x, y);
            }
            pub inline fn value(b: Balanced, x: usize, y: usize) f32 {
                return b.job.src.value(x, y) * b.gain[b.job.src.color(x, y)];
            }
            pub inline fn put(b: Balanced, x: usize, y: usize, found: [3]f32) void {
                var rgb = found;
                rgb[b.color(x, y)] = b.value(x, y);
                const i = y * b.width() + x;
                if (channels == 3) {
                    for (b.job.out, rgb, b.weight) |plane, v, k| plane[i] = @floatCast(@max(0, v * k));
                } else b.job.out[0][i] = @floatCast(@max(0, rgb[0] * b.weight[0] + rgb[1] * b.weight[1] + rgb[2] * b.weight[2]));
            }
        };

        /// What the mix is divided by.
        pub fn total(j: Planar) f32 {
            const sum = j.set.mix[0] + j.set.mix[1] + j.set.mix[2];
            return if (@abs(sum) < 0.05) 0.05 else sum;
        }

        /// A scan that has all three at every pixel.
        pub fn scanned(j: Planar, y0: usize, y1: usize) void {
            if (channels != 3) unreachable;
            const s = j.src;
            const w: usize = s.info.width;
            for (j.out, s.info.colors_black, [3]f32{ j.set.wb_r, 1, j.set.wb_b }, 0..) |plane, black, wb, channel| {
                const k = wb / @max(1, s.info.white - black);
                for (y0 * w..y1 * w) |i| {
                    const v: f32 = @floatFromInt(s.info.colors[i * 3 + channel]);
                    plane[i] = @floatCast(@max(0, (v - black) * k));
                }
            }
        }
    };
}
