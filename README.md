# Deep Files

A macOS file manager with a real terminal built in: folders on top, a [Ghostty](https://ghostty.org)
terminal underneath, and the two stay in the same folder.

Deep Files is a personal fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel.
Everything rustyfiles does (tabs, dual panes, archives that open like folders, Quick Look on
<kbd>Space</kbd>, a Rust core that never waits on the disk) still works. On top of it, Deep Files adds:

- **A Ghostty terminal panel** under the folder view, open by default. Drag the divider to resize it;
  double-click it for the default height.
- **Folder and shell follow each other.** Open a folder and the shell `cd`s there; `cd` in the shell
  and the folder view follows. Nothing is typed into a busy shell: while a program runs (Claude
  Code, vim, a build), the shell is left alone, and when its prompt comes back it goes to the folder
  the view moved to meanwhile.
- **Your Ghostty config and shortcuts.** `~/.config/ghostty/config` (theme, font, keybinds) applies,
  including splits, zoom and tabs (see below).
- **One shell per tab.** Each tab keeps its own terminals while you switch between tabs.
- **Hide Top Bar** (<kbd>⌥⌘T</kbd>): hides the address row and command bar to give the files and
  terminal more room. Back and Forward move up beside the tabs. The sidebar and top bar toggles
  sit next to the window buttons and stay in the same place either way.

The original rustyfiles README is in the [rustyfiles repository](https://github.com/gelenmedya/rustyfiles#readme).

## Keyboard

| Keys | What it does |
|---|---|
| <kbd>⌃`</kbd> | Show the terminal, or move the keyboard into it; press again to hide it |
| <kbd>⌘⇧↩</kbd> | Zoom: the terminal fills the window. Press again to bring the folders back |
| <kbd>⌥⌘T</kbd> | Hide / show the top bar (<kbd>⌘L</kbd> still opens the address field) |

With the keyboard in the terminal, your Ghostty keybinds apply:

| Keys | What it does |
|---|---|
| <kbd>⌘D</kbd> / <kbd>⌘⇧D</kbd> | Split right / down; the new split starts in the same folder |
| <kbd>⌘[</kbd> / <kbd>⌘]</kbd>, <kbd>⌘⌥</kbd>+arrows | Move between splits; the folder view follows the split you're in |
| <kbd>⌘W</kbd> | Close the split. Closing the last one hides the panel, but the tab stays |
| <kbd>⌘T</kbd> | New tab in the shell's current folder |
| <kbd>⌘1</kbd>–<kbd>⌘9</kbd> | Go to a tab |
| <kbd>⌘⇧R</kbd> | Reload the Ghostty config into every terminal |
| <kbd>⌘N</kbd> | New window |

In the folder view, the same keys keep their file-manager meaning (<kbd>⌘D</kbd> Duplicate,
<kbd>⌘W</kbd> Close Tab, <kbd>⌘[</kbd> Back).

Not done yet: find in the terminal (<kbd>⌘F</kbd>). Ghostty's global quick terminal
(<kbd>⌘`</kbd>) stays with Ghostty.app.

## Build and install

Deep Files is built from source. You need:

- macOS 26 or later
- Xcode Command Line Tools (`xcode-select --install`). Full Xcode isn't needed
- Rust (`curl https://sh.rustup.rs -sSf | sh`)
- Zig 0.17 (`brew install zig`) to build libghostty
- Python 3 (comes with the Command Line Tools) for the translations step

### First build

```sh
cd deep-files
source ~/.cargo/env
macos/build.sh release
```

`macos/build.sh` does everything in order:

1. Builds the Rust core (`crates/rf-mac`) into `target/mac`.
2. Generates the Swift bindings for it into `macos/Sources/RustyFiles/Generated` and
   `macos/Sources/rf_macFFI/include` (both gitignored).
3. Builds libghostty, if it isn't built yet: clones Ghostty into `../ghostty`, checks out the commit
   in `macos/ghostty/GHOSTTY_COMMIT`, applies `macos/ghostty/rusty-deep.patch` and runs `zig build`.
   The output goes to `target/mac/ghostty`. This takes a few minutes the first time.
4. Builds the Swift app, then puts the bundle together with the icon, Ghostty's resources
   (terminfo, shell integration, themes), the Lucide icons and the translations.
5. Ad-hoc signs it and prints the path: `macos/build/Deep Files.app`.

### Building again

After changing code, run the same command again. It's incremental:

```sh
source ~/.cargo/env
macos/build.sh release      # or: macos/build.sh debug  (faster to compile, slower to run)
```

Cargo and SwiftPM rebuild only what changed. libghostty is reused unless
`macos/ghostty/rusty-deep.patch` is newer than the built library, or `ghostty.h` is missing.
`macos/build/Deep Files.app` is deleted and made fresh every time.

**To force libghostty to build again** (after editing Ghostty in `../ghostty`, say):

```sh
rm -rf target/mac/ghostty
macos/build.sh release
```

**To move to a newer Ghostty:** put the new commit hash in `macos/ghostty/GHOSTTY_COMMIT`, then in
`../ghostty` run `git checkout -- .` to drop the old patch, and force libghostty to build again
as above. If the patch no longer applies, the build stops and says so; fix the patch against the
new commit first.

**To build from scratch** (when a build is in a strange state):

```sh
rm -rf target/mac macos/build macos/.build
macos/build.sh release
```

This keeps the Ghostty checkout in `../ghostty`; delete that too only if it's broken, and the next
build will clone it again. A full build from scratch takes several minutes, mostly libghostty and
the Rust core.

### Install

To install, or to update after a rebuild:

```sh
rm -rf "/Applications/Deep Files.app"
mv "macos/build/Deep Files.app" /Applications/
open "/Applications/Deep Files.app"
```

Quit Deep Files first if it's running. The build is ad-hoc signed and never auto-updates
(rustyfiles' updater is turned off, so it can't replace Deep Files with upstream rustyfiles).

### When the build fails

| Message | Fix |
|---|---|
| `zig is not installed` | `brew install zig` |
| `cargo: command not found` | `source ~/.cargo/env` (or open a new terminal after installing Rust) |
| `rusty-deep.patch neither applies nor is already applied` | `../ghostty` has other changes or is at another commit: `cd ../ghostty && git checkout -- . && git checkout $(cat ../deep-files/macos/ghostty/GHOSTTY_COMMIT)` |
| `gpui-kit-assets-0.9.0 is not in cargo's registry` | `cargo fetch` in `deep-files`, then build again |

## Where things are

| Path | What it is |
|---|---|
| `macos/Sources/RustyFiles/TerminalPanel.swift` | The terminal: libghostty runtime, terminal view (keyboard, mouse, IME, clipboard), splits, panel |
| `macos/Sources/RustyFiles/BrowserWindowController.swift` | Window layout, terminal per tab, folder ↔ shell sync, zoom, Ghostty actions |
| `macos/Sources/GhosttyKit/` | Swift module wrapping `ghostty.h` |
| `macos/ghostty/` | `build-ghostty.sh`, the Ghostty patch and the pinned commit (`GHOSTTY_COMMIT`) |
| `macos/build.sh` | Builds the Rust core, libghostty and the app bundle |
| `crates/rf-mac`, `crates/rf-core`, … | The rustyfiles Rust core, unchanged |

**About the Ghostty patch:** Ghostty normally needs full Xcode to compile its Metal shaders. The
patch compiles them when the app starts instead, and installs `libghostty.a`, its header and its
resources, so the Command Line Tools are enough.

**Settings** are stored under the bundle ID `com.deepfiles.mac`, and the app's data in
`~/Library/Application Support/Deep Files`, separate from rustyfiles.

## Checking it works

Two self-tests drive the real app and exit:

```sh
A="macos/build/Deep Files.app/Contents/MacOS/RustyFiles"
RF_DEMO_TERMINAL=1 RF_START="$HOME/Downloads" RF_NOFERRY=1 "$A"   # folder ↔ shell sync
RF_DEMO_TERMINAL=1 RF_DEMO_PROGRAM=claude RF_START="$HOME/Downloads" RF_NOFERRY=1 "$A"   # the same, around Claude Code
RF_DEMO_KEYS=1     RF_START="$HOME/Downloads" RF_NOFERRY=1 "$A"   # Ghostty shortcuts
```

`RF_DEMO_KEYS` presses ⌘D, ⌘⇧D, ⌘[, ⌘⇧↩ (twice), ⌘⇧R, ⌘T, ⌘1 and ⌘W, and prints what each did.

## Updating from rustyfiles

Keep upstream rustyfiles as a second remote named `upstream`. Don't push to it. To pick up
upstream fixes:

```sh
git remote add upstream https://github.com/gelenmedya/rustyfiles.git   # once
git fetch upstream
git rebase upstream/main   # or merge; conflicts are most likely in BrowserWindowController.swift
```

## Credits and licence

- [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel, MIT. See [LICENSE](LICENSE).
- [Ghostty](https://github.com/ghostty-org/ghostty) by Mitchell Hashimoto and contributors, MIT.

Deep Files' own changes are under the same MIT licence.
