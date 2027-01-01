//! Finds what Smart looks are for in a picture: the sky (sky.zig), people (people.zig), or the
//! features of their faces (features.zig).
const std = @import("std");
const models = @import("../../models.zig");
const modes = @import("../../modes.zig");
const features = @import("features.zig");
const people = @import("people.zig");
const sky = @import("sky.zig");
const Document = @import("../../document.zig").Document;
const Target = @import("looks.zig").Target;
pub const Ask = sky.Ask;
pub const Answer = sky.Answer;
pub const askOf = sky.askOf;

/// The model of ours that it takes. macOS finds people.
pub fn model(target: Target) ?usize {
    return if (target == .sky) sky.model() else null;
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
    };
}

/// What to call what found something. Null if only a newer version of the app knows it, or if
/// nothing did.
pub fn nameOf(buf: []u8, id: []const u8) ?[]const u8 {
    if (people.nameOf(id)) |version| return std.fmt.bufPrint(buf, "macOS {s}", .{version}) catch null;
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
            if (mode.channels == .three) try d.drawColors(&d.edit, false, .srgb);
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
