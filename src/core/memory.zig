//! The memory of the app.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

/// malloc keeps large blocks that are freed, in case they are needed again, and on macOS 27
/// nothing makes it give them back. With pictures that is often more than what is in use. So
/// blocks of at least this many bytes come straight from the system, and go back when they are
/// freed. Smaller ones are quicker from malloc when they are needed again and again, such as
/// for the small copy of the scan while a slider moves.
pub const large = 64 << 20;

/// Large blocks from the system, and others from `small`.
pub const Split = struct {
    small: Allocator,

    pub fn allocator(s: *Split) Allocator {
        return .{ .ptr = s, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn of(s: *Split, len: usize) Allocator {
        return if (len >= large) std.heap.page_allocator else s.small;
    }
    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ra: usize) ?[*]u8 {
        const s: *Split = @ptrCast(@alignCast(ctx));
        return s.of(len).rawAlloc(len, alignment, ra);
    }
    fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, len: usize, ra: usize) bool {
        const s: *Split = @ptrCast(@alignCast(ctx));
        // What frees it goes by its size.
        if ((memory.len >= large) != (len >= large)) return false;
        return s.of(len).rawResize(memory, alignment, len, ra);
    }
    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, len: usize, ra: usize) ?[*]u8 {
        const s: *Split = @ptrCast(@alignCast(ctx));
        if ((memory.len >= large) != (len >= large)) return null;
        return s.of(len).rawRemap(memory, alignment, len, ra);
    }
    fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ra: usize) void {
        const s: *Split = @ptrCast(@alignCast(ctx));
        s.of(memory.len).rawFree(memory, alignment, ra);
    }
};

test "blocks keep what is in them when they become large, or small again" {
    var split: Split = .{ .small = std.testing.allocator };
    const gpa = split.allocator();
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(gpa);
    try list.appendSlice(gpa, "abc");
    try list.ensureTotalCapacityPrecise(gpa, large - 1);
    try list.ensureTotalCapacityPrecise(gpa, large);
    try list.ensureTotalCapacityPrecise(gpa, large + 100_000);
    try std.testing.expectEqualStrings("abc", list.items);
    list.shrinkAndFree(gpa, 2);
    try std.testing.expectEqualStrings("ab", list.items);
}
