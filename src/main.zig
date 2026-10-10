//! Things 3 MCP server. Speaks MCP over stdio; logs go to stderr.

const std = @import("std");
const mcp = @import("mcp.zig");
const tools = @import("tools.zig");
const audit = @import("audit.zig");

pub const std_options: std.Options = .{
    .log_level = .info,
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    var ctx: tools.Context = .{ .io = io, .gpa = gpa, .environ = init.environ_map };
    defer ctx.deinit();

    var diag_buf: [256]u8 = undefined;
    var diag: std.Io.Writer = .fixed(&diag_buf);
    const audit_path = audit.path(init.arena.allocator(), init.environ_map, &diag) catch |err| switch (err) {
        error.InvalidConfig => {
            std.log.err("{s}", .{diag.buffered()});
            std.process.exit(1);
        },
        error.OutOfMemory => return err,
    };
    var audit_log: audit.Log = undefined;
    if (audit_path) |path| {
        audit_log = .{ .path = path };
        // A missing directory only means unlogged calls; Log.append warns once.
        audit.makePath(gpa, std.fs.path.dirname(path) orelse "/") catch {};
        ctx.audit = &audit_log;
    }

    var in_buf: [64 * 1024]u8 = undefined;
    var stdin = std.Io.File.stdin().reader(io, &in_buf);
    var out_buf: [64 * 1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);

    // Messages can exceed the read buffer, so lines are gathered into a
    // growable buffer.
    var line: std.Io.Writer.Allocating = .init(gpa);
    defer line.deinit();

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();

    std.log.info("{s} {s} ready on stdio; audit: {s}", .{ mcp.server_name, mcp.server_version, audit_path orelse "off" });

    while (true) {
        line.clearRetainingCapacity();
        _ = stdin.interface.streamDelimiter(&line.writer, '\n') catch |err| switch (err) {
            error.EndOfStream => if (line.written().len == 0) break,
            else => return err,
        };
        // Skip the delimiter; at end of stream there is none.
        stdin.interface.toss(@min(stdin.interface.bufferedLen(), 1));

        const message = std.mem.trim(u8, line.written(), " \t\r\n");
        if (message.len == 0) continue;

        _ = arena_state.reset(.retain_capacity);
        respond(&ctx, arena_state.allocator(), message, &stdout.interface) catch |err| switch (err) {
            // The client closed its end of the pipe; nobody is listening.
            error.WriteFailed => break,
            else => return err,
        };
    }
}

fn respond(ctx: *tools.Context, arena: std.mem.Allocator, message: []const u8, out: *std.Io.Writer) !void {
    try mcp.handleMessage(ctx, arena, message, out);
    try out.flush();
}

test {
    _ = @import("sqlite.zig");
    _ = @import("things_db.zig");
    _ = @import("format.zig");
    _ = @import("applescript.zig");
    _ = @import("url_scheme.zig");
    _ = audit;
    _ = tools;
    _ = mcp;
}
