//! What a picture of a color chart told about a camera, as it is saved (`.fcchart`).
//! `chart.zig` finds it.
const std = @import("std");
const c = @import("c");
const Matrix = @import("matrix.zig").Matrix;
const Error = @import("table.zig").Error;

/// What a picture of a color chart told about a camera in one light. Saved as JSON.
pub const Chart = struct {
    version: u32 = 1,
    make: []const u8,
    model: []const u8,
    /// The strengths of red and blue that make its greys grey.
    white_balance: [2]f32,
    /// The camera's colors, with that white balance, to linear light in FWG.
    matrix: Matrix,
    /// How far the patches are off on average, in CIEDE2000.
    off: f32 = 0,

    pub const extension = ".fcchart";

    /// Each camera sees colors in its own way.
    pub fn suits(chart: *const Chart, info: *const c.FcRawInfo) bool {
        return std.mem.eql(u8, chart.make, std.mem.sliceTo(&info.make, 0)) and std.mem.eql(u8, chart.model, std.mem.sliceTo(&info.model, 0));
    }

    /// Whether greys stay grey and nothing is absurd.
    pub fn isSound(chart: *const Chart) bool {
        for (chart.white_balance) |v| if (!(v >= 0.05 and v <= 20)) return false;
        for (chart.matrix) |row| {
            for (row) |v| if (!(@abs(v) < 20)) return false;
            if (@abs(row[0] + row[1] + row[2] - 1) > 1e-3) return false;
        }
        return true;
    }
};

pub fn readChart(arena: std.mem.Allocator, bytes: []const u8) Error!Chart {
    const chart = std.json.parseFromSliceLeaky(Chart, arena, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.Damaged;
    if (chart.version != 1) return error.Unsupported;
    return if (chart.isSound()) chart else error.Damaged;
}
