//! Scopes and automatic measurements, computed on the CPU from the proxy.
const std = @import("std");
const tone = @import("tone.zig");
const geo = @import("tools/frame/geometry.zig");
const Placed = @import("tools/lens/original.zig").Film;
const masks = @import("tools/masks/masks.zig");
const Layers = @import("tools/detail.zig").Layers;
const Proxy = @import("mono.zig").Proxy;
const Vignette = @import("tools/vignette.zig").Vignette;

pub const Scopes = struct {
    pub const wave_w = 512;
    pub const wave_h = 256;
    const columns = wave_w;
    const lines = 400;

    histogram: [256]f32 = @splat(0), // 0..1, normalised for display
    waveform: [wave_w * wave_h]u8 = @splat(0), // row 0 is white
    share: [256]f32 = @splat(0), // fraction of the picture with each tone
    clipped_black: f32 = 0, // fraction of the picture; in color, by the brightest channel
    clipped_white: f32 = 0,

    /// Of what is inside `area`, in the frame. In color, `colors` are the finished
    /// tones that `proxy` is how light they are.
    pub fn update(s: *Scopes, proxy: *const Proxy, curves: *const masks.Curves, raster: ?*const masks.Raster, layers: ?*const Layers, view: geo.View, area: geo.Rect, vignette: Vignette, colors: ?*const [3]Proxy) void {
        const edges = vignette.over(view.geometry.crop);
        var bins: [256]u32 = @splat(0);
        var wave: [wave_w * wave_h]u16 = @splat(0);
        const m = view.mapping();
        var total: u32 = 0;
        var ends: [2]u32 = @splat(0);
        for (0..lines) |row| for (0..columns) |col| {
            const at: geo.Vec = .{
                .x = std.math.lerp(area.x0, area.x1, (@as(f32, @floatFromInt(col)) + 0.5) / columns),
                .y = std.math.lerp(area.y0, area.y1, (@as(f32, @floatFromInt(row)) + 0.5) / lines),
            };
            const p = m.apply(at);
            const v = curves.finished(raster, layers, proxy.sample(p.x, p.y) orelse continue, p, .{}, &edges, at);
            const level: usize = @intFromFloat(v * 255 + 0.5);
            bins[level] += 1;
            wave[(255 - level) * wave_w + col] += 1;
            total += 1;
            if (colors) |channels| {
                // As the shader marks them.
                const i = proxy.index(p.x, p.y).?;
                const top = edges.apply(@max(channels[0].data[i], channels[1].data[i], channels[2].data[i]), at);
                ends[0] += @intFromBool(top < 0.5 / 255.0);
                ends[1] += @intFromBool(top >= 254.5 / 255.0);
            }
        };
        if (colors == null) ends = .{ bins[0], bins[255] };
        const n: f32 = @floatFromInt(@max(1, total));
        s.clipped_black = @as(f32, @floatFromInt(ends[0])) / n;
        s.clipped_white = @as(f32, @floatFromInt(ends[1])) / n;

        for (&s.share, bins) |*x, b| x.* = @as(f32, @floatFromInt(b)) / n;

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
    dense: f32, // log10 transmittance of the densest film, as measured
    /// log10 transmittance of the deep shadows and the bright highlights of
    /// the picture: the clearest and the densest hundredth of the film.
    shadow: f32,
    highlight: f32,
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
    // The holder's edge is out of focus; grow the mask past the blur.
    const grow = 9;
    for (0..h) |y| dilate(holder[y * w ..][0..w], w, 1, grow);
    for (0..w) |x| dilate(holder[x..], h, w, grow);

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
pub fn brightest(gpa: std.mem.Allocator, proxy: *const Proxy, view: geo.View) !?f32 {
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
    const top = try nth(gpa, light[0..count], count - 1 - count / 500);
    return if (top > 1e-6) @log10(top) else null;
}

/// The picture of a slide, in frame space: what is enclosed by something that
/// lets no light through, or all of the crop if nothing is.
///
/// `findHolder` can't be used for this. It takes all that is very dense and
/// reaches the edge for the holder, but in a slide that is also the shadows.
/// A mount is hardly denser than those, so it is only looked for around the
/// picture, never within it.
pub fn slideFrame(gpa: std.mem.Allocator, proxy: *const Proxy, view: geo.View) !geo.Rect {
    const n = 240;
    const g = view.geometry;
    const m = view.mapping();
    const light = try gpa.alloc(f32, n * n);
    defer gpa.free(light);
    for (light, 0..) |*v, i| {
        const p = m.apply(.{
            .x = std.math.lerp(g.crop.x0, g.crop.x1, (@as(f32, @floatFromInt(i % n)) + 0.5) / n),
            .y = std.math.lerp(g.crop.y0, g.crop.y1, (@as(f32, @floatFromInt(i / n)) + 0.5) / n),
        });
        v.* = if (proxy.index(p.x, p.y)) |at| proxy.data[at] else 0;
    }
    const limit = 0.003 * try nth(gpa, light, light.len - 1 - light.len / 200); // 2.5 D

    const seen = try gpa.alloc(bool, n * n);
    defer gpa.free(seen);
    @memset(seen, false);
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(gpa);
    // In cells, the last ones included.
    var box: ?[4]usize = null;
    for (0..n * n) |start| {
        if (seen[start] or !(light[start] > limit)) continue;
        var part = [4]usize{ n, n, 0, 0 };
        var count: usize = 0;
        seen[start] = true;
        try stack.append(gpa, @intCast(start));
        while (stack.pop()) |i| {
            const x = i % n;
            const y = i / n;
            part = .{ @min(part[0], x), @min(part[1], y), @max(part[2], x), @max(part[3], y) };
            count += 1;
            const next = [_]?usize{
                if (x > 0) i - 1 else null,
                if (x < n - 1) i + 1 else null,
                if (y > 0) i - n else null,
                if (y < n - 1) i + n else null,
            };
            for (next) |maybe| if (maybe) |j| if (!seen[j] and light[j] > limit) {
                seen[j] = true;
                try stack.append(gpa, @intCast(j));
            };
        }
        // Light that reaches the edge is what passes by the mount. A few cells
        // are dust or a scratch.
        if (part[0] == 0 or part[1] == 0 or part[2] == n - 1 or part[3] == n - 1 or count < n * n / 1000) continue;
        box = if (box) |b| .{ @min(b[0], part[0]), @min(b[1], part[1]), @max(b[2], part[2]), @max(b[3], part[3]) } else part;
    }
    const b = box orelse return g.crop;
    const w = b[2] + 1 - b[0];
    const h = b[3] + 1 - b[1];
    // Lights at night are enclosed by darkness too.
    if (w * h < n * n / 20) return g.crop;
    return .{
        .x0 = std.math.lerp(g.crop.x0, g.crop.x1, @as(f32, @floatFromInt(b[0])) / n),
        .y0 = std.math.lerp(g.crop.y0, g.crop.y1, @as(f32, @floatFromInt(b[1])) / n),
        .x1 = std.math.lerp(g.crop.x0, g.crop.x1, @as(f32, @floatFromInt(b[2] + 1)) / n),
        .y1 = std.math.lerp(g.crop.y0, g.crop.y1, @as(f32, @floatFromInt(b[3] + 1)) / n),
    };
}

/// How far the opening of the holder is turned in the source, in degrees
/// clockwise, going by its edges. Null if too little of it can be seen.
///
/// The edges are out of focus, but blur moves all of an edge alike: where the
/// light has fallen to half still is a straight line, parallel to the metal.
pub fn holderTilt(gpa: std.mem.Allocator, proxy: *const Proxy, warp: geo.Warp) !?f32 {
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
fn edgePoints(proxy: *const Proxy, holder: []const bool, side: usize, points: []geo.Vec) usize {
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
fn agreed(edges: [4]Edge) ?f32 {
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

/// The opening of the mount around a slide.
pub const Window = struct {
    gpa: std.mem.Allocator,
    proxy: *const Proxy,
    /// All of the scan but the light that comes through the opening.
    outside: []bool,

    /// Null if nothing in the scan is enclosed by something opaque. `findHolder`
    /// is of no use here: see `slideFrame`.
    pub fn find(gpa: std.mem.Allocator, proxy: *const Proxy) !?Window {
        const w = proxy.w;
        const h = proxy.h;
        const outside = try gpa.alloc(bool, w * h);
        errdefer gpa.free(outside);
        @memset(outside, true);
        const limit = 0.003 * try nth(gpa, proxy.data, proxy.data.len - 1 - proxy.data.len / 200); // 2.5 D
        const seen = try gpa.alloc(bool, w * h);
        defer gpa.free(seen);
        @memset(seen, false);
        // What was reached from one place; the first `done` have been gone on from.
        var part: std.ArrayList(u32) = .empty;
        defer part.deinit(gpa);
        var x0 = w;
        var y0 = h;
        var x1: usize = 0;
        var y1: usize = 0;
        for (0..w * h) |start| {
            if (seen[start] or !(proxy.data[start] > limit)) continue;
            part.clearRetainingCapacity();
            seen[start] = true;
            try part.append(gpa, @intCast(start));
            var enclosed = true;
            var done: usize = 0;
            while (done < part.items.len) : (done += 1) {
                const i = part.items[done];
                const x = i % w;
                const y = i / w;
                if (x == 0 or y == 0 or x == w - 1 or y == h - 1) enclosed = false;
                const next = [_]?usize{
                    if (x > 0) i - 1 else null,
                    if (x < w - 1) i + 1 else null,
                    if (y > 0) i - w else null,
                    if (y < h - 1) i + w else null,
                };
                for (next) |maybe| if (maybe) |j| if (!seen[j] and proxy.data[j] > limit) {
                    seen[j] = true;
                    try part.append(gpa, @intCast(j));
                };
            }
            // Light that reaches the border passes by the mount. A little is
            // dust or a scratch.
            if (!enclosed or part.items.len < w * h / 1000) continue;
            for (part.items) |i| {
                outside[i] = false;
                x0 = @min(x0, i % w);
                y0 = @min(y0, i / w);
                x1 = @max(x1, i % w + 1);
                y1 = @max(y1, i / w + 1);
            }
        }
        if (x1 <= x0 or (x1 - x0) * (y1 - y0) < w * h / 20) {
            gpa.free(outside);
            return null;
        }
        return .{ .gpa = gpa, .proxy = proxy, .outside = outside };
    }

    pub fn deinit(s: Window) void {
        s.gpa.free(s.outside);
    }

    /// How far it is turned in the source, as `holderTilt`.
    pub fn tilt(s: *const Window, warp: geo.Warp) !?f32 {
        const points = try s.gpa.alloc(geo.Vec, @max(s.proxy.w, s.proxy.h));
        defer s.gpa.free(points);
        var edges: [4]Edge = @splat(.{});
        for (&edges, 0..) |*e, side| {
            const n = edgePoints(s.proxy, s.outside, side, points);
            for (points[0..n]) |*q| {
                const p = warp.undo(q.*);
                q.* = if (side < 2) .{ .x = p.y, .y = p.x } else p;
            }
            // Of its own length, as the opening can be small in the scan.
            e.* = fitEdge(points[0..n], @floatFromInt(n * Proxy.factor));
            if (side < 2) e.tilt = -e.tilt;
        }
        return agreed(edges);
    }

    /// The picture in it, in the frame space of `view`, which is level with it.
    pub fn frame(s: *const Window, view: geo.View) !geo.Rect {
        const w = s.proxy.w;
        // Where the picture is too dark for an edge, all that light was seen in.
        var box: geo.Rect = .{ .x0 = std.math.inf(f32), .y0 = std.math.inf(f32), .x1 = -std.math.inf(f32), .y1 = -std.math.inf(f32) };
        for (s.outside, 0..) |no, i| {
            if (no) continue;
            const p = view.toFrame(.{ .x = (@as(f32, @floatFromInt(i % w)) + 0.5) * Proxy.factor, .y = (@as(f32, @floatFromInt(i / w)) + 0.5) * Proxy.factor });
            box = .{ .x0 = @min(box.x0, p.x), .y0 = @min(box.y0, p.y), .x1 = @max(box.x1, p.x), .y1 = @max(box.y1, p.y) };
        }
        const middle = box.center();
        const points = try s.gpa.alloc(geo.Vec, @max(w, s.proxy.h));
        defer s.gpa.free(points);
        const places = try s.gpa.alloc(f32, points.len);
        defer s.gpa.free(places);
        var out = box;
        for (0..4) |side| {
            const n = edgePoints(s.proxy, s.outside, side, points);
            const upright = (side < 2) != (view.geometry.turns & 1 == 1);
            for (points[0..n], places[0..n]) |q, *v| {
                const p = view.toFrame(q);
                v.* = if (upright) p.x else p.y;
            }
            const at = commonest(places[0..n]) orelse continue;
            if (upright) {
                if (at < middle.x) out.x0 = at else out.x1 = at;
            } else {
                if (at < middle.y) out.y0 = at else out.y1 = at;
            }
        }
        // From half of the light to nearly all of it.
        const blur = 3 * Proxy.factor;
        return .{ .x0 = out.x0 + blur, .y0 = out.y0 + blur, .x1 = out.x1 - blur, .y1 = out.y1 - blur };
    }

    /// Where most of them are close together. Null if fewer than a quarter are.
    fn commonest(places: []f32) ?f32 {
        std.mem.sort(f32, places, {}, std.sort.asc(f32));
        var from: usize = 0;
        var most: usize = 0;
        var out: f32 = 0;
        for (places, 0..) |v, i| {
            while (v - places[from] > 1.5 * Proxy.factor) from += 1;
            if (i + 1 - from > most) {
                most = i + 1 - from;
                out = places[(from + i) / 2];
            }
        }
        return if (most >= 10 and most * 4 >= places.len) out else null;
    }
};

/// Find the exposed frame on the film, which is seldom in the middle of the
/// holder. `view` is only used for its lens. Null without a holder or frame.
pub fn findFrame(gpa: std.mem.Allocator, proxy: *const Proxy, view: geo.View) !?Placed {
    // Level with the holder, and otherwise as on the sensor.
    var level: geo.View = .{ .geometry = .init(view.geometry.src_w, view.geometry.src_h, 0), .warp = view.warp };
    const g = &level.geometry;
    if (try holderTilt(gpa, proxy, view.warp)) |tilt| g.angle = -tilt;
    const film = try measureFilm(gpa, proxy, level) orelse return null;
    const r = film.frame;
    if (r.width() <= 64 or r.height() <= 64) return null;
    const m = level.mapping();

    // How deep the clear border is on each side, as a part of the film.
    var depths: [4]?f32 = @splat(null);
    for (&depths, 0..) |*depth, i| {
        const upright = i < 2;
        const far = i & 1 == 1;
        const lines = 400;
        const steps = 400; // over the whole film
        const deepest = steps * 3 / 10;
        // How many lines first meet the picture at each depth.
        var meets: [deepest]u32 = @splat(0);
        for (0..lines) |j| {
            const t = (@as(f32, @floatFromInt(j)) + 0.5) / lines;
            var last: [deepest]f32 = undefined;
            for (&last, 0..) |*v, k| {
                const inward = (@as(f32, @floatFromInt(k)) + 0.5) / steps;
                const s = if (far) 1 - inward else inward;
                const p = m.apply(.{
                    .x = std.math.lerp(r.x0, r.x1, if (upright) s else t),
                    .y = std.math.lerp(r.y0, r.y1, if (upright) t else s),
                });
                v.* = @log10(@max(proxy.sample(p.x, p.y) orelse 1e-6, 1e-6));
            }
            if (meetsPicture(&last, film.base)) |k| meets[k] += 1;
        }
        depth.* = if (commonDepth(&meets, lines)) |at| at / steps else null;
    }
    // Shadows look like a border too. Holders are made for the film, so a wide
    // one is only believed with another across from it.
    const thin = 0.045;
    var sides = [4]f32{ r.x0, r.x1, r.y0, r.y1 };
    var seen: usize = 0;
    for (&sides, depths, 0..) |*side, maybe, i| {
        const depth = maybe orelse continue;
        if (depth > thin and depths[i ^ 1] == null) continue;
        seen += 1;
        const size = if (i < 2) r.width() else r.height();
        side.* += if (i & 1 == 1) -depth * size else depth * size;
    }

    const x = (sides[0] + sides[1]) / 2;
    const y = (sides[2] + sides[3]) / 2;
    const center = m.apply(.{ .x = x, .y = y });
    const left = m.apply(.{ .x = sides[0], .y = y });
    const right = m.apply(.{ .x = sides[1], .y = y });
    const top = m.apply(.{ .x = x, .y = sides[2] });
    const bottom = m.apply(.{ .x = x, .y = sides[3] });
    return .{
        .center = .{ center.x, center.y },
        .size = .{ std.math.hypot(right.x - left.x, right.y - left.y), std.math.hypot(bottom.x - top.x, bottom.y - top.y) },
        .found = if (seen > 0) .frame else if (isWhole(r, g.*)) return null else .holder,
    };
}

fn isWhole(r: geo.Rect, g: geo.Geometry) bool {
    const all = g.full();
    return r.width() > 0.985 * all.width() and r.height() > 0.985 * all.height();
}

/// Where a line from the edge of the film inwards leaves the clear border. Null
/// if it doesn't begin with one: as clear as film gets, even, and ending
/// abruptly, as the frame of the camera touched the film.
fn meetsPicture(line: []const f32, base: f32) ?usize {
    const dark = 0.08; // density
    const sharp = 5;
    var clear: f32 = -std.math.inf(f32);
    var first: usize = 0;
    for (line, 0..) |v, i| {
        // The shadow of the holder comes first.
        if (clear < base - 0.12) {
            clear = @max(clear, v);
            first = i;
            if (i > line.len / 8) return null;
            continue;
        }
        if (v > clear) clear = v;
        if (v > clear - dark) continue;
        if (i - first < 2 or i + 4 > line.len) return null;
        // It is the picture from here on, and was still border shortly before.
        if (line[i -| sharp] < clear - dark / 2.0 and i - first > sharp) return null;
        for (line[i..][0..4]) |next| if (next > clear - dark) return null;
        return i;
    }
    return null;
}

/// The edge of the frame is straight, so many lines meet it equally deep. Lines
/// through the shadows of the picture go deeper.
fn commonDepth(meets: []const u32, lines: u32) ?f32 {
    const width = 7;
    var most: u32 = 0;
    for (0..meets.len - width) |i| most = @max(most, sumOf(meets[i..][0..width]));
    if (most < lines / 5) return null;
    const need = @max(lines / 5, most * 6 / 10);
    var i: usize = 0;
    while (sumOf(meets[i..][0..width]) < need) i += 1;
    // Go on to where it is densest, then take the middle.
    while (i + width < meets.len and sumOf(meets[i + 1 ..][0..width]) > sumOf(meets[i..][0..width])) i += 1;
    var sum: f32 = 0;
    var n: f32 = 0;
    for (meets[i..][0..width], i..) |v, k| {
        sum += @as(f32, @floatFromInt(v)) * @as(f32, @floatFromInt(k));
        n += @floatFromInt(v);
    }
    return sum / n;
}
fn sumOf(v: []const u32) u32 {
    var sum: u32 = 0;
    for (v) |x| sum += x;
    return sum;
}

const Edge = struct { tilt: f32 = 0, weight: f32 = 0 };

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
fn fitEdge(points: []const geo.Vec, length: f32) Edge {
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

/// Marks the opaque holder: everything far denser than film that is connected
/// to the edge of the scan. Dense image areas inside the film are not touched.
fn findHolder(gpa: std.mem.Allocator, proxy: *const Proxy, mask: []bool) !void {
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
fn nth(gpa: std.mem.Allocator, values: []const f32, index: usize) !f32 {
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

test "the brightest part of a photo counts all that is dark" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 1600, 1200);
    defer proxy.deinit(gpa);
    // A lamp at night, which is 0.1% of the picture, and a wall that is lit.
    for (0..proxy.h) |y| for (0..proxy.w) |x| {
        proxy.data[y * proxy.w + x] = if (x >= 100 and x < 106 and y >= 70 and y < 75) 0.8 else if (x >= 80 and x < 110 and y >= 60 and y < 80) 0.1 else 0.0001;
    };
    const view: geo.View = .{ .geometry = .init(1600, 1200, 0) };
    try std.testing.expectApproxEqAbs(@as(f32, -1), (try brightest(gpa, &proxy, view)).?, 1e-4);
    @memset(proxy.data, 0);
    try std.testing.expectEqual(null, try brightest(gpa, &proxy, view));
}

test "a slide is found in its mount, shadows and all" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 1600, 1200);
    defer proxy.deinit(gpa);
    // Bare light, a mount in it, and a picture that is nearly as dark as the
    // mount all along the bottom.
    for (0..proxy.h) |y| for (0..proxy.w) |x| {
        const picture = x >= 60 and x < 140 and y >= 40 and y < 110;
        const mount = x >= 20 and x < 180 and y >= 10 and y < 140;
        proxy.data[y * proxy.w + x] = if (picture) (if (y < 70) 0.1 else 0.0012) else if (mount) 0.0003 else 0.2;
    };
    var view: geo.View = .{ .geometry = .init(1600, 1200, 0) };
    const found = try slideFrame(gpa, &proxy, view);
    for ([_]f32{ found.x0, found.y0, found.x1, found.y1 }, [_]f32{ -320, -280, 320, 280 }) |got, want| try std.testing.expectApproxEqAbs(want, got, 10);
    // Cropped to the picture, it is all of it.
    view.geometry.crop = .{ .x0 = -310, .y0 = -270, .x1 = 310, .y1 = 270 };
    try std.testing.expectEqual(view.geometry.crop, try slideFrame(gpa, &proxy, view));
}

test "the opening of a mount is found and levelled, whatever lies around it" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 3200, 2400);
    defer proxy.deinit(gpa);
    for ([_]f32{ -2.5, 0, 1.2 }) |angle| {
        const r = std.math.degreesToRadians(angle);
        for (0..proxy.h) |iy| for (0..proxy.w) |ix| {
            const x = @as(f32, @floatFromInt(ix)) + 0.5 - 200;
            const y = @as(f32, @floatFromInt(iy)) + 0.5 - 150;
            const u = @cos(r) * x + @sin(r) * y;
            const v = -@sin(r) * x + @cos(r) * y;
            // The mount is turned the other way than its opening, which is
            // 60 by 90 and has dark corners.
            const inside = @min(30 - @abs(u), 45 - @abs(v));
            const light = std.math.clamp((inside + 2) / 4, 0, 1);
            const picture: f32 = if (v > 15 and u < 5) 0.0015 else 0.1;
            const mount = @abs(@cos(r) * x - @sin(r) * y) < 150 and @abs(@sin(r) * x + @cos(r) * y) < 120;
            proxy.data[iy * proxy.w + ix] = if (mount) 0.0003 + picture * light else 0.25;
        };
        const window = (try Window.find(gpa, &proxy)).?;
        defer window.deinit();
        try std.testing.expectApproxEqAbs(angle, (try window.tilt(.{})).?, 0.25);
        var view: geo.View = .{ .geometry = .init(3200, 2400, 0) };
        view.geometry.turnAround(-angle);
        const found = try window.frame(view);
        for ([_]f32{ found.x0, found.y0, found.x1, found.y1 }, [_]f32{ -240, -360, 240, 360 }, [_]f32{ 1, 1, -1, -1 }) |got, want, inwards| {
            // Within the opening, and hardly smaller.
            try std.testing.expect((got - want) * inwards > 8 and (got - want) * inwards < 48);
        }
    }
    // Without a mount there is none.
    for (proxy.data, 0..) |*v, i| v.* = if (i / proxy.w > 200) 0.0003 else 0.1;
    try std.testing.expectEqual(null, try Window.find(gpa, &proxy));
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

test "scopes follow the crop and the tone curve" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 800, 800);
    defer proxy.deinit(gpa);
    for (proxy.data, 0..) |*v, i| v.* = if (i % proxy.w < proxy.w / 2) 0.0001 else 0.9;
    var curves: masks.Curves = .{};
    curves.bake(.{ .base = 0, .toe = 0, .shoulder = 0 }, .{}, .{}, &.{});
    var s: Scopes = .{};
    var g: geo.Geometry = .init(800, 800, 0);
    s.update(&proxy, &curves, null, null, .{ .geometry = g }, g.crop, .{}, null);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s.clipped_white, 0.01);
    g.crop.x0 = 0; // the clear half only
    s.update(&proxy, &curves, null, null, .{ .geometry = g }, g.crop, .{}, null);
    try std.testing.expectEqual(@as(f32, 0), s.clipped_white);
}

test "scopes of an area leave out the rest, but the vignette stays that of the crop" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 800, 800);
    defer proxy.deinit(gpa);
    for (proxy.data, 0..) |*v, i| v.* = if (i % proxy.w < proxy.w / 2) 0.0001 else 0.9;
    var curves: masks.Curves = .{};
    curves.bake(.{ .base = 0, .toe = 0, .shoulder = 0 }, .{}, .{}, &.{});
    var s: Scopes = .{};
    const view: geo.View = .{ .geometry = .init(800, 800, 0) };
    // White as it is in the middle, where nothing is burnt in.
    const middle: geo.Rect = .{ .x0 = -60, .y0 = -40, .x1 = -20, .y1 = 40 };
    const burnt: Vignette = .{ .edges = -2, .midpoint = 50 };
    s.update(&proxy, &curves, null, null, view, middle, .{}, null);
    try std.testing.expectEqual(@as(f32, 1), s.clipped_white);
    s.update(&proxy, &curves, null, null, view, middle, burnt, null);
    try std.testing.expectEqual(@as(f32, 1), s.clipped_white);
    s.update(&proxy, &curves, null, null, view, .{ .x0 = -400, .y0 = -400, .x1 = -360, .y1 = -360 }, burnt, null);
    try std.testing.expectEqual(@as(f32, 0), s.clipped_white);
    s.update(&proxy, &curves, null, null, view, .{ .x0 = 20, .y0 = -40, .x1 = 60, .y1 = 40 }, .{}, null);
    try std.testing.expectEqual(@as(f32, 0), s.clipped_white);
}

test "in color one full channel is clipped, but only black without any is" {
    const gpa = std.testing.allocator;
    var planes: [4]Proxy = undefined;
    var made: usize = 0;
    defer for (planes[0..made]) |*p| p.deinit(gpa);
    for (&planes) |*p| {
        p.* = try .init(gpa, 800, 800);
        made += 1;
    }
    // In quarters: strong red, black, dark blue, and grey.
    const quarters = [4][3]f32{ .{ 1, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0.1 }, .{ 0.5, 0.5, 0.5 } };
    for (planes[0..3], 0..) |*p, c| for (p.data, 0..) |*v, i| {
        v.* = quarters[i % p.w * 4 / p.w][c];
    };
    @memset(planes[3].data, 0.5);
    var curves: masks.Curves = .{};
    curves.bake(.{ .base = 0, .toe = 0, .shoulder = 0 }, .{}, .{}, &.{});
    var s: Scopes = .{};
    const view: geo.View = .{ .geometry = .init(800, 800, 0) };
    s.update(&planes[3], &curves, null, null, view, view.geometry.crop, .{}, planes[0..3]);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), s.clipped_white, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), s.clipped_black, 0.01);
    // Burnt in, white isn't white any more.
    s.update(&planes[3], &curves, null, null, view, view.geometry.crop, .{ .edges = -2, .midpoint = 0 }, planes[0..3]);
    try std.testing.expect(s.clipped_white < 0.2);
}

test "the exposed frame is found inside the holder" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 3200, 2400);
    defer proxy.deinit(gpa);
    for ([_]f32{ 0, 1.5 }) |tilt| {
        const r = std.math.degreesToRadians(tilt);
        for (0..proxy.h) |iy| for (0..proxy.w) |ix| {
            // Positions on the film, from the middle of the holder.
            const x = @as(f32, @floatFromInt(ix)) + 0.5 - 200;
            const y = @as(f32, @floatFromInt(iy)) + 0.5 - 150;
            const u = @cos(r) * x + @sin(r) * y;
            const v = -@sin(r) * x + @cos(r) * y;
            const light = std.math.clamp((@min(170 - @abs(u), 125 - @abs(v)) + 3) / 6, 0, 1);
            // The frame is off to one side, and clear in places at its edge.
            const exposed = @abs(u - 12) < 140 and @abs(v + 8) < 100;
            const shadow = @mod(v, 60) < 25 and u < 0;
            proxy.data[iy * proxy.w + ix] = 0.0001 + 0.3 * light * @as(f32, if (exposed and !shadow) 0.3 else 1);
        };
        const film = (try findFrame(gpa, &proxy, .{ .geometry = .init(3200, 2400, 3) })).?;
        try std.testing.expect(film.found == .frame);
        const u = 12 * @cos(r) + 8 * @sin(r);
        const v = 12 * @sin(r) - 8 * @cos(r);
        try std.testing.expectApproxEqAbs((200 + u) * 8, film.center[0], 20);
        try std.testing.expectApproxEqAbs((150 + v) * 8, film.center[1], 20);
        try std.testing.expectApproxEqAbs(280 * 8, film.size[0], 40);
        try std.testing.expectApproxEqAbs(200 * 8, film.size[1], 40);
    }
    // Without a border or a holder there is nothing to go by.
    @memset(proxy.data, 0.1);
    try std.testing.expectEqual(null, try findFrame(gpa, &proxy, .{ .geometry = .init(3200, 2400, 0) }));
}
