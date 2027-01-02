# Cadence

A native macOS task manager **that your own AI can drive**, from a terminal, from
an app on your Mac, or from your phone.

There is no assistant inside it. You already have one you trust and have set up
the way you like, so Cadence gives that one the keys: a complete command line and
an MCP server, working on the same tasks you see in the window.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
  <img alt="The Cadence window: projects and tags on the left, today's tasks in the middle, a month of them on the right" src="docs/images/window-light.png">
</picture>

## Your AI, your tasks

> *"Find 90 minutes for the pricing copy before next Friday, not in the evening."*

What an agent does with that, and what you could type yourself:

```console
$ cadence free --minutes 90m --to "next friday" --not-before 9am --not-after 6pm --limit 3
today  15:30–17:00
today  16:15–17:45
tomorrow  09:00–10:30  (starts as soon as you are free)

$ cadence block add 9b6a9547 --at "tomorrow 9am" --duration 90m
```

The block is on your calendar a second or two later, in the window you have open.

Which way in depends on where your AI is:

| Your AI | Gets in by | To set it up |
|---|---|---|
| **Has a shell**: Claude Code, or any other agent that runs commands | the `cadence` command | Settings › Planning › Command line › **Install** |
| **Is an app on your Mac** that speaks MCP | `cadence mcp`, started by that app | command `/usr/local/bin/cadence`, argument `mcp` ([more](#as-an-mcp-server)) |
| **Is on your phone or the web**: Claude, Muse | `https://your-server/mcp` | [a server of your own](#set-up-a-server), then [three steps](#connect-claude-or-muse) |

What makes it work well for a model, and not only for a person:

- **It learns the tool in one call.** `cadence schema` prints every command,
  argument, accepted value and example as JSON. The help and the MCP tools are made
  from the same declarations, so none of them can fall behind.
- **Nothing is a second-class copy.** An AI works on the same tasks by the same
  rules as the window: one date, one block, and a repeating task that files its next.
- **Free time is worked out, not guessed.** `cadence free` is arithmetic over what is
  already scheduled, so the model chooses between real openings. On a Mac that means
  Cadence's own blocks: macOS does not let a command read your Apple Calendar. A
  server counts your meetings too, if you choose to share them with it.
- **On your Mac there is nothing to open up.** No port, no token, no account. The app
  does not even have to be running.
- **Over MCP it cannot delete anything for good.** One let in to your server is listed
  in Settings › Devices, beside your iPad, and removing it there puts it out.

### Connect Claude or Muse

They reach Cadence over the internet, so this needs [a server](#set-up-a-server).

1. **Copy the address.** On your Mac: Settings › Devices › AI, over MCP › **Copy**. It
   ends in `/mcp`.
2. **Add it to your AI.** Paste the address, and leave every other setting as it is.
   - **Claude**: in a browser, [Customize › Connectors](https://claude.ai/customize/connectors) ›
     **Add** › **Add custom connector**, then **Connect**. From then on it is in the app
     on your phone too.
   - **Muse**: Settings › Connectors › **Add custom connector**. If yours has no such
     button, ask for it in a chat: *"Connect the MCP server at* `https://…/mcp`*"*.
   - **Any other** that takes a remote MCP server and signs in with OAuth.
3. **Press Allow.** A page on your own server says who is asking. If the browser is not
   one of your devices yet, it asks for a code first: Settings › Devices on your Mac has one.

Then say what you want done, in your own words.

<p>
<img width="32%" alt="1. The server asks: Let Claude use your tasks? Don't Allow, Allow" src="docs/images/ai-allow.png">
<img width="32%" alt="2. Somebody tells their AI about a visit and some copy to write; it adds four tasks and finds free time for one" src="docs/images/ai-ask.png">
<img width="32%" alt="3. The same tasks in Cadence on a phone, each on its day" src="docs/images/ai-result.png">
</p>

The tasks, the calls and the answers in the middle are from a real run on made-up tasks.
The chat around them is drawn, as yours will look like the app you use.

[More on the command](#the-cadence-command) ·
[What an AI can and cannot do](docs/server.md#letting-an-ai-in)

## On all your devices, without an account

<img alt="Cadence on an iPad: the list, and one task open in a card beside it" src="docs/images/ipad.png">

<p>
<img width="32%" alt="Cadence on an iPhone: today's list" src="docs/images/iphone-list.png">
<img width="32%" alt="The month on an iPhone: dots on the days that have something, and today's tasks beneath" src="docs/images/iphone-month.png">
<img width="32%" alt="A task open on an iPhone: its notes, subtasks and time" src="docs/images/iphone-task.png">
</p>

An iPad or a phone opens the same Cadence in its browser, and on the Home Screen it
opens like an app. There is **no password** either: you add a device once in Settings ›
Devices, with a link or six digits, and can remove it at any time.

Your tasks stay on your Mac unless you decide otherwise. Which of these is you?

| You have | Set up | And then |
|---|---|---|
| **One Mac**, and maybe an agent in its terminal | nothing | Everything is on the Mac. The agent uses `cadence`. |
| **A Mac, and an iPad or phone** at home | Settings › Devices on the Mac | They open the Mac's own Cadence while it is awake. Plan the week from the sofa. |
| **Several devices, in several places** | [a server on Fly](#set-up-a-server) | It is there with every Mac shut. Tell Claude on your phone about something and it is on your Mac. Tick tasks from a [widget](docs/server.md#a-widget-on-an-iphone-or-ipad). |
| **A work Mac and a Linux machine** you SSH into, and nothing may go on the internet | [a server on that machine](docs/server.md#on-a-linux-machine-over-ssh) | Agents there file what they find at any hour, and your Mac has it when you connect. No new port is opened to the network. |
| **A machine at home** that runs Docker | [the container](docs/server.md#anywhere-docker-runs) | The same, behind your own HTTPS or VPN. |

With a server, **every Mac still has all of your tasks**. It works offline at full
speed, menu bar and command line included, and catches up when it is back. If the
same thing was changed in two places, the later change stands. Stop using the server
and nothing has to be moved: it is all on your Mac already. A phone or an iPad has no
copy of its own, and needs a connection.

### Set up a server

On Fly, from a clone of this repository, with a name of your own:

```sh
fly apps create <name>
fly volumes create cadence_data --size 1 --region sjc --app <name>
fly deploy . --config deploy/fly/fly.toml --app <name> --ha=false
fly ssh console --app <name> -C "cadence device add"
```

Paste the link the last one prints into **Settings › Storage** on your Mac. Your
tasks go up. After that, Settings › Devices is where you add each iPad and phone, and
where the address to give Claude is.
The smallest machine is enough. Anybody can open the address, but only what you have
added sees anything.

[docs/server.md](docs/server.md) has the rest: a Linux machine over SSH, plain Docker,
a domain of your own, updating, and the daily backups.

## In the window

**Drag a task onto the calendar to give it a time.** The block shows where it
will land, and when, before you let go.

<img alt="A task being dragged from the list onto Thursday, marked 12:00 – 12:45 PM" src="docs/images/drag.png">

**⌘K finds anything.** A few letters of a task, its notes or what you logged on it,
finished ones included; or the name of a list, or of something to do.

**A weekly review that takes a few minutes.** What got done and where the time went,
what slipped or went quiet, with the answers on the row, and how full the days ahead
are.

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
- The same window in a browser, on any device you have added in Settings › Devices
- On a [server of your own](docs/server.md), the same tasks with your Mac off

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

**What a script or an agent can count on.** Every command takes `--json`, and the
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

### As an MCP server

`cadence mcp` is for an AI app that cannot run a command but can start an MCP
server: the same commands as tools, short of the settings and of the ones that
delete for good. Where the app asks for a configuration, it is usually this:

```json
{ "mcpServers": { "cadence": { "command": "/usr/local/bin/cadence", "args": ["mcp"] } } }
```

In Claude Code it is `claude mcp add cadence -- cadence mcp`, though an agent with a
shell is better off with the command itself.

Writes land in the database directly and are **not** in the app's undo stack,
so `cadence task rm` is the one thing here that cannot be taken back. It
refuses without `--force` when there is anything to lose.

## Documents

| Doc | Contents |
|---|---|
| [docs/server.md](docs/server.md) | Running it on a server: Fly, SSH, devices, AI, the widget, backups |
| [docs/SPEC.md](docs/SPEC.md) | Product + technical specification |

## Locked decisions

1. **No AI inside.** Anyone who wants one has one already. Cadence is something it
   can use.
2. **The app is for macOS.** An iPad or a phone opens the same page in a browser.
   Tasks are in local SQLite, and a server is a choice.
3. **Single user (me).** No onboarding, no accounts, no App Store. Ship as a
   local `.app` built from Xcode.
