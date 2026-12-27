//! The app as an MCP server, for coding agents: `--mcp` speaks JSON-RPC over
//! stdin and stdout, a message a line. It is the real interface without a window,
//! as in script mode, but stays open between calls.
//!
//! Both kinds of clients are served: those that begin with `initialize`, and
//! those since 2026-07-28 that send their version with every request.
const std = @import("std");
const c = @import("c");
const App = @import("../app.zig").App;
const Edit = @import("../document.zig").Edit;
const sidecar = @import("../sidecar.zig");
const listing = @import("../browser/listing.zig");
const main = @import("../main.zig");
const files = @import("files.zig");
const patch = @import("patch.zig");

const Value = std.json.Value;
const Allocator = std.mem.Allocator;

const modern = "2026-07-28";
const handshakes = [_][]const u8{ "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };
const version_key = "io.modelcontextprotocol/protocolVersion";

const instructions =
    \\Fotochema Monochrome, the photo editor for scanned black-and-white negatives, running without a window. Start with open. Then use run to press and slide controls by name, set_edit to change settings directly, and look to see the result. Several steps in one run are quicker than several calls. Questions the app asks are printed with the step that answers yes; before saying yes to deleting originals, ask the user. Dialogs for choosing files don't appear: use steps with a path instead. After a new build the server starts anew by itself and opens the same picture.
;

/// Milliseconds a call waits for background work.
const patience = 120_000;
/// More text than that is cut.
const most_text = 24_000;

/// What stdout and stderr were, while they go to a file.
var output: ?[2]c_int = null;

/// So that a crash can be read somewhere.
pub fn giveBackOutput() void {
    const o = output orelse return;
    _ = std.c.dup2(o[0], 1);
    _ = std.c.dup2(o[1], 2);
}

extern "c" fn fflush(file: ?*anyopaque) c_int;
extern "c" fn objc_autoreleasePoolPush() ?*anyopaque;
extern "c" fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

/// `args` are those `startAnew` gave to the new build, if any.
pub fn serve(app: *App, io: std.Io, args: []const [:0]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(app.gpa);
    defer arena.deinit();
    var s: Server = .{ .app = app, .io = io, .keep = arena.allocator(), .scratch = "", .exe = undefined, .exe_stamp = null };
    s.exe = try std.process.executablePathAlloc(io, s.keep);
    s.exe_stamp = s.stamp();

    const again: ?Again = .parse(args);
    s.scratch = if (again) |a| a.scratch else try files.makeScratch(s.keep);
    const log = try std.fmt.allocPrintSentinel(s.keep, "{s}/log", .{s.scratch}, 0);
    s.log = std.c.open(log.ptr, .{ .ACCMODE = .RDWR, .CREAT = true, .TRUNC = true, .APPEND = true, .CLOEXEC = true }, @as(c_uint, 0o600));
    if (s.log < 0) return error.NoLog;
    output = .{ std.c.dup(1), std.c.dup(2) };
    _ = std.c.dup2(s.log, 1);
    _ = std.c.dup2(s.log, 2);
    defer giveBackOutput();

    c.fc_headless_ask();
    app.ui.record = .{ .arena = .init(app.gpa) };
    app.setPresetFolder(try s.folder("presets"));
    app.browser.cache = try s.folder("cache");
    app.trash_folder = try s.folder("trash");
    if (again) |a| {
        s.greeted = a.greeted;
        s.originals = a.originals;
        try s.pending.appendSlice(app.gpa, a.pending);
        if (s.originals) app.trash_folder = "";
        s.restarted = true;
        if (a.greeted) try s.send(.{ .jsonrpc = "2.0", .method = "notifications/tools/list_changed" });
        if (a.picture.len > 0) app.openNew(a.picture);
    }
    defer s.pending.deinit(app.gpa);
    try s.listen();
    files.remove(io, s.scratch);
}

/// What a new build takes over from the one before.
const Again = struct {
    greeted: bool,
    originals: bool,
    scratch: [:0]const u8,
    picture: []const u8,
    pending: []const u8,

    const flag = "--again";

    fn parse(args: []const [:0]const u8) ?Again {
        if (args.len != 6 or !std.mem.eql(u8, args[0], flag)) return null;
        return .{ .greeted = args[1][0] == '1', .originals = args[2][0] == '1', .scratch = args[3], .picture = args[4], .pending = args[5] };
    }
};

const Content = struct { type: []const u8, text: ?[]const u8 = null, data: ?[]const u8 = null, mimeType: ?[]const u8 = null };

const Server = struct {
    app: *App,
    io: std.Io,
    /// For what the app keeps parts of, such as steps.
    keep: Allocator,
    scratch: [:0]const u8,
    exe: [:0]const u8,
    exe_stamp: ?files.Stamp,
    size: [3]f32 = main.usual_size,
    /// What was read and not handled yet.
    pending: std.ArrayList(u8) = .empty,
    /// The client began with `initialize`.
    greeted: bool = false,
    /// The user's own files are open, rather than copies.
    originals: bool = false,
    /// A new build has taken over and not said so yet.
    restarted: bool = false,
    copies: usize = 0,
    log: c_int = -1,
    /// Up to where the log was passed on.
    log_read: i64 = 0,

    fn folder(s: *Server, name: []const u8) ![]const u8 {
        const path = try std.fmt.allocPrint(s.keep, "{s}/{s}", .{ s.scratch, name });
        try std.Io.Dir.cwd().createDirPath(s.io, path);
        return path;
    }

    fn stamp(s: *const Server) ?files.Stamp {
        return .of(s.exe);
    }

    // ---- messages

    fn listen(s: *Server) !void {
        while (true) {
            while (std.mem.findScalar(u8, s.pending.items, '\n')) |end| {
                try s.startAnew();
                const pool = objc_autoreleasePoolPush();
                defer objc_autoreleasePoolPop(pool);
                var arena: std.heap.ArenaAllocator = .init(s.app.gpa);
                defer arena.deinit();
                const line = try arena.allocator().dupe(u8, s.pending.items[0..end]);
                s.pending.replaceRangeAssumeCapacity(0, end + 1, "");
                if (std.mem.trim(u8, line, " \r\t").len > 0) try s.receive(arena.allocator(), line);
            }
            try s.pending.ensureUnusedCapacity(s.app.gpa, 1 << 16);
            const room = s.pending.unusedCapacitySlice();
            const n = std.c.read(0, room.ptr, room.len);
            if (n < 0 and std.c.errno(n) == .INTR) continue;
            if (n <= 0) return;
            s.pending.items.len += @intCast(n);
        }
    }

    /// If the app was built again since this started, let the new one go on.
    fn startAnew(s: *Server) !void {
        const now = s.stamp() orelse return; // while it is being built
        if (s.exe_stamp) |was| if (std.meta.eql(was, now)) return;
        s.exe_stamp = now;
        var picture: []const u8 = "";
        if (s.app.doc) |d| {
            if (!s.originals) s.app.save();
            picture = d.path;
        }
        const pending = try s.keep.dupeSentinel(u8, s.pending.items, 0);
        const argv = [_:null]?[*:0]const u8{
            s.exe.ptr,                     "--mcp",       Again.flag,                                    if (s.greeted) "1" else "0",
            if (s.originals) "1" else "0", s.scratch.ptr, (try s.keep.dupeSentinel(u8, picture, 0)).ptr, pending.ptr,
        };
        giveBackOutput();
        _ = std.c.execve(s.exe.ptr, &argv, @ptrCast(std.c.environ));
        // It can't be started, so this one goes on.
        _ = std.c.dup2(s.log, 1);
        _ = std.c.dup2(s.log, 2);
    }

    fn send(s: *Server, message: anytype) !void {
        const line = try std.json.Stringify.valueAlloc(s.app.gpa, message, .{ .emit_null_optional_fields = false });
        defer s.app.gpa.free(line);
        try s.write(line);
        try s.write("\n");
    }

    fn write(_: *Server, bytes: []const u8) !void {
        var rest = bytes;
        while (rest.len > 0) {
            const n = std.c.write(output.?[0], rest.ptr, rest.len);
            if (n < 0 and std.c.errno(n) == .INTR) continue;
            if (n <= 0) return error.ClientGone;
            rest = rest[@intCast(n)..];
        }
    }

    fn fail(s: *Server, id: Value, code: i32, message: []const u8) !void {
        try s.send(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = code, .message = message } });
    }

    fn receive(s: *Server, arena: Allocator, line: []const u8) !void {
        const root = std.json.parseFromSliceLeaky(Value, arena, line, .{}) catch return s.fail(.null, -32700, "Not JSON");
        if (root != .object) return s.fail(.null, -32600, "Not a request");
        const id = root.object.get("id") orelse return; // a notification: nothing to do for any
        const method = text(root.object.get("method")) orelse return s.fail(id, -32600, "Not a request");
        const params: Value = root.object.get("params") orelse .null;
        const meta = member(params, "_meta");
        const is_modern = if (text(member(meta, version_key))) |v| blk: {
            if (std.mem.eql(u8, v, modern)) break :blk true;
            return s.send(.{ .jsonrpc = "2.0", .id = id, .@"error" = .{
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
            return s.send(.{ .jsonrpc = "2.0", .id = id, .result = .{
                .protocolVersion = agreed,
                .capabilities = .{ .tools = .{ .listChanged = true } },
                .serverInfo = info,
                .instructions = instructions,
            } });
        } else if (std.mem.eql(u8, method, "server/discover")) {
            return s.send(.{ .jsonrpc = "2.0", .id = id, .result = .{
                .resultType = "complete",
                .supportedVersions = [_][]const u8{modern} ++ handshakes,
                .capabilities = .{ .tools = struct {}{} },
                ._meta = .{ .@"io.modelcontextprotocol/serverInfo" = info },
                .instructions = instructions,
                .ttlMs = 0,
                .cacheScope = "private",
            } });
        } else if (std.mem.eql(u8, method, "ping")) {
            return s.send(.{ .jsonrpc = "2.0", .id = id, .result = struct {}{} });
        } else if (std.mem.eql(u8, method, "tools/list")) {
            const tools = try std.json.parseFromSliceLeaky(Value, arena, @embedFile("tools.json"), .{});
            return s.send(.{ .jsonrpc = "2.0", .id = id, .result = .{ .resultType = complete, .tools = tools, .ttlMs = ttl, .cacheScope = scope } });
        } else if (std.mem.eql(u8, method, "tools/call")) {
            const name = text(member(params, "name")) orelse return s.fail(id, -32602, "Which tool?");
            const tool = std.meta.stringToEnum(Tool, name) orelse return s.fail(id, -32602, "No such tool");
            var call: Call = .{ .s = s, .arena = arena, .args = member(params, "arguments") orelse .null };
            const failed = if (call.do(tool)) |_| false else |e| blk: {
                if (e == error.OutOfMemory) return e;
                if (e != error.Told) try call.say("Failed: {s}", .{@errorName(e)});
                break :blk true;
            };
            if (s.restarted) {
                s.restarted = false;
                try call.content.insert(arena, 0, .{ .type = "text", .text = if (s.originals)
                    "(The app was built again, so this is the new one. Edits that weren't saved are gone.)"
                else
                    "(The app was built again, so this is the new one, with the same picture open.)" });
            }
            return s.send(.{ .jsonrpc = "2.0", .id = id, .result = .{ .resultType = complete, .content = call.content.items, .isError = failed } });
        }
        try s.fail(id, -32601, "No such method");
    }

    /// What was printed since the last time.
    fn printed(s: *Server, arena: Allocator) ![]const u8 {
        _ = fflush(null);
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            const room = try out.addManyAsSlice(arena, 4096);
            const n = std.c.pread(s.log, room.ptr, room.len, s.log_read);
            const got: usize = if (n > 0) @intCast(n) else 0;
            s.log_read += @intCast(got);
            out.items.len -= room.len - got;
            if (got == 0) break;
        }
        return std.mem.trimEnd(u8, out.items, "\n");
    }
};

fn member(v: ?Value, name: []const u8) ?Value {
    const o = v orelse return null;
    return if (o == .object) o.object.get(name) else null;
}

fn text(v: ?Value) ?[]const u8 {
    const t = v orelse return null;
    return if (t == .string) t.string else null;
}

const Tool = enum { open, run, look, get_edit, set_edit };

const Call = struct {
    s: *Server,
    arena: Allocator,
    args: Value,
    content: std.ArrayList(Content) = .empty,

    fn say(call: *Call, comptime fmt: []const u8, args: anytype) !void {
        try call.add(try std.fmt.allocPrint(call.arena, fmt, args));
    }

    fn add(call: *Call, what: []const u8) !void {
        if (what.len == 0) return;
        var part = what;
        if (part.len > most_text) {
            var end: usize = most_text;
            while (end > 0 and part[end] & 0xc0 == 0x80) end -= 1;
            part = try std.fmt.allocPrint(call.arena, "{s}\n… and {d} bytes more", .{ part[0..end], part.len - end });
        }
        // File names can be anything, but JSON can't.
        if (!std.unicode.utf8ValidateSlice(part)) part = try std.fmt.allocPrint(call.arena, "{f}", .{std.unicode.fmtUtf8(part)});
        try call.content.append(call.arena, .{ .type = "text", .text = part });
    }

    fn told(call: *Call, comptime fmt: []const u8, args: anytype) error{ Told, OutOfMemory } {
        call.say(fmt, args) catch return error.OutOfMemory;
        return error.Told;
    }

    fn flag(call: *const Call, name: []const u8, usual: bool) !bool {
        const v = member(call.args, name) orelse return usual;
        return if (v == .bool) v.bool else error.BadArguments;
    }

    fn do(call: *Call, tool: Tool) !void {
        const s = call.s;
        if (s.restarted) _ = try main.settle(s.io, &s.size, patience);
        switch (tool) {
            .open => try call.open(),
            .run => try call.run(),
            .look => try call.look(text(member(call.args, "what")) orelse "window"),
            .get_edit => try call.getEdit(),
            .set_edit => try call.setEdit(),
        }
    }

    fn open(call: *Call) !void {
        const s = call.s;
        const app = s.app;
        const given = text(member(call.args, "path")) orelse return error.BadArguments;
        const copy = try call.flag("copy", true);
        var full: [std.c.PATH_MAX]u8 = undefined;
        const real = std.c.realpath(try call.arena.dupeSentinel(u8, given, 0), &full) orelse return call.told("There is no {s}", .{given});
        var path: [:0]const u8 = try s.keep.dupeSentinel(u8, std.mem.span(real), 0);
        const is_folder = files.isFolder(path);
        if (!is_folder and !listing.isRaw(path)) return call.told("{s} is not a RAW the app knows", .{path});
        if (copy) {
            s.copies += 1;
            const name = std.fs.path.basename(if (is_folder) path else std.fs.path.dirname(path) orelse "scans");
            const to = try s.folder(try std.fmt.allocPrint(call.arena, "copies/{d}/{s}", .{ s.copies, name }));
            path = if (is_folder) blk: {
                files.cloneFolder(s.io, call.arena, path, to) catch |e| return call.told("The folder can't be cloned ({s}), as on another disk. Open one picture instead, or the folder with copy: false", .{@errorName(e)});
                break :blk try s.keep.dupeSentinel(u8, to, 0);
            } else try files.copyPicture(s.keep, path, to);
        }
        // What is open now is saved on leaving, still by the old rules.
        app.finishInfo(false);
        if (is_folder) {
            app.browser.shown = true;
            app.setPage(.grid);
            app.browser.go(path, "");
        } else {
            app.message[0] = 0;
            app.openNew(path);
        }
        s.originals = !copy;
        // The real Trash for the user's files, which can be got back from there.
        app.trash_folder = if (copy) try s.folder("trash") else "";
        const done = try main.settle(s.io, &s.size, patience);
        try call.add(try s.printed(call.arena));
        if (!is_folder and app.message[0] != 0) return call.told("Could not open it: {s}", .{std.mem.sliceTo(&app.message, 0)});
        try call.state(done);
    }

    fn run(call: *Call) !void {
        const s = call.s;
        const steps: []const Value = if (member(call.args, "steps")) |v| (if (v == .array) v.array.items else return error.BadArguments) else &.{};
        const shows = try call.flag("look", false);
        var failed = false;
        for (steps, 1..) |v, i| {
            const given = text(v) orelse return error.BadArguments;
            // Those would not go through the copies.
            for ([_][]const u8{ "open:", "browse:" }) |verb| if (std.mem.startsWith(u8, given, verb)) return call.told("Step {d}: use the tool open instead", .{i});
            main.step(s.io, &s.size, try s.keep.dupeSentinel(u8, given, 0)) catch |e| {
                try call.add(try s.printed(call.arena));
                try call.say("Step {d} of {d}, {s}, failed: {s}{s}", .{ i, steps.len, given, @errorName(e), switch (e) {
                    error.NoSuchControl => ". The step controls: lists what is there",
                    error.BadStep => ". There is no such step, or it needs something else after the colon",
                    else => "",
                } });
                failed = true;
                break;
            };
        }
        const done = try main.settle(s.io, &s.size, patience);
        try call.add(try s.printed(call.arena));
        try call.state(done);
        if (shows) try call.look("window");
        if (failed) return error.Told;
    }

    fn state(call: *Call, done: bool) !void {
        const app = call.s.app;
        var out: std.ArrayList(u8) = .empty;
        const a = call.arena;
        if (!done) try out.appendSlice(a, "Still working. Call run without steps to wait on.\n");
        try out.print(a, "Page: {s}", .{@tagName(app.page)});
        if (app.tool != .view) try out.print(a, ", tool: {s}", .{@tagName(app.tool)});
        if (app.form != null) try out.appendSlice(a, ", with a dialog open that has to be answered first");
        if (app.info != null) try out.appendSlice(a, ", with the metadata window open: info:FIELD=…, then infodone:ok");
        if (app.doc) |d| {
            const g = d.edit.geometry;
            try out.print(a, "\nPicture: {s}{s}\n  {d:.0} × {d:.0} of {d:.0} × {d:.0} pixels, {s}, {d} stars, version {d} of {d}", .{
                d.path,                                             if (call.s.originals) " (the user's own file)" else "",
                g.crop.width(),                                     g.crop.height(),
                g.src_w,                                            g.src_h,
                if (d.edit.tone.invert) "negative" else "positive", d.rating,
                d.current + 1,                                      d.versions.items.len,
            });
            if (d.needsSaving()) try out.appendSlice(a, ", not saved");
            if (d.canUndo()) try out.appendSlice(a, ", can undo");
            if (d.canRedo()) try out.appendSlice(a, ", can redo");
        } else try out.appendSlice(a, "\nNo picture open");
        const beside = if (app.doc) |d| std.mem.eql(u8, std.fs.path.dirname(d.path) orelse "", app.browser.folder) and app.page == .edit else false;
        if (app.browser.folder.len > 0 and !beside) try out.print(a, "\nFolder: {s}, {d} shown, {d} selected", .{ app.browser.folder, app.browser.visible.items.len, app.browser.picked() });
        const notice = std.mem.sliceTo(&app.notice, 0);
        if (notice.len > 0) try out.print(a, "\nThe app says: {s}", .{notice});
        try call.add(out.items);
    }

    fn look(call: *Call, what: []const u8) !void {
        const s = call.s;
        const whole = std.mem.eql(u8, what, "picture");
        if (!whole and !std.mem.eql(u8, what, "window")) return error.BadArguments;
        var part: [4]f32 = if (whole) .{ 0, 0, 1, 1 } else .{ 0, 0, s.size[0], s.size[1] };
        const limits = part;
        if (member(call.args, "region")) |v| {
            if (v != .array or v.array.items.len != 4) return error.BadArguments;
            for (&part, v.array.items) |*p, x| p.* = switch (x) {
                .integer => |i| @floatFromInt(i),
                .float => |f| @floatCast(f),
                else => return error.BadArguments,
            };
            for (&part, 0..) |*p, i| p.* = std.math.clamp(p.*, 0, limits[2 + i % 2]);
            if (!(part[2] > part[0] and part[3] > part[1])) return call.told("The region is empty, or outside", .{});
        }
        const longest: f32 = if (member(call.args, "longest")) |v| (if (v == .integer) @floatFromInt(std.math.clamp(v.integer, 64, 4096)) else return error.BadArguments) else 1440;
        const quality = 0.88;
        var size: usize = 0;
        const bytes = if (whole) blk: {
            const d = s.app.doc orelse return call.told("No picture is open", .{});
            const p = s.app.wholePicture(d, .{ .x0 = part[0], .y0 = part[1], .x1 = part[2], .y1 = part[3] }, longest);
            break :blk c.fc_headless_picture(&p.image, p.own_before, @intFromFloat(p.w), @intFromFloat(p.h), quality, &size);
        } else blk: {
            // Text gets no sharper than on a screen with four pixels to a point.
            const scale = @min(longest / @max(part[2] - part[0], part[3] - part[1]), 4, 8192 / @max(s.size[0], s.size[1]));
            break :blk c.fc_headless_jpeg(s.size[0], s.size[1], scale, &part, quality, &size);
        };
        if (bytes == null) return error.RenderFailed;
        defer std.c.free(bytes);
        const encoder = std.base64.standard.Encoder;
        const data = try call.arena.alloc(u8, encoder.calcSize(size));
        try call.content.append(call.arena, .{ .type = "image", .data = encoder.encode(data, bytes[0..size]), .mimeType = "image/jpeg" });
    }

    fn getEdit(call: *Call) !void {
        const d = call.s.app.doc orelse return call.told("No picture is open", .{});
        const now = try patch.valueOf(call.arena, d.edit);
        var shown = now;
        if (text(member(call.args, "path"))) |path| {
            var it = std.mem.tokenizeScalar(u8, path, '.');
            while (it.next()) |name| shown = patch.at(shown, name) orelse return call.told("There is no {s} in {s}", .{ name, path });
        } else {
            shown = try patch.changes(call.arena, try patch.valueOf(call.arena, d.initial), now) orelse .{ .object = .empty };
            try call.say("What differs from a fresh picture. The parts are: {s}", .{comptime blk: {
                var names: []const u8 = "";
                for (std.meta.fieldNames(Edit)) |n| names = names ++ (if (names.len > 0) ", " else "") ++ n;
                break :blk names;
            }});
        }
        try call.add(try std.json.Stringify.valueAlloc(call.arena, try patch.shortened(call.arena, shown), .{}));
    }

    fn setEdit(call: *Call) !void {
        const s = call.s;
        const d = s.app.doc orelse return call.told("No picture is open", .{});
        if (s.app.form != null or s.app.info != null) return call.told("A dialog is open. Answer it first", .{});
        const set = member(call.args, "set") orelse return error.BadArguments;
        var problem: []const u8 = "";
        var e = d.edit;
        // Strokes and repairs stay as long as the document.
        patch.apply(call.arena, d.arena.allocator(), &e, set, &problem) catch |err| return call.told("Nothing was changed. {s}: {s}", .{ @errorName(err), problem });
        if (!sidecar.usable(&e)) return call.told("Nothing was changed. The app could not work with these values", .{});
        d.edit = e;
        if (set.object.get("original") != null) d.settleOriginal(s.io, &d.edit, false);
        s.app.commit();
        const done = try main.settle(s.io, &s.size, patience);
        try call.add(try s.printed(call.arena));
        try call.state(done);
    }
};

test "every tool is described" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const tools = try std.json.parseFromSliceLeaky(Value, arena.allocator(), @embedFile("tools.json"), .{});
    try std.testing.expectEqual(std.enums.values(Tool).len, tools.array.items.len);
    for (tools.array.items) |t| try std.testing.expect(std.meta.stringToEnum(Tool, t.object.get("name").?.string) != null);
}

test {
    _ = patch;
}
