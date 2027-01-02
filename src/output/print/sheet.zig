//! Contact sheets and single prints: how the pictures are laid out on paper, in
//! points from the top left of a page. Nothing here knows about pixels on screen.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const Medium = @import("../export/finish.zig").Medium;
const Rect = geo.Rect;

pub const points_per_mm = 72.0 / 25.4;
/// What frames are rendered for: enough for any printer, and what most drivers expect.
pub const dpi = 300;

pub const Paper = enum {
    a4,
    a3,
    letter,
    tabloid,
    in8x10,
    in11x14,

    pub fn title(p: Paper) []const u8 {
        return switch (p) {
            .a4 => "A4",
            .a3 => "A3",
            .letter => "Letter",
            .tabloid => "Tabloid",
            .in8x10 => "8 × 10 in",
            .in11x14 => "11 × 14 in",
        };
    }

    /// Width and height in points, upright.
    pub fn size(p: Paper) geo.Vec {
        return switch (p) {
            .a4 => .{ .x = 210 * points_per_mm, .y = 297 * points_per_mm },
            .a3 => .{ .x = 297 * points_per_mm, .y = 420 * points_per_mm },
            .letter => .{ .x = 612, .y = 792 },
            .tabloid => .{ .x = 792, .y = 1224 },
            .in8x10 => .{ .x = 576, .y = 720 },
            .in11x14 => .{ .x = 792, .y = 1008 },
        };
    }
};

/// What goes under each picture.
pub const Labels = enum { none, name, stars };

/// Each picture as edited, or all of them at one exposure and contrast, as on a
/// contact print, to judge the negatives themselves.
pub const Look = enum { edited, straight };

/// Many pictures to a page, or one.
pub const Kind = enum { sheet, single };

/// How large a single print is: as large as the margins allow, or this long.
pub const Size = enum { fit, long_edge };

/// Where a single print sits between the top and bottom margins. A little
/// above the middle looks centred, as on a mounted print.
pub const Place = enum { middle, above };

pub const Layout = struct {
    kind: Kind = .sheet,
    paper: Paper = .a4,
    landscape: bool = false,
    columns: u8 = 5,
    /// Millimetres.
    margin: f32 = 12,
    gap: f32 = 4,
    labels: Labels = .name,
    /// The number on the film before the name.
    frames: bool = false,
    /// A line at the top with the folder, film, camera and date.
    header: bool = true,
    look: Look = .edited,
    sharpen: Medium = .matte,
    // Single prints.
    size: Size = .fit,
    /// Millimetres, the longer side of the picture.
    long_edge: f32 = 180,
    place: Place = .above,
    /// A thin black line around the picture.
    keyline: bool = false,

    pub const min_columns = 1;
    pub const max_columns = 12;
    pub const min_long_edge = 30;
    pub const max_long_edge = 500;
    /// Points.
    pub const keyline_width = 0.75;

    /// A single print is always as edited.
    pub fn shown(l: Layout) Look {
        return if (l.kind == .single) .edited else l.look;
    }

    pub fn page(l: Layout) geo.Vec {
        const s = l.paper.size();
        return if (l.landscape) .{ .x = s.y, .y = s.x } else s;
    }

    /// As kept in the app's settings: words like `columns=5`, in any order.
    pub fn encode(l: Layout, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "kind={t} paper={t} landscape={d} columns={d} margin={d} gap={d} labels={t} frames={d} header={d} look={t} sharpen={t} size={t} long_edge={d} place={t} keyline={d}", .{
            l.kind, l.paper,     @intFromBool(l.landscape), l.columns,               l.margin, l.gap, l.labels, @intFromBool(l.frames), @intFromBool(l.header), l.look, l.sharpen,
            l.size, l.long_edge, l.place,                   @intFromBool(l.keyline),
        }) catch "";
    }

    /// What can't be read keeps its default.
    pub fn decode(text: []const u8) Layout {
        var l: Layout = .{};
        var words = std.mem.tokenizeScalar(u8, text, ' ');
        while (words.next()) |word| {
            const eq = std.mem.findScalar(u8, word, '=') orelse continue;
            const key = word[0..eq];
            const value = word[eq + 1 ..];
            if (std.mem.eql(u8, key, "kind")) {
                l.kind = std.meta.stringToEnum(Kind, value) orelse l.kind;
            } else if (std.mem.eql(u8, key, "size")) {
                l.size = std.meta.stringToEnum(Size, value) orelse l.size;
            } else if (std.mem.eql(u8, key, "long_edge")) {
                l.long_edge = std.math.clamp(std.fmt.parseFloat(f32, value) catch continue, min_long_edge, max_long_edge);
            } else if (std.mem.eql(u8, key, "place")) {
                l.place = std.meta.stringToEnum(Place, value) orelse l.place;
            } else if (std.mem.eql(u8, key, "keyline")) {
                l.keyline = std.mem.eql(u8, value, "1");
            } else if (std.mem.eql(u8, key, "paper")) {
                l.paper = std.meta.stringToEnum(Paper, value) orelse l.paper;
            } else if (std.mem.eql(u8, key, "landscape")) {
                l.landscape = std.mem.eql(u8, value, "1");
            } else if (std.mem.eql(u8, key, "columns")) {
                const n = std.fmt.parseInt(u8, value, 10) catch continue;
                l.columns = std.math.clamp(n, min_columns, max_columns);
            } else if (std.mem.eql(u8, key, "margin")) {
                l.margin = std.math.clamp(std.fmt.parseFloat(f32, value) catch continue, 0, 50);
            } else if (std.mem.eql(u8, key, "gap")) {
                l.gap = std.math.clamp(std.fmt.parseFloat(f32, value) catch continue, 0, 30);
            } else if (std.mem.eql(u8, key, "labels")) {
                l.labels = std.meta.stringToEnum(Labels, value) orelse l.labels;
            } else if (std.mem.eql(u8, key, "frames")) {
                l.frames = std.mem.eql(u8, value, "1");
            } else if (std.mem.eql(u8, key, "header")) {
                l.header = !std.mem.eql(u8, value, "0");
            } else if (std.mem.eql(u8, key, "look")) {
                l.look = std.meta.stringToEnum(Look, value) orelse l.look;
            } else if (std.mem.eql(u8, key, "sharpen")) {
                l.sharpen = std.meta.stringToEnum(Medium, value) orelse l.sharpen;
            }
        }
        return l;
    }
};

/// Sizes of type, in points.
pub const header_size = 9;
pub const label_size = 7;
const header_h = 22;
const name_h = 12;
const stars_h = 10;

/// Where everything goes on the pages, for a number of pictures.
pub const Pages = struct {
    size: geo.Vec,
    /// The line at the top, on every page.
    header: ?Rect,
    columns: usize,
    rows: usize,
    count: usize,
    /// What a picture is fitted into, and how far the next one is.
    box: geo.Vec,
    step: geo.Vec,
    origin: geo.Vec,
    label_h: f32,
    /// For single prints: inside the margins, and where in it the picture goes.
    single: ?struct { area: Rect, place: Place } = null,

    pub fn perPage(p: Pages) usize {
        return p.columns * p.rows;
    }

    pub fn pageOf(p: Pages, index: usize) usize {
        return index / p.perPage();
    }

    /// What picture `index` is fitted into on its page.
    pub fn place(p: Pages, index: usize) Rect {
        const at = index % p.perPage();
        const x = p.origin.x + @as(f32, @floatFromInt(at % p.columns)) * p.step.x;
        const y = p.origin.y + @as(f32, @floatFromInt(at / p.columns)) * p.step.y;
        return .{ .x0 = x, .y0 = y, .x1 = x + p.box.x, .y1 = y + p.box.y };
    }

    /// Where a picture `w` by `h` goes on its page.
    pub fn picture(p: Pages, index: usize, w: f32, h: f32) Rect {
        const r = fit(p.place(index), w, h);
        const s = p.single orelse return r;
        const free = s.area.height() - r.height();
        const y0 = s.area.y0 + free * @as(f32, if (s.place == .above) 0.4 else 0.5);
        return .{ .x0 = r.x0, .y0 = y0, .x1 = r.x1, .y1 = y0 + r.height() };
    }

    /// Where its name and stars go, under the box.
    pub fn label(p: Pages, index: usize) Rect {
        const b = p.place(index);
        return .{ .x0 = b.x0, .y0 = b.y1, .x1 = b.x1, .y1 = b.y1 + p.label_h };
    }

    /// Pixels along the longer side of a box, to print it sharp.
    pub fn pixels(p: Pages) u32 {
        return @intFromFloat(@ceil(@max(p.box.x, p.box.y) / 72 * dpi));
    }
};

/// `ratio` is the height of the pictures over their width, the most usual one
/// if they differ. Always at least one page.
pub fn arrange(l: Layout, n: usize, ratio: f32) Pages {
    if (l.kind == .single) return single(l, n);
    const size = l.page();
    const margin = l.margin * points_per_mm;
    const gap = l.gap * points_per_mm;
    var top = margin;
    var header: ?Rect = null;
    if (l.header) {
        header = .{ .x0 = margin, .y0 = margin, .x1 = size.x - margin, .y1 = margin + header_size * 1.4 };
        top += header_h;
    }
    const label_h: f32 = switch (l.labels) {
        .none => 0,
        .name => name_h,
        .stars => name_h + stars_h,
    };
    const area: geo.Vec = .{ .x = @max(1, size.x - 2 * margin), .y = @max(1, size.y - top - margin) };
    const columns: usize = std.math.clamp(l.columns, Layout.min_columns, Layout.max_columns);
    const cols: f32 = @floatFromInt(columns);
    const box_w = @max(1, (area.x - (cols - 1) * gap) / cols);
    // A row taller than the page still has to go somewhere: shrink it to fit.
    var box: geo.Vec = .{ .x = box_w, .y = box_w * std.math.clamp(ratio, 0.2, 5) };
    if (box.y + label_h > area.y) {
        const k = @max(1, area.y - label_h) / box.y;
        box = .{ .x = box.x * k, .y = box.y * k };
    }
    const row_h = box.y + label_h;
    const rows: usize = @max(1, @as(usize, @intFromFloat(@floor((area.y + gap) / (row_h + gap)))));
    const per = columns * rows;
    // Centred across; the rows start at the top.
    const used_w = cols * box.x + (cols - 1) * gap;
    return .{
        .size = size,
        .header = header,
        .columns = columns,
        .rows = rows,
        .count = @max(1, (n + per - 1) / per),
        .box = box,
        .step = .{ .x = box.x + gap, .y = row_h + gap },
        .origin = .{ .x = (size.x - used_w) / 2, .y = top },
        .label_h = label_h,
    };
}

/// One picture on each page, centred across.
fn single(l: Layout, n: usize) Pages {
    const size = l.page();
    const margin = l.margin * points_per_mm;
    const area: Rect = .{ .x0 = margin, .y0 = margin, .x1 = @max(margin + 1, size.x - margin), .y1 = @max(margin + 1, size.y - margin) };
    const long = l.long_edge * points_per_mm;
    const box: geo.Vec = switch (l.size) {
        .fit => .{ .x = area.width(), .y = area.height() },
        .long_edge => .{ .x = @min(long, area.width()), .y = @min(long, area.height()) },
    };
    return .{
        .size = size,
        .header = null,
        .columns = 1,
        .rows = 1,
        .count = @max(1, n),
        .box = box,
        .step = .{ .x = 0, .y = 0 },
        .origin = .{ .x = (size.x - box.x) / 2, .y = area.y0 + (area.height() - box.y) / 2 },
        .label_h = 0,
        .single = .{ .area = area, .place = l.place },
    };
}

/// A picture `w` by `h` as large as it goes in `box`, centred.
pub fn fit(box: Rect, w: f32, h: f32) Rect {
    if (w <= 0 or h <= 0) return box;
    const k = @min(box.width() / w, box.height() / h);
    const m = box.center();
    return .{ .x0 = m.x - w * k / 2, .y0 = m.y - h * k / 2, .x1 = m.x + w * k / 2, .y1 = m.y + h * k / 2 };
}

/// The height over the width that most pictures have, so that a roll in one
/// format fills its boxes. Landscape 2:3 if none is known.
pub fn usualRatio(ratios: []const f32) f32 {
    var best: f32 = 2.0 / 3.0;
    var most: usize = 0;
    for (ratios) |r| {
        if (!(r > 0)) continue;
        var same: usize = 0;
        for (ratios) |s| same += @intFromBool(@abs(s - r) < 0.03 * r);
        // On a tie, the wider one, so that tall pictures don't make small rows.
        if (same > most or same == most and r < best) {
            most = same;
            best = r;
        }
    }
    return best;
}

// ---------------------------------------------------------------- tests

test "a layout survives being kept in the settings" {
    const l: Layout = .{ .kind = .single, .paper = .in8x10, .landscape = true, .columns = 7, .margin = 8.5, .gap = 2, .labels = .stars, .frames = true, .header = false, .look = .straight, .sharpen = .glossy, .size = .long_edge, .long_edge = 150, .place = .middle, .keyline = true };
    var buf: [256]u8 = undefined;
    try std.testing.expectEqual(l, Layout.decode(l.encode(&buf)));
    try std.testing.expectEqual(Layout{}, Layout.decode(""));
    const odd = Layout.decode("columns=99 paper=folio margin=x look=straight");
    try std.testing.expectEqual(@as(u8, Layout.max_columns), odd.columns);
    try std.testing.expectEqual(Paper.a4, odd.paper);
    try std.testing.expectEqual(@as(f32, 12), odd.margin);
    try std.testing.expectEqual(Look.straight, odd.look);
}

test "pictures fill the page in rows inside the margins" {
    const l: Layout = .{ .columns = 5, .margin = 10, .gap = 4, .labels = .name };
    const p = arrange(l, 36, 2.0 / 3.0);
    const margin = 10 * points_per_mm;
    try std.testing.expectEqual(@as(usize, 5), p.columns);
    try std.testing.expect(p.rows >= 2);
    try std.testing.expectEqual((36 + p.perPage() - 1) / p.perPage(), p.count);
    for (0..36) |i| {
        const b = p.place(i);
        const lab = p.label(i);
        try std.testing.expect(b.x0 >= margin - 0.01 and b.x1 <= p.size.x - margin + 0.01);
        try std.testing.expect(b.y0 >= margin + header_h - 0.01 and lab.y1 <= p.size.y - margin + 0.01);
        try std.testing.expectApproxEqAbs(b.width() * 2.0 / 3.0, b.height(), 0.01);
    }
    // The rows are as wide as the space between the margins.
    try std.testing.expectApproxEqAbs(margin, p.place(0).x0, 0.01);
    try std.testing.expectApproxEqAbs(p.size.x - margin, p.place(4).x1, 0.01);
    // The next page starts at the top again.
    try std.testing.expectEqual(p.place(0).y0, p.place(p.perPage()).y0);
    try std.testing.expectEqual(@as(usize, 1), p.pageOf(p.perPage()));
}

test "a picture too tall for the page is made smaller" {
    const p = arrange(.{ .columns = 1, .header = false, .labels = .none }, 3, 4);
    try std.testing.expectEqual(@as(usize, 1), p.rows);
    try std.testing.expectEqual(@as(usize, 3), p.count);
    try std.testing.expect(p.place(0).y1 <= p.size.y);
    try std.testing.expectApproxEqAbs(4 * p.box.x, p.box.y, 0.01);
}

test "an empty sheet is still a page" {
    try std.testing.expectEqual(@as(usize, 1), arrange(.{}, 0, 1).count);
}

test "landscape turns the paper" {
    const p = arrange(.{ .landscape = true, .paper = .letter }, 1, 1);
    try std.testing.expectEqual(@as(f32, 792), p.size.x);
    try std.testing.expectEqual(@as(f32, 612), p.size.y);
}

test "pictures are fitted into their box without changing shape" {
    const box: Rect = .{ .x0 = 0, .y0 = 0, .x1 = 30, .y1 = 20 };
    const tall = fit(box, 2, 4);
    try std.testing.expectApproxEqAbs(@as(f32, 20), tall.height(), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 10), tall.width(), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 15), tall.center().x, 1e-4);
}

test "boxes take the shape most pictures have" {
    try std.testing.expectApproxEqAbs(@as(f32, 2.0 / 3.0), usualRatio(&.{}), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1), usualRatio(&.{ 1, 1.5, 1.002, 0.999 }), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.667), usualRatio(&.{ 0.667, 1.5 }), 0.01);
}

test "frames are rendered sharp enough for the box" {
    const p = arrange(.{ .columns = 4 }, 1, 2.0 / 3.0);
    try std.testing.expect(@as(f32, @floatFromInt(p.pixels())) >= p.box.x / 72 * dpi);
}

test "a single print is as long as asked, inside the margins, a little above the middle" {
    var l: Layout = .{ .kind = .single, .size = .long_edge, .long_edge = 150, .margin = 15 };
    const p = arrange(l, 3, 0);
    try std.testing.expectEqual(@as(usize, 3), p.count);
    try std.testing.expectEqual(@as(?Rect, null), p.header);
    // Landscape 2:3 on A4 upright.
    const r = p.picture(1, 3000, 2000);
    try std.testing.expectApproxEqAbs(150 * points_per_mm, r.width(), 0.01);
    try std.testing.expectApproxEqAbs(100 * points_per_mm, r.height(), 0.01);
    try std.testing.expectApproxEqAbs(p.size.x / 2, r.center().x, 0.01);
    const below = p.size.y - r.y1;
    try std.testing.expect(below > r.y0);
    try std.testing.expectApproxEqAbs(@as(f32, 150.0 * points_per_mm / 72.0 * dpi), @as(f32, @floatFromInt(p.pixels())), 1);
    // Upright, the long side is the height.
    const t = p.picture(0, 2000, 3000);
    try std.testing.expectApproxEqAbs(150 * points_per_mm, t.height(), 0.01);
    l.place = .middle;
    const m = arrange(l, 1, 0).picture(0, 3000, 2000);
    try std.testing.expectApproxEqAbs(p.size.y / 2, m.center().y, 0.01);
    // Longer than the paper: as large as the margins allow.
    l.long_edge = 500;
    const big = arrange(l, 1, 0).picture(0, 2000, 3000);
    try std.testing.expectApproxEqAbs(p.size.y - 30 * points_per_mm, big.height(), 0.01);
    l.size = .fit;
    const fitted = arrange(l, 1, 0).picture(0, 3000, 2000);
    try std.testing.expectApproxEqAbs(p.size.x - 30 * points_per_mm, fitted.width(), 0.01);
    try std.testing.expectEqual(Look.edited, (Layout{ .kind = .single, .look = .straight }).shown());
}
