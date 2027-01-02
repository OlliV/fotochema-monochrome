//! Building menus of the system.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const App = @import("../app/app.zig").App;
const Rect = geo.Rect;

pub const Menu = struct {
    arena: std.mem.Allocator,
    items: std.ArrayList(c.FcMenuItem) = .empty,

    pub fn add(m: *Menu, title: []const u8, cmd: c_int, value: []const u8, group: ?[*:0]const u8, checked: bool) !void {
        try m.items.append(m.arena, .{
            .title = (try m.arena.dupeSentinel(u8, title, 0)).ptr,
            .value = (try m.arena.dupeSentinel(u8, value, 0)).ptr,
            .command = cmd,
            .group = group,
            .checked = checked,
        });
    }
    /// The item added last can't be chosen if `when`.
    pub fn disable(m: *Menu, when: bool) void {
        m.items.items[m.items.items.len - 1].disabled = when;
    }
    pub fn separator(m: *Menu) !void {
        try m.items.append(m.arena, std.mem.zeroes(c.FcMenuItem));
    }
    /// Every preset, after the default one if `default`.
    pub fn presets(m: *Menu, a: *const App, cmd: c_int, group: ?[*:0]const u8, default: bool) !void {
        if (default) try m.add("Default", cmd, "", group, false);
        for (a.presets.list.items) |clip| try m.add(clip.name, cmd, clip.name, group, false);
    }
    pub fn show(m: *const Menu, at: Rect) void {
        c.fc_popup_menu(m.items.items.ptr, m.items.items.len, at.x0, at.y1 + 4);
    }
};
