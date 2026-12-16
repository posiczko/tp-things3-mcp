//! MCP tool definitions and handlers. Tool names and parameters follow the
//! reference Python server (rossshannon/things3-mcp), as does the response
//! text, except that it says "to-do" where the reference says "todo".

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Writer = Io.Writer;
const json = std.json;

const things = @import("things_db.zig");
const format = @import("format.zig");
const applescript = @import("applescript.zig");
const url_scheme = @import("url_scheme.zig");
const audit = @import("audit.zig");

pub const Context = struct {
    io: Io,
    gpa: Allocator,
    environ: *const std.process.Environ.Map,
    db: ?things.Db = null,
    /// Where tool calls are recorded (ADR 0002); null when disabled.
    audit: ?*audit.Log = null,

    pub fn deinit(ctx: *Context) void {
        if (ctx.db) |db| db.close();
    }

    /// Opens the database on first use, so the server starts even when
    /// Things has never been launched.
    fn database(ctx: *Context, out: *Writer) !things.Db {
        if (ctx.db) |db| return db;
        const path = things.Db.locate(ctx.gpa, ctx.io, ctx.environ) catch |err| switch (err) {
            error.ContainerAccessDenied => {
                try out.writeAll("Error: macOS denied access to the Things database. The app that launched this server " ++
                    "is not allowed to read data from other apps. Grant it Full Disk Access in System Settings > " ++
                    "Privacy & Security, then restart it.");
                return error.Reported;
            },
            else => |e| return e,
        };
        defer ctx.gpa.free(path);
        ctx.db = things.Db.open(path) catch {
            try out.print("Error: could not open the Things database at {s}. Set THINGSDB to its path if it lives elsewhere.", .{path});
            return error.Reported;
        };
        return ctx.db.?;
    }
};

pub const Result = enum { ok, failed };

const Handler = *const fn (ctx: *Context, arena: Allocator, args: *Args, out: *Writer) anyerror!Result;

pub const Tool = struct {
    name: []const u8,
    description: []const u8,
    /// JSON Schema for the arguments object.
    input_schema: []const u8,
    handler: Handler,
};

/// Runs the named tool. Text goes to `out`; returns null for an unknown tool.
pub fn call(ctx: *Context, arena: Allocator, name: []const u8, arguments: ?json.Value, out: *Writer) !?Result {
    const tool = find(name) orelse return null;
    var args: Args = .{ .arena = arena, .map = if (arguments) |a| switch (a) {
        .object => |o| o,
        else => null,
    } else null };
    return tool.handler(ctx, arena, &args, out) catch |err| switch (err) {
        error.Reported => .failed,
        error.InvalidArgument => {
            try out.print("Error: {s}", .{args.problem});
            return .failed;
        },
        else => {
            std.log.err("tool {s} failed: {t}", .{ name, err });
            try out.print("Error: {s} failed: {t}", .{ name, err });
            return .failed;
        },
    };
}

pub fn find(name: []const u8) ?*const Tool {
    for (&all) |*tool| {
        if (std.mem.eql(u8, tool.name, name)) return tool;
    }
    return null;
}

/// Typed, forgiving access to tool arguments. MCP clients sometimes send
/// arrays as JSON-encoded strings and numbers or booleans as strings; those
/// are accepted. Empty strings count as absent, as in the reference server.
const Args = struct {
    arena: Allocator,
    map: ?json.ObjectMap,
    problem: []const u8 = "",

    fn get(a: *Args, name: []const u8) ?json.Value {
        const map = a.map orelse return null;
        const v = map.get(name) orelse return null;
        return if (v == .null) null else v;
    }

    /// True when the argument is present and explicitly `null`, which the
    /// update tools take to mean "clear this field".
    fn isNull(a: *Args, name: []const u8) bool {
        const map = a.map orelse return false;
        const v = map.get(name) orelse return false;
        return v == .null;
    }

    fn fail(a: *Args, comptime fmt: []const u8, args: anytype) error{ InvalidArgument, OutOfMemory } {
        a.problem = try a.arena.print(fmt, args);
        return error.InvalidArgument;
    }

    /// Fails if the caller tried to set a repeat. Things offers no way to do
    /// that from outside the app, and ignoring the argument would look like
    /// success.
    fn refuseRepeat(a: *Args) !void {
        const map = a.map orelse return;
        for (map.keys()) |key| {
            for ([_][]const u8{ "repeat", "recur", "rrule" }) |prefix| {
                if (std.ascii.startsWithIgnoreCase(key, prefix)) {
                    return a.fail("'{s}' is not supported: Things does not let other apps set a repeat. Nothing was changed. Leave it out, then set the repeat in Things with Items > Repeat.", .{key});
                }
            }
        }
    }

    fn string(a: *Args, name: []const u8) !?[]const u8 {
        const v = a.get(name) orelse return null;
        return switch (v) {
            .string => |s| if (s.len == 0) null else s,
            else => a.fail("'{s}' must be a string", .{name}),
        };
    }

    fn requiredString(a: *Args, name: []const u8) ![]const u8 {
        return try a.string(name) orelse a.fail("'{s}' is required", .{name});
    }

    fn int(a: *Args, name: []const u8, default: i64) !i64 {
        const v = a.get(name) orelse return default;
        return switch (v) {
            .integer => |i| i,
            .float => |f| if (@round(f) == f) @trunc(f) else a.fail("'{s}' must be an integer", .{name}),
            .string => |s| std.fmt.parseInt(i64, std.mem.trim(u8, s, " "), 10) catch a.fail("'{s}' must be an integer", .{name}),
            else => a.fail("'{s}' must be an integer", .{name}),
        };
    }

    fn boolean(a: *Args, name: []const u8) !?bool {
        const v = a.get(name) orelse return null;
        return switch (v) {
            .bool => |b| b,
            .string => |s| if (std.ascii.eqlIgnoreCase(s, "true"))
                true
            else if (std.ascii.eqlIgnoreCase(s, "false"))
                false
            else
                a.fail("'{s}' must be a boolean", .{name}),
            else => a.fail("'{s}' must be a boolean", .{name}),
        };
    }

    /// Accepts an array of strings, a JSON-encoded array, or a
    /// comma-separated string.
    fn stringList(a: *Args, name: []const u8) !?[]const []const u8 {
        var v = a.get(name) orelse return null;
        if (v == .string) {
            const s = std.mem.trim(u8, v.string, " ");
            if (std.mem.startsWith(u8, s, "[")) {
                v = json.parseFromSliceLeaky(json.Value, a.arena, s, .{}) catch
                    return a.fail("'{s}' is not a valid JSON array", .{name});
            } else {
                var list: std.ArrayList([]const u8) = .empty;
                var it = std.mem.splitScalar(u8, s, ',');
                while (it.next()) |part| {
                    const item = std.mem.trim(u8, part, " ");
                    if (item.len > 0) try list.append(a.arena, item);
                }
                return list.items;
            }
        }
        const array = switch (v) {
            .array => |arr| arr,
            else => return a.fail("'{s}' must be an array of strings", .{name}),
        };
        const list = try a.arena.alloc([]const u8, array.items.len);
        for (array.items, list) |item, *slot| {
            slot.* = switch (item) {
                .string => |s| s,
                else => return a.fail("'{s}' must be an array of strings", .{name}),
            };
        }
        return list;
    }

    fn date(a: *Args, name: []const u8) !?things.Date {
        const s = try a.string(name) orelse return null;
        return things.Date.parse(s) orelse a.fail("'{s}' must be a date in YYYY-MM-DD format, got '{s}'", .{ name, s });
    }

    /// Parses a `when` value. `evening_ok` only changes the error message:
    /// callers that support "evening" handle it before calling this.
    fn when(a: *Args, name: []const u8, comptime evening_ok: bool) !?applescript.When {
        const s = try a.string(name) orelse return null;
        const choices = if (evening_ok) "today, tomorrow, evening, anytime, someday" else "today, tomorrow, anytime, someday";
        return applescript.When.parse(s) orelse
            a.fail("'{s}' must be " ++ choices ++ " or YYYY-MM-DD, got '{s}'", .{ name, s });
    }

    fn dateFilter(a: *Args, name: []const u8) !?things.DateFilter {
        const s = try a.string(name) orelse return null;
        if (std.mem.eql(u8, s, "future")) return .future;
        if (std.mem.eql(u8, s, "past")) return .past;
        return things.DateFilter.parse(s) orelse
            a.fail("'{s}' must be YYYY-MM-DD (optionally prefixed by <, <=, >, >=, =), 'future' or 'past'", .{name});
    }

    /// Parses "3d", "1w", "2m", "1y" into a number of days, using 30-day
    /// months and 365-day years like the reference.
    fn periodDays(a: *Args, name: []const u8, default: []const u8) !u32 {
        const s = try a.string(name) orelse default;
        return parsePeriodDays(s) orelse
            a.fail("Invalid period format '{s}'. Expected format: '3d', '1w', '2m', '1y'", .{s});
    }
};

// ---------------------------------------------------------------------------
// Shared helpers

fn writeTasks(out: *Writer, items: []const things.Task, empty: []const u8) !Result {
    if (items.len == 0) {
        try out.writeAll(empty);
        return .ok;
    }
    try format.taskList(out, items);
    return .ok;
}

/// Writes a random sample of at most `count` items, in random order.
fn writeSample(io: Io, out: *Writer, items: []things.Task, count: i64, empty: []const u8) !Result {
    if (count <= 0 or items.len == 0) {
        try out.writeAll(empty);
        return .ok;
    }
    var seed: [8]u8 = undefined;
    io.random(&seed);
    var prng: std.Random.DefaultPrng = .init(std.mem.readInt(u64, &seed, .little));
    const random = prng.random();
    const n = @min(items.len, @as(usize, @intCast(count)));
    // Partial Fisher–Yates: the first n slots end up a uniform sample.
    for (0..n) |i| {
        const j = random.intRangeLessThan(usize, i, items.len);
        std.mem.swap(things.Task, &items[i], &items[j]);
    }
    return writeTasks(out, items[0..n], empty);
}

fn validateProject(ctx: *Context, arena: Allocator, out: *Writer, uuid: ?[]const u8) !void {
    const id = uuid orelse return;
    const found = try (try ctx.database(out)).task(arena, id);
    if (found == null or found.?.type != .project) {
        try out.print("Error: Invalid project UUID '{s}'", .{id});
        return error.Reported;
    }
}

fn parsePeriodDays(s: []const u8) ?u32 {
    if (s.len < 2) return null;
    const n = std.fmt.parseInt(u32, s[0 .. s.len - 1], 10) catch return null;
    const per: u32 = switch (s[s.len - 1]) {
        'd' => 1,
        'w' => 7,
        'm' => 30,
        'y' => 365,
        else => return null,
    };
    return std.math.mul(u32, n, per) catch null;
}

/// SQLite datetime modifier reaching back `days` days.
fn daysModifier(arena: Allocator, days: u32) ![]const u8 {
    return arena.print("-{d} days", .{days});
}

// ---------------------------------------------------------------------------
// List views

fn getInbox(ctx: *Context, arena: Allocator, _: *Args, out: *Writer) !Result {
    return writeTasks(out, try (try ctx.database(out)).inbox(arena), "No items found in Inbox");
}

fn getToday(ctx: *Context, arena: Allocator, _: *Args, out: *Writer) !Result {
    return writeTasks(out, try (try ctx.database(out)).today(arena), "No items due today");
}

fn getUpcoming(ctx: *Context, arena: Allocator, _: *Args, out: *Writer) !Result {
    return writeTasks(out, try (try ctx.database(out)).upcoming(arena), "No upcoming items");
}

fn getAnytime(ctx: *Context, arena: Allocator, _: *Args, out: *Writer) !Result {
    return writeTasks(out, try (try ctx.database(out)).anytime(arena), "No items in Anytime list");
}

fn getSomeday(ctx: *Context, arena: Allocator, _: *Args, out: *Writer) !Result {
    return writeTasks(out, try (try ctx.database(out)).someday(arena), "No items in Someday list");
}

fn getTrash(ctx: *Context, arena: Allocator, _: *Args, out: *Writer) !Result {
    return writeTasks(out, try (try ctx.database(out)).trash(arena), "No items in trash");
}

fn getRandomInbox(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const count = try args.int("count", 5);
    return writeSample(ctx.io, out, try (try ctx.database(out)).inbox(arena), count, "No items found in Inbox");
}

fn getRandomAnytime(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const count = try args.int("count", 5);
    return writeSample(ctx.io, out, try (try ctx.database(out)).anytime(arena), count, "No items in Anytime list");
}

fn getLogbook(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const days = try args.periodDays("period", "7d");
    const limit = try args.int("limit", 50);
    if (limit < 0) return args.fail("'limit' must not be negative", .{});
    const db = try ctx.database(out);
    const items = try db.tasks(arena, .{
        .status = .completed,
        .stopped_since = try daysModifier(arena, days),
        .order = .stop_date_desc,
        .limit = @intCast(limit),
    });
    try db.loadChecklists(arena, items);
    return writeTasks(out, items, "No completed items found");
}

fn getTodos(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const project = try args.string("project_uuid");
    try validateProject(ctx, arena, out, project);
    const db = try ctx.database(out);
    const items = try db.tasks(arena, .{ .type = .todo, .project = project, .include_repeating = true });
    try db.loadChecklists(arena, items);
    return writeTasks(out, items, "No to-dos found");
}

fn getRandomTodos(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const project = try args.string("project_uuid");
    const count = try args.int("count", 5);
    try validateProject(ctx, arena, out, project);
    const db = try ctx.database(out);
    const items = try db.tasks(arena, .{ .type = .todo, .project = project });
    try db.loadChecklists(arena, items);
    return writeSample(ctx.io, out, items, count, "No to-dos found");
}

fn getProjects(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const include_items = try args.boolean("include_items") orelse false;
    const include_completed = try args.boolean("include_completed") orelse false;
    const db = try ctx.database(out);
    const area = try args.string("area_id") orelse if (try args.string("area_title")) |title| blk: {
        for (try db.areas(arena, null)) |a| {
            if (std.mem.eql(u8, a.title, title)) break :blk a.uuid;
        }
        return args.fail("No area named '{s}'. Use get_areas to list them.", .{title});
    } else null;
    const projects = try db.tasks(arena, .{
        .type = .project,
        .area = area,
        .status = if (include_completed) null else .incomplete,
        .include_repeating = true,
    });
    if (projects.len == 0) {
        try out.writeAll("No projects found");
        return .ok;
    }
    for (projects, 0..) |p, i| {
        if (i > 0) try out.writeAll(format.separator);
        try format.project(out, arena, db, p, include_items);
    }
    return .ok;
}

fn getAreas(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const include_items = try args.boolean("include_items") orelse false;
    const db = try ctx.database(out);
    const areas = try db.areas(arena, null);
    if (areas.len == 0) {
        try out.writeAll("No areas found");
        return .ok;
    }
    for (areas, 0..) |a, i| {
        if (i > 0) try out.writeAll(format.separator);
        try format.area(out, arena, db, a, include_items);
    }
    return .ok;
}

// ---------------------------------------------------------------------------
// Tags and search

fn getTags(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const include_items = try args.boolean("include_items") orelse false;
    const db = try ctx.database(out);
    const tags = try db.tags(arena);
    if (tags.len == 0) {
        try out.writeAll("No tags found");
        return .ok;
    }
    for (tags, 0..) |t, i| {
        if (i > 0) try out.writeAll(format.separator);
        try format.tag(out, arena, db, t, include_items);
    }
    return .ok;
}

fn getTaggedItems(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const tag = try args.requiredString("tag");
    const db = try ctx.database(out);
    const items = try db.tasks(arena, .{ .type = .todo, .tag = tag, .include_repeating = true });
    try db.loadChecklists(arena, items);
    return writeTasks(out, items, try arena.print("No items found with tag '{s}'", .{tag}));
}

fn searchTodos(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const query = try args.requiredString("query");
    const db = try ctx.database(out);
    const items = try db.tasks(arena, .{ .search = query, .include_repeating = true });
    try db.loadChecklists(arena, items);
    return writeTasks(out, items, try arena.print("No to-dos found matching '{s}'", .{query}));
}

fn searchItems(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const query = try args.requiredString("query");
    const db = try ctx.database(out);
    const items = try db.tasks(arena, .{ .search = query, .include_repeating = true });
    try db.loadChecklists(arena, items);
    return writeTasks(out, items, try arena.print("No items found matching '{s}'", .{query}));
}

fn searchAdvanced(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    var query: things.TaskQuery = .{ .type = .todo, .include_repeating = true };
    if (try args.string("status")) |s| {
        query.status = std.meta.stringToEnum(things.Status, s) orelse
            return args.fail("'status' must be incomplete, completed or canceled", .{});
    }
    if (try args.string("type")) |t| {
        query.type = things.TaskType.parse(t) orelse return args.fail("'type' must be to-do, project or heading", .{});
    }
    query.start_date = try args.dateFilter("start_date");
    query.deadline = try args.dateFilter("deadline");
    query.tag = try args.string("tag");
    query.area = try args.string("area");
    query.project = try args.string("project_uuid");
    try validateProject(ctx, arena, out, query.project);

    const db = try ctx.database(out);
    const items = try db.tasks(arena, query);
    try db.loadChecklists(arena, items);
    return writeTasks(out, items, "No items found matching your search criteria");
}

fn getRecent(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const period = try args.requiredString("period");
    const days = try args.periodDays("period", period);
    const db = try ctx.database(out);
    const recent = try db.tasks(arena, .{ .created_since = try daysModifier(arena, days), .include_repeating = true, .order = .created_desc });
    var items: std.ArrayList(things.Task) = .empty;
    for (recent) |t| if (t.type != .heading) try items.append(arena, t);
    try db.loadChecklists(arena, items.items);
    return writeTasks(out, items.items, try arena.print("No items found in the last {s}", .{period}));
}

fn showItem(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const id = try args.requiredString("id");
    const query = try args.string("query");
    const filter_tags = try args.stringList("filter_tags") orelse &.{};
    const db = try ctx.database(out);

    const lists = [_]struct { []const u8, *const fn (things.Db, Allocator) anyerror![]things.Task, []const u8 }{
        .{ "inbox", things.Db.inbox, "No items found in Inbox" },
        .{ "today", things.Db.today, "No items due today" },
        .{ "upcoming", things.Db.upcoming, "No upcoming items" },
        .{ "anytime", things.Db.anytime, "No items in Anytime list" },
        .{ "someday", things.Db.someday, "No items in Someday list" },
        .{ "trash", things.Db.trash, "No items in trash" },
    };
    for (lists) |entry| {
        if (!std.ascii.eqlIgnoreCase(id, entry[0])) continue;
        const items = try entry[1](db, arena);
        return writeTasks(out, try filterItems(arena, items, query, filter_tags), entry[2]);
    }
    if (std.ascii.eqlIgnoreCase(id, "logbook")) return getLogbook(ctx, arena, args, out);

    if (try db.task(arena, id)) |t| {
        switch (t.type) {
            .project => {
                try format.project(out, arena, db, t, false);
                const headings = try db.tasks(arena, .{ .type = .heading, .project = t.uuid });
                const todos = try db.tasks(arena, .{ .type = .todo, .project = t.uuid, .include_repeating = true });
                try format.projectItems(out, headings, todos);
            },
            .todo, .heading => try format.todo(out, t),
        }
        return .ok;
    }
    const areas = try db.areas(arena, id);
    if (areas.len > 0) {
        try format.area(out, arena, db, areas[0], true);
        return .ok;
    }
    for (try db.tags(arena)) |t| {
        if (std.mem.eql(u8, t.uuid, id)) {
            try format.tag(out, arena, db, t, true);
            return .ok;
        }
    }
    try out.print("No item found with ID: {s}", .{id});
    return .ok;
}

/// Keeps items whose title or notes contain `query` (case-insensitive) and
/// that carry every tag in `tags`.
fn filterItems(arena: Allocator, items: []things.Task, query: ?[]const u8, tags: []const []const u8) ![]things.Task {
    if (query == null and tags.len == 0) return items;
    var kept: std.ArrayList(things.Task) = .empty;
    outer: for (items) |item| {
        if (query) |q| {
            const in_title = std.ascii.findIgnoreCase(item.title, q) != null;
            const in_notes = if (item.notes) |n| std.ascii.findIgnoreCase(n, q) != null else false;
            if (!in_title and !in_notes) continue;
        }
        for (tags) |wanted| {
            for (item.tags) |have| {
                if (std.mem.eql(u8, have, wanted)) break;
            } else continue :outer;
        }
        try kept.append(arena, item);
    }
    return kept.items;
}

// ---------------------------------------------------------------------------
// Modifications (AppleScript)

fn requireThings(ctx: *Context, arena: Allocator, out: *Writer) !void {
    if (!applescript.thingsRunning(ctx.io, ctx.gpa, arena)) {
        try out.writeAll("Error: Things app is not running. Open Things 3 and try again.");
        return error.Reported;
    }
}

fn reportFailure(out: *Writer, outcome: applescript.Outcome) !Result {
    try out.writeAll(outcome.err);
    return .failed;
}

/// "Project: X", "Area: Y" or "List: Z" for a freshly created item.
fn location(ctx: *Context, arena: Allocator, out: *Writer, id: []const u8) ![]const u8 {
    const db = try ctx.database(out);
    const t = try db.task(arena, id) orelse return "Unknown";
    if (t.project_title) |p| return arena.print("Project: {s}", .{p});
    if (t.area_title) |a| return arena.print("Area: {s}", .{a});
    if (t.start) |s| return arena.print("List: {s}", .{s.label()});
    return "Unknown";
}

fn addTodo(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    try args.refuseRepeat();
    const title = try args.requiredString("title");
    const evening = isEvening(try args.string("when"));
    const reminder = try reminderTime(args);
    const checklist = try args.stringList("checklist_items") orelse &.{};
    const heading = try args.string("heading");
    if (evening or reminder != null or checklist.len > 0 or heading != null) {
        return addTodoViaUrl(ctx, arena, args, out, .{
            .title = title,
            .evening = evening,
            .reminder = reminder,
            .checklist = checklist,
            .heading = heading,
        });
    }
    const list: ?applescript.Destination = if (try args.string("list_id")) |id|
        .{ .id = id }
    else if (try args.string("list_title")) |t|
        .{ .title = t }
    else
        null;
    const todo: applescript.NewTodo = .{
        .title = title,
        .notes = try args.string("notes"),
        .when = try args.when("when", true),
        .deadline = try args.date("deadline"),
        .tags = try args.stringList("tags") orelse &.{},
        .list = list,
    };

    try requireThings(ctx, arena, out);
    const outcome = try applescript.addTodo(ctx.io, ctx.gpa, arena, todo);
    const id = switch (outcome) {
        .ok => |id| id,
        .err => return reportFailure(out, outcome),
    };
    const where = location(ctx, arena, out, id) catch "Unknown";
    try out.print("✅ Successfully created to-do: {s} (ID: {s}) in {s}", .{ title, id, where });
    return .ok;
}

fn addProject(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    try args.refuseRepeat();
    const title = try args.requiredString("title");
    const headings = try headingsArg(args);
    if (headings.len > 0 or isEvening(try args.string("when"))) {
        return addProjectViaUrl(ctx, arena, args, out, title, headings);
    }
    const area: ?applescript.Destination = if (try args.string("area_id")) |id|
        .{ .id = id }
    else if (try args.string("area_title")) |t|
        .{ .title = t }
    else
        null;
    const project: applescript.NewProject = .{
        .title = title,
        .notes = try args.string("notes"),
        .when = try args.when("when", true),
        .deadline = try args.date("deadline"),
        .tags = try args.stringList("tags") orelse &.{},
        .area = area,
        .todos = try args.stringList("todos") orelse &.{},
    };

    try requireThings(ctx, arena, out);
    const outcome = try applescript.addProject(ctx.io, ctx.gpa, arena, project);
    const id = switch (outcome) {
        .ok => |id| id,
        .err => return reportFailure(out, outcome),
    };
    const where = blk: {
        const db = ctx.database(out) catch break :blk "Unknown";
        const p = (db.task(arena, id) catch null) orelse break :blk "Unknown";
        break :blk if (p.area_title) |a| try arena.print("Area: {s}", .{a}) else "List: Anytime";
    };
    try out.print("✅ Successfully created project: {s} (ID: {s}) in {s}", .{ title, id, where });
    return .ok;
}

/// `when` for the update tools: `null` moves the item to Anytime, which
/// clears its start date.
fn updateWhen(args: *Args, comptime evening_ok: bool) !?applescript.When {
    if (args.isNull("when")) return .anytime;
    return args.when("when", evening_ok);
}

fn updateTodo(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    try args.refuseRepeat();
    const id = try args.requiredString("id");
    const evening = isEvening(try args.string("when"));
    const reminder = try reminderTime(args);
    const checklist = try args.stringList("checklist_items");
    const append_checklist = try args.stringList("append_checklist_items") orelse &.{};
    const heading = try args.string("heading");
    const via_url = evening or reminder != null or checklist != null or append_checklist.len > 0 or heading != null;

    const update: applescript.TodoUpdate = .{
        .id = id,
        .title = try args.string("title"),
        .notes = try args.string("notes"),
        // The URL update sets `when` itself when it carries a reminder or
        // evening; `heading` also moves the to-do.
        .when = if (evening or reminder != null) null else try updateWhen(args, true),
        .deadline = try args.date("deadline"),
        .tags = try args.stringList("tags"),
        .completed = try args.boolean("completed"),
        .canceled = try args.boolean("canceled"),
        .list_id = if (heading != null) null else try args.string("list_id"),
        .list_name = if (heading != null) null else try args.string("list_name"),
        .clear_notes = args.isNull("notes"),
        .clear_deadline = args.isNull("deadline"),
    };

    try requireThings(ctx, arena, out);
    if (via_url) {
        try updateTodoViaUrl(ctx, arena, args, out, .{
            .id = id,
            .evening = evening,
            .when = if (evening) null else try updateWhen(args, true),
            .reminder = reminder,
            .checklist = checklist,
            .append_checklist = append_checklist,
            .heading = heading,
        });
    }
    if (!via_url or update.hasChanges()) {
        const outcome = try applescript.updateTodo(ctx.io, ctx.gpa, arena, update);
        if (outcome == .err) {
            if (via_url) try out.writeAll("The checklist, heading or reminder change was applied, but the rest failed: ");
            return reportFailure(out, outcome);
        }
    }
    try out.print("✅ Successfully updated to-do with ID: {s}", .{id});
    return .ok;
}

fn updateProject(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    try args.refuseRepeat();
    const list: ?applescript.ProjectList = if (try args.string("list_name")) |name| blk: {
        if (std.ascii.eqlIgnoreCase(name, "inbox") or std.ascii.eqlIgnoreCase(name, "logbook")) {
            return args.fail("Projects cannot be moved to Inbox or Logbook. To move to Logbook, mark the project as completed instead.", .{});
        }
        break :blk applescript.ProjectList.parse(name) orelse
            return args.fail("Invalid list name: {s}. Must be one of: Today, Anytime, Someday, Trash", .{name});
    } else null;
    const area: ?applescript.Destination = if (try args.string("area_id")) |id|
        .{ .id = id }
    else if (try args.string("area_title")) |t|
        .{ .title = t }
    else
        null;
    const update: applescript.ProjectUpdate = .{
        .id = try args.requiredString("id"),
        .title = try args.string("title"),
        .notes = try args.string("notes"),
        .when = try updateWhen(args, false),
        .deadline = try args.date("deadline"),
        .tags = try args.stringList("tags"),
        .completed = try args.boolean("completed"),
        .canceled = try args.boolean("canceled"),
        .list = list,
        .area = area,
        .clear_notes = args.isNull("notes"),
        .clear_deadline = args.isNull("deadline"),
    };

    try requireThings(ctx, arena, out);
    const outcome = try applescript.updateProject(ctx.io, ctx.gpa, arena, update);
    if (outcome == .err) return reportFailure(out, outcome);
    try out.print("✅ Successfully updated project with ID: {s}", .{update.id});
    return .ok;
}

// ---------------------------------------------------------------------------
// Logbook search

fn searchLogbook(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const limit = try args.int("limit", 100);
    if (limit < 1 or limit > 1000) return args.fail("'limit' must be between 1 and 1000", .{});
    const query: things.TaskQuery = .{
        .status = null,
        .logged = true,
        .search = try args.string("query"),
        .stopped_from = try args.date("from_date"),
        .stopped_to = try args.date("to_date"),
        .order = .stop_date_desc,
        .limit = @intCast(limit),
    };
    const db = try ctx.database(out);
    const items = try db.tasks(arena, query);
    try db.loadChecklists(arena, items);
    return writeTasks(out, items, "No logbook items match");
}

// ---------------------------------------------------------------------------
// Batch operations (AppleScript)

/// Resolves IDs to batch targets. Unknown IDs and kinds `allowed` rejects
/// are recorded in `failures` instead.
fn resolveTargets(
    ctx: *Context,
    arena: Allocator,
    out: *Writer,
    ids: []const []const u8,
    allow_projects: bool,
    failures: *std.ArrayList(Failure),
) ![]applescript.BatchTarget {
    const db = try ctx.database(out);
    var targets: std.ArrayList(applescript.BatchTarget) = .empty;
    for (ids) |id| {
        const t = try db.task(arena, id) orelse {
            try failures.append(arena, .{ .id = id, .reason = "no to-do or project with this ID" });
            continue;
        };
        // Completing, trashing or moving a template affects every future
        // occurrence, so batches leave them alone.
        if (t.repeating) {
            try failures.append(arena, .{ .id = id, .reason = "is a repeating to-do or project; change it in Things" });
            continue;
        }
        const kind: applescript.ItemKind = switch (t.type) {
            .todo => .todo,
            .project => if (allow_projects) .project else {
                try failures.append(arena, .{ .id = id, .reason = "is a project; this tool only takes to-dos" });
                continue;
            },
            .heading => {
                try failures.append(arena, .{ .id = id, .reason = "is a heading, which AppleScript cannot change" });
                continue;
            },
        };
        try targets.append(arena, .{ .id = t.uuid, .kind = kind, .tags = t.tags });
    }
    return targets.items;
}

const Failure = struct { id: []const u8, reason: []const u8 };

fn requiredIds(args: *Args, name: []const u8) ![]const []const u8 {
    const ids = try args.stringList(name) orelse return args.fail("'{s}' is required", .{name});
    if (ids.len == 0) return args.fail("'{s}' must not be empty", .{name});
    return ids;
}

/// Runs `action` over `targets` and reports e.g. "✅ Completed 3 items",
/// listing any per-item failures. Any failure marks the result as an error.
fn runBatch(
    ctx: *Context,
    arena: Allocator,
    out: *Writer,
    targets: []const applescript.BatchTarget,
    action: applescript.BatchAction,
    failures: *std.ArrayList(Failure),
    verb: []const u8,
) !Result {
    var done: usize = 0;
    if (targets.len > 0) {
        try requireThings(ctx, arena, out);
        switch (try applescript.batch(ctx.io, ctx.gpa, arena, targets, action)) {
            .err => |msg| {
                try out.writeAll(msg);
                return .failed;
            },
            .results => |results| for (targets, results) |target, result| {
                if (result) |reason| {
                    try failures.append(arena, .{ .id = target.id, .reason = reason });
                } else done += 1;
            },
        }
    }
    const total = done + failures.items.len;
    if (failures.items.len == 0) {
        try out.print("✅ {s} {d} item{s}", .{ verb, done, if (done == 1) "" else "s" });
        return .ok;
    }
    try out.print("{s} {d} of {d} items. Failed:", .{ verb, done, total });
    for (failures.items) |f| try out.print("\n- {s}: {s}", .{ f.id, f.reason });
    return .failed;
}

fn statusBatch(ctx: *Context, arena: Allocator, args: *Args, out: *Writer, action: applescript.BatchAction, verb: []const u8) !Result {
    const ids = try requiredIds(args, "ids");
    var failures: std.ArrayList(Failure) = .empty;
    const targets = try resolveTargets(ctx, arena, out, ids, true, &failures);
    return runBatch(ctx, arena, out, targets, action, &failures, verb);
}

fn completeItems(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    return statusBatch(ctx, arena, args, out, .complete, "Completed");
}

fn uncompleteItems(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    return statusBatch(ctx, arena, args, out, .uncomplete, "Reopened");
}

fn deleteItems(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    return statusBatch(ctx, arena, args, out, .trash, "Trashed");
}

fn moveTodos(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const ids = try requiredIds(args, "ids");
    const dest: applescript.TodoDestination = if (try args.string("list_id")) |id|
        .{ .id = id }
    else if (try args.string("list_name")) |name|
        .{ .list_name = name }
    else
        return args.fail("Provide 'list_id' or 'list_name'", .{});
    var failures: std.ArrayList(Failure) = .empty;
    const targets = try resolveTargets(ctx, arena, out, ids, false, &failures);
    return runBatch(ctx, arena, out, targets, .{ .move = dest }, &failures, "Moved");
}

const TagChange = enum { add, remove };

fn changeTags(ctx: *Context, arena: Allocator, args: *Args, out: *Writer, change: TagChange) !Result {
    const ids = try requiredIds(args, "item_ids");
    const tags = try args.stringList("tags") orelse return args.fail("'tags' is required", .{});
    if (tags.len == 0) return args.fail("'tags' must not be empty", .{});

    try requireKnownTags(args, try ctx.database(out), arena, tags);

    var failures: std.ArrayList(Failure) = .empty;
    const targets = try resolveTargets(ctx, arena, out, ids, true, &failures);
    for (targets) |*target| target.tags = try applyTagChange(arena, target.tags, tags, change);
    return runBatch(ctx, arena, out, targets, .set_tags, &failures, "Updated tags on");
}

/// The item's tag list after adding or removing `tags`, keeping order.
fn applyTagChange(arena: Allocator, current: []const []const u8, tags: []const []const u8, change: TagChange) ![]const []const u8 {
    var result: std.ArrayList([]const u8) = .empty;
    for (current) |tag| {
        if (change == .remove and contains(tags, tag)) continue;
        try result.append(arena, tag);
    }
    if (change == .add) {
        for (tags) |tag| if (!contains(result.items, tag)) try result.append(arena, tag);
    }
    return result.items;
}

fn contains(haystack: []const []const u8, needle: []const u8) bool {
    for (haystack) |item| if (std.mem.eql(u8, item, needle)) return true;
    return false;
}

fn addTags(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    return changeTags(ctx, arena, args, out, .add);
}

fn removeTags(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    return changeTags(ctx, arena, args, out, .remove);
}

// ---------------------------------------------------------------------------
// Areas and tags (AppleScript)

fn createArea(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const title = try args.requiredString("title");
    const db = try ctx.database(out);
    for (try db.areas(arena, null)) |a| {
        if (std.mem.eql(u8, a.title, title)) return args.fail("Area '{s}' already exists (ID: {s})", .{ title, a.uuid });
    }
    try requireThings(ctx, arena, out);
    const outcome = try applescript.createArea(ctx.io, ctx.gpa, arena, title);
    const id = switch (outcome) {
        .ok => |id| id,
        .err => return reportFailure(out, outcome),
    };
    try out.print("✅ Created area: {s} (ID: {s})", .{ title, id });
    return .ok;
}

fn deleteAreas(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const ids = try requiredIds(args, "ids");
    const force = try args.boolean("force") orelse false;
    const db = try ctx.database(out);
    var failures: std.ArrayList(Failure) = .empty;
    var targets: std.ArrayList(applescript.BatchTarget) = .empty;
    for (ids) |id| {
        if ((try db.areas(arena, id)).len == 0) {
            try failures.append(arena, .{ .id = id, .reason = "no area with this ID" });
            continue;
        }
        const count = try db.areaItemCount(id);
        if (count > 0 and !force) {
            try failures.append(arena, .{ .id = id, .reason = try arena.print(
                "contains {d} item{s} (to-dos or projects); pass force: true to delete it anyway and move {s} to the Trash",
                .{ count, if (count == 1) "" else "s", if (count == 1) "it" else "them" },
            ) });
            continue;
        }
        try targets.append(arena, .{ .id = id, .kind = .area });
    }
    return runBatch(ctx, arena, out, targets.items, .delete, &failures, "Deleted");
}

fn createTag(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const title = try args.requiredString("title");
    const parent_id = try args.string("parent_id");
    const parent_title = try args.string("parent_title");
    const db = try ctx.database(out);
    const tags = try db.tags(arena);

    for (tags) |t| {
        if (std.mem.eql(u8, t.title, title)) return args.fail("Tag '{s}' already exists (ID: {s})", .{ title, t.uuid });
    }
    const parent: ?things.Tag = if (parent_id orelse parent_title) |wanted| blk: {
        for (tags) |t| {
            const key = if (parent_id != null) t.uuid else t.title;
            if (std.mem.eql(u8, key, wanted)) break :blk t;
        }
        return args.fail("No parent tag '{s}'. Use get_tags to list them.", .{wanted});
    } else null;

    try requireThings(ctx, arena, out);
    const outcome = try applescript.createTag(ctx.io, ctx.gpa, arena, title, if (parent) |p| p.uuid else null);
    const id = switch (outcome) {
        .ok => |id| id,
        .err => return reportFailure(out, outcome),
    };
    if (parent) |p| {
        try out.print("✅ Created tag: {s} (ID: {s}) under {s}", .{ title, id, p.title });
    } else {
        try out.print("✅ Created tag: {s} (ID: {s})", .{ title, id });
    }
    return .ok;
}

fn deleteTags(ctx: *Context, arena: Allocator, args: *Args, out: *Writer) !Result {
    const names = try requiredIds(args, "names");
    const force = try args.boolean("force") orelse false;
    const db = try ctx.database(out);
    const tags = try db.tags(arena);
    var failures: std.ArrayList(Failure) = .empty;
    var targets: std.ArrayList(applescript.BatchTarget) = .empty;
    for (names) |name| {
        const tag = for (tags) |t| {
            if (std.mem.eql(u8, t.title, name)) break t;
        } else {
            try failures.append(arena, .{ .id = name, .reason = "no tag with this name" });
            continue;
        };
        var children: std.ArrayList([]const u8) = .empty;
        for (tags) |t| if (t.parent_title) |p| if (std.mem.eql(u8, p, name)) try children.append(arena, t.title);
        if (children.items.len > 0 and !force) {
            try failures.append(arena, .{ .id = name, .reason = try arena.print(
                "has child tags that would be deleted too ({s}); pass force: true to delete them all",
                .{try std.mem.join(arena, ", ", children.items)},
            ) });
            continue;
        }
        try targets.append(arena, .{ .id = tag.uuid, .kind = .tag });
    }
    return runBatch(ctx, arena, out, targets.items, .delete, &failures, "Deleted");
}

// ---------------------------------------------------------------------------
// URL-scheme writes: checklists, headings, reminders and This Evening.
// See docs/adr/0001-things-url-scheme-for-features-applescript-lacks.md.

const poll_interval_ms = 100;
const poll_timeout_ms = 5000;

fn isEvening(when: ?[]const u8) bool {
    return if (when) |w| std.ascii.eqlIgnoreCase(w, "evening") else false;
}

fn reminderTime(args: *Args) !?[]const u8 {
    const t = try args.string("reminder_time") orelse return null;
    if (!url_scheme.isTime(t)) return args.fail("'reminder_time' must be HH:MM (24-hour), got '{s}'", .{t});
    return t;
}

/// The URL-scheme `when` value: a day keyword or date, plus "@HH:MM" for a
/// reminder. `fallback_day` is used when a reminder comes without `when`.
fn urlWhen(arena: Allocator, args: *Args, evening: bool, when: ?applescript.When, reminder: ?[]const u8, fallback_day: ?[]const u8) !?[]const u8 {
    var buf: [10]u8 = undefined;
    const day: ?[]const u8 = if (evening) "evening" else if (when) |w| switch (w) {
        .today => "today",
        .tomorrow => "tomorrow",
        .anytime => "anytime",
        .someday => "someday",
        .date => |d| try arena.dupe(u8, d.iso(&buf)),
    } else null;
    const time = reminder orelse return day;
    const reminder_day = day orelse fallback_day orelse
        return args.fail("'reminder_time' needs a day: also pass 'when' (today, tomorrow, evening or YYYY-MM-DD)", .{});
    if (std.mem.eql(u8, reminder_day, "anytime") or std.mem.eql(u8, reminder_day, "someday")) {
        return args.fail("'reminder_time' needs a day, not '{s}'", .{reminder_day});
    }
    return try arena.print("{s}@{s}", .{ reminder_day, time });
}

/// Fails unless every tag exists, so a misspelled tag is reported instead
/// of applied.
fn requireKnownTags(args: *Args, db: things.Db, arena: Allocator, tags: []const []const u8) !void {
    const known = try db.tags(arena);
    for (tags) |wanted| {
        for (known) |k| {
            if (std.mem.eql(u8, k.title, wanted)) break;
        } else return args.fail("Unknown tag '{s}'. Use get_tags to list existing tags.", .{wanted});
    }
}

/// Resolves `list_id` / `list_title` to an existing project or area.
fn resolveList(args: *Args, db: things.Db, arena: Allocator) !?things.Db.Container {
    if (try args.string("list_id")) |id| {
        if (try db.task(arena, id)) |t| if (t.type == .project) return .{ .uuid = t.uuid, .kind = .project };
        if ((try db.areas(arena, id)).len > 0) return .{ .uuid = id, .kind = .area };
        return args.fail("No project or area with ID '{s}'", .{id});
    }
    if (try args.string("list_title")) |title| {
        return try db.containerByTitle(arena, title) orelse
            args.fail("No project or area titled '{s}'. Use get_projects or get_areas.", .{title});
    }
    return null;
}

/// Whether `name` is one of Things' own lists, which AppleScript tries
/// before a project or area of that name.
fn isBuiltinList(name: []const u8) bool {
    for ([_][]const u8{ "Inbox", "Today", "Anytime", "Upcoming", "Someday", "Logbook", "Trash" }) |list| {
        if (std.ascii.eqlIgnoreCase(name, list)) return true;
    }
    return false;
}

fn resolveHeading(args: *Args, db: things.Db, arena: Allocator, project: ?things.Db.Container, heading: []const u8) ![]const u8 {
    const p = project orelse return args.fail("'heading' needs a project: pass list_id or list_title", .{});
    if (p.kind != .project) return args.fail("'heading' needs a project, but the destination is an area", .{});
    return try db.headingId(arena, p.uuid, heading) orelse
        args.fail("No heading '{s}' in that project", .{heading});
}

fn checkChecklist(args: *Args, name: []const u8, items: []const []const u8) !void {
    if (items.len > 100) return args.fail("'{s}' can have at most 100 items", .{name});
}

fn openThingsUrl(ctx: *Context, arena: Allocator, out: *Writer, url: []const u8) !void {
    if (try url_scheme.open(ctx.io, ctx.gpa, arena, url)) |msg| {
        try out.writeAll(msg);
        return error.Reported;
    }
}

/// Waits for Things to create the item, returning its ID.
fn pollCreated(ctx: *Context, db: things.Db, arena: Allocator, title: []const u8, task_type: things.TaskType, since: i64) !?[]const u8 {
    var waited: u32 = 0;
    while (waited < poll_timeout_ms) : (waited += poll_interval_ms) {
        if (try db.findCreated(arena, title, task_type, since)) |id| return id;
        try ctx.io.sleep(.fromMilliseconds(poll_interval_ms), .awake);
    }
    return null;
}

/// Waits for the item's fingerprint to move away from `before`.
fn pollChanged(ctx: *Context, db: things.Db, arena: Allocator, uuid: []const u8, before: []const u8) !bool {
    var waited: u32 = 0;
    while (waited < poll_timeout_ms) : (waited += poll_interval_ms) {
        const now = try db.fingerprint(arena, uuid) orelse return false;
        if (!std.mem.eql(u8, now, before)) return true;
        try ctx.io.sleep(.fromMilliseconds(poll_interval_ms), .awake);
    }
    return false;
}

const UrlTodo = struct {
    title: []const u8,
    evening: bool,
    reminder: ?[]const u8,
    checklist: []const []const u8,
    heading: ?[]const u8,
};

fn addTodoViaUrl(ctx: *Context, arena: Allocator, args: *Args, out: *Writer, t: UrlTodo) !Result {
    try checkChecklist(args, "checklist_items", t.checklist);
    const db = try ctx.database(out);
    const tags = try args.stringList("tags") orelse &.{};
    try requireKnownTags(args, db, arena, tags);
    const list = try resolveList(args, db, arena);
    const heading_id = if (t.heading) |h| try resolveHeading(args, db, arena, list, h) else null;
    const when = try urlWhen(arena, args, t.evening, if (t.evening) null else try args.when("when", true), t.reminder, null);
    const deadline = try args.date("deadline");

    var url: url_scheme.Url = try .init(arena, "add");
    try url.param("title", t.title);
    if (try args.string("notes")) |v| try url.param("notes", v);
    if (when) |v| try url.param("when", v);
    if (deadline) |d| {
        var buf: [10]u8 = undefined;
        try url.param("deadline", d.iso(&buf));
    }
    if (tags.len > 0) try url.listParam("tags", tags, ",");
    if (t.checklist.len > 0) try url.listParam("checklist-items", t.checklist, "\n");
    if (list) |l| try url.param("list-id", l.uuid);
    if (heading_id) |h| try url.param("heading-id", h);

    const since = try db.nowUnix() - 1;
    try openThingsUrl(ctx, arena, out, url.written());
    const id = try pollCreated(ctx, db, arena, t.title, .todo, since) orelse {
        try out.writeAll("Error: Things didn't create the to-do within 5 seconds. Check that Things is installed and can open things:/// links.");
        return .failed;
    };
    const where = location(ctx, arena, out, id) catch "Unknown";
    try out.print("✅ Successfully created to-do: {s} (ID: {s}) in {s}", .{ t.title, id, where });
    return .ok;
}

/// Parses `headings`: an array of heading titles and/or
/// `{"title": …, "todos": [...]}` objects (or that array JSON-encoded).
fn headingsArg(args: *Args) ![]const url_scheme.Heading {
    var v = args.get("headings") orelse return &.{};
    if (v == .string) {
        v = json.parseFromSliceLeaky(json.Value, args.arena, v.string, .{}) catch
            return args.fail("'headings' must be an array", .{});
    }
    const items = switch (v) {
        .array => |a| a.items,
        else => return args.fail("'headings' must be an array", .{}),
    };
    const bad = "each entry in 'headings' must be a title or {{\"title\": ..., \"todos\": [...]}}";
    const headings = try args.arena.alloc(url_scheme.Heading, items.len);
    for (items, headings) |item, *heading| {
        heading.* = switch (item) {
            .string => |title| .{ .title = title },
            .object => |o| blk: {
                const title = switch (o.get("title") orelse .null) {
                    .string => |s| s,
                    else => return args.fail(bad, .{}),
                };
                var sub: Args = .{ .arena = args.arena, .map = o };
                const todos = sub.stringList("todos") catch return args.fail(bad, .{});
                break :blk .{ .title = title, .todos = todos orelse &.{} };
            },
            else => return args.fail(bad, .{}),
        };
    }
    return headings;
}

fn addProjectViaUrl(ctx: *Context, arena: Allocator, args: *Args, out: *Writer, title: []const u8, headings: []const url_scheme.Heading) !Result {
    const db = try ctx.database(out);
    const tags = try args.stringList("tags") orelse &.{};
    try requireKnownTags(args, db, arena, tags);
    const area_id: ?[]const u8 = if (try args.string("area_id")) |id| blk: {
        if ((try db.areas(arena, id)).len == 0) return args.fail("No area with ID '{s}'", .{id});
        break :blk id;
    } else if (try args.string("area_title")) |t| blk: {
        for (try db.areas(arena, null)) |a| if (std.mem.eql(u8, a.title, t)) break :blk a.uuid;
        return args.fail("No area titled '{s}'. Use get_areas to list them.", .{t});
    } else null;
    const evening = isEvening(try args.string("when"));
    var deadline_buf: [10]u8 = undefined;

    const url = try url_scheme.projectJsonUrl(arena, .{
        .title = title,
        .notes = try args.string("notes"),
        .when = try urlWhen(arena, args, evening, if (evening) null else try args.when("when", true), null, null),
        .deadline = if (try args.date("deadline")) |d| d.iso(&deadline_buf) else null,
        .tags = tags,
        .area_id = area_id,
        .todos = try args.stringList("todos") orelse &.{},
        .headings = headings,
    });

    const since = try db.nowUnix() - 1;
    try openThingsUrl(ctx, arena, out, url);
    const id = try pollCreated(ctx, db, arena, title, .project, since) orelse {
        try out.writeAll("Error: Things didn't create the project within 5 seconds. Check that Things is installed and can open things:/// links.");
        return .failed;
    };
    const p = try db.task(arena, id);
    const where = if (p != null and p.?.area_title != null) try arena.print("Area: {s}", .{p.?.area_title.?}) else "List: Anytime";
    try out.print("✅ Successfully created project: {s} (ID: {s}) in {s}", .{ title, id, where });
    return .ok;
}

const UrlTodoUpdate = struct {
    id: []const u8,
    evening: bool,
    when: ?applescript.When,
    reminder: ?[]const u8,
    /// Replaces the checklist; an empty slice clears it.
    checklist: ?[]const []const u8,
    append_checklist: []const []const u8,
    heading: ?[]const u8,
};

/// Applies the URL-scheme part of `update_todo` and confirms it in the
/// database. Reports and returns `error.Reported` on failure.
fn updateTodoViaUrl(ctx: *Context, arena: Allocator, args: *Args, out: *Writer, u: UrlTodoUpdate) !void {
    if (u.checklist) |c| try checkChecklist(args, "checklist_items", c);
    try checkChecklist(args, "append_checklist_items", u.append_checklist);
    const db = try ctx.database(out);
    const todo = try db.task(arena, u.id) orelse return args.fail("No to-do with ID '{s}'", .{u.id});
    if (todo.type != .todo) return args.fail("'{s}' is not a to-do", .{u.id});
    if (todo.repeating and (u.evening or u.when != null or u.reminder != null)) {
        return args.fail("'{s}' is a repeating to-do, and Things does not allow changing 'when' or the reminder of one. Change its schedule in Things.", .{u.id});
    }

    var heading_id: ?[]const u8 = null;
    var project: ?things.Db.Container = try resolveList(args, db, arena);
    if (u.heading) |h| {
        // The AppleScript step skips the move when a heading is given, so
        // `list_name` has to be resolved here.
        if (project == null) if (try args.string("list_name")) |name| {
            if (isBuiltinList(name)) return args.fail("'heading' needs a project, but '{s}' is a built-in list", .{name});
            project = try db.containerByTitle(arena, name) orelse
                return args.fail("No project or area titled '{s}'. Use get_projects or get_areas.", .{name});
        };
        if (project == null) if (todo.project_uuid) |p| {
            project = .{ .uuid = p, .kind = .project };
        };
        heading_id = try resolveHeading(args, db, arena, project, h);
    }
    const when = try urlWhen(arena, args, u.evening, u.when, u.reminder, todo.start_date);

    const token = try db.authToken(arena) orelse {
        try out.writeAll("Error: Things has no URL authorization token. In Things, open Settings → General → Enable Things URLs, then try again.");
        return error.Reported;
    };
    var url: url_scheme.Url = try .init(arena, "update");
    try url.param("auth-token", token);
    try url.param("id", u.id);
    if (when) |v| try url.param("when", v);
    if (u.checklist) |c| try url.listParam("checklist-items", c, "\n");
    if (u.append_checklist.len > 0) try url.listParam("append-checklist-items", u.append_checklist, "\n");
    if (heading_id) |h| {
        try url.param("list-id", project.?.uuid);
        try url.param("heading-id", h);
    }

    const before = try db.fingerprint(arena, u.id) orelse "";
    try openThingsUrl(ctx, arena, out, url.written());
    if (!try pollChanged(ctx, db, arena, u.id, before)) {
        try out.writeAll("Error: Things didn't apply the checklist, heading or reminder change. Make sure Settings → General → Enable Things URLs is on in Things. (If the to-do already had exactly these values, nothing needed to change.)");
        return error.Reported;
    }
}

// ---------------------------------------------------------------------------
// Tool table

const no_args =
    \\{"type":"object","properties":{}}
;
const count_arg =
    \\{"type":"object","properties":{"count":{"type":"integer","description":"Number of random items to return. Defaults to 5.","default":5}}}
;
const include_items_arg =
    \\{"type":"object","properties":{"include_items":{"type":"boolean","default":false,"description":"
;
const ids_arg =
    \\{"type":"object","properties":{"ids":{"type":"array","items":{"type":"string"},"description":"IDs of the to-dos or projects to
;
const tags_description = "Always pass as an array of strings (e.g. [\\\"tag1\\\", \\\"tag2\\\"]).";
const clear_when = " null moves the item to Anytime, clearing its start date.";
const when_description = "When to schedule: today, tomorrow, evening (This Evening), anytime, someday, or a date in YYYY-MM-DD format.";
const update_when_description = when_description ++ clear_when;
const project_update_when_description = "When to schedule: today, tomorrow, anytime, someday, or a date in YYYY-MM-DD format." ++ clear_when;
const repeat_note = " Cannot set a repeat (e.g. yearly): tell the user to set it in Things with Items > Repeat.";
const url_note = " Uses the Things URL scheme.";

pub const all = [_]Tool{
    .{ .name = "get_inbox", .description = "Get incomplete to-dos from the Inbox.", .input_schema = no_args, .handler = getInbox },
    .{ .name = "get_today", .description = "Get the items Things shows in Today: those scheduled for today or earlier, and unscheduled items whose deadline is today or earlier.", .input_schema = no_args, .handler = getToday },
    .{ .name = "get_upcoming", .description = "Get all upcoming to-dos (those with a start date in the future).", .input_schema = no_args, .handler = getUpcoming },
    .{
        .name = "get_anytime",
        .description = "Get all items from the Anytime list, which can contain projects as well as to-dos. This can be a long list; get_todos with a project, or search_todos, is usually a better choice.",
        .input_schema = no_args,
        .handler = getAnytime,
    },
    .{ .name = "get_random_inbox", .description = "Get a random sample of to-dos from Inbox.", .input_schema = count_arg, .handler = getRandomInbox },
    .{
        .name = "get_random_anytime",
        .description = "Get a random sample of items from the Anytime list. The Anytime list can contain both to-dos and projects.",
        .input_schema = count_arg,
        .handler = getRandomAnytime,
    },
    .{ .name = "get_someday", .description = "Get items from the Someday list that have no start date. Items scheduled for a future date are returned by get_upcoming.", .input_schema = no_args, .handler = getSomeday },
    .{
        .name = "get_logbook",
        .description = "Get completed items from the Logbook, newest first; defaults to the last 7 days. Canceled items are not included; use search_logbook for those.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"period":{"type":"string","default":"7d","description":"Time period to look back (e.g., '3d', '1w', '2m', '1y'). Defaults to '7d'."},
        \\"limit":{"type":"integer","default":50,"description":"Maximum number of entries to return. Defaults to 50."}}}
        ,
        .handler = getLogbook,
    },
    .{ .name = "get_trash", .description = "Get the items in the Trash.", .input_schema = no_args, .handler = getTrash },
    .{
        .name = "get_todos",
        .description = "Get incomplete to-dos, optionally only those in one project (including the ones under its headings).",
        .input_schema =
        \\{"type":"object","properties":{"project_uuid":{"type":"string","description":"Optional UUID of a specific project to get to-dos from."}}}
        ,
        .handler = getTodos,
    },
    .{
        .name = "get_random_todos",
        .description = "Get a random sample of incomplete to-dos, optionally only from one project.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"project_uuid":{"type":"string","description":"Optional UUID of a specific project to draw to-dos from."},
        \\"count":{"type":"integer","default":5,"description":"Number of to-dos to return. Defaults to 5."}}}
        ,
        .handler = getRandomTodos,
    },
    .{
        .name = "get_projects",
        .description = "Get open projects, optionally only those in one area.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"include_items":{"type":"boolean","default":false,"description":"Also list the titles of the open to-dos in each project."},
        \\"include_completed":{"type":"boolean","default":false,"description":"Also list completed and canceled projects."},
        \\"area_id":{"type":"string","description":"Only projects in this area (takes priority over area_title)."},
        \\"area_title":{"type":"string","description":"Only projects in the area with this exact title."}}}
        ,
        .handler = getProjects,
    },
    .{
        .name = "get_areas",
        .description = "Get all areas from Things. Use these names when assigning a task or project to an area.",
        .input_schema = include_items_arg ++ "Also list the titles of the open projects and to-dos in each area.\"}}}",
        .handler = getAreas,
    },
    .{
        .name = "get_tags",
        .description = "Get all tags, with their keyboard shortcut and, for nested tags, their parent.",
        .input_schema = include_items_arg ++ "Also list the titles of the open to-dos carrying each tag.\"}}}",
        .handler = getTags,
    },
    .{
        .name = "get_tagged_items",
        .description = "Get incomplete to-dos that carry a specific tag.",
        .input_schema =
        \\{"type":"object","properties":{"tag":{"type":"string","description":"Exact title of the tag"}},"required":["tag"]}
        ,
        .handler = getTaggedItems,
    },
    .{
        .name = "search_todos",
        .description = "Search incomplete items by title, notes or area name. Matching ignores case for ASCII letters. Results can include projects and headings as well as to-dos.",
        .input_schema =
        \\{"type":"object","properties":{"query":{"type":"string","description":"Text to look for in titles, notes and area names"}},"required":["query"]}
        ,
        .handler = searchTodos,
    },
    .{
        .name = "search_advanced",
        .description = "Search items by status, type, start date, deadline, tag, area and project. All filters are optional and combined with AND. With type heading and project_uuid, lists the headings of that project.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"status":{"type":"string","enum":["incomplete","completed","canceled"],"description":"Filter by to-do status. Defaults to incomplete."},
        \\"start_date":{"type":"string","description":"Filter by start date: YYYY-MM-DD, optionally prefixed by <, <=, >, >= or =; or 'future' / 'past'."},
        \\"deadline":{"type":"string","description":"Filter by deadline: YYYY-MM-DD, optionally prefixed by <, <=, >, >= or =; or 'future' / 'past'."},
        \\"tag":{"type":"string","description":"Filter by exact tag title"},
        \\"area":{"type":"string","description":"Filter by area UUID"},
        \\"project_uuid":{"type":"string","description":"Filter by project UUID: items in that project, including to-dos under its headings."},
        \\"type":{"type":"string","enum":["to-do","project","heading"],"description":"Filter by item type. Defaults to to-do."}}}
        ,
        .handler = searchAdvanced,
    },
    .{
        .name = "add_todo",
        .description = "Create a new to-do in Things." ++ repeat_note,
        .input_schema =
        \\{"type":"object","properties":{
        \\"title":{"type":"string","description":"Title of the to-do"},
        \\"notes":{"type":"string","description":"Notes for the to-do"},
        \\"when":{"type":"string","description":"
        ++ when_description ++
            \\"},
            \\"deadline":{"type":"string","description":"Deadline for the to-do (YYYY-MM-DD)"},
            \\"tags":{"type":"array","items":{"type":"string"},"description":"Names of existing tags to apply to the to-do.
        ++ " " ++ tags_description ++
            \\"},
            \\"list_id":{"type":"string","description":"ID of project/area to add to (takes priority over list_title if both provided)"},
            \\"list_title":{"type":"string","description":"Title of project/area to add to (must exactly match an existing area or project title; look them up with get_areas or get_projects)."},
            \\"checklist_items":{"type":"array","items":{"type":"string"},"maxItems":100,"description":"Checklist item titles.
        ++ url_note ++
            \\"},
            \\"heading":{"type":"string","description":"Title of a heading in the destination project (list_id or list_title) to put the to-do under.
        ++ url_note ++
            \\"},
            \\"reminder_time":{"type":"string","description":"Reminder time HH:MM (24-hour) on the day given by 'when'.
        ++ url_note ++
            \\"}},
            \\"required":["title"]}
        ,
        .handler = addTodo,
    },
    .{
        .name = "add_project",
        .description = "Create a new project in Things." ++ repeat_note,
        .input_schema =
        \\{"type":"object","properties":{
        \\"title":{"type":"string","description":"Title of the project"},
        \\"notes":{"type":"string","description":"Notes for the project"},
        \\"when":{"type":"string","description":"
        ++ when_description ++
            \\"},
            \\"deadline":{"type":"string","description":"Deadline for the project (YYYY-MM-DD)"},
            \\"tags":{"type":"array","items":{"type":"string"},"description":"Names of existing tags to apply to the project.
        ++ " " ++ tags_description ++
            \\"},
            \\"area_id":{"type":"string","description":"ID of area to add to (takes priority over area_title)"},
            \\"area_title":{"type":"string","description":"Title of area to add to (must exactly match an existing area title; look them up with get_areas)"},
            \\"todos":{"type":"array","items":{"type":"string"},"description":"Initial to-dos to create in the project, above any headings"},
            \\"headings":{"type":"array","items":{"anyOf":[{"type":"string"},{"type":"object","properties":{"title":{"type":"string"},"todos":{"type":"array","items":{"type":"string"}}},"required":["title"]}]},"description":"Headings to create, each a title or {title, to-dos} with to-dos to put under it.
        ++ url_note ++
            \\"}},
            \\"required":["title"]}
        ,
        .handler = addProject,
    },
    .{
        .name = "update_todo",
        .description = "Update an existing to-do in Things." ++ repeat_note,
        .input_schema =
        \\{"type":"object","properties":{
        \\"id":{"type":"string","description":"ID of the to-do to update."},
        \\"title":{"type":"string","description":"New title."},
        \\"notes":{"type":["string","null"],"description":"New notes; null clears them."},
        \\"when":{"type":["string","null"],"description":"
        ++ update_when_description ++
            \\"},
            \\"deadline":{"type":["string","null"],"description":"New deadline (YYYY-MM-DD); null removes it."},
            \\"tags":{"type":"array","items":{"type":"string"},"description":"New tags, replacing the existing ones; an empty array clears them.
        ++ " " ++ tags_description ++
            \\"},
            \\"completed":{"type":"boolean","description":"Mark as completed (true) or reopen (false)."},
            \\"canceled":{"type":"boolean","description":"Mark as canceled (true) or reopen (false)."},
            \\"list_id":{"type":"string","description":"ID of project/area to move the to-do to (takes priority over list_name if both provided)."},
            \\"list_name":{"type":"string","description":"Name of built-in list, project, or area to move the to-do to. For built-in lists use: Inbox, Today, Anytime, Someday, Trash. For projects or areas, use the exact name."},
            \\"checklist_items":{"type":"array","items":{"type":"string"},"maxItems":100,"description":"Replace the checklist with these items; an empty array clears it.
        ++ url_note ++
            \\"},
            \\"append_checklist_items":{"type":"array","items":{"type":"string"},"maxItems":100,"description":"Checklist items to add at the end.
        ++ url_note ++
            \\"},
            \\"heading":{"type":"string","description":"Title of a heading to move the to-do under: in its current project, or in the project given by list_id or list_name.
        ++ url_note ++
            \\"},
            \\"reminder_time":{"type":"string","description":"Reminder time HH:MM (24-hour), on the day given by 'when' or the to-do's current start date.
        ++ url_note ++
            \\"}},
            \\"required":["id"]}
        ,
        .handler = updateTodo,
    },
    .{
        .name = "update_project",
        .description = "Update an existing project in Things." ++ repeat_note,
        .input_schema =
        \\{"type":"object","properties":{
        \\"id":{"type":"string","description":"ID of the project to update"},
        \\"title":{"type":"string","description":"New title"},
        \\"notes":{"type":["string","null"],"description":"New notes; null clears them"},
        \\"when":{"type":["string","null"],"description":"
        ++ project_update_when_description ++
            \\"},
            \\"deadline":{"type":["string","null"],"description":"New deadline (YYYY-MM-DD); null removes it"},
            \\"tags":{"type":"array","items":{"type":"string"},"description":"New tags, replacing the existing ones; an empty array clears them.
        ++ " " ++ tags_description ++
            \\"},
            \\"completed":{"type":"boolean","description":"Mark as completed (true) or reopen (false)"},
            \\"canceled":{"type":"boolean","description":"Mark as canceled (true) or reopen (false)"},
            \\"list_name":{"type":"string","enum":["Today","Anytime","Someday","Trash"],"description":"Move project directly to a built-in list. Projects cannot be moved to Inbox or Logbook; to move a project to Logbook, mark it as completed instead. Takes precedence over 'when'."},
            \\"area_title":{"type":"string","description":"Title of the area to move the project to"},
            \\"area_id":{"type":"string","description":"ID of the area to move the project to (takes priority over area_title)"}},
            \\"required":["id"]}
        ,
        .handler = updateProject,
    },
    .{
        .name = "show_item",
        .description = "Get one item by ID (a to-do, project, area or tag, with its contents), or the items of a built-in list. Nothing is opened in the Things app.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"id":{"type":"string","description":"ID of item to show, or one of: inbox, today, upcoming, anytime, someday, logbook, trash"},
        \\"query":{"type":"string","description":"Optional text filter applied to titles and notes of a built-in list (not applied to logbook)"},
        \\"filter_tags":{"type":"array","items":{"type":"string"},"description":"Optional tags that items of a built-in list must all carry (not applied to logbook).
        ++ " " ++ tags_description ++
            \\"}},
            \\"required":["id"]}
        ,
        .handler = showItem,
    },
    .{
        .name = "search_items",
        .description = "Search incomplete items by title, notes or area name. Same search as search_todos.",
        .input_schema =
        \\{"type":"object","properties":{"query":{"type":"string","description":"Text to look for in titles, notes and area names"}},"required":["query"]}
        ,
        .handler = searchItems,
    },
    .{
        .name = "get_recent",
        .description = "Get incomplete to-dos and projects created within a period, newest first.",
        .input_schema =
        \\{"type":"object","properties":{"period":{"type":"string","description":"Time period (e.g., '3d', '1w', '2m', '1y')"}},"required":["period"]}
        ,
        .handler = getRecent,
    },
    .{
        .name = "search_logbook",
        .description = "Search completed and canceled items in the Logbook by text and completion date range.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"query":{"type":"string","description":"Text to look for in titles, notes and area names"},
        \\"from_date":{"type":"string","description":"Earliest completion date, inclusive (YYYY-MM-DD)"},
        \\"to_date":{"type":"string","description":"Latest completion date, inclusive (YYYY-MM-DD)"},
        \\"limit":{"type":"integer","minimum":1,"maximum":1000,"default":100,"description":"Maximum number of results. Defaults to 100."}}}
        ,
        .handler = searchLogbook,
    },
    .{
        .name = "complete_items",
        .description = "Mark one or more to-dos or projects as completed. Completing a project leaves its open to-dos open.",
        .input_schema = ids_arg ++ " complete\"}},\"required\":[\"ids\"]}",
        .handler = completeItems,
    },
    .{
        .name = "uncomplete_items",
        .description = "Reopen one or more completed or canceled to-dos or projects.",
        .input_schema = ids_arg ++ " reopen\"}},\"required\":[\"ids\"]}",
        .handler = uncompleteItems,
    },
    .{
        .name = "delete_items",
        .description = "Move one or more to-dos or projects to the Trash. They can be restored until the Trash is emptied.",
        .input_schema = ids_arg ++ " move to the Trash\"}},\"required\":[\"ids\"]}",
        .handler = deleteItems,
    },
    .{
        .name = "move_todos",
        .description = "Move one or more to-dos to a built-in list, project or area.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"ids":{"type":"array","items":{"type":"string"},"description":"IDs of the to-dos to move"},
        \\"list_id":{"type":"string","description":"ID of the destination project or area (takes priority over list_name)"},
        \\"list_name":{"type":"string","description":"Inbox, Today, Anytime, Someday, Trash, or the exact name of a project or area"}},
        \\"required":["ids"]}
        ,
        .handler = moveTodos,
    },
    .{
        .name = "add_tags",
        .description = "Add existing tags to one or more to-dos or projects, keeping the tags they already have.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"item_ids":{"type":"array","items":{"type":"string"},"description":"IDs of the to-dos or projects"},
        \\"tags":{"type":"array","items":{"type":"string"},"description":"Names of existing tags to add (see get_tags)"}},
        \\"required":["item_ids","tags"]}
        ,
        .handler = addTags,
    },
    .{
        .name = "remove_tags",
        .description = "Remove tags from one or more to-dos or projects, keeping their other tags.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"item_ids":{"type":"array","items":{"type":"string"},"description":"IDs of the to-dos or projects"},
        \\"tags":{"type":"array","items":{"type":"string"},"description":"Names of the tags to remove"}},
        \\"required":["item_ids","tags"]}
        ,
        .handler = removeTags,
    },
    .{
        .name = "create_area",
        .description = "Create a new area.",
        .input_schema =
        \\{"type":"object","properties":{"title":{"type":"string","description":"Name of the new area; must not match an existing area"}},"required":["title"]}
        ,
        .handler = createArea,
    },
    .{
        .name = "delete_areas",
        .description = "Permanently delete one or more areas. This cannot be undone. Areas that still contain to-dos or projects are refused unless force is true; with force, their contents go to the Trash and lose their area.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"ids":{"type":"array","items":{"type":"string"},"description":"IDs of the areas to delete (see get_areas)"},
        \\"force":{"type":"boolean","default":false,"description":"Also delete areas that are not empty"}},
        \\"required":["ids"]}
        ,
        .handler = deleteAreas,
    },
    .{
        .name = "create_tag",
        .description = "Create a new tag, optionally nested under an existing tag.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"title":{"type":"string","description":"Name of the new tag; must not match an existing tag"},
        \\"parent_id":{"type":"string","description":"ID of the parent tag (takes priority over parent_title)"},
        \\"parent_title":{"type":"string","description":"Exact name of the parent tag"}},
        \\"required":["title"]}
        ,
        .handler = createTag,
    },
    .{
        .name = "delete_tags",
        .description = "Permanently delete one or more tags; they are removed from every item that carries them. This cannot be undone. Tags with child tags are refused unless force is true, because their children would be deleted too.",
        .input_schema =
        \\{"type":"object","properties":{
        \\"names":{"type":"array","items":{"type":"string"},"description":"Exact names of the tags to delete"},
        \\"force":{"type":"boolean","default":false,"description":"Also delete tags that have child tags, together with those children"}},
        \\"required":["names"]}
        ,
        .handler = deleteTags,
    },
};

test "isBuiltinList ignores case and leaves project names alone" {
    try std.testing.expect(isBuiltinList("today"));
    try std.testing.expect(isBuiltinList("Trash"));
    try std.testing.expect(!isBuiltinList("Today's errands"));
}

test "every input schema is valid JSON" {
    for (all) |tool| {
        const parsed = json.parseFromSlice(json.Value, std.testing.allocator, tool.input_schema, .{}) catch |err| {
            std.debug.print("bad schema for {s}\n", .{tool.name});
            return err;
        };
        parsed.deinit();
    }
}

test "Args.stringList accepts arrays, JSON strings and comma lists" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const input =
        \\{"a":["x","y"],"b":"[\"x\",\"y\"]","c":"x, y"}
    ;
    const value = try json.parseFromSliceLeaky(json.Value, arena, input, .{});
    var args: Args = .{ .arena = arena, .map = value.object };
    for ([_][]const u8{ "a", "b", "c" }) |key| {
        const list = (try args.stringList(key)).?;
        try std.testing.expectEqual(@as(usize, 2), list.len);
        try std.testing.expectEqualStrings("y", list[1]);
    }
}

test parsePeriodDays {
    try std.testing.expectEqual(@as(?u32, 7), parsePeriodDays("7d"));
    try std.testing.expectEqual(@as(?u32, 14), parsePeriodDays("2w"));
    try std.testing.expectEqual(@as(?u32, 60), parsePeriodDays("2m"));
    try std.testing.expectEqual(@as(?u32, null), parsePeriodDays("2x"));
    try std.testing.expectEqual(@as(?u32, null), parsePeriodDays("d"));
}

test applyTagChange {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const current = &[_][]const u8{ "Home", "Next" };

    const added = try applyTagChange(arena, current, &.{ "Next", "Errand" }, .add);
    try std.testing.expectEqual(@as(usize, 3), added.len);
    try std.testing.expectEqualStrings("Errand", added[2]);

    const removed = try applyTagChange(arena, current, &.{ "Next", "Missing" }, .remove);
    try std.testing.expectEqual(@as(usize, 1), removed.len);
    try std.testing.expectEqualStrings("Home", removed[0]);
}

test "Args.isNull distinguishes null from absent" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const value = try json.parseFromSliceLeaky(json.Value, arena,
        \\{"deadline":null,"notes":"x"}
    , .{});
    var args: Args = .{ .arena = arena, .map = value.object };
    try std.testing.expect(args.isNull("deadline"));
    try std.testing.expect(!args.isNull("notes"));
    try std.testing.expect(!args.isNull("title"));
    try std.testing.expectEqual(@as(?things.Date, null), try args.date("deadline"));
}

test "updateWhen maps null to Anytime" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const value = try json.parseFromSliceLeaky(json.Value, arena,
        \\{"when":null}
    , .{});
    var args: Args = .{ .arena = arena, .map = value.object };
    try std.testing.expectEqual(applescript.When.anytime, (try updateWhen(&args, true)).?);
    var empty: Args = .{ .arena = arena, .map = null };
    try std.testing.expectEqual(@as(?applescript.When, null), try updateWhen(&empty, true));
}

/// A project (P) with an ordinary to-do (T1) and a repeating template (R1),
/// and an area (A) holding only a repeating project template (RP). Templates
/// carry the placeholder deadline Things gives them, the year 4001.
const repeating_fixture =
    \\CREATE TABLE TMTask (uuid TEXT PRIMARY KEY, type INTEGER, title TEXT, status INTEGER DEFAULT 0,
    \\  start INTEGER, notes TEXT, area TEXT, project TEXT, heading TEXT, trashed INTEGER DEFAULT 0,
    \\  startDate INTEGER, startBucket INTEGER, deadline INTEGER, deadlineSuppressionDate INTEGER,
    \\  stopDate REAL, creationDate REAL, userModificationDate REAL, "index" INTEGER DEFAULT 0,
    \\  todayIndex INTEGER, reminderTime INTEGER, rt1_recurrenceRule BLOB);
    \\CREATE TABLE TMArea (uuid TEXT PRIMARY KEY, title TEXT, "index" INTEGER DEFAULT 0);
    \\CREATE TABLE TMTag (uuid TEXT PRIMARY KEY, title TEXT, shortcut TEXT, parent TEXT, "index" INTEGER DEFAULT 0);
    \\CREATE TABLE TMTaskTag (tasks TEXT, tags TEXT);
    \\CREATE TABLE TMChecklistItem (uuid TEXT, task TEXT, title TEXT, status INTEGER, "index" INTEGER);
    \\CREATE TABLE TMSettings (uriSchemeAuthenticationToken TEXT);
    \\INSERT INTO TMArea (uuid, title) VALUES ('A', 'Home');
    \\INSERT INTO TMTask (uuid, type, title, start) VALUES ('P', 1, 'Car', 1);
    \\INSERT INTO TMTask (uuid, type, title, start, project) VALUES ('T1', 0, 'Wash car', 1, 'P');
    \\INSERT INTO TMTask (uuid, type, title, start, project, deadline, rt1_recurrenceRule)
    \\  VALUES ('R1', 0, 'Renew car insurance', 2, 'P', (4001 << 16) | (1 << 12) | (1 << 7), x'00');
    \\INSERT INTO TMTask (uuid, type, title, start, area, deadline, rt1_recurrenceRule)
    \\  VALUES ('RP', 1, 'Spring cleaning', 2, 'A', (4001 << 16) | (1 << 12) | (1 << 7), x'00');
;

const FixtureCall = struct { name: []const u8, args: []const u8 = "{}" };

/// Runs a tool against `repeating_fixture` and checks its result and text.
fn expectFixtureCall(c: FixtureCall, result: Result, present: []const []const u8, absent: []const []const u8) !void {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(testing.io, &dir_buf)];
    const path = try std.fs.path.joinZ(arena, &.{ dir, "main.sqlite" });
    try @import("sqlite.zig").createFixture(path, repeating_fixture);

    var environ: std.process.Environ.Map = .init(testing.allocator);
    defer environ.deinit();
    try environ.put("THINGSDB", path);
    var ctx: Context = .{ .io = testing.io, .gpa = testing.allocator, .environ = &environ };
    defer ctx.deinit();

    var out: Writer.Allocating = .init(arena);
    const arguments = try json.parseFromSliceLeaky(json.Value, arena, c.args, .{});
    const got = (try call(&ctx, arena, c.name, arguments, &out.writer)).?;
    errdefer std.debug.print("{s} {s} returned:\n{s}\n", .{ c.name, c.args, out.written() });
    try testing.expectEqual(result, got);
    for (present) |s| try testing.expect(std.mem.find(u8, out.written(), s) != null);
    for (absent) |s| try testing.expect(std.mem.find(u8, out.written(), s) == null);
}

test "repeating to-dos are listed, searchable and marked" {
    const shown = [_][]const u8{ "UUID: R1", "Repeating: yes" };
    // The placeholder deadline must not be printed.
    const hidden = [_][]const u8{"Deadline:"};
    try expectFixtureCall(.{ .name = "get_todos", .args = "{\"project_uuid\":\"P\"}" }, .ok, &(shown ++ .{"UUID: T1"}), &hidden);
    try expectFixtureCall(.{ .name = "search_todos", .args = "{\"query\":\"insurance\"}" }, .ok, &shown, &hidden);
    try expectFixtureCall(.{ .name = "search_advanced", .args = "{\"project_uuid\":\"P\"}" }, .ok, &shown, &hidden);
    try expectFixtureCall(.{ .name = "show_item", .args = "{\"id\":\"R1\"}" }, .ok, &shown, &hidden);
    try expectFixtureCall(.{ .name = "show_item", .args = "{\"id\":\"P\"}" }, .ok, &.{ "- Wash car", "- Renew car insurance (repeating)" }, &.{});
    try expectFixtureCall(.{ .name = "get_projects" }, .ok, &.{ "UUID: RP\nRepeating: yes", "UUID: P" }, &.{"UUID: P\nRepeating"});
    try expectFixtureCall(.{ .name = "get_areas", .args = "{\"include_items\":true}" }, .ok, &.{"- Spring cleaning (repeating)"}, &.{});
}

test "ordinary to-dos are not marked as repeating" {
    try expectFixtureCall(.{ .name = "show_item", .args = "{\"id\":\"T1\"}" }, .ok, &.{"UUID: T1"}, &.{"Repeating"});
}

test "repeating templates stay out of the built-in lists and deadline filters" {
    for ([_][]const u8{ "get_today", "get_upcoming", "get_anytime", "get_someday", "get_random_todos" }) |name| {
        try expectFixtureCall(.{ .name = name }, .ok, &.{}, &.{ "UUID: R1", "UUID: RP" });
    }
    for ([_][]const u8{ "future", "past", ">2026-01-01" }) |deadline| {
        var buf: [64]u8 = undefined;
        const args = try std.mem.print(&buf, "{{\"deadline\":\"{s}\"}}", .{deadline});
        try expectFixtureCall(.{ .name = "search_advanced", .args = args }, .ok, &.{}, &.{"UUID: R1"});
    }
}

test "batch tools refuse repeating templates with the reason" {
    for ([_][]const u8{ "complete_items", "uncomplete_items", "delete_items" }) |name| {
        try expectFixtureCall(.{ .name = name, .args = "{\"ids\":[\"R1\"]}" }, .failed, &.{"R1: is a repeating to-do"}, &.{});
    }
    try expectFixtureCall(.{ .name = "move_todos", .args = "{\"ids\":[\"R1\"],\"list_id\":\"P\"}" }, .failed, &.{"R1: is a repeating to-do"}, &.{});
}

test "repeating templates count as area contents and update_todo finds them" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = dir_buf[0..try tmp.dir.realPath(testing.io, &dir_buf)];
    const path = try std.fs.path.joinZ(arena, &.{ dir, "main.sqlite" });
    try @import("sqlite.zig").createFixture(path, repeating_fixture);
    var environ: std.process.Environ.Map = .init(testing.allocator);
    defer environ.deinit();
    var ctx: Context = .{ .io = testing.io, .gpa = testing.allocator, .environ = &environ, .db = try things.Db.open(path) };
    defer ctx.deinit();
    var out: Writer.Allocating = .init(arena);

    // delete_areas relies on this count to refuse areas that are not empty.
    try testing.expectEqual(@as(i64, 1), try ctx.db.?.areaItemCount("A"));

    var update: UrlTodoUpdate = .{
        .id = "R1",
        .evening = false,
        .when = null,
        .reminder = null,
        .checklist = &.{"Compare quotes"},
        .append_checklist = &.{},
        .heading = null,
    };
    // The fixture has no auth token, so an accepted update stops there and
    // no URL is ever opened.
    var args: Args = .{ .arena = arena, .map = null };
    try testing.expectError(error.Reported, updateTodoViaUrl(&ctx, arena, &args, &out.writer, update));
    try testing.expect(std.mem.find(u8, out.written(), "no URL authorization token") != null);

    update.evening = true;
    try testing.expectError(error.InvalidArgument, updateTodoViaUrl(&ctx, arena, &args, &out.writer, update));
    try testing.expect(std.mem.find(u8, args.problem, "is a repeating to-do") != null);
}

const repeat_tools = [_][]const u8{ "add_todo", "add_project", "update_todo", "update_project" };

test "create and update tools refuse repeat arguments before anything else" {
    // `title` and `id` are left out on purpose: should the check ever go
    // missing, the call still fails there and never writes to Things.
    for (repeat_tools) |name| {
        for ([_][]const u8{ "repeat", "repeating", "Recurrence", "recurrence_rule", "rrule" }) |key| {
            var buf: [64]u8 = undefined;
            const args = try std.mem.print(&buf, "{{\"{s}\":\"yearly\"}}", .{key});
            try expectFixtureCall(.{ .name = name, .args = args }, .failed, &.{ key, "Nothing was changed", "Items > Repeat" }, &.{});
        }
    }
}

test "create and update tools say that they cannot set a repeat" {
    for (repeat_tools) |name| {
        try std.testing.expect(std.mem.find(u8, find(name).?.description, "Cannot set a repeat") != null);
    }
}
