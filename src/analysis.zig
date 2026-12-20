//! Scopes and automatic measurements, computed on the CPU from the proxy.
const std = @import("std");
const tone = @import("tone.zig");
const geo = @import("geometry.zig");
const masks = @import("masks.zig");
const Proxy = @import("mono.zig").Proxy;

pub const Scopes = struct {
    pub const wave_w = 512;
    pub const wave_h = 256;
    const columns = wave_w;
    const lines = 400;

    histogram: [256]f32 = @splat(0), // 0..1, normalised for display
    waveform: [wave_w * wave_h]u8 = @splat(0), // row 0 is white
    clipped_black: f32 = 0, // fraction of the picture
    clipped_white: f32 = 0,

    pub fn update(s: *Scopes, proxy: *const Proxy, curves: *const masks.Curves, raster: ?*const masks.Raster, view: geo.View) void {
        const g = view.geometry;
        var bins: [256]u32 = @splat(0);
        var wave: [wave_w * wave_h]u16 = @splat(0);
        const m = view.mapping();
        var total: u32 = 0;
        for (0..lines) |row| for (0..columns) |col| {
            const p = m.apply(.{
                .x = std.math.lerp(g.crop.x0, g.crop.x1, (@as(f32, @floatFromInt(col)) + 0.5) / columns),
                .y = std.math.lerp(g.crop.y0, g.crop.y1, (@as(f32, @floatFromInt(row)) + 0.5) / lines),
            });
            const v = curves.eval(raster, proxy.sample(p.x, p.y) orelse continue, p);
            const level: usize = @intFromFloat(v * 255 + 0.5);
            bins[level] += 1;
            wave[(255 - level) * wave_w + col] += 1;
            total += 1;
        };
        const n: f32 = @floatFromInt(@max(1, total));
        s.clipped_black = @as(f32, @floatFromInt(bins[0])) / n;
        s.clipped_white = @as(f32, @floatFromInt(bins[255])) / n;

        // Scale to the tallest interior bin so that clipping spikes at the ends
        // don't flatten everything else.
        var peak: u32 = 1;
        for (bins[1..255]) |b| peak = @max(peak, b);
        for (&s.histogram, bins) |*h, b| {
            h.* = @min(1, @sqrt(@as(f32, @floatFromInt(b)) / @as(f32, @floatFromInt(peak))));
        }
        for (&s.waveform, wave) |*o, v| {
            o.* = if (v == 0) 0 else @intFromFloat(@min(255, 40 + 46 * @log2(1 + @as(f32, @floatFromInt(v)))));
        }
    }
};

pub const Film = struct {
    base: f32, // log10 transmittance of the clearest film
    range: f32, // density of the densest film above that
    frame: geo.Rect, // the film area in frame space
};

/// Find the film inside its holder and measure its density range, looking only
/// at the current crop.
pub fn measureFilm(gpa: std.mem.Allocator, proxy: *const Proxy, view: geo.View) !?Film {
    const g = view.geometry;
    const w = proxy.w;
    const h = proxy.h;
    const holder = try gpa.alloc(bool, w * h);
    defer gpa.free(holder);
    try findHolder(gpa, proxy, holder);

    const m = view.mapping();
    const nx = 480;
    const ny = 480;
    var cols: [nx]u32 = @splat(0);
    var rows: [ny]u32 = @splat(0);
    const bins = 2048;
    const lo = -6.0;
    var hist: [bins]u32 = @splat(0);
    var count: u32 = 0;
    for (0..ny) |iy| for (0..nx) |ix| {
        const p = m.apply(.{
            .x = std.math.lerp(g.crop.x0, g.crop.x1, (@as(f32, @floatFromInt(ix)) + 0.5) / nx),
            .y = std.math.lerp(g.crop.y0, g.crop.y1, (@as(f32, @floatFromInt(iy)) + 0.5) / ny),
        });
        const i = proxy.index(p.x, p.y) orelse continue;
        if (holder[i]) continue;
        cols[ix] += 1;
        rows[iy] += 1;
        const l = @log10(@max(proxy.data[i], 1e-6));
        hist[@intFromFloat(std.math.clamp((l - lo) / -lo * bins, 0, bins - 1))] += 1;
        count += 1;
    };
    if (count < nx * ny / 100) return null;

    const at = struct {
        fn percentile(b: []const u32, n: u32, q: f32) f32 {
            const target: u32 = @intFromFloat(@as(f32, @floatFromInt(n)) * q);
            var sum: u32 = 0;
            for (b, 0..) |v, i| {
                sum += v;
                if (sum > target) return lo - lo * (@as(f32, @floatFromInt(i)) + 0.5) / bins;
            }
            return 0;
        }
    };
    const clear = at.percentile(&hist, count, 0.998);
    const dense = at.percentile(&hist, count, 0.001);
    const cx = span(&cols);
    const cy = span(&rows);
    return .{
        .base = clear,
        .range = std.math.clamp(clear - dense, 0.3, 3.5),
        .frame = .{
            .x0 = std.math.lerp(g.crop.x0, g.crop.x1, cx[0]),
            .x1 = std.math.lerp(g.crop.x0, g.crop.x1, cx[1]),
            .y0 = std.math.lerp(g.crop.y0, g.crop.y1, cy[0]),
            .y1 = std.math.lerp(g.crop.y0, g.crop.y1, cy[1]),
        },
    };
}

/// First and last position that is (almost) entirely film, as fractions.
fn span(counts: []const u32) [2]f32 {
    var peak: u32 = 0;
    for (counts) |v| peak = @max(peak, v);
    const need = peak - peak / 12;
    var first: usize = 0;
    while (first < counts.len - 1 and counts[first] < need) first += 1;
    var last = counts.len;
    while (last > first + 1 and counts[last - 1] < need) last -= 1;
    const n: f32 = @floatFromInt(counts.len);
    return .{ @as(f32, @floatFromInt(first)) / n, @as(f32, @floatFromInt(last)) / n };
}

/// Marks the opaque holder: everything far denser than film that is connected
/// to the edge of the scan. Dense image areas inside the film are not touched.
fn findHolder(gpa: std.mem.Allocator, proxy: *const Proxy, mask: []bool) !void {
    const w = proxy.w;
    const h = proxy.h;
    @memset(mask, false);
    const sorted = try gpa.dupe(f32, proxy.data);
    defer gpa.free(sorted);
    std.mem.sort(f32, sorted, {}, std.sort.asc(f32));
    const clear = sorted[sorted.len - 1 - sorted.len / 200];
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
    // The holder's edge is out of focus; grow the mask past the blur.
    const grow = 9;
    for (0..h) |y| dilate(mask[y * w ..][0..w], w, 1, grow);
    for (0..w) |x| dilate(mask[x..], h, w, grow);
}

fn dilate(line: []bool, n: usize, stride: usize, r: usize) void {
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

test "dilate grows both ways by the radius" {
    var line: [12]bool = @splat(false);
    line[5] = true;
    dilate(&line, 12, 1, 2);
    for (line, 0..) |v, i| try std.testing.expectEqual(i >= 3 and i <= 7, v);
}

test "film is measured without the holder" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 1600, 1200);
    defer proxy.deinit(gpa);
    for (0..proxy.h) |y| for (0..proxy.w) |x| {
        const inside = x >= 30 and x < 170 and y >= 20 and y < 130;
        // Film from 0.2 (clear) to 0.004 (dense), holder at 0.0001.
        const t = @as(f32, @floatFromInt(x -| 30)) / 139;
        proxy.data[y * proxy.w + x] = if (inside) 0.2 * std.math.pow(f32, 0.02, @min(t, 1)) else 0.0001;
    };
    // A dense spot inside the picture must still count as film.
    for (60..70) |y| for (60..70) |x| {
        proxy.data[y * proxy.w + x] = 0.002;
    };
    const film = (try measureFilm(gpa, &proxy, .{ .geometry = .init(1600, 1200, 0) })).?;
    try std.testing.expectApproxEqAbs(@as(f32, -0.75), film.base, 0.08);
    try std.testing.expectApproxEqAbs(@as(f32, 1.95), film.range, 0.1);
    // Frame coordinates are centred: the film's left edge is at 240 - 800.
    try std.testing.expect(film.frame.x0 > -560 and film.frame.x0 < -460);
    try std.testing.expect(film.frame.y1 < 440 and film.frame.y1 > 340);
}

test "scopes follow the crop and the tone curve" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 800, 800);
    defer proxy.deinit(gpa);
    for (proxy.data, 0..) |*v, i| v.* = if (i % proxy.w < proxy.w / 2) 0.0001 else 0.9;
    var curves: masks.Curves = .{};
    curves.bake(.{ .base = 0, .toe = 0, .shoulder = 0 }, &.{});
    var s: Scopes = .{};
    var g: geo.Geometry = .init(800, 800, 0);
    s.update(&proxy, &curves, null, .{ .geometry = g });
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s.clipped_white, 0.01);
    g.crop.x0 = 0; // the clear half only
    s.update(&proxy, &curves, null, .{ .geometry = g });
    try std.testing.expectEqual(@as(f32, 0), s.clipped_white);
}
