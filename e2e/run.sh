#!/bin/sh
# Tests the knob interface and the Swift bridge together, both of them real, against fake programs.
#
#   npm test                                     every case
#   npm test -- --test-name-pattern='<text>'    only the cases with that name
#
# It doesn't use the board, the app, the real configuration or T3. "idf.py build" downloads LVGL and cJSON.
set -e
cd "$(dirname "$0")/.."
cmake -S firmware/sim -B firmware/build_sim -G Ninja >/dev/null
cmake --build firmware/build_sim >/dev/null
swift build --package-path core --product agent-knob-bridge
swift build --package-path core --product agent-knob-claude-hook
KNOB_SIM=$PWD/firmware/build_sim/knob_sim
KNOB_BRIDGE=$(swift build --package-path core --show-bin-path)/agent-knob-bridge
export KNOB_SIM KNOB_BRIDGE
exec node --test --test-force-exit "$@" 'e2e/*.e2e.ts'
