//! Every key there is, for tooltips, the status bar and the overview (?), so
//! that they all say the same. What a key does is in `App.key` and the menus.
const std = @import("std");
const ui = @import("ui.zig");
const geo = @import("../core/geometry/geometry.zig");
const color_panel = @import("../app/color_panel/color_panel.zig");
const Ui = ui.Ui;
const theme = ui.theme;

pub const Key = enum {
    grid,
    loupe,
    edit,
    rate,
    rate_none,
    reject,
    neighbour,
    browser,
    search,
    open,
    @"export",
    print,
    trash,
    preferences,
    overview,
    zoom,
    fit,
    zoom_in_out,
    pan,
    split,
    proof,
    hdr,
    clipping,
    zones,
    area,
    scan,
    solo,
    undo,
    copy,
    paste,
    version,
    preset,
    metadata,
    raw_metadata,
    fine,
    move,
    extend,
    select_all,
    select_none,
    look,
    trash_here,
    back,
    trash_loupe,
    invert,
    pick_base,
    pick_highlight,
    auto,
    reset_grade,
    strip,
    crop,
    straighten,
    flip_h,
    flip_v,
    turn_left,
    turn_right,
    done,
    guide_remove,
    heal,
    smaller,
    larger,
    outlines,
    other_film,
    heal_remove,
    drying,
    find_dust,
    repair_dust,
    gradient,
    radial,
    brush,
    level,
    mask_smaller,
    mask_larger,
    erase,
    red,
    mask_remove,
    mask_done,
};

const Info = struct {
    /// As on the keyboard. Apart by a space if there are several for the same.
    caps: []const u8,
    what: []const u8,
};

fn info(k: Key) Info {
    return switch (k) {
        .grid => .{ .caps = "G", .what = "Grid" },
        .loupe => .{ .caps = "E", .what = "Loupe" },
        .edit => .{ .caps = "D", .what = "Edit" },
        .rate => .{ .caps = "1–5", .what = "Rate" },
        .rate_none => .{ .caps = "0", .what = "Remove the rating" },
        .reject => .{ .caps = "X", .what = "Reject, or keep again" },
        .neighbour => .{ .caps = "← → ↑ ↓", .what = "Other pictures in the folder" },
        .browser => .{ .caps = "⌘B", .what = "File browser" },
        .search => .{ .caps = "⌥⌘F", .what = "Search the library" },
        .open => .{ .caps = "⌘O", .what = "Open a file or folder" },
        .@"export" => .{ .caps = "⌘E", .what = "Export" },
        .print => .{ .caps = "⌘P", .what = "Print" },
        .trash => .{ .caps = "⌘Delete", .what = "Move to the Trash" },
        .preferences => .{ .caps = "⌘,", .what = "Settings" },
        .overview => .{ .caps = "?", .what = "This overview" },

        .zoom => .{ .caps = "Z", .what = "1:1 and back" },
        .fit => .{ .caps = "F", .what = "Fit in the window" },
        .zoom_in_out => .{ .caps = "⌘= ⌘-", .what = "Zoom in, out" },
        .pan => .{ .caps = "Space", .what = "Hold to pan with any tool" },
        .split => .{ .caps = "Y", .what = "Before and after" },
        .proof => .{ .caps = "P", .what = "As printed on paper" },
        .hdr => .{ .caps = "⇧P", .what = "Enable HDR" },
        .clipping => .{ .caps = "J", .what = "Mark pure black and white" },
        .zones => .{ .caps = "⇧J", .what = "Show the zones" },
        .area => .{ .caps = "S", .what = "Measure an area with the scopes" },
        .scan => .{ .caps = "\\", .what = "Hold to see the untouched scan" },
        .solo => .{ .caps = "⌘F", .what = "Only the picture, full screen" },

        .undo => .{ .caps = "⌘Z ⇧⌘Z", .what = "Undo, redo" },
        .copy => .{ .caps = "⌘C", .what = "Copy settings" },
        .paste => .{ .caps = "⌘V", .what = "Paste settings" },
        .version => .{ .caps = "⌘'", .what = "New version" },
        .preset => .{ .caps = "⇧⌘N", .what = "Save a preset" },
        .metadata => .{ .caps = "⇧⌘I", .what = "Metadata" },
        .raw_metadata => .{ .caps = "⌥⌘I", .what = "What is written in the RAW" },
        .fine => .{ .caps = "⇧", .what = "Hold to move a slider finely" },

        .move => .{ .caps = "← → ↑ ↓", .what = "Go to another picture" },
        .extend => .{ .caps = "⇧", .what = "Select up to there, by arrow or click" },
        .select_all => .{ .caps = "⌘A", .what = "Select all" },
        .select_none => .{ .caps = "Esc", .what = "Select none" },
        .look => .{ .caps = "Space Enter", .what = "Look closer" },
        .trash_here => .{ .caps = "Delete", .what = "Move to the Trash" },
        .back => .{ .caps = "Esc Enter", .what = "Back to the grid" },
        .trash_loupe => .{ .caps = "Delete", .what = "Move to the Trash" },

        .invert => .{ .caps = "I", .what = "Negative or positive" },
        .pick_base => .{ .caps = "B", .what = "Pick the film base" },
        .pick_highlight => .{ .caps = "W", .what = "Pick a highlight" },
        .auto => .{ .caps = "⌘U", .what = "Auto levels" },
        .reset_grade => .{ .caps = "⇧⌘R", .what = "Reset the grade" },
        .strip => .{ .caps = "T", .what = "Test strip: vertical, horizontal, off" },

        .crop => .{ .caps = "C", .what = "Crop" },
        .straighten => .{ .caps = "⌘", .what = "Hold to straighten by a line (crop)" },
        .flip_h => .{ .caps = "⇧⌘H", .what = "Flip left and right" },
        .flip_v => .{ .caps = "⇧⌘V", .what = "Flip top and bottom" },
        .turn_left => .{ .caps = "⌘[", .what = "Turn left" },
        .turn_right => .{ .caps = "⌘]", .what = "Turn right" },
        .done => .{ .caps = "Enter Esc", .what = "Put any tool away" },
        .guide_remove => .{ .caps = "Delete", .what = "Remove the last guide" },

        .heal => .{ .caps = "H", .what = "Heal dust and scratches" },
        .smaller, .mask_smaller => .{ .caps = ", [", .what = "Smaller brush" },
        .larger, .mask_larger => .{ .caps = ". ]", .what = "Larger brush" },
        .outlines => .{ .caps = "O", .what = "Show or hide outlines" },
        .other_film => .{ .caps = "N", .what = "Copy from other film" },
        .heal_remove => .{ .caps = "Delete", .what = "Remove the repair" },
        .drying => .{ .caps = "L", .what = "Repair dust, drying marks, spills, round or rectangular patches, or moiré, or fill with AI" },
        .find_dust => .{ .caps = "A", .what = "Find dust, drying marks or spills, and drop them" },
        .repair_dust => .{ .caps = "Enter", .what = "Repair what was found" },

        .gradient => .{ .caps = "M", .what = "New gradient" },
        .radial => .{ .caps = "⇧M", .what = "New radial" },
        .brush => .{ .caps = "K", .what = "New brush mask" },
        .level => .{ .caps = "⇧", .what = "Hold for a level gradient or a circle" },
        .erase => .{ .caps = "⌥", .what = "Hold to erase instead of paint" },
        .red => .{ .caps = "O", .what = "Show the mask in red" },
        .mask_remove => .{ .caps = "Delete", .what = "Remove the mask" },
        .mask_done => .{ .caps = "Enter Esc", .what = "Put the mask away" },
    };
}

/// For `Ui.rich`: the first key that does it.
pub inline fn cap(comptime k: Key) []const u8 {
    return comptime blk: {
        const caps = info(k).caps;
        break :blk "`" ++ caps[0 .. std.mem.findScalar(u8, caps, ' ') orelse caps.len] ++ "`";
    };
}

/// All of them.
fn every(comptime k: Key) []const u8 {
    comptime {
        var out: []const u8 = "";
        var it = std.mem.tokenizeScalar(u8, info(k).caps, ' ');
        while (it.next()) |one| out = out ++ (if (out.len > 0) " " else "") ++ "`" ++ one ++ "`";
        return out;
    }
}
const all_caps = blk: {
    @setEvalBranchQuota(20_000);
    var out: std.EnumArray(Key, []const u8) = .initUndefined();
    for (std.enums.values(Key)) |k| out.set(k, every(k));
    break :blk out;
};

/// What the keys are for. The one in use comes first in the overview.
pub const Group = enum { general, view, settings, grid, loupe, film, frame, heal, masks };

fn title(g: Group) []const u8 {
    return switch (g) {
        .general => "Anywhere",
        .view => "View",
        .settings => "Settings",
        .grid => "Grid",
        .loupe => "Loupe",
        .film => "Film and grade",
        .frame => "Frame and perspective",
        .heal => "Healing",
        .masks => "Masks",
    };
}

fn keysOf(g: Group) []const Key {
    return switch (g) {
        .general => &.{ .grid, .loupe, .edit, .rate, .rate_none, .reject, .open, .search, .browser, .@"export", .print, .trash, .preferences, .overview },
        .view => &.{ .neighbour, .zoom, .fit, .zoom_in_out, .pan, .split, .proof, .hdr, .clipping, .zones, .area, .scan, .solo },
        .settings => &.{ .undo, .copy, .paste, .version, .preset, .metadata, .raw_metadata, .fine },
        .grid => &.{ .move, .extend, .select_all, .select_none, .look, .trash_here },
        .loupe => &.{ .back, .trash_loupe },
        .film => &.{ .invert, .pick_base, .pick_highlight, .auto, .reset_grade, .strip },
        .frame => &.{ .crop, .straighten, .flip_h, .flip_v, .turn_left, .turn_right, .guide_remove, .done },
        .heal => &.{ .heal, .smaller, .larger, .outlines, .other_film, .heal_remove, .drying, .find_dust, .repair_dust },
        .masks => &.{ .gradient, .radial, .brush, .level, .mask_smaller, .mask_larger, .erase, .red, .mask_remove, .mask_done },
    };
}

const row_h = 21;
const head_h = 26;
const gap = 14;
const column_w = 330;
const pad = 24;
const title_h = 58;

/// A key and what it does, as `Ui.rich` draws it.
const Row = [2][]const u8;
const Section = struct {
    title: []const u8,
    rows: []const Row,

    fn height(s: Section) f32 {
        return head_h + gap + row_h * @as(f32, @floatFromInt(s.rows.len));
    }
};

const keyboard = blk: {
    @setEvalBranchQuota(20_000);
    var out: std.EnumArray(Group, Section) = .initUndefined();
    for (std.enums.values(Group)) |g| {
        var rows: [keysOf(g).len]Row = undefined;
        for (&rows, keysOf(g)) |*r, k| r.* = .{ all_caps.get(k), info(k).what };
        const done = rows;
        out.set(g, .{ .title = title(g), .rows = &done });
    }
    break :blk out;
};

/// The DaVinci Resolve Micro Color Panel. What its keys do is in
/// `App.panelPress`, and its knobs, rings and trackballs in src/app/color_panel/dials.zig.
const panel = [_]Section{
    .{ .title = "Knobs · press to reset", .rows = &.{
        .{ "`Y Lift` `Gamma` `Gain`", "Lift, gamma, gain" },
        .{ "  with color film", "Cyan, magenta, yellow" },
        .{ "`Contrast`", "Contrast" },
        .{ "`Pivot`", "Pivot" },
        .{ "`Mid Detail`", "Clarity" },
        .{ "`Color Boost`", "Balance of the toning" },
        .{ "  with color", "Color boost" },
        .{ "`Shadows`", "Shadows" },
        .{ "`Highlights`", "Highlights" },
        .{ "`Saturation`", "Strength of the toning" },
        .{ "  with color", "Saturation" },
        .{ "`Hue`", "Hue of the toning" },
        .{ "  with color", "Hue shift" },
        .{ "`Lum Mix`", "Exposure" },
    } },
    .{ .title = "Rings and trackballs", .rows = &.{
        .{ "Rings", "Lift, gamma, gain" },
        .{ "Left ball", "Tone the shadows" },
        .{ "Middle ball", "Tone both, or the midtones" },
        .{ "Right ball", "Tone the highlights" },
        .{ "  with color", "Wheels of lift, gamma, gain" },
        .{ "`Reset` above a ring", "Reset the ring and its ball" },
        .{ "`Offset`", "Rings: film base, range, exposure" },
        .{ "`Cursor`", "Right ball moves a pointer" },
        .{ "`Select`", "Click with it, or hold to drag" },
    } },
    .{ .title = "Settings", .rows = &.{
        .{ "`Undo` `Redo`", "Undo, redo" },
        .{ "`Auto Color`", "Measure film base and range" },
        .{ "`Copy` `Paste`", "Copy, paste settings" },
        .{ "`Reset`", "Reset the grade" },
        .{ "`Add Keyfrm`", "New version" },
        .{ "`Prev` `Next` Keyfrm", "Version before, after" },
    } },
    .{ .title = "View", .rows = &.{
        .{ "`Bypass`", "Before editing" },
        .{ "`Disable`", "Hide the grade, or the mask" },
        .{ "`Play Still`", "Before and after" },
        .{ "`Wipe Still`", "Hold; right ring moves the line" },
        .{ "`Grab Still`", "Copy the preview" },
        .{ "`User`", "As printed on paper" },
        .{ "`Loop`", "Test strip" },
        .{ "`H/Lite`", "Mark black and white, or the mask" },
        .{ "`Viewer`", "Only the picture, full screen" },
    } },
    .{ .title = "Pictures", .rows = &.{
        .{ "`Prev` `Next` Clip, Frame", "Picture before, after" },
        .{ "`◀` `▶` `■`", "Star less, more, none" },
    } },
    .{ .title = "Masks", .rows = &.{
        .{ "`Prev` `Next` Node", "Whole picture, or a mask" },
        .{ "`Add Node`", "New mask by tones" },
        .{ "`Add Window`", "New radial" },
        .{ "`Delete`", "Remove the mask" },
    } },
    .{ .title = "With Shift Up held", .rows = &.{
        .{ "`Contrast`", "Paper grade" },
        .{ "`Mid Detail`", "Texture" },
        .{ "`Color Boost`", "Blending of the toning" },
        .{ "`Shadows` `Highlights`", "Toe, shoulder or roll-off" },
        .{ "`Reset` above a ring", "Reset only the toning" },
        .{ "`Reset`", "Reset the tool used last" },
        .{ "`Paste`", "Presets" },
        .{ "`Loop`", "Show masks in red" },
        .{ "`H/Lite`", "Show the zones" },
        .{ "`Viewer`", "File browser" },
        .{ "`Prev` `Next` Clip", "Version before, after" },
        .{ "`Add Node`", "New brush mask" },
        .{ "`Add Window`", "New gradient" },
        .{ "Right ball", "Move the mask" },
        .{ "Middle ball", "Width and height" },
        .{ "Rings", "Feather, turn, size" },
    } },
    .{ .title = "With Shift Down held", .rows = &.{
        .{ "`Mid Detail`", "Sharpening" },
        .{ "`Color Boost`", "Mid blending, with Tritone" },
        .{ "`Reset` above a ring", "Reset only the ring" },
        .{ "`Reset`", "All but film, frame and repairs" },
        .{ "`Delete`", "Delete the version" },
        .{ "`Viewer` `Play Still`", "To the grid and back" },
        .{ "`Prev` `Next` Clip, Frame", "First, last picture" },
        .{ "`Prev` `Next` Node", "Whole picture, last mask" },
        .{ "Middle ring", "Straighten" },
        .{ "Right ring", "Punch in" },
        .{ "Right ball", "Move the picture in its frame" },
        .{ "Middle ball", "Perspective" },
    } },
};

/// How many columns it takes if none is higher than `most`.
fn columnsFor(sections: []const Section, most: f32) usize {
    var n: usize = 1;
    var y: f32 = 0;
    for (sections) |s| {
        if (y > 0 and y + s.height() > most) {
            n += 1;
            y = 0;
        }
        y += s.height();
    }
    return n;
}

pub const Overview = struct {
    pub const Page = enum { keyboard, panel };

    /// The one shown last, which it opens with again.
    page: Page = .keyboard,
    /// Whether there is a color panel to tell about.
    panel: bool = false,
    scroll: f32 = 0,
    /// Where to choose the page, if it can be.
    tabs: geo.Rect = .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 },

    pub fn show(o: *Overview, page: Page) void {
        if (page == o.page) return;
        o.page = page;
        o.scroll = 0;
    }

    /// Whether a click there chose a page.
    pub fn click(o: *Overview, at: geo.Vec) bool {
        if (!o.panel or !o.tabs.contains(at)) return false;
        o.show(if (at.x < (o.tabs.x0 + o.tabs.x1) / 2) .keyboard else .panel);
        return true;
    }

    /// Over everything else.
    pub fn draw(o: *Overview, u: *Ui, size: geo.Vec, current: ?Group) void {
        const page: Page = if (o.panel) o.page else .keyboard;
        var order: [std.enums.values(Group).len]Section = undefined;
        var n: usize = 0;
        if (current) |g| {
            order[0] = keyboard.get(g);
            n = 1;
        }
        for (std.enums.values(Group)) |g| if (g != current) {
            order[n] = keyboard.get(g);
            n += 1;
        };
        const sections: []const Section = if (page == .panel) &panel else &order;
        const caps_w: f32 = if (page == .panel) 146 else 102;
        const columns: usize = @intFromFloat(std.math.clamp(@floor((size.x - 40 - 2 * pad) / column_w), 1, 3));
        var tall: f32 = 0;
        for (sections) |s| tall = @max(tall, s.height());
        while (columnsFor(sections, tall) > columns) tall += row_h;

        u.box(ui.rect(0, 0, size.x, size.y), .{ 0, 0, 0, 0.5 }, 0);
        const w = @as(f32, @floatFromInt(columns)) * column_w + 2 * pad;
        const h = @min(title_h + tall + pad - gap, size.y - 32);
        const card = ui.rect(@round((size.x - w) / 2), @round((size.y - h) / 2), w, h);
        u.box(card, theme.panel, 8);
        u.border(card, theme.line, 8, 1);
        const line = ui.rect(card.x0 + pad, card.y0 + 16, w - 2 * pad, 26);
        if (o.panel) {
            o.tabs = ui.rect(line.x0, line.y0, 220, line.height());
            // The click itself is taken before anything is drawn.
            _ = u.segmented(o.tabs, &.{ "Keyboard", "Color panel" }, @backingInt(page));
        } else u.label(line, "Keyboard shortcuts", .title, theme.text, .left);
        const close = "`Esc` or click to close";
        const close_w = u.richWidth(close);
        if (line.x1 - close_w > line.x0 + 230) u.rich(line.x1 - close_w, (line.y0 + line.y1) / 2, close, theme.dim);

        const body: geo.Rect = .{ .x0 = card.x0, .y0 = card.y0 + title_h, .x1 = card.x1, .y1 = card.y1 - 8 };
        o.scroll = std.math.clamp(o.scroll - u.in.scroll.y, 0, @max(0, title_h + tall + pad - gap - h));
        const outside = u.clip;
        u.clip = body;
        defer u.clip = outside;
        var x = card.x0 + pad;
        const top = body.y0 - o.scroll;
        var y = top;
        for (sections, 0..) |s, i| {
            if (y > top and y - top + s.height() > tall) {
                x += column_w;
                y = top;
            }
            const first = page == .keyboard and current != null and i == 0;
            u.label(ui.rect(x, y, column_w, head_h - 6), s.title, .strong, if (first) theme.accent else theme.text, .left);
            y += head_h;
            for (s.rows) |row| {
                u.rich(x, y + row_h / 2, row[0], theme.text);
                u.label(ui.rect(x + caps_w, y, column_w - caps_w, row_h), row[1], .body, theme.dim, .left);
                y += row_h;
            }
            y += gap;
        }
    }
};

test "the overview of the color panel can be drawn and leaves no key out" {
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(std.testing.allocator);
    for (panel) |s| for (s.rows) |row| {
        for (row) |text| {
            var it = (try std.unicode.Utf8View.init(text)).iterator();
            while (it.nextCodepoint()) |cp| try std.testing.expect(cp == '`' or ui.canDraw(cp));
        }
        try std.testing.expect(std.mem.count(u8, row[0], "`") % 2 == 0);
        try all.appendSlice(std.testing.allocator, row[0]);
        try all.append(std.testing.allocator, '\n');
    };
    for (std.enums.values(color_panel.Button)) |b| {
        const name = switch (b) {
            .prev_still, .next_still => continue, // do nothing
            .shift_up, .shift_down => continue, // have sections
            .y_lift => "`Y Lift`",
            .y_gamma => "`Gamma`",
            .y_gain => "`Gain`",
            .reset_lift, .reset_gamma, .reset_gain => "`Reset` above a ring",
            .h_lite => "`H/Lite`",
            .add_keyframe => "`Add Keyfrm`",
            .prev_keyframe, .next_keyframe => "`Prev` `Next` Keyfrm",
            .prev_node, .next_node => "`Prev` `Next` Node",
            .prev_clip, .next_clip, .prev_frame, .next_frame => "`Prev` `Next` Clip, Frame",
            .play_backward => "`◀`",
            .play_forward => "`▶`",
            .stop => "`■`", // printed as ⏹, which is an emoji to the system
            else => {
                // As the name of the field, with capitals.
                var buf: [32]u8 = undefined;
                const tag = @tagName(b);
                buf[0] = '`';
                for (tag, buf[1..][0..tag.len], 0..) |ch, *out, i| out.* = if (ch == '_') ' ' else if (i == 0 or tag[i - 1] == '_') std.ascii.toUpper(ch) else ch;
                buf[tag.len + 1] = '`';
                try std.testing.expect(std.mem.find(u8, all.items, buf[0 .. tag.len + 2]) != null);
                continue;
            },
        };
        try std.testing.expect(std.mem.find(u8, all.items, name) != null);
    }
}

test "every key is in the overview once and can be drawn" {
    var seen: std.EnumSet(Key) = .empty;
    for (std.enums.values(Group)) |g| for (keysOf(g)) |k| {
        try std.testing.expect(!seen.contains(k));
        seen.insert(k);
        for ([_][]const u8{ info(k).caps, info(k).what }) |s| {
            var it = (try std.unicode.Utf8View.init(s)).iterator();
            while (it.nextCodepoint()) |cp| try std.testing.expect(ui.canDraw(cp) and cp != '`');
        }
    };
    try std.testing.expectEqual(std.enums.values(Key).len, seen.count());
    try std.testing.expectEqualStrings("`,`", cap(.smaller));
    try std.testing.expectEqualStrings("`,` `[`", all_caps.get(.smaller));
}
