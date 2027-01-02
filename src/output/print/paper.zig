//! The papers to proof on: printer profiles, and approximations for those who have none.
const std = @import("std");
const Text = @import("../../core/text.zig").Text;
const Name = @import("../../pipeline/masks/masks.zig").Name;

/// A profile, or one of the approximations for those who have none.
pub const Kind = enum { profile, matte, glossy, baryta };

/// How the tones of the picture are fitted into those of the paper.
pub const Intent = enum { perceptual, relative };

/// Saved with versions made for a paper, so the names must stay.
pub const Paper = struct {
    kind: Kind = .matte,
    /// The file and name of the profile, if it is one.
    path: Text(1024) = .{},
    name: Name = .{},
    intent: Intent = .perceptual,

    pub fn title(p: *const Paper) []const u8 {
        return switch (p.kind) {
            .profile => if (p.name.slice().len > 0) p.name.slice() else std.fs.path.basename(p.path.slice()),
            .matte => "Matte paper",
            .glossy => "Glossy paper",
            .baryta => "Baryta paper",
        };
    }

    /// Whether it is the same paper, however it is printed on.
    pub fn same(a: *const Paper, b: *const Paper) bool {
        return a.kind == b.kind and (a.kind != .profile or std.mem.eql(u8, a.path.slice(), b.path.slice()));
    }
};

/// Remembered between launches.
pub const Choice = struct {
    paper: Paper = .{},
    /// Show how dark and tinted the paper is, rather than the white of the screen.
    white: bool = true,
    /// Mark shadows that can't be told from the black of the paper.
    warnings: bool = false,
};

/// Linear sRGB of the bare paper and of the most ink. Typical values: black is
/// at a density of 1.65 on matte paper, 2.25 on glossy and 2.35 on baryta.
const Sheet = struct { white: [3]f32, black: f32 };
pub fn sheet(kind: Kind) Sheet {
    return switch (kind) {
        .profile => unreachable,
        .matte => .{ .white = .{ 0.91, 0.9, 0.865 }, .black = 0.0224 },
        .glossy => .{ .white = .{ 0.895, 0.9, 0.905 }, .black = 0.0056 },
        .baryta => .{ .white = .{ 0.92, 0.91, 0.885 }, .black = 0.0045 },
    };
}
