#!/bin/sh
# What each app costs the Mac: start, CPU, memory, idle use and quit, for Deep Files against
# Finder + Ghostty and Finder + Terminal, measured from outside (scripts/bench-resources.swift).
# Usage: scripts/bench-resources.sh [folder] [rounds]
# <folder> is what every app opens (default: cargo's downloaded crate sources, as in
# bench-vs-finder.sh). DURATION=<s> sets how long each run watches an app (default 90).
# Quit Deep Files first and leave the Mac alone while it runs: it quits and restarts Finder, and
# starts and quits copies of Terminal and Ghostty of its own. The first run asks to let your
# terminal control Finder, to close the window it opened. DEEP_FILES_APP and GHOSTTY_APP point at
# other copies of the apps.
set -eu
FOLDER=${1:-$HOME/.cargo/registry/src}
ROUNDS=${2:-5}
cd "$(dirname "$0")/.."
mkdir -p target/bench-resources
swiftc -O scripts/bench-resources.swift -o target/bench-resources/bench-resources
target/bench-resources/bench-resources "$FOLDER" "$ROUNDS"
