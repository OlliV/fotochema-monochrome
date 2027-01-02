//! Finds what was exposed: the picture on the film, and a slide in its mount.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const Placed = @import("../../resources/lens/original.zig").Film;
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const holders = @import("holder.zig");
const Edge = @import("holder.zig").Edge;
const analysis = @import("film_range.zig");
const View = @import("../../core/geometry/warp.zig").View;
const Warp = @import("../../core/geometry/warp.zig").Warp;

/// The picture of a slide, in frame space: what is enclosed by something that
/// lets no light through, or all of the crop if nothing is.
///
/// `findHolder` can't be used for this. It takes all that is very dense and
/// reaches the edge for the holder, but in a slide that is also the shadows.
/// A mount is hardly denser than those, so it is only looked for around the
/// picture, never within it.
pub fn slideFrame(gpa: std.mem.Allocator, proxy: *const Proxy, view: View) !geo.Rect {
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
    const limit = 0.003 * try holders.nth(gpa, light, light.len - 1 - light.len / 200); // 2.5 D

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
        const limit = 0.003 * try holders.nth(gpa, proxy.data, proxy.data.len - 1 - proxy.data.len / 200); // 2.5 D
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
    pub fn tilt(s: *const Window, warp: Warp) !?f32 {
        const points = try s.gpa.alloc(geo.Vec, @max(s.proxy.w, s.proxy.h));
        defer s.gpa.free(points);
        var edges: [4]Edge = @splat(.{});
        for (&edges, 0..) |*e, side| {
            const n = holders.edgePoints(s.proxy, s.outside, side, points);
            for (points[0..n]) |*q| {
                const p = warp.undo(q.*);
                q.* = if (side < 2) .{ .x = p.y, .y = p.x } else p;
            }
            // Of its own length, as the opening can be small in the scan.
            e.* = holders.fitEdge(points[0..n], @floatFromInt(n * Proxy.factor));
            if (side < 2) e.tilt = -e.tilt;
        }
        return holders.agreed(edges);
    }

    /// The picture in it, in the frame space of `view`, which is level with it.
    pub fn frame(s: *const Window, view: View) !geo.Rect {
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
            const n = holders.edgePoints(s.proxy, s.outside, side, points);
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
pub fn findFrame(gpa: std.mem.Allocator, proxy: *const Proxy, view: View) !?Placed {
    // Level with the holder, and otherwise as on the sensor.
    var level: View = .{ .geometry = .init(view.geometry.src_w, view.geometry.src_h, 0), .warp = view.warp };
    const g = &level.geometry;
    if (try holders.holderTilt(gpa, proxy, view.warp)) |tilt| g.angle = -tilt;
    const film = try analysis.measureFilm(gpa, proxy, level) orelse return null;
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

// ---------------------------------------------------------------- tests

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
    var view: View = .{ .geometry = .init(1600, 1200, 0) };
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
        var view: View = .{ .geometry = .init(3200, 2400, 0) };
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
