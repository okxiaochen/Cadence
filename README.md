# Cadence

A native macOS task manager with drag-and-drop time blocking, a menu bar
agenda, and two-way Apple Reminders sync.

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

Three view modes, switched from the toolbar or the View menu: **List**,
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

Data lives at `~/Library/Application Support/Cadence/cadence.sqlite`, outside
the bundle, so replacing the app never touches it. The migrator never erases on
a schema change, including in DEBUG — a Debug run shares that file with the
installed app. Opt in per run with `CADENCE_RESET_DB=1`.

## What it is

- Tasks with projects, tags, notes, and subtasks
- A week/day calendar where you drag tasks onto the grid to schedule them
- Your real Apple Calendar shown behind your blocks as a read-only busy overlay
- Open tasks mirrored to an Apple Reminders list, so they reach your phone and
  Siri — tick one there and it completes here
- A menu bar agenda that can be pointed at today, a project, or a tag

Cadence has **no AI of its own**, deliberately. Anyone who wants one already
has a CLI they trust and have tuned, and would not come and tune a second one
built into a task manager. The intent is the other direction — give that CLI a
way to drive Cadence.

## Documents

| Doc | Contents |
|---|---|
| [docs/SPEC.md](docs/SPEC.md) | Product + technical specification |

## Locked decisions

1. **macOS only.** No iPhone companion, no sync. Local SQLite.
2. **Apple Calendar is read-only.** We display busy time; we never write events.
3. **Single user (me).** No onboarding, no accounts, no App Store. Ship as a
   local `.app` built from Xcode.
