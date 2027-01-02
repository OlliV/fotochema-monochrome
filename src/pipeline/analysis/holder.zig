//! Finds the film holder around the picture, and how it is tilted.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const Warp = @import("../../core/geometry/warp.zig").Warp;

/// How far the opening of the holder is turned in the source, in degrees
/// clockwise, going by its edges. Null if too little of it can be seen.
///
/// The edges are out of focus, but blur moves all of an edge alike: where the
/// light has fallen to half still is a straight line, parallel to the metal.
pub fn holderTilt(gpa: std.mem.Allocator, proxy: *const Proxy, warp: Warp) !?f32 {
    const holder = try gpa.alloc(bool, proxy.w * proxy.h);
    defer gpa.free(holder);
    try findHolder(gpa, proxy, holder);
    const points = try gpa.alloc(geo.Vec, @max(proxy.w, proxy.h));
    defer gpa.free(points);

    var edges: [4]Edge = @splat(.{});
    for (&edges, 0..) |*e, side| {
        const n = edgePoints(proxy, holder, side, points);
        const upright = side < 2;
        for (points[0..n]) |*q| {
            const p = warp.undo(q.*);
            q.* = if (upright) .{ .x = p.y, .y = p.x } else p;
        }
        e.* = fitEdge(points[0..n], @floatFromInt((if (upright) proxy.h else proxy.w) * Proxy.factor));
        if (upright) e.tilt = -e.tilt;
    }
    return agreed(edges);
}

/// Where the light has fallen to half at one side of the opening in `holder`,
/// in the source: a point for each row or column that has one. The sides are
/// left and right, then top and bottom.
pub fn edgePoints(proxy: *const Proxy, holder: []const bool, side: usize, points: []geo.Vec) usize {
    const upright = side < 2;
    const across = if (upright) proxy.w else proxy.h;
    const along = if (upright) proxy.h else proxy.w;
    var n: usize = 0;
    for (0..along) |t| {
        const line: Line = .{
            .proxy = proxy,
            .first = (if (upright) t * proxy.w else t) + if (side & 1 == 1) (across - 1) * @as(usize, if (upright) 1 else proxy.w) else 0,
            .step = @as(isize, if (upright) 1 else @intCast(proxy.w)) * @as(isize, if (side & 1 == 1) -1 else 1),
            .len = across,
        };
        const from_border = line.edge(holder) orelse continue;
        const s = if (side & 1 == 1) @as(f32, @floatFromInt(across)) - from_border else from_border;
        points[n] = .{
            .x = (if (upright) s else @as(f32, @floatFromInt(t)) + 0.5) * Proxy.factor,
            .y = (if (upright) @as(f32, @floatFromInt(t)) + 0.5 else s) * Proxy.factor,
        };
        n += 1;
    }
    return n;
}

/// The tilt that most of the edges have.
pub fn agreed(edges: [4]Edge) ?f32 {
    // The opening is a rectangle, so its edges agree. A single one could be
    // anything dark, like a sky that reaches the border.
    var best: Edge = .{};
    for (edges) |a| {
        var sum: f32 = 0;
        var group: Edge = .{};
        var agree: usize = 0;
        if (a.weight > 0) for (edges) |b| if (b.weight > 0 and @abs(a.tilt - b.tilt) < 0.6) {
            sum += b.tilt * b.weight;
            group.weight += b.weight;
            agree += 1;
        };
        group.tilt = sum / @max(1, group.weight);
        if (agree > 1 and group.weight > best.weight) best = group;
    }
    return if (best.weight > 0) best.tilt else null;
}

pub const Edge = struct { tilt: f32 = 0, weight: f32 = 0 };

/// A row or column of the scan, from its border inwards.
const Line = struct {
    proxy: *const Proxy,
    first: usize,
    step: isize,
    len: usize,

    fn index(l: Line, i: usize) usize {
        return @intCast(@as(isize, @intCast(l.first)) + l.step * @as(isize, @intCast(i)));
    }
    fn at(l: Line, i: usize) f32 {
        return l.proxy.data[l.index(i)];
    }

    /// Distance from the border to where the holder ends.
    fn edge(l: Line, holder: []const bool) ?f32 {
        var out: usize = 0;
        while (out < l.len / 2 and holder[l.index(out)]) out += 1;
        if (out < 3 or out == l.len / 2) return null;
        // Half of the light just inside, whatever the film there lets through.
        var top = out;
        for (out..@min(l.len, out + 12)) |i| if (l.at(i) > l.at(top)) {
            top = i;
        };
        const half = l.at(top) / 2;
        var i = top;
        while (i > 0 and l.at(i - 1) >= half) i -= 1;
        if (i == 0) return null;
        const a = l.at(i - 1);
        return @as(f32, @floatFromInt(i)) - 0.5 + (half - a) / @max(1e-9, l.at(i) - a);
    }
};

/// The line most points are on, as long as they are an edge: straight, and a
/// fair part of `length`. Other points may be anywhere, as at round corners or
/// where the film is as dark as the holder.
pub fn fitEdge(points: []const geo.Vec, length: f32) Edge {
    const max_tilt = 15.0;
    const tolerance = 1.0 * Proxy.factor;
    if (points.len < 40) return .{};
    var slope: f32 = 0;
    var offset: f32 = 0;
    var most: usize = 0;
    // Through pairs of points a good way apart.
    const tries = 24;
    for (0..tries - tries / 4) |i| for (i + tries / 4..tries) |j| {
        const a = points[i * (points.len - 1) / (tries - 1)];
        const b = points[j * (points.len - 1) / (tries - 1)];
        if (b.x - a.x < 1) continue;
        const k = (b.y - a.y) / (b.x - a.x);
        const c = a.y - k * a.x;
        var n: usize = 0;
        for (points) |p| if (@abs(p.y - k * p.x - c) < tolerance) {
            n += 1;
        };
        if (n > most) {
            most = n;
            slope = k;
            offset = c;
        }
    };
    // Then the best through all that are near it.
    var count: f32 = 0;
    for (0..4) |_| {
        count = 0;
        var mx: f32 = 0;
        var my: f32 = 0;
        for (points) |p| if (@abs(p.y - slope * p.x - offset) < tolerance) {
            count += 1;
            mx += p.x;
            my += p.y;
        };
        if (count < 2) return .{};
        mx /= count;
        my /= count;
        var xx: f32 = 0;
        var xy: f32 = 0;
        for (points) |p| if (@abs(p.y - slope * p.x - offset) < tolerance) {
            xx += (p.x - mx) * (p.x - mx);
            xy += (p.x - mx) * (p.y - my);
        };
        slope = xy / @max(1, xx);
        offset = my - slope * mx;
    }
    const tilt = std.math.radiansToDegrees(std.math.atan(slope));
    if (count * Proxy.factor < length / 4 or @abs(tilt) > max_tilt) return .{};
    return .{ .tilt = tilt, .weight = count };
}

/// Marks the opaque holder: everything far denser than film that is connected
/// to the edge of the scan. Dense image areas inside the film are not touched.
pub fn findHolder(gpa: std.mem.Allocator, proxy: *const Proxy, mask: []bool) !void {
    const w = proxy.w;
    const h = proxy.h;
    @memset(mask, false);
    const clear = try nth(gpa, proxy.data, proxy.data.len - 1 - proxy.data.len / 200);
    const limit = clear * 0.025; // 1.6 D above base

    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(gpa);
    for (0..h) |y| for (0..w) |x| {
        if (y > 0 and y < h - 1 and x > 0 and x < w - 1) continue;
        const i = y * w + x;
        if (proxy.data[i] < limit and !mask[i]) {
            mask[i] = true;
            try stack.append(gpa, @intCast(i));
        }
    };
    while (stack.pop()) |i| {
        const x = i % w;
        const y = i / w;
        const next = [_]?usize{
            if (x > 0) i - 1 else null,
            if (x < w - 1) i + 1 else null,
            if (y > 0) i - w else null,
            if (y < h - 1) i + w else null,
        };
        for (next) |maybe| if (maybe) |j| {
            if (proxy.data[j] < limit and !mask[j]) {
                mask[j] = true;
                try stack.append(gpa, @intCast(j));
            }
        };
    }
}

/// What would be at `index` if `values` were sorted. Only 0 and -0 may come
/// out the other way round, as they are no different to `<`.
pub fn nth(gpa: std.mem.Allocator, values: []const f32, index: usize) !f32 {
    // Floats are in the same order as these, apart from what isn't a number.
    const key = struct {
        fn of(v: f32) u32 {
            const u: u32 = @bitCast(v);
            return if (u >> 31 != 0) ~u else u | 0x80000000;
        }
    }.of;
    for (values) |v| if (std.math.isNan(v)) {
        // Where those go depends on how they are sorted.
        const sorted = try gpa.dupe(f32, values);
        defer gpa.free(sorted);
        std.mem.sort(f32, sorted, {}, std.sort.asc(f32));
        return sorted[index];
    };
    // The upper half of the key first, then the lower half among those.
    const counts = try gpa.alloc(u32, 1 << 16);
    defer gpa.free(counts);
    @memset(counts, 0);
    for (values) |v| counts[key(v) >> 16] += 1;
    var rest = index;
    var high: u32 = 0;
    while (rest >= counts[high]) : (high += 1) rest -= counts[high];
    @memset(counts, 0);
    for (values) |v| {
        const k = key(v);
        if (k >> 16 == high) counts[k & 0xFFFF] += 1;
    }
    var low: u32 = 0;
    while (rest >= counts[low]) : (low += 1) rest -= counts[low];
    const k = high << 16 | low;
    return @bitCast(if (k >> 31 != 0) k & 0x7FFFFFFF else ~k);
}

pub fn dilate(line: []bool, n: usize, stride: usize, r: usize) void {
    var until: usize = 0; // forward pass
    for (0..n) |i| {
        if (line[i * stride]) until = i + r + 1 else if (i < until) line[i * stride] = true;
        if (i + 1 == n) break;
    }
    // The forward pass also extended runs to the right, so going left we must
    // only start from positions that begin a run.
    var i = n;
    var left: usize = 0;
    while (i > 0) {
        i -= 1;
        if (line[i * stride]) {
            left = r;
        } else if (left > 0) {
            line[i * stride] = true;
            left -= 1;
        }
    }
}

// ---------------------------------------------------------------- tests

test "nth is what sorting finds" {
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(11);
    const r = prng.random();
    for (0..40) |round| {
        const values = try gpa.alloc(f32, 1 + r.uintLessThan(usize, 5000));
        defer gpa.free(values);
        for (values) |*v| v.* = switch (r.uintLessThan(u8, 6)) {
            0 => -r.float(f32) * 10,
            1 => @floatFromInt(r.uintLessThan(u8, 5)), // many the same
            2 => std.math.floatTrueMin(f32) * @as(f32, @floatFromInt(r.uintLessThan(u8, 4))),
            3 => if (round % 3 == 0) std.math.inf(f32) else 1e30,
            else => r.float(f32) * std.math.pow(f32, 10, r.float(f32) * 6 - 3),
        };
        const sorted = try gpa.dupe(f32, values);
        defer gpa.free(sorted);
        std.mem.sort(f32, sorted, {}, std.sort.asc(f32));
        for (0..20) |_| {
            const i = r.uintLessThan(usize, values.len);
            try std.testing.expectEqual(sorted[i], try nth(gpa, values, i));
        }
        try std.testing.expectEqual(sorted[0], try nth(gpa, values, 0));
        try std.testing.expectEqual(sorted[values.len - 1], try nth(gpa, values, values.len - 1));
    }
}

test "dilate grows both ways by the radius" {
    var line: [12]bool = @splat(false);
    line[5] = true;
    dilate(&line, 12, 1, 2);
    for (line, 0..) |v, i| try std.testing.expectEqual(i >= 3 and i <= 7, v);
}

test "the tilt of the holder is found through blur, whatever is on the film" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 3200, 2400);
    defer proxy.deinit(gpa);
    for ([_]f32{ -3.2, -0.4, 0, 1.7, 8 }) |tilt| {
        const r = std.math.degreesToRadians(tilt);
        for (0..proxy.h) |iy| for (0..proxy.w) |ix| {
            const x = @as(f32, @floatFromInt(ix)) + 0.5 - 210;
            const y = @as(f32, @floatFromInt(iy)) + 0.5 - 145;
            const u = @cos(r) * x + @sin(r) * y;
            const v = -@sin(r) * x + @cos(r) * y;
            const inside = @min(130 - @abs(u), 95 - @abs(v));
            const light = std.math.clamp((inside + 6) / 12, 0, 1);
            // Darker to one side, and opaque in places along the top.
            var film: f32 = 0.3 * @exp(-0.01 * (u + 130));
            if (v < -60 and @mod(u, 50) < 15) film = 0.0005;
            proxy.data[iy * proxy.w + ix] = 0.0001 + film * light * light * (3 - 2 * light);
        };
        try std.testing.expectApproxEqAbs(tilt, (try holderTilt(gpa, &proxy, .{})).?, 0.1);
    }
    // One dark edge is not a holder.
    for (proxy.data, 0..) |*v, i| v.* = if (i / proxy.w > 250 - (i % proxy.w) / 200) 0.0001 else 0.2;
    try std.testing.expectEqual(null, try holderTilt(gpa, &proxy, .{}));
    @memset(proxy.data, 0.2);
    try std.testing.expectEqual(null, try holderTilt(gpa, &proxy, .{}));
}
