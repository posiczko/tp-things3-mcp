# Changelog

Notable changes to this project. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.3] - 2026-12-16

### Added

- MIT license.
- Releases have a built binary for Apple Silicon Macs with macOS 15 or newer.
- A GitHub Actions workflow checks formatting, runs the tests, builds the server
  and smoke-tests it on Apple Silicon macOS.

### Changed

- Building needs Zig 0.17.1 or newer.

## [0.2.2] - 2026-12-16

### Changed

- `add_todo`, `add_project`, `update_todo` and `update_project` refuse arguments
  that try to set a repeat, such as `repeat` or `recurrence`, where they used to
  ignore them. Their descriptions say that a repeat has to be set in Things.

## [0.2.1] - 2026-12-16

### Fixed

- Repeating to-dos and projects were missing from every read. `get_todos`,
  `get_projects`, `get_areas`, `get_tags`, the searches, `get_recent`,
  `get_tagged_items`, `get_trash` and `show_item` now return them.
- `update_todo` no longer reports `No to-do with ID` for a repeating to-do when
  changing its checklist or heading.
- `delete_areas` counts repeating items, so an area that holds only those is no
  longer treated as empty and deleted without `force`.

### Changed

- Repeating items are marked `Repeating: yes`, or `(repeating)` in lists of
  titles. The placeholder deadline Things stores for them is not shown, and
  deadline filters ignore it.
- `update_todo` refuses `evening` and `reminder_time` for a repeating to-do, and
  `when` in the same call as a checklist or heading change.
- The batch tools say that an item is repeating when they refuse it, where they
  used to say that no item has that ID.

## [0.2.0] - 2026-12-07

### Added

- `search_advanced` takes a `project_uuid` filter. With type `heading` it lists
  the headings of that project.
- `show_item` groups a project's to-dos under their headings, in the order
  Things shows them, and lists empty headings.

### Fixed

- When macOS denies access to the Things database, the error says so and
  explains how to grant Full Disk Access.

## [0.1.0] - 2026-10-09

Initial version. Not tagged.
