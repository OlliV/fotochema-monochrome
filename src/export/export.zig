//! Full-resolution output. Uses the same tone table as the viewer and the
//! scopes, so the file is what was on screen.
const std = @import("std");
const c = @import("c");
const mono = @import("../mono.zig");
const tone = @import("../tone.zig");
const masks = @import("../tools/masks/masks.zig");
const detail = @import("../tools/detail.zig");
const heal = @import("../tools/heal/heal.zig");
const geo = @import("../tools/frame/geometry.zig");
const parallel = @import("../parallel.zig");
const files = @import("../files.zig");
const Edit = @import("../document.zig").Edit;
const Metadata = @import("../metadata.zig").Metadata;
const tags = @import("tags.zig");
const finish = @import("finish.zig");
const Field = @import("../tools/vignette.zig").Field;
const icc = @import("icc.zig");
const toning = @import("../tools/toning.zig");
const naming = @import("naming.zig");
const Text = @import("../tools/lens/correction.zig").Text;
pub const Image = finish.Image;

pub const Format = enum(c_int) {
    tiff = c.FC_FORMAT_TIFF,
    jxl = c.FC_FORMAT_JXL,
    jpeg = c.FC_FORMAT_JPEG,

    pub fn fromPath(path: []const u8) ?Format {
        const ext = std.fs.path.extension(path);
        inline for (.{ .{ ".tif", .tiff }, .{ ".tiff", .tiff }, .{ ".jxl", .jxl }, .{ ".jpg", .jpeg }, .{ ".jpeg", .jpeg } }) |e| {
            if (std.ascii.eqlIgnoreCase(ext, e[0])) return e[1];
        }
        return null;
    }

    pub fn extension(f: Format) []const u8 {
        return switch (f) {
            .tiff => ".tif",
            .jxl => ".jxl",
            .jpeg => ".jpg",
        };
    }
};

pub const Color = enum(c_int) {
    /// Greyscale files, but RGB for a picture with toning.
    if_toned = c.FC_COLOR_IF_TONED,
    /// Always greyscale, without the toning.
    never = c.FC_COLOR_NEVER,
};

pub const Options = struct {
    format: Format,
    quality: f32 = 90, // 1..100, ignored for TIFF
    lossless: bool = false, // JPEG XL only
    include: Metadata.Include = .{},
    resize: finish.Resize = .off,
    /// Pixels, megapixels or percent.
    size: f32 = 2048,
    enlarge: bool = false,
    sharpen: finish.Medium = .off,
    strength: finish.Strength = .standard,
    color: Color = .if_toned,
    place: naming.Place = .later,
    /// For `.folder`.
    folder: Text(1024) = .{},
    in_subfolder: bool = false,
    subfolder: Text(128) = Text(128).from("Exports").?,
    /// Of the file, without extension; see `naming`.
    pattern: Text(256) = Text(256).from(naming.default_pattern).?,
    existing: naming.Existing = .number,

    pub fn fromC(o: c.FcExportOptions) Options {
        return .{
            .format = choice(Format, o.format),
            .quality = std.math.clamp(o.quality, 1, 100),
            .lossless = o.lossless,
            .include = .{
                .info = o.include & c.FC_INCLUDE_INFO != 0,
                .location = o.include & c.FC_INCLUDE_LOCATION != 0,
                .copyright = o.include & c.FC_INCLUDE_COPYRIGHT != 0,
            },
            .resize = choice(finish.Resize, o.resize),
            .size = o.size,
            .enlarge = o.enlarge,
            .sharpen = choice(finish.Medium, o.sharpen),
            .strength = choice(finish.Strength, o.strength),
            .color = choice(Color, o.color),
            .place = choice(naming.Place, o.place),
            .folder = text(1024, &o.folder),
            .in_subfolder = o.in_subfolder,
            .subfolder = text(128, &o.subfolder),
            .pattern = text(256, &o.pattern),
            .existing = choice(naming.Existing, o.existing),
        };
    }
    fn text(comptime n: usize, s: []const u8) Text(n) {
        const used = s[0 .. std.mem.findScalar(u8, s, 0) orelse s.len];
        return Text(n).from(used[0..@min(used.len, n - 1)]) orelse .{};
    }
    fn cString(comptime n: usize, t: anytype) [n]u8 {
        var out: [n]u8 = @splat(0);
        const s = t.slice();
        @memcpy(out[0..@min(s.len, n - 1)], s[0..@min(s.len, n - 1)]);
        return out;
    }
    fn choice(comptime T: type, v: c_int) T {
        const all = comptime std.enums.values(T);
        for (all) |x| if (@backingInt(x) == v) return x;
        return all[0];
    }

    pub fn toC(o: Options) c.FcExportOptions {
        return .{
            .format = @backingInt(o.format),
            .quality = o.quality,
            .lossless = o.lossless,
            .include = (if (o.include.info) @as(c_int, c.FC_INCLUDE_INFO) else 0) | (if (o.include.location) @as(c_int, c.FC_INCLUDE_LOCATION) else 0) | (if (o.include.copyright) @as(c_int, c.FC_INCLUDE_COPYRIGHT) else 0),
            .resize = @backingInt(o.resize),
            .size = o.size,
            .enlarge = o.enlarge,
            .sharpen = @backingInt(o.sharpen),
            .strength = @backingInt(o.strength),
            .color = @backingInt(o.color),
            .place = @backingInt(o.place),
            .folder = cString(1024, o.folder),
            .in_subfolder = o.in_subfolder,
            .subfolder = cString(128, o.subfolder),
            .pattern = cString(256, o.pattern),
            .existing = @backingInt(o.existing),
        };
    }

    /// The same way of making files, but going where `place` sends them and
    /// named as these are.
    pub fn withPlace(o: Options, place: Options) Options {
        var r = o;
        inline for (.{ "place", "folder", "in_subfolder", "subfolder", "pattern", "existing" }) |f| @field(r, f) = @field(place, f);
        return r;
    }
};

/// Render the cropped picture. `source` is only read, so this is safe on a
/// worker thread while the edit goes on.
pub fn render(gpa: std.mem.Allocator, source: *const mono.Source, edit: Edit) !Image {
    // Straight from the system, as malloc holds on to large blocks that are
    // freed, and these are a few hundred megabytes.
    const pages = std.heap.page_allocator;
    const pixels = try pages.alloc(f16, @as(usize, source.info.width) * source.info.height);
    // Develop first, reframe second: interpolating finished tones cannot
    // produce the halos that interpolating transmittance does in dense areas.
    const toned = blk: {
        defer pages.free(pixels); // not needed for the rest, and large
        const even = try source.flatten(gpa, edit.flat.use());
        defer if (even) |f| f.deinit();
        try (if (even) |*f| &f.source else source).render(gpa, edit.source, edit.optics(), pixels);
        for (edit.heal) |spot| (try heal.apply(gpa, pixels, source.info.width, spot)).deinit(gpa);
        break :blk try develop(pages, pixels, source.info.width, edit);
    };
    defer pages.free(toned);
    return reframe(gpa, toned, source.info.width, source.info.height, edit);
}

/// Turn linear transmittance into finished tones. Those are not logarithmic, so
/// they need 32 bits: 16-bit floats leave only 2048 steps above middle grey.
fn develop(gpa: std.mem.Allocator, pixels: []const f16, src_w: usize, edit: Edit) ![]f32 {
    const curves = try gpa.create(masks.Curves);
    defer gpa.destroy(curves);
    curves.bake(edit.tone, edit.detail, edit.presence, &edit.masks);
    var layers: detail.Layers = .{ .gpa = gpa };
    defer layers.deinit();
    _ = try layers.update(pixels, src_w, edit.layers(), true);
    var raster: masks.Raster = .init(gpa, src_w, pixels.len / src_w, masks.Raster.detail);
    defer raster.deinit();
    if (edit.masks.readsTones()) raster.reading = .{ .guide = try .of(gpa, pixels, src_w), .tone = edit.tone };
    try raster.drawAll(&edit.masks);
    const toned = try gpa.alloc(f32, pixels.len);
    parallel.rows(pixels.len / src_w, Develop{ .curves = curves, .raster = &raster, .layers = &layers, .pixels = pixels, .toned = toned, .w = src_w }, Develop.run);
    return toned;
}

/// Crop, turn and straighten finished tones.
fn reframe(gpa: std.mem.Allocator, toned: []const f32, src_w: usize, src_h: usize, edit: Edit) !Image {
    const view = edit.view();
    const g = edit.geometry;
    const w: u32 = @intFromFloat(@max(1, @round(g.crop.width())));
    const h: u32 = @intFromFloat(@max(1, @round(g.crop.height())));
    const out = try gpa.alloc(u16, @as(usize, w) * h);
    parallel.rows(h, Reframe{
        .src = toned,
        .src_w = src_w,
        .src_h = src_h,
        .out = out,
        .w = w,
        .crop = g.crop,
        .map = view.mapping(),
        .vignette = edit.vignette.over(g.crop),
        .exact = g.angle == 0 and g.perspective.isNone() and !view.warp.active and !view.film.active,
    }, Reframe.run);
    return .{ .w = w, .h = h, .data = out };
}

const Develop = struct {
    curves: *const masks.Curves,
    raster: *const masks.Raster,
    layers: *const detail.Layers,
    pixels: []const f16,
    toned: []f32,
    w: usize,

    fn run(d: Develop, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (d.toned[y * d.w ..][0..d.w], d.pixels[y * d.w ..][0..d.w], 0..) |*out, t, x| {
            out.* = d.curves.eval(d.raster, d.layers, t, .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 });
        };
    }
};

const Reframe = struct {
    src: []const f32,
    src_w: usize,
    src_h: usize,
    out: []u16,
    w: usize,
    crop: geo.Rect,
    map: geo.Mapping,
    vignette: Field,
    /// With nothing to straighten or undistort, pixels are copied rather than interpolated.
    exact: bool,

    fn run(r: Reframe, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..r.w) |x| {
            const place: geo.Vec = .{
                .x = r.crop.x0 + @as(f32, @floatFromInt(x)) + 0.5,
                .y = r.crop.y0 + @as(f32, @floatFromInt(y)) + 0.5,
            };
            const p = r.map.apply(place);
            const v = if (r.exact) r.at(@floor(p.x), @floor(p.y)) else r.bicubic(p.x - 0.5, p.y - 0.5);
            r.out[y * r.w + x] = @intFromFloat(r.vignette.apply(std.math.clamp(v, 0, 1), place) * 65535 + 0.5);
        };
    }

    inline fn at(r: Reframe, x: f32, y: f32) f32 {
        const ix: usize = @intFromFloat(std.math.clamp(x, 0, @as(f32, @floatFromInt(r.src_w - 1))));
        const iy: usize = @intFromFloat(std.math.clamp(y, 0, @as(f32, @floatFromInt(r.src_h - 1))));
        return r.src[iy * r.src_w + ix];
    }

    inline fn bicubic(r: Reframe, x: f32, y: f32) f32 {
        const fx = @floor(x);
        const fy = @floor(y);
        const wx = mono.catmullRom(x - fx);
        const wy = mono.catmullRom(y - fy);
        var sum: f32 = 0;
        inline for (0..4) |j| {
            var row: f32 = 0;
            inline for (0..4) |i| row += wx[i] * r.at(fx + @as(f32, i) - 1, fy + @as(f32, j) - 1);
            sum += wy[j] * row;
        }
        return sum;
    }
};

/// The colours of a toned picture, three samples per pixel, or null if grey is
/// all there is to it.
pub fn colored(gpa: std.mem.Allocator, image: Image, edit: *const Edit, color: Color) !?[]u16 {
    if (color == .never or edit.toning.isNeutral()) return null;
    const table: toning.Table = .of(edit.toning);
    const out = try gpa.alloc(u16, image.data.len * 3);
    parallel.rows(image.h, Tone{ .table = &table, .grey = image, .out = out }, Tone.run);
    return out;
}

const Tone = struct {
    table: *const toning.Table,
    grey: Image,
    out: []u16,

    fn run(t: Tone, y0: usize, y1: usize) void {
        const w: usize = t.grey.w;
        for (t.grey.data[y0 * w .. y1 * w], y0 * w..) |v, i| {
            const rgb = t.table.apply(@as(f32, @floatFromInt(v)) / 65535);
            for (t.out[i * 3 ..][0..3], rgb) |*o, x| o.* = @intFromFloat(std.math.clamp(x, 0, 1) * 65535 + 0.5);
        }
    }
};

/// Render, encode and write. Returns the size of the file.
pub fn run(gpa: std.mem.Allocator, io: std.Io, source: *const mono.Source, edit: Edit, path: []const u8, options: Options) !usize {
    var image = try render(gpa, source, edit);
    defer gpa.free(image.data);
    try finish.scale(gpa, &image, finish.target(image.w, image.h, options.resize, options.size, options.enlarge));
    try finish.sharpen(gpa, &image, options.sharpen, options.strength);
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const info = edit.info.only(options.include);
    const size: tags.Size = .{ .w = image.w, .h = image.h };
    var exif: []const u8 = "";
    var xmp: []const u8 = "";
    if (options.format == .jxl and !info.isEmpty()) {
        exif = try tags.exifBlock(arena, &info, size);
        xmp = try tags.xmp(arena, &info);
    }
    var len: usize = 0;
    // Last of all, so that everything before it only has grey to deal with.
    const pages = std.heap.page_allocator;
    const rgb = try colored(pages, image, &edit, options.color);
    defer if (rgb) |x| pages.free(x);
    const samples = rgb orelse image.data;
    const channels: c_int = if (rgb != null) 3 else 1;
    const profile: []const u8 = if (rgb != null) &icc.srgb else &icc.grey_srgb;
    const encoded = switch (options.format) {
        .jxl => c.fc_jxl_encode(samples.ptr, image.w, image.h, channels, if (options.lossless) 100 else @min(options.quality, 99), options.lossless, exif.ptr, exif.len, xmp.ptr, xmp.len, &len),
        .tiff, .jpeg => c.fc_encode_image(samples.ptr, image.w, image.h, channels, @backingInt(options.format), options.quality, profile.ptr, profile.len, &len),
    };
    if (encoded == null) return error.EncodingFailed;
    defer std.c.free(encoded);
    var file: []const u8 = encoded[0..len];
    if (!info.isEmpty()) switch (options.format) {
        .jxl => {}, // has it already
        .tiff => file = try tags.addToTiff(arena, file, &info, size),
        .jpeg => file = try tags.addToJpeg(arena, file, &info, size),
    };
    try files.writeAtomic(io, path, file);
    return file.len;
}

// ---------------------------------------------------------------- tests

test "unrotated export copies pixels exactly, oriented and cropped" {
    const gpa = std.testing.allocator;
    const w = 12;
    const h = 8;
    var pixels: [w * h]f16 = undefined;
    for (&pixels, 0..) |*p, i| p.* = 0.02 + 0.008 * @as(f16, @floatFromInt(i));
    var edit: Edit = .{ .geometry = .init(w, h, 0) };
    edit.geometry.flipHorizontal();
    edit.geometry.rotateClockwise();
    edit.geometry.crop = .{ .x0 = -3, .y0 = -4, .x1 = 2, .y1 = 6 };
    const toned = try develop(gpa, &pixels, w, edit);
    defer gpa.free(toned);
    const image = try reframe(gpa, toned, w, h, edit);
    defer gpa.free(image.data);
    try std.testing.expectEqual(@as(u32, 5), image.w);
    try std.testing.expectEqual(@as(u32, 10), image.h);
    for (0..image.h) |y| for (0..image.w) |x| {
        const p = edit.geometry.toSource(.{ .x = -3 + @as(f32, @floatFromInt(x)) + 0.5, .y = -4 + @as(f32, @floatFromInt(y)) + 0.5 });
        const t = pixels[@as(usize, @intFromFloat(p.y)) * w + @as(usize, @intFromFloat(p.x))];
        const want = tone.apply(edit.tone, t) * 65535;
        try std.testing.expectApproxEqAbs(want, @as(f32, @floatFromInt(image.data[y * image.w + x])), 4);
    };
}

test "straightened export reproduces a smooth ramp" {
    const gpa = std.testing.allocator;
    const n = 64;
    const pixels = try gpa.alloc(f16, n * n);
    defer gpa.free(pixels);
    for (pixels, 0..) |*p, i| p.* = @floatCast(std.math.pow(f32, 10, -0.2 - 0.02 * @as(f32, @floatFromInt(i % n))));
    var edit: Edit = .{ .geometry = .init(n, n, 0), .tone = .{ .toe = 0, .shoulder = 0 } };
    edit.geometry.straighten(10, edit.geometry.crop);
    const toned = try develop(gpa, pixels, n, edit);
    defer gpa.free(toned);
    const image = try reframe(gpa, toned, n, n, edit);
    defer gpa.free(image.data);
    for (4..image.h - 4) |y| for (4..image.w - 4) |x| {
        const p = edit.geometry.toSource(.{
            .x = edit.geometry.crop.x0 + @as(f32, @floatFromInt(x)) + 0.5,
            .y = edit.geometry.crop.y0 + @as(f32, @floatFromInt(y)) + 0.5,
        });
        const want = (0.2 + 0.02 * (p.x - 0.5)) / 1.6;
        try std.testing.expectApproxEqAbs(want, @as(f32, @floatFromInt(image.data[y * image.w + x])) / 65535, 2e-3);
    };
}

test "only a toned picture is exported in colour" {
    const gpa = std.testing.allocator;
    var data = [_]u16{ 0, 20000, 40000, 65535 };
    const image: Image = .{ .w = 2, .h = 2, .data = &data };
    var edit: Edit = .{};
    try std.testing.expectEqual(null, try colored(gpa, image, &edit, .if_toned));
    edit.toning.balance = 0.5; // has nothing to work on
    try std.testing.expectEqual(null, try colored(gpa, image, &edit, .if_toned));
    edit.toning = toning.looks[1].toning;
    try std.testing.expectEqual(null, try colored(gpa, image, &edit, .never));
    const rgb = (try colored(gpa, image, &edit, .if_toned)).?;
    defer gpa.free(rgb);
    try std.testing.expectEqual(12, rgb.len);
    for (rgb[0..3]) |v| try std.testing.expect(v < 10);
    for (rgb[9..12]) |v| try std.testing.expect(v > 65525);
    try std.testing.expect(rgb[6] > 40000 and rgb[8] < 40000); // warm
}
