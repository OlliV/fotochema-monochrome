//! Full-resolution output. Uses the same tone table as the viewer and the
//! scopes, so the file is what was on screen.
const std = @import("std");
const c = @import("c");
const sensor = @import("../../resources/sensor/source.zig");
const colors = @import("../../pipeline/color/color.zig");
const modes = @import("../../document/modes.zig");
const tone = @import("../../pipeline/tone/tone.zig");
const calming = @import("../../pipeline/color/noise/calm.zig");
const heal = @import("../../pipeline/repair/heal.zig");
const mottle = @import("../../pipeline/monochrome/mottle.zig");
const denoiser = @import("../../pipeline/color/noise/denoiser.zig");
const Progress = @import("../../core/progress.zig").Progress;
const parallel = @import("../../core/parallel.zig");
const files = @import("../../core/files.zig");
const Edit = @import("../../document/edits/edit.zig").Edit;
const Metadata = @import("../../resources/metadata/metadata.zig").Metadata;
const tags = @import("tags.zig");
const finish = @import("finish.zig");
const icc = @import("../../core/color_science/icc.zig");
const toning = @import("../../pipeline/monochrome/toning.zig");
const naming = @import("naming.zig");
const Text = @import("../../core/text.zig").Text;
const simd = @import("../../core/simd.zig");
const fwg = @import("../../core/color_science/fwg.zig");
const srgb = @import("../../core/color_science/srgb.zig");
const hdr = @import("../../pipeline/tone/hdr.zig");
const gain = @import("gain.zig");
const Flattened = @import("../../resources/sensor/flatten.zig").Flattened;
const contrast = @import("../../pipeline/color/contrast.zig");
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const Cover = @import("../../pipeline/color/finish.zig").Cover;
const InColors = @import("../../pipeline/detail/in_colors.zig").InColors;
const ColorCurves = @import("../../pipeline/color/curves.zig").Curves;
const Finish = @import("../../pipeline/color/finish.zig").Finish;
const Layers = @import("../../pipeline/detail/layers.zig").Layers;
const Raster = @import("../../pipeline/masks/raster.zig").Raster;
const Curves = @import("../../pipeline/monochrome/curves.zig").Curves;
const developing = @import("../../pipeline/monochrome/develop.zig");
const Area = @import("../../core/geometry/area.zig").Area;
const Brighten = @import("reframe.zig").Brighten;
const reframing = @import("reframe.zig");
const Reach = @import("reframe.zig").Reach;
const Reframe = @import("reframe.zig").Reframe;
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

/// How JPEG XL files of pictures with HDR on have it.
pub const JxlHdr = enum(c_int) {
    off = c.FC_JXL_HDR_OFF,
    /// The normal picture, and a gain map that few programs know.
    map = c.FC_JXL_HDR_MAP,
    /// In place of the normal picture. Programs without HDR make it darker.
    only = c.FC_JXL_HDR_ONLY,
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
    /// Of pictures in color. Toned ones are in sRGB, which has all of their colors.
    gamut: fwg.Gamut = .srgb,
    /// JPEG only, for pictures that have it on: a gain map next to the picture.
    hdr: bool = true,
    jxl_hdr: JxlHdr = .off,
    place: naming.Place = .later,
    /// For `.folder`.
    folder: Text(1024) = .{},
    in_subfolder: bool = false,
    subfolder: Text(128) = Text(128).from("Exports").?,
    /// Of the file, without extension; see `naming`.
    pattern: Text(256) = Text(256).from(naming.default_pattern).?,
    existing: naming.Existing = .number,

    fn wantsHdr(o: *const Options) bool {
        return switch (o.format) {
            .jpeg => o.hdr,
            .jxl => o.jxl_hdr != .off,
            .tiff => false,
        };
    }

    /// Whether the file is the picture in HDR, without the normal one.
    fn hdrOnly(o: *const Options) bool {
        return o.format == .jxl and o.jxl_hdr == .only;
    }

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
            .gamut = choice(fwg.Gamut, o.gamut),
            .hdr = o.hdr,
            .jxl_hdr = choice(JxlHdr, o.jxl_hdr),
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
            .gamut = @backingInt(o.gamut),
            .hdr = o.hdr,
            .jxl_hdr = @backingInt(o.jxl_hdr),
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
pub fn render(gpa: std.mem.Allocator, source: *const sensor.Source, edit: Edit) !Image {
    return (try renderBoth(gpa, source, edit, false)).image;
}

const Both = struct {
    image: Image,
    /// The same in HDR, with its light divided by 2 to the power of `limit` to
    /// fit. If wanted, and the picture has it on.
    bright: ?Image = null,
    limit: f32 = 0,
    /// How many stops shadows get darker at most.
    dim: f32 = 0,
};

fn renderBoth(gpa: std.mem.Allocator, source: *const sensor.Source, given: Edit, want_hdr: bool) !Both {
    const edit = given.drawn();
    if (modes.of(edit.medium).channels == .three) return .{ .image = try inGrey(gpa, source, edit) };
    // Straight from the system, as malloc holds on to large blocks that are
    // freed, and these are a few hundred megabytes.
    const pages = std.heap.page_allocator;
    const src_w: usize = source.info.width;
    const src_h: usize = source.info.height;
    const pixels = try pages.alloc(f16, src_w * src_h);
    // Only what the crop reads from is developed.
    const area = try reframing.reach(gpa, src_w, src_h, edit);
    // Develop first, reframe second: interpolating finished tones cannot
    // produce the halos that interpolating transmittance does in dense areas.
    const shine: ?[]f16 = if (want_hdr and edit.hdr.enabled) try pages.alloc(f16, area.w * area.h) else null;
    defer if (shine) |s| pages.free(s);
    var how: [4]f32 = hdr.none;
    const toned = blk: {
        defer pages.free(pixels); // not needed for the rest, and large
        const even = try source.flatten(gpa, edit.flat.use());
        defer if (even) |f| f.deinit();
        try (if (even) |*f| &f.source else source).render(gpa, edit.source, edit.optics(), pixels);
        const flecks: mottle.Use = edit.flecks();
        if (flecks.amount > 0) {
            const found = try mottle.find(gpa, pixels, src_w, flecks.negative);
            defer found.deinit(gpa);
            try mottle.apply(gpa, found, flecks.amount, pixels, pixels, src_w);
        }
        for (edit.heal) |spot| (try heal.apply(gpa, pixels, src_w, spot)).deinit(gpa);
        break :blk try developing.developBoth(pages, pixels, src_w, edit, area, shine, &how);
    };
    defer pages.free(toned);
    const image = try reframing.reframe(gpa, toned, src_w, src_h, area, edit);
    const s = shine orelse return .{ .image = image };
    errdefer gpa.free(image.data);
    const bright = try gpa.alloc(u16, image.data.len);
    const limit = @max(edit.hdr.stops, 0);
    // The vignette is in the tones by now, so what it made darker is left alone.
    const job: Brighten = .{ .r = .of(edit, &.{}, src_w, src_h, area, &.{}), .shine = s, .how = how, .dim = hdr.dimming(edit.hdr, std.math.inf(f32)), .limit = limit, .in = image.data, .out = bright };
    parallel.balanced(image.h, job, Brighten.run);
    return .{ .image = image, .bright = .{ .w = image.w, .h = image.h, .data = bright }, .limit = limit, .dim = job.dim };
}

/// Render the cropped picture in color, as an image for each of red, green and blue.
pub fn renderColors(gpa: std.mem.Allocator, source: *const sensor.Source, edit: Edit, gamut: fwg.Gamut) ![3]Image {
    return (try renderColorsBoth(gpa, source, edit, gamut, false)).rgb;
}

const BothColors = struct {
    rgb: [3]Image,
    /// What HDR changes, if it is wanted, and the picture has it on and anything for it.
    gains: ?gain.Colors = null,
};

fn renderColorsBoth(gpa: std.mem.Allocator, source: *const sensor.Source, given: Edit, gamut: fwg.Gamut, want_hdr: bool) !BothColors {
    const edit = given.drawn();
    const pages = std.heap.page_allocator;
    const w: usize = source.info.width;
    const h: usize = source.info.height;
    const area = try reframing.reach(gpa, w, h, edit);
    const n = area.w * area.h;
    // Each is freed as soon as it isn't needed for the rest, as they are large.
    var parts: [3][]f32 = @splat(&.{});
    defer for (parts) |part| pages.free(part);
    for (&parts) |*part| part.* = try pages.alloc(f32, n);
    var out: BothColors = .{ .rgb = undefined };
    {
        var planes: colors.Planes = @splat(&.{});
        defer for (planes) |plane| pages.free(plane);
        for (&planes) |*plane| plane.* = try pages.alloc(f16, w * h);
        var raster: Raster = .init(gpa, w, h, Raster.detail);
        defer raster.deinit();
        {
            const even = try source.flatten(gpa, edit.flat.use());
            defer if (even) |f| f.deinit();
            const lit = if (even) |*f| &f.source else source;
            if (edit.masks.readsTones()) {
                // Masks go by the tones in monochrome, as on the screen.
                try lit.render(gpa, edit.rendered().source, edit.optics(), planes[0]);
                for (edit.rendered().heal) |spot| (try heal.apply(gpa, planes[0], w, spot)).deinit(gpa);
                raster.reading = .{ .guide = try .of(gpa, planes[0], w), .tone = edit.tone };
            }
            if (try withoutNoise(gpa, source, &edit)) |clean| {
                defer clean.deinit();
                const clean_even = try clean.source.flatten(gpa, edit.flat.use());
                defer if (clean_even) |f| f.deinit();
                colors.scan(gpa, if (clean_even) |*f| &f.source else &clean.source, &edit, planes);
            } else colors.scan(gpa, lit, &edit, planes);
        }
        for (edit.rendered().heal) |spot| for (try heal.applyColors(gpa, planes, w, spot)) |p| p.deinit(gpa);
        var last: Finish = .of(source, &edit);
        last.gamut = gamut;
        if (edit.masks.readsColors()) raster.reading.setHues(gpa, try .of(gpa, &last, f16, .{ planes[0], planes[1], planes[2] }, w, Raster.detail, 1));
        try raster.drawAll(&edit.masks);
        const dim = hdr.dimming(edit.hdr, std.math.inf(f32));
        const shines = want_hdr and last.hdr_stops > 0 and (dim > 0 or last.goesAbove());
        // Grain is found in the scan as it is, as on the screen.
        const calms = shines and last.shine != null and edit.hdr.smooth > 0;
        var calm: calming.Calm = if (calms) try .of(gpa, .{ planes[0], planes[1], planes[2] }, w, edit.tone.invert) else .{};
        defer calm.deinit(gpa);
        var as_scanned: colors.Planes = @splat(&.{});
        defer for (as_scanned) |plane| pages.free(plane);
        if (calms and contrast.layersFor(&edit).any) for (&as_scanned, planes) |*copy, plane| {
            copy.* = try pages.dupe(f16, plane);
        };
        // From the same small copy as on the screen, so that both glow alike.
        var glows = try glowsOf(gpa, planes, w, &last, &edit, &raster);
        defer if (glows) |*g| g.deinit(gpa);
        if (glows) |*g| last.glows = g;
        try contrast.applyDetail(gpa, planes, w, &last, &edit, &raster, .{ .x0 = area.x0, .y0 = area.y0, .x1 = area.x0 + area.w, .y1 = area.y0 + area.h });
        const cover: Cover = .{ .raster = &raster };
        if (shines) try last.run(gpa, f16, f32, planes, w, area.x0, area.y0, parts, area.w, cover) else try finishAll(gpa, &last, &planes, w, area, parts, cover);
        out.rgb = try reframeAll(gpa, &parts, w, h, area, edit, !shines);
        errdefer for (out.rgb) |image| gpa.free(image.data);
        if (shines) {
            const before = if (as_scanned[0].len > 0) as_scanned else planes;
            const grain: Finish.Grain = .{ .calm = &calm, .planes = .{ before[0], before[1], before[2] }, .smooth = edit.hdr.smooth };
            try last.runAbove(gpa, f16, planes, w, area.x0, area.y0, parts, area.w, cover, if (calms) grain else null);
            for ([_]*colors.Planes{ &planes, &as_scanned }) |all| for (all) |*plane| {
                pages.free(plane.*);
                plane.* = &.{};
            };
            // The vignette knows nothing above white, so it comes afterwards.
            var bare = edit;
            bare.vignette.edges = 0;
            const bright = try reframeAll(gpa, &parts, w, h, area, bare, true);
            const job: Compare = .{ .r = .of(edit, &.{}, w, h, area, &.{}), .rgb = out.rgb, .bright = bright, .dim = dim, .stops = last.hdr_stops };
            parallel.balanced(bright[0].h, job, Compare.run);
            out.gains = .{ .planes = bright, .stops = last.hdr_stops };
        }
    }
    return out;
}

/// What *Halation* and *Bloom* add, as `drawColors` in `src/document/coloring.zig` has it.
fn glowsOf(gpa: std.mem.Allocator, planes: colors.Planes, w: usize, f: *const Finish, edit: *const Edit, raster: *const Raster) !?Finish.Glows {
    if (!f.film_look.glows()) return null;
    const h = planes[0].len / w;
    var small: [3]Proxy = undefined;
    var made: usize = 0;
    defer for (small[0..made]) |*p| p.deinit(gpa);
    for (&small, planes) |*p, plane| {
        p.* = try .init(gpa, w, h);
        made += 1;
        p.update(plane, w, 0, h);
    }
    const in: [3][]f32 = .{ small[0].data, small[1].data, small[2].data };
    const cover: Cover = .{ .raster = raster, .step = Proxy.factor };
    if (contrast.hasPresence(edit)) {
        var layers: InColors = try .fromSmall(gpa, in, f.full, small[0].w, @floatFromInt(w), contrast.tonesFor(f, edit));
        defer layers.deinit();
        contrast.changeArea(f32, in, &layers, small[0].w, f, edit, cover, .{ .x1 = small[0].w, .y1 = small[0].h });
    }
    const curves = try gpa.alloc(ColorCurves, 1 + f.masks.len);
    defer gpa.free(curves);
    ColorCurves.bakeAll(curves, f);
    return f.glowsOf(gpa, curves, in, small[0].w, cover);
}

/// The source with its noise taken away, as on the screen. Null if none is to be.
fn withoutNoise(gpa: std.mem.Allocator, source: *const sensor.Source, edit: *const Edit) !?Flattened {
    const use = edit.grain();
    if (use.isNone()) return null;
    var progress: Progress = .{};
    const found = try denoiser.find(gpa, source, use, &progress) orelse return null;
    defer found.deinit();
    return try found.without(source, use);
}

/// Finishes `area` of the scan from the bottom up, and frees what is done with of it on the
/// way, so that it and the larger result are never there as a whole.
fn finishAll(gpa: std.mem.Allocator, f: *const Finish, planes: *colors.Planes, w: usize, area: Area, out: [3][]f32, cover: Cover) !void {
    const curves = try gpa.alloc(ColorCurves, 1 + f.masks.len);
    defer gpa.free(curves);
    ColorCurves.bakeAll(curves, f);
    const pages = std.heap.page_allocator;
    const step = @max(64, area.h / 8 + 1);
    var end = area.h;
    while (end > 0) {
        const from = end -| step;
        var part = out;
        for (&part) |*o| o.* = o.*[from * area.w .. end * area.w];
        f.runWith(curves, f16, f32, .{ planes[0], planes[1], planes[2] }, w, area.x0, area.y0 + from, part, area.w, cover);
        end = from;
        const left = (area.y0 + from) * w;
        for (planes) |*plane| if (left == 0) {
            pages.free(plane.*);
            plane.* = &.{};
        } else if (pages.resize(plane.*, left)) {
            plane.* = plane.*[0..left];
        };
    }
    for (planes) |*plane| {
        pages.free(plane.*);
        plane.* = &.{};
    }
}

/// With `free` each of `toned` is freed once it was used.
fn reframeAll(gpa: std.mem.Allocator, toned: *[3][]f32, w: usize, h: usize, area: Area, edit: Edit, free: bool) ![3]Image {
    var out: [3]Image = undefined;
    var made: usize = 0;
    errdefer for (out[0..made]) |image| gpa.free(image.data);
    for (&out, toned) |*image, *plane| {
        image.* = try reframing.reframe(gpa, plane.*, w, h, area, edit);
        made += 1;
        if (free) {
            std.heap.page_allocator.free(plane.*);
            plane.* = &.{};
        }
    }
    return out;
}

/// Turns the picture in HDR into how many stops brighter it is than the normal one.
/// The vignette and dimmed shadows are as in `color_fragment`.
const Compare = struct {
    r: Reframe,
    rgb: [3]Image,
    bright: [3]Image,
    dim: f32,
    stops: f32,

    fn run(j: Compare, y0: usize, y1: usize) void {
        const most = @exp2(j.stops);
        for (y0..y1) |y| for (0..j.r.w) |x| {
            const i = y * j.r.w + x;
            const place = j.r.place(x, y);
            var light: [3]f32 = undefined;
            var top: f32 = 0;
            for (&light, j.bright) |*v, image| {
                var l = srgb.toLight(@as(f32, @floatFromInt(image.data[i])) / 65535) * most;
                if (j.r.vignette.stops != 0) {
                    const t = srgb.toTone(l);
                    // What is above white gets no brighter.
                    const edged = j.r.vignette.apply(t, place);
                    l = srgb.toLight(if (t > 1) @min(edged, t) else edged);
                }
                top = @max(top, l);
                v.* = l;
            }
            const dimmer = if (j.dim > 0) hdr.dimmed(j.dim, srgb.toTone(top)) else 1;
            for (light, j.rgb, j.bright) |v, normal, image| {
                image.data[i] = gain.Colors.encode(srgb.toLight(@as(f32, @floatFromInt(normal.data[i])) / 65535), v * dimmer);
            }
        };
    }
};

/// A picture in color for what only knows grey.
fn inGrey(gpa: std.mem.Allocator, source: *const sensor.Source, edit: Edit) !Image {
    const rgb = try renderColors(gpa, source, edit, .srgb);
    defer for (rgb[1..]) |image| gpa.free(image.data);
    const Work = struct {
        rgb: [3]Image,
        fn run(j: @This(), y0: usize, y1: usize) void {
            const w: usize = j.rgb[0].w;
            for (y0 * w..y1 * w) |i| {
                var v: [3]f32 = undefined;
                for (&v, j.rgb) |*o, image| o.* = @as(f32, @floatFromInt(image.data[i])) / 65535;
                j.rgb[0].data[i] = @intFromFloat(std.math.clamp(colors.greyOf(v), 0, 1) * 65535 + 0.5);
            }
        }
    };
    parallel.balanced(rgb[0].h, Work{ .rgb = rgb }, Work.run);
    return rgb[0];
}

/// The colors of a toned picture, three samples per pixel, or null if grey is
/// all there is to it. Pictures in color have none, whatever is left over
/// from when they were monochrome.
pub fn colored(gpa: std.mem.Allocator, image: Image, edit: *const Edit, color: Color) !?[]u16 {
    if (color == .never or !modes.of(edit.medium).has(.toning) or edit.toning.isNeutral()) return null;
    const table: toning.Table = .of(edit.toning);
    const out = try gpa.alloc(u16, image.data.len * 3);
    parallel.balanced(image.h, Tone{ .table = &table, .grey = image, .out = out }, Tone.run);
    return out;
}

/// Grey as three samples per pixel.
fn spread(gpa: std.mem.Allocator, image: Image) ![]u16 {
    const out = try gpa.alloc(u16, image.data.len * 3);
    for (image.data, 0..) |v, i| out[i * 3 ..][0..3].* = @splat(v);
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

/// Three samples per pixel, of an image for each color.
pub fn interleaved(gpa: std.mem.Allocator, rgb: *const [3]Image) ![]u16 {
    const out = try gpa.alloc(u16, 3 * rgb[0].data.len);
    const Work = struct {
        rgb: *const [3]Image,
        out: []u16,
        fn run(j: @This(), y0: usize, y1: usize) void {
            const w: usize = j.rgb[0].w;
            for (y0 * w..y1 * w) |i| j.out[i * 3 ..][0..3].* = .{ j.rgb[0].data[i], j.rgb[1].data[i], j.rgb[2].data[i] };
        }
    };
    parallel.balanced(rgb[0].h, Work{ .rgb = rgb, .out = out }, Work.run);
    return out;
}

/// `run` for a picture in color.
fn runColors(gpa: std.mem.Allocator, io: std.Io, source: *const sensor.Source, edit: Edit, path: []const u8, options: Options) !usize {
    const both = try renderColorsBoth(gpa, source, edit, options.gamut, options.wantsHdr());
    var rgb = both.rgb;
    defer for (rgb) |image| gpa.free(image.data);
    const to = finish.target(rgb[0].w, rgb[0].h, options.resize, options.size, options.enlarge);
    for (&rgb) |*image| {
        try finish.scale(gpa, image, to);
        try finish.sharpen(gpa, image, options.sharpen, options.strength);
    }
    var map: ?gain.Map = null;
    defer if (map) |m| m.deinit(gpa);
    if (both.gains) |found| {
        var gains = found;
        defer gains.deinit(gpa);
        for (&gains.planes) |*image| try finish.scaleMap(gpa, image, to);
        map = try gains.map(gpa, rgb);
    }
    const pages = std.heap.page_allocator;
    var samples = try interleaved(pages, &rgb);
    defer pages.free(samples);
    const size: tags.Size = .{ .w = rgb[0].w, .h = rgb[0].h };
    for (&rgb) |*image| {
        gpa.free(image.data);
        image.data = &.{};
    }
    var arena: std.heap.ArenaAllocator = .init(pages);
    defer arena.deinit();
    const info = edit.info.only(options.include);
    var peak: f32 = 0;
    if (map) |m| if (options.hdrOnly()) {
        const bright = try m.apply(pages, samples);
        pages.free(samples);
        samples = bright;
        peak = m.peak();
    };
    const file = try encodeWith(arena.allocator(), samples, size, .{ .rgb = options.gamut }, peak, map, &info, options);
    defer file.deinit();
    return file.write(io, path);
}

/// A file as it is written. It is as large as the picture if it is a TIFF, so it isn't copied.
const File = struct {
    parts: [2][]const u8,
    /// The encoder's own memory, and that from malloc.
    owner: ?*anyopaque = null,
    bytes: ?[*]u8 = null,

    fn deinit(f: File) void {
        c.fc_encoded_free(f.owner);
        std.c.free(f.bytes);
    }

    fn write(f: File, io: std.Io, path: []const u8) !usize {
        try files.writeAllAtomic(io, path, &f.parts);
        return f.parts[0].len + f.parts[1].len;
    }
};

/// `encode`, with the map unless the picture itself is in HDR.
fn encodeWith(arena: std.mem.Allocator, samples: []const u16, size: tags.Size, kind: Samples, peak: f32, map: ?gain.Map, info: *const Metadata, options: Options) !File {
    const m = map orelse return encode(arena, samples, size, kind, peak, "", info, options);
    if (options.hdrOnly()) return encode(arena, samples, size, kind, peak, "", info, options);
    const channels: c_int = @intCast(m.channels);
    const profile: []const u8 = if (m.channels == 1) &icc.grey_srgb else &icc.srgb;
    var len: usize = 0;
    const encoded = switch (options.format) {
        .jxl => c.fc_jxl_encode_map(m.image.data.ptr, m.image.w, m.image.h, channels, @min(options.quality, 99), options.lossless, &len),
        .jpeg => c.fc_encode_image(m.image.data.ptr, m.image.w, m.image.h, channels, @backingInt(options.format), options.quality, profile.ptr, profile.len, &len, null),
        .tiff => unreachable, // has no HDR
    };
    if (encoded == null) return error.EncodingFailed;
    defer std.c.free(encoded);
    if (options.format == .jxl) return encode(arena, samples, size, kind, 0, try gain.bundle(arena, encoded[0..len], m), info, options);
    const picture = try encode(arena, samples, size, kind, 0, "", info, options);
    defer picture.deinit();
    return .{ .parts = .{ try gain.join(arena, picture.parts[0], encoded[0..len], m), "" } };
}

/// Render, encode and write. Returns the size of the file.
pub fn run(gpa: std.mem.Allocator, io: std.Io, source: *const sensor.Source, edit: Edit, path: []const u8, options: Options) !usize {
    if (modes.of(edit.medium).channels == .three and options.color != .never) return runColors(gpa, io, source, edit, path, options);
    const both = try renderBoth(gpa, source, edit, options.wantsHdr());
    var image = both.image;
    defer gpa.free(image.data);
    const to = finish.target(image.w, image.h, options.resize, options.size, options.enlarge);
    var map: ?gain.Map = null;
    defer if (map) |m| m.deinit(gpa);
    {
        // Both are made smaller as light, and only then compared.
        var bright = both.bright;
        defer if (bright) |b| gpa.free(b.data);
        try finish.scale(gpa, &image, to);
        if (bright) |*b| {
            try finish.scale(gpa, b, to);
            map = try .of(gpa, image, b.*, both.limit, both.dim);
        }
    }
    try finish.sharpen(gpa, &image, options.sharpen, options.strength);
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const info = edit.info.only(options.include);
    const size: tags.Size = .{ .w = image.w, .h = image.h };
    // Last of all, so that everything before it only has grey to deal with.
    const pages = std.heap.page_allocator;
    const hdr_only = options.hdrOnly();
    // macOS shows no HDR for greyscale files.
    var rgb = try colored(pages, image, &edit, options.color) orelse if (map != null and !hdr_only) try spread(pages, image) else null;
    defer if (rgb) |x| pages.free(x);
    var peak: f32 = 0;
    if (map) |m| if (hdr_only) {
        const bright = try m.apply(pages, rgb orelse image.data);
        if (rgb) |x| pages.free(x);
        rgb = bright;
        peak = m.peak();
    };
    const file = try encodeWith(arena, rgb orelse image.data, size, if (rgb != null) .{ .rgb = .srgb } else .grey, peak, map, &info, options);
    defer file.deinit();
    return file.write(io, path);
}

const Samples = union(enum) { grey, rgb: fwg.Gamut };

/// A file with its metadata, of grey or of red, green and blue. `peak` and `box`
/// are for HDR in JPEG XL.
fn encode(arena: std.mem.Allocator, samples: []const u16, size: tags.Size, kind: Samples, peak: f32, box: []const u8, info: *const Metadata, options: Options) !File {
    var exif: []const u8 = "";
    var xmp: []const u8 = "";
    if (options.format == .jxl and !info.isEmpty()) {
        exif = try tags.exifBlock(arena, info, size);
        xmp = try tags.xmp(arena, info);
    }
    var len: usize = 0;
    const channels: c_int = if (kind == .grey) 1 else 3;
    const profile: []const u8 = switch (kind) {
        .grey => &icc.grey_srgb,
        .rgb => |gamut| switch (gamut) {
            .srgb => &icc.srgb,
            .display_p3 => &icc.display_p3,
        },
    };
    const p3 = std.meta.eql(kind, .{ .rgb = .display_p3 });
    var owner: ?*anyopaque = null;
    const encoded = switch (options.format) {
        .jxl => c.fc_jxl_encode(samples.ptr, size.w, size.h, channels, p3, peak, if (options.lossless) 100 else @min(options.quality, 99), options.lossless, exif.ptr, exif.len, xmp.ptr, xmp.len, box.ptr, box.len, &len),
        .tiff, .jpeg => c.fc_encode_image(samples.ptr, size.w, size.h, channels, @backingInt(options.format), options.quality, profile.ptr, profile.len, &len, &owner),
    };
    if (encoded == null) return error.EncodingFailed;
    const bytes: []u8 = encoded[0..len];
    var file: File = .{ .parts = .{ bytes, "" }, .owner = owner, .bytes = if (owner == null) encoded else null };
    errdefer file.deinit();
    if (!info.isEmpty()) switch (options.format) {
        .jxl => {}, // has it already
        .tiff => file.parts[1] = try tags.addToTiff(arena, bytes, info, size),
        .jpeg => file.parts[0] = try tags.addToJpeg(arena, bytes, info, size),
    };
    return file;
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
    const toned = try developing.develop(gpa, &pixels, w, edit, .whole(w, h));
    defer gpa.free(toned);
    const image = try reframing.reframe(gpa, toned, w, h, .whole(w, h), edit);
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
    const toned = try developing.develop(gpa, pixels, n, edit, .whole(n, n));
    defer gpa.free(toned);
    const image = try reframing.reframe(gpa, toned, n, n, .whole(n, n), edit);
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

test "only a toned picture is exported in color" {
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
    var other = edit;
    other.medium = .color_film;
    try std.testing.expectEqual(null, try colored(gpa, image, &other, .if_toned));
    defer gpa.free(rgb);
    try std.testing.expectEqual(12, rgb.len);
    for (rgb[0..3]) |v| try std.testing.expect(v < 10);
    for (rgb[9..12]) |v| try std.testing.expect(v > 65525);
    try std.testing.expect(rgb[6] > 40000 and rgb[8] < 40000); // warm
}

/// Edits that go through every branch of developing: masks of each kind of
/// grade, fog, every kind of detail, positives as well.
fn testEdits(w: f32, h: f32) [4]Edit {
    var all: [4]Edit = @splat(.{ .geometry = .init(w, h, 0) });
    all[1].presence = .{ .texture = 0.4, .clarity = -0.3, .dehaze = 0.5 };
    all[1].detail = .{ .sharpen = 0.7, .blur = 0.3, .keep_edges = 0.5, .masking = 0.3 };
    all[2] = all[1];
    all[2].presence.dehaze = -0.2;
    all[2].tone.invert = false;
    for (all[2..]) |*e| {
        _ = e.masks.append(.{ .shape = .{ .linear = .{ .from = .{ .x = 0, .y = h * 0.2 }, .to = .{ .x = w * 0.3, .y = h * 0.7 } } }, .grade = .{ .exposure = 0.5, .clarity = 0.6, .dehaze = -0.4, .fog = 0.1, .sharpen = -0.5 } });
        _ = e.masks.append(.{ .shape = .{ .radial = .{ .center = .{ .x = w / 2, .y = h / 2 }, .axis = .{ .x = w / 4, .y = 0 }, .other = h / 5 } }, .invert = true, .grade = .{ .texture = -0.6, .contrast = 0.3, .dehaze = 0.8, .blur = 0.4 } });
    }
    all[3].tone.base = -0.9;
    all[3].presence = .{ .clarity = 0.5 };
    return all;
}

fn testPixels(gpa: std.mem.Allocator, w: usize, h: usize, seed: u64) ![]f16 {
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    const pixels = try gpa.alloc(f16, w * h);
    for (pixels, 0..) |*p, i| {
        // A gradient with grain, and now and then something far out.
        const x: f32 = @floatFromInt(i % w);
        const v = std.math.pow(f32, 10, -0.3 - 1.4 * x / @as(f32, @floatFromInt(w)) + 0.1 * random.floatNorm(f32));
        p.* = @floatCast(if (random.uintLessThan(u32, 50) == 0) random.float(f32) * 2 - 0.2 else v);
    }
    return pixels;
}

test "developing several pixels at once gives what one at a time does" {
    const gpa = std.testing.allocator;
    const w = 157; // not a whole number of lanes
    const h = 43;
    const pixels = try testPixels(gpa, w, h, 7);
    defer gpa.free(pixels);
    for (testEdits(w, h)) |edit| {
        const curves = try gpa.create(Curves);
        defer gpa.destroy(curves);
        curves.bake(edit.tone, edit.detail, edit.presence, &edit.masks);
        var layers: Layers = .{ .gpa = gpa };
        defer layers.deinit();
        _ = try layers.update(pixels, w, edit.layers(), true);
        var raster: Raster = .init(gpa, w, h, Raster.detail);
        defer raster.deinit();
        try raster.drawAll(&edit.masks);
        var row: [w]f32 = undefined;
        for (0..h) |y| {
            curves.evalRow(&raster, &layers, pixels[y * w ..][0..w], 0, y, &row);
            for (row, pixels[y * w ..][0..w], 0..) |v, t, x| {
                const one = curves.eval(&raster, &layers, t, .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 });
                if (!simd.same(one, v)) {
                    std.debug.print("at {d},{d}: {e} one at a time, {e} at once\n", .{ x, y, one, v });
                    return error.TestUnexpectedResult;
                }
            }
        }
        // And a part of it is that part of the whole.
        const whole = try developing.develop(gpa, pixels, w, edit, .whole(w, h));
        defer gpa.free(whole);
        const area: Area = .{ .x0 = 13, .y0 = 5, .w = 101, .h = 30 };
        const part = try developing.develop(gpa, pixels, w, edit, area);
        defer gpa.free(part);
        for (0..area.h) |y| try std.testing.expectEqualSlices(f32, whole[(area.y0 + y) * w + area.x0 ..][0..area.w], part[y * area.w ..][0..area.w]);
    }
}

test "reframing several pixels at once, and only from what is needed, gives what one at a time does" {
    const gpa = std.testing.allocator;
    const w = 131;
    const h = 97;
    var prng: std.Random.DefaultPrng = .init(3);
    const toned = try gpa.alloc(f32, w * h);
    defer gpa.free(toned);
    for (toned) |*v| v.* = prng.random().float(f32) * 1.2 - 0.1;
    var edits: [7]Edit = @splat(.{ .geometry = .init(w, h, 0) });
    edits[1].geometry.flipHorizontal();
    edits[1].geometry.rotateClockwise();
    edits[1].geometry.crop = .{ .x0 = -30, .y0 = -40, .x1 = 25, .y1 = 33 };
    edits[2].geometry.straighten(7, edits[2].geometry.crop);
    edits[3].geometry.perspective = .{ .vertical = 0.3, .horizontal = -0.2 };
    edits[3].geometry.straighten(-3, .{ .x0 = -40, .y0 = -30, .x1 = 41, .y1 = 30 });
    edits[4].vignette = .{ .edges = -1.5, .roundness = 0.5 };
    edits[4].geometry.crop = .{ .x0 = -50, .y0 = -20, .x1 = 3, .y1 = 30 };
    edits[5] = edits[2];
    edits[5].vignette = .{ .edges = 1.2, .feather = 0.3 };
    edits[6].geometry.crop = .{ .x0 = -2, .y0 = -3, .x1 = 3, .y1 = 2 }; // fewer pixels than lanes
    for (edits, 0..) |edit, e| for ([_]bool{ false, true }) |warped| {
        var r: Reframe = .of(edit, toned, w, h, .whole(w, h), &.{});
        if (warped) {
            r.map.warp = .fit(w, h, .{ 0.45, 0.55 }, .{ 0.08, -0.03, 0.01 });
            r.exact = false;
        }
        const ow, const oh = reframing.cropSize(edit);
        const want = try gpa.alloc(u16, @as(usize, ow) * oh);
        defer gpa.free(want);
        for (0..oh) |y| for (0..ow) |x| {
            want[y * ow + x] = r.one(x, y);
        };
        // From only the part that is needed, as `render` does.
        const area = blk: {
            var probe = r;
            probe.src = &.{};
            const bounds = try gpa.alloc([4]f32, oh);
            defer gpa.free(bounds);
            Reach.run(.{ .r = probe, .bounds = bounds }, 0, oh);
            var b: [4]f32 = .{ std.math.inf(f32), std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
            for (bounds) |row| b = .{ @min(b[0], row[0]), @min(b[1], row[1]), @max(b[2], row[2]), @max(b[3], row[3]) };
            const x0 = r.column(@floor(b[0] - 0.5) - 1);
            const y0 = r.row(@floor(b[1] - 0.5) - 1);
            break :blk Area{ .x0 = x0, .y0 = y0, .w = r.column(@floor(b[2] - 0.5) + 2) - x0 + 1, .h = r.row(@floor(b[3] - 0.5) + 2) - y0 + 1 };
        };
        if (!warped) try std.testing.expectEqual(area, try reframing.reach(gpa, w, h, edit));
        const part = try gpa.alloc(f32, area.w * area.h);
        defer gpa.free(part);
        for (0..area.h) |y| @memcpy(part[y * area.w ..][0..area.w], toned[(area.y0 + y) * w + area.x0 ..][0..area.w]);
        const got = try gpa.alloc(u16, want.len);
        defer gpa.free(got);
        r.src = part;
        r.area = area;
        r.out = got;
        r.run(0, oh);
        std.testing.expectEqualSlices(u16, want, got) catch |err| {
            std.debug.print("edit {d}, warped {}, area {any}\n", .{ e, warped, area });
            return err;
        };
        if (e == 1 or e == 4) try std.testing.expect(area.w * area.h < w * h / 2);
    };
}
