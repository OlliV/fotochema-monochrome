//! Finds the noise with a neural network, for noise reduction set to AI.
//!
//! The model (src/platform/network.h) makes a finished picture out of the mosaic. Only what it
//! has at the color of each photosite is used, and what that differs by from what was
//! measured is the noise. So all that comes after is as with the other way of finding it
//! (noise.zig), and the picture still goes through the same demosaic.
//!
//! The models aren't part of the app but are downloaded in Settings. Each edit says which one it
//! was made with, and keeps to it. Without it, and for files
//! that have no mosaic, the other way stands in.
const std = @import("std");
const c = @import("c");
const mono = @import("../mono.zig");
const noise = @import("noise.zig");
const parallel = @import("../parallel.zig");
const simd = @import("../simd.zig");
const Progress = @import("../progress.zig").Progress;
const F = simd.F;

/// Photosites along each side of a tile, and how many of them at each side are also in the
/// next one.
const tile = 2 * c.FC_NETWORK_SIDE;
const overlap = 128;
const core = tile - 2 * overlap;
/// How many of those at either side of where two tiles meet one fades into the other.
const fade = 64;

const models = c.FC_MODELS;
/// What a picture gets that had none yet.
pub const newest = models - 1;
var paths: [models][4096]u8 = @splat(@splat(0));
/// Which models are there. A file of the right size counts; whether it is the right one is
/// seen when it is read.
pub var ready: [models]bool = @splat(false);

pub fn path(model: usize) [:0]const u8 {
    return std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&paths[model])), 0);
}

pub fn about(model: usize) *const c.FcModel {
    return c.fc_model(@intCast(model));
}

/// Null for one that only a newer version of the app knows.
pub fn known(name: []const u8) ?usize {
    if (name.len == 0) return 0;
    for (0..models) |i| if (std.mem.eql(u8, std.mem.span(about(i).id), name)) return i;
    return null;
}

/// Where the models are kept. Main thread, as is `look`, and not while noise is being found.
pub fn setFolder(io: std.Io, folder: []const u8) void {
    for (&paths, 0..) |*p, i| {
        p.* = @splat(0);
        if (folder.len > 0) _ = std.fmt.bufPrint(p[0 .. p.len - 1], "{s}/{s}", .{ folder, about(i).file }) catch {
            p[0] = 0;
        };
    }
    look(io);
}

/// Sees which models are there, as they may have come or gone.
pub fn look(io: std.Io) void {
    for (&ready, 0..) |*r, i| {
        r.* = false;
        const at = path(i);
        if (at.len == 0) continue;
        const stat = std.Io.Dir.cwd().statFile(io, at, .{}) catch continue;
        r.* = stat.size == about(i).size;
    }
}

/// Whether AI can do anything for this file.
pub fn suits(src: *const mono.Source) bool {
    return !src.info.mono;
}

/// Finds the noise the way that is wanted, or the other one if that can't be done.
pub fn find(gpa: std.mem.Allocator, src: *const mono.Source, want: noise.Use, progress: *Progress) !?noise.Found {
    var why: noise.StandIn = .no_model;
    if (want.ai) ai: {
        if (!suits(src)) {
            why = .no_mosaic;
            break :ai;
        }
        const model = known(want.model.slice()) orelse {
            why = .unknown_model;
            break :ai;
        };
        const at = path(model);
        if (at.len == 0) break :ai;
        const net = c.fc_network_open(@intCast(model), at.ptr) orelse break :ai;
        defer c.fc_network_close(net);
        var found = findWith(gpa, src, Network{ .net = net }, progress) catch |e| switch (e) {
            error.Failed => {
                why = .failed;
                break :ai;
            },
            else => |other| return other,
        } orelse return null;
        found.model_name = want.model;
        return found;
    }
    var out = try noise.find(gpa, src, want.detail, progress) orelse return null;
    out.ai = want.ai;
    out.model_name = want.model;
    if (want.ai) out.stand_in = why;
    return out;
}

const Network = struct {
    net: *c.FcNetwork,

    fn run(n: Network, in: []const f32, out: []f32) bool {
        return c.fc_network_run(n.net, in.ptr, out.ptr);
    }
};

/// Where the tiles are along one side.
const Row = struct {
    /// Of the picture, and where the first red is.
    len: usize,
    red: usize,

    fn count(r: Row) usize {
        return std.math.divCeil(usize, r.len - r.red, core) catch unreachable;
    }
    fn start(r: Row, i: usize) isize {
        return @as(isize, @intCast(i * core + r.red)) - overlap;
    }
    /// The part of the picture that gets something from it.
    fn part(r: Row, i: usize) [2]usize {
        const s = r.start(i);
        return .{ @intCast(@max(0, s + overlap - fade)), @intCast(@min(@as(isize, @intCast(r.len)), s + tile - overlap + fade)) };
    }
    /// How much a tile counts at a place in it.
    fn weight(at: usize) f32 {
        const from_edge: f32 = @floatFromInt(@min(at, tile - 1 - at));
        return std.math.clamp((from_edge + 0.5 - (overlap - fade)) / (2 * fade), 0, 1);
    }
    /// What all tiles count there. 1 but at the edges of the picture.
    fn whole(r: Row, x: usize) f32 {
        var sum: f32 = 0;
        for (0..r.count()) |i| {
            const at = @as(isize, @intCast(x)) - r.start(i);
            if (at >= 0 and at < tile) sum += weight(@intCast(at));
        }
        return sum;
    }
};

/// Mirrors what is beyond the edges, where the colors are in the same order.
fn mirrored(x: isize, len: usize) usize {
    const last: isize = @intCast(len - 1);
    const v = @mod(x, 2 * last);
    return @intCast(if (v > last) 2 * last - v else v);
}

fn findWith(gpa: std.mem.Allocator, src: *const mono.Source, network: anytype, progress: *Progress) !?noise.Found {
    const cells = noise.Cells.of(src) orelse return null;
    try progress.stage(30, 1);
    const model = try noise.Model.measure(gpa, src) orelse return null;
    const info = &src.info;
    const w: usize = info.width;
    const h: usize = info.height;
    const pages = std.heap.page_allocator;

    // What was measured, without broken photosites, from 0 at black to 1.
    const light = try pages.alloc(f32, w * h);
    defer pages.free(light);
    const top = lightOf(src, &model, light);
    const clean = try pages.alloc(f32, w * h);
    defer pages.free(clean);
    @memset(clean, 0);

    const red = std.mem.indexOfScalar(u8, &info.cfa, 0) orelse return null;
    const across: Row = .{ .len = w, .red = red & 1 };
    const down: Row = .{ .len = h, .red = red >> 1 };
    const nx = across.count();
    const ny = down.count();
    const side = tile / 2;
    const room = try pages.alloc(f32, (4 + 12) * side * side);
    defer pages.free(room);
    const in = room[0 .. 4 * side * side];
    const out = room[in.len..];

    try progress.stage(980, nx * ny + 1);
    // The model makes each tile as bright as it likes, so each is made as bright as what
    // went in. One that is all black can't tell, and goes by the brightest.
    var usual: [3]f32 = @splat(0);
    {
        var best: f32 = -1;
        var at: [2]usize = .{ 0, 0 };
        for (0..ny) |j| for (0..nx) |i| {
            const m = meanOf(light, w, across.part(i), down.part(j));
            if (m > best) {
                best = m;
                at = .{ i, j };
            }
        };
        if (!progress.next()) return error.Stopped;
        load(light, w, h, across.start(at[0]), down.start(at[1]), in);
        if (!network.run(in, out)) return error.Failed;
        for (&usual, givenOf(in), madeOf(out)) |*u, a, b| {
            u.* = a / b;
            if (!std.math.isFinite(u.*) or u.* == 0) return error.Failed;
        }
    }
    for (0..ny) |j| for (0..nx) |i| {
        if (!progress.next()) return error.Stopped;
        const x0 = across.start(i);
        const y0 = down.start(j);
        load(light, w, h, x0, y0, in);
        if (!network.run(in, out)) return error.Failed;
        var gain: [3]f32 = undefined;
        for (&gain, givenOf(in), madeOf(out), usual) |*g, a, b, u| {
            // Black is known to about this much.
            const unsure = 1e-4 / u;
            g.* = (a * b + unsure * unsure * u) / (b * b + unsure * unsure);
            if (!std.math.isFinite(g.*)) return error.Failed;
        }
        const xs = across.part(i);
        const ys = down.part(j);
        for (ys[0]..ys[1]) |y| {
            const ty: usize = @intCast(@as(isize, @intCast(y)) - y0);
            const wy = Row.weight(ty);
            for (xs[0]..xs[1]) |x| {
                const tx: usize = @intCast(@as(isize, @intCast(x)) - x0);
                const color: usize = info.cfa[(y & 1) * 2 + (x & 1)];
                clean[y * w + x] += out[(color * tile + ty) * tile + tx] * gain[color] * wy * Row.weight(tx);
            }
        }
    };
    try progress.stage(1000, 1);
    const wholes = try gpa.alloc(f32, w + h);
    defer gpa.free(wholes);
    for (wholes[0..w], 0..) |*v, x| v.* = across.whole(x);
    for (wholes[w..], 0..) |*v, y| v.* = down.whole(y);

    const all = try pages.alloc(f16, cells.w * cells.h * cells.n);
    errdefer pages.free(all);
    const curves = try gpa.create([3]noise.Curve);
    defer gpa.destroy(curves);
    for (curves, model.lines) |*k, l| k.* = .of(l, 65535);
    var found: noise.Found = .{ .model = model, .ai = true, .detail = noise.usual_detail, .w = cells.w, .h = cells.h, .n = cells.n, .planes = @splat(&.{}), .top = @max(top, info.white) };
    for (found.planes[0..cells.n], 0..) |*p, ch| p.* = all[ch * cells.w * cells.h ..][0 .. cells.w * cells.h];
    parallel.balanced(cells.h, Differ{ .cells = &cells, .curves = curves, .clean = clean, .across = wholes[0..w], .down = wholes[w..], .to = &found }, Differ.run);
    return found;
}

/// The values of each channel of a tile, one after the other.
fn load(light: []const f32, w: usize, h: usize, x0: isize, y0: isize, in: []f32) void {
    const side = tile / 2;
    for (0..tile) |ty| {
        const row = light[mirrored(y0 + @as(isize, @intCast(ty)), h) * w ..][0..w];
        for (0..tile) |tx| {
            const x = x0 + @as(isize, @intCast(tx));
            const at: usize = if (x >= 0 and x < w) @intCast(x) else mirrored(x, w);
            // Below black it stays as it is: without that, the dark gets too bright, and in
            // the wrong color.
            in[(((ty & 1) * 2 + (tx & 1)) * side + ty / 2) * side + tx / 2] = @min(1, row[at]);
        }
    }
}

fn meanOf(light: []const f32, w: usize, xs: [2]usize, ys: [2]usize) f32 {
    var sum: f64 = 0;
    var count: f64 = 0;
    var y = ys[0];
    while (y < ys[1]) : (y += 7) {
        var x = xs[0];
        while (x < xs[1]) : (x += 7) {
            sum += @min(1, light[y * w + x]);
            count += 1;
        }
    }
    return @floatCast(sum / @max(1, count));
}

fn mean(values: []const f32) f32 {
    var sum: f64 = 0;
    for (values) |v| sum += v;
    return @floatCast(sum / @as(f64, @floatFromInt(values.len)));
}
/// How bright each color is in a tile that goes in, and in one that comes out.
fn givenOf(in: []const f32) [3]f32 {
    const n = in.len / 4;
    return .{ mean(in[0..n]), mean(in[n .. 3 * n]), mean(in[3 * n ..]) };
}
fn madeOf(out: []const f32) [3]f32 {
    const n = out.len / 3;
    return .{ mean(out[0..n]), mean(out[n .. 2 * n]), mean(out[2 * n ..]) };
}

/// Fills `out`, and returns the largest number in the file.
fn lightOf(src: *const mono.Source, model: *const noise.Model, out: []f32) f32 {
    const Job = struct {
        src: *const mono.Source,
        model: *const noise.Model,
        out: []f32,
        top: *std.atomic.Value(u32),

        fn run(j: @This(), y0: usize, y1: usize) void {
            const i = &j.src.info;
            const w: usize = i.width;
            var top: u32 = 0;
            for (y0..y1) |y| for (0..w) |x| {
                const at = (y & 1) * 2 + (x & 1);
                const all = i.data[y * i.stride + x];
                top = @max(top, all);
                j.out[y * w + x] = (@as(f32, @floatFromInt(all)) - i.black[at] + j.change(x, y)) / @max(1, i.white - i.black[at]);
            };
            _ = j.top.fetchMax(top, .monotonic);
        }

        /// What a broken photosite is off by. It is far beyond all around it of its color,
        /// while those of the other colors right beside it know nothing of that. One of those
        /// around it may be broken as well, as they come in pairs.
        fn change(j: @This(), x: usize, y: usize) f32 {
            const i = &j.src.info;
            if (x < 3 or y < 3 or x + 3 >= i.width or y + 3 >= i.height) return 0;
            const v = j.value(x, y);
            var all: [around.len]f32 = undefined;
            for (&all, around) |*u, o| u.* = j.value(x + 2 * o[0] - 2, y + 2 * o[1] - 2);
            var above: usize = 0;
            var below: usize = 0;
            for (all) |u| {
                above += @intFromBool(u >= v);
                below += @intFromBool(u <= v);
            }
            if (above > 1 and below > 1) return 0;
            std.mem.sort(f32, &all, {}, std.sort.asc(f32));
            const lo = all[1];
            const hi = all[all.len - 2];
            var sum: f32 = 0;
            for (all[1 .. all.len - 1]) |u| sum += u;
            const usually = sum / (all.len - 2);
            const line = j.model.lines[i.cfa[(y & 1) * 2 + (x & 1)]];
            const far = if (v > hi) v - hi else lo - v;
            const usual = @max(line.at(usually - i.black[(y & 1) * 2 + (x & 1)]), 1);
            if (far < noise.spark * usual) return 0;
            // By how much more those beside it have than those one further on.
            var near: f32 = 0;
            var beyond: f32 = 0;
            for ([_][2]usize{ .{ 1, 0 }, .{ 0, 1 }, .{ 2, 1 }, .{ 1, 2 } }) |o| near += j.value(x + o[0] - 1, y + o[1] - 1) / 4;
            for ([_][2]usize{ .{ 3, 0 }, .{ 0, 3 }, .{ 6, 3 }, .{ 3, 6 } }) |o| beyond += j.value(x + o[0] - 3, y + o[1] - 3) / 4;
            const along = if (v > hi) near - beyond else beyond - near;
            return if (along < @max(1.5 * usual, 0.25 * far)) usually - v else 0;
        }
        const around = [_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 2, 0 }, .{ 0, 1 }, .{ 2, 1 }, .{ 0, 2 }, .{ 1, 2 }, .{ 2, 2 } };

        inline fn value(j: @This(), x: usize, y: usize) f32 {
            return @floatFromInt(j.src.info.data[y * j.src.info.stride + x]);
        }
    };
    var top: std.atomic.Value(u32) = .init(0);
    parallel.balanced(src.info.height, Job{ .src = src, .model = model, .out = out, .top = &top }, Job.run);
    return @floatFromInt(top.load(.monotonic));
}

/// Takes the noise to be what the clean picture differs by from the one in the file, in
/// the values `noise.Curve` makes.
const Differ = struct {
    cells: *const noise.Cells,
    curves: *const [3]noise.Curve,
    clean: []const f32,
    across: []const f32,
    down: []const f32,
    to: *const noise.Found,

    fn run(j: Differ, y0: usize, y1: usize) void {
        const k = j.cells;
        const i = &k.src.info;
        for (y0..y1) |y| {
            var start: usize = 0;
            while (start < k.w) : (start += simd.n) {
                const x = @min(start, k.w - simd.n);
                var off: [noise.most]F = undefined;
                for (&off, 0..) |*o, ch| {
                    const curve = &j.curves[k.colors[ch]];
                    const sy = 2 * y + (ch >> 1);
                    var clean: [simd.n]f32 = undefined;
                    for (&clean, 0..) |*v, n| {
                        const sx = 2 * (x + n) + (ch & 1);
                        v.* = j.clean[sy * i.width + sx] / (j.across[sx] * j.down[sy]) * @max(1, i.white - k.black[ch]);
                    }
                    // `Found.without` adds the shift on the way back.
                    const light: F = clean;
                    var v = curve.bendLanes(light);
                    for (0..3) |_| v = curve.bendLanes(light - curve.shiftLanes(v));
                    o.* = curve.bendLanes(k.lanes(ch, x, y)) - v;
                }
                off = noise.Cells.mix(k.n, off);
                for (off[0..k.n], 0..) |v, ch| {
                    const few: @Vector(simd.n, f16) = @floatCast(v);
                    j.to.planes[ch][y * k.w + x ..][0..simd.n].* = few;
                }
            }
        }
    }
};

// ------------------------------------------------------------------ tests

const testing = std.testing;

/// Stands for the model: looks at nothing but the colors nearby, and has a scale of its own
/// for each tile.
const Plain = struct {
    runs: *usize,

    fn run(p: Plain, in: []const f32, out: []f32) bool {
        p.runs.* += 1;
        const side = tile / 2;
        const scale = -3000 - 500 * @as(f32, @floatFromInt(p.runs.*));
        for (0..tile) |y| for (0..tile) |x| {
            const at = y / 2 * side + x / 2;
            const n: usize = side * side;
            const green = if ((x + y) & 1 == 0) (in[n + at] + in[2 * n + at]) / 2 else in[(if (x & 1 == 1) n else n + n) + at];
            for ([3]f32{ in[at], green, in[3 * n + at] }, 0..) |v, k| out[(k * tile + y) * tile + x] = v * scale;
        };
        return true;
    }
};

test "tiles fit together for any size and order of colors" {
    const gpa = testing.allocator;
    const w = 1731;
    const h = 1003;
    // One alone, and two side by side.
    const broken = [_]usize{ 500 * w + 700, 300 * w + 901, 302 * w + 901 };
    const data = try gpa.alloc(u16, w * h);
    defer gpa.free(data);
    for ([_][4]u8{ .{ 0, 1, 1, 2 }, .{ 1, 0, 2, 1 }, .{ 1, 2, 0, 1 }, .{ 2, 1, 1, 0 } }) |cfa| {
        for (data, 0..) |*v, i| {
            const x = i % w;
            const y = i / w;
            v.* = @intCast(512 + 400 * (@as(usize, cfa[(y & 1) * 2 + (x & 1)]) + 1) + x + y);
        }
        for (broken) |i| data[i] = 15000;
        var info = std.mem.zeroes(c.FcRawInfo);
        info.width = w;
        info.height = h;
        info.stride = w;
        info.white = 16383;
        info.black = @splat(512);
        info.cfa = cfa;
        info.data = data.ptr;
        const src: mono.Source = .{ .info = info };
        var progress: Progress = .{};
        var runs: usize = 0;
        const found = (try findWith(gpa, &src, Plain{ .runs = &runs }, &progress)).?;
        defer found.deinit();
        try testing.expectEqual(3 * 2 + 1, runs);
        try testing.expect(found.ai);
        const quiet = try found.without(&src, .{ .luminance = 1, .color = 1, .ai = true });
        defer quiet.deinit();
        const k = quiet.source.info.white / info.white;
        for (quiet.data, data, 0..) |got, v, i| {
            const x = i % w;
            const y = i / w;
            const want: f32 = if (std.mem.indexOfScalar(usize, &broken, i) != null) @floatFromInt(data[i + 2] - 2) else @floatFromInt(v);
            // The stand-in moves things by a photosite, which is 1 here.
            testing.expectApproxEqAbs(want, @as(f32, @floatFromInt(got)) / k, 4) catch |e| {
                std.debug.print("at {d},{d}\n", .{ x, y });
                return e;
            };
        }
    }
}

test "without the model the other way stands in, and it can be stopped" {
    const gpa = testing.allocator;
    const data = try gpa.alloc(u16, 512 * 512);
    defer gpa.free(data);
    var random: std.Random.DefaultPrng = .init(1);
    for (data) |*v| v.* = 2000 + random.random().uintLessThan(u16, 200);
    var info = std.mem.zeroes(c.FcRawInfo);
    info.width = 512;
    info.height = 512;
    info.stride = 512;
    info.white = 16383;
    info.cfa = .{ 0, 1, 1, 2 };
    info.data = data.ptr;
    const src: mono.Source = .{ .info = info };
    var progress: Progress = .{};
    const found = (try find(gpa, &src, .{ .luminance = 1, .color = 1, .detail = 0.5, .ai = true }, &progress)).?;
    defer found.deinit();
    try testing.expect(found.ai and found.stand_in.? == .no_model);
    // One of a newer version of the app.
    var then: Progress = .{};
    const later = (try find(gpa, &src, .{ .luminance = 1, .color = 1, .detail = 0.5, .ai = true, .model = noise.ModelName.from("another-9").? }, &then)).?;
    defer later.deinit();
    try testing.expect(later.stand_in.? == .unknown_model);
    try testing.expectEqualStrings("another-9", later.model_name.slice());
    var runs: usize = 0;
    var stopped: Progress = .{};
    stopped.stop();
    try testing.expectError(error.Stopped, findWith(gpa, &src, Plain{ .runs = &runs }, &stopped));
}

test "models are found by the names in saved edits" {
    try testing.expectEqual(0, known(""));
    try testing.expectEqual(0, known("okeinla-1.2"));
    try testing.expectEqual(null, known("okeinla-9"));
    for (0..models) |i| {
        try testing.expectEqual(i, known(std.mem.span(about(i).id)));
        try testing.expect(noise.ModelName.from(std.mem.span(about(i).id)) != null);
        // They are all in one folder.
        for (0..i) |k| try testing.expect(!std.mem.eql(u8, std.mem.span(about(i).file), std.mem.span(about(k).file)));
    }
}
