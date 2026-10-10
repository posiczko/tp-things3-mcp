//! Writes to Things through AppleScript (`osascript`).
//!
//! User-supplied text is never spliced into script source. Each value is
//! passed to `osascript` as an argument and referenced as `(item N of argv)`,
//! so quotes, backslashes and newlines need no escaping.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Date = @import("things_db.zig").Date;

const things_app = "application id \"com.culturedcode.ThingsMac\"";
const timeout_seconds = 10;

pub const When = union(enum) {
    today,
    tomorrow,
    anytime,
    someday,
    date: Date,

    pub fn parse(s: []const u8) ?When {
        if (std.ascii.eqlIgnoreCase(s, "today")) return .today;
        if (std.ascii.eqlIgnoreCase(s, "tomorrow")) return .tomorrow;
        if (std.ascii.eqlIgnoreCase(s, "anytime")) return .anytime;
        if (std.ascii.eqlIgnoreCase(s, "someday")) return .someday;
        return .{ .date = Date.parse(s) orelse return null };
    }
};

/// Result of a script run: the script's return value, or an error message.
pub const Outcome = union(enum) {
    ok: []const u8,
    err: []const u8,
};

const Script = struct {
    arena: Allocator,
    body: Io.Writer.Allocating,
    args: std.ArrayList([]const u8) = .empty,

    fn init(arena: Allocator) Script {
        return .{ .arena = arena, .body = .init(arena) };
    }

    /// Registers `value` as an argument and returns the AppleScript
    /// expression that reads it.
    fn arg(s: *Script, value: []const u8) ![]const u8 {
        try s.args.append(s.arena, value);
        return s.arena.print("(item {d} of argv)", .{s.args.items.len});
    }

    fn line(s: *Script, comptime fmt: []const u8, args: anytype) !void {
        try s.body.writer.print(fmt ++ "\n", args);
    }

    /// Emits statements that set `variable` to midnight on `date`. The day
    /// is reset to 1 first so that changing the month never overflows (e.g.
    /// moving from Jan 31 to February).
    fn dateVar(s: *Script, variable: []const u8, date: Date) !void {
        try s.line("set {s} to current date", .{variable});
        try s.line("set day of {s} to 1", .{variable});
        try s.line("set year of {s} to {d}", .{ variable, date.year });
        try s.line("set month of {s} to {d}", .{ variable, date.month });
        try s.line("set day of {s} to {d}", .{ variable, date.day });
        try s.line("set time of {s} to 0", .{variable});
    }

    fn when(s: *Script, item: []const u8, w: When) !void {
        switch (w) {
            .today => try s.line("move {s} to list \"Today\"", .{item}),
            .tomorrow => try s.line("schedule {s} for (current date) + 1 * days", .{item}),
            .anytime => try s.line("move {s} to list \"Anytime\"", .{item}),
            .someday => try s.line("move {s} to list \"Someday\"", .{item}),
            .date => |d| {
                try s.dateVar("whenDate", d);
                try s.line("schedule {s} for whenDate", .{item});
            },
        }
    }

    fn deadline(s: *Script, item: []const u8, d: Date) !void {
        try s.dateVar("deadlineDate", d);
        try s.line("set due date of {s} to deadlineDate", .{item});
    }

    fn tags(s: *Script, item: []const u8, values: []const []const u8) !void {
        const joined = try std.mem.join(s.arena, ", ", values);
        try s.line("set tag names of {s} to {s}", .{ item, try s.arg(joined) });
    }

    /// Moves a to-do, raising an AppleScript error when the destination
    /// doesn't exist so callers can catch it per item.
    fn moveTodo(s: *Script, item: []const u8, dest: TodoDestination) !void {
        switch (dest) {
            .id => |id| {
                const ref = try s.arg(id);
                try s.line("try", .{});
                try s.line("set project of {s} to first project whose id is {s}", .{ item, ref });
                try s.line("on error", .{});
                try s.line("try", .{});
                try s.line("set area of {s} to first area whose id is {s}", .{ item, ref });
                try s.line("on error", .{});
                try s.line("error \"Project/Area not found with ID - \" & {s}", .{ref});
                try s.line("end try", .{});
                try s.line("end try", .{});
            },
            .list_name => |name| {
                const ref = try s.arg(name);
                try s.line("try", .{});
                try s.line("move {s} to list {s}", .{ item, ref });
                try s.line("on error", .{});
                try s.line("try", .{});
                try s.line("set project of {s} to first project whose name is {s}", .{ item, ref });
                try s.line("on error", .{});
                try s.line("try", .{});
                try s.line("set area of {s} to first area whose name is {s}", .{ item, ref });
                try s.line("on error", .{});
                try s.line("error \"List/Project/Area not found - \" & {s}", .{ref});
                try s.line("end try", .{});
                try s.line("end try", .{});
                try s.line("end try", .{});
            },
        }
    }

    fn run(s: *Script, io: Io, gpa: Allocator) !Outcome {
        const source = try s.arena.print(
            \\on run argv
            \\tell {s}
            \\try
            \\{s}
            \\on error errMsg
            \\return "Error: " & errMsg
            \\end try
            \\end tell
            \\end run
        , .{ things_app, s.body.written() });
        return runOsascript(io, gpa, s.arena, source, s.args.items);
    }
};

fn runOsascript(io: Io, gpa: Allocator, arena: Allocator, source: []const u8, args: []const []const u8) !Outcome {
    const argv = try std.mem.concat(arena, []const u8, &.{ &.{ "/usr/bin/osascript", "-e", source }, args });
    std.log.debug("osascript:\n{s}", .{source});

    const result = std.process.run(gpa, io, .{
        .argv = argv,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(timeout_seconds), .clock = .awake } },
    }) catch |err| switch (err) {
        error.Timeout => return .{ .err = "Error: AppleScript timed out" },
        else => return .{ .err = try arena.print("Error: could not run osascript: {t}", .{err}) },
    };
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);

    if (!result.term.success()) {
        const msg = std.mem.trim(u8, result.stderr, " \t\r\n");
        return .{ .err = try arena.print("Error: {s}", .{if (msg.len > 0) msg else "osascript failed"}) };
    }
    const out = try arena.dupe(u8, std.mem.trim(u8, result.stdout, " \t\r\n"));
    if (std.mem.startsWith(u8, out, "Error:")) return .{ .err = out };
    return .{ .ok = out };
}

/// Whether Things is running. Checking does not launch it.
pub fn thingsRunning(io: Io, gpa: Allocator, arena: Allocator) bool {
    const outcome = runOsascript(io, gpa, arena, "return " ++ things_app ++ " is running", &.{}) catch return false;
    return switch (outcome) {
        .ok => |v| std.mem.eql(u8, v, "true"),
        .err => false,
    };
}

pub const Destination = union(enum) {
    id: []const u8,
    title: []const u8,
};

pub const NewTodo = struct {
    title: []const u8,
    notes: ?[]const u8 = null,
    when: ?When = null,
    deadline: ?Date = null,
    tags: []const []const u8 = &.{},
    list: ?Destination = null,
};

/// Creates a to-do and returns its id. An unknown project or area leaves
/// the to-do in the Inbox, as in the reference implementation.
pub fn addTodo(io: Io, gpa: Allocator, arena: Allocator, t: NewTodo) !Outcome {
    var s: Script = .init(arena);
    const notes = if (t.notes) |n| try arena.print(", notes:{s}", .{try s.arg(n)}) else "";
    try s.line("set newTodo to make new to do with properties {{name:{s}{s}}} at beginning of list \"Inbox\"", .{ try s.arg(t.title), notes });
    if (t.when) |w| try s.when("newTodo", w);
    if (t.tags.len > 0) try s.tags("newTodo", t.tags);
    if (t.deadline) |d| try s.deadline("newTodo", d);
    if (t.list) |dest| {
        const key, const value = switch (dest) {
            .id => |v| .{ "id", v },
            .title => |v| .{ "name", v },
        };
        const ref = try s.arg(value);
        try s.line("try", .{});
        try s.line("set project of newTodo to first project whose {s} is {s}", .{ key, ref });
        try s.line("on error", .{});
        try s.line("try", .{});
        try s.line("set area of newTodo to first area whose {s} is {s}", .{ key, ref });
        try s.line("end try", .{});
        try s.line("end try", .{});
    }
    try s.line("return id of newTodo", .{});
    return s.run(io, gpa);
}

pub const NewProject = struct {
    title: []const u8,
    notes: ?[]const u8 = null,
    when: ?When = null,
    deadline: ?Date = null,
    tags: []const []const u8 = &.{},
    area: ?Destination = null,
    todos: []const []const u8 = &.{},
};

/// Creates a project and returns its id. An unknown area creates the
/// project without one, as in the reference implementation.
pub fn addProject(io: Io, gpa: Allocator, arena: Allocator, p: NewProject) !Outcome {
    var s: Script = .init(arena);
    const notes = if (p.notes) |n| try arena.print(", notes:{s}", .{try s.arg(n)}) else "";
    try s.line("set newProject to make new project with properties {{name:{s}{s}}}", .{ try s.arg(p.title), notes });
    if (p.area) |dest| {
        const key, const value = switch (dest) {
            .id => |v| .{ "id", v },
            .title => |v| .{ "name", v },
        };
        try s.line("try", .{});
        try s.line("set area of newProject to first area whose {s} is {s}", .{ key, try s.arg(value) });
        try s.line("end try", .{});
    }
    if (p.when) |w| try s.when("newProject", w);
    if (p.tags.len > 0) try s.tags("newProject", p.tags);
    if (p.deadline) |d| try s.deadline("newProject", d);
    // `tell newProject to make new to do` lands in the Inbox; create each
    // to-do there and then assign it to the project.
    for (p.todos) |title| {
        try s.line("set childTodo to make new to do with properties {{name:{s}}}", .{try s.arg(title)});
        try s.line("set project of childTodo to newProject", .{});
    }
    try s.line("return id of newProject", .{});
    return s.run(io, gpa);
}

pub const TodoUpdate = struct {
    id: []const u8,
    title: ?[]const u8 = null,
    notes: ?[]const u8 = null,
    when: ?When = null,
    deadline: ?Date = null,
    /// Replaces all tags; an empty slice clears them.
    tags: ?[]const []const u8 = null,
    completed: ?bool = null,
    canceled: ?bool = null,
    list_id: ?[]const u8 = null,
    /// A built-in list (Inbox, Today, Anytime, Someday), project or area name.
    list_name: ?[]const u8 = null,
    clear_notes: bool = false,
    clear_deadline: bool = false,

    /// Whether anything besides `id` is set.
    pub fn hasChanges(u: TodoUpdate) bool {
        inline for (@typeInfo(TodoUpdate).@"struct".field_names) |name| {
            if (comptime std.mem.eql(u8, name, "id")) continue;
            const value = @field(u, name);
            if (@TypeOf(value) == bool) {
                if (value) return true;
            } else if (value != null) return true;
        }
        return false;
    }
};

/// Where to move a to-do.
pub const TodoDestination = union(enum) {
    /// A project or area ID.
    id: []const u8,
    /// A built-in list (Inbox, Today, Anytime, Someday, Trash), or a
    /// project or area name.
    list_name: []const u8,
};

pub fn updateTodo(io: Io, gpa: Allocator, arena: Allocator, u: TodoUpdate) !Outcome {
    var s: Script = .init(arena);
    try s.line("set theTodo to to do id {s}", .{try s.arg(u.id)});
    if (u.title) |v| try s.line("set name of theTodo to {s}", .{try s.arg(v)});
    if (u.notes) |v| try s.line("set notes of theTodo to {s}", .{try s.arg(v)});
    if (u.clear_notes) try s.line("set notes of theTodo to \"\"", .{});
    if (u.when) |w| try s.when("theTodo", w);
    if (u.deadline) |d| try s.deadline("theTodo", d);
    if (u.clear_deadline) try s.line("delete due date of theTodo", .{});
    if (u.tags) |t| try s.tags("theTodo", t);
    if (u.list_id) |id| {
        try s.moveTodo("theTodo", .{ .id = id });
    } else if (u.list_name) |name| {
        try s.moveTodo("theTodo", .{ .list_name = name });
    }
    try status(&s, "theTodo", u.completed, u.canceled);
    try s.line("return true", .{});
    return s.run(io, gpa);
}

pub const ProjectList = enum {
    today,
    anytime,
    someday,
    trash,

    pub fn parse(s: []const u8) ?ProjectList {
        inline for (@typeInfo(ProjectList).@"enum".field_names) |name| {
            if (std.ascii.eqlIgnoreCase(s, name)) return @field(ProjectList, name);
        }
        return null;
    }

    fn label(l: ProjectList) []const u8 {
        return switch (l) {
            .today => "Today",
            .anytime => "Anytime",
            .someday => "Someday",
            .trash => "Trash",
        };
    }
};

pub const ProjectUpdate = struct {
    id: []const u8,
    title: ?[]const u8 = null,
    notes: ?[]const u8 = null,
    when: ?When = null,
    deadline: ?Date = null,
    tags: ?[]const []const u8 = null,
    completed: ?bool = null,
    canceled: ?bool = null,
    /// Takes precedence over `when`.
    list: ?ProjectList = null,
    area: ?Destination = null,
    clear_notes: bool = false,
    clear_deadline: bool = false,
};

pub fn updateProject(io: Io, gpa: Allocator, arena: Allocator, u: ProjectUpdate) !Outcome {
    var s: Script = .init(arena);
    try s.line("set theProject to project id {s}", .{try s.arg(u.id)});
    if (u.list) |l| {
        try s.line("move theProject to list \"{s}\"", .{l.label()});
    } else if (u.when) |w| {
        try s.when("theProject", w);
    }
    if (u.area) |dest| {
        const key, const value, const label = switch (dest) {
            .id => |v| .{ "id", v, "Area not found with ID - " },
            .title => |v| .{ "name", v, "Area not found - " },
        };
        const ref = try s.arg(value);
        try s.line("try", .{});
        try s.line("set area of theProject to first area whose {s} is {s}", .{ key, ref });
        try s.line("on error", .{});
        try s.line("return \"Error: {s}\" & {s}", .{ label, ref });
        try s.line("end try", .{});
    }
    if (u.title) |v| try s.line("set name of theProject to {s}", .{try s.arg(v)});
    if (u.notes) |v| try s.line("set notes of theProject to {s}", .{try s.arg(v)});
    if (u.clear_notes) try s.line("set notes of theProject to \"\"", .{});
    if (u.tags) |t| try s.tags("theProject", t);
    if (u.deadline) |d| try s.deadline("theProject", d);
    if (u.clear_deadline) try s.line("delete due date of theProject", .{});
    try status(&s, "theProject", u.completed, u.canceled);
    try s.line("return true", .{});
    return s.run(io, gpa);
}

fn status(s: *Script, item: []const u8, completed: ?bool, canceled: ?bool) !void {
    if (completed) |c| try s.line("set status of {s} to {s}", .{ item, if (c) "completed" else "open" });
    if (canceled) |c| try s.line("set status of {s} to {s}", .{ item, if (c) "canceled" else "open" });
}

/// Creates an area and returns its id.
pub fn createArea(io: Io, gpa: Allocator, arena: Allocator, title: []const u8) !Outcome {
    var s: Script = .init(arena);
    try s.line("set newArea to make new area with properties {{name:{s}}}", .{try s.arg(title)});
    try s.line("return id of newArea", .{});
    return s.run(io, gpa);
}

/// Creates a tag, optionally nested under the tag with id `parent_id`,
/// and returns its id.
pub fn createTag(io: Io, gpa: Allocator, arena: Allocator, title: []const u8, parent_id: ?[]const u8) !Outcome {
    var s: Script = .init(arena);
    try s.line("set newTag to make new tag with properties {{name:{s}}}", .{try s.arg(title)});
    if (parent_id) |id| try s.line("set parent tag of newTag to tag id {s}", .{try s.arg(id)});
    try s.line("return id of newTag", .{});
    return s.run(io, gpa);
}

pub const ItemKind = enum { todo, project, area, tag };

pub const BatchTarget = struct {
    id: []const u8,
    kind: ItemKind,
    /// For `.set_tags`: the complete new tag list for this item.
    tags: []const []const u8 = &.{},
};

pub const BatchAction = union(enum) {
    complete,
    uncomplete,
    /// Moves to Things' Trash.
    trash,
    /// To-dos only.
    move: TodoDestination,
    /// Replaces each item's tags with its `BatchTarget.tags`.
    set_tags,
    /// Permanent for areas and tags. Deleting an area moves its contents
    /// to the Trash; deleting a tag also deletes its child tags.
    delete,
};

/// Applies `action` to every target in one osascript run. Returns one entry
/// per target, in order: null on success, otherwise the error message.
/// An `Outcome.err` means the script as a whole failed.
pub fn batch(io: Io, gpa: Allocator, arena: Allocator, targets: []const BatchTarget, action: BatchAction) !union(enum) {
    results: []const ?[]const u8,
    err: []const u8,
} {
    var s: Script = .init(arena);
    try s.line("set results to {{}}", .{});
    for (targets) |target| {
        const class = switch (target.kind) {
            .todo => "to do",
            .project => "project",
            .area => "area",
            .tag => "tag",
        };
        try s.line("try", .{});
        try s.line("set theItem to {s} id {s}", .{ class, try s.arg(target.id) });
        switch (action) {
            .complete => try s.line("set status of theItem to completed", .{}),
            .uncomplete => try s.line("set status of theItem to open", .{}),
            .trash => try s.line("move theItem to list \"Trash\"", .{}),
            .move => |dest| try s.moveTodo("theItem", dest),
            .set_tags => try s.tags("theItem", target.tags),
            .delete => try s.line("delete theItem", .{}),
        }
        try s.line("set end of results to \"OK\"", .{});
        try s.line("on error errMsg", .{});
        try s.line("set end of results to errMsg", .{});
        try s.line("end try", .{});
    }
    // ASCII record separator: cannot appear in an error message.
    try s.line("set AppleScript's text item delimiters to (character id 30)", .{});
    try s.line("return results as text", .{});

    const output = switch (try s.run(io, gpa)) {
        .ok => |out| out,
        .err => |msg| return .{ .err = msg },
    };
    const results = try arena.alloc(?[]const u8, targets.len);
    var it = std.mem.splitScalar(u8, output, 30);
    for (results) |*slot| {
        const entry = it.next() orelse "no result from AppleScript";
        slot.* = if (std.mem.eql(u8, entry, "OK")) null else entry;
    }
    return .{ .results = results };
}

test "When.parse" {
    try std.testing.expectEqual(When.today, When.parse("Today").?);
    try std.testing.expectEqual(@as(u5, 9), When.parse("2026-10-09").?.date.day);
    try std.testing.expect(When.parse("later") == null);
}

test "script arguments are referenced, not inlined" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var s: Script = .init(arena_state.allocator());
    try s.line("set name of x to {s}", .{try s.arg("say \"hi\"")});
    try std.testing.expectEqualStrings("set name of x to (item 1 of argv)\n", s.body.written());
    try std.testing.expectEqualStrings("say \"hi\"", s.args.items[0]);
}
