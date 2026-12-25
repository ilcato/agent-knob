#!/bin/bash
# Creates "mac/build/Agent Knob.app": the menu bar icon with the bridge inside.
#
#   CODESIGN_IDENTITY   the signature to use, "-" for the local one. If missing, the user's Apple
#                       Development certificate; if that doesn't exist either, the local signature.
set -euo pipefail

mac="$(cd "$(dirname "$0")" && pwd)"
app="$mac/build/Agent Knob.app"

fail() { echo "build.sh: $*" >&2; exit 1; }

# Every text in use must exist in every language.
for strings in "$mac"/Resources/*.lproj/Localizable.strings; do
  plutil -lint -s "$strings"
  for key in $(grep -hoE 'tr\("[^"]+"' "$mac"/{Sources,App}/*.swift | cut -d'"' -f2 | sort -u); do
    grep -qF "\"$key\" = " "$strings" || fail "text $key is missing in $strings"
  done
  # Those of a single program don't appear in the code: the complete list is the English one.
  for key in $(grep -oE '^"[^"]+"' "$mac/Resources/en.lproj/Localizable.strings" | tr -d '"'); do
    grep -qF "\"$key\" = " "$strings" || fail "text $key is missing in $strings"
  done
done

# The library versions are those in Package.resolved.
swift build --package-path "$mac" --configuration release --force-resolved-versions --product AgentKnob
swift build --package-path "$mac" --configuration release --force-resolved-versions --product ClaudeHookTool
programs="$(swift build --package-path "$mac" --configuration release --show-bin-path)"
program="$programs/AgentKnob"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
binary="$app/Contents/MacOS/AgentKnob"
cp "$program" "$binary"
strip -x "$binary" 2>/dev/null
# The Claude Code hook: the name is the one in ClaudeHook.programName.
hook="$app/Contents/Helpers/agent-knob-claude-hook"
cp "$programs/ClaudeHookTool" "$hook"
strip -x "$hook" 2>/dev/null
cp "$mac/Info.plist" "$app/Contents/Info.plist"
cp -R "$mac"/Resources/*.lproj "$app/Contents/Resources/"
# The Swift libraries that older macOS versions don't come with.
compiler_libraries="$(otool -l "$binary" | sed -nE 's|^ *path (.*/swift-[0-9.]+/macosx) \(offset.*|\1|p' | head -1)"
for library in $(otool -L "$binary" | sed -nE 's|.*@rpath/(libswift[A-Za-z_]+\.dylib).*|\1|p' | sort -u); do
  mkdir -p "$app/Contents/Frameworks"
  cp "$compiler_libraries/$library" "$app/Contents/Frameworks/"
done
[ -z "$compiler_libraries" ] || install_name_tool -delete_rpath "$compiler_libraries" "$binary" 2>/dev/null
install_name_tool -add_rpath @executable_path/../Frameworks "$binary" 2>/dev/null

# From the signature macOS recognizes the app that can read its own items in the Keychain.
identity="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -oE '"Apple Development: [^"]+"' | head -1 | tr -d '"' || true)}"
for library in "$app"/Contents/Frameworks/*.dylib; do
  [ ! -e "$library" ] || codesign --force --sign "${identity:--}" "$library"
done
codesign --force --sign "${identity:--}" "$hook"
codesign --force --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
if [ "${identity:--}" = "-" ]; then
  echo "Local signature: after every update macOS will ask for Keychain access again."
fi
echo "Created: $app ($(du -sh "$app" | cut -f1 | tr -d ' '))"
