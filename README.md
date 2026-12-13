<p align="center">
  <img src="docs/deep/logo.png" alt="Deep Files logo" width="160">
</p>

<h1 align="center">Deep Files</h1>

<p align="center">
  <b>A Finder alternative for macOS with a real terminal built in.</b><br>
  Folders on top, a <a href="https://ghostty.org">Ghostty</a> terminal underneath, always in the same folder.
</p>

<p align="center">
  <a href="https://github.com/d78ui98/deep-files/releases/latest"><img alt="Download the latest release" src="https://img.shields.io/github/v/release/d78ui98/deep-files?style=flat-square&label=download&logo=github&color=2EA043"></a>
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Rust core" src="https://img.shields.io/badge/core-Rust-B7410E?style=flat-square&logo=rust&logoColor=white">
  <img alt="Ghostty terminal" src="https://img.shields.io/badge/terminal-Ghostty-3551F3?style=flat-square">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-2EA043?style=flat-square"></a>
</p>

<p align="center">
  <a href="https://d78ui98.github.io/deep-files/"><b>Website</b></a> ·
  <a href="#download">Download</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#keyboard">Keyboard</a> ·
  <a href="#deep-files-vs-finder">vs Finder</a> ·
  <a href="#under-the-hood">Under the hood</a>
</p>

---

<p align="center">
  <img src="docs/deep/terminal-panel.png" alt="Deep Files: the folder view on top, a Ghostty terminal in the same folder underneath" width="820">
</p>

Deep Files is a fast, open-source **file manager for macOS** and a **Finder replacement** for developers.
It puts a GPU-accelerated **Ghostty terminal** inside the file browser and keeps the two in sync: open a
folder and the shell `cd`s there, `cd` in the shell and the folder view follows. It has **tabs**,
**dual pane**, a **command palette**, **Quick Look**, folder sizes, bulk rename, and an **archive manager**
that opens zip files like folders. The core is written in **Rust**, the app in **Swift** and AppKit, and it
runs natively on **Apple silicon**.

<table>
  <tr>
    <td width="33%" valign="top">
      <h3>🖥️ Ghostty built in</h3>
      A full Ghostty terminal under your folders, with your own config, theme, splits and keybinds.
    </td>
    <td width="33%" valign="top">
      <h3>🔁 Always in sync</h3>
      Open a folder and the shell <code>cd</code>s there. <code>cd</code> in the shell and the folders follow.
    </td>
    <td width="33%" valign="top">
      <h3>⚡ Never waits</h3>
      A Rust core that never blocks on the disk. Tabs, dual panes, and archives that open like folders.
    </td>
  </tr>
</table>

## Download

**[Download the latest release](https://github.com/d78ui98/deep-files/releases/latest)** for Apple silicon
(M1 or later), macOS 26 or later.

1. Unzip it and drag **Deep Files.app** into **Applications**.
2. The app isn't notarized, so the first time, open **System Settings → Privacy & Security** and click
   **Open Anyway**, or run:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Deep Files.app"
   ```

<details>
<summary>Intel Mac, or want to build it yourself?</summary>

```sh
xcode-select --install                     # Command Line Tools
curl https://sh.rustup.rs -sSf | sh        # Rust
brew install zig                           # builds libghostty

git clone https://github.com/d78ui98/deep-files.git && cd deep-files
source ~/.cargo/env
macos/build.sh release                     # first build takes a few minutes
open "macos/build/Deep Files.app"
```

</details>

## Quick start

1. Open Deep Files. The terminal is already there, in the folder you're looking at.
2. Double-click a folder: the shell follows. Type `cd ~/Projects`: the folders follow.
3. Run anything: `git`, `vim`, Claude Code. A busy program is never typed into; the shell catches up when
   its prompt returns.
4. Press <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>↩</kbd> when you want the terminal to fill the window.

## Keyboard

| To | Press |
|---|---|
| Open the terminal, or jump into it | <kbd>⌃</kbd> <kbd>`</kbd> |
| Make the terminal fill the window | <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>↩</kbd> |
| Split the terminal right / down | <kbd>⌘</kbd> <kbd>D</kbd> &nbsp;/&nbsp; <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>D</kbd> |
| Move between splits | <kbd>⌘</kbd> <kbd>[</kbd> &nbsp;/&nbsp; <kbd>⌘</kbd> <kbd>]</kbd> |
| New tab / switch tab | <kbd>⌘</kbd> <kbd>T</kbd> &nbsp;/&nbsp; <kbd>⌘</kbd> <kbd>1</kbd> … <kbd>9</kbd> |
| Dual pane | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>D</kbd> |
| Command palette | <kbd>⌘</kbd> <kbd>K</kbd> |
| Hide the top bar | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>T</kbd> |

> [!TIP]
> Press the same keys again to undo. In the folder view, file-manager keys win: <kbd>⌘</kbd> <kbd>D</kbd>
> duplicates and <kbd>⌘</kbd> <kbd>W</kbd> closes the tab.

## Deep Files vs Finder

Measured on an Apple M5 with macOS 26.6.2, using real files: 62,372 source files (1.5 GB).
Each time is the best of 5 runs.

| Task | Finder / macOS | Deep Files | |
|---|--:|--:|:-:|
| **Look inside a 300 MB zip** (62k files) | 41.8 s<br><sub>Finder unzips it all first</sub> | **0.18 s**<br><sub>opens like a folder</sub> | **226× faster** |
| **List a folder of 100,000 files** | 0.62 s<br><sub><code>ls -l</code></sub> | **0.09 s** | **6.7× faster** |
| **List a folder of 10,000 files** | 62 ms<br><sub><code>ls -l</code></sub> | **14 ms** | **4.4× faster** |
| **Find every "readme"** in 62k files | 0 found<br><sub>Spotlight skips folders it doesn't index</sub><br>408 ms<br><sub><code>find</code></sub> | **94 ms**<br><sub>all 1,266 found</sub> | **4.4× faster** |
| **Size of a 1.5 GB folder** | 224 ms<br><sub><code>du</code></sub> | **218 ms**<br><sub>shown right in the list</sub> | as fast as `du` |

The Rust core does the disk work on background threads, so the window never freezes while it runs.
Run [`scripts/bench-vs-finder.sh`](scripts/bench-vs-finder.sh) to get the numbers on your Mac.

## The little things

- **Splits follow you.** A new split or tab opens in the same folder, and the folder view follows
  whichever split you click into.
- **Zero setup.** Your `~/.config/ghostty/config` works as-is: theme, font, keybinds.
  <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>R</kbd> reloads it without a restart.
- **Nothing gets lost.** Every tab keeps its own shells and splits while you switch tabs. Closing
  the last split hides the terminal, not the tab.
- **More room when you want it.** <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>T</kbd> hides the top bar,
  and <kbd>⌘</kbd> <kbd>L</kbd> still jumps to the address field.

## Under the hood

```
┌─────────────────────────────────────────────┐
│            Swift + AppKit window            │
│       native Mac UI · tabs · Quick Look     │
├──────────────────────┬──────────────────────┤
│      Rust core       │      libghostty      │
│  files, search, zips │  GPU-drawn terminal  │
│  background threads  │  Metal · splits      │
└──────────────────────┴──────────────────────┘
```

- **A Rust core** lists, sorts, searches, sizes and unpacks files on background threads, so the
  window never waits on the disk. Swift talks to it through generated bindings.
- **A real Ghostty, not a look-alike.** Deep Files embeds libghostty, the same engine as
  Ghostty.app, with GPU rendering, splits and full shell integration.
- **No Xcode needed.** Ghostty normally needs full Xcode for its Metal shaders. Deep Files'
  patch compiles them when the app starts instead, so the free Command Line Tools are enough
  to build everything with one command: `macos/build.sh release`.
- **Tested like a user.** Built-in self-tests launch the real app, press ⌘D, ⌘T, ⌘W and more,
  `cd` around (even inside Claude Code) and check the folders and the shell stay in sync.
- **Plays nice with rustyfiles.** Its own bundle ID, settings and data folder, so both apps can
  be installed side by side.

## FAQ

**Is there a Finder alternative with a built-in terminal?**
Yes, that's what Deep Files is: a native macOS file manager with a full Ghostty terminal panel that
follows the folder you're in, and a folder view that follows the shell.

**Does it work with Claude Code, Codex, vim or other terminal programs?**
Yes. It's a real terminal, so anything that runs in Ghostty runs here. While a program is busy, Deep Files
never types into it; the folder sync catches up when the shell prompt comes back.

**How is it different from terminal file managers like yazi, nnn, lf or ranger?**
Those run inside a terminal. Deep Files is the other way round: a graphical Mac file manager, with
Quick Look, drag and drop and thumbnails, that has a terminal inside it.

**How is it different from Path Finder, ForkLift, Commander One or other Finder replacements?**
It's free and open source (MIT), and it's the one built around a real terminal: Ghostty, with your own
config, splits and keybinds, kept in the same folder as the file browser.

**Does it use my Ghostty config?**
Yes. `~/.config/ghostty/config` applies as-is: theme, font, keybinds and splits.

**Is it free?**
Yes, free and open source under the MIT licence.

## Credits

Deep Files is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel, with
[Ghostty](https://github.com/ghostty-org/ghostty) by Mitchell Hashimoto and contributors. All MIT;
see [LICENSE](LICENSE).
