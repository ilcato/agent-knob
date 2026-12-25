#!/bin/bash
# Draws the knob's screens with the simulator and updates docs/images. Run it after a change to
# firmware/main/ui. macOS only: it converts the images with sips.
set -euo pipefail

cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -r "$work"' EXIT

cmake -S firmware/sim -B firmware/build_sim -G Ninja >/dev/null
cmake --build firmware/build_sim >/dev/null
firmware/build_sim/knob_sim "$work"

mkdir -p docs/images
screens=(
  dial-waiting
  dial-quiet
  dial-selection
  request-rest
  request-long
  choice-approve
  choice-decline
  choice-warning
  choice-warning-held
  choice-locked
  choice-read-only
  file-edit
  question-rest
  question-choice
  multiple-choice
  multiple-confirm
  question-summary
  detail
  detail-end
  outcome-sent
  outcome-already-answered
  outcome-not-sent
  outcome-no-confirmation
  queued
  thread-done
  thread-working
  settings
  volume
  do-not-disturb
  quiet-hours
  bridge-unreachable
  no-wifi
  not-responding
  always-on-waiting
  always-on-quiet
  startup
)
for name in "${screens[@]}"; do
  sips -s format png "$work/$name.bmp" --out "docs/images/$name.png" >/dev/null
done
