//! Where something was found in the picture: fog and bands (fog.zig), or what a Smart look is for
//! (src/pipeline/smart_looks). It is the shape of a mask that nobody drew, and is saved as it is.
const std = @import("std");
const geo = @import("../../core/geometry/geometry.zig");
const ModelName = @import("../../platform/models.zig").Name;
const Rect = geo.Rect;
const Vec = geo.Vec;

/// Where something was found and how strongly, 0 to 1.
pub const Found = struct {
    /// What the map covers, in source pixels. Its border goes on outside.
    box: Rect = .{ .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 },
    map: Map = .{},
    /// The model that found it, if it was one: its id in weights.m (sky.zig), or what
    /// `fc_people_name` says (people.zig, features.zig).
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
    pub const steps = 63;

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
    pub fn from(gpa: std.mem.Allocator, w: usize, h: usize, data: []const f32) !Map {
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
        return read(try std.json.innerParse([]const u8, gpa, source, options));
    }
    pub fn jsonParseFromValue(_: std.mem.Allocator, v: std.json.Value, _: std.json.ParseOptions) !Map {
        if (v != .string) return error.UnexpectedToken;
        return read(v.string);
    }
    fn read(text: []const u8) !Map {
        if (text.len == 0) return .{};
        // Without it the mask would do nothing and be saved that way.
        return keep(text) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Damaged => error.InvalidCharacter,
        };
    }
};

// ---- tests

const expect = std.testing.expect;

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
