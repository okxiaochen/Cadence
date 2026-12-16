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
  use the app, `cadence://`, or the MCP endpoint.
- **Never edit or rename a shipped migration.** Users who ran it never run it
  again. Add a new one. `testShippedMigrationIdentifiersAreStable` guards this.
- The updater snapshots and verifies the database before every install.

## The window

Three workspaces (`Features/Root/RootView.swift`), and the order is the claim
the app makes about itself: **Chat**, **Knowledge**, **Schedule**. It began as a
task manager with an assistant bolted to the side and the window said so — a
list, a calendar, and a column you could open. It is now a companion that
happens to hold your calendar.

Each workspace brings **its own sidebar** (conversations / shelves / projects
and tags). Emptying the column in two of three reads as a bug, and hiding it
shifts the whole window sideways on every switch.

Knowledge is deliberately not under Settings, where it used to live. Nothing in
it is a preference — it is the assistant's own account of who you are, written
**unreviewed**, and the entire point of showing it is that the account can be
wrong and you are the only one who can say so. Behind a gear icon, a picture of
you that nobody looks at goes stale silently and takes every answer drawn from
it with it.

`AIPanelView` is one view in two shapes (`isPrimary`). As a column it is capped
so it cannot crush the calendar beside it; as the window it is uncapped, but the
transcript and the composer both sit on a ~760pt measure — a paragraph set
across a wide window runs past a hundred characters a line and the eye loses its
place coming back.

## Visual language

`Domain/Persona.swift` is who the companion is. The character is a **voice,
never a behaviour**, and that rule lives in `promptSection` rather than in each
voice so a new one cannot omit it — a blunt character that decides you do not
need to hear about a clash has stopped being a character. Every shipped voice
carries at least one *prohibition*, which is the part that actually moves a
model's register; a test enforces it. It is tone and nothing else: there is no
surface left on which the companion speaks unasked, so `dailyRemarks` and the
budget it governed went with the desktop window in 0.11.0.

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

When something spins, `sample <pid>` first. If none of our symbols appear in the
hot path it is a SwiftUI update loop, and bisecting by deleting scenes/views
finds it far faster than reading the code.

## Shape of the code

- `Domain/` — value types and pure logic (grouping, layout, capture parsing)
- `Store/` — GRDB. `AppModel` is the single object views read and write through;
  every mutation goes through `mutate`, which snapshots before/after so one
  action is one undo step.
- `Scheduling/` — `FreeBusy`, `SlotFinder`. **All availability maths is
  deterministic Swift.** The model picks among candidate slots and never
  computes when the user is free; this is the main reason AI scheduling is
  trustworthy.
- `AI/` — local MCP server over loopback with a per-run bearer token. The same
  server can also be kept up on a fixed port for *other* agents to drive
  (`ExternalAgentService`, off by default): their writes stage into a proposal
  and surface as a banner, so an outside agent can ask but never write.
  `ScheduledRuns` adds the three unattended prompts, and polls for due-ness
  rather than firing a timer — a sleeping Mac never fires the 21:00 timer. Task
  writes are `propose_*`, staged and reviewed. Memory writes land directly and
  self-correct via a stable key.

  The third unattended run, `portraitPrompt`, is what makes the companion a
  companion: every few days it reads recent conversations back through
  `read_conversations` and writes what they imply about the person, as
  `interest` memories rather than planning facts. Two rules there are load-
  bearing. `read_conversations` cannot see the unattended surfaces, **including
  its own** — otherwise it reads its own earlier guesses as evidence and gets
  more confident every pass without touching reality. And the prompt spends
  most of its length on what *not* to write: asked to summarise conversations, a
  model writes a diary ("asked about SwiftUI layout on Tuesday"), which is never
  true a second time and buries the four durable facts under three hundred. A configured command that is not an executable
  file (an alias, a shell function, a `PATH` from `.zshrc`) is run through
  `zsh -ilc` with the command bare, the arguments quoted, and the whole line
  under `eval` — see `docs/AI-INTEGRATION.md` §7 for why each part is needed.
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

## Checking how it looks

`screencapture` works. Appearance **can** be verified from here, and claiming
otherwise wasted several rounds of the user's attention before anyone tried it.

```sh
B=$(osascript -e 'tell application "System Events" to tell process "Cadence" \
      to get {position, size} of window 1' | tr -d ' ')
screencapture -x -t png -R"$B" shot.png
```

Capture **that rectangle, never the whole screen** — a full-screen grab takes
whatever else the user has open with it.

**Measure pixels; do not look and decide.** A scrollbar fix was once read as
working off the rendered image and was not: the numbers were identical to the
broken build, byte for byte. Sample the columns and compare. `PIL` is available.

Two things still cannot be checked this way: **drag-and-drop**, which needs
input events, and anything about feel rather than appearance. Say so rather
than implying otherwise.

`LiveCLITests` run against the real `claude` CLI and spend the user's tokens —
opt in with `TEST_RUNNER_CADENCE_LIVE_CLI=1` and only when it earns it.
