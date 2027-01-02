//! The light from files: measured in a picture of it, on a thread of its own, or as a DNG has it.
const std = @import("std");
const c = @import("c");
const flat = @import("flat.zig");
const sensor = @import("../sensor/source.zig");
const Text = @import("../../core/text.zig").Text;
const measuring = @import("measure.zig");
const gain_map = @import("gain_map.zig");

pub const Job = struct {
    gpa: std.mem.Allocator,
    path: [:0]u8,
    /// The scan that asked for it.
    scan: []u8,
    thread: std.Thread = undefined,
    done: std.atomic.Value(bool) = .init(false),
    result: ?flat.Settings = null,
    /// Why there is no result.
    problem: [256]u8 = @splat(0),

    pub fn start(gpa: std.mem.Allocator, path: []const u8, scan: []const u8) !*Job {
        const j = try gpa.create(Job);
        errdefer gpa.destroy(j);
        j.* = .{ .gpa = gpa, .path = try gpa.dupeSentinel(u8, path, 0), .scan = &.{} };
        errdefer gpa.free(j.path);
        j.scan = try gpa.dupe(u8, scan);
        errdefer gpa.free(j.scan);
        j.thread = try std.Thread.spawn(.{}, run, .{j});
        return j;
    }

    /// Waits for it if need be.
    pub fn destroy(j: *Job) void {
        j.thread.join();
        j.gpa.free(j.path);
        j.gpa.free(j.scan);
        j.gpa.destroy(j);
    }

    fn run(j: *Job) void {
        j.result = measure(j.gpa, j.path, &j.problem) catch |e| blk: {
            if (j.problem[0] == 0) {
                const name = std.fs.path.basename(j.path);
                _ = switch (e) {
                    error.Finished => std.fmt.bufPrint(j.problem[0..255], "{s} is an ordinary TIFF. Use a RAW from the same camera.", .{name}),
                    error.TooDark => std.fmt.bufPrint(j.problem[0..255], "{s} is too dark to measure the light", .{name}),
                    error.Overexposed => std.fmt.bufPrint(j.problem[0..255], "{s} is overexposed. Take one with a shorter exposure time.", .{name}),
                    error.Picture => std.fmt.bufPrint(j.problem[0..255], "{s} is film with a picture on it. Take one of the empty film holder.", .{name}),
                    error.NotEven => std.fmt.bufPrint(j.problem[0..255], "There is more to see in {s} than the light. Take one of the empty film holder.", .{name}),
                    else => std.fmt.bufPrint(j.problem[0..255], "{s} can’t be used ({s})", .{ name, @errorName(e) }),
                } catch {};
            }
            break :blk null;
        };
        j.done.store(true, .release);
        c.fc_wake();
    }
};

/// The light that is kept in the picture itself. Nothing if there is none, or none that can be used.
pub fn own(gpa: std.mem.Allocator, path: []const u8, info: *const c.FcRawInfo) flat.Settings {
    if (info.opcodes == null) return .{};
    const bytes = info.opcodes[0..info.opcodes_size];
    var field = (gain_map.read(gpa, bytes, info.width, info.height, info.mono and info.colors == null) catch return .{}) orelse return .{};
    defer field.deinit();
    return .{
        .enabled = true,
        .path = Text(1024).from(path) orelse .{},
        .aperture = info.aperture,
        .lens = Text(128).from(std.mem.sliceTo(&info.lens, 0)) orelse .{},
        .width = info.width,
        .height = info.height,
        .from_file = true,
        .light = flat.Light.from(gpa, &field) catch return .{},
    };
}

fn measure(gpa: std.mem.Allocator, path: [:0]const u8, problem: *[256]u8) !flat.Settings {
    var raw: ?*c.FcRaw = null;
    var info: c.FcRawInfo = undefined;
    var why: [160]u8 = @splat(0);
    if (c.fc_raw_open(path.ptr, &raw, &info, &why, why.len, null) != 0) {
        _ = std.fmt.bufPrint(problem[0..255], "{s} can’t be opened: {s}", .{ std.fs.path.basename(path), std.mem.sliceTo(&why, 0) }) catch {};
        return error.Unreadable;
    }
    defer c.fc_raw_close(raw);
    if (info.finished) return error.Finished;
    const source: sensor.Source = .{ .info = info };
    var field = try measuring.measure(gpa, source.mosaic());
    defer field.deinit();
    return .{
        .enabled = true,
        .path = Text(1024).from(path) orelse .{},
        .aperture = info.aperture,
        .lens = Text(128).from(std.mem.sliceTo(&info.lens, 0)) orelse .{},
        .width = info.width,
        .height = info.height,
        .film = field.film,
        // Dust on that film is not on the others.
        .spots = !field.film,
        .light = try .from(gpa, &field),
    };
}
