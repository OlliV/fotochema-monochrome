//! Ways of exporting under a name, one JSON file each next to the presets for
//! edits, and a few to begin with.
const std = @import("std");
const c = @import("c");
const files = @import("../files.zig");
const natural = @import("../natural.zig");
const exporter = @import("export.zig");
const Options = exporter.Options;

const extension = ".fcexport";
const version = 1;

const built_in = [_]struct { [:0]const u8, Options }{
    .{ "TIFF, full size", .{ .format = .tiff } },
    .{ "JPEG for screens, 2048 px", .{ .format = .jpeg, .quality = 85, .resize = .long_edge, .size = 2048, .sharpen = .screen } },
    .{ "JPEG XL, lossless", .{ .format = .jxl, .lossless = true } },
};

const Contents = struct {
    app: []const u8 = "Fotochema Monochrome",
    version: u32,
    name: []const u8,
    options: Options,
};

const Preset = struct { name: [:0]const u8, file: [:0]const u8, options: Options };

pub const ExportPresets = struct {
    io: std.Io,
    /// Holds the list.
    arena: std.heap.ArenaAllocator,
    folder: []const u8 = "",
    list: std.ArrayList(Preset) = .empty,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) ExportPresets {
        return .{ .io = io, .arena = .init(gpa) };
    }
    pub fn deinit(p: *ExportPresets) void {
        p.arena.deinit();
    }

    /// Read them all. Files that make no sense are left out.
    pub fn load(p: *ExportPresets) void {
        p.list = .empty;
        _ = p.arena.reset(.retain_capacity);
        const arena = p.arena.allocator();
        if (p.folder.len > 0) if (std.Io.Dir.cwd().openDir(p.io, p.folder, .{ .iterate = true })) |opened| {
            var dir = opened;
            defer dir.close(p.io);
            var it = dir.iterate();
            while (it.next(p.io) catch null) |entry| {
                if (entry.name[0] == '.' or !std.mem.endsWith(u8, entry.name, extension)) continue;
                const preset = p.read(arena, entry.name) catch continue;
                if (preset.name.len > 0 and p.find(preset.name) == null) p.list.append(arena, preset) catch {};
            }
        } else |_| {};
        std.mem.sort(Preset, p.list.items, {}, struct {
            fn less(_: void, a: Preset, b: Preset) bool {
                return natural.less(a.name, b.name);
            }
        }.less);
    }

    fn read(p: *ExportPresets, arena: std.mem.Allocator, file: []const u8) !Preset {
        const path = try std.fs.path.joinZ(arena, &.{ p.folder, file });
        const bytes = try std.Io.Dir.cwd().readFileAlloc(p.io, path, arena, .limited(1 << 20));
        const v = try std.json.parseFromSliceLeaky(Contents, arena, bytes, .{ .ignore_unknown_fields = true });
        if (v.version > version or !(v.options.quality >= 1 and v.options.quality <= 100) or !(v.options.size > 0 and v.options.size < 1e6)) return error.Unusable;
        return .{ .name = try arena.dupeSentinel(u8, v.name, 0), .file = path, .options = v.options };
    }

    fn find(p: *const ExportPresets, name: []const u8) ?usize {
        for (p.list.items, 0..) |x, i| if (std.ascii.eqlIgnoreCase(x.name, name)) return i;
        return null;
    }

    /// The ones to begin with stay as they are.
    pub fn isBuiltIn(name: []const u8) bool {
        for (built_in) |b| if (std.ascii.eqlIgnoreCase(b[0], name)) return true;
        return false;
    }

    pub fn get(p: *const ExportPresets, name: []const u8) ?Options {
        for (built_in) |b| if (std.ascii.eqlIgnoreCase(b[0], name)) return b[1];
        return p.list.items[p.find(name) orelse return null].options;
    }

    /// Save one. One with the same name is only replaced if `replace`.
    pub fn add(p: *ExportPresets, name: []const u8, options: Options, replace: bool) !void {
        if (p.folder.len == 0) return error.NoFolder;
        if (name.len == 0 or isBuiltIn(name)) return error.NameTaken;
        if (!replace and p.find(name) != null) return error.Exists;
        const arena = p.arena.allocator();
        const path = if (p.find(name)) |i| p.list.items[i].file else try p.freeFile(arena, name);
        const bytes = try std.json.Stringify.valueAlloc(arena, Contents{ .version = version, .name = name, .options = options }, .{ .whitespace = .indent_2 });
        try std.Io.Dir.cwd().createDirPath(p.io, p.folder);
        try files.writeAtomic(p.io, path, bytes);
        p.load();
    }

    /// Its file, to delete.
    pub fn fileOf(p: *const ExportPresets, name: []const u8) ?[:0]const u8 {
        return p.list.items[p.find(name) orelse return null].file;
    }

    fn freeFile(p: *const ExportPresets, arena: std.mem.Allocator, name: []const u8) ![:0]const u8 {
        const stem = try arena.dupe(u8, name);
        for (stem, 0..) |*ch, i| if (ch.* < 32 or ch.* == '/' or ch.* == ':' or (i == 0 and ch.* == '.')) {
            ch.* = '-';
        };
        for (1..1000) |n| {
            const path = if (n == 1)
                try std.fmt.allocPrintSentinel(arena, "{s}/{s}" ++ extension, .{ p.folder, stem }, 0)
            else
                try std.fmt.allocPrintSentinel(arena, "{s}/{s}-{d}" ++ extension, .{ p.folder, stem, n }, 0);
            std.Io.Dir.cwd().access(p.io, path, .{}) catch |e| if (e == error.FileNotFound) return path;
        }
        return error.NoFreeName;
    }

    /// Tell the export dialogs what there is.
    pub fn show(p: *ExportPresets) void {
        var items: [128]c.FcExportPreset = undefined;
        var n: usize = 0;
        for (built_in) |b| {
            items[n] = .{ .name = b[0].ptr, .options = b[1].toC(), .fixed = true };
            n += 1;
        }
        for (p.list.items) |x| {
            if (n == items.len) break;
            items[n] = .{ .name = x.name.ptr, .options = x.options.toC(), .fixed = false };
            n += 1;
        }
        c.fc_export_presets(&items, n);
    }
};

test "export presets are saved, replaced and read again" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [256]u8 = undefined;
    const folder = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/presets", .{tmp.sub_path});
    var p: ExportPresets = .init(std.testing.allocator, io);
    defer p.deinit();
    p.folder = folder;
    p.load();
    var web: Options = .{ .format = .jpeg, .quality = 70, .resize = .megapixels, .size = 4, .sharpen = .matte, .strength = .high, .color = .never, .include = .{ .location = false } };
    web.place = .beside;
    web.in_subfolder = true;
    web.subfolder = @TypeOf(web.subfolder).from("out/web").?;
    web.pattern = @TypeOf(web.pattern).from("{folder}_{seq:3}").?;
    web.existing = .skip;
    try p.add("Web/small", .{ .format = .jxl }, false);
    try std.testing.expectError(error.Exists, p.add("web/small", web, false));
    try p.add("web/small", web, true);
    try p.add("A", .{ .format = .tiff }, false);
    try std.testing.expectError(error.NameTaken, p.add("tiff, full size", web, true));
    var q: ExportPresets = .init(std.testing.allocator, io);
    defer q.deinit();
    q.folder = folder;
    q.load();
    try std.testing.expectEqual(2, q.list.items.len);
    try std.testing.expectEqual(web, q.get("WEB/small").?);
    try std.testing.expectEqual(web, Options.fromC(web.toC()));
    try std.testing.expectEqual(2048, q.get("JPEG for screens, 2048 px").?.size);
    try std.testing.expectEqualStrings("{name}", q.get("A").?.pattern.slice());
    try std.testing.expectEqual(null, q.get("B"));
}
