//! Flat-field correction: a picture of the bare light, taken the way the scans
//! are, says how much of it reaches every part of the sensor.
//!
//! Blurring that picture and dividing by it is the usual way, and falls short:
//! the dark film holder bleeds into the edges, dust on the sensor stays, and
//! without blurring the noise of one picture ends up in all the others. So the
//! light is taken apart here:
//!
//!   shade  what varies slowly, for each color on its own. It is fitted to the
//!          lit part only, and goes on smoothly under the holder.
//!   spots  what else there is, such as shadows of dust, but only where it
//!          stands out from the noise.
//!
//! Both are in stops, and small enough to be kept with the edit.
const std = @import("std");
const Text = @import("../../core/text.zig").Text;
const measuring = @import("measure.zig");

pub const Settings = struct {
    enabled: bool = false,
    /// Where it was measured, or the DNG it is from. Only to tell the user.
    path: Text(1024) = .{},
    /// Lens opening it was taken at, 0 if unknown.
    aperture: f32 = 0,
    lens: Text(128) = .{},
    /// Size of the sensor.
    width: u32 = 0,
    height: u32 = 0,
    /// It was taken through clear film.
    film: bool = false,
    /// The picture's own file had it, see gain_map.zig. Not if it was pasted from another one.
    from_file: bool = false,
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

    /// Whether there is more to it than what varies slowly.
    pub fn hasSpots(l: Light) bool {
        // The fourth number, see `Field.encode`.
        var start: [9]u8 = undefined;
        if (l.text.len < 12) return false;
        std.base64.standard.Decoder.decode(&start, l.text[0..12]) catch return false;
        return std.mem.readInt(u16, start[6..8], .little) > 0;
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
    /// The sensor has no color filters.
    mono: bool = false,
    /// Color (0 red, 1 green, 2 blue) and black level at (row & 1) * 2 + (col & 1).
    cfa: [4]u8,
    black: [4]f32,
    white: f32,
    /// Electrons a photosite has counted at `white`, more or less.
    electrons: f32 = 45_000,
};

/// Photosites across a cell, the finest detail of a spot.
pub const cell = 4;
/// Cells across a block, and across the tiles that spots are stored in.
pub const block = 8;
/// Nodes of the shade are about this many photosites apart.
pub const spacing = 128;
pub const chroma_spacing = 512;
pub const shade_unit = 1.0 / 4096.0; // stops
pub const most_tiles = 2000;

pub const Tile = struct { x: u16, y: u16, scale: f32, v: [block * block]i8 };

/// How light varies, in stops. Negative is darker. 0 is the average where it was measured
/// here, and about the brightest part where it is from a DNG.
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

    /// Brightness of a color at a place, 0 to 1 across and down.
    pub fn shadeAt(f: *const Field, color: usize, x: f32, y: f32) f32 {
        const g = f.shade[0].at(x, y);
        return switch (color) {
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

// ---------------------------------------------------------------- tests

/// A light with a holder around it: brightest off the middle, redder to the
/// right, with a shadow of dust, and the noise of the sensor.
const TestLight = struct {
    const w = 1024;
    const h = 768;
    data: [w * h]u16,

    fn light(color: usize, x: f32, y: f32) f32 {
        const u = x / w - 0.4;
        const v = y / h - 0.5;
        const all = 1 - 0.2 * (u * u + v * v);
        return all * switch (color) {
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

test "the light is found up to the holder, for each color, with the dust" {
    const gpa = std.testing.allocator;
    const t = try gpa.create(TestLight);
    defer gpa.destroy(t);
    var measured = try measuring.measure(gpa, t.mosaic(0.8, 1));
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

test "light on a sensor without color filters has no color" {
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
    var f = try measuring.measure(gpa, .{ .data = &t.data, .stride = TestLight.w, .w = TestLight.w, .h = TestLight.h, .mono = true, .cfa = @splat(1), .black = @splat(4096), .white = 64096 });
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
    try std.testing.expectError(error.TooDark, measuring.measure(gpa, t.mosaic(0.01, 1)));
    try std.testing.expectError(error.Overexposed, measuring.measure(gpa, t.mosaic(1.5, 1)));
    const m = t.mosaic(0.8, 1);
    // Something like a faint negative.
    for (0..TestLight.h) |y| for (0..TestLight.w) |x| if ((x / 50 + y / 50) % 2 == 0) {
        const v = &t.data[y * TestLight.w + x];
        v.* = @intCast(4096 + @as(u32, v.* -| 4096) * 9 / 10);
    };
    try std.testing.expectError(error.NotEven, measuring.measure(gpa, m));
}

test "clear film will do, but not one with a picture" {
    const gpa = std.testing.allocator;
    const t = try gpa.create(TestLight);
    defer gpa.destroy(t);
    const m = t.mosaic(0.6, 1);
    t.addFilm(0);
    var f = try measuring.measure(gpa, m);
    defer f.deinit();
    try std.testing.expect(f.film);
    _ = t.mosaic(0.6, 1);
    t.addFilm(0.15);
    try std.testing.expectError(error.Picture, measuring.measure(gpa, m));
}

test "light is shared between edits, and damage does no harm" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try a.create(TestLight);
    var f = try measuring.measure(a, t.mosaic(0.8, 2));
    const s: Settings = .{ .enabled = true, .light = try .from(a, &f), .path = Text(1024).from("/a/b.3FR").? };
    const json = try std.json.Stringify.valueAlloc(a, s, .{});
    const back = try std.json.parseFromSliceLeaky(Settings, a, json, .{});
    try std.testing.expect(std.meta.eql(s, back));
    try std.testing.expectError(error.Damaged, Field.decode(a, s.light.text[0 .. s.light.text.len / 8 * 4]));
    const bad = try std.json.parseFromSliceLeaky(Settings, a, "{\"enabled\":true,\"light\":\"AAAA\"}", .{});
    try std.testing.expectEqual(0, bad.use().light.text.len);
}
