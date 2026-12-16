# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

An MCP server for Things 3 on macOS. It is a single Zig 0.17.1 binary
(`things3-mcp`) that speaks JSON-RPC 2.0 over stdio and has no package
dependencies. It links only the system `libsqlite3`, through hand-written
`extern` declarations in `src/sqlite.zig`, with no headers and no translate-c.
`README.md` is the user-facing reference for every tool's arguments and output.

## Commands

```sh
zig build -Doptimize=safe            # builds zig-out/bin/things3-mcp
zig build test                       # server tests and tools/mcp_config.zig tests
zig fmt src tools build.zig          # run before every change
zig build install-local -Doptimize=safe   # copies the binary to ~/.local/bin/things3-mcp

# One test, or a group, by name substring (the server module only):
zig test src/main.zig -lc -lsqlite3 --test-filter "isBuiltinList"
```

`zig build test` does not pass a filter through. Use the `zig test` form above
when you want to run only some tests.

You can drive the server by hand by piping JSON lines to it. Send `initialize`
first, then `tools/call`. The README's "Verify by hand" section
shows how. Read-only tools such as `get_areas` are safe to run against
the user's real Things data. Write tools (`add_*`, `update_*`, `delete_*`,
`complete_*` and so on) change the user's actual Things database. Don't run
them unless the user asks.

## Architecture

Request flow: `main.zig` reads one line from stdin, then `mcp.handleMessage`
handles the JSON-RPC. For `tools/call` it runs `tools.call`, which looks the
tool up in `tools.all` and runs its handler. Each message gets a fresh arena,
reset between lines. `mcp.zig` records every `tools/call` in the audit log
(`audit.zig`, ADR 0002). Logging is best effort and never fails a call.

The server uses three backends. Which one a handler uses is the main design
decision in this codebase:

- **Reads** use `things_db.zig`, a read-only SQLite connection that is opened
  lazily by `Context.database()`. This lets the server start when Things has
  never been run. The schema mapping and the semantics of the Inbox, Today,
  Upcoming and other lists follow the Python `things.py` library.
- **Writes** use `applescript.zig`. User values never go into the script
  source. `Script.arg()` registers each value as an `osascript` argument and
  returns `(item N of argv)`. Keep this invariant: never build AppleScript by
  string interpolation.
- **Checklists, headings, reminder times and This Evening** use
  `url_scheme.zig` (`things:///…` opened with `open -g`), because AppleScript
  can't set them (ADR 0001). The URL call returns nothing, so `tools.zig`
  checks the database to confirm the result. For creations, `pollCreated`
  matches the title and creation time. For updates, `pollChanged` waits until
  the row's `fingerprint` changes. Both poll every 100 ms for up to 5 s.
  Updates through the URL scheme need the auth token that Things stores in its
  database (`db.authToken`).

How `tools.zig` is organised:

- Each tool is a `Tool` entry in `pub const all`. An entry has a name, a
  description, the JSON Schema as a string literal, and a handler with the
  signature `fn(ctx, arena, *Args, out) !Result`.
- Handlers write plain text to `out`. Errors work like this:
  - Return `error.Reported` after you have written an `Error: …` message
    yourself.
  - Call `args.fail(...)` for invalid input. It returns
    `error.InvalidArgument`, and `call()` prints the message.
  - Any other error is turned into a generic failure message.

  A `.failed` result makes `isError: true` in the MCP reply.
- `Args` is deliberately forgiving. It accepts arrays sent as JSON strings or
  comma-separated lists, and numbers or booleans sent as strings, and it treats
  empty strings as absent. `Args.isNull` tells an explicit `null` (meaning
  "clear this field" in the update tools) apart from an absent argument.
- A test checks that every `input_schema` is valid JSON.

## Conventions and gotchas

- **Compatibility with the reference server.** 24 tools keep the names and
  parameters of rossshannon/things3-mcp. The intentional differences are
  listed in README → "Differences from the reference server". If you change
  behaviour, update that list. Replies say "to-do", not "todo". Successful
  write results begin with `✅`.
- **Adding a tool.** Add its handler and its entry in `all`. If it changes
  Things, also add its name to `changing_tools` in `audit.zig`. Read tools are
  logged with only the size of their result, so the contents of the user's
  lists never reach the log. Then document the tool in the README, including
  the tool count in Features, and add its name to the smoke test in
  `.github/workflows/ci.yml`.
- **New source files.** Add a reference to the `test {}` block in `main.zig`
  so their tests run.
- **Version number.** It appears in `build.zig.zon`, `mcp.server_version` and the
  badge at the top of the README. Change all three together. `zig build` checks
  the first two, and CI checks the badge.
- **Releases.** Pushing a `v*` tag runs `release.yml`, which needs a
  `CHANGELOG.md` section for that version.
- **Environment variables.** The server reads `THINGSDB`, `XDG_STATE_HOME`,
  `THINGS3_MCP_AUDIT` and `THINGS3_MCP_AUDIT_FILE`. An invalid audit setting
  stops the server at startup.
- **ADRs.** Significant decisions go in `docs/adr/` as numbered ADRs, following
  the format of the existing ones.
- **Commit hooks.** prek runs gitleaks and `zig fmt --check`, refuses env files and flags files over
  512 KB. The server needs no secrets or env file.
