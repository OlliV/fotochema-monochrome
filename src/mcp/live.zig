//! Letting an assistant work in the window that is open. Requests come from
//! `relay.zig` over a socket, one line each, and are answered with one. They
//! are carried out on the main thread a step at a time, with redraws and the
//! user's own clicks in between; threads only read and write the sockets.
const std = @import("std");
const c = @import("c");
const App = @import("../app/app.zig").App;
const Section = @import("../document/settings.zig").Section;
const by_name = @import("../app/by_name.zig");
const files = @import("files.zig");
const protocol = @import("protocol.zig");
const tools = @import("tools.zig");

const Value = std.json.Value;

/// Milliseconds a call waits for work in the background, and for the user to
/// let go of the mouse or answer a question.
const patience = 120_000;
const user_patience = 30_000;

const Request = struct {
    line: []const u8,
    arena: std.heap.ArenaAllocator,
    /// The main thread has seen the last nudge.
    seen: std.atomic.Value(bool) = .init(true),
    /// JSON. Belongs to the connection once `done`.
    answer: []const u8 = "",
    done: std.atomic.Value(bool) = .init(false),
};

pub const Live = struct {
    app: *App,
    io: std.Io,
    /// Set by the settings.
    on: std.atomic.Value(bool) = .init(false),
    listener: ?std.Thread = null,
    socket: c_int = -1,
    /// Writing to it ends the listener.
    stop: [2]c_int = .{ -1, -1 },

    mutex: std.Io.Mutex = .init,
    waiting: std.ArrayList(*Request) = .empty,

    // Main thread only.
    arena: std.heap.ArenaAllocator,
    session: ?tools.Session = null,
    now: ?Work = null,
    /// The text field that is open came with a step of the assistant's.
    own_field: bool = false,

    pub fn init(app: *App, io: std.Io) Live {
        return .{ .app = app, .io = io, .arena = .init(app.gpa) };
    }

    /// Follow the settings. Main thread.
    pub fn set(l: *Live, on: bool) void {
        if (on == l.on.load(.acquire)) return;
        if (on) l.start() catch |e| {
            std.debug.print("Assistants can't connect: {s}\n", .{@errorName(e)});
        } else l.end();
    }

    fn start(l: *Live) !void {
        l.socket = c.fc_assistant_listen();
        if (l.socket < 0) return error.NoSocket; // another copy of the app has it
        errdefer c.fc_assistant_unlisten(l.socket);
        if (std.c.pipe(&l.stop) != 0) return error.NoPipe;
        errdefer for (l.stop) |fd| {
            _ = std.c.close(fd);
        };
        l.listener = try std.Thread.spawn(.{}, listen, .{l});
        l.on.store(true, .release);
    }

    /// Before the app quits, too.
    pub fn end(l: *Live) void {
        if (!l.on.load(.acquire)) return;
        l.on.store(false, .release);
        _ = std.c.write(l.stop[1], "x", 1);
        l.listener.?.join();
        l.listener = null;
        c.fc_assistant_unlisten(l.socket);
        for (l.stop) |fd| _ = std.c.close(fd);
        if (l.now) |*w| l.finish(w);
    }

    // ---- threads

    fn listen(l: *Live) void {
        while (true) {
            var fds = [_]std.c.pollfd{ .{ .fd = l.socket, .events = std.c.POLL.IN, .revents = 0 }, .{ .fd = l.stop[0], .events = std.c.POLL.IN, .revents = 0 } };
            if (std.c.poll(&fds, fds.len, -1) < 0) continue;
            if (fds[1].revents != 0) return;
            const client = c.fc_assistant_accept(l.socket);
            if (client < 0) continue;
            const thread = std.Thread.spawn(.{}, serve, .{ l, client }) catch {
                _ = std.c.close(client);
                continue;
            };
            thread.detach();
        }
    }

    /// One client, until it hangs up.
    fn serve(l: *Live, client: c_int) void {
        defer _ = std.c.close(client);
        var lines: protocol.Lines = .{ .gpa = l.app.gpa, .from = client };
        defer lines.deinit();
        while (lines.wait() catch false) l.answer(&lines, client) catch return;
    }

    fn answer(l: *Live, lines: *protocol.Lines, client: c_int) !void {
        var r: Request = .{ .line = "", .arena = .init(l.app.gpa) };
        defer r.arena.deinit();
        r.line = try lines.take(r.arena.allocator());
        {
            l.mutex.lockUncancelable(l.io);
            defer l.mutex.unlock(l.io);
            // Checked here, so that `end` finds all that got in before.
            if (!l.on.load(.acquire)) return error.TurnedOff;
            try l.waiting.append(l.app.gpa, &r);
        }
        // The main thread sleeps unless there is something to draw.
        while (!r.done.load(.acquire)) {
            if (r.seen.swap(false, .acq_rel)) c.fc_wake();
            l.io.sleep(.fromMilliseconds(8), .awake) catch {};
        }
        try protocol.writeAll(client, r.answer);
        try protocol.writeAll(client, "\n");
    }

    // ---- main thread

    /// Go on with what was asked for. Called whenever the app is woken.
    pub fn poll(l: *Live) void {
        if (l.now == null) {
            const r = blk: {
                l.mutex.lockUncancelable(l.io);
                defer l.mutex.unlock(l.io);
                for (l.waiting.items) |r| r.seen.store(true, .release);
                if (l.waiting.items.len == 0) return;
                break :blk l.waiting.orderedRemove(0);
            };
            l.now = .{ .request = r, .call = undefined };
            const w = &l.now.?;
            l.begin(w) catch |e| w.call.fail(e) catch {};
            if (w.call.failed) return l.finish(w);
        }
        const w = &l.now.?;
        w.request.seen.store(true, .release);
        const more = l.advance(w) catch |e| blk: {
            w.call.fail(e) catch {};
            break :blk false;
        };
        if (!more) l.finish(w);
    }

    const Asked = struct { tool: []const u8, arguments: Value = .null };

    fn begin(l: *Live, w: *Work) !void {
        const arena = w.request.arena.allocator();
        w.call = .{ .s = undefined, .arena = arena, .args = .null };
        w.since = l.time();
        if (!l.on.load(.acquire)) return error.TurnedOff;
        const s = try l.ready();
        w.call.s = s;
        const asked = try std.json.parseFromSliceLeaky(Asked, arena, w.request.line, .{ .ignore_unknown_fields = true });
        w.call.args = asked.arguments;
        w.tool = std.meta.stringToEnum(tools.Tool, asked.tool) orelse return error.NoSuchTool;
        l.app.ui.record = .{ .arena = .init(l.app.gpa) };
        w.output = .{ std.c.dup(1), std.c.dup(2) };
        _ = std.c.dup2(s.log, 1);
        _ = std.c.dup2(s.log, 2);
        c.fc_assistant_working(true);
    }

    /// What is kept between calls, made with the first.
    fn ready(l: *Live) !*tools.Session {
        if (l.session == null) {
            const keep = l.arena.allocator();
            var s: tools.Session = .{ .app = l.app, .io = l.io, .keep = keep, .scratch = try files.makeScratch(keep), .live = true, .originals = true };
            errdefer files.remove(l.io, s.scratch);
            try s.openLog();
            l.session = s;
        }
        return &l.session.?;
    }

    pub fn deinit(l: *Live) void {
        l.end();
        if (l.session) |s| files.remove(l.io, s.scratch);
    }

    fn time(l: *Live) i64 {
        return std.Io.Clock.awake.now(l.io).toMilliseconds();
    }

    /// A step further. Returns whether there is more to do.
    fn advance(l: *Live, w: *Work) !bool {
        const s = w.call.s;
        if (w.acting) {
            // What was started goes on whatever the user does.
            l.draw(w);
            w.quiet = if (l.app.isBusy()) 0 else w.quiet + 1;
            const late = l.time() - w.since > patience;
            if (w.quiet < 2 and !late) return true;
            w.acting = false;
            // It wasn't there before the step, or that would have waited.
            if (w.did and c.fc_user_busy() == c.FC_USER_TYPES) l.own_field = true;
            try w.call.settleEdit();
            w.since = l.time();
            if (late) {
                w.done = false;
                w.stage = .finishing;
            }
        }
        if (w.stage == .finishing) {
            const scroll = l.app.browser.grid.scroll;
            defer l.app.browser.grid.scroll = scroll;
            try w.call.finish(w.done);
            return false;
        }
        if (w.disturbs() and l.isTaken(w)) {
            if (l.time() - w.since < user_patience) return true;
            return w.call.told("{s}", .{if (c.fc_user_busy() == c.FC_USER_ASKED)
                "The window shows a question or a dialog that only the user can answer. Tell them, and go on once they have"
            else
                "The user is busy in the window right now. Wait for them"});
        }
        if (w.stage == .beginning) {
            s.size = .{ l.app.size.x, l.app.size.y, l.app.scale };
            by_name.scale = s.size[2];
        }
        w.did = w.disturbs();
        w.acting = try l.act(w);
        w.stage = if (w.acting and w.tool == .run) .stepping else .finishing;
        w.quiet = 0;
        w.since = l.time();
        return true;
    }

    /// Whether to wait for the user. Typing is what the step `text` is for, and
    /// the metadata window that of `info`.
    fn isTaken(l: *Live, w: *Work) bool {
        if (l.app.ui.down or l.app.panel_turn != null) return true;
        const step = w.call.upcoming();
        const busy = c.fc_user_busy();
        if (busy != c.FC_USER_TYPES) l.own_field = false;
        return switch (busy) {
            c.FC_USER_FREE => false,
            c.FC_USER_TYPES => !l.own_field and !std.mem.startsWith(u8, step, "text:"),
            c.FC_USER_FILLS_IN => !std.mem.startsWith(u8, step, "info"),
            else => true,
        };
    }

    /// Do one thing as the user would, and leave the pointer, the side panel
    /// and the menus as they were.
    fn act(l: *Live, w: *Work) !bool {
        const app = l.app;
        const mouse = app.ui.mouse;
        const second = app.mouse_bare;
        const scroll = app.inspector_scroll;
        const grid_scroll = app.browser.grid.scroll;
        const disturbs = w.disturbs();
        by_name.opened = .empty;
        by_name.opened_in_masks = .empty;
        c.fc_assistant_acts(true);
        defer {
            c.fc_assistant_acts(false);
            if (disturbs) app.event(.{ .type = if (mouse.x < 0) c.FC_EVENT_LEAVE else c.FC_EVENT_MOVE, .x = mouse.x, .y = mouse.y, .second = second });
            for (std.enums.values(Section)) |s| if (by_name.opened.contains(s)) app.panels.collapsed.insert(s);
            app.panels.mask_collapsed.setUnion(by_name.opened_in_masks);
            app.inspector_scroll = scroll;
            app.browser.grid.scroll = grid_scroll;
        }
        if (w.stage == .beginning) {
            try w.call.begin(w.tool);
            return true;
        }
        return w.call.next();
    }

    /// As the window does, which may be hidden and not drawn at all.
    fn draw(l: *Live, w: *Work) void {
        const app = l.app;
        const size = app.size;
        const scroll = app.browser.grid.scroll;
        const s = w.call.s;
        _ = c.fc_headless_render(null, s.size[0], s.size[1], s.size[2]);
        app.size = size;
        app.browser.grid.scroll = scroll;
    }

    fn finish(l: *Live, w: *Work) void {
        w.call.settleEdit() catch {};
        const scroll = l.app.browser.grid.scroll;
        if (w.output) |o| {
            w.call.putBack();
            l.app.browser.grid.scroll = scroll;
            for (o, 1..) |was, fd| {
                _ = std.c.dup2(was, @intCast(fd));
                _ = std.c.close(was);
            }
            if (l.app.ui.record) |*r| r.arena.deinit();
            l.app.ui.record = null;
            c.fc_assistant_working(false);
        }
        const r = w.request;
        const result: protocol.Result = .{ .content = w.call.content.items, .failed = w.call.failed };
        r.answer = std.json.Stringify.valueAlloc(r.arena.allocator(), result, .{ .emit_null_optional_fields = false }) catch
            "{\"content\":[{\"type\":\"text\",\"text\":\"Not enough memory\"}],\"failed\":true}";
        l.now = null;
        c.fc_request_redraw();
        r.done.store(true, .release); // from here on it is gone
    }
};

const Work = struct {
    request: *Request,
    call: tools.Call,
    tool: tools.Tool = .look,
    stage: enum { beginning, stepping, finishing } = .beginning,
    /// Something was done that may still be going on.
    acting: bool = false,
    /// It was something the user would notice.
    did: bool = false,
    quiet: usize = 0,
    done: bool = true,
    since: i64 = 0,
    output: ?[2]c_int = null,

    /// Whether what comes next is anything the user would notice.
    fn disturbs(w: *const Work) bool {
        return switch (w.tool) {
            .open, .set_edit, .pictures => true,
            .run => w.stage == .stepping and w.call.upcoming().len > 0,
            .look => std.mem.eql(u8, w.call.view(), "grid"),
            .get_edit, .measure, .guide => false,
        };
    }
};

test "assistants are let in, and turned away again at once" {
    const t = std.testing;
    var app: App = undefined;
    app.gpa = t.allocator;
    var l: Live = .init(&app, t.io);
    defer l.arena.deinit();
    defer l.waiting.deinit(t.allocator);
    for (0..2) |_| {
        l.set(true);
        try t.expect(l.on.load(.acquire));
        const client = c.fc_assistant_connect();
        try t.expect(client >= 0);
        defer _ = std.c.close(client);
        l.set(false);
        try t.expectEqual(@as(c_int, -1), c.fc_assistant_connect());
        // One that was connected already is hung up on when it asks.
        protocol.writeAll(client, "{}\n") catch {};
        var byte: [1]u8 = undefined;
        try t.expect(std.c.read(client, &byte, 1) <= 0);
    }
}
