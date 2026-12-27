//! What an MCP client says and is told: JSON-RPC, a message a line. Shared by
//! the server without a window (`headless.zig`) and the go-between to the app
//! that is open (`relay.zig`).
//!
//! Both kinds of clients are served: those that begin with `initialize`, and
//! those since 2026-07-28 that send their version with every request.
const std = @import("std");

const Value = std.json.Value;
const Allocator = std.mem.Allocator;

const modern = "2026-07-28";
const handshakes = [_][]const u8{ "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };
const version_key = "io.modelcontextprotocol/protocolVersion";

pub const Content = struct { type: []const u8, text: ?[]const u8 = null, data: ?[]const u8 = null, mimeType: ?[]const u8 = null };

/// What using a tool led to.
pub const Result = struct { content: []const Content, failed: bool };

/// Lines from a file descriptor.
pub const Lines = struct {
    gpa: Allocator,
    from: c_int,
    /// What was read and not handled yet.
    pending: std.ArrayList(u8) = .empty,

    /// No line is longer than this.
    const most = 64 << 20;

    pub fn deinit(l: *Lines) void {
        l.pending.deinit(l.gpa);
    }

    /// Whether a whole line is there. False at the end of the input.
    pub fn wait(l: *Lines) !bool {
        var looked: usize = 0;
        while (true) {
            if (std.mem.findScalar(u8, l.pending.items[looked..], '\n') != null) return true;
            looked = l.pending.items.len;
            if (looked > most) return error.LineTooLong;
            try l.pending.ensureUnusedCapacity(l.gpa, 1 << 16);
            const room = l.pending.unusedCapacitySlice();
            const n = std.c.read(l.from, room.ptr, room.len);
            if (n < 0 and std.c.errno(n) == .INTR) continue;
            if (n <= 0) return false;
            l.pending.items.len += @intCast(n);
        }
    }

    /// After `wait`.
    pub fn take(l: *Lines, arena: Allocator) ![]const u8 {
        const end = std.mem.findScalar(u8, l.pending.items, '\n').?;
        const line = try arena.dupe(u8, l.pending.items[0..end]);
        l.pending.replaceRangeAssumeCapacity(0, end + 1, "");
        return line;
    }
};

pub fn writeAll(to: c_int, bytes: []const u8) !void {
    var rest = bytes;
    while (rest.len > 0) {
        const n = std.c.write(to, rest.ptr, rest.len);
        if (n < 0 and std.c.errno(n) == .INTR) continue;
        if (n <= 0) return error.Gone;
        rest = rest[@intCast(n)..];
    }
}

pub fn send(gpa: Allocator, to: c_int, message: anytype) !void {
    const line = try std.json.Stringify.valueAlloc(gpa, message, .{ .emit_null_optional_fields = false });
    defer gpa.free(line);
    try writeAll(to, line);
    try writeAll(to, "\n");
}

pub fn member(v: ?Value, name: []const u8) ?Value {
    const o = v orelse return null;
    return if (o == .object) o.object.get(name) else null;
}

pub fn text(v: ?Value) ?[]const u8 {
    const t = v orelse return null;
    return if (t == .string) t.string else null;
}

pub const Speaker = struct {
    gpa: Allocator,
    to: c_int,
    instructions: []const u8,
    /// The tools as JSON.
    tools: []const u8,
    /// The client began with `initialize`.
    greeted: bool = false,

    pub fn say(s: *Speaker, message: anytype) !void {
        try send(s.gpa, s.to, message);
    }

    fn fail(s: *Speaker, id: Value, code: i32, message: []const u8) !void {
        try s.say(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = code, .message = message } });
    }

    /// Answer one line. `host.call(arena, name, arguments)` uses a tool.
    pub fn answer(s: *Speaker, host: anytype, arena: Allocator, line: []const u8) !void {
        if (std.mem.trim(u8, line, " \r\t").len == 0) return;
        const root = std.json.parseFromSliceLeaky(Value, arena, line, .{}) catch return s.fail(.null, -32700, "Not JSON");
        if (root != .object) return s.fail(.null, -32600, "Not a request");
        const id = root.object.get("id") orelse return; // a notification: nothing to do for any
        const method = text(root.object.get("method")) orelse return s.fail(id, -32600, "Not a request");
        const params: Value = root.object.get("params") orelse .null;
        const meta = member(params, "_meta");
        const is_modern = if (text(member(meta, version_key))) |v| blk: {
            if (std.mem.eql(u8, v, modern)) break :blk true;
            return s.say(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{
                .code = @as(i32, -32022),
                .message = "Unsupported protocol version",
                .data = .{ .supported = [_][]const u8{modern} ++ handshakes, .requested = v },
            } });
        } else false;
        const complete: ?[]const u8 = if (is_modern) "complete" else null;
        const ttl: ?u32 = if (is_modern) 0 else null; // a new build may have others
        const scope: ?[]const u8 = if (is_modern) "private" else null;
        const info = .{ .name = "fotochema-monochrome", .title = "Fotochema Monochrome", .version = "1" };

        if (std.mem.eql(u8, method, "initialize")) {
            s.greeted = true;
            var agreed: []const u8 = handshakes[0];
            if (text(member(params, "protocolVersion"))) |wanted| for (handshakes) |v| if (std.mem.eql(u8, v, wanted)) {
                agreed = v;
            };
            return s.say(.{ .jsonrpc = "2.0", .id = id, .result = .{
                .protocolVersion = agreed,
                .capabilities = .{ .tools = .{ .listChanged = true } },
                .serverInfo = info,
                .instructions = s.instructions,
            } });
        } else if (std.mem.eql(u8, method, "server/discover")) {
            return s.say(.{ .jsonrpc = "2.0", .id = id, .result = .{
                .resultType = "complete",
                .supportedVersions = [_][]const u8{modern} ++ handshakes,
                .capabilities = .{ .tools = struct {}{} },
                ._meta = .{ .@"io.modelcontextprotocol/serverInfo" = info },
                .instructions = s.instructions,
                .ttlMs = 0,
                .cacheScope = "private",
            } });
        } else if (std.mem.eql(u8, method, "ping")) {
            return s.say(.{ .jsonrpc = "2.0", .id = id, .result = struct {}{} });
        } else if (std.mem.eql(u8, method, "tools/list")) {
            const tools = try std.json.parseFromSliceLeaky(Value, arena, s.tools, .{});
            return s.say(.{ .jsonrpc = "2.0", .id = id, .result = .{ .resultType = complete, .tools = tools, .ttlMs = ttl, .cacheScope = scope } });
        } else if (std.mem.eql(u8, method, "tools/call")) {
            const name = text(member(params, "name")) orelse return s.fail(id, -32602, "Which tool?");
            if (!try s.has(arena, name)) return s.fail(id, -32602, "No such tool");
            const r: Result = try host.call(arena, name, member(params, "arguments") orelse .null);
            return s.say(.{ .jsonrpc = "2.0", .id = id, .result = .{ .resultType = complete, .content = r.content, .isError = r.failed } });
        }
        try s.fail(id, -32601, "No such method");
    }

    fn has(s: *const Speaker, arena: Allocator, name: []const u8) !bool {
        const tools = try std.json.parseFromSliceLeaky(Value, arena, s.tools, .{});
        for (tools.array.items) |t| if (std.mem.eql(u8, name, t.object.get("name").?.string)) return true;
        return false;
    }
};
