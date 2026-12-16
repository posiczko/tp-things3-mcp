//! Read-only access to the Things 3 SQLite database.
//!
//! The schema mapping and list semantics (Inbox, Today, Upcoming, ...) follow
//! the `things.py` library, which the reference Python server is built on.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const sqlite = @import("sqlite.zig");

const group_container = "Library/Group Containers/JLMPQHK86H.com.culturedcode.ThingsMac";
const db_relative = "Things Database.thingsdatabase/main.sqlite";

pub const TaskType = enum {
    todo,
    project,
    heading,

    pub fn label(t: TaskType) []const u8 {
        return switch (t) {
            .todo => "to-do",
            .project => "project",
            .heading => "heading",
        };
    }

    fn fromDb(v: ?i64) ?TaskType {
        return switch (v orelse return null) {
            0 => .todo,
            1 => .project,
            2 => .heading,
            else => null,
        };
    }

    fn dbValue(t: TaskType) i64 {
        return switch (t) {
            .todo => 0,
            .project => 1,
            .heading => 2,
        };
    }

    pub fn parse(s: []const u8) ?TaskType {
        if (std.mem.eql(u8, s, "to-do") or std.mem.eql(u8, s, "todo")) return .todo;
        if (std.mem.eql(u8, s, "project")) return .project;
        if (std.mem.eql(u8, s, "heading")) return .heading;
        return null;
    }
};

pub const Status = enum {
    incomplete,
    canceled,
    completed,

    fn fromDb(v: ?i64) ?Status {
        return switch (v orelse return null) {
            0 => .incomplete,
            2 => .canceled,
            3 => .completed,
            else => null,
        };
    }

    fn dbValue(s: Status) i64 {
        return switch (s) {
            .incomplete => 0,
            .canceled => 2,
            .completed => 3,
        };
    }
};

pub const Start = enum {
    inbox,
    anytime,
    someday,

    pub fn label(s: Start) []const u8 {
        return switch (s) {
            .inbox => "Inbox",
            .anytime => "Anytime",
            .someday => "Someday",
        };
    }

    fn fromDb(v: ?i64) ?Start {
        return switch (v orelse return null) {
            0 => .inbox,
            1 => .anytime,
            2 => .someday,
            else => null,
        };
    }

    fn dbValue(s: Start) i64 {
        return @backingInt(s);
    }
};

pub const ChecklistItem = struct {
    title: []const u8,
    status: ?Status,
};

pub const Task = struct {
    uuid: []const u8,
    type: TaskType,
    title: []const u8,
    status: ?Status,
    start: ?Start,
    notes: ?[]const u8,
    area_uuid: ?[]const u8,
    area_title: ?[]const u8,
    project_uuid: ?[]const u8,
    project_title: ?[]const u8,
    heading_title: ?[]const u8,
    heading_uuid: ?[]const u8 = null,
    /// ISO date (YYYY-MM-DD).
    start_date: ?[]const u8,
    /// ISO date (YYYY-MM-DD).
    deadline: ?[]const u8,
    /// Local date and time of completion or cancellation.
    stop_date: ?[]const u8,
    /// Local date and time of creation.
    created: ?[]const u8,
    today_index: ?i64,
    /// Reminder time, "HH:MM".
    reminder_time: ?[]const u8,
    tags: []const []const u8,
    has_checklist: bool,
    /// A repeating template: the item Things copies each occurrence from.
    repeating: bool = false,
    /// Populated only when items are requested.
    checklist: ?[]const ChecklistItem = null,
};

pub const Area = struct {
    uuid: []const u8,
    title: []const u8,
};

pub const Tag = struct {
    uuid: []const u8,
    title: []const u8,
    shortcut: ?[]const u8,
    /// Title of the enclosing tag, for nested tags.
    parent_title: ?[]const u8,
};

/// Filter for date columns. Mirrors the `things.py` date arguments.
pub const DateFilter = union(enum) {
    is_set,
    is_unset,
    /// After today (local time).
    future,
    /// Today or earlier (local time).
    past,
    compare: struct { op: Op, date: Date },

    pub const Op = enum {
        eq,
        lt,
        le,
        gt,
        ge,

        fn sql(op: Op) []const u8 {
            return switch (op) {
                .eq => "=",
                .lt => "<",
                .le => "<=",
                .gt => ">",
                .ge => ">=",
            };
        }
    };

    /// Accepts "YYYY-MM-DD", optionally prefixed by =, ==, <, <=, >, >=.
    pub fn parse(s: []const u8) ?DateFilter {
        const ops = [_]struct { []const u8, Op }{
            .{ "==", .eq }, .{ "<=", .le }, .{ ">=", .ge },
            .{ "=", .eq },  .{ "<", .lt },  .{ ">", .gt },
        };
        for (ops) |entry| {
            if (std.mem.startsWith(u8, s, entry[0])) {
                const date = Date.parse(s[entry[0].len..]) orelse return null;
                return .{ .compare = .{ .op = entry[1], .date = date } };
            }
        }
        const date = Date.parse(s) orelse return null;
        return .{ .compare = .{ .op = .eq, .date = date } };
    }
};

pub const Date = struct {
    year: u16,
    month: u4,
    day: u5,

    /// Strict "YYYY-MM-DD" with calendar validation.
    pub fn parse(s: []const u8) ?Date {
        if (s.len != 10 or s[4] != '-' or s[7] != '-') return null;
        const year = std.fmt.parseInt(u16, s[0..4], 10) catch return null;
        const month = std.fmt.parseInt(u4, s[5..7], 10) catch return null;
        const day = std.fmt.parseInt(u5, s[8..10], 10) catch return null;
        if (month < 1 or month > 12 or day < 1) return null;
        if (day > std.time.epoch.getDaysInMonth(year, @fromBackingInt(@intCast(month)))) return null;
        return .{ .year = year, .month = month, .day = day };
    }

    /// Things packs dates as YYYYYYYYYYYMMMMDDDDD0000000 (binary).
    fn thingsValue(d: Date) i64 {
        return (@as(i64, d.year) << 16) | (@as(i64, d.month) << 12) | (@as(i64, d.day) << 7);
    }

    pub fn iso(d: Date, buf: *[10]u8) []const u8 {
        return std.mem.print(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{ d.year, d.month, d.day }) catch unreachable;
    }
};

fn thingsDateToIso(gpa: Allocator, v: ?i64) Allocator.Error!?[]const u8 {
    const value = v orelse return null;
    if (value == 0) return null;
    const year: u64 = @intCast((value >> 16) & 0x7FF);
    const month: u64 = @intCast((value >> 12) & 0xF);
    const day: u64 = @intCast((value >> 7) & 0x1F);
    return try gpa.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ year, month, day });
}

/// The Things-date value of today in local time, computed by SQLite.
const today_things_sql =
    "((CAST(strftime('%Y','now','localtime') AS INTEGER) << 16)" ++
    " | (CAST(strftime('%m','now','localtime') AS INTEGER) << 12)" ++
    " | (CAST(strftime('%d','now','localtime') AS INTEGER) << 7))";

pub const Order = enum { index, today_index, created_desc, stop_date_desc };

pub const TaskQuery = struct {
    uuid: ?[]const u8 = null,
    type: ?TaskType = null,
    /// `things.py` defaults to incomplete; set to null for any status.
    status: ?Status = .incomplete,
    start: ?Start = null,
    /// null means trashed or not.
    trashed: ?bool = false,
    /// Whether the containing project (directly or via a heading) is
    /// trashed. null means either.
    context_trashed: ?bool = false,
    area: ?[]const u8 = null,
    /// Matches tasks in the project directly or under one of its headings.
    project: ?[]const u8 = null,
    heading: ?[]const u8 = null,
    tag: ?[]const u8 = null,
    start_date: ?DateFilter = null,
    stop_date: ?DateFilter = null,
    deadline: ?DateFilter = null,
    /// false means the deadline has not been suppressed (dismissed) in Today.
    deadline_suppressed: ?bool = null,
    /// SQLite datetime modifier, e.g. "-7 days"; keeps tasks created since.
    created_since: ?[]const u8 = null,
    /// SQLite date modifier, e.g. "-7 days"; keeps tasks stopped (completed
    /// or canceled) on or after that local date.
    stopped_since: ?[]const u8 = null,
    /// Keeps tasks stopped on or after this local date.
    stopped_from: ?Date = null,
    /// Keeps tasks stopped on or before this local date.
    stopped_to: ?Date = null,
    /// Completed or canceled, i.e. what Things shows in the Logbook. Only
    /// meaningful with `status = null`.
    logged: bool = false,
    /// Matches title, notes or area title.
    search: ?[]const u8 = null,
    /// Also return repeating templates. Off by default: Things keeps them out
    /// of its built-in lists, although they are stored as Someday items.
    include_repeating: bool = false,
    order: Order = .index,
    limit: ?usize = null,
};

/// Things gives repeating templates a placeholder deadline in the year 4001,
/// which is neither shown nor matched by deadline filters.
const deadline_sql = "CASE WHEN TASK.rt1_recurrenceRule IS NULL THEN TASK.deadline END";

const task_select =
    \\SELECT
    \\  TASK.uuid, TASK.type, TASK.title, TASK.status, TASK.start, TASK.notes,
    \\  AREA.uuid, AREA.title,
    \\  COALESCE(PROJECT.uuid, PROJECT_OF_HEADING.uuid),
    \\  COALESCE(PROJECT.title, PROJECT_OF_HEADING.title),
    \\  HEADING.title,
    \\  TASK.startDate,
    \\
++ deadline_sql ++
    \\,
    \\  CASE WHEN TASK.stopDate IS NOT NULL THEN datetime(TASK.stopDate, 'unixepoch', 'localtime') END,
    \\  CASE WHEN TASK.creationDate IS NOT NULL THEN datetime(TASK.creationDate, 'unixepoch', 'localtime') END,
    \\  TASK.todayIndex,
    \\  (SELECT group_concat(t, char(31)) FROM (
    \\     SELECT TAG.title AS t FROM TMTaskTag TT JOIN TMTag TAG ON TAG.uuid = TT.tags
    \\     WHERE TT.tasks = TASK.uuid ORDER BY TAG."index")),
    \\  EXISTS (SELECT 1 FROM TMChecklistItem CI WHERE CI.task = TASK.uuid),
    \\  CASE WHEN TASK.reminderTime THEN printf('%02d:%02d', (TASK.reminderTime >> 26) & 31, (TASK.reminderTime >> 20) & 63) END,
    \\  HEADING.uuid,
    \\  TASK.rt1_recurrenceRule IS NOT NULL
    \\FROM TMTask TASK
    \\LEFT JOIN TMTask PROJECT ON TASK.project = PROJECT.uuid
    \\LEFT JOIN TMArea AREA ON TASK.area = AREA.uuid
    \\LEFT JOIN TMTask HEADING ON TASK.heading = HEADING.uuid
    \\LEFT JOIN TMTask PROJECT_OF_HEADING ON HEADING.project = PROJECT_OF_HEADING.uuid
    \\
;

pub const Db = struct {
    conn: sqlite.Db,

    pub fn open(path: [:0]const u8) sqlite.Error!Db {
        return .{ .conn = try sqlite.Db.openReadOnly(path) };
    }

    pub fn close(db: Db) void {
        db.conn.close();
    }

    pub const LocateError = error{
        HomeNotSet,
        /// The Things group container exists but the OS refused access to
        /// it. On macOS this is the privacy system (TCC) denying the host
        /// app access to another app's data.
        ContainerAccessDenied,
    } || Allocator.Error || Io.Cancelable;

    /// Finds the database: `$THINGSDB`, then the Things 3.15.16+ location
    /// (`ThingsData-*`), then the older fixed location.
    pub fn locate(gpa: Allocator, io: Io, environ: *const std.process.Environ.Map) LocateError![:0]const u8 {
        if (environ.get("THINGSDB")) |path| return gpa.dupeSentinel(u8, path, 0);
        const home = environ.get("HOME") orelse return error.HomeNotSet;

        const container = try std.fs.path.join(gpa, &.{ home, group_container });
        defer gpa.free(container);

        if (Io.Dir.openDirAbsolute(io, container, .{ .iterate = true })) |dir_const| {
            var dir = dir_const;
            defer dir.close(io);
            var it = dir.iterate();
            while (it.next(io) catch |err| switch (err) {
                error.Canceled => |e| return e,
                error.AccessDenied, error.PermissionDenied => return error.ContainerAccessDenied,
                else => null,
            }) |entry| {
                if (entry.kind != .directory or !std.mem.startsWith(u8, entry.name, "ThingsData-")) continue;
                const candidate = try std.fs.path.joinZ(gpa, &.{ container, entry.name, db_relative });
                if (Io.Dir.accessAbsolute(io, candidate, .{})) |_| {
                    return candidate;
                } else |err| {
                    gpa.free(candidate);
                    switch (err) {
                        error.Canceled => |e| return e,
                        error.AccessDenied, error.PermissionDenied => return error.ContainerAccessDenied,
                        else => {},
                    }
                }
            }
        } else |err| switch (err) {
            error.Canceled => |e| return e,
            error.AccessDenied, error.PermissionDenied => return error.ContainerAccessDenied,
            // Missing container or anything else: try the older location.
            else => {},
        }

        return std.fs.path.joinZ(gpa, &.{ container, db_relative });
    }

    pub fn tasks(db: Db, arena: Allocator, q: TaskQuery) ![]Task {
        var sql: std.Io.Writer.Allocating = .init(arena);
        var params: std.ArrayList(sqlite.Param) = .empty;
        const w = &sql.writer;

        try w.writeAll(task_select);
        try w.writeAll(if (q.include_repeating) "WHERE 1\n" else "WHERE TASK.rt1_recurrenceRule IS NULL\n");

        if (q.uuid) |uuid| {
            try w.writeAll("AND TASK.uuid = ?\n");
            try params.append(arena, .{ .text = uuid });
        }
        if (q.trashed) |trashed| try w.writeAll(if (trashed) "AND TASK.trashed = 1\n" else "AND TASK.trashed = 0\n");
        if (q.context_trashed) |ct| {
            try w.writeAll(if (ct)
                "AND (PROJECT.trashed OR PROJECT_OF_HEADING.trashed)\n"
            else
                "AND NOT IFNULL(PROJECT.trashed, 0) AND NOT IFNULL(PROJECT_OF_HEADING.trashed, 0)\n");
        }
        if (q.type) |t| try w.print("AND TASK.type = {d}\n", .{t.dbValue()});
        if (q.start) |s| try w.print("AND TASK.start = {d}\n", .{s.dbValue()});
        if (q.status) |s| try w.print("AND TASK.status = {d}\n", .{s.dbValue()});
        if (q.logged) try w.print("AND TASK.status IN ({d}, {d})\n", .{ Status.completed.dbValue(), Status.canceled.dbValue() });
        if (q.area) |area| {
            try w.writeAll("AND TASK.area = ?\n");
            try params.append(arena, .{ .text = area });
        }
        if (q.project) |project| {
            try w.writeAll("AND (TASK.project = ? OR PROJECT_OF_HEADING.uuid = ?)\n");
            try params.append(arena, .{ .text = project });
            try params.append(arena, .{ .text = project });
        }
        if (q.heading) |heading| {
            try w.writeAll("AND TASK.heading = ?\n");
            try params.append(arena, .{ .text = heading });
        }
        if (q.tag) |tag| {
            try w.writeAll(
                \\AND EXISTS (SELECT 1 FROM TMTaskTag TT JOIN TMTag TAG ON TAG.uuid = TT.tags
                \\            WHERE TT.tasks = TASK.uuid AND TAG.title = ?)
                \\
            );
            try params.append(arena, .{ .text = tag });
        }
        if (q.deadline_suppressed) |s| try w.writeAll(if (s)
            "AND TASK.deadlineSuppressionDate IS NOT NULL\n"
        else
            "AND TASK.deadlineSuppressionDate IS NULL\n");
        if (q.start_date) |f| try writeThingsDateFilter(w, "TASK.startDate", f);
        if (q.deadline) |f| try writeThingsDateFilter(w, deadline_sql, f);
        if (q.stop_date) |f| try writeUnixDateFilter(w, "TASK.stopDate", f);
        if (q.created_since) |modifier| {
            try w.writeAll("AND datetime(TASK.creationDate, 'unixepoch', 'localtime') > datetime('now', 'localtime', ?)\n");
            try params.append(arena, .{ .text = modifier });
        }
        if (q.stopped_since) |modifier| {
            try w.writeAll("AND date(TASK.stopDate, 'unixepoch', 'localtime') >= date('now', 'localtime', ?)\n");
            try params.append(arena, .{ .text = modifier });
        }
        if (q.stopped_from) |d| try writeUnixDateFilter(w, "TASK.stopDate", .{ .compare = .{ .op = .ge, .date = d } });
        if (q.stopped_to) |d| try writeUnixDateFilter(w, "TASK.stopDate", .{ .compare = .{ .op = .le, .date = d } });
        if (q.search) |term| {
            try w.writeAll(
                \\AND (TASK.title LIKE '%' || ? || '%' OR TASK.notes LIKE '%' || ? || '%'
                \\     OR AREA.title LIKE '%' || ? || '%')
                \\
            );
            try params.appendSlice(arena, &.{ .{ .text = term }, .{ .text = term }, .{ .text = term } });
        }

        try w.writeAll(switch (q.order) {
            .index => "ORDER BY TASK.\"index\"",
            .today_index => "ORDER BY TASK.todayIndex",
            .created_desc => "ORDER BY TASK.creationDate DESC",
            .stop_date_desc => "ORDER BY TASK.stopDate DESC",
        });
        if (q.limit) |limit| try w.print(" LIMIT {d}", .{limit});

        return db.runTaskQuery(arena, sql.written(), params.items);
    }

    fn runTaskQuery(db: Db, arena: Allocator, query: []const u8, params: []const sqlite.Param) ![]Task {
        const stmt = try db.conn.prepare(query);
        defer stmt.deinit();
        try stmt.bindAll(params);

        var result: std.ArrayList(Task) = .empty;
        while (try stmt.step()) {
            const task_type = TaskType.fromDb(stmt.int(1)) orelse continue;
            var tag_list: []const []const u8 = &.{};
            if (try stmt.text(arena, 16)) |joined| {
                var list: std.ArrayList([]const u8) = .empty;
                var it = std.mem.splitScalar(u8, joined, 31);
                while (it.next()) |tag| try list.append(arena, tag);
                tag_list = list.items;
            }
            try result.append(arena, .{
                .uuid = (try stmt.text(arena, 0)).?,
                .type = task_type,
                .title = (try stmt.text(arena, 2)) orelse "",
                .status = Status.fromDb(stmt.int(3)),
                .start = Start.fromDb(stmt.int(4)),
                .notes = try stmt.text(arena, 5),
                .area_uuid = try stmt.text(arena, 6),
                .area_title = try stmt.text(arena, 7),
                .project_uuid = try stmt.text(arena, 8),
                .project_title = try stmt.text(arena, 9),
                .heading_title = try stmt.text(arena, 10),
                .start_date = try thingsDateToIso(arena, stmt.int(11)),
                .deadline = try thingsDateToIso(arena, stmt.int(12)),
                .stop_date = try stmt.text(arena, 13),
                .created = try stmt.text(arena, 14),
                .today_index = stmt.int(15),
                .tags = tag_list,
                .has_checklist = (stmt.int(17) orelse 0) != 0,
                .reminder_time = try stmt.text(arena, 18),
                .heading_uuid = try stmt.text(arena, 19),
                .repeating = (stmt.int(20) orelse 0) != 0,
            });
        }
        return result.items;
    }

    /// Fills in checklists for to-dos that have one.
    pub fn loadChecklists(db: Db, arena: Allocator, items: []Task) !void {
        for (items) |*item| {
            if (item.type == .todo and item.has_checklist) item.checklist = try db.checklist(arena, item.uuid);
        }
    }

    fn checklist(db: Db, arena: Allocator, task_uuid: []const u8) ![]const ChecklistItem {
        const stmt = try db.conn.prepare(
            \\SELECT title, status FROM TMChecklistItem WHERE task = ? ORDER BY "index"
        );
        defer stmt.deinit();
        try stmt.bindAll(&.{.{ .text = task_uuid }});

        var items: std.ArrayList(ChecklistItem) = .empty;
        while (try stmt.step()) {
            try items.append(arena, .{
                .title = (try stmt.text(arena, 0)) orelse "",
                .status = Status.fromDb(stmt.int(1)),
            });
        }
        return items.items;
    }

    /// Looks up any task (to-do, project or heading) regardless of status
    /// or trash state, repeating templates included.
    pub fn task(db: Db, arena: Allocator, uuid: []const u8) !?Task {
        const found = try db.tasks(arena, .{
            .uuid = uuid,
            .status = null,
            .trashed = null,
            .context_trashed = null,
            .include_repeating = true,
        });
        if (found.len == 0) return null;
        try db.loadChecklists(arena, found[0..1]);
        return found[0];
    }

    pub fn areas(db: Db, arena: Allocator, uuid: ?[]const u8) ![]Area {
        const stmt = try db.conn.prepare(if (uuid != null)
            \\SELECT uuid, title FROM TMArea WHERE uuid = ? ORDER BY "index"
        else
            \\SELECT uuid, title FROM TMArea ORDER BY "index"
        );
        defer stmt.deinit();
        if (uuid) |u| try stmt.bindAll(&.{.{ .text = u }});

        var result: std.ArrayList(Area) = .empty;
        while (try stmt.step()) {
            try result.append(arena, .{
                .uuid = (try stmt.text(arena, 0)).?,
                .title = (try stmt.text(arena, 1)) orelse "",
            });
        }
        return result.items;
    }

    // Support for URL-scheme writes (see url_scheme.zig).

    /// Current Unix time according to SQLite.
    pub fn nowUnix(db: Db) !i64 {
        const stmt = try db.conn.prepare("SELECT CAST(strftime('%s', 'now') AS INTEGER)");
        defer stmt.deinit();
        _ = try stmt.step();
        return stmt.int(0) orelse 0;
    }

    /// The newest item of `task_type` titled `title` created at or after
    /// `since` (Unix seconds).
    pub fn findCreated(db: Db, arena: Allocator, title: []const u8, task_type: TaskType, since: i64) !?[]const u8 {
        const stmt = try db.conn.prepare(
            \\SELECT uuid FROM TMTask WHERE title = ? AND type = ? AND creationDate >= ?
            \\ORDER BY creationDate DESC LIMIT 1
        );
        defer stmt.deinit();
        try stmt.bindAll(&.{ .{ .text = title }, .{ .int = task_type.dbValue() }, .{ .int = since } });
        if (!try stmt.step()) return null;
        return try stmt.text(arena, 0);
    }

    /// A string that changes whenever anything a URL-scheme update can
    /// touch changes: modification time, placement, schedule, reminder and
    /// checklist. Null if the item doesn't exist.
    pub fn fingerprint(db: Db, arena: Allocator, uuid: []const u8) !?[]const u8 {
        const stmt = try db.conn.prepare(
            \\SELECT IFNULL(userModificationDate, '') || '|' || IFNULL(project, '') || '|' || IFNULL(heading, '')
            \\  || '|' || IFNULL(startDate, '') || '|' || IFNULL(startBucket, '') || '|' || IFNULL(reminderTime, '')
            \\  || '|' || IFNULL((SELECT group_concat(CI.uuid || CI.title || CI.status, ',')
            \\                    FROM TMChecklistItem CI WHERE CI.task = TMTask.uuid), '')
            \\FROM TMTask WHERE uuid = ?
        );
        defer stmt.deinit();
        try stmt.bindAll(&.{.{ .text = uuid }});
        if (!try stmt.step()) return null;
        return try stmt.text(arena, 0);
    }

    /// The token Things requires for URL-scheme updates.
    pub fn authToken(db: Db, arena: Allocator) !?[]const u8 {
        const stmt = try db.conn.prepare(
            \\SELECT uriSchemeAuthenticationToken FROM TMSettings
            \\WHERE uriSchemeAuthenticationToken IS NOT NULL AND uriSchemeAuthenticationToken != '' LIMIT 1
        );
        defer stmt.deinit();
        if (!try stmt.step()) return null;
        return try stmt.text(arena, 0);
    }

    /// ID of the heading titled `title` in a project.
    pub fn headingId(db: Db, arena: Allocator, project_uuid: []const u8, title: []const u8) !?[]const u8 {
        const stmt = try db.conn.prepare(
            \\SELECT uuid FROM TMTask WHERE type = 2 AND project = ? AND title = ? AND trashed = 0
            \\ORDER BY "index" LIMIT 1
        );
        defer stmt.deinit();
        try stmt.bindAll(&.{ .{ .text = project_uuid }, .{ .text = title } });
        if (!try stmt.step()) return null;
        return try stmt.text(arena, 0);
    }

    pub const Container = struct {
        uuid: []const u8,
        kind: enum { project, area },
    };

    /// An open project or an area by exact title; projects win, as in the
    /// AppleScript path.
    pub fn containerByTitle(db: Db, arena: Allocator, title: []const u8) !?Container {
        const projects = try db.tasks(arena, .{ .type = .project });
        for (projects) |p| if (std.mem.eql(u8, p.title, title)) return .{ .uuid = p.uuid, .kind = .project };
        for (try db.areas(arena, null)) |a| if (std.mem.eql(u8, a.title, title)) return .{ .uuid = a.uuid, .kind = .area };
        return null;
    }

    /// Number of to-dos and projects directly in an area, including
    /// repeating templates but not trashed items.
    pub fn areaItemCount(db: Db, area_uuid: []const u8) !i64 {
        const stmt = try db.conn.prepare(
            \\SELECT count(*) FROM TMTask WHERE area = ? AND trashed = 0
        );
        defer stmt.deinit();
        try stmt.bindAll(&.{.{ .text = area_uuid }});
        _ = try stmt.step();
        return stmt.int(0) orelse 0;
    }

    pub fn tags(db: Db, arena: Allocator) ![]Tag {
        const stmt = try db.conn.prepare(
            \\SELECT TAG.uuid, TAG.title, TAG.shortcut, PARENT.title
            \\FROM TMTag TAG LEFT JOIN TMTag PARENT ON TAG.parent = PARENT.uuid
            \\ORDER BY TAG."index"
        );
        defer stmt.deinit();

        var result: std.ArrayList(Tag) = .empty;
        while (try stmt.step()) {
            try result.append(arena, .{
                .uuid = (try stmt.text(arena, 0)).?,
                .title = (try stmt.text(arena, 1)) orelse "",
                .shortcut = try stmt.text(arena, 2),
                .parent_title = try stmt.text(arena, 3),
            });
        }
        return result.items;
    }

    // Built-in lists, as defined by things.py.

    pub fn inbox(db: Db, arena: Allocator) ![]Task {
        return db.withChecklists(arena, try db.tasks(arena, .{ .start = .inbox }));
    }

    pub fn today(db: Db, arena: Allocator) ![]Task {
        const regular = try db.tasks(arena, .{ .start_date = .is_set, .start = .anytime, .order = .today_index });
        const unconfirmed_scheduled = try db.tasks(arena, .{ .start_date = .past, .start = .someday, .order = .today_index });
        const unconfirmed_overdue = try db.tasks(arena, .{ .start_date = .is_unset, .deadline = .past, .deadline_suppressed = false });

        const all = try std.mem.concat(arena, Task, &.{ regular, unconfirmed_scheduled, unconfirmed_overdue });
        std.mem.sort(Task, all, {}, todaySortLessThan);
        return db.withChecklists(arena, all);
    }

    pub fn upcoming(db: Db, arena: Allocator) ![]Task {
        return db.withChecklists(arena, try db.tasks(arena, .{ .start_date = .future, .start = .someday }));
    }

    pub fn anytime(db: Db, arena: Allocator) ![]Task {
        return db.withChecklists(arena, try db.tasks(arena, .{ .start = .anytime }));
    }

    pub fn someday(db: Db, arena: Allocator) ![]Task {
        return db.withChecklists(arena, try db.tasks(arena, .{ .start_date = .is_unset, .start = .someday }));
    }

    pub fn trash(db: Db, arena: Allocator) ![]Task {
        return db.withChecklists(arena, try db.tasks(arena, .{ .trashed = true, .context_trashed = null, .status = null, .include_repeating = true }));
    }

    fn withChecklists(db: Db, arena: Allocator, items: []Task) ![]Task {
        try db.loadChecklists(arena, items);
        return items;
    }
};

/// Sorts by today index with missing indices last, then by start date.
fn todaySortLessThan(_: void, a: Task, b: Task) bool {
    const ai = a.today_index orelse std.math.maxInt(i64);
    const bi = b.today_index orelse std.math.maxInt(i64);
    if (ai != bi) return ai < bi;
    return std.mem.order(u8, a.start_date orelse "", b.start_date orelse "") == .lt;
}

fn writeThingsDateFilter(w: *std.Io.Writer, column: []const u8, f: DateFilter) !void {
    switch (f) {
        .is_set => try w.print("AND {s} IS NOT NULL\n", .{column}),
        .is_unset => try w.print("AND {s} IS NULL\n", .{column}),
        .future => try w.print("AND {s} > {s}\n", .{ column, today_things_sql }),
        .past => try w.print("AND {s} <= {s}\n", .{ column, today_things_sql }),
        .compare => |c| try w.print("AND {s} {s} {d}\n", .{ column, c.op.sql(), c.date.thingsValue() }),
    }
}

fn writeUnixDateFilter(w: *std.Io.Writer, column: []const u8, f: DateFilter) !void {
    switch (f) {
        .is_set => try w.print("AND {s} IS NOT NULL\n", .{column}),
        .is_unset => try w.print("AND {s} IS NULL\n", .{column}),
        .future => try w.print("AND date({s}, 'unixepoch', 'localtime') > date('now', 'localtime')\n", .{column}),
        .past => try w.print("AND date({s}, 'unixepoch', 'localtime') <= date('now', 'localtime')\n", .{column}),
        .compare => |c| {
            var buf: [10]u8 = undefined;
            try w.print("AND date({s}, 'unixepoch', 'localtime') {s} '{s}'\n", .{ column, c.op.sql(), c.date.iso(&buf) });
        },
    }
}

test "Date.parse validates the calendar" {
    try std.testing.expectEqual(Date{ .year = 2024, .month = 2, .day = 29 }, Date.parse("2024-02-29").?);
    try std.testing.expect(Date.parse("2023-02-29") == null);
    try std.testing.expect(Date.parse("2023-13-01") == null);
    try std.testing.expect(Date.parse("2023-1-01") == null);
}

test "Things date packing round-trips" {
    const d = Date.parse("2021-03-28").?;
    try std.testing.expectEqual(@as(i64, 132464128), d.thingsValue());
    const iso = (try thingsDateToIso(std.testing.allocator, 132464128)).?;
    defer std.testing.allocator.free(iso);
    try std.testing.expectEqualStrings("2021-03-28", iso);
}

test "DateFilter.parse handles comparison prefixes" {
    const f = DateFilter.parse("<=2021-03-28").?;
    try std.testing.expectEqual(DateFilter.Op.le, f.compare.op);
    try std.testing.expect(DateFilter.parse("~2021-03-28") == null);
}

test "locate reports a container the OS will not let us read" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var home_buf: [std.fs.max_path_bytes]u8 = undefined;
    const home = home_buf[0..try tmp.dir.realPath(io, &home_buf)];

    try tmp.dir.createDirPath(io, "Library/Group Containers");
    try tmp.dir.createDir(io, group_container, @fromBackingInt(0));
    defer tmp.dir.setFilePermissions(io, group_container, @fromBackingInt(0o755), .{}) catch {};

    var environ: std.process.Environ.Map = .init(gpa);
    defer environ.deinit();
    try environ.put("HOME", home);

    try std.testing.expectError(error.ContainerAccessDenied, Db.locate(gpa, io, &environ));
}

test "locate falls back to the older location when there is no container" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var home_buf: [std.fs.max_path_bytes]u8 = undefined;
    const home = home_buf[0..try tmp.dir.realPath(io, &home_buf)];

    var environ: std.process.Environ.Map = .init(gpa);
    defer environ.deinit();
    try environ.put("HOME", home);

    const path = try Db.locate(gpa, io, &environ);
    defer gpa.free(path);
    try std.testing.expect(std.mem.endsWith(u8, path, group_container ++ "/" ++ db_relative));
}
