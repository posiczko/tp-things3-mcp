# 1. Use the Things URL scheme for features AppleScript lacks

- **Status:** Accepted
- **Date:** 2026-10-07
- **Amended:** 2026-10-09 (step 3 of the decision now describes the
  fingerprint check that confirms updates)

## Context

The server writes to Things through AppleScript (`osascript`). The values are
passed as script arguments, and each call returns the ID of what it created or
a precise error. That works for nearly everything, but Things' AppleScript
dictionary has no support for:

- checklist items,
- headings (creating them, or putting a to-do under one),
- reminder times,
- the *This Evening* section of Today.

Other Things MCP servers (e.g. urbanogardun/things3-mcp) offer these, so we
want them too.

The only other write interface Things offers is its URL scheme
(`things:///add`, `things:///json`, `things:///update`, …). It covers all four
features, but it behaves very differently from AppleScript:

- **Nothing comes back to the caller.** Results, including the new item's ID,
  are only delivered through x-callback-url to a registered URL handler. Errors
  appear as an alert inside Things, not to the caller.
- **Updates need an auth token,** and the user has to switch on "Enable Things
  URLs" in Things' settings. Things stores the token in its database
  (`TMSettings.uriSchemeAuthenticationToken`).
- **It is fire-and-forget:** `open -g <url>` returns before Things has acted.

## Decision

Keep AppleScript as the default write path. Use the URL scheme **only** when a
request needs one of the features above:

| Request | Path |
|---|---|
| `add_todo` with `checklist_items`, `heading`, `reminder_time` or `when: "evening"` | `things:///add` |
| `add_project` with `headings` or `when: "evening"` | `things:///json` (project, headings and nested to-dos in one call) |
| `update_todo` with checklist, heading, reminder or evening changes | `things:///update` with the stored auth token, then AppleScript for the other fields |
| everything else | AppleScript, unchanged |

To make up for the URL scheme's lack of feedback:

1. **Resolve names before calling.** Project, area and heading names are
   looked up as IDs in the database first, so unknown names fail with a clear
   error instead of being silently ignored by Things.
2. **Find created items in the database.** After `add`/`json`, poll the
   read-only database for an item with that title, of that type, created
   since just before the call. Its ID is returned exactly as on the AppleScript
   path.
3. **Confirm updates in the database.** Before `update`, read a fingerprint
   of the item: its modification time, project, heading, start date, start
   bucket, reminder time and checklist items (ID, title and status of each).
   After `update`, poll until the fingerprint differs. If it doesn't change,
   report that Things ignored the request (most likely because Things URLs
   are disabled, or because the item already had exactly those values).
4. **Open in the background** with `open -g`, so Things doesn't come to the
   front.

No x-callback-url handler is registered. That would need an app bundle
claiming a URL scheme, which is out of proportion for a stdio server.

## Consequences

- All four features become available without new dependencies.
- There are now two write mechanisms. Tool descriptions and the README say
  which parameters use the URL scheme and that it needs Things URLs enabled.
- Calls using the URL scheme take longer (a few hundred milliseconds of
  polling) and depend on Things processing the URL within the polling window
  (5 seconds).
- Finding a created item by title and creation time could in principle pick the
  wrong item if two items with the same title are created in the same second.
  We accept that risk.
- An `update_todo` that mixes AppleScript and URL-scheme fields runs in two
  steps. The URL-scheme step runs first because it is the less reliable one: if
  it fails, nothing has changed. If the AppleScript step then fails, the first
  step has already been applied, and the error message says so.
- Reading the auth token from the database means users only need to enable
  Things URLs, not copy the token into the server's configuration.
