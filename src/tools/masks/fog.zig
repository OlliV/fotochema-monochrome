//! Fog and bands at the edges of the film.
//!
//! Two things go wrong there. Light that leaked into the camera or the holder
//! *exposed* the film some more: shadows get much denser, highlights hardly.
//! And chemistry that worked less or more along an edge changed the *density*
//! by the same amount everywhere, whatever the picture is. So there are two
//! corrections: taking away exposure, and taking away density.
//!
//! What was added is smooth, while a picture is mostly not. `find` looks for
//! the smooth shapes that, once taken away, leave the picture with as few
//! gradients as possible: a surface for the fog and a profile across each edge
//! for the bands. Either could also be part of the picture. A band has to show
//! up all along its edge, and fog has to come in from an edge and lift the
//! darkest tones by about as much as there is of it.
const std = @import("std");
const analysis = @import("../../analysis.zig");
const geo = @import("../frame/geometry.zig");
const mono = @import("../../mono.zig");
const tone = @import("../../tone.zig");
const simd = @import("../../simd.zig");
const Progress = @import("../../progress.zig").Progress;
const ModelName = @import("../../models.zig").Name;
const Rect = geo.Rect;
const Vec = geo.Vec;

const gamma = tone.film_gamma;

// ---- correcting

/// Take away exposure. `l` is log2 of the light through the film and `base` that
/// of clear film. `fog` is counted in what it takes to begin to darken the film.
/// Must match `unfogged` in shaders.metal.
pub fn clear(l: f32, fog: f32, base: f32) f32 {
    const left = 1 - fog * @exp2((l - base) / gamma);
    // What is darker than the fog can't be, but noise can.
    return l - gamma * @log2(if (left > 0.2) left else @max(0.2 * @exp((left - 0.2) / 0.2), 1e-4));
}

/// `clear` for several pixels at once, step by step the same.
pub fn clearLanes(l: simd.F, fog: simd.F, base: f32) simd.F {
    const sp = simd.splat;
    const left = sp(1) - fog * simd.exp2((l - sp(base)) / sp(gamma));
    var kept = left;
    // Rare, and slow to work out for every pixel.
    if (@reduce(.Or, !(left > sp(0.2)))) inline for (0..simd.n) |k| {
        if (!(left[k] > 0.2)) kept[k] = @max(0.2 * @exp((left[k] - 0.2) / 0.2), 1e-4);
    };
    return l - sp(gamma) * simd.log2(kept);
}

/// From the density fog gives to clear film.
pub fn exposure(added: f32) f32 {
    return std.math.pow(f32, 10, added / gamma) - 1;
}
fn density(e: f32) f32 {
    return gamma * std.math.log10(1 + e);
}

/// Where something was found and how strongly, 0 to 1.
pub const Found = struct {
    /// What the map covers, in source pixels. Its border goes on outside.
    box: Rect = .{ .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 },
    map: Map = .{},
    /// The model that found it, by its id in weights.m, if it was one (sky.zig).
    model: ModelName = .{},

    /// For looking up many places.
    pub fn sampler(f: Found) Sampler {
        const d = f.map.values();
        return .{ .box = f.box, .data = d };
    }
};

pub const Sampler = struct {
    box: Rect,
    data: Map.Values,

    pub fn cover(s: Sampler, p: Vec) f32 {
        const d = s.data;
        if (d.w == 0) return 0;
        const x = place(p.x, s.box.x0, s.box.x1, d.w);
        const y = place(p.y, s.box.y0, s.box.y1, d.h);
        const at = struct {
            fn at(v: Map.Values, i: usize, j: usize) f32 {
                return @floatFromInt(v.data[j * v.w + i]);
            }
        }.at;
        const upper = std.math.lerp(at(d, x.i, y.i), at(d, x.i + 1, y.i), x.t);
        const lower = std.math.lerp(at(d, x.i, y.i + 1), at(d, x.i + 1, y.i + 1), x.t);
        return std.math.lerp(upper, lower, y.t) / 65535;
    }
    fn place(v: f32, from: f32, to: f32, n: usize) struct { i: usize, t: f32 } {
        const f = std.math.clamp((v - from) / @max(1e-3, to - from), 0, 1) * @as(f32, @floatFromInt(n - 1));
        const i: usize = @min(n - 2, @as(usize, @intFromFloat(f)));
        return .{ .i = i, .t = f - @as(f32, @floatFromInt(i)) };
    }
};

/// Kept as text, like `flat.Light`: equal ones are the same text in the same
/// place, there for good, so that an edit can be copied and compared.
pub const Map = struct {
    text: []const u8 = "",

    /// It belongs to nobody, so copies of an edit can share it.
    pub const shared = true;

    pub const Values = struct { w: usize = 0, h: usize = 0, data: []const u16 = &.{} };

    /// More than any map has.
    const most = 1 << 24;
    /// Steps in a map that is packed, enough for what has an edge.
    const steps = 63;

    /// The layout, which is the first number: 1, or 2 if it is packed.
    pub fn isPacked(m: Map) bool {
        // The first four letters are its first three bytes.
        return std.mem.startsWith(u8, m.text, "AgA");
    }

    /// For many values that are mostly 0 or 1. The text holds numbers of 16 bits: 2 and the
    /// size. Then the values from 0 to `steps`, a byte each, compressed with zlib.
    pub fn pack(gpa: std.mem.Allocator, w: usize, h: usize, data: []const f32) !Map {
        const flate = std.compress.flate;
        const values_ = try gpa.alloc(u8, w * h);
        defer gpa.free(values_);
        for (values_, data[0 .. w * h]) |*o, v| o.* = @intFromFloat(std.math.clamp(v, 0, 1) * steps + 0.5);
        var out: std.Io.Writer.Allocating = try .initCapacity(gpa, 4096);
        defer out.deinit();
        for ([_]usize{ 2, w, h }) |v| out.writer.writeInt(u16, @intCast(v), .little) catch return error.OutOfMemory;
        const room = try gpa.alloc(u8, flate.max_window_len);
        defer gpa.free(room);
        const packer = try gpa.create(flate.Compress);
        defer gpa.destroy(packer);
        packer.* = flate.Compress.init(&out.writer, room, .zlib, .default) catch return error.OutOfMemory;
        packer.writer.writeAll(values_) catch return error.OutOfMemory;
        packer.finish() catch return error.OutOfMemory;
        const coder = std.base64.standard.Encoder;
        const text = try gpa.alloc(u8, coder.calcSize(out.written().len));
        defer gpa.free(text);
        return keep(coder.encode(text, out.written()));
    }

    fn unpack(data: []u16, bytes: []const u8) !void {
        const flate = std.compress.flate;
        const values_ = try keeper.alloc(u8, data.len);
        defer keeper.free(values_);
        const window = try keeper.alloc(u8, flate.max_window_len);
        defer keeper.free(window);
        var packed_: std.Io.Reader = .fixed(bytes);
        var inflate: flate.Decompress = .init(&packed_, .zlib, window);
        inflate.reader.readSliceAll(values_) catch return error.Damaged;
        for (data, values_) |*o, v| {
            if (v > steps) return error.Damaged;
            o.* = @intCast((@as(u32, v) * 65535 + steps / 2) / steps);
        }
    }

    const keeper = std.heap.page_allocator;
    var known: std.StringHashMapUnmanaged(Values) = .empty;
    var busy: std.atomic.Value(bool) = .init(false);

    fn lock() void {
        while (busy.swap(true, .acquire)) std.atomic.spinLoopHint();
    }
    fn unlock() void {
        busy.store(false, .release);
    }

    pub fn values(m: Map) Values {
        if (m.text.len == 0) return .{};
        lock();
        defer unlock();
        return known.get(m.text) orelse .{};
    }

    /// The text holds numbers of 16 bits: 1, the size, the values.
    fn from(gpa: std.mem.Allocator, w: usize, h: usize, data: []const f32) !Map {
        const bytes = try gpa.alloc(u8, 6 + 2 * w * h);
        defer gpa.free(bytes);
        for ([_]usize{ 1, w, h }, 0..) |v, i| std.mem.writeInt(u16, bytes[2 * i ..][0..2], @intCast(v), .little);
        for (data[0 .. w * h], 3..) |v, i| std.mem.writeInt(u16, bytes[2 * i ..][0..2], @intFromFloat(std.math.clamp(v, 0, 1) * 65535 + 0.5), .little);
        const coder = std.base64.standard.Encoder;
        const text = try gpa.alloc(u8, coder.calcSize(bytes.len));
        defer gpa.free(text);
        return keep(coder.encode(text, bytes));
    }

    fn keep(text: []const u8) !Map {
        lock();
        defer unlock();
        if (known.getKey(text)) |k| return .{ .text = k };
        const coder = std.base64.standard.Decoder;
        const bytes = try keeper.alloc(u8, coder.calcSizeForSlice(text) catch return error.Damaged);
        defer keeper.free(bytes);
        coder.decode(bytes, text) catch return error.Damaged;
        const number = struct {
            fn number(b: []const u8, i: usize) u16 {
                return std.mem.readInt(u16, b[2 * i ..][0..2], .little);
            }
        }.number;
        if (bytes.len < 6 or number(bytes, 0) != 1 and number(bytes, 0) != 2) return error.Damaged;
        const is_packed = number(bytes, 0) == 2;
        const w: usize = number(bytes, 1);
        const h: usize = number(bytes, 2);
        if (w < 2 or h < 2 or w * h > most or !is_packed and bytes.len != 6 + 2 * w * h) return error.Damaged;
        const data = try keeper.alloc(u16, w * h);
        errdefer keeper.free(data);
        if (is_packed) try unpack(data, bytes[6..]) else for (data, 3..) |*v, i| v.* = number(bytes, i);
        const own = try keeper.dupe(u8, text);
        errdefer keeper.free(own);
        try known.put(keeper, own, .{ .w = w, .h = h, .data = data });
        return .{ .text = own };
    }

    pub fn jsonStringify(m: *const Map, writer: anytype) !void {
        try writer.write(m.text);
    }
    pub fn jsonParse(gpa: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Map {
        const text = try std.json.innerParse([]const u8, gpa, source, options);
        if (text.len == 0) return .{};
        // Without it the mask would do nothing and be saved that way.
        return keep(text) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Damaged => error.InvalidCharacter,
        };
    }
};

// ---- finding

pub const Fault = struct {
    kind: enum { leak, dense, thin },
    where: Found,
    /// Density to take away where it is strongest; negative for `thin`.
    amount: f32,
};

/// Cells along the longer side of what is looked at.
const long = 200;
/// Cells between the nodes of the surface.
const step = 4;
/// Over how far differences are taken. Long ones see slow changes better, short
/// ones are less often interrupted by the picture.
const strides = [_]usize{ 1, 2, 4, 8 };
/// Nodes of a profile, from an edge inwards, and how deep that is, as a part of
/// the shorter side.
const deep = 24;
const reach = 0.14;
/// Stretches of an edge that have to agree on a band, and how many of them do.
const stretches = 12;
const agreeing = 10;
/// A clear band may miss one more, as other things can lie over it.
const clear_band = 0.08;
/// Density a band differs by to be worth mentioning.
const least_band = 0.03;
/// Exposure at the strongest point; about 0.24 D on clear film.
const least_fog = 1.5;

const Profiles = [4][deep + 1]f32;

/// At most three. `view` says which part of the scan the picture is.
pub fn find(gpa: std.mem.Allocator, proxy: *const mono.Proxy, view: geo.View, base: f32, range: f32, progress: *Progress) ![]const Fault {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var area = view.geometry.crop;
    // Uncropped, there is a holder around it.
    if (try analysis.measureFilm(gpa, proxy, view)) |film| area = film.frame;
    if (area.width() < 400 or area.height() < 400) return &.{};
    const cell = @max(area.width(), area.height()) / long;
    var s: Scene = .{
        .gpa = arena,
        .w = @intFromFloat(@max(16, @round(area.width() / cell))),
        .h = @intFromFloat(@max(16, @round(area.height() / cell))),
        .d = undefined,
        .ok = undefined,
    };
    s.d = try arena.alloc(f32, s.w * s.h);
    s.ok = try arena.alloc(bool, s.w * s.h);
    const m = view.mapping();
    const fine: usize = @intFromFloat(@max(1, @round(cell / mono.Proxy.factor)));
    const cw = area.width() / @as(f32, @floatFromInt(s.w));
    const ch = area.height() / @as(f32, @floatFromInt(s.h));
    for (0..s.h) |y| for (0..s.w) |x| {
        var sum: f32 = 0;
        var n: f32 = 0;
        for (0..fine) |j| for (0..fine) |i| {
            const k = @as(f32, @floatFromInt(fine));
            const p = m.apply(.{
                .x = area.x0 + (@as(f32, @floatFromInt(x)) + (@as(f32, @floatFromInt(i)) + 0.5) / k) * cw,
                .y = area.y0 + (@as(f32, @floatFromInt(y)) + (@as(f32, @floatFromInt(j)) + 0.5) / k) * ch,
            });
            sum += base - std.math.log10(@max(proxy.sample(p.x, p.y) orelse continue, 1e-6));
            n += 1;
        };
        s.ok[y * s.w + x] = n > 0;
        s.d[y * s.w + x] = if (n > 0) std.math.clamp(sum / n, -0.3, 3) else 0;
    };
    try s.dropBorders(range);
    const r = try s.find(progress) orelse return &.{};

    // The maps are upright in the scan, whichever way the picture is turned.
    var box: Rect = .{ .x0 = std.math.inf(f32), .y0 = std.math.inf(f32), .x1 = -std.math.inf(f32), .y1 = -std.math.inf(f32) };
    for (0..9) |i| for ([_]Vec{
        .{ .x = std.math.lerp(area.x0, area.x1, @as(f32, @floatFromInt(i)) / 8), .y = area.y0 },
        .{ .x = std.math.lerp(area.x0, area.x1, @as(f32, @floatFromInt(i)) / 8), .y = area.y1 },
        .{ .x = area.x0, .y = std.math.lerp(area.y0, area.y1, @as(f32, @floatFromInt(i)) / 8) },
        .{ .x = area.x1, .y = std.math.lerp(area.y0, area.y1, @as(f32, @floatFromInt(i)) / 8) },
    }) |q| {
        const p = m.apply(q);
        box = .{ .x0 = @min(box.x0, p.x), .y0 = @min(box.y0, p.y), .x1 = @max(box.x1, p.x), .y1 = @max(box.y1, p.y) };
    };
    const most: f32 = 128;
    const per = @max(box.width(), box.height()) / (most - 1);
    const mw: usize = @intFromFloat(@max(2, @round(box.width() / per) + 1));
    const mh: usize = @intFromFloat(@max(2, @round(box.height() / per) + 1));
    const fogs = try arena.alloc(f32, mw * mh);
    const bands = try arena.alloc(f32, mw * mh);
    for (0..mh) |y| for (0..mw) |x| {
        const q = view.toFrame(.{
            .x = std.math.lerp(box.x0, box.x1, @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(mw - 1))),
            .y = std.math.lerp(box.y0, box.y1, @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(mh - 1))),
        });
        const cx = std.math.clamp((q.x - area.x0) / cw - 0.5, 0, @as(f32, @floatFromInt(s.w - 1)));
        const cy = std.math.clamp((q.y - area.y0) / ch - 0.5, 0, @as(f32, @floatFromInt(s.h - 1)));
        fogs[y * mw + x] = s.surface(r.fog, cx, cy);
        bands[y * mw + x] = s.band(&r.bands, cx, cy);
    };

    var out: std.ArrayList(Fault) = .empty;
    errdefer out.deinit(gpa);
    const layer = try arena.alloc(f32, mw * mh);
    for ([_]@FieldType(Fault, "kind"){ .leak, .dense, .thin }) |kind| {
        const from = if (kind == .leak) fogs else bands;
        const sign: f32 = if (kind == .thin) -1 else 1;
        var top: f32 = 0;
        for (layer, from) |*o, v| {
            o.* = @max(0, sign * v);
            top = @max(top, o.*);
        }
        if (top < @as(f32, if (kind == .leak) least_fog else least_band) / 2) continue;
        for (layer) |*v| v.* /= top;
        try out.append(gpa, .{
            .kind = kind,
            .where = .{ .box = box, .map = try .from(arena, mw, mh, layer) },
            .amount = if (kind == .leak) density(top) else sign * top,
        });
    }
    return out.toOwnedSlice(gpa);
}

const Result = struct { fog: []f32, bands: Profiles };

/// What is known about the picture, and what is done to it. The unknowns are
/// the fog at each node, then the profiles.
const Scene = struct {
    gpa: std.mem.Allocator, // an arena
    w: usize,
    h: usize,
    /// Density above clear film.
    d: []f32,
    ok: []bool,

    const State = struct {
        fog: []f32,
        bands: Profiles = @splat(@splat(0)),
        /// Which edges may have a band.
        sides: [4]bool = @splat(true),
        /// Where there may be fog; everywhere if null.
        where: ?[]const bool = null,
        /// As much as there can be at each node.
        most: []const f32,
    };

    fn nx(s: *const Scene) usize {
        return (s.w - 1) / step + 2;
    }
    fn ny(s: *const Scene) usize {
        return (s.h - 1) / step + 2;
    }

    fn find(s: *Scene, progress: *Progress) !?Result {
        const n = s.nx() * s.ny();
        var state: State = .{ .fog = try s.gpa.alloc(f32, n), .most = try s.ceiling() };
        @memset(state.fog, 0);
        // First with everything allowed, to see where fog is likely; then the
        // bands, with only that fog out of the way; then what is left of both.
        try progress.stage(333, rounds);
        try s.solve(&state, progress);
        const where = try s.leaks(&state);
        state.where = where;
        confine(&state);
        try progress.stage(667, rounds);
        try s.solve(&state, progress);
        for (&state.sides, 0..) |*side, i| {
            var low: f32 = 0;
            var high: f32 = 0;
            for (state.bands[i]) |v| {
                low = @min(low, v);
                high = @max(high, v);
            }
            side.* = high - low > least_band and try s.agreement(&state, i) >= agreeing - @as(usize, @intFromBool(high - low > clear_band));
        }
        if (std.mem.eql(bool, &state.sides, &@as([4]bool, @splat(false))) and std.mem.findScalar(bool, where, true) == null) return null;
        try progress.stage(1000, rounds);
        try s.solve(&state, progress);
        confine(&state);
        return .{ .fog = state.fog, .bands = state.bands };
    }

    fn confine(state: *State) void {
        for (state.fog, state.where.?) |*v, in| {
            if (!in) v.* = 0;
        }
    }

    /// Lines at the edges that are no picture: unexposed film, or the holder.
    fn dropBorders(s: *Scene, range: f32) !void {
        const line = try s.gpa.alloc(f32, @max(s.w, s.h));
        for (0..4) |side| {
            const upright = side < 2;
            const across = if (upright) s.w else s.h;
            const v = line[0..if (upright) s.h else s.w];
            for (0..across / 20) |k| {
                const z = if (side & 1 == 0) k else across - 1 - k;
                for (v, 0..) |*o, i| o.* = s.d[if (upright) i * s.w + z else z * s.w + i];
                std.mem.sort(f32, v, {}, std.sort.asc(f32));
                const none = v[v.len * 3 / 4] < 0.06 or v[v.len / 4] > range + 0.3;
                // The first is always partly outside.
                if (!none and k > 0) break;
                for (0..v.len) |i| s.ok[if (upright) i * s.w + z else z * s.w + i] = false;
            }
        }
    }

    /// Fog can't be more than the darkest tones nearby.
    fn ceiling(s: *Scene) ![]const f32 {
        const cols = s.nx();
        const rows = s.ny();
        const low = try s.gpa.alloc(f32, cols * rows);
        const most = try s.gpa.alloc(f32, cols * rows);
        const r = @min(s.w, s.h) / 14;
        var near: std.ArrayList(f32) = .empty;
        for (0..rows) |j| for (0..cols) |i| {
            near.clearRetainingCapacity();
            const x = @min(i * step, s.w - 1);
            const y = @min(j * step, s.h - 1);
            for (y -| r..@min(s.h, y + r + 1)) |b| for (x -| r..@min(s.w, x + r + 1)) |a| {
                if (s.ok[b * s.w + a]) try near.append(s.gpa, s.d[b * s.w + a]);
            };
            std.mem.sort(f32, near.items, {}, std.sort.asc(f32));
            low[j * cols + i] = if (near.items.len < 8) 0 else @max(0, light(near.items[near.items.len / 50]) - 0.9);
        };
        // Where fog ends, what is dark lies beside it. So take the most of the
        // least, which follows a slope.
        const k = r / step + 1;
        for (0..rows) |j| for (0..cols) |i| {
            var v: f32 = 0;
            for (j -| k..@min(rows, j + k + 1)) |b| for (i -| k..@min(cols, i + k + 1)) |a| {
                v = @max(v, low[b * cols + a]);
            };
            most[j * cols + i] = v;
        };
        return most;
    }

    /// The parts of the surface that are fog rather than picture.
    fn leaks(s: *Scene, state: *const State) ![]bool {
        const cols = s.nx();
        const rows = s.ny();
        const f = state.fog;
        const in = try s.gpa.alloc(bool, f.len);
        const seen = try s.gpa.alloc(bool, f.len);
        @memset(in, false);
        @memset(seen, false);
        var stack: std.ArrayList(usize) = .empty;
        var part: std.ArrayList(usize) = .empty;
        const at_edge = struct {
            fn at_edge(i: usize, c: usize, r: usize) bool {
                return i % c <= 1 or i / c <= 1 or i % c + 3 >= c or i / c + 3 >= r;
            }
        }.at_edge;
        for (0..f.len) |first| {
            if (!at_edge(first, cols, rows) or seen[first] or f[first] < least_fog / 4.0) continue;
            part.clearRetainingCapacity();
            try stack.append(s.gpa, first);
            seen[first] = true;
            while (stack.pop()) |i| {
                try part.append(s.gpa, i);
                const x = i % cols;
                const y = i / cols;
                const beside = [4]?usize{ if (x > 0) i - 1 else null, if (x + 1 < cols) i + 1 else null, if (y > 0) i - cols else null, if (y + 1 < rows) i + cols else null };
                for (beside) |maybe| if (maybe) |j| if (!seen[j] and f[j] >= least_fog / 4.0) {
                    seen[j] = true;
                    try stack.append(s.gpa, j);
                };
            }
            var peak: f32 = 0;
            var edge: f32 = 0;
            var both: f32 = 0;
            var own: f32 = 0;
            for (part.items) |i| {
                peak = @max(peak, f[i]);
                if (at_edge(i, cols, rows)) edge = @max(edge, f[i]);
                own += f[i] * f[i];
                both += f[i] * state.most[i];
            }
            // Strongest at an edge, and most of what the darkest tones are.
            if (peak < least_fog or edge < 0.8 * peak or own < 0.4 * both) continue;
            const grow = 6;
            for (part.items) |i| {
                const x = i % cols;
                const y = i / cols;
                for (y -| grow..@min(rows, y + grow + 1)) |b| @memset(in[b * cols + (x -| grow) .. b * cols + @min(cols, x + grow + 1)], true);
            }
        }
        return in;
    }

    /// How many stretches of an edge show the band by themselves.
    fn agreement(s: *Scene, state: *const State, side: usize) !usize {
        const upright = side < 2;
        const along = if (upright) s.h else s.w;
        const across = if (upright) s.w else s.h;
        const short: f32 = @floatFromInt(@min(s.w, s.h));
        const by = 2;
        const profile = &state.bands[side];
        var steps: std.ArrayList(f32) = .empty;
        var agree: usize = 0;
        for (0..stretches) |m| {
            var both: f32 = 0;
            var own: f32 = 0;
            for (0..@as(usize, @intFromFloat(reach * short))) |k| {
                steps.clearRetainingCapacity();
                const expected = along_profile(profile, @as(f32, @floatFromInt(k + by)) / short) - along_profile(profile, @as(f32, @floatFromInt(k)) / short);
                for (m * along / stretches..(m + 1) * along / stretches) |t| {
                    const z0 = if (side & 1 == 0) k else across - 1 - k;
                    const z1 = if (side & 1 == 0) k + by else across - 1 - k - by;
                    const p = if (upright) [2]usize{ z0, t } else [2]usize{ t, z0 };
                    const q = if (upright) [2]usize{ z1, t } else [2]usize{ t, z1 };
                    if (!s.ok[p[1] * s.w + p[0]] or !s.ok[q[1] * s.w + q[0]]) continue;
                    try steps.append(s.gpa, gamma * std.math.log10(s.exposed(state, q[0], q[1]) / s.exposed(state, p[0], p[1])));
                }
                if (steps.items.len < 4) continue;
                std.mem.sort(f32, steps.items, {}, std.sort.asc(f32));
                both += expected * steps.items[steps.items.len / 2];
                own += expected * expected;
            }
            const share = both / @max(own, 1e-9);
            agree += @intFromBool(share > 0.55 and share < 1.6);
        }
        return agree;
    }

    /// The exposure left without the fog.
    fn exposed(s: *const Scene, state: *const State, x: usize, y: usize) f32 {
        return @max(light(s.d[y * s.w + x]) - around(s.nx(), x, y).of(state.fog), 0.8);
    }

    /// Find what leaves the fewest gradients. The absolute sum of those is what
    /// counts, so that the contours of the picture don't: least squares, with
    /// weights from the round before.
    const rounds = 14;

    fn solve(s: *Scene, state: *State, progress: *Progress) !void {
        const cols = s.nx();
        const rows = s.ny();
        const n = cols * rows;
        const w = s.w;
        const h = s.h;
        const size: f32 = @floatFromInt(w * h);
        var sums: Sums = try .init(s.gpa, n, 3 * cols + 1, 4 * deep);
        const right = try s.gpa.alloc(f32, n + 4 * deep);
        const e = try s.gpa.alloc(f32, w * h);
        const d = try s.gpa.alloc(f32, w * h);
        const over = try s.gpa.alloc(bool, n);
        @memset(over, false);
        for (0..rounds) |round| {
            if (!progress.next()) return error.Stopped;
            for (0..h) |y| for (0..w) |x| {
                const i = y * w + x;
                e[i] = s.exposed(state, x, y);
                d[i] = gamma * std.math.log10(e[i]) - s.band(&state.bands, @floatFromInt(x), @floatFromInt(y));
            };
            sums.reset();
            @memset(right, 0);
            const least: f32 = if (round < 2) 0.03 else 0.01;
            for (strides) |by| for ([2][2]usize{ .{ by, 0 }, .{ 0, by } }) |to| for (0..h - to[1]) |y| for (0..w - to[0]) |x| {
                const x2 = x + to[0];
                const y2 = y + to[1];
                const i = y * w + x;
                const j = y2 * w + x2;
                if (!s.ok[i] or !s.ok[j]) continue;
                // What the same step in fog does to the density here.
                const slope = gamma / std.math.ln10 / (0.5 * (e[i] + e[j]));
                const step_here = d[j] - d[i];
                const weight = 1 / (@abs(step_here) + least) / @sqrt(@as(f32, @floatFromInt(by)));
                var t: Terms = .{};
                t.nodes(around(cols, x, y), -slope);
                t.nodes(around(cols, x2, y2), slope);
                t.profiles(s.depths(@floatFromInt(x), @floatFromInt(y)), n, -1);
                t.profiles(s.depths(@floatFromInt(x2), @floatFromInt(y2)), n, 1);
                var now: f32 = 0;
                for (t.id[0..t.len], t.k[0..t.len]) |id, k| now += k * if (id < n) state.fog[id] else state.bands[(id - n) / deep][(id - n) % deep];
                const pull = weight * (step_here + now);
                for (t.id[0..t.len], t.k[0..t.len]) |a, ka| {
                    right[a] += pull * ka;
                    for (t.id[0..t.len], t.k[0..t.len]) |b, kb| sums.add(a, b, weight * ka * kb);
                }
            };
            // Smooth, and nothing where nothing speaks for it: far from the
            // edges, and where it is too bright to tell.
            const smooth_fog = 1e-4 * size;
            for (0..rows) |j| for (0..cols) |i| {
                const o = j * cols + i;
                const deeps = s.depths(@floatFromInt(@min(i * step, w - 1)), @floatFromInt(@min(j * step, h - 1)));
                const inside = @max(0, (@min(@min(deeps[0], deeps[1]), @min(deeps[2], deeps[3])) - 0.35) / 0.15);
                const most = state.most[o];
                sums.add(o, o, 1e-3 + size * (1e-6 * (1 + std.math.pow(f32, most / 5, 4)) + 0.002 * inside * inside));
                if (state.where) |in| if (!in[o]) sums.add(o, o, 3e-4 * size);
                // Held at the limit every other round, to see if it still wants out.
                if (over[o] and round % 2 == 1) {
                    sums.add(o, o, 0.01 * size);
                    right[o] += 0.01 * size * most;
                }
                if (i + 2 < cols) sums.straight(smooth_fog, .{ o, o + 1, o + 2 });
                if (j + 2 < rows) sums.straight(smooth_fog, .{ o, o + cols, o + 2 * cols });
            };
            const smooth_band = 0.03 * size;
            for (0..4) |side| for (0..deep) |i| {
                const o = n + side * deep + i;
                sums.add(o, o, size * @as(f32, if (state.sides[side]) 1e-4 else 100));
                if (i + 2 < deep) sums.straight(smooth_band, .{ o, o + 1, o + 2 });
                if (i + 2 == deep) { // it ends in zero
                    sums.add(o, o, smooth_band);
                    sums.add(o + 1, o + 1, 4 * smooth_band);
                    sums.add(o + 1, o, -2 * smooth_band);
                }
            };
            sums.solve(right);
            for (state.fog, right[0..n], state.most, over) |*v, r, most, *o| {
                o.* = r > most - 0.001;
                v.* = std.math.clamp(r, 0, most);
            }
            for (&state.bands, 0..) |*b, side| @memcpy(b[0..deep], right[n + side * deep ..][0..deep]);
        }
    }

    /// Of each edge, as parts of the shorter side.
    fn depths(s: *const Scene, x: f32, y: f32) [4]f32 {
        const short: f32 = @floatFromInt(@min(s.w, s.h));
        const right: f32 = @floatFromInt(s.w - 1);
        const bottom: f32 = @floatFromInt(s.h - 1);
        return .{ x / short, (right - x) / short, y / short, (bottom - y) / short };
    }

    fn band(s: *const Scene, bands: *const Profiles, x: f32, y: f32) f32 {
        var sum: f32 = 0;
        for (bands, s.depths(x, y)) |*b, depth| sum += along_profile(b, depth);
        return sum;
    }

    fn surface(s: *const Scene, v: []const f32, x: f32, y: f32) f32 {
        const cols = s.nx();
        const i: usize = @min(cols - 2, @as(usize, @intFromFloat(x / step)));
        const j: usize = @min(s.ny() - 2, @as(usize, @intFromFloat(y / step)));
        const tx = x / step - @as(f32, @floatFromInt(i));
        const ty = y / step - @as(f32, @floatFromInt(j));
        const o = j * cols + i;
        return std.math.lerp(std.math.lerp(v[o], v[o + 1], tx), std.math.lerp(v[o + cols], v[o + cols + 1], tx), ty);
    }
};

/// Exposure from density; 1 is as much as clear film.
fn light(d: f32) f32 {
    return std.math.pow(f32, 10, d / gamma);
}

fn along_profile(b: *const [deep + 1]f32, depth: f32) f32 {
    const p = nodeAt(depth) orelse return 0;
    return std.math.lerp(b[p.i], b[p.i + 1], p.t);
}
fn nodeAt(depth: f32) ?struct { i: usize, t: f32 } {
    const f = depth / reach * deep;
    if (f >= deep) return null;
    const i: usize = @intFromFloat(@max(0, f));
    return .{ .i = i, .t = f - @as(f32, @floatFromInt(i)) };
}

const Around = struct {
    i: [4]usize,
    k: [4]f32,

    fn of(a: Around, v: []const f32) f32 {
        var sum: f32 = 0;
        for (a.i, a.k) |i, k| sum += v[i] * k;
        return sum;
    }
};
fn around(cols: usize, x: usize, y: usize) Around {
    const tx = @as(f32, @floatFromInt(x % step)) / step;
    const ty = @as(f32, @floatFromInt(y % step)) / step;
    const o = y / step * cols + x / step;
    return .{ .i = .{ o, o + 1, o + cols, o + cols + 1 }, .k = .{ (1 - tx) * (1 - ty), tx * (1 - ty), (1 - tx) * ty, tx * ty } };
}

/// The unknowns that one difference depends on.
const Terms = struct {
    id: [24]usize = undefined,
    k: [24]f32 = undefined,
    len: usize = 0,

    fn put(t: *Terms, id: usize, v: f32) void {
        if (v == 0) return;
        for (t.id[0..t.len], t.k[0..t.len]) |o, *k| if (o == id) {
            k.* += v;
            return;
        };
        t.id[t.len] = id;
        t.k[t.len] = v;
        t.len += 1;
    }
    fn nodes(t: *Terms, a: Around, by: f32) void {
        for (a.i, a.k) |i, k| t.put(i, k * by);
    }
    fn profiles(t: *Terms, deeps: [4]f32, first: usize, by: f32) void {
        for (deeps, 0..) |depth, side| {
            const p = nodeAt(depth) orelse continue;
            t.put(first + side * deep + p.i, by * (1 - p.t));
            if (p.i + 1 < deep) t.put(first + side * deep + p.i + 1, by * p.t);
        }
    }
};

/// Equations of which each only has to do with those shortly before it, but for
/// the last few. The lower half, each row from its first entry on.
const Sums = struct {
    first: []usize,
    row: [][]f32,

    fn init(arena: std.mem.Allocator, n: usize, width: usize, full: usize) !Sums {
        const s: Sums = .{ .first = try arena.alloc(usize, n + full), .row = try arena.alloc([]f32, n + full) };
        for (s.first, s.row, 0..) |*f, *r, i| {
            f.* = if (i < n) i -| width else 0;
            r.* = try arena.alloc(f32, i + 1 - f.*);
        }
        return s;
    }
    fn reset(s: *Sums) void {
        for (s.row) |r| @memset(r, 0);
    }
    fn add(s: *Sums, i: usize, j: usize, v: f32) void {
        if (j <= i) s.row[i][j - s.first[i]] += v;
    }
    /// Three in a row should lie on a line.
    fn straight(s: *Sums, weight: f32, id: [3]usize) void {
        const k = [3]f32{ 1, -2, 1 };
        for (id, k) |i, a| for (id, k) |j, b| s.add(i, j, weight * a * b);
    }

    fn dot(a: []const f32, b: []const f32) f32 {
        const lanes = 16;
        const V = @Vector(lanes, f32);
        var many: V = @splat(0);
        var i: usize = 0;
        while (i + lanes <= a.len) : (i += lanes) many += @as(V, a[i..][0..lanes].*) * @as(V, b[i..][0..lanes].*);
        var sum = @reduce(.Add, many);
        while (i < a.len) : (i += 1) sum += a[i] * b[i];
        return sum;
    }

    /// By Cholesky's method; the answer replaces `v`.
    fn solve(s: *Sums, v: []f32) void {
        for (s.row, s.first, 0..) |ri, fi, i| for (fi..i + 1) |j| {
            const from = @max(fi, s.first[j]);
            const n = j - from;
            const x = ri[j - fi] - dot(ri[from - fi ..][0..n], s.row[j][from - s.first[j] ..][0..n]);
            ri[j - fi] = if (i == j) @sqrt(@max(x, 1e-6)) else x / s.row[j][j - s.first[j]];
        };
        for (s.row, s.first, 0..) |ri, fi, i| v[i] = (v[i] - dot(ri[0 .. i - fi], v[fi..i])) / ri[i - fi];
        var i = s.row.len;
        while (i > 0) {
            i -= 1;
            const ri = s.row[i];
            v[i] /= ri[ri.len - 1];
            for (ri[0 .. ri.len - 1], v[s.first[i]..i]) |r, *x| x.* -= r * v[i];
        }
    }
};

// ---- tests

const expect = std.testing.expect;

test "clearing takes away what fog added" {
    const base: f32 = -2;
    for ([_]f32{ 0, 0.1, 0.4, 0.9 }) |d| { // density above clear film
        const l = base - d / tone.log10_2;
        try std.testing.expectApproxEqAbs(l, clear(l, 0, base), 1e-6);
        // Counted as the film does, clear film being 1.
        const fog = exposure(0.3);
        const foggy = base - gamma * std.math.log10(light(d) + fog) / tone.log10_2;
        const left = 1 - fog / (light(d) + fog);
        if (left > 0.2) try std.testing.expectApproxEqAbs(l, clear(foggy, fog, base), 1e-3);
        try expect(clear(foggy, fog, base) >= foggy);
    }
    // Clearer than possible doesn't blow up.
    try expect(std.math.isFinite(clear(base + 5, exposure(1), base)));
}

/// Small blocks of different tones on an even ground.
fn testScene(arena: std.mem.Allocator) !Scene {
    const w = 100;
    const h = 88;
    const s: Scene = .{ .gpa = arena, .w = w, .h = h, .d = try arena.alloc(f32, w * h), .ok = try arena.alloc(bool, w * h) };
    @memset(s.ok, true);
    var tones: [30 * 34]f32 = undefined;
    var random: std.Random.DefaultPrng = .init(5);
    const rnd = random.random();
    for (&tones) |*t| t.* = if (rnd.float(f32) < 0.9) 0.1 else 0.08 + 0.7 * rnd.float(f32);
    for (0..h) |y| for (0..w) |x| {
        s.d[y * w + x] = tones[y / 3 * 34 + x / 3] + 0.01 * rnd.float(f32);
    };
    return s;
}

test "a plain picture has no fog or bands" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var s = try testScene(arena.allocator());
    var progress: Progress = .{};
    try expect(try s.find(&progress) == null);
}

test "a leak and a band are found where they are" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var s = try testScene(arena.allocator());
    var worst: f32 = 0;
    const plain = try arena.allocator().dupe(f32, s.d);
    for (0..s.h) |y| for (0..s.w) |x| {
        const d = &s.d[y * s.w + x];
        // From the left, in the lower half; and a thin band on the right.
        const down = (@as(f32, @floatFromInt(y)) - 62) / 18;
        const in = @as(f32, @floatFromInt(x)) / 20;
        d.* = gamma * std.math.log10(light(d.*) + 4 * @exp(-down * down - in * in));
        const depth = @as(f32, @floatFromInt(s.w - 1 - x)) / 88;
        if (depth < 0.1) d.* -= 0.09 * (1 - depth / 0.1);
        worst = @max(worst, @abs(d.* - plain[y * s.w + x]));
    };
    var progress: Progress = .{};
    const r = (try s.find(&progress)).?;
    try expect(progress.share() > 0.9);
    // And it gives up when told to.
    progress.stop();
    try std.testing.expectError(error.Stopped, s.find(&progress));
    try expect(worst > 0.25);
    try expect(s.surface(r.fog, 1, 62) > 2.5);
    try expect(s.surface(r.fog, 75, 15) < 0.2);
    try expect(s.band(&r.bands, 99, 30) < -0.05);
    try expect(@abs(s.band(&r.bands, 50, 44)) < 0.01);
}

test "a map survives being saved, and damage is refused" {
    const gpa = std.testing.allocator;
    const m: Map = try .from(gpa, 3, 2, &.{ 0, 0.5, 1, 0, 0, 1 });
    try expect(m.text.ptr == (try Map.from(gpa, 3, 2, &.{ 0, 0.5, 1, 0, 0, 1 })).text.ptr);
    const f: Found = .{ .box = .{ .x0 = 10, .y0 = 10, .x1 = 30, .y1 = 20 }, .map = m };
    const s = f.sampler();
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), s.cover(.{ .x = 20, .y = 10 }), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), s.cover(.{ .x = 25, .y = 10 }), 1e-4);
    // It goes on outside.
    try std.testing.expectApproxEqAbs(@as(f32, 1), s.cover(.{ .x = 99, .y = 50 }), 1e-4);

    const text = try std.json.Stringify.valueAlloc(gpa, f, .{});
    defer gpa.free(text);
    const back = try std.json.parseFromSlice(Found, gpa, text, .{});
    defer back.deinit();
    try expect(std.meta.eql(f, back.value));
    try std.testing.expectError(error.InvalidCharacter, std.json.parseFromSlice(Map, gpa, "\"AQADAAIA\"", .{}));
    try std.testing.expectError(error.InvalidCharacter, std.json.parseFromSlice(Map, gpa, "\"?\"", .{}));
    try expect((Found{}).sampler().cover(.{ .x = 0, .y = 0 }) == 0);
}

test "clearing several pixels at once gives what one at a time does" {
    var prng: std.Random.DefaultPrng = .init(5);
    const r = prng.random();
    for (0..4000) |_| {
        var l: [simd.n]f32 = undefined;
        var f: [simd.n]f32 = undefined;
        for (&l, &f) |*a, *b| {
            a.* = -2 - 8 * r.float(f32);
            b.* = if (r.boolean()) 0 else r.float(f32) * 3;
        }
        const base = -1 - 2 * r.float(f32);
        const v: [simd.n]f32 = clearLanes(l, f, base);
        for (l, f, v) |a, b, got| try std.testing.expect(simd.same(clear(a, b, base), got));
    }
}

test "a packed map comes back as it was, and a damaged one is refused" {
    const t = std.testing;
    const w = 300;
    const h = 200;
    const data = try t.allocator.alloc(f32, w * h);
    defer t.allocator.free(data);
    for (data, 0..) |*v, i| v.* = std.math.clamp(@as(f32, @floatFromInt(i % w)) / 40 - 3, 0, 1);
    const m: Map = try .pack(t.allocator, w, h, data);
    try t.expect(m.isPacked());
    try t.expect(m.text.len < 3000);
    const got = m.values();
    try t.expectEqual(w, got.w);
    try t.expectEqual(h, got.h);
    for (data, got.data) |v, o| try t.expectApproxEqAbs(v, @as(f32, @floatFromInt(o)) / 65535, 0.009);
    try t.expect(!(try Map.from(t.allocator, 2, 2, &.{ 0, 1, 0, 1 })).isPacked());
    const short = try t.allocator.dupe(u8, m.text[0 .. m.text.len / 8 * 4]);
    defer t.allocator.free(short);
    try t.expectError(error.Damaged, Map.keep(short));
}
