# 2. Keep a local audit log of every tool call

- **Status:** Accepted
- **Date:** 2026-10-09

## Context

The server creates, changes, completes and deletes to-dos, projects, areas and
tags on the user's behalf. Nothing it did was recorded anywhere except the MCP
client's transcript, which belongs to the client, can be summarized away, and
does not exist for other clients. Things' own Logbook shows completions, not
who made them, and deleted areas and tags leave no trace at all. The user wants
a record of what the server did, as the sibling tp-imap-mcp keeps (its ADR
0023).

Options considered:

- **Log only changes.** Answers "did the MCP do this?" but not "what did it
  look at, and when?". Rejected, for parity with tp-imap-mcp.
- **Log every AppleScript and URL-scheme call.** Too low-level, and misses
  reads (which go to SQLite). Rejected.
- **Log every tool call, with list contents kept out.** One line per call at
  the single dispatch point (`mcp.callTool` → `tools.call`). Chosen.
- **Log to stderr.** Shared with other diagnostics and often discarded by MCP
  clients. Rejected.

## Decision

- Every `tools/call` with a tool name appends one JSON line to
  `$XDG_STATE_HOME/things3-mcp/audit.log`, falling back to
  `$HOME/.local/state/things3-mcp/audit.log` when `XDG_STATE_HOME` is unset or
  not absolute (XDG Base Directory spec). The directory is created with mode
  `0700`, the file with `0600`. Unknown tools are logged too; other requests
  (initialize, ping, tools/list) are not.
- A line holds: UTC timestamp, tool, arguments, outcome (`ok` /
  `invalid_params` / `tool_error` with its message), duration in ms, and the
  result:
  - for tools that change Things (`add_todo`, `add_project`, `update_todo`,
    `update_project`, `complete_items`, `uncomplete_items`, `delete_items`,
    `move_todos`, `add_tags`, `remove_tags`, `create_area`, `delete_areas`,
    `create_tag`, `delete_tags`) the result text itself;
  - for reads only its size in bytes, so the contents of the user's lists
    never reach the log.
- Arguments are logged in full (titles, notes and search queries included:
  the file is local and owner-only). Arrays over 10 items become
  `{"count", "first"}`; strings over 512 bytes are cut.
- The log rotates at 10 MB; `audit.log.1` and `audit.log.2` are kept.
- Writing is best effort: a log problem never fails a tool call; the first
  failure is reported once on stderr.
- On by default. `THINGS3_MCP_AUDIT=0` disables it;
  `THINGS3_MCP_AUDIT_FILE` (absolute path) moves it. An invalid value stops
  startup with a message. The startup line on stderr shows the path.
- The format and limits match tp-imap-mcp, so the same `grep`/`jq` habits
  work on both logs. There is no `account` field: this server has none.

## Consequences

- "Did the MCP do this?" is answered by `grep` over one file, with arguments
  and results for every change.
- The log holds to-do titles, notes and search queries, i.e. personal data at
  rest; it is owner-only and bounded at ~30 MB.
- Things' `show_item` is a read here: it returns item details and is logged by
  size only.
- A crash between the AppleScript call and the append loses that line; the log
  is a record of completed calls, not a write-ahead journal.
- The format is JSON Lines; changing field names later would break the user's
  own scripts, so additions should be new fields.
