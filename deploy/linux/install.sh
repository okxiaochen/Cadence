#!/bin/sh
# Puts Cadence on this machine for the person running it. No root needed.
#
#   ./install.sh            install or update, and start it
#   ./install.sh --remove   take it away again; the tasks stay
#
# The program goes in ~/.local/lib/cadence and the command in ~/.local/bin.
# Tasks are in ~/.local/share/Cadence. It listens on this machine alone: a Mac
# comes in over SSH (docs/server.md).
set -eu
cd "$(dirname "$0")"
lib="$HOME/.local/lib/cadence" bin="$HOME/.local/bin" unit="$HOME/.config/systemd/user"
port=${CADENCE_PORT:-8790}

if [ "${1:-}" = "--remove" ]; then
  systemctl --user disable --now cadence 2>/dev/null || true
  rm -f "$unit/cadence.service" "$bin/cadence"
  rm -rf "$lib"
  echo "Removed. Your tasks are still in ~/.local/share/Cadence."
  exit 0
fi

if ! ./cadence --version >/dev/null 2>&1; then
  echo "This program does not run here:" >&2
  ./cadence --version >&2 || true
  echo "It wants glibc 2.35 or newer and libsqlite3 (Debian/Ubuntu: libsqlite3-0). Docker works on anything older." >&2
  exit 1
fi

# Beside the old one and then swapped, so a running copy is never half new.
rm -rf "$lib.new" "$lib.old"
mkdir -p "$lib.new" "$bin"
cp -R cadence WebUI VERSION "$lib.new/"
[ ! -e "$lib" ] || mv "$lib" "$lib.old"
mv "$lib.new" "$lib"
rm -rf "$lib.old"
ln -sf "$lib/cadence" "$bin/cadence"

if systemctl --user show-environment >/dev/null 2>&1; then
  mkdir -p "$unit"
  cat > "$unit/cadence.service" <<UNIT
[Unit]
Description=Cadence

[Service]
ExecStart=$lib/cadence serve --port $port
Restart=always
RestartSec=2

[Install]
WantedBy=default.target
UNIT
  systemctl --user daemon-reload
  systemctl --user enable cadence >/dev/null 2>&1
  systemctl --user restart cadence
  # Otherwise it stops when the last SSH session closes.
  loginctl show-user "$(id -un)" 2>/dev/null | grep -q "Linger=yes" \
    || loginctl enable-linger "$(id -un)" 2>/dev/null \
    || echo "Ask an administrator to run: loginctl enable-linger $(id -un)   (or it stops when you log out)"
  echo "Cadence $(cat VERSION) is running on 127.0.0.1:$port."
else
  echo "There is no systemd for users here. Start it yourself, and keep it running:"
  echo "  nohup $lib/cadence serve --port $port >/dev/null 2>&1 &"
fi
case ":$PATH:" in *":$bin:"*) ;; *) echo "Add $bin to your PATH to use the \`cadence\` command." ;; esac
echo "Let your Mac in with: cadence device add --host 127.0.0.1 --port <the port your Mac forwards>"
