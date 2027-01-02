<p align="center"><img src="Cadence/Resources/Assets.xcassets/AppIcon.appiconset/icon_256.png" width="128" alt=""></p>
<h1 align="center">Cadence</h1>
<p align="center">A task manager and calendar for macOS that your own AI can use too.</p>
<p align="center"><b>English</b> · <a href="README.zh-CN.md">简体中文</a></p>

<p align="center"><img src="docs/images/demo-en.gif" width="900" alt="A 23-second tour: a task dragged onto tomorrow, opened in a card, another scheduled by an AI from a terminal, and one ticked on a phone"></p>

<p align="center"><sub>The real app on made-up tasks. The commands and what they print are real; who types them is acted.</sub></p>

Put your tasks and your calendar in one window, and drag one onto the other when
something needs a time. If you already use an AI such as Claude, it can do the same:
add tasks, find free time, and plan your week in the window you have open.

There is no assistant inside, and no account to make. Cadence is free and open source.

## Features

- **Tasks and time together.** Projects, tags, notes and subtasks on the left, your
  calendar on the right. Drag a task onto a day to plan it.
- **Works with the AI you already have.** Through a command in the terminal, or MCP.
  Claude can use it from your Mac or your phone.
- **Finds real free time.** `cadence free` works out what is open from what is
  scheduled, so an AI is not left to guess.
- **Quick to add.** Press ⌥Space anywhere and type `Call the bank tomorrow 2pm #admin ~15m`.
- **Your Apple Calendar, in view.** Meetings show beside your tasks. Press one for where
  it is, who is coming and its notes.
- **Apple Reminders.** Open tasks can be copied to a list there, so Siri has them.
  Tick one there and it is done here.
- **Repeating tasks.** `every weekday`, `every 2 weeks on monday`, `every month on the 1st`.
- **A timer and a weekly review.** See where the time went, and decide about what slipped.
- **In the menu bar.** Today, a project or a tag, one click away.
- **On your iPad and phone.** They open the same Cadence in a browser, without a password.
  With a server they get [notifications](docs/server.md#notifications) too.
- **Yours.** Tasks are in a file on your Mac. A server is a choice, and it is your own.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/window-dark.png">
  <img alt="The Cadence window: projects and tags on the left, today's tasks in the middle, a month of them on the right" src="docs/images/window-light.png">
</picture>

## Install

You need macOS 15 or later.

1. Download the zip from the [latest release](https://github.com/okxiaochen/Cadence/releases/latest) and open it.
2. Move Cadence to your Applications folder.
3. Open it. macOS blocks it the first time, because it isn’t notarized by Apple. Go to
   **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.

You can also clear the block in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/Cadence.app
```

After that Cadence tells you when there is a new version, and installs it when you say so.
It only takes an update signed with its own key.

## Let your AI use it

| Your AI | Gets in by | To set it up |
|---|---|---|
| **Has a shell**: Claude Code, or any other agent that runs commands | the `cadence` command | Settings › Planning › Command line › **Install** |
| **Is an app on your Mac** that speaks MCP | `cadence mcp`, started by that app | command `/usr/local/bin/cadence`, argument `mcp` ([more](docs/command.md#as-an-mcp-server)) |
| **Is on your phone or the web**: Claude, Muse | `https://your-server/mcp` | [a server of your own](#set-up-a-server), then [three steps](#connect-claude-or-muse) |

Then say what you want: *“Find 90 minutes for the pricing copy before Friday, not in the evening.”*

`cadence schema` describes every command in one call, so an agent needs no other
instructions. Over MCP it cannot delete anything for good.
[More on the command](docs/command.md) · [What an AI can and cannot do](docs/server.md#letting-an-ai-in)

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

## On your other devices

<img alt="Cadence on an iPad: the list, and one task open in a card beside it" src="docs/images/ipad.png">

<p>
<img width="32%" alt="Cadence on an iPhone: today's list" src="docs/images/iphone-list.png">
<img width="32%" alt="The month on an iPhone: dots on the days that have something, and today's tasks beneath" src="docs/images/iphone-month.png">
<img width="32%" alt="A task open on an iPhone: its notes, subtasks and time" src="docs/images/iphone-task.png">
</p>

An iPad or a phone opens Cadence in its browser, and from the Home Screen it opens like
an app. Add a device once in Settings › Devices, with a link or six digits, and remove
it whenever you like. Your tasks stay on your Mac unless you decide otherwise.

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

## Privacy

- Your tasks are in `~/Library/Application Support/Cadence/`. Updating or replacing the
  app does not touch them.
- There are no analytics. Cadence goes online to check GitHub for updates, and to reach
  your own server if you set one up.
- Calendar and Reminders are asked for only if you turn them on. With a server, meetings
  are sent to it only if you say so.
- An AI sees your tasks only if you let it in, and then it is that AI’s own terms that apply
  to what it reads.

## Limits

- The interface, and dates you type such as `tomorrow 2pm`, are in English only.
- It is made for one person. There is no sharing and there are no teams.
- On an iPad or a phone it needs a connection to your Mac or your server.
- On a Mac, `cadence free` counts what is in Cadence and not the meetings in Apple Calendar,
  because macOS does not let a command read them. A server can count both.

## Build it yourself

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

`scripts/screenshots.sh` retakes the pictures above and `scripts/promo.sh` films the demo, all
from made-up tasks.

Data lives at `~/Library/Application Support/Cadence/cadence.sqlite`, outside
the bundle, so replacing the app never touches it. The migrator never erases on
a schema change, including in DEBUG — a Debug run shares that file with the
installed app. Opt in per run with `CADENCE_RESET_DB=1`.

[docs/server.md](docs/server.md) is about running a server, and
[docs/SPEC.md](docs/SPEC.md) is how the app is put together.

## License

[MIT](LICENSE)
