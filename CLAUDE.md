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
calendar, or both side by side. Its content is a web page — see "The
page-drawn interface". The SwiftUI views that used to draw it were deleted in
0.15.0; what is still SwiftUI is the menu bar popover, Settings, quick capture
and the Time Report.

There were three workspaces — **Chat**, **Knowledge**, **Schedule** — and the
order was the claim the app made about itself: a companion that happened to
hold your calendar. They went in 0.14.0 along with everything else AI. The
reasoning is worth keeping because it applies to whatever is proposed next:
building an assistant into the app asks the user to learn *our* assistant,
and anybody who wants one already has one they trust and have tuned. The
better place to meet them is the other direction — make Cadence something
**their** AI can drive. That is what the `cadence` command line is for.

So the workspace switcher is gone (a picker over one choice is not a picker)
and `WorkspaceMode` — list, calendar, split — is the only switch left in the
window's header. The sidebar no longer changes with what is on screen, which is what
the "each workspace brings its own sidebar" rule existed to avoid.

**The calendar is days first, and hours when something needs one.** It was a grid
of hours with a lane of three along the top, and it was mostly empty: nearly
every task has a date and no time, and a grid can only show the time. So it
opens on a month with what is on each day written in it; three days and a week are
each day's whole list, with the grid under them behind **Hours**, which is
remembered; and one day always has the grid, being the view for giving things a
time. Do not answer "the calendar looks empty" by giving tasks times by
themselves: that fills it with things nobody decided.

- Dropped on a day where there is no grid, a task changes its date and **keeps
  its time**. Dropped on a day's heading over a grid, it gives the time up: there,
  the hours to put it on are an inch lower.
- What is typed onto a day is that day's, and so is a time typed with no date
  (`ParsedCapture.timeOnly`), which anywhere else is the next one there is.
- A task that repeats shows its one and only. The ones to come are not rows, and
  drawing what cannot be ticked or moved would say that they were.
- `C.hasGrid()` is the one place that says whether there are hours on screen.
- In a narrow pane a month is marks with **all** of its days listed under it. It
  was the pressed day's list alone, and the user's word for that was slow. A press
  on a day scrolls to it, and that day is the one with a field.
- The title is how to get anywhere far (`C.monthPage`, shared with the date
  picker), and in a narrow pane it also holds the buttons that did not fit, and
  only those (`folded`).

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

One hazard there, already paid for: **`.hudWindow` forces a dark appearance**
whatever the system is set to. It darkened the entire window and did not come
back on switching style, because the material is applied to a view we do not
own. Never pin `appearance` on those views either — inheriting is what keeps
light/dark working.

The blur and its wash are still the window's (`WebRootView` applies
`.windowBackground`). The page is told `prefs.translucent` and answers by
painting nothing of its own behind the sidebar, the list or the calendar —
one fill, the window's — and only in the app: a browser has nothing behind
the page to show through.

## SwiftUI traps already hit here

These apply to what is still SwiftUI — the `App` and its scenes, the menu bar
popover, Settings, quick capture. The main window's own traps are under "The
page-drawn interface".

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

**There is no AI in the app** (one may be let into a server: "Letting an AI
in"). Chat, the persona system, the memory store and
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

`/usr/local/bin` is root's on an Apple silicon Mac, so Install and Remove go
through macOS's own administrator window (`asAdministrator`). What runs there is
root: it never replaces what it finds, and removes only a link that is ours.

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
  Its switch is ours and the permission is macOS's, so it can be on with
  nothing behind it: only a press asks (`reconcile(asked:)`), and Settings says
  when it is not syncing.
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

**Upcoming is what has a date, Anytime is what has none**, and between them they
hold everything open (`testEverythingOpenIsInUpcomingOrAnytime`). Upcoming holds
Today: it began tomorrow once, and the user could not plan a week without
reading two lists. Then for two days it stopped after a week everywhere, and
they said that was the menu bar's business and not what Upcoming means. So only
the small places stop there — the menu bar and the phone's widget — by asking
for `TodoQuery.days`, and they are called **Next 7 Days**, because one name with
two numbers on it reads as a fault. In the menu bar that and Today are a
schedule (`MenuBarScope.agendaDays`) and everything else is a flat list.

**The Weekly Review is a list like the others** (`WeekReview`), so its rows drag,
tick and open as any row does, and `cadence task list --list review` and an AI get
it for nothing. What makes it a review is two headings whose rows carry their
answers (`DECIDE`, `list.js`). Three decisions in it:

- The week is the last seven days. A calendar week is empty on the Monday morning
  somebody sits down to this.
- Its count is only there from Friday to Sunday (`WeekReview.isTime`), and there
  is no notification. It is what needs deciding, and not how much was done.
- "Keep" only touches `updatedAt`. That is enough for Stalled to leave it alone
  for another fortnight, and there is no second kind of snooze to explain.

It cannot say how often something has been put off: nothing records that.

**A row does not repeat its heading** (`meta` and `when`, `list.js`): not the
project under a project, the tag under a tag, or the day under a day. It is the
"never state a thing two ways" rule, and it is also what makes a row one line.

`Preferences.showsOverdue` is one flag across every surface: the Today and
Upcoming lists, the menu bar agenda, and the counts they carry. Each applies its own reading of
"late" — the menu bar also puts away a block that ran out earlier today, the
list does not, because a list of today's work that drops this morning's 10:00
at 10:30 is hiding today. Write it through `AppModel.showsOverdue`, never
`Preferences` directly: the list observation and the sidebar badges restart off
`query`, and setting the preference alone leaves both stale.

The detail is a card in the page, over the window (see "The card"). It was a
separate floating window once (`TaskDetailPanelController`), and most of what
that cost — stranding itself on the desktop when the main window was
minimised, floating over other applications, needing an event monitor to
learn it had been clicked away from — came from being a window whose
visibility was decided by a view inside another one. Asked for with the main
window closed or in the Dock, the window now comes with it (`CadenceApp`,
`onChange(of: model.inspectRequests)`).

The panel follows `selection` while it is open, and only then —
`AppModel.inspect(_:)` is the explicit ask (double-click, ⌘I, a link) and bare
`inspectedID` assignment is the follow. Opening on the first single click was
the obvious reading of "I have to click twice" and is the wrong fix with a
mouse: a single click is also how a row is selected to drag, complete or
arrow through. That is the **list**. In the calendar a press let go without
dragging does open it, as in the system's Calendar, which the user asked for. (A
finger is different, and a tap opens it anywhere — see "On another device".)
Clearing the selection closes it; so does Escape.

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

**A repeating task is one task at a time** (`RepeatRule`, `RepeatSeries`).
Finishing it, in `TodoRepository.setStatus` and nowhere else, makes the next.

- The next one's id is worked out from the last one's, so two copies that both
  finish it out of touch make one task and not two. Never give it a fresh UUID.
- `repeatDay` is the day this one of the series is *for*, and `dueAt` is where it
  has been put. The next is counted from the first, so moving one moves only it.
- Cancelling skips one. Clearing the rule or deleting the task ends the series.
- Anything that may finish a task passes `makingNext: true` to `mutate`, or
  undoing it leaves the next one behind. Putting one back takes the next one
  away only if nobody has touched it (`updatedAt == createdAt`).
- `RepeatRule.phrase` is what `RepeatRule(phrase:)` reads. The page's form makes
  words too, so there is one reader. A subtask has no rule of its own.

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

The main window's content — sidebar, list, calendar, detail — is a web page
in a `WKWebView` (`Cadence/WebUI/`, hosted by `Features/Web/`). It replaced
the SwiftUI views in 0.15.0, and those were deleted rather than kept as an
option: two interfaces is two places for every change to be made and one of
them to be forgotten.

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
had, and the ones the menu bar popover still has. The whole state is sent on every change; a diff protocol would be a
second description of the model that could be wrong.

The page is plain scripts sharing one global, `C` — no framework, no build
step. `C.render` makes HTML from `(state, ui)` and `C.morph` reconciles the
DOM by `data-key`, which is what keeps a focused field, a scroll position and
a running transition alive across a redraw. Every colour is a variable at the
top of `app.css`; that is the whole theming story.

**The card** (`card.js`) is where an open task is drawn, and an event from
Apple's calendars. It was a panel docked at the right edge until the user pointed
at the system's Calendar: it took its width from the month, so every title was cut
shorter to read one. It goes beside what was pressed, over everything, and moves
nothing. On a phone it is the whole screen.

- Anything pressed outside it closes it, without swallowing the press. Something
  being dragged hides it, as it may be going to what is underneath.
- A change made *in* it does not move it (`held`), though what it points at may
  have gone to another day. The next button would be gone from under the pointer.
- `C.ui.event` is the page's alone: the app has no idea an event is open. What is
  in one (`eventDetails`) is asked for when it is opened, and is not in `state()`.
  A server has only what `SharedCalendar` was sent, and says no more than that.
- An event's notes are other people's words, often HTML. `plain` keeps the text.
- It lies over the header, so its rectangle is reported as not being the header
  (`reportChrome`), or a press on it would drag the window.

**⌘K** (`palette.js`) is one field for tasks, lists and commands. Tasks are
looked for in Swift (`TodoRepository.search`, the same words as
`cadence task list --search`), because the page only has the list on screen; it
is `LIKE` and not a full-text index, which finds nothing in the middle of a
Chinese sentence. What is being looked for is never part of `state()`, which goes
to everybody watching. Something new that can be done from a menu belongs in its
`commands()` as well.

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

**A device may vouch for one more: its own Home Screen.** To iOS a page
added to the Home Screen is a separate browser with no cookies, so it arrived
as a stranger and was asked for a code. The page (`C.offerHomeScreen`) asks
`POST /api/handoff` for a one-time code and puts it in the `start_url` of
`/manifest.webmanifest`; the icon opens on `/pair#code`, and the pair page,
seeing it is standalone, presents it without a button. Three things hold it
together: `GET /pair` from a device that is in redirects to `/` (the icon
opens that address on **every** launch, forever); a wrong code longer than
eight characters is not counted as a guess at the digits (same reason — the
spent code is presented again whenever the icon's cookie is gone); and the
same code is handed back until it is used, so a reload does not kill the one
an icon was just made with. The manifest itself is given to anybody: the code
goes in only for a caller who already has it.

**`#top-edge` keeps iPadOS from blurring the header.** From a Home Screen icon
the system fades the page's top into the status bar, some 45pt down, over the
header's buttons. No meta tag or CSS property turns it off. WebKit does, when a
hit test at the middle of the top edge (4px down) finds something `fixed` or
`sticky`, about as wide as the viewport, over 10px tall and opaque
(`LocalFrameView::fixedContainerEdges`, `_shouldHideTopScrollPocket`); that
colour is then carried up behind the status bar. **Not as tall as the page**:
26.0 rejects that, so making `#app` fixed is not the shortcut it looks like.
Nor may an empty `#layer` lie over it. On an iPad the edge is not sampled again
once the page has been touched, so the strip is there from the first paint, and
by the same reading a switch to dark leaves the old colour until the next
launch. No simulator here: the check asserts the conditions, not the result.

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
list, the selection, the open task, the week on the grid — is, from a Mac, still
the one `AppModel`'s, so a device and the window follow each other. From a
server each device has an `AppModel` and a `WebBridge` of its own on the one
database (`WebSharing.bridge(for:)`, eight at most), and with them its own undo.
`version` counts from the time of day so that a page left open on a view that has
been let go is behind the one that replaces it.

**A phone** is the same page with `.phone` on the root (`C.phone`: under 560pt,
never the app's window): list *or* calendar, the sidebar and an open task each
over the whole of it, and bigger type and targets. Everything about it is in the
last section of `app.css`. Its month is marks, with the list of the day that was
pressed under it.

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
- **SwiftUI puts `titlebarAppearsTransparent` back**, so the window asks
  SwiftUI for it: `.windowStyle(.hiddenTitleBar)` on the scene. For a while
  it was set on the `NSWindow` and re-checked on every `didUpdate`
  (`CadenceWebView.holdChrome`), which holds only while events are arriving.
  A window sitting in the background gets none: the day before release a
  copy that had simply been left alone was measured with an opaque bar over
  the page's header, half the list's name under it. `holdChrome` is still
  there for the traffic lights, which the title bar lays out again whenever
  it likes, and as a second line for the rest. **Measure the chrome on a
  window that has been idle**, not one a script has just been talking to.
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
- **A field with no `value` in its HTML is the person's.** `morph` put every
  field that had lost the caret back to what the model said, and for the
  composer, a new subtask and the note on a timer that was nothing: half a
  sentence went with the first click elsewhere. They are left alone now, so
  whoever files one has to empty it.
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
- **With the display asleep, every click in the checks times out.** WebKit has
  no active screen to place the pointer on, even headless; a bare page fails
  the same way, "`<html>` intercepts pointer events". At 30 s a check it looks
  like a hang. `caffeinate -d -u -t 300 &` first.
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
the caret on a new line, where the SwiftUI interface made a row called "New
Subtask". The page decides because only the page knows what is selected,
focused and open.

What a script still cannot tell you: anything about a real finger on a real
iPad, how a drag *feels*, a Chinese input
method, VoiceOver, and dragging the window by its header. Say so rather than
implying it.

## The server, and keeping two copies the same

Where the tasks are kept is the user's choice (Settings › Storage), and **this
Mac alone is the default**. The other choice is a Linux server: `cadence serve`,
built from `Package.swift`, which compiles *the same files* as the app —
`AppModel`, `WebBridge`, `WebServer`, the page. What only a Mac has is stood in
for by name in `Server/LinuxPlatform.swift`, so there is no second version of
the model. How to run one is `docs/server.md`.

**A Mac that uses a server still has every task in its own database**, and
everything in the app reads and writes that. `SyncEngine` carries changes both
ways and nothing else knows it is there. That is why the menu bar, Reminders
and the `cadence` command work offline, and why leaving a server moves nothing.
Asking the server for each thing instead was the obvious design and would have
cost all of that.

- `SyncLog` (`v16_sync`) is **triggers**, because the app and the command are
  two processes and only the database sees both. One row per row, holding when
  it last changed. `externalEventID` is left out: it is this Mac's calendar's.
  A new column on a synced table has to be added to `SyncLog.tables` *and* the
  update trigger remade in a new migration, or it silently does not travel. And
  to `since16`, as `v16_sync` runs before it exists; see `migrateRepeat`.
- The later change stands, row by row. `changedAt` is never less than one more
  than what it replaces, so an edit to something you can see beats it whatever
  two clocks say.
- Rows are not independent, so `SyncMerge.settle` puts right what two correct
  copies add up to: two blocks on one task, two tags with one name, a subtask
  of something deleted (kept, and moved out from under). It decides from what
  is in the rows and never from which copy it is, or the two would each repair
  it differently for ever. What it changes is an ordinary change and travels.
- Anything `apply` stores *differently from what was sent* must be logged as
  news (`Outcome.altered`, `.elsewhere`), or the copies differ and neither
  knows. `testCopiesAgreeWhateverHappened` found that on its first run; after
  touching any of this, run it with `CADENCE_SYNC_SEEDS=400`.

**On a server nobody is trusted for being on the same machine.** On a Mac
loopback is the person at the keyboard; a development box has other people on
it, and an SSH tunnel makes everybody arrive over loopback. So
`Reach.server` has `trustsLoopback: false`, files are made `0600` (`umask` in
`main.swift`), and it listens on loopback unless told otherwise.

**It may be on the open internet** (`--address https://…`, which is how it runs on
Fly). Then anybody can ask, so what a stranger can make it do is bounded: 16 KB of
head, 8 KB of body, a connection read 64 KB at a time and only as fast as it is
dealt with, 128 callers who have not finished asking. Five wrong guesses end the
six digits but **not the link**, or guessing would be a way to keep the owner out.
The page has a `Content-Security-Policy`: no inline handlers, nothing loaded from
elsewhere. `scripts/public-test.py` attacks the image that ships; run it after
touching `WebServer` or `WebSharing`, and with an address against a live one,
where it only asks.

A server is in UTC and "tomorrow at two" is not. The Mac sends its time zone,
locale and accent colour with each exchange; `ServerPerson` keeps them and
starts the process again when they change, because formatters made in the old
zone are all over the program. The command adopts them too.

```sh
scripts/server-dev.sh            # the shipping image, on made-up tasks, :8792
scripts/server-dev.sh test       # every page check, against it
scripts/sync-test.py             # the scratch app and that server, connection cut
scripts/public-test.py           # what a stranger on the internet gets, from the Fly image
scripts/mcp-test.sh              # an AI let in, by the real clients and a real browser
scripts/push-test.sh             # a phone told when something starts
```

Traps:

- **swift-corelibs-xctest cannot run a synchronous `@MainActor` test** — it
  dies casting the method before the first one starts. Tests in a `@MainActor`
  class are `async`, and so are `setUp` and `tearDown`.
- **Linux sends no `UserDefaults.didChangeNotification`** and writes settings
  out when asked: say what changed, and `synchronize()` before exiting.
- **Foundation on Linux says `en_001` whatever `LANG` is**, which writes
  "7 Aug". Anything shown to a person goes through `Region.locale`.
- **The test host opens the app's database.** It is in memory under XCTest now
  (`AppDatabase.onDisk`); before that, a test run would have put an unreleased
  migration on somebody's real tasks.
- Swift 6.1's `libswiftObservation.so` does not link (`swift::threading::fatal`),
  and its static Foundation does not either. 6.2 does both.
- **A server that goes away does not always hang up.** Through OrbStack's proxy,
  now and then, and always when a machine loses its power, the Mac's listening
  connection stays open to nobody. Only the timeouts in `SyncEngine` notice, so
  it can take 47 seconds. `sync-test.py` freezes the server to check it.
- `plutil -insert` rewrites `Info.plist` without its comments. Edit it by hand.

**Apple's calendars reach other devices only by being sent** (`SharedCalendar`,
`POST /api/calendar`): a server has no EventKit, so an iPad that had shown the
Mac's meetings lost them when the tasks moved to one. Whole each time, in a file
beside the database and not in it, dropped with the device that sent it, and
**off until asked for** — it puts the titles of meetings on a server.

**Settings › Devices is about whichever machine the devices open.** With a server
that is the server: the panel asks it for its list and its codes
(`/api/devices`, for a device that is already in). In 0.16.0 it went on offering
the Mac's own address, and the user met it before we did.

### Letting an AI in

`/mcp`, for Claude on a phone (`MCP`, `AgentAccess`). Only on a server with an
`--address`: OAuth sends people between addresses, so it needs one, and HTTPS.
This is not the MCP server that went in 0.14.0 coming back. That was a second
description of the app; this is a list of which commands are tools.

- **A tool is a `CommandSpec`.** Its schema is made from the `ArgSpec`s and
  calling it runs the command. A new argument is there by itself; a new command
  has to be put in `MCP.tools`, and nothing that deletes for good may be. What
  the help says to a shell is reworded by `spoken`, and `testMCPOffersNoWay…`
  fails if a `--flag` or a tool that is not offered gets through.
- **An AI is not a device.** Two lists, two kinds of secret, and neither opens
  what the other does. `Contents.agents` is optional because a `devices.json`
  that does not decode reads as empty, which puts every device out.
- Pressing Allow means something only because the page's own request carries a
  device's cookie. That cookie is `SameSite=Strict`, so arriving from claude.ai
  brings none; the page has to ask again by itself (`/oauth/question`).
- A client's id *is* what it registered with, so there is no list of clients for
  a stranger to fill. The name in it is only a claim. Where the answer goes is
  not, and is what the page shows and warns about.
- A refresh token that has been exchanged works for a day more. Claude asks
  twice at once now and then, and ending one means connecting it all over again.
- Two protocols on one address: `initialize` up to 2025-11-25, and 2026-07-28,
  which has no beginning and repeats itself in headers. Claude uses both.
- Times go out in the user's zone and every answer says what time it is. Given
  UTC, a model does the sum, and sometimes gets it wrong.

### A widget on a phone

`/widget` (`WidgetAccess`, `WebUI/widget/`). A widget has to come from an app,
and one of ours would need a developer account or signing again every week, so
it is a script for **Scripting**, an App Store app. The server zips the script
when it is asked for; there is no built copy to go stale, and nothing in it
about anybody's server.

- Its key is a third kind, after a device's and an AI's, and opens the least:
  `/api/widget` and the ticks. It is in somebody else's app. It belongs to the
  device it was set up from and stops with it.
- Nothing is typed: the page asks for a code while it is open, and the link that
  opens the script carries it. Asked for beforehand, because iOS opens an app
  from a press and not from an answer that comes after one.
- Everything it shows is put into words by the server. What is late, which day,
  what is next: a second copy of those rules in a script on a phone is one
  nobody updates.
- A tick stays in sight for ten minutes and can be taken back, by the widget
  that made it.

`scripts/widget-test.sh` runs the script in a stand-in written from Scripting's
documentation. It does not know what iOS makes of the layout; only a phone does.

### Notifications on a device

`PushAccess`, `WebUI/sw.js`, `WebUI/js/notify.js`: what `NotificationService` says on a
Mac, sent by a server. Only with an `--address`, because a browser wants HTTPS, and on
iOS only from the Home Screen icon.

- **Nothing is scheduled.** Every five seconds it looks at what came due since the last
  look, so a task that was moved needs nothing taken back. What was said is kept in
  `devices.json`, so that starting again does not say it twice.
- The address a device gives belongs to the device and goes with it. It is only ever
  posted to if it is a browser maker's (`isPushService`): a page chooses it.
- It is posted with the `curl` in the image. `URLSession` on Linux needs `libcurl`, which
  is not inside the binary, and `cadence` then did not start at all without it. **Do not
  import `FoundationNetworking`.**
- The signing key (`Push.key`) is made once. With a new one every device would have to turn it on again.
- Off until somebody presses, device by device: a phone and a Mac on one desk both speak.
- iOS has no buttons on a page's notifications, so no Complete and no Snooze.

`scripts/push-test.sh` plays Apple and opens what it is sent. What iOS shows, only a
phone does.

`scripts/mcp-test.sh` is the protocol's own clients, a real browser and HTTPS;
`scripts/public-test.py` is everybody who should not get in.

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

A picture cannot show a drag — `scripts/web-test.sh` is what checks those —
or anything about feel rather than appearance. Say so rather than implying
otherwise.

The **menu bar** can be pressed from a script without bringing the app
forward — `click menu item "Settings…" of menu 1 of menu bar item 2 of menu
bar 1` — and that is the way into Settings. The windows themselves cannot be
reached that way: System Events lists none for a copy running in the
background. The accessibility API does (`AXUIElementCreateApplication(pid)`,
`AXWindows`, then `AXPress` on the button), and needs nothing brought forward. Do not
let System Events pick the scratch copy, even by `unix id`: both processes are
called Cadence, what it hands back is looked up again by that name, and it has
read and scrolled the user's own Settings window instead. Settings opens on the tab it was left on (`settingsTab` in
defaults), which is also how a script gets a picture of one particular panel.

**The README's pictures come from `scripts/screenshots.sh`**, never from the
installed app: made-up tasks, a bundle id of their own, a solid background so
no blur of the desktop gets published. Retake them after a change to how the
window looks, on a Retina display that is awake.

**The demo at the top is `scripts/promo.sh`**, in both languages, in half a minute
once it is built. It photographs the real page a frame at a time, stepping the
animations itself. The README says what is acted in it: the commands are run, and no
model is asked. `README.md` and `README.zh-CN.md` are changed together.

`ai-*.png` are the exception: one conversation, put together by hand. The first is the
real Allow page (registered as Claude with claude.ai's own callback, so that it says
where the answer goes), the calls in the second were really made through `cadence mcp`,
and the third is the database afterwards. The chat is drawn and the README says so.
Keep it that way: no picture of somebody else's app that we did not take.

`LiveCLITests` run against the real `claude` CLI and spend the user's tokens —
opt in with `TEST_RUNNER_CADENCE_LIVE_CLI=1` and only when it earns it.
