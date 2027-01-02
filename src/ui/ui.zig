//! Small immediate-mode UI. Each input event runs the layout once; each redraw
//! runs it once more with no new input. Widgets emit instances as they go.
//!
//! The palette is strictly neutral grey apart from one safelight-red accent:
//! any tint around the picture would bias how its greys are judged.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const Rect = geo.Rect;
const Vec = geo.Vec;

pub const Color = [4]f32;
pub fn grey(v: f32) Color {
    return .{ v, v, v, 1 };
}
pub fn alpha(color: Color, a: f32) Color {
    return .{ color[0], color[1], color[2], a };
}

pub const theme = struct {
    pub const viewer = grey(0.075);
    pub const panel = grey(0.118);
    pub const well = grey(0.07);
    pub const line = grey(0.2);
    pub const control = grey(0.19);
    pub const control_hot = grey(0.25);
    pub const text = grey(0.86);
    pub const dim = grey(0.58);
    pub const faint = grey(0.4);
    pub const accent: Color = .{ 0.93, 0.36, 0.25, 1 };
};

pub const Font = enum(u8) { body = c.FC_FONT_BODY, strong = c.FC_FONT_STRONG, title = c.FC_FONT_TITLE };

const symbols = [_]u32{ '−', '→', '…', '–', '↺', '↻', '▾', '◀', '▶', '■', '∞', '’', '←', '↑', '↓', '⌘', '⇧', '⌥' };
/// Basic Latin, then the accented letters of Latin-1 and Latin Extended-A for
/// file names, then symbols.
const codepoints = blk: {
    @setEvalBranchQuota(2000);
    var list: [95 + 224 + symbols.len]u32 = undefined;
    for (0..95) |i| list[i] = 32 + i;
    for (0..224) |i| list[95 + i] = 0xa0 + i;
    for (symbols, 95 + 224..) |cp, i| list[i] = cp;
    break :blk list;
};

pub fn rect(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x0 = x, .y0 = y, .x1 = x + w, .y1 = y + h };
}
pub fn inset(r: Rect, d: f32) Rect {
    return .{ .x0 = r.x0 + d, .y0 = r.y0 + d, .x1 = r.x1 - d, .y1 = r.y1 - d };
}

pub const Input = struct {
    pressed: bool = false,
    released: bool = false,
    /// Clicked for the context menu.
    menu: bool = false,
    clicks: i32 = 0,
    delta: Vec = .{ .x = 0, .y = 0 },
    scroll: Vec = .{ .x = 0, .y = 0 },
    magnify: f32 = 0,
    shift: bool = false,
    cmd: bool = false,
    alt: bool = false,
};

/// What a tooltip says about the control of that name. `keys` is for `Ui.rich`.
pub const Tip = struct { name: []const u8, text: []const u8, keys: []const u8 = "" };

pub fn canDraw(cp: u21) bool {
    return std.mem.findScalar(u32, &codepoints, cp) != null;
}

pub const Id = u64;
pub fn id(name: []const u8) Id {
    return std.hash.Wyhash.hash(1, name);
}

/// A control as it was drawn, for scripts to find by name.
pub const Control = struct {
    kind: Kind,
    /// Of the section of the side panel it is in, or "".
    group: []const u8,
    name: []const u8,
    /// What it says, if that isn't its name.
    text: []const u8 = "",
    at: Rect,
    /// What can be seen of the part of the window it scrolls in.
    clip: Rect,
    on: bool = false,
    enabled: bool = true,
    slider: ?struct { value: f32, min: f32, max: f32, track: f32 } = null,

    pub const Kind = enum { button, choice, checkbox, slider, stars, section, row, folder, picture };

    pub fn inView(k: *const Control) bool {
        return k.clip.contains(k.at.center());
    }
};

pub const Ui = struct {
    gpa: std.mem.Allocator,
    list: std.ArrayList(c.FcInstance) = .empty,
    glyphs: [c.FC_FONT_COUNT * codepoints.len]c.FcGlyph = undefined,
    font_scale: f32 = 0,
    clip: Rect = .{ .x0 = -1e6, .y0 = -1e6, .x1 = 1e6, .y1 = 1e6 },

    in: Input = .{},
    mouse: Vec = .{ .x = -1, .y = -1 },
    down: bool = false,
    /// Widget that owns the mouse until it is released.
    active: Id = 0,
    /// Sliders that look held, as the color panel is changing them.
    lit: [4]Id = @splat(0),
    cursor: c_int = c.FC_CURSOR_ARROW,
    /// The pointer is in another window, so leave how it looks alone.
    quiet: bool = false,

    /// For the controls drawn next. Without any they get no tooltips.
    tips: []const Tip = &.{},
    /// The one for what is under the pointer.
    tip: ?struct { at: Rect, text: []const u8, keys: []const u8 } = null,
    /// The last place something was said about.
    told: ?Rect = null,
    /// Print the names of controls that have no tooltip.
    check_tips: bool = false,

    /// The controls drawn last, if a script wants to know.
    record: ?struct {
        arena: std.heap.ArenaAllocator,
        controls: std.ArrayList(Control) = .empty,
        group: []const u8 = "",
        /// The name of what is drawn there next, where it shows another.
        named: ?struct { at: Rect, name: []const u8 } = null,
    } = null,

    pub fn deinit(u: *Ui) void {
        u.list.deinit(u.gpa);
        if (u.record) |*r| r.arena.deinit();
    }

    // ---- controls by name

    /// The controls drawn next belong to this section.
    pub fn inGroup(u: *Ui, name: []const u8) void {
        if (u.record) |*r| r.group = name;
    }

    /// What scripts call the control drawn there next, if it shows no name or
    /// one that changes. `explain` does this as well.
    pub fn called(u: *Ui, at: Rect, name: []const u8) void {
        const r = if (u.record) |*r| r else return;
        if (r.named) |n| if (std.meta.eql(n.at, at)) return;
        r.named = .{ .at = at, .name = name };
    }

    /// Widgets do this by themselves. `k` needs no group and clip.
    pub fn note(u: *Ui, k: struct { kind: Control.Kind, name: []const u8, at: Rect, text: []const u8 = "", on: bool = false, enabled: bool = true, slider: @FieldType(Control, "slider") = null }) void {
        const r = if (u.record) |*r| r else return;
        const arena = r.arena.allocator();
        var name = k.name;
        var text_ = k.text;
        if (r.named) |n| if (std.meta.eql(n.at, k.at) and !std.mem.eql(u8, n.name, k.name)) {
            name = n.name;
            if (text_.len == 0) text_ = k.name;
        };
        r.named = null;
        // Out of memory: a script misses a control, and says so.
        r.controls.append(arena, .{
            .kind = k.kind,
            .group = r.group,
            .name = arena.dupe(u8, name) catch return,
            .text = arena.dupe(u8, text_) catch return,
            .at = k.at,
            .clip = u.clip,
            .on = k.on,
            .enabled = k.enabled,
            .slider = k.slider,
        }) catch {};
    }

    pub fn ensureFonts(u: *Ui, scale: f32) void {
        if (u.font_scale == scale) return;
        c.fc_load_fonts(scale, &codepoints, codepoints.len, &u.glyphs);
        u.font_scale = scale;
    }

    pub fn begin(u: *Ui, in: Input) void {
        u.list.clearRetainingCapacity();
        u.in = in;
        u.cursor = c.FC_CURSOR_ARROW;
        u.tips = &.{};
        u.tip = null;
        u.told = null;
        if (u.record) |*r| {
            _ = r.arena.reset(.retain_capacity);
            r.controls = .empty;
            r.group = "";
            r.named = null;
        }
    }

    pub fn end(u: *Ui) void {
        if (!u.down) u.active = 0;
        u.in = .{};
        if (!u.quiet) c.fc_set_cursor(u.cursor);
    }

    // ---- input helpers

    pub fn hovering(u: *const Ui, r: Rect) bool {
        return r.contains(u.mouse) and u.clip.contains(u.mouse);
    }
    /// True if the pointer is over `r` and no other widget is being dragged.
    pub fn hot(u: *const Ui, r: Rect, who: Id) bool {
        return u.hovering(r) and (u.active == 0 or u.active == who);
    }
    /// Claim the mouse if it was pressed inside `r`.
    pub fn grab(u: *Ui, r: Rect, who: Id) bool {
        if (!u.in.pressed or u.active != 0 or !u.hovering(r)) return false;
        u.active = who;
        return true;
    }

    // ---- tooltips

    pub fn tell(u: *Ui, r: Rect, text_: []const u8, keys: []const u8) void {
        u.told = r;
        if (u.hovering(r)) u.tip = .{ .at = r, .text = text_, .keys = keys };
    }

    /// Widgets do this by themselves with the name they show. If that isn't the
    /// one in the list, do it before.
    pub fn explain(u: *Ui, r: Rect, name: []const u8) void {
        u.called(r, name);
        if (u.tips.len == 0) return;
        if (u.told) |t| if (std.meta.eql(t, r)) return;
        for (u.tips) |t| if (std.mem.eql(u8, t.name, name)) return u.tell(r, t.text, t.keys);
        if (u.check_tips) std.debug.print("No tooltip: {s}\n", .{name});
    }

    const tip_width = 250;
    const tip_line = 17;

    /// The next line of `s` that is no wider than a tooltip.
    fn nextLine(u: *const Ui, s: []const u8) []const u8 {
        var fits: usize = 0;
        var it = std.mem.tokenizeScalar(u8, s, ' ');
        while (it.next()) |_| {
            if (fits > 0 and u.textWidth(.body, s[0..it.index]) > tip_width) break;
            fits = it.index;
        }
        return s[0..fits];
    }

    /// `right` is where it ends, and it stays between `top` and `bottom`.
    pub fn tooltip(u: *Ui, s: []const u8, keys: []const u8, right: f32, y: f32, top: f32, bottom: f32) void {
        var lines: f32 = 0;
        var wide: f32 = u.richWidth(keys);
        var rest = s;
        while (rest.len > 0) : (lines += 1) {
            const l = u.nextLine(rest);
            wide = @max(wide, u.textWidth(.body, l));
            rest = std.mem.trimStart(u8, rest[l.len..], " ");
        }
        const h = lines * tip_line + 14 + @as(f32, if (keys.len > 0) 24 else 0);
        const r = rect(@round(right - wide - 20), @round(@max(top, @min(y, bottom - h))), @ceil(wide) + 20, h);
        u.box(rect(r.x0 - 1, r.y0 + 1, r.width() + 2, r.height() + 2), .{ 0, 0, 0, 0.35 }, 7);
        u.box(r, grey(0.17), 6);
        u.border(r, grey(0.32), 6, 1);
        rest = s;
        var row = rect(r.x0 + 10, r.y0 + 7, wide, tip_line);
        while (rest.len > 0) {
            const l = u.nextLine(rest);
            u.label(row, l, .body, theme.text, .left);
            row.y0 += tip_line;
            row.y1 += tip_line;
            rest = std.mem.trimStart(u8, rest[l.len..], " ");
        }
        if (keys.len > 0) u.rich(row.x0, row.y0 + 14, keys, theme.dim);
    }

    // ---- text with keys in it

    const cap_h = 16;

    fn capWidth(u: *const Ui, s: []const u8) f32 {
        return @ceil(@max(cap_h, u.textWidth(.body, s) + 9));
    }

    /// What is between two `s looks like a key.
    pub fn richWidth(u: *const Ui, s: []const u8) f32 {
        var w: f32 = 0;
        var key = false;
        var it = std.mem.splitScalar(u8, s, '`');
        while (it.next()) |part| : (key = !key) w += if (key) u.capWidth(part) else u.textWidth(.body, part);
        return w;
    }

    /// `y` is the middle.
    pub fn rich(u: *Ui, x: f32, y: f32, s: []const u8, color: Color) void {
        var pen = x;
        var key = false;
        var it = std.mem.splitScalar(u8, s, '`');
        while (it.next()) |part| : (key = !key) {
            if (key) {
                const r = rect(@round(pen), @round(y - cap_h / 2), u.capWidth(part), cap_h);
                u.box(r, grey(0.25), 4);
                u.border(r, grey(0.42), 4, 1);
                u.label(r, part, .body, theme.text, .center);
                pen += r.width();
            } else {
                u.text(.body, pen, y + 4, part, color);
                pen += u.textWidth(.body, part);
            }
        }
    }

    /// As many of the hints, divided by dots, as there is room for.
    pub fn richFit(u: *const Ui, s: []const u8, width: f32) []const u8 {
        var out = s;
        while (u.richWidth(out) > width) out = out[0 .. std.mem.findLast(u8, out, " · ") orelse return ""];
        return out;
    }

    // ---- primitives

    fn push(u: *Ui, kind: c_int, r: Rect, uv: [4]f32, color: Color, radius: f32, width: f32) void {
        u.list.append(u.gpa, .{
            .rect = .{ r.x0, r.y0, r.x1, r.y1 },
            .uv = uv,
            .color = color,
            .clip = .{ u.clip.x0, u.clip.y0, u.clip.x1, u.clip.y1 },
            .kind = @floatFromInt(kind),
            .radius = radius,
            .width = width,
            .pad = 0,
        }) catch {}; // out of memory: skip drawing rather than lose the edit
    }
    pub fn box(u: *Ui, r: Rect, color: Color, radius: f32) void {
        u.push(c.FC_KIND_BOX, r, @splat(0), color, radius, 0);
    }
    /// How far something has got. If that is not known, a piece goes from end to
    /// end as `phase` goes from 0 to 1.
    pub fn progress(u: *Ui, r: Rect, share: ?f32, phase: f32) void {
        const radius = @min(1.5, r.height() / 2);
        u.box(r, theme.control, radius);
        const piece = 0.3;
        const from = if (share == null) std.math.lerp(-piece, 1, phase) else 0;
        const to = if (share) |s| s else from + piece;
        const x0 = r.x0 + r.width() * std.math.clamp(from, 0, 1);
        const x1 = r.x0 + r.width() * std.math.clamp(to, 0, 1);
        if (x1 > x0) u.box(.{ .x0 = x0, .y0 = r.y0, .x1 = x1, .y1 = r.y1 }, theme.accent, radius);
    }
    pub fn border(u: *Ui, r: Rect, color: Color, radius: f32, width: f32) void {
        u.push(c.FC_KIND_BORDER, r, @splat(0), color, radius, width);
    }
    pub fn line(u: *Ui, a: Vec, b: Vec, color: Color, width: f32) void {
        const r: Rect = .{
            .x0 = @min(a.x, b.x) - width,
            .y0 = @min(a.y, b.y) - width,
            .x1 = @max(a.x, b.x) + width,
            .y1 = @max(a.y, b.y) + width,
        };
        u.push(c.FC_KIND_LINE, r, .{ a.x, a.y, b.x, b.y }, color, 0, width);
    }
    pub fn waveform(u: *Ui, r: Rect, color: Color) void {
        u.push(c.FC_KIND_WAVEFORM, r, .{ 0, 0, 1, 1 }, color, 0, 0);
    }

    /// One of `FC_SCOPE_`, or the part of it in `uv`.
    pub fn scope(u: *Ui, r: Rect, which: c_int, uv: [4]f32) void {
        u.push(c.FC_KIND_SCOPE, r, uv, .{ 1, 1, 1, 1 }, 0, @floatFromInt(which));
    }

    /// `uv` is in the thumbnail atlas.
    pub fn thumbnail(u: *Ui, r: Rect, uv: [4]f32) void {
        u.push(c.FC_KIND_THUMB, r, uv, .{ 1, 1, 1, 1 }, 0, 0);
    }

    fn glyph(u: *const Ui, font: Font, cp: u32) c.FcGlyph {
        const i: usize = if (cp >= 32 and cp < 127) cp - 32 else std.mem.findScalar(u32, &codepoints, cp) orelse '?' - 32;
        return u.glyphs[@backingInt(font) * codepoints.len + i];
    }

    pub fn textWidth(u: *const Ui, font: Font, s: []const u8) f32 {
        var w: f32 = 0;
        var it: std.unicode.Utf8Iterator = .{ .bytes = s, .i = 0 };
        if (!std.unicode.utf8ValidateSlice(s)) return 0;
        while (it.nextCodepoint()) |cp| w += u.glyph(font, cp).advance;
        return w;
    }

    /// `y` is the baseline.
    pub fn text(u: *Ui, font: Font, x: f32, y: f32, s: []const u8, color: Color) void {
        if (!std.unicode.utf8ValidateSlice(s)) return;
        const scale = @max(1, u.font_scale);
        var pen = x;
        const base = @round(y * scale) / scale;
        var it: std.unicode.Utf8Iterator = .{ .bytes = s, .i = 0 };
        while (it.nextCodepoint()) |cp| {
            const g = u.glyph(font, cp);
            if (g.w > 0) {
                const px = @round(pen * scale) / scale;
                u.push(c.FC_KIND_GLYPH, rect(px + g.x, base + g.y, g.w, g.h), .{ g.u0, g.v0, g.u1, g.v1 }, color, 0, 0);
            }
            pen += g.advance;
        }
    }

    pub const Align = enum { left, center, right };
    /// Vertically centred in `r`.
    pub fn label(u: *Ui, r: Rect, s: []const u8, font: Font, color: Color, al: Align) void {
        const w = u.textWidth(font, s);
        const x = switch (al) {
            .left => r.x0,
            .center => (r.x0 + r.x1 - w) / 2,
            .right => r.x1 - w,
        };
        u.text(font, x, (r.y0 + r.y1) / 2 + @as(f32, if (font == .title) 8 else 4), s, color);
    }

    /// `s` shortened to fit `width`, with an ellipsis in the middle so that both
    /// the lens and the aperture at the end of a profile name stay readable.
    pub fn shortened(u: *const Ui, buf: []u8, font: Font, s: []const u8, width: f32) []const u8 {
        if (u.textWidth(font, s) <= width) return s;
        var keep = s.len;
        while (keep > 2) {
            keep -= 1;
            var head = keep - keep / 3;
            var tail = s.len - keep / 3;
            while (head > 0 and s[head] & 0xc0 == 0x80) head -= 1;
            while (tail < s.len and s[tail] & 0xc0 == 0x80) tail += 1;
            const out = std.fmt.bufPrint(buf, "{s}…{s}", .{ s[0..head], s[tail..] }) catch continue;
            if (u.textWidth(font, out) <= width) return out;
        }
        return "…";
    }

    // ---- widgets

    pub const ButtonState = struct { on: bool = false, enabled: bool = true };

    pub fn button(u: *Ui, r: Rect, name: []const u8, state: ButtonState) bool {
        u.explain(r, name);
        u.note(.{ .kind = .button, .name = name, .at = r, .on = state.on, .enabled = state.enabled });
        const who = id(name) ^ @as(u32, @bitCast(r.x0)) ^ (@as(u64, @as(u32, @bitCast(r.y0))) << 32);
        const over = state.enabled and u.hot(r, who);
        if (state.enabled) _ = u.grab(r, who);
        const held = u.active == who and over;
        const fill = if (state.on) theme.accent else if (held) theme.line else if (over) theme.control_hot else theme.control;
        u.box(r, alpha(fill, if (state.enabled) 1 else 0.5), 4);
        u.label(r, name, .body, if (state.on) grey(0.05) else if (state.enabled) theme.text else theme.faint, .center);
        return u.active == who and u.in.released and over;
    }

    /// Mutually exclusive choice. Returns the clicked index.
    pub fn segmented(u: *Ui, r: Rect, names: []const []const u8, selected: usize) ?usize {
        u.box(r, theme.well, 5);
        const w = r.width() / @as(f32, @floatFromInt(names.len));
        // All equally wide, unless a name needs more than that.
        var words: f32 = 0;
        var widest: f32 = 0;
        for (names) |name| {
            words += u.textWidth(.body, name);
            widest = @max(widest, u.textWidth(.body, name));
        }
        const even = widest + 8 <= w;
        const spare = (r.width() - words) / @as(f32, @floatFromInt(names.len));
        var x = r.x0;
        var result: ?usize = null;
        for (names, 0..) |name, i| {
            const wide = if (even) w else u.textWidth(.body, name) + spare;
            const cell = inset(rect(x, r.y0, wide, r.height()), 2);
            x += wide;
            u.explain(cell, name);
            u.note(.{ .kind = .choice, .name = name, .at = cell, .on = i == selected });
            const who = id(name) ^ @as(u32, @bitCast(cell.y0));
            if (u.grab(cell, who)) result = i;
            const on = i == selected;
            if (on) u.box(cell, theme.control_hot, 4);
            u.label(cell, name, .body, if (on) theme.text else if (u.hot(cell, who)) theme.text else theme.dim, .center);
        }
        return result;
    }

    /// Five stars to click. Returns the new rating; clicking the current one
    /// clears it. `empty` draws the missing ones too.
    pub fn stars(u: *Ui, x: f32, y: f32, size: f32, rating: u8, who: Id, empty: bool) ?u8 {
        const step = stars_width(size) / 5;
        const area = rect(x - 1, y - size / 2 - 3, step * 5, size + 6);
        if (empty) u.note(.{ .kind = .stars, .name = "Rating", .at = area, .text = "*****"[0..@min(rating, 5)] });
        _ = u.grab(area, who);
        const over = u.hot(area, who);
        const under: u8 = @intFromFloat(std.math.clamp((u.mouse.x - area.x0) / step, 0, 4) + 1);
        for (0..5) |i| {
            const filled = i < rating;
            if (!filled and !empty and !over) continue;
            const color = if (over and i < under) theme.accent else if (filled) theme.text else theme.line;
            u.push(c.FC_KIND_STAR, rect(x + step * @as(f32, @floatFromInt(i)), y - size / 2, size, size), .{ 0, 0, 0, 0 }, color, 0, 0);
        }
        if (u.active != who or !u.in.released or !over) return null;
        return if (under == rating) 0 else under;
    }
    /// Only the stars of a rating, in one color, to look at rather than click.
    pub fn starRow(u: *Ui, x: f32, y: f32, size: f32, rating: u8, color: Color) void {
        const step = stars_width(size) / 5;
        for (0..rating) |i| u.push(c.FC_KIND_STAR, rect(x + step * @as(f32, @floatFromInt(i)), y - size / 2, size, size), .{ 0, 0, 0, 0 }, color, 0, 0);
    }
    pub fn stars_width(size: f32) f32 {
        return 5 * (size + 2);
    }

    pub fn checkbox(u: *Ui, r: Rect, name: []const u8, on: bool) bool {
        return u.tick(r, name, if (on) .on else .off, .body, 0);
    }

    /// `some` is for a box that stands for several others.
    pub const Tick = enum { off, some, on };

    /// `salt` tells apart boxes with the same name.
    pub fn tick(u: *Ui, r: Rect, name: []const u8, state: Tick, font: Font, salt: u64) bool {
        u.explain(r, name);
        u.note(.{ .kind = .checkbox, .name = name, .at = r, .text = if (state == .some) "some" else "", .on = state == .on });
        const who = id(name) +% salt;
        const clicked = u.grab(r, who);
        const b = rect(r.x0, (r.y0 + r.y1) / 2 - 7, 14, 14);
        u.box(b, if (state != .off) theme.accent else theme.well, 3);
        switch (state) {
            .on => {
                u.line(.{ .x = b.x0 + 3.5, .y = b.y0 + 7.2 }, .{ .x = b.x0 + 6, .y = b.y0 + 10 }, grey(0.05), 1.8);
                u.line(.{ .x = b.x0 + 6, .y = b.y0 + 10 }, .{ .x = b.x0 + 10.6, .y = b.y0 + 4.2 }, grey(0.05), 1.8);
            },
            .some => u.line(.{ .x = b.x0 + 4, .y = b.y0 + 7 }, .{ .x = b.x0 + 10, .y = b.y0 + 7 }, grey(0.05), 1.8),
            .off => u.border(b, if (u.hot(r, who)) theme.faint else theme.line, 3, 1),
        }
        u.label(.{ .x0 = r.x0 + 22, .y0 = r.y0, .x1 = r.x1, .y1 = r.y1 }, name, font, theme.text, .left);
        return clicked;
    }

    pub const Slider = struct {
        min: f32,
        max: f32,
        default: f32,
        /// Value shown = (value + zero) * scale.
        scale: f32 = 1,
        zero: f32 = 0,
        decimals: u8 = 2,
        signed: bool = false,
        unit: []const u8 = "",
        /// Shown instead of the number.
        text: ?[]const u8 = null,
        /// For telling apart sliders with the same name.
        salt: u64 = 0,
    };

    /// How far a wheel reaches inside its ring.
    fn wheelRadius(r: Rect) f32 {
        return r.width() / 2 - 6.5;
    }

    /// The colors to tint with, round a dark plate, and a dot on it at `at`:
    /// to the right and up, up to 1 from the middle.
    pub fn wheel(u: *Ui, r: Rect, at: Vec, lit: bool) void {
        u.push(c.FC_KIND_WHEEL, r, @splat(0), grey(0.03), 0, 0);
        const m = r.center();
        const n = wheelRadius(r);
        const cross = alpha(grey(1), 0.16);
        u.box(.{ .x0 = m.x - n, .x1 = m.x + n, .y0 = m.y - 0.5, .y1 = m.y + 0.5 }, cross, 0);
        u.box(.{ .x0 = m.x - 0.5, .x1 = m.x + 0.5, .y0 = m.y - n, .y1 = m.y + n }, cross, 0);
        const p: Vec = .{ .x = m.x + at.x * n, .y = m.y - at.y * n };
        const size: f32 = if (lit) 5 else 4;
        u.box(rect(p.x - size - 1, p.y - size - 1, 2 * size + 2, 2 * size + 2), alpha(grey(0), 0.6), size + 1);
        u.box(rect(p.x - size, p.y - size, 2 * size, 2 * size), if (lit) theme.accent else grey(0.86), size);
    }

    /// The edge of a wheel that is turned sideways, as below the color wheels of
    /// Resolve. Its ridges move with the value.
    pub fn jog(u: *Ui, r: Rect, name: []const u8, v: *f32, s: Slider, lit: bool) void {
        const reach = 150 * (s.max - s.min); // as fast for any limits
        u.explain(r, name);
        const who = id(name) +% s.salt;
        u.pull(r, who, v, s, reach);
        var buf: [32]u8 = undefined;
        u.note(.{ .kind = .slider, .name = name, .at = r, .text = formatValue(&buf, v.*, s), .slider = .{ .value = (v.* + s.zero) * s.scale, .min = (s.min + s.zero) * s.scale, .max = (s.max + s.zero) * s.scale, .track = reach } });
        const over = u.hot(r, who) or u.active == who;
        if (over) u.cursor = c.FC_CURSOR_EW;
        u.box(r, theme.well, 3);
        // Seen from the side, half of its ridges are in view.
        const ridges = 14;
        const half = r.width() / 2 - 3;
        const step = std.math.pi / @as(f32, ridges);
        const turn = @mod((v.* - s.default) / (s.max - s.min) * reach / half, step);
        for (0..ridges) |i| {
            const angle = @as(f32, @floatFromInt(i)) * step + turn;
            const x = r.center().x - half * @cos(angle);
            const shade = 0.12 + 0.38 * @sin(angle);
            u.box(.{ .x0 = x - 0.5, .x1 = x + 0.5, .y0 = r.y0 + 3, .y1 = r.y1 - 3 }, if (lit or u.active == who) alpha(theme.accent, shade * 2) else alpha(grey(1), if (over) shade * 1.4 else shade), 0);
        }
        u.border(r, if (over) theme.faint else theme.line, 3, 1);
    }

    /// A number in a box, to drag sideways like a slider, over a line in
    /// `mark`. The name is for tooltips and scripts. `reach` is how far it is
    /// from one end to the other.
    pub fn number(u: *Ui, r: Rect, name: []const u8, v: *f32, s: Slider, reach: f32, mark: Color) bool {
        u.explain(r, name);
        const who = id(name) +% s.salt;
        const before = v.*;
        u.pull(r, who, v, s, reach);
        var buf: [32]u8 = undefined;
        const shown = formatValue(&buf, v.*, s);
        u.note(.{ .kind = .slider, .name = name, .at = r, .text = shown, .slider = .{ .value = (v.* + s.zero) * s.scale, .min = (s.min + s.zero) * s.scale, .max = (s.max + s.zero) * s.scale, .track = reach } });
        const over = u.hot(r, who) or u.active == who;
        if (over) u.cursor = c.FC_CURSOR_EW;
        const field: Rect = .{ .x0 = r.x0, .x1 = r.x1, .y0 = r.y0, .y1 = r.y1 - 4 };
        u.box(field, theme.well, 3);
        u.border(field, if (over) theme.faint else theme.line, 3, 1);
        const lit = std.mem.findScalar(Id, &u.lit, who) != null;
        const changed = @abs(v.* - s.default) > (s.max - s.min) * 0.0005;
        u.label(field, shown, .body, if (lit) theme.accent else if (changed) theme.text else theme.dim, .center);
        u.box(.{ .x0 = r.x0 + 1, .x1 = r.x1 - 1, .y0 = r.y1 - 2, .y1 = r.y1 }, mark, 1);
        return v.* != before;
    }

    /// Relative drag, so grabbing never makes the value jump. `reach` is how
    /// far it is from one end to the other. Shift is fine control,
    /// double-click resets.
    fn pull(u: *Ui, r: Rect, who: Id, v: *f32, s: Slider, reach: f32) void {
        if (u.grab(r, who) and u.in.clicks == 2) {
            v.* = s.default;
        } else if (u.active == who) {
            const speed: f32 = if (u.in.shift) 0.1 else 1;
            v.* = std.math.clamp(v.* + u.in.delta.x / reach * (s.max - s.min) * speed, s.min, s.max);
        }
    }

    /// Can be dragged anywhere on the row.
    pub fn slider(u: *Ui, r: Rect, name: []const u8, v: *f32, s: Slider) bool {
        u.explain(r, name);
        const who = id(name) +% s.salt;
        const before = v.*;
        const track: Rect = .{ .x0 = r.x0 + 84, .x1 = r.x1 - 54, .y0 = (r.y0 + r.y1) / 2 - 1.5, .y1 = (r.y0 + r.y1) / 2 + 1.5 };
        u.pull(r, who, v, s, track.width());
        var buf: [32]u8 = undefined;
        const shown = s.text orelse formatValue(&buf, v.*, s);
        u.note(.{ .kind = .slider, .name = name, .at = r, .text = shown, .slider = .{ .value = (v.* + s.zero) * s.scale, .min = (s.min + s.zero) * s.scale, .max = (s.max + s.zero) * s.scale, .track = track.width() } });
        const hot_now = u.hot(r, who);
        if (hot_now or u.active == who) u.cursor = c.FC_CURSOR_EW;

        const pos = struct {
            fn at(t: Rect, sl: Slider, value: f32) f32 {
                return t.x0 + t.width() * std.math.clamp((value - sl.min) / (sl.max - sl.min), 0, 1);
            }
        };
        const x = pos.at(track, s, v.*);
        const origin = pos.at(track, s, if (s.signed) 0 else s.default);
        const changed = @abs(v.* - s.default) > (s.max - s.min) * 0.0005;
        u.label(r, name, .body, if (changed) theme.text else theme.dim, .left);
        u.box(track, theme.control_hot, 1.5);
        if (changed) u.box(.{ .x0 = @min(x, origin), .x1 = @max(x, origin), .y0 = track.y0, .y1 = track.y1 }, theme.accent, 1.5);
        const lit = std.mem.findScalar(Id, &u.lit, who) != null;
        const knob: f32 = if (u.active == who or lit) 6 else 5;
        const cy = (r.y0 + r.y1) / 2;
        u.box(.{ .x0 = x - knob, .x1 = x + knob, .y0 = cy - knob, .y1 = cy + knob }, if (lit) theme.accent else if (hot_now or u.active == who) grey(0.95) else grey(0.72), knob);

        u.label(r, shown, .body, if (changed) theme.text else theme.dim, .right);
        return v.* != before;
    }
};

pub fn formatValue(buf: []u8, value: f32, s: Ui.Slider) []const u8 {
    const unit: f32 = std.math.pow(f32, 10, @floatFromInt(s.decimals));
    // Round first so that tiny negatives don't print as "-0.00".
    const shown = @round((value + s.zero) * s.scale * unit) / unit + 0.0;
    const sign = if (shown < 0) "−" else if (s.signed and shown > 0) "+" else "";
    const m = @abs(shown);
    return (switch (s.decimals) {
        0 => std.fmt.bufPrint(buf, "{s}{d:.0}{s}", .{ sign, m, s.unit }),
        1 => std.fmt.bufPrint(buf, "{s}{d:.1}{s}", .{ sign, m, s.unit }),
        else => std.fmt.bufPrint(buf, "{s}{d:.2}{s}", .{ sign, m, s.unit }),
    }) catch "";
}

test "slider values are formatted without negative zero" {
    var buf: [32]u8 = undefined;
    const s: Ui.Slider = .{ .min = -1, .max = 1, .default = 0, .signed = true };
    try std.testing.expectEqualStrings("0.00", formatValue(&buf, -0.001, s));
    try std.testing.expectEqualStrings("−0.25", formatValue(&buf, -0.25, s));
    try std.testing.expectEqualStrings("+0.25", formatValue(&buf, 0.25, s));
}
