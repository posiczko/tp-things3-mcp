//! Human-readable rendering of Things items, matching the reference server's
//! `formatters.py` output.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const things = @import("things_db.zig");

pub const separator = "\n\n---\n\n";

pub fn todo(w: *Writer, t: things.Task) Writer.Error!void {
    try w.print("Title: {s}\nUUID: {s}\nType: {s}", .{ t.title, t.uuid, t.type.label() });
    if (t.repeating) try w.writeAll("\nRepeating: yes");
    if (t.status) |s| try w.print("\nStatus: {t}", .{s});
    if (t.start) |s| try w.print("\nList: {s}", .{s.label()});
    if (t.start_date) |d| try w.print("\nStart Date: {s}", .{d});
    if (t.reminder_time) |r| try w.print("\nReminder: {s}", .{r});
    if (t.deadline) |d| try w.print("\nDeadline: {s}", .{d});
    if (t.stop_date) |d| try w.print("\nCompleted: {s}", .{d});
    if (nonEmpty(t.notes)) |n| try w.print("\nNotes: {s}", .{n});
    if (t.project_title) |p| try w.print("\nProject: {s}", .{p});
    if (t.heading_title) |h| try w.print("\nHeading: {s}", .{h});
    if (t.area_title) |a| try w.print("\nArea: {s}", .{a});
    if (t.tags.len > 0) {
        try w.writeAll("\nTags: ");
        try joined(w, t.tags);
    }
    if (t.checklist) |items| {
        try w.writeAll("\nChecklist:");
        for (items) |item| {
            const mark = if (item.status == .completed) "✓" else "□";
            try w.print("\n  {s} {s}", .{ mark, item.title });
        }
    }
}

pub fn project(w: *Writer, arena: Allocator, db: things.Db, p: things.Task, include_items: bool) !void {
    try w.print("Title: {s}\nUUID: {s}", .{ p.title, p.uuid });
    if (p.repeating) try w.writeAll("\nRepeating: yes");
    if (p.area_title) |a| try w.print("\nArea: {s}", .{a});
    if (nonEmpty(p.notes)) |n| try w.print("\nNotes: {s}", .{n});
    if (include_items) {
        const items = try db.tasks(arena, .{ .type = .todo, .project = p.uuid, .include_repeating = true });
        try titleList(w, "Tasks", items);
    }
}

/// A project's to-dos as Things shows them: those without a heading first,
/// then each heading with its to-dos. Empty headings are listed too. A to-do
/// whose heading is not in `headings` is listed with those without one, so
/// nothing is dropped.
pub fn projectItems(w: *Writer, headings: []const things.Task, todos: []const things.Task) Writer.Error!void {
    var loose_started = false;
    for (todos) |t| {
        if (t.heading_uuid) |h| if (hasHeading(headings, h)) continue;
        if (!loose_started) {
            try w.writeAll("\n\nTasks:");
            loose_started = true;
        }
        try titleLine(w, t);
    }
    for (headings) |h| {
        try w.print("\n\nHeading: {s}", .{h.title});
        for (todos) |t| {
            const under = t.heading_uuid orelse continue;
            if (std.mem.eql(u8, under, h.uuid)) try titleLine(w, t);
        }
    }
}

fn hasHeading(headings: []const things.Task, uuid: []const u8) bool {
    for (headings) |h| {
        if (std.mem.eql(u8, h.uuid, uuid)) return true;
    }
    return false;
}

pub fn area(w: *Writer, arena: Allocator, db: things.Db, a: things.Area, include_items: bool) !void {
    try w.print("Title: {s}\nUUID: {s}", .{ a.title, a.uuid });
    if (include_items) {
        try titleList(w, "Projects", try db.tasks(arena, .{ .type = .project, .area = a.uuid, .include_repeating = true }));
        try titleList(w, "Tasks", try db.tasks(arena, .{ .type = .todo, .area = a.uuid, .include_repeating = true }));
    }
}

pub fn tag(w: *Writer, arena: Allocator, db: things.Db, t: things.Tag, include_items: bool) !void {
    try w.print("Title: {s}\nUUID: {s}", .{ t.title, t.uuid });
    if (t.shortcut) |s| if (s.len > 0) try w.print("\nShortcut: {s}", .{s});
    if (t.parent_title) |p| try w.print("\nParent: {s}", .{p});
    if (include_items) {
        try titleList(w, "Tagged Items", try db.tasks(arena, .{ .type = .todo, .tag = t.title, .include_repeating = true }));
    }
}

/// Renders list results separated by `separator`. Like the reference,
/// projects and headings in a list use the to-do layout, which shows their
/// type, status and dates.
pub fn taskList(w: *Writer, items: []const things.Task) Writer.Error!void {
    for (items, 0..) |item, i| {
        if (i > 0) try w.writeAll(separator);
        try todo(w, item);
    }
}

fn titleList(w: *Writer, heading: []const u8, items: []const things.Task) Writer.Error!void {
    if (items.len == 0) return;
    try w.print("\n\n{s}:", .{heading});
    for (items) |item| try titleLine(w, item);
}

fn titleLine(w: *Writer, t: things.Task) Writer.Error!void {
    try w.print("\n- {s}", .{t.title});
    if (t.repeating) try w.writeAll(" (repeating)");
}

fn joined(w: *Writer, parts: []const []const u8) Writer.Error!void {
    for (parts, 0..) |part, i| {
        if (i > 0) try w.writeAll(", ");
        try w.writeAll(part);
    }
}

fn nonEmpty(s: ?[]const u8) ?[]const u8 {
    const v = s orelse return null;
    return if (v.len == 0) null else v;
}

test "todo renders the reference layout" {
    var buf: [512]u8 = undefined;
    var w: Writer = .fixed(&buf);
    const checklist = [_]things.ChecklistItem{
        .{ .title = "milk", .status = .completed },
        .{ .title = "eggs", .status = .incomplete },
    };
    try todo(&w, .{
        .uuid = "ABC",
        .type = .todo,
        .title = "Shopping",
        .status = .incomplete,
        .start = .anytime,
        .notes = "",
        .area_uuid = null,
        .area_title = "Home",
        .project_uuid = null,
        .project_title = null,
        .heading_title = null,
        .start_date = null,
        .deadline = "2026-10-08",
        .stop_date = null,
        .created = null,
        .today_index = null,
        .reminder_time = null,
        .tags = &.{ "errand", "quick" },
        .has_checklist = true,
        .checklist = &checklist,
    });
    try std.testing.expectEqualStrings(
        \\Title: Shopping
        \\UUID: ABC
        \\Type: to-do
        \\Status: incomplete
        \\List: Anytime
        \\Deadline: 2026-10-08
        \\Area: Home
        \\Tags: errand, quick
        \\Checklist:
        \\  ✓ milk
        \\  □ eggs
    , w.buffered());
}

fn testTask(uuid: []const u8, task_type: things.TaskType, title: []const u8, heading_uuid: ?[]const u8) things.Task {
    return .{
        .uuid = uuid,
        .type = task_type,
        .title = title,
        .status = .incomplete,
        .start = .anytime,
        .notes = null,
        .area_uuid = null,
        .area_title = null,
        .project_uuid = "P",
        .project_title = "Project",
        .heading_title = null,
        .heading_uuid = heading_uuid,
        .start_date = null,
        .deadline = null,
        .stop_date = null,
        .created = null,
        .today_index = null,
        .reminder_time = null,
        .tags = &.{},
        .has_checklist = false,
    };
}

test "projectItems groups to-dos under their headings in Things order" {
    var buf: [512]u8 = undefined;
    var w: Writer = .fixed(&buf);
    const headings = [_]things.Task{
        testTask("H1", .heading, "Prepare", null),
        testTask("H2", .heading, "Empty", null),
        testTask("H3", .heading, "Install", null),
    };
    const todos = [_]things.Task{
        testTask("T1", .todo, "Install OS", "H3"),
        testTask("T2", .todo, "Loose one", null),
        testTask("T3", .todo, "Buy cables", "H1"),
        testTask("T4", .todo, "Under a missing heading", "GONE"),
        testTask("T5", .todo, "Configure", "H3"),
    };
    try projectItems(&w, &headings, &todos);
    try std.testing.expectEqualStrings(
        \\
        \\
        \\Tasks:
        \\- Loose one
        \\- Under a missing heading
        \\
        \\Heading: Prepare
        \\- Buy cables
        \\
        \\Heading: Empty
        \\
        \\Heading: Install
        \\- Install OS
        \\- Configure
    , w.buffered());
}

test "projectItems without headings keeps the flat task list" {
    var buf: [128]u8 = undefined;
    var w: Writer = .fixed(&buf);
    const todos = [_]things.Task{ testTask("T1", .todo, "One", null), testTask("T2", .todo, "Two", null) };
    try projectItems(&w, &.{}, &todos);
    try std.testing.expectEqualStrings("\n\nTasks:\n- One\n- Two", w.buffered());
}
