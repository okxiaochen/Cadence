# Keeping your tasks on a server

You do not need one. Cadence keeps your tasks on your Mac, and your other
devices can open it while the Mac is on (Settings › Devices).

A server is for tasks you want to reach **with the Mac shut**, or that an agent
on a Linux machine should be able to file at any hour. The server runs the same
Cadence with a browser where the window would be. Your Mac keeps a complete copy
of everything: it works offline, and sends what changed when it is back. You can
stop at any time (Settings › Storage) and nothing has to be moved back.

While the Mac is off, Apple Calendar and Reminders are not kept up: only a Mac
can reach those.

Nobody gets in without being added, and there is no password. Until a device has
been added, all it is given is the page that asks for a code. The connection has
to be encrypted by something: HTTPS on Fly, SSH to your own machine, or a VPN.

- [On Fly, for yourself](#on-fly)
- [On a Linux machine you work on](#on-a-linux-machine-over-ssh)
- [Anywhere Docker runs](#anywhere-docker-runs)
- [Letting devices in](#letting-devices-in)
- [Letting an AI in](#letting-an-ai-in)
- [Notifications](#notifications)
- [Backups](#backups)

## On Fly

It is on the internet at `https://<name>.fly.dev`. Anybody can open that address;
only devices you have added see anything. The smallest machine is enough.

From the root of this repository, with a name of your own (it is part of the
address, so not one that says whose it is):

```sh
fly apps create <name>
fly volumes create cadence_data --size 1 --region sjc --app <name>
fly deploy . --config deploy/fly/fly.toml --app <name> --ha=false
```

Another region wants changing in both places: `--region`, and `primary_region`
in `deploy/fly/fly.toml`. Then let your Mac in:

```sh
fly ssh console --app <name> -C "cadence device add"
```

Paste the link it prints into Settings › Storage on the Mac. From then on, add
each iPad or phone from Settings › Devices on the Mac.

- `scripts/public-test.py https://<name>.fly.dev` asks it for everything a
  stranger might, and says if any of it was answered.
- Updating is the `fly deploy` line again. Update the server before the Macs:
  an older one drops what it has no place for, such as how often a task repeats.
- With a domain of your own, set `CADENCE_ADDRESS` to it in `[env]`. Devices then
  have to use that address and no other.

## On a Linux machine, over SSH

For a development machine you already reach by SSH. Nothing is opened to the
network: Cadence listens on the machine itself, and your Mac comes in through
the SSH connection it has anyway. Other people with an account there cannot get
in without a code, and cannot read the files.

It wants glibc 2.35 or newer (Debian 12, Ubuntu 22.04). On anything older, use
Docker.

1. On a Mac with Docker, build the package and copy it over:

   ```sh
   scripts/linux-package.sh            # or: scripts/linux-package.sh arm64
   scp dist/cadence-linux-amd64.tar.gz devbox:
   ssh devbox 'tar xzf cadence-linux-amd64.tar.gz && cadence/install.sh'
   ```

2. Have SSH carry the port. In `~/.ssh/config` on the Mac:

   ```
   Host devbox
     LocalForward 8791 127.0.0.1:8790
     ServerAliveInterval 30
   ```

   From then on it is there whenever you are connected. (8791, because the Mac's
   own Cadence has 8790.)

3. On the Linux machine: `cadence device add --host 127.0.0.1 --port 8791`, and
   paste the link into Settings › Storage on the Mac.

Agents on that machine use `cadence` directly. It writes to the tasks beside it,
so it works whether or not your Mac is connected.

## Anywhere Docker runs

```sh
docker build -f deploy/Dockerfile -t cadence .
docker run -d --name cadence --restart unless-stopped \
  -p 127.0.0.1:8790:8790 -v cadence:/data cadence
docker exec cadence cadence device add --host 127.0.0.1
```

## Letting devices in

| | |
|---|---|
| `cadence device add` | a link and six digits, good for ten minutes and one device |
| `cadence device list` | who is in, and when each was last here |
| `cadence device remove <id>` | out, from its next request |

From a Mac that syncs with the server, Settings › Devices does the same.

## Letting an AI in

Claude on a phone or the web cannot run a command, but it can use a remote MCP
server. A server on the internet is one, at `https://<address>/mcp`; Settings ›
Devices on your Mac shows it.

1. In Claude, add a custom connector and give it that address. Nothing else is
   needed: leave the client ID and secret empty.
2. It opens a page on your server that says who is asking and where the answer
   goes. Press **Allow**. On a device that has not been added you are asked for a
   code first.

It can read, add, change, schedule and finish tasks, find free time and record
time spent. It is told when you are busy and not with what, it has no way to
delete anything for good, and its token opens `/mcp` and nothing else. It is in
the same list as your devices, and removing it there puts it out on its next
request. What it reads is sent to whoever makes it.

A server that was not given an address (`cadence serve` without `--address`) has
no `/mcp`. An agent on the same machine should use `cadence` itself, and an app
there that only speaks MCP can start `cadence mcp`.

## Notifications

A server on the internet can tell a phone what the Mac would: five minutes before
anything with a time, and again when it starts. Something with only a date has no
moment to be told at, and is not mentioned.

On an iPhone or iPad (iOS 16.4 or later), add Cadence to the Home Screen and open it
from there; iOS lets a page send notifications no other way. Then turn on
**Notifications** at the bottom of the sidebar. One arrives straight away, so that you
can see it works. Pressing one opens the task. Other browsers can have them too,
without the Home Screen.

Each device has its own switch. With them on for a phone and on the Mac, both will
speak up. They go by way of whoever makes the browser (Apple, for an iPhone), sealed
so that only the device can read them. Removing the device stops them.

## A widget on an iPhone or iPad

A server on the internet can put Today or the next seven days on a Home Screen or
a Lock Screen. On the phone, open `https://<address>/widget` and follow the page: get
Scripting from the App Store, add the Cadence script to it, connect it, and add
a Scripting widget that uses it. Type `today`, or `upcoming` for the week,
as the widget's Parameter to choose the list.

Pressing a circle finishes the task, and pressing it again within ten minutes
takes that back. iOS decides when a widget is drawn again, so a change made
elsewhere can take a while to show.

Scripting is somebody else's app, so what it is given is a key that reads those
two lists, ticks what is on them, and opens nothing else. The widget is in the
same list as your devices. Remove it there, or remove the device it was set up
from, and it is out on its next request.

## Where its clock is

Dates follow you: the server takes its time zone from the Mac that syncs with
it. A server no Mac has joined uses its own, or `TZ`.

## Backups

The server puts a copy of the database in `Backups/` beside it every day and
keeps two weeks of them. Every Mac that syncs has everything as well, but
deleting something deletes it there too, which is what the daily copies are for.

To go back to one, stop the server, put the copy in place of `cadence.sqlite`
and remove `cadence.sqlite-wal` and `cadence.sqlite-shm`. Before starting it
again, choose **Stop Using This Server** on each Mac — a Mac that is still
joined would send back what you are trying to undo.
