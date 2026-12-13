#!/bin/sh
# Makes the test files and runs crates/rf-mac/examples/vs_finder.rs: the numbers in the README's
# "Deep Files vs Finder". Usage: scripts/bench-vs-finder.sh <work-dir> [tree] [rounds]
# <tree> is any big folder of real files (default: cargo's downloaded crate sources).
set -eu
WORK=${1:?work dir}
TREE=${2:-$HOME/.cargo/registry/src}
ROUNDS=${3:-5}
cd "$(dirname "$0")/.."
mkdir -p "$WORK"

for n in 10000 100000; do
  d="$WORK/files-$n"
  if [ ! -d "$d" ]; then
    mkdir -p "$d"
    (cd "$d" && seq 1 "$n" | sed 's/^/file-/; s/$/.txt/' | xargs touch)
  fi
done
[ -f "$WORK/tree.zip" ] || ditto -c -k --sequesterRsrc "$TREE" "$WORK/tree.zip"

echo "$(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion)"
echo "tree: $(find "$TREE" -type f | wc -l | tr -d ' ') files, $(du -sh "$TREE" | cut -f1); zip: $(du -h "$WORK/tree.zip" | cut -f1)"
echo
CARGO_TARGET_DIR=target/mac cargo run -q --release --manifest-path crates/rf-mac/Cargo.toml \
  --example vs_finder -- "$WORK" "$TREE" "$ROUNDS"
