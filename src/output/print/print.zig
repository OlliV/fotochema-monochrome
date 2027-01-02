//! The Print page: pictures from the grid laid out as a contact sheet or one to
//! a page, rendered
//! on a worker thread the way they are exported, and written as a PDF to save or
//! to print. The screen shows the same renderings, so it shows what is printed.
const std = @import("std");
const c = @import("c");
const sheet = @import("sheet.zig");
const exporter = @import("../export/export.zig");
const finish = @import("../export/finish.zig");
const icc = @import("../../core/color_science/icc.zig");
const modes = @import("../../document/modes.zig");
const settings = @import("../../document/settings.zig");
const thumbnail = @import("../../app/browser/thumbnail.zig");
const Document = @import("../../document/document.zig").Document;
const Edit = @import("../../document/edits/edit.zig").Edit;
const Start = @import("../../document/edits/start.zig").Start;
const Metadata = @import("../../resources/metadata/metadata.zig").Metadata;
const Toning = @import("../../pipeline/monochrome/toning.zig").Toning;

/// One picture to put on the sheet.
pub const Entry = struct {
    path: []const u8,
    label: []const u8,
    rating: u8,
    /// Changes whenever its saved edits do.
    edits: u64,
    /// Its height over its width, as far as is known before rendering it; 0 if not.
    ratio: f32 = 0,
};

/// A picture rendered for the sheet.
const Rendered = struct {
    /// Grey, display-encoded. Of a picture in color only its green.
    image: finish.Image,
    /// The same in color, three samples a pixel, if it is toned or in color.
    rgb: ?[]u16,
    thumb: *thumbnail.Thumb,
    info: Metadata,
    /// What it was rendered for.
    asked: u32,
    sharpen: finish.Medium,
    /// Tells the GPU's copy of `thumb` from others.
    key: u64 = 0,

    fn deinit(r: *Rendered, gpa: std.mem.Allocator) void {
        gpa.free(r.image.data);
        if (r.rgb) |x| gpa.free(x);
        gpa.destroy(r.thumb);
    }
};

pub const Frame = struct {
    path: [:0]u8,
    label: []u8,
    rating: u8,
    edits: u64,
    look: sheet.Look,
    hint: f32,
    rendered: ?Rendered = null,
    failed: bool = false,
    /// On the sheet now.
    used: bool = false,

    pub fn ratio(f: *const Frame) f32 {
        if (f.rendered) |r| return @as(f32, @floatFromInt(r.image.h)) / @as(f32, @floatFromInt(r.image.w));
        return f.hint;
    }

    /// Whether it has to be rendered (again) for boxes needing `px` pixels.
    fn wants(f: *const Frame, px: u32, sharpen: finish.Medium) bool {
        if (f.failed) return false;
        const r = f.rendered orelse return true;
        return r.sharpen != sharpen or @as(f32, @floatFromInt(r.asked)) < 0.9 * @as(f32, @floatFromInt(px));
    }
};

const Work = struct {
    /// Into `Print.cache`, which only grows while a job runs.
    index: usize,
    path: [:0]u8,
    look: sheet.Look,
    px: u32,
    sharpen: finish.Medium,
    result: ?Rendered = null,
};

const Job = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    first: ?*Start,
    work: []Work,
    thread: std.Thread = undefined,
    /// `work[0..finished]` is done and may be read.
    finished: std.atomic.Value(usize) = .init(0),
    cancel: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),

    fn run(j: *Job) void {
        for (j.work, 0..) |*w, i| {
            if (j.cancel.load(.acquire)) break;
            w.result = render(j.gpa, j.io, j.first, w) catch null;
            j.finished.store(i + 1, .release);
            c.fc_wake();
        }
        j.done.store(true, .release);
        c.fc_wake();
    }

    fn destroy(j: *Job) void {
        for (j.work) |*w| {
            if (w.result) |*r| r.deinit(j.gpa);
            j.gpa.free(w.path);
        }
        j.gpa.free(j.work);
        j.gpa.destroy(j);
    }
};

/// Render a picture as it is exported, at the size it is printed.
fn render(gpa: std.mem.Allocator, io: std.Io, first: ?*Start, w: *const Work) !Rendered {
    var err: [256]u8 = undefined;
    const d = try Document.openToRender(gpa, io, w.path, first, &err);
    defer d.close();
    // Better to leave it out than to show it without its edits.
    if (d.foreign_sidecar) return error.UnreadableSidecar;
    d.dropDrawing();
    const edit = if (w.look == .straight) settings.proof(&d.edit, d.origin()) else d.edit;
    if (modes.of(edit.medium).channels == .three) return renderColors(gpa, d, edit, w);
    var image = try exporter.render(gpa, &d.source, edit);
    errdefer gpa.free(image.data);
    try finish.scale(gpa, &image, finish.target(image.w, image.h, .long_edge, @floatFromInt(w.px), false));
    try finish.sharpen(gpa, &image, w.sharpen, .standard);
    const rgb = try exporter.colored(gpa, image, &edit, .if_toned);
    errdefer if (rgb) |x| gpa.free(x);
    const thumb = try gpa.create(thumbnail.Thumb);
    shrink(image, thumb);
    thumb.toning = if (rgb == null) .{} else edit.toning;
    return .{ .image = image, .rgb = rgb, .thumb = thumb, .info = d.edit.info, .asked = w.px, .sharpen = w.sharpen };
}

fn renderColors(gpa: std.mem.Allocator, d: *Document, edit: Edit, w: *const Work) !Rendered {
    var planes = try exporter.renderColors(gpa, &d.source, edit, .srgb);
    defer for ([_]usize{ 0, 2 }) |i| gpa.free(planes[i].data);
    errdefer gpa.free(planes[1].data);
    for (&planes) |*image| {
        try finish.scale(gpa, image, finish.target(image.w, image.h, .long_edge, @floatFromInt(w.px), false));
        try finish.sharpen(gpa, image, w.sharpen, .standard);
    }
    const rgb = try exporter.interleaved(gpa, &planes);
    errdefer gpa.free(rgb);
    const thumb = try gpa.create(thumbnail.Thumb);
    errdefer gpa.destroy(thumb);
    const small = try gpa.alloc(thumbnail.Thumb, 3);
    defer gpa.free(small);
    for (small, planes) |*t, image| shrink(image, t);
    thumbnail.combine(thumb, small[0..3]);
    return .{ .image = planes[1], .rgb = rgb, .thumb = thumb, .info = d.edit.info, .asked = w.px, .sharpen = w.sharpen };
}

/// A copy small enough for the screen, averaging what each pixel covers.
fn shrink(image: finish.Image, out: *thumbnail.Thumb) void {
    out.colored = false;
    const side: f32 = thumbnail.side;
    const k = @min(1, side / @as(f32, @floatFromInt(@max(image.w, image.h))));
    out.w = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(image.w)) * k), 1, side));
    out.h = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(image.h)) * k), 1, side));
    for (0..out.h) |y| for (0..out.w) |x| {
        const x0 = x * image.w / out.w;
        const x1 = @max(x0 + 1, (x + 1) * image.w / out.w);
        const y0 = y * image.h / out.h;
        const y1 = @max(y0 + 1, (y + 1) * image.h / out.h);
        var sum: u64 = 0;
        for (y0..y1) |sy| for (image.data[sy * image.w + x0 .. sy * image.w + x1]) |v| {
            sum += v;
        };
        const mean = sum / ((x1 - x0) * (y1 - y0));
        out.pixels[y * out.w + x] = @intCast((mean * 255 + 32767) / 65535);
    };
}

/// Saved with the layout: where to go once every picture is rendered.
pub const Waiting = union(enum) {
    print,
    pdf: [:0]u8,
};

pub const Print = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    layout: sheet.Layout = .{},
    /// Every picture rendered while the app runs, to go back to.
    cache: std.ArrayList(Frame) = .empty,
    /// Those on the sheet, in order, as indices into `cache`.
    order: std.ArrayList(usize) = .empty,
    job: ?*Job = null,
    /// How much of the job's work is in `cache` already.
    merged: usize = 0,
    /// The page shown, counting from 0.
    page: usize = 0,
    /// Of the entries last given, to tell when they change.
    signature: u64 = 0,
    waiting: ?Waiting = null,
    next_key: u64 = 1,

    pub fn deinit(p: *Print) void {
        if (p.job) |j| {
            j.cancel.store(true, .release);
            j.thread.join();
            j.destroy();
        }
        for (p.cache.items) |*f| p.drop(f);
        p.cache.deinit(p.gpa);
        p.order.deinit(p.gpa);
        p.forgetWaiting();
    }

    fn drop(p: *Print, f: *Frame) void {
        if (f.rendered) |*r| r.deinit(p.gpa);
        p.gpa.free(f.path);
        p.gpa.free(f.label);
    }

    pub fn forgetWaiting(p: *Print) void {
        if (p.waiting) |w| switch (w) {
            .pdf => |path| p.gpa.free(path),
            .print => {},
        };
        p.waiting = null;
    }

    pub fn frame(p: *const Print, at: usize) *Frame {
        return &p.cache.items[p.order.items[at]];
    }

    pub fn count(p: *const Print) usize {
        return p.order.items.len;
    }

    /// Put these pictures on the sheet. Does nothing if they are those already
    /// there; ratings and names are updated all the same.
    pub fn set(p: *Print, entries: []const Entry) void {
        var h: std.hash.Wyhash = .init(@backingInt(p.layout.shown()));
        for (entries) |e| {
            h.update(e.path);
            h.update(std.mem.asBytes(&e.edits));
            h.update(std.mem.asBytes(&e.rating));
        }
        const signature = h.final();
        if (signature == p.signature and p.order.items.len == entries.len) {
            for (entries, 0..) |e, i| if (e.ratio > 0) {
                p.frame(i).hint = e.ratio;
            };
            return;
        }
        p.signature = signature;
        // What it is rendering may not be wanted any more.
        p.restart();
        p.order.clearRetainingCapacity();
        for (p.cache.items) |*f| f.used = false;
        for (entries) |e| {
            const i = p.find(e) orelse p.add(e) catch continue;
            const f = &p.cache.items[i];
            f.rating = e.rating;
            if (e.ratio > 0) f.hint = e.ratio;
            f.used = true;
            p.order.append(p.gpa, i) catch {
                f.used = false;
                continue;
            };
        }
        p.page = @min(p.page, p.pages().count - 1);
        p.trim();
    }

    fn find(p: *const Print, e: Entry) ?usize {
        for (p.cache.items, 0..) |f, i| {
            if (f.edits == e.edits and f.look == p.layout.shown() and std.mem.eql(u8, f.path, e.path)) return i;
        }
        return null;
    }

    fn add(p: *Print, e: Entry) !usize {
        const path = try p.gpa.dupeSentinel(u8, e.path, 0);
        errdefer p.gpa.free(path);
        const label = try p.gpa.dupe(u8, e.label);
        errdefer p.gpa.free(label);
        try p.cache.append(p.gpa, .{ .path = path, .label = label, .rating = e.rating, .edits = e.edits, .look = p.layout.shown(), .hint = e.ratio });
        return p.cache.items.len - 1;
    }

    /// Forget renderings no longer on the sheet once there are many, but never
    /// while a job may still write into the cache.
    fn trim(p: *Print) void {
        if (p.job != null or p.cache.items.len < 400) return;
        var keep: std.ArrayList(Frame) = .empty;
        defer keep.deinit(p.gpa);
        var moved = p.gpa.alloc(usize, p.cache.items.len) catch return;
        defer p.gpa.free(moved);
        for (p.cache.items, 0..) |*f, i| {
            if (!f.used) {
                p.drop(f);
                continue;
            }
            moved[i] = keep.items.len;
            keep.append(p.gpa, f.*) catch {
                moved[i] = std.math.maxInt(usize);
                p.drop(f);
            };
        }
        std.mem.swap(std.ArrayList(Frame), &p.cache, &keep);
        var out: usize = 0;
        for (p.order.items) |i| if (moved[i] != std.math.maxInt(usize)) {
            p.order.items[out] = moved[i];
            out += 1;
        };
        p.order.shrinkRetainingCapacity(out);
    }

    pub fn setLayout(p: *Print, l: sheet.Layout) void {
        const look_changed = l.shown() != p.layout.shown();
        p.layout = l;
        if (look_changed) p.signature = 0; // the frames are others now
        p.page = @min(p.page, p.pages().count - 1);
        var buf: [256]u8 = undefined;
        const text = l.encode(&buf);
        var z: [257]u8 = undefined;
        @memcpy(z[0..text.len], text);
        z[text.len] = 0;
        c.fc_set_setting("sheet", &z);
    }

    pub fn load(p: *Print) void {
        var buf: [256]u8 = @splat(0);
        c.fc_get_setting("sheet", &buf, buf.len);
        p.layout = .decode(std.mem.sliceTo(&buf, 0));
    }

    pub fn pages(p: *const Print) sheet.Pages {
        var ratios: [512]f32 = undefined;
        const n = @min(ratios.len, p.count());
        for (ratios[0..n], 0..) |*r, i| r.* = p.frame(i).ratio();
        return sheet.arrange(p.layout, p.count(), sheet.usualRatio(ratios[0..n]));
    }

    /// Bring in what the worker has rendered, and give it more to do.
    /// `first` is what pictures without edits start with.
    /// Starts no more work unless `more`.
    pub fn poll(p: *Print, first: ?*Start, more: bool) void {
        if (p.job) |j| {
            const finished = j.finished.load(.acquire);
            while (p.merged < finished) : (p.merged += 1) {
                const w = &j.work[p.merged];
                const f = &p.cache.items[w.index];
                if (w.result) |r| {
                    if (f.rendered) |*old| old.deinit(p.gpa);
                    f.rendered = r;
                    f.rendered.?.key = p.next_key;
                    p.next_key += 1;
                    w.result = null;
                } else if (!j.cancel.load(.acquire)) f.failed = true;
            }
            if (!j.done.load(.acquire)) return;
            j.thread.join();
            j.destroy();
            p.job = null;
            p.merged = 0;
            p.trim();
        }
        if (more) p.start(first) catch {};
    }

    fn start(p: *Print, first: ?*Start) !void {
        const px = p.pages().pixels();
        var n: usize = 0;
        for (0..p.count()) |i| n += @intFromBool(p.frame(i).wants(px, p.layout.sharpen));
        if (n == 0) return;
        const work = try p.gpa.alloc(Work, n);
        var made: usize = 0;
        errdefer {
            for (work[0..made]) |w| p.gpa.free(w.path);
            p.gpa.free(work);
        }
        for (0..p.count()) |i| {
            const f = p.frame(i);
            if (!f.wants(px, p.layout.sharpen)) continue;
            work[made] = .{ .index = p.order.items[i], .path = try p.gpa.dupeSentinel(u8, f.path, 0), .look = f.look, .px = px, .sharpen = p.layout.sharpen };
            made += 1;
        }
        const j = try p.gpa.create(Job);
        errdefer p.gpa.destroy(j);
        j.* = .{ .gpa = p.gpa, .io = p.io, .first = first, .work = work };
        j.thread = try std.Thread.spawn(.{}, Job.run, .{j});
        p.job = j;
        p.merged = 0;
    }

    /// Stop rendering what may no longer be wanted; `poll` starts again.
    pub fn restart(p: *Print) void {
        if (p.job) |j| j.cancel.store(true, .release);
    }

    pub fn busy(p: *const Print) bool {
        return p.job != null;
    }

    /// Rendered for the sheet as it is, and how many are on it.
    pub fn progress(p: *const Print) [2]usize {
        const px = p.pages().pixels();
        var done: usize = 0;
        for (0..p.count()) |i| done += @intFromBool(!p.frame(i).wants(px, p.layout.sharpen));
        return .{ done, p.count() };
    }

    pub fn ready(p: *const Print) bool {
        const n = p.progress();
        return p.job == null and n[0] == n[1];
    }

    pub fn failed(p: *const Print) usize {
        var n: usize = 0;
        for (0..p.count()) |i| n += @intFromBool(p.frame(i).failed);
        return n;
    }

    /// The one that all pictures are in, or "".
    fn commonFolder(p: *const Print) []const u8 {
        if (p.count() == 0) return "";
        const first = std.fs.path.dirname(p.frame(0).path) orelse "";
        for (1..p.count()) |i| if (!std.mem.eql(u8, std.fs.path.dirname(p.frame(i).path) orelse "", first)) return "";
        return first;
    }

    /// The line at the top: the folder, then the film, camera and date of the
    /// first pictures that have them. Nothing for pictures from several folders,
    /// as it would be wrong for some.
    pub fn header(p: *const Print, buf: []u8) []const u8 {
        if (p.count() == 0) return "";
        var w: std.Io.Writer = .fixed(buf);
        const folder = p.commonFolder();
        if (folder.len == 0) return "";
        var name: [1024]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&name, "{s}", .{std.fs.path.basename(folder)}, 0)) |z| {
            var shown: [1024]u8 = @splat(0);
            c.fc_display_name(z.ptr, &shown, shown.len);
            w.writeAll(std.mem.sliceTo(&shown, 0)) catch {};
        } else |_| {}
        var field: [256]u8 = undefined;
        inline for (.{ .film, .camera, .date }) |which| {
            for (0..p.count()) |i| {
                const r = p.frame(i).rendered orelse continue;
                const text = if (which == .camera) cameraOf(&r.info, &field) else r.info.get(which, &field);
                if (text.len == 0) continue;
                w.print(" · {s}", .{text}) catch {};
                break;
            }
        }
        return w.buffered();
    }

    /// The name under a picture, after its number on the film if that is wanted
    /// and known.
    pub fn labelOf(p: *const Print, i: usize, buf: []u8) []const u8 {
        const f = p.frame(i);
        if (!p.layout.frames) return f.label;
        const r = f.rendered orelse return f.label;
        if (r.info.frame.len == 0) return f.label;
        return std.fmt.bufPrint(buf, "{s} · {s}", .{ r.info.frame.slice(), f.label }) catch f.label;
    }

    /// What a PDF of it is called: the folder for a sheet, the picture for a
    /// single print of one.
    pub fn fileName(p: *const Print, buf: []u8) [:0]const u8 {
        const folder = std.fs.path.basename(p.commonFolder());
        if (p.layout.kind == .single and p.count() == 1) {
            const file = std.fs.path.basename(p.frame(0).path);
            const stem = file[0 .. std.mem.findScalarLast(u8, file, '.') orelse file.len];
            return std.fmt.bufPrintSentinel(buf, "{s} print.pdf", .{stem}, 0) catch "Print.pdf";
        }
        const what = if (p.layout.kind == .single) "prints" else "contact sheet";
        return std.fmt.bufPrintSentinel(buf, "{s}{s}{s}.pdf", .{ folder, if (folder.len > 0) " " else "", what }, 0) catch "Print.pdf";
    }

    /// Write the sheet as a PDF. Pictures that aren't rendered are left out.
    pub fn writePdf(p: *const Print, path: [:0]const u8) !void {
        var arena_state: std.heap.ArenaAllocator = .init(p.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const layout = p.pages();
        const out = try arena.alloc(c.FcPdfPage, layout.count);
        var title_buf: [1024]u8 = undefined;
        const title = try arena.dupeSentinel(u8, p.header(&title_buf), 0);
        for (out, 0..) |*page, k| {
            var images: std.ArrayList(c.FcPdfImage) = .empty;
            var texts: std.ArrayList(c.FcPdfText) = .empty;
            if (layout.header) |r| {
                try texts.append(arena, .{ .x = r.x0, .y = r.y0 + sheet.header_size, .size = sheet.header_size, .text = title.ptr, .width = r.width() * 0.8 });
                if (layout.count > 1) {
                    const of = try std.fmt.allocPrintSentinel(arena, "{d} / {d}", .{ k + 1, layout.count }, 0);
                    try texts.append(arena, .{ .x = r.x1, .y = r.y0 + sheet.header_size, .size = sheet.header_size, .text = of.ptr, .alignment = 2, .grey = 0.4 });
                }
            }
            const per = layout.perPage();
            for (k * per..@min(p.count(), (k + 1) * per)) |i| {
                const f = p.frame(i);
                if (f.rendered) |r| {
                    const at = layout.picture(i, @floatFromInt(r.image.w), @floatFromInt(r.image.h));
                    try images.append(arena, .{
                        .rect = .{ at.x0, at.y0, at.x1, at.y1 },
                        .pixels = if (r.rgb) |x| x.ptr else r.image.data.ptr,
                        .width = r.image.w,
                        .height = r.image.h,
                        .channels = if (r.rgb != null) 3 else 1,
                        .keyline = if (layout.single != null and p.layout.keyline) sheet.Layout.keyline_width else 0,
                    });
                }
                try p.labels(arena, &texts, layout, i);
            }
            page.* = .{ .images = images.items.ptr, .image_count = images.items.len, .texts = texts.items.ptr, .text_count = texts.items.len };
        }
        if (!c.fc_write_pdf(path.ptr, layout.size.x, layout.size.y, out.ptr, out.len, &icc.grey_srgb, icc.grey_srgb.len, &icc.srgb, icc.srgb.len, title.ptr)) return error.CantWrite;
    }

    fn labels(p: *const Print, arena: std.mem.Allocator, texts: *std.ArrayList(c.FcPdfText), layout: sheet.Pages, i: usize) !void {
        if (p.layout.labels == .none or layout.single != null) return;
        const f = p.frame(i);
        const r = layout.label(i);
        const m = r.center().x;
        var buf: [512]u8 = undefined;
        const name = try arena.dupeSentinel(u8, p.labelOf(i, &buf), 0);
        try texts.append(arena, .{ .x = m, .y = r.y0 + 9, .size = sheet.label_size, .text = name.ptr, .alignment = 1, .width = r.width() });
        if (p.layout.labels == .stars and f.rating > 0) {
            const stars = try arena.allocSentinel(u8, f.rating * 3, 0);
            for (0..f.rating) |s| @memcpy(stars[s * 3 ..][0..3], "★");
            try texts.append(arena, .{ .x = m, .y = r.y0 + 19, .size = sheet.label_size, .text = stars.ptr, .alignment = 1, .grey = 0.3 });
        }
    }
};

fn cameraOf(info: *const Metadata, buf: []u8) []const u8 {
    const make = info.camera_make.slice();
    const model = info.camera.slice();
    if (model.len == 0) return make;
    // Models often start with the name of their maker already.
    if (make.len == 0 or std.mem.startsWith(u8, model, make)) return model;
    // Or the maker has the model already.
    if (std.mem.endsWith(u8, make, model)) return make;
    return std.fmt.bufPrint(buf, "{s} {s}", .{ make, model }) catch model;
}

test "a smaller copy keeps the shape and the average tone" {
    var data: [40 * 20]u16 = undefined;
    for (&data, 0..) |*v, i| v.* = if (i % 2 == 0) 0 else 65535;
    const thumb = try std.testing.allocator.create(thumbnail.Thumb);
    defer std.testing.allocator.destroy(thumb);
    shrink(.{ .w = 40, .h = 20, .data = &data }, thumb);
    try std.testing.expectEqual(@as(u32, 40), thumb.w);
    try std.testing.expectEqual(@as(u32, 20), thumb.h);
    var big: [1024 * 600]u16 = @splat(32768);
    shrink(.{ .w = 1024, .h = 600, .data = &big }, thumb);
    try std.testing.expectEqual(@as(u32, thumbnail.side), thumb.w);
    try std.testing.expectEqual(@as(u32, 300), thumb.h);
    for (thumb.pixels[0 .. thumb.w * thumb.h]) |v| try std.testing.expectEqual(@as(u8, 128), v);
}

test "the camera is named once" {
    var buf: [64]u8 = undefined;
    var m: Metadata = .{};
    m.camera_make = @TypeOf(m.camera_make).from("Hasselblad").?;
    m.camera = @TypeOf(m.camera).from("Hasselblad 500C/M").?;
    try std.testing.expectEqualStrings("Hasselblad 500C/M", cameraOf(&m, &buf));
    m.camera_make = @TypeOf(m.camera_make).from("Hasselblad 201F").?;
    m.camera = @TypeOf(m.camera).from("201F").?;
    try std.testing.expectEqualStrings("Hasselblad 201F", cameraOf(&m, &buf));
    m.camera = @TypeOf(m.camera).from("2.8F").?;
    m.camera_make = @TypeOf(m.camera_make).from("Rolleiflex").?;
    try std.testing.expectEqualStrings("Rolleiflex 2.8F", cameraOf(&m, &buf));
}
