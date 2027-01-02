//! *Noise*.
const std = @import("std");
const c = @import("c");
const noise = @import("../../pipeline/color/noise/noise.zig");
const denoiser = @import("../../pipeline/color/noise/denoiser.zig");
const models = @import("../../platform/models.zig");
const ui_mod = @import("../ui.zig");
const document = @import("../../document/document.zig");
const App = @import("../../app/app.zig").App;
const Column = @import("../column.zig").Column;
const Document = document.Document;
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;

pub fn noiseSection(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.noise;
    const b = Column.cells(col.row(24), 2);
    if (u.button(b[0], "Enable", .{ .on = s.enabled })) toggleNoise(a, d);
    if (u.button(b[1], "Auto", .{ .enabled = s.enabled })) autoNoise(a, d);
    if (!s.enabled) return;
    col.y += 4;
    if (u.segmented(col.row(26), &.{ "Standard", "AI" }, if (s.ai) 1 else 0)) |i| setNoiseAi(a, d, i == 1);
    col.y += 4;
    const usual: noise.Settings = .{};
    const part: Ui.Slider = .{ .min = 0, .max = 1, .default = usual.luminance, .scale = 100, .decimals = 0 };
    _ = u.slider(col.row(24), "Luminance", &s.luminance, part);
    var of_color = part;
    of_color.default = usual.color;
    _ = u.slider(col.row(24), "Color", &s.color, of_color);
    if (!s.ai) {
        var of_detail = part;
        of_detail.default = usual.detail;
        _ = u.slider(col.row(24), "Detail", &s.detail, of_detail);
    }
    if (a.denoising) |j| {
        var buf: [64]u8 = undefined;
        u.label(col.row(20), std.fmt.bufPrint(&buf, "Finding the noise… {d:.0}%", .{100 * j.progress.share()}) catch "", .body, theme.dim, .left);
    } else if (d.noiseless) u.label(col.row(20), "The noise can’t be measured", .body, theme.dim, .left);
    if (s.ai) noiseModel(a, col, d);
}

/// Which model the picture was edited with, and what to do if it isn't there.
fn noiseModel(a: *App, col: *Column, d: *Document) void {
    const u = &a.ui;
    const s = &d.edit.noise;
    var buf: [128]u8 = undefined;
    const i = denoiser.known(s.model.slice()) orelse {
        u.label(col.row(20), "Standard: the AI model is too new for this app", .body, theme.dim, .left);
        return;
    };
    const name = models.about(i).name;
    if (!denoiser.suits(&d.source)) return u.label(col.row(20), "Standard, as this isn’t a RAW file", .body, theme.dim, .left);
    const state = c.fc_model_state(@intCast(i));
    if (state.loading) {
        u.label(col.row(20), std.fmt.bufPrint(&buf, "Downloading {s}… {d:.0}%", .{ name, 100 * state.share }) catch "", .body, theme.dim, .left);
    } else if (!models.ready[i]) {
        u.label(col.row(20), std.fmt.bufPrint(&buf, "Standard: {s} is missing", .{name}) catch "", .body, theme.dim, .left);
        if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Download {s}", .{name}) catch "", .{})) c.fc_model_download(@intCast(i));
    } else {
        const failed = if (d.noise) |*f| f.stand_in != null and a.denoising == null else false;
        u.label(col.row(20), std.fmt.bufPrint(&buf, "{s}{s}", .{ if (failed) "Standard, as this failed: " else "Model: ", name }) catch "", .body, theme.dim, .left);
    }
    if (i == models.newest(.noise)) return;
    if (u.button(col.row(24), std.fmt.bufPrint(&buf, "Change to {s}", .{models.about(models.newest(.noise)).name}) catch "", .{})) a.useNewestModel(d);
}

/// Uses AI or not. A picture that had it before keeps its model.
fn setNoiseAi(a: *App, d: *Document, on: bool) void {
    const s = &d.edit.noise;
    if (on and !denoiser.suits(&d.source)) return a.notify("AI noise reduction needs a RAW file", .{});
    if (on and s.model.len == 0) return a.useNewestModel(d);
    s.ai = on;
}

/// Turns it on or off. The first time it chooses how much by itself.
fn toggleNoise(a: *App, d: *Document) void {
    const s = &d.edit.noise;
    if (s.enabled) {
        s.enabled = false;
    } else if (std.meta.eql(s.*, noise.Settings{})) {
        autoNoise(a, d);
    } else s.enabled = true;
}

fn autoNoise(a: *App, d: *Document) void {
    const s = &d.edit.noise;
    s.enabled = true;
    s.* = (d.measureNoise(&d.edit) catch return a.notify("Not enough memory to measure noise", .{})) orelse return a.notify("The noise of this picture can’t be measured", .{});
}
