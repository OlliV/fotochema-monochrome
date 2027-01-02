//! The ratios that crops can have.
const Rect = @import("geometry.zig").Rect;

pub const Aspect = struct { name: []const u8, ratio: ?f32 };

/// Ratios to crop to. All are landscape; portrait is the inverse.
pub const aspects = [_]Aspect{
    .{ .name = "Free", .ratio = null },
    .{ .name = "1:1", .ratio = 1.0 },
    .{ .name = "4:5", .ratio = 5.0 / 4.0 },
    .{ .name = "6:7", .ratio = 7.0 / 6.0 },
    .{ .name = "3:4", .ratio = 4.0 / 3.0 },
    .{ .name = "5:7", .ratio = 7.0 / 5.0 },
    .{ .name = "2:3", .ratio = 3.0 / 2.0 },
};

/// The listed ratio closest to that of `r`, or 0 (free) if it is like none of
/// them, as a panorama is.
pub fn nearestAspect(r: Rect) usize {
    const tolerance = 0.08; // just over half the widest gap between two ratios
    const ratio = @max(r.width(), r.height()) / @max(1e-6, @min(r.width(), r.height()));
    var best: usize = 0;
    var off: f32 = tolerance;
    for (aspects, 0..) |aspect, i| {
        const d = @abs(@log(ratio / (aspect.ratio orelse continue)));
        if (d < off) {
            off = d;
            best = i;
        }
    }
    return best;
}

/// The listed ratio that `r` has been cropped to, or 0 (free).
pub fn exactAspect(r: Rect) usize {
    const i = nearestAspect(r);
    const ratio = @max(r.width(), r.height()) / @max(1e-6, @min(r.width(), r.height()));
    return if (@abs(ratio / (aspects[i].ratio orelse return 0) - 1) < 0.001) i else 0;
}
