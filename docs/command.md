# The `cadence` command

For you in a terminal, and for an AI that can run commands or speaks MCP. The
[README](../README.md) has the short version.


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

## As an MCP server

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

## What makes it work for a model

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
