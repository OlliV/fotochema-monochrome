//! The lens correction a picture starts with: the profile matching the lens
//! named in the RAW. Pictures are opened on several threads, for the editor,
//! the culling grid and exports, and all must come to the same answer. So they
//! share this, and wait for the index of profiles if it is still being made.
const std = @import("std");
const c = @import("c");
const lcp = @import("lcp.zig");
const library = @import("library.zig");
const correction = @import("correction.zig");
const Original = @import("original.zig").Original;
const Medium = @import("../../document/edits/edit.zig").Medium;
const modes = @import("../../document/modes.zig");
const Metadata = @import("../metadata/metadata.zig").Metadata;
const Text = @import("../../core/text.zig").Text;

pub const Defaults = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    ready: std.Io.Condition = .init,
    scanning: bool = false,
    library: ?*const library.Library = null,
    /// Identifies the set of profiles; 0 without any.
    version: u64 = 0,
    /// The profile read last, as most pictures are taken with the same lens.
    item: ?*const library.Item = null,
    profile: ?lcp.Profile = null,

    /// The profiles are about to be indexed.
    pub fn begin(d: *Defaults) void {
        d.mutex.lockUncancelable(d.io);
        defer d.mutex.unlock(d.io);
        d.scanning = true;
    }

    /// The index is done, or failed and the old one stays. Once this returns
    /// the old one is no longer used here.
    pub fn finish(d: *Defaults, new: ?*const library.Library) void {
        d.mutex.lockUncancelable(d.io);
        defer d.mutex.unlock(d.io);
        d.scanning = false;
        if (new) |l| {
            d.forget();
            d.library = l;
            var h: std.hash.Wyhash = .init(0);
            for (l.items) |item| {
                h.update(item.path);
                h.update("\x00");
            }
            d.version = if (l.items.len == 0) 0 else h.final() | 1;
        }
        d.ready.broadcast(d.io);
    }

    pub fn deinit(d: *Defaults) void {
        d.forget();
    }

    fn forget(d: *Defaults) void {
        if (d.profile) |*p| p.deinit();
        d.profile = null;
        d.item = null;
    }

    fn wait(d: *Defaults) void {
        d.mutex.lockUncancelable(d.io);
        while (d.scanning) d.ready.waitUncancelable(d.io, &d.mutex);
    }

    /// For telling apart renderings made with other profiles around.
    pub fn currentVersion(d: *Defaults) u64 {
        d.wait();
        defer d.mutex.unlock(d.io);
        return d.version;
    }

    /// Correction for the lens in `info`, or none if no profile matches.
    pub fn settingsFor(d: *Defaults, info: *const c.FcRawInfo, medium: Medium) correction.Settings {
        d.wait();
        defer d.mutex.unlock(d.io);
        const l = d.library orelse return .{};
        const item = l.match(std.mem.sliceTo(&info.make, 0), std.mem.sliceTo(&info.lens, 0)) orelse return .{};
        if (d.item != item) {
            d.forget();
            const bytes = std.Io.Dir.cwd().readFileAlloc(d.io, item.path, d.gpa, .limited(64 << 20)) catch return .{};
            defer d.gpa.free(bytes);
            d.profile = lcp.Profile.parse(d.gpa, bytes) catch null;
            d.item = item;
        }
        return settings(if (d.profile) |*p| p else return .{}, item.path, info, medium) orelse .{};
    }
};

/// Full correction with a profile.
pub fn settings(p: *const lcp.Profile, path: []const u8, info: *const c.FcRawInfo, medium: Medium) ?correction.Settings {
    // Cameras rarely record the distance, but a negative is always close, and
    // most of the world far away.
    const range = p.distances();
    const usual = switch (modes.of(medium).focus) {
        .nearest => range[0],
        .farthest => range[1],
    };
    const distance = if (std.math.isInf(usual)) 0 else usual;
    const name = if (p.header.name.len > 0) p.header.name else std.fs.path.stem(path);
    return .{
        .enabled = true,
        .path = Text(1024).from(path) orelse return null,
        .name = Text(160).from(name) orelse .{},
        .distance = distance,
        .coefficients = resolve(p, info, distance),
    };
}

/// Make settings from another picture right for this one. If the profile can't
/// be read any more they keep the values they came with.
pub fn refit(gpa: std.mem.Allocator, io: std.Io, s: *correction.Settings, info: *const c.FcRawInfo) void {
    if (s.path.len == 0) return;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, s.path.slice(), gpa, .limited(64 << 20)) catch return;
    defer gpa.free(bytes);
    var p = lcp.Profile.parse(gpa, bytes) catch return;
    defer p.deinit();
    s.coefficients = resolve(&p, info, s.distance);
}

/// The same for the lens that exposed the film. What it was set to is in the
/// metadata, and its picture is as large as the film.
pub fn refitOriginal(gpa: std.mem.Allocator, io: std.Io, o: *Original, info: *const Metadata) void {
    if (o.path.len == 0) return;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, o.path.slice(), gpa, .limited(64 << 20)) catch return;
    defer gpa.free(bytes);
    var p = lcp.Profile.parse(gpa, bytes) catch return;
    defer p.deinit();
    o.coefficients = resolveOriginal(&p, o, info);
}

pub fn resolveOriginal(p: *const lcp.Profile, o: *const Original, info: *const Metadata) lcp.Coefficients {
    const size = o.actualFormat().size();
    return p.resolve(.{
        .sensor = .{ .w = size[0], .h = size[1], .diagonal = std.math.hypot(size[0], size[1]) },
        .focal = info.focal,
        .aperture = if (info.aperture > 0) 2 * @log2(info.aperture) else 0,
        .distance = if (o.distance > 0) o.distance else std.math.inf(f32),
    });
}

/// Work out the coefficients of a profile for one picture.
pub fn resolve(p: *const lcp.Profile, info: *const c.FcRawInfo, distance: f32) lcp.Coefficients {
    return p.resolve(.{
        .sensor = .{ .w = @floatFromInt(info.width), .h = @floatFromInt(info.height), .diagonal = info.sensor_diagonal },
        .focal = info.focal,
        .aperture = if (info.aperture > 0) 2 * @log2(info.aperture) else 0,
        .distance = if (distance > 0) distance else std.math.inf(f32),
    });
}
