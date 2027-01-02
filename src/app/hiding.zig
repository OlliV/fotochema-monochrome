//! Hiding tools, masks and looks with the eyes, and what is then seen.
const std = @import("std");
const smart = @import("../pipeline/smart_looks/looks.zig");
const tone = @import("../pipeline/tone/tone.zig");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("../ui/ui.zig");
const document = @import("../document/document.zig");
const Edit = @import("../document/edits/edit.zig").Edit;
const bypass = @import("../document/bypass.zig");
const settings = @import("../document/settings.zig");
const tips = @import("../ui/tips.zig");
const hdr = @import("../pipeline/tone/hdr.zig");
const color = @import("../pipeline/color/color.zig");
const App = @import("app.zig").App;
const Eye = @import("app.zig").Eye;
const Document = document.Document;
const Section = settings.Section;
const theme = ui_mod.theme;
const rect = ui_mod.rect;
const Rect = geo.Rect;
const Vec = geo.Vec;

/// Milliseconds after which letting go of an eye undoes the press.
const long_press = 300;

/// While comparing, show the scan as it came from the camera.
pub fn visibleTone(a: *const App, look: *const Edit) tone.Params {
    const p = look.tone;
    if (App.inColor(a.doc.?)) return p;
    return if (a.compare) .{ .invert = false, .base = p.base, .toe = 0, .shoulder = 0 } else p;
}

/// The edit as it is on the screen, without the tools that are hidden, or
/// that the mode doesn't have. In color, tones are finished before this.
pub fn shown(a: *const App, d: *const Document) Edit {
    const e = a.unhidden(d);
    return if (App.inColor(d)) color.plain(e) else e;
}

/// With what color shows of it, which `shown` leaves out.
pub fn shownHdr(a: *const App, d: *const Document) hdr.Settings {
    return if (App.suits(d, .hdr)) a.unhidden(d).hdr else .{};
}

pub fn unhidden(a: *const App, d: *const Document) Edit {
    if (a.page != .edit) return d.edit.drawn();
    if (a.bypassed) return settings.before(&d.edit, d.origin());
    var e = bypass.without(d.edit, d.origin(), a.hidden);
    bypass.withoutMasks(&e.masks, a.hidden_masks);
    bypass.withoutTools(&e.masks, &a.hidden_mask_tools);
    for (smart.Look.all) |l| if (a.hidden_looks.contains(l)) e.smart.remove(l);
    return e.drawn();
}

pub fn showAll(a: *App) void {
    a.bypassed = false;
    a.hidden = .empty;
    a.hidden_masks = .empty;
    a.hidden_looks = .empty;
    a.hidden_mask_tools = .initFill(.empty);
    a.held_eye = null;
    a.seen_edit = null;
}

pub fn hide(a: *App, s: Section, on: bool) void {
    if (a.hidden.contains(s) == on) return;
    const d = a.doc orelse return;
    // Cropping can't go on while the crop is out of sight.
    if (s == .frame and on and a.tool == .crop) a.setTool(.view);
    const at = a.shown(d).geometry.toSource(a.center);
    a.hidden.setPresent(s, on);
    // Straightening turns the frame, so find the same spot again.
    if (s == .frame or s == .perspective) a.center = a.shown(d).geometry.toFrame(at);
}

pub fn hiddenInMasks(a: *const App) usize {
    var n: usize = 0;
    for (a.hidden_mask_tools.values) |set| n += set.count();
    return n;
}

pub fn isHidden(a: *const App, eye: Eye) bool {
    return switch (eye) {
        .section => |s| a.hidden.contains(s),
        .mask => |i| a.hidden_masks.isSet(i),
        .mask_tool => |k| a.hidden_mask_tools.get(k.tool).isSet(k.mask),
        .look => |l| a.hidden_looks.contains(l),
    };
}

pub fn setHidden(a: *App, eye: Eye, on: bool) void {
    switch (eye) {
        .section => |s| a.hide(s, on),
        .mask => |i| a.hidden_masks.setValue(i, on),
        .mask_tool => |k| a.hidden_mask_tools.getPtr(k.tool).setValue(k.mask, on),
        .look => |l| a.hidden_looks.setPresent(l, on),
    }
}

pub fn milliseconds(a: *const App) i64 {
    return std.Io.Timestamp.now(a.io, .awake).toMilliseconds();
}

/// A click on an eye stays. After a longer press all is as it was.
pub fn releaseEye(a: *App) void {
    const e = a.held_eye orelse return;
    if (a.ui.down and !a.ui.in.released) return;
    a.held_eye = null;
    if (!a.ui.in.released or a.event_at - e.since > long_press) a.setHidden(e.of, e.was_hidden);
}

/// Click to leave a tool or mask out of the picture, or hold to do so for a moment.
pub fn eyeButton(a: *App, r: Rect, eye: Eye, behind: ui_mod.Color) void {
    const u = &a.ui;
    const who = switch (eye) {
        .section => |s| ui_mod.id("eye") +% @as(u64, @backingInt(s)),
        .mask => |i| ui_mod.id("mask eye") +% i,
        .mask_tool => |k| ui_mod.id("mask tool eye") +% @backingInt(k.tool),
        .look => |l| ui_mod.id("look eye") +% @backingInt(l),
    };
    u.tell(r, tips.eye, "");
    u.note(.{ .kind = .button, .name = "Eye", .at = r, .on = !a.isHidden(eye) });
    if (u.grab(r, who)) {
        const was = a.isHidden(eye);
        a.setHidden(eye, !was);
        a.held_eye = .{ .of = eye, .was_hidden = was, .since = a.event_at };
    }
    const off = a.isHidden(eye);
    const ink = if (u.hot(r, who)) theme.text else if (off) theme.faint else theme.dim;
    const m = r.center();
    const half = 6.5;
    const steps = 8;
    var last: Vec = .{ .x = m.x - half, .y = 0 };
    for (1..steps + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / steps * 2 - 1;
        const next: Vec = .{ .x = m.x + half * t, .y = 4 * (1 - t * t) };
        for ([_]f32{ -1, 1 }) |side| u.line(.{ .x = last.x, .y = m.y + side * last.y }, .{ .x = next.x, .y = m.y + side * next.y }, ink, 1.2);
        last = next;
    }
    u.box(rect(m.x - 1.75, m.y - 1.75, 3.5, 3.5), ink, 1.75);
    if (off) {
        u.line(.{ .x = m.x - 5, .y = m.y + 5.5 }, .{ .x = m.x + 5, .y = m.y - 5.5 }, behind, 4);
        u.line(.{ .x = m.x - 5, .y = m.y + 5.5 }, .{ .x = m.x + 5, .y = m.y - 5.5 }, ink, 1.2);
    }
}
