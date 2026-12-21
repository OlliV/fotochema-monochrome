//! Choices in the Settings window that the Zig side reads when it needs them.
//! The window keeps them with `fc_set_setting` (src/platform/settings.m).
const std = @import("std");
const c = @import("c");

/// What frames measured as one roll share: setting `roll`. `ask` leaves it to
/// the user each time; `both` shares the film base and the range; `base` only
/// the film base.
pub const RollChoice = enum { ask, both, base };

pub fn rollChoice() RollChoice {
    var buf: [16]u8 = @splat(0);
    c.fc_get_setting("roll", &buf, buf.len);
    return parseRoll(std.mem.sliceTo(&buf, 0));
}

fn parseRoll(text: []const u8) RollChoice {
    return std.meta.stringToEnum(RollChoice, text) orelse .ask;
}

test parseRoll {
    try std.testing.expectEqual(.ask, parseRoll(""));
    try std.testing.expectEqual(.ask, parseRoll("ask"));
    try std.testing.expectEqual(.both, parseRoll("both"));
    try std.testing.expectEqual(.base, parseRoll("base"));
    try std.testing.expectEqual(.ask, parseRoll("everything"));
}
