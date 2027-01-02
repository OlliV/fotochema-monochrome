//! *Heal*: the brushes, the repairs on the picture, and going through what was found.
const std = @import("std");
const c = @import("c");
const models = @import("../../platform/models.zig");
const inpaint = @import("../../pipeline/repair/inpaint.zig");
const geo = @import("../../core/geometry/geometry.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const heal = @import("../../pipeline/repair/heal.zig");
const patching = @import("../../pipeline/repair/patch.zig");
const dust = @import("../../pipeline/repair/dust.zig");
const modes = @import("../../document/modes.zig");
const App = @import("../../app/app.zig").App;
const draw = @import("../drawing.zig");
const Column = @import("../column.zig").Column;
const Document = document.Document;
const theme = ui_mod.theme;
const inset = ui_mod.inset;
const Rect = geo.Rect;
const Vec = geo.Vec;
const heal_usual = 4.6;
const heal_min = 1.6;
const heal_max = 9.25;
const drying_usual = 5.8;
const spill_usual = 6.6;
const ai_usual = 6.6;

pub const edge_usual = 6;
/// Cloth may fill much of the picture.
pub const moire_usual: f32 = 8;
pub const moire_max: f32 = 11;

pub const dust_usual = 75;

fn healRadius(a: *const App) f32 {
    return @exp2(switch (a.healing) {
        .drying => a.drying_size,
        .spill => a.spill_size,
        .edge => a.edge_size,
        .moire => a.moire_size,
        else => if (a.healsWithAi()) a.ai_size else a.heal_size,
    });
}

pub fn healSize(a: *App) *f32 {
    return switch (a.healing) {
        .drying => &a.drying_size,
        .spill => &a.spill_size,
        .edge => &a.edge_size,
        .moire => &a.moire_size,
        else => if (a.healsWithAi()) &a.ai_size else &a.heal_size,
    };
}

/// Whether there is a search for what is being repaired.
pub fn canFind(a: *const App) bool {
    return !a.healing.isPatch() and a.healing != .moire and !a.healsWithAi();
}

pub fn setHealing(a: *App, kind: heal.Spot.Kind) void {
    // Both kinds of spills are looked for together.
    const same = a.healing.isSpill() and kind.isSpill();
    a.healing = kind;
    a.heal_ai = false;
    a.selectHeal(null);
    if (!same) a.forgetDust();
}

pub fn selectedHeal(a: *const App) ?usize {
    const i = a.healed orelse return null;
    const d = a.doc orelse return null;
    return if (i < d.edit.heal.len) i else null;
}

/// The selected repair if it copies film from elsewhere.
pub fn selectedCopy(a: *const App) ?usize {
    const i = a.selectedHeal() orelse return null;
    const s = &a.doc.?.edit.heal[i];
    return if (s.kind == .film and !fillsWithAi(a, s)) i else null;
}

/// Whether a repair shows what AI made, and not a copy.
fn fillsWithAi(a: *const App, s: *const heal.Spot) bool {
    return s.isAi() and App.inColor(a.doc.?) and inpaint.works(s.model.slice());
}

/// Whether the brush is the one that fills with AI.
pub fn healsWithAi(a: *const App) bool {
    const d = a.doc orelse return false;
    return a.heal_ai and a.healing == .film and d.edit.medium == .color_digital;
}

fn setHealAi(a: *App) void {
    a.setHealing(.film);
    a.heal_ai = true;
    a.forgetDust();
}

/// The next thing to repair, around and around. AI is the last.
pub fn nextHealing(a: *App, d: *const Document) void {
    const next = modes.of(d.edit.medium).repairAfter(a.healing);
    if (next == .film and d.edit.medium == .color_digital and !a.healsWithAi()) return setHealAi(a);
    a.setHealing(if (a.healsWithAi()) .film else next);
}

/// Which model the repairs were made with, and what to do if it isn't there.
fn healModels(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const list = d.edit.heal;
    const newest = models.newest(.heal);
    var missing: ?usize = null;
    var unknown = false;
    var older = false;
    var any = false;
    for (list) |*s| if (s.isAi()) {
        any = true;
        const i = models.known(.heal, s.model.slice()) orelse {
            unknown = true;
            continue;
        };
        if (!inpaint.works(s.model.slice())) missing = i;
        older = older or i != newest;
    };
    var buf: [128]u8 = undefined;
    // Before there are any, for the brush.
    const wanted = missing == null and a.healsWithAi() and !models.ready[newest];
    if (wanted) missing = newest;
    if (!any and !wanted) return;
    if (unknown) u.label(col.row(20), "Copied: the AI model is too new for this app", .body, theme.dim, .left);
    if (missing) |i| {
        const name = models.about(i).name;
        const state = c.fc_model_state(@intCast(i));
        if (state.loading) {
            u.label(col.row(20), std.fmt.bufPrint(&buf, "Downloading {s}… {d:.0}%", .{ name, 100 * state.share }) catch "", .body, theme.dim, .left);
        } else if (models.ready[i]) {
            u.label(col.row(20), std.fmt.bufPrint(&buf, "Copied, as this failed: {s}", .{name}) catch "", .body, theme.dim, .left);
        } else {
            u.label(col.row(20), std.fmt.bufPrint(&buf, "{s}{s}", .{ if (wanted) "Needs the AI model " else "Copied, without the AI model ", name }) catch "", .body, theme.dim, .left);
            if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Download {s}", .{name}) catch "", .{})) c.fc_model_download(@intCast(i));
        }
    }
    if (older and models.ready[newest]) {
        if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Change all to {s}", .{models.about(newest).name}) catch "", .{}))
            d.changeHealModels(models.nameOf(newest)) catch a.notify("Not enough memory", .{});
    }
}

pub fn selectHeal(a: *App, i: ?usize) void {
    a.healed = i;
    a.moire_ahead = null;
    a.heal_tries = 0;
    a.heal_side = null;
}

pub fn removeHeal(a: *App) void {
    const i = a.selectedHeal() orelse return;
    a.doc.?.removeHeal(i) catch return a.notify("Not enough memory", .{});
    a.selectHeal(null);
}

/// Repair the selected place with other film than so far.
pub fn healAgain(a: *App) void {
    const i = a.selectedCopy() orelse return;
    const d = a.doc.?;
    if (a.heal_tries == a.heal_tried.len) a.heal_tries = 0;
    a.heal_tried[a.heal_tries] = d.edit.heal[i].from;
    a.heal_tries += 1;
    const found = d.otherSource(i, a.heal_tried[0..a.heal_tries]) catch null;
    // Out of ideas: start over with the best one.
    if (found == null) a.heal_tries = 0;
    const from = found orelse (d.otherSource(i, &.{}) catch null) orelse return;
    d.setHealSource(i, from) catch a.notify("Not enough memory", .{});
}

/// Whether a mark is clear enough and in the part of the scan that is used.
pub fn showsDust(a: *App, s: dust.Speck) bool {
    const least = 8 * std.math.pow(f32, dust.least_score / 8.0, a.healSense().* / 100);
    if (s.score < least) return false;
    const g = &a.doc.?.edit.geometry;
    if (a.healing != .film) {
        // Beyond the frame are the edges of the film, which look much the same.
        var inside: usize = 0;
        const xy = s.spots[0].points.xy;
        for (xy) |p| inside += @intFromBool(g.crop.contains(g.toFrame(masks.vec(p))));
        return 2 * inside > xy.len;
    }
    // A scratch may well go on beyond the frame.
    for (s.spots) |q| for (q.points.xy) |p| if (g.crop.contains(g.toFrame(masks.vec(p)))) return true;
    return false;
}

/// How many would be repaired.
fn countDust(a: *App) usize {
    const f = a.foundDust() orelse return 0;
    var n: usize = 0;
    for (f.specks, f.left) |s, left| n += @intFromBool(!left and a.showsDust(s));
    return n;
}

/// The mark at a position in the scan. Of several, the smallest, as the others can be
/// reached beside it.
fn dustAt(a: *App, p: Vec) ?usize {
    const f = a.foundDust() orelse return null;
    var best: ?usize = null;
    var least = std.math.inf(f32);
    for (f.specks, 0..) |s, i| {
        if (!a.showsDust(s)) continue;
        for (s.spots) |q| if (q.radius < least and q.distance(p, false) <= healReach(a, q)) {
            best = i;
            least = q.radius;
        };
    }
    return best;
}

/// The repair at a position in the scan. The last one made is on top.
fn healAt(a: *const App, p: Vec) ?usize {
    const list = a.doc.?.edit.heal;
    var i = list.len;
    while (i > 0) {
        i -= 1;
        const off = list[i].distance(p, false) - healReach(a, list[i]);
        // Broad ones are selected by their outline, so that there can be others in them.
        if (if (list[i].kind.isBroad()) @abs(off) <= 6 * a.scale / a.zoom else off <= 0) return i;
    }
    return null;
}

/// Small repairs are drawn larger, so that they can be found and clicked.
fn healReach(a: *const App, s: heal.Spot) f32 {
    return @max(s.radius, 4 * a.scale / a.zoom);
}

fn tellPatch(a: *App, found: std.meta.Tag(patching.Found)) void {
    switch (found) {
        .patch => {},
        .none => a.notify("No edge of a patch stands out there; draw the outline closer to it", .{}),
        .too_strong => a.notify("Too strong to even out, there is hardly a picture left under it; cover it with Dust", .{}),
    }
}

/// From a side that was drawn to where the mouse is, or as wide as it is long.
fn drawnBox(a: *App, side: [2]Vec, at: Vec) patching.Box {
    var box: patching.Box = .through(side[0], side[1], at);
    if (a.ui.in.shift) {
        const d = masks.sub(side[1], side[0]);
        const left = masks.dot(masks.sub(at, side[0]), .{ .x = -d.y, .y = d.x }) >= 0;
        box = .through(side[0], side[1], draw.add(side[0], if (left) Vec{ .x = -d.y, .y = d.x } else Vec{ .x = d.y, .y = -d.x }));
    }
    return box;
}

pub fn healPane(a: *App, v: Rect, who: ui_mod.Id) void {
    const u = &a.ui;
    const d = a.doc.?;
    const over = u.hot(v, who);
    const at = a.sourceAt(u.mouse);
    const on_source = if (a.selectedCopy()) |i| d.edit.heal[i].distance(at, true) <= healReach(a, d.edit.heal[i]) else false;
    const mark = dustAt(a, at);
    const on_spot = mark != null or (a.heal_outlines and healAt(a, at) != null);
    if (over) u.cursor = if (a.heal_drag == .source) c.FC_CURSOR_GRAB else if (a.heal_drag == .none and (on_source or on_spot)) c.FC_CURSOR_HAND else c.FC_CURSOR_CROSSHAIR;

    if (u.grab(v, who)) {
        a.drag_mouse = u.mouse;
        if (on_source) {
            a.heal_drag = .source;
            a.heal_start = d.edit.heal[a.healed.?].from;
        } else if (a.healing.isPatch()) {
            a.heal_drag = if (a.healing == .patch) .disc else .side;
        } else {
            a.heal_drag = .paint;
            a.stroke.clearRetainingCapacity();
            a.stroke_levels.clearRetainingCapacity();
            a.strokeTo(u.mouse, healRadius(a) * 0.25);
        }
    } else if (u.active == who and (u.in.delta.x != 0 or u.in.delta.y != 0)) switch (a.heal_drag) {
        .none, .disc, .side => {},
        .paint => a.strokeTo(u.mouse, healRadius(a) * 0.25),
        .source => if (a.selectedHeal()) |i| {
            const by = masks.sub(at, a.sourceAt(a.drag_mouse));
            var from = a.heal_start;
            // Even, as in heal.findSource.
            inline for (.{ by.x, by.y }, 0..) |b, k| from[k] = 2 * @divFloor(from[k] + @as(i32, @intFromFloat(@round(std.math.clamp(b, -1e5, 1e5)))), 2);
            d.setHealSource(i, from) catch {};
        },
    };
    if (u.active == who and u.in.released) {
        if (a.heal_drag == .disc) {
            const middle = a.sourceAt(a.drag_mouse);
            if (masks.length(masks.sub(u.mouse, a.drag_mouse)) < 3) {
                const hit = if (a.heal_outlines) healAt(a, at) else null;
                if (hit) |i| a.selectHeal(if (a.healed == i) null else i) else a.notify("Drag from the middle of the patch to its edge", .{});
            } else {
                a.selectHeal(null);
                tellPatch(a, d.addPatch(middle, masks.length(masks.sub(at, middle))) catch .none);
            }
        } else if (a.heal_drag == .side) {
            if (a.heal_side) |side| {
                const box = drawnBox(a, side, at);
                if (2 * box.half[1] * a.zoom / a.scale < 4) {
                    a.notify("Move to the opposite side of the patch first", .{});
                } else {
                    a.selectHeal(null);
                    // Drawn to within a few points on the screen, so it helps to zoom in.
                    tellPatch(a, d.addBox(box, 10 * a.scale / a.zoom) catch .none);
                }
            } else if (masks.length(masks.sub(u.mouse, a.drag_mouse)) < 3) {
                const hit = if (a.heal_outlines) healAt(a, at) else null;
                if (hit) |i| a.selectHeal(if (a.healed == i) null else i) else a.notify("Drag along one side of the patch", .{});
            } else {
                a.selectHeal(null);
                a.heal_side = .{ a.sourceAt(a.drag_mouse), at };
            }
        } else if (a.heal_drag == .paint) {
            const still = masks.length(masks.sub(u.mouse, a.drag_mouse)) < 3;
            if (still and a.stroke.items.len > 1) a.stroke.shrinkRetainingCapacity(1);
            const hit = if (still and a.heal_outlines) healAt(a, at) else null;
            if (still and mark != null) {
                const left = &a.dust.?.left[mark.?];
                left.* = !left.*;
            } else if (hit) |i| a.selectHeal(if (a.healed == i) null else i) else if (a.stroke.items.len > 0) {
                const p = masks.vec(a.stroke.items[0]);
                const g = &d.edit.geometry;
                a.selectHeal(null);
                if (p.x >= 0 and p.y >= 0 and p.x < g.src_w and p.y < g.src_h) {
                    if (a.healing == .drying) {
                        const found = d.addDrying(healRadius(a), a.stroke.items) catch false;
                        if (!found) a.notify("Nothing stands out there; keep the mark well inside the brush, and paint along more of a line", .{});
                    } else if (a.healing == .spill) {
                        const found = d.addSpill(healRadius(a), a.stroke.items) catch false;
                        if (!found) a.notify("No spill stands out there; keep all of it inside the brush, with some film around it", .{});
                    } else if (a.healing == .edge) {
                        const found = d.addEdge(healRadius(a), a.stroke.items) catch false;
                        if (!found) a.notify("No edge stands out there; paint along more of it, and keep it well inside the brush", .{});
                    } else if (a.healing == .moire) {
                        // Selected, as its amount is likely the next thing to change.
                        if (d.addMoire(healRadius(a), a.stroke.items, a.moire_amount)) a.selectHeal(d.edit.heal.len - 1) else |_| a.notify("Not enough memory", .{});
                    } else if (a.healModel()) |model| {
                        const found = d.addHeal(healRadius(a), a.stroke.items, model) catch false;
                        if (!found) a.notify("No film nearby to repair this with; try a smaller brush", .{});
                    } else a.notify("Download the AI model first, under Heal", .{});
                }
            }
        }
        a.heal_drag = .none;
    }

    if (a.heal_drag == .disc) {
        const r = masks.length(masks.sub(u.mouse, a.drag_mouse));
        if (r >= 3) draw.circle(u, a.drag_mouse, r, 0.9);
    }
    if (a.heal_side) |side| {
        const q = drawnBox(a, side, at).corners();
        for (q, 0..) |p, i| draw.outline(u, a.sourceToScreen(p), a.sourceToScreen(q[(i + 1) % 4]), 0.9, draw.pale);
    } else if (a.heal_drag == .side) draw.outline(u, a.drag_mouse, u.mouse, 0.9, draw.pale);
    if (a.heal_drag == .paint) {
        const width = @max(2, 2 * healRadius(a) * a.zoom / a.scale);
        for (a.stroke.items, 0..) |q, i| u.line(a.sourceToScreen(masks.vec(a.stroke.items[i -| 1])), a.sourceToScreen(masks.vec(q)), .{ 1, 1, 1, 0.35 }, width);
    }
    if (a.heal_outlines) for (d.edit.heal, 0..) |s, i| {
        if (a.healed != i) drawHeal(a, s, false, 0.55, draw.pale);
    };
    if (a.foundDust()) |f| for (f.specks, f.left) |s, left| if (a.showsDust(s)) {
        for (s.spots) |q| drawHeal(a, q, left, if (left) 0.4 else 1, if (left) draw.pale else theme.accent);
    };
    if (a.selectedHeal()) |i| {
        const s = d.edit.heal[i];
        drawHeal(a, s, false, 1, draw.pale);
        const copied = a.selectedCopy() != null;
        if (copied) drawHeal(a, s, true, 0.8, draw.pale);
        if (copied and s.points.xy.len > 0) {
            const p = masks.vec(s.points.xy[0]);
            const from = a.sourceToScreen(draw.add(p, masks.vec(s.from)));
            const to = a.sourceToScreen(p);
            const gap = masks.sub(to, from);
            const r = healReach(a, s) * a.zoom / a.scale;
            const len = masks.length(gap);
            if (len > 2 * r) draw.outline(u, draw.add(from, draw.scaled(gap, r / len)), masks.sub(to, draw.scaled(gap, r / len)), 0.5, draw.pale);
        }
    }
    if (over and !a.healing.isPatch() and a.heal_drag != .source and !(a.heal_drag == .none and (on_source or on_spot))) draw.circle(u, u.mouse, @max(2, healRadius(a) * a.zoom / a.scale), 0.9);
}

/// The outline of a repair or, dashed, of what it is made with.
fn drawHeal(a: *App, s: heal.Spot, source: bool, strength: f32, ink: ui_mod.Color) void {
    const u = &a.ui;
    const xy = s.points.xy;
    if (xy.len == 0) return;
    const by: Vec = if (source) masks.vec(s.from) else .{ .x = 0, .y = 0 };
    const r = healReach(a, s) * a.zoom / a.scale;
    var last = a.sourceToScreen(draw.add(masks.vec(xy[0]), by));
    const end = a.sourceToScreen(draw.add(masks.vec(xy[xy.len - 1]), by));
    // Nothing to draw for those far out of sight.
    const v = inset(u.clip, -r - 2);
    if (s.kind.isPatch()) {
        last = end;
        for (patching.outline(s)) |q| {
            const p = a.sourceToScreen(masks.vec(q));
            draw.outline(u, last, p, strength, ink);
            last = p;
        }
        return;
    }
    if (xy.len == 1 and !v.contains(last)) return;
    if (xy.len == 1) return draw.arc(u, last, r, 0, std.math.tau, source, strength, ink);
    for (xy[1..], 0..) |q, i| {
        const p = a.sourceToScreen(draw.add(masks.vec(q), by));
        const along = masks.sub(p, last);
        const len = masks.length(along);
        if (len < 1) continue;
        const side = draw.scaled(.{ .x = -along.y, .y = along.x }, r / len);
        if (!source or i % 2 == 0) for ([_]f32{ -1, 1 }) |k| draw.outline(u, draw.add(last, draw.scaled(side, k)), draw.add(p, draw.scaled(side, k)), strength, ink);
        last = p;
    }
    const first = a.sourceToScreen(draw.add(masks.vec(xy[0]), by));
    const second = a.sourceToScreen(draw.add(masks.vec(xy[1]), by));
    const before = a.sourceToScreen(draw.add(masks.vec(xy[xy.len - 2]), by));
    const a0 = std.math.atan2(first.y - second.y, first.x - second.x);
    const a1 = std.math.atan2(end.y - before.y, end.x - before.x);
    draw.arc(u, first, r, a0 - std.math.pi / 2.0, a0 + std.math.pi / 2.0, source, strength, ink);
    draw.arc(u, end, r, a1 - std.math.pi / 2.0, a1 + std.math.pi / 2.0, source, strength, ink);
}

pub fn defectsSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    _ = u.slider(col.row(24), "Mottle", &d.edit.mottle.amount, .{ .min = 0, .max = 1, .default = 0, .scale = 100, .decimals = 0 });
}

pub fn healSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const on = a.tool == .heal;
    const count = d.edit.heal.len;
    const b = Column.cells(col.row(24), 2);
    if (u.button(b[0], if (on) "Done" else "Heal", .{ .on = on })) a.command(c.FC_CMD_HEAL);
    if (u.button(b[1], "Show repairs", .{ .on = on and a.heal_outlines, .enabled = on })) a.heal_outlines = !a.heal_outlines;
    col.y += 4;
    const mode = modes.of(d.edit.medium);
    var names: [6][]const u8 = undefined;
    var kinds: [5]heal.Spot.Kind = undefined;
    var many: usize = 0;
    var chosen: usize = 0;
    for ([_][]const u8{ "Dust", "Drying marks", "Spills", "Patches", "Moiré" }, [_]heal.Spot.Kind{ .film, .drying, .spill, .patch, .moire }) |name, kind| {
        if (!mode.repairs.get(kind)) continue;
        if (a.healing == kind or a.healing.isSpill() and kind.isSpill() or a.healing.isPatch() and kind.isPatch()) chosen = many;
        names[many] = name;
        kinds[many] = kind;
        many += 1;
    }
    const tools = if (d.edit.medium == .color_digital) many + 1 else many;
    if (tools > many) names[many] = "AI";
    const ai = a.healsWithAi();
    if (u.segmented(col.row(26), names[0..tools], if (ai) many else chosen)) |i| {
        if (i == many) setHealAi(a) else a.setHealing(kinds[i]);
        if (!on) a.command(c.FC_CMD_HEAL);
    }
    if (a.healing.isSpill()) {
        col.y += 4;
        if (u.segmented(col.row(26), &.{ "Whole", "Edge" }, if (a.healing == .spill) 0 else 1)) |i| {
            a.setHealing(if (i == 0) .spill else .edge);
            if (!on) a.command(c.FC_CMD_HEAL);
        }
    }
    if (a.healing.isPatch()) {
        col.y += 4;
        if (u.segmented(col.row(26), &.{ "Round", "Rectangle" }, if (a.healing == .patch) 0 else 1)) |i| {
            a.setHealing(if (i == 0) .patch else .rectangle);
            if (!on) a.command(c.FC_CMD_HEAL);
        }
    }
    var buf: [64]u8 = undefined;
    // The outline of a patch is drawn, not painted.
    if (!a.healing.isPatch()) _ = u.slider(col.row(24), "Size", a.healSize(), .{ .min = heal_min, .max = if (a.healing == .moire) moire_max else @as(f32, heal_max), .default = switch (a.healing) {
        .drying => drying_usual,
        .spill => spill_usual,
        .edge => edge_usual,
        .moire => moire_usual,
        else => if (ai) ai_usual else heal_usual,
    }, .text = std.fmt.bufPrint(&buf, "{d:.0} px", .{2 * healRadius(a)}) catch "" });
    moireAmount(a, col, d);
    const picked = on and a.selectedHeal() != null;
    const e = Column.cells(col.row(24), 3);
    if (u.button(e[0], if (mode.film) "Other film" else "Other place", .{ .enabled = on and a.selectedCopy() != null })) a.healAgain();
    if (u.button(e[1], "Remove", .{ .enabled = picked })) a.removeHeal();
    if (u.button(e[2], "Remove all", .{ .enabled = count > 0 })) {
        d.edit.heal = heal.none;
        a.selectHeal(null);
    }
    col.y += 4;
    const found = countDust(a);
    const searching = on and a.finding != null;
    const finding = on and a.foundDust() != null;
    if (a.canFind()) findingRows(a, col, finding, found);
    const text = if (searching) std.fmt.bufPrint(&buf, "Looking for {s}… {d:.0}%", .{ switch (a.healing) {
        .drying => "drying marks",
        .spill, .edge => "spills",
        else => "dust",
    }, 100 * a.finding.?.progress.share() }) catch "" else if (finding) (if (found == 0) "Nothing found" else "Click a red outline to leave it alone") else if (count == 0) switch (a.healing) {
        .film => if (ai) "Paint over all of what should go" else "Click specks, paint along hairs and scratches",
        .drying => "Click spots, paint along lines",
        .spill => "Paint over spills, with some film around them",
        .edge => "Paint along the edge",
        .patch => "Drag from the middle to the edge",
        .moire => "Paint over colored bands in cloth",
        .rectangle => "Drag along one side, then click the opposite one",
    } else std.fmt.bufPrint(&buf, "{d} {s}", .{ count, if (count == 1) "repair" else "repairs" }) catch "";
    u.label(col.row(20), text, .body, theme.dim, .left);
    if (App.inColor(d)) healModels(a, col, d);
}

/// Of the selected repair, and of the next.
fn moireAmount(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const selected: ?usize = if (a.selectedHeal()) |i| if (d.edit.heal[i].kind == .moire) i else null else null;
    if (selected == null and a.healing != .moire) return;
    var amount = a.moire_ahead orelse if (selected) |i| d.edit.heal[i].amount else a.moire_amount;
    const moved = u.slider(col.row(24), "Amount", &amount, .{ .min = 0, .max = 1, .default = 1, .scale = 100, .decimals = 0, .unit = "%" });
    if (moved) a.moire_amount = amount;
    const i = selected orelse return;
    // Whatever was repaired later is made again on top, which takes a while with AI.
    var slow = false;
    for (d.edit.heal[i + 1 ..]) |*s| slow = slow or s.isAi();
    if (moved and slow and a.gradual and u.down) {
        a.moire_ahead = amount;
    } else if (moved or a.moire_ahead != null and !u.down) {
        a.moire_ahead = null;
        d.setHealAmount(i, amount) catch a.notify("Not enough memory", .{});
    }
}

fn findingRows(a: *App, col: *Column, finding: bool, found: usize) void {
    const u = &a.ui;
    const f = Column.cells(col.row(24), 2);
    if (u.button(f[0], if (a.finding != null) "Stop" else if (finding) "Forget" else "Find", .{ .on = finding or a.finding != null })) a.toggleDust();
    u.explain(f[1], "Repair");
    var buf: [32]u8 = undefined;
    var sense_buf: [16]u8 = undefined;
    const repair_text = if (finding) std.fmt.bufPrint(&buf, "Repair {d}", .{found}) catch "" else "Repair";
    if (u.button(f[1], repair_text, .{ .enabled = finding and found > 0 })) a.repairDust();
    _ = u.slider(col.row(24), "Sensitivity", a.healSense(), .{ .min = 0, .max = 100, .default = dust_usual, .text = std.fmt.bufPrint(&sense_buf, "{d:.0}", .{a.healSense().*}) catch "" });
    col.y += 4;
}
