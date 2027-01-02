//! *Masks*: the list, and what the selected one does.
const std = @import("std");
const c = @import("c");
const tone = @import("../../pipeline/tone/tone.zig");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const Edit = @import("../../document/edits/edit.zig").Edit;
const bypass = @import("../../document/bypass.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const hues = @import("../../pipeline/masks/hues.zig");
const settings = @import("../../document/settings.zig");
const tips = @import("../tips.zig");
const keys = @import("../keys.zig");
const dials = @import("../../app/color_panel/dials.zig");
const modes = @import("../../document/modes.zig");
const App = @import("../../app/app.zig").App;
const app_mod = @import("../../app/app.zig");
const inspecting = @import("../inspector.zig");
const Column = @import("../column.zig").Column;
const Eye = @import("../../app/app.zig").Eye;
const MaskKind = @import("../../app/app.zig").MaskKind;
const Document = document.Document;
const cap = keys.cap;
const Section = settings.Section;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const grey = ui_mod.grey;
const Rect = geo.Rect;
const heading_h = App.heading_h;

/// The brush belongs to the user, not to a picture.
pub const Brush = struct {
    /// Radius in source pixels, as a power of two.
    size: f32 = 8,
    feather: f32 = 0.6,
    opacity: f32 = 1,

    pub fn radius(b: Brush) f32 {
        return @exp2(b.size);
    }
};

/// The selected mask's place in the list.
pub fn selectedMask(a: *const App) ?usize {
    const i = a.mask orelse return null;
    const d = a.doc orelse return null;
    return if (i < d.edit.masks.len) i else null;
}

/// Keep the same mask selected if undoing moved it.
pub fn followMask(a: *App, old: *const masks.List, new: *const masks.List) void {
    const i = a.mask orelse return;
    for (bypass.origins(old, new), 0..) |from, k| if (from == i) {
        a.mask = k;
        return;
    };
}

/// Move a mask in the list, see `masks.List.move`.
fn moveMask(a: *App, from: usize, gap: usize) void {
    const list = &a.doc.?.edit.masks;
    // Those without a name are numbered by their place. Moved, they keep
    // the number they had, or it would seem as if nothing happened.
    var buf: [80]u8 = undefined;
    var names: [masks.max]masks.Name = undefined;
    for (0..list.len) |i| names[i] = .of(maskName(list, i, &buf));
    const origin = list.move(from, gap);
    for (0..list.len) |i| {
        const was = &names[origin[i]];
        if (!std.mem.eql(u8, was.slice(), maskName(list, i, &buf))) list.items[i].name = was.*;
    }
    if (a.mask) |m| a.mask = std.mem.findScalar(usize, &origin, m);
}

/// Show where the held mask would go, and put it there on release. The list
/// takes up `area`.
fn dragMaskRow(a: *App, area: Rect) void {
    const u = &a.ui;
    const held = if (a.held_mask) |*h| h else return;
    const len = a.doc.?.edit.masks.len;
    if (held.i >= len or !u.down and !u.in.released) {
        a.held_mask = null;
        return;
    }
    if (@abs(u.mouse.y - held.from) > 4 and len > 1) held.moving = true;
    const row = area.height() / @as(f32, @floatFromInt(len));
    const gap: usize = @intFromFloat(std.math.clamp(@round((u.mouse.y - area.y0) / row), 0, @as(f32, @floatFromInt(len))));
    if (u.in.released) {
        const was = held.*;
        a.held_mask = null;
        if (was.moving) moveMask(a, was.i, gap) else if (was.open) a.setTool(.view);
        return;
    }
    if (!held.moving) return;
    u.cursor = c.FC_CURSOR_GRAB;
    const tag = rect(area.x0, std.math.clamp(u.mouse.y - row / 2, area.y0, area.y1 - row), area.width(), row);
    u.box(tag, theme.control_hot, 4);
    var buf: [80]u8 = undefined;
    var short: [96]u8 = undefined;
    u.label(.{ .x0 = tag.x0 + 8, .y0 = tag.y0, .x1 = tag.x1, .y1 = tag.y1 }, u.shortened(&short, .body, maskName(&a.doc.?.edit.masks, held.i, &buf), tag.width() - 16), .body, theme.text, .left);
    u.box(rect(area.x0, area.y0 + row * @as(f32, @floatFromInt(gap)) - 1.5, area.width(), 3), theme.accent, 1.5);
}

/// Whether one of the tools for a single mask is in use.
pub fn onMask(a: *const App) bool {
    return a.tool == .mask or a.tool == .pick_tone or a.tool == .pick_color;
}

/// The mask to show in red. That is also how one that does nothing yet can
/// be seen at all.
pub fn redMask(a: *const App, look: *const Edit) ?usize {
    if (a.page != .edit or a.compare) return null;
    if (a.look_red or a.tool == .people or a.milliseconds() < a.look_red_until) if (a.doc) |d| if (!a.panels.collapsed.contains(.smart)) {
        // They come after the user's own, without those that do nothing or are hidden.
        var at = d.edit.masks.len;
        if (!a.bypassed and !a.hidden.contains(.smart)) for (d.edit.smart.slice()) |*s| {
            if (a.hidden_looks.contains(s.look()) or s.mask(App.inColor(d)) == null) continue;
            if (a.look == s.look()) return at;
            at += 1;
        };
    };
    const i = a.mask orelse return null;
    // What finishes the picture in color isn't in `look`.
    const d = a.doc orelse return null;
    const list = if (App.inColor(d)) &d.edit.masks else &look.masks;
    if (i >= list.len) return null;
    if (a.hidden_masks.isSet(i)) return null;
    const idle = (a.onMask()) and list.items[i].grade.isNeutral();
    return if (a.mask_red or idle) i else null;
}

/// Its strokes are about to be freed.
pub fn forgetMasks(a: *App) void {
    a.painting = false;
    a.mask = null;
    a.renaming = null;
    a.selectHeal(null);
    a.forgetDust();
    a.stopFog();
    a.heal_drag = .none;
    a.placing = null;
    a.mask_handle = .none;
    a.raster.deinit();
    a.hues_of = null;
    a.color_from = null;
    a.layers.deinit();
    a.color_layers.deinit();
    a.color_layers_of = null;
    a.forgetCalm();
}

pub fn newMask(a: *App, kind: MaskKind) void {
    const d = a.doc orelse return;
    if (d.edit.masks.len == masks.most) return a.notify("{d} masks is the most a picture can have", .{masks.most});
    const again = a.tool == .mask and a.placing == kind;
    a.setTool(if (again) .view else .mask);
    if (again or a.tool != .mask) return;
    a.mask = null;
    a.placing = kind;
    a.reveal(.masks);
}

/// A mask for the whole picture, but only for some of its tones.
pub fn newTones(a: *App) void {
    const d = a.doc orelse return;
    const i = d.edit.masks.append(.{ .invert = true, .tones = .{ .on = true, .from = 0.7 } }) orelse return;
    a.setTool(.pick_tone);
    a.mask = i;
    a.reveal(.masks);
}

/// The same for some of its colors.
fn newColors(a: *App) void {
    const d = a.doc orelse return;
    const i = d.edit.masks.append(.{ .invert = true, .colors = .{ .on = true, .hue = 250, .width = 60, .from = 0.25 } }) orelse return;
    a.setTool(.pick_color);
    a.mask = i;
    a.reveal(.masks);
}

pub fn selectMask(a: *App, i: usize) void {
    a.setTool(.mask);
    a.mask = i;
    const m = &a.doc.?.edit.masks.items[i];
    // There is nothing to add to one that is everywhere.
    a.mask_mode = if (app_mod.hasHandles(m.shape)) .shape else if (m.onlyLimits()) .erase else .paint;
}

/// What a mask is called: by the user, or by its kind and number.
pub fn maskName(list: *const masks.List, i: usize, buf: *[80]u8) []const u8 {
    const m = &list.items[i];
    if (m.name.slice().len > 0) return m.name.slice();
    const kind = maskKind(m);
    var number: usize = 0;
    for (list.items[0 .. i + 1]) |*other| number += @intFromBool(std.mem.eql(u8, maskKind(other), kind));
    return std.fmt.bufPrint(buf, "{s} {d}", .{ kind, number }) catch "";
}

fn maskKind(m: *const masks.Mask) []const u8 {
    return switch (m.shape) {
        .linear => "Gradient",
        .radial => "Radial",
        .brush => if (m.colors.on and m.invert) "Colors" else if (m.tones.on and m.invert) "Tones" else "Brush",
        .found => "Found",
    };
}

/// The text field is done. Without a name, or with the usual one, a mask
/// goes by its kind and number.
pub fn finishText(a: *App, text: ?[]const u8, entered: bool) void {
    if (a.form) |*f| {
        f.typing = false;
        f.name = .of(text orelse return);
        const taken = a.presets.find(f.name.slice()) != null;
        f.unseen = taken and !f.taken;
        f.taken = taken;
        if (entered) a.answerForm(.yes);
        return;
    }
    if (a.making) |*f| {
        f.typing = false;
        f.name = .of(text orelse return);
        if (entered) a.answerProcess(true);
        return;
    }
    if (a.typing_search) {
        a.typing_search = false;
        if (entered) a.browser.search(text orelse return);
        return;
    }
    const i = a.renaming orelse return;
    a.renaming = null;
    const d = a.doc orelse return;
    const list = &d.edit.masks;
    if (i >= list.len) return;
    const before = list.items[i].name;
    list.items[i].name = .{};
    var buf: [80]u8 = undefined;
    const name: masks.Name = .of(text orelse before.slice());
    if (!std.mem.eql(u8, name.slice(), maskName(list, i, &buf))) list.items[i].name = name;
    if (!a.ui.down) a.commit();
}

pub fn removeMask(a: *App) void {
    const i = a.selectedMask() orelse return;
    a.setTool(.view);
    a.doc.?.edit.masks.remove(i);
    a.mask = null;
}

pub fn maskHint(a: *const App) []const u8 {
    const sizes = cap(.mask_smaller) ++ " " ++ cap(.mask_larger) ++ " size";
    const finish = cap(.mask_done) ++ " done";
    if (a.placing) |kind| return switch (kind) {
        .linear => "Drag from where the effect is full to where it ends · " ++ cap(.level) ++ " level",
        .radial => "Drag from the middle outwards · " ++ cap(.level) ++ " circle",
        .brush, .found => "Paint where the grade should apply · " ++ sizes,
    };
    if (a.selectedMask() == null) return if (a.doc.?.edit.masks.len == 0) "Add a mask in the panel on the right" else "Click a pin to select its mask";
    return switch (a.mask_mode) {
        .shape => "Drag the handles · " ++ cap(.red) ++ " show in red · " ++ finish,
        .paint => "Paint to add · " ++ sizes ++ " · " ++ cap(.erase) ++ " hold to erase · " ++ finish,
        .erase => "Paint to erase · " ++ sizes ++ " · " ++ cap(.erase) ++ " hold to add · " ++ finish,
    };
}

fn brushSliders(a: *App, col: *Column) void {
    const u = &a.ui;
    const usual: Brush = .{};
    var buf: [32]u8 = undefined;
    _ = u.slider(col.row(24), "Brush size", &a.brush.size, .{ .min = 3, .max = 11.5, .default = usual.size, .text = std.fmt.bufPrint(&buf, "{d:.0} px", .{2 * a.brush.radius()}) catch "" });
    _ = u.slider(col.row(24), "Soft edge", &a.brush.feather, .{ .min = 0, .max = 1, .default = usual.feather, .scale = 100, .decimals = 0, .unit = "%" });
    _ = u.slider(col.row(24), "Opacity", &a.brush.opacity, .{ .min = 0.05, .max = 1, .default = usual.opacity, .scale = 100, .decimals = 0, .unit = "%" });
}

pub fn masksSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const list = &d.edit.masks;
    const room = list.len < masks.most;
    const new = Column.cells(col.row(24), 3);
    for (new, [_][]const u8{ "+ Gradient", "+ Radial", "+ Brush" }, [_]MaskKind{ .linear, .radial, .brush }) |r, name, kind| {
        if (u.button(r, name, .{ .on = a.tool == .mask and a.placing == kind, .enabled = room })) a.newMask(kind);
    }
    col.y += 6;
    const in_color = App.inColor(d);
    // Fog is found and taken away in the light through a monochrome negative.
    const film = modes.of(d.edit.medium).film and !in_color;
    const row_two = col.row(24);
    const more = Column.split(row_two, 0.33);
    if (u.button(if (film) more[0] else Column.cells(row_two, 3)[0], "+ Tones", .{ .on = a.tool == .pick_tone, .enabled = room })) a.newTones();
    if (in_color and u.button(Column.cells(row_two, 3)[1], "+ Colors", .{ .on = a.tool == .pick_color, .enabled = room })) newColors(a);
    if (film and u.button(more[1], if (a.fogging != null) "Stop search" else "Find fog and bands", .{ .enabled = d.edit.tone.invert, .on = a.fogging != null })) {
        if (a.fogging != null) a.stopFog() else a.findFog();
    }
    col.y += 6;
    var remove = false;
    const top = col.y;
    for (0..list.len) |i| {
        const row = col.row(24);
        const chosen = a.mask == i;
        const who = ui_mod.id("mask") +% i;
        u.explain(row, "Mask");
        if (chosen) {
            const close = rect(row.x1 - 48, row.y0, 24, 24);
            u.explain(close, "Remove mask");
            u.note(.{ .kind = .button, .name = "Remove mask", .at = close });
            if (u.grab(close, ui_mod.id("remove mask"))) remove = true;
        }
        const eye = rect(row.x1 - 24, row.y0, 24, 24);
        const on_eye = u.hovering(eye);
        if (!on_eye and u.grab(row, who)) if (u.in.clicks == 2) {
            a.selectMask(i);
            a.renaming = i;
        } else {
            const was_open = chosen and a.tool == .mask;
            a.held_mask = .{ .i = i, .from = u.mouse.y, .open = was_open };
            if (!was_open) a.selectMask(i);
        };
        const over = u.hot(row, who);
        const behind = if (chosen) theme.control_hot else if (over) theme.control else theme.panel;
        if (chosen or over) u.box(row, behind, 4);
        a.eyeButton(eye, .{ .mask = i }, behind);
        var name_buf: [80]u8 = undefined;
        const name = maskName(list, i, &name_buf);
        u.note(.{ .kind = .row, .name = name, .at = rect(row.x0, row.y0, row.width() - 48, row.height()), .on = chosen });
        var short_buf: [96]u8 = undefined;
        const room_for_name = row.width() - 8 - 52;
        if (a.renaming == i and row.y0 >= u.clip.y0 and row.y1 <= u.clip.y1) {
            a.renaming_shown = true;
            const field = rect(row.x0 + 4, row.y0 + 3, room_for_name, row.height() - 6);
            u.box(field, theme.well, 3);
            var text_buf: [81]u8 = undefined;
            const text = std.fmt.bufPrintSentinel(&text_buf, "{s}", .{name}, 0) catch "";
            c.fc_edit_text(text.ptr, field.x0 + 2, field.y0 + 1, field.width() - 4, field.height() - 2);
        } else u.label(.{ .x0 = row.x0 + 8, .y0 = row.y0, .x1 = row.x1, .y1 = row.y1 }, u.shortened(&short_buf, .body, name, room_for_name), .body, if (a.hidden_masks.isSet(i)) theme.faint else if (chosen) theme.text else theme.dim, .left);
        if (chosen) u.label(rect(row.x1 - 48, row.y0, 24, 24), "×", .strong, theme.dim, .center);
    }
    if (remove) return a.removeMask();
    dragMaskRow(a, .{ .x0 = col.x, .y0 = top, .x1 = col.x + col.w, .y1 = col.y });
    const i = a.selectedMask() orelse {
        // The first stroke makes the mask, so the brush is set up before it.
        if (a.tool == .mask and a.placing == .brush) {
            col.y += 6;
            brushSliders(a, col);
        } else if (list.len == 0) u.label(col.row(20), "Grade a part of the picture on its own", .body, theme.dim, .left);
        return;
    };
    const m = &list.items[i];
    col.y += 6;
    const shaped = app_mod.hasHandles(m.shape);
    const mode: usize = if (a.tool != .mask) 9 else @backingInt(a.mask_mode) - @intFromBool(!shaped);
    const names: []const []const u8 = &.{ "Shape", "Paint", "Erase" };
    if (u.segmented(col.row(26), if (shaped) names else names[1..], mode)) |k| {
        a.setTool(.mask);
        a.mask_mode = @fromBackingInt(@intCast(k + @intFromBool(!shaped)));
    }
    col.y += 4;
    const pct: Ui.Slider = .{ .min = 0, .max = 1, .default = 0.5, .scale = 100, .decimals = 0, .unit = "%" };
    switch (m.shape) {
        .radial => |*s| if (a.mask_mode == .shape) {
            _ = u.slider(col.row(24), "Feather", &s.feather, pct);
        },
        else => {},
    }
    if (a.mask_mode != .shape) {
        brushSliders(a, col);
    }
    const b = Column.cells(col.row(24), 3);
    if (u.button(b[0], "Invert", .{ .on = m.invert and !m.onlyLimits(), .enabled = !m.onlyLimits() })) m.invert = !m.invert;
    if (u.button(b[1], "Show in red", .{ .on = a.mask_red })) a.mask_red = !a.mask_red;
    if (u.button(b[2], "Reset grade", .{ .enabled = !m.grade.isNeutral() })) m.grade = .{};
    col.y += 6;
    toneSliders(a, col, d, m);
    if (in_color) {
        hueSliders(a, col, m);
    } else if (m.colors.on) {
        // Or it would do nothing without a reason to be seen.
        if (u.button(col.row(24), "Limit to colors", .{ .on = true })) m.colors.on = false;
        u.label(col.row(20), "Limited to colors, so without effect here", .body, theme.dim, .left);
    }
    col.y += 10;
    // A frame around what the mask does, apart from where it is. It reaches
    // into the margins, so that the sliders line up with those above.
    const first = col.y;
    maskGrade(a, col, d, i, m);
    u.border(.{ .x0 = col.x - 8, .y0 = first, .x1 = col.x + col.w + 8, .y1 = col.y }, theme.control_hot, 6, 1);
}

/// What a mask does, in tools with headings as those of the picture.
fn maskGrade(a: *App, col: *Column, d: *const Document, i: usize, m: *masks.Mask) void {
    const u = &a.ui;
    var any = false;
    // In the order that the user has the same tools in for the picture.
    for (a.panels.order) |s| {
        const t = std.meta.stringToEnum(masks.Tool, @tagName(s)) orelse continue;
        if (!s.suits(d.edit.medium)) continue;
        if (any) {
            u.box(rect(col.x, col.y, col.w, 1), theme.line, 0);
            col.y += 1;
        }
        any = true;
        const is_open = !a.panels.mask_collapsed.contains(t);
        maskHeading(a, col, d, i, m, s, t);
        if (!is_open) continue;
        switch (t) {
            .grade => maskTones(a, col, d, m),
            .slices => a.sliceSliders(col, &m.grade.slices, &a.mask_slice, dials.mask_slice_salt, .{ "Slice hue", "Slice saturation", "Slice density", "Slice center" }),
            .presence => {
                _ = u.slider(col.row(24), "Texture", &m.grade.texture, mask_part);
                _ = u.slider(col.row(24), "Clarity", &m.grade.clarity, mask_part);
                _ = u.slider(col.row(24), "Dehaze", &m.grade.dehaze, mask_part);
            },
            .detail => {
                _ = u.slider(col.row(24), "Sharpness", &m.grade.sharpen, mask_part);
                _ = u.slider(col.row(24), "Blur", &m.grade.blur, mask_part);
            },
        }
        col.y += 8;
    }
}

/// As `heading`, for a tool inside a mask. It can't be dragged.
fn maskHeading(a: *App, col: *Column, d: *const Document, i: usize, m: *masks.Mask, s: Section, t: masks.Tool) void {
    const u = &a.ui;
    const r = col.row(heading_h);
    const title = s.titleFor(d.edit.medium);
    const is_open = !a.panels.mask_collapsed.contains(t);
    const changed = t.differs(&m.grade, &.{});
    const spots = inspecting.headingSpots(r);
    // Scripts would mix them up with those of the picture otherwise.
    const name, const eye_name, const reset_name = switch (t) {
        inline else => |k| comptime names: {
            const word = if (k == .slices) "color slices" else @tagName(k);
            break :names .{ "Mask " ++ word, "Eye of mask " ++ word, "Reset mask " ++ word };
        },
    };
    const eye: Eye = .{ .mask_tool = .{ .mask = i, .tool = t } };
    u.called(spots.eye, eye_name);
    a.eyeButton(spots.eye, eye, theme.panel);
    const salt = @as(u64, @backingInt(t));
    if (a.resetMark(spots.reset, ui_mod.id("mask tool reset") +% salt, .{ .name = reset_name, .text = "Sets this tool back in this mask." }, changed)) t.reset(&m.grade);
    u.tell(spots.handle, tips.inMask(t), "");
    u.note(.{ .kind = .section, .name = name, .at = spots.handle, .on = is_open });
    const who = ui_mod.id("mask section") +% salt;
    _ = u.grab(spots.handle, who);
    const hot = u.hot(spots.handle, who);
    if (hot and u.active == who and u.in.released) {
        a.panels.mask_collapsed.toggle(t);
        a.savePanels();
    }
    a.headingLook(r, title, .{ .open = is_open, .hot = hot, .ink = if (a.isHidden(eye) or a.hidden_masks.isSet(i)) theme.faint else theme.text, .dot = changed });
}

// The salt keeps these apart from the same sliders under Grade.
const mask_part = dials.salted(dials.part, dials.mask_salt);

fn maskTones(a: *App, col: *Column, d: *const Document, m: *masks.Mask) void {
    const u = &a.ui;
    const g = &m.grade;
    _ = u.slider(col.row(24), "Exposure", &g.exposure, dials.salted(dials.exposure, dials.mask_salt));
    if (App.inColor(d)) {
        _ = u.slider(col.row(24), "Contrast", &g.contrast, mask_part);
        col.y += 6;
        a.colorSliders(col, g, &g.wheels, &g.chroma, dials.mask_salt);
        col.y += 6;
        _ = u.slider(col.row(24), "Shadows", &g.shadows, mask_part);
        _ = u.slider(col.row(24), "Highlights", &g.highlights, mask_part);
        return;
    }
    const kind: usize = if (g.printing) |p| (if (p.split) 2 else 1) else 0;
    if (u.segmented(col.row(24), &.{ "As picture", "One grade", "Split grade" }, kind)) |choice| {
        const main = d.edit.tone.printing;
        const grade = if (g.printing) |p| p.grade else main.grade;
        g.printing = switch (choice) {
            0 => null,
            1 => .{ .grade = grade },
            else => if (kind == 2) g.printing else .splitLike(grade),
        };
    }
    if (g.printing) |*p| a.printingSliders(col, p, 1);
    if (d.edit.tone.invert) _ = u.slider(col.row(24), "Fog", &g.fog, .{ .min = 0, .max = 1, .default = 0, .unit = " D", .salt = 1 });
    _ = u.slider(col.row(24), "Contrast", &g.contrast, mask_part);
    _ = u.slider(col.row(24), "Lift", &g.lift, mask_part);
    _ = u.slider(col.row(24), "Gamma", &g.gamma, mask_part);
    _ = u.slider(col.row(24), "Gain", &g.gain, mask_part);
    _ = u.slider(col.row(24), "Shadows", &g.shadows, mask_part);
    _ = u.slider(col.row(24), "Highlights", &g.highlights, mask_part);
}

/// Which tones a mask keeps to.
fn toneSliders(a: *App, col: *Column, d: *const Document, m: *masks.Mask) void {
    const u = &a.ui;
    const t = &m.tones;
    const b = Column.split(col.row(24), 0.5);
    if (u.button(b[0], "Limit to tones", .{ .on = t.on })) {
        t.on = !t.on;
        if (!t.on and a.tool == .pick_tone) a.setTool(.view);
    }
    if (u.button(b[1], "Pick tone", .{ .on = a.tool == .pick_tone })) {
        t.on = true;
        a.setTool(if (a.tool == .pick_tone) .view else .pick_tone);
    }
    if (!t.on) return;
    // Every tone as it is in the picture now, and how much of it is in the
    // mask below that.
    const strip = col.row(18);
    u.explain(strip, "Tones");
    const n = 64;
    for (0..n) |i| {
        const x = (@as(f32, @floatFromInt(i)) + 0.5) / n;
        // Whole points, so that no seams show.
        const x0 = strip.x0 + @round(strip.width() / n * @as(f32, @floatFromInt(i)));
        const w = strip.x0 + @round(strip.width() / n * @as(f32, @floatFromInt(i + 1))) - x0;
        u.box(rect(x0, strip.y0 + 3, w, 9), grey(if (App.inColor(d)) x else a.curves.tables[0].at(tone.Lut.positionOf(tone.lightOf(d.edit.tone, x)))), 0);
        var red = theme.accent;
        red[3] *= t.cover(x);
        u.box(rect(x0, strip.y0 + 13, w, 3), red, 0);
    }
    const part: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0, .unit = "%" };
    var to = part;
    to.default = 1;
    var soft = part;
    soft.max = 0.5;
    soft.default = 0.1;
    if (u.slider(col.row(24), "Darkest", &t.from, part)) t.to = @max(t.to, t.from);
    if (u.slider(col.row(24), "Lightest", &t.to, to)) t.from = @min(t.from, t.to);
    _ = u.slider(col.row(24), "Fade", &t.soft, soft);
}

/// Which colors a mask keeps to.
fn hueSliders(a: *App, col: *Column, m: *masks.Mask) void {
    const u = &a.ui;
    const l = &m.colors;
    const b = Column.split(col.row(24), 0.5);
    if (u.button(b[0], "Limit to colors", .{ .on = l.on })) {
        l.on = !l.on;
        if (!l.on and a.tool == .pick_color) a.setTool(.view);
    }
    if (u.button(b[1], "Pick color", .{ .on = a.tool == .pick_color })) {
        l.on = true;
        a.setTool(if (a.tool == .pick_color) .view else .pick_color);
    }
    if (!l.on) return;
    const strips = [_][]const u8{ "Hues", "Saturations" };
    const part: Ui.Slider = .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0, .unit = "%" };
    const turned: Ui.Slider = .{ .min = 0, .max = 360, .default = 0, .decimals = 0, .unit = "°" };
    for (strips, 0..) |name, which| {
        const strip = col.row(18);
        u.explain(strip, name);
        const n = 72;
        for (0..n) |i| {
            const x = (@as(f32, @floatFromInt(i)) + 0.5) / n;
            const x0 = strip.x0 + @round(strip.width() / n * @as(f32, @floatFromInt(i)));
            const w = strip.x0 + @round(strip.width() / n * @as(f32, @floatFromInt(i + 1))) - x0;
            const rgb = if (which == 0) hues.sample(360 * x, 0.6) else hues.sample(l.hue, x);
            u.box(rect(x0, strip.y0 + 3, w, 9), .{ rgb[0], rgb[1], rgb[2], 1 }, 0);
            var red = theme.accent;
            red[3] *= if (which == 0) l.coverHue(360 * x) else l.coverSaturation(x);
            u.box(rect(x0, strip.y0 + 13, w, 3), red, 0);
        }
        if (which == 0) {
            _ = u.slider(col.row(24), "Hue", &l.hue, turned);
            var width = turned;
            width.default = 360;
            _ = u.slider(col.row(24), "Hue range", &l.width, width);
            var soft = turned;
            soft.max = 90;
            soft.default = 15;
            _ = u.slider(col.row(24), "Hue fade", &l.hue_soft, soft);
        } else {
            var to = part;
            to.default = 1;
            var soft = part;
            soft.max = 0.5;
            soft.default = 0.1;
            if (u.slider(col.row(24), "Weakest", &l.from, part)) l.to = @max(l.to, l.from);
            if (u.slider(col.row(24), "Strongest", &l.to, to)) l.from = @min(l.from, l.to);
            _ = u.slider(col.row(24), "Color fade", &l.soft, soft);
        }
    }
}
