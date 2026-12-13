#!/bin/bash
# Builds libghostty (the terminal under the folder view) from Ghostty's source and puts what the
# app needs in target/mac/ghostty: libghostty.a, ghostty.h and the runtime resources (terminfo,
# shell integration, themes).
#
# Ghostty normally ships this library to its own Mac app as GhosttyKit.xcframework, built with
# xcodebuild and a build-time Metal compiler; both need a full Xcode. rusty-deep.patch (next to
# this script) installs the static library directly and compiles the shaders at runtime instead,
# so the Command Line Tools and Zig are enough.
#
# Usage: macos/ghostty/build-ghostty.sh   (GHOSTTY_SRC: Ghostty checkout, default ../ghostty)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SRC="${GHOSTTY_SRC:-$ROOT/../ghostty}"
COMMIT="$(cat "$HERE/GHOSTTY_COMMIT")"
OUT="$ROOT/target/mac/ghostty"

command -v zig >/dev/null || { echo "zig is not installed (brew install zig)" >&2; exit 1; }

if [ ! -d "$SRC/.git" ]; then
    echo "==> Cloning Ghostty into $SRC"
    git clone https://github.com/ghostty-org/ghostty.git "$SRC"
fi

cd "$SRC"
# The patch is made against one commit; a different one may not take it.
if [ "$(git rev-parse HEAD)" != "$COMMIT" ]; then
    if git diff --quiet; then
        git fetch -q origin "$COMMIT" 2>/dev/null || true
        git checkout -q "$COMMIT"
    else
        echo "warning: $SRC is not at $COMMIT and has local changes; building it as it is" >&2
    fi
fi
if git apply --check "$HERE/rusty-deep.patch" 2>/dev/null; then
    echo "==> Applying rusty-deep.patch"
    git apply "$HERE/rusty-deep.patch"
elif ! git apply --check -R "$HERE/rusty-deep.patch" 2>/dev/null; then
    echo "rusty-deep.patch neither applies nor is already applied in $SRC" >&2
    exit 1
fi

echo "==> zig build (libghostty, ReleaseFast)"
zig build -Dapp-runtime=none -Doptimize=ReleaseFast -Demit-xcframework=false -Demit-macos-app=false

rm -rf "$OUT"
mkdir -p "$OUT/include"
cp zig-out/lib/libghostty.a "$OUT/"
cp zig-out/include/ghostty.h "$OUT/include/"
cp -R zig-out/share/ghostty "$OUT/resources-ghostty"
cp -R zig-out/share/terminfo "$OUT/resources-terminfo"

# The header for the Swift package's GhosttyKit module (gitignored, like the Rust core's)
mkdir -p "$ROOT/macos/Sources/GhosttyKit/include"
cp zig-out/include/ghostty.h "$ROOT/macos/Sources/GhosttyKit/include/ghostty.h"
echo "==> libghostty ready in $OUT"
