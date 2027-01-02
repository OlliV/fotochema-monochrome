//! Pictures of the light for *Flat field*: measuring them in the background, and those used
//! before.
const std = @import("std");
const c = @import("c");
const flat = @import("../resources/flat_field/flat.zig");
const FlatJob = @import("../resources/flat_field/flat_file.zig").Job;
const App = @import("app.zig").App;

pub fn measureFlat(a: *App, path: []const u8) void {
    const d = a.doc orelse return;
    if (a.measuring != null) return;
    a.measuring = FlatJob.start(a.gpa, path, d.path) catch return a.notify("Not enough memory to measure the light", .{});
}

pub fn finishFlat(a: *App, j: *FlatJob) void {
    defer {
        a.measuring = null;
        j.destroy();
    }
    const new = j.result orelse {
        a.notify("{s}", .{std.mem.sliceTo(&j.problem, 0)});
        forgetFlat(a, j.path);
        return;
    };
    rememberFlat(a, j.path);
    const d = a.doc orelse return;
    // The user has gone on to another picture.
    if (!std.mem.eql(u8, d.path, j.scan)) return;
    a.useFlat(new);
    a.commit();
}

pub fn useFlat(a: *App, new: flat.Settings) void {
    a.doc.?.setFlat(new) catch a.notify("Not enough memory to measure the levels again", .{});
}

fn forgetFlat(a: *App, path: []const u8) void {
    for (a.flats.items, 0..) |f, i| if (std.mem.eql(u8, f, path)) {
        a.gpa.free(a.flats.orderedRemove(i));
        break;
    };
    saveFlats(a);
}

fn rememberFlat(a: *App, path: []const u8) void {
    if (std.mem.findScalar(u8, path, '\n') != null) return;
    const copy = a.gpa.dupeSentinel(u8, path, 0) catch return;
    for (a.flats.items, 0..) |f, i| if (std.mem.eql(u8, f, path)) {
        a.gpa.free(a.flats.orderedRemove(i));
        break;
    };
    a.flats.insert(a.gpa, 0, copy) catch return a.gpa.free(copy);
    while (a.flats.items.len > 8) a.gpa.free(a.flats.pop().?);
    saveFlats(a);
}

fn saveFlats(a: *App) void {
    var out: std.Io.Writer.Allocating = .init(a.gpa);
    defer out.deinit();
    for (a.flats.items) |f| out.writer.print("{s}\n", .{f}) catch return;
    const text = a.gpa.dupeSentinel(u8, out.written(), 0) catch return;
    defer a.gpa.free(text);
    c.fc_set_setting("flats", text.ptr);
}

pub fn loadFlats(a: *App) void {
    var buf: [16 * 1024]u8 = undefined;
    buf[0] = 0;
    c.fc_get_setting("flats", &buf, buf.len);
    var it = std.mem.tokenizeScalar(u8, std.mem.sliceTo(&buf, 0), '\n');
    while (it.next()) |path| {
        const copy = a.gpa.dupeSentinel(u8, path, 0) catch return;
        a.flats.append(a.gpa, copy) catch return a.gpa.free(copy);
    }
}

pub fn chooseFlat(a: *App) void {
    const d = a.doc orelse return;
    const z = a.gpa.dupeSentinel(u8, std.fs.path.dirname(d.path) orelse "", 0) catch return;
    defer a.gpa.free(z);
    c.fc_choose_raw(c.FC_CMD_FLAT_FILE, "Choose a picture of the light: the empty film holder, taken with the same lens, aperture and distance as the scans.", z.ptr);
}
