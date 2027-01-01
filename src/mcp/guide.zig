//! The user guide, for assistants to look things up in as people do.
const std = @import("std");

const guide = @embedFile("guide");

/// The part under the heading `topic`, or what else fits: all parts that
/// mention it, or without a topic every heading there is.
pub fn find(arena: std.mem.Allocator, topic: []const u8) ![]const u8 {
    return search(arena, guide, std.mem.trim(u8, topic, " #"));
}

fn search(arena: std.mem.Allocator, all: []const u8, topic: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var under: ?usize = null; // how deep the heading that was found is
    var lines = std.mem.splitScalar(u8, all, '\n');
    while (lines.next()) |line| {
        const deep = depth(line);
        if (deep > 0) {
            if (under) |u| if (deep <= u) break;
            const title = std.mem.trim(u8, line[deep..], " ");
            if (topic.len == 0 and deep > 1) try out.print(arena, "{s}{s}\n", .{ if (deep > 2) "  " else "", title });
            if (topic.len > 0 and under == null and std.ascii.eqlIgnoreCase(title, topic)) under = deep;
        }
        // Pictures say nothing here.
        if (under != null and !std.mem.startsWith(u8, line, "![")) try out.print(arena, "{s}\n", .{line});
    }
    if (topic.len == 0 or under != null) return out.items;

    var parts: std.ArrayList(u8) = .empty;
    var title: []const u8 = "";
    var top = true; // before the first part, where the contents are
    lines.reset();
    while (lines.next()) |line| {
        const deep = depth(line);
        if (deep > 0) title = std.mem.trim(u8, line[deep..], " ");
        if (deep > 1) top = false;
        if (top and std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "- [")) continue;
        if (deep > 0 or std.ascii.findIgnoreCase(line, topic) == null or std.mem.startsWith(u8, line, "![")) continue;
        try parts.print(arena, "[{s}] {s}\n\n", .{ title, line });
    }
    if (parts.items.len == 0) return std.fmt.allocPrint(arena, "The guide says nothing about {s}. Without a topic you get its headings", .{topic});
    return parts.items;
}

fn depth(line: []const u8) usize {
    var n: usize = 0;
    while (n < line.len and line[n] == '#') n += 1;
    return if (n > 0 and n < line.len and line[n] == ' ') n else 0;
}

test "parts of the guide are found by heading, then by what they say" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const small = "# G\n- [One](#one)\n  - [Last](#last)\n## One\nfirst\n### Sub\nmore\n## Two\nlast word\n";
    try std.testing.expectEqualStrings("One\n  Sub\nTwo\n", try search(a, small, ""));
    try std.testing.expectEqualStrings("## One\nfirst\n### Sub\nmore\n", try search(a, small, "one"));
    try std.testing.expectEqualStrings("[Two] last word\n\n", try search(a, small, "Last"));
    try std.testing.expect((try find(a, "")).len > 100);
}
