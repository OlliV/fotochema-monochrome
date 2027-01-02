//! The dialog to make a process in: a name, how to demosaic, and where the matrix
//! of the camera comes from. See src/resources/camera_profile/process.zig.
const std = @import("std");
const c = @import("c");
const camera_profile = @import("../resources/camera_profile/camera_profile.zig");
const process_file = @import("../resources/camera_profile/process.zig");
const Process = process_file.Process;
const Demosaic = @import("../resources/sensor/demosaic.zig").Demosaic;
const Name = @import("../pipeline/masks/masks.zig").Name;
const Text = @import("../core/text.zig").Text;
const geo = @import("../core/geometry/geometry.zig");
const ui_mod = @import("ui.zig");
const Ui = ui_mod.Ui;
const theme = ui_mod.theme;
const rect = ui_mod.rect;

const pad = 24;
const width = 560;
const height = 330;
const label_w = 90;

pub const Answer = enum {
    yes,
    cancel,
    /// Show the menu for the matrix, at `matrixAt`.
    matrix,
};

/// The dialog, while it is open.
pub const Form = struct {
    name: Name = .{},
    /// The name is being typed.
    typing: bool = true,
    demosaic: Demosaic,
    colors: Process.Colors = .embedded,
    /// For `file`.
    file: Text(160) = .{},

    /// Starts as what the picture has now.
    pub fn of(s: *const camera_profile.Settings, demosaic: Demosaic) Form {
        const base = s.base();
        return .{ .demosaic = demosaic, .file = base.file, .colors = switch (base.kind) {
            .film => .film,
            .file => if (camera_profile.isMissing(s)) .embedded else .file,
            .embedded => if (camera_profile.processFor(s)) |p| p.colors else .embedded,
        } };
    }

    pub fn isReady(f: *const Form) bool {
        return f.name.slice().len > 0;
    }

    pub fn process(f: *const Form) Process {
        return .{ .demosaic = f.demosaic, .colors = f.colors, .file = if (f.colors == .file) f.file.slice() else "" };
    }
};

pub fn demosaicTitle(d: Demosaic) []const u8 {
    return switch (d) {
        .linear => "Malvar-He-Cutler",
        .lmmse => "LMMSE",
    };
}

pub fn colorsTitle(from: Process.Colors, file: []const u8) []const u8 {
    return switch (from) {
        .embedded => "Embedded",
        .raw => "RAW file",
        .libraw => "LibRaw",
        .film => "Film",
        .file => std.fs.path.stem(file),
    };
}

fn cardAt(size: geo.Vec) geo.Rect {
    return rect(@round((size.x - width) / 2), @round(@max(8, (size.y - height) / 2)), width, height);
}

pub fn matrixAt(size: geo.Vec) geo.Rect {
    const card = cardAt(size);
    return rect(card.x0 + pad + label_w, card.y0 + 176, width - 2 * pad - label_w, 26);
}

/// Draws the dialog over everything else. `info` is that of the open picture.
pub fn dialog(u: *Ui, size: geo.Vec, form: *Form, info: *const c.FcRawInfo) ?Answer {
    u.box(rect(0, 0, size.x, size.y), .{ 0, 0, 0, 0.5 }, 0);
    const card = cardAt(size);
    u.box(card, theme.panel, 8);
    u.border(card, theme.line, 8, 1);
    const x = card.x0 + pad;
    const inner: f32 = width - 2 * pad;
    u.label(rect(x, card.y0 + 18, inner, 26), "New process", .title, theme.text, .left);

    const field = rect(x + label_w, card.y0 + 60, inner - label_w, 26);
    u.label(rect(x, field.y0, label_w, 26), "Name", .body, theme.dim, .left);
    u.box(field, theme.well, 4);
    u.border(field, theme.line, 4, 1);
    if (u.grab(field, ui_mod.id("process name"))) form.typing = true;
    if (form.typing) {
        c.fc_edit_text(@ptrCast(&(form.name.bytes ++ [_]u8{0})), field.x0 + 5, field.y0 + 5, field.width() - 10, field.height() - 8);
    } else {
        const empty = form.name.slice().len == 0;
        u.label(.{ .x0 = field.x0 + 8, .y0 = field.y0, .x1 = field.x1, .y1 = field.y1 }, if (empty) "Name" else form.name.slice(), .body, if (empty) theme.faint else theme.text, .left);
    }

    // The newest first.
    const ways = comptime blk: {
        const all = std.enums.values(Demosaic);
        var out: [all.len]Demosaic = undefined;
        for (all, 0..) |d, i| out[all.len - 1 - i] = d;
        break :blk out;
    };
    var titles: [ways.len][]const u8 = undefined;
    for (&titles, ways) |*t, d| t.* = demosaicTitle(d);
    const way = rect(x + label_w, card.y0 + 108, inner - label_w, 26);
    u.label(rect(x, way.y0, label_w, 26), "Demosaic", .body, theme.dim, .left);
    if (u.segmented(way, &titles, std.mem.findScalar(Demosaic, &ways, form.demosaic).?)) |i| form.demosaic = ways[i];
    hint(u, way, if (info.mono) "This picture is demosaiced already, so it makes no difference here." else switch (form.demosaic) {
        .lmmse => "Follows edges: clean fine lines and little false color.",
        .linear => "The simpler one of older versions. Fine bright lines may break up into dots.",
    });

    const from = matrixAt(size);
    u.label(rect(x, from.y0, label_w, 26), "Matrix", .body, theme.dim, .left);
    var short: [256]u8 = undefined;
    var buf: [300]u8 = undefined;
    const title = std.fmt.bufPrint(&buf, "{s} ▾", .{u.shortened(&short, .body, colorsTitle(form.colors, form.file.slice()), from.width() - 34)}) catch "Matrix ▾";
    u.called(from, "Matrix");
    const opens = u.button(from, title, .{});
    hint(u, from, if (!form.colors.isIn(info)) switch (form.colors) {
        .raw => "This RAW file has no matrix of its own, so Embedded is used for it.",
        .libraw => "LibRaw doesn’t know this camera, so Embedded is used for it.",
        else => "Not made for this camera, so Embedded is used for it.",
    } else switch (form.colors) {
        .embedded => if (process_file.embeddedIsOfFile(info)) "The one in the RAW file, or else LibRaw’s. This picture has one in its file." //
        else if (Process.Colors.libraw.isIn(info)) "The one in the RAW file, or else LibRaw’s. Here it is LibRaw’s." //
        else "The one in the RAW file, or else LibRaw’s. This picture has neither.",
        .raw => "Only the one the camera or the converter has written into the file.",
        .libraw => "Only the one LibRaw has for the camera, whatever the file says.",
        .film => "Measured for this camera.",
        .file => "From a file of yours. A table of colors works on top of Embedded.",
    });

    u.label(rect(x, card.y1 - 84, inner, 20), "It can’t be changed later, so pictures that use it stay as they are.", .body, theme.dim, .left);
    const by = card.y1 - pad - 26;
    if (u.button(rect(card.x1 - pad - 178, by, 86, 26), "Cancel", .{})) return .cancel;
    // What is being typed is not known until the field is left.
    const ready = form.isReady() or form.typing;
    if (u.button(rect(card.x1 - pad - 86, by, 86, 26), "Create", .{ .on = ready, .enabled = ready })) return .yes;
    return if (opens) .matrix else null;
}

fn hint(u: *Ui, under: geo.Rect, text: []const u8) void {
    u.label(rect(under.x0, under.y1 + 4, under.width(), 18), text, .body, theme.faint, .left);
}
