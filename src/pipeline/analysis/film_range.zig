//! The film base, the range and levels, measured on the CPU from the proxy.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const holders = @import("holder.zig");
const View = @import("../../core/geometry/warp.zig").View;

pub const Film = struct {
    base: f32, // log10 transmittance of the clearest film
    range: f32, // density of the densest film above that
    dense: f32, // log10 transmittance of the densest film, as measured
    /// log10 transmittance of the deep shadows and the bright highlights of
    /// the picture: the clearest and the densest hundredth of the film.
    shadow: f32,
    highlight: f32,
    frame: geo.Rect, // the film area in frame space
};

/// Find the film inside its holder and measure its density range, looking only
/// at the current crop.
pub fn measureFilm(gpa: std.mem.Allocator, proxy: *const Proxy, view: View) !?Film {
    const g = view.geometry;
    const w = proxy.w;
    const h = proxy.h;
    const holder = try gpa.alloc(bool, w * h);
    defer gpa.free(holder);
    try holders.findHolder(gpa, proxy, holder);
    // The holder's edge is out of focus; grow the mask past the blur.
    const grow = 9;
    for (0..h) |y| holders.dilate(holder[y * w ..][0..w], w, 1, grow);
    for (0..w) |x| holders.dilate(holder[x..], h, w, grow);

    const m = view.mapping();
    const nx = 480;
    const ny = 480;
    var cols: [nx]u32 = @splat(0);
    var rows: [ny]u32 = @splat(0);
    const bins = 2048;
    const lo = -6.0;
    var hist: [bins]u32 = @splat(0);
    var count: u32 = 0;
    // What was seen where, for the edges; not a number outside the film.
    const seen = try gpa.create([nx * ny]f32);
    defer gpa.destroy(seen);
    @memset(seen, std.math.nan(f32));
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
        seen[iy * nx + ix] = l;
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
    // Where the film runs off the scan, the shadow of the holder can still
    // reach in, too faint to be taken for it.
    var cx = span(&cols);
    var cy = span(&rows);
    trimShade(nx, ny, seen, true, &cx, @abs(g.crop.width()) / nx);
    trimShade(nx, ny, seen, false, &cy, @abs(g.crop.height()) / ny);
    return .{
        .base = clear,
        .range = std.math.clamp(clear - dense, 0.3, 3.5),
        .dense = dense,
        .shadow = at.percentile(&hist, count, 0.99),
        .highlight = at.percentile(&hist, count, 0.01),
        .frame = .{
            .x0 = std.math.lerp(g.crop.x0, g.crop.x1, cx[0]),
            .x1 = std.math.lerp(g.crop.x0, g.crop.x1, cx[1]),
            .y0 = std.math.lerp(g.crop.y0, g.crop.y1, cy[0]),
            .y1 = std.math.lerp(g.crop.y0, g.crop.y1, cy[1]),
        },
    };
}

/// The light (log10) of the brightest part of a photo inside the crop, but for
/// a few specks. All of the crop counts: there is no holder to look for, and
/// what is dark is part of the picture.
pub fn brightest(gpa: std.mem.Allocator, proxy: *const Proxy, view: View) !?f32 {
    const n = 480;
    const g = view.geometry;
    const m = view.mapping();
    const light = try gpa.alloc(f32, n * n);
    defer gpa.free(light);
    var count: usize = 0;
    for (0..n) |iy| for (0..n) |ix| {
        const p = m.apply(.{
            .x = std.math.lerp(g.crop.x0, g.crop.x1, (@as(f32, @floatFromInt(ix)) + 0.5) / n),
            .y = std.math.lerp(g.crop.y0, g.crop.y1, (@as(f32, @floatFromInt(iy)) + 0.5) / n),
        });
        light[count] = proxy.data[proxy.index(p.x, p.y) orelse continue];
        count += 1;
    };
    if (count == 0) return null;
    const top = try holders.nth(gpa, light[0..count], count - 1 - count / 500);
    return if (top > 1e-6) @log10(top) else null;
}

/// Move the ends of a `span` of the columns of `seen`, or of its rows, inwards
/// past lines that are denser all along than those a little further in. The
/// edge of a holder that is out of focus shades the film like that; a picture
/// seldom does, and vignetting is far more gradual. `step` is how far apart
/// the lines are, in pixels of the scan.
fn trimShade(comptime nx: usize, comptime ny: usize, seen: *const [nx * ny]f32, columns: bool, ends: *[2]f32, step: f32) void {
    const lines = if (columns) nx else ny;
    const n: f32 = @floatFromInt(lines);
    // Compared with lines about this many pixels of the proxy further in.
    const apart = 6 * Proxy.factor;
    const k: usize = @intFromFloat(std.math.clamp(@round(apart / @max(step, 1e-3)), 1, 16));
    const most = lines * 3 / 100; // the shade is narrow; this is the picture
    var first: usize = @intFromFloat(@round(ends[0] * n));
    var last: usize = @intFromFloat(@round(ends[1] * n));
    for (0..most) |_| {
        if (last < first + 4 * k or !shaded(nx, ny, seen, columns, first, first + k)) break;
        first += 1;
    }
    for (0..most) |_| {
        if (last < first + 4 * k or !shaded(nx, ny, seen, columns, last - 1, last - 1 - k)) break;
        last -= 1;
    }
    ends.* = .{ @as(f32, @floatFromInt(first)) / n, @as(f32, @floatFromInt(last)) / n };
}

/// Whether line `edge` is clearly denser than line `inner` along most of it.
fn shaded(comptime nx: usize, comptime ny: usize, seen: *const [nx * ny]f32, columns: bool, edge: usize, inner: usize) bool {
    const along = if (columns) ny else nx;
    var darker: [@max(nx, ny)]f32 = undefined;
    var count: usize = 0;
    for (0..along) |t| {
        const a = seen[if (columns) t * nx + edge else edge * nx + t];
        const b = seen[if (columns) t * nx + inner else inner * nx + t];
        if (std.math.isNan(a) or std.math.isNan(b)) continue;
        darker[count] = b - a;
        count += 1;
    }
    if (count < along / 4) return false;
    std.mem.sort(f32, darker[0..count], {}, std.sort.asc(f32));
    return darker[count / 2] > 0.08; // in density, over a few pixels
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

// ---------------------------------------------------------------- tests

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

test "the brightest part of a photo counts all that is dark" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 1600, 1200);
    defer proxy.deinit(gpa);
    // A lamp at night, which is 0.1% of the picture, and a wall that is lit.
    for (0..proxy.h) |y| for (0..proxy.w) |x| {
        proxy.data[y * proxy.w + x] = if (x >= 100 and x < 106 and y >= 70 and y < 75) 0.8 else if (x >= 80 and x < 110 and y >= 60 and y < 80) 0.1 else 0.0001;
    };
    const view: View = .{ .geometry = .init(1600, 1200, 0) };
    try std.testing.expectApproxEqAbs(@as(f32, -1), (try brightest(gpa, &proxy, view)).?, 1e-4);
    @memset(proxy.data, 0);
    try std.testing.expectEqual(null, try brightest(gpa, &proxy, view));
}

test "the faint shade of a holder off the scan is left out of the film" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 1600, 1200);
    defer proxy.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(3);
    const r = prng.random();
    for (0..proxy.h) |y| for (0..proxy.w) |x| {
        // The film runs off the right of the scan, where the holder's blurred
        // edge darkens the last few pixels by far less than the holder.
        const inside = x >= 30 and y >= 20 and y < 130;
        const shade: f32 = if (x >= 195) 0.1 * @as(f32, @floatFromInt(x - 194)) else 0;
        const picture = 0.05 + 0.1 * r.float(f32);
        proxy.data[y * proxy.w + x] = if (inside) picture * std.math.pow(f32, 10, -shade) else 0.0001;
    };
    const film = (try measureFilm(gpa, &proxy, .{ .geometry = .init(1600, 1200, 0) })).?;
    // The shade starts at 195 * 8 - 800, faintest there; the scan ends at 800.
    try std.testing.expect(film.frame.x1 < 770 and film.frame.x1 > 740);
    // The other side is where the holder ends, grown by 9 pixels of the proxy.
    try std.testing.expectApproxEqAbs(@as(f32, 39 * 8 - 800), film.frame.x0, 8);
}
