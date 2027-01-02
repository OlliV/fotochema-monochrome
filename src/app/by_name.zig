//! Using the controls of the interface by the names they show, for scripts and
//! `mcp/mcp.zig`. Everything still goes through the events a mouse would send.
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const Section = @import("../document/settings.zig").Section;
const tips = @import("../ui/tips.zig");
const Medium = @import("../document/edits/edit.zig").Medium;
const Control = @import("../ui/ui.zig").Control;

/// `crop` for `FC_CMD_CROP`, or its number.
pub fn command(name: []const u8) ?c_int {
    if (std.fmt.parseInt(c_int, name, 10)) |n| return n else |_| {}
    inline for (commands) |known| if (std.ascii.eqlIgnoreCase(known[prefix.len..], name)) return @field(c, known);
    return null;
}

const prefix = "FC_CMD_";
const commands = blk: {
    @setEvalBranchQuota(1_000_000);
    var names: []const []const u8 = &.{};
    for (std.meta.declarations(c)) |d| if (std.mem.startsWith(u8, d, prefix)) {
        names = names ++ .{d};
    };
    break :blk names;
};

/// Without what only says that there is more to come.
fn plain(name: []const u8) []const u8 {
    var s = name;
    for ([_][]const u8{ "▾", "…" }) |end| if (std.mem.endsWith(u8, s, end)) {
        s = s[0 .. s.len - end.len];
    };
    return std.mem.trim(u8, s, " ");
}

fn same(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(plain(a), plain(b));
}

/// What is asked for: `Reset`, `Grade/Reset`, or `Reset#2` for the second.
const Query = struct {
    group: ?[]const u8 = null,
    name: []const u8,
    number: ?usize = null,

    fn parse(text: []const u8) Query {
        var q: Query = .{ .name = text };
        if (std.mem.findScalarLast(u8, q.name, '#')) |at| if (std.fmt.parseInt(usize, q.name[at + 1 ..], 10)) |n| {
            q.number = n;
            q.name = q.name[0..at];
        } else |_| {};
        if (std.mem.findScalar(u8, q.name, '/')) |at| {
            q.group = q.name[0..at];
            q.name = q.name[at + 1 ..];
        }
        return q;
    }

    fn fits(q: Query, k: *const Control) bool {
        // A heading is not inside its section.
        if (q.group) |g| if (k.kind == .section or !same(g, k.group)) return false;
        return same(q.name, k.name) or k.kind == .button and k.text.len > 0 and same(q.name, k.text);
    }
};

const Use = enum { press, slide };

fn controls(app: *const App) []const Control {
    return if (app.ui.record) |*r| r.controls.items else &.{};
}

/// Pixels per point to draw with. A window needs its own, or it would have to
/// draw all letters again.
pub var scale: f32 = 1;

/// Sections that were opened to find something in them.
pub var opened: std.EnumSet(Section) = .empty;
/// The same for tools inside masks.
pub var opened_in_masks: @FieldType(@import("../ui/panels.zig").Layout, "mask_collapsed") = .empty;

/// Twice, as the side panel only notices after drawing that it was scrolled too
/// far, and then everything in it moves.
pub fn draw(size: [3]f32) void {
    for (0..2) |_| _ = c.fc_headless_render(null, size[0], size[1], scale);
}

/// Returns whether there is a section of that name that was closed, or had some closed in it.
fn openSection(app: *App, name: []const u8) bool {
    for (Section.tools) |s| if (same(name, s.title()) and app.panels.collapsed.contains(s)) {
        app.panels.collapsed.remove(s);
        opened.insert(s);
        return true;
    };
    if (same(name, Section.masks.title()) and app.panels.mask_collapsed.count() > 0) {
        opened_in_masks.setUnion(app.panels.mask_collapsed);
        app.panels.mask_collapsed = .empty;
        return true;
    }
    return false;
}

/// The control of that name, scrolled into view and in an open section. Its
/// texts are gone after the next redraw.
fn find(app: *App, size: [3]f32, text: []const u8, use: Use) !Control {
    const q: Query = .parse(text);
    draw(size);
    for (0..4) |_| {
        var found: ?Control = null;
        var count: usize = 0;
        for (controls(app)) |*k| {
            if ((k.kind == .slider) != (use == .slide) or !q.fits(k)) continue;
            count += 1;
            if (q.number == null or q.number == count) found = found orelse k.*;
        }
        if (count > 1 and q.number == null) {
            std.debug.print("There are {d} called {s}:", .{ count, text });
            for (controls(app)) |*k| if ((k.kind == .slider) == (use == .slide) and q.fits(k)) std.debug.print(" {s}{s}{s},", .{ if (k.kind == .section) "the heading" else k.group, if (k.kind == .section) " " else if (k.group.len > 0) "/" else "", k.name });
            std.debug.print(" in this order. Name the section, or add #1, #2…\n", .{});
            return error.SeveralControls;
        }
        const k = found orelse {
            if (!openSection(app, q.group orelse return error.NoSuchControl)) return error.NoSuchControl;
            draw(size);
            continue;
        };
        if (k.inView()) {
            if (k.enabled) return k;
            std.debug.print("{s} can’t be used now\n", .{text});
            return error.ControlDisabled;
        }
        app.scrollTo(k.at, k.clip);
        draw(size);
    }
    return error.ControlOutOfView;
}

pub fn press(app: *App, size: [3]f32, name: []const u8) !void {
    const at = (try find(app, size, name, .press)).at.center();
    app.event(.{ .type = c.FC_EVENT_DOWN, .x = at.x, .y = at.y, .clicks = 1 });
    app.event(.{ .type = c.FC_EVENT_UP, .x = at.x, .y = at.y });
}

/// `value` is what the slider would show, unless it shows something in words:
/// `list` prints its limits then.
pub fn slide(app: *App, size: [3]f32, name: []const u8, value: f32) !void {
    const k = try find(app, size, name, .slide);
    const s = k.slider.?;
    const at = k.at.center();
    if (!std.math.isFinite(value) or value < s.min - 1e-4 or value > s.max + 1e-4) {
        std.debug.print("{s} goes from {d} to {d}\n", .{ name, s.min, s.max });
        return error.OutOfRange;
    }
    const x = at.x + (value - s.value) / (s.max - s.min) * s.track;
    app.event(.{ .type = c.FC_EVENT_DOWN, .x = at.x, .y = at.y, .clicks = 1 });
    app.event(.{ .type = c.FC_EVENT_MOVE, .x = x, .y = at.y });
    app.event(.{ .type = c.FC_EVENT_UP, .x = x, .y = at.y });
    const now = find(app, size, name, .slide) catch return;
    std.debug.print("{s}: {s}\n", .{ name, now.text });
}

/// Print what can be pressed or slid, of one section or all that is there.
pub fn list(app: *App, size: [3]f32, section: []const u8) void {
    while (openSection(app, section)) {}
    draw(size);
    var group: []const u8 = "";
    var any = false;
    for (controls(app)) |*k| {
        if (section.len > 0 and !same(section, k.group)) continue;
        any = true;
        if (!std.mem.eql(u8, group, k.group)) {
            group = k.group;
            std.debug.print("[{s}]\n", .{group});
        }
        if (k.kind == .section) {
            // Those inside a mask have names of their own.
            if (!same(k.name, k.group)) std.debug.print("  {s}{s}\n", .{ k.name, if (k.on) "" else " (closed)" }) else if (!k.on) std.debug.print("  (closed)\n", .{});
            continue;
        }
        std.debug.print("  {s} {s}", .{ @tagName(k.kind), k.name });
        if (k.text.len > 0) std.debug.print(": {s}", .{k.text});
        if (k.slider) |s| std.debug.print(" ({d} to {d}, now {d})", .{ s.min, s.max, s.value });
        if (k.on) std.debug.print(" [on]", .{});
        if (!k.enabled) std.debug.print(" [disabled]", .{});
        if (k.inView()) std.debug.print(" @{d:.0},{d:.0}", .{ k.at.center().x, k.at.center().y });
        if (section.len > 0) if (tipFor(k, if (app.doc) |d| d.edit.medium else .film)) |tip| std.debug.print(" · {s}", .{tip});
        std.debug.print("\n", .{});
    }
    if (!any) std.debug.print("Nothing is called {s}. Sections are only there on the Edit page, with a picture open\n", .{section});
}

fn tipFor(k: *const Control, medium: Medium) ?[]const u8 {
    for (Section.tools) |s| if (s.suits(medium) and same(k.group, s.titleFor(medium))) for (tips.of(s, medium)) |t| if (std.mem.eql(u8, t.name, k.name)) return t.text;
    return null;
}

test "controls are found by name, section and number" {
    const t = std.testing;
    const k: Control = .{ .kind = .button, .group = "Grade", .name = "Presets ▾", .at = .{ .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 }, .clip = .{ .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 } };
    try t.expect(Query.parse("presets").fits(&k));
    try t.expect(Query.parse("Grade/Presets").fits(&k));
    try t.expect(!Query.parse("Frame/Presets").fits(&k));
    try t.expectEqual(@as(?usize, 2), Query.parse("Grade/Presets#2").number);
    try t.expect(Query.parse("Grade/Presets#2").fits(&k));
    var heading = k;
    heading.kind = .section;
    try t.expect(Query.parse("presets").fits(&heading));
    try t.expect(!Query.parse("Grade/Presets").fits(&heading));
}

test "commands have the names of their constants" {
    try std.testing.expectEqual(@as(?c_int, c.FC_CMD_ROTATE_CW), command("rotate_cw"));
    try std.testing.expectEqual(@as(?c_int, 3), command("3"));
    try std.testing.expectEqual(@as(?c_int, null), command("nothing"));
}
