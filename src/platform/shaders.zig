//! The shaders, and tests that what they share with Zig and C still agrees:
//! the structs passed to them, the number of masks and bands, the range and size of the
//! tone table, the kinds of interface primitive and the textures of the
//! layers. The shader is compiled when the app starts, so nothing else would
//! notice; the picture would just be wrong.
const std = @import("std");
const Curves = @import("../pipeline/color/curves.zig").Curves;

pub const source = @embedFile("shaders.metal");

// ---------------------------------------------------------------- tests

const c = @import("c");
const masks = @import("../pipeline/masks/masks.zig");
const strip = @import("../pipeline/tone/strip.zig");
const slices = @import("../pipeline/color/slices.zig");
const tone = @import("../pipeline/tone/tone.zig");
const color = @import("../pipeline/color/color.zig");
const proof = @import("../output/print/proof.zig");

const Field = struct { name: []const u8, offset: usize, size: usize };

/// The value of `name` in a `constant` declaration or an enum.
fn constant(name: []const u8) !f64 {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const decl = std.mem.trim(u8, line, " \t");
        if (!std.mem.startsWith(u8, decl, "constant ") and !std.mem.startsWith(u8, decl, "enum ")) continue;
        var parts = std.mem.tokenizeAny(u8, decl, ",;{}");
        while (parts.next()) |part| {
            const eq = std.mem.indexOfScalar(u8, part, '=') orelse continue;
            var left = std.mem.tokenizeScalar(u8, part[0..eq], ' ');
            var last: []const u8 = "";
            while (left.next()) |w| last = w;
            if (!std.mem.eql(u8, last, name)) continue;
            const value = std.mem.trim(u8, part[eq + 1 ..], " \t");
            return std.fmt.parseFloat(f64, std.mem.trimEnd(u8, value, "f")) catch error.NotANumber;
        }
    }
    return error.NotFound;
}

/// A number of elements: a number, a constant, or a constant plus a number.
fn count(expr: []const u8) !usize {
    var total: usize = 0;
    var terms = std.mem.tokenizeScalar(u8, expr, '+');
    while (terms.next()) |t| {
        const term = std.mem.trim(u8, t, " ");
        total += std.fmt.parseInt(usize, term, 10) catch @intFromFloat(try constant(term));
    }
    return total;
}

/// The fields of a struct in the shader, laid out as Metal does.
fn metalFields(gpa: std.mem.Allocator, name: []const u8) !struct { fields: []Field, size: usize } {
    const head = try std.fmt.allocPrint(gpa, "struct {s} {{", .{name});
    defer gpa.free(head);
    const start = (std.mem.indexOf(u8, source, head) orelse return error.NotFound) + head.len;
    const body = source[start..][0 .. std.mem.indexOf(u8, source[start..], "};") orelse return error.NotFound];
    var list: std.ArrayList(Field) = .empty;
    errdefer list.deinit(gpa);
    var offset: usize = 0;
    var largest: usize = 1;
    var decls = std.mem.tokenizeScalar(u8, body, ';');
    while (decls.next()) |d| {
        const decl = std.mem.trim(u8, d, " \t\n");
        if (decl.len == 0) continue;
        const space = std.mem.indexOfScalar(u8, decl, ' ') orelse return error.Unparsed;
        const ty = decl[0..space];
        // Size and alignment are the same for these.
        const size: usize = if (std.mem.eql(u8, ty, "float") or std.mem.eql(u8, ty, "int") or std.mem.eql(u8, ty, "uint"))
            4
        else if (std.mem.eql(u8, ty, "float2"))
            8
        else if (std.mem.eql(u8, ty, "float4"))
            16
        else
            return error.UnknownType;
        largest = @max(largest, size);
        var names = std.mem.tokenizeScalar(u8, decl[space..], ',');
        while (names.next()) |n| {
            const field = std.mem.trim(u8, n, " \t\n");
            const bracket = std.mem.indexOfScalar(u8, field, '[');
            const elements = if (bracket) |b| try count(field[b + 1 .. std.mem.lastIndexOfScalar(u8, field, ']') orelse return error.Unparsed]) else 1;
            offset = std.mem.alignForward(usize, offset, size);
            try list.append(gpa, .{ .name = field[0 .. bracket orelse field.len], .offset = offset, .size = size * elements });
            offset += size * elements;
        }
    }
    return .{ .fields = try list.toOwnedSlice(gpa), .size = std.mem.alignForward(usize, offset, largest) };
}

fn expectSameLayout(comptime T: type, metal: []const u8) !void {
    const gpa = std.testing.allocator;
    const m = try metalFields(gpa, metal);
    defer gpa.free(m.fields);
    const names = comptime std.meta.fieldNames(T);
    errdefer std.debug.print("{s} in shaders.metal differs from {s}\n", .{ metal, @typeName(T) });
    try std.testing.expectEqual(names.len, m.fields.len);
    inline for (names, 0..) |name, i| {
        try std.testing.expectEqualStrings(name, m.fields[i].name);
        try std.testing.expectEqual(@offsetOf(T, name), m.fields[i].offset);
        try std.testing.expectEqual(@sizeOf(@FieldType(T, name)), m.fields[i].size);
    }
    try std.testing.expectEqual(@sizeOf(T), m.size);
}

test "the structs passed to the shaders have the same layout on both sides" {
    try expectSameLayout(c.FcImageView, "ImageView");
    try expectSameLayout(c.FcInstance, "Instance");
    try expectSameLayout(c.FcVideo, "Video");
    try expectSameLayout(c.FcColorFinish, "ColorFinish");
    try expectSameLayout(c.FcLayerRecipe, "LayerRecipe");
}

test "the shaders agree on the numbers they share" {
    try std.testing.expectEqual(masks.max, c.FC_MASKS);
    try std.testing.expectEqual(@as(f64, masks.max), try constant("max_masks"));
    try std.testing.expectEqual(slices.count, c.FC_SLICES);
    try std.testing.expectEqual(@as(f64, slices.count), try constant("max_slices"));
    try std.testing.expectEqual((masks.max + 1) * (slices.count + 1), c.FC_RINGS);
    try std.testing.expectEqual(@as(f64, c.FC_RINGS), try constant("max_rings"));
    try std.testing.expectEqual(strip.max, c.FC_BANDS);
    try std.testing.expectEqual(@as(f64, strip.max), try constant("max_bands"));
    try std.testing.expectEqual(@as(f64, tone.Lut.size), try constant("lut_size"));
    try std.testing.expectEqual(@as(f64, tone.Lut.min_log2), try constant("lut_min"));
    try std.testing.expectEqual(@as(f64, tone.Lut.max_log2), try constant("lut_max"));
    try std.testing.expectEqual(@as(f64, Curves.size), try constant("color_size"));
    try std.testing.expectEqual(@as(f64, @import("../resources/camera_profile/table.zig").Table.steps), try constant("look_steps"));
    try std.testing.expectEqual(@as(f64, proof.InColors.size), try constant("paper_size"));
    try std.testing.expectApproxEqAbs(@as(f64, proof.InColors.black), try constant("paper_black"), 1e-6);
    try std.testing.expectEqual(@as(f64, @import("../resources/camera_profile/dcp.zig").Profile.steps), try constant("look_steps"));
    try std.testing.expectEqual(@as(f64, c.FC_WHITE_NITS), try constant("white_nits"));
    const kinds = .{
        .{ "kind_box", c.FC_KIND_BOX },
        .{ "kind_border", c.FC_KIND_BORDER },
        .{ "kind_glyph", c.FC_KIND_GLYPH },
        .{ "kind_line", c.FC_KIND_LINE },
        .{ "kind_waveform", c.FC_KIND_WAVEFORM },
        .{ "kind_thumb", c.FC_KIND_THUMB },
        .{ "kind_star", c.FC_KIND_STAR },
        .{ "kind_scope", c.FC_KIND_SCOPE },
    };
    inline for (kinds) |k| try std.testing.expectEqual(@as(f64, k[1]), try constant(k[0]));
}

test "finished colors are turned into those of the window or of video last" {
    const start = std.mem.indexOf(u8, source, "fragment float4 color_fragment(") orelse return error.NotFound;
    const body = source[start..][0 .. std.mem.indexOf(u8, source[start..], "\n}") orelse return error.NotFound];
    var returns = std.mem.splitSequence(u8, body, "return ");
    _ = returns.first();
    var n: usize = 0;
    while (returns.next()) |what| : (n += 1) try std.testing.expect(std.mem.startsWith(u8, what, "color_out(finish, "));
    try std.testing.expect(n > 0);
    const turned = std.mem.indexOf(u8, body, "if (finish.bend.w") orelse return error.NotFound;
    try std.testing.expect((std.mem.lastIndexOf(u8, body, "vignette(") orelse return error.NotFound) < turned);
    // Paper comes after all that changes the picture.
    const print = std.mem.indexOf(u8, body, "on_paper(") orelse return error.NotFound;
    try std.testing.expect(print < turned and std.mem.lastIndexOf(u8, body, "vignette(").? < print);
}

test "the layers are the textures the shader reads them from" {
    // `src/platform/gpu.m` binds layer i to texture 3 + i.
    const layers = .{ .{ "bands", c.FC_LAYER_BANDS }, .{ "fine", c.FC_LAYER_FINE }, .{ "soft", c.FC_LAYER_SOFT }, .{ "mottle", c.FC_LAYER_MOTTLE }, .{ "guide", c.FC_LAYER_GUIDE } };
    inline for (layers) |l| {
        const at = std.mem.indexOf(u8, source, "texture2d<float> " ++ l[0] ++ " [[texture(") orelse return error.NotFound;
        const rest = source[at + ("texture2d<float> " ++ l[0] ++ " [[texture(").len ..];
        try std.testing.expectEqual(3 + l[1], try std.fmt.parseInt(c_int, rest[0..std.mem.indexOfScalar(u8, rest, ')').?], 10));
    }
    // For a picture in color, to texture 4 + i.
    const in_color = .{ .{ "color_bands", c.FC_LAYER_BANDS }, .{ "color_fine", c.FC_LAYER_FINE }, .{ "soft_red", c.FC_LAYER_SOFT }, .{ "soft_green", c.FC_LAYER_SOFT_GREEN }, .{ "soft_blue", c.FC_LAYER_SOFT_BLUE }, .{ "calm", c.FC_LAYER_CALM }, .{ "glow", c.FC_LAYER_GLOW }, .{ "glow_above", c.FC_LAYER_GLOW_ABOVE } };
    inline for (in_color) |l| {
        var buffer: [80]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, "texture2d<float> {s} [[texture({d})]]", .{ l[0], 4 + l[1] });
        try std.testing.expect(std.mem.indexOf(u8, source, text) != null);
    }
    try std.testing.expectEqual(10, c.FC_LAYERS);
}

test "threads that share pixels are as many as the shader expects" {
    try std.testing.expectEqual(c.FC_GROUP_ALONG, try constant("group_along"));
    try std.testing.expectEqual(c.FC_GROUP_ASIDE, try constant("group_aside"));
    try std.testing.expectEqual(@import("../pipeline/detail/filters.zig").Bell.most, try constant("most_reach"));
}

test "a broken layout is noticed" {
    const m = try metalFields(std.testing.allocator, "Screen");
    defer std.testing.allocator.free(m.fields);
    try std.testing.expectEqual(3, m.fields.len);
    try std.testing.expectEqualStrings("scale", m.fields[1].name);
    try std.testing.expectEqual(8, m.fields[1].offset);
    try std.testing.expectEqual(16, m.size);
    try std.testing.expectError(error.NotFound, constant("no_such_thing"));
    try std.testing.expectEqual(29, try count("max_masks + 1"));
}
