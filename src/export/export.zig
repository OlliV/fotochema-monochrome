//! Full-resolution output. Uses the same tone table as the viewer and the
//! scopes, so the file is what was on screen.
const std = @import("std");
const c = @import("c");
const mono = @import("../mono.zig");
const tone = @import("../tone.zig");
const masks = @import("../masks.zig");
const detail = @import("../detail.zig");
const heal = @import("../heal.zig");
const geo = @import("../geometry.zig");
const parallel = @import("../parallel.zig");
const files = @import("../files.zig");
const Edit = @import("../document.zig").Edit;
const Metadata = @import("../metadata.zig").Metadata;
const tags = @import("tags.zig");
const finish = @import("finish.zig");
const Field = @import("../vignette.zig").Field;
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
        };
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
        };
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
    const icc = &@import("icc.zig").grey_srgb;
    const encoded = switch (options.format) {
        .jxl => c.fc_jxl_encode(image.data.ptr, image.w, image.h, if (options.lossless) 100 else @min(options.quality, 99), options.lossless, exif.ptr, exif.len, xmp.ptr, xmp.len, &len),
        .tiff, .jpeg => c.fc_encode_image(image.data.ptr, image.w, image.h, @backingInt(options.format), options.quality, icc, icc.len, &len),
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
