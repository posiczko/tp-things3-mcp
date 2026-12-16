<div align="center">

# things3-mcp

![Version](https://img.shields.io/badge/Version-0.2.3-1565C0?style=for-the-badge)
![Zig](https://img.shields.io/badge/Zig-0.17.1-F7A41D?style=for-the-badge&logo=zig&logoColor=white)
![SQLite](https://img.shields.io/badge/SQLite-macOS_system_library-003B57?style=for-the-badge&logo=sqlite&logoColor=white)
![MCP](https://img.shields.io/badge/MCP-stdio-6E56CF?style=for-the-badge)
![macOS](https://img.shields.io/badge/macOS-Things_3-000000?style=for-the-badge&logo=apple&logoColor=white)
![Read and write](https://img.shields.io/badge/Access-read_and_write-C62828?style=for-the-badge)
![License](https://img.shields.io/badge/License-MIT-lightgrey?style=for-the-badge)

**An MCP server that lets Claude and other AI clients read and change your Things 3 to-dos, projects, areas and tags.**

<a href="#quick-start">Quick Start</a> · <a href="#features">Features</a> · <a href="#tools-at-a-glance">Tools</a> · <a href="#tool-reference">Reference</a> · <a href="#limitations">Limitations</a> · <a href="#troubleshooting">Troubleshooting</a>

</div>

<!-- Preview image or GIF goes here once one exists. -->

## Concept

> Plan, capture and tidy your to-dos in plain language, and have the changes
> made in Things itself.

`things3-mcp` is a [Model Context Protocol](https://modelcontextprotocol.io)
(MCP) server for [Things 3](https://culturedcode.com/things/) on macOS. An MCP
client such as Claude Code, Claude Desktop or ChatGPT starts it, and through it
reads and changes your to-dos, projects, areas and tags. The server is a single
Zig binary of about 0.8 MB with no runtime and no package dependencies.

> [!NOTE]
> The server itself makes no network requests. The **client** you connect it to
> does: what a tool returns goes to that client and to the AI model behind it.

> [!IMPORTANT]
> This server can change and delete items in your Things database, and deleting
> areas and tags is permanent. Back up your Things data first.
>
> **Use it at your own risk.** There is no warranty of any kind, express or
> implied. See the [Disclaimer](#disclaimer).

## Support This Project

If you find this project helpful, consider supporting its development:

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/posiczko)

## Features

| Feature | Description |
|---------|-------------|
| 35 tools | Built-in lists, search, Logbook search, random samples, creating and updating items, batch changes, and managing areas and tags |
| Reads without Things running | Reads query the Things database directly, on a read-only connection |
| Text arrives unchanged | Values are passed to AppleScript as arguments and never inserted into the script source |
| Checklists, headings, reminders and This Evening | Set through the Things URL scheme, then confirmed in the database |
| Batch changes | Complete, reopen, delete, move or tag several items in one call; an item that fails does not stop the others |
| Guarded deletes | Deleting an area that still has items, or a tag with child tags, needs `force` |
| Repeating items | Listed and marked, and protected from changes that would affect every future occurrence |
| Forgiving arguments | Lists, numbers and booleans sent as strings are accepted; invalid dates and values are reported |
| Compatible tool names | 24 tools keep the names and parameters of [rossshannon/things3-mcp](https://github.com/rossshannon/things3-mcp) |
| Audit log | Every tool call is logged locally; for reads, only the size of the result |
| One small binary | No Node, no Python, no package dependencies; uses the SQLite that ships with macOS |
| One-step client setup | Build steps register the server with Claude Code, Claude Desktop and ChatGPT/Codex |

## Quick Start

From the repository root, with Zig 0.17.1 installed:

```bash
zig build install-claude-code -Doptimize=safe
```

Then start a **new** Claude Code session and ask "What's on my plate today?"

<details>
<summary>Other clients, and what the command does</summary>

- `install-claude-code` builds the server, copies it to
  `~/.local/bin/things3-mcp` and registers it with Claude Code at user scope
  under the name `things`.
- For Claude Desktop use `zig build install-claude-desktop -Doptimize=safe`,
  and for ChatGPT desktop or the Codex CLI
  `zig build install-chatgpt -Doptimize=safe`.
- The first time a tool changes something, macOS asks whether the client may
  control Things3. Choose Allow.
- See [Client configuration](#client-configuration) for details and for
  registering by hand.

</details>

## Contents

- [Requirements](#requirements)
- [Download a release](#download-a-release)
- [Build and install](#build-and-install)
- [Client configuration](#client-configuration)
- [Using the server](#using-the-server)
- [Tools at a glance](#tools-at-a-glance)
- [Tool reference](#tool-reference)
- [Error messages](#error-messages)
- [Environment variables](#environment-variables)
- [Audit log](#audit-log)
- [Privacy and security](#privacy-and-security)
- [How it works](#how-it-works)
- [Limitations](#limitations)
- [Troubleshooting](#troubleshooting)
- [Verify by hand](#verify-by-hand)
- [Development](#development)
- [Contributing](#contributing)
- [Design decisions](#design-decisions)
- [Differences from the reference server](#differences-from-the-reference-server)
- [Credits](#credits)
- [Disclaimer](#disclaimer)
- [License](#license)

## Requirements

- macOS with Things 3 installed
- Zig 0.17.1 to build (`brew install zig`)
- For the `install-claude-code` step, the `claude` command on `PATH`

## Download a release

[Releases](https://github.com/posiczko/tp-things3-mcp/releases) have a built
binary for Apple Silicon Macs with macOS 15 or newer, so you don't need Zig.
Download the `.tar.gz` and `SHA256SUMS` into the same folder, then run this
there:

```bash
shasum -a 256 -c SHA256SUMS          # must say OK
mkdir things3-mcp
tar -xzf things3-mcp-*-macos-arm64.tar.gz -C things3-mcp
mkdir -p ~/.local/bin
cp things3-mcp/things3-mcp ~/.local/bin/
xattr -d com.apple.quarantine ~/.local/bin/things3-mcp
```

The binary is not notarized by Apple, so macOS may refuse to open it. The
`xattr` line removes the mark that macOS puts on downloaded files, which is what
triggers the block. Run it only after the checksum says `OK`. If it answers
`No such xattr`, the mark was not there and nothing needs doing.

Then register the server with your client, as in
[Manual configuration](#manual-configuration). The `zig build install-…` steps
need a checkout of the source.

## Build and install

Run these from the repository root.

| Command | Effect |
|---------|--------|
| `zig build -Doptimize=safe` | Builds `zig-out/bin/things3-mcp` |
| `zig build test` | Runs the unit tests of the server and of the configuration helper |
| `zig build run` | Builds and runs the server on stdio |
| `zig build install-local -Doptimize=safe` | Copies the binary to `$HOME/.local/bin/things3-mcp` |
| `zig build uninstall-local` | Removes it from `$HOME/.local/bin` |
| `zig build install-claude-desktop -Doptimize=safe` | Installs the binary and registers it with a client; see [Install steps](#install-steps) |
| `zig build clean` | Removes `zig-out` and `.zig-cache` |

## Client configuration

### Install steps

Each install step builds the server, copies it to `~/.local/bin/things3-mcp` (as
`install-local` does) and registers it with one client.

| Client | Install | Remove | What it changes |
|--------|---------|--------|-----------------|
| Claude Desktop | `zig build install-claude-desktop -Doptimize=safe` | `zig build uninstall-claude-desktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Claude Code | `zig build install-claude-code -Doptimize=safe` | `zig build uninstall-claude-code` | Runs `claude mcp add-json --scope user` |
| ChatGPT desktop and Codex CLI | `zig build install-chatgpt -Doptimize=safe` | `zig build uninstall-chatgpt` | `~/.codex/config.toml`, or `$CODEX_HOME/config.toml` |

- The registered entry comes from [`config/mcp.json`](config/mcp.json).
  `@THINGS3_MCP@` is replaced by the path of the installed binary. To have the
  install steps pass [environment variables](#environment-variables), add an
  `env` object to that file.
- Other servers and settings in the client's file are kept. Running a step again
  updates the entry in place. Before an existing file is changed, its previous
  contents are saved next to it with a `.bak` suffix.
- Restart Claude Desktop or ChatGPT afterwards.
- Removing a client registration leaves the binary in place.
  `zig build uninstall-local` removes the binary.

[`config/mcp.example.json`](config/mcp.example.json) and
[`config/codex.example.toml`](config/codex.example.toml) show a complete entry
with every optional setting.

According to [OpenAI's MCP documentation](https://learn.chatgpt.com/docs/extend/mcp),
the ChatGPT desktop app reads `~/.codex/config.toml`, which it shares with the
Codex CLI. If your version of the app does not pick the server up, add it under
Settings > MCP servers with type STDIO and the absolute path of the binary as
the command.

### Manual configuration

Use the absolute path of the binary in every client. After
`zig build install-local` that is `$HOME/.local/bin/things3-mcp`; otherwise it
is `zig-out/bin/things3-mcp` inside your checkout.

#### Claude Code

```bash
claude mcp add things -- /Users/you/.local/bin/things3-mcp

# Register for every project instead of only the current one:
claude mcp add --scope user things -- /Users/you/.local/bin/things3-mcp

claude mcp list          # lists "things" as connected
claude mcp remove things
```

Inside a session, `/mcp` shows the server's status and its tools. Sessions that
were already open need a restart to see the new server.

#### Claude Desktop

Open Settings > Developer > Edit Config, or edit
`~/Library/Application Support/Claude/claude_desktop_config.json` directly, and
create the file if it does not exist. Add the server, then quit and reopen
Claude Desktop.

```json
{
  "mcpServers": {
    "things": {
      "command": "/Users/you/.local/bin/things3-mcp"
    }
  }
}
```

If the file already has an `mcpServers` object, add the `"things"` entry to it
and do not create a second object. If the tools do not appear after the restart,
check `~/Library/Logs/Claude/mcp-server-things.log`.

#### ChatGPT desktop and Codex CLI

Add a table to `~/.codex/config.toml`, creating the file if it does not exist,
then restart ChatGPT.

```toml
[mcp_servers.things]
command = "/Users/you/.local/bin/things3-mcp"
```

#### Other clients

The server is a standard stdio MCP server. Start the binary, write
newline-delimited JSON-RPC 2.0 messages to its stdin and read responses from its
stdout. Diagnostics go to stderr. It implements `initialize`, `ping`,
`tools/list` and `tools/call`.

### macOS and Things permissions

- **Automation.** The first time a tool creates or changes something, macOS asks
  whether the client application may control Things3. Choose Allow. If you
  declined, see [Troubleshooting](#troubleshooting).
- **Things URLs.** Changing the checklist, heading or reminder of an existing
  to-do, or moving it to This Evening, requires Things > Settings > General >
  Enable Things URLs. The server reads the authorization token from the Things
  database, so there is no token to configure.
- **Database access.** If the client cannot read the Things group container,
  grant it Full Disk Access or set `THINGSDB`.

## Using the server

1. Start a new client session. A Claude Code session that was already open does
   not see a newly registered server. In Claude Code, `/mcp` shows the server's
   status and its tools.
2. Ask in plain language; the client picks the tool.
3. Keep Things open if you want to change anything. Reads work without it.

Users do not call tools directly. The client's model chooses the tools from the
request. The tables below show requests and the tool calls they typically
produce. `<id>` stands for a UUID returned by an earlier call.

### Daily planning

| Request | Tool calls |
|---------|------------|
| "What's on my plate today?" | `get_today` |
| "Anything overdue?" | `search_advanced { "deadline": "past" }` |
| "What's coming up this week?" | `get_upcoming` |
| "Move *Call the bank* to today." | `search_todos { "query": "Call the bank" }`, then `update_todo { "id": "<id>", "when": "today" }` |
| "Push everything tagged *Errand* to Saturday." | `get_tagged_items { "tag": "Errand" }`, then `update_todo { "id": "<id>", "when": "2026-10-10" }` for each item |
| "I made the three calls on my list; mark them done." | `search_todos { "query": "call" }`, then `complete_items { "ids": ["<id>", "<id>", "<id>"] }` |
| "Drop the deadline on *Renew passport*." | `update_todo { "id": "<id>", "deadline": null }` |
| "Unschedule *Paint the fence*." | `update_todo { "id": "<id>", "when": null }` |

### Capturing tasks

| Request | Tool calls |
|---------|------------|
| "Remind me to renew my passport, deadline end of November." | `add_todo { "title": "Renew passport", "deadline": "2026-11-30" }` |
| "Add *Buy milk* for tomorrow, tagged Errand." | `add_todo { "title": "Buy milk", "when": "tomorrow", "tags": ["Errand"] }` |
| "Put *Draft Q4 budget* in my *Finance* project." | `add_todo { "title": "Draft Q4 budget", "list_title": "Finance" }` |
| "Turn these meeting notes into to-dos in the Website project." | Several `add_todo` calls with `"list_title": "Website"` |
| "Start a project *Kitchen remodel* in Home with steps: measure, get quotes, pick contractor." | `add_project { "title": "Kitchen remodel", "area_title": "Home", "todos": ["Measure", "Get quotes", "Pick contractor"] }` |
| "Packing list for the trip: passport, charger, adapters." | `add_todo { "title": "Pack for trip", "checklist_items": ["Passport", "Charger", "Adapters"] }` |
| "Remind me at 6:30pm today to call Mum." | `add_todo { "title": "Call Mum", "when": "today", "reminder_time": "18:30" }` |
| "Put *Read the contract* in this evening." | `add_todo { "title": "Read the contract", "when": "evening" }` |
| "Plan the wedding as a project with headings Venue, Guests and Food; under Venue: visit three places." | `add_project { "title": "Wedding", "headings": [{ "title": "Venue", "todos": ["Visit three places"] }, "Guests", "Food"] }` |
| "Add *Call the caterer* under the Food heading in the Wedding project." | `add_todo { "title": "Call the caterer", "list_title": "Wedding", "heading": "Food" }` |
| "Add *eggs* to the shopping checklist." | `update_todo { "id": "<id>", "append_checklist_items": ["Eggs"] }` |

### Reviewing and tidying

| Request | Tool calls |
|---------|------------|
| "Clear my inbox: suggest where each item belongs." | `get_inbox`, `get_projects`, `get_areas`, then `update_todo { "id": "<id>", "list_name": "<name>" }` |
| "Pick 5 random things from Anytime for me to review." | `get_random_anytime { "count": 5 }` |
| "Show my Someday list, only the items about the garden." | `show_item { "id": "someday", "query": "garden" }` |
| "What did I finish this week?" | `get_logbook { "period": "1w" }` |
| "What did I finish about taxes in September?" | `search_logbook { "query": "tax", "from_date": "2026-09-01", "to_date": "2026-09-30" }` |
| "Mark everything about the move as *Waiting For*." | `search_todos { "query": "move" }`, then `add_tags { "item_ids": [...], "tags": ["Waiting For"] }` |
| "Take the *Next* tag off everything in the Website project." | `get_todos { "project_uuid": "<id>" }`, then `remove_tags { "item_ids": [...], "tags": ["Next"] }` |
| "File the inbox items about the garden under the Garden project." | `get_inbox`, then `move_todos { "ids": [...], "list_name": "Garden" }` |
| "Which projects do I have in Work, including finished ones?" | `get_projects { "area_title": "Work", "include_completed": true }` |
| "Set up an area called *Side projects*." | `create_area { "title": "Side projects" }` |
| "Make a *Calls* tag under *Errand*." | `create_tag { "title": "Calls", "parent_title": "Errand" }` |
| "Delete the *Someday-maybe* tag." | `delete_tags { "names": ["Someday-maybe"] }` |
| "Delete the empty *Old* area." | `get_areas`, then `delete_areas { "ids": ["<id>"] }` |
| "What have I added in the last 3 days?" | `get_recent { "period": "3d" }` |
| "Mark the *Kitchen remodel* project done." | `get_projects`, then `update_project { "id": "<id>", "completed": true }` |
| "Throw away *Old idea* and *Older idea*." | `delete_items { "ids": ["<id>", "<id>"] }` |
| "Show me the Wedding project." | `get_projects`, then `show_item { "id": "<id>" }`, which lists the to-dos under their headings |
| "What headings does the Wedding project have?" | `search_advanced { "type": "heading", "project_uuid": "<id>" }` |

Area, project and tag names must match exactly, including case and punctuation.
`get_areas`, `get_projects` and `get_tags` return the exact names.

### Johnny.Decimal

A shout-out to [Johnny.Decimal](https://johnnydecimal.com), a system for
organising your life with short numeric IDs, which integrates nicely with this
server. Put the IDs in your area, project and to-do titles, such as
`12.34 Car insurance`, and you can ask your client to "show everything open for
12.34" or "add *Renew the policy* to 12.34". If your client can also read your
JDex (the Johnny.Decimal index), it can look up the right ID there and use it to
find or file the matching items in Things.

## Tools at a glance

These tools read and change nothing:

| Tool | Answers |
|---|---|
| [`get_inbox`](#built-in-lists) | What is in the Inbox? |
| [`get_today`](#built-in-lists) | What is in Today, overdue items included? |
| [`get_upcoming`](#built-in-lists) | What is scheduled for a future date? |
| [`get_anytime`](#built-in-lists) | What is in Anytime? |
| [`get_someday`](#built-in-lists) | What is in Someday without a start date? |
| [`get_logbook`](#built-in-lists) | What was completed recently? |
| [`get_trash`](#built-in-lists) | What is in the Trash? |
| [`get_random_inbox`](#random-samples) | A few random Inbox to-dos |
| [`get_random_anytime`](#random-samples) | A few random Anytime items |
| [`get_random_todos`](#random-samples) | A few random to-dos, optionally from one project |
| [`get_todos`](#projects-areas-and-tags) | Which to-dos are open, in all or in one project? |
| [`get_projects`](#projects-areas-and-tags) | Which projects are there? |
| [`get_areas`](#projects-areas-and-tags) | Which areas are there? |
| [`get_tags`](#projects-areas-and-tags) | Which tags are there? |
| [`get_tagged_items`](#projects-areas-and-tags) | Which to-dos carry this tag? |
| [`search_todos`](#search) | Which open items contain this text? |
| [`search_items`](#search) | The same search as `search_todos` |
| [`search_advanced`](#search) | Which items match this status, date, deadline, tag, area, project and type? |
| [`get_recent`](#search) | What was created recently? |
| [`show_item`](#search) | What is in this item or built-in list? |
| [`search_logbook`](#logbook-search) | Which completed or canceled items match this text and date range? |

These tools change your Things data:

| Tool | Effect |
|---|---|
| [`add_todo`](#add_todo) | Creates a to-do |
| [`add_project`](#add_project) | Creates a project, with to-dos and headings |
| [`update_todo`](#update_todo) | Changes, moves, completes or cancels a to-do |
| [`update_project`](#update_project) | Changes, moves, completes or cancels a project |
| [`complete_items`](#batch-changes) | Completes to-dos and projects |
| [`uncomplete_items`](#batch-changes) | Reopens completed or canceled items |
| [`delete_items`](#batch-changes) | Moves to-dos and projects to the Trash |
| [`move_todos`](#batch-changes) | Moves to-dos to a list, project or area |
| [`add_tags`](#batch-changes) | Adds tags to items, keeping the existing ones |
| [`remove_tags`](#batch-changes) | Removes tags from items |
| [`create_area`](#managing-areas-and-tags) | Creates an area |
| [`delete_areas`](#managing-areas-and-tags) | Deletes areas, permanently |
| [`create_tag`](#managing-areas-and-tags) | Creates a tag |
| [`delete_tags`](#managing-areas-and-tags) | Deletes tags, permanently |

Which one to reach for:

- **What to do now:** `get_today`.
- **Finding an item by its text:** `search_todos`. For anything already
  finished, use `search_logbook`.
- **Overdue items, or a filter on dates, tags or areas:** `search_advanced`.
- **One project with its headings:** `show_item`.
- **The same change to several items:** the batch tools, not one update per item.
- **Exact names for a move or a tag:** `get_projects`, `get_areas` and
  `get_tags`.

## Tool reference

### Argument formats

| Parameter | Accepts | Examples |
|-----------|---------|----------|
| `when` | `today`, `tomorrow`, `evening` (This Evening), `anytime`, `someday`, or a date. `update_project` does not accept `evening`. | `"today"`, `"2026-12-24"` |
| `reminder_time` | `HH:MM` in 24-hour time, on the day given by `when` | `"18:30"` |
| `deadline` | A date | `"2026-11-30"` |
| `period` | A number followed by `d`, `w`, `m` or `y`. A month counts as 30 days and a year as 365. | `"3d"`, `"2w"`, `"1m"`, `"1y"` |
| Lists: `tags`, `todos`, `checklist_items`, `append_checklist_items`, `filter_tags`, `ids`, `item_ids`, `names` | An array of strings. A JSON-encoded array or a comma-separated string is also accepted, so a single ID can be passed as a plain string. | `["Errand", "Home"]` |
| Date filters in `search_advanced` | A date, optionally prefixed by `<`, `<=`, `>`, `>=` or `=`; or `future` (after today) or `past` (today or earlier) | `"<=2026-10-31"`, `"past"` |

Dates are always `YYYY-MM-DD` and are validated against the calendar, so
`2026-02-30` is rejected.

Clients sometimes send numbers and booleans as strings; `"5"` and `"true"` are
accepted where an integer or boolean is expected. An empty string is treated as
an absent argument.

### Item layout

Tools that return items use this layout, with items separated by a line
containing `---`:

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

Lines without a value are omitted. Finished items also have a `Completed:` line
with the local date and time, and items that belong to an area have an `Area:`
line. The `UUID` is the value to pass as `id` to the update tools.

Things stores scheduled items in Someday with a start date. An item due to start
tomorrow therefore shows `List: Someday` together with a `Start Date`.

Things stores a repeating to-do or project as a template, and copies each
occurrence from it. Templates are returned by `get_todos`, `get_projects`, the
searches, `get_recent`, `get_tagged_items`, `get_trash` and `show_item`, with
the line `Repeating: yes`; lists of titles add `(repeating)`. The current
occurrence, if there is one, is listed separately. Templates are left out of the
other built-in lists and the random samples, and have no `Deadline:` line.

### Results and errors

All tools return plain text. A failed call has `isError: true` in the MCP result,
and its text starts with `Error:`. The exception is a batch tool that changed
some items and not others: it reports the counts and lists the items that failed
(see [Batch changes](#batch-changes)).

An empty result is not an error. The tool returns a sentence such as
`No items found in Inbox` or `No items due today`.

A call to a tool name that does not exist is answered with JSON-RPC error
`-32602`.

The text of successful write results begins with a check-mark character, for
example `✅ Successfully created to-do: …`. The examples below reproduce the
server's output exactly.

### Built-in lists

| Tool | Parameters | Returns |
|------|------------|---------|
| `get_inbox` | none | Incomplete to-dos in the Inbox |
| `get_today` | none | The contents of Today in Things, including overdue items and Someday items whose start date has arrived |
| `get_upcoming` | none | Items scheduled for a future date |
| `get_anytime` | none | Everything in Anytime. This can be long; a search is usually a better choice. |
| `get_someday` | none | Someday items without a start date |
| `get_logbook` | `period` (default `"7d"`), `limit` (default `50`) | Completed items, newest first |
| `get_trash` | none | Trashed items |

```jsonc
// Items completed in the last two weeks, at most 10
{ "name": "get_logbook", "arguments": { "period": "2w", "limit": 10 } }
```

`get_logbook` lists completed items only. Use
[`search_logbook`](#logbook-search) to include canceled items.

### Random samples

| Tool | Parameters | Returns |
|------|------------|---------|
| `get_random_inbox` | `count` (default `5`) | A random sample of Inbox to-dos |
| `get_random_anytime` | `count` (default `5`) | A random sample of Anytime; may include projects |
| `get_random_todos` | `count` (default `5`), `project_uuid` (optional) | A random sample of incomplete to-dos, from one project if given |

```jsonc
{ "name": "get_random_todos", "arguments": { "project_uuid": "W9gbT2svx2Tw7MfwmGkXjG", "count": 3 } }
```

### Projects, areas and tags

| Tool | Parameters | Returns |
|------|------------|---------|
| `get_todos` | `project_uuid` (optional) | Incomplete to-dos; with `project_uuid`, those in that project, including the ones under its headings |
| `get_projects` | `include_items`, `include_completed` (both default `false`), `area_id` or `area_title` | Open projects, optionally from one area. `include_completed` adds completed and canceled projects. `include_items` adds the titles of each project's open to-dos. `area_id` takes priority over `area_title`. |
| `get_areas` | `include_items` (default `false`) | All areas; with `include_items`, the titles of their open projects and to-dos |
| `get_tags` | `include_items` (default `false`) | All tags with their keyboard shortcut and, for nested tags, a `Parent:` line; with `include_items`, the titles of open to-dos carrying each tag |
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

In `show_item`, a project's to-dos are grouped as Things shows them: to-dos without a heading first, then each
heading with its to-dos. Headings without open to-dos are listed too.

```text
Title: Kitchen remodel
UUID: W9gbT2svx2Tw7MfwmGkXjG
Area: Home

Tasks:
- Set a budget

Heading: Design
- Pick cabinets
- Choose worktop

Heading: Build
```

### Search

| Tool | Parameters | Notes |
|------|------------|-------|
| `search_todos` | `query` (required) | Incomplete items whose title, notes or area name contains the text. Matching ignores case for ASCII letters. Results can include projects and headings as well as to-dos. |
| `search_items` | `query` (required) | The same search as `search_todos` |
| `search_advanced` | `status`, `start_date`, `deadline`, `tag`, `area`, `project_uuid`, `type` | All optional, combined with AND. `status` is `incomplete` (default), `completed` or `canceled`. `type` is `to-do` (default), `project` or `heading`. `area` is an area UUID. `project_uuid` keeps items in that project, including to-dos under its headings; an ID that is not a project is an error. |
| `get_recent` | `period` (required) | Incomplete to-dos and projects created within the period, newest first |
| `show_item` | `id` (required), `query`, `filter_tags` | One item by UUID, or a built-in list by name. A project is shown with its open to-dos grouped under their headings. |

`search_advanced` examples:

```jsonc
// Overdue and still open
{ "name": "search_advanced", "arguments": { "deadline": "past" } }

// Due by the end of October, tagged Work
{ "name": "search_advanced", "arguments": { "deadline": "<=2026-10-31", "tag": "Work" } }

// Projects that started before this year
{ "name": "search_advanced", "arguments": { "type": "project", "start_date": "<2026-01-01" } }

// Canceled to-dos in one area
{ "name": "search_advanced", "arguments": { "status": "canceled", "area": "A4NstQgmdN3dRoZMjtys58" } }

// The headings of one project
{ "name": "search_advanced", "arguments": { "type": "heading", "project_uuid": "W9gbT2svx2Tw7MfwmGkXjG" } }
```

`show_item` examples:

```jsonc
// A to-do, a project (with its to-dos), an area (with its contents) or a tag
{ "name": "show_item", "arguments": { "id": "5aM6uuTMFxMzAHRXwh39p8" } }

// A built-in list: inbox, today, upcoming, anytime, someday, logbook, trash
{ "name": "show_item", "arguments": { "id": "today" } }

// A list narrowed by text and tags; items must carry every listed tag
{ "name": "show_item", "arguments": { "id": "anytime", "query": "call", "filter_tags": ["Errand"] } }
```

`query` matches titles and notes. `query` and `filter_tags` apply to the
built-in lists except `logbook`, which returns the same result as `get_logbook`.
An `id` that matches nothing returns `No item found with ID: …` and is not
marked as an error.

### Logbook search

`search_logbook` takes the following parameters, all optional.

| Parameter | Description |
|-----------|-------------|
| `query` | Text in the title, notes or area name |
| `from_date`, `to_date` | Completion-date range, inclusive (`YYYY-MM-DD`) |
| `limit` | 1 to 1000; default 100 |

It returns completed and canceled items, newest first, as the Logbook in Things
does.

```jsonc
// Items finished in the first week of October
{ "name": "search_logbook", "arguments": { "from_date": "2026-10-01", "to_date": "2026-10-07" } }

// The 20 most recently finished items about the garden
{ "name": "search_logbook", "arguments": { "query": "garden", "limit": 20 } }
```

### Creating items

Parameters marked "URL scheme" are sent through the Things URL scheme. A request
that uses none of them goes through AppleScript. The two paths treat unknown
names differently, as described below.

#### `add_todo`

| Parameter | Required | Description |
|-----------|----------|-------------|
| `title` | yes | Title |
| `notes` | no | Notes; line breaks are kept |
| `when` | no | `today`, `tomorrow`, `evening`, `anytime`, `someday` or `YYYY-MM-DD`. `evening` uses the URL scheme. |
| `deadline` | no | `YYYY-MM-DD` |
| `tags` | no | Names of existing tags |
| `list_id` | no | UUID of a project or area; takes priority over `list_title` |
| `list_title` | no | Exact name of a project or area |
| `checklist_items` | no | Up to 100 checklist item titles. URL scheme. |
| `heading` | no | Title of a heading in the destination project. Requires `list_id` or `list_title`. URL scheme. |
| `reminder_time` | no | `HH:MM` reminder on the day given by `when`, which must be a day and not `anytime` or `someday`. URL scheme. |

```jsonc
// Minimal request; the to-do goes to the Inbox
{ "name": "add_todo", "arguments": { "title": "Call the dentist" } }

// With notes, schedule, deadline, tags and a project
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
✅ Successfully created to-do: Prepare "Q4 review" slides (ID: QCsMFyApjjSp9Bhz9HdVk6) in Project: Quarterly planning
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

Unknown names:

- On the URL-scheme path, names are checked before Things is called. An unknown
  project, area, heading or tag is reported as an error and nothing is created.
- On the AppleScript path, a `list_title` or `list_id` that matches no project
  or area does not stop the to-do from being created. It stays in the Inbox. The
  `in …` part of the reply states where the to-do was placed.

#### `add_project`

| Parameter | Required | Description |
|-----------|----------|-------------|
| `title` | yes | Title |
| `notes`, `when`, `deadline`, `tags` | no | As for `add_todo`. `when: "evening"` uses the URL scheme. There is no `reminder_time`. |
| `area_id` or `area_title` | no | Area to create the project in; `area_id` takes priority |
| `todos` | no | Titles of to-dos to create in the project, in order, above any headings |
| `headings` | no | Headings to create. Each entry is a title or an object `{ "title": …, "todos": [...] }` with to-dos to place under it. URL scheme. |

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

Unknown names are handled as for `add_todo`: on the URL-scheme path an unknown
area or tag is an error; on the AppleScript path an unknown area leaves the
project without an area, and the reply says `in List: Anytime`.

### Updating items

Only the fields passed are changed. Empty strings are ignored. Passing `null`
for `notes`, `deadline` or `when` clears that field.

#### `update_todo`

| Parameter | Description |
|-----------|-------------|
| `id` | Required. UUID of the to-do. |
| `title` | New title |
| `notes` | New notes, replacing the existing ones; `null` clears them |
| `when` | New schedule; `null` moves the to-do to Anytime and clears its start date |
| `deadline` | New deadline; `null` removes it |
| `tags` | New tags, replacing all existing ones; `[]` removes them |
| `completed` | `true` completes the to-do; `false` reopens it |
| `canceled` | `true` cancels the to-do; `false` reopens it |
| `list_id` | UUID of a project or area to move the to-do to; takes priority over `list_name` |
| `list_name` | `Inbox`, `Today`, `Anytime`, `Someday`, `Trash`, or the exact name of a project or area |
| `checklist_items` | Replaces the checklist; `[]` clears it. URL scheme. |
| `append_checklist_items` | Adds checklist items at the end. URL scheme. |
| `heading` | Moves the to-do under a heading of its current project, or of the project given by `list_id` or `list_name`. URL scheme. |
| `reminder_time` | `HH:MM` reminder on the day given by `when`, or on the to-do's current start date. URL scheme. |

The URL-scheme parameters, and `when: "evening"`, require Enable Things URLs
(see [macOS and Things permissions](#macos-and-things-permissions)). When a
request combines them with other fields, the URL-scheme part is applied first.
If Things does not apply it, the reply says so and nothing else is changed. If
the URL-scheme part succeeds and the AppleScript part then fails, the error
message states that the first part was applied.

```jsonc
// Reschedule and replace the tags
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "when": "tomorrow", "tags": ["Errand"] } }

// Complete
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "completed": true } }

// Move into a project
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "list_name": "Kitchen remodel" } }

// Add to the checklist and set a reminder on the to-do's start date
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "append_checklist_items": ["Eggs"], "reminder_time": "17:00" } }

// Move under another heading of its project
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "heading": "Phase 2" } }

// Remove the deadline and the notes
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "deadline": null, "notes": null } }

// Move to the Trash; the to-do can be restored until the Trash is emptied
{ "name": "update_todo", "arguments": { "id": "QCsMFyApjjSp9Bhz9HdVk6", "list_name": "Trash" } }
```

#### `update_project`

| Parameter | Description |
|-----------|-------------|
| `id` | Required. UUID of the project. |
| `title`, `notes`, `when`, `deadline`, `tags`, `completed`, `canceled` | As for `update_todo`, except that `when` does not accept `evening` |
| `list_name` | `Today`, `Anytime`, `Someday` or `Trash`; takes precedence over `when` |
| `area_id` or `area_title` | Area to move the project to; `area_id` takes priority |

```jsonc
{ "name": "update_project", "arguments": { "id": "6KiuqRZWuNvJEdJCH1gXgN", "area_title": "Work", "list_name": "Someday" } }
```

Projects cannot be moved to the Inbox or the Logbook. To send a project to the
Logbook, complete it.

```text
Error: Projects cannot be moved to Inbox or Logbook. To move to Logbook, mark the project as completed instead.
```

### Batch changes

Each of these tools takes several IDs and applies the change in a single
AppleScript run.

| Tool | Parameters | Applies to |
|------|------------|------------|
| `complete_items` | `ids` | To-dos and projects |
| `uncomplete_items` | `ids` | To-dos and projects; reopens completed or canceled items |
| `delete_items` | `ids` | To-dos and projects; moves them to the Trash |
| `move_todos` | `ids`, and `list_id` or `list_name` as in `update_todo` | To-dos only |
| `add_tags` | `item_ids`, `tags` | To-dos and projects; existing tags are kept |
| `remove_tags` | `item_ids`, `tags` | To-dos and projects; other tags are kept |

```jsonc
{ "name": "complete_items", "arguments": { "ids": ["JojgToDs6S28akyZjgtf1Z", "5un84Q5DE1LsJZoQ8aBNN8"] } }
{ "name": "move_todos", "arguments": { "ids": ["JojgToDs6S28akyZjgtf1Z"], "list_name": "Someday" } }
{ "name": "add_tags", "arguments": { "item_ids": ["JojgToDs6S28akyZjgtf1Z", "6vRkLyRXKJ6umDHDfmep2G"], "tags": ["Waiting For"] } }
```

```text
✅ Completed 2 items
```

An item that cannot be changed does not stop the others. The reply lists the
failures, and the result is marked as an error:

```text
Moved 2 of 3 items. Failed:
- 6vRkLyRXKJ6umDHDfmep2G: is a project; this tool only takes to-dos
```

Notes:

- `add_tags` and `remove_tags` accept only tags that already exist, so a
  misspelled tag is reported and not applied. `get_tags` lists the existing tags.
- Headings cannot be changed by these tools.
- Repeating to-dos and projects are refused, because a change would affect every
  future occurrence. Change them in Things.
- Completing a project leaves its open to-dos open, and moving an open to-do
  into a completed project reopens the project. Both are the behaviour of
  Things itself.

### Managing areas and tags

| Tool | Parameters | Notes |
|------|------------|-------|
| `create_area` | `title` | Refuses a title that already exists |
| `delete_areas` | `ids`, `force` (default `false`) | Refuses areas that still contain to-dos or projects unless `force` is `true` |
| `create_tag` | `title`, and optionally `parent_id` or `parent_title` | Refuses a title that already exists. The parent tag must exist; `parent_id` takes priority. |
| `delete_tags` | `names`, `force` (default `false`) | Refuses tags that have child tags unless `force` is `true` |

```jsonc
{ "name": "create_area", "arguments": { "title": "Side projects" } }
{ "name": "create_tag", "arguments": { "title": "Calls", "parent_title": "Errand" } }
{ "name": "delete_tags", "arguments": { "names": ["Calls"] } }
{ "name": "delete_areas", "arguments": { "ids": ["SfFU1HzMDt6HtciD6kSkTM"], "force": true } }
```

```text
✅ Created tag: Calls (ID: JyF6ke4iHC2W24UjoP4xFX) under Errand
```

```text
Deleted 0 of 1 items. Failed:
- Errand: has child tags that would be deleted too (Calls); pass force: true to delete them all
```

Deleting areas and tags is permanent. Things has no Trash for them.

- Deleting an area moves its to-dos and projects to the Trash. They lose their
  area, so restoring them does not bring the area back.
- Deleting a tag removes it from every item and also deletes its child tags.

For this reason both tools refuse these cases unless `force` is `true`.

## Error messages

| Message | Meaning |
|---------|---------|
| `Error: 'when' must be today, tomorrow, evening, anytime, someday or YYYY-MM-DD, got 'later'` | An argument failed validation. Nothing was changed. |
| `Error: Invalid project UUID 'abc'` | No project has that UUID |
| `Error: Unknown tag 'Urgnet'. Use get_tags to list existing tags.` | `add_tags`, `remove_tags`, or a creation through the URL scheme was given a tag that does not exist |
| `Error: No heading 'Design' in that project` | `heading` matched no heading in the destination project |
| `Error: 'heading' needs a project, but 'Today' is a built-in list` | `update_todo` was given `heading` together with a `list_name` that is not a project |
| `Error: 'reminder_time' needs a day: also pass 'when' …` | A reminder needs `when` set to a day or, for `update_todo`, an existing start date |
| `Error: '…' is a repeating to-do, and Things does not allow changing 'when' or the reminder of one. …` | `update_todo` was asked to reschedule a repeating to-do. Change its schedule in Things. |
| `Error: 'repeat' is not supported: Things does not let other apps set a repeat. …` | Nothing was changed. See [Limitations](#limitations). |
| `Error: No project or area titled 'Webiste'. …` | A URL-scheme request named a project or area that does not exist |
| `Completed 2 of 3 items. Failed: …` | A batch tool changed some items; the listed ones were skipped |
| `Error: Area 'Home' already exists (ID: …)` | `create_area` and `create_tag` do not create duplicates |
| `Error: List/Project/Area not found - Garden` | `list_name` matched nothing; the to-do was not moved |
| `Error: Things3 got an error: Can’t get to do id "…"` | No to-do has that UUID. If it belongs to a project, use `update_project`. |
| `Error: Things app is not running. Open Things 3 and try again.` | AppleScript writes need Things to be running. Reads do not. |
| `Error: AppleScript timed out` | Things did not answer within 10 seconds |
| `Error: Things didn't create the to-do within 5 seconds. …` | A URL-scheme creation was not confirmed in the database |
| `Error: Things didn't apply the checklist, heading or reminder change. …` | See [Troubleshooting](#troubleshooting) |
| `Error: could not open the Things database at …` | See `THINGSDB` and [Troubleshooting](#troubleshooting) |

## Environment variables

All variables are optional.

| Variable | Description |
|----------|-------------|
| `THINGSDB` | Full path to the Things `main.sqlite` file. Needed only if the database is not found automatically. |
| `HOME` | Set by macOS. Used to find the database under `~/Library/Group Containers/` and the audit log under `~/.local/state/`. |
| `XDG_STATE_HOME` | Base directory for the audit log. Must be an absolute path; other values are ignored. Default: `~/.local/state`. |
| `THINGS3_MCP_AUDIT` | `0`, `false` or `no` turns the audit log off. `1`, `true` or `yes` leaves it on, which is the default. Any other value stops the server at startup. |
| `THINGS3_MCP_AUDIT_FILE` | Absolute path of the audit log file. Overrides the XDG location. A relative path stops the server at startup. |

In Claude Desktop, pass variables with an `env` object:

```json
{
  "mcpServers": {
    "things": {
      "command": "/Users/you/.local/bin/things3-mcp",
      "env": { "THINGSDB": "/Users/you/path/to/main.sqlite" }
    }
  }
}
```

## Audit log

Every tool call is appended as one JSON line to
`~/.local/state/things3-mcp/audit.log`, or to
`$XDG_STATE_HOME/things3-mcp/audit.log` if that variable is set. The directory
is created with mode `0700` and the file with mode `0600`. The file rotates at
10 MB, and two old files are kept (`audit.log.1` and `audit.log.2`).

```json
{"ts":"2026-10-09T08:12:03Z","tool":"add_todo","args":{"title":"Water the plants","when":"tomorrow"},"outcome":"ok","result":"✅ Successfully created to-do: Water the plants (ID: …) in Inbox","ms":412}
{"ts":"2026-10-09T08:12:09Z","tool":"get_today","args":{},"outcome":"ok","result":{"bytes":1834},"ms":6}
{"ts":"2026-10-09T08:12:15Z","tool":"add_todo","args":{"title":"x","when":"later"},"outcome":"tool_error","message":"Error: 'when' must be today, tomorrow, evening, anytime, someday or YYYY-MM-DD, got 'later'","ms":0}
```

- **Changes** (add, update, complete, delete, move, tag, and area and tag
  management) are logged with their arguments and their result text.
- **Reads** are logged with their arguments and only the size of the result, so
  the contents of your lists are not copied into the log.
- **Failed calls** have `"outcome":"tool_error"` and a `message` field. A call to
  an unknown tool has `"outcome":"invalid_params"`.
- Arguments are logged in full, including titles, notes and search queries.
  Arrays of more than 10 items are replaced by their count and first 10 items,
  and strings longer than 512 bytes are cut.
- Timestamps are UTC. `ms` is the duration of the call.
- Logging is best effort. A problem writing the log never fails a tool call; the
  first failure is reported once on stderr.
- `initialize`, `ping` and `tools/list` requests are not logged.

```bash
# Items the server completed or moved to the Trash
grep -E '"tool":"(delete_|complete_)' ~/.local/state/things3-mcp/audit.log

# Every change, formatted
grep -vE '"tool":"(get_|search_|show_)' ~/.local/state/things3-mcp/audit.log | jq .
```

`THINGS3_MCP_AUDIT=0` turns the log off, and
`THINGS3_MCP_AUDIT_FILE=/absolute/path` moves it. See
[Environment variables](#environment-variables) and
[ADR 0002](docs/adr/0002-audit-log-of-tool-calls.md).

## Privacy and security

- **The database is never written directly.** It is opened with SQLite's
  read-only flag. Changes are made by Things itself, through AppleScript and the
  Things URL scheme.
- **No script injection.** Values reach `osascript` as arguments and never become
  part of the script source.
- **No free-form SQL.** No tool accepts SQL.
- **No network.** The server talks to its client only over stdin and stdout.
- **No token to configure.** Updates through the URL scheme need the
  authorization token of Things. The server reads it from the Things database
  when it is needed.
- **The audit log is readable only by you** (`0600`). It records the arguments
  of every call, including titles, notes and search queries, but only the size
  of what a read returned. See [Audit log](#audit-log).
- **stdout carries protocol messages only.** Diagnostics go to stderr.
- **What leaves your Mac is up to the client.** Tool results go to the MCP
  client, which sends them to its AI model. That is outside this server's
  control. If you sync with Things Cloud, Things syncs changes as usual.

## How it works

```text
MCP client ──stdin──▶ main.zig ──▶ mcp.zig ──▶ tools.zig ──┬─▶ things_db.zig    reads (SQLite, read-only)
           ◀─stdout──     │           │                    ├─▶ applescript.zig  writes (osascript)
                          │       audit.zig                └─▶ url_scheme.zig   checklists, headings,
                          │     (append line)                                   reminders, This Evening
                          └── stderr: logs
```

It uses three interfaces to Things:

- **Reads** query the Things SQLite database directly. The database is opened
  read-only through the `libsqlite3` that ships with macOS. Reads work when
  Things is not running.
- **Writes** go through AppleScript, the write interface Things documents. Values
  are passed to `osascript` as arguments and are never inserted into the script
  source, so no escaping is involved and any text reaches Things unchanged.
- **Checklists, headings, reminder times and This Evening** are not available in
  Things' AppleScript dictionary. Requests that need them use the Things URL
  scheme instead, and the server confirms the result in the database. See
  [ADR 0001](docs/adr/0001-things-url-scheme-for-features-applescript-lacks.md).

| Layer | Technology |
|-------|------------|
| Language | Zig 0.17.1 (`std.Io`, `std.json`, `std.process`) |
| Protocol | MCP over stdio, JSON-RPC 2.0, protocol versions 2024-11-05, 2025-03-26, 2025-06-18 and 2025-11-25 |
| Reads | System `libsqlite3` through hand-written `extern` declarations, on a read-only connection |
| Writes | AppleScript through `/usr/bin/osascript`, with values passed as arguments |
| Checklists, headings, reminders, This Evening | Things URL scheme through `open -g`, confirmed in the database within 5 seconds |

## Limitations

- A repeat (daily, yearly and so on) cannot be set or changed. Things 3.25 has
  no repeat setting in its AppleScript dictionary, its URL scheme or its
  Shortcuts actions. `add_todo`, `add_project`, `update_todo` and
  `update_project` refuse arguments whose names start with `repeat`, `recur` or
  `rrule`, and change nothing. Create the item without them, then select it in
  Things and choose Items > Repeat.
- Areas and tags cannot be renamed.
- `update_project` cannot set a reminder or move a project to This Evening.
- Headings can be created only together with a new project (`add_project`).
  A heading cannot be added to an existing project, and existing headings
  cannot be renamed, moved or deleted. Things offers no way to do this:
  its AppleScript dictionary has no headings, and its URL scheme creates
  headings only inside a new project. Two undocumented `json` requests were
  tested with Things 3.25 and ignored: a project `update` with a heading in
  `items`, and a heading object with a `list-id`. To add a heading, create it
  in Things; `add_todo` and `update_todo` can then put to-dos under it.
- Changing the checklist, heading or reminder of an existing to-do requires
  Enable Things URLs.
- A URL-scheme creation is identified afterwards by its title and creation time.
  If two items with the same title are created in the same second, the reply can
  name the wrong one.
- Things does not allow changing the dates or completion of a repeating to-do
  through its URL scheme. `update_todo` refuses `evening` and `reminder_time`
  for one, and `when` in the same call as a checklist or heading change. The
  batch tools (`complete_items`, `uncomplete_items`, `delete_items`,
  `move_todos`, `add_tags`, `remove_tags`) refuse repeating templates.

## Troubleshooting

### Reads work, but writes fail or have no effect

macOS has blocked AppleScript access. Open System Settings > Privacy & Security
> Automation, find the client application (Claude, Terminal, iTerm and so on)
and enable Things3 under it. If the entry is not listed, reset the permission
prompt and try again:

```bash
tccutil reset AppleEvents
```

This resets the Automation permissions of every application, so other
applications will ask again as well.

### "could not open the Things database"

1. Open Things once so that its database exists.
2. Find the file:

   ```bash
   ls ~/Library/Group\ Containers/JLMPQHK86H.com.culturedcode.ThingsMac/ThingsData-*/Things\ Database.thingsdatabase/main.sqlite
   ```

3. If the client cannot read that folder, grant it Full Disk Access under
   System Settings > Privacy & Security, or set `THINGSDB` to the path above.

### "Things didn't apply the checklist, heading or reminder change"

These changes go through the Things URL scheme, which Things accepts only when
Things > Settings > General > Enable Things URLs is on. Switch it on and try
again. If it was already on, the to-do may already have had exactly those
values, in which case there was nothing to change.

### The client reports that the server failed to start

- Use an absolute path to the binary, without `~` and not relative.
- Run the command under [Verify by hand](#verify-by-hand). Any problem is
  printed to stderr.
- Check `THINGS3_MCP_AUDIT` and `THINGS3_MCP_AUDIT_FILE`. An invalid value stops
  the server at startup with a message on stderr.
- Rebuild after pulling changes: `zig build -Doptimize=safe`.

### A new to-do went to the Inbox and not to the project

The project or area name did not match exactly, including case and punctuation.
Call `get_projects` or `get_areas` and use the exact title, or pass `list_id`.

## Verify by hand

The following command sends two requests to the server. It lists your areas and
changes nothing in Things. (The call is recorded in the [audit log](#audit-log).)

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_areas","arguments":{}}}' \
  | ./zig-out/bin/things3-mcp
```

The server prints two lines of JSON. The second contains text such as
`Title: Work\nUUID: A4NstQgmdN3dRoZMjtys58`. A startup line on stderr shows the
server version and the audit log path.

The server can be driven from a shell, which is useful for scripting and for
checking a client setup. Each request is one line and each response is one line.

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

To list every tool with its JSON Schema:

```bash
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' \
  | ./zig-out/bin/things3-mcp 2>/dev/null | python3 -m json.tool | less
```

## Development

| Task | Command |
|---|---|
| Build | `zig build -Doptimize=safe` |
| All tests | `zig build test --summary all` |
| One test by name | `zig test src/main.zig -lc -lsqlite3 --test-filter "<name>"` |
| Format | `zig fmt src tools build.zig` |
| Format check | `zig fmt --check src tools build.zig` |
| Full rebuild | `zig build clean`, then build again |

Before submitting a change, format the code and run the tests:

```sh
zig fmt src tools build.zig
zig build test
```

CI (`.github/workflows/ci.yml`) runs the same checks, an optimized build and a
startup smoke test on Apple Silicon macOS, for pull requests and pushes to `main`.

**Git hooks**

[prek](https://prek.j178.dev), a drop-in replacement for pre-commit, runs the
hooks in `.pre-commit-config.yaml`. Install them once per clone:

```sh
brew install prek gitleaks actionlint zizmor
prek install
```

| When | Hook | What it does |
|---|---|---|
| Commit | gitleaks | Scans the staged changes for secrets |
| Commit | `detect-private-key`, `forbid-env-files` | Refuse private keys and env files |
| Commit, push | `check-added-large-files` | Refuses new files over 512 KB |
| Commit | `check-merge-conflict` | Refuses conflict markers left over from a merge |
| Commit | `zig-fmt` | Runs `zig fmt --check` on staged Zig files |
| Push | gitleaks | Scans the whole history for secrets |
| Push | actionlint, zizmor | Check the GitHub Actions workflows for mistakes and security problems |

```sh
prek run                                     # commit hooks on what is staged
prek run --all-files                         # commit hooks on every tracked file
prek run --all-files --stage pre-push        # push hooks
```

The hooks only check; they never change your files. When `zig-fmt` stops a
commit, run `zig fmt src tools build.zig`, stage the result and commit again.
The tests are not a hook: run them yourself, and CI runs them again along with
the format check.

<details>
<summary>Project structure</summary>

```text
tp-things3-mcp/
├── .github/workflows/
│   ├── ci.yml              format, test, build and smoke-test on macOS
│   └── release.yml         build and publish a release from a version tag
├── build.zig               build, run, test, install and uninstall steps
├── build.zig.zon           package manifest
├── CHANGELOG.md            changes in each version
├── LICENSE                 MIT license
├── .pre-commit-config.yaml git hooks (see Development)
├── config/
│   ├── mcp.json            server entry registered by the install steps
│   ├── mcp.example.json    every option, Claude Desktop format
│   └── codex.example.toml  every option, ChatGPT and Codex format
├── docs/adr/               architecture decision records
├── tools/
│   └── mcp_config.zig      build-time helper that edits a client's configuration
└── src/
    ├── main.zig            startup and the stdio loop
    ├── mcp.zig             JSON-RPC and MCP protocol
    ├── tools.zig           tool table, argument parsing, handlers
    ├── things_db.zig       queries against the Things database
    ├── sqlite.zig          libsqlite3 declarations
    ├── format.zig          text rendering of items
    ├── applescript.zig     writes through osascript
    ├── url_scheme.zig      things:/// URLs
    └── audit.zig           audit log
```

</details>

**Adding a tool**

1. Add its handler and its entry in `all` in `src/tools.zig`: name, description,
   JSON input schema and handler.
2. If it changes Things, add its name to `changing_tools` in `src/audit.zig`.
3. Never build AppleScript by string interpolation. Pass every value through
   `Script.arg()`.
4. Add its name to the smoke test in `.github/workflows/ci.yml`.
5. Document it here, and update the tool count in [Features](#features).

**Rules of the house**

- The version lives in `build.zig.zon` and in `mcp.server_version`; change both,
  or `zig build` fails. Then update the badge at the top of this file, which only
  CI checks.
- To release, give the version a section in `CHANGELOG.md`, wait for CI to pass
  on `main`, then push a tag such as `v0.2.3`. `release.yml` tests and builds
  that tag and publishes it. It stops if the tag, the version and the changelog
  do not agree.
- If you change behaviour that differs from the reference server, update
  [Differences from the reference server](#differences-from-the-reference-server).

## Contributing

Changes are welcome under the project's [MIT License](LICENSE). For any change:

- keep `zig build test` and `zig fmt --check src tools build.zig` passing;
- write commit messages in the
  [Conventional Commits](https://www.conventionalcommits.org) form;
- record significant or hard-to-reverse decisions as a new ADR in `docs/adr/`,
  and user-visible changes in [`CHANGELOG.md`](CHANGELOG.md).

## Design decisions

Recorded as ADRs in [`docs/adr/`](docs/adr/):

- [ADR 0001](docs/adr/0001-things-url-scheme-for-features-applescript-lacks.md):
  use the Things URL scheme for features AppleScript lacks
- [ADR 0002](docs/adr/0002-audit-log-of-tool-calls.md): keep a local audit log
  of every tool call

## Differences from the reference server

Compared with rossshannon/things3-mcp:

- `add_project` with `todos` creates them inside the project. The reference
  creates them in the Inbox.
- Text is passed through unchanged. The reference turns `+` and `%20` into
  spaces, which alters titles such as "C++".
- Invalid `when`, `deadline` and `period` values, and unknown list names in
  updates, are reported. The reference ignores them.
- `tags: []` clears tags, and `completed: false` or `canceled: false` reopens an
  item.
- `null` clears `notes`, `deadline` and `when` in the update tools.
- `search_advanced` applies `start_date` as a date filter, honours `type`, and
  takes a `project_uuid` filter.
- `show_item` applies `query` and `filter_tags` to built-in lists.
- `show_item` groups a project's to-dos under their headings and lists empty
  headings.
- To-dos under a project heading show their project and heading.
- Repeating templates are listed and marked `Repeating: yes`.
- The create and update tools refuse arguments that try to set a repeat.
- Failures set `isError` in the MCP result.
- Replies say "to-do" where the reference says "todo".
- Eleven additional tools: `search_logbook`, `complete_items`,
  `uncomplete_items`, `delete_items`, `move_todos`, `add_tags`, `remove_tags`,
  `create_area`, `delete_areas`, `create_tag` and `delete_tags`.
- Checklists, headings, reminder times and This Evening are supported.
- Tool calls are recorded in an audit log.

## Credits

- [rossshannon/things3-mcp](https://github.com/rossshannon/things3-mcp)
  (Python), the reference server: 24 of the tools are a port of it and keep its
  tool names and parameters.
- [urbanogardun/things3-mcp](https://github.com/urbanogardun/things3-mcp), the
  model for the other eleven tools: batch changes, tag editing, Logbook search,
  and creating and deleting areas and tags.
- [things.py](https://github.com/thingsapi/things.py), whose reading of the
  Things database the built-in lists follow.

## Disclaimer

**Use this software at your own risk.** It is provided "as is", without warranty
of any kind, express or implied. It lets an AI model change and delete items in
your Things database, and a model can misread a request. Deleting areas and tags
is permanent. Back up your Things data first, and review changes before you
approve them in your client. The full terms are in the [MIT License](LICENSE).

## License

Copyright (c) 2026 Pawel Osiczko. Released under the [MIT License](LICENSE).
