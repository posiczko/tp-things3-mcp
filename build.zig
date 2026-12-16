const std = @import("std");

// The server advertises `server_version` to clients, so it has to match the
// package version. A mismatch fails every `zig build` command.
comptime {
    const package = @import("build.zig.zon").version;
    const advertised = @import("src/mcp.zig").server_version;
    if (!std.mem.eql(u8, package, advertised)) {
        @compileError("version mismatch: build.zig.zon has " ++ package ++ ", but server_version in src/mcp.zig is " ++ advertised);
    }
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    // macOS ships libsqlite3 in the SDK; the handful of functions we need are
    // declared by hand in src/sqlite.zig, so no headers or translate-c step.
    root_module.linkSystemLibrary("sqlite3", .{});

    const exe = b.addExecutable(.{
        .name = "things3-mcp",
        .root_module = root_module,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the MCP server on stdio").dependOn(&run_cmd.step);

    const tests = b.addTest(.{ .root_module = root_module });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);

    // `install` is taken by the default step (which honours --prefix), so the
    // fixed-destination copy gets its own name.
    const home = b.graph.environ_map.get("HOME") orelse @panic("HOME is not set");
    const bin_dir = b.pathJoin(&.{ home, ".local", "bin" });

    const make_bin_dir = b.addSystemCommand(&.{ "mkdir", "-p", bin_dir });
    make_bin_dir.has_side_effects = true;

    const copy_exe = b.addSystemCommand(&.{ "install", "-m", "755" });
    copy_exe.addFileArg(exe.getEmittedBin());
    copy_exe.addArg(b.pathJoin(&.{ bin_dir, exe.name }));
    copy_exe.has_side_effects = true;
    copy_exe.step.dependOn(&make_bin_dir.step);
    b.step("install-local", "Install the server into $HOME/.local/bin").dependOn(&copy_exe.step);

    const remove_exe = b.addSystemCommand(&.{ "rm", "-f", b.pathJoin(&.{ bin_dir, exe.name }) });
    remove_exe.has_side_effects = true;
    b.step("uninstall-local", "Remove the server from $HOME/.local/bin").dependOn(&remove_exe.step);

    addClientSteps(b, home, b.pathJoin(&.{ bin_dir, exe.name }), &copy_exe.step, test_step);

    const remove_outputs = b.addSystemCommand(&.{ "rm", "-rf", "zig-out", ".zig-cache" });
    remove_outputs.setCwd(b.path("."));
    remove_outputs.has_side_effects = true;
    b.step("clean", "Remove zig-out and the local .zig-cache").dependOn(&remove_outputs.step);
}

/// install-<client> / uninstall-<client> steps that register the server from
/// config/mcp.json with each MCP client. Installing first runs install-local,
/// so the client always points at $HOME/.local/bin/things3-mcp.
fn addClientSteps(b: *std.Build, home: []const u8, installed_bin: []const u8, install_local: *std.Build.Step, test_step: *std.Build.Step) void {
    const helper = b.addExecutable(.{
        .name = "mcp_config",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/mcp_config.zig"),
            .target = b.graph.host,
        }),
    });
    const template = b.path("config/mcp.json");

    const helper_tests = b.addTest(.{ .root_module = helper.root_module });
    test_step.dependOn(&b.addRunArtifact(helper_tests).step);

    // Claude Desktop: mcpServers in its JSON config.
    const desktop_config = b.pathJoin(&.{ home, "Library", "Application Support", "Claude", "claude_desktop_config.json" });
    const desktop = b.addRunArtifact(helper);
    desktop.addArg("install-json");
    desktop.addFileArg(template);
    desktop.addArgs(&.{ installed_bin, desktop_config });
    desktop.has_side_effects = true;
    desktop.step.dependOn(install_local);
    b.step("install-claude-desktop", "Install the server and add it to Claude Desktop (restart Claude afterwards)").dependOn(&desktop.step);

    const desktop_off = b.addRunArtifact(helper);
    desktop_off.addArg("uninstall-json");
    desktop_off.addFileArg(template);
    desktop_off.addArg(desktop_config);
    desktop_off.has_side_effects = true;
    b.step("uninstall-claude-desktop", "Remove the server from Claude Desktop's config").dependOn(&desktop_off.step);

    // Claude Code: through its own CLI, at user scope. add-json refuses to
    // overwrite, so any previous registration is removed first.
    const code = b.addSystemCommand(&.{
        "/bin/sh", "-c",
        \\set -e
        \\command -v claude >/dev/null || { echo "claude (Claude Code) is not on PATH" >&2; exit 1; }
        \\name=$("$0" name "$1")
        \\claude mcp remove --scope user "$name" >/dev/null 2>&1 || true
        \\claude mcp add-json --scope user "$name" "$("$0" entry "$1" "$2")"
    });
    code.addArtifactArg(helper);
    code.addFileArg(template);
    code.addArg(installed_bin);
    code.has_side_effects = true;
    code.step.dependOn(install_local);
    b.step("install-claude-code", "Install the server and register it with Claude Code (user scope)").dependOn(&code.step);

    const code_off = b.addSystemCommand(&.{
        "/bin/sh", "-c",
        \\set -e
        \\command -v claude >/dev/null || { echo "claude (Claude Code) is not on PATH" >&2; exit 1; }
        \\claude mcp remove --scope user "$("$0" name "$1")"
    });
    code_off.addArtifactArg(helper);
    code_off.addFileArg(template);
    code_off.has_side_effects = true;
    b.step("uninstall-claude-code", "Unregister the server from Claude Code (user scope)").dependOn(&code_off.step);

    // ChatGPT desktop app (and Codex CLI): [mcp_servers.*] in config.toml.
    const codex_home = b.graph.environ_map.get("CODEX_HOME") orelse b.pathJoin(&.{ home, ".codex" });
    const codex_config = b.pathJoin(&.{ codex_home, "config.toml" });
    const chatgpt = b.addRunArtifact(helper);
    chatgpt.addArg("install-toml");
    chatgpt.addFileArg(template);
    chatgpt.addArgs(&.{ installed_bin, codex_config });
    chatgpt.has_side_effects = true;
    chatgpt.step.dependOn(install_local);
    b.step("install-chatgpt", "Install the server and add it to ChatGPT/Codex (~/.codex/config.toml)").dependOn(&chatgpt.step);

    const chatgpt_off = b.addRunArtifact(helper);
    chatgpt_off.addArg("uninstall-toml");
    chatgpt_off.addFileArg(template);
    chatgpt_off.addArg(codex_config);
    chatgpt_off.has_side_effects = true;
    b.step("uninstall-chatgpt", "Remove the server from ChatGPT/Codex's config.toml").dependOn(&chatgpt_off.step);
}
