#!/bin/bash
# Builds the Rust core, generates its Swift bindings, builds the Swift app and wraps it in
# "macos/build/Deep Files.app" (ad-hoc signed). Usage: macos/build.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
# The app runs on macOS 26 and later; the Rust core's C parts (zstd, …) must be built for it too.
export MACOSX_DEPLOYMENT_TARGET=26.0
SWIFT_SRC=macos/Sources

# rf-mac is a workspace of its own (the root workspace is the Windows app's); its build goes
# to target/mac so it never disturbs the Windows build's files.
RF_MAC=(--manifest-path crates/rf-mac/Cargo.toml --target-dir target/mac)

echo "==> Rust core (rf-mac)"
cargo build "${RF_MAC[@]}" --lib --release
# RF_UNIVERSAL=1 (release.sh): Apple silicon and Intel in one app. The core is built for
# both and joined into one library; Package.swift links that one (RF_RUST_LIB).
SWIFT_ARCH=()
if [ "${RF_UNIVERSAL:-0}" = 1 ]; then
    cargo build "${RF_MAC[@]}" --lib --release --target aarch64-apple-darwin
    cargo build "${RF_MAC[@]}" --lib --release --target x86_64-apple-darwin
    mkdir -p target/mac/universal
    lipo -create target/mac/aarch64-apple-darwin/release/librf_mac.a target/mac/x86_64-apple-darwin/release/librf_mac.a \
        -output target/mac/universal/librf_mac.a
    export RF_RUST_LIB="$PWD/target/mac/universal/librf_mac.a"
    SWIFT_ARCH=(--arch arm64 --arch x86_64)
fi

echo "==> Swift bindings"
cargo run -q --release "${RF_MAC[@]}" --bin uniffi-bindgen -- generate \
    --library target/mac/release/librf_mac.dylib --language swift --out-dir target/mac/uniffi-swift
mkdir -p "$SWIFT_SRC/RustyFiles/Generated" "$SWIFT_SRC/rf_macFFI/include"
cp target/mac/uniffi-swift/rf_mac.swift "$SWIFT_SRC/RustyFiles/Generated/RustCore.swift"
cp target/mac/uniffi-swift/rf_macFFI.h "$SWIFT_SRC/rf_macFFI/include/rf_macFFI.h"
cp target/mac/uniffi-swift/rf_macFFI.modulemap "$SWIFT_SRC/rf_macFFI/include/module.modulemap"

# libghostty, for the terminal panel (rusty-deep): built once, again when its patch changes
if [ ! -f target/mac/ghostty/libghostty.a ] || [ macos/ghostty/rusty-deep.patch -nt target/mac/ghostty/libghostty.a ] \
    || [ ! -f macos/Sources/GhosttyKit/include/ghostty.h ]; then
    echo "==> libghostty"
    macos/ghostty/build-ghostty.sh
fi

echo "==> Swift app ($CONFIG)"
swift build --package-path macos -c "$CONFIG" ${SWIFT_ARCH[@]+"${SWIFT_ARCH[@]}"}
BIN="$(swift build --package-path macos -c "$CONFIG" ${SWIFT_ARCH[@]+"${SWIFT_ARCH[@]}"} --show-bin-path)"

echo "==> Bundle"
VERSION="$(sed -n '/^\[workspace.package\]/,/^\[/s/^version = "\(.*\)"/\1/p' Cargo.toml)"
APP="macos/build/Deep Files.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/RustyFiles" "$APP/Contents/MacOS/RustyFiles"
sed "s/__VERSION__/$VERSION/g" macos/Info.plist > "$APP/Contents/Info.plist"

# The app icon: Deep Files' own "D", drawn by make_deep_icon.swift (made again only when it changes)
ICNS=target/mac/DeepFiles.icns
if [ ! -f "$ICNS" ] || [ macos/tools/make_deep_icon.swift -nt "$ICNS" ]; then
    swift macos/tools/make_deep_icon.swift "$ICNS"
fi
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"

# Ghostty's runtime resources: shell integration (it reports the shell's folder to the folder view),
# terminfo (TERM=xterm-ghostty) and themes. GhosttyRuntime points GHOSTTY_RESOURCES_DIR here.
cp -R target/mac/ghostty/resources-ghostty "$APP/Contents/Resources/ghostty"
cp -R target/mac/ghostty/resources-terminfo "$APP/Contents/Resources/terminfo"

# The Lucide icons the interface draws (the set the Windows app uses, from gpui-kit-assets).
# That crate belongs to the Windows workspace, not rf-mac, so a Mac that never built the
# workspace lacks it: cargo fetches it then (issue 760).
lucide() { ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/gpui-kit-assets-0.9.0/assets/icons 2>/dev/null | head -1 || true; }
LUCIDE="$(lucide)"
if [ -z "$LUCIDE" ]; then
    echo "fetching gpui-kit-assets (the icons) with cargo..."
    cargo fetch --locked --manifest-path Cargo.toml --target "$(rustc -vV | sed -n 's/^host: //p')"
    LUCIDE="$(lucide)"
    [ -n "$LUCIDE" ] || { echo "gpui-kit-assets-0.9.0 is not in cargo's registry; run: cargo fetch" >&2; exit 1; }
fi
mkdir -p "$APP/Contents/Resources/icons"
grep -v '^#' macos/icons.txt | while read -r name; do
    [ -n "$name" ] && cp "$LUCIDE/$name.svg" "$APP/Contents/Resources/icons/"
done
cp "$LUCIDE/../../LICENSE-LUCIDE" "$APP/Contents/Resources/icons/"
# the notepad's Markdown page and JSON colours (rusty-deep): the licences of what they come from
mkdir -p "$APP/Contents/Resources/licenses"
cp crates/rf-mac/assets/LICENSE-* "$APP/Contents/Resources/licenses/"

# The interface in other languages (macos/Localization/<lang>.json)
python3 macos/tools/l10n.py macos/Sources/RustyFiles macos/Localization "$APP/Contents/Resources"
# the shared crates' texts (archive errors…) in every language, from the Windows app's translations (issue 1225)
python3 macos/tools/core_texts.py . macos/Localization > "$APP/Contents/Resources/core-texts.json"
codesign --force --sign - "$APP" >/dev/null
echo "$APP"
