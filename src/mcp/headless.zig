//! The app as an MCP server without a window, for coding agents: `--mcp-headless`
//! speaks to the client over stdin and stdout. It is the real interface, as in
//! script mode, but stays open between calls and works on copies.
const std = @import("std");
const c = @import("c");
const App = @import("../app/app.zig").App;
const main = @import("../main.zig");
const camera_profile = @import("../resources/camera_profile/camera_profile.zig");
const files = @import("files.zig");
const protocol = @import("protocol.zig");
const tools = @import("tools.zig");
const profiles = @import("../resources/camera_profile/library.zig");
const scripts = @import("../app/script.zig");

const Value = std.json.Value;
const Allocator = std.mem.Allocator;

const instructions =
    \\Fotochema Monochrome, the photo editor for scanned film and digital pictures, in monochrome and in color, running without a window. Start with open. Then use run to press and slide controls by name, set_edit to change settings directly, and look to see the result. The steps press:Film#1, press:Digital, press:Monochrome and press:Color choose what kind of picture it is, which changes the tools. Several steps in one run are quicker than several calls. Questions the app asks are printed with the step that answers yes; before saying yes to deleting originals, ask the user. Dialogs for choosing files don't appear: use steps with a path instead. After a new build the server starts anew by itself and opens the same picture.
;

/// Milliseconds a call waits for background work.
const patience = 120_000;
/// What stdout and stderr were, while they go to a file.
var output: ?[2]c_int = null;

/// So that a crash can be read somewhere.
pub fn giveBackOutput() void {
    const o = output orelse return;
    _ = std.c.dup2(o[0], 1);
    _ = std.c.dup2(o[1], 2);
}

extern "c" fn objc_autoreleasePoolPush() ?*anyopaque;
extern "c" fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

/// `args` are those `startAnew` gave to the new build, if any.
pub fn serve(app: *App, io: std.Io, args: []const [:0]const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(app.gpa);
    defer arena.deinit();
    const keep = arena.allocator();
    const again: ?Again = .parse(args);
    var s: Server = .{
        .session = .{ .app = app, .io = io, .keep = keep, .scratch = if (again) |a| a.scratch else try files.makeScratch(keep) },
        .lines = .{ .gpa = app.gpa, .from = 0 },
        .speaker = .{ .gpa = app.gpa, .to = undefined, .instructions = instructions, .tools = @embedFile("tools.json") },
        .exe = try std.process.executablePathAlloc(io, keep),
        .exe_stamp = null,
    };
    defer s.lines.deinit();
    s.exe_stamp = .of(s.exe);
    try s.session.openLog();
    output = .{ std.c.dup(1), std.c.dup(2) };
    s.speaker.to = output.?[0];
    s.catchOutput();
    defer giveBackOutput();

    c.fc_headless_ask();
    app.ui.record = .{ .arena = .init(app.gpa) };
    app.setPresetFolder(try s.session.folder("presets"));
    profiles.setFolder(app.gpa, io, try s.session.folder("processes"));
    app.browser.cache = try s.session.folder("cache");
    app.trash_folder = try s.session.folder("trash");
    if (again) |a| {
        s.speaker.greeted = a.greeted;
        s.session.originals = a.originals;
        try s.lines.pending.appendSlice(app.gpa, a.pending);
        if (a.originals) app.trash_folder = "";
        s.restarted = true;
        if (a.greeted) try s.speaker.say(.{ .jsonrpc = "2.0", .method = "notifications/tools/list_changed" });
        if (a.picture.len > 0) app.openNew(a.picture);
    }
    try s.listen();
    files.remove(io, s.session.scratch);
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

const Server = struct {
    session: tools.Session,
    lines: protocol.Lines,
    speaker: protocol.Speaker,
    exe: [:0]const u8,
    exe_stamp: ?files.Stamp,
    /// A new build has taken over and not said so yet.
    restarted: bool = false,

    fn listen(s: *Server) !void {
        while (try s.lines.wait()) {
            try s.startAnew();
            const pool = objc_autoreleasePoolPush();
            defer objc_autoreleasePoolPop(pool);
            var arena: std.heap.ArenaAllocator = .init(s.session.app.gpa);
            defer arena.deinit();
            try s.speaker.answer(s, arena.allocator(), try s.lines.take(arena.allocator()));
        }
    }

    fn catchOutput(s: *const Server) void {
        _ = std.c.dup2(s.session.log, 1);
        _ = std.c.dup2(s.session.log, 2);
    }

    /// If the app was built again since this started, let the new one go on.
    fn startAnew(s: *Server) !void {
        const now = files.Stamp.of(s.exe) orelse return; // while it is being built
        if (s.exe_stamp) |was| if (std.meta.eql(was, now)) return;
        s.exe_stamp = now;
        const keep = s.session.keep;
        var picture: []const u8 = "";
        if (s.session.app.doc) |d| {
            if (!s.session.originals) s.session.app.save();
            picture = d.path;
        }
        const argv = [_:null]?[*:0]const u8{
            s.exe.ptr,
            "--mcp-headless",
            Again.flag,
            if (s.speaker.greeted) "1" else "0",
            if (s.session.originals) "1" else "0",
            s.session.scratch.ptr,
            (try keep.dupeSentinel(u8, picture, 0)).ptr,
            (try keep.dupeSentinel(u8, s.lines.pending.items, 0)).ptr,
        };
        giveBackOutput();
        _ = std.c.execve(s.exe.ptr, &argv, @ptrCast(std.c.environ));
        s.catchOutput(); // it can't be started, so this one goes on
    }

    pub fn call(s: *Server, arena: Allocator, name: []const u8, args: Value) !protocol.Result {
        var k: tools.Call = .{ .s = &s.session, .arena = arena, .args = args };
        if (s.restarted) {
            s.restarted = false;
            try k.say("(The app was built again, so this is the new one{s})", .{if (s.session.originals) ". Edits that weren't saved are gone." else ", with the same picture open."});
            _ = try s.settle();
        }
        s.use(&k, std.meta.stringToEnum(tools.Tool, name).?) catch |e| try k.fail(e);
        k.putBack();
        return .{ .content = k.content.items, .failed = k.failed };
    }

    fn use(s: *Server, k: *tools.Call, tool: tools.Tool) !void {
        try k.begin(tool);
        while (try k.next()) {}
        try k.finish(try s.settle());
    }

    fn settle(s: *Server) !bool {
        return scripts.settle(s.session.io, &s.session.size, patience);
    }
};
