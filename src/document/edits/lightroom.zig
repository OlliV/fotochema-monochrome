//! Makes edits of what a catalog of Lightroom Classic says was done to a picture: how it
//! is framed, its white balance, its caption, and how film was made a picture of it.
const std = @import("std");
const c = @import("c");
const geo = @import("../../core/geometry/geometry.zig");
const kelvins = @import("../../core/color_science/white_balance.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const film = @import("../../pipeline/color/film.zig");
const tone = @import("../../pipeline/tone/tone.zig");
const Curve = @import("../../pipeline/tone/curve.zig").Curve;
const catalog = @import("../../resources/lightroom/catalog.zig");
const Camera = @import("../../resources/camera_profile/camera.zig").Camera;
const leaf = @import("../../resources/camera_profile/leaf.zig");
const Document = @import("../document.zig").Document;
const Edit = @import("edit.zig").Edit;
const settings = @import("../settings.zig");
const sidecar = @import("../sidecar.zig");
const Name = @import("../../pipeline/masks/masks.zig").Name;

/// What versions that were imported are called, which also tells that it was done already.
pub const version_name = "Lightroom";

pub fn isImported(saved: *const sidecar.Saved) bool {
    for (saved.versions) |*v| if (std.mem.startsWith(u8, v.name.slice(), version_name)) return true;
    return false;
}

pub const Result = struct {
    saved: sidecar.Saved,
    /// Something could not be taken over: a crop, white balance, or the tones of film.
    partly: bool = false,
};

/// The versions of a picture with those of the catalog, in `arena`. Null if the picture
/// looks the same without. What is there already stays as it is, and in use.
pub fn added(arena: std.mem.Allocator, d: *Document, before: *const sidecar.Saved, p: *const catalog.Picture) !?Result {
    var list: std.ArrayList(sidecar.Version) = .empty;
    try list.appendSlice(arena, before.versions);
    var number: u32 = 0;
    for (list.items) |v| number = @max(number, v.number);
    var out: Result = .{ .saved = before.* };
    var differs = p.looks.len > 1;
    for (p.looks, 0..) |*look, i| {
        var e = d.start;
        // The user has said by now whether it is of film.
        if (before.edit()) |old| d.setMedium(&e, old.medium);
        const plain = e;
        // First, as film may start the other way round.
        const as_film = if (look.film) |*f| setFilm(&e, d, f) else true;
        if (!apply(&e, &d.source.info, look)) out.partly = true;
        // Last, as it is measured inside the crop.
        if (!as_film) out.partly = true else if (look.film) |*f| if (!develop(&e, d, f)) {
            out.partly = true;
        };
        // An edit that says nothing new is no use beside others.
        if (i == 0 and p.looks.len == 1 and before.versions.len > 0 and std.meta.eql(e, plain)) continue;
        if (!std.meta.eql(e, plain)) differs = true;
        caption(&e, p.caption);
        number += 1;
        var buf: [256]u8 = undefined;
        const name = if (look.name.len == 0) version_name else std.fmt.bufPrint(&buf, version_name ++ " {s}", .{look.name}) catch version_name;
        try list.append(arena, .{ .number = number, .name = .of(name), .edit = try settings.dupe(arena, e) });
    }
    if (!differs and (before.versions.len > 0 or p.caption.len == 0)) return if (out.partly) .{ .saved = before.*, .partly = true } else null;
    if (before.versions.len == 0) out.saved.current = 1;
    out.saved.versions = list.items;
    return out;
}

/// The same with the caption in every version that has none, or null if all have one.
pub fn captioned(arena: std.mem.Allocator, before: *const sidecar.Saved, text: []const u8) !?sidecar.Saved {
    if (text.len == 0) return null;
    const list = try arena.dupe(sidecar.Version, before.versions);
    var any = false;
    for (list) |*v| if (v.edit.info.caption.len == 0) {
        caption(&v.edit, text);
        any = any or v.edit.info.caption.len > 0;
    };
    if (!any) return null;
    var out = before.*;
    out.versions = list;
    return out;
}

fn caption(e: *Edit, text: []const u8) void {
    if (text.len > 0 and e.info.caption.len == 0) _ = e.info.set(.caption, text);
}

/// Returns whether all of it was possible.
fn apply(e: *Edit, info: *const c.FcRawInfo, look: *const catalog.Look) bool {
    var all = true;
    if (look.crop != null or look.orientation != null) {
        const was = e.geometry;
        if (look.orientation) |o| turn(&e.geometry, o);
        if (look.crop) |crop| if (look.transformed or !frame(&e.geometry, look, crop, info)) {
            all = false;
        };
        // Only turned as it is anyway.
        if (sameView(was, e.geometry)) e.geometry = was;
    }
    // A negative is balanced in other ways, and a TIFF was before.
    if (look.light) |light| if (e.medium == .color_digital and !info.finished) {
        // Lightroom counts by what a DNG says of its camera, which for Leaf is far from what
        // the app goes by. What it knows of their MOS files isn't in them.
        const by_file = !std.mem.allEqual(f32, &info.file_from_xyz[0], 0);
        const camera: Camera = if (by_file) Camera.ofFile(info).? else .of(info);
        if (by_file or !leaf.isAptus(info)) {
            e.source.wb_r, e.source.wb_b = kelvins.gainsOf(&camera, .{ .kelvin = light.kelvin, .tint = light.tint });
        } else all = false;
    };
    return all;
}

/// Returns whether the picture can be of such film.
fn setFilm(e: *Edit, d: *Document, f: *const catalog.Conversion) bool {
    const medium: @TypeOf(e.medium) = if (f.color) .color_film else .film;
    if (!d.allows(medium)) return false;
    d.setMedium(e, medium);
    e.tone.invert = f.negative;
    return true;
}

/// Measures the film as the app does, and adds what makes its tones those of Lightroom.
/// Roughly: its curves say what becomes of each tone of a scan as it reads the RAW. The app
/// reads it in another way, but both are alike against the thinnest film.
fn develop(e: *Edit, d: *Document, f: *const catalog.Conversion) bool {
    d.measureLevels(e) catch return false;
    if (!f.color) {
        e.tone.curve = greyCurve(&e.tone, f);
        return true;
    }
    if (!e.colors.measured) return false;
    e.channel_curves = colorCurves(&e.colors, f);
    return true;
}

/// As many as can still be moved by hand.
const nodes = 9;

/// What Lightroom makes of film that lets through `share` of the light of the thinnest.
fn toneOf(f: *const catalog.Conversion, channel: usize, share: f32) f32 {
    return std.math.clamp(f.tones[channel].eval(srgb.toTone(srgb.toLight(f.thin[channel]) * share)), 0, 1);
}

fn append(to: *Curve, p: [2]f32) void {
    // The app may give tones near the ends next to no room.
    if (to.len > 0 and p[0] < to.points[to.len - 1][0] + 0.01) return;
    to.points[to.len] = p;
    to.len += 1;
}

fn greyCurve(start: *const tone.Params, f: *const catalog.Conversion) Curve {
    var plain = start.*;
    plain.curve = .{};
    var out: Curve = .{};
    for (0..nodes) |i| {
        const light = @exp2(tone.lightOf(plain, @as(f32, @floatFromInt(i)) / (nodes - 1)));
        const thinnest = std.math.pow(f32, 10, plain.base);
        append(&out, .{ tone.apply(plain, light), toneOf(f, 1, light / thinnest) });
    }
    return out;
}

fn colorCurves(m: *const @import("../../pipeline/color/film_levels.zig").Measured, f: *const catalog.Conversion) @FieldType(Edit, "channel_curves") {
    const kind: film.Kind = if (f.negative) .negative else .positive;
    const as_usual: film.Settings = .of(kind, &.{ .levels = m.levels, .balance = m.balance });
    const d: film.Development = .of(m.levels, &as_usual, .{});
    var out: [3]Curve = @splat(.{});
    for (0..nodes) |i| {
        const u = @as(f32, @floatFromInt(i)) / (nodes - 1);
        var codes: [3]f32 = undefined;
        for (&codes, d.levels.low, d.levels.high) |*v, low, high| v.* = if (f.negative) std.math.lerp(high, low, u) else std.math.lerp(low, high, u);
        for (&out, d.finish(codes), codes, m.levels.high, 0..) |*curve, x, code, high, k| {
            append(curve, .{ x, toneOf(f, k, srgb.toLight(code) / srgb.toLight(high)) });
        }
    }
    return .{ .red = out[0], .green = out[1], .blue = out[2] };
}

fn sameView(a: geo.Geometry, b: geo.Geometry) bool {
    return a.turns == b.turns and a.mirror == b.mirror and a.angle == b.angle and std.meta.eql(a.perspective, b.perspective) and std.meta.eql(a.crop, b.crop);
}

/// Turned like that, and otherwise as it was.
fn turn(g: *geo.Geometry, o: catalog.Orientation) void {
    if (g.mirror != o.mirror) g.flipHorizontal();
    while (g.turns != o.turns) g.rotateClockwise();
}

/// Crop as Lightroom does. Returns whether it could be done.
fn frame(g: *geo.Geometry, look: *const catalog.Look, crop: catalog.Crop, info: *const c.FcRawInfo) bool {
    if (look.width <= 0 or look.height <= 0 or @abs(crop.angle) > geo.Geometry.most_angle) return false;
    // The app may have made it smaller to fit.
    const scale = @as(f64, g.src_w) / @as(f64, @floatFromInt(@max(1, info.file_width)));
    const w = look.width * scale;
    const h = look.height * scale;
    // Lightroom leaves out a few pixels all around that the app shows. If it is more, this
    // is another picture, or not in the middle.
    const left = (g.src_w - w) / 2;
    const top = (g.src_h - h) / 2;
    if (@abs(left) > 0.02 * w or @abs(top) > 0.02 * h) return false;
    var new = g.*;
    new.perspective = .{};
    new.punch = 1;
    new.angle = @floatCast(if (g.mirror) crop.angle else -crop.angle);
    const a = new.toFrame(.{ .x = @floatCast(left + crop.left * w), .y = @floatCast(top + crop.top * h) });
    const b = new.toFrame(.{ .x = @floatCast(left + crop.right * w), .y = @floatCast(top + crop.bottom * h) });
    const r: geo.Rect = .{ .x0 = @min(a.x, b.x), .y0 = @min(a.y, b.y), .x1 = @max(a.x, b.x), .y1 = @max(a.y, b.y) };
    if (!(r.width() >= geo.Geometry.least_crop and r.height() >= geo.Geometry.least_crop)) return false;
    // Rounded numbers may reach over the edge a little.
    new.straighten(new.angle, r);
    if (!(new.crop.width() >= geo.Geometry.least_crop and new.crop.height() >= geo.Geometry.least_crop)) return false;
    g.* = new;
    return true;
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "a crop is as large as in Lightroom and shows the same, whichever way it is turned" {
    // Of a picture in a catalog, with the size that Lightroom says it has.
    const look: catalog.Look = .{ .width = 8272, .height = 6200 };
    const crop: catalog.Crop = .{ .left = 0.079758, .top = 0, .right = 0.946484, .bottom = 1, .angle = 4 };
    var info = std.mem.zeroes(c.FcRawInfo);
    info.file_width = 8280;
    info.file_height = 6208;
    var middle: ?geo.Vec = null;
    for (0..2) |mirror| for (0..4) |turns| {
        var g: geo.Geometry = .init(8280, 6208, 0);
        turn(&g, .{ .turns = @intCast(turns), .mirror = mirror == 1 });
        try testing.expect(g.turns == turns and g.mirror == (mirror == 1));
        try testing.expect(frame(&g, &look, crop, &info));
        try testing.expect(g.cropFits(g.crop));
        const size: [2]f32 = if (turns & 1 == 1) .{ g.crop.height(), g.crop.width() } else .{ g.crop.width(), g.crop.height() };
        try testing.expectApproxEqAbs(7585, size[0], 2);
        try testing.expectApproxEqAbs(5685, size[1], 2);
        const at = g.toSource(g.crop.center());
        if (middle) |m| {
            try testing.expectApproxEqAbs(m.x, at.x, 1);
            try testing.expectApproxEqAbs(m.y, at.y, 1);
        }
        middle = at;
    };
    // The top left corner of the upright rectangle is where Lightroom says.
    var g: geo.Geometry = .init(8280, 6208, 0);
    try testing.expect(frame(&g, &look, crop, &info));
    const corner = g.toSource(.{ .x = g.crop.x0, .y = g.crop.y0 });
    try testing.expectApproxEqAbs(4 + 0.079758 * 8272, corner.x, 2);
    try testing.expectApproxEqAbs(4, corner.y, 2);

    // At half the size, and of something else.
    var small: geo.Geometry = .init(4140, 3104, 0);
    try testing.expect(frame(&small, &look, crop, &info));
    try testing.expectApproxEqAbs(g.crop.width() / 2, small.crop.width(), 1);
    var other: geo.Geometry = .init(8280, 8280, 0);
    try testing.expect(!frame(&other, &look, crop, &info));
}

test "turning a picture as it is changes nothing, and film keeps its white balance" {
    var info = std.mem.zeroes(c.FcRawInfo);
    info.file_width = 800;
    var e: Edit = .{ .medium = .color_film, .geometry = .init(800, 600, 1) };
    const before = e;
    try testing.expect(apply(&e, &info, &.{ .orientation = .{ .turns = 1 }, .light = .{ .kelvin = 4000, .tint = 5 } }));
    try testing.expect(std.meta.eql(before, e));
    e.medium = .color_digital;
    try testing.expect(apply(&e, &info, &.{ .light = .{ .kelvin = 4000, .tint = 5 } }));
    const got = kelvins.lightOf(&.of(&info), .{ e.source.wb_r, e.source.wb_b });
    try testing.expectApproxEqAbs(4000, got.kelvin, 20);
    try testing.expectApproxEqAbs(5, got.tint, 0.5);
    // A crop of what had its perspective corrected would show something else.
    try testing.expect(!apply(&e, &info, &.{ .crop = .{ .left = 0.1 }, .transformed = true, .width = 800, .height = 600 }));
}

/// A conversion where 0.4 in the scan is clear film, and that is black.
fn testFilm(color: bool, negative: bool) catalog.Conversion {
    var line: Curve = .{ .len = 3 };
    line.points[0..3].* = if (negative) .{ .{ 0, 0.9 }, .{ 0.2, 0.5 }, .{ 0.4, 0.1 } } else .{ .{ 0, 0.1 }, .{ 0.2, 0.5 }, .{ 0.4, 0.9 } };
    return .{ .color = color, .negative = negative, .tones = @splat(line), .thin = @splat(0.4) };
}

test "film gets the tones it has in Lightroom" {
    for ([_]bool{ true, false }) |negative| {
        const grey = testFilm(false, negative);
        var p: tone.Params = .{ .invert = negative, .base = -0.3, .range = 1.4 };
        p.curve = greyCurve(&p, &grey);
        try testing.expect(p.curve.usable() and p.curve.len > 5);
        // Of half the light, and of a tenth.
        for ([_]f32{ 1, 0.5, 0.1 }) |share| {
            const want = toneOf(&grey, 1, share);
            try testing.expectApproxEqAbs(want, tone.apply(p, std.math.pow(f32, 10, -0.3) * share), 0.02);
        }

        const f = testFilm(true, negative);
        const m: @import("../../pipeline/color/film_levels.zig").Measured = .{ .measured = true, .levels = .{ .low = .{ 0.2, 0.15, 0.1 }, .high = .{ 0.9, 0.7, 0.5 }, .mean = 0.45 }, .balance = .{ .green = 5, .blue = 15 } };
        const curves = colorCurves(&m, &f);
        const usual: film.Settings = .of(if (negative) .negative else .positive, &.{ .levels = m.levels, .balance = m.balance });
        const d: film.Development = .of(m.levels, &usual, .{});
        for ([_]f32{ 0.9, 0.5, 0.2 }) |share| {
            var codes: [3]f32 = undefined;
            for (&codes, m.levels.high) |*v, high| v.* = srgb.toTone(srgb.toLight(high) * share);
            for (d.finish(codes), curves.of(), 0..) |v, curve, k| {
                try testing.expect(curve.usable());
                try testing.expectApproxEqAbs(toneOf(&f, k, share), curve.eval(v), 0.02);
            }
        }
    }
}

test "captions go where there are none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var has: Edit = .{};
    try testing.expect(has.info.set(.caption, "Mine"));
    const saved: sidecar.Saved = .{ .versions = &.{ .{ .edit = has }, .{ .number = 2 } } };
    const new = (try captioned(arena_state.allocator(), &saved, "Theirs")).?;
    try testing.expectEqualStrings("Mine", new.versions[0].edit.info.caption.slice());
    try testing.expectEqualStrings("Theirs", new.versions[1].edit.info.caption.slice());
    try testing.expectEqual(null, try captioned(arena_state.allocator(), &new, "Theirs"));
}
