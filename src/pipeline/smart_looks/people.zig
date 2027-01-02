//! Finds the people in a picture and their faces, for Smart looks.
//!
//! macOS does the finding (src/platform/people.m). It gets the whole picture at up to 1536
//! pixels, with the light of the scan, whose tones fill the range however it was exposed, and
//! the colors of the small picture that is made for the sky (sky.zig). With greys alone it
//! finds fewer faces, and takes more things for people. Its edges are good enough as they are.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const Vec = geo.Vec;
const crowd = @import("crowd.zig");
const Crowd = crowd.Crowd;
const models = @import("../../platform/models.zig");
const parallel = @import("../../core/parallel.zig");
const sky = @import("sky.zig");
const thumbnail = @import("../../app/browser/thumbnail.zig");
const Projection = @import("../../core/geometry/warp.zig").Projection;
const Ask = sky.Ask;
const Answer = sky.Answer;

const long = 1536;
const most_faces = Crowd.most;
/// Less than this part of the picture is most likely something else.
const least = 0.003;

/// Any thread.
pub fn find(gpa: std.mem.Allocator, ask: *const Ask, faces: bool) Answer {
    return look(gpa, ask, faces) catch .failed;
}

/// Upright, as on a screen.
const Picture = struct {
    rgba: []u8,
    w: usize,
    h: usize,

    fn of(gpa: std.mem.Allocator, ask: *const Ask) !Picture {
        const scale = @min(1, long / @max(ask.frame.width(), ask.frame.height()));
        const w: usize = @max(2, @as(usize, @intFromFloat(ask.frame.width() * scale)));
        const h: usize = @max(2, @as(usize, @intFromFloat(ask.frame.height() * scale)));
        const p: Picture = .{ .rgba = try gpa.alloc(u8, 4 * w * h), .w = w, .h = h };
        const Work = struct {
            ask: *const Ask,
            to_source: Projection,
            p: Picture,
            fn rows(j: *const @This(), from: usize, to: usize) void {
                for (from..to) |y| for (0..j.p.w) |x| {
                    const u = (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(j.p.w));
                    const v = (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(j.p.h));
                    const a = j.ask;
                    const s = j.to_source.apply(.{ .x = a.frame.x0 + u * a.frame.width(), .y = a.frame.y0 + v * a.frame.height() });
                    const bright = between(a.guide, a.w, a.h, (s.x - a.box.x0) / a.box.width() * @as(f32, @floatFromInt(a.w - 1)), (s.y - a.box.y0) / a.box.height() * @as(f32, @floatFromInt(a.h - 1)));
                    const shown = at(&a.shown, u, v);
                    const grey = @max(0.02 * 255, luminance(shown));
                    const o = j.p.rgba[4 * (y * j.p.w + x) ..][0..4];
                    for (o[0..3], shown) |*out, k| out.* = @intFromFloat(std.math.clamp(bright * @min(3, k / grey), 0, 1) * 255 + 0.5);
                    o[3] = 255;
                };
            }
        };
        parallel.balanced(h, &Work{ .ask = ask, .to_source = ask.to_frame.inverse(), .p = p }, Work.rows);
        return p;
    }
};

/// The faces in a picture and where there are people, for a closer look (features.zig).
pub const Faces = struct {
    faces: []const c.FcFace,
    cover: []const f32,
    w: usize,
    h: usize,

    pub fn of(arena: std.mem.Allocator, ask: *const Ask) !Faces {
        const p: Picture = try .of(arena, ask);
        const cover = try arena.alloc(f32, p.w * p.h);
        const heads = try arena.alloc(c.FcFace, most_faces);
        var found: c.FcPeople = .{ .faces = heads.ptr, .face_count = most_faces, .bodies = null, .body_count = 0, .whose = null };
        if (!c.fc_people_find(p.rgba.ptr, p.w, p.h, cover.ptr, &found)) return error.Failed;
        return .{ .faces = heads[0..@intCast(found.face_count)], .cover = cover, .w = p.w, .h = p.h };
    }
};

fn look(gpa: std.mem.Allocator, ask: *const Ask, faces: bool) !Answer {
    const p: Picture = try .of(gpa, ask);
    defer gpa.free(p.rgba);
    const cover = try gpa.alloc(f32, p.w * p.h);
    defer gpa.free(cover);
    const parts = try gpa.alloc(u8, p.w * p.h);
    defer gpa.free(parts);
    var heads: [most_faces]c.FcFace = undefined;
    var bodies: [most_faces]c.FcFace = undefined;
    var found: c.FcPeople = .{ .faces = &heads, .face_count = most_faces, .bodies = if (faces) null else &bodies, .body_count = most_faces, .whose = parts.ptr };
    if (!c.fc_people_find(p.rgba.ptr, p.w, p.h, cover.ptr, &found)) return .failed;
    const seen = heads[0..@intCast(found.face_count)];
    var people: [Crowd.most]Vec = undefined;
    var n: usize = 0;
    if (faces) {
        if (seen.len == 0) return .none;
        light(&ask.now, cover, parts, p.w, p.h, seen);
        n = seen.len;
        for (people[0..n], seen) |*o, f| o.* = .{ .x = f.x, .y = f.y };
    } else n = try split(gpa, p.rgba, cover, parts, p.w, p.h, seen, bodies[0..@intCast(found.body_count)], &people);
    return judge(gpa, ask, cover, parts, people[0..n], p.w, p.h, faces);
}

/// Somebody, as far as it is known where they are.
const Body = struct {
    /// Half as wide, from the head to the waist.
    x: f32,
    half: f32,
    top: f32,
    bottom: f32,
    head: Vec,
    face: ?c.FcFace = null,
    /// The number that most of them has.
    number: u8 = 0,

    /// How unlikely it is that a place is a part of them. About 1 at their sides.
    fn far(b: *const Body, x: f32, y: f32, n: u8) f32 {
        const dx = (x - b.x) / b.half;
        // Legs are below, but not much is above.
        const dy = if (y < b.top) (b.top - y) / b.half else if (y > b.bottom) (y - b.bottom) / (1.5 * (b.bottom - b.top)) else 0;
        return std.math.hypot(dx, dy) + if (n == b.number) @as(f32, 0) else 1.5;
    }
};

/// Says in `whose` which of the people each place belongs to, from 1, and where their heads are.
///
/// The numbers that come in follow the outlines of people well, but there are only four, and
/// those further back share one. Their bodies are found one by one, but only as boxes. So a
/// place belongs to the nearest body, as long as it has the number of that body. Neighbours who
/// share one are looked at again on their own, which gives them numbers that differ.
fn split(gpa: std.mem.Allocator, rgba: ?[]const u8, cover: []const f32, whose: []u8, w: usize, h: usize, faces: []const c.FcFace, boxes: []const c.FcFace, people: *[Crowd.most]Vec) !usize {
    var list: [Crowd.most]Body = undefined;
    var n: usize = 0;
    var has_face: [Crowd.most]bool = @splat(false);
    for (boxes) |b| {
        if (n == list.len) break;
        list[n] = .{ .x = b.x, .half = b.w / 2, .top = b.y - b.h / 2, .bottom = b.y + b.h / 2, .head = .{ .x = b.x, .y = b.y - 0.28 * b.h } };
        n += 1;
    }
    // Each face goes to the body whose head it is, the closest pairs first.
    var placed: [Crowd.most]bool = @splat(false);
    while (true) {
        var nearest: f32 = 1.25;
        var pair: ?[2]usize = null;
        for (faces, 0..) |f, i| for (list[0..n], 0..) |b, j| {
            const away = std.math.hypot(f.x - b.head.x, f.y - b.head.y) / b.half;
            if (placed[i] or has_face[j] or away >= nearest) continue;
            // Much too small for that body, so of somebody behind.
            if (away * b.half > 1.6 * f.w) continue;
            nearest = away;
            pair = .{ i, j };
        };
        const i, const j = pair orelse break;
        placed[i] = true;
        has_face[j] = true;
        list[j].head = .{ .x = faces[i].x, .y = faces[i].y };
        list[j].face = faces[i];
    }
    for (faces, placed[0..faces.len]) |f, done| {
        if (done or n == list.len) continue;
        list[n] = .{ .x = f.x, .half = 1.3 * f.w, .top = f.y - f.h, .bottom = f.y + 2.5 * f.h, .head = .{ .x = f.x, .y = f.y }, .face = f };
        n += 1;
    }

    // A coarser grid is enough.
    const step: usize = @max(1, @max(w, h) / 400);
    const gw = (w + step - 1) / step;
    const gh = (h + step - 1) / step;
    const numbers = try gpa.alloc(u8, 3 * gw * gh);
    defer gpa.free(numbers);
    const from = numbers[0 .. gw * gh];
    const to = numbers[gw * gh ..][0 .. gw * gh];
    const other = numbers[2 * gw * gh ..];
    const there = try gpa.alloc(bool, gw * gh);
    defer gpa.free(there);
    for (from, there, 0..) |*o, *t, i| {
        const q = @min(h - 1, i / gw * step + step / 2) * w + @min(w - 1, i % gw * step + step / 2);
        o.* = whose[q];
        t.* = cover[q] > 0.3;
    }
    const k: f32 = @floatFromInt(step);

    var kept: usize = 0;
    for (list[0..n]) |b| {
        var counts: [256]u32 = @splat(0);
        var all: u32 = 0;
        var seen: u32 = 0;
        for (there, from, 0..) |t, v, i| {
            const x = (@as(f32, @floatFromInt(i % gw)) + 0.5) * k;
            const y = (@as(f32, @floatFromInt(i / gw)) + 0.5) * k;
            if (@abs(x - b.x) > 0.5 * b.half or y < b.top or y > b.bottom) continue;
            all += 1;
            if (!t) continue;
            seen += 1;
            counts[v] += 1;
        }
        // There is nobody, by the mask, which is what counts.
        if (seen * 4 < all or seen == 0) continue;
        list[kept] = b;
        list[kept].number = @intCast(std.mem.findMax(u32, &counts));
        kept += 1;
    }
    n = kept;

    // To the nearest of them, if it is near enough.
    for (to, there, from, 0..) |*o, t, v, i| {
        o.* = 0;
        if (!t) continue;
        const x = (@as(f32, @floatFromInt(i % gw)) + 0.5) * k;
        const y = (@as(f32, @floatFromInt(i / gw)) + 0.5) * k;
        var nearest: f32 = 3.5;
        for (list[0..n], 1..) |*b, j| {
            const far = b.far(x, y, v);
            if (far < nearest) {
                nearest = far;
                o.* = @intCast(j);
            }
        }
        if (o.* == 0) o.* = rest;
    }
    if (rgba) |picture| {
        var looks: usize = 0;
        for (list[0..n], 0..) |*a, i| for (list[i + 1 .. n], i + 1..) |*b, j| {
            if (a.number != b.number or looks == most_looks) continue;
            // Only those who touch or nearly do.
            if (@abs(a.x - b.x) > 1.3 * (a.half + b.half) or a.top > b.bottom or b.top > a.bottom) continue;
            looks += 1;
            try apart(gpa, picture, w, h, a, b, .{ @intCast(i + 1), @intCast(j + 1) }, to, gw, step);
        };
    }
    // A face that was seen is in front, whatever else was said about it.
    for (to, there, 0..) |*o, t, i| {
        if (!t) continue;
        const x = (@as(f32, @floatFromInt(i % gw)) + 0.5) * k;
        const y = (@as(f32, @floatFromInt(i / gw)) + 0.5) * k;
        var nearest: f32 = 1;
        for (list[0..n], 1..) |*b, j| if (b.face) |f| {
            const away = std.math.hypot((x - f.x) / (0.55 * f.w), (y - f.y) / (0.65 * f.h));
            if (away >= nearest) continue;
            nearest = away;
            o.* = @intCast(j);
        };
    }
    // What is left are people of whom too little was seen, if there is enough of it.
    const queue = try gpa.alloc(u32, gw * gh);
    defer gpa.free(queue);
    for (0..to.len) |i| {
        if (to[i] != rest) continue;
        const number: u8 = if (n < list.len) @intCast(n + 1) else none;
        var end: usize = 1;
        queue[0] = @intCast(i);
        to[i] = number;
        var done: usize = 0;
        var sum: Vec = .{ .x = 0, .y = 0 };
        while (done < end) : (done += 1) {
            const q = queue[done];
            const x = q % gw;
            const y = q / gw;
            sum.x += @floatFromInt(x);
            sum.y += @floatFromInt(y);
            for ([_]?usize{ if (x > 0) q - 1 else null, if (x + 1 < gw) q + 1 else null, if (y > 0) q - gw else null, if (y + 1 < gh) q + gw else null }) |next| {
                const m = next orelse continue;
                if (to[m] != rest) continue;
                to[m] = number;
                queue[end] = @intCast(m);
                end += 1;
            }
        }
        if (number != none and end * 300 > to.len) {
            const size: f32 = @floatFromInt(end);
            list[n] = .{ .x = 0, .half = 1, .top = 0, .bottom = 1, .head = .{ .x = (sum.x / size + 0.5) * k, .y = (sum.y / size + 0.5) * k } };
            n += 1;
        } else for (queue[0..end]) |q| {
            to[q] = none;
        }
    }

    // Away with specks: everywhere what most around it are, also for the soft edge of people.
    for (0..3) |_| {
        for (0..gh) |y| for (0..gw) |x| {
            var counts: [256]u8 = @splat(0);
            for (y -| 2..@min(gh, y + 3)) |j| for (x -| 2..@min(gw, x + 3)) |i| {
                counts[to[j * gw + i]] += 1;
            };
            counts[0] = 0;
            counts[none] = 0;
            const most = std.mem.findMax(u8, &counts);
            other[y * gw + x] = if (counts[most] > 0) @intCast(most) else to[y * gw + x];
        };
        @memcpy(to, other);
    }
    for (to) |*v| if (v.* == none) {
        v.* = 0;
    };
    for (whose, 0..) |*o, i| o.* = if (cover[i] > 0) to[i / w / step * gw + i % w / step] else 0;

    // Nobody may be left of somebody who is behind others.
    var counts: [256]u32 = @splat(0);
    for (to) |v| counts[v] += 1;
    var names: [256]u8 = @splat(0);
    kept = 0;
    for (list[0..n], 1..) |b, j| {
        if (counts[j] * 4000 < to.len) continue;
        people[kept] = b.head;
        kept += 1;
        names[j] = @intCast(kept);
    }
    for (whose) |*o| o.* = names[o.*];
    return kept;
}
const most_looks = 12;

/// Gives each of two neighbours what is theirs, by a look at only them.
fn apart(gpa: std.mem.Allocator, rgba: []const u8, w: usize, h: usize, a: *const Body, b: *const Body, names: [2]u8, to: []u8, gw: usize, step: usize) !void {
    const left = @min(a.x - a.half, b.x - b.half);
    const right = @max(a.x + a.half, b.x + b.half);
    const top = @min(a.top, b.top);
    const bottom = @max(a.bottom, b.bottom);
    const edge = 0.08 * (right - left);
    const x0 = inside(left - edge, w);
    const x1 = inside(right + edge, w);
    const y0 = inside(top - edge, h);
    const y1 = inside(bottom + 0.3 * (bottom - top), h);
    if (x1 < x0 + 32 or y1 < y0 + 32) return;
    const whose = try gpa.alloc(u8, (x1 - x0) * (y1 - y0));
    defer gpa.free(whose);
    c.fc_people_apart(rgba[4 * (y0 * w + x0) ..].ptr, w, x1 - x0, y1 - y0, whose.ptr);

    // Theirs are the numbers around the middle of each, where the other isn't.
    var numbers: [2]u8 = undefined;
    for ([2]*const Body{ a, b }, [2]*const Body{ b, a }, &numbers) |own, other, *number| {
        var counts: [256]u32 = @splat(0);
        for (y0..y1) |y| for (x0..x1) |x| {
            const px: f32 = @floatFromInt(x);
            const py: f32 = @floatFromInt(y);
            if (@abs(px - own.x) > 0.5 * own.half or py < own.top or py > own.bottom) continue;
            if (@abs(px - other.x) < 0.5 * other.half) continue;
            if (to[y / step * gw + x / step] == 0) continue;
            counts[whose[(y - y0) * (x1 - x0) + x - x0]] += 1;
        };
        counts[0] = 0;
        number.* = @intCast(std.mem.findMax(u32, &counts));
    }
    if (numbers[0] == numbers[1] or numbers[0] == 0 or numbers[1] == 0) return;
    for (to, 0..) |*o, i| {
        if (o.* != names[0] and o.* != names[1]) continue;
        const x = i % gw * step + step / 2;
        const y = i / gw * step + step / 2;
        if (x < x0 or x >= x1 or y < y0 or y >= y1) continue;
        const v = whose[(y - y0) * (x1 - x0) + x - x0];
        for (numbers, names) |number, name| if (v == number) {
            o.* = name;
        };
    }
}
fn inside(v: f32, size: usize) usize {
    return @intFromFloat(std.math.clamp(v, 0, @as(f32, @floatFromInt(size))));
}

const rest = 255;
const none = 254;

/// From people to the light on their faces.
fn light(now: *const thumbnail.Thumb, cover: []f32, whose: []u8, w: usize, h: usize, faces: []const c.FcFace) void {
    var ovals: [most_faces]Oval = undefined;
    for (faces, ovals[0..faces.len]) |f, *o| {
        o.* = .of(f);
        o.strength = room(now, o.*, w, h);
    }
    for (cover, whose, 0..) |*v, *n, i| {
        var most: f32 = 0;
        n.* = 0;
        for (ovals[0..faces.len], 1..) |*o, j| {
            const here = o.strength * o.cover(@floatFromInt(i % w), @floatFromInt(i / w));
            if (here > most) {
                most = here;
                n.* = @intCast(j);
            }
        }
        v.* *= most;
    }
}

/// A head seen from any side, with an edge as soft as that of light.
pub const Oval = struct {
    x: f32,
    y: f32,
    a: f32,
    b: f32,
    cos: f32,
    sin: f32,
    strength: f32 = 1,

    pub fn of(f: c.FcFace) Oval {
        const cos = @cos(f.roll);
        const sin = @sin(f.roll);
        // What was found ends at the eyebrows.
        const up = 0.12 * f.h;
        return .{ .x = f.x + up * sin, .y = f.y - up * cos, .a = 0.56 * f.w, .b = 0.7 * f.h, .cos = cos, .sin = sin };
    }
    pub fn distance(o: *const Oval, x: f32, y: f32) f32 {
        const dx = x - o.x;
        const dy = y - o.y;
        return std.math.hypot((dx * o.cos + dy * o.sin) / o.a, (dy * o.cos - dx * o.sin) / o.b);
    }
    fn cover(o: *const Oval, x: f32, y: f32) f32 {
        const t = std.math.clamp((1.2 - o.distance(x, y)) / 0.6, 0, 1);
        return t * t * (3 - 2 * t);
    }
};

/// How much light a face has room for. One whose highlights are nearly white, as from a flash,
/// gets little. That goes by white alone and not by how dark the face is, so that everyone in
/// the same light gets the same, whatever their skin.
fn room(now: *const thumbnail.Thumb, o: Oval, w: usize, h: usize) f32 {
    var counts: [256]u32 = @splat(0);
    var all: u32 = 0;
    for (0..40) |j| for (0..40) |i| {
        const x = o.x + (@as(f32, @floatFromInt(i)) / 19.5 - 1) * @max(o.a, o.b);
        const y = o.y + (@as(f32, @floatFromInt(j)) / 19.5 - 1) * @max(o.a, o.b);
        const u = x / @as(f32, @floatFromInt(w));
        const v = y / @as(f32, @floatFromInt(h));
        if (o.distance(x, y) > 0.7 or u < 0 or v < 0 or u > 1 or v > 1) continue;
        counts[@intFromFloat(std.math.clamp(luminance(at(now, u, v)), 0, 255))] += 1;
        all += 1;
    };
    if (all == 0) return 1;
    var above: u32 = 0;
    var bright: usize = 255;
    while (bright > 0) : (bright -= 1) {
        above += counts[bright];
        if (above * 10 >= all) break;
    }
    return std.math.clamp((0.95 - @as(f32, @floatFromInt(bright)) / 255) / 0.25, 0.15, 1);
}

fn judge(gpa: std.mem.Allocator, ask: *const Ask, cover: []const f32, whose: []const u8, people: []const Vec, w: usize, h: usize, faces: bool) !Answer {
    const out = try gpa.alloc(f32, ask.w * ask.h);
    defer gpa.free(out);
    const parts = try gpa.alloc(u8, ask.w * ask.h);
    defer gpa.free(parts);
    var sum: f64 = 0;
    for (out, parts, 0..) |*o, *n, i| {
        const p = ask.to_frame.apply(.{
            .x = std.math.lerp(ask.box.x0, ask.box.x1, @as(f32, @floatFromInt(i % ask.w)) / @as(f32, @floatFromInt(ask.w - 1))),
            .y = std.math.lerp(ask.box.y0, ask.box.y1, @as(f32, @floatFromInt(i / ask.w)) / @as(f32, @floatFromInt(ask.h - 1))),
        });
        const x = (p.x - ask.frame.x0) / ask.frame.width() * @as(f32, @floatFromInt(w)) - 0.5;
        const y = (p.y - ask.frame.y0) / ask.frame.height() * @as(f32, @floatFromInt(h)) - 0.5;
        o.* = between(cover, w, h, x, y);
        n.* = whose[@as(usize, @intFromFloat(std.math.clamp(y + 0.5, 0, @as(f32, @floatFromInt(h - 1))))) * w + @as(usize, @intFromFloat(std.math.clamp(x + 0.5, 0, @as(f32, @floatFromInt(w - 1)))))];
        sum += o.*;
    }
    const share: f32 = @floatCast(sum / @as(f64, @floatFromInt(out.len)));
    // A face was seen as one, so it may be small.
    if (share < if (faces) 1e-5 else @as(f32, least)) return .none;
    var name: [64]u8 = @splat(0);
    c.fc_people_name(if (faces) c.FC_VISION_FACES else c.FC_VISION_PEOPLE, &name, name.len);
    var list: [Crowd.most]crowd.Person = undefined;
    const to_source = ask.to_frame.inverse();
    for (list[0..people.len], people) |*o, p| {
        const s = to_source.apply(.{ .x = ask.frame.x0 + p.x / @as(f32, @floatFromInt(w)) * ask.frame.width(), .y = ask.frame.y0 + p.y / @as(f32, @floatFromInt(h)) * ask.frame.height() });
        // Whole pixels are enough.
        o.* = .{ .x = @round(s.x), .y = @round(s.y) };
    }
    return .{ .found = .{ .place = .{
        .where = .{ .box = ask.box, .map = try .pack(gpa, ask.w, ask.h, out), .model = models.Name.from(std.mem.sliceTo(&name, 0)).? },
        .crowd = try .of(gpa, list[0..people.len], parts, ask.w, ask.h),
    }, .share = share } };
}

/// What to call what found something, which is a version of macOS. Null if it was something else.
pub fn nameOf(id: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, id, "vision-")) return null;
    return id[(std.mem.indexOf(u8, id, "macos-") orelse return null) + "macos-".len ..];
}

fn luminance(v: [3]f32) f32 {
    return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2];
}

/// A color of a small picture, 0 to 255, at a place from 0 to 1.
fn at(t: *const thumbnail.Thumb, u: f32, v: f32) [3]f32 {
    const x: usize = @intFromFloat(std.math.clamp(u, 0, 1) * @as(f32, @floatFromInt(t.w - 1)) + 0.5);
    const y: usize = @intFromFloat(std.math.clamp(v, 0, 1) * @as(f32, @floatFromInt(t.h - 1)) + 0.5);
    return t.rgb(&sky.greys()[0], x, y);
}

pub fn between(data: []const f32, w: usize, h: usize, x_: f32, y_: f32) f32 {
    const x = std.math.clamp(x_, 0, @as(f32, @floatFromInt(w - 1)));
    const y = std.math.clamp(y_, 0, @as(f32, @floatFromInt(h - 1)));
    const i: usize = @min(w - 2, @as(usize, @intFromFloat(x)));
    const j: usize = @min(h - 2, @as(usize, @intFromFloat(y)));
    const t = x - @as(f32, @floatFromInt(i));
    const upper = std.math.lerp(data[j * w + i], data[j * w + i + 1], t);
    const lower = std.math.lerp(data[(j + 1) * w + i], data[(j + 1) * w + i + 1], t);
    return std.math.lerp(upper, lower, y - @as(f32, @floatFromInt(j)));
}

// ------------------------------------------------------------------ tests

const testing = std.testing;

fn plain(gpa: std.mem.Allocator, grey: u8) !*thumbnail.Thumb {
    const t = try gpa.create(thumbnail.Thumb);
    t.* = .{ .w = 60, .h = 40, .pixels = @splat(grey) };
    return t;
}

test "light falls on the faces of people, less where there is no room for it" {
    const gpa = testing.allocator;
    const now = try plain(gpa, 110);
    defer gpa.destroy(now);
    // The right half is nearly white.
    for (now.pixels[0 .. 60 * 40], 0..) |*v, i| if (i % 60 >= 30) {
        v.* = 250;
    };
    const cover = try gpa.alloc(f32, 600 * 400);
    defer gpa.free(cover);
    for (cover, 0..) |*v, i| v.* = if (i / 600 < 210) 1 else 0;
    const whose = try gpa.alloc(u8, 600 * 400);
    defer gpa.free(whose);
    light(now, cover, whose, 600, 400, &.{ .{ .x = 150, .y = 200, .w = 80, .h = 80, .roll = 0, .yaw = 0 }, .{ .x = 450, .y = 200, .w = 80, .h = 80, .roll = 0.4, .yaw = 0 } });
    try testing.expectApproxEqAbs(1, cover[195 * 600 + 150], 1e-3);
    try testing.expectApproxEqAbs(0.15, cover[195 * 600 + 450], 1e-3);
    try testing.expectEqual(1, whose[195 * 600 + 150]);
    try testing.expectEqual(2, whose[195 * 600 + 450]);
    // Not beside the face, nor on what is no person.
    try testing.expectEqual(0, cover[195 * 600 + 300]);
    try testing.expectEqual(0, cover[220 * 600 + 150]);
}

test "people are told apart by their outlines, and by their bodies where those don't do" {
    const gpa = testing.allocator;
    const w = 800;
    const cover = try gpa.alloc(f32, w * 400);
    defer gpa.free(cover);
    const whose = try gpa.alloc(u8, w * 400);
    defer gpa.free(whose);
    // One in front with a number of their own, whose arm reaches far to the right. Behind them
    // two who share one, and somebody at the other end of whom no body was found.
    for (cover, whose, 0..) |*v, *n, i| {
        const x = i % w;
        const y = i / w;
        n.* = if (x < 200 or x < 300 and y >= 300) 1 else if (x < 400) 2 else if (x >= 700) 3 else 0;
        v.* = if (n.* == 0 or y < 20) 0 else 1;
    }
    var people: [Crowd.most]Vec = undefined;
    const n = try split(gpa, null, cover, whose, w, 400, &.{.{ .x = 250, .y = 60, .w = 40, .h = 40, .roll = 0, .yaw = 0 }}, &.{
        .{ .x = 100, .y = 200, .w = 200, .h = 360, .roll = 0, .yaw = 0 },
        .{ .x = 250, .y = 150, .w = 100, .h = 260, .roll = 0, .yaw = 0 },
        .{ .x = 350, .y = 150, .w = 100, .h = 260, .roll = 0, .yaw = 0 },
        // Nobody is here.
        .{ .x = 550, .y = 150, .w = 100, .h = 260, .roll = 0, .yaw = 0 },
    }, &people);
    try testing.expectEqual(4, n);
    for ([_][3]usize{ .{ 100, 200, 1 }, .{ 280, 350, 1 }, .{ 240, 200, 2 }, .{ 360, 200, 3 }, .{ 360, 380, 3 }, .{ 750, 200, 4 }, .{ 550, 200, 0 }, .{ 100, 5, 0 } }) |q|
        try testing.expectEqual(q[2], whose[q[1] * w + q[0]]);
    // The face that was seen, rather than where it should be.
    try testing.expectEqual(Vec{ .x = 250, .y = 60 }, people[1]);
}

test "how dark a face is makes no difference" {
    const gpa = testing.allocator;
    const o: Oval = .of(.{ .x = 30, .y = 20, .w = 20, .h = 20, .roll = 0, .yaw = 0 });
    for ([_]u8{ 20, 70, 120, 175 }) |grey| {
        const now = try plain(gpa, grey);
        defer gpa.destroy(now);
        try testing.expectEqual(1, room(now, o, 60, 40));
    }
}

test "a picture without people has none, and the macOS is named" {
    const gpa = testing.allocator;
    const ask = try sky.testAsk(gpa, true);
    defer ask.deinit(gpa);
    try testing.expect(find(gpa, ask, false) == .none);
    try testing.expect(find(gpa, ask, true) == .none);
    var name: [64]u8 = @splat(0);
    c.fc_people_name(c.FC_VISION_FACES, &name, name.len);
    const id = std.mem.sliceTo(&name, 0);
    try testing.expect(std.mem.startsWith(u8, id, "vision-faces-3-macos-"));
    try testing.expectEqual(2, std.mem.count(u8, nameOf(id).?, "."));
    try testing.expectEqual(null, nameOf("skyseg-1"));
}
