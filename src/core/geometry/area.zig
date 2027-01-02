/// A part of the scan, in source pixels.
pub const Area = struct {
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,

    pub fn whole(w: usize, h: usize) Area {
        return .{ .x0 = 0, .y0 = 0, .w = w, .h = h };
    }
};
