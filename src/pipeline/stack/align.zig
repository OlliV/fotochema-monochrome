//! Where the pictures of a focus stack lie to each other. Focusing changes how large things are,
//! and a camera moves a little between pictures, so each has a shift, a size and a turn of its own.
//!
//! Pictures focused far apart have little that is sharp in both, so each is only compared with
//! those most like it, and all places are then found together. No order is assumed.
const std = @import("std");
const match = @import("../stitch/match.zig");
const solve = @import("../stitch/solve.zig");
const Progress = @import("../../core/progress.zig").Progress;
const Pose = solve.Pose;
const Match = solve.Match;
const Allocator = std.mem.Allocator;

/// With how many others each is compared at least, if there are as many.
const neighbours = 6;
/// Pairs less alike than this, with a weight as in `match.Link`, have little to do with each other.
const least_alike = 0.1;
/// A pair needs this many places that agree.
const least_places = 6;

/// Finds `poses`, and which pictures are `used`: the largest group that fits together. The poses
/// of the others mean nothing. The stages end at `to`.
pub fn find(gpa: Allocator, all: []const match.Evidence, progress: *Progress, to: [2]u32, poses: []Pose, used: []bool) !solve.Rest {
    const links = try match.links(gpa, all, progress, to[0]);
    defer gpa.free(links);
    std.mem.sort(match.Link, links, {}, struct {
        fn before(_: void, a: match.Link, b: match.Link) bool {
            return a.weight() > b.weight();
        }
    }.before);
    const group = try gpa.alloc(u16, all.len);
    defer gpa.free(group);
    const count = try gpa.alloc(u16, all.len);
    defer gpa.free(count);
    alone(group);
    @memset(count, 0);
    @memset(poses, .{});
    var pairs: std.ArrayList([2]u16) = .empty;
    defer pairs.deinit(gpa);
    for (links) |l| {
        if (l.weight() < least_alike) break;
        const a, const b = l.pair;
        const new = group[a] != group[b];
        if (new) {
            // All of the second's group comes along.
            const dx = poses[a].x + l.by[0] - poses[b].x;
            const dy = poses[a].y + l.by[1] - poses[b].y;
            for (group, poses) |g, *p| if (g == group[b]) {
                p.x += dx;
                p.y += dy;
            };
            join(group, a, b);
        }
        if (new or count[a] < neighbours or count[b] < neighbours) {
            count[a] += 1;
            count[b] += 1;
            try pairs.append(gpa, l.pair);
        }
    }
    largest(group, used);
    var rest: solve.Rest = .{};
    // A second time from where they really are, as the edges of those that differ in size are
    // far from where a shift alone puts them.
    for (0..2) |round| {
        const half = to[0] + (to[1] - to[0]) / 2;
        const found = try match.matches(gpa, all, @as([]const Pose, poses), pairs.items, progress, if (round == 0) half else to[1]);
        defer gpa.free(found);
        rest = try place(gpa, found, group, poses, used);
    }
    return rest;
}

/// Solves for the largest group that is connected by enough matches.
fn place(gpa: Allocator, found: []Match, group: []u16, poses: []Pose, used: []bool) !solve.Rest {
    const n = poses.len;
    const index = try gpa.alloc(u16, n);
    defer gpa.free(index);
    const few = try gpa.alloc(Pose, n);
    defer gpa.free(few);
    var left = found;
    // Once more, by what agreed.
    var rest: solve.Rest = .{};
    for (0..2) |_| {
        left = try sure(gpa, left, n, group);
        largest(group, used);
        var m: u16 = 0;
        for (index, used) |*i, u| if (u) {
            i.* = m;
            m += 1;
        };
        if (m < 2) return error.Singular;
        var len: usize = 0;
        for (left) |x| if (used[x.pair[0]] and used[x.pair[1]]) {
            left[len] = x;
            left[len].pair = .{ index[x.pair[0]], index[x.pair[1]] };
            len += 1;
        };
        left = left[0..len];
        rest = try solve.place(gpa, left, few[0..m]);
        for (poses, used, index) |*p, u, i| if (u) {
            p.* = few[i];
        };
        // Back to their own numbers.
        for (left) |*x| for (&x.pair) |*k| {
            for (used, index, 0..) |u, i, own| if (u and i == k.*) {
                k.* = @intCast(own);
                break;
            };
        };
    }
    return rest;
}

/// Moves the matches that are good, of pairs with enough of them, to the front, and returns
/// those. `group` is what they connect.
fn sure(gpa: Allocator, all: []Match, n: usize, group: []u16) ![]Match {
    const count = try gpa.alloc(u32, n * n);
    defer gpa.free(count);
    @memset(count, 0);
    for (all) |m| if (m.good) {
        count[@as(usize, m.pair[0]) * n + m.pair[1]] += 1;
    };
    alone(group);
    var len: usize = 0;
    for (all) |m| {
        if (!m.good or count[@as(usize, m.pair[0]) * n + m.pair[1]] < least_places) continue;
        join(group, m.pair[0], m.pair[1]);
        all[len] = m;
        len += 1;
    }
    return all[0..len];
}

fn alone(group: []u16) void {
    for (group, 0..) |*g, i| g.* = @intCast(i);
}

fn join(group: []u16, a: u16, b: u16) void {
    const to = group[a];
    const from = group[b];
    for (group) |*g| if (g.* == from) {
        g.* = to;
    };
}

fn largest(group: []const u16, used: []bool) void {
    var best: u16 = 0;
    var most: usize = 0;
    for (0..group.len) |i| {
        const n = std.mem.countScalar(u16, group, @intCast(i));
        if (n > most) {
            most = n;
            best = @intCast(i);
        }
    }
    for (used, group) |*u, g| u.* = g == best;
}

/// The one that shows the least, as the others then reach its edges.
pub fn closest(poses: []const Pose, used: []const bool) usize {
    var best: ?usize = null;
    for (poses, used, 0..) |p, u, i| if (u and (best == null or p.size() < poses[best.?].size())) {
        best = i;
    };
    return best.?;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "places come from matches, and what doesn't belong is left out" {
    const gpa = testing.allocator;
    const real = [_]Pose{ .{}, .{ .a = 1.01, .b = 0.001, .x = 12, .y = -7 }, .{ .a = 1.02, .x = 20, .y = 3 }, .{} };
    var all: std.ArrayList(Match) = .empty;
    defer all.deinit(gpa);
    for ([_][2]u16{ .{ 0, 1 }, .{ 1, 2 } }) |pair| for (0..8) |y| for (0..8) |x| {
        const at = [2]f64{ @as(f64, @floatFromInt(x)) * 400 - 1400, @as(f64, @floatFromInt(y)) * 300 - 1050 };
        // Some moved on their own.
        const off: f64 = if ((x + y * 3) % 7 == 0) 40 else 0;
        try all.append(gpa, .{ .pair = pair, .at = .{ real[pair[0]].from(at), real[pair[1]].from(.{ at[0] + off, at[1] }) } });
    };
    // Too few to believe.
    try all.append(gpa, .{ .pair = .{ 0, 3 }, .at = .{ .{ 0, 0 }, .{ 500, 0 } } });
    var poses: [4]Pose = @splat(.{});
    var used: [4]bool = undefined;
    var group: [4]u16 = undefined;
    const rest = try place(gpa, all.items, &group, &poses, &used);
    try testing.expectEqual([4]bool{ true, true, true, false }, used);
    try testing.expect(rest.median < 0.05);
    try testing.expectEqual(0, closest(&poses, &used));
    for ([_][2]f64{ .{ -1500, 900 }, .{ 1200, -800 } }) |at| {
        const want = real[2].from(real[0].to(at));
        const got = poses[2].from(poses[0].to(at));
        for (want, got) |a, b| try testing.expectApproxEqAbs(a, b, 0.1);
    }
}
