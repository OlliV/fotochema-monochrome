//! `--mcp`: what an assistant starts. It talks MCP over stdin and stdout, and
//! passes what is to be done to the app that is open, over a socket that only
//! this user can reach (`live.zig`). It opens the app when a tool is first
//! used, not before, as assistants start their servers whenever they are opened.
const std = @import("std");
const c = @import("c");
const protocol = @import("protocol.zig");

const Value = std.json.Value;
const Allocator = std.mem.Allocator;

const instructions =
    \\Fotochema Monochrome, the photo editor for film scanned with a camera and for digital pictures, in monochrome and in color, as the user has it open. You work in the same window: they see each change, can take over at any time and undo with Cmd Z. Edits are saved beside the pictures, which are never changed themselves. If a picture already has edits, your changes go into a new version, so tell the user which one.
    \\
    \\Each picture is either film (a negative or a positive) or digital, and either monochrome or color, and has the tools for that. The steps press:Film#1, press:Digital, press:Monochrome and press:Color switch, but ask the user before changing what they chose. A file from a camera starts as digital even if it is a scan of film, as the app can't tell: if it shows a negative or a slide, it has to be switched to film first.
    \\
    \\Look before and after changing something, and measure rather than guess. The usual order: framing (Frame), film base and range (Film; Auto there finds them), then brightness and contrast (Grade), then local work. Digital pictures have a White point instead of Film. In color, set the white balance first: Color head for film, after Auto in Film, and White balance for digital; Grade then has color wheels and Saturation as well. A good print usually has a little pure black and hardly any pure white, but that depends on the picture and on what the user wants. The controls of a section and what they do are listed by the step controls:SECTION, and guide has the user guide.
    \\
    \\For a whole roll: open the folder, look at the grid, select the frames with pictures, make sure that they are film, measure them as one roll (cmd:roll, for negatives) so that they share the film base, and in color the balance, then go through them one by one. Say which ones need the user's own judgement rather than deciding everything. Only the user can confirm deleting something. Ask before exporting.
;

const off = "Fotochema Monochrome doesn't let assistants in at the moment. Ask the user to open it and turn on “Let assistants use the app” under Fotochema Monochrome › Settings… › Assistant, and then try again.";

pub fn run(gpa: Allocator, io: std.Io) !void {
    var lines: protocol.Lines = .{ .gpa = gpa, .from = 0 };
    defer lines.deinit();
    var speaker: protocol.Speaker = .{ .gpa = gpa, .to = 1, .instructions = instructions, .tools = @embedFile("live.json") };
    var relay: Relay = .{ .gpa = gpa, .io = io };
    while (try lines.wait()) {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        try speaker.answer(&relay, arena.allocator(), try lines.take(arena.allocator()));
    }
}

const Relay = struct {
    gpa: Allocator,
    io: std.Io,

    pub fn call(r: *Relay, arena: Allocator, name: []const u8, args: Value) !protocol.Result {
        const socket = try r.reach() orelse return say(arena, off);
        defer _ = std.c.close(socket);
        protocol.send(r.gpa, socket, .{ .tool = name, .arguments = args }) catch return say(arena, closed);
        var lines: protocol.Lines = .{ .gpa = r.gpa, .from = socket };
        defer lines.deinit();
        if (!try lines.wait()) return say(arena, closed);
        return std.json.parseFromSliceLeaky(protocol.Result, arena, try lines.take(arena), .{ .ignore_unknown_fields = true }) catch say(arena, "The app answered something unexpected. It may be of another version: ask the user to quit and open it again.");
    }

    const closed = "Fotochema Monochrome was closed, or assistants were turned off in its Settings. Ask the user before going on.";

    fn say(arena: Allocator, what: []const u8) !protocol.Result {
        const content = try arena.alloc(protocol.Content, 1);
        content[0] = .{ .type = "text", .text = what };
        return .{ .content = content, .failed = true };
    }

    /// The app, opened if need be. Null if it doesn't want assistants.
    fn reach(r: *Relay) !?c_int {
        const first = c.fc_assistant_connect();
        if (first >= 0) return first;
        var on: [8]u8 = @splat(0);
        c.fc_get_setting("assistant", &on, on.len);
        if (on[0] != '1') return null;
        c.fc_open_app();
        for (0..200) |_| {
            try r.io.sleep(.fromMilliseconds(100), .awake);
            const s = c.fc_assistant_connect();
            if (s >= 0) return s;
        }
        return null;
    }
};
