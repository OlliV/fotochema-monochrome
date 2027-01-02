//! Text that is part of a struct, without memory of its own.
const std = @import("std");

/// Text stored inline, so that an edit stays plain data. Saved as a string.
pub fn Text(comptime capacity: usize) type {
    return struct {
        bytes: [capacity]u8 = @splat(0),
        len: u16 = 0,

        const Self = @This();

        pub fn from(s: []const u8) ?Self {
            if (s.len > capacity) return null;
            var t: Self = .{ .len = @intCast(s.len) };
            @memcpy(t.bytes[0..s.len], s);
            return t;
        }
        pub fn slice(t: *const Self) []const u8 {
            return t.bytes[0..t.len];
        }
        pub fn jsonStringify(t: *const Self, writer: anytype) !void {
            try writer.write(t.slice());
        }
        pub fn jsonParse(gpa: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Self {
            return from(try std.json.innerParse([]const u8, gpa, source, options)) orelse error.LengthMismatch;
        }
        pub fn jsonParseFromValue(_: std.mem.Allocator, v: std.json.Value, _: std.json.ParseOptions) !Self {
            if (v != .string) return error.UnexpectedToken;
            return from(v.string) orelse error.LengthMismatch;
        }
    };
}
