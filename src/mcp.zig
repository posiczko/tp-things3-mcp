//! MCP over stdio: newline-delimited JSON-RPC 2.0 messages.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const json = std.json;
const tools = @import("tools.zig");
const audit = @import("audit.zig");

pub const server_name = "things3-mcp";
pub const server_version = "0.2.3";
const instructions = "Interact with the Things 3 task management app";

/// Newest first. We answer with the client's version when we know it,
/// otherwise with our newest.
const protocol_versions = [_][]const u8{ "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };

const ErrorCode = enum(i32) {
    parse_error = -32700,
    invalid_request = -32600,
    method_not_found = -32601,
    invalid_params = -32602,
};

/// Handles one message and writes the response line, if any, to `out`.
/// Notifications get no response.
pub fn handleMessage(ctx: *tools.Context, arena: Allocator, line: []const u8, out: *Writer) !void {
    const message = json.parseFromSliceLeaky(json.Value, arena, line, .{}) catch {
        return writeError(out, .null, .parse_error, "Parse error");
    };
    const object = switch (message) {
        .object => |o| o,
        else => return writeError(out, .null, .invalid_request, "Expected a JSON-RPC request object"),
    };
    const method = switch (object.get("method") orelse .null) {
        .string => |m| m,
        // A response to a request we never sent; nothing to do.
        else => return,
    };
    const id = object.get("id") orelse {
        std.log.debug("notification: {s}", .{method});
        return;
    };
    const params = object.get("params");

    if (std.mem.eql(u8, method, "initialize")) return initialize(out, id, params);
    if (std.mem.eql(u8, method, "ping")) return writeEmptyResult(out, id);
    if (std.mem.eql(u8, method, "tools/list")) return listTools(out, id);
    if (std.mem.eql(u8, method, "tools/call")) return callTool(ctx, arena, out, id, params);
    return writeError(out, id, .method_not_found, "Method not found");
}

fn initialize(out: *Writer, id: json.Value, params: ?json.Value) !void {
    var version: []const u8 = protocol_versions[0];
    if (params) |p| if (p == .object) if (p.object.get("protocolVersion")) |v| if (v == .string) {
        for (protocol_versions) |known| {
            if (std.mem.eql(u8, known, v.string)) version = known;
        }
    };

    var s: json.Stringify = .{ .writer = out };
    try beginResult(&s, id);
    try s.write(.{
        .protocolVersion = version,
        .capabilities = .{ .tools = .{ .listChanged = false } },
        .serverInfo = .{ .name = server_name, .version = server_version },
        .instructions = instructions,
    });
    try endResult(&s);
}

fn listTools(out: *Writer, id: json.Value) !void {
    var s: json.Stringify = .{ .writer = out };
    try beginResult(&s, id);
    try s.beginObject();
    try s.objectField("tools");
    try s.beginArray();
    for (tools.all) |tool| {
        try s.beginObject();
        try s.objectField("name");
        try s.write(tool.name);
        try s.objectField("description");
        try s.write(tool.description);
        try s.objectField("inputSchema");
        // The schemas are JSON literals checked by a unit test. Their line
        // breaks fall between tokens and must be dropped: stdio messages are
        // newline-delimited.
        try s.beginWriteRaw();
        var lines = std.mem.splitScalar(u8, tool.input_schema, '\n');
        while (lines.next()) |part| try out.writeAll(part);
        s.endWriteRaw();
        try s.endObject();
    }
    try s.endArray();
    try s.endObject();
    try endResult(&s);
}

fn callTool(ctx: *tools.Context, arena: Allocator, out: *Writer, id: json.Value, params: ?json.Value) !void {
    const p = switch (params orelse .null) {
        .object => |o| o,
        else => return writeError(out, id, .invalid_params, "tools/call requires params"),
    };
    const name = switch (p.get("name") orelse .null) {
        .string => |n| n,
        else => return writeError(out, id, .invalid_params, "tools/call requires a tool name"),
    };

    const arguments = p.get("arguments");
    const started: std.Io.Timestamp = .now(ctx.io, .awake);
    var text: Writer.Allocating = .init(arena);
    const result = try tools.call(ctx, arena, name, arguments, &text.writer) orelse {
        const msg = try arena.print("Unknown tool: {s}", .{name});
        try recordCall(ctx, arena, name, arguments, .{ .invalid_params = msg }, started);
        return writeError(out, id, .invalid_params, msg);
    };
    try recordCall(ctx, arena, name, arguments, switch (result) {
        .ok => .{ .ok = text.written() },
        .failed => .{ .tool_error = text.written() },
    }, started);

    var s: json.Stringify = .{ .writer = out };
    try beginResult(&s, id);
    try s.write(.{
        .content = &[_]struct { type: []const u8, text: []const u8 }{.{ .type = "text", .text = text.written() }},
        .isError = result == .failed,
    });
    try endResult(&s);
}

/// Appends one audit line for a tools/call (ADR 0002); never fails the call.
fn recordCall(ctx: *tools.Context, arena: Allocator, tool: []const u8, arguments: ?json.Value, outcome: audit.Outcome, started: std.Io.Timestamp) Allocator.Error!void {
    const audit_log = ctx.audit orelse return;
    const ms = started.durationTo(.now(ctx.io, .awake)).toMilliseconds();
    const now = std.Io.Timestamp.now(ctx.io, .real).toSeconds();
    audit_log.append(try audit.entry(arena, now, ms, tool, arguments, outcome));
}

fn beginResult(s: *json.Stringify, id: json.Value) !void {
    try s.beginObject();
    try s.objectField("jsonrpc");
    try s.write("2.0");
    try s.objectField("id");
    try s.write(id);
    try s.objectField("result");
}

fn endResult(s: *json.Stringify) !void {
    try s.endObject();
    try s.writer.writeByte('\n');
}

fn writeEmptyResult(out: *Writer, id: json.Value) !void {
    var s: json.Stringify = .{ .writer = out };
    try beginResult(&s, id);
    try s.write(.{});
    try endResult(&s);
}

fn writeError(out: *Writer, id: json.Value, code: ErrorCode, message: []const u8) !void {
    var s: json.Stringify = .{ .writer = out };
    try s.write(.{
        .jsonrpc = "2.0",
        .id = id,
        .@"error" = .{ .code = @backingInt(code), .message = message },
    });
    try out.writeByte('\n');
}

// ---------------------------------------------------------------------------

fn expectResponse(request: []const u8, expected_substrings: []const []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    var ctx: tools.Context = .{ .io = std.testing.io, .gpa = std.testing.allocator, .environ = &environ };
    defer ctx.deinit();

    var out: Writer.Allocating = .init(arena);
    try handleMessage(&ctx, arena, request, &out.writer);
    const response = out.written();
    // Exactly one message per line.
    try std.testing.expectEqual(@as(usize, 1), std.mem.countScalar(u8, response, '\n'));
    try std.testing.expect(std.mem.endsWith(u8, response, "\n"));
    for (expected_substrings) |needle| {
        if (std.mem.find(u8, response, needle) == null) {
            std.debug.print("missing {s} in {s}\n", .{ needle, response });
            return error.TestUnexpectedResult;
        }
    }
}

test "initialize negotiates the protocol version" {
    try expectResponse(
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}
    , &.{ "\"id\":1", "\"protocolVersion\":\"2025-03-26\"", "\"name\":\"things3-mcp\"" });
}

test "initialize advertises the server name and version" {
    try expectResponse(
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
    , &.{"\"serverInfo\":{\"name\":\"" ++ server_name ++ "\",\"version\":\"" ++ server_version ++ "\"}"});
}

test "tools/list includes every tool" {
    try expectResponse(
        \\{"jsonrpc":"2.0","id":"a","method":"tools/list"}
    , &.{ "\"id\":\"a\"", "\"name\":\"get_inbox\"", "\"name\":\"update_project\"", "\"inputSchema\":{\"type\":\"object\"" });
}

test "unknown methods and bad JSON produce errors" {
    try expectResponse(
        \\{"jsonrpc":"2.0","id":2,"method":"resources/list"}
    , &.{"-32601"});
    try expectResponse("{not json", &.{ "-32700", "\"id\":null" });
}

test "notifications get no response" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    var ctx: tools.Context = .{ .io = std.testing.io, .gpa = std.testing.allocator, .environ = &environ };
    var out: Writer.Allocating = .init(arena_state.allocator());
    try handleMessage(&ctx, arena_state.allocator(),
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
    , &out.writer);
    try std.testing.expectEqual(@as(usize, 0), out.written().len);
}

test "invalid tool arguments are reported as tool errors" {
    try expectResponse(
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"add_todo","arguments":{"title":"x","when":"later"}}}
    , &.{ "\"isError\":true", "'when' must be today, tomorrow, evening, anytime, someday or YYYY-MM-DD, got 'later'" });
}

test "every tools/call is appended to the audit log, unknown tools too" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(std.testing.io, &dir_buf);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.mem.printSentinel(&path_buf, "{s}/audit.log", .{dir_buf[0..dir_len]}, 0);

    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    var audit_log: audit.Log = .{ .path = path };
    var ctx: tools.Context = .{ .io = std.testing.io, .gpa = std.testing.allocator, .environ = &environ, .audit = &audit_log };
    defer ctx.deinit();

    var out: Writer.Allocating = .init(arena);
    try handleMessage(&ctx, arena,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_todo","arguments":{"title":"x","when":"later"}}}
    , &out.writer);
    try handleMessage(&ctx, arena,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"nope","arguments":{}}}
    , &out.writer);
    try handleMessage(&ctx, arena,
        \\{"jsonrpc":"2.0","id":3,"method":"ping"}
    , &out.writer);

    const got = try tmp.dir.readFileAlloc(std.testing.io, "audit.log", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(got);
    var lines = std.mem.splitScalar(u8, got, '\n');
    const first = lines.next().?;
    try std.testing.expect(std.mem.find(u8, first, "\"tool\":\"add_todo\",\"args\":{\"title\":\"x\",\"when\":\"later\"}") != null);
    try std.testing.expect(std.mem.find(u8, first, "\"outcome\":\"tool_error\",\"message\":\"Error: 'when' must be") != null);
    const second = lines.next().?;
    try std.testing.expect(std.mem.find(u8, second, "\"outcome\":\"invalid_params\",\"message\":\"Unknown tool: nope\"") != null);
    try std.testing.expectEqualStrings("", lines.next().?); // ping is not a tool call
    try std.testing.expect(lines.next() == null);
}
