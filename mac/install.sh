#!/bin/bash
# Builds the app, installs it in ~/Applications and opens it. Run it again to update the app.
set -euo pipefail

mac="$(cd "$(dirname "$0")" && pwd)"
name="Agent Knob.app"
target="$HOME/Applications/$name"
port="${KNOB_PORT:-8787}"

fail() { echo "install.sh: $*" >&2; exit 1; }

"$mac/build.sh"

# The bridge stops with the app. A bridge started from the terminal is closed only by the user.
pkill -f "^$target/Contents/MacOS/AgentKnob" || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null || break
  sleep 0.3
done
if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null; then
  fail "port $port is in use: close the bridge started from the terminal and try again"
fi

mkdir -p "$HOME/Applications"
rm -rf "$target"
ditto "$mac/build/$name" "$target"
open "$target"
echo "Installed: $target"
