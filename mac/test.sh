#!/bin/bash
# Tests the app with the bridge it contains. It needs mac/build.sh first.
# It uses a test configuration, Keychain and port: it doesn't touch the bridge in use.
set -euo pipefail

mac="$(cd "$(dirname "$0")" && pwd)"
app="$mac/build/Agent Knob.app"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

[ -d "$app" ] || { echo "test.sh: run mac/build.sh first" >&2; exit 1; }
swift build --package-path "$mac" --configuration release --force-resolved-versions --product AgentKnobTests
program="$(swift build --package-path "$mac" --configuration release --show-bin-path)/AgentKnobTests"
# A copy, because the test program must be inside the app to find its texts.
cp -cR "$app" "$work/Test.app"
cp "$program" "$work/Test.app/Contents/MacOS/AgentKnob"
# The fake claude command, which the tests fill in: it must come before the real one.
mkdir -p "$work/bin" "$work/claude-config"
codesign --force --sign - "$work/Test.app"
KNOB_PORT="${KNOB_TEST_PORT:-8798}" KNOB_DEMO_SECONDS=2 T3_URL=http://127.0.0.1:9 \
  AGENT_KNOB_CONFIG="$work/bridge.json" KNOB_TEST_FOLDER="$work" CODEX_HOME="$work/codex" \
  CLAUDE_CONFIG_DIR="$work/claude-config" PATH="$work/bin:$PATH" \
  HOME="$work" CFFIXED_USER_HOME="$work" \
  "$work/Test.app/Contents/MacOS/AgentKnob"
