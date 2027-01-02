//! Small pictures for the file browser.
//!
//! An opened scan is drawn from its own pixels with its own edit, and that is
//! cached. Others are made from the preview inside the RAW, put through the
//! same inversion and crop, which is quick but only approximately right in tone.
const std = @import("std");
const c = @import("c");
const parallel = @import("../../core/parallel.zig");
const modes = @import("../../document/modes.zig");
const color = @import("../../pipeline/color/color.zig");
const flat = @import("../../resources/flat_field/flat.zig");
const masks = @import("../../pipeline/masks/masks.zig");
const Layers = @import("../../pipeline/detail/layers.zig").Layers;
const geo = @import("../../core/geometry/geometry.zig");
const analysis = @import("../../pipeline/analysis/film_range.zig");
const sidecar = @import("../../document/sidecar.zig");
const files = @import("../../core/files.zig");
const Toning = @import("../../pipeline/monochrome/toning.zig").Toning;
const document = @import("../../document/document.zig");
const Edit = editing.Edit;
const Start = @import("../../document/edits/start.zig").Start;
const Proxy = @import("../../resources/sensor/proxy.zig").Proxy;
const editing = @import("../../document/edits/edit.zig");
const Raster = @import("../../pipeline/masks/raster.zig").Raster;
const Curves = @import("../../pipeline/monochrome/curves.zig").Curves;

pub const side: u32 = c.FC_THUMB_SIZE;

pub const Thumb = struct {
    w: u32,
    h: u32,
    /// Colors the pixels when they are shown.
    toning: Toning = .{},
    /// Display-encoded grey, `w` by `h`, packed.
    pixels: [side * side]u8,
    /// Whether `tints` has anything in it.
    colored: bool = false,
    /// How much more red and blue than `pixels` there is, 128 for none. In
    /// less detail, which the eye doesn't miss, and past the edges as at them.
    tints: Tints = undefined,

    const Tints = [tint_side * tint_side][2]u8;

    /// What to upload: null for greys.
    pub fn colors(t: *const Thumb) ?[*]const u8 {
        return if (t.colored) &t.tints[0] else null;
    }

    /// Red, green and blue of a pixel, 0 to 255, as the shader shows them.
    pub fn rgb(t: *const Thumb, palette: [*]const u8, x: usize, y: usize) [3]f32 {
        const v = t.pixels[y * t.w + x];
        if (!t.colored) return .{ @floatFromInt(palette[@as(usize, v) * 4]), @floatFromInt(palette[@as(usize, v) * 4 + 1]), @floatFromInt(palette[@as(usize, v) * 4 + 2]) };
        const g: f32 = @floatFromInt(v);
        const tint = t.tints[y / tint_step * tint_side + x / tint_step];
        const r = g + (@as(f32, @floatFromInt(tint[0])) - 128) / 127 * 255;
        const b = g + (@as(f32, @floatFromInt(tint[1])) - 128) / 127 * 255;
        return .{ std.math.clamp(r, 0, 255), std.math.clamp((g - weights[0] * r - weights[2] * b) / weights[1], 0, 255), std.math.clamp(b, 0, 255) };
    }
};
const tint_side = c.FC_TINT_SIZE;
const tint_step = side / tint_side;

/// Identifies a version of a RAW and its edits.
pub const Stamp = extern struct {
    modified: i64 = 0,
    size: u64 = 0,
    /// `sidecar.Summary.look`.
    edits: u64 = 0,

    pub fn of(path: [:0]const u8, edits: u64) ?Stamp {
        var s: Stamp = .{ .edits = edits };
        if (!c.fc_file_info(path.ptr, &s.modified, &s.size, null)) return null;
        return s;
    }
};

/// `scale` converts the edit's source pixels to the proxy's. The proxy has either
/// light, or tones that are `finished` but for the vignette.
fn draw(comptime finished: bool, out: *Thumb, proxy: *const Proxy, edit: *const Edit, curves: if (finished) void else *const Curves, raster: ?*const Raster, layers: ?*const Layers, scale: geo.Vec) void {
    const view = edit.view();
    const crop = view.geometry.crop;
    const limit: f32 = side;
    const k = limit / @max(crop.width(), crop.height());
    out.w = @intFromFloat(std.math.clamp(@round(crop.width() * k), 1, limit));
    out.h = @intFromFloat(std.math.clamp(@round(crop.height() * k), 1, limit));
    const m = view.mapping();
    const Rows = struct {
        out: *Thumb,
        proxy: *const Proxy,
        curves: if (finished) void else *const Curves,
        raster: ?*const Raster,
        layers: ?*const Layers,
        scale: geo.Vec,
        crop: geo.Rect,
        m: @TypeOf(m),
        edges: @TypeOf(edit.vignette.over(crop)),

        fn run(j: *const @This(), first: usize, last: usize) void {
            const n = 2; // samples each way; the proxy is hardly larger
            const w = j.out.w;
            const h = j.out.h;
            for (first..last) |y| for (0..w) |x| {
                var sum: f32 = 0;
                var hits: f32 = 0;
                var place: geo.Vec = .{ .x = 0, .y = 0 };
                for (0..n) |down| for (0..n) |i| {
                    const p = j.m.apply(.{
                        .x = std.math.lerp(j.crop.x0, j.crop.x1, at(x * n + i, w * n)),
                        .y = std.math.lerp(j.crop.y0, j.crop.y1, at(y * n + down, h * n)),
                    });
                    if (j.proxy.sample(p.x * j.scale.x, p.y * j.scale.y)) |v| {
                        sum += v;
                        place = p;
                        hits += 1;
                    }
                };
                const middle: geo.Vec = .{ .x = std.math.lerp(j.crop.x0, j.crop.x1, at(x, w)), .y = std.math.lerp(j.crop.y0, j.crop.y1, at(y, h)) };
                const v = if (hits == 0) 0 else if (finished) j.edges.apply(std.math.clamp(sum / hits, 0, 1), middle) else j.curves.finished(j.raster, j.layers, sum / hits, place, .{}, &j.edges, middle);
                j.out.pixels[y * w + x] = @intFromFloat(v * 255 + 0.5);
            };
        }
    };
    const job: Rows = .{ .out = out, .proxy = proxy, .curves = curves, .raster = raster, .layers = layers, .scale = scale, .crop = crop, .m = m, .edges = edit.vignette.over(crop) };
    if (finished) parallel.balanced(out.h, &job, Rows.run) else job.run(0, out.h);
}
fn at(i: usize, n: usize) f32 {
    return (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(n));
}

/// Of an open picture, which has to be drawn if it is in color. `raster` may be
/// given if the masks have been drawn already.
pub fn fromDocument(gpa: std.mem.Allocator, out: *Thumb, d: *const document.Document, raster: ?*const Raster) !void {
    if (modes.of(d.edit.medium).channels == .three) return fromColors(gpa, out, d.finished() orelse return error.NotDrawn, &color.plain(d.edit), 1);
    try develop(gpa, out, &d.proxy, &d.edit, raster, .{ .x = 1, .y = 1 });
}

/// An open picture with another edit, in little detail.
pub fn sketch(gpa: std.mem.Allocator, out: *Thumb, d: *const document.Document, edit: *const Edit) !void {
    if (modes.of(edit.medium).channels == .one) return fromEdit(gpa, out, &d.proxy, edit, null);
    const s = try d.sketch(gpa, edit, side);
    defer s.deinit(gpa);
    try fromColors(gpa, out, &s.planes, &color.plain(edit.*), s.scale);
}

pub fn fromEdit(gpa: std.mem.Allocator, out: *Thumb, proxy: *const Proxy, edit: *const Edit, raster: ?*const Raster) !void {
    try develop(gpa, out, proxy, edit, raster, .{ .x = 1, .y = 1 });
}

fn fromColors(gpa: std.mem.Allocator, out: *Thumb, colors: *const [3]Proxy, edit: *const Edit, scale: f32) !void {
    const planes = try gpa.alloc(Thumb, 3);
    defer gpa.free(planes);
    for (planes, colors) |*plane, *proxy| draw(true, plane, proxy, edit, {}, null, null, .{ .x = scale, .y = scale });
    combine(out, planes[0..3]);
}

/// The weights that `ui_fragment` in the shader gets green back with.
const weights = [3]f32{ 0.2126, 0.7152, 0.0722 };

/// One thumbnail in color of the greys of each channel.
pub fn combine(out: *Thumb, planes: *const [3]Thumb) void {
    out.w = planes[0].w;
    out.h = planes[0].h;
    out.toning = .{};
    out.colored = true;
    for (out.pixels[0 .. out.w * out.h], 0..) |*v, i| {
        var sum: f32 = 0;
        for (planes, weights) |*p, k| sum += k * @as(f32, @floatFromInt(p.pixels[i]));
        v.* = @intFromFloat(sum + 0.5);
    }
    for (0..tint_side) |cy| for (0..tint_side) |cx| {
        const x0 = @min(cx, (out.w - 1) / tint_step) * tint_step;
        const y0 = @min(cy, (out.h - 1) / tint_step) * tint_step;
        var sums: [3]f32 = @splat(0);
        var n: f32 = 0;
        for (y0..@min(y0 + tint_step, out.h)) |y| for (x0..@min(x0 + tint_step, out.w)) |x| {
            for (&sums, planes) |*s, *p| s.* += @floatFromInt(p.pixels[y * out.w + x]);
            n += 1;
        };
        const grey = weights[0] * sums[0] + weights[1] * sums[1] + weights[2] * sums[2];
        for (&out.tints[cy * tint_side + cx], [2]f32{ sums[0], sums[2] }) |*v, s| {
            v.* = @intFromFloat(128.5 + (s - grey) / n / 255 * 127);
        }
    };
}

fn develop(gpa: std.mem.Allocator, out: *Thumb, proxy: *const Proxy, given: *const Edit, raster: ?*const Raster, scale: geo.Vec) !void {
    const edit = &given.drawn();
    out.toning = edit.toning;
    out.colored = false;
    const curves = try gpa.create(Curves);
    defer gpa.destroy(curves);
    curves.bake(edit.tone, edit.detail, edit.presence, &edit.masks);
    var local: ?Layers = null;
    if (curves.any_local) local = try .fromSmall(gpa, proxy.data, proxy.w, edit.geometry.src_w, edit.tone.invert);
    defer if (local) |*l| l.deinit();
    const layers = if (local) |*l| l else null;
    if (raster != null or edit.masks.len == 0) return draw(false, out, proxy, edit, curves, raster, layers, scale);
    var own: Raster = .init(gpa, @intFromFloat(edit.geometry.src_w), @intFromFloat(edit.geometry.src_h), Proxy.factor);
    defer own.deinit();
    if (edit.masks.readsTones()) own.reading = .{ .guide = try .fromSmall(gpa, proxy.data, proxy.w, edit.geometry.src_w), .tone = edit.tone };
    try own.drawAll(&edit.masks);
    draw(false, out, proxy, edit, curves, &own, layers, scale);
}

pub fn fromPreview(gpa: std.mem.Allocator, io: std.Io, path: [:0]const u8, first: ?*Start, out: *Thumb) !void {
    const max = 512;
    const data = try gpa.alloc(f32, max * max);
    defer gpa.free(data);
    var w: u32 = 0;
    var h: u32 = 0;
    var turns: c_int = 0;
    if (!c.fc_load_preview(path.ptr, data.ptr, max, &w, &h, &turns)) return error.NoPreview;
    const proxy: Proxy = .{ .w = w, .h = h, .data = data[0 .. @as(usize, w) * h] };

    // The preview stands in for a scan `Proxy.factor` times its size.
    const full: geo.Vec = .{ .x = @floatFromInt(w * Proxy.factor), .y = @floatFromInt(h * Proxy.factor) };
    var edit: Edit = .{ .geometry = .init(full.x, full.y, @intCast(turns & 3)) };
    // As `Document.open` starts a picture.
    var scanner = false;
    var polarity: c_int = c.FC_POLARITY_UNKNOWN;
    var colored = true;
    var finished = false;
    _ = c.fc_raw_scanned(path.ptr, &scanner, &polarity, &colored, &finished);
    edit.source.sensor = if (finished) .finished else if (scanner) .scan else if (colored) .color else .mono;
    edit.medium = modes.first(if (first) |f| f.medium() else null, scanner, colored);
    const of_film = modes.of(edit.medium).film;
    edit.tone.invert = of_film;
    edit.geometry.mirror = of_film and !scanner and !finished;
    const view = edit.view();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const saved = sidecar.peek(arena.allocator(), io, path) orelse sidecar.Saved{};
    if (saved.edit()) |e| {
        edit = e.*;
    } else {
        if (first) |f| _ = try f.applyTo(arena.allocator(), &edit, null);
        editing.filmFromFile(&edit, polarity);
    }
    // Only grey for now, but without the tools that are left out in color.
    if (modes.of(edit.medium).channels == .three) {
        const invert = edit.tone.invert;
        edit = color.plain(edit);
        edit.tone = .{ .invert = invert };
    }
    // Lightroom's previews are even already.
    if (!edit.flat.from_file) flat.evenPreview(gpa, edit.flat.use(), data, w, h);
    const film = try analysis.measureFilm(gpa, &proxy, view);
    // The camera's preview has its own tone curve, so film values measured in
    // the RAW don't apply to it.
    if (film) |f| {
        edit.tone.base = f.base;
        edit.tone.range = f.range;
    }
    try develop(gpa, out, &proxy, &edit, null, .{ .x = full.x / edit.geometry.src_w, .y = full.y / edit.geometry.src_h });
}

// ---- cache: one file per RAW, named after a hash of its path

const Header = extern struct {
    magic: [4]u8 = "FCMT".*,
    /// One more if there are `tints` after the pixels.
    version: u32,
    stamp: Stamp,
    w: u32,
    h: u32,
    toning: Toning,

    /// The version of a grey one. Always even.
    const greys = 22;
};

fn cachePath(buf: []u8, dir: []const u8, path: []const u8) ![]const u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.Blake3.hash(path, &hash, .{});
    return std.fmt.bufPrint(buf, "{s}/{x}.thumb", .{ dir, hash[0..16] });
}

pub fn store(gpa: std.mem.Allocator, io: std.Io, dir: []const u8, path: []const u8, stamp: Stamp, t: *const Thumb) !void {
    if (dir.len == 0) return;
    try std.Io.Dir.cwd().createDirPath(io, dir);
    const n = t.w * t.h;
    const tints: []const u8 = if (t.colored) std.mem.asBytes(&t.tints) else &.{};
    const bytes = try gpa.alloc(u8, @sizeOf(Header) + n + tints.len);
    defer gpa.free(bytes);
    const header: Header = .{ .version = Header.greys + @as(u32, @intFromBool(t.colored)), .stamp = stamp, .w = t.w, .h = t.h, .toning = t.toning };
    @memcpy(bytes[0..@sizeOf(Header)], std.mem.asBytes(&header));
    @memcpy(bytes[@sizeOf(Header)..][0..n], t.pixels[0..n]);
    @memcpy(bytes[@sizeOf(Header) + n ..], tints);
    var buf: [4096]u8 = undefined;
    try files.writeAtomic(io, try cachePath(&buf, dir, path), bytes);
}

pub fn fetch(gpa: std.mem.Allocator, io: std.Io, dir: []const u8, path: []const u8, stamp: Stamp, out: *Thumb) bool {
    if (dir.len == 0) return false;
    var buf: [4096]u8 = undefined;
    const name = cachePath(&buf, dir, path) catch return false;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, name, gpa, .limited(@sizeOf(Header) + side * side + @sizeOf(Thumb.Tints) + 1)) catch return false;
    defer gpa.free(bytes);
    if (bytes.len < @sizeOf(Header)) return false;
    var header: Header = undefined;
    @memcpy(std.mem.asBytes(&header), bytes[0..@sizeOf(Header)]);
    const colored = header.version == Header.greys + 1;
    const want: Header = .{ .version = Header.greys + @as(u32, @intFromBool(colored)), .stamp = stamp, .w = header.w, .h = header.h, .toning = header.toning };
    if (!std.meta.eql(header, want) or header.w > side or header.h > side) return false;
    const n = header.w * header.h;
    const tints: usize = if (colored) @sizeOf(Thumb.Tints) else 0;
    if (n == 0 or bytes.len != @sizeOf(Header) + n + tints) return false;
    out.w = header.w;
    out.h = header.h;
    out.toning = header.toning;
    @memcpy(out.pixels[0..n], bytes[@sizeOf(Header)..][0..n]);
    out.colored = colored;
    if (colored) @memcpy(std.mem.asBytes(&out.tints), bytes[@sizeOf(Header) + n ..]);
    return true;
}

// ---------------------------------------------------------------- tests

test "thumbnail shows the crop, mirrored and inverted" {
    const gpa = std.testing.allocator;
    var proxy: Proxy = try .init(gpa, 800, 600);
    defer proxy.deinit(gpa);
    // Dense film on the left of the scan, clear on the right.
    for (0..proxy.h) |y| for (0..proxy.w) |x| {
        proxy.data[y * proxy.w + x] = if (x < proxy.w / 2) 0.01 else 1;
    };
    var edit: Edit = .{ .geometry = .init(800, 600, 0) };
    edit.geometry.mirror = true;
    edit.geometry.crop = .{ .x0 = -400, .x1 = 400, .y0 = -200, .y1 = 200 };
    var t: Thumb = undefined;
    try fromEdit(std.testing.allocator, &t, &proxy, &edit, null);
    try std.testing.expectEqual(side, t.w);
    try std.testing.expectEqual(side / 2, t.h);
    const row = t.pixels[t.w * (side / 4) ..][0..t.w];
    try std.testing.expect(row[20] < 20); // clear film is black, now on the left
    try std.testing.expect(row[t.w - 20] > 200);
}

test "cached thumbnails are only used for the same version of a file" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [256]u8 = undefined;
    const dir = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/thumbs", .{tmp.sub_path});
    const t = try gpa.create(Thumb);
    defer gpa.destroy(t);
    t.* = .{ .w = 3, .h = 2, .toning = .{ .balance = 0.5 }, .pixels = @splat(7) };
    const stamp: Stamp = .{ .modified = 5, .size = 6, .edits = 7 };
    try store(gpa, io, dir, "/a/b.3FR", stamp, t);
    const got = try gpa.create(Thumb);
    defer gpa.destroy(got);
    try std.testing.expect(fetch(gpa, io, dir, "/a/b.3FR", stamp, got));
    try std.testing.expectEqual(3, got.w);
    try std.testing.expectEqual(t.toning, got.toning);
    try std.testing.expectEqualSlices(u8, t.pixels[0..6], got.pixels[0..6]);
    try std.testing.expect(!fetch(gpa, io, dir, "/a/b.3FR", .{ .modified = 5, .size = 6, .edits = 8 }, got));
    try std.testing.expect(!fetch(gpa, io, dir, "/a/c.3FR", stamp, got));
    try std.testing.expect(!got.colored);
    t.colored = true;
    t.tints = @splat(.{ 100, 200 });
    try store(gpa, io, dir, "/a/b.3FR", stamp, t);
    try std.testing.expect(fetch(gpa, io, dir, "/a/b.3FR", stamp, got));
    try std.testing.expect(got.colored);
    try std.testing.expectEqualSlices([2]u8, &t.tints, &got.tints);
}

test "a thumbnail in color gives the colors back" {
    const gpa = std.testing.allocator;
    const planes = try gpa.alloc(Thumb, 4);
    defer gpa.free(planes);
    const rgb = [3]u8{ 220, 90, 40 };
    for (planes[0..3], rgb) |*p, v| {
        p.w = 9;
        p.h = 5;
        @memset(p.pixels[0..45], v);
    }
    const t = &planes[3];
    combine(t, planes[0..3]);
    // As in the shader, also past the edge.
    for ([_]usize{ 0, 2, tint_side - 1 }) |i| {
        const y: f32 = @floatFromInt(t.pixels[@min(i, 8)]);
        const red = y + (@as(f32, @floatFromInt(t.tints[i][0])) - 128) / 127 * 255;
        const blue = y + (@as(f32, @floatFromInt(t.tints[i][1])) - 128) / 127 * 255;
        const green = (y - weights[0] * red - weights[2] * blue) / weights[1];
        for ([3]f32{ red, green, blue }, rgb) |got, want| try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(want)), got, 2);
    }
    // Greys have no tint at all.
    for (planes[0..3]) |*p| @memset(p.pixels[0..45], 77);
    combine(t, planes[0..3]);
    try std.testing.expectEqual([2]u8{ 128, 128 }, t.tints[0]);
}
