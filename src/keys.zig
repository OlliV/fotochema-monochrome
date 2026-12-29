//! Every key there is, for tooltips, the status bar and the overview (?), so
//! that they all say the same. What a key does is in `App.key` and the menus.
const std = @import("std");
const ui = @import("ui.zig");
const geo = @import("tools/frame/geometry.zig");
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
    scan,
    solo,
    undo,
    copy,
    paste,
    version,
    preset,
    metadata,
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
        .scan => .{ .caps = "\\", .what = "Hold to see the untouched scan" },
        .solo => .{ .caps = "⌘F", .what = "Only the picture, full screen" },

        .undo => .{ .caps = "⌘Z ⇧⌘Z", .what = "Undo, redo" },
        .copy => .{ .caps = "⌘C", .what = "Copy settings" },
        .paste => .{ .caps = "⌘V", .what = "Paste settings" },
        .version => .{ .caps = "⌘'", .what = "New version" },
        .preset => .{ .caps = "⇧⌘N", .what = "Save a preset" },
        .metadata => .{ .caps = "⇧⌘I", .what = "Metadata" },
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
        .drying => .{ .caps = "L", .what = "Repair dust, drying marks, spills, or round or rectangular patches" },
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
        .general => &.{ .grid, .loupe, .edit, .rate, .rate_none, .reject, .open, .browser, .@"export", .print, .trash, .preferences, .overview },
        .view => &.{ .neighbour, .zoom, .fit, .zoom_in_out, .pan, .split, .proof, .hdr, .clipping, .zones, .scan, .solo },
        .settings => &.{ .undo, .copy, .paste, .version, .preset, .metadata, .fine },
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
const caps_w = 102;
const pad = 24;
const title_h = 58;

fn height(g: Group) f32 {
    return head_h + gap + row_h * @as(f32, @floatFromInt(keysOf(g).len));
}

/// How many columns it takes if none is higher than `most`.
fn columnsFor(order: []const Group, most: f32) usize {
    var n: usize = 1;
    var y: f32 = 0;
    for (order) |g| {
        if (y > 0 and y + height(g) > most) {
            n += 1;
            y = 0;
        }
        y += height(g);
    }
    return n;
}

/// The overview, over everything else. `scroll` is kept within bounds.
pub fn overview(u: *Ui, size: geo.Vec, current: ?Group, scroll: *f32) void {
    var order: [std.enums.values(Group).len]Group = undefined;
    var n: usize = 0;
    if (current) |g| {
        order[0] = g;
        n = 1;
    }
    for (std.enums.values(Group)) |g| if (g != current) {
        order[n] = g;
        n += 1;
    };
    const columns: usize = @intFromFloat(std.math.clamp(@floor((size.x - 40 - 2 * pad) / column_w), 1, 3));
    var tall: f32 = 0;
    for (order) |g| tall = @max(tall, height(g));
    while (columnsFor(&order, tall) > columns) tall += row_h;

    u.box(ui.rect(0, 0, size.x, size.y), .{ 0, 0, 0, 0.5 }, 0);
    const w = @as(f32, @floatFromInt(columns)) * column_w + 2 * pad;
    const h = @min(title_h + tall + pad - gap, size.y - 32);
    const card = ui.rect(@round((size.x - w) / 2), @round((size.y - h) / 2), w, h);
    u.box(card, theme.panel, 8);
    u.border(card, theme.line, 8, 1);
    const line = ui.rect(card.x0 + pad, card.y0 + 16, w - 2 * pad, 26);
    u.label(line, "Keyboard shortcuts", .title, theme.text, .left);
    const close = "`Esc` or click to close";
    u.rich(line.x1 - u.richWidth(close), (line.y0 + line.y1) / 2, close, theme.dim);

    const body: geo.Rect = .{ .x0 = card.x0, .y0 = card.y0 + title_h, .x1 = card.x1, .y1 = card.y1 - 8 };
    scroll.* = std.math.clamp(scroll.* - u.in.scroll.y, 0, @max(0, title_h + tall + pad - gap - h));
    const outside = u.clip;
    u.clip = body;
    defer u.clip = outside;
    var x = card.x0 + pad;
    const top = body.y0 - scroll.*;
    var y = top;
    for (order) |g| {
        if (y > top and y - top + height(g) > tall) {
            x += column_w;
            y = top;
        }
        u.label(ui.rect(x, y, column_w, head_h - 6), title(g), .strong, if (g == current) theme.accent else theme.text, .left);
        y += head_h;
        for (keysOf(g)) |k| {
            const caps = all_caps.get(k);
            u.rich(x, y + row_h / 2, caps, theme.text);
            u.label(ui.rect(x + caps_w, y, column_w - caps_w, row_h), info(k).what, .body, theme.dim, .left);
            y += row_h;
        }
        y += gap;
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
