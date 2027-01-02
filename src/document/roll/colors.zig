//! A roll of color negatives: one film base, range, and balance for frames that
//! were developed together, so that their colors don't change from one to the
//! next. `roll.zig` does the same in monochrome, and allows for the exposure of
//! each scan in the same way.
//!
//! The film is compared as light in FWG, as `film.zig` measures it. That
//! depends on the white balance of the scan too, which each file may have another
//! of, so what was measured is first brought to that of one frame.
const std = @import("std");
const color = @import("../../pipeline/color/color.zig");
const film = @import("../../pipeline/color/film.zig");
const fwg = @import("../../core/color_science/fwg.zig");
const roll = @import("roll.zig");
const Document = @import("../document.zig").Document;
const Matrix = @import("../../core/color_science/matrix.zig").Matrix;
const matrices = @import("../../core/color_science/matrix.zig");
const Measured = @import("../../pipeline/color/film_levels.zig").Measured;

/// What one frame measures.
pub const Frame = struct {
    /// The thinnest and the densest film in each channel, as light in FWG.
    clear: [3]f64,
    dense: [3]f64,
    /// A few pixels of it, as light in FWG, to find the balance by.
    sample: []const [3]f32,
    /// From the camera to FWG, and the white balance that comes before it.
    matrix: Matrix,
    wb: [2]f32,
    /// What counts as white in the scan, for the numbers of the color head.
    white: [3]f32 = @splat(1),
    /// log10 of how much light the scan let in, if the camera recorded it.
    exposure: ?f32,

    /// The thinnest film filled the sensor, so it could have been thinner still.
    fn isFull(f: *const Frame) bool {
        const seen = matrices.column(matrices.inverse(f.matrix), f.clear);
        for (seen, [3]f64{ f.wb[0], 1, f.wb[1] }) |v, full| if (v > 0.977 * full) return true;
        return false;
    }
};

/// Pixels of a sample, from edge to edge.
const across = 96;

/// Measure the open picture as it is now, inside its crop. Null if no film can
/// be found. The sample is made with `arena`.
pub fn measure(arena: std.mem.Allocator, d: *Document) !?Frame {
    const sample = try arena.alloc([3]f32, across * across);
    const m = try d.measureFilmColors(sample, across) orelse return null;
    const wb = [2]f32{ d.edit.source.wb_r, d.edit.source.wb_b };
    var out: Frame = .{
        .clear = film.lightAt(m.levels.high),
        .dense = film.lightAt(m.levels.low),
        .sample = sample,
        .matrix = undefined,
        .wb = wb,
        .white = color.whiteOf(&d.source, wb),
        .exposure = roll.exposureOf(&d.source.info),
    };
    for (&out.clear, &out.dense) |*a, *b| {
        a.* /= m.gain;
        b.* /= m.gain;
    }
    for (&out.matrix, color.toWide(d.source.info.to_srgb)) |*to, row| for (to, row) |*o, v| {
        o.* = v;
    };
    return out;
}

/// The film of the roll, in log10 of light in FWG, at a scan exposure of 1 (log10 0)
/// and with the white balance `wb`.
pub const Roll = struct {
    base: [3]f64,
    /// That of a typical frame, in each channel.
    range: [3]f64,
    balance: film.Balance = .{},
    /// The average tone of all frames.
    mean: f32 = 0.5,
    /// Whether all frames get `range` and `mean`. Otherwise each keeps its own
    /// range, but as much in each channel against the others as on the whole roll.
    alike: bool,
    matrix: Matrix,
    wb: [2]f32,
    /// How many frames it was measured from.
    frames: usize,
    exposed: bool,

    /// Null for a frame that can't be compared with the others.
    pub fn levelsFor(r: *const Roll, f: *const Frame) ?Measured {
        if (!std.meta.eql(r.matrix, f.matrix)) return null;
        const e = if (r.exposed) f.exposure orelse return null else 0;
        var range = r.range;
        if (!r.alike) {
            // So much that nothing in the frame is cut off.
            const dense = logs(f.dense, f, r.wb, e);
            var part: f64 = 0.2;
            for (r.base, dense, r.range) |base, v, typical| part = @max(part, (base - v) / typical);
            for (&range) |*v| v.* *= part;
        }
        var clear: [3]f64 = undefined;
        var dark: [3]f64 = undefined;
        for (&clear, &dark, r.base, range) |*a, *b, base, own| {
            a.* = std.math.pow(f64, 10, base + e);
            b.* = std.math.pow(f64, 10, base - own + e);
        }
        const back = between(f.matrix, r.wb, f.wb);
        var out: Measured = .{ .measured = true, .balance = r.balance };
        const thin = narrow(matrices.column(back, clear));
        out.gain = color.gainFor(color.peakOf(thin));
        out.levels = .{ .low = codes(narrow(matrices.column(back, dark)), out.gain), .high = codes(thin, out.gain), .mean = r.mean };
        for (out.levels.low, out.levels.high) |low, high| if (!(high > low)) return null;
        if (!r.alike) {
            var own: film.Pool = .{};
            own.addAll(&out.levels, f.sample, out.gain);
            out.levels.mean = own.mean();
        }
        out.filters = .needed(&.{ .levels = out.levels, .balance = out.balance }, .negative, f.white);
        return out;
    }
};

/// Combine what the frames measured. As in monochrome, the base is the thinnest
/// film, apart from frames much thinner than the rest and from those that filled
/// the sensor, and frames without a known exposure only count if none has one. So
/// do frames from another camera than most, as its colors are others. The balance
/// is found in all frames together, so that one full of leaves or of sky doesn't
/// weigh much. Null with fewer than two frames.
pub fn combine(gpa: std.mem.Allocator, frames: []const ?Frame, alike: bool) !?Roll {
    const first = mostShared(frames) orelse return null;
    var exposed = false;
    for (frames) |*m| if (m.*) |*f| if (std.meta.eql(f.matrix, first.matrix) and f.exposure != null) {
        exposed = true;
    };
    const One = struct { clear: [3]f64, dense: [3]f64, full: bool, frame: *const Frame };
    var list: std.ArrayList(One) = .empty;
    defer list.deinit(gpa);
    var all_full = true;
    for (frames) |*m| if (m.*) |*f| {
        if (!std.meta.eql(f.matrix, first.matrix)) continue;
        const e = if (exposed) f.exposure orelse continue else 0;
        try list.append(gpa, .{ .clear = logs(f.clear, f, first.wb, e), .dense = logs(f.dense, f, first.wb, e), .full = f.isFull(), .frame = f });
        all_full = all_full and f.isFull();
    };
    if (list.items.len < 2) return null;
    const room = try gpa.alloc(f64, list.items.len);
    defer gpa.free(room);

    var seen: usize = 0;
    for (list.items) |*o| if (!o.full or all_full) {
        room[seen] = average(o.clear);
        seen += 1;
    };
    std.mem.sort(f64, room[0..seen], {}, std.sort.asc(f64));
    const most = room[(seen - 1) * 3 / 4] + roll.stray;
    var out: Roll = .{ .base = @splat(-std.math.inf(f64)), .range = undefined, .alike = alike, .matrix = first.matrix, .wb = first.wb, .frames = list.items.len, .exposed = exposed };
    for (list.items) |*o| if ((!o.full or all_full) and average(o.clear) <= most) {
        for (&out.base, o.clear) |*base, v| base.* = @max(base.*, v);
    };
    for (&out.range, out.base, 0..) |*range, base, k| {
        for (room, list.items) |*v, *o| v.* = base - o.dense[k];
        std.mem.sort(f64, room, {}, std.sort.asc(f64));
        const n = room.len;
        range.* = std.math.clamp((room[(n - 1) / 2] + room[n / 2]) / 2, 0.1, 3.5);
    }

    const pool = try gpa.create(film.Pool);
    defer gpa.destroy(pool);
    pool.* = .{};
    for (list.items) |*o| if (out.levelsFor(o.frame)) |m| pool.addAll(&m.levels, o.frame.sample, m.gain);
    out.balance = pool.balance();
    out.mean = pool.mean();
    return out;
}

/// The first frame from the camera that most are from.
fn mostShared(frames: []const ?Frame) ?*const Frame {
    var out: ?*const Frame = null;
    var most: usize = 0;
    for (frames) |*a| if (a.*) |*f| {
        var n: usize = 0;
        for (frames) |*b| n += @intFromBool(if (b.*) |*other| std.meta.eql(f.matrix, other.matrix) else false);
        if (n > most) {
            most = n;
            out = f;
        }
    };
    return out;
}

/// From light in FWG with one white balance to that with another.
fn between(matrix: Matrix, from: [2]f32, to: [2]f32) Matrix {
    if (std.meta.eql(from, to)) return .{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    const scale: Matrix = .{ .{ to[0] / from[0], 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, to[1] / from[1] } };
    return matrices.product(matrix, matrices.product(scale, matrices.inverse(matrix)));
}

fn logs(light: [3]f64, f: *const Frame, wb: [2]f32, exposure: f32) [3]f64 {
    var out = matrices.column(between(f.matrix, f.wb, wb), light);
    for (&out) |*v| v.* = @log10(@max(v.*, 1e-6)) - exposure;
    return out;
}

fn average(v: [3]f64) f64 {
    return (v[0] + v[1] + v[2]) / 3;
}

fn narrow(v: [3]f64) [3]f32 {
    return .{ @floatCast(v[0]), @floatCast(v[1]), @floatCast(v[2]) };
}

fn codes(light: [3]f32, gain: f32) [3]f32 {
    return film.codesOf(.{ light[0] * gain, light[1] * gain, light[2] * gain });
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

const camera: Matrix = .{ .{ 0.7, 0.2, 0.1 }, .{ 0.1, 0.8, 0.1 }, .{ 0.02, 0.18, 0.8 } };
const mask = [3]f64{ 0.5, 0.25, 0.12 };
const contrast = [3]f64{ 0.9, 1.1, 1.25 };

/// A frame of film with an orange mask, whose picture goes from `from` to `to`, 0 being no
/// light and 1 the most that a typical frame has. With `tint`, most of it is of one color.
fn frame(arena: std.mem.Allocator, from: f64, to: f64, exposure: ?f32, wb: [2]f32, tint: [3]f64) !?Frame {
    const sample = try arena.alloc([3]f32, 400);
    const seen = between(camera, .{ 2, 1.5 }, wb);
    const by = std.math.pow(f64, 10, exposure orelse 0);
    for (sample, 0..) |*p, i| {
        const v = from + (to - from) * @as(f64, @floatFromInt(i)) / 399;
        var light: [3]f64 = undefined;
        for (&light, mask, contrast, tint) |*o, base, steep, k| o.* = by * base * std.math.pow(f64, 10, -steep * v * if (i % 4 == 0) 1 else k);
        p.* = narrow(matrices.column(seen, light));
    }
    var clear: [3]f64 = undefined;
    var dense: [3]f64 = undefined;
    for (&clear, &dense, mask, contrast) |*a, *b, base, steep| {
        a.* = by * base * std.math.pow(f64, 10, -steep * from);
        b.* = by * base * std.math.pow(f64, 10, -steep * to);
    }
    return .{ .clear = matrices.column(seen, clear), .dense = matrices.column(seen, dense), .sample = sample, .matrix = camera, .wb = wb, .exposure = exposure };
}

const usual = [2]f32{ 2, 1.5 };
const grey: [3]f64 = @splat(1);

/// What a pixel of the scan becomes, with the filters left alone.
fn developed(m: *const Measured, light: [3]f32) [3]f32 {
    const s: film.Settings = .of(.negative, &.{ .levels = m.levels, .balance = m.balance });
    return film.Development.of(m.levels, &s, .{}).finish(codes(light, m.gain));
}

test "the same film gets the same colors, however it was scanned" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A stop apart, and with another white balance.
    const frames = [_]?Frame{
        try frame(arena, 0, 1, 0, usual, grey),
        try frame(arena, 0.1, 1, -0.3, usual, grey),
        try frame(arena, 0, 1, 0, .{ 1.6, 1.9 }, grey),
    };
    for ([_]bool{ true, false }) |alike| {
        const r = (try combine(testing.allocator, &frames, alike)).?;
        try testing.expectEqual(3, r.frames);
        for (r.base, mask) |got, want| try testing.expectApproxEqAbs(@log10(want), got, 1e-6);
        for (r.range, contrast) |got, want| try testing.expectApproxEqAbs(want, got, 1e-5);
        const a = r.levelsFor(&frames[0].?).?;
        const b = r.levelsFor(&frames[1].?).?;
        const c = r.levelsFor(&frames[2].?).?;
        try testing.expectEqual(a.balance, b.balance);
        // Measured, whatever the user had set.
        try testing.expect(a.measured and !a.by_hand);
        // The second frame's middle tones are its own unless they are all alike.
        if (alike) for (a.levels.low, b.levels.low, a.levels.high, b.levels.high) |l, m, h, i| {
            try testing.expectApproxEqAbs(l, m, 1e-5);
            try testing.expectApproxEqAbs(h, i, 1e-5);
        };
        for ([_]usize{ 40, 200, 360 }) |i| {
            const one = developed(&a, frames[0].?.sample[i]);
            for (one, developed(&c, frames[2].?.sample[i])) |v, w| try testing.expectApproxEqAbs(v, w, 0.01);
            // Greys stay grey.
            try testing.expect(@max(one[0], one[1], one[2]) - @min(one[0], one[1], one[2]) < 0.05);
        }
    }
}

test "a frame of one color gets the balance of the others" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const leaves = [3]f64{ 0.85, 1, 0.8 };
    const plain = [_]?Frame{ try frame(arena, 0, 1, 0, usual, grey), try frame(arena, 0, 1, 0, usual, grey), try frame(arena, 0, 1, 0, usual, grey), try frame(arena, 0, 1, 0, usual, grey) };
    const mixed = [_]?Frame{ plain[0], plain[1], plain[2], try frame(arena, 0, 1, 0, usual, leaves) };
    const alone = [_]?Frame{ mixed[3], mixed[3] };
    const want = (try combine(testing.allocator, &plain, true)).?.balance;
    const got = (try combine(testing.allocator, &mixed, true)).?.balance;
    const own = (try combine(testing.allocator, &alone, true)).?.balance;
    try testing.expect(@abs(got.green - want.green) < 0.5 * @abs(own.green - want.green));
    try testing.expect(@abs(got.blue - want.blue) < 0.5 * @abs(own.blue - want.blue));
}

test "only the base is shared: a thin frame keeps its range, in the colors of the roll" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const frames = [_]?Frame{ try frame(arena, 0, 1, 0, usual, grey), try frame(arena, 0, 1, 0, usual, grey), try frame(arena, 0.2, 0.5, 0, usual, grey) };
    const thin = &frames[2].?;
    const own = (try combine(testing.allocator, &frames, false)).?.levelsFor(thin).?;
    const alike = (try combine(testing.allocator, &frames, true)).?.levelsFor(thin).?;
    // Its densest film is white, or as on the rest of the roll.
    for (own.levels.low, codes(thin.sample[399], own.gain)) |low, v| try testing.expectApproxEqAbs(v, low, 1e-4);
    for (alike.levels.low, own.levels.low, alike.levels.high, own.levels.high) |a, b, c, d| {
        try testing.expect(a < b - 0.02);
        try testing.expectApproxEqAbs(c, d, 1e-6);
    }
}

test "strays, full sensors, and other cameras don't say what the film is like" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const one = try frame(arena, 0, 1, 0, usual, grey);
    var panel = one;
    panel.?.clear = .{ 0.9, 0.85, 0.8 };
    var full = one;
    full.?.exposure = -0.5;
    full.?.clear = matrices.column(camera, .{ 2, 0.99, 1.2 });
    var other = one;
    other.?.matrix[0][0] = 0.5;
    var unknown = one;
    unknown.?.exposure = null;
    const frames = [_]?Frame{ other, one, one, null, one, one, panel, full, unknown };
    const r = (try combine(testing.allocator, &frames, true)).?;
    try testing.expectEqual(6, r.frames);
    for (r.base, mask) |got, want| try testing.expectApproxEqAbs(@log10(want), got, 1e-6);
    try testing.expectEqual(null, r.levelsFor(&other.?));
    try testing.expectEqual(null, r.levelsFor(&unknown.?));
    try testing.expect(r.levelsFor(&full.?) != null);
    try testing.expectEqual(null, try combine(testing.allocator, &.{ one, null, other }, true));
}
