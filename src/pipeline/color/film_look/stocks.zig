//! The color looks of *Film look*: seven tables in `assets/film_looks`, which are copied into
//! the app and read from there when one is first used.
//!
//! The files are for linear light with the primaries of Rec. 709 from 0 to 1, while the light
//! here is in Fotochema Wide Gamut and has no such limits. `File.apply` converts there and
//! back, and goes on beyond the table:
//!
//! - Light above white is dimmed until its fullest channel is 1, and brightened again by as
//!   much after the table. A color keeps its hue then however bright it is, and the normal
//!   picture and the one in HDR can go through the same table.
//! - What is below 0, which is a color that Rec. 709 doesn't have, goes through the matrix
//!   that comes closest to the table, and is added to what the table makes of the rest.
//!
//! That is too much to do for every pixel, so it is done once, for a table in FWG that holds
//! all of it: `Stock`. Its steps go by the root of the light, as those of `Curves` do, and there
//! are more of them than in the files, as the two spaces lie askew. It is within 2 of 255 of
//! the file, and 0.2 on average. Tungsten has steeper curves, and is up to 7 off in strong greens
//! and teals with hardly any red, and 0.3 on average. With even steps, or those of FWG Log, it would be much further off.
const std = @import("std");
const fwg = @import("../../../core/color_science/fwg.zig");
const color_spaces = @import("../../../core/color_science/spaces.zig");
const matrices = @import("../../../core/color_science/matrix.zig");
const simd = @import("../../../core/simd.zig");
const readCube = @import("../../../resources/camera_profile/cube.zig").readCube;
const testing = std.testing;

/// The names are saved, and those of the files. A look that was shipped never changes, as
/// that would change pictures that are already edited.
pub const Name = enum {
    none,
    balanced,
    rich,
    cool,
    bright,
    faded,
    clear,
    tungsten,

    pub fn title(n: Name) []const u8 {
        return switch (n) {
            .none => "None",
            .balanced => "Balanced",
            .rich => "Rich",
            .cool => "Cool",
            .bright => "Bright",
            .faded => "Faded",
            .clear => "Clear",
            .tungsten => "Tungsten",
        };
    }
};

/// A look as it is in its file.
const File = struct {
    /// Blue the fastest and red the slowest. Black is taken away, so that it stays black.
    grid: []const [3]f32,
    n: usize,
    /// For what is below 0.
    beyond: [3][3]f32,

    fn of(gpa: std.mem.Allocator, bytes: []const u8) !File {
        const table = try readCube(gpa, bytes);
        errdefer gpa.free(table.grid);
        const grid = @constCast(table.grid);
        const black = grid[0];
        for (grid) |*v| for (v, black) |*x, b| {
            x.* -= b;
        };
        return .{ .grid = grid, .n = table.n, .beyond = nearest(grid, table.n) };
    }

    /// The matrix with the least squares of what it is off at the steps of the table.
    fn nearest(grid: []const [3]f32, n: usize) [3][3]f32 {
        var square: matrices.Matrix = @splat(@splat(0));
        var mixed: matrices.Matrix = @splat(@splat(0));
        const last: f64 = @floatFromInt(n - 1);
        for (grid, 0..) |to, i| {
            const from = [3]f64{ @as(f64, @floatFromInt(i / (n * n))) / last, @as(f64, @floatFromInt(i / n % n)) / last, @as(f64, @floatFromInt(i % n)) / last };
            for (&square, from) |*row, a| for (row, from) |*v, b| {
                v.* += a * b;
            };
            for (&mixed, to) |*row, a| for (row, from) |*v, b| {
                v.* += a * b;
            };
        }
        const exact = matrices.product(mixed, matrices.inverse(square));
        var out: [3][3]f32 = undefined;
        for (&out, exact) |*row, from| for (row, from) |*v, x| {
            v.* = @floatCast(x);
        };
        return out;
    }

    /// Linear light in FWG to the same.
    fn apply(s: *const File, wide: [3]f32) [3]f32 {
        const light = matrices.times(comptime fwg.outOf(color_spaces.srgb), wide);
        const over = @max(1, light[0], light[1], light[2]);
        var inside: [3]f32 = undefined;
        var below: [3]f32 = undefined;
        for (&inside, &below, light) |*i, *b, v| {
            i.* = @max(0, v / over);
            b.* = @min(0, v / over);
        }
        var done = between(s.grid, s.n, inside);
        for (&done, s.beyond) |*v, row| {
            v.* += row[0] * below[0] + row[1] * below[1] + row[2] * below[2];
            v.* *= over;
        }
        return matrices.times(comptime fwg.into(color_spaces.srgb), done);
    }
};

/// A look for linear light in FWG.
pub const Stock = struct {
    /// Blue the fastest and red the slowest, by the root of the light. There is one more at the
    /// end, which isn't used, as `applyLanes` reads four numbers for the three of a color.
    grid: []const [3]f32,

    pub const n = 65;

    fn of(gpa: std.mem.Allocator, file: *const File) !Stock {
        const grid = try gpa.alloc([3]f32, n * n * n + 1);
        grid[n * n * n] = @splat(0);
        for (grid[0 .. n * n * n], 0..) |*to, i| {
            var light: [3]f32 = undefined;
            for (&light, [_]usize{ i / (n * n), i / n % n, i % n }) |*v, step| {
                const root = @as(f32, @floatFromInt(step)) / (n - 1);
                v.* = root * root;
            }
            to.* = file.apply(light);
        }
        return .{ .grid = grid };
    }

    /// Linear light in FWG to the same. No channel of FWG is above the fullest of Rec. 709, so
    /// what is above 1 here is above white there, where a look goes on in proportion.
    /// Must match `film_look` in shaders.metal.
    pub fn apply(s: *const Stock, wide: [3]f32) [3]f32 {
        const over = @max(1, wide[0], wide[1], wide[2]);
        var root: [3]f32 = undefined;
        for (&root, wide) |*r, v| r.* = @sqrt(@max(0, v / over));
        var out = between(s.grid, n, root);
        for (&out) |*v| v.* *= over;
        return out;
    }

    /// The same for several pixels. The places in the table are found for all of them at once,
    /// and the three channels of each pixel are blended together, as they lie side by side.
    pub fn applyLanes(s: *const Stock, wide: [3]simd.F) [3]simd.F {
        const sp = simd.splat;
        const over = @max(sp(1), wide[0], wide[1], wide[2]);
        var corner = whole(0);
        var part: [3]simd.F = undefined;
        for (&part, wide, [3]u32{ n * n, n, 1 }) |*p, v, stride| {
            const x = @min(sp(1), @sqrt(@max(sp(0), v / over))) * sp(n - 1);
            const i = @min(whole(n - 2), @as(simd.U, @intFromFloat(x)));
            p.* = x - @as(simd.F, @floatFromInt(i));
            corner += i * whole(stride);
        }
        // The order that `between` sorts them into, in which the first of equal ones stays first.
        const first = @select(u32, (part[0] >= part[1]) & (part[0] >= part[2]), whole(n * n), @select(u32, part[1] >= part[2], whole(n), whole(1)));
        const last = @select(u32, (part[2] <= part[0]) & (part[2] <= part[1]), whole(1), @select(u32, part[1] <= part[0], whole(n), whole(n * n)));
        const by = [3]simd.F{
            @max(part[0], part[1], part[2]),
            @max(@min(part[0], part[1]), @min(@max(part[0], part[1]), part[2])),
            @min(part[0], part[1], part[2]),
        };
        const end = corner + whole(n * n + n + 1);
        const corners = [4]simd.U{ corner, corner + first, end - last, end };
        const values: []const f32 = @ptrCast(s.grid);
        var out: [3]simd.F = undefined;
        inline for (0..simd.n) |i| {
            var now: @Vector(4, f32) = values[3 * corners[0][i] ..][0..4].*;
            var sum = now;
            inline for (corners[1..], by) |at, p| {
                const next: @Vector(4, f32) = values[3 * at[i] ..][0..4].*;
                sum += @as(@Vector(4, f32), @splat(p[i])) * (next - now);
                now = next;
            }
            inline for (&out, 0..) |*o, k| o[i] = sum[k];
        }
        for (&out) |*o| o.* *= over;
        return out;
    }

    fn whole(v: u32) simd.U {
        return @splat(v);
    }

    /// As the shader has it: the steps each way, then the grid.
    pub fn forShader(s: *const Stock, gpa: std.mem.Allocator) ![]f32 {
        const out = try gpa.alloc(f32, shader_head + 3 * s.grid.len);
        out[0..shader_head].* = .{ n, 0, 0, 0 };
        @memcpy(out[shader_head..], @as([]const f32, @ptrCast(s.grid)));
        return out;
    }
    pub const shader_head = 4;
    /// What the shader gets while no look is used.
    pub const none: [shader_head]f32 = @splat(0);
};

/// Between the four corners of a tetrahedron, one edge of which is where greys are. `at` is 0
/// to 1 each way.
fn between(grid: []const [3]f32, n: usize, at: [3]f32) [3]f32 {
    const strides = [3]usize{ n * n, n, 1 };
    var corner: usize = 0;
    var part: [3]f32 = undefined;
    for (&part, at, strides) |*p, v, stride| {
        const x = @min(1, v) * @as(f32, @floatFromInt(n - 1));
        const i: usize = @min(n - 2, @as(usize, @intFromFloat(x)));
        p.* = x - @as(f32, @floatFromInt(i));
        corner += i * stride;
    }
    // From the channel that is furthest on to the one that is least.
    var order = [3]usize{ 0, 1, 2 };
    if (part[order[0]] < part[order[1]]) std.mem.swap(usize, &order[0], &order[1]);
    if (part[order[1]] < part[order[2]]) std.mem.swap(usize, &order[1], &order[2]);
    if (part[order[0]] < part[order[1]]) std.mem.swap(usize, &order[0], &order[1]);
    var now = grid[corner];
    var out = now;
    for (order) |k| {
        corner += strides[k];
        const next = grid[corner];
        for (&out, next, now) |*o, a, b| o.* += part[k] * (a - b);
        now = next;
    }
    return out;
}

/// Those that were read. Pictures are made on several threads, which all need them. Once
/// read one stays where it is, as somebody may be using it.
const Shelf = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    folder: []const u8,
    mutex: std.Io.Mutex = .init,
    there: std.EnumArray(Name, union(enum) { unread, missing, read: *Stock }) = .initFill(.unread),
};
var shared: ?Shelf = null;

/// Where the files are. Forgets those that were read.
pub fn setFolder(gpa: std.mem.Allocator, io: std.Io, folder: []const u8) void {
    close();
    shared = .{ .gpa = gpa, .io = io, .folder = gpa.dupe(u8, folder) catch return };
}

pub fn close() void {
    const s = if (shared) |*s| s else return;
    for (s.there.values) |v| if (v == .read) {
        s.gpa.free(v.read.grid);
        s.gpa.destroy(v.read);
    };
    s.gpa.free(s.folder);
    shared = null;
}

/// Null for none, and if the file can't be read.
pub fn get(name: Name) ?*const Stock {
    if (name == .none) return null;
    const s = if (shared) |*s| s else return null;
    s.mutex.lockUncancelable(s.io);
    defer s.mutex.unlock(s.io);
    const at = s.there.getPtr(name);
    if (at.* == .unread) at.* = if (read(s, name)) |stock| .{ .read = stock } else |_| .missing;
    return if (at.* == .read) at.read else null;
}

fn read(s: *const Shelf, name: Name) !*Stock {
    const file = try fileOf(s, name);
    defer s.gpa.free(file.grid);
    const out = try s.gpa.create(Stock);
    errdefer s.gpa.destroy(out);
    out.* = try .of(s.gpa, &file);
    return out;
}

fn fileOf(s: *const Shelf, name: Name) !File {
    const path = try std.fmt.allocPrint(s.gpa, "{s}/{s}.cube", .{ s.folder, @tagName(name) });
    defer s.gpa.free(path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(s.io, path, s.gpa, .limited(8 << 20));
    defer s.gpa.free(bytes);
    return .of(s.gpa, bytes);
}

// ---------------------------------------------------------------- tests

/// Where they are in the repository, which tests run in.
pub const for_tests = "assets/film_looks";

test "every look is there, keeps black, and goes on above white in proportion" {
    setFolder(testing.allocator, testing.io, for_tests);
    defer close();
    try testing.expectEqual(null, get(.none));
    var random: std.Random.DefaultPrng = .init(1);
    const r = random.random();
    for (std.enums.values(Name)[1..]) |name| {
        const s = get(name) orelse return error.Missing;
        try testing.expectEqual(s, get(name).?);
        try testing.expectEqual([3]f32{ 0, 0, 0 }, s.apply(@splat(0)));
        for (0..2000) |_| {
            // Also colors that no screen has.
            var wide: [3]f32 = undefined;
            for (&wide) |*v| v.* = 1.4 * r.float(f32) - 0.2;
            const top = @max(wide[0], wide[1], wide[2]);
            if (top < 0.05) continue;
            var white = wide;
            for (&white) |*v| v.* /= top;
            const at_white = s.apply(white);
            var bright = white;
            for (&bright) |*v| v.* *= 5;
            for (s.apply(bright), at_white) |v, w| {
                try testing.expect(std.math.isFinite(v));
                try testing.expectApproxEqAbs(5 * w, v, 2e-5);
            }
            // From the white of Rec. 709 to that of FWG, which may be a little higher, it is the
            // steps of the table that keep the proportion.
            const rgb = matrices.times(comptime fwg.outOf(color_spaces.srgb), white);
            const first = @max(rgb[0], rgb[1], rgb[2]);
            if (@min(rgb[0], rgb[1], rgb[2]) < 0) continue;
            var lower = white;
            for (&lower) |*v| v.* /= first;
            for (s.apply(lower), at_white) |v, w| try testing.expectApproxEqAbs(w, v * first, 0.01);
        }
    }
}

test "a look is what its file says, in the colors of Rec. 709 and those next to it" {
    setFolder(testing.allocator, testing.io, for_tests);
    defer close();
    const tones = @import("../../../core/color_science/srgb.zig");
    var random: std.Random.DefaultPrng = .init(2);
    const r = random.random();
    for (std.enums.values(Name)[1..]) |name| {
        const s = get(name).?;
        const file = try fileOf(&shared.?, name);
        defer testing.allocator.free(file.grid);
        try testing.expectEqual(33, file.n);
        var sum: f32 = 0;
        const count = 5000;
        for (0..count) |i| {
            var rgb: [3]f32 = undefined;
            for (&rgb) |*v| v.* = tones.toLight(r.float(f32));
            // Greys too, where it shows most.
            if (i % 4 == 0) rgb = @splat(rgb[0]);
            const wide = matrices.times(comptime fwg.into(color_spaces.srgb), rgb);
            const want = matrices.times(comptime fwg.outOf(color_spaces.srgb), file.apply(wide));
            const got = matrices.times(comptime fwg.outOf(color_spaces.srgb), s.apply(wide));
            var most: f32 = 0;
            for (want, got) |a, b| most = @max(most, @abs(tones.toTone(std.math.clamp(a, 0, 1)) - tones.toTone(std.math.clamp(b, 0, 1))));
            // Its curves are steep where a strong green has hardly any red.
            const limit: f32 = if (name != .tungsten or i % 4 == 0) 2.5 else 8;
            try testing.expect(most < limit / 255.0);
            sum += most;
        }
        try testing.expect(sum / count < 0.35 / 255.0);
    }
}

test "several pixels at once are the same to the bit" {
    setFolder(testing.allocator, testing.io, for_tests);
    defer close();
    const s = get(.rich).?;
    var random: std.Random.DefaultPrng = .init(3);
    const r = random.random();
    for (0..20000) |round| {
        var wide: [3]simd.F = undefined;
        for (&wide) |*v| inline for (0..simd.n) |i| {
            // Every other time steps of the table, where two or three are as far on, its ends,
            // and what is beyond them.
            const step: f32 = @floatFromInt(r.uintAtMost(u32, 66));
            v[i] = if (round % 2 == 0) 1.5 * r.float(f32) - 0.2 else (step - 1) * @abs(step - 1) / (64 * 64);
        };
        if (round % 8 == 3) wide[1] = wide[0];
        if (round % 8 == 5) wide[2] = wide[1];
        if (round % 8 == 7) wide = @splat(wide[0]);
        const all = s.applyLanes(wide);
        inline for (0..simd.n) |i| {
            for (s.apply(.{ wide[0][i], wide[1][i], wide[2][i] }), all) |want, v| try testing.expectEqual(want, v[i]);
        }
    }
}

test "at its steps the file is used as it is" {
    setFolder(testing.allocator, testing.io, for_tests);
    defer close();
    const file = try fileOf(&shared.?, .tungsten);
    defer testing.allocator.free(file.grid);
    // Red at 16 steps of 32, green at 4 and blue at 9.
    const at = matrices.times(comptime fwg.into(color_spaces.srgb), .{ 0.5, 0.125, 0.28125 });
    const got = matrices.times(comptime fwg.outOf(color_spaces.srgb), file.apply(at));
    for (file.grid[16 * 33 * 33 + 4 * 33 + 9], got) |want, v| try testing.expectApproxEqAbs(want, v, 1e-5);
}

test "without the files there is no look, and nothing else happens" {
    setFolder(testing.allocator, testing.io, "assets/nowhere");
    defer close();
    try testing.expectEqual(null, get(.rich));
}
