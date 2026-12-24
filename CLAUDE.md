# Working on Cadence

<!-- AGENTS.md is a symlink to this file, so both names serve identical
     content and cannot drift apart. Edit this one. -->

A native macOS task manager: tasks, drag-and-drop time blocking, and an AI
planner driven by the user's own local CLI. Personal tool, shipped publicly at
`okxiaochen/Cadence`.

## Build

```sh
xcodegen generate    # after adding files or editing project.yml
xcodebuild -project Cadence.xcodeproj -scheme Cadence -destination 'platform=macOS' build
xcodebuild -project Cadence.xcodeproj -scheme Cadence -destination 'platform=macOS' test
```

`Cadence.xcodeproj` is generated and gitignored — **edit `project.yml`, never the
project file**. New `.swift` files under `Cadence/` are picked up by path, but
`xcodegen generate` is still needed before they compile.

After changing anything the user will look at, rebuild **and relaunch** the app.
A stale running instance has caused "I can't see the changes" more than once.

## Release notes are shown in the app

`CHANGELOG.md` → `## Unreleased`. Add to it as you go; `./scripts/release.sh`
**refuses to publish while it is empty**, and turns the section into the
version's on the way out.

The rule has teeth in the script rather than living here alone, for the same
reason `testShippedMigrationIdentifiersAreStable` exists: a rule only a
document knows is a rule that gets skipped. Releases 0.1.0 through 0.10.0 went
out on `--generate-notes`, which is how nobody noticed.

Write them for **somebody in the update sheet**, not for GitHub. `ReleaseFeed`
reads the release body and `UpdateBanner` renders it as markdown in the panel
that offers the update — so the reader is deciding whether this is worth
restarting for. What is different for them, in their words. A list of commit
titles answers a question they did not ask.

## Release signing — read before touching releases

Releases are signed with an **Ed25519 key that exists only on this machine**:

```
~/.config/cadence/release-key      (mode 600, outside the repo, gitignored)
```

The matching public key is pinned in `Cadence/Update/ReleaseSignature.swift`.
Installed copies **refuse any update that key did not sign**.

Consequences worth holding on to:

- **Losing that file means losing the ability to update every existing install.**
  It cannot be regenerated — a new key produces signatures the shipped app
  rejects. Recovering needs a build trusting the new key, distributed by hand.
- `scripts/sign-release.swift keygen` refuses to overwrite an existing key, so
  running it is safe, but never delete `~/.config/cadence/`.
- `./scripts/release.sh <version>` does everything: version bump, tests, Release
  build, zip, sign, tag, push, GitHub release with both the zip and the `.sig`.
  A release published without the `.sig` asset is one nobody can install.

Key rotation is possible: `trustedPublicKeys` is an array, so ship a build
trusting old and new, then drop the old once installs have moved on.

## Signing

Builds are signed with a stable self-signed identity, `Cadence Self-Signed`, in
the login keychain (`./scripts/setup-signing-identity.sh` creates it). This is
**not** about Gatekeeper, which still rejects the app — it is about the
designated requirement. Ad-hoc signing makes that the binary's cdhash, so macOS
treats every build as a new app and calendar permission resets on every update.

Never move signing into `project.yml`: it is passed on the xcodebuild command
line so a clone without the certificate still builds, ad-hoc, with a warning.

## Data safety

The database is at `~/Library/Application Support/Cadence/cadence.sqlite`,
outside the bundle, so replacing the app never touches it.

- `eraseDatabaseOnSchemaChange` is **off**, including DEBUG, because a Debug run
  shares that file with the installed app. Opt in per run with
  `CADENCE_RESET_DB=1` when a reset is genuinely wanted.
- **Never write to the database with the `sqlite3` CLI.** It has
  `PRAGMA foreign_keys=OFF` by default, so `DELETE FROM task` leaves the tags,
  blocks and progress entries behind. Migrations run with foreign keys *on* and
  refuse to proceed, the app falls back to an in-memory database, and every list
  goes empty — which reads exactly like total data loss. `repairOrphans` now
  clears unreachable rows at startup and says so, but the fix is not to do it:
  use the app or the `cadence` command, both of which open with foreign keys on.
- **Never edit or rename a shipped migration.** Users who ran it never run it
  again. Add a new one. `testShippedMigrationIdentifiersAreStable` guards this.
- The updater snapshots and verifies the database before every install.

## The window

One window: a sidebar of projects and tags, and a detail pane that is a list, a
calendar, or both side by side (`Features/Root/RootView.swift`).

There were three workspaces — **Chat**, **Knowledge**, **Schedule** — and the
order was the claim the app made about itself: a companion that happened to
hold your calendar. They went in 0.14.0 along with everything else AI. The
reasoning is worth keeping because it applies to whatever is proposed next:
building an assistant into the app asks the user to learn *our* assistant,
and anybody who wants one already has one they trust and have tuned. The
better place to meet them is the other direction — make Cadence something
**their** AI can drive. That is what the `cadence` command line is for.

So the workspace switcher is gone (a picker over one choice is not a picker)
and `WorkspaceMode` — list, calendar, split — is the only thing left in the
toolbar. The sidebar no longer changes with what is on screen, which is what
the "each workspace brings its own sidebar" rule existed to avoid.

## Visual language

`Features/Shared/DesignSystem.swift` holds the spacing scale (`Metrics`), type
scale (`Typography`) and the shared row furniture. Use them rather than fresh
numbers — scattered ad-hoc values are most of what made this read as generic.

The recurring note from the user has been that it looked *functional but not
considered*, and the cause each time was **too many surfaces**: separate fills
per pane, a `Divider()` wherever two things met, and the same information said
twice (a tinted "today" column *and* a working-hours band over it). Prefer
whitespace to rules, one fill to three, and never state a thing two ways.

`Metrics` is deliberately not called `Layout` — that name collides with
SwiftUI's `Layout` protocol, which `FlowLayout` conforms to.

Window translucency lives in `WindowChrome.swift`. A material alone does
nothing: `.behindWindow` blending needs the `NSWindow` itself to be non-opaque,
and any view painting its own background (`.bar`, a `List`'s scroll background,
the toolbar) will punch an opaque hole straight through it.

Two hazards there, both already paid for:

- **`.hudWindow` forces a dark appearance** whatever the system is set to. It
  darkened the entire window and did not come back on switching style, because
  the material is applied to a view we do not own. Never pin `appearance` on
  those views either — inheriting is what keeps light/dark working.
- The split view's sidebar column has its own `NSVisualEffectView` beneath the
  `List`. Repainting it with the `.windowBackground` *material* is a near-miss
  of `windowBackgroundColor` and the seam shows — but **do not hide it**, since
  hiding an effect view takes its whole subtree with it and the sidebar's list
  is one of its subviews. Cover it with a colour behind the content instead.

## SwiftUI traps already hit here

- **Never hand a `Scene` a freshly built `Binding` from a computed property.**
  `MenuBarExtra(isInserted: someComputedBinding)` makes a new Binding on every
  Scene evaluation, SwiftUI reads that as a change, and the app spins at 100%
  CPU with no frame of our own code on the stack. Use `@AppStorage`/`@State`
  projected bindings, whose identity is stable.
- **Do not store a `Timer.publish(…)` in a View struct.** The struct is
  recreated on every render, so is the publisher. One `clock` on `AppModel`
  serves every view that shows "now".
- **`.offset` moves rendering and hit testing, not the layout frame.** An
  `.overlay` added *after* an offset is positioned against the un-offset frame
  and draws somewhere else entirely — near the container's origin. Put the
  overlay before the offset.
- **`.frame` proposes a size, it does not clip.** Text that wraps past the
  proposed height still draws, so a calendar block's background can cover the
  block below it. Clip explicitly.
- **`Color.clear.frame(width:)` is still flexible vertically** and will stretch
  a header row to fill the window.
- **A greedy child silently pushes its siblings out of a clipped frame.** The
  menu bar header carries the scope switcher on its right; a trailing
  `Spacer()` inside the summary, and `maxWidth: .infinity` on the focus line,
  each made the left half take the whole row. The switcher was not cramped, it
  was *outside the 320pt clip and invisible* — the build looked exactly like
  the one without the feature. In a `.clipped()` fixed-size window, check what
  is off the edge before believing a control was not added.
- **`.frame(minWidth:)` lowers a floor, it does not move the window**, and
  `ToolbarItem(placement: .primaryAction)` does not reach the trailing edge on
  macOS — items pack against the leading side. A `ToolbarItemGroup` with a
  leading `Spacer()` becomes a flexible space and does. `.toolbarTitleMenu`
  draws no affordance at all here: the toolbar came out pixel-identical, so the
  title menu is a `ToolbarItem(placement: .navigation)` holding a `Menu`.
- **Resizing the window for a layout change must not be animated.** It was, and
  that animation *was* the stutter the user reported: the detail view swaps at
  the old width and the window slides to the new one a fifth of a second later,
  which reads as the window catching up with itself. Snap it with
  `setFrame(_:display:)`. And apply it **twice**, on consecutive runloop turns —
  SwiftUI sets the new layout's minimum on a pass of its own, and when that
  lands after ours the window is dragged back to the *old* layout's floor.

When something spins, `sample <pid>` first. If none of our symbols appear in the
hot path it is a SwiftUI update loop, and bisecting by deleting scenes/views
finds it far faster than reading the code.

## Shape of the code

- `Domain/` — value types and pure logic (grouping, layout, capture parsing)
- `Store/` — GRDB. `AppModel` is the single object views read and write through;
  every mutation goes through `mutate`, which snapshots before/after so one
  action is one undo step.
- `Scheduling/` — `FreeBusy`, `SlotFinder`. **All availability maths is
  deterministic Swift**, and was before there was anything to be deterministic
  *for*: nothing ever asked a model when you were free, only which of the slots
  it had been handed to take. No longer unused: `cadence free` is built on it.

  **There are no working hours.** A start hour, an end hour and a weekends
  flag came out in 0.14.0: three settings nobody changed, bounding a search
  whose caller is better placed to say what it means. `cadence free` searches
  the range it is given; `--not-before`/`--not-after` are `TimeOfDay`, not
  `Date`, and apply to **every** day searched. They were `Date?` before and
  that was a latent bug — an absolute `notBefore` clipped day one and did
  nothing to day two, invisible while working hours did the real bounding.
  Anything that needs an hour out of nowhere uses
  `CalendarLayout.assumedStartHour`; the grid itself opens an hour above the
  earliest block actually on the day, which is why `openingHour` returns the
  assumed hour unchanged for an empty day rather than an hour before it.
- `CLI/` — the `cadence` command. See below.

**There is no AI in the app.** Chat, the persona system, the memory store and
its Knowledge workspace, the three unattended runs, the MCP server and the
proposal review it fed all went in 0.14.0 — about 10,000 lines. Not because
they worked badly: because a user who wants AI already has one they trust, and
will not come and tune ours. What replaces it is the `cadence` command line,
so *their* agent can drive this app with no port, no token and no pairing.

Two consequences to hold on to. Writes from outside no longer stage into a
proposal for review. And the `ai_run`, `memory`, `skill` and
`approved_command` tables are still in the schema: a shipped migration is
never edited, so they stay, unused and harmless.

## The `cadence` command

Target `CadenceCLI`, product `cadence`, sources in `Cadence/CLI/`. It shares
`Domain/`, `Scheduling/` and the four repositories with the app and composes
them directly — there is no second implementation of "one task, one date, one
block" to drift from the first. `AppModel` is the app's alone.

Three naming traps, all paid for in a single afternoon:

- A target called `cadence` beside one called `Cadence` **shares its build
  directory** on a case-insensitive volume, and the app ends up trying to link
  the tool's object files. Hence `CadenceCLI` with `PRODUCT_NAME: cadence`.
- Same for the module: a `cadence.swiftmodule` is the same file as
  `Cadence.swiftmodule`, and the symptom is the *test target* failing with
  `no such module 'Cadence'` — nothing points at the CLI. Hence
  `PRODUCT_MODULE_NAME: CadenceCLI`.
- The app target must **exclude `CLI/**`** or `main.swift` collides with
  `@main` and the app does not build at all. And `enum Commands` collides with
  SwiftUI's `Commands` protocol, which is why the tree is `CommandTree` — the
  same collision `Metrics` was renamed to avoid.

**The commands are data, not a `switch`.** `CommandSpec`/`ArgSpec` drive
parsing, `--help` and `cadence schema` from one declaration. That is the
feature: an agent reads `schema` once and knows the tool, and a help text
written beside a parser written separately is two descriptions of one thing
where the one nobody runs goes stale. `testHelpAndSchemaAgree` and
`testEveryCommandDocumentsItself` hold it.

Conventions worth not relitigating:

- `--json` on everything, and **the JSON is the contract** — the plain text may
  change. Errors go to stderr even in JSON mode, so a caller reading stdout
  cannot mistake an explanation for an answer. Exit 0 / 1 (failure) / 2 (bad
  command line).
- Ids print as 8 characters and any unambiguous prefix is accepted, matched
  with `LIKE` because an id that has been through a model comes back
  lower-cased. A full `cadence://show?id=…` is accepted too.
- Both input forms: the capture grammar (`#tag @project !high ~45m tomorrow
  2pm`) **and** explicit flags, with **flags winning**. An agent reaching for
  the shorthand and then adding a flag to be sure must get what the flag says.
- A missing **tag** is created; a missing **project** is an error naming the
  ones that exist. A new label costs nothing; a typo that invents a place for
  work to disappear into costs a lot.
- `--now` exists so every test means the same thing tomorrow. `CADENCE_DB`
  (and `--db`) point at a scratch file — **the app honours it too**, which is
  the only way to watch a command land in a running window without doing it to
  somebody's real tasks.
- `cadence schema` and `--help` must touch no database. An agent reads the
  schema before it has been given anything.

**`cadence sync` is the one command that delegates**, via `cadence://sync`,
because EventKit access is granted to an application and not to a command. It
says so rather than quietly doing nothing.

**Writes from the command line are not in the undo stack.** `mutate` is in
`AppModel`, which the CLI does not have. So `task rm` is the only thing here
that cannot be taken back, and it refuses without `--force` when there are
subtasks or recorded time — offering `--status cancelled` instead.

### Keeping the window honest

`ExternalChangeWatch` polls `PRAGMA data_version`, because `ValueObservation`
is per-*connection*: without it the app shows a list that no longer matches
the database, and an agent that filed three tasks looks from the window like it
did nothing. Being told "it worked" while the screen disagrees is worse than an
error.

It reloads on **any** change, including the app's own. Two attempts to filter
those out both failed and should not be tried a third time: a `DatabasePool`
holds a writer plus readers, so to the reader doing the asking the pool's own
writer is "another connection"; subtracting a count of local commits needs
`data_version` to move by exactly one per commit, which SQLite does not
promise; and refreshing the baseline after each local commit races with an
external one landing in between and silently drops it.
`testAMixOfLocalAndExternalWritesReloads` caught the subtracting version doing
exactly that. A redundant reload is six indexed queries at most every two
seconds, and local writes are user-paced — the notes field is debounced and
the title commits on submit.

A file-system watch on the `-wal` is the obvious approach and is wrong twice
over: the WAL is replaced on checkpoint, invalidating the descriptor, and it is
written during our own commits with no way at all to tell whose write it was.

The watch drives its own cadence off `NSApplication` activation rather than
being driven by a view, for the `TaskDetailPanelController` reason: SwiftUI
stops running the tasks in a minimised window. It **slows down** in the
background rather than stopping, because the menu bar's count is on screen
with the app behind everything else.

### Shipping it

The binary rides inside the app at `Contents/Helpers/cadence`, and what goes
into `/usr/local/bin` is a **symlink** to it. That is the whole update story:
replacing the app replaces the tool, where a copy would leave somebody running
last month's tool against this month's database. `CommandLineTool` keeps **no**
mirrored flag in `Preferences`, for the `LaunchAtLogin` reason — a symlink can
be removed by anything, and a remembered "installed" goes on claiming it is
there for somebody whose shell says `command not found`.

Nothing at build time fails if the copy phase is dropped; the only symptom
would be a shipped release whose Settings panel says the tool is unavailable
and whose every existing symlink breaks. `release.sh` checks for it and
`testTheToolIsActuallyInsideTheAppBeingTested` checks the test host.

`CLITests` runs the **real binary** against a scratch database via
`CADENCE_DB`. Black box on purpose: the thing worth testing is what an agent
gets — exit code, JSON shape, the text of the error. Two traps in that harness,
both hit: the test bundle is embedded at `Contents/PlugIns/`, so the binary is
*not* its sibling (it climbs until it finds one); and a skip thrown in
`setUpWithError` still runs teardown, so anything torn down there must tolerate
never having been set up.

- `Calendar/` — EventKit. Read as busy time; published to a dedicated calendar
  that **cannot be made read-only** (no such API), so the database wins and
  every reconcile overwrites. `RemindersSyncService` mirrors open tasks to a
  "Cadence" Reminders list the same way, with two things read back: a tick
  completes the task, and a reminder typed into the list becomes a new task
  (and then that task's mirror, rather than being deleted). A ticked reminder on an open task is ambiguous (ticked
  there, or reopened here), so the set of tasks the last push left unticked is
  remembered to tell the two apart — see `ReminderMirror.completedElsewhere`.
  Reminders are matched by their `cadence://show?id=` URL, falling back to a
  remembered identifier; one with neither was typed by hand and is captured.

**There is no desktop companion.** The floating cat window, its saved questions
with cadences, and the break/stand/water nudges were removed in 0.11.0: it was
off by default, nobody ran it, and a window that sits over the desktop all day
has to earn that space every day. The scheduled questions went with it rather
than being rehomed — the three unattended runs in `ScheduledRuns` are the
remaining unprompted surface, and they land in chat and memory where there is
already somewhere to read them.

**The update check must never go through `api.github.com`.** It reads
`releases/latest/download/release.json`, written by `scripts/release.sh` in the
shape the API returns so one parser serves both. The API is the fallback only.
60 unauthenticated requests an hour is per *address* and shared with every
other tool on the machine, which made the rate limit the commonest update
failure by a wide margin. Conditional requests do not help and should not be
tried a third time: GitHub exempts a 304 from the primary limit only for
requests carrying an `Authorization` header, and a public app has no token to
ship. `testTheReleaseScriptWritesEveryFieldTheParserReads` exists because
nothing at build time connects the script to the parser.

`System/LaunchAtLogin.swift` asks `SMAppService` every time and keeps **no**
copy in `Preferences`. The login item is the system's record and can be
switched off in System Settings without the app hearing about it, so a mirrored
flag would go on claiming it was on for somebody who kept finding Cadence
closed in the morning. It also records *this bundle's path*: switching it on
from a Debug build registers DerivedData, which keeps working until that copy
is deleted and then fails silently — hence the location warning in the panel.

The menu bar popover's header **and** the status item's badge both describe
whatever list the scope switcher is pointed at. The badge was held on today
for one version, on the reasoning that the only part visible with the popover
shut should keep meaning one thing. That reasoning does not survive seeing
them together: the badge sits an inch above the list and plainly claims to be
about it, so 7 over a list headed "3 open" is the app contradicting itself
rather than reporting two facts. The header's agenda wording ("Now", "Up
next") says nothing about a project, most of which has no time on it, so a
scoped header answers how much is in there and how much is late instead.
A running timer still displaces the count whatever the scope — it is the
thing costing you something right now.

`Preferences.showsOverdue` is one flag across three surfaces: the Today list,
the menu bar agenda, and the counts both carry. Each applies its own reading of
"late" — the menu bar also puts away a block that ran out earlier today, the
list does not, because a list of today's work that drops this morning's 10:00
at 10:30 is hiding today. Write it through `AppModel.showsOverdue`, never
`Preferences` directly: the list observation and the sidebar badges restart off
`query`, and setting the preference alone leaves both stale.

`TaskDetailPanelController` watches the model itself rather than being driven
by a `.task(id:)` in the root view. It used to be, and that put a window's
visibility in the hands of a view *inside another window*: minimise the main
window and SwiftUI stops running the task, so nothing is left to call `hide()`
and the panel strands itself on the desktop. It is also a child window of the
main window, which is what makes it miniaturise and close with it, and its
level is **`.normal`, never `.floating`** — floating outranks other
applications, which is how task notes ended up over somebody's terminal.
Staying above the window it belongs to is the parent relationship's job.

Showing a `hidesOnDeactivate` panel while the app is in the background does
nothing and nothing asks again, so the controller re-syncs on
`didBecomeActive`: the URL handler and the menu bar both ask for a task
*before* bringing the app forward.

Clicking outside the detail panel closes it, and that is done with an
`NSEvent` local monitor rather than from the views. The view that would have
to report "you clicked the empty part of the list" is a SwiftUI `List`, which
keeps its background clicks to itself — a 120pt strip of our own at the bottom
of it was tried first and never saw one. The monitor does not need to know
where the click landed: `AppModel.clickOutsideClosesPanel` asks what the click
*changed*, and a click that neither re-points the panel at another task nor
asks for one explicitly is what clicking away is. The request counter is in
that rule so double-clicking the task already shown keeps it open rather than
closing it on the second click.

The detail panel follows `selection` while it is open, and only then —
`AppModel.inspect(_:)` is the explicit ask (double-click, ⌘I, a link) and bare
`inspectedID` assignment is the follow. Opening on the first single click was
the obvious reading of "I have to click twice" and is the wrong fix: a single
click is also how a row is selected to drag, complete or arrow through, so
every one of those would throw a window at you. The panel places itself per
*request* rather than per task (`inspectRequests`) — keyed on the task it slid
to the pointer on every click, which moves the thing you are reading while you
read it. Clearing the selection closes it; so does Escape.

A new task inherits the list it was typed into — project, tag, and date —
which is why `createTodo` takes a `CaptureContext` rather than reading
`query`. There are two lists on screen at once now that the menu bar has a
scope of its own, and reading the window's meant a task typed into today's
popover could land in the window's project with no date, appearing in neither.

Within a day the agenda orders all-day work by `sortOrder`, not title. Title
was a convenient total order and read as arbitrary from the outside: a task
added from the menu bar went wherever its first character fell. Both nil-nil
and equal-start comparisons fall through to `id`, because Swift's sort is not
stable and rows sharing a value would otherwise swap on a redraw.

Two invariants live in `TodoRepository`, so every path — drag, AI, quick
capture, undo — maintains them without call-site logic:

- one task has **one date and at most one time block**, and the date *is* the
  block's start;
- a scheduled task's **estimate is its block's length**. Resizing changes the
  estimate; editing the estimate resizes the block.

A `time_block` is a **plan**; `progress_entry` is the **record** — time actually
spent (a `session`, running while `endedAt` is null — several may run at once,
but never two on the same task) and
notes on where the work got to. "A task with several time segments" belongs
here, not in extra blocks: loosening the one-block rule would take the estimate
invariant with it.

On the grid both go through **one** layout pass (`CalendarLayout.position` over
`GridEntry`), so a session overlapping the block that planned it sits beside it,
the way any two overlapping events would. A narrow read-only lane was tried
first, to stop planned blocks halving in width whenever a timer started; a lane
narrow enough to leave the plan alone was too narrow to read, which defeats the
point of keeping a record. `SessionBlockView` is styled unlike `BlockView` —
dashed edge, lighter fill — and has a **minimum height**, since a ten-minute
session is four points tall at the default zoom.

Two rules the timer learned the hard way:

- **Timing a task must not touch its status.** Promoting `todo` to `doing` on
  start read well until you noticed nothing ever put it back — and Today matches
  `status = 'doing'`, so every task ever timed moved into Today permanently
  (`v7_release_timed_doing` cleans that up).
- **A clock nobody is watching gets closed.** `truncateAbandoned` cuts a session
  back to when the Mac went to sleep, or caps it at 8h, and says so in the
  entry's own note. Without it an overnight timer records a working day.

## The page-drawn interface

On the `web-ui` branch the main window's content — sidebar, list, calendar,
detail — is a web page in a `WKWebView` (`Cadence/WebUI/`, hosted by
`Features/Web/`). It is **off by default**: `CADENCE_WEB_UI=1`, or
`defaults write dev.xiaochen.Cadence webInterface -bool YES`, read once at
launch. The SwiftUI interface stays the default until this one has everything
it has; then it is deleted, not kept as an option.

Why, because it will be asked again: the same four things — dragging onto the
calendar, resizing blocks, the detail panel, switching layout — were reworked
round after round and stayed wrong, and the cause was not SwiftUI. It was that
nothing could click inside the window, so every round was "changed by reading
the code, please try it". A page can be driven. `scripts/web-test.sh` moves a
real pointer in WebKit and reads the result back from the database. On its
first afternoon it caught the layout switch jumping sideways in the list
layout and the calendar being clipped in a narrow window — both of which the
code read as fine.

What stays native: the window, the menu bar popover, Settings, quick capture,
and everything below the views. The page holds **no rules**. `WebBridge.state()`
is one snapshot out, `perform(action, args)` is the one way in, and both go
through `AppModel` — so the invariants and undo are the ones the SwiftUI views
had. The whole state is sent on every change; a diff protocol would be a
second description of the model that could be wrong.

The page is plain scripts sharing one global, `C` — no framework, no build
step. `C.render` makes HTML from `(state, ui)` and `C.morph` reconciles the
DOM by `data-key`, which is what keeps a focused field, a scroll position and
a running transition alive across a redraw. Every colour is a variable at the
top of `app.css`; that is the whole theming story.

### Working on it

```sh
scripts/web-dev.sh [--reseed]   # a scratch copy on made-up tasks, in the background
scripts/web-test.sh [word…]     # every interaction, or those whose name has a word
```

The scratch copy serves the page from the source folder, so a change to
`Cadence/WebUI` is a reload, not a build. It also answers on
`127.0.0.1:8791`. The page and `/api/…` are in every build (see "On another
device"); `/debug/…` is Debug builds only, and only for a caller on this Mac:

- `/` — the same page in a browser, which is what the tests drive
- `POST /debug/eval` — run a script in the **app's own** web view
- `GET /debug/window` — the window as AppKit has it: frames, insets, where the
  traffic lights are, whether the title bar is transparent
- `POST /debug/hit` with `x,y` — which view a press there would reach, and
  whether it would move the window. Asked, not pressed.
- `GET /debug/snapshot` — a picture of what the web view has drawn
- `POST /debug/close`, `POST /debug/minimise` — what the window's own buttons
  do, without a press on them

`screencapture -l` works on the scratch window even behind everything else,
because the scratch copy turns off WebKit's occlusion detection. Without that
a covered window paints nothing and the capture is an empty frame.

**Every check in `web-test.mjs` undoes what it did.** A run that fails halfway
leaves the tasks moved; `web-dev.sh --reseed` starts over.

### On another device

`WebSharing` decides who may open the page in a browser; `WebServer` is the
listener. Settings › Devices is the panel. **This Mac only is the default**,
and it is not "unanswered from outside" — the socket is bound to 127.0.0.1.
Switched to devices, it binds every interface and lets in two kinds of caller:

- one that came **over loopback and named this Mac by a loopback name** — the
  person at the keyboard, as before. Both halves: a page here can resolve its
  own name to 127.0.0.1, and the `Host` it sends is all that gives it away;
- anything else **holding a device cookie**. No list of names this Mac answers
  to is kept, because it cannot be known (a Tailscale name, `.local`, whatever
  the router chose); the cookie is checked, and a cookie belongs to one host
  name, so a page elsewhere pointing its own name here arrives without one.

**There is no password, and there must not be one.** The user's words: too
many places want a password and they get forgotten. A device is *added*: the
Mac offers a code — a link/QR carrying a long one, six digits for typing, ten
minutes, one device — the device presents it once and is handed a cookie
(`HttpOnly`, `SameSite=Strict`, 400 days, renewed each time the page opens).
The Mac keeps a hash, a name and two dates per device, and a Remove button.
The link's code is after a `#`, so fetching the link — a message preview —
spends nothing; the page's button presents it. Six digits get five guesses.
A non-GET whose `Origin` is not its own `Host` is refused whoever sent it.

`scripts/web-test.sh devices` checks all of this from this Mac, as a second
browser that reaches it by one of its own addresses. It opens the scratch
copy to the network while it runs and puts the setting back.

Three things that cost an evening:

- **`NWListener` does not answer on the Tailscale interface.** Bound to every
  address or to that address alone, it accepted on Wi-Fi and timed out on
  `utun` — the one interface the port was opened for — while a plain socket
  bound the ordinary way answered on both. So the listener is `socket`/`bind`
  with `DispatchIO`, and every accepted socket gets `SO_NOSIGPIPE`: without
  it, a caller that hangs up before its answer is written ends the app.
- **A replaced listener's event monitor swallowed its successor's events.**
  Changing the setting builds a new `WebServer`; the old one's monitor for
  the end-of-event marker (see the undo trap below) was still installed and
  returned `nil` for a serial it did not know. Every `/api/call` after the
  switch was never answered. `stop()` removes the monitor, and a monitor now
  passes on what is not its own.
- **A request for `http://…/pair#code` on a page already at `/pair` reloads
  nothing.** Only the fragment changed. The pair page reloads on `hashchange`.

The page keeps **layout, sidebar and widths on the device** when it is not on
this Mac (`C.remote`, `C.keepArrangement`): an iPad switching to the calendar
must not rearrange the window at home. Everything else about the view — which
list, the selection, the open task, the week on the grid — is still the one
`AppModel`'s, so a device and the window follow each other. That is a known
gap, not a decision; closing it means view state per caller.

A browser no longer polls. `GET /api/version?after=N` is held until there is a
version past N or 25 seconds pass, so a change on the Mac is on the device at
once for one request. While a device is talking, `WebSharing` holds an
activity so App Nap does not make every tap take seconds.

**Touch** is the same page, not a second layout (`drag.js`, "A finger"). A
finger does with one gesture what a mouse does with two, so it is decided by
waiting: held still 320 ms it picks the row or block up, moved first it was a
scroll and the browser's. Nothing is selected by a finger landing. A tap
selects *and* opens the task — there is no hover to find the row's buttons
with. Scrolling is stopped by `preventDefault` on `touchmove` only while
something is in the air; `touch-action: none` on the rows would stop the list
scrolling under a finger that only wanted to scroll. The checks make their
touches out of pointer events, so they test what the page does with a finger
and **not** whether Safari on an iPad lets the page have it.

### Traps, all paid for

- **A scratch run must have its own bundle id.** Two copies of Cadence with one
  id share preferences. The scratch one read "mirror to Reminders: on" from
  the real app's settings; the two fought over the menu bar item's saved
  visibility until one sat at 100% CPU and the real app's item was switched
  off. `web-dev.sh` copies the build and renames it. `AppDatabase.isScratch`
  also stops a `CADENCE_DB` run publishing to Calendar, Reminders or
  notifications — those belong to the real tasks.
- **No dots in an `@AppStorage` key.** `webUI.layout` is a key *path* to KVO,
  every defaults write re-evaluated the scenes, and the app spun at 86% with
  none of our frames on the stack. The keys are `webInterfaceLayout` and so on.
- **SwiftUI puts `titlebarAppearsTransparent` back.** Setting it when the view
  joins the window lasted until SwiftUI's next pass; the title bar came back
  opaque over the page and WebKit inset the page 28 points to make room.
  `CadenceWebView.holdChrome` re-checks on every `didUpdate` and corrects only
  what has drifted. The traffic lights are re-centred there for the same
  reason: the title bar lays them out again whenever it likes.
- **An undo group ends with an *event*, not with a turn of the run loop.** In
  the window every action follows the click that caused it, so each is one
  undo step. Over HTTP nothing is an event, and three block moves came back
  as a single undo. The dev server posts an application-defined event after
  each call and answers once it has gone through. Closing the group by hand
  in `perform` is wrong and crashes: the manager still thinks its group is
  open, begins no new one, and the next registration throws.
- **One write is several observations.** The list, the blocks and the
  sidebar's counts each arrive a few milliseconds apart, and eight snapshots
  were being built and drawn per dropped block. `scheduleRefresh` waits a
  frame and sends one. So the state read straight after a call is the *old*
  one — a test waits for what it expects (`until`, `changed`), never sleeps.
- **`JSONSerialization` does not keep key order.** Two snapshots of the same
  tasks differ as text. Compare with sorted keys.
- **A window too narrow for the sidebar gives up the sidebar, not the layout.**
  The first version let the calendar pane be clipped at its edge, and the
  layout switch was in the part that was cut off — the "greedy child pushes
  its sibling out of a clipped frame" trap, in CSS this time. Now the sidebar
  slides over the content when asked for, and the calendar's header folds its
  scale buttons into a menu on the title before anything is lost.
- **A press on the page's header has to be decided in `mouseDown`.** The page
  reports which rectangles are chrome and which controls sit inside them;
  asking it at the time would answer after the drag should have begun.

- **A redraw that moves a node takes the caret out of it.** The composer's
  field lost everything typed the moment `#` brought up suggestions: the
  suggestions were an unkeyed `div` ahead of the field's unkeyed `div`, so the
  field was matched to them by position and rebuilt. Keying both was half of
  it — `morph` then *moved* the field past the stale suggestions, and moving a
  focused input blurs it. `morph` now removes keyed nodes that are not coming
  back before it places anything, and steps other nodes behind a node that
  holds the caret instead of moving that node. Give siblings that come and go
  a `data-key`.
- **In `app.css` a base rule goes above the container query that overrides
  it.** Same specificity, so the later one wins, and twice in one evening a
  base rule written under its `@container` block switched the override off:
  zoom buttons that never hid, a title that stayed unclickable.
- **Requests from the browser are sent one at a time.** Two `fetch`es on two
  connections arrive in either order, and "go to this list, then that one"
  ended on the wrong list. The window's message handler is already a queue;
  `C.call` makes the browser one too.
- **A selection made in the page stands until the app agrees.** The snapshot
  is rebuilt a frame after a change, so the state read straight after
  `select` is the old one — and adopting it put the previous selection back
  for a quarter of a second. `C.askedSelection` holds the page's until the
  app's matches. The app keeps a *set*: the order rows were picked in is only
  ever known to the page.
- **The checks depend on the day the scratch tasks were made**, not on the
  weekday: `D` and `at()` in `web-test.mjs` place everything relative to
  today, and the run refuses to start on yesterday's tasks rather than fail
  thirty times. `web-dev.sh --reseed` after midnight, or after a failed run.

### Keys, in the real window

A key **can** be sent to the scratch copy without bringing it forward:
`CGEventPostToPid`. It goes through the menu bar and the web view exactly as
a typed one does, which is how ⌫, ⌘Z, ⌘N, ⌘I and ⇧⌘S were each checked in the
window itself and not only in a browser:

```sh
python3 - <<'PY'
import Quartz, subprocess, time
pid = int(subprocess.check_output(['pgrep', '-f', 'Cadence Scratch.app/Contents/MacOS/Cadence']).split()[0])
for down in (True, False):                      # 51 is ⌫; 6 is Z
    e = Quartz.CGEventCreateKeyboardEvent(None, 51, down)
    Quartz.CGEventSetFlags(e, 0)                # Quartz.kCGEventFlagMaskCommand for ⌘
    Quartz.CGEventPostToPid(pid, e); time.sleep(0.03)
PY
```

Read the result from `/api/state`. What it settled: the page gets an
unmodified key before the menu does, so ⌫ with a block selected takes the
block off the calendar and leaves the selected row alone, and ⌫ in a text
field edits the text. ⌘W is the one that does nothing this way — closing
needs a key window — hence `/debug/close`.

The web view is made first responder when it joins the window. Without that
the window keeps the keyboard and ↓ does nothing until something is clicked.

**Menu commands that mean something different on the page go through
`.webCommand`**, not straight to `AppModel`: `Add Subtask` opens the task with
the caret on a new line, where the SwiftUI interface makes a row called "New
Subtask". The page decides because only the page knows what is selected,
focused and open.

What a script still cannot tell you: anything about a real finger on a real
iPad, how a drag *feels*, a Chinese input
method, VoiceOver, and dragging the window by its header. Say so rather than
implying it.

## Checking how it looks

`screencapture` works. Appearance **can** be verified from here, and claiming
otherwise wasted several rounds of the user's attention before anyone tried it.

Capture the **window by its id**, never a screen rectangle:

```sh
ID=$(python3 -c "import Quartz
w=Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly,0)
print(next(x['kCGWindowNumber'] for x in w if x.get('kCGWindowOwnerName')=='Cadence'))")
screencapture -x -o -l"$ID" shot.png
```

`-R <rect>` is what this used to say and it is **wrong twice over**. It grabs
whatever is *on screen* in that rectangle, so if anything overlaps Cadence you
photograph the user's other windows — it has twice returned their open mail
instead of the app. And it needs Cadence frontmost, which means fighting the
user for focus; if their mail client holds it, activation simply loses and the
capture is of the mail anyway.

`-l <windowid>` takes only our window, composited, **whether or not it is in
front**, so nothing else can get into the frame and the user keeps their focus.
`-o` leaves out the window shadow. If a capture does come back showing another
app, delete the file rather than reading further into it.

**Measure pixels; do not look and decide.** A scrollbar fix was once read as
working off the rendered image and was not: the numbers were identical to the
broken build, byte for byte. Sample the columns and compare. `PIL` is available.

Two things still cannot be checked this way: **drag-and-drop**, which needs
input events, and anything about feel rather than appearance. Say so rather
than implying otherwise.

The window's *content* exposes an empty accessibility tree, but the **toolbar
and the menu bar do not** — `click (first button of toolbar 1 of window 1)`
presses the sidebar toggle and `click menu item "Split" of menu 1 of menu bar
item "View"` changes layout. With Quartz reading the window's width back, every
sizing claim here is measurable; none of them should be asserted from reading
the code. (A `set size of window 1` in the first seconds after launch is pulled
back by our own sizing pass — that is not the window refusing to resize.)

`LiveCLITests` run against the real `claude` CLI and spend the user's tokens —
opt in with `TEST_RUNNER_CADENCE_LIVE_CLI=1` and only when it earns it.
