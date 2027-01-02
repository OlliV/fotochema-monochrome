//! Finds the skin, eyes, teeth, eyebrows, hair and beards of people, for Smart looks.
//!
//! macOS finds the faces (people.zig), and then, in a close-up of each, points along its
//! features (src/platform/people.m). Those are only outlines, and the one of the mouth is not
//! that of the teeth. So what is inside is sorted by color and light, compared with the cheeks
//! and the lips of the same face, which works for any skin in any light.
//!
//! The points are always there, also for what can't be seen. So the far eye of a face from the
//! side is left out, as are eyes behind sunglasses, and faces that are too small.
//!
//! A model that can be downloaded (src/platform/parts.m) tells hair, faces and glasses apart.
//! Hair and beards need it. With it the skin reaches the real edges of the face, and glasses
//! are seen for what they are. To it a beard is a part of the face, and it knows no features.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const Vec = geo.Vec;
const Rect = geo.Rect;
const crowd = @import("crowd.zig");
const Crowd = crowd.Crowd;
const models = @import("../../platform/models.zig");
const parallel = @import("../../core/parallel.zig");
const people = @import("people.zig");
const sky = @import("sky.zig");
const Projection = @import("../../core/geometry/warp.zig").Projection;
const Ask = sky.Ask;
const Answer = sky.Answer;

pub const Feature = enum { skin, eyes, teeth, brows, hair, beard };

pub fn model() usize {
    return models.newest(.parts);
}

/// Pixels of `Ask.fine` that a face is wide at least. In smaller ones an eye is a few pixels.
const smallest = 48;
/// Of the close-up. Larger faces are made smaller.
const largest = 1000;
/// How much wider than the face the close-up is.
const around = 2.4;
/// The same for hair, which may be long.
const far_around = 5;
const far_largest = 1536;
/// From here on the far eye is hidden by the nose, and then the near one isn't found either.
const turned = 38.0 / 180.0 * std.math.pi;
const sideways = 62.0 / 180.0 * std.math.pi;
/// How high a mouth is for its width, by `Line.flat`, before teeth show.
const closed = 0.18;
/// The raster of masks is no finer, in source pixels.
const raster = @import("../masks/raster.zig").Raster.detail;

/// Any thread.
pub fn find(gpa: std.mem.Allocator, ask: *const Ask, feature: Feature) Answer {
    return look(gpa, ask, feature) catch .failed;
}

/// A face and what was found in it.
const Seen = struct {
    face: c.FcFace,
    side: usize,
    corner: Vec,
    unit: f32,
    cover: []const f32,
};

fn look(gpa: std.mem.Allocator, ask: *const Ask, feature: Feature) !Answer {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // For one face at a time, as close-ups are large.
    var room_state: std.heap.ArenaAllocator = .init(gpa);
    defer room_state.deinit();
    const fine = ask.fine orelse return .failed;
    const needed = feature == .hair or feature == .beard;
    const net = if (feature != .teeth and models.ready[model()]) c.fc_parts_open(@intCast(model()), models.path(model()).ptr) else null;
    defer if (net) |n| c.fc_parts_close(n);
    if (needed and net == null) return .failed;
    const all = try people.Faces.of(arena, ask);
    if (all.faces.len == 0) return .none;
    var seen: [Crowd.most]Seen = undefined;
    var n: usize = 0;
    var used = false;
    // From pixels of the picture that the faces were found in to those of `fine`.
    const scale = ask.frame.width() / @as(f32, @floatFromInt(all.w)) / fine.step;
    for (all.faces) |face| {
        if (n == seen.len) break;
        // Hair can be seen from any side.
        if (face.w * scale < smallest or @abs(face.yaw) > sideways and feature != .hair) continue;
        _ = room_state.reset(.retain_capacity);
        const room = room_state.allocator();
        const close: CloseUp = try .of(room, ask, &fine, &all, face, around, @min(largest, around * face.w * scale));
        const parts: ?Parts = if (net) |k| try .of(room, k, &close) else null;
        if (needed and parts == null) continue;
        var of = &close;
        var wide: CloseUp = undefined;
        const cover = (if (feature == .hair) hair: {
            // The raster of masks is often coarser than the picture.
            wide = try .of(room, ask, &fine, &all, face, far_around, @min(far_largest, far_around * face.w * scale * @min(1, fine.step / raster)));
            of = &wide;
            break :hair try hairOf(room, &close, &parts.?, &wide, &(try Parts.read(room, net.?, &wide) orelse continue));
        } else other: {
            var points: c.FcFacePoints = undefined;
            if (!c.fc_face_points(close.rgba.ptr, close.side, close.side, &close.face, &points)) continue;
            break :other try close.sort(room, feature, &.of(&points, face.yaw), if (parts) |*p| p else null);
        }) orelse continue;
        used = used or parts != null;
        seen[n] = .{ .face = face, .side = of.side, .corner = of.corner, .unit = of.unit, .cover = try arena.dupe(f32, cover) };
        n += 1;
    }
    if (n == 0) return .none;
    return gather(gpa, ask, &fine, &all, seen[0..n], feature, used);
}

/// What the model says about a close-up, with a value for each of its pixels.
const Parts = struct {
    hair: []f32,
    face: []f32,
    /// Glasses, hats, and whatever else people have on or in front of them.
    other: []f32,

    /// Null if it doesn't take the face for one, as may happen in the dark or without color.
    /// Then nothing else it says can be trusted.
    fn of(arena: std.mem.Allocator, net: *c.FcPartFinder, close: *const CloseUp) !?Parts {
        const out = try read(arena, net, close) orelse return null;
        return if (out.recognized(close)) out else null;
    }

    fn read(arena: std.mem.Allocator, net: *c.FcPartFinder, close: *const CloseUp) !?Parts {
        const side: usize = c.FC_PARTS_SIDE;
        const in = try arena.alloc(f32, 3 * side * side);
        const k = @as(f32, @floatFromInt(close.side)) / side;
        for (0..side * side) |i| {
            // The mean of what becomes one pixel, or between them if there are fewer.
            var sum: [3]f32 = @splat(0);
            const few: usize = @max(1, @as(usize, @intFromFloat(@ceil(k))));
            for (0..few) |b| for (0..few) |a| {
                const x = (@as(f32, @floatFromInt(i % side)) + (@as(f32, @floatFromInt(a)) + 0.5) / @as(f32, @floatFromInt(few))) * k - 0.5;
                const y = (@as(f32, @floatFromInt(i / side)) + (@as(f32, @floatFromInt(b)) + 0.5) / @as(f32, @floatFromInt(few))) * k - 0.5;
                for (&sum, 0..) |*s, q| s.* += close.shade(q, x, y);
            };
            for (in[3 * i ..][0..3], sum) |*o, s| o.* = s / @as(f32, @floatFromInt(few * few));
        }
        const seen = try arena.alloc(f32, c.FC_PARTS * side * side);
        if (!c.fc_parts_run(net, in.ptr, seen.ptr)) return null;
        var out: Parts = undefined;
        for ([_]*[]f32{ &out.hair, &out.face, &out.other }, [_]usize{ c.FC_PART_HAIR, c.FC_PART_FACE, c.FC_PART_OTHER }) |plane, part| {
            const small = try arena.alloc(f32, side * side);
            for (small, 0..) |*o, i| o.* = seen[c.FC_PARTS * i + part];
            plane.* = try arena.alloc(f32, close.side * close.side);
            for (plane.*, 0..) |*o, i| {
                const x = (@as(f32, @floatFromInt(i % close.side)) + 0.5) / k - 0.5;
                const y = (@as(f32, @floatFromInt(i / close.side)) + 0.5) / k - 0.5;
                o.* = people.between(small, side, side, x, y);
            }
        }
        return out;
    }

    fn recognized(p: *const Parts, close: *const CloseUp) bool {
        const o: people.Oval = .of(close.face);
        var sum: f32 = 0;
        var n: f32 = 0;
        for (p.face, p.other, 0..) |f, g, i| {
            if (o.distance(@floatFromInt(i % close.side), @floatFromInt(i / close.side)) > 0.8) continue;
            sum += f + g;
            n += 1;
        }
        return n > 0 and sum > 0.5 * n;
    }
};

/// Where the hair on one head is, in `wide`. The model sees it twice: up close, and with all
/// there is around it, for what is long.
fn hairOf(arena: std.mem.Allocator, close: *const CloseUp, near: *const Parts, wide: *const CloseUp, far: *const Parts) !?[]f32 {
    const out = try arena.dupe(f32, far.hair);
    const k = wide.unit / close.unit;
    const size: f32 = @floatFromInt(close.side);
    for (out, 0..) |*o, i| {
        const x = (@as(f32, @floatFromInt(i % wide.side)) + 0.5) * k + (wide.corner.x - close.corner.x) / close.unit;
        const y = (@as(f32, @floatFromInt(i / wide.side)) + 0.5) * k + (wide.corner.y - close.corner.y) / close.unit;
        const inside = @min(x, y, size - x, size - y) / size;
        if (inside <= 0) continue;
        o.* = std.math.lerp(o.*, people.between(near.hair, close.side, close.side, x - 0.5, y - 0.5), ramp(inside, 0.02, 0.15));
    }
    try wide.refine(arena, out, around * wide.face.w / c.FC_PARTS_SIDE * 2);
    try wide.connected(arena, out, 1.9);
    var sum: f32 = 0;
    for (out, 0..) |*o, i| {
        // It may go on outside, and then it fades.
        const edge = @min(i % wide.side, i / wide.side, wide.side - 1 - i % wide.side, wide.side - 1 - i / wide.side);
        o.* *= ramp(@floatFromInt(edge), 0, 0.06 * @as(f32, @floatFromInt(wide.side))) * @min(1, 1.5 * wide.person[i]);
        sum += o.*;
    }
    return if (sum < 0.03 * wide.face.w * wide.face.w) null else out;
}

/// One face, upright, in linear light.
const CloseUp = struct {
    side: usize,
    /// The top left corner, in pixels of `people.Faces`, and how many of those one of its pixels is.
    corner: Vec,
    unit: f32,
    rgba: []u8,
    light: [3][]f32,
    person: []f32,
    face: c.FcFace,

    fn of(arena: std.mem.Allocator, ask: *const Ask, fine: *const sky.Fine, all: *const people.Faces, face: c.FcFace, times: f32, size: f32) !CloseUp {
        const width = times * face.w;
        const side: usize = @intFromFloat(@ceil(size));
        const unit = width / @as(f32, @floatFromInt(side));
        const n = side * side;
        var out: CloseUp = .{
            .side = side,
            .corner = .{ .x = face.x - width / 2, .y = face.y - width / 2 },
            .unit = unit,
            .rgba = try arena.alloc(u8, 4 * n),
            .light = undefined,
            .person = try arena.alloc(f32, n),
            .face = face,
        };
        out.face.x = width / 2 / unit;
        out.face.y = width / 2 / unit;
        out.face.w /= unit;
        out.face.h /= unit;
        for (&out.light) |*p| p.* = try arena.alloc(f32, n);
        const to_source = ask.to_frame.inverse();
        for (0..n) |i| {
            const p = out.place(i % side, i / side);
            const inside = p.x >= 0 and p.y >= 0 and p.x < @as(f32, @floatFromInt(all.w)) and p.y < @as(f32, @floatFromInt(all.h));
            out.person[i] = if (inside) people.between(all.cover, all.w, all.h, p.x - 0.5, p.y - 0.5) else 0;
            const s = to_source.apply(.{ .x = ask.frame.x0 + p.x / @as(f32, @floatFromInt(all.w)) * ask.frame.width(), .y = ask.frame.y0 + p.y / @as(f32, @floatFromInt(all.h)) * ask.frame.height() });
            for (out.light, fine.planes) |to, from| {
                to[i] = if (inside) people.between(from, fine.w, fine.h, (s.x - fine.box.x0) / fine.step, (s.y - fine.box.y0) / fine.step) else 0;
            }
        }
        // As bright as a good portrait, or the features of dark ones aren't found.
        const middle = try arena.alloc(f32, n);
        var count: usize = 0;
        for (0..n) |i| {
            const x = @as(f32, @floatFromInt(i % side)) - out.face.x;
            const y = @as(f32, @floatFromInt(i / side)) - out.face.y;
            if (@abs(x) > out.face.w / 2 or @abs(y) > out.face.h / 2) continue;
            middle[count] = out.grey(i);
            count += 1;
        }
        const bright = @max(1e-6, rank(middle[0..count], 0.85));
        for (out.light) |p| for (p) |*v| {
            v.* *= 0.55 / bright;
        };
        for (0..n) |i| {
            for (out.rgba[4 * i ..][0..3], out.light) |*o, p| o.* = @intFromFloat(std.math.pow(f32, std.math.clamp(p[i], 0, 1), 1.0 / 2.2) * 255 + 0.5);
            out.rgba[4 * i + 3] = 255;
        }
        return out;
    }

    /// The middle of a pixel, in pixels of `people.Faces`.
    fn place(s: *const CloseUp, x: usize, y: usize) Vec {
        return .{ .x = s.corner.x + (@as(f32, @floatFromInt(x)) + 0.5) * s.unit, .y = s.corner.y + (@as(f32, @floatFromInt(y)) + 0.5) * s.unit };
    }
    fn grey(s: *const CloseUp, i: usize) f32 {
        return 0.2126 * s.light[0][i] + 0.7152 * s.light[1][i] + 0.0722 * s.light[2][i];
    }

    /// A color as on a screen, from 0 to 1, between pixels.
    fn shade(s: *const CloseUp, color: usize, x_: f32, y_: f32) f32 {
        const x = std.math.clamp(x_, 0, @as(f32, @floatFromInt(s.side - 1)));
        const y = std.math.clamp(y_, 0, @as(f32, @floatFromInt(s.side - 1)));
        const i: usize = @min(s.side - 2, @as(usize, @intFromFloat(x)));
        const j: usize = @min(s.side - 2, @as(usize, @intFromFloat(y)));
        const t = x - @as(f32, @floatFromInt(i));
        const at = struct {
            fn at(q: *const CloseUp, k: usize, a: usize, b: usize) f32 {
                return @as(f32, @floatFromInt(q.rgba[4 * (b * q.side + a) + k])) / 255;
            }
        }.at;
        return std.math.lerp(
            std.math.lerp(at(s, color, i, j), at(s, color, i + 1, j), t),
            std.math.lerp(at(s, color, i, j + 1), at(s, color, i + 1, j + 1), t),
            y - @as(f32, @floatFromInt(j)),
        );
    }

    /// Moves the edges of something coarse to those of the picture, as for the sky.
    fn refine(s: *const CloseUp, arena: std.mem.Allocator, data: []f32, radius_: f32) !void {
        const n = data.len;
        const radius: usize = @max(2, @as(usize, @intFromFloat(@round(radius_))));
        const guide = try arena.alloc(f32, n);
        for (guide, 0..) |*g, i| g.* = std.math.pow(f32, std.math.clamp(s.grey(i), 0, 2), 1.0 / 2.2);
        const light = try arena.dupe(f32, guide);
        const both = try arena.alloc(f32, n);
        const square = try arena.alloc(f32, n);
        for (both, square, guide, data) |*b, *q, g, v| {
            b.* = g * v;
            q.* = g * g;
        }
        const room = try arena.alloc(f32, n);
        for ([_][]f32{ data, light, both, square }) |plane| sky.blur(plane, room, s.side, radius);
        for (data, light, both, square) |*v, *l, b, q| {
            const k = (b - l.* * v.*) / (q - l.* * l.* + 2e-3);
            v.* -= k * l.*;
            l.* = k;
        }
        sky.blur(data, room, s.side, radius);
        sky.blur(light, room, s.side, radius);
        for (data, light, guide) |*v, k, g| v.* = std.math.clamp((k * g + v.* - 0.06) / 0.88, 0, 1);
    }

    /// Takes away what doesn't hang together with what is within `reach` of this face, as
    /// that is somebody else's.
    fn connected(s: *const CloseUp, arena: std.mem.Allocator, data: []f32, reach: f32) !void {
        try s.spread(arena, data, 0.15, struct {
            o: people.Oval,
            reach: f32,
            fn starts(k: @This(), q: *const CloseUp, i: usize) bool {
                return k.o.distance(@floatFromInt(i % q.side), @floatFromInt(i / q.side)) < k.reach;
            }
        }{ .o = .of(s.face), .reach = reach });
    }

    /// Keeps what can be reached from where it starts without going below `least`.
    fn spread(s: *const CloseUp, arena: std.mem.Allocator, data: []f32, least: f32, from: anytype) !void {
        const own = try arena.alloc(bool, data.len);
        const todo = try arena.alloc(u32, data.len);
        var n: usize = 0;
        for (own, data, 0..) |*b, v, i| {
            b.* = v > 0.5 and from.starts(s, i);
            if (!b.*) continue;
            todo[n] = @intCast(i);
            n += 1;
        }
        while (n > 0) {
            n -= 1;
            const i = todo[n];
            const x = i % s.side;
            const y = i / s.side;
            for ([_]?usize{ if (x > 0) i - 1 else null, if (x + 1 < s.side) i + 1 else null, if (y > 0) i - s.side else null, if (y + 1 < s.side) i + s.side else null }) |next| {
                const k = next orelse continue;
                if (own[k] or data[k] < least) continue;
                own[k] = true;
                todo[n] = @intCast(k);
                n += 1;
            }
        }
        for (data, own) |*v, b| if (!b) {
            v.* = 0;
        };
    }

    /// Where the feature is, or null if it can't be seen.
    fn sort(s: *const CloseUp, arena: std.mem.Allocator, feature: Feature, f: *const Features, parts: ?*const Parts) !?[]f32 {
        const n = s.side * s.side;
        const width = s.face.w;
        // Green against red, blue against green, and light, all in stops and without noise.
        const tones = [3][]f32{ try arena.alloc(f32, n), try arena.alloc(f32, n), try arena.alloc(f32, n) };
        for (0..n) |i| {
            var v: [3]f32 = undefined;
            for (&v, s.light) |*o, p| o.* = @log2(@max(1e-3, p[i]));
            tones[0][i] = v[0] - v[1];
            tones[1][i] = v[1] - v[2];
            tones[2][i] = @log2(@max(1e-3, s.grey(i)));
        }
        for (tones) |t| try s.blur(arena, t, 0.006 * width);

        const out = try arena.alloc(f32, n);
        @memset(out, 0);
        switch (feature) {
            .eyes => {
                if (!try s.sunglasses(arena, tones[2], f, parts)) for (f.eyes) |eye| if (eye) |e| {
                    // Closed, or nearly.
                    if (e.flat() < 0.13) continue;
                    s.fill(out, e.points, 1.12, 1);
                };
                try s.blur(arena, out, 0.006 * width);
            },
            .brows => {
                const cheek = try s.cheeks(arena, tones, f);
                if (!try s.sunglasses(arena, tones[2], f, parts)) for (f.brows) |brow| if (brow) |b| s.fill(out, b.points, 1.25, 1);
                try s.blur(arena, out, 0.01 * width);
                // Hair, which is darker than skin.
                for (out, tones[2]) |*o, t| o.* *= ramp(t - cheek.middle[2], -0.25, -0.9);
                // The frames of glasses are dark as well.
                if (parts) |p| {
                    const glasses = try arena.dupe(f32, p.other);
                    try s.refine(arena, glasses, 0.012 * width);
                    for (out, glasses) |*o, g| o.* *= ramp(g, 0.6, 0.25);
                }
            },
            .teeth => {
                if (f.mouth.flat() < closed) return null;
                const lips = try arena.alloc(f32, n);
                @memset(lips, 0);
                s.fill(lips, f.lips.points, 1, 1);
                s.fill(lips, f.mouth.points, 1.6, 0);
                var of_lips: [3]f32 = undefined;
                for (&of_lips, tones) |*o, t| o.* = try middleOf(arena, t, lips) orelse return null;
                s.fill(out, f.lips.points, 0.95, 1);
                const colored = s.isColored();
                var area: f32 = 0;
                var all: f32 = 0;
                for (out, 0..) |*o, i| {
                    all += o.*;
                    const bright = tones[2][i] - of_lips[2];
                    // Less red than lips, and not the dark of an open mouth.
                    o.* *= if (colored) ramp(tones[0][i] - of_lips[0], -0.12, -0.35) * ramp(bright, -0.9, 0.1) else ramp(bright, 0.15, 0.8);
                    area += o.*;
                }
                // Lips that shine a little are not teeth.
                if (area < 0.06 * all) return null;
                try s.blur(arena, out, 0.004 * width);
            },
            .skin => {
                const cheek = try s.cheeks(arena, tones, f);
                const other = try arena.alloc(f32, n);
                s.features(other, f);
                try s.blur(arena, other, 0.012 * width);
                if (parts) |p| {
                    @memcpy(out, p.face);
                    try s.refine(arena, out, 0.02 * width);
                    try s.connected(arena, out, 0.8);
                    for (out, other, p.other) |*o, v, g| o.* *= (1 - v) * ramp(g, 0.6, 0.25);
                    try s.blur(arena, out, 0.006 * width);
                } else {
                    s.outline(out, f);
                    for (out, other) |*o, v| o.* *= 1 - v;
                    try s.blur(arena, out, 0.012 * width);
                }
                const like = try arena.alloc(f32, n);
                for (like, 0..) |*o, i| {
                    const red = (tones[0][i] - cheek.middle[0]) / @max(0.18, 2.5 * cheek.spread[0]);
                    const blue = (tones[1][i] - cheek.middle[1]) / @max(0.28, 2.5 * cheek.spread[1]);
                    const dark = @min(0, tones[2][i] - cheek.middle[2] + 0.5) / 0.7;
                    o.* = ramp(@sqrt(red * red + blue * blue + dark * dark), 2.2, 1);
                }
                // Without the specks of noise.
                if (parts != null) try s.blur(arena, like, 0.008 * width);
                for (out, like, s.person) |*o, v, k| o.* *= v * k;
                if (parts) |p| {
                    // A light beard may look like skin.
                    const hairy = try arena.alloc(f32, n);
                    if (try s.beard(arena, hairy, f, p)) for (out, hairy) |*o, v| {
                        o.* *= 1 - v;
                    };
                }
            },
            .beard => if (!try s.beard(arena, out, f, parts orelse return null)) return null,
            .hair => unreachable, // it has no points

        }
        var sum: f32 = 0;
        for (out) |v| sum += v;
        // Nothing but specks.
        if (sum < 6) return null;
        // What goes on at the border goes on outside.
        for (0..s.side) |i| for ([_]usize{ i, (s.side - 1) * s.side + i, i * s.side, i * s.side + s.side - 1 }) |k| {
            out[k] = 0;
        };
        return out;
    }

    /// What isn't like the cheeks below the nose: darker, less red, or rough. False if that is
    /// only a shadow along the jaw.
    fn beard(s: *const CloseUp, arena: std.mem.Allocator, out: []f32, f: *const Features, parts: *const Parts) !bool {
        const n = out.len;
        const width = s.face.w;
        // Without what is beside the face, or its edges would be darker than the cheeks.
        const inside = try arena.alloc(f32, n);
        for (inside, parts.face, parts.hair) |*o, a, b| {
            const v = @min(1, a + b);
            o.* = v * v + 1e-4;
        }
        const wide = try arena.dupe(f32, inside);
        try s.blur(arena, wide, 0.012 * width);
        const light = try arena.alloc(f32, n);
        const red = try arena.alloc(f32, n);
        for (light, red, 0..) |*l, *r, i| {
            l.* = @log2(@max(1e-3, s.grey(i)));
            r.* = @log2(@max(1e-3, s.light[0][i])) - @log2(@max(1e-3, s.light[1][i]));
        }
        // How much hairs change from one to the next.
        const rough = try arena.alloc(f32, n);
        const even = try arena.alloc(f32, n);
        const few = try arena.dupe(f32, inside);
        for (even, light, inside) |*o, l, k| o.* = l * k;
        try s.blur(arena, even, 0.01 * width);
        try s.blur(arena, few, 0.01 * width);
        for (rough, light, even, few, inside) |*o, l, e, k, w| {
            const d = l - e / @max(1e-4, k);
            o.* = d * d * w;
        }
        const many = try arena.dupe(f32, inside);
        try s.blur(arena, rough, 0.02 * width);
        try s.blur(arena, many, 0.02 * width);
        for (rough, many) |*o, k| o.* = @sqrt(@max(0, o.* / @max(1e-4, k)));
        const Where = struct { level: f32, aside: f32 };
        const where = struct {
            // 0 at the mouth and 1 at the eyes, and how far that is from the middle of the face.
            fn where(q: *const CloseUp, g: *const Features, i: usize) Where {
                const x = @as(f32, @floatFromInt(i % q.side)) + 0.5 - g.lips.middle.x;
                const y = @as(f32, @floatFromInt(i / q.side)) + 0.5 - g.lips.middle.y;
                return .{ .level = (x * g.up.x + y * g.up.y) / g.height, .aside = @abs(y * g.up.x - x * g.up.y) / g.height };
            }
        }.where;
        const cheek = try arena.alloc(f32, n);
        for (cheek, parts.face, parts.other, 0..) |*o, a, g, i| {
            const at = where(s, f, i);
            o.* = if (a > 0.9 and g < 0.1 and at.level > 0.45 and at.level < 0.85 and at.aside < 0.9) 1 else 0;
        }
        const usual = [3]f32{ try middleOf(arena, light, cheek) orelse return false, try middleOf(arena, red, cheek) orelse return false, try middleOf(arena, rough, cheek) orelse return false };
        for (light, red, inside) |*l, *r, k| {
            l.* *= k;
            r.* *= k;
        }
        try s.blur(arena, light, 0.012 * width);
        try s.blur(arena, red, 0.012 * width);
        // The hair of the head may hang down beside the chin. It starts higher up.
        const head = try arena.dupe(f32, parts.hair);
        try s.spread(arena, head, 0.3, struct {
            f: *const Features,
            fn starts(k: @This(), q: *const CloseUp, i: usize) bool {
                return where(q, k.f, i).level > 0.6;
            }
        }{ .f = f });
        const lips = try arena.alloc(f32, n);
        @memset(lips, 0);
        s.fill(lips, f.lips.points, 1.12, 1);
        try s.blur(arena, lips, 0.008 * width);
        const colored = s.isColored();
        var sum: f32 = 0;
        var count: f32 = 0;
        const low = try arena.alloc(f32, n);
        for (out, low, 0..) |*o, *area, i| {
            const at = where(s, f, i);
            // Long ones reach below the face, where they are hair to the model.
            area.* = ramp(at.level, 0.5, 0.28) * @min(1, parts.face[i] + (parts.hair[i] - head[i]) * ramp(at.level, 0.1, -0.1) * ramp(at.aside, 0.95, 0.7));
            const dark = ramp(usual[0] - light[i] / wide[i], 0.45, 1.3);
            const pale = ramp(usual[1] - red[i] / wide[i], 0.1, 0.35);
            const hairy = ramp(rough[i] / (usual[2] + 0.02), 1.6, 3.2);
            const v = std.math.clamp((if (colored) 0.75 * dark + 0.5 * pale else 1.1 * dark) + 0.45 * hairy - 0.25, 0, 1);
            o.* = v * area.* * (1 - lips[i]);
            if (at.aside < 0.5 and at.level > -0.75 and at.level < 0.28 and lips[i] < 0.3 and area.* > 0.5) {
                sum += v;
                count += 1;
            }
        }
        if (count < 30) return false;
        const strength = ramp(sum / count, 0.3, 0.5);
        if (strength <= 0) return false;
        try s.blur(arena, out, 0.01 * width);
        try s.refine(arena, out, 0.02 * width);
        for (out, low) |*o, area| o.* *= area * strength;
        return true;
    }

    fn isColored(s: *const CloseUp) bool {
        for (s.light[0], s.light[2]) |r, b| if (@abs(r - b) > 1e-4) return true;
        return false;
    }

    /// What isn't skin.
    fn features(s: *const CloseUp, out: []f32, f: *const Features) void {
        @memset(out, 0);
        for (f.eyes) |eye| if (eye) |e| s.fill(out, e.points, 1.9, 1);
        for (f.brows) |brow| if (brow) |b| s.fill(out, b.points, 1.35, 1);
        s.fill(out, f.lips.points, 1.15, 1);
    }

    /// The jaw as it was found, and an arch for the forehead.
    fn outline(s: *const CloseUp, out: []f32, f: *const Features) void {
        var line: [64]Vec = undefined;
        const jaw = f.jaw.points;
        @memcpy(line[0..jaw.len], jaw);
        const a = jaw[0];
        const b = jaw[jaw.len - 1];
        const steps = 24;
        for (line[jaw.len..][0..steps], 0..) |*o, i| {
            const t = std.math.pi * @as(f32, @floatFromInt(i)) / (steps - 1);
            const along = @cos(t) / 2;
            const rise = 1.15 * f.height * @sin(t);
            o.* = .{
                .x = (a.x + b.x) / 2 + (b.x - a.x) * along + f.up.x * rise,
                .y = (a.y + b.y) / 2 + (b.y - a.y) * along + f.up.y * rise,
            };
        }
        s.fill(out, line[0 .. jaw.len + steps], 1, 1);
    }

    const Cheeks = struct { middle: [3]f32, spread: [3]f32 };

    /// The tones of the skin between the mouth and the eyes.
    fn cheeks(s: *const CloseUp, arena: std.mem.Allocator, tones: [3][]f32, f: *const Features) !Cheeks {
        const n = s.side * s.side;
        const where = try arena.alloc(f32, n);
        const other = try arena.alloc(f32, n);
        @memset(where, 0);
        s.outline(where, f);
        s.features(other, f);
        for (where, other, 0..) |*o, v, i| {
            const at: Vec = .{ .x = @as(f32, @floatFromInt(i % s.side)) + 0.5, .y = @as(f32, @floatFromInt(i / s.side)) + 0.5 };
            // 0 at the mouth and 1 at the eyes.
            const level = ((at.x - f.lips.middle.x) * f.up.x + (at.y - f.lips.middle.y) * f.up.y) / f.height;
            if (v > 0 or level < 0.25 or level > 0.85) o.* = 0;
        }
        var out: Cheeks = undefined;
        for (&out.middle, &out.spread, tones) |*m, *d, t| {
            m.* = try middleOf(arena, t, where) orelse 0;
            const off = try arena.alloc(f32, n);
            for (off, t) |*o, v| o.* = @abs(v - m.*);
            d.* = try middleOf(arena, off, where) orelse 0;
        }
        return out;
    }

    /// Whether the skin under an eye is so much darker than the cheek below it that it has to be
    /// glass, or a shadow in which nothing should be done either.
    fn sunglasses(s: *const CloseUp, arena: std.mem.Allocator, light: []const f32, f: *const Features, parts: ?*const Parts) !bool {
        // To the model only the frames of clear glasses are something else than a face.
        if (parts) |p| {
            const lens = try arena.dupe(f32, p.other);
            try s.blur(arena, lens, 0.045 * s.face.w);
            for (f.eyes) |eye| if (eye) |e| for (lens, 0..) |v, i| {
                if (v > 0.6 and std.math.hypot(@as(f32, @floatFromInt(i % s.side)) - e.middle.x, @as(f32, @floatFromInt(i / s.side)) - e.middle.y) < 0.28 * f.height) return true;
            };
        }
        for (f.eyes) |eye| if (eye) |e| {
            const w = e.width();
            const under = s.meanAround(light, .{ .x = e.middle.x - f.up.x * 0.45 * w, .y = e.middle.y - f.up.y * 0.45 * w }, 0.3 * w);
            const cheek = s.meanAround(light, .{ .x = e.middle.x - f.up.x * 1.5 * w, .y = e.middle.y - f.up.y * 1.5 * w }, 0.4 * w);
            if (under - cheek < @log2(0.06)) return true;
        };
        return false;
    }
    fn meanAround(s: *const CloseUp, data: []const f32, at: Vec, radius: f32) f32 {
        var sum: f32 = 0;
        var n: f32 = 0;
        const size: f32 = @floatFromInt(s.side);
        const r = @max(1, radius);
        const x0: usize = @intFromFloat(std.math.clamp(at.x - r, 0, size));
        const x1: usize = @intFromFloat(std.math.clamp(at.x + r + 1, 0, size));
        const y0: usize = @intFromFloat(std.math.clamp(at.y - r, 0, size));
        const y1: usize = @intFromFloat(std.math.clamp(at.y + r + 1, 0, size));
        for (y0..y1) |y| for (x0..x1) |x| {
            if (std.math.hypot(@as(f32, @floatFromInt(x)) + 0.5 - at.x, @as(f32, @floatFromInt(y)) + 0.5 - at.y) > r) continue;
            sum += data[y * s.side + x];
            n += 1;
        };
        return if (n > 0) sum / n else 0;
    }

    /// Three times an average is about as soft as a bell.
    fn blur(s: *const CloseUp, arena: std.mem.Allocator, data: []f32, radius: f32) !void {
        const room = try arena.alloc(f32, data.len);
        for (0..3) |_| sky.blur(data, room, s.side, @max(1, @as(usize, @intFromFloat(radius))));
    }

    /// Sets what is inside a line around its middle, made larger by `grow`.
    fn fill(s: *const CloseUp, out: []f32, line: []const Vec, grow: f32, value: f32) void {
        if (line.len < 3) return;
        const mid = centerOf(line);
        var p: [64]Vec = undefined;
        for (p[0..line.len], line) |*o, v| o.* = .{ .x = mid.x + (v.x - mid.x) * grow, .y = mid.y + (v.y - mid.y) * grow };
        for (0..s.side) |j| {
            const y = @as(f32, @floatFromInt(j)) + 0.5;
            var cuts: [64]f32 = undefined;
            var n: usize = 0;
            for (p[0..line.len], 0..) |a, i| {
                const b = p[(i + 1) % line.len];
                if ((a.y <= y) == (b.y <= y)) continue;
                cuts[n] = a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x);
                n += 1;
            }
            std.mem.sort(f32, cuts[0..n], {}, std.sort.asc(f32));
            var k: usize = 0;
            while (k + 1 < n) : (k += 2) {
                const size: f32 = @floatFromInt(s.side);
                const from: usize = @intFromFloat(std.math.clamp(@ceil(cuts[k] - 0.5), 0, size));
                const to: usize = @intFromFloat(std.math.clamp(@ceil(cuts[k + 1] - 0.5), 0, size));
                if (to > from) @memset(out[j * s.side ..][from..to], value);
            }
        }
    }
};

const Line = struct {
    points: []const Vec,
    middle: Vec,

    fn of(points: []const Vec) Line {
        return .{ .points = points, .middle = centerOf(points) };
    }
    fn width(l: Line) f32 {
        var most: f32 = 0;
        for (l.points) |a| for (l.points) |b| {
            most = @max(most, std.math.hypot(a.x - b.x, a.y - b.y));
        };
        return most;
    }
    /// How high it is for its width.
    fn flat(l: Line) f32 {
        var area: f32 = 0;
        for (l.points, 0..) |a, i| {
            const b = l.points[(i + 1) % l.points.len];
            area += a.x * b.y - b.x * a.y;
        }
        const w = l.width();
        return if (w > 0) @abs(area) / 2 / (w * w) else 0;
    }
};

/// The points of a face, without those of what can't be seen.
const Features = struct {
    /// The left one in the picture first.
    eyes: [2]?Line,
    brows: [2]?Line,
    lips: Line,
    mouth: Line,
    jaw: Line,
    /// From the mouth to between the eyes, and how far that is.
    up: Vec,
    height: f32,

    fn of(p: *const c.FcFacePoints, yaw: f32) Features {
        const line = struct {
            fn line(q: *const c.FcFacePoints, part: usize) Line {
                const points: [*]const Vec = @ptrCast(&q.xy[0]);
                return .of(points[@intCast(q.from[part])..@intCast(q.from[part + 1])]);
            }
        }.line;
        var out: Features = .{
            .eyes = .{ line(p, c.FC_FACE_LEFT_EYE), line(p, c.FC_FACE_RIGHT_EYE) },
            .brows = .{ line(p, c.FC_FACE_LEFT_BROW), line(p, c.FC_FACE_RIGHT_BROW) },
            .lips = line(p, c.FC_FACE_LIPS),
            .mouth = line(p, c.FC_FACE_MOUTH),
            .jaw = line(p, c.FC_FACE_JAW),
            .up = undefined,
            .height = undefined,
        };
        const a = out.eyes[0].?.middle;
        const b = out.eyes[1].?.middle;
        const d: Vec = .{ .x = (a.x + b.x) / 2 - out.lips.middle.x, .y = (a.y + b.y) / 2 - out.lips.middle.y };
        out.height = @max(1, std.math.hypot(d.x, d.y));
        out.up = .{ .x = d.x / out.height, .y = d.y / out.height };
        if (@abs(yaw) > turned) {
            const far: usize = if (yaw < 0) 0 else 1;
            out.eyes[far] = null;
            out.brows[far] = null;
        }
        return out;
    }
};

fn centerOf(points: []const Vec) Vec {
    var sum: Vec = .{ .x = 0, .y = 0 };
    for (points) |p| {
        sum.x += p.x;
        sum.y += p.y;
    }
    const n: f32 = @floatFromInt(@max(1, points.len));
    return .{ .x = sum.x / n, .y = sum.y / n };
}

/// The median of `data` where `where` is set. Null if that is nearly nowhere.
fn middleOf(arena: std.mem.Allocator, data: []const f32, where: []const f32) !?f32 {
    const some = try arena.alloc(f32, data.len);
    var n: usize = 0;
    for (data, where) |v, w| if (w > 0.5) {
        some[n] = v;
        n += 1;
    };
    return if (n < 12) null else rank(some[0..n], 0.5);
}

/// Sorts.
fn rank(data: []f32, share: f32) f32 {
    if (data.len == 0) return 0;
    std.mem.sort(f32, data, {}, std.sort.asc(f32));
    return data[@intFromFloat(@as(f32, @floatFromInt(data.len - 1)) * share)];
}

/// 0 at `from` and 1 at `to`, which may be less.
fn ramp(x: f32, from: f32, to: f32) f32 {
    const t = std.math.clamp((x - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

/// One map of all faces, no larger than they are together.
fn gather(gpa: std.mem.Allocator, ask: *const Ask, fine: *const sky.Fine, all: *const people.Faces, seen: []const Seen, feature: Feature, with_model: bool) !Answer {
    const to_source = ask.to_frame.inverse();
    const aw: f32 = @floatFromInt(all.w);
    const ah: f32 = @floatFromInt(all.h);
    const toSource = struct {
        fn at(a: *const Ask, t: Projection, x: f32, y: f32) Vec {
            return t.apply(.{ .x = a.frame.x0 + x * a.frame.width(), .y = a.frame.y0 + y * a.frame.height() });
        }
    }.at;
    var box: Rect = .{ .x0 = std.math.inf(f32), .y0 = std.math.inf(f32), .x1 = -std.math.inf(f32), .y1 = -std.math.inf(f32) };
    for (seen) |*s| {
        const size = @as(f32, @floatFromInt(s.side)) * s.unit;
        for ([_]f32{ 0, size }) |x| for ([_]f32{ 0, size }) |y| {
            const p = toSource(ask, to_source, (s.corner.x + x) / aw, (s.corner.y + y) / ah);
            box = .{ .x0 = @min(box.x0, p.x), .y0 = @min(box.y0, p.y), .x1 = @max(box.x1, p.x), .y1 = @max(box.y1, p.y) };
        };
    }
    // Outside the picture there is nothing.
    box = .{ .x0 = @max(box.x0, ask.box.x0), .y0 = @max(box.y0, ask.box.y0), .x1 = @min(box.x1, ask.box.x1), .y1 = @min(box.y1, ask.box.y1) };
    const step = @max(raster, fine.step);
    const w: usize = @max(2, @as(usize, @intFromFloat(@max(0, box.width()) / step)) + 1);
    const h: usize = @max(2, @as(usize, @intFromFloat(@max(0, box.height()) / step)) + 1);
    box.x1 = box.x0 + @as(f32, @floatFromInt(w - 1)) * step;
    box.y1 = box.y0 + @as(f32, @floatFromInt(h - 1)) * step;

    const out = try gpa.alloc(f32, w * h);
    defer gpa.free(out);
    const parts = try gpa.alloc(u8, w * h);
    defer gpa.free(parts);
    const Work = struct {
        ask: *const Ask,
        seen: []const Seen,
        /// Of everybody, if what is found may be somebody else's.
        others: []const c.FcFace,
        box: Rect,
        step: f32,
        w: usize,
        aw: f32,
        ah: f32,
        out: []f32,
        parts: []u8,
        /// No other face is nearer.
        fn belongs(j: *const @This(), x: f32, y: f32, away: f32) bool {
            for (j.others) |f| if (people.Oval.of(f).distance(x, y) < away - 1e-4) return false;
            return true;
        }
        fn rows(j: *const @This(), from: usize, to: usize) void {
            for (from..to) |y| for (0..j.w) |x| {
                const p = j.ask.to_frame.apply(.{ .x = j.box.x0 + @as(f32, @floatFromInt(x)) * j.step, .y = j.box.y0 + @as(f32, @floatFromInt(y)) * j.step });
                const px = (p.x - j.ask.frame.x0) / j.ask.frame.width() * j.aw;
                const py = (p.y - j.ask.frame.y0) / j.ask.frame.height() * j.ah;
                var most: f32 = 0;
                var nearest: f32 = 1.3;
                var whose: u8 = 0;
                for (j.seen, 1..) |*s, number| {
                    const size: f32 = @floatFromInt(s.side);
                    const u = (px - s.corner.x) / s.unit;
                    const v = (py - s.corner.y) / s.unit;
                    if (!(u > 0 and v > 0 and u < size and v < size)) continue;
                    const cover = people.between(s.cover, s.side, s.side, u - 0.5, v - 0.5);
                    const away = people.Oval.of(s.face).distance(px, py);
                    if (cover > 0 and j.belongs(px, py, away)) {
                        if (cover > most and nearest >= 1.3) whose = @intCast(number);
                        most = @max(most, cover);
                    }
                    // The whole face can be clicked, whatever was found in it.
                    if (away < nearest) {
                        nearest = away;
                        whose = @intCast(number);
                    }
                }
                j.out[y * j.w + x] = most;
                j.parts[y * j.w + x] = whose;
            };
        }
    };
    parallel.balanced(h, &Work{ .ask = ask, .seen = seen, .others = if (with_model and feature != .eyes and feature != .brows) all.faces else &.{}, .box = box, .step = step, .w = w, .aw = aw, .ah = ah, .out = out, .parts = parts }, Work.rows);
    var sum: f64 = 0;
    for (out) |v| sum += v;
    var name: [64]u8 = @splat(0);
    c.fc_people_name(if (feature == .hair) c.FC_VISION_FACES else c.FC_VISION_FEATURES, &name, name.len);
    const vision = std.mem.sliceTo(&name, 0);
    var both: [128]u8 = undefined;
    const by = if (with_model) try std.fmt.bufPrint(&both, "{s}+{s}", .{ vision, models.nameOf(model()).slice() }) else vision;
    var list: [Crowd.most]crowd.Person = undefined;
    for (list[0..seen.len], seen) |*o, *s| {
        const p = toSource(ask, to_source, s.face.x / aw, s.face.y / ah);
        o.* = .{ .x = @round(p.x), .y = @round(p.y) };
    }
    return .{ .found = .{ .place = .{
        .where = .{ .box = box, .map = try .pack(gpa, w, h, out), .model = models.Name.from(by) orelse models.Name.from(vision).? },
        .crowd = try .of(gpa, list[0..seen.len], parts, w, h),
    }, .share = @floatCast(sum / @as(f64, @floatFromInt(out.len))) } };
}

// ------------------------------------------------------------------ tests

const testing = std.testing;

const Drawn = struct {
    close: CloseUp,
    points: c.FcFacePoints,
};

/// A face that is drawn: skin, two blue eyes under dark brows, and an open mouth whose lips are
/// red and whose teeth are white above and dark below. `shade` is how dark the skin is.
fn draw(arena: std.mem.Allocator, colored: bool, shade: f32) !Drawn {
    const side = 480;
    const n = side * side;
    var out: Drawn = .{ .close = .{
        .side = side,
        .corner = .{ .x = 0, .y = 0 },
        .unit = 1,
        .rgba = &.{},
        .light = .{ try arena.alloc(f32, n), try arena.alloc(f32, n), try arena.alloc(f32, n) },
        .person = try arena.alloc(f32, n),
        .face = .{ .x = 240, .y = 240, .w = 200, .h = 200, .roll = 0, .yaw = 0 },
    }, .points = undefined };
    @memset(out.close.person, 1);
    const ring = struct {
        fn ring(p: *c.FcFacePoints, part: usize, at: *usize, x: f32, y: f32, a: f32, b: f32, from: f32, to: f32, count: usize) void {
            p.from[part] = @intCast(at.*);
            for (0..count) |i| {
                const t = std.math.lerp(from, to, @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count)));
                p.xy[at.*] = .{ x + a * @cos(t), y + b * @sin(t) };
                at.* += 1;
            }
            p.from[part + 1] = @intCast(at.*);
        }
    }.ring;
    const turn = 2 * std.math.pi;
    var at: usize = 0;
    ring(&out.points, c.FC_FACE_LEFT_EYE, &at, 195, 210, 16, 7, 0, turn, 8);
    ring(&out.points, c.FC_FACE_RIGHT_EYE, &at, 285, 210, 16, 7, 0, turn, 8);
    ring(&out.points, c.FC_FACE_LEFT_BROW, &at, 195, 180, 22, 5, 0, turn, 8);
    ring(&out.points, c.FC_FACE_RIGHT_BROW, &at, 285, 180, 22, 5, 0, turn, 8);
    ring(&out.points, c.FC_FACE_LIPS, &at, 240, 300, 34, 20, 0, turn, 12);
    ring(&out.points, c.FC_FACE_MOUTH, &at, 240, 300, 18, 9, 0, turn, 8);
    ring(&out.points, c.FC_FACE_JAW, &at, 240, 210, 100, 140, std.math.pi, 0, 17);
    for (0..n) |i| {
        const x = @as(f32, @floatFromInt(i % side)) + 0.5;
        const y = @as(f32, @floatFromInt(i / side)) + 0.5;
        const in = struct {
            fn in(px: f32, py: f32, mx: f32, my: f32, a: f32, b: f32) bool {
                return std.math.hypot((px - mx) / a, (py - my) / b) < 1;
            }
        }.in;
        var v = [3]f32{ 0.6, 0.38, 0.28 };
        for (&v) |*k| k.* *= shade;
        if (in(x, y, 195, 180, 22, 5) or in(x, y, 285, 180, 22, 5)) v = .{ 0.02 * shade, 0.015 * shade, 0.01 * shade };
        if (in(x, y, 195, 210, 16, 7) or in(x, y, 285, 210, 16, 7)) v = .{ 0.2, 0.25, 0.4 };
        if (in(x, y, 240, 300, 34, 20)) v = .{ 0.4 * shade, 0.16 * shade, 0.14 * shade };
        if (in(x, y, 240, 300, 26, 13)) v = if (y < 300) .{ 0.6, 0.56, 0.45 } else .{ 0.02, 0.01, 0.01 };
        if (!in(x, y, 240, 220, 110, 160)) v = .{ 0.1, 0.3, 0.05 };
        if (!colored) v = @splat(0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]);
        for (out.close.light, v) |p, k| p[i] = k;
    }
    return out;
}

test "each feature is found where it is, on any skin and without color" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    for ([_]bool{ true, false }) |colored| for ([_]f32{ 1, 0.25 }) |shade| {
        defer _ = arena_state.reset(.retain_capacity);
        const arena = arena_state.allocator();
        const d = try draw(arena, colored, shade);
        const f: Features = .of(&d.points, 0);
        // The cheek, an eye, a brow, teeth, the dark of the mouth, a lip, and beside the face.
        const spots = [_][2]usize{ .{ 190, 260 }, .{ 195, 210 }, .{ 285, 180 }, .{ 240, 294 }, .{ 240, 306 }, .{ 240, 316 }, .{ 60, 240 } };
        for ([_]Feature{ .skin, .eyes, .brows, .teeth }, 0..) |feature, own| {
            const cover = (try d.close.sort(arena, feature, &f, null)).?;
            for (spots, 0..) |q, i| {
                const v = cover[q[1] * d.close.side + q[0]];
                if (i == own) try testing.expect(v > 0.7) else try testing.expect(v < 0.2);
            }
        }
    };
}

test "what can't be seen is left out" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var d = try draw(arena, true, 1);
    // The far eye, which the nose hides.
    for ([_]f32{ -0.8, 0.8 }) |yaw| {
        const cover = (try d.close.sort(arena, .eyes, &.of(&d.points, yaw), null)).?;
        const left = cover[210 * d.close.side + 195];
        const right = cover[210 * d.close.side + 285];
        try testing.expect(if (yaw < 0) left == 0 and right > 0.7 else left > 0.7 and right == 0);
    }
    var f: Features = .of(&d.points, 0);
    try testing.expect((try d.close.sort(arena, .teeth, &f, null)) != null);
    // A mouth that is closed, though something white is there.
    const open = f.mouth;
    f.mouth = .of(&.{ .{ .x = 222, .y = 300 }, .{ .x = 240, .y = 302 }, .{ .x = 258, .y = 300 }, .{ .x = 240, .y = 298 } });
    try testing.expectEqual(null, try d.close.sort(arena, .teeth, &f, null));
    f.mouth = open;
    // One where only lips show.
    for (0..d.close.side * d.close.side) |i| {
        const x = @as(f32, @floatFromInt(i % d.close.side)) - 240;
        const y = @as(f32, @floatFromInt(i / d.close.side)) - 300;
        if (std.math.hypot(x / 34, y / 20) < 1) for (d.close.light, [3]f32{ 0.4, 0.16, 0.14 }) |p, k| {
            p[i] = k;
        };
        // Sunglasses.
        if (y > -115 and y < -70 and @abs(x) < 80) for (d.close.light) |p| {
            p[i] = 0.004;
        };
    }
    try testing.expectEqual(null, try d.close.sort(arena, .teeth, &f, null));
    try testing.expectEqual(null, try d.close.sort(arena, .eyes, &f, null));
    try testing.expectEqual(null, try d.close.sort(arena, .brows, &f, null));
    try testing.expect((try d.close.sort(arena, .skin, &f, null)) != null);
}

/// What the model would say about a drawn face: face in an oval and hair around it above.
fn drawParts(arena: std.mem.Allocator, side: usize) !Parts {
    const n = side * side;
    const out: Parts = .{ .hair = try arena.alloc(f32, n), .face = try arena.alloc(f32, n), .other = try arena.alloc(f32, n) };
    for (out.hair, out.face, out.other, 0..) |*h, *f, *o, i| {
        const x = @as(f32, @floatFromInt(i % side)) + 0.5 - 240;
        const y = @as(f32, @floatFromInt(i / side)) + 0.5 - 220;
        f.* = if (std.math.hypot(x / 110, y / 160) < 1) 1 else 0;
        h.* = if (f.* == 0 and y < 0 and std.math.hypot(x / 150, y / 200) < 1) 1 else 0;
        o.* = 0;
    }
    return out;
}

test "the model shows how far a face reaches, and glasses" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try draw(arena, true, 1);
    const side = d.close.side;
    const f: Features = .of(&d.points, 0);
    const p = try drawParts(arena, side);
    try testing.expect(p.recognized(&d.close));
    // High on the forehead, where the points say nothing.
    const high = 75 * side + 240;
    try testing.expect((try d.close.sort(arena, .skin, &f, null)).?[high] < 0.1);
    const skin = (try d.close.sort(arena, .skin, &f, &p)).?;
    try testing.expect(skin[high] > 0.7 and skin[260 * side + 190] > 0.7);
    try testing.expect(skin[210 * side + 195] < 0.2 and skin[20 * side + 240] < 0.05);
    try testing.expect((try d.close.sort(arena, .eyes, &f, &p)) != null);
    // Glass over the eyes, however light it is, and frames over the brows.
    for (p.other, p.face, 0..) |*o, *v, i| {
        const y = i / side;
        if (y > 170 and y < 235 and i % side > 160 and i % side < 320) {
            o.* = 1;
            v.* = 0;
        }
    }
    try testing.expectEqual(null, try d.close.sort(arena, .eyes, &f, &p));
    try testing.expect((try d.close.sort(arena, .skin, &f, &p)).?[225 * side + 240] < 0.1);
    // Something that it takes for no face at all.
    @memset(p.face, 0);
    @memset(p.other, 0);
    try testing.expect(!p.recognized(&d.close));
}

test "a beard is found on a face that has one, in any color" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    for ([_]bool{ true, false }) |colored| for ([_]f32{ 1, 0.25 }) |shade| {
        defer _ = arena_state.reset(.retain_capacity);
        const arena = arena_state.allocator();
        const d = try draw(arena, colored, shade);
        const side = d.close.side;
        const f: Features = .of(&d.points, 0);
        const p = try drawParts(arena, side);
        try testing.expectEqual(null, try d.close.sort(arena, .beard, &f, &p));
        for (0..side * side) |i| {
            const x = @as(f32, @floatFromInt(i % side)) - 240;
            const y = @as(f32, @floatFromInt(i / side));
            if (y < 275 or p.face[i] == 0 or std.math.hypot(x / 34, (y - 300) / 20) < 1) continue;
            for (d.close.light, if (colored) [3]f32{ 0.05, 0.04, 0.035 } else @as([3]f32, @splat(0.04))) |q, k| q[i] = k * shade;
        }
        const beard = (try d.close.sort(arena, .beard, &f, &p)).?;
        try testing.expect(beard[345 * side + 240] > 0.7);
        // The cheek, the lips, the neck, and the hair.
        for ([_]usize{ 240 * side + 190, 300 * side + 240, 420 * side + 240, 40 * side + 240 }) |i| try testing.expect(beard[i] < 0.15);
    };
}

test "hair is that of this head, and also what is long" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const d = try draw(arena, true, 1);
    const side = d.close.side;
    const near = try drawParts(arena, side);
    // Twice as much around it, in as many pixels.
    var wide = d.close;
    wide.unit = 2;
    wide.corner = .{ .x = -240, .y = -240 };
    wide.face = .{ .x = 240, .y = 240, .w = 100, .h = 100, .roll = 0, .yaw = 0 };
    const far = try drawParts(arena, side);
    const in = struct {
        fn in(x: usize, y: usize, x0: usize, y0: usize, x1: usize, y1: usize) bool {
            return x >= x0 and y >= y0 and x < x1 and y < y1;
        }
    }.in;
    for (far.hair, 0..) |*h, i| {
        const x = i % side;
        const y = i / side;
        // A head of hair down to the waist, and somebody else's.
        h.* = if (in(x, y, 165, 130, 315, 180) or in(x, y, 165, 180, 180, 400) or in(x, y, 400, 130, 460, 300)) 1 else 0;
        for (wide.light) |p| p[i] = if (h.* > 0) 0.05 else 0.5;
    }
    for (near.hair, 0..) |*h, i| h.* = if (in(i % side, i / side, 90, 20, 390, 120) or in(i % side, i / side, 90, 120, 120, side)) 1 else 0;
    const hair = (try hairOf(arena, &d.close, &near, &wide, &far)).?;
    try testing.expect(hair[150 * side + 240] > 0.8);
    try testing.expect(hair[380 * side + 172] > 0.6);
    try testing.expect(hair[200 * side + 430] == 0);
    try testing.expect(hair[240 * side + 240] < 0.1);
    @memset(near.hair, 0);
    @memset(far.hair, 0);
    try testing.expectEqual(null, try hairOf(arena, &d.close, &near, &wide, &far));
}
