#!/bin/sh
# Times Finder and Deep Files showing the same folders on screen, drawing included, measured from
# outside both apps (scripts/bench-ui.swift). The other half of the README's benchmarks, whose
# numbers from bench-vs-finder.sh are the Rust core alone.
# Usage: scripts/bench-ui.sh <work-dir> [rounds]
# Needs Accessibility access for the terminal app. Leave the Mac alone while it runs: it opens
# and closes windows in both apps. DEEP_FILES_APP=<path> times another copy of the app.
set -eu
WORK=${1:?work dir}
ROUNDS=${2:-5}
cd "$(dirname "$0")/.."
mkdir -p "$WORK" target/bench-ui
swiftc -O scripts/bench-ui.swift -o target/bench-ui/bench-ui
target/bench-ui/bench-ui "$WORK" "$ROUNDS"
