//! What was typed into the metadata window before, to suggest it again: the same
//! cameras, lenses and names come up over and over. Kept in the app's settings.
const std = @import("std");
const Field = @import("metadata.zig").Field;

const most = 30; // for each field

pub const Recent = struct {
    gpa: std.mem.Allocator,
    /// The latest first.
    items: std.ArrayList(Item) = .empty,

    pub const Item = struct { field: Field, text: [:0]u8 };

    pub fn add(r: *Recent, field: Field, text: []const u8) !void {
        if (text.len == 0 or std.mem.findAny(u8, text, "\t\n") != null) return;
        try r.items.ensureUnusedCapacity(r.gpa, 1);
        const copy = try r.gpa.dupeSentinel(u8, text, 0);
        var n: usize = 0;
        var i: usize = 0;
        while (i < r.items.items.len) {
            const it = r.items.items[i];
            if (it.field == field) {
                if (n + 1 >= most or std.mem.eql(u8, it.text, text)) {
                    r.gpa.free(it.text);
                    _ = r.items.orderedRemove(i);
                    continue;
                }
                n += 1;
            }
            i += 1;
        }
        r.items.insertAssumeCapacity(0, .{ .field = field, .text = copy });
    }

    pub fn deinit(r: *Recent) void {
        for (r.items.items) |it| r.gpa.free(it.text);
        r.items.deinit(r.gpa);
    }

    /// A line for each, with the name of the field before a tab.
    pub fn format(r: *const Recent, gpa: std.mem.Allocator) ![:0]u8 {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        for (r.items.items) |it| try out.writer.print("{s}\t{s}\n", .{ @tagName(it.field), it.text });
        return gpa.dupeSentinel(u8, out.written(), 0);
    }

    pub fn parse(r: *Recent, text: []const u8) !void {
        var it = std.mem.splitBackwardsScalar(u8, text, '\n');
        while (it.next()) |row| {
            const tab = std.mem.findScalar(u8, row, '\t') orelse continue;
            try r.add(std.meta.stringToEnum(Field, row[0..tab]) orelse continue, row[tab + 1 ..]);
        }
    }
};

test "recent entries are in order, once each and limited" {
    const gpa = std.testing.allocator;
    var r: Recent = .{ .gpa = gpa };
    defer r.deinit();
    var buf: [16]u8 = undefined;
    for (0..most + 5) |i| try r.add(.camera, try std.fmt.bufPrint(&buf, "Camera {d}", .{i}));
    try r.add(.film, "Tri-X");
    try r.add(.camera, "Camera 20");
    try std.testing.expectEqual(most + 1, r.items.items.len);
    try std.testing.expectEqualStrings("Camera 20", r.items.items[0].text);
    const text = try r.format(gpa);
    defer gpa.free(text);
    var again: Recent = .{ .gpa = gpa };
    defer again.deinit();
    try again.parse(text);
    try again.parse("unknown\tx\nno tab");
    const same = try again.format(gpa);
    defer gpa.free(same);
    try std.testing.expectEqualStrings(text, same);
}
