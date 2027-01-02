# Changelog

What changed, in the words of somebody deciding whether to install it.

These notes are **shown inside the app**: `ReleaseFeed` reads the GitHub
release body and `UpdateBanner` renders it in the update sheet. So they are
read by a person looking at a small panel, wondering whether this is worth
restarting for — not by anybody browsing a repository. Write what is different
for them. Commit titles are not that.

Add to `## Unreleased` as you go. `scripts/release.sh` refuses to publish while
it is empty, and turns it into the version's section on the way out.

## Unreleased

## 0.27.0 — 2027-01-02

- **Notifications on your iPhone and iPad**, if you use a server on the internet.
  Five minutes before anything with a time, and when it starts, whether or not a Mac
  is on. Update the server, open Cadence from the Home Screen, and turn on
  Notifications at the bottom of the sidebar. Each device has its own switch, and
  they are off until you do. Needs iOS 16.4.

## 0.26.0 — 2027-01-01

- **A task opens in a card beside it.** It used to open in a panel that took its
  width from the calendar. Now it lies over the window, pointing at what you
  pressed, and nothing behind it moves. Press anywhere else, or Escape, to put it
  away.
- **One press opens, in the calendar.** It took two. In the list one press still
  selects, and two open.
- **Calendar events open too.** Press one to see when it is, which calendar it is
  in, where, who is invited, and its notes and links. They are still changed in
  Apple's Calendar. On a device that opens your server, an event shows its title
  and time, which is all your Mac sends.

## 0.25.0 — 2027-01-01

- **Go to any month.** Press the calendar's title and pick from the months of a
  year, or from the days if you are looking at a day or a week. There is also
  **Go to Date…** in the Calendar menu (⌥⌘T) and in ⌘K, where a day can be typed.
  The months are in every date picker too: press the month's name.
- **A narrow month shows the whole month.** Beside a list, or on a phone, the
  month had only the day you pressed under it. Now everything in the month is
  there, a day after another, and pressing a day goes to it.

## 0.24.0 — 2027-01-01

- **A weekly review.** One list to go down in a few minutes: what you finished in
  the last seven days and the time you recorded, by project; what is past due and
  what has stalled, each with its answers on the row (today, Monday, another day,
  no date, cancel); and the week ahead, with how much each day has been given. It
  is in the sidebar, which says how much there is to decide from Friday to Sunday
  and is quiet the rest of the week. An AI you have let in can read it too.
- A task you have edited no longer counts as stalled because the last note on it
  is old.
- A window left open overnight moves on to the new day by itself.
- `cadence task list --tag` lists what has the tag, where it found nothing, and a
  task added as already done is in the Logbook.

## 0.23.0 — 2027-01-01

- **Press ⌘K to find anything.** A few letters find a task by its title, its
  notes, what you logged on it, its project or its tags, including ones you
  finished long ago. The same field goes to a list, or does something: a new
  project, a week on the calendar, the Time Report. ⌘F opens it too, and on an
  iPad or a phone it is the magnifying glass above the lists.
- Something half typed, a new task or a note on where the work got to, is no
  longer lost when you click elsewhere before finishing it.

## 0.22.1 — 2027-01-01

- On an iPhone's Home Screen, the buttons along the top are no longer cut off at
  their upper edge.
- On an iPad's Home Screen, the sidebar's grey goes all the way up, without a
  white band above it.

## 0.22.0 — 2027-01-01

- **The calendar opens on a month, with your tasks written on their days.** Tick
  one where it is, drag it to another day, or press an empty part of a day and type.
- **A week is each day's whole list**, not a grid of hours with room for three. Press
  Hours to see the grid underneath when something needs a time; it stays as you
  leave it. A single day always has its hours.
- **On a phone** the month is a row of dots for each day, and pressing a day lists
  what is on it.
- A time typed onto a day, like `call Dana 3pm`, is that day at three and not the
  next three o'clock there is.
- What you finish stays on its day in the calendar, crossed out.

## 0.21.0 — 2027-01-01

- **Tasks can repeat.** Every day, every weekday, every two weeks on Monday and
  Thursday, every month on the 1st or the last day, every year, for ever or until a day
  you choose. Set it with Repeat in a task's details, or type it:
  `Check the card every month on the 1st until Dec 31`.
- **There is only ever one of them on your list.** Tick it, on any device, and
  the next one appears with its notes, tags, time and subtasks. Doing it late
  does not move the ones after it, and any you missed are passed over.
- Ticked it by mistake? Undo, or untick it, and the next one goes again. To skip
  one, set it to Cancelled. To stop, choose Don't Repeat.
- An AI or the `cadence` command can set it too, with `--repeat "every monday"`.

If your tasks are on a server of your own, update the server before your Macs.

## 0.20.0 — 2027-01-01

- **Upcoming is everything with a date, and Anytime is everything without.**
  Upcoming goes a day at a time for a week and then by the month, however far
  off. Anytime is what could be done whenever. Nothing is in both, and nothing
  open is in neither.
- **The menu bar's week is called Next 7 Days**, and so is the one on your phone.
- **Lists are easier to read.** A task no longer repeats its heading — not the
  project under that project, nor "Today" under Today — so more of them fit. A
  task on another day says which day, not only the hour.
- A reminder typed on your phone for today is in Today.

## 0.19.1 — 2026-12-31

- **Reminders can be put right when macOS stops letting Cadence in.** Syncing
  would stay switched on and quietly do nothing, and Sync Now only said that it
  needed access. Now it asks for it, and Settings › Calendars says when the list
  is not being kept in step.

## 0.19.0 — 2026-12-31

- **Today and Upcoming on your iPhone's Home Screen.** With your tasks on a
  server that is on the internet, open its address with `/widget` on the phone
  and follow the four steps. Tick a task without opening anything; press one to
  open it. There is one for the Lock Screen too. It is drawn by Scripting, an
  app from the App Store, and can see those two lists and nothing else.

## 0.18.0 — 2026-12-31

- **Upcoming is the one list to keep open.** It now starts with today, and
  anything late, and goes on through the next seven days, a day at a time. It
  used to leave today out, so getting ready for the week meant going back and
  forth between two lists. Whatever is further off stays in Anytime until it is
  a week away.
- **The menu bar's Today is only today.** Tomorrow and after are under Upcoming,
  next to it in the switcher, where each day has its own heading: before, a task
  later in the week said "All day" without saying which.
- Grouped by day, next month no longer appears ahead of the days before it.

## 0.17.0 — 2026-12-31

- **Your tasks in Claude, on your phone and on the web.** With your tasks on a
  server that is on the internet, Settings › Devices shows an address to give
  Claude, or another AI, as a custom connector. It asks once, on a device you
  have added, whether to allow it — there is no password. It can then read, add,
  schedule and finish tasks and find free time, with your Mac off.
- It sees when you are busy and not what your meetings are, and it cannot delete
  a task for good. Remove it from the same list and it is out at once. Update
  your server as well as your Mac.
- `cadence mcp` offers the same to an AI app on your Mac, without a server.

## 0.16.3 — 2026-12-30

- **The `cadence` command installs with a click on any Mac.** Settings ›
  Planning › Command line › Install now asks macOS for permission where it
  needs it, instead of handing you a command to paste into Terminal. The panel
  also notices when you have put it there yourself.

## 0.16.2 — 2026-12-30

- **Your Mac's calendars on your phone and iPad.** With your tasks on a server,
  turn on Settings › Calendars › Show these calendars there too, and your
  meetings are on the calendar everywhere. It is off until you say so, because
  it puts the titles of your meetings on your server.
- A device that opens your server is no longer told to allow calendar access in
  System Settings, where there is nothing to allow.

## 0.16.1 — 2026-12-30

- **Add a phone or an iPad to your server from Settings › Devices.** With your
  tasks on a server, that panel now shows the server's address, its code and the
  devices on it. It went on offering this Mac's own address, which only works
  near the Mac and while it is on.

## 0.16.0 — 2026-12-30

- **Your tasks can live on a server, so your iPad works with the Mac shut.**
  Settings › Storage. It is a choice, and staying on this Mac is still the
  default with nothing to set up. With a server, this Mac keeps a complete copy:
  it works offline, sends what changed when it is back, and you can stop using
  the server at any time without moving anything.
- The server is Cadence itself, on any Linux machine: a small one on Fly, at an
  address only devices you have added can use, or the development box you already
  reach by SSH, where an agent can file tasks with `cadence` at any hour. The
  guide is `docs/server.md` in the repository.
- **Cadence fits a phone.** Open it in an iPhone's browser, or from its Home
  Screen: the list and the calendar one at a time, larger type, and buttons a
  thumb can hit.
- On a server every device has its own view, so changing lists on your phone
  leaves your iPad where it was. Picking a date on a touch screen no longer
  brings the keyboard up over the calendar.
- **The `cadence` command reads a plain date and time**, such as
  `--at 2026-12-19T14:30`, as this Mac's own time. Its help always offered
  that form, and the command refused it unless a time zone was added.

## 0.15.2 — 2026-12-24

- **The top of the page is no longer blurred when Cadence is opened from an
  iPad's Home Screen.** iPadOS was fading the header into its status bar, so
  the list's name and the layout buttons were hard to read and to press.

## 0.15.1 — 2026-12-24

- **Adding Cadence to an iPad's Home Screen no longer asks for a second
  code.** To iOS the icon is a separate browser, so it used to open on the
  page asking for six digits from a Mac that might be in another room. Now an
  iPad that has already been added vouches for its own icon: add to the Home
  Screen from Safari, open it, and it is in. It shows up in Settings › Devices
  as its own entry, "iPad · Home Screen", and can be removed on its own.

  An icon made before this update still asks once. Remove it and add it again
  from Safari.

## 0.15.0 — 2026-12-24

- **The window has been rebuilt from the inside.** The sidebar, the list, the
  calendar and a task's details are drawn afresh, and the four things that
  were awkward are the four that changed most:

  - **Dragging a task onto the calendar** shows the block where it will land,
    with its start and end, before you let go. It snaps to the quarter hour,
    the grid scrolls when you hold near its top or bottom, and a day's heading
    takes a task as an all-day one.
  - **Blocks resize from either edge** — including fifteen-minute ones, which
    could not be resized at all — and say their times and length as you pull.
    Drag a block back onto the list to take it off the calendar.
  - **A task's details open inside the window**, as a panel on the right,
    instead of in a separate floating one. Title and notes first; date, time,
    length, project, priority and tags are a row of small buttons under them.
    It stays open while you click around, so you can read it and drag at the
    same time. Escape closes it.
  - **Switching between list, calendar and both no longer resizes the
    window.** The panes open and close where they are.

  The sidebar's width can be dragged, and it slides over the content when the
  window is too narrow to hold it. Subtasks can be dragged into order, and a
  task dragged beside a subtask becomes one. Everything is one undo step, as
  before.

- **Cadence on an iPad, or any other device.** Settings › Devices. Leave it
  on "This Mac only" and nothing changes: the same window can be opened in a
  browser on this Mac, and nothing off it can reach it. Switch it to devices
  you add, and the Mac shows a code — point the device's camera at it, or
  type six digits — and that device is remembered from then on. **There is no
  password.** A device you no longer want is one click on Remove.

  On a touch screen, hold a task for a moment to pick it up; tap it to open
  it. The connection is not encrypted on its own, so away from home come in
  over Tailscale or a VPN rather than open Wi-Fi.

- Two things work differently on purpose. A subtask can no longer have
  subtasks of its own — the list never showed them. And an all-day task on
  the calendar is selected by one click and opened by two, like a row.

## 0.14.0 — 2026-12-19

- **The window is lighter, and gives each pane its own room.** The list and
  the calendar now sit on white rather than the window's grey, and each smart
  list carries its own colour — in the sidebar and on the name in the toolbar,
  which is the one place that says which list you are reading.

  The layout switcher has moved to the right edge, where it stops reading as
  part of the list's name. The sidebar has its own space: showing it widens
  the window and hiding it takes that width back, so the list you have sized
  stays the size you made it instead of being squeezed. Each layout remembers
  its own width, and switching between them no longer animates the window —
  the slide was the stutter, the detail swapping at the old width and the
  window catching up a fifth of a second later.

  Search has come off the toolbar for now. It took a third of the bar to
  offer something you can still do from the command line with
  `cadence task list --search`, and it will come back when it is worth the
  room.

- **Three smaller things in the window.** Work more than a week late no
  longer shouts: it says "2w overdue" or "4mo overdue" in grey rather than a
  red "118d overdue" on every row — red is for what you could still rescue
  today, and a column of it means nothing. Tags with nothing in them are
  gathered behind one "N unused" row, so the sidebar is the tags you use
  rather than every label you have ever typed. And the calendar on its own
  now puts the dates it is showing in the window title, the way every other
  layout puts what you are looking at there.

- **The list's name in the toolbar is now how you change list.** Click
  "Today" and every smart list, project and tag is there. Switching used to
  mean opening the sidebar — a whole column borrowed to answer one question,
  and the first thing you put away again in a narrow window.

  The sidebar is still where projects and tags are made, renamed and dragged
  onto. It is just no longer the only way to get between them, and with it
  closed the window now narrows to the width of the list rather than
  reserving room for a column that is not there.

- **Each layout keeps the window size you gave it.** Leaving Split used to
  leave a single list stretched across a window that had been sized to hold a
  calendar beside it, and the only way back was to drag the edge — every
  time. Width *and* height are now remembered per layout and given back, so a
  short list stays short and going to Split and back does not quietly
  overrule you.

- **The sidebar is in the View menu**, as Hide Sidebar / Show Sidebar with
  ⌃⌘S, and it stays where you put it between launches. The toolbar button was
  the only way to it, which made it the one pane in the window with no menu
  item and so no shortcut.

- **Working hours are gone from Settings.** They set when your day started and
  ended and whether weekends counted, and almost nothing used them: the
  calendar scrolled to the start hour, a task given a date with no time got
  that hour, and slot-finding stayed inside them.

  The calendar now opens an hour before the earliest thing actually on that
  day, which is more useful than an hour you set once and forgot — and the
  hour it opens on is no longer sliced in half by the day header. And
  `cadence free` searches the whole range you give it — say the hours you mean
  with `--not-before 9am --not-after 6pm` on the search that needs them,
  rather than once in a panel for every search after.

- **Cadence no longer has an AI of its own.** The chat workspace, the
  Knowledge workspace and the memories behind it, the characters, the
  unattended runs, the Break Down / Estimate / Find a Slot buttons and the
  MCP endpoint are all gone. Nothing is left to configure in Settings, and
  the window is one place again: your projects and tags on the left, your
  list and calendar on the right.

  Not because it worked badly. Because you already have an AI you trust and
  have tuned, and asking you to tune a second one built into a task manager
  was the wrong way round. The intent is the opposite — to give the CLI you
  already use a way to drive Cadence directly. That is being built next.

  Your tasks, blocks, timers and notes are untouched. Anything the assistant
  had written down about you is no longer read, and the conversations are no
  longer shown.

- **There is a `cadence` command now, and it is the point of the above.**
  Settings › Planning › Command line installs it; after that your own agent
  can run `cadence task add`, `cadence agenda`, `cadence free --minutes 90m`
  and forty-odd other commands. No port, no token, nothing to pair, and it
  works with Cadence closed.

  Everything the app can do to a task, this can do: create, find, edit,
  complete, delete, reorder, schedule, move and resize blocks, run timers,
  record time and notes, manage projects and tags, find free slots, report on
  where time went, and read or change the planning settings.

  It was built for an agent rather than adapted for one. `cadence schema`
  prints the whole command surface as JSON, so a model learns the tool in one
  call instead of being handed a prompt somebody has to remember to update;
  every command takes `--json`; ids are short like git's and any unambiguous
  prefix works; and `--help` and the schema are generated from the same
  declarations, so they cannot disagree.

  If Cadence is open while a command runs, the window keeps up — it notices
  writes from outside itself within a couple of seconds.

  One thing to know: writes from the command line do not go into the app's
  undo stack, so `cadence task rm` is the one command that cannot be taken
  back. It asks for `--force` when there is anything to lose, and suggests
  `--status cancelled` instead.

## 0.13.1 — 2026-12-16

- **The menu bar follows the list you picked — header and count both.**
  Pointing the popover at a project left everything above it still reporting
  today: the line above the list said "3 still open" about today's three, and
  the number in the menu bar counted today as well, so a project of three
  tasks sat under a badge reading 7. Both now describe the list you are
  looking at, and the header adds how much of it is late. A running timer
  still takes the menu bar over, as before.
- **The detail panel stays where it belongs.** It floated above every other
  application, so a task's notes sat over whatever you had switched to, and
  minimising the window left it behind on an empty desktop with no way to
  dismiss it. It now goes to the Dock with the window it came from and sits
  behind other apps like any ordinary window. Clicking anywhere outside it
  puts it away — the empty part of the list, the calendar, the sidebar — while
  clicking another task moves it to that task instead.

## 0.13.0 — 2026-12-15

- **The menu bar can show a project or a tag, not just today.** There is now a
  switcher in the top right of the popover: pick a project, a tag, or Upcoming,
  Anytime and Stalled, and the list below follows. It stays where you put it
  until you move it. What is *above* the list does not change — "Up next",
  what is still open, and the count in the menu bar itself all go on reporting
  today, because those are the things you put a clock in the menu bar for.
- **A task added from the menu bar now lands where you added it.** Two things
  were wrong. It inherited whichever list the *main window* was on, so one
  typed into today's popover while the window sat on a project got that project
  and no date — which left it out of the agenda and out of the list you were
  looking at, both. And tasks with no time on them were ordered by title, so
  even when it did appear it went wherever its first letter fell. The composer
  now files into the list the popover itself is showing, and work without a
  time keeps the order you put it in, newest last.
- **The detail panel follows what you click, and Escape puts it away.** It
  used to take a click to select a task and a second one to open detail, and
  then stayed up until you closed it by hand. Now the second click is only
  needed once: while the panel is open, clicking any task re-points it,
  clicking empty space closes it, and Escape closes it from the keyboard.
  ⌘I still opens detail for the selected task. It also stays where you put it
  while following, instead of sliding to the pointer every time.
- **Tags can be made, renamed and deleted from the sidebar.** The Tags section
  now carries the same three actions Projects has, and it is there before you
  have any tags — it used to be hidden until one existed, so the place you
  would look to make your first one was the place that said tags were not a
  thing. Deleting a tag takes it off every task that had it and leaves the
  tasks alone.

## 0.12.0 — 2026-12-15

- **New tags can be made where you need them.** The task panel used to offer
  only the tags you already had, so a tag you had not thought of yet could not
  be put on the task that made you think of it — you had to go and capture
  something with a `#` in it first. There is now an "Add tag" field under the
  tags: type a name and press return. An existing name attaches that tag
  rather than making a second one with different capitals.
- **Your tasks can now live in Apple Reminders too.** Switch it on in
  Settings › Calendar and Cadence keeps a "Cadence" list in Reminders with
  every open task — due on its day, or at its time if it is on the calendar —
  so they reach your iPhone and Watch. Tick one off there and it is completed
  here. Add a reminder to that list — typed, or said to Siri — and it turns up
  as a new task in your Inbox, or on the calendar if you gave it a time. ⌘Z
  takes either back. Everything else is still edited in Cadence: a change made
  to a task in Reminders is put back on the next sync.

## 0.11.1 — 2026-12-07

- **Update checks no longer run into GitHub's rate limit.** "GitHub is
  rate-limiting this network" was by far the commonest thing a failed check
  said, and it was never about Cadence: GitHub allows 60 unauthenticated
  requests an hour per network address, shared with every other tool on the
  machine, so a Mac that also runs `git`, `gh` or a coding agent can be out of
  budget before Cadence asks once. The check now reads a small file published
  with each release instead, down the same road as the download itself, where
  there is no such allowance to run out of. The old route is kept only as a
  fallback. If a check does get refused, Cadence now waits until the hour
  GitHub names rather than asking again in half an hour.

## 0.11.0 — 2026-12-07

- **Cadence can open itself when you log in.** Settings › Planning › On this
  Mac. It sits beside the menu bar switch because the two go together — the
  agenda in the menu bar is only there while Cadence is running. macOS asks you
  to allow the login item the first time, in a notification that is easy to
  miss; if it is waiting, the panel says so and takes you to the right place in
  System Settings.
- **Today can stop showing work that is already late.** Under Group & Sort there
  is now a *Show Overdue* switch, and turning it off leaves Today holding only
  today: what is due today, what has a clock running, and whatever you put on
  today's calendar — including something late you deliberately dragged there.
  It is the same switch as the Overdue section in the menu bar, so putting the
  work away puts it away in both places, and in the counts beside them. Nothing
  is deleted or rescheduled; turn it back on and it is all still there.
- **The desktop companion has been removed.** The window that sat on the
  desktop, the saved questions that ran on a cadence, and the suggestions to
  take a break, stand up or drink water have all gone. It was off unless you
  switched it on, and a window that covers part of your desktop all day has to
  be worth it every day. Choosing the assistant's character has moved to
  Settings → AI, where it now shapes the voice of replies and nothing else.

## 0.10.1 — 2026-08-18

- **"The release information could not be read" now says what actually
  happened.** It was shown for every failed update check whatever the cause,
  and the commonest cause has nothing to do with the release: GitHub allows 60
  unauthenticated requests an hour **per network address**, shared with every
  other tool on your machine. It now says so, and when the limit lifts.
- A failed check no longer retries on the next launch. It waits half an hour —
  retrying into a rate limit is how one bad hour became "it keeps saying that".

## 0.10.0 — 2026-08-17

The window is now three workspaces — **Chat**, **Knowledge** and **Schedule**,
on ⌘1 / ⌘2 / ⌘3. Talking to it is the app; your calendar is one of the things
it does rather than the thing it is.

- **The companion has a character.** Four to choose from — Mo, Pip, Sable and
  Yuna — and any of them can be copied and rewritten in your own words. How
  often it speaks up unasked is part of the character, so a quiet one stays
  quiet however many cadences you set.
- **It works out who you are.** A new unattended run reads your recent
  conversations every few days and writes down what they say about you —
  including what you care about away from work, which it had nowhere to put
  before. Off by default, under Settings → AI.
- **What it knows is a place now, not a settings tab.** Knowledge holds what it
  remembers about you and how it does things, and all of it is editable. It
  writes to memory without asking, so this is where you correct it.
- **A new "Anything?" button** on the companion. It says one thing it actually
  knows about you, or nothing at all.
- The assistant now uses what it knows in every reply, not only when planning
  your day.

Fixed:

- The companion no longer pops a bubble reading "SKIP" when a scheduled check
  had nothing worth saying.
- Its panel closes on its own once you have left it, instead of staying open
  until you go back and click it. A half-typed line keeps it open.
