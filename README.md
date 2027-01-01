# Cadence

A native macOS task manager with drag-and-drop time blocking, a menu bar
agenda, and two-way Apple Reminders sync.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
  <img alt="The Cadence window: projects and tags on the left, today's tasks in the middle, a month of them on the right" src="docs/images/window-light.png">
</picture>

**Drag a task onto the calendar to give it a time.** The block shows where it
will land, and when, before you let go.

<img alt="A task being dragged from the list onto Thursday, marked 12:00 – 12:45 PM" src="docs/images/drag.png">

**The same window on an iPad**, with a task open. It is served by your Mac;
nothing is stored anywhere else.

<img alt="Cadence on an iPad: the list, and one task's details open beside it" src="docs/images/ipad.png">

## Install

Download `Cadence-macOS.zip` from [Releases](../../releases), unzip, and drag
`Cadence.app` to `/Applications`.

The build is **ad-hoc signed only** — no Developer ID, no notarisation — so
Gatekeeper will refuse it on first launch. Either right-click the app and choose
**Open**, or clear the quarantine flag:

```sh
xattr -dr com.apple.quarantine /Applications/Cadence.app
```

Requires macOS 15 or later. Building it yourself avoids all of this.

Three view modes, switched from the window's header or the View menu: **List**,
**Calendar**, and **Split** (list on the left, grid on the right — drag from one
to the other to schedule).

## Build

```sh
brew install xcodegen          # once
xcodegen generate              # regenerate Cadence.xcodeproj after adding files
open Cadence.xcodeproj
```

Or from the command line:

```sh
xcodebuild -project Cadence.xcodeproj -scheme Cadence -destination 'platform=macOS' build
xcodebuild -project Cadence.xcodeproj -scheme Cadence -destination 'platform=macOS' test
```

`Cadence.xcodeproj` is generated — edit `project.yml`, never the project file.
New source files are picked up automatically by path, so `xcodegen generate`
is only needed when adding files or changing settings.

`scripts/screenshots.sh` retakes the pictures above, from made-up tasks.

Data lives at `~/Library/Application Support/Cadence/cadence.sqlite`, outside
the bundle, so replacing the app never touches it. The migrator never erases on
a schema change, including in DEBUG — a Debug run shares that file with the
installed app. Opt in per run with `CADENCE_RESET_DB=1`.

## What it is

- Tasks with projects, tags, notes, and subtasks
- Repeating tasks: `every weekday`, `every 2 weeks on monday`, `every month on the 1st`
- A month with what is on each day, and a week or a day with hours to drag tasks
  onto when something needs a time
- Your real Apple Calendar shown behind your blocks as a read-only busy overlay
- Open tasks mirrored to an Apple Reminders list, so they reach your phone and
  Siri — tick one there and it completes here
- A menu bar agenda that can be pointed at today, a project, or a tag
- The same window in a browser — on this Mac, or on an iPad you have added in
  Settings › Devices. A device is added once with a code; there is no password

- On a [server of your own](docs/server.md), the same tasks with your Mac off —
  and an address for Claude on your phone to use them at

Cadence has **no AI of its own**, deliberately. Anyone who wants one already
has a CLI they trust and have tuned, and would not come and tune a second one
built into a task manager. So it goes the other direction.

## The `cadence` command

Settings › Planning › Command line puts it on your PATH, or:

```sh
sudo ln -sf /Applications/Cadence.app/Contents/Helpers/cadence /usr/local/bin/cadence
```

A symlink rather than a copy, so updating the app updates the command.

```sh
cadence task add "Write the release notes #work ~45m tomorrow 2pm"
cadence task list --list today --json
cadence agenda --days 3
cadence free --minutes 90m --to friday
cadence timer start 9f2a1c3d
cadence report --days 7
```

Everything the window can do to a task, this can do. Commands are
`<noun> <verb>` — `task`, `block`, `timer`, `log`, `project`, `tag`, plus
`agenda`, `free`, `report`, `sync`, `config`. The app does not have to be
running, and if it is, the window catches up within a couple of seconds.

**For an agent rather than adapted for one.** `cadence schema` prints the
entire command surface as JSON — every command, argument, accepted value and
example — so a model learns the tool in one call rather than from a prompt
somebody has to remember to update. `--help` is generated from the same
declarations, so the two cannot drift. Every command takes `--json`, and the
JSON is the contract; the plain text is for reading. Ids print short like
git's and any unambiguous prefix is accepted back. Exit codes are 0, 1 for a
failure, and 2 for a malformed command line; errors go to stderr as JSON, so a
caller reading stdout never mistakes an explanation for an answer.

```jsonc
// cadence task add "Ship it" --project Cadence --at "tomorrow 14:00" --json
{
  "ok": true,
  "task": {
    "id": "9f2a1c3d",
    "title": "Ship it",
    "estimateMinutes": 30,
    "block": { "startAt": "2026-12-20T22:00:00Z", "minutes": 30 },
    "url": "cadence://show?id=9f2a1c3d-…"
  }
}
```

For an AI app that cannot run a command but can start an MCP server, that server
is `cadence mcp`: the same commands, short of the ones that delete for good.

Writes land in the database directly and are **not** in the app's undo stack,
so `cadence task rm` is the one thing here that cannot be taken back. It
refuses without `--force` when there is anything to lose.

## On a server

Optional. By default your tasks are on your Mac and nothing needs setting up. If
you want them reachable with the Mac shut, the same Cadence runs on Linux —
`cadence serve` — and your Mac keeps a full copy that works offline.
[docs/server.md](docs/server.md) has the steps for Fly and for a machine you
reach by SSH.

## Documents

| Doc | Contents |
|---|---|
| [docs/SPEC.md](docs/SPEC.md) | Product + technical specification |

## Locked decisions

1. **macOS only.** No iPhone companion, no sync. Local SQLite.
2. **Apple Calendar is read-only.** We display busy time; we never write events.
3. **Single user (me).** No onboarding, no accounts, no App Store. Ship as a
   local `.app` built from Xcode.
