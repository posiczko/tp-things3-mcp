<div align="center">

# ✅ things3-mcp

![Zig](https://img.shields.io/badge/Zig-0.17-F7A41D?style=for-the-badge&logo=zig&logoColor=white)
![macOS](https://img.shields.io/badge/macOS-Things_3-000000?style=for-the-badge&logo=apple&logoColor=white)
![MCP](https://img.shields.io/badge/MCP-stdio-6E56CF?style=for-the-badge)

**Let Claude (or any MCP client) read and manage your Things 3 to-dos: a single Zig binary with no runtime or dependencies.**

<a href="#-quick-start">Quick Start</a> · <a href="#-connect-a-client">Connect a Client</a> · <a href="#-what-to-ask">What to Ask</a> · <a href="#-tool-reference">Tool Reference</a> · <a href="#-audit-log">Audit Log</a> · <a href="#-troubleshooting">Troubleshooting</a>

<!-- Preview: add a screenshot or GIF of a client conversation here, e.g. docs/preview.png -->

</div>

---

## 💡 Concept

> Your task list belongs in the conversation. Ask "what's on my plate today?" or
> "file these meeting notes as to-dos in the Website project", and it happens in Things.

`things3-mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server
for [Things 3](https://culturedcode.com/things/). It is a Zig port of
[rossshannon/things3-mcp](https://github.com/rossshannon/things3-mcp) and keeps the
same 24 tools, with the same names and parameters. It adds 11 more for
batch changes, tag editing, Logbook search and managing areas and tags, modelled on
[urbanogardun/things3-mcp](https://github.com/urbanogardun/things3-mcp).

- **Reads** go straight to the Things SQLite database, opened **read-only** through
  macOS's built-in `libsqlite3`. They are fast, and work even when Things is closed.
- **Writes** go through AppleScript, the interface Things officially supports.
  Your text is passed to the script as arguments, never pasted into its source, so
  quotes, backslashes and emoji reach Things unchanged.
- **Checklists, headings, reminders and This Evening** aren't available in
  AppleScript, so those requests use Things' URL scheme instead. The server
  confirms each one in the database. See
  [ADR 0001](docs/adr/0001-things-url-scheme-for-features-applescript-lacks.md).

---

## ✨ Features

| Feature | Description |
|---------|-------------|
| 📥 Every built-in list | Inbox, Today, Upcoming, Anytime, Someday, Logbook, Trash |
| 🔎 Search | Full-text search, plus filters by status, dates, tag, area and type |
| ➕ Create | To-dos and projects with notes, schedule, deadline, tags, area and initial to-dos |
| ☑️ Checklists, headings, reminders | To-dos with checklists and reminder times, placed under headings; projects with headings; This Evening |
| ✏️ Update | Rename, reschedule, retag, move, complete, cancel or trash; clear notes, deadlines and start dates |
| 📚 Batch changes | Complete, reopen, trash or move many items in one call; add or remove tags without touching the others |
| 📖 Logbook search | Find finished items by text and completion-date range |
| 🏷️ Areas & tags | Create areas and (nested) tags; delete them with guards against collateral damage |
| 🎲 Random picks | "Give me 3 random things from Anytime" for reviews and inspiration |
| 🔒 Safe by design | Read-only database access; no string escaping to get wrong on writes |
| 📦 Single binary | ~0.8 MB, no Python, Node or package dependencies |

---

## 🚀 Quick Start

Requires **macOS**, **Things 3** and **Zig 0.17.0** (`brew install zig`).

```bash
cd tp-things3-mcp
zig build -Doptimize=safe          # → zig-out/bin/things3-mcp
zig build test                     # optional: run the unit tests
zig build install-local -Doptimize=safe   # optional: → $HOME/.local/bin/things3-mcp
zig build uninstall-local          # remove it again
zig build install-claude-desktop -Doptimize=safe  # or install-claude-code / install-chatgpt
zig build clean                    # remove zig-out and .zig-cache
```

Check that it talks MCP. This lists your areas without touching anything:

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_areas","arguments":{}}}' \
  | ./zig-out/bin/things3-mcp
```

You should get two JSON lines back. The second contains text such as
`Title: Work\nUUID: A4NstQgmdN3dRoZMjtys58`.

---

## 🔌 Connect a Client

### One command per client

Each of these builds the server, installs it to `~/.local/bin/things3-mcp`
(as `install-local` does) and registers it with one client:

| Client | Install | Remove | What it changes |
|--------|---------|--------|-----------------|
| Claude Desktop | `zig build install-claude-desktop -Doptimize=safe` | `zig build uninstall-claude-desktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Claude Code | `zig build install-claude-code -Doptimize=safe` | `zig build uninstall-claude-code` | runs `claude mcp add-json --scope user` |
| ChatGPT desktop / Codex CLI | `zig build install-chatgpt -Doptimize=safe` | `zig build uninstall-chatgpt` | `~/.codex/config.toml` (or `$CODEX_HOME/config.toml`) |

- The entry comes from [`config/mcp.json`](config/mcp.json). `@THINGS3_MCP@` is
  replaced by the installed binary's path. Add an `env` block there to have the
  installers pass [environment variables](#any-other-mcp-client) too.
- Other servers and settings in the client's file are kept. Running a target
  again updates the entry in place. Before a file is changed, its old version is
  saved next to it as `.bak`.
- Restart Claude Desktop or ChatGPT afterwards. Uninstalling a client leaves the
  binary in place; `zig build uninstall-local` removes it.

> [!NOTE]
> ChatGPT reads `~/.codex/config.toml` according to
> [OpenAI's MCP docs](https://learn.chatgpt.com/docs/extend/mcp), which it shares
> with the Codex CLI. If your version of the app doesn't pick the server up, add it
> under **Settings → MCP servers** (type **STDIO**, command
> `~/.local/bin/things3-mcp` as an absolute path).

[`config/mcp.example.json`](config/mcp.example.json) and
[`config/codex.example.toml`](config/codex.example.toml) show a complete entry
with every optional setting.

### By hand

Use the **absolute path** to the binary in every client. If you ran
`zig build install-local`, that is `$HOME/.local/bin/things3-mcp`; otherwise it is
`zig-out/bin/things3-mcp` inside your checkout.

#### Claude Code

```bash
claude mcp add things -- /Users/you/code/tp-things3-mcp/zig-out/bin/things3-mcp

# available in every project, not just this one:
claude mcp add --scope user things -- /Users/you/code/tp-things3-mcp/zig-out/bin/things3-mcp

claude mcp list          # should show: things ... ✓ Connected
claude mcp remove things # undo
```

Inside a session, `/mcp` shows the server's status and its tools. Restart any
session that was already open so it picks up the new server.

#### Claude Desktop

Open **Claude → Settings → Developer → Edit Config**, or edit
`~/Library/Application Support/Claude/claude_desktop_config.json` directly
(create it if it doesn't exist). Add the server, then quit Claude Desktop with ⌘Q
and reopen it:

```json
{
  "mcpServers": {
    "things": {
      "command": "/Users/you/code/tp-things3-mcp/zig-out/bin/things3-mcp"
    }
  }
}
```

If the file already has an `mcpServers` object, add `"things"` to it rather than
adding a second one. Once Claude Desktop restarts, the things tools appear under the
tools (🔨) menu in the message box. If they don't, check
`~/Library/Logs/Claude/mcp-server-things.log`.

#### ChatGPT desktop / Codex CLI

Add a table to `~/.codex/config.toml` (create it if it doesn't exist), then
restart ChatGPT:

```toml
[mcp_servers.things]
command = "/Users/you/.local/bin/things3-mcp"
```

### Any other MCP client

It is a standard **stdio** server: run the binary, write newline-delimited
JSON-RPC to its stdin and read responses from its stdout. Logs go to stderr.

<details>
<summary>⚙️ Environment variables</summary>

| Variable | Description | Required |
|----------|-------------|----------|
| `THINGSDB` | Full path to Things' `main.sqlite`. Only needed if auto-detection fails. | No |
| `HOME` | Used to locate the database under `~/Library/Group Containers/`, and the audit log under `~/.local/state/`. | Set by macOS |
| `XDG_STATE_HOME` | Base directory for the [audit log](#-audit-log) (default `~/.local/state`). | No |
| `THINGS3_MCP_AUDIT` | `0` turns the audit log off. | No |
| `THINGS3_MCP_AUDIT_FILE` | Absolute path for the audit log, overriding the XDG location. | No |

Pass it from Claude Desktop with an `env` block:

```json
{
  "mcpServers": {
    "things": {
      "command": "/Users/you/code/tp-things3-mcp/zig-out/bin/things3-mcp",
      "env": { "THINGSDB": "/Users/you/path/to/main.sqlite" }
    }
  }
}
```

</details>

> [!NOTE]
> The first time something is **created or changed**, macOS asks whether your client
> may control **Things3**. Click **Allow**. If you clicked Don't Allow, see
> [Troubleshooting](#-troubleshooting).
>
> **Changing** a to-do's checklist, heading or reminder also needs **Things →
> Settings → General → Enable Things URLs** switched on. The server reads the
> authorization token from Things' database itself, so there's nothing to copy.

---

## 💬 What to Ask

You don't call tools yourself; you talk to your assistant normally and it picks the
tools. Here are prompts that work well, grouped by job, with the tool calls they
typically produce.

### Daily planning

| You say | Tool calls |
|---------|-----------|
| "What's on my plate today?" | `get_today` |
| "Anything overdue?" | `search_advanced { "deadline": "past" }` |
| "What's coming up this week?" | `get_upcoming` |
| "Move *Call the bank* to today." | `search_todos { "query": "Call the bank" }` → `update_todo { "id": "…", "when": "today" }` |
| "Push everything tagged *Errand* to Saturday." | `get_tagged_items { "tag": "Errand" }` → `update_todo { "id": "…", "when": "2026-10-10" }` for each |
| "I did the three calls on my list, tick them off." | `search_todos { "query": "call" }` → `complete_items { "ids": ["…", "…", "…"] }` |
| "Drop the deadline on *Renew passport*." | `update_todo { "id": "…", "deadline": null }` |
| "Unschedule *Paint the fence*; I'll do it whenever." | `update_todo { "id": "…", "when": null }` |

### Capturing tasks

| You say | Tool calls |
|---------|-----------|
| "Remind me to renew my passport, deadline end of November." | `add_todo { "title": "Renew passport", "deadline": "2026-11-30" }` |
| "Add *Buy milk* for tomorrow, tagged Errand." | `add_todo { "title": "Buy milk", "when": "tomorrow", "tags": ["Errand"] }` |
| "Put *Draft Q4 budget* in my *Finance* project." | `add_todo { "title": "Draft Q4 budget", "list_title": "Finance" }` |
| "Turn these meeting notes into to-dos in the Website project: …" | several `add_todo` calls with `list_title: "Website"` |
| "Start a project *Kitchen remodel* in Home with steps: measure, get quotes, pick contractor." | `add_project { "title": "Kitchen remodel", "area_title": "Home", "todos": ["Measure", "Get quotes", "Pick contractor"] }` |
| "Packing list for the trip: passport, charger, adapters." | `add_todo { "title": "Pack for trip", "checklist_items": ["Passport", "Charger", "Adapters"] }` |
| "Remind me at 6:30pm today to call Mum." | `add_todo { "title": "Call Mum", "when": "today", "reminder_time": "18:30" }` |
| "Put *Read the contract* in this evening." | `add_todo { "title": "Read the contract", "when": "evening" }` |
| "Plan the wedding as a project with headings Venue, Guests and Food; under Venue: visit three places." | `add_project { "title": "Wedding", "headings": [{ "title": "Venue", "todos": ["Visit three places"] }, "Guests", "Food"] }` |
| "Add *Call the caterer* under the Food heading in the Wedding project." | `add_todo { "title": "Call the caterer", "list_title": "Wedding", "heading": "Food" }` |
| "Add *eggs* to the shopping checklist." | `update_todo { "id": "…", "append_checklist_items": ["Eggs"] }` |

### Reviewing and tidying

| You say | Tool calls |
|---------|-----------|
| "Clear my inbox: suggest where each item belongs." | `get_inbox`, `get_projects`, `get_areas` → `update_todo { "list_name": "…" }` |
| "Pick 5 random things from Anytime for me to review." | `get_random_anytime { "count": 5 }` |
| "Show my Someday list, just the ones about the garden." | `show_item { "id": "someday", "query": "garden" }` |
| "What did I finish this week?" | `get_logbook { "period": "1w" }` |
| "When did I last finish anything about taxes in September?" | `search_logbook { "query": "tax", "from_date": "2026-09-01", "to_date": "2026-09-30" }` |
| "Mark everything in my inbox about the move as *Waiting For*." | `search_todos { "query": "move" }` → `add_tags { "item_ids": [...], "tags": ["Waiting For"] }` |
| "Take the *Next* tag off everything in the Website project." | `get_todos { "project_uuid": "…" }` → `remove_tags { "item_ids": [...], "tags": ["Next"] }` |
| "File all the inbox items about the garden under the Garden project." | `get_inbox` → `move_todos { "ids": [...], "list_name": "Garden" }` |
| "Which projects do I have in Work, including finished ones?" | `get_projects { "area_title": "Work", "include_completed": true }` |
| "Set up an area called *Side projects*." | `create_area { "title": "Side projects" }` |
| "Make a *Calls* tag under *Errand*." | `create_tag { "title": "Calls", "parent_title": "Errand" }` |
| "I don't use the *Someday-maybe* tag any more, delete it." | `delete_tags { "names": ["Someday-maybe"] }` |
| "Get rid of the empty *Old* area." | `get_areas` → `delete_areas { "ids": ["…"] }` |
| "What have I added in the last 3 days?" | `get_recent { "period": "3d" }` |
| "Mark the *Kitchen remodel* project done." | `get_projects` → `update_project { "id": "…", "completed": true }` |
| "Throw away *Old idea* and *Older idea*." | `delete_items { "ids": ["…", "…"] }` |

> [!TIP]
> Area and project names must match exactly. If you're not sure of a name, ask
> "what areas do I have?" first; the assistant will call `get_areas`.

---

## 🧰 Tool Reference

All tools return plain text. Failures come back with MCP's `isError: true`. The
message starts with `Error:`, except for batch tools that changed some items but
not others, which list what failed (see [Batch changes](#-tool-reference)).

### Formats used by many tools

| Parameter | Accepts | Examples |
|-----------|---------|----------|
| `when` | `today`, `tomorrow`, `evening` (This Evening), `anytime`, `someday`, or a date. `evening` works for to-dos and new projects, not `update_project`. | `"today"`, `"2026-12-24"` |
| `reminder_time` | `HH:MM`, 24-hour, on the day given by `when` | `"18:30"` |
| `deadline` | A date | `"2026-11-30"` |
| `period` | Number + `d` / `w` / `m` / `y` (a month counts as 30 days, a year as 365) | `"3d"`, `"2w"`, `"1m"`, `"1y"` |
| Lists: `tags`, `todos`, `checklist_items`, `filter_tags`, `ids`, `item_ids`, `names` | An array of strings. A JSON-encoded array or a comma-separated string also works, so a single ID can be passed as a plain string. | `["Errand", "Home"]` |
| Date filters (`search_advanced`) | A date with an optional `<` `<=` `>` `>=` `=` prefix, or `future` / `past` | `"<=2026-10-31"`, `"past"` |

Dates are always `YYYY-MM-DD` and are checked: `2026-02-30` is rejected.

### What an item looks like

Every list tool returns items in this layout, separated by `---`:

```text
Title: Renew passport
UUID: 5aM6uuTMFxMzAHRXwh39p8
Type: to-do
Status: incomplete
List: Anytime
Start Date: 2026-10-08
Reminder: 18:30
Deadline: 2026-11-30
Notes: Photos are in the drawer
Project: Admin
Heading: Documents
Tags: Errand, Next
Checklist:
  ✓ Find old passport
  □ Book photo appointment
```

Lines with no value are omitted. The `UUID` is what you pass as `id` to the update
tools. Things stores *scheduled* items under Someday with a start date, which is why
something due to start tomorrow shows `List: Someday` plus a `Start Date`.

<details>
<summary>📋 <b>Lists</b>: get_inbox, get_today, get_upcoming, get_anytime, get_someday, get_logbook, get_trash</summary>

| Tool | Parameters | Returns |
|------|-----------|---------|
| `get_inbox` | none | Incomplete to-dos in the Inbox |
| `get_today` | none | What Things shows under Today, including overdue items and started Someday items |
| `get_upcoming` | none | Items scheduled for a future date |
| `get_anytime` | none | Everything in Anytime (can be long; prefer search) |
| `get_someday` | none | Unscheduled Someday items |
| `get_logbook` | `period` (default `"7d"`), `limit` (default `50`) | Completed items, newest first |
| `get_trash` | none | Trashed items |

```jsonc
// What did I complete in the last two weeks? (latest 10)
{ "name": "get_logbook", "arguments": { "period": "2w", "limit": 10 } }
```

Empty lists answer with a sentence rather than an error, for example
`No items found in Inbox` or `No items due today`.

</details>

<details>
<summary>🎲 <b>Random samples</b>: get_random_inbox, get_random_anytime, get_random_todos</summary>

| Tool | Parameters |
|------|-----------|
| `get_random_inbox` | `count` (default `5`) |
| `get_random_anytime` | `count` (default `5`); may include projects |
| `get_random_todos` | `count` (default `5`), `project_uuid` (optional) |

```jsonc
{ "name": "get_random_todos", "arguments": { "project_uuid": "W9gbT2svx2Tw7MfwmGkXjG", "count": 3 } }
```

</details>

<details>
<summary>🗂️ <b>Projects, areas, tags</b>: get_todos, get_projects, get_areas, get_tags, get_tagged_items</summary>

| Tool | Parameters | Returns |
|------|-----------|---------|
| `get_todos` | `project_uuid` (optional) | Incomplete to-dos, from one project if given (including those under its headings) |
| `get_projects` | `include_items`, `include_completed` (both default `false`), `area_id` / `area_title` | Active projects (or also completed and canceled ones), optionally from one area; with items, their task titles |
| `get_areas` | `include_items` (default `false`) | All areas; with items, their projects and tasks |
| `get_tags` | `include_items` (default `false`) | All tags with shortcuts and, for nested tags, a `Parent:` line; with items, tagged to-dos |
| `get_tagged_items` | `tag` (required) | Incomplete to-dos carrying that tag |

```jsonc
{ "name": "get_areas", "arguments": { "include_items": true } }
```

```text
Title: Home
UUID: A4NstQgmdN3dRoZMjtys58

Projects:
- Kitchen remodel
- Garden

Tasks:
- Renew passport
```

</details>

<details>
<summary>🔎 <b>Search</b>: search_todos, search_items, search_advanced, get_recent, show_item</summary>

| Tool | Parameters | Notes |
|------|-----------|-------|
| `search_todos` | `query` (required) | Matches title, notes and area name (case-insensitive for ASCII letters) |
| `search_items` | `query` (required) | Same search, worded for all item types |
| `search_advanced` | `status`, `start_date`, `deadline`, `tag`, `area` (UUID), `type` | All optional and combined with AND. `status` defaults to `incomplete`, `type` to `to-do` |
| `get_recent` | `period` (required) | Items created in that period, newest first |
| `show_item` | `id` (required), `query`, `filter_tags` | One item by UUID, or a list by name |

**`search_advanced` examples**

```jsonc
// Overdue and still open
{ "name": "search_advanced", "arguments": { "deadline": "past" } }

// Due by the end of October, tagged Work
{ "name": "search_advanced", "arguments": { "deadline": "<=2026-10-31", "tag": "Work" } }

// Projects that started before this year
{ "name": "search_advanced", "arguments": { "type": "project", "start_date": "<2026-01-01" } }

// Everything I cancelled in one area
{ "name": "search_advanced", "arguments": { "status": "canceled", "area": "A4NstQgmdN3dRoZMjtys58" } }
```

**`show_item` examples**

```jsonc
// A single to-do, project (with its tasks), area (with contents) or tag
{ "name": "show_item", "arguments": { "id": "5aM6uuTMFxMzAHRXwh39p8" } }

// A built-in list: inbox, today, upcoming, anytime, someday, logbook, trash
{ "name": "show_item", "arguments": { "id": "today" } }

// A list narrowed by text and tags (items must carry every listed tag)
{ "name": "show_item", "arguments": { "id": "anytime", "query": "call", "filter_tags": ["Errand"] } }
```

</details>

<details>
<summary>➕ <b>Create</b>: add_todo, add_project</summary>

#### `add_todo`

| Parameter | Required | Description |
|-----------|----------|-------------|
| `title` | ✅ | Title |
| `notes` | | Notes; newlines are kept |
| `when` | | `today` / `tomorrow` / `evening` 🔗 / `anytime` / `someday` / `YYYY-MM-DD` |
| `deadline` | | `YYYY-MM-DD` |
| `tags` | | Array of existing tag names |
| `list_id` | | UUID of a project or area (wins over `list_title`) |
| `list_title` | | Exact project or area name |
| `checklist_items` | | Up to 100 checklist item titles 🔗 |
| `heading` | | Title of a heading in the destination project 🔗 |
| `reminder_time` | | `HH:MM` reminder on the `when` day 🔗 |

🔗 These parameters, and `when: "evening"`, go through Things' URL scheme. Names are checked first: an unknown project, area,
heading or tag is an error rather than being silently ignored.

```jsonc
// Simplest: lands in the Inbox
{ "name": "add_todo", "arguments": { "title": "Call the dentist" } }

// Fully specified
{
  "name": "add_todo",
  "arguments": {
    "title": "Prepare \"Q4 review\" slides",
    "notes": "Use last quarter's deck\nAsk Sam for numbers",
    "when": "2026-10-20",
    "deadline": "2026-10-24",
    "tags": ["Work", "Next"],
    "list_title": "Quarterly planning"
  }
}
```

```text
✅ Successfully created todo: Prepare "Q4 review" slides (ID: QCsMFyApjjSp9Bhz9HdVk6) in Project: Quarterly planning
```

```jsonc
// With a checklist, under a heading, with a reminder at 18:45 today
{
  "name": "add_todo",
  "arguments": {
    "title": "Prepare the launch",
    "list_title": "Website",
    "heading": "Phase 1",
    "checklist_items": ["Write copy", "Check links", "Publish"],
    "when": "today",
    "reminder_time": "18:45"
  }
}
```

> [!WARNING]
> Without any 🔗 parameter, a `list_title` / `list_id` that matches no project or
> area doesn't stop the to-do being created; it stays in the Inbox. The reply's
> `in …` part tells you where it actually went.

#### `add_project`

| Parameter | Required | Description |
|-----------|----------|-------------|
| `title` | ✅ | Title |
| `notes`, `when`, `deadline`, `tags` | | As for `add_todo` (`when: "evening"` 🔗 works; there's no `reminder_time`) |
| `area_id` / `area_title` | | Area to create it in (`area_id` wins) |
| `todos` | | Titles of to-dos to create inside the project, in order (above any headings) |
| `headings` | | Headings to create 🔗: each a title, or `{ "title": …, "todos": [...] }` with to-dos under it |

```jsonc
{
  "name": "add_project",
  "arguments": {
    "title": "Kitchen remodel",
    "area_title": "Home",
    "deadline": "2027-03-31",
    "todos": ["Measure the room", "Get three quotes", "Pick a contractor"]
  }
}
```

```text
✅ Successfully created project: Kitchen remodel (ID: 6KiuqRZWuNvJEdJCH1gXgN) in Area: Home
```

```jsonc
// With headings, and to-dos under one of them
{
  "name": "add_project",
  "arguments": {
    "title": "Website relaunch",
    "todos": ["Kick-off meeting"],
    "headings": [
      { "title": "Design", "todos": ["Wireframes", "Visual design"] },
      "Build",
      "Launch"
    ]
  }
}
```

</details>

<details>
<summary>✏️ <b>Update</b>: update_todo, update_project</summary>

Only the fields you pass are changed. Empty strings are ignored; pass `null`
for `notes`, `deadline` or `when` to clear them.

#### `update_todo`

| Parameter | Description |
|-----------|-------------|
| `id` ✅ | To-do UUID |
| `title` | Rename |
| `notes` | Replace the notes; `null` clears them |
| `when` | Reschedule; `null` moves it to Anytime, clearing the start date |
| `deadline` | Set a deadline; `null` removes it |
| `tags` | Replace all tags; `[]` removes them |
| `completed` | `true` completes; `false` reopens |
| `canceled` | `true` cancels; `false` reopens |
| `list_id` | Move into a project or area by UUID |
| `list_name` | Move to `Inbox`, `Today`, `Anytime`, `Someday`, `Trash`, or a project or area by exact name |
| `checklist_items` | Replace the checklist; `[]` clears it 🔗 |
| `append_checklist_items` | Add checklist items at the end 🔗 |
| `heading` | Move under a heading in the current project, or in the project given by `list_id` 🔗 |
| `reminder_time` | `HH:MM` reminder on the `when` day, or on the current start date 🔗 |

🔗 These, and `when: "evening"`, need **Enable Things URLs** (Things → Settings →
General). They're applied first; if Things ignores them, the reply says so and
nothing else is changed.

```jsonc
// Reschedule and retag
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "when": "tomorrow", "tags": ["Errand"] } }

// Tick it off
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "completed": true } }

// Move into a project
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "list_name": "Kitchen remodel" } }

// Add to the checklist and set a reminder on the to-do's start date
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "append_checklist_items": ["Eggs"], "reminder_time": "17:00" } }

// Move under another heading of its project
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "heading": "Phase 2" } }

// Remove the deadline and the notes
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "deadline": null, "notes": null } }

// Delete (moves to Things' Trash, recoverable until you empty it)
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "list_name": "Trash" } }
```

#### `update_project`

| Parameter | Description |
|-----------|-------------|
| `id` ✅ | Project UUID |
| `title`, `notes`, `when`, `deadline`, `tags`, `completed`, `canceled` | As for `update_todo`, except that `when` doesn't accept `evening` |
| `list_name` | `Today`, `Anytime`, `Someday` or `Trash` (takes precedence over `when`) |
| `area_id` / `area_title` | Move to another area |

```jsonc
{ "name": "update_project", "arguments": { "id": "6KiuqRZWuNvJEdJCH1gXgN", "area_title": "Work", "list_name": "Someday" } }
```

Projects can't go to the Inbox or Logbook. To log a project, complete it:

```text
Error: Projects cannot be moved to Inbox or Logbook. To move to Logbook, mark the project as completed instead.
```

</details>

<details>
<summary>📚 <b>Batch changes</b>: complete_items, uncomplete_items, delete_items, move_todos, add_tags, remove_tags</summary>

Each of these takes several IDs and changes them all in one AppleScript run.
`ids` / `item_ids` also accept a single ID as a plain string.

| Tool | Parameters | Works on |
|------|-----------|----------|
| `complete_items` | `ids` | To-dos and projects |
| `uncomplete_items` | `ids` | To-dos and projects (reopens completed or canceled ones) |
| `delete_items` | `ids` | To-dos and projects (moves them to the Trash) |
| `move_todos` | `ids`, plus `list_id` or `list_name` (as in `update_todo`) | To-dos only |
| `add_tags` | `item_ids`, `tags` | To-dos and projects; keeps their existing tags |
| `remove_tags` | `item_ids`, `tags` | To-dos and projects; keeps their other tags |

```jsonc
{ "name": "complete_items", "arguments": { "ids": ["JojgToDs6S28akyZjgtf1Z", "5un84Q5DE1LsJZoQ8aBNN8"] } }
{ "name": "move_todos", "arguments": { "ids": ["JojgToDs6S28akyZjgtf1Z"], "list_name": "Someday" } }
{ "name": "add_tags", "arguments": { "item_ids": ["JojgToDs6S28akyZjgtf1Z", "6vRkLyRXKJ6umDHDfmep2G"], "tags": ["Waiting For"] } }
```

```text
✅ Completed 2 items
```

Items that can't be changed don't stop the others. The reply lists them, and the
result is marked as an error:

```text
Moved 2 of 3 items. Failed:
- 6vRkLyRXKJ6umDHDfmep2G: is a project; this tool only takes to-dos
```

> [!NOTE]
> `add_tags` and `remove_tags` only accept tags that already exist (see `get_tags`),
> so a misspelled tag is reported instead of applied.
> Completing a project leaves its open to-dos open, and moving an open to-do into a
> completed project reopens the project. Both are Things' own behaviour.

</details>

<details>
<summary>📖 <b>Logbook search</b>: search_logbook</summary>

`search_logbook` takes these parameters, all optional:

| Parameter | Description |
|-----------|-------------|
| `query` | Text in the title, notes or area name |
| `from_date` / `to_date` | Completion-date range, inclusive (`YYYY-MM-DD`) |
| `limit` | 1–1000, default 100 |

Returns completed **and canceled** items, newest first, as the Things Logbook does.
(`get_logbook` is the quick "last N days" view and lists completed items only.)

```jsonc
// What did I wrap up in the first week of October?
{ "name": "search_logbook", "arguments": { "from_date": "2026-10-01", "to_date": "2026-10-07" } }

// Everything about the garden I ever finished, latest 20
{ "name": "search_logbook", "arguments": { "query": "garden", "limit": 20 } }
```

</details>

<details>
<summary>🏷️ <b>Areas and tags</b>: create_area, delete_areas, create_tag, delete_tags</summary>

| Tool | Parameters | Notes |
|------|-----------|-------|
| `create_area` | `title` | Refuses a title that already exists |
| `delete_areas` | `ids`, `force` (default `false`) | Refuses areas that still contain to-dos or projects unless `force` is `true` |
| `create_tag` | `title`, `parent_id` or `parent_title` | Refuses a title that already exists; the parent must exist |
| `delete_tags` | `names`, `force` (default `false`) | Refuses tags with child tags unless `force` is `true` |

```jsonc
{ "name": "create_area", "arguments": { "title": "Side projects" } }
{ "name": "create_tag", "arguments": { "title": "Calls", "parent_title": "Errand" } }
{ "name": "delete_tags", "arguments": { "names": ["Calls"] } }
{ "name": "delete_areas", "arguments": { "ids": ["SfFU1HzMDt6HtciD6kSkTM"], "force": true } }
```

```text
✅ Created tag: Calls (ID: JyF6ke4iHC2W24UjoP4xFX) under Errand
Deleted 0 of 1 items. Failed:
- Errand: has child tags that would be deleted too (Calls); pass force: true to delete them all
```

> [!CAUTION]
> Deleting areas and tags is **permanent**; there is no Trash for them.
> - Deleting an area moves its to-dos and projects to the Trash, and they lose their
>   area, so restoring them doesn't bring the area back.
> - Deleting a tag removes it from every item, and deletes its child tags too.
>
> That's why both tools refuse these cases unless you pass `force: true`.

</details>

### Errors you might see

| Message | Meaning |
|---------|---------|
| `Error: 'when' must be today, tomorrow, evening, anytime, someday or YYYY-MM-DD, got 'later'` | An argument failed validation; nothing was changed |
| `Error: Invalid project UUID 'abc'` | No project with that UUID |
| `Error: Unknown tag 'Urgnet'. Use get_tags to list existing tags.` | `add_tags`, `remove_tags`, or a 🔗 request got a tag that doesn't exist |
| `Error: No heading 'Design' in that project` | `heading` didn't match a heading in the destination project |
| `Error: 'reminder_time' needs a day: also pass 'when' …` | A reminder needs `when` set to a day (or, for `update_todo`, an existing start date) |
| `Error: No project or area titled 'Webiste'. …` | A 🔗 request named a project or area that doesn't exist |
| `Completed 2 of 3 items. Failed: …` | A batch tool changed some items; the listed ones were skipped |
| `Error: Area 'Home' already exists (ID: …)` | `create_area` / `create_tag` won't make duplicates |
| `Error: List/Project/Area not found - Garden` | `list_name` matched nothing; the to-do wasn't moved |
| `Error: Things3 got an error: Can’t get to do id "…"` | The UUID doesn't exist (or belongs to a project; use `update_project`) |
| `Error: Things app is not running. Open Things 3 and try again.` | Writes need Things open; reads don't |
| `Error: could not open the Things database at …` | See `THINGSDB` and Troubleshooting below |

---

## 🛠️ Talking to It by Hand

Handy for scripting or for debugging a client setup. Each request is one line;
each response is one line.

```bash
BIN=./zig-out/bin/things3-mcp
call() {  # usage: call <tool> '<json arguments>'
  printf '%s\n' \
    '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' \
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}" \
  | "$BIN" 2>/dev/null | tail -n 1 | python3 -c 'import json,sys; r=json.load(sys.stdin)["result"]; print(r["content"][0]["text"])'
}

call get_today '{}'
call search_todos '{"query":"passport"}'
call get_logbook '{"period":"1w","limit":5}'
call add_todo '{"title":"Water the plants","when":"tomorrow"}'
```

List every tool and its JSON Schema:

```bash
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  | ./zig-out/bin/things3-mcp 2>/dev/null | python3 -m json.tool | less
```

---

## 📜 Audit Log

Every tool call is appended as one JSON line to
`~/.local/state/things3-mcp/audit.log` (`$XDG_STATE_HOME/things3-mcp/` if you
set it). The file is readable only by you, rotates at 10 MB, and keeps two old
files (`audit.log.1`, `audit.log.2`).

```json
{"ts":"2026-10-09T08:12:03Z","tool":"add_todo","args":{"title":"Water the plants","when":"tomorrow"},"outcome":"ok","result":"✅ Successfully created todo: Water the plants (ID: …) in Inbox","ms":412}
{"ts":"2026-10-09T08:12:09Z","tool":"get_today","args":{},"outcome":"ok","result":{"bytes":1834},"ms":6}
```

- **Changes** (add, update, complete, delete, move, tag, area and tag
  management) are logged with their arguments and their result.
- **Reads** are logged with their arguments, but only the result's size, so
  your lists' contents aren't copied into the log.
- Failed calls carry `"outcome":"tool_error"` and the error message.

```bash
# what did the MCP delete or complete?
grep -E '"tool":"(delete_|complete_)' ~/.local/state/things3-mcp/audit.log
# every change, readable
grep -vE '"tool":"(get_|search_|show_)' ~/.local/state/things3-mcp/audit.log | jq .
```

Turn it off with `THINGS3_MCP_AUDIT=0`, or move it with
`THINGS3_MCP_AUDIT_FILE=/absolute/path`. See
[ADR 0002](docs/adr/0002-audit-log-of-tool-calls.md).

---

## 🩺 Troubleshooting

<details>
<summary><b>Reads work, but every write fails or nothing happens</b></summary>

macOS blocked AppleScript access. Open **System Settings → Privacy & Security →
Automation**, find your client (Claude, Terminal, iTerm, …) and enable **Things3**
under it. If the entry isn't listed, reset the prompt and try again:

```bash
tccutil reset AppleEvents
```

</details>

<details>
<summary><b>"could not open the Things database"</b></summary>

1. Open Things once so its database exists.
2. Find the file:
   ```bash
   ls ~/Library/Group\ Containers/JLMPQHK86H.com.culturedcode.ThingsMac/ThingsData-*/Things\ Database.thingsdatabase/main.sqlite
   ```
3. If your client can't read that folder, give it **Full Disk Access** (System
   Settings → Privacy & Security), or set `THINGSDB` to the path above.

</details>

<details>
<summary><b>"Things didn't apply the checklist, heading or reminder change"</b></summary>

Changing these goes through Things' URL scheme, which Things only accepts when
**Things → Settings → General → Enable Things URLs** is on. Switch it on and try
again. If it was already on, the to-do may already have had exactly those values.

</details>

<details>
<summary><b>The client says the server failed to start</b></summary>

- Use an absolute path to the binary, not `~` or a relative path.
- Run the Quick Start check by hand; any problem is printed to stderr.
- Rebuild after pulling changes: `zig build -Doptimize=safe`.

</details>

<details>
<summary><b>A new to-do landed in the Inbox instead of my project</b></summary>

The project or area name didn't match exactly (case and punctuation included).
Ask for `get_projects` / `get_areas` and use the exact title, or pass `list_id`.

</details>

---

## 🏗️ Tech Stack

| Layer | Technology |
|-------|-----------|
| Language | Zig 0.17 (`std.Io`, `std.json`, `std.process`) |
| Protocol | MCP over stdio, JSON-RPC 2.0 (protocol versions 2024-11-05 through 2025-11-25) |
| Reads | System `libsqlite3`, with hand-written `extern` bindings and a read-only connection |
| Writes | AppleScript via `/usr/bin/osascript`, with values passed as `argv` |
| Checklists, headings, reminders | Things URL scheme via `open -g`, confirmed in the database |

<details>
<summary>📁 Project structure</summary>

```
tp-things3-mcp/
├── build.zig           # links system sqlite3; run / test / install-* steps
├── build.zig.zon
├── config/
│   ├── mcp.json            # server entry the install-<client> steps register
│   ├── mcp.example.json    # every option, Claude Desktop format
│   └── codex.example.toml  # every option, ChatGPT / Codex format
├── tools/
│   └── mcp_config.zig  # merges the entry into a client's config (build-time)
└── src/
    ├── main.zig        # stdio loop
    ├── mcp.zig         # JSON-RPC / MCP protocol
    ├── tools.zig       # tool table, argument parsing, handlers
    ├── things_db.zig   # queries against the Things database
    ├── sqlite.zig      # libsqlite3 bindings
    ├── format.zig      # text rendering
    ├── applescript.zig # create / update via osascript
    ├── audit.zig       # audit log of tool calls
    └── url_scheme.zig  # things:/// URLs for checklists, headings, reminders
docs/adr/               # architecture decision records
```

</details>

<details>
<summary>🔀 Differences from the Python reference</summary>

- `add_project` with `todos` puts them inside the project; the reference creates them in the Inbox.
- Text is passed through unchanged. The reference turns `+` and `%20` into spaces, which mangles titles like "C++".
- Invalid `when`, `deadline`, `period` and list names are reported instead of silently ignored.
- `tags: []` clears tags; `completed: false` / `canceled: false` reopen an item.
- `search_advanced` applies `start_date` as a date filter and honours `type`.
- `show_item` applies `query` and `filter_tags` to built-in lists.
- To-dos under a project heading show their project and heading.
- Failures set `isError` in the MCP result.

</details>

---

## 🗺️ Roadmap

- [x] All 24 tools from the reference server
- [x] Read-only SQLite access, argv-based AppleScript writes
- [x] Batch changes, tag add/remove and Logbook search (from urbanogardun/things3-mcp)
- [x] Clear notes, deadlines and start dates (`null`)
- [x] Create and delete areas and tags
- [x] Checklists, headings, reminders and This Evening (URL scheme, ADR 0001)
- [x] Unit tests for dates, formatting, argument parsing, URL building and the protocol
- [ ] Rename areas and tags
- [ ] Reminders and This Evening for `update_project`

---

## 🤝 Contributing

Fork → `feature/name` → PR. Run `zig fmt src build.zig` and `zig build test` before submitting.

Git hooks guard against leaking credentials. Install them once per clone:

```sh
brew install prek gitleaks actionlint zizmor
prek install          # pre-commit and pre-push, per .pre-commit-config.yaml
prek run --all-files  # optional: check the whole tree now
```

On commit, [gitleaks](https://github.com/gitleaks/gitleaks) scans the staged diff, private keys and env files are refused, and files over 512 KB are flagged. On push, gitleaks scans the whole history, and actionlint and zizmor check any GitHub Actions workflows for mistakes and security problems.

---

## 📄 License

Pawel Osiczko.
<!-- No LICENSE file yet: add one and state it here (MIT is the usual choice for code). -->
