//! Reading and changing parts of an edit as JSON, in the form sidecars have.
const std = @import("std");
const Edit = @import("../document/edits/edit.zig").Edit;

const Value = std.json.Value;
const Allocator = std.mem.Allocator;

pub fn valueOf(arena: Allocator, v: anytype) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, try std.json.Stringify.valueAlloc(arena, v, .{}), .{});
}

/// A field, or an item of a list by its number.
pub fn at(v: Value, name: []const u8) ?Value {
    return switch (v) {
        .object => |o| o.get(name),
        .array => |list| blk: {
            const i = std.fmt.parseInt(usize, name, 10) catch return null;
            break :blk if (i < list.items.len) list.items[i] else null;
        },
        else => null,
    };
}

/// What of `now` isn't as in `before`. Lists are taken as a whole.
pub fn changes(arena: Allocator, before: Value, now: Value) !?Value {
    if (before == .object and now == .object) {
        var out: std.json.ObjectMap = .empty;
        var it = now.object.iterator();
        while (it.next()) |e| {
            const was = before.object.get(e.key_ptr.*) orelse Value.null;
            if (try changes(arena, was, e.value_ptr.*)) |v| try out.put(arena, e.key_ptr.*, v);
        }
        return if (out.count() > 0) .{ .object = out } else null;
    }
    const a = try std.json.Stringify.valueAlloc(arena, before, .{});
    const b = try std.json.Stringify.valueAlloc(arena, now, .{});
    return if (std.mem.eql(u8, a, b)) null else now;
}

/// Without texts nobody can read, or digits that settings don't have.
pub fn shortened(arena: Allocator, v: Value) !Value {
    switch (v) {
        .string => |s| return if (s.len > 400) .{ .string = try std.fmt.allocPrint(arena, "({d} characters left out)", .{s.len}) } else v,
        .float => |f| return .{ .number_string = try std.fmt.allocPrint(arena, "{d}", .{@as(f32, @floatCast(f))}) },
        .array => |list| {
            var out: std.json.Array = .init(arena);
            for (list.items) |x| try out.append(try shortened(arena, x));
            return .{ .array = out };
        },
        .object => |o| {
            var out: std.json.ObjectMap = .empty;
            var it = o.iterator();
            while (it.next()) |e| try out.put(arena, e.key_ptr.*, try shortened(arena, e.value_ptr.*));
            return .{ .object = out };
        },
        else => return v,
    }
}

/// Change what `set` names in `e`, or nothing. Strokes and repairs go to `keep`.
/// On failure `problem` says where.
pub fn apply(arena: Allocator, keep: Allocator, e: *Edit, set: Value, problem: *[]const u8) !void {
    if (set != .object) {
        problem.* = "set has to be an object";
        return error.WrongType;
    }
    var new = e.*;
    var it = set.object.iterator();
    next: while (it.next()) |entry| {
        const name = entry.key_ptr.*;
        inline for (comptime std.meta.fieldNames(Edit)) |field| if (std.mem.eql(u8, name, field)) {
            var v = try valueOf(arena, @field(e, field));
            try merge(arena, &v, entry.value_ptr.*, name, problem);
            const bytes = try std.json.Stringify.valueAlloc(keep, v, .{});
            @field(new, field) = std.json.parseFromSliceLeaky(@FieldType(Edit, field), keep, bytes, .{}) catch |err| {
                problem.* = try std.fmt.allocPrint(arena, "{s} has a value that is of the wrong kind or not one of the choices", .{name});
                return err;
            };
            continue :next;
        };
        problem.* = name;
        return error.NoSuchSetting;
    }
    if (new.geometry.src_w != e.geometry.src_w or new.geometry.src_h != e.geometry.src_h or new.source.sensor != e.source.sensor) {
        problem.* = "the size and the sensor are facts about the RAW";
        return error.NotASetting;
    }
    e.* = new;
}

fn merge(arena: Allocator, to: *Value, from: Value, path: []const u8, problem: *[]const u8) !void {
    if (from != .object or to.* != .object and to.* != .array) {
        to.* = from;
        return;
    }
    var it = from.object.iterator();
    while (it.next()) |e| {
        const name = e.key_ptr.*;
        const inside = try std.fmt.allocPrint(arena, "{s}.{s}", .{ path, name });
        const target: ?*Value = switch (to.*) {
            .object => |*o| o.getPtr(name),
            .array => |list| blk: {
                const i = std.fmt.parseInt(usize, name, 10) catch break :blk null;
                break :blk if (i < list.items.len) &list.items[i] else null;
            },
            else => unreachable,
        };
        try merge(arena, target orelse {
            problem.* = inside;
            return error.NoSuchSetting;
        }, e.value_ptr.*, inside, problem);
    }
}

test "only what is named changes, and mistakes change nothing" {
    const t = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const set = struct {
        fn set(a: Allocator, e: *Edit, json: []const u8, problem: *[]const u8) !void {
            try apply(a, a, e, try std.json.parseFromSliceLeaky(Value, a, json, .{}), problem);
        }
    }.set;
    var problem: []const u8 = "";
    var e: Edit = .{};
    e.tone.exposure = 0.5;
    try set(arena, &e, "{\"tone\":{\"contrast\":0.2},\"vignette\":{\"edges\":-1}}", &problem);
    try t.expectEqual(@as(f32, 0.2), e.tone.contrast);
    try t.expectEqual(@as(f32, 0.5), e.tone.exposure);
    try t.expectEqual(@as(f32, -1), e.vignette.edges);

    const before = e;
    try t.expectError(error.NoSuchSetting, set(arena, &e, "{\"vignette\":{\"edges\":0},\"tone\":{\"kontrast\":1}}", &problem));
    try t.expectEqualStrings("tone.kontrast", problem);
    try t.expectError(error.NoSuchSetting, set(arena, &e, "{\"masks\":{\"0\":{}}}", &problem));
    try t.expectError(error.NotASetting, set(arena, &e, "{\"geometry\":{\"src_w\":5}}", &problem));
    try t.expect(if (set(arena, &e, "{\"tone\":{\"contrast\":\"much\"}}", &problem)) |_| false else |_| true);
    try t.expectEqual(before, e);
}

test "changes are what differs" {
    const t = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var e: Edit = .{};
    const fresh = try valueOf(arena, e);
    try t.expectEqual(@as(?Value, null), try changes(arena, fresh, fresh));
    e.tone.contrast = 0.25;
    const v = (try changes(arena, fresh, try valueOf(arena, e))).?;
    try t.expectEqualStrings("{\"tone\":{\"contrast\":0.25}}", try std.json.Stringify.valueAlloc(arena, v, .{}));
}

test "numbers are shown as short as they can be" {
    const t = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const v = try shortened(arena, try valueOf(arena, [_]f32{ 0.1, -2, 1e-7 }));
    try t.expectEqualStrings("[0.1,-2,0.0000001]", try std.json.Stringify.valueAlloc(arena, v, .{}));
}
