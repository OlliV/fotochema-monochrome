//! What the tools of the MCP server do, with a window (`live.zig`) and without
//! (`headless.zig`). A call begins, goes through its steps and finishes; in
//! between, whoever runs it waits for work in the background.
const std = @import("std");
const c = @import("c");
const App = @import("../app/app.zig").App;
const Document = @import("../document/document.zig").Document;
const Edit = @import("../document/edits/edit.zig").Edit;
const Medium = @import("../document/edits/edit.zig").Medium;
const modes = @import("../document/modes.zig");
const settings = @import("../document/settings.zig");
const sidecar = @import("../document/sidecar.zig");
const analysis = @import("../pipeline/analysis/film_range.zig");
const curve = @import("../pipeline/tone/curve.zig");
const listing = @import("../app/browser/listing.zig");
const by_name = @import("../app/by_name.zig");
const main = @import("../main.zig");
const files = @import("files.zig");
const guide = @import("guide.zig");
const patch = @import("patch.zig");
const protocol = @import("protocol.zig");
const scripts = @import("../app/script.zig");

const Value = std.json.Value;
const Allocator = std.mem.Allocator;
const member = protocol.member;
const text = protocol.text;

/// More text than that is cut.
const most_text = 24_000;

extern "c" fn fflush(file: ?*anyopaque) c_int;

/// What lasts from one call to the next.
pub const Session = struct {
    app: *App,
    io: std.Io,
    /// For what the app keeps parts of, such as steps.
    keep: Allocator,
    /// A folder for copies and the log.
    scratch: [:0]const u8,
    /// Of the window: its width, height and pixels per point.
    size: [3]f32 = main.usual_size,
    /// In the window the user has open.
    live: bool = false,
    /// The user's own files are open, rather than copies.
    originals: bool = false,
    copies: usize = 0,
    /// Where stdout and stderr go, and up to where that was passed on.
    log: c_int = -1,
    log_read: i64 = 0,
    /// Only with a window: the version of each picture that is the
    /// assistant's to change, by path. See `Call.settleEdit`.
    mine: std.StringHashMapUnmanaged(u32) = .empty,

    pub fn folder(s: *Session, name: []const u8) ![]const u8 {
        const path = try std.fmt.allocPrint(s.keep, "{s}/{s}", .{ s.scratch, name });
        try std.Io.Dir.cwd().createDirPath(s.io, path);
        return path;
    }

    pub fn openLog(s: *Session) !void {
        const log = try std.fmt.allocPrintSentinel(s.keep, "{s}/log", .{s.scratch}, 0);
        s.log = std.c.open(log.ptr, .{ .ACCMODE = .RDWR, .CREAT = true, .TRUNC = true, .APPEND = true, .CLOEXEC = true }, @as(c_uint, 0o600));
        if (s.log < 0) return error.NoLog;
    }

    /// What was printed since the last time.
    fn printed(s: *Session, arena: Allocator) ![]const u8 {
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

    fn claim(s: *Session, path: []const u8, version: u32) !void {
        const entry = try s.mine.getOrPut(s.keep, path);
        if (!entry.found_existing) entry.key_ptr.* = try s.keep.dupe(u8, path);
        entry.value_ptr.* = version;
    }

    fn isMine(s: *const Session, path: []const u8, version: u32) bool {
        return if (s.mine.get(path)) |v| v == version else false;
    }
};

/// The version an assistant starts for its own changes.
const own_version = "Assistant";

pub const Tool = enum { open, run, look, get_edit, set_edit, pictures, measure, guide };

/// Steps that make sense in the user's window. The others are for tests, wait
/// without letting the window go on, or write wherever they are told to.
const live_steps = [_][]const u8{ "press", "slide", "controls", "cmd", "menu", "key", "text", "info", "infodone", "infomenu", "save", "exportall", "exportto", "sheet", "search" };

pub const Call = struct {
    s: *Session,
    arena: Allocator,
    args: Value,
    tool: Tool = .look,
    content: std.ArrayList(protocol.Content) = .empty,
    /// What `run` has left to do, and has done.
    steps: []const Value = &.{},
    at: usize = 0,
    failed: bool = false,
    /// Of the picture as it was before the last step, with a window.
    before: ?struct { doc: *Document, version: u32, edit: Edit } = null,
    /// The window's own height, while the grid is drawn higher.
    usual_height: ?f32 = null,

    pub fn say(call: *Call, comptime fmt: []const u8, args: anytype) !void {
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

    pub fn told(call: *Call, comptime fmt: []const u8, args: anytype) error{ Told, OutOfMemory } {
        call.say(fmt, args) catch return error.OutOfMemory;
        return error.Told;
    }

    fn flag(call: *const Call, name: []const u8, usual: bool) !bool {
        const v = member(call.args, name) orelse return usual;
        return if (v == .bool) v.bool else error.BadArguments;
    }

    /// Note what went wrong. The client is told in words.
    pub fn fail(call: *Call, e: anyerror) !void {
        call.failed = true;
        if (e == error.OutOfMemory) return error.OutOfMemory;
        if (e != error.Told) try call.say("Failed: {s}", .{@errorName(e)});
    }

    pub fn begin(call: *Call, tool: Tool) !void {
        call.tool = tool;
        switch (tool) {
            .open => try call.open(),
            .run => if (member(call.args, "steps")) |v| {
                if (v != .array) return error.BadArguments;
                call.steps = v.array.items;
            },
            .look => if (std.mem.eql(u8, call.view(), "grid")) try call.showGrid(),
            .set_edit => try call.setEdit(),
            .pictures => try call.select(),
            .get_edit, .measure, .guide => {},
        }
    }

    /// Once the work is done, or it took too long.
    pub fn finish(call: *Call, done: bool) !void {
        const s = call.s;
        try call.add(try s.printed(call.arena));
        switch (call.tool) {
            .open => {
                if (!s.app.inGrid() and s.app.message[0] != 0) return call.told("Could not open it: {s}", .{std.mem.sliceTo(&s.app.message, 0)});
                try call.state(done);
            },
            .run => {
                try call.state(done);
                if (try call.flag("look", false)) try call.look("window");
            },
            .look => try call.look(call.view()),
            .get_edit => try call.getEdit(),
            .set_edit => try call.state(done),
            .pictures => try call.list(),
            .measure => try call.measure(),
            .guide => try call.add(try guide.find(call.arena, text(member(call.args, "topic")) orelse "")),
        }
    }

    /// The step `next` takes, or "".
    pub fn upcoming(call: *const Call) []const u8 {
        return if (call.at < call.steps.len) text(call.steps[call.at]) orelse "" else "";
    }

    pub fn view(call: *const Call) []const u8 {
        return text(member(call.args, "what")) orelse "window";
    }

    fn open(call: *Call) !void {
        const s = call.s;
        const app = s.app;
        var given = text(member(call.args, "path")) orelse return error.BadArguments;
        // Or the name of one in the folder that is shown.
        var there: [4096]u8 = undefined;
        if (call.named(given)) |i| given = app.browser.pathOf(i, &there) orelse given;
        const copy = !s.live and try call.flag("copy", true);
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
    }

    /// The next step of `run`. Returns whether there was one.
    pub fn next(call: *Call) !bool {
        if (call.failed or call.at >= call.steps.len) return false;
        const s = call.s;
        const given = text(call.steps[call.at]) orelse return error.BadArguments;
        const verb = given[0 .. std.mem.findScalar(u8, given, ':') orelse given.len];
        if (s.live) {
            for (live_steps) |known| {
                if (std.mem.eql(u8, known, verb)) break;
            } else return call.told("Step {d}, {s}: there is no such step in the window of the user. There are {s}", .{ call.at + 1, given, comptime blk: {
                var all: []const u8 = "";
                for (live_steps) |v| all = all ++ (if (all.len > 0) ", " else "") ++ v;
                break :blk all;
            } });
            if (commandOf(given)) |cmd| {
                if (cmd == c.FC_CMD_CONFIRMED) return call.told("Step {d}: only the user can answer that, in the window", .{call.at + 1});
                if (cmd == c.FC_CMD_SAVE_PDF and std.mem.startsWith(u8, given, "menu")) return call.told("Step {d}: use cmd:save_pdf, so that the user chooses where", .{call.at + 1});
                if (try call.settleRoll(cmd)) return true; // and this step after that
            }
            // Only now is it known that the metadata will be changed.
            if (s.app.fillsInSeveral() and std.mem.eql(u8, given, "infodone:ok")) {
                if (!s.app.inGrid()) return call.told("Step {d}: the picture isn't open, so its edits could not be kept in a version of their own. Use infodone:cancel, then open it or select it in the grid", .{call.at + 1});
                if (try call.settleSelected()) return true;
            }
        } else for ([_][]const u8{ "open", "browse", "library", "search" }) |other| {
            // Those would not go through the copies.
            if (std.mem.eql(u8, verb, other)) return call.told("Step {d}: use the tool open instead", .{call.at + 1});
        }
        call.at += 1;
        call.remember();
        scripts.step(s.io, &s.size, try s.keep.dupeSentinel(u8, given, 0)) catch |e| {
            try call.add(try s.printed(call.arena));
            try call.say("Step {d} of {d}, {s}, failed: {s}{s}", .{ call.at, call.steps.len, given, @errorName(e), switch (e) {
                error.NoSuchControl => ". The step controls: lists what is there",
                error.BadStep => ". There is no such step, or it needs something else after the colon",
                else => "",
            } });
            call.failed = true;
            return false;
        };
        return true;
    }

    fn commandOf(step: []const u8) ?c_int {
        if (std.mem.startsWith(u8, step, "cmd:")) return by_name.command(step[4..]);
        if (std.mem.startsWith(u8, step, "menu:")) return by_name.command(step[5 .. std.mem.findScalar(u8, step, ',') orelse step.len]);
        return null;
    }

    // ---- leaving the user's edits as they are

    fn remember(call: *Call) void {
        call.before = null;
        if (!call.s.live) return;
        const d = call.s.app.doc orelse return;
        d.commit();
        call.before = .{ .doc = d, .version = d.version().number, .edit = d.edit };
    }

    /// Whether the version of the open picture that is in use has nothing of
    /// the user's, who may have edited it before.
    fn isOpen(call: *Call, d: *Document, edit: *const Edit) !bool {
        const v = d.version();
        if (std.mem.eql(u8, v.name.slice(), own_version) or call.s.isMine(d.path, v.number)) return true;
        if (d.versions.items.len > 1 or settings.differences(edit, &d.start).count() > 0) return false;
        try call.s.claim(d.path, v.number);
        return true;
    }

    /// After a step and all it started: if it changed edits of the user's, move
    /// the change to a version of its own.
    pub fn settleEdit(call: *Call) !void {
        const was = call.before orelse return;
        call.before = null;
        const app = call.s.app;
        const d = app.doc orelse return;
        if (d != was.doc or d.version().number != was.version or std.meta.eql(d.edit, was.edit)) return;
        if (try call.isOpen(d, &was.edit)) return;
        const new = d.edit;
        const v = d.version();
        var at = v.history.items.len;
        while (at > 0) {
            at -= 1;
            if (std.meta.eql(v.history.items[at], was.edit)) break;
        } else return;
        v.history.shrinkRetainingCapacity(at + 1);
        v.position = at;
        d.edit = was.edit;
        try call.ownVersion(d);
        d.edit = new;
        app.commit();
    }

    fn ownVersion(call: *Call, d: *Document) !void {
        const app = call.s.app;
        try d.apply(call.s.io, .{ .add = true, .name = .of(own_version) });
        app.other_paper = false;
        try call.s.claim(d.path, d.version().number);
        try call.say("The picture had edits already, so this went into a new version, {d}. The user's own version is as it was", .{d.version().number});
    }

    /// Before a command that changes all pictures selected in the grid: start
    /// new versions if any of them has edits of the user's. Returns whether it
    /// did, which takes a while.
    fn settleRoll(call: *Call, cmd: c_int) !bool {
        switch (cmd) {
            c.FC_CMD_ROLL, c.FC_CMD_ROLL_SHARE, c.FC_CMD_BEND, c.FC_CMD_PASTE, c.FC_CMD_PRESET_APPLY => {},
            else => return false,
        }
        return call.settleSelected();
    }

    fn settleSelected(call: *Call) !bool {
        const app = call.s.app;
        const b = &app.browser;
        const l = b.listing orelse return false;
        if (!app.inGrid()) return false;
        const any = b.picked() > 0;
        var edited: usize = 0;
        var buf: [4096]u8 = undefined;
        for (l.items, 0..) |item, i| {
            if (item.folder or !b.isTarget(i, any) or item.stamp.edits == 0) continue;
            edited += @intFromBool(!call.s.isMine(b.pathOf(i, &buf) orelse continue, item.version));
        }
        for (l.items, 0..) |item, i| {
            if (item.folder or !b.isTarget(i, any)) continue;
            const path = b.pathOf(i, &buf) orelse continue;
            // As `Document.apply` numbers them.
            try call.s.claim(path, if (edited == 0) item.version else try nextVersion(call, path));
        }
        if (edited == 0) return false;
        if (app.pasting != null or app.batch != null or app.stitching != null or app.exporting != null) return call.told("The app is still reading or writing files. Call run without steps to wait", .{});
        app.changeAll(.{ .add = true, .name = .of(own_version) }, own_version, false);
        try call.say("{d} of these had edits already, so all of them were given a new version for this. The user's own versions are as they were", .{edited});
        return true;
    }

    /// The number a version added to that picture gets.
    fn nextVersion(call: *Call, path: []const u8) !u32 {
        const s = call.s;
        if (s.app.doc) |d| if (std.mem.eql(u8, d.path, path)) return newest(d.versions.items) + 1;
        var arena: std.heap.ArenaAllocator = .init(s.app.gpa);
        defer arena.deinit();
        const saved = sidecar.peek(arena.allocator(), s.io, path) orelse return 2;
        return newest(saved.versions) + 1;
    }

    fn newest(versions: anytype) u32 {
        var n: u32 = 1;
        for (versions) |v| n = @max(n, v.number);
        return n;
    }

    // ---- the folder

    /// The picture of that name in the grid, with or without its extension.
    fn named(call: *const Call, name: []const u8) ?usize {
        const b = &call.s.app.browser;
        const l = b.listing orelse return null;
        for (b.visible.items) |i| {
            const n = l.items[i].name;
            if (std.ascii.eqlIgnoreCase(n, name) or std.ascii.eqlIgnoreCase(std.fs.path.stem(n), name)) return i;
        }
        if (!l.found) return null;
        if (b.indexOf(name)) |i| return i;
        // By the name of the file, if only one of them has it.
        var only: ?usize = null;
        for (b.visible.items) |i| {
            const n = std.fs.path.basename(l.items[i].name);
            if (!std.ascii.eqlIgnoreCase(n, name) and !std.ascii.eqlIgnoreCase(std.fs.path.stem(n), name)) continue;
            if (only != null) return null;
            only = i;
        }
        return only;
    }

    fn select(call: *Call) !void {
        const app = call.s.app;
        const b = &app.browser;
        const wanted = member(call.args, "select") orelse return;
        if (wanted != .array) return error.BadArguments;
        if (b.listing == null) return call.told("No folder is shown. Open one", .{});
        for (wanted.array.items) |v| {
            const name = text(v) orelse return error.BadArguments;
            if (call.named(name) == null and !std.mem.eql(u8, name, "all")) return call.told("There is no {s} in the grid. Nothing was selected", .{name});
        }
        app.setPage(.grid);
        b.pickNone();
        var first: ?usize = null;
        for (wanted.array.items) |v| {
            const i = call.named(v.string) orelse {
                b.pickAll();
                continue;
            };
            b.tiles[i].picked = true;
            first = first orelse i;
        }
        if (first) |i| b.setCurrent(i);
    }

    fn list(call: *Call) !void {
        const b = &call.s.app.browser;
        const l = b.listing orelse return call.told("No folder is shown. Open one", .{});
        var out: std.ArrayList(u8) = .empty;
        const a = call.arena;
        try out.print(a, "{s}: {d} pictures, {d} selected\n", .{ if (l.found) "Found in the library" else b.folder, b.visible.items.len, b.picked() });
        for (b.visible.items) |i| {
            const item = l.items[i];
            try out.print(a, "{s}{s}: {d} stars", .{ if (l.found) "/" else "", item.name, item.rating });
            if (item.rejected) try out.appendSlice(a, ", rejected");
            if (item.stamp.edits != 0) try out.appendSlice(a, ", edited");
            if (item.versions > 1) try out.print(a, ", version {d} of {d}", .{ item.version, item.versions });
            if (b.tiles[i].picked) try out.appendSlice(a, ", selected");
            if (std.mem.eql(u8, item.name, b.selected)) try out.appendSlice(a, ", current");
            try out.append(a, '\n');
        }
        for (l.items) |item| if (item.folder) try out.print(a, "folder {s}\n", .{item.name});
        try call.add(out.items);
    }

    /// Draw the grid as high as all of it, for one picture of the whole roll.
    fn showGrid(call: *Call) !void {
        const s = call.s;
        const app = s.app;
        if (app.browser.listing == null) return call.told("No folder is shown. Open one", .{});
        app.setPage(.grid);
        call.usual_height = s.size[1];
        by_name.draw(s.size);
        const grid = &app.browser.grid;
        const all = s.size[1] - grid.body.height() + grid.height(app.browser.visible.items.len);
        s.size[1] = std.math.clamp(all, s.size[1], 4000);
        by_name.draw(s.size);
    }

    /// However the call ended.
    pub fn putBack(call: *Call) void {
        call.s.size[1] = call.usual_height orelse return;
        call.usual_height = null;
        by_name.draw(call.s.size);
    }

    // ---- numbers

    fn measure(call: *Call) !void {
        const app = call.s.app;
        const d = app.doc orelse return call.told("No picture is open", .{});
        if (app.inGrid()) return call.told("The grid is shown. Open a picture first", .{});
        const share = &app.scopes.share;
        var out: std.ArrayList(u8) = .empty;
        const a = call.arena;
        try out.appendSlice(a, if (app.measuredArea(d.edit.geometry) != null) "Only inside the box drawn with Measure area; press:Measure area takes the box away if that tool is in use, and starts the tool if not.\n" else "");
        try out.appendSlice(a, "Tones of the finished picture inside the crop, 0 is black and 100 white. So much of it is at least as dark as:\n");
        for ([_]f32{ 0.01, 0.05, 0.25, 0.5, 0.75, 0.95, 0.99 }) |part| {
            const tone = toneAt(share, part);
            try out.print(a, "  {d:.0}%: tone {d:.0}, zone {s}\n", .{ part * 100, tone * 100, curve.zoneName(tone) });
        }
        try out.print(a, "Pure black: {d:.2}%, pure white: {d:.2}%\nIn each zone:", .{ share[0] * 100, share[255] * 100 });
        var zones: [curve.zones.len]f32 = @splat(0);
        for (share, 0..) |part, i| zones[@intFromFloat(@round(curve.zone(@as(f32, @floatFromInt(i)) / 255)))] += part;
        for (zones, curve.zones) |part, name| try out.print(a, " {s} {d:.0}%", .{ name, part * 100 });
        const t = d.edit.tone;
        if (modes.of(d.edit.medium).channels == .three) {
            try out.appendSlice(a, "\nIn color. The tones are how light the colors are.");
        } else if (t.invert) {
            try out.print(a, "\nNegative. In use: film base {d:.2} D, range {d:.2} D.", .{ -t.base, t.range });
            if (try analysis.measureFilm(d.gpa, &d.proxy, d.edit.view())) |f| {
                try out.print(a, " Measured inside the crop: film base {d:.2} D, range {d:.2} D", .{ -f.base, f.range });
            } else try out.appendSlice(a, " No film could be measured inside the crop");
        } else try out.appendSlice(a, "\nPositive");
        try call.add(out.items);
    }

    /// The tone that `part` of the picture is no lighter than.
    fn toneAt(share: *const [256]f32, part: f32) f32 {
        var sum: f32 = 0;
        for (share, 0..) |x, i| {
            sum += x;
            if (sum >= part) return @as(f32, @floatFromInt(i)) / 255;
        }
        return 1;
    }

    fn state(call: *Call, done: bool) !void {
        const app = call.s.app;
        var out: std.ArrayList(u8) = .empty;
        const a = call.arena;
        if (!done) try out.appendSlice(a, "Still working. Call run without steps to wait on.\n");
        try out.print(a, "Page: {s}", .{@tagName(app.page)});
        if (app.tool != .view) try out.print(a, ", tool: {s}", .{@tagName(app.tool)});
        if (app.asking()) try out.appendSlice(a, ", with a dialog open that has to be answered first");
        if (app.info != null) try out.appendSlice(a, ", with the metadata window open: info:FIELD=…, then infodone:ok");
        if (app.doc) |d| {
            const g = d.edit.geometry;
            try out.print(a, "\nPicture: {s}{s}\n  {d:.0} × {d:.0} of {d:.0} × {d:.0} pixels, {s}, {d} stars, version {d} of {d}", .{
                d.path,                                                                                                                 if (call.s.originals and !call.s.live) " (the user's own file)" else "",
                g.crop.width(),                                                                                                         g.crop.height(),
                g.src_w,                                                                                                                g.src_h,
                if (!modes.of(d.edit.medium).polarity) @tagName(d.edit.medium) else if (d.edit.tone.invert) "negative" else "positive", d.rating,
                d.current + 1,                                                                                                          d.versions.items.len,
            });
            if (d.needsSaving()) try out.appendSlice(a, ", not saved");
            if (d.canUndo()) try out.appendSlice(a, ", can undo");
            if (d.canRedo()) try out.appendSlice(a, ", can redo");
        } else try out.appendSlice(a, "\nNo picture open");
        if (call.s.live) switch (c.fc_user_busy()) {
            c.FC_USER_ASKED => try out.appendSlice(a, "\nThe window shows a question or a dialog, which only the user can answer. Tell them"),
            else => {},
        };
        const beside = if (app.doc) |d| std.mem.eql(u8, std.fs.path.dirname(d.path) orelse "", app.browser.folder) and app.page == .edit else false;
        if (app.browser.query.len > 0) {
            try out.print(a, "\nSearch for {s}, {d} shown, {d} selected", .{ app.browser.query, app.browser.visible.items.len, app.browser.picked() });
        } else if (app.browser.folder.len > 0 and !beside) try out.print(a, "\nFolder: {s}, {d} shown, {d} selected", .{ app.browser.folder, app.browser.visible.items.len, app.browser.picked() });
        const notice = std.mem.sliceTo(&app.notice, 0);
        if (notice.len > 0) try out.print(a, "\nThe app says: {s}", .{notice});
        try call.add(out.items);
    }

    fn look(call: *Call, what: []const u8) !void {
        const s = call.s;
        const whole = std.mem.eql(u8, what, "picture");
        const grid = std.mem.eql(u8, what, "grid");
        if (!whole and !grid and !std.mem.eql(u8, what, "window")) return error.BadArguments;
        if (grid) by_name.draw(s.size); // the window may have been drawn since
        const body = s.app.browser.grid.body;
        var part: [4]f32 = if (whole) .{ 0, 0, 1, 1 } else if (grid) .{ body.x0, body.y0, body.x1, @min(body.y1, body.y0 + s.app.browser.grid.height(s.app.browser.visible.items.len)) } else .{ 0, 0, s.size[0], s.size[1] };
        const limits = part;
        if (!grid) if (member(call.args, "region")) |v| {
            if (v != .array or v.array.items.len != 4) return error.BadArguments;
            for (&part, v.array.items) |*p, x| p.* = switch (x) {
                .integer => |i| @floatFromInt(i),
                .float => |f| @floatCast(f),
                else => return error.BadArguments,
            };
            for (&part, 0..) |*p, i| p.* = std.math.clamp(p.*, 0, limits[2 + i % 2]);
            if (!(part[2] > part[0] and part[3] > part[1])) return call.told("The region is empty, or outside", .{});
        };
        const longest: f32 = if (member(call.args, "longest")) |v| (if (v == .integer) @floatFromInt(std.math.clamp(v.integer, 64, 4096)) else return error.BadArguments) else if (grid) 2000 else 1440;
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
            shown = try patch.changes(call.arena, try patch.valueOf(call.arena, d.origin().*), now) orelse .{ .object = .empty };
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
        if (s.app.loader != null) return call.told("A picture is still being opened. Try again", .{});
        if (s.app.asking() or s.app.info != null) return call.told("A dialog is open. Answer it first", .{});
        const set = member(call.args, "set") orelse return error.BadArguments;
        var problem: []const u8 = "";
        var e = d.edit;
        // Strokes and repairs stay as long as the document.
        // The rest that comes with it first, so that what is asked for wins.
        if (set == .object) if (set.object.get("medium")) |m| if (m == .string) if (std.meta.stringToEnum(Medium, m.string)) |to| {
            if (!d.allows(to)) return call.told("Nothing was changed. Files from film scanners are always of film, and those without colors always monochrome", .{});
            d.setMedium(&e, to);
        };
        patch.apply(call.arena, d.arena.allocator(), &e, set, &problem) catch |err| return call.told("Nothing was changed. {s}: {s}", .{ @errorName(err), problem });
        if (!sidecar.usable(&e)) return call.told("Nothing was changed. The app could not work with these values", .{});
        if (s.live) {
            d.commit();
            if (!try call.isOpen(d, &d.edit)) try call.ownVersion(d);
        }
        d.edit = e;
        if (set.object.get("lens") != null) d.edit.lens.measure(d.source.info.sensor_diagonal);
        if (set.object.get("original") != null) d.settleOriginal(s.io, &d.edit, false);
        s.app.commit();
    }
};

test "tones are found by how much of the picture is darker" {
    var share: [256]f32 = @splat(0);
    share[51] = 0.5;
    share[204] = 0.5;
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), Call.toneAt(&share, 0.25), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.8), Call.toneAt(&share, 0.75), 1e-6);
}

test "every tool is described" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ @embedFile("tools.json"), @embedFile("live.json") }) |json| {
        const tools = try std.json.parseFromSliceLeaky(Value, arena.allocator(), json, .{});
        try std.testing.expectEqual(std.enums.values(Tool).len, tools.array.items.len);
        for (tools.array.items) |t| try std.testing.expect(std.meta.stringToEnum(Tool, t.object.get("name").?.string) != null);
    }
}

test {
    _ = patch;
    _ = guide;
}
