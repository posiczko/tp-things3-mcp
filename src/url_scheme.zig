//! Writes to Things through its URL scheme (`things:///…`), for the features
//! AppleScript lacks: checklist items, headings, reminder times and This
//! Evening. See docs/adr/0001-things-url-scheme-for-features-applescript-lacks.md.
//!
//! URLs are opened with `open -g`, which returns before Things acts and
//! reports nothing back; callers confirm the effect in the database.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Writer = Io.Writer;
const json = std.json;

/// Builds a `things:///<command>?a=b&c=d` URL with percent-encoded values.
pub const Url = struct {
    buf: Writer.Allocating,
    has_query: bool = false,

    pub fn init(arena: Allocator, command: []const u8) !Url {
        var url: Url = .{ .buf = .init(arena) };
        try url.buf.writer.print("things:///{s}", .{command});
        return url;
    }

    pub fn param(url: *Url, name: []const u8, value: []const u8) !void {
        try url.buf.writer.writeByte(if (url.has_query) '&' else '?');
        url.has_query = true;
        try url.buf.writer.writeAll(name);
        try url.buf.writer.writeByte('=');
        try percentEncode(&url.buf.writer, value);
    }

    /// Joins `values` with `separator` into one parameter.
    pub fn listParam(url: *Url, name: []const u8, values: []const []const u8, separator: []const u8) !void {
        const joined = try std.mem.join(url.buf.allocator, separator, values);
        try url.param(name, joined);
    }

    pub fn written(url: *Url) []const u8 {
        return url.buf.written();
    }
};

/// Encodes everything except RFC 3986 unreserved characters. Things wants
/// `%20` for spaces, never `+`.
fn percentEncode(w: *Writer, value: []const u8) !void {
    for (value) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_' or c == '~') {
            try w.writeByte(c);
        } else {
            try w.print("%{X:0>2}", .{c});
        }
    }
}

/// Opens `url` without bringing Things to the front. Returns an error
/// message, or null on success.
pub fn open(io: Io, gpa: Allocator, arena: Allocator, url: []const u8) !?[]const u8 {
    std.log.debug("open -g {s}", .{url});
    const result = std.process.run(gpa, io, .{
        .argv = &.{ "/usr/bin/open", "-g", url },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } },
    }) catch |err| return try arena.print("Error: could not open the Things URL: {t}", .{err});
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    if (!result.term.success()) {
        return try arena.print("Error: open failed: {s}", .{std.mem.trim(u8, result.stderr, " \t\r\n")});
    }
    return null;
}

/// A heading inside a new project, with the to-dos to create under it.
pub const Heading = struct {
    title: []const u8,
    todos: []const []const u8 = &.{},
};

pub const NewProject = struct {
    title: []const u8,
    notes: ?[]const u8 = null,
    /// A Things `when` value, e.g. "today", "2026-10-10" or "evening".
    when: ?[]const u8 = null,
    deadline: ?[]const u8 = null,
    tags: []const []const u8 = &.{},
    area_id: ?[]const u8 = null,
    /// Created first, above the headings.
    todos: []const []const u8 = &.{},
    headings: []const Heading = &.{},
};

/// `things:///json` URL creating a project with its headings and to-dos.
pub fn projectJsonUrl(arena: Allocator, p: NewProject) ![]const u8 {
    var data: Writer.Allocating = .init(arena);
    var s: json.Stringify = .{ .writer = &data.writer };
    try s.beginArray();
    try s.beginObject();
    try s.objectField("type");
    try s.write("project");
    try s.objectField("attributes");
    try s.beginObject();
    try s.objectField("title");
    try s.write(p.title);
    if (p.notes) |v| {
        try s.objectField("notes");
        try s.write(v);
    }
    if (p.when) |v| {
        try s.objectField("when");
        try s.write(v);
    }
    if (p.deadline) |v| {
        try s.objectField("deadline");
        try s.write(v);
    }
    if (p.tags.len > 0) {
        try s.objectField("tags");
        try s.write(p.tags);
    }
    if (p.area_id) |v| {
        try s.objectField("area-id");
        try s.write(v);
    }
    try s.objectField("items");
    try s.beginArray();
    for (p.todos) |title| try writeTodoItem(&s, title);
    for (p.headings) |heading| {
        try s.beginObject();
        try s.objectField("type");
        try s.write("heading");
        try s.objectField("attributes");
        try s.write(.{ .title = heading.title });
        try s.endObject();
        for (heading.todos) |title| try writeTodoItem(&s, title);
    }
    try s.endArray();
    try s.endObject();
    try s.endObject();
    try s.endArray();

    var url: Url = try .init(arena, "json");
    try url.param("data", data.written());
    return url.written();
}

fn writeTodoItem(s: *json.Stringify, title: []const u8) !void {
    try s.beginObject();
    try s.objectField("type");
    try s.write("to-do");
    try s.objectField("attributes");
    try s.write(.{ .title = title });
    try s.endObject();
}

/// Validates "HH:MM" (24-hour).
pub fn isTime(s: []const u8) bool {
    if (s.len != 5 or s[2] != ':') return false;
    const h = std.fmt.parseInt(u8, s[0..2], 10) catch return false;
    const m = std.fmt.parseInt(u8, s[3..5], 10) catch return false;
    return h < 24 and m < 60;
}

test "percent-encoding uses %20 and encodes reserved characters" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var url: Url = try .init(arena_state.allocator(), "add");
    try url.param("title", "C++ & \"more\"");
    try url.listParam("checklist-items", &.{ "one", "two" }, "\n");
    try std.testing.expectEqualStrings(
        "things:///add?title=C%2B%2B%20%26%20%22more%22&checklist-items=one%0Atwo",
        url.written(),
    );
}

test "projectJsonUrl nests to-dos under headings" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const url = try projectJsonUrl(arena, .{
        .title = "P",
        .todos = &.{"top"},
        .headings = &.{.{ .title = "H", .todos = &.{"under"} }},
    });
    const prefix = "things:///json?data=";
    try std.testing.expect(std.mem.startsWith(u8, url, prefix));
    const decoded = std.Uri.percentDecodeInPlace(try arena.dupe(u8, url[prefix.len..]));
    try std.testing.expectEqualStrings(
        \\[{"type":"project","attributes":{"title":"P","items":[{"type":"to-do","attributes":{"title":"top"}},{"type":"heading","attributes":{"title":"H"}},{"type":"to-do","attributes":{"title":"under"}}]}}]
    , decoded);
}

test isTime {
    try std.testing.expect(isTime("18:30"));
    try std.testing.expect(!isTime("24:00"));
    try std.testing.expect(!isTime("6pm"));
}
