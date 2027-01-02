//! The picture before editing, and comparing both side by side.
const std = @import("std");
const c = @import("c");
const tone = @import("../pipeline/tone/tone.zig");
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("../ui/ui.zig");
const document = @import("../document/document.zig");
const Edit = @import("../document/edits/edit.zig").Edit;
const settings = @import("../document/settings.zig");
const fwg = @import("../core/color_science/fwg.zig");
const color = @import("../pipeline/color/color.zig");
const Table = @import("../resources/camera_profile/table.zig").Table;
const Curves = @import("../pipeline/color/curves.zig").Curves;
const Finish = @import("../pipeline/color/finish.zig").Finish;
const App = @import("app.zig").App;
const Document = document.Document;
const rect = ui_mod.rect;
const inset = ui_mod.inset;
const grey = ui_mod.grey;
const Rect = geo.Rect;

/// Drawn over the picture to read its tones by. The numbers are the shader's.
pub const Marks = enum(u8) { none = 0, clipping = 1, zones = 2 };

/// Puts the split where it is in the window, in a picture drawn as by `picture`.
pub fn moveSplit(a: *const App, image: *c.FcImageView, k: f32, tx: f32) void {
    const r = a.splitArea() orelse return;
    const v = a.viewer();
    const x = std.math.lerp(v.x0, v.x1, a.splitIn(r));
    image.split = (a.center.x + (x - v.center().x) * a.scale / a.zoom - tx) / k;
}

/// Whether "before" differs in more than tone.
/// `finishedLook` before editing, for the left of the split.
fn refreshBeforeColors(a: *App, d: *Document) void {
    // Beside a print it is the edited picture.
    if (a.compare or a.printed() != null) return;
    const s = if (d.colors) |*s| s else return;
    const held = s.held orelse return;
    var bare_scan = held;
    bare_scan.noise = .{};
    if (s.repairs.made.items.len == 0 and held.noise.isNone()) {
        if (a.shown_before_scan != null) _ = c.fc_upload_before_colors(null, null, null, 0, 0);
        a.shown_before_scan = null;
    } else if (!std.meta.eql(a.shown_before_scan, @as(?color.Scan, bare_scan))) {
        a.shown_before_scan = null;
        const gpa = std.heap.page_allocator;
        const n = s.planes[0].len;
        const all = gpa.alloc(f16, 3 * n) catch return a.notify("Not enough memory to show all of before", .{});
        defer gpa.free(all);
        const bare: color.Planes = .{ all[0..n], all[n..][0..n], all[2 * n ..] };
        if (held.noise.isNone()) {
            s.repairs.without(.{ s.planes[0], s.planes[1], s.planes[2] }, d.source.info.width, bare);
        } else {
            var then = d.edit;
            then.source.wb_r = held.wb[0];
            then.source.wb_b = held.wb[1];
            d.scanWithout(&then, &.{}, bare);
        }
        if (c.fc_upload_before_colors(bare[0].ptr, bare[1].ptr, bare[2].ptr, d.source.info.width, d.source.info.height)) a.shown_before_scan = bare_scan;
    }
    const now = a.unhidden(d);
    const b = settings.before(&now, d.origin());
    const want: BeforeFinish = .{ .key = .of(&b), .held = held.wb, .gamut = a.screen_colors, .measured = a.measured_colors };
    if (std.meta.eql(a.shown_before_finish, @as(?BeforeFinish, want))) return;
    a.shown_before_finish = null;
    var finish = Finish.from(&d.source, &b, held.wb);
    finish.hdr_stops = -1; // no HDR, nor dimmed shadows
    finish.gamut = a.screen_colors;
    finish.measured = a.measured_colors;
    const failed = "Not enough memory to show before";
    const curves = a.gpa.create(Curves) catch return a.notify(failed, .{});
    defer a.gpa.destroy(curves);
    curves.bakeOne(&finish, 0);
    const table: ?[]f32 = if (finish.look) |t| t.forShader(a.gpa) catch return a.notify(failed, .{}) else null;
    defer if (table) |t| a.gpa.free(t);
    const values: []const f32 = table orelse &Table.none;
    c.fc_upload_before_finish(&finish.forShader(1, .window), &finish.forShader(1, .video), &finish.forShader(1, .hdr_video), @ptrCast(curves), Curves.floats, values.ptr, values.len);
    a.shown_before_finish = want;
}

pub const BeforeFinish = struct { key: color.Key, held: [2]f32, gamut: fwg.Gamut, measured: fwg.Gamut };

pub fn forgetBeforeColors(a: *App) void {
    if (a.shown_before_finish != null) c.fc_upload_before_finish(null, null, null, null, 0, null, 0);
    if (a.shown_before_scan != null) _ = c.fc_upload_before_colors(null, null, null, 0, 0);
    a.shown_before_finish = null;
    a.shown_before_scan = null;
}

/// Whether what is left of the split has pixels of its own on the GPU.
pub fn beforeIsOwn(a: *const App, look: *const Edit) bool {
    if (App.inColor(a.doc.?)) return a.shown_before_scan != null;
    return a.shown_before != null and ownBefore(a, look);
}

fn ownBefore(a: *const App, look: *const Edit) bool {
    return !std.meta.eql(settings.before(look, a.doc.?.origin()).rendered(), look.rendered());
}

/// Have the GPU hold the picture before editing as well, while it is wanted.
pub fn refreshBefore(a: *App, d: *Document, look: *const Edit) void {
    if (App.inColor(d) and a.split) refreshBeforeColors(a, d) else a.forgetBeforeColors();
    if (!a.split or App.inColor(d)) {
        if (a.shown_before != null) _ = c.fc_upload_before(null, 0, 0);
        a.shown_before = null;
        return;
    }
    const b = settings.before(look, d.origin());
    if (a.before_tone == null or !std.meta.eql(a.before_tone.?, b.tone)) {
        a.before_curve.bake(b.tone, .{}, .{}, &.{});
        c.fc_upload_before_curve(&a.before_curve.tables[0].data, tone.Lut.size);
        a.before_tone = b.tone;
    }
    const want = b.rendered();
    if (!ownBefore(a, look) or a.shown_before != null and std.meta.eql(a.shown_before.?, want)) return;
    a.shown_before = null;
    const gpa = std.heap.page_allocator;
    const pixels = gpa.alloc(f16, d.pixels.len) catch return a.notify("Not enough memory to show all of before", .{});
    defer gpa.free(pixels);
    d.develop(want, pixels);
    if (c.fc_upload_before(pixels.ptr, d.source.info.width, d.source.info.height)) a.shown_before = want;
}

/// The part of the picture that can be seen, if it is split.
pub fn splitArea(a: *const App) ?Rect {
    if (!a.split or a.compare or a.tool == .crop or a.inGrid()) return null;
    const r = a.rectToScreen(a.shown(a.doc orelse return null).geometry.crop);
    const v = a.viewer();
    const out: Rect = .{ .x0 = @max(r.x0, v.x0), .y0 = @max(r.y0, v.y0), .x1 = @min(r.x1, v.x1), .y1 = @min(r.y1, v.y1) };
    return if (out.x0 < out.x1 and out.y0 < out.y1) out else null;
}

/// What is marked in the open picture. Zones are only for monochrome, where
/// they are back with the next picture.
pub fn marked(a: *const App) Marks {
    if (a.marks == .zones) if (a.doc) |d| if (App.inColor(d)) return .none;
    return a.marks;
}

/// The color of the paper, if the picture is shown on one now.
pub fn printed(a: *const App) ?[3]f32 {
    if (!a.proofing or a.compare or a.tool == .crop or a.inGrid()) return null;
    if (a.doc) |d| if (App.inColor(d)) return if (a.color_proof) |t| t.paper else null;
    return if (a.proof_table) |*t| t.paper else null;
}

/// Where the split is, kept on the picture.
pub fn splitIn(a: *const App, r: Rect) f32 {
    const v = a.viewer();
    return std.math.clamp(a.split_at, (r.x0 - v.x0) / v.width(), (r.x1 - v.x0) / v.width());
}

/// The line between before and after. Comes before the tools, which would
/// take the mouse otherwise.
pub fn splitHandle(a: *App) void {
    const r = a.splitArea() orelse return;
    const u = &a.ui;
    const v = a.viewer();
    const who = ui_mod.id("split");
    var x = std.math.lerp(v.x0, v.x1, a.splitIn(r));
    const y = (r.y0 + r.y1) / 2;
    // Painting needs to get past the line, so leave it only the knob.
    const knob = rect(x - 13, y - 13, 26, 26);
    const line: Rect = .{ .x0 = x - 5, .y0 = r.y0, .x1 = x + 5, .y1 = r.y1 };
    if (!a.space and (u.grab(knob, who) or a.tool == .view and u.grab(line, who))) a.split_offset = x - u.mouse.x;
    if (u.active == who) {
        a.split_at = (u.mouse.x + a.split_offset - v.x0) / v.width();
        a.split_at = a.splitIn(r);
        x = std.math.lerp(v.x0, v.x1, a.split_at);
    }
}

pub fn drawSplit(a: *App) void {
    const r = a.splitArea() orelse return;
    const u = &a.ui;
    const v = a.viewer();
    const who = ui_mod.id("split");
    const x = std.math.lerp(v.x0, v.x1, a.splitIn(r));
    const y = (r.y0 + r.y1) / 2;
    const knob = rect(x - 13, y - 13, 26, 26);
    const line: Rect = .{ .x0 = x - 5, .y0 = r.y0, .x1 = x + 5, .y1 = r.y1 };
    if (!a.space and (u.hot(knob, who) or a.tool == .view and u.hot(line, who) or u.active == who)) u.cursor = c.FC_CURSOR_EW;
    u.box(rect(x - 1.5, r.y0, 3, r.height()), .{ 0, 0, 0, 0.35 }, 0);
    u.box(rect(x - 0.5, r.y0, 1, r.height()), grey(0.95), 0);
    u.box(inset(knob, -1), .{ 0, 0, 0, 0.35 }, 14);
    u.box(knob, grey(0.95), 13);
    for ([_]f32{ -1, 1 }) |side| {
        u.line(.{ .x = x + side * 4, .y = y - 4 }, .{ .x = x + side * 8, .y = y }, grey(0.1), 1.5);
        u.line(.{ .x = x + side * 8, .y = y }, .{ .x = x + side * 4, .y = y + 4 }, grey(0.1), 1.5);
    }
    const names: [2][]const u8 = if (a.printed() != null) .{ "Edited", "Printed" } else .{ "Before", "After" };
    for (names, 0..) |name, i| {
        const w = u.textWidth(.body, name) + 16;
        const chip = rect(if (i == 0) r.x0 + 10 else r.x1 - 10 - w, r.y0 + 10, w, 20);
        if (if (i == 0) chip.x1 > x - 4 else chip.x0 < x + 4) continue;
        u.box(chip, .{ 0, 0, 0, 0.55 }, 10);
        u.label(chip, name, .body, grey(0.95), .center);
    }
}
