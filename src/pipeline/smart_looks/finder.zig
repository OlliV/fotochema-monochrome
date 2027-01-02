//! Finds what Smart looks are for in a picture: the sky (sky.zig), people (people.zig), or the
//! features of their faces and their hair (features.zig).
const std = @import("std");
const models = @import("../../platform/models.zig");
const modes = @import("../../document/modes.zig");
const features = @import("features.zig");
const people = @import("people.zig");
const sky = @import("sky.zig");
const Document = @import("../../document/document.zig").Document;
const Target = @import("looks.zig").Target;
pub const Ask = sky.Ask;
pub const Answer = sky.Answer;
pub const askOf = sky.askOf;

/// The model of ours that it takes. macOS finds people.
pub fn model(target: Target) ?usize {
    return switch (target) {
        .sky => sky.model(),
        .hair, .beard => features.model(),
        else => null,
    };
}

/// Whether something was found without a model that would do better and is there now.
pub fn isOutdated(target: Target, id: []const u8) bool {
    return switch (target) {
        .skin, .eyes, .brows => models.ready[features.model()] and std.mem.indexOfScalar(u8, id, '+') == null,
        else => false,
    };
}

/// Any thread.
pub fn find(gpa: std.mem.Allocator, ask: *const Ask, target: Target) Answer {
    return switch (target) {
        .sky => sky.find(gpa, ask),
        .people => people.find(gpa, ask, false),
        .faces => people.find(gpa, ask, true),
        .skin => features.find(gpa, ask, .skin),
        .eyes => features.find(gpa, ask, .eyes),
        .teeth => features.find(gpa, ask, .teeth),
        .brows => features.find(gpa, ask, .brows),
        .hair => features.find(gpa, ask, .hair),
        .beard => features.find(gpa, ask, .beard),
    };
}

/// What to call what found something. Null if only a newer version of the app knows it, or if
/// nothing did.
pub fn nameOf(buf: []u8, id: []const u8) ?[]const u8 {
    // Two that worked together.
    const plus = std.mem.indexOfScalar(u8, id, '+') orelse id.len;
    if (people.nameOf(id[0..plus])) |version| {
        if (plus == id.len) return std.fmt.bufPrint(buf, "macOS {s}", .{version}) catch null;
        const other = models.known(.parts, id[plus + 1 ..]) orelse return null;
        return std.fmt.bufPrint(buf, "macOS {s}, {s}", .{ version, std.mem.span(models.about(other).kind) }) catch null;
    }
    return sky.nameOf(id);
}

/// Finds at once what the looks of an edit lack, as after pasting. A look does nothing where
/// that can't be done.
pub fn settle(gpa: std.mem.Allocator, d: *Document) !void {
    const mode = modes.of(d.edit.medium);
    if (!mode.has(.smart)) return;
    var ask: ?*Ask = null;
    defer if (ask) |a| a.deinit(gpa);
    for (Target.all) |target| {
        if (!d.edit.smart.lacks(target)) continue;
        if (model(target)) |m| if (models.path(m).len == 0) continue;
        if (ask == null) {
            d.renderSource();
            if (mode.channels == .three) try d.drawColors(&d.edit, .{}, .srgb);
            var fine = false;
            for (Target.all) |t| fine = fine or t.isFeature() and d.edit.smart.lacks(t);
            ask = try askOf(gpa, d, fine);
        }
        switch (find(gpa, ask.?, target)) {
            .found => |f| d.edit.smart.tell(target, f.place),
            else => {},
        }
    }
}

test "what found something is named, also if it was two" {
    const testing = std.testing;
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("macOS 27.2.1", nameOf(&buf, "vision-faces-3-macos-27.2.1").?);
    const both = "vision-landmarks-3-macos-27.2.1+mediapipe-multiclass-1";
    try testing.expectEqualStrings("macOS 27.2.1, MediaPipe", nameOf(&buf, both).?);
    try testing.expect(models.Name.from(both) != null);
    try testing.expectEqual(null, nameOf(&buf, "vision-landmarks-3-macos-27.2.1+other-7"));
    try testing.expectEqualStrings("Skyseg 1", nameOf(&buf, "skyseg-1").?);
    // Better only once the model is there, and not for what it has no part in.
    const m = features.model();
    const was = models.ready[m];
    defer models.ready[m] = was;
    models.ready[m] = false;
    try testing.expect(!isOutdated(.skin, "vision-landmarks-3-macos-27.2.1"));
    models.ready[m] = true;
    try testing.expect(isOutdated(.skin, "vision-landmarks-3-macos-27.2.1"));
    try testing.expect(!isOutdated(.skin, both) and !isOutdated(.teeth, "vision-landmarks-3-macos-27.2.1"));
}
