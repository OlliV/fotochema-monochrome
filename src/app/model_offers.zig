//! The models for AI of the open picture: offering to download one, and using it once it is
//! there.
const std = @import("std");
const c = @import("c");
const denoiser = @import("../pipeline/color/noise/denoiser.zig");
const models = @import("../platform/models.zig");
const inpaint = @import("../pipeline/repair/inpaint.zig");
const finder = @import("../pipeline/smart_looks/finder.zig");
const smart = @import("../pipeline/smart_looks/looks.zig");
const document = @import("../document/document.zig");
const App = @import("app.zig").App;
const Document = document.Document;

/// What the next repair is filled with. Empty to copy, null if the model isn't there.
pub fn healModel(a: *const App) ?models.Name {
    if (!a.healsWithAi()) return .{};
    const newest = models.newest(.heal);
    return if (models.ready[newest]) models.nameOf(newest) else null;
}

pub fn useNewestModel(a: *App, d: *Document) void {
    if (!models.ready[models.newest(.noise)]) {
        a.notify("AI noise reduction needs its model, from AI Models in Settings", .{});
        return c.fc_show_settings_page("AI Models");
    }
    d.edit.noise.ai = true;
    d.edit.noise.model = models.nameOf(models.newest(.noise));
}

/// Offers to download the models a picture was edited with, once for each.
pub fn askForModel(a: *App, d: *const Document) void {
    const want = d.edit.grain();
    if (want.ai and denoiser.suits(&d.source)) {
        if (denoiser.known(want.model.slice())) |i| offerModel(a, i, "standard noise reduction");
    }
    if (App.inColor(d)) for (d.edit.rendered().heal) |*s| if (s.isAi()) {
        if (models.known(.heal, s.model.slice())) |i| offerModel(a, i, "copies from nearby in place of its repairs");
    };
}

fn offerModel(a: *App, i: usize, instead: []const u8) void {
    if (models.ready[i] or a.asked_models.isSet(i) or !c.fc_can_ask() or c.fc_model_state(@intCast(i)).loading) return;
    a.asked_models.set(i);
    const about = models.about(i);
    var title: [128]u8 = undefined;
    var text: [512]u8 = undefined;
    c.fc_choose(
        (std.fmt.bufPrintSentinel(&title, "Download the AI model {s}?", .{about.name}, 0) catch return).ptr,
        (std.fmt.bufPrintSentinel(&text, "This picture was edited with it, and it isn’t on this Mac. It is {d:.0} MB, from {s}. Until it is here, the picture is shown and exported with {s}. The edit itself stays as it is.", .{ @as(f64, @floatFromInt(about.size)) / 1e6, about.host, instead }, 0) catch return).ptr,
        c.FC_CMD_MODEL,
        "Download",
        about.id,
        "Use Standard for Now",
        "",
    );
}

/// A model was downloaded or removed.
pub fn modelChanged(a: *App) void {
    const was = models.ready;
    models.look(a.io);
    inpaint.rest();
    for (smart.Target.all) |target| if (a.seen_parts.get(target)) |now| switch (now) {
        .failed => a.seen_parts.set(target, null),
        .found => |f| if (finder.isOutdated(target, f.place.where.model.slice())) a.seen_parts.set(target, null),
        else => {},
    };
    const d = a.doc orelse return;
    for (models.ready, was, 0..) |now, before, i| if (now != before) switch (models.about(i).use) {
        c.FC_MODEL_HEAL => d.retryHeal(),
        c.FC_MODEL_NOISE => if (now) d.retryNoise(),
        else => {},
    };
}
