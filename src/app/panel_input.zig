//! What is turned and pressed on the DaVinci Resolve Micro Color Panel. Which slider belongs
//! to which knob is in `dials.zig`.
const std = @import("std");
const c = @import("c");
const tone = @import("../pipeline/tone/tone.zig");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("../ui/ui.zig");
const masks = @import("../pipeline/masks/masks.zig");
const settings = @import("../document/settings.zig");
const toning = @import("../pipeline/monochrome/toning.zig");
const color_panel = @import("color_panel/color_panel.zig");
const dials = @import("color_panel/dials.zig");
const preferences = @import("preferences.zig");
const App = @import("app.zig").App;
const app_mod = @import("app.zig");
const draw = @import("../ui/drawing.zig");
const masks_tool = @import("../ui/tools/masks.zig");
const Eye = @import("app.zig").Eye;
const MaskKind = @import("app.zig").MaskKind;
const Section = settings.Section;
const rect = ui_mod.rect;
const Rect = geo.Rect;
const Vec = geo.Vec;
/// A movement of a ball that begins to change something, and one that
/// begins to tone a picture without any color, which shouldn't happen by
/// touching it. Slow rolls get to about 40,000.
const ball_starts = 10_000;
const toning_starts = 80_000;

/// From the first movement of a knob or ring until it rests, which is one
/// step to undo.
pub const PanelTurn = struct {
    dial: color_panel.Dial,
    shift: dials.Shift,
    mask: ?usize,
    /// As it was when the turn began, so that going back and forth changes
    /// nothing.
    frame: geo.Geometry,
    pace: color_panel.Pace = .{},
    /// In milliseconds: the last movement, and when a redraw is due that
    /// sees whether it was.
    last: i64 = 0,
    look: i64 = 0,

    const rest = 500;
};

/// `listens` is whether the window is in front, with nothing else in it that
/// waits for an answer. Otherwise nothing is done, now or later.
pub fn panelEvent(a: *App, e: color_panel.Event, listens: bool) void {
    const ready = listens and a.doc != null and !a.asking() and a.info == null and !a.show_keys;
    const free = ready and !a.ui.down;
    switch (e.what) {
        .buttons => |now| {
            const pressed = now & ~a.panel_held;
            const released = a.panel_held & ~now;
            a.panel_held = now;
            if (released & color_panel.Button.select.bit() != 0) panelSelect(a, false);
            if (released & color_panel.Button.wipe_still.bit() != 0) endWipe(a);
            for (std.enums.values(color_panel.Button)) |b| if (free and pressed & b.bit() != 0) a.panelPress(b);
        },
        .turn => |t| if (free and a.page == .edit and a.loader == null) panelTurn(a, t.dial, t.by, e.at),
        .roll => |r| if ((free or ready and a.selecting) and a.page == .edit and a.loader == null) panelRoll(a, r.dial, r.x, r.y, e.at),
    }
    c.fc_request_redraw();
}

/// The lights that show whether something is on, however that came about.
pub fn panelLights(a: *const App) color_panel.Lights {
    if (a.page != .edit or a.doc == null) return .{};
    const mask = panelMask(a) != null;
    return .{
        .bypass = a.bypassed,
        .user = a.proofing,
        .disable = a.isHidden(panelEye(a)),
        .play_still = a.split,
        .wipe_still = a.wipe != null,
        .offset = a.offset,
        .cursor = a.pointer != null,
        .h_lite = a.marked() != .none or mask and a.mask_red,
        .shift_up = panelShift(a) == .up,
        .shift_down = panelShift(a) == .down,
    };
}

/// What DISABLE is for.
fn panelEye(a: *const App) Eye {
    return if (panelMask(a)) |i| .{ .mask = i } else .{ .section = panelSection(a) };
}

/// What RESET and DISABLE are for.
fn panelSection(a: *const App) Section {
    return if (a.doc == null or App.suits(a.doc.?, .grade)) .grade else .source;
}

fn panelShift(a: *const App) dials.Shift {
    if (a.panel_held & color_panel.Button.shift_up.bit() != 0) return .up;
    return if (a.panel_held & color_panel.Button.shift_down.bit() != 0) .down else .none;
}

/// The mask that the panel is for: the one being worked on. After Esc it is
/// the picture again.
fn panelMask(a: *const App) ?usize {
    return if (a.onMask()) a.selectedMask() else null;
}

fn panelTarget(a: *App, dial: color_panel.Dial, shift: dials.Shift) dials.Target {
    const e = &a.doc.?.edit;
    return dials.target(dial, shift, e, if (panelMask(a)) |i| &e.masks.items[i].grade else null, if (a.offset) a.doc.?.origin() else null);
}

pub fn panelPress(a: *App, b: color_panel.Button) void {
    const shift = panelShift(a);
    // The two keys that lead to the grid also lead back.
    if (shift == .down and (b == .play_still or b == .viewer)) {
        a.notice[0] = 0;
        if (a.page == .edit) a.setPage(.grid) else if (a.page == .grid) a.setPage(.edit);
        return;
    }
    if (a.page != .edit) return;
    // Going on to another picture doesn't have to wait for the last one.
    switch (b) {
        .prev_clip, .next_clip, .prev_frame, .next_frame => {
            const on = b == .next_clip or b == .next_frame;
            if (shift != .up) return panelStep(a, on, shift == .down);
            if (b == .prev_frame or b == .next_frame) return a.notify("Does nothing together with Shift", .{});
        },
        else => {},
    }
    if (a.loader != null) return;
    const i = @backingInt(b);
    if (i < color_panel.Dial.knobs) return panelReset(a, @fromBackingInt(i));
    a.endPanelTurn();
    // Where Shift gives a key another meaning, that is below.
    const shifted = switch (b) {
        .shift_up, .shift_down, .reset_lift, .reset_gamma, .reset_gain => true,
        .prev_clip, .next_clip, .loop, .h_lite, .viewer, .paste, .add_node, .add_window => shift != .down,
        .prev_node, .next_node => shift != .up,
        .delete, .reset => true,
        else => false,
    };
    if (shift != .none and !shifted) return a.notify("Does nothing together with Shift", .{});
    switch (b) {
        .shift_up, .shift_down => {},
        .auto_color => {
            a.command(c.FC_CMD_AUTO);
            a.notify("Measured film base and range", .{});
        },
        .copy => panelCopy(a),
        .paste => if (shift == .up) a.showPresetMenu(rect(a.viewer().x0 + 12, app_mod.toolbar_h + 8, 90, 0)) else a.command(c.FC_CMD_PASTE),
        .delete => if (shift != .down) panelDelete(a) else if (a.commandEnabled(c.FC_CMD_VERSION_DELETE)) a.command(c.FC_CMD_VERSION_DELETE) else a.notify("The only version can’t be deleted", .{}),
        .reset => panelResetTools(a, shift),
        .bypass => {
            a.bypassed = !a.bypassed;
            a.notify("{s}", .{if (a.bypassed) "Before editing" else "As edited"});
        },
        .disable => {
            const eye = panelEye(a);
            const off = !a.isHidden(eye);
            a.setHidden(eye, off);
            var buf: [80]u8 = undefined;
            const name = switch (eye) {
                .mask => |m| masks_tool.maskName(&a.doc.?.edit.masks, m, &buf),
                .section => |s| s.titleFor(a.doc.?.edit.medium),
                .mask_tool => unreachable, // it has no key
                .look => |l| l.title(),
            };
            a.notify("{s} {s}", .{ name, if (off) "hidden · exports still use it" else "shown" });
        },
        .loop => if (shift == .up) {
            a.mask_red = !a.mask_red;
            a.notify("{s}", .{if (a.mask_red) "Masks shown in red" else "Masks not shown in red"});
        } else {
            a.cycleStrip();
            a.notify("Test strip {s}", .{if (a.tool != .strip) "off" else if (a.strip.turned(a.rectToScreen(a.shown(a.doc.?).geometry.crop)) == .vertical) "with upright bands" else "with level bands"});
        },
        .play_still => {
            a.command(c.FC_CMD_SPLIT);
            a.notify("Compare {s}", .{if (a.split) "on" else "off"});
        },
        .h_lite => {
            // Lit, it goes out, whatever is marked.
            if (shift == .up) a.command(c.FC_CMD_ZONES) else if (a.marked() != .none) {
                a.marks = .none;
            } else if (panelMask(a) != null) {
                a.mask_red = !a.mask_red;
                return a.notify("{s}", .{if (a.mask_red) "Mask shown in red" else "Mask not shown in red"});
            } else a.command(c.FC_CMD_CLIPPING);
            a.notify("{s}", .{switch (a.marked()) {
                .none => "Nothing marked",
                .clipping => "Pure black in blue, pure white in red",
                .zones => "Each zone in its own grey",
            }});
        },
        .offset => {
            a.offset = !a.offset;
            a.notify("{s}", .{if (a.offset) "Rings: film base, range, exposure" else "Rings: lift, gamma, gain"});
        },
        .user => {
            a.command(c.FC_CMD_PROOF);
            a.notify("Proof {s}", .{if (a.proofing) "on" else "off"});
        },
        .grab_still => a.command(c.FC_CMD_COPY_PICTURE),
        .cursor => {
            const v = a.viewer();
            a.pointer = if (a.pointer != null) null else if (v.contains(a.ui.mouse)) a.ui.mouse else v.center();
            if (a.pointer) |p| pointTo(a, p);
            a.notify("{s}", .{if (a.pointer != null) "The right trackball moves the pointer, and Select clicks" else "Pointer off"});
        },
        .select => if (a.pointer != null) panelSelect(a, true) else a.notify("Turn on Cursor first, to have something to click with", .{}),
        .wipe_still => {
            a.wipe = .{ .was = a.split };
            a.bypassed = false;
            if (!a.split) a.command(c.FC_CMD_SPLIT);
            a.notify("Compare · turn the right ring to move the line", .{});
        },
        .viewer => a.command(if (shift == .up) c.FC_CMD_BROWSER else c.FC_CMD_FULLSCREEN),
        .add_keyframe => a.command(c.FC_CMD_VERSION_NEW),
        .add_node => {
            if (a.doc.?.edit.masks.len == masks.most) return a.notify("{d} masks is the most a picture can have", .{masks.most});
            if (shift == .up) {
                a.newMask(.brush);
                if (a.placing == .brush) a.notify("Paint the new mask", .{});
            } else {
                a.newTones();
                a.commit();
                a.notify("Click the tone in the picture that the new mask is for", .{});
            }
        },
        .add_window => panelWindow(a, if (shift == .up) .linear else .radial),
        .prev_node, .next_node => panelNode(a, b == .next_node, shift == .down),
        .prev_keyframe, .prev_clip => panelVersion(a, false),
        .next_keyframe, .next_clip => panelVersion(a, true),
        .play_backward, .play_forward, .stop => {
            const now = a.currentRating() orelse 0;
            const new = switch (b) {
                .play_backward => now -| 1,
                .play_forward => @min(now + 1, 5),
                else => 0,
            };
            a.rate(null, new);
            if (new == 0) a.notify("No stars", .{}) else a.notify("{d} of 5 stars", .{new});
        },
        .reset_lift => panelResetWheel(a, .left_ring, .left_ball),
        .reset_gamma => panelResetWheel(a, .middle_ring, .middle_ball),
        .reset_gain => panelResetWheel(a, .right_ring, .right_ball),
        .undo, .redo => {
            a.endPanelTurn();
            const undo = b == .undo;
            const cmd: c_int = if (undo) c.FC_CMD_UNDO else c.FC_CMD_REDO;
            if (!a.commandEnabled(cmd)) return a.notify("Nothing to {s}", .{if (undo) "undo" else "redo"});
            a.command(cmd);
            a.notify("{s}", .{if (undo) "Undone" else "Redone"});
        },
        else => a.notify("This key doesn’t do anything yet", .{}),
    }
}

fn pointTo(a: *App, p: Vec) void {
    a.event(.{ .type = c.FC_EVENT_MOVE, .x = p.x, .y = p.y });
}

fn panelSelect(a: *App, down: bool) void {
    if (down == a.selecting) return;
    a.selecting = down;
    const p = a.pointer orelse a.ui.mouse;
    if (!down) return a.event(.{ .type = c.FC_EVENT_UP, .x = p.x, .y = p.y });
    const now = a.milliseconds();
    const again = now - a.selected.time < 450 and masks.length(masks.sub(p, a.selected.at)) < 4;
    a.selected = .{ .at = p, .time = if (again) now - 1000 else now }; // a third one begins anew
    a.event(.{ .type = c.FC_EVENT_DOWN, .x = p.x, .y = p.y, .clicks = if (again) 2 else 1 });
}

/// Compare goes off again if it was only held to have a look.
fn endWipe(a: *App) void {
    const w = a.wipe orelse return;
    a.wipe = null;
    if (!w.was and !w.moved and a.split) a.command(c.FC_CMD_SPLIT);
}

/// To the picture before or after, or the first or last that passes the filter.
fn panelStep(a: *App, on: bool, end: bool) void {
    const b = &a.browser;
    const all = b.visible.items;
    const to: ?usize = if (!end) b.neighbour(if (on) 1 else -1) else if (all.len == 0) null else if (on) all[all.len - 1] else all[0];
    if (to == null or to == b.current()) return a.notify("This is the {s} picture", .{if (on) "last" else "first"});
    a.openItem(to.?);
}

/// From the picture through its masks, or straight to the first or last of
/// them, which for the first is the picture.
fn panelNode(a: *App, on: bool, end: bool) void {
    const list = &a.doc.?.edit.masks;
    if (list.len == 0) return a.notify("There are no masks yet", .{});
    const now = if (panelMask(a)) |i| i + 1 else 0;
    const to = if (end) (if (on) list.len else 0) else if (on) @min(now + 1, list.len) else now -| 1;
    if (to == 0) {
        a.setTool(.view);
        a.mask = null;
        return a.notify("Picture", .{});
    }
    a.selectMask(to - 1);
    a.reveal(.masks);
    var buf: [80]u8 = undefined;
    a.notify("{s} · mask {d} of {d}", .{ masks_tool.maskName(list, to - 1, &buf), to, list.len });
}

fn panelDelete(a: *App) void {
    const i = panelMask(a) orelse return a.notify("Choose a mask to delete first", .{});
    var buf: [80]u8 = undefined;
    const name = masks_tool.maskName(&a.doc.?.edit.masks, i, &buf);
    a.removeMask();
    a.commit();
    a.notify("{s} deleted", .{name});
}

/// A new mask in the middle of what can be seen, to be moved from there.
fn panelWindow(a: *App, kind: MaskKind) void {
    const d = a.doc.?;
    const look = a.shown(d);
    const crop = look.geometry.crop;
    const k = a.scale / a.zoom;
    const v = a.viewer();
    const m = if (a.fit) crop.center() else a.center;
    const whole = @min(crop.width(), crop.height());
    const r = 0.25 * if (a.fit) whole else @min(whole, @min(v.width(), v.height()) * k);
    const view = look.view();
    const at = view.toSource(m);
    const shape: masks.Shape = if (kind == .linear) .{ .linear = .{ .from = view.toSource(.{ .x = m.x, .y = m.y - r }), .to = at } } else blk: {
        const axis = masks.sub(view.toSource(.{ .x = m.x + r, .y = m.y }), at);
        break :blk .{ .radial = .{ .center = at, .axis = axis, .other = masks.length(axis) } };
    };
    const i = d.edit.masks.append(.{ .shape = shape }) orelse return a.notify("{d} masks is the most a picture can have", .{masks.most});
    a.selectMask(i);
    a.reveal(.masks);
    a.commit();
    var buf: [80]u8 = undefined;
    a.notify("{s} added · hold Shift Up to move and shape it", .{masks_tool.maskName(&d.edit.masks, i, &buf)});
}

fn panelVersion(a: *App, on: bool) void {
    const d = a.doc.?;
    const all = d.versions.items;
    const last = if (on) all.len - 1 else 0;
    if (all.len == 1) return a.notify("This is the only version", .{});
    if (d.current == last) return a.notify("This is the {s} version", .{if (on) "last" else "first"});
    a.finishMend();
    a.useVersion(all[if (on) d.current + 1 else d.current - 1].number);
    a.commit();
    const v = d.version();
    const name = v.name.slice();
    const dot = if (name.len > 0) " · " else "";
    // Those that are left keep their number when one is deleted.
    if (v.number == d.current + 1) return a.notify("Version {d} of {d}{s}{s}", .{ v.number, all.len, dot, name });
    a.notify("Version {d}{s}{s}, {d} of {d}", .{ v.number, dot, name, d.current + 1, all.len });
}

/// What was ticked last under *Copy…*, without asking.
fn panelCopy(a: *App) void {
    if (a.copy_parts.count() == 0) return a.showForm(.copy, "");
    const clip = a.gather(a.copy_parts) catch return a.notify("Not enough memory", .{});
    if (a.copied) |old| old.destroy();
    a.copied = clip;
    a.notify("Copied from {s}, what was ticked last under Copy…", .{clip.name});
}

fn panelResetTools(a: *App, shift: dials.Shift) void {
    const d = a.doc.?;
    a.finishMend();
    switch (shift) {
        .none => if (panelMask(a)) |i| {
            const m = &d.edit.masks;
            m.items[i].grade = .{};
            var buf: [80]u8 = undefined;
            a.notify("{s} reset", .{masks_tool.maskName(m, i, &buf)});
        } else {
            a.resetTool(panelSection(a));
            a.notify("{s} reset", .{panelSection(a).titleFor(d.edit.medium)});
        },
        // The tool that was used last, going by the last step.
        .up => {
            const v = d.version();
            const steps = v.history.items;
            const used: ?Section = if (v.position == 0) null else for (Section.tools) |s| {
                if (settings.differs(s, &steps[v.position - 1], &steps[v.position])) break s;
            } else null;
            const s = used orelse return a.notify("No tool was used yet", .{});
            // Not all masks because of one.
            if (s == .masks and panelMask(a) != null) return panelResetTools(a, .none);
            a.resetTool(s);
            a.notify("{s} reset", .{s.titleFor(d.edit.medium)});
        },
        // The film and its framing and repairs stay.
        .down => {
            for ([_]Section{ .grade, .curve, .film_look, .slices, .toning, .presence, .detail, .vignette, .hdr, .masks }) |s| a.resetTool(s);
            a.notify("Everything reset but film, frame and repairs", .{});
        },
    }
    a.commit();
}

fn panelReset(a: *App, dial: color_panel.Dial) void {
    a.endPanelTurn();
    a.finishMend();
    const target = panelTarget(a, dial, panelShift(a));
    setBack(a, target);
    panelSays(a, target);
    a.commit();
}

fn setBack(a: *App, target: dials.Target) void {
    if (target != .nothing) a.bypassed = false; // even if it was reset already
    const usual: toning.Toning = .{};
    switch (target) {
        .slider => |s| s.value.* = s.limits.default,
        .film_base => |s| s.value.* = -s.limits.default,
        .paper_grade => if (panelMask(a)) |i| {
            a.doc.?.edit.masks.items[i].grade.printing = null;
        } else {
            a.doc.?.edit.tone.printing = .{};
        },
        .toning_amount => |t| {
            t.shadows.amount = usual.shadows.amount;
            if (t.mode == .tritone) t.midtones.amount = usual.midtones.amount;
            t.highlights.amount = usual.highlights.amount;
        },
        .toning_hue => |t| {
            t.shadows.hue = usual.shadows.hue;
            if (t.mode == .tritone) t.midtones.hue = usual.midtones.hue;
            t.highlights.hue = usual.highlights.hue;
        },
        .tints => |t| {
            var plain = usual;
            for (dials.parts) |p| if (t.part.has(p)) {
                dials.tintOf(t.of, p).* = dials.tintOf(&plain, p).*;
            };
        },
        .wheel => |w| w.of.* = .{},
        .nothing => {},
    }
}

/// A ring and its ball, or with Shift Up only the ball and with Shift Down
/// only the ring, as in Resolve.
fn panelResetWheel(a: *App, ring: color_panel.Dial, ball: color_panel.Dial) void {
    a.endPanelTurn();
    a.finishMend();
    const shift = panelShift(a);
    const level = panelTarget(a, ring, .none);
    const aim = panelTarget(a, ball, .none);
    if (shift == .up and aim == .nothing) return panelSays(a, aim);
    if (shift != .up) setBack(a, level);
    var toned = false;
    if (aim == .tints) for (dials.parts) |p| {
        if (aim.tints.part.has(p) and dials.tintOf(aim.tints.of, p).amount > 0) toned = true;
    };
    if (aim == .wheel) toned = !std.meta.eql(aim.wheel.of.*, .{});
    if (shift != .down) setBack(a, aim);
    panelSays(a, if (shift == .up) aim else level);
    if (shift == .none and toned) switch (level) {
        .slider, .film_base => |s| a.notify("{s} and its {s} reset", .{ s.name, if (aim == .wheel) "color" else "toning" }),
        else => {},
    };
    a.commit();
}

fn panelTurn(a: *App, dial: color_panel.Dial, by: i32, at: f64) void {
    // Pressing a knob turns it a little.
    const knob = @backingInt(dial);
    if (knob < color_panel.Dial.knobs and a.panel_held & @as(u64, 1) << @intCast(knob) != 0) return;
    const shift = panelShift(a);
    const mask = panelMask(a);
    if (dial.wheel()) |w| if (!a.panel_wheels[w].takes(dial, @abs(@as(f32, @floatFromInt(by))), at, 0)) return;
    if (dial == .right_ring) if (a.wipe) |*w| {
        const r = a.splitArea() orelse return;
        w.moved = true;
        a.split_at = a.splitIn(r) + a.panel_glide.go(dial, by, at);
        a.split_at = a.splitIn(r);
        return;
    };
    const turn = beginPanelTurn(a, dial, shift, mask);
    defer waitForRest(a, turn);
    const share = turn.pace.go(dial, by, at);
    if (shift == .up and dial.wheel() != null) return panelShape(a, dial, .{ share, 0 });
    if (shift == .down and (dial == .middle_ring or dial == .right_ring)) return panelFrame(a, turn, .{ share, 0 });
    const target = panelTarget(a, dial, shift);
    if (target != .nothing) a.bypassed = false; // even if it can go no further
    switch (target) {
        .slider => |s| s.value.* = std.math.clamp(s.value.* + share * s.reach(), s.limits.min, s.limits.max),
        .film_base => |s| s.value.* = -std.math.clamp(-s.value.* + share * s.reach(), s.limits.min, s.limits.max),
        .paper_grade => panelGrade(a, mask, share),
        .toning_amount => |t| dials.turnAmount(t, share),
        .toning_hue => |t| dials.turnHue(t, share),
        .tints, .wheel, .nothing => {},
    }
    panelSays(a, target);
}

fn beginPanelTurn(a: *App, dial: color_panel.Dial, shift: dials.Shift, mask: ?usize) *PanelTurn {
    if (a.panel_turn) |t| if (t.dial != dial or t.shift != shift or t.mask != mask) a.endPanelTurn();
    if (a.panel_turn == null) {
        a.finishMend();
        a.commit(); // what was done before is a step of its own
        a.panel_turn = .{ .dial = dial, .shift = shift, .mask = mask, .frame = a.doc.?.edit.geometry };
    }
    const turn = &a.panel_turn.?;
    turn.last = a.milliseconds();
    return turn;
}

fn panelRoll(a: *App, dial: color_panel.Dial, x: i32, y: i32, at: f64) void {
    // A ball is easily touched while turning its ring, so without a use
    // for it, it says nothing.
    const shift = panelShift(a);
    const mask = panelMask(a);
    const path = std.math.hypot(@as(f32, @floatFromInt(x)), @as(f32, @floatFromInt(y)));
    const wheel = &a.panel_wheels[dial.wheel().?];
    if (a.pointer != null and shift == .none and dial == .right_ball) {
        if (!wheel.takes(dial, path, at, 0)) return;
        const by = a.panel_glide.roll(dial, x, y, at);
        const v = a.viewer();
        const long = @max(v.width(), v.height());
        const p = a.pointer.?;
        return pointTo(a, .{ .x = std.math.clamp(p.x + by[0] * long, v.x0 + 1, v.x1 - 1), .y = std.math.clamp(p.y - by[1] * long, v.y0 + 1, v.y1 - 1) });
    }
    if (a.selecting) return;
    const target = panelTarget(a, dial, shift);
    const frames = shift == .down and dial != .left_ball;
    const shapes = shift == .up and dial != .left_ball and mask != null;
    const colors = target == .tints or target == .wheel;
    if (!colors and !frames and !shapes) return;
    const untouched = switch (target) {
        .tints => |t| t.of.isNeutral(),
        .wheel => |w| std.meta.eql(w.of.*, .{}),
        else => false,
    };
    const least: f32 = if (untouched) toning_starts else ball_starts;
    if (!wheel.takes(dial, path, at, least)) return;
    const goes_on = if (a.panel_turn) |t| t.dial == dial else false;
    if (colors and !goes_on) a.reveal(if (mask != null) .masks else if (target == .wheel) .grade else .toning); // to see where the ball leads
    const turn = beginPanelTurn(a, dial, shift, mask);
    defer waitForRest(a, turn);
    const by = turn.pace.roll(dial, x, y, at);
    if (target == .tints) {
        a.bypassed = false;
        dials.push(target.tints.of, target.tints.part, by);
        return panelSays(a, target);
    }
    if (target == .wheel) {
        a.bypassed = false;
        target.wheel.of.push(by, target.wheel.most);
        return panelSays(a, target);
    }
    if (frames) return panelFrame(a, turn, by);
    panelShape(a, dial, if (preferences.reversesBalls()) .{ -by[0], -by[1] } else by);
}

/// Straightens, tilts, punches in and moves the picture in its frame, by a
/// share of the whole range of the control.
fn panelFrame(a: *App, turn: *const PanelTurn, by: [2]f32) void {
    const g = &a.doc.?.edit.geometry;
    a.bypassed = false;
    var buf: [2][32]u8 = undefined;
    switch (turn.dial) {
        .middle_ring => {
            // Not over all of the range, or a level horizon is hard to hit.
            const s = dials.straighten;
            g.straighten(std.math.clamp(g.angle + by[0] * 30, s.min, s.max), turn.frame.crop);
            a.notify("Straighten {s}", .{ui_mod.formatValue(&buf[0], g.angle, s)});
        },
        .right_ring => {
            const s = dials.punch;
            g.punchIn(std.math.clamp(g.punch * @exp2(by[0] * 2), s.min, s.max), turn.frame);
            a.notify("Punch in {s}", .{ui_mod.formatValue(&buf[0], g.punch, s)});
        },
        .middle_ball => {
            const s = dials.tilt;
            var p = g.perspective;
            p.vertical = std.math.clamp(p.vertical + by[1] * 45, s.min, s.max);
            p.horizontal = std.math.clamp(p.horizontal + by[0] * 45, s.min, s.max);
            a.setTilt(p);
            a.notify("Perspective: vertical {s}, horizontal {s}", .{ ui_mod.formatValue(&buf[0], p.vertical, s), ui_mod.formatValue(&buf[1], p.horizontal, s) });
        },
        .right_ball => {
            if (std.meta.eql(g.crop, g.full())) return a.notify("Crop or punch in first, to move the picture in its frame", .{});
            const was = g.crop;
            // What moves on the screen follows the hand: the frame while
            // cropping, and the picture in it otherwise.
            const cropping = a.tool == .crop;
            const all = if (cropping) g.full() else was;
            const k = @max(all.width(), all.height()) * @as(f32, if (cropping) 1 else -1);
            const m = was.center();
            const size: Rect = .centered(was.width(), was.height());
            // One axis at a time, so it slides along the edge of the picture.
            g.dragCrop(size.at(.{ .x = m.x + by[0] * k, .y = m.y }));
            g.dragCrop(size.at(.{ .x = g.crop.center().x, .y = m.y - by[1] * k }));
            a.aspect_of = g.crop;
            if (!cropping and !a.fit) a.center = draw.add(a.center, masks.sub(g.crop.center(), m));
            a.notify("{s}", .{if (cropping) "Position of the frame" else "Position in the frame"});
        },
        else => {},
    }
}

/// Moves and shapes the mask, by a share of the whole range of the control.
/// Directions are those on the screen, however the scan lies.
fn panelShape(a: *App, dial: color_panel.Dial, by: [2]f32) void {
    const d = a.doc.?;
    const i = panelMask(a) orelse return a.notify("Choose a mask first, to shape it", .{});
    const s = &d.edit.masks.items[i].shape;
    const m = d.edit.masks.items[i].anchor() orelse return a.notify("Only gradients and radial masks can be shaped", .{});
    if (!app_mod.hasHandles(s.*)) return a.notify("Only gradients and radial masks can be shaped", .{});
    a.bypassed = false;
    const crop = a.rectToScreen(a.shown(d).geometry.crop);
    const long = @max(crop.width(), crop.height());
    const on_screen = a.sourceToScreen(m);
    const across = masks.sub(a.sourceAt(.{ .x = on_screen.x + 1, .y = on_screen.y }), m);
    const down = masks.sub(a.sourceAt(.{ .x = on_screen.x, .y = on_screen.y + 1 }), m);
    const g = d.edit.geometry;
    const most = 2 * @max(g.src_w, g.src_h);
    const grow = 4; // doublings over the whole range
    switch (dial) {
        .left_ring => switch (s.*) {
            .radial => |*r| r.feather = std.math.clamp(r.feather + by[0], 0, 1),
            else => dials.resize(s, @exp2(by[0] * grow), most),
        },
        .right_ring => dials.resize(s, @exp2(by[0] * grow), most),
        .middle_ring => {
            // The scan may lie mirrored.
            const same: f32 = if (across.x * down.y - across.y * down.x < 0) -1 else 1;
            dials.rotate(s, by[0] * std.math.pi * same);
        },
        .middle_ball => {
            if (s.* != .radial) return a.notify("A gradient has no proportions", .{});
            dials.proportion(s, across, @exp2(by[0] * grow), @exp2(by[1] * grow), most);
        },
        .right_ball => {
            // Its middle stays on the picture, where it can be found.
            const to: Vec = .{ .x = std.math.clamp(on_screen.x + by[0] * long, crop.x0, crop.x1), .y = std.math.clamp(on_screen.y - by[1] * long, crop.y0, crop.y1) };
            dials.move(s, masks.sub(a.sourceAt(to), m));
        },
        else => return,
    }
    var name_buf: [80]u8 = undefined;
    const name = masks_tool.maskName(&d.edit.masks, i, &name_buf);
    // In percent of the longer side of the picture.
    const percent = 100 / @max(1, long * masks.length(across));
    switch (s.*) {
        .radial => |r| switch (dial) {
            .left_ring => a.notify("{s} · Feather {d:.0}%", .{ name, r.feather * 100 }),
            .middle_ring => {
                const end = a.sourceToScreen(draw.add(r.center, r.axis));
                const half = std.math.pi;
                // Half a turn looks the same.
                const angle = @mod(std.math.atan2(end.y - on_screen.y, end.x - on_screen.x) + half / 2.0, half) - half / 2.0;
                a.notify("{s} · Angle {d:.0}°", .{ name, std.math.radiansToDegrees(angle) + 0.0 });
            },
            .right_ball => a.notify("{s} · Position", .{name}),
            else => {
                const level = dials.isLevel(r, across);
                const axis = 2 * masks.length(r.axis) * percent;
                const other = 2 * r.other * percent;
                a.notify("{s} · Width {d:.0}%, height {d:.0}%", .{ name, if (level) axis else other, if (level) other else axis });
            },
        },
        .linear => |l| switch (dial) {
            .middle_ring => {
                const p = masks.sub(a.sourceToScreen(l.to), a.sourceToScreen(l.from));
                a.notify("{s} · Angle {d:.0}°", .{ name, std.math.radiansToDegrees(std.math.atan2(p.y, p.x)) + 0.0 });
            },
            .right_ball => a.notify("{s} · Position", .{name}),
            else => a.notify("{s} · Fades over {d:.0}%", .{ name, masks.length(masks.sub(l.to, l.from)) * percent }),
        },
        .brush, .found => {},
    }
}

/// Goes smoothly, and the grade follows in halves, as with the slider.
fn panelGrade(a: *App, mask: ?usize, share: f32) void {
    const e = &a.doc.?.edit;
    const which = @intFromBool(mask != null);
    const p = if (mask) |i| blk: {
        const own = &e.masks.items[i].grade.printing;
        // One that prints as the picture does starts from there.
        if (own.* == null) own.* = .{ .grade = e.tone.printing.grade };
        break :blk &own.*.?;
    } else &e.tone.printing;
    if (p.split) return;
    const drag = &a.grade_drag[which];
    if (tone.Printing.snap(drag.*) != p.grade) drag.* = p.grade;
    const all = tone.Printing.hardest - tone.Printing.softest;
    drag.* = std.math.clamp(drag.* + share * all, tone.Printing.softest, tone.Printing.hardest);
    p.grade = tone.Printing.snap(drag.*);
}

/// Names what was changed and its value in the status bar.
fn panelSays(a: *App, target: dials.Target) void {
    const e = &a.doc.?.edit;
    const mask = panelMask(a);
    var name_buf: [80]u8 = undefined;
    const of = if (mask) |i| masks_tool.maskName(&e.masks, i, &name_buf) else "";
    const dot = if (mask != null) " · " else "";
    var buf: [32]u8 = undefined;
    switch (target) {
        .film_base => |s| a.notify("{s} {s}", .{ s.name, ui_mod.formatValue(&buf, -s.value.*, s.limits) }),
        .slider => |s| a.notify("{s}{s}{s} {s}", .{ of, dot, s.name, ui_mod.formatValue(&buf, s.value.*, s.limits) }),
        .paper_grade => {
            const p = if (mask) |i| e.masks.items[i].grade.printing orelse return a.notify("{s}{s}Paper grade as picture", .{ of, dot }) else e.tone.printing;
            if (p.split) return a.notify("{s}{s}Split grade is on, which has no single paper grade", .{ of, dot });
            a.notify("{s}{s}Paper grade {s}", .{ of, dot, tone.Printing.name(p.grade, buf[0..8]) });
        },
        .wheel => |w| a.notify("{s}{s}{s}: red {d:.0}, green {d:.0}, blue {d:.0}", .{ of, dot, w.name, w.of.red * 100, w.of.green * 100, w.of.blue * 100 }),
        .toning_amount => |t| if (t.hasMidtones())
            a.notify("Toning: shadows {d:.0}, midtones {d:.0}, highlights {d:.0}", .{ t.shadows.amount * 100, t.midtones.amount * 100, t.highlights.amount * 100 })
        else
            a.notify("Toning: shadows {d:.0}, highlights {d:.0}", .{ t.shadows.amount * 100, t.highlights.amount * 100 }),
        .toning_hue => |t| if (t.hasMidtones())
            a.notify("Toning hue: shadows {d:.0}°, midtones {d:.0}°, highlights {d:.0}°", .{ t.shadows.hue, t.midtones.hue, t.highlights.hue })
        else
            a.notify("Toning hue: shadows {d:.0}°, highlights {d:.0}°", .{ t.shadows.hue, t.highlights.hue }),
        .tints => |t| switch (t.part) {
            .shadows, .midtones, .highlights => {
                const one = dials.tintOf(t.of, t.part);
                a.notify("Toning of the {s}: hue {d:.0}°, amount {d:.0}", .{ @tagName(t.part), one.hue, one.amount * 100 });
            },
            .both => a.notify("Toning: shadows {d:.0}° {d:.0}, highlights {d:.0}° {d:.0}", .{ t.of.shadows.hue, t.of.shadows.amount * 100, t.of.highlights.hue, t.of.highlights.amount * 100 }),
        },
        .nothing => |why| a.notify("{s}", .{why}),
    }
}

/// The sliders that are being turned on the panel, to light them up.
pub fn panelLit(a: *App) [4]ui_mod.Id {
    const t = a.panel_turn orelse return @splat(0);
    if (a.doc == null or t.mask != panelMask(a)) return @splat(0);
    const id = ui_mod.id;
    if (t.shift == .down) switch (t.dial) {
        .middle_ring => return .{ id("Straighten"), 0, 0, 0 },
        .right_ring => return .{ id("Punch in"), 0, 0, 0 },
        .middle_ball => return .{ id("Vertical"), id("Horizontal"), 0, 0 },
        else => {},
    };
    return switch (panelTarget(a, t.dial, t.shift)) {
        .film_base => |s| .{ id(s.name), 0, 0, 0 },
        .slider => |s| .{ id(s.name) +% s.limits.salt, 0, 0, 0 },
        .paper_grade => .{ id("Paper grade") +% @intFromBool(t.mask != null), 0, 0, 0 },
        .toning_amount => |x| .{ id("Shadow amount"), id("Highlight amount"), if (x.hasMidtones()) id("Midtone amount") else 0, 0 },
        .wheel => |w| blk: {
            var out: [4]ui_mod.Id = if (std.mem.eql(u8, w.name, "Lift"))
                .{ id("Lift red"), id("Lift green"), id("Lift blue"), 0 }
            else if (std.mem.eql(u8, w.name, "Gamma"))
                .{ id("Gamma red"), id("Gamma green"), id("Gamma blue"), 0 }
            else
                .{ id("Gain red"), id("Gain green"), id("Gain blue"), 0 };
            if (t.mask != null) for (out[0..3]) |*v| {
                v.* +%= dials.mask_salt;
            };
            break :blk out;
        },
        .toning_hue => .{ id("Shadow hue"), id("Highlight hue"), id("Midtone hue"), 0 },
        .tints => |x| switch (x.part) {
            .shadows => .{ id("Shadow hue"), id("Shadow amount"), 0, 0 },
            .midtones => .{ id("Midtone hue"), id("Midtone amount"), 0, 0 },
            .highlights => .{ id("Highlight hue"), id("Highlight amount"), 0, 0 },
            .both => .{ id("Shadow hue"), id("Shadow amount"), id("Highlight hue"), id("Highlight amount") },
        },
        .nothing => @splat(0),
    };
}

/// Sees to a redraw once the turn may have come to rest.
fn waitForRest(a: *App, t: *PanelTurn) void {
    const now = a.milliseconds();
    if (now < t.look) return;
    const left = t.last + PanelTurn.rest - now;
    t.look = now + left;
    c.fc_request_redraw_in(@as(f64, @floatFromInt(left)) / 1000 + 0.01);
}

/// On each redraw.
pub fn followPanelTurn(a: *App) void {
    const t = if (a.panel_turn) |*t| t else return;
    if (a.milliseconds() - t.last >= PanelTurn.rest) a.endPanelTurn() else waitForRest(a, t);
}

/// What was turned becomes a step to undo.
pub fn endPanelTurn(a: *App) void {
    if (a.panel_turn != null) a.commit();
}
