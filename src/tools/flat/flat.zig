//! Flat-field correction: a picture of the bare light, taken the way the scans
//! are, says how much of it reaches every part of the sensor.
//!
//! Blurring that picture and dividing by it is the usual way, and falls short:
//! the dark film holder bleeds into the edges, dust on the sensor stays, and
//! without blurring the noise of one picture ends up in all the others. So the
//! light is taken apart here:
//!
//!   shade  what varies slowly, for each colour on its own. It is fitted to the
//!          lit part only, and goes on smoothly under the holder.
//!   spots  what else there is, such as shadows of dust, but only where it
//!          stands out from the noise.
//!
//! Both are in stops, and small enough to be kept with the edit.
const std = @import("std");
const parallel = @import("../../parallel.zig");
const Text = @import("../lens/correction.zig").Text;

pub const Settings = struct {
    enabled: bool = false,
    /// Where it was measured. Only to tell the user.
    path: Text(1024) = .{},
    /// Lens opening it was taken at, 0 if unknown.
    aperture: f32 = 0,
    lens: Text(128) = .{},
    /// Size of the sensor.
    width: u32 = 0,
    height: u32 = 0,
    /// It was taken through clear film.
    film: bool = false,
    /// Remove shadows of dust as well.
    spots: bool = true,
    /// Kept with the edit so that it looks the same even if the picture of the
    /// light is later removed.
    light: Light = .{},

    pub fn use(s: *const Settings) Use {
        return if (s.enabled and s.light.text.len > 0) .{ .light = s.light, .spots = s.spots } else .{};
    }
};

/// What the pixels depend on.
pub const Use = struct { light: Light = .{}, spots: bool = false };

/// The measured light, as text. Empty for none. Equal ones are the same text in
/// the same place, which is there for good: an edit can be copied and compared
/// without a thought about it.
pub const Light = struct {
    text: []const u8 = "",

    /// It belongs to nobody, so copies of an edit can share it.
    pub const shared = true;

    const keeper = std.heap.page_allocator;
    var known: std.StringHashMapUnmanaged(void) = .empty;
    var busy: std.atomic.Value(bool) = .init(false);

    fn lock() void {
        while (busy.swap(true, .acquire)) std.atomic.spinLoopHint();
    }
    fn unlock() void {
        busy.store(false, .release);
    }

    pub fn from(gpa: std.mem.Allocator, f: *const Field) !Light {
        const text = try f.encode(gpa);
        defer gpa.free(text);
        return keep(text);
    }

    fn find(text: []const u8) ?Light {
        lock();
        defer unlock();
        return .{ .text = known.getKey(text) orelse return null };
    }

    fn keep(text: []const u8) !Light {
        if (text.len == 0) return .{};
        lock();
        defer unlock();
        if (known.getKey(text)) |k| return .{ .text = k };
        const own = try keeper.dupe(u8, text);
        errdefer keeper.free(own);
        try known.put(keeper, own, {});
        return .{ .text = own };
    }

    pub fn jsonStringify(l: *const Light, writer: anytype) !void {
        try writer.write(l.text);
    }
    pub fn jsonParse(gpa: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Light {
        const text = try std.json.innerParse([]const u8, gpa, source, options);
        if (find(text)) |l| return l;
        // A damaged one is as good as none.
        var f = Field.decode(std.heap.page_allocator, text) catch return .{};
        f.deinit();
        return keep(text);
    }
};

/// Photosites as they come from the camera.
pub const Mosaic = struct {
    data: [*]const u16,
    stride: usize,
    w: usize,
    h: usize,
    /// The sensor has no colour filters.
    mono: bool = false,
    /// Colour (0 red, 1 green, 2 blue) and black level at (row & 1) * 2 + (col & 1).
    cfa: [4]u8,
    black: [4]f32,
    white: f32,
    /// Electrons a photosite has counted at `white`, more or less.
    electrons: f32 = 45_000,
};

/// Photosites across a cell, the finest detail of a spot.
const cell = 4;
/// Cells across a block, and across the tiles that spots are stored in.
const block = 8;
/// Nodes of the shade are about this many photosites apart.
const spacing = 128;
const chroma_spacing = 512;
const shade_unit = 1.0 / 4096.0; // stops
const most_tiles = 2000;

const Tile = struct { x: u16, y: u16, scale: f32, v: [block * block]i8 };

/// How light varies, in stops, 0 on average. Negative is darker.
pub const Field = struct {
    arena: std.heap.ArenaAllocator,
    w: usize,
    h: usize,
    /// Green, then red and blue relative to it.
    shade: [3]Surface,
    tiles: []Tile = &.{},
    /// There was film in the light. Only known when just measured.
    film: bool = false,

    pub fn deinit(f: *Field) void {
        f.arena.deinit();
    }

    /// The text holds numbers of 16 bits: the size, the surfaces, the tiles.
    pub fn encode(f: *const Field, gpa: std.mem.Allocator) ![]u8 {
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(gpa);
        const put = struct {
            fn put(l: *std.ArrayList(u8), a: std.mem.Allocator, v: anytype) !void {
                var b: [2]u8 = undefined;
                std.mem.writeInt(u16, &b, @bitCast(v), .little);
                try l.appendSlice(a, &b);
            }
        }.put;
        for ([_]usize{ 1, f.w, f.h, f.tiles.len }) |v| try put(&list, gpa, @as(u16, @intCast(v)));
        for (f.shade) |s| {
            try put(&list, gpa, @as(u16, @intCast(s.w)));
            try put(&list, gpa, @as(u16, @intCast(s.h)));
            for (s.v) |v| try put(&list, gpa, @as(i16, @intFromFloat(std.math.clamp(@round(v / shade_unit), -32767, 32767))));
        }
        for (f.tiles) |t| {
            try put(&list, gpa, t.x);
            try put(&list, gpa, t.y);
            try put(&list, gpa, @as(u16, @intFromFloat(std.math.clamp(@ceil(t.scale / shade_unit * 256), 1, 65535))));
            for (t.v) |v| try list.append(gpa, @bitCast(v));
        }
        const coder = std.base64.standard.Encoder;
        const text = try gpa.alloc(u8, coder.calcSize(list.items.len));
        _ = coder.encode(text, list.items);
        return text;
    }

    pub fn decode(gpa: std.mem.Allocator, text: []const u8) !Field {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();
        const coder = std.base64.standard.Decoder;
        const bytes = try a.alloc(u8, try coder.calcSizeForSlice(text));
        try coder.decode(bytes, text);
        var r: Reader = .{ .bytes = bytes };
        if (try r.next(u16) != 1) return error.Unknown;
        const w = try r.next(u16);
        const h = try r.next(u16);
        const count = try r.next(u16);
        if (w < 16 or h < 16 or count > most_tiles) return error.Damaged;
        var shade: [3]Surface = undefined;
        for (&shade) |*s| {
            s.w = try r.next(u16);
            s.h = try r.next(u16);
            if (s.w < 3 or s.h < 3 or s.w > 512 or s.h > 512) return error.Damaged;
            s.v = try a.alloc(f32, s.w * s.h);
            for (s.v) |*v| v.* = @as(f32, @floatFromInt(try r.next(i16))) * shade_unit;
        }
        const tiles = try a.alloc(Tile, count);
        for (tiles) |*t| {
            t.x = try r.next(u16);
            t.y = try r.next(u16);
            t.scale = @as(f32, @floatFromInt(try r.next(u16))) * shade_unit / 256;
            if ((@as(usize, t.x) + 1) * block > w / cell or (@as(usize, t.y) + 1) * block > h / cell) return error.Damaged;
            for (&t.v) |*v| v.* = @bitCast((try r.take(1))[0]);
        }
        return .{ .arena = arena, .w = w, .h = h, .shade = shade, .tiles = tiles };
    }

    const Reader = struct {
        bytes: []const u8,
        fn take(r: *Reader, n: usize) ![]const u8 {
            if (r.bytes.len < n) return error.Damaged;
            defer r.bytes = r.bytes[n..];
            return r.bytes[0..n];
        }
        fn next(r: *Reader, comptime T: type) !T {
            return std.mem.readInt(T, (try r.take(2))[0..2], .little);
        }
    };

    /// Brightness of a colour at a place, 0 to 1 across and down.
    pub fn shadeAt(f: *const Field, colour: usize, x: f32, y: f32) f32 {
        const g = f.shade[0].at(x, y);
        return switch (colour) {
            0 => g + f.shade[1].at(x, y),
            2 => g + f.shade[2].at(x, y),
            else => g,
        };
    }
};

/// Values at even steps from edge to edge, with a smooth curve through them.
pub const Surface = struct {
    w: usize,
    h: usize,
    v: []f32,

    const Place = struct { i: [4]usize, k: [4]f32 };
    fn place(p: f32, n: usize) Place {
        const last: f32 = @floatFromInt(n - 1);
        const q = std.math.clamp(p, 0, 1) * last;
        const i: usize = @min(n - 2, @as(usize, @intFromFloat(q)));
        const t = q - @as(f32, @floatFromInt(i));
        var k: [4]f32 = .{ ((-0.5 * t + 1) * t - 0.5) * t, (1.5 * t - 2.5) * t * t + 1, ((-1.5 * t + 2) * t + 0.5) * t, (0.5 * t - 0.5) * t * t };
        // Past the ends it goes on as it was bending.
        if (i == 0) {
            k = .{ 0, k[1] + 3 * k[0], k[2] - 3 * k[0], k[3] + k[0] };
        }
        if (i + 2 == n) {
            k = .{ k[0] + k[3], k[1] - 3 * k[3], k[2] + 3 * k[3], 0 };
        }
        return .{ .i = .{ i -| 1, i, i + 1, @min(i + 2, n - 1) }, .k = k };
    }

    pub fn at(s: *const Surface, x: f32, y: f32) f32 {
        const px = place(x, s.w);
        const py = place(y, s.h);
        var sum: f32 = 0;
        for (py.i, py.k) |j, kj| for (px.i, px.k) |i, ki| {
            sum += kj * ki * s.v[j * s.w + i];
        };
        return sum;
    }
};

/// What to multiply photosites by, row after row. Each thread has its own.
pub const Rows = struct {
    pub const widest = 4200;
    map: *const Map,
    /// Two rows of cells, and which those are.
    rows: [2][3][widest]f32 = undefined,
    which: [2]usize = @splat(std.math.maxInt(usize)),

    /// Into `out`, for red, green and blue.
    pub fn row(r: *Rows, y: usize, out: *const [3][]f32) void {
        const m = r.map;
        const py = std.math.clamp((@as(f32, @floatFromInt(y)) + 0.5) / cell - 0.5, 0, @as(f32, @floatFromInt(m.ch - 1)));
        const j: usize = @min(m.ch - 2, @as(usize, @intFromFloat(py)));
        const ty = py - @as(f32, @floatFromInt(j));
        for (j..j + 2) |k| if (r.which[k & 1] != k) {
            m.cells(k, &r.rows[k & 1]);
            r.which[k & 1] = k;
        };
        for (out, 0..) |line, c| {
            const a = r.rows[j & 1][c][0..m.cw];
            const b = r.rows[(j + 1) & 1][c][0..m.cw];
            for (line, 0..) |*v, x| {
                const q = (@as(isize, @intCast(x)) * 2 + 1 - cell);
                const i: usize = if (q <= 0) 0 else @min(m.cw - 2, @as(usize, @intCast(q)) / (2 * cell));
                const t = std.math.clamp((@as(f32, @floatFromInt(x)) + 0.5) / cell - 0.5 - @as(f32, @floatFromInt(i)), 0, 1);
                v.* = std.math.lerp(std.math.lerp(a[i], a[i + 1], t), std.math.lerp(b[i], b[i + 1], t), ty);
            }
        }
    }
};

/// A field made to fit a scan.
pub const Map = struct {
    field: *const Field,
    cw: usize,
    ch: usize,
    /// Finds the tiles. Empty for none.
    tiles: []const u16,
    across: usize,

    pub fn init(arena: std.mem.Allocator, f: *const Field, w: usize, h: usize, with_spots: bool) !Map {
        const cw = w / cell;
        const ch = h / cell;
        if (cw < 2 or ch < 2 or cw > Rows.widest) return error.Size;
        const across = cw / block;
        var tiles: []u16 = &.{};
        // Dust is where it is on the same sensor only.
        if (with_spots and f.tiles.len > 0 and f.w == w and f.h == h) {
            tiles = try arena.alloc(u16, across * (ch / block));
            @memset(tiles, 0);
            for (f.tiles, 1..) |t, i| tiles[t.y * across + t.x] = @intCast(i);
        }
        return .{ .field = f, .cw = cw, .ch = ch, .tiles = tiles, .across = across };
    }

    fn cells(m: *const Map, y: usize, out: *[3][Rows.widest]f32) void {
        const fy = (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(m.ch));
        for (0..m.cw) |x| {
            const fx = (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(m.cw));
            const g = m.field.shade[0].at(fx, fy) + m.spot(x, y);
            out[0][x] = @exp2(-g - m.field.shade[1].at(fx, fy));
            out[1][x] = @exp2(-g);
            out[2][x] = @exp2(-g - m.field.shade[2].at(fx, fy));
        }
    }

    fn spot(m: *const Map, x: usize, y: usize) f32 {
        const tx = x / block;
        const ty = y / block;
        if (m.tiles.len == 0 or tx >= m.across or ty * m.across + tx >= m.tiles.len) return 0;
        const i = m.tiles[ty * m.across + tx];
        if (i == 0) return 0;
        const t = &m.field.tiles[i - 1];
        return @as(f32, @floatFromInt(t.v[(y % block) * block + x % block])) * t.scale;
    }
};

/// Even out the light in a small picture, as well as that goes.
pub fn evenPreview(gpa: std.mem.Allocator, use: Use, data: []f32, w: usize, h: usize) void {
    if (use.light.text.len == 0) return;
    var f = Field.decode(gpa, use.light.text) catch return;
    defer f.deinit();
    for (0..h) |y| for (0..w) |x| {
        const at = [2]f32{ (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(w)), (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(h)) };
        data[y * w + x] *= @exp2(-f.shadeAt(1, at[0], at[1]));
    };
}

// ---------------------------------------------------------------- measuring

pub const Problem = error{ TooDark, Overexposed, NotEven, Picture, TooSmall, OutOfMemory };

/// Take the light apart. The result belongs to the caller.
pub fn measure(gpa: std.mem.Allocator, m: Mosaic) Problem!Field {
    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();
    const tmp = scratch.allocator();
    const cw = m.w / cell;
    const ch = m.h / cell;
    const bw = cw / block;
    const bh = ch / block;
    if (bw < 8 or bh < 8 or cw > Rows.widest or m.w > 65535 or m.h > 65535) return error.TooSmall;

    var planes: [3][]f32 = undefined;
    for (&planes) |*p| p.* = try tmp.alloc(f32, cw * ch);
    const clipped = try tmp.alloc(bool, cw * ch);
    parallel.rows(ch, Average{ .m = m, .planes = planes, .clipped = clipped, .cw = cw }, Average.run);

    // Blocks: their median isn't bothered by dust.
    var blocks: [3][]f32 = undefined;
    for (&blocks, planes) |*b, p| {
        b.* = try tmp.alloc(f32, bw * bh);
        parallel.rows(bh, Medians{ .plane = p, .cw = cw, .out = b.*, .bw = bw }, Medians.run);
    }
    const found = try findLight(tmp, blocks[1], bw, bh);
    const lit = found.all;
    var area: usize = 0;
    var bad: usize = 0;
    for (lit, 0..) |l, i| if (l) {
        area += 1;
        for (0..block) |y| for (0..block) |x| {
            bad += @intFromBool(clipped[((i / bw) * block + y) * cw + (i % bw) * block + x]);
        };
    };
    if (area < 64 or area * 33 < bw * bh) return error.TooDark;
    if (bad * 200 > area * block * block) return error.Overexposed;

    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    for (&blocks) |b| toStops(b, found.clean);
    for ([_]usize{ 0, 2 }) |c| for (blocks[c], blocks[1]) |*v, g| {
        v.* -= g;
    };
    var shade: [3]Surface = undefined;
    var level: [3]f32 = undefined;
    for (&shade, &level, [_]usize{ 1, 0, 2 }, [_]usize{ spacing, chroma_spacing, chroma_spacing }) |*s, *l, c, step| {
        s.* = .{ .w = (m.w + step / 2) / step + 1, .h = (m.h + step / 2) / step + 1, .v = undefined };
        s.w = @max(3, s.w);
        s.h = @max(3, s.h);
        s.v = try a.alloc(f32, s.w * s.h);
        l.* = try fit(tmp, s, blocks[c], found.clean, bw, bh, @as(f32, @floatFromInt(step)) / spacing, .{ m.w, m.h });
    }
    var f: Field = .{ .arena = undefined, .w = m.w, .h = m.h, .shade = shade };
    f.tiles = try findSpots(tmp, a, &f, m.electrons, planes, .{ @exp2(level[0] + level[1]), @exp2(level[0]), @exp2(level[0] + level[2]) }, lit, cw, ch, bw, area);
    f.arena = arena;
    return f;
}

/// Average of each colour over the cells, 0 to 1.
const Average = struct {
    m: Mosaic,
    planes: [3][]f32,
    clipped: []bool,
    cw: usize,

    fn run(s: Average, y0: usize, y1: usize) void {
        const m = s.m;
        const range = @max(1, m.white - m.black[0]);
        for (y0..y1) |y| for (0..s.cw) |x| {
            var sum: [3]f32 = @splat(0);
            var n: [3]f32 = @splat(0);
            var peak: f32 = 0;
            for (0..cell) |dy| for (0..cell) |dx| {
                const i = (dy & 1) * 2 + (dx & 1);
                const v = @as(f32, @floatFromInt(m.data[(y * cell + dy) * m.stride + x * cell + dx])) - m.black[i];
                sum[m.cfa[i]] += v;
                n[m.cfa[i]] += 1;
                peak = @max(peak, v);
            };
            // Without filters, what one shows is what all would show.
            if (m.mono) {
                for (s.planes) |p| p[y * s.cw + x] = (sum[0] + sum[1] + sum[2]) / (cell * cell * range);
            } else for (s.planes, sum, n) |p, v, k| p[y * s.cw + x] = v / (@max(1, k) * range);
            s.clipped[y * s.cw + x] = peak > 0.985 * range;
        };
    }
};

const Medians = struct {
    plane: []const f32,
    cw: usize,
    out: []f32,
    bw: usize,

    fn run(s: Medians, y0: usize, y1: usize) void {
        for (y0..y1) |y| for (0..s.bw) |x| {
            var v: [block * block]f32 = undefined;
            for (0..block) |dy| @memcpy(v[dy * block ..][0..block], s.plane[(y * block + dy) * s.cw + x * block ..][0..block]);
            std.mem.sortUnstable(f32, &v, {}, std.sort.asc(f32));
            s.out[y * s.bw + x] = (v[v.len / 2 - 1] + v[v.len / 2]) / 2;
        };
    }
};

fn toStops(v: []f32, lit: []const bool) void {
    for (v, lit) |*x, l| x.* = if (l) @log2(@max(x.*, 1e-6)) else 0;
}

/// Blocks that see the light, and those of them that nothing is in the way of.
const Lit = struct { all: []bool, clean: []bool };

/// Which blocks see the light itself, rather than the holder or its blurred edge.
fn findLight(tmp: std.mem.Allocator, green: []const f32, w: usize, h: usize) !Lit {
    const sorted = try tmp.dupe(f32, green);
    std.mem.sortUnstable(f32, sorted, {}, std.sort.asc(f32));
    const bright = sorted[sorted.len * 97 / 100];
    var lit = try tmp.alloc(bool, w * h);
    if (bright < 0.03) {
        @memset(lit, false);
        return .{ .all = lit, .clean = lit };
    }
    // Light falls off, but never as suddenly as where the holder begins.
    const steep = 0.3;
    for (0..h) |y| for (0..w) |x| {
        const v = green[y * w + x];
        var ok = v > 0.04 * bright;
        if (ok) for (y -| 1..@min(h, y + 2)) |yy| for (x -| 1..@min(w, x + 2)) |xx| {
            if (@abs(@log2(@max(green[yy * w + xx], 1e-6) / v)) > steep) ok = false;
        };
        lit[y * w + x] = ok;
    };
    // The largest area in one piece.
    const mark = try tmp.alloc(u32, w * h);
    @memset(mark, 0);
    const queue = try tmp.alloc(usize, w * h);
    var most: usize = 0;
    var best: u32 = 0;
    var id: u32 = 0;
    for (0..w * h) |start| {
        if (!lit[start] or mark[start] != 0) continue;
        id += 1;
        mark[start] = id;
        queue[0] = start;
        var n: usize = 1;
        var at: usize = 0;
        while (at < n) : (at += 1) {
            const p = queue[at];
            const x = p % w;
            const next = [_]?usize{ if (x > 0) p - 1 else null, if (x + 1 < w) p + 1 else null, if (p >= w) p - w else null, if (p + w < w * h) p + w else null };
            for (next) |q| if (q) |i| if (lit[i] and mark[i] == 0) {
                mark[i] = id;
                queue[n] = i;
                n += 1;
            };
        }
        if (n > most) {
            most = n;
            best = id;
        }
    }
    if (id == 0) return .{ .all = lit, .clean = lit };
    // What it goes all the way around is a shadow in it, not the holder.
    const inside = try tmp.alloc(bool, w * h);
    for (inside, mark) |*o, m| o.* = m == best;
    const seen = try tmp.alloc(bool, w * h);
    @memcpy(seen, inside);
    for (0..w * h) |start| {
        if (seen[start]) continue;
        seen[start] = true;
        queue[0] = start;
        var n: usize = 1;
        var at: usize = 0;
        var open = false;
        while (at < n) : (at += 1) {
            const x = queue[at] % w;
            const y = queue[at] / w;
            if (x == 0 or y == 0 or x + 1 == w or y + 1 == h) open = true;
            for (y -| 1..@min(h, y + 2)) |yy| for (x -| 1..@min(w, x + 2)) |xx| {
                const q = yy * w + xx;
                if (seen[q]) continue;
                seen[q] = true;
                queue[n] = q;
                n += 1;
            };
        }
        if (!open and n * 50 < most) for (queue[0..n]) |q| {
            inside[q] = true;
        };
    }
    // Less a margin for the blur of the edge.
    const all = try tmp.alloc(bool, w * h);
    const clean = try tmp.alloc(bool, w * h);
    for (0..h) |y| for (0..w) |x| {
        var missing: usize = 0;
        for (y -| 1..@min(h, y + 2)) |yy| for (x -| 1..@min(w, x + 2)) |xx| {
            missing += @intFromBool(!inside[yy * w + xx]);
        };
        all[y * w + x] = missing == 0;
        clean[y * w + x] = missing == 0 and mark[y * w + x] == best;
    };
    return .{ .all = all, .clean = clean };
}

/// A curved surface fitted to what is near each node. Unlike an average it has
/// no bias next to the holder or where the light falls off quickly. Blocks that stick out count less.
fn fit(tmp: std.mem.Allocator, s: *Surface, v: []const f32, lit: []const bool, bw: usize, bh: usize, wide: f32, size: [2]usize) !f32 {
    const sigma = 2.0 * wide;
    const known = try tmp.alloc(bool, s.v.len);
    var low: f32 = std.math.inf(f32);
    var high: f32 = -std.math.inf(f32);
    var mean: f64 = 0;
    var total: f64 = 0;
    for (v, lit) |x, l| if (l) {
        low = @min(low, x);
        high = @max(high, x);
        mean += x;
        total += 1;
    };
    const average: f32 = @floatCast(mean / total);
    const Job = struct {
        s: *Surface,
        v: []const f32,
        lit: []const bool,
        known: []bool,
        bw: usize,
        bh: usize,
        sigma: f32,
        average: f32,
        low: f32,
        high: f32,
        /// Blocks across and down, with the rest that is no whole block.
        across: f32,
        down: f32,

        fn run(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| for (0..j.s.w) |x| {
                const px = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(j.s.w - 1)) * j.across - 0.5;
                const py = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(j.s.h - 1)) * j.down - 0.5;
                // Next to the holder, and a little under it, look further.
                const r = j.node(px, py, j.sigma) orelse j.node(px, py, 2 * j.sigma);
                j.known[y * j.s.w + x] = r != null;
                j.s.v[y * j.s.w + x] = (r orelse j.average) - j.average;
            };
        }

        fn node(j: @This(), px: f32, py: f32, width: f32) ?f32 {
            const reach = 3.2 * width;
            const x0: usize = @intFromFloat(@max(0, @ceil(px - reach)));
            const y0: usize = @intFromFloat(@max(0, @ceil(py - reach)));
            const x1: usize = @min(j.bw, @as(usize, @intFromFloat(@max(0, @floor(px + reach) + 1))));
            const y1: usize = @min(j.bh, @as(usize, @intFromFloat(@max(0, @floor(py + reach) + 1))));
            var c: [terms]f32 = undefined;
            for (0..3) |round| {
                var m: [terms][terms + 1]f32 = @splat(@splat(0));
                for (y0..y1) |y| for (x0..x1) |x| {
                    if (!j.lit[y * j.bw + x]) continue;
                    const dx = (@as(f32, @floatFromInt(x)) - px) / width;
                    const dy = (@as(f32, @floatFromInt(y)) - py) / width;
                    const value = j.v[y * j.bw + x];
                    var k = @exp(-(dx * dx + dy * dy) / 2);
                    if (round > 0) {
                        const off = (value - c[0] - c[1] * dx - c[2] * dy - c[3] * dx * dx - c[4] * dx * dy - c[5] * dy * dy) / 0.02;
                        k /= 1 + off * off;
                    }
                    const b = [terms + 1]f32{ 1, dx, dy, dx * dx, dx * dy, dy * dy, value };
                    for (0..terms) |i| for (0..terms + 1) |n| {
                        m[i][n] += k * b[i] * b[n];
                    };
                };
                if (m[0][0] < 0.4 * width) return null;
                // Little on one side only: lean towards level.
                for (1..3) |i| m[i][i] += 0.002 * m[0][0] + 0.01;
                for (3..terms) |i| m[i][i] += 0.01 * m[0][0] + 0.1;
                c = solve(m);
            }
            return std.math.clamp(c[0], j.low - 0.5, j.high + 0.2);
        }
    };
    parallel.rows(s.h, Job{ .s = s, .v = v, .lit = lit, .known = known, .bw = bw, .bh = bh, .sigma = sigma, .average = average, .low = low, .high = high, .across = @as(f32, @floatFromInt(size[0])) / (cell * block), .down = @as(f32, @floatFromInt(size[1])) / (cell * block) }, Job.run);
    // Under the holder it doesn't matter much, as long as it is smooth.
    const next = try tmp.alloc(f32, s.v.len);
    const reached = try tmp.alloc(bool, s.v.len);
    while (std.mem.indexOfScalar(bool, known, false) != null) {
        @memcpy(reached, known);
        @memcpy(next, s.v);
        var any = false;
        for (0..s.h) |y| for (0..s.w) |x| {
            if (known[y * s.w + x]) continue;
            var sum: f32 = 0;
            var n: f32 = 0;
            for (y -| 1..@min(s.h, y + 2)) |yy| for (x -| 1..@min(s.w, x + 2)) |xx| if (known[yy * s.w + xx]) {
                sum += s.v[yy * s.w + xx];
                n += 1;
            };
            if (n == 0) continue;
            next[y * s.w + x] = sum / n;
            reached[y * s.w + x] = true;
            any = true;
        };
        if (!any) break;
        @memcpy(known, reached);
        @memcpy(s.v, next);
    }
    return average;
}

const terms = 6;

fn solve(in: [terms][terms + 1]f32) [terms]f32 {
    var m = in;
    for (0..terms) |i| {
        for (i + 1..terms) |r| {
            const k = m[r][i] / m[i][i];
            for (i..terms + 1) |n| m[r][n] -= k * m[i][n];
        }
    }
    var out: [terms]f32 = undefined;
    var i: usize = terms;
    while (i > 0) {
        i -= 1;
        var v = m[i][terms];
        for (i + 1..terms) |n| v -= m[i][n] * out[n];
        out[i] = v / m[i][i];
    }
    return out;
}

/// What the shade leaves over, where that can't be noise.
fn findSpots(tmp: std.mem.Allocator, a: std.mem.Allocator, f: *Field, electrons: f32, planes: [3][]f32, level: [3]f32, lit: []const bool, cw: usize, ch: usize, bw: usize, area: usize) Problem![]Tile {
    const rest = try tmp.alloc(f32, cw * ch);
    const soft = try tmp.alloc(f32, cw * ch);
    const bh = ch / block;
    const isLit = struct {
        fn at(l: []const bool, w: usize, h: usize, x: usize, y: usize) bool {
            return x / block < w and y / block < h and l[(y / block) * w + x / block];
        }
    }.at;
    // Dust takes away from all colours alike. Together they have less noise.
    const Rest = struct {
        f: *const Field,
        planes: [3][]f32,
        level: [3]f32,
        lit: []const bool,
        cw: usize,
        ch: usize,
        bw: usize,
        out: []f32,
        fn run(j: @This(), y0: usize, y1: usize) void {
            for (y0..y1) |y| for (0..j.cw) |x| {
                const i = y * j.cw + x;
                j.out[i] = 0;
                if (!isLit(j.lit, j.bw, j.ch / block, x, y)) continue;
                const fx = (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(j.cw));
                const fy = (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(j.ch));
                var got: f32 = 0;
                var want: f32 = 0;
                const g = j.f.shade[0].at(fx, fy);
                // Half of the photosites are green.
                for (j.planes, j.level, [3]f32{ 1, 2, 1 }, [3]f32{ j.f.shade[1].at(fx, fy), 0, j.f.shade[2].at(fx, fy) }) |p, l, k, c| {
                    got += k * p[i];
                    want += k * l * @exp2(g + c);
                }
                j.out[i] = @log2(@max(got, 1e-6) / @max(want, 1e-6));
            };
        }
    };
    parallel.rows(ch, Rest{ .f = f, .planes = planes, .level = level, .lit = lit, .cw = cw, .ch = ch, .bw = bw, .out = rest }, Rest.run);
    const Soft = struct {
        in: []const f32,
        out: []f32,
        w: usize,
        h: usize,
        fn run(j: @This(), y0: usize, y1: usize) void {
            const k = [5]f32{ 0.0545, 0.2442, 0.4026, 0.2442, 0.0545 };
            for (y0..y1) |y| for (0..j.w) |x| {
                var sum: f32 = 0;
                for (k, 0..) |kj, dy| {
                    const line = j.in[@min((y + dy) -| 2, j.h - 1) * j.w ..][0..j.w];
                    for (k, 0..) |ki, dx| sum += kj * ki * line[@min((x + dx) -| 2, j.w - 1)];
                }
                j.out[y * j.w + x] = sum;
            };
        }
    };
    parallel.rows(ch, Soft{ .in = rest, .out = soft, .w = cw, .h = ch }, Soft.run);

    // What usually differs from one cell to the next is noise.
    var sizes: std.ArrayList(f32) = .empty;
    var i: usize = 0;
    while (i < rest.len) : (i += 7) if (i % cw + 1 < cw and isLit(lit, bw, bh, i % cw, i / cw) and isLit(lit, bw, bh, i % cw + 1, i / cw)) try sizes.append(tmp, @abs(rest[i] - rest[i + 1]));
    std.mem.sortUnstable(f32, sizes.items, {}, std.sort.asc(f32));
    if (sizes.items.len == 0) return &.{};
    const noise = @max(1e-5, sizes.items[sizes.items.len / 2] * 1.4826 / @sqrt(2.0) * 0.2873); // what is left of it in `soft`

    // Begin where it is certain, and go on to where it fades into the noise.
    const sure = @max(6 * noise, 0.006);
    const faint = @max(3 * noise, 0.002);
    const mark = try tmp.alloc(bool, cw * ch);
    @memset(mark, false);
    var queue: std.ArrayList(u32) = .empty;
    for (soft, 0..) |v, n| if (@abs(v) > sure) {
        mark[n] = true;
        try queue.append(tmp, @intCast(n));
    };
    while (queue.pop()) |p| {
        const x = p % cw;
        const y = p / cw;
        for (y -| 1..@min(ch, y + 2)) |yy| for (x -| 1..@min(cw, x + 2)) |xx| {
            const n = yy * cw + xx;
            if (mark[n] or soft[n] * soft[p] <= 0 or @abs(soft[n]) < faint) continue;
            mark[n] = true;
            try queue.append(tmp, @intCast(n));
        };
    }
    var covered: usize = 0;
    for (mark, soft) |m, v| covered += @intFromBool(m and @abs(v) > 0.02);
    // That much is no dust, but a picture.
    if (covered * 8 > area * block * block) return error.NotEven;

    // How much noise there is in light itself can be told. Film has grain.
    var variance: f32 = 0;
    for (level, [3]f32{ 1, 2, 1 }, [3]f32{ 4, 8, 4 }) |l, k, n| variance += k * k * l / (electrons * n);
    const expected = @sqrt(variance) / (level[0] + 2 * level[1] + level[2]) * 1.4427 * 0.2873;
    f.film = noise > 3 * expected;
    if (f.film and covered * 100 > area * block * block) return error.Picture;

    var list: std.ArrayList(Tile) = .empty;
    for (0..bh) |ty| for (0..bw) |tx| {
        var peak: f32 = 0;
        var v: [block * block]f32 = undefined;
        for (&v, 0..) |*o, n| {
            const at = (ty * block + n / block) * cw + tx * block + n % block;
            // Strong ones are sharper as they were.
            const t = std.math.clamp(@abs(soft[at]) / noise / 12 - 0.5, 0, 1);
            o.* = if (mark[at]) std.math.lerp(soft[at], rest[at], t) else 0;
            peak = @max(peak, @abs(o.*));
        }
        if (peak == 0) continue;
        // As it will be once it has been through `encode`.
        const scale = std.math.clamp(@ceil(peak / 127 / shade_unit * 256), 1, 65535) * shade_unit / 256;
        var t: Tile = .{ .x = @intCast(tx), .y = @intCast(ty), .scale = scale, .v = undefined };
        for (&t.v, v) |*o, x| o.* = @intFromFloat(std.math.clamp(@round(x / scale), -127, 127));
        try list.append(tmp, t);
    };
    if (list.items.len > most_tiles) {
        std.mem.sortUnstable(Tile, list.items, {}, struct {
            fn stronger(_: void, x: Tile, y: Tile) bool {
                return x.scale > y.scale;
            }
        }.stronger);
        list.shrinkRetainingCapacity(most_tiles);
    }
    return a.dupe(Tile, list.items);
}

// ---------------------------------------------------------------- tests

/// A light with a holder around it: brightest off the middle, redder to the
/// right, with a shadow of dust, and the noise of the sensor.
const TestLight = struct {
    const w = 1024;
    const h = 768;
    data: [w * h]u16,

    fn light(colour: usize, x: f32, y: f32) f32 {
        const u = x / w - 0.4;
        const v = y / h - 0.5;
        const all = 1 - 0.2 * (u * u + v * v);
        return all * switch (colour) {
            0 => 0.5 * (1 + 0.2 * u),
            2 => 0.6 * (1 - 0.1 * v),
            else => 1,
        };
    }
    fn dust(x: f32, y: f32) f32 {
        const r = std.math.hypot(x - 600, y - 300);
        return 1 - 0.15 / (1 + @exp((r - 18) / 4));
    }
    fn inside(x: usize, y: usize) bool {
        return x >= 130 and x < w - 100 and y >= 90 and y < h - 120;
    }

    /// Film with grain, and a shape on it that differs by `contrast`.
    fn addFilm(t: *TestLight, contrast: f32) void {
        var prng: std.Random.DefaultPrng = .init(9);
        for (0..h / 4) |y| for (0..w / 4) |x| {
            const shape = std.math.hypot(@as(f32, @floatFromInt(x)) - 100, @as(f32, @floatFromInt(y)) - 90) < 15;
            const k = (1 + 0.015 * prng.random().floatNorm(f32)) * (if (shape) 1 - contrast else 1);
            for (0..4) |dy| for (0..4) |dx| {
                const v = &t.data[(y * 4 + dy) * w + x * 4 + dx];
                v.* = @intFromFloat(4096 + (@as(f32, @floatFromInt(v.*)) - 4096) * k);
            };
        };
    }

    fn mosaic(t: *TestLight, exposure: f32, seed: u64) Mosaic {
        const cfa = [4]u8{ 0, 1, 1, 2 };
        var prng: std.Random.DefaultPrng = .init(seed);
        for (0..h) |y| for (0..w) |x| {
            const fx = @as(f32, @floatFromInt(x)) + 0.5;
            const fy = @as(f32, @floatFromInt(y)) + 0.5;
            const v = if (inside(x, y)) exposure * light(cfa[(y & 1) * 2 + (x & 1)], fx, fy) * dust(fx, fy) else 0.001;
            t.data[y * w + x] = @intFromFloat(std.math.clamp(4096 + 60000 * (v + 0.005 * @sqrt(v) * prng.random().floatNorm(f32)), 0, 65535));
        };
        return .{ .data = &t.data, .stride = w, .w = w, .h = h, .cfa = cfa, .black = @splat(4096), .white = 64096 };
    }
};

test "the light is found up to the holder, for each colour, with the dust" {
    const gpa = std.testing.allocator;
    const t = try gpa.create(TestLight);
    defer gpa.destroy(t);
    var measured = try measure(gpa, t.mosaic(0.8, 1));
    defer measured.deinit();
    // It is none the worse for having been saved.
    const text = try measured.encode(gpa);
    defer gpa.free(text);
    var f: Field = try .decode(gpa, text);
    defer f.deinit();
    try std.testing.expect(!measured.film);
    try std.testing.expect(f.tiles.len > 0 and f.tiles.len < 12);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const map: Map = try .init(arena.allocator(), &f, TestLight.w, TestLight.h, true);
    const rows = try gpa.create(Rows);
    defer gpa.destroy(rows);
    rows.* = .{ .map = &map };
    var gain: [3][TestLight.w]f32 = undefined;
    var ref: [3]f32 = @splat(0);
    for ([_]usize{ 384, 100, 200, 300, 310, 500, 640 }) |y| {
        rows.row(y, &.{ &gain[0], &gain[1], &gain[2] });
        for ([_]usize{ 500, 140, 300, 595, 600, 800, 910 }) |x| for (&ref, 0..) |*r, k| {
            const fx = @as(f32, @floatFromInt(x)) + 0.5;
            const fy = @as(f32, @floatFromInt(y)) + 0.5;
            const v = TestLight.light(k, fx, fy) * TestLight.dust(fx, fy) * gain[k][x];
            if (r.* == 0) r.* = v;
            // Light changes many times faster here than across a real sensor.
            try std.testing.expectApproxEqRel(r.*, v, 0.02);
        };
    }
    // Only what is on the same sensor is in the same place.
    const other: Map = try .init(arena.allocator(), &f, 2048, 1536, true);
    try std.testing.expectEqual(0, other.tiles.len);
}

test "light on a sensor without colour filters has no colour" {
    const gpa = std.testing.allocator;
    const t = try gpa.create(TestLight);
    defer gpa.destroy(t);
    var prng: std.Random.DefaultPrng = .init(3);
    for (0..TestLight.h) |y| for (0..TestLight.w) |x| {
        const fx = @as(f32, @floatFromInt(x)) + 0.5;
        const fy = @as(f32, @floatFromInt(y)) + 0.5;
        const v = if (TestLight.inside(x, y)) 0.8 * TestLight.light(1, fx, fy) * TestLight.dust(fx, fy) else 0.001;
        t.data[y * TestLight.w + x] = @intFromFloat(4096 + 60000 * (v + 0.005 * @sqrt(v) * prng.random().floatNorm(f32)));
    };
    var f = try measure(gpa, .{ .data = &t.data, .stride = TestLight.w, .w = TestLight.w, .h = TestLight.h, .mono = true, .cfa = @splat(1), .black = @splat(4096), .white = 64096 });
    defer f.deinit();
    try std.testing.expect(!f.film);
    try std.testing.expect(f.tiles.len > 0 and f.tiles.len < 12);
    for (f.shade[1..]) |s| for (s.v) |v| try std.testing.expectApproxEqAbs(@as(f32, 0), v, 1e-4);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const map: Map = try .init(arena.allocator(), &f, TestLight.w, TestLight.h, true);
    const rows = try gpa.create(Rows);
    defer gpa.destroy(rows);
    rows.* = .{ .map = &map };
    var gain: [3][TestLight.w]f32 = undefined;
    var ref: f32 = 0;
    for ([_]usize{ 384, 100, 300, 640 }) |y| {
        rows.row(y, &.{ &gain[0], &gain[1], &gain[2] });
        for ([_]usize{ 500, 140, 600, 910 }) |x| {
            const fx = @as(f32, @floatFromInt(x)) + 0.5;
            const fy = @as(f32, @floatFromInt(y)) + 0.5;
            const v = TestLight.light(1, fx, fy) * TestLight.dust(fx, fy) * gain[1][x];
            if (ref == 0) ref = v;
            try std.testing.expectApproxEqRel(ref, v, 0.02);
        }
    }
}

test "what is no picture of the light is refused" {
    const gpa = std.testing.allocator;
    const t = try gpa.create(TestLight);
    defer gpa.destroy(t);
    try std.testing.expectError(error.TooDark, measure(gpa, t.mosaic(0.01, 1)));
    try std.testing.expectError(error.Overexposed, measure(gpa, t.mosaic(1.5, 1)));
    const m = t.mosaic(0.8, 1);
    // Something like a faint negative.
    for (0..TestLight.h) |y| for (0..TestLight.w) |x| if ((x / 50 + y / 50) % 2 == 0) {
        const v = &t.data[y * TestLight.w + x];
        v.* = @intCast(4096 + @as(u32, v.* -| 4096) * 9 / 10);
    };
    try std.testing.expectError(error.NotEven, measure(gpa, m));
}

test "clear film will do, but not one with a picture" {
    const gpa = std.testing.allocator;
    const t = try gpa.create(TestLight);
    defer gpa.destroy(t);
    const m = t.mosaic(0.6, 1);
    t.addFilm(0);
    var f = try measure(gpa, m);
    defer f.deinit();
    try std.testing.expect(f.film);
    _ = t.mosaic(0.6, 1);
    t.addFilm(0.15);
    try std.testing.expectError(error.Picture, measure(gpa, m));
}

test "light is shared between edits, and damage does no harm" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try a.create(TestLight);
    var f = try measure(a, t.mosaic(0.8, 2));
    const s: Settings = .{ .enabled = true, .light = try .from(a, &f), .path = Text(1024).from("/a/b.3FR").? };
    const json = try std.json.Stringify.valueAlloc(a, s, .{});
    const back = try std.json.parseFromSliceLeaky(Settings, a, json, .{});
    try std.testing.expect(std.meta.eql(s, back));
    try std.testing.expectError(error.Damaged, Field.decode(a, s.light.text[0 .. s.light.text.len / 8 * 4]));
    const bad = try std.json.parseFromSliceLeaky(Settings, a, "{\"enabled\":true,\"light\":\"AAAA\"}", .{});
    try std.testing.expectEqual(0, bad.use().light.text.len);
}
