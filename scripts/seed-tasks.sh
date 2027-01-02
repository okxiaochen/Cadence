#!/bin/sh
# Fills an empty database with the made-up tasks the page checks expect.
#
#   CADENCE_DB=… scripts/seed-tasks.sh path/to/cadence
#   scripts/seed-tasks.sh docker exec some-container cadence
#
# The arguments are the command to run, however many words that takes.
set -eu
[ $# -gt 0 ] || { echo "Say which cadence to run." >&2; exit 2; }

# `add "$@"` below has arguments of its own, so the command is kept apart.
tool=$(mktemp); trap 'rm -f "$tool"' EXIT
{ echo '#!/bin/sh'; printf 'exec'; for word in "$@"; do printf " '%s'" "$(printf %s "$word" | sed "s/'/'\\\\''/g")"; done; echo ' "$@"'; } > "$tool"
run() { sh "$tool" "$@"; }

add() { run task add "$@" >/dev/null; }
run project add "Cadence" --color '#5E9EFF' >/dev/null
run project add "Home" --color '#34C759' >/dev/null
run project add "Reading" --color '#BF5AF2' >/dev/null
add "Draft the release notes" --project Cadence --tag writing --estimate 45m --at "today 10:00" \
  --notes "Lead with the new interface. Keep it to what changes for the reader."
add "Review calendar drag behaviour" --project Cadence --tag design --priority high --estimate 1h --at "today 14:00"
add "Reply to Mina about the lease" --project Home --estimate 15m --due today
add "Book the dentist" --project Home --due today --priority medium
add "Renew the domain" --due -1d --tag admin
add "Buy a birthday present for Sam" --project Home --due today --tag people
add "Fix the sidebar width jump" --project Cadence --tag bug --estimate 30m --due today
add "Read chapter 4" --project Reading --estimate 40m --at "today 20:00"
add "Plan next week" --tag planning --estimate 30m --at "tomorrow 09:30"
add "Call the bank" --project Home --estimate 15m --at "tomorrow 11:00"
add "Write the migration test" --project Cadence --tag bug --estimate 1h30 --at "tomorrow 14:00"
add "Clean the bike chain" --project Home --tag outdoors --due tomorrow
add "Sketch the detail panel" --project Cadence --tag design --estimate 1h
add "Sort the photo library" --project Home --now "$(date -v-40d +%Y-%m-%d 2>/dev/null || date -d '40 days ago' +%Y-%m-%d)"
add "Notes on Dune part two" --project Reading --tag writing
add "Try the new coffee place" --tag people
parent=$(run task add "Ship the web interface" --project Cadence --priority high --due today --json \
  | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' | head -1)
run task add "List and calendar" --parent "$parent" --status done >/dev/null
run task add "Detail panel" --parent "$parent" >/dev/null
run task add "Settings" --parent "$parent" >/dev/null
