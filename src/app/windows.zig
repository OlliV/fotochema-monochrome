//! The picture in a window of its own, in full screen or on a second screen, beside that of
//! the program.
const std = @import("std");
const c = @import("c");
const geo = @import("../core/geometry/geometry.zig");
const modes = @import("../document/modes.zig");
const App = @import("app.zig").App;
const Vec = geo.Vec;

/// Only the picture, over the whole screen: the one the program is on, or
/// another that the user chose for it.
pub fn setSolo(a: *App, on: bool) void {
    if (on == (a.solo or a.second)) return;
    if (!on) {
        a.leftFullscreen();
        _ = c.fc_set_fullscreen(false);
    } else if (c.fc_set_fullscreen(true)) {
        a.second = true;
        a.other = .{};
    } else {
        a.setTool(.view);
        a.solo = true;
        a.fit = true;
    }
}

/// Full screen ended, here or some other way.
pub fn leftFullscreen(a: *App) void {
    if (a.solo) a.fit = true;
    a.solo = false;
    if (!a.second) return;
    if (a.mouse_bare) {
        a.ui.mouse = .{ .x = -1, .y = -1 };
        a.pointer = null;
        a.mouse_bare = false;
    }
    swapSurface(a, false);
    a.second = false;
    a.keys_bare = false;
}

pub const Surface = struct {
    size: Vec = .{ .x = 0, .y = 0 },
    scale: f32 = 1,
    zoom: f32 = 1,
    center: Vec = .{ .x = 0, .y = 0 },
    fit: bool = true,
    /// The frame that `center` is in.
    geometry: ?geo.Geometry = null,
};

const Entered = struct { bare: bool };

/// Deal with the window on the other screen, or with the program's own.
/// Undone by `leave`.
pub fn enter(a: *App, bare: bool) Entered {
    const was: Entered = .{ .bare = a.bare };
    const to = bare and a.second;
    const moves = a.mouse_bare != to;
    const ends = [2]?Vec{ a.ui.mouse, a.pointer };
    var spots: [2]?Vec = @splat(null);
    if (moves) {
        swapSurface(a, a.mouse_bare);
        if (a.doc != null and !a.inGrid()) for (ends, &spots) |end, *spot| if (end) |p| {
            if (a.viewer().contains(p)) spot.* = a.toFrame(p);
        };
    }
    swapSurface(a, to);
    if (moves) {
        a.updateFit();
        a.ui.mouse = if (spots[0]) |p| a.toScreen(p) else .{ .x = -1, .y = -1 };
        if (a.pointer != null) a.pointer = if (spots[1]) |p| a.toScreen(p) else a.viewer().center();
        a.mouse_bare = to;
    }
    return was;
}

pub fn leave(a: *App, was: Entered) void {
    swapSurface(a, was.bare and a.second);
}

fn swapSurface(a: *App, bare: bool) void {
    if (a.bare == bare) return;
    const now: ?geo.Geometry = if (a.doc) |d| a.shown(d).geometry else null;
    const o = a.other;
    a.other = .{ .size = a.size, .scale = a.scale, .zoom = a.zoom, .center = a.center, .fit = a.fit, .geometry = now };
    a.size = o.size;
    a.scale = o.scale;
    a.zoom = o.zoom;
    a.fit = o.fit;
    a.center = o.center;
    // Straightening turned the frame, so find the same spot again.
    if (now) |g| if (o.geometry) |old| if (!std.meta.eql(g, old)) {
        a.center = g.toFrame(old.toSource(o.center));
    };
    a.bare = bare;
}

pub fn fitBoth(a: *App) void {
    a.fit = true;
    a.other.fit = true;
}

pub fn setInvert(a: *App, invert: bool) void {
    if (!modes.of(a.doc.?.edit.medium).polarity) return a.notify("Only pictures of film can be negatives", .{});
    const d = a.doc.?;
    d.setInvert(invert) catch {};
}
