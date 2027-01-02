//! What a picture without saved edits starts with: the profile for its lens,
//! then the user's default preset. Pictures are opened on several threads, and
//! all must come to the same answer, so they share this.
const std = @import("std");
const sensor = @import("../../resources/sensor/source.zig");
const modes = @import("../modes.zig");
const settings = @import("../settings.zig");
const lens_default = @import("../../resources/lens/default.zig");
const Clip = @import("../../ui/clipboard.zig").Clip;
const Edit = @import("edit.zig").Edit;
const Medium = @import("edit.zig").Medium;

pub const Start = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    lenses: lens_default.Defaults,
    mutex: std.Io.Mutex = .init,
    /// None for the factory defaults.
    preset: ?*Clip = null,
    /// Identifies the preset; 0 without one.
    version: u64 = 0,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) Start {
        return .{ .gpa = gpa, .io = io, .lenses = .{ .gpa = gpa, .io = io } };
    }

    pub fn deinit(s: *Start) void {
        if (s.preset) |p| p.destroy();
        s.lenses.deinit();
    }

    /// Takes over `preset`.
    pub fn setPreset(s: *Start, preset: ?*Clip, version: u64) void {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        if (s.preset) |old| old.destroy();
        s.preset = preset;
        s.version = if (preset == null) 0 else version | 1;
    }

    /// The mode pictures start in, if the preset says so. See `modes.first`.
    pub fn medium(s: *Start) ?Medium {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        const p = s.preset orelse return null;
        return if (p.parts.contains(.medium)) p.edit.medium else null;
    }

    pub const Applied = struct { parts: settings.Set = .empty, version: u64 = 0 };

    /// Put the default preset on top of `e`. Without `source` a lens profile in it
    /// keeps the values it came with.
    pub fn applyTo(s: *Start, arena: std.mem.Allocator, e: *Edit, source: ?*const sensor.Source) !Applied {
        const info = if (source) |from| &from.info else null;
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        const p = s.preset orelse return .{};
        var wanted = p.parts;
        // Not every scan has colors, which its edit doesn't say.
        if (source) |from| if (!from.hasColors() and modes.of(p.edit.medium).channels == .three) wanted.remove(.medium);
        const parts = wanted.differenceWith(settings.unfit(&p.edit, e, wanted));
        try settings.transfer(arena, e, &p.edit, parts);
        if (info) |i| e.lens.measure(i.sensor_diagonal);
        if (info) |i| if (parts.contains(.lens_profile)) lens_default.refit(s.gpa, s.io, &e.lens, i);
        return .{ .parts = parts, .version = s.version };
    }

    /// For telling apart renderings of pictures without edits. Waits while lens
    /// profiles are being indexed.
    pub fn stamp(s: *Start) u64 {
        const lenses = s.lenses.currentVersion();
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return lenses ^ s.version;
    }
};
