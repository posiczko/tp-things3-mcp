//! Minimal hand-written bindings to the system libsqlite3, plus a thin
//! wrapper. Only what the Things reader needs: read-only open, prepared
//! statements, text/int binding, and column access.

const std = @import("std");

const Handle = opaque {};
const StmtHandle = opaque {};

const SQLITE_OK = 0;
const SQLITE_ROW = 100;
const SQLITE_DONE = 101;
const SQLITE_NULL = 5;
const SQLITE_OPEN_READONLY = 0x00000001;
const SQLITE_OPEN_URI = 0x00000040;

extern "c" fn sqlite3_open_v2(filename: [*:0]const u8, db: *?*Handle, flags: c_int, vfs: ?[*:0]const u8) c_int;
extern "c" fn sqlite3_close_v2(db: ?*Handle) c_int;
extern "c" fn sqlite3_errmsg(db: ?*Handle) [*:0]const u8;
extern "c" fn sqlite3_busy_timeout(db: *Handle, ms: c_int) c_int;
extern "c" fn sqlite3_prepare_v2(db: *Handle, sql: [*]const u8, n_byte: c_int, stmt: *?*StmtHandle, tail: ?*[*]const u8) c_int;
extern "c" fn sqlite3_finalize(stmt: ?*StmtHandle) c_int;
extern "c" fn sqlite3_step(stmt: *StmtHandle) c_int;
// The destructor is always SQLITE_STATIC (null): bound slices must outlive the
// statement, which holds because every statement is finalized before its
// arena is freed.
extern "c" fn sqlite3_bind_text(stmt: *StmtHandle, index: c_int, text: [*]const u8, n: c_int, destructor: ?*const anyopaque) c_int;
extern "c" fn sqlite3_bind_int64(stmt: *StmtHandle, index: c_int, value: i64) c_int;
extern "c" fn sqlite3_column_type(stmt: *StmtHandle, col: c_int) c_int;
extern "c" fn sqlite3_column_int64(stmt: *StmtHandle, col: c_int) i64;
extern "c" fn sqlite3_column_text(stmt: *StmtHandle, col: c_int) ?[*]const u8;
extern "c" fn sqlite3_column_bytes(stmt: *StmtHandle, col: c_int) c_int;

pub const Error = error{ SqliteOpen, SqlitePrepare, SqliteBind, SqliteStep };

pub const Db = struct {
    handle: *Handle,

    /// Opens `path` read-only. Things keeps writing while we read, so a
    /// short busy timeout rides out its write locks.
    pub fn openReadOnly(path: [:0]const u8) Error!Db {
        var handle: ?*Handle = null;
        if (sqlite3_open_v2(path.ptr, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, null) != SQLITE_OK) {
            std.log.err("sqlite open failed for {s}: {s}", .{ path, sqlite3_errmsg(handle) });
            _ = sqlite3_close_v2(handle);
            return error.SqliteOpen;
        }
        _ = sqlite3_busy_timeout(handle.?, 2000);
        return .{ .handle = handle.? };
    }

    pub fn close(db: Db) void {
        _ = sqlite3_close_v2(db.handle);
    }

    pub fn prepare(db: Db, sql: []const u8) Error!Stmt {
        var stmt: ?*StmtHandle = null;
        if (sqlite3_prepare_v2(db.handle, sql.ptr, @intCast(sql.len), &stmt, null) != SQLITE_OK) {
            std.log.err("sqlite prepare failed: {s}\n{s}", .{ sqlite3_errmsg(db.handle), sql });
            return error.SqlitePrepare;
        }
        return .{ .handle = stmt.?, .db = db.handle };
    }
};

pub const Param = union(enum) {
    text: []const u8,
    int: i64,
};

pub const Stmt = struct {
    handle: *StmtHandle,
    db: *Handle,

    pub fn deinit(stmt: Stmt) void {
        _ = sqlite3_finalize(stmt.handle);
    }

    pub fn bindAll(stmt: Stmt, params: []const Param) Error!void {
        for (params, 1..) |param, i| {
            const rc = switch (param) {
                .text => |t| sqlite3_bind_text(stmt.handle, @intCast(i), t.ptr, @intCast(t.len), null),
                .int => |v| sqlite3_bind_int64(stmt.handle, @intCast(i), v),
            };
            if (rc != SQLITE_OK) return error.SqliteBind;
        }
    }

    /// Returns true when a row is available, false when done.
    pub fn step(stmt: Stmt) Error!bool {
        return switch (sqlite3_step(stmt.handle)) {
            SQLITE_ROW => true,
            SQLITE_DONE => false,
            else => {
                std.log.err("sqlite step failed: {s}", .{sqlite3_errmsg(stmt.db)});
                return error.SqliteStep;
            },
        };
    }

    pub fn isNull(stmt: Stmt, col: usize) bool {
        return sqlite3_column_type(stmt.handle, @intCast(col)) == SQLITE_NULL;
    }

    pub fn int(stmt: Stmt, col: usize) ?i64 {
        if (stmt.isNull(col)) return null;
        return sqlite3_column_int64(stmt.handle, @intCast(col));
    }

    /// Copies the column into `gpa`; the sqlite buffer is only valid until
    /// the next step.
    pub fn text(stmt: Stmt, gpa: std.mem.Allocator, col: usize) error{OutOfMemory}!?[]const u8 {
        if (stmt.isNull(col)) return null;
        const ptr = sqlite3_column_text(stmt.handle, @intCast(col)) orelse return null;
        const len: usize = @intCast(sqlite3_column_bytes(stmt.handle, @intCast(col)));
        return try gpa.dupe(u8, ptr[0..len]);
    }
};

/// Creates a database at `path` from `sql`. Tests only: the server itself
/// never opens a database for writing.
pub fn createFixture(path: [:0]const u8, sql: [:0]const u8) !void {
    const c = struct {
        const SQLITE_OPEN_READWRITE = 0x00000002;
        const SQLITE_OPEN_CREATE = 0x00000004;
        extern "c" fn sqlite3_exec(db: *Handle, sql: [*:0]const u8, callback: ?*const anyopaque, arg: ?*anyopaque, errmsg: ?*?[*:0]u8) c_int;
    };
    var handle: ?*Handle = null;
    defer _ = sqlite3_close_v2(handle);
    if (sqlite3_open_v2(path.ptr, &handle, c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE, null) != SQLITE_OK) return error.SqliteOpen;
    if (c.sqlite3_exec(handle.?, sql.ptr, null, null, null) != SQLITE_OK) {
        std.debug.print("fixture failed: {s}\n", .{sqlite3_errmsg(handle)});
        return error.SqliteStep;
    }
}
