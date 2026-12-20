//! A greyscale ICC profile with the sRGB tone curve, which is how the pipeline
//! encodes its output. The system's own grey profiles use a plain 2.2 gamma,
//! which would shift the deep shadows.
const std = @import("std");

const points = 1024;
const name = "Grey, sRGB tone curve";
const rights = "No copyright, use freely";
const desc_len = std.mem.alignForward(usize, 12 + name.len + 1 + 4 + 4 + 2 + 1 + 67, 4);
const cprt_len = std.mem.alignForward(usize, 8 + rights.len + 1, 4);
const curve_len = 12 + points * 2;
const table = 128 + 4 + 4 * 12;
const total = table + desc_len + cprt_len + 20 + curve_len;

pub const grey_srgb: [total]u8 = build();

fn build() [total]u8 {
    @setEvalBranchQuota(200_000);
    var p: [total]u8 = @splat(0);
    put(&p, 0, u32, total);
    put(&p, 8, u32, 0x02100000); // version 2.1
    p[12..24].* = "mntrGRAYXYZ ".*;
    for ([_]u16{ 2026, 1, 1, 0, 0, 0 }, 0..) |v, i| put(&p, 24 + i * 2, u16, v);
    p[36..40].* = "acsp".*;
    whitePoint(&p, 68);
    put(&p, 128, u32, 4);

    var at: usize = table;
    for ([_]*const [4]u8{ "desc", "cprt", "wtpt", "kTRC" }, [_]usize{ desc_len, cprt_len, 20, curve_len }, 0..) |tag, len, i| {
        p[132 + i * 12 ..][0..4].* = tag.*;
        put(&p, 136 + i * 12, u32, at);
        put(&p, 140 + i * 12, u32, len);
        switch (i) {
            0 => {
                p[at..][0..4].* = "desc".*;
                put(&p, at + 8, u32, name.len + 1);
                p[at + 12 ..][0..name.len].* = name.*;
            },
            1 => {
                p[at..][0..4].* = "text".*;
                p[at + 8 ..][0..rights.len].* = rights.*;
            },
            2 => {
                p[at..][0..4].* = "XYZ ".*;
                whitePoint(&p, at + 8);
            },
            else => {
                p[at..][0..4].* = "curv".*;
                put(&p, at + 8, u32, points);
                for (0..points) |k| {
                    const v = @as(f64, @floatFromInt(k)) / (points - 1);
                    const linear = if (v <= 0.04045) v / 12.92 else @exp(2.4 * @log((v + 0.055) / 1.055));
                    put(&p, at + 12 + k * 2, u16, @intFromFloat(@round(linear * 65535)));
                }
            },
        }
        at += len;
    }
    return p;
}

fn whitePoint(p: *[total]u8, at: usize) void { // D50
    for ([_]u32{ 0xF6D6, 0x10000, 0xD32D }, 0..) |v, i| put(p, at + i * 4, u32, v);
}

fn put(p: *[total]u8, at: usize, comptime T: type, v: T) void {
    std.mem.writeInt(T, p[at..][0..@sizeOf(T)], v, .big);
}
