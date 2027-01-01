//! Reads tables of colors from `.cube` files.
const std = @import("std");
const color_table = @import("table.zig");
const Error = @import("table.zig").Error;
const Table = @import("table.zig").Table;
const testing = std.testing;

/// As Resolve and others write them. The file doesn't say what colors they are
/// for: they are taken to be those of Rec.709, in and out. `Settings.gamma` has
/// the curve.
pub fn readCube(gpa: std.mem.Allocator, bytes: []const u8) Error!Table {
    var n: usize = 0;
    var low: [3]f32 = @splat(0);
    var high: [3]f32 = @splat(1);
    var grid: []([3]f32) = &.{};
    errdefer gpa.free(grid);
    var count: usize = 0;
    var lines = std.mem.tokenizeAny(u8, bytes, "\r\n");
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const word = words.next() orelse continue;
        if (word[0] == '#' or std.mem.eql(u8, word, "TITLE")) continue;
        if (std.mem.eql(u8, word, "LUT_3D_SIZE")) {
            if (n > 0) return error.Damaged;
            n = std.fmt.parseInt(usize, words.next() orelse "", 10) catch return error.Damaged;
            if (n < 2 or n > color_table.most_steps) return error.Unsupported;
            grid = try gpa.alloc([3]f32, n * n * n);
        } else if (std.mem.eql(u8, word, "DOMAIN_MIN")) {
            low = try three(words.next() orelse "", &words);
        } else if (std.mem.eql(u8, word, "DOMAIN_MAX")) {
            high = try three(words.next() orelse "", &words);
        } else if (std.mem.eql(u8, word, "LUT_3D_INPUT_RANGE")) {
            low = @splat(try number(words.next() orelse ""));
            high = @splat(try number(words.next() orelse ""));
        } else if (std.mem.startsWith(u8, word, "LUT_1D")) {
            return error.Unsupported;
        } else if (std.ascii.isAlphabetic(word[0]) and !std.ascii.eqlIgnoreCase(word, "nan") and !std.ascii.eqlIgnoreCase(word, "inf")) {
            continue; // some program's own
        } else {
            if (count >= grid.len) return if (n == 0) error.NoTable else error.Damaged;
            // Red is the fastest there.
            const i = (count % n) * n * n + (count / n % n) * n + count / (n * n);
            grid[i] = try three(word, &words);
            count += 1;
        }
    }
    if (n == 0) return error.NoTable;
    if (count != grid.len) return error.Damaged;
    for (low, high) |a, b| if (!(b > a)) return error.Damaged;
    var out: Table = .init(grid, n, .srgb, .video);
    out.low = low;
    out.high = high;
    return out;
}

fn number(word: []const u8) Error!f32 {
    const v = std.fmt.parseFloat(f32, word) catch return error.Damaged;
    return if (std.math.isFinite(v)) v else error.Damaged;
}
fn three(first: []const u8, rest: anytype) Error![3]f32 {
    var out = [3]f32{ try number(first), 0, 0 };
    for (out[1..]) |*v| v.* = try number(rest.next() orelse return error.Damaged);
    return out;
}

// ---------------------------------------------------------------- tests

fn expectNear(want: [3]f32, got: [3]f32, by: f32) !void {
    for (want, got) |a, b| try testing.expectApproxEqAbs(a, b, by);
}

test "a table that changes nothing changes nothing, and highlights pass it" {
    const cube =
        \\TITLE "Same"
        \\# a comment
        \\LUT_3D_SIZE 2
        \\0 0 0
        \\1 0 0
        \\0 1 0
        \\1 1 0
        \\0 0 1
        \\1 0 1
        \\0 1 1
        \\1 1 1
    ;
    const t = try readCube(testing.allocator, cube);
    defer testing.allocator.free(t.grid);
    for ([_][3]f32{ .{ 0.18, 0.18, 0.18 }, .{ 0.5, 0.2, 0.1 }, .{ 0, 0.4, 0.02 }, .{ 2, 1.5, 1.1 } }) |v| try expectNear(v, t.apply(v), 1e-4);
}

test "red is the fastest in a cube, and what isn't one is refused" {
    // Only full red is another color.
    const t = try readCube(testing.allocator, "LUT_3D_SIZE 2\r\n0 0 0\r\n0.5 0.25 0\r\n0 1 0\r\n1 1 0\r\n0 0 1\r\n1 0 1\r\n0 1 1\r\n1 1 1\r\n");
    defer testing.allocator.free(t.grid);
    try expectNear(.{ 0.5, 0.25, 0 }, t.look(.{ 1, 0, 0 }), 1e-6);
    try expectNear(.{ 0.25, 0.125, 0 }, t.look(.{ 0.5, 0, 0 }), 1e-6);
    try testing.expectError(error.Damaged, readCube(testing.allocator, "LUT_3D_SIZE 2\n0 0 0\n"));
    try testing.expectError(error.NoTable, readCube(testing.allocator, "TITLE \"x\"\n"));
    try testing.expectError(error.NoTable, readCube(testing.allocator, "0 0 0\n"));
    try testing.expectError(error.Unsupported, readCube(testing.allocator, "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n"));
    try testing.expectError(error.Damaged, readCube(testing.allocator, "LUT_3D_SIZE 2\n0 0 nan\n"));
}
