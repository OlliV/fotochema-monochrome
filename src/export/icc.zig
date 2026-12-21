//! ICC profiles with the sRGB tone curve, which is how the pipeline encodes its
//! output: greyscale, and sRGB for toned pictures. The system's own grey
//! profiles use a plain 2.2 gamma, which would shift the deep shadows.
const std = @import("std");

const points = 1024;
const rights = "No copyright, use freely";
const cprt_len = std.mem.alignForward(usize, 8 + rights.len + 1, 4);
const xyz_len = 20;
const curve_len = 12 + points * 2;

const white = [3]u32{ 0xF6D6, 0x10000, 0xD32D }; // D50
// The primaries of sRGB, adapted to that.
const red = [3]u32{ 0x6FA2, 0x38F5, 0x0390 };
const green = [3]u32{ 0x6299, 0xB785, 0x18DA };
const blue = [3]u32{ 0x24A0, 0x0F84, 0xB6CF };

const grey_tags = [_]Tag{ .{ "wtpt", white }, .{ "kTRC", null } };
const rgb_tags = [_]Tag{ .{ "wtpt", white }, .{ "rXYZ", red }, .{ "gXYZ", green }, .{ "bXYZ", blue }, .{ "rTRC", null }, .{ "gTRC", null }, .{ "bTRC", null } };
/// Three numbers, or the tone curve.
const Tag = struct { *const [4]u8, ?[3]u32 };

const grey_name = "Grey, sRGB tone curve";
const rgb_name = "sRGB";

pub const grey_srgb = build("GRAY", grey_name, &grey_tags);
pub const srgb = build("RGB ", rgb_name, &rgb_tags);

fn descLen(name: []const u8) usize {
    return std.mem.alignForward(usize, 12 + name.len + 1 + 4 + 4 + 2 + 1 + 67, 4);
}

fn length(name: []const u8, tags: []const Tag) usize {
    var n = 128 + 4 + (2 + tags.len) * 12 + descLen(name) + cprt_len + curve_len;
    for (tags) |t| n += if (t[1] != null) xyz_len else 0;
    return n;
}

fn build(comptime space: *const [4]u8, comptime name: []const u8, comptime tags: []const Tag) [length(name, tags)]u8 {
    @setEvalBranchQuota(200_000);
    var p: [length(name, tags)]u8 = @splat(0);
    put(&p, 0, u32, p.len);
    put(&p, 8, u32, 0x02100000); // version 2.1
    p[12..16].* = "mntr".*;
    p[16..20].* = space.*;
    p[20..24].* = "XYZ ".*;
    for ([_]u16{ 2026, 1, 1, 0, 0, 0 }, 0..) |v, i| put(&p, 24 + i * 2, u16, v);
    p[36..40].* = "acsp".*;
    for (white, 0..) |v, i| put(&p, 68 + i * 4, u32, v);
    put(&p, 128, u32, 2 + tags.len);

    var at: usize = 128 + 4 + (2 + tags.len) * 12;
    entry(&p, 0, "desc", at, descLen(name));
    p[at..][0..4].* = "desc".*;
    put(&p, at + 8, u32, name.len + 1);
    @memcpy(p[at + 12 ..][0..name.len], name);
    at += descLen(name);

    entry(&p, 1, "cprt", at, cprt_len);
    p[at..][0..4].* = "text".*;
    @memcpy(p[at + 8 ..][0..rights.len], rights);
    at += cprt_len;

    // The curve comes last, and all channels share it.
    const curve = p.len - curve_len;
    for (tags, 2..) |t, i| {
        const xyz = t[1] orelse {
            entry(&p, i, t[0], curve, curve_len);
            continue;
        };
        entry(&p, i, t[0], at, xyz_len);
        p[at..][0..4].* = "XYZ ".*;
        for (xyz, 0..) |v, k| put(&p, at + 8 + k * 4, u32, v);
        at += xyz_len;
    }
    p[curve..][0..4].* = "curv".*;
    put(&p, curve + 8, u32, points);
    for (0..points) |k| {
        const v = @as(f64, @floatFromInt(k)) / (points - 1);
        const linear = if (v <= 0.04045) v / 12.92 else @exp(2.4 * @log((v + 0.055) / 1.055));
        put(&p, curve + 12 + k * 2, u16, @intFromFloat(@round(linear * 65535)));
    }
    return p;
}

fn entry(p: []u8, i: usize, tag: *const [4]u8, at: usize, len: usize) void {
    p[132 + i * 12 ..][0..4].* = tag.*;
    put(p, 136 + i * 12, u32, at);
    put(p, 140 + i * 12, u32, len);
}

fn put(p: []u8, at: usize, comptime T: type, v: T) void {
    std.mem.writeInt(T, p[at..][0..@sizeOf(T)], v, .big);
}

test "tags lie within the profiles" {
    for ([_][]const u8{ &grey_srgb, &srgb }) |p| {
        try std.testing.expectEqual(p.len, std.mem.readInt(u32, p[0..4], .big));
        for (0..std.mem.readInt(u32, p[128..132], .big)) |i| {
            const at = std.mem.readInt(u32, p[136 + i * 12 ..][0..4], .big);
            const len = std.mem.readInt(u32, p[140 + i * 12 ..][0..4], .big);
            try std.testing.expect(at % 4 == 0 and at + len <= p.len);
            const kind = p[at..][0..4];
            try std.testing.expect(std.mem.eql(u8, kind, "curv") == std.mem.endsWith(u8, p[132 + i * 12 ..][0..4], "TRC"));
        }
    }
}
