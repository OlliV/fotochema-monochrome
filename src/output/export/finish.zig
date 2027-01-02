//! Making an exported picture smaller or larger, and sharpening it for where it
//! will be seen.
const std = @import("std");
const parallel = @import("../../core/parallel.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const toLight = srgb.toLight;
const toTone = srgb.toTone;

/// 16-bit grey, sRGB tone curve.
pub const Image = struct {
    w: u32,
    h: u32,
    data: []u16,
};

pub const Resize = enum(c_int) { off, long_edge, short_edge, megapixels, percent };
/// What the sharpening makes up for: pixels on a screen, or ink on paper.
pub const Medium = enum(c_int) { off, screen, matte, glossy };
pub const Strength = enum(c_int) { low, standard, high };

/// No side gets longer than this, which is what JPEG can hold.
const longest = 65500;

/// The size something `w` by `h` is to be. `size` is in pixels, megapixels or
/// percent.
pub fn target(w: u32, h: u32, resize: Resize, size: f32, enlarge: bool) [2]u32 {
    if (resize == .off or !(size > 0)) return .{ w, h };
    const x: f64 = @floatFromInt(w);
    const y: f64 = @floatFromInt(h);
    var k: f64 = switch (resize) {
        .off => 1,
        .long_edge => size / @max(x, y),
        .short_edge => size / @min(x, y),
        .megapixels => @sqrt(size * 1e6 / (x * y)),
        .percent => size / 100,
    };
    if (!enlarge) k = @min(k, 1);
    k = @min(k, @max(1, longest / @max(x, y)), @max(1, @sqrt(500e6 / (x * y))));
    return .{ @intFromFloat(@max(1, @round(x * k))), @intFromFloat(@max(1, @round(y * k))) };
}

/// Where each new row or column comes from, and how much of each.
const Weights = struct {
    first: []usize,
    count: usize,
    values: []f32,

    fn init(arena: std.mem.Allocator, from: usize, to: usize, filter: Filter) !Weights {
        const lobes: f64 = if (filter == .soft) 1 else 3;
        const step = @as(f64, @floatFromInt(from)) / @as(f64, @floatFromInt(to));
        const wide = @max(1, step); // averages when it gets smaller
        const count = @min(from, @as(usize, @intFromFloat(@ceil(2 * lobes * wide))) + 1);
        const w: Weights = .{ .first = try arena.alloc(usize, to), .count = count, .values = try arena.alloc(f32, to * count) };
        for (w.first, 0..) |*first, i| {
            const middle = (@as(f64, @floatFromInt(i)) + 0.5) * step - 0.5;
            first.* = @intFromFloat(std.math.clamp(@ceil(middle - lobes * wide), 0, @as(f64, @floatFromInt(from - count))));
            const row = w.values[i * count ..][0..count];
            var sum: f64 = 0;
            for (row, first.*..) |*v, k| {
                const x = (@as(f64, @floatFromInt(k)) - middle) / wide;
                const value = if (@abs(x) >= lobes) 0 else if (filter == .soft) 1 - @abs(x) else sinc(x) * sinc(x / lobes);
                v.* = @floatCast(value);
                sum += value;
            }
            for (row) |*v| v.* = @floatCast(v.* / sum);
        }
        return w;
    }
    fn sinc(x: f64) f64 {
        if (@abs(x) < 1e-9) return 1;
        return @sin(std.math.pi * x) / (std.math.pi * x);
    }
};

/// Lanczos for pictures. For gain maps one that never overshoots.
const Filter = enum { sharp, soft };

/// Resample to another size (Lanczos). Frees the old pixels and makes the new
/// ones with the same allocator.
pub fn scale(gpa: std.mem.Allocator, image: *Image, size: [2]u32) !void {
    return resample(gpa, image, size, .sharp);
}

/// The same for a part of a gain map: the numbers as they are, rather than as
/// tones, and never beyond those around them.
pub fn scaleMap(gpa: std.mem.Allocator, image: *Image, size: [2]u32) !void {
    return resample(gpa, image, size, .soft);
}

fn resample(gpa: std.mem.Allocator, image: *Image, size: [2]u32, filter: Filter) !void {
    if (size[0] == image.w and size[1] == image.h) return;
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const w: usize = image.w;
    const to_w: usize = size[0];
    const to_h: usize = size[1];
    // With light rather than tones, so that fine patterns keep their brightness.
    const table = try arena.create([65536]f32);
    for (table, 0..) |*v, i| {
        const t = @as(f32, @floatFromInt(i)) / 65535;
        v.* = if (filter == .soft) t else toLight(t);
    }
    const across = try arena.alloc(f32, to_w * image.h);
    const Job = struct {
        in: []const u16,
        table: *const [65536]f32,
        across: []f32,
        out: []u16 = &.{},
        w: usize,
        to_w: usize,
        weights: Weights,
        filter: Filter,
        fn wide(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| {
                const in = j.in[y * j.w ..][0..j.w];
                for (j.across[y * j.to_w ..][0..j.to_w], j.weights.first, 0..) |*o, first, x| {
                    var sum: f32 = 0;
                    for (in[first..][0..j.weights.count], j.weights.values[x * j.weights.count ..][0..j.weights.count]) |v, k| sum += j.table[v] * k;
                    o.* = sum;
                }
            }
        }
        fn high(j: @This(), y0: usize, y1: usize) void {
            var sums: [256]f32 = undefined;
            for (y0..y1) |y| {
                var x0: usize = 0;
                while (x0 < j.to_w) : (x0 += sums.len) {
                    const s = sums[0..@min(sums.len, j.to_w - x0)];
                    @memset(s, 0);
                    for (j.weights.values[y * j.weights.count ..][0..j.weights.count], j.weights.first[y]..) |k, row| {
                        for (s, j.across[row * j.to_w + x0 ..][0..s.len]) |*o, v| o.* += k * v;
                    }
                    for (j.out[y * j.to_w + x0 ..][0..s.len], s) |*o, v| o.* = store(if (j.filter == .soft) v else toTone(std.math.clamp(v, 0, 1)));
                }
            }
        }
    };
    var job: Job = .{ .in = image.data, .table = table, .across = across, .w = w, .to_w = to_w, .weights = try .init(arena, w, to_w, filter), .filter = filter };
    parallel.balanced(image.h, job, Job.wide);
    job.weights = try .init(arena, image.h, to_h, filter);
    job.out = try gpa.alloc(u16, to_w * to_h);
    parallel.balanced(to_h, job, Job.high);
    gpa.free(image.data);
    image.* = .{ .w = size[0], .h = size[1], .data = job.out };
}

fn store(v: f32) u16 {
    return @intFromFloat(std.math.clamp(v, 0, 1) * 65535 + 0.5);
}

/// Sharpen at the size it will be seen. On paper ink spreads, more so on matte,
/// which takes a wider radius and more of it.
pub fn sharpen(gpa: std.mem.Allocator, image: *Image, medium: Medium, strength: Strength) !void {
    const radius: f32, const usual: f32 = switch (medium) {
        .off => return,
        .screen => .{ 0.6, 0.6 },
        .glossy => .{ 0.9, 0.8 },
        .matte => .{ 1.2, 1.0 },
    };
    const amount = usual * @as(f32, switch (strength) {
        .low => 0.5,
        .standard => 1,
        .high => 1.7,
    });
    const reach = 4;
    var kernel: [2 * reach + 1]f32 = undefined;
    var sum: f32 = 0;
    for (&kernel, 0..) |*k, i| {
        const d = @as(f32, @floatFromInt(i)) - reach;
        k.* = @exp(-d * d / (2 * radius * radius));
        sum += k.*;
    }
    for (&kernel) |*k| k.* /= sum;
    const Job = struct {
        in: []const u16,
        out: []u16,
        w: usize,
        h: usize,
        kernel: [2 * reach + 1]f32,
        amount: f32,
        fn run(j: @This(), y0: usize, y1: usize) void {
            const row = std.heap.page_allocator.alloc(f32, j.w) catch return @memcpy(j.out[y0 * j.w .. y1 * j.w], j.in[y0 * j.w .. y1 * j.w]);
            defer std.heap.page_allocator.free(row);
            for (y0..y1) |y| {
                @memset(row, 0);
                for (j.kernel, 0..) |k, i| {
                    const from = @min((y + i) -| reach, j.h - 1);
                    for (row, j.in[from * j.w ..][0..j.w]) |*o, v| o.* += k * @as(f32, @floatFromInt(v));
                }
                for (j.out[y * j.w ..][0..j.w], j.in[y * j.w ..][0..j.w], 0..) |*o, v, x| {
                    var soft: f32 = 0;
                    for (j.kernel, 0..) |k, i| soft += k * row[@min((x + i) -| reach, j.w - 1)];
                    const here: f32 = @floatFromInt(v);
                    // Strong contours are sharp already, and would get halos.
                    const most = 0.12 * 65535;
                    const more = std.math.clamp(j.amount * (here - soft), -most, most);
                    o.* = @intFromFloat(std.math.clamp(here + more, 0, 65535) + 0.5);
                }
            }
        }
    };
    const out = try gpa.alloc(u16, image.data.len);
    parallel.balanced(image.h, Job{ .in = image.data, .out = out, .w = image.w, .h = image.h, .kernel = kernel, .amount = amount }, Job.run);
    gpa.free(image.data);
    image.data = out;
}

test "sizes" {
    const expect = std.testing.expectEqual;
    try expect([2]u32{ 2000, 1500 }, target(8000, 6000, .long_edge, 2000, false));
    try expect([2]u32{ 1500, 2000 }, target(6000, 8000, .long_edge, 2000, false));
    try expect([2]u32{ 2667, 2000 }, target(8000, 6000, .short_edge, 2000, false));
    try expect([2]u32{ 4000, 3000 }, target(8000, 6000, .megapixels, 12, false));
    try expect([2]u32{ 800, 600 }, target(800, 600, .long_edge, 2000, false));
    try expect([2]u32{ 2000, 1500 }, target(800, 600, .long_edge, 2000, true));
    try expect([2]u32{ 400, 300 }, target(800, 600, .percent, 50, false));
    try expect([2]u32{ 800, 600 }, target(800, 600, .off, 50, false));
    try expect([2]u32{ 800, 600 }, target(800, 600, .percent, 0, true));
    try expect([2]u32{ 1, 1 }, target(800, 1, .long_edge, 1, false));
    try std.testing.expect(target(8000, 6000, .percent, 1e9, true)[0] <= 26000);
}

test "resampling keeps tones, and the light of fine patterns" {
    const gpa = std.testing.allocator;
    for ([_][2]u32{ .{ 40, 31 }, .{ 301, 200 } }) |size| {
        var image: Image = .{ .w = 120, .h = 90, .data = try gpa.alloc(u16, 120 * 90) };
        defer gpa.free(image.data);
        @memset(image.data, 30000);
        try scale(gpa, &image, size);
        try std.testing.expectEqual(size[0] * size[1], image.data.len);
        for (image.data) |v| try std.testing.expectApproxEqAbs(30000, @as(f32, @floatFromInt(v)), 2);
    }
    // Black and white lines turn into the grey that gives half the light.
    var image: Image = .{ .w = 120, .h = 90, .data = try gpa.alloc(u16, 120 * 90) };
    defer gpa.free(image.data);
    for (image.data, 0..) |*v, i| v.* = if (i % 2 == 0) 0 else 65535;
    try scale(gpa, &image, .{ 30, 22 });
    try std.testing.expectApproxEqAbs(0.735, @as(f32, @floatFromInt(image.data[11 * 30 + 15])) / 65535, 0.01);
}

test "gain maps never overshoot, and keep their numbers" {
    const gpa = std.testing.allocator;
    for ([_][2]u32{ .{ 17, 20 }, .{ 95, 31 } }) |size| {
        var image: Image = .{ .w = 40, .h = 20, .data = try gpa.alloc(u16, 800) };
        defer gpa.free(image.data);
        for (image.data, 0..) |*v, i| v.* = if (i % 40 < 20) 20000 else 50000;
        try scaleMap(gpa, &image, size);
        for (image.data) |v| try std.testing.expect(v >= 19999 and v <= 50001);
        try std.testing.expectApproxEqAbs(20000, @as(f32, @floatFromInt(image.data[0])), 1);
        try std.testing.expectApproxEqAbs(50000, @as(f32, @floatFromInt(image.data[image.w - 1])), 1);
    }
}

test "output sharpening steepens contours only" {
    const gpa = std.testing.allocator;
    var last: u16 = 20000;
    for ([_]Strength{ .low, .standard, .high }) |strength| {
        var image: Image = .{ .w = 40, .h = 20, .data = try gpa.alloc(u16, 800) };
        defer gpa.free(image.data);
        for (image.data, 0..) |*v, i| v.* = if (i % 40 < 20) 20000 else 30000;
        try sharpen(gpa, &image, .glossy, strength);
        try std.testing.expect(image.data[10 * 40 + 19] < last);
        last = image.data[10 * 40 + 19];
        for ([_]usize{ 0, 3, 36, 39, 799 }) |i| try std.testing.expect(@abs(@as(i32, image.data[i]) - @as(i32, if (i % 40 < 20) 20000 else 30000)) <= 1);
    }
}
