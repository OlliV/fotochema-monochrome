//! As much of the SQLite that comes with macOS as it takes to read a file.
const std = @import("std");

const Handle = opaque {};
const Prepared = opaque {};

extern fn sqlite3_open_v2(name: [*:0]const u8, out: *?*Handle, flags: c_int, vfs: ?[*:0]const u8) c_int;
extern fn sqlite3_close_v2(db: ?*Handle) c_int;
extern fn sqlite3_prepare_v2(db: *Handle, sql: [*]const u8, len: c_int, out: *?*Prepared, rest: ?*?[*]const u8) c_int;
extern fn sqlite3_step(s: *Prepared) c_int;
extern fn sqlite3_finalize(s: ?*Prepared) c_int;
extern fn sqlite3_exec(db: *Handle, sql: [*:0]const u8, each: ?*const anyopaque, context: ?*anyopaque, err: ?*?[*:0]u8) c_int;
extern fn sqlite3_column_type(s: *Prepared, i: c_int) c_int;
extern fn sqlite3_column_int64(s: *Prepared, i: c_int) i64;
extern fn sqlite3_column_double(s: *Prepared, i: c_int) f64;
extern fn sqlite3_column_blob(s: *Prepared, i: c_int) ?[*]const u8;
extern fn sqlite3_column_bytes(s: *Prepared, i: c_int) c_int;

const row = 100;
const done = 101;
const null_type = 5;

pub const Database = struct {
    handle: *Handle,

    /// For reading only, and without a trace beside the file. Nobody else may be writing to it.
    pub fn open(gpa: std.mem.Allocator, path: []const u8) !Database {
        var uri: std.Io.Writer.Allocating = .init(gpa);
        defer uri.deinit();
        uri.writer.writeAll("file:") catch return error.OutOfMemory;
        for (path) |ch| (switch (ch) {
            '%', '?', '#' => uri.writer.print("%{X:0>2}", .{ch}),
            else => uri.writer.writeByte(ch),
        }) catch return error.OutOfMemory;
        uri.writer.writeAll("?immutable=1") catch return error.OutOfMemory;
        const name = try gpa.dupeSentinel(u8, uri.written(), 0);
        defer gpa.free(name);
        return openAs(name, 0x1 | 0x40); // READONLY, URI
    }

    fn openAs(name: [:0]const u8, flags: c_int) !Database {
        var handle: ?*Handle = null;
        if (sqlite3_open_v2(name.ptr, &handle, flags, null) != 0) {
            _ = sqlite3_close_v2(handle);
            return error.Unreadable;
        }
        return .{ .handle = handle.? };
    }

    pub fn close(d: Database) void {
        _ = sqlite3_close_v2(d.handle);
    }

    pub fn rows(d: Database, sql: []const u8) !Rows {
        var s: ?*Prepared = null;
        if (sqlite3_prepare_v2(d.handle, sql.ptr, @intCast(sql.len), &s, null) != 0) return error.Unreadable;
        return .{ .prepared = s orelse return error.Unreadable };
    }

    /// For tests: a new file, with what `sql` puts into it.
    pub fn make(path: [:0]const u8, sql: [:0]const u8) !void {
        const d: Database = try openAs(path, 0x2 | 0x4); // READWRITE, CREATE
        defer d.close();
        if (sqlite3_exec(d.handle, sql.ptr, null, null, null) != 0) return error.BadSql;
    }
};

pub const Rows = struct {
    prepared: *Prepared,

    pub fn end(r: Rows) void {
        _ = sqlite3_finalize(r.prepared);
    }

    /// Whether there is another one.
    pub fn next(r: Rows) !bool {
        return switch (sqlite3_step(r.prepared)) {
            row => true,
            done => false,
            else => error.Unreadable,
        };
    }

    fn isNull(r: Rows, i: c_int) bool {
        return sqlite3_column_type(r.prepared, i) == null_type;
    }
    pub fn integer(r: Rows, i: c_int) ?i64 {
        return if (r.isNull(i)) null else sqlite3_column_int64(r.prepared, i);
    }
    pub fn number(r: Rows, i: c_int) ?f64 {
        return if (r.isNull(i)) null else sqlite3_column_double(r.prepared, i);
    }
    /// Text or bytes, until the next row. Empty if there is nothing.
    pub fn bytes(r: Rows, i: c_int) []const u8 {
        const from = sqlite3_column_blob(r.prepared, i) orelse return "";
        return from[0..@intCast(sqlite3_column_bytes(r.prepared, i))];
    }
};
