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
  <a href="#benchmarks-deep-files-vs-finder">Benchmarks</a> ·
  <a href="#keyboard">Keyboard</a> ·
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
(M1 or later), macOS 26 or later. Screenshots and a tour are on **[the website](https://d78ui98.github.io/deep-files/)**.

> Deep Files is young. It's used every day, but it hasn't had the years of testing Finder has, so
> expect the odd rough edge. If you hit one, [open an issue](https://github.com/d78ui98/deep-files/issues).

1. Unzip it and drag **Deep Files.app** into **Applications**.
2. The app isn't notarized, so the first time, open **System Settings → Privacy & Security** and click
   **Open Anyway**, or run:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Deep Files.app"
   ```

3. Open it. The terminal is already there, in the folder you're looking at. Double-click a folder and
   the shell follows; type `cd ~/Projects` and the folders follow. Run anything: `git`, `vim`, Claude
   Code. A busy program is never typed into; the shell catches up when its prompt returns.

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

## Benchmarks: Deep Files vs Finder

<h3 align="center">Two apps. Half the memory.</h3>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/deep/memory-dark.svg">
    <img src="docs/deep/memory-light.svg" alt="Peak memory: Deep Files 133 MiB, Finder + Terminal 186 MiB, Finder + Ghostty 286 MiB" width="760">
  </picture>
</p>

<p align="center">
  A file manager and a Ghostty terminal in one window, using <b>53% less memory</b> than Finder and
  Ghostty side by side.<br>
  <sub>Peak memory, all processes, same folder for 90 s, median of 5 runs. Apple M5, macOS 26.6.2.</sub>
</p>

- **Look inside a 272 MB zip in 0.18 s.** Finder unzips all of it first: 46.3 s.
- **Search finds what Spotlight skips.** All 1,266 matches in a folder it doesn't index; Finder's search found 0.

### Only in Deep Files

| | Deep Files | Finder |
|---|:-:|:-:|
| A terminal in the window that stays in the same folder, both ways | ✅<br><sub>Ghostty, built in</sub> | ❌<br><sub>opens Terminal in a separate window</sub> |
| Look inside a zip without unzipping it | ✅<br><sub>opens like a folder</sub> | ❌<br><sub>unzips all of it first</sub> |
| Search folders Spotlight doesn't index | ✅<br><sub>searches the disk itself</sub> | ❌<br><sub>finds nothing there</sub> |
| Dual pane | ✅ <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>D</kbd> | ❌ |
| Command palette | ✅ <kbd>⌘</kbd> <kbd>K</kbd> | ❌ |
| Tabs, Quick Look, drag and drop | ✅ | ✅ |

<details>
<summary><b>All benchmarks, and how they were measured</b></summary>

Measured on an Apple M5 with macOS 26.6.2, using real files: 62,372 source files (1.5 GB) and a
272 MB zip of them.

### Speed

| Task | Deep Files | Finder | Difference |
|---|--:|--:|:-:|
| **Look inside a 272 MB zip** (62k files) | **0.18 s**<br><sub>reads the zip's index</sub> | 46.3 s<br><sub>unzips all of it first</sub> | **254× sooner** |
| **Find every "readme"** in 62k files | **all 1,266**<br><sub>in 93 ms</sub> | 0 found<br><sub>Spotlight skips the folder</sub> | **finds them all** |
| **Open a folder** of 300 files, on screen | **152 ms** | 225 ms | **1.5× faster** |
| **Open a folder** of 10,000 files, on screen | 200 ms | 216 ms | about the same |

The zip row isn't the same work on both sides, and that's the point: Finder has to unzip the whole
archive before you can see inside, Deep Files just reads its index. For an everyday folder Deep
Files is on screen first. With 10,000 files the two are level.

### Lighter than Finder plus a terminal

Deep Files replaces two apps, so it's measured against both together. Each was started on the same
folder, watched for 90 s and quit. Median of 5 runs.

| | Deep Files | Finder + Ghostty | Finder + Terminal | Difference |
|---|--:|--:|--:|:-:|
| **Peak memory**, all processes | **133 MiB** | 286 MiB | 186 MiB | **53% less** than with Ghostty<br><sub>28% less than with Terminal</sub> |
| **Start and show the folder** | **0.30 s** | 0.44 s | 0.44 s | **1.5× faster** |
| **Quit** | **0.04 s** | 0.14 s | 0.12 s | **3× faster** |
| **Processes** | **3** | 8 | 4 | **5 fewer** than with Ghostty<br><sub>1 fewer than with Terminal</sub> |

Deep Files runs the same Ghostty engine as Ghostty.app, inside the file manager, so the terminal
doesn't cost a second app.

<details>
<summary>Also faster than the command line</summary>

Not a Finder comparison: Deep Files' Rust core against the macOS tools developers already trust
for these jobs. Each tool's time includes starting it, which took 1.2 ms.

| Task | Deep Files | macOS tool | Difference |
|---|--:|--:|:-:|
| **List and sort 100,000 files** | **93 ms** | 625 ms<br><sub><code>ls -l</code></sub> | **6.7× faster** |
| **List and sort 10,000 files** | **13 ms** | 62 ms<br><sub><code>ls -l</code></sub> | **4.9× faster** |
| **Find every "readme"** in 62k files | **93 ms** | 401 ms<br><sub><code>find -iname</code></sub> | **4.3× faster** |
| **Size of a 1.5 GB folder** | **216 ms**<br><sub>shown right in the list</sub> | 217 ms<br><sub><code>du -sk</code></sub> | as fast as `du` |

The Rust core does this work on background threads, so the window never freezes while it runs.

</details>

<details>
<summary>How these were measured</summary>

- **Opening a folder** is timed on screen, drawing included: both apps are asked to open the same
  folder the same way, and the window is watched from outside through macOS Accessibility until
  every file is in the list. Both apps were already running, and the first of 6 rounds was a
  warm-up that isn't counted. Watching adds a little work to the app being watched, the same for
  both. This is the median of 5 runs.
- **Every other time** is Deep Files' Rust core alone, the same code the app runs, measured from
  start to finish, not the time until the window has drawn. Best of 5 runs.
- **Zip:** for Finder, the time to unzip the whole archive with `ditto -x -k`. Finder has to do that
  before you can see inside. Deep Files only reads the zip's index, so the two aren't doing the
  same work. Getting to see inside without the wait is the point.
- **Search:** Spotlight (`mdfind`), which Finder's search uses, found none of the 1,266 matches
  because the files sit in a folder it doesn't index (`~/.cargo`).
- **Not in the table:** asking Finder for the list of 10,000 files through AppleScript took 4.6 s.
  That mostly measures AppleScript, not how fast Finder's window fills, so it isn't compared.
- **Lighter than Finder plus a terminal:** Deep Files 1.2.0, Finder 26.4, Ghostty 1.4.0 and
  Terminal 2.15, each started on its own with `~/.cargo/registry/src` and quit after 90 s, after
  one warm-up run and taking turns. Finder is quit first so that its start is timed too. Each app
  counts with every process it starts, its shell included. Memory is the footprint that Activity
  Monitor shows. For two apps, memory and processes are added together; start and quit are the
  slower of the two, since both would start side by side.

Run [`scripts/bench-vs-finder.sh`](scripts/bench-vs-finder.sh),
[`scripts/bench-ui.sh`](scripts/bench-ui.sh) and
[`scripts/bench-resources.sh`](scripts/bench-resources.sh) to get the numbers on your Mac. The
last one also reports CPU time, idle CPU and wake-ups, and memory once settled.

</details>

</details>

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
- **Tested like a user.** Test runs (`RF_DEMO_TERMINAL`, `RF_DEMO_KEYS`) launch the real app,
  press ⌘D, ⌘T, ⌘W and more, `cd` around (even inside Claude Code) and check that the folders and
  the shell stay in sync.
- **Plays nice with rustyfiles.** Its own bundle ID, settings and data folder, so both apps can
  be installed side by side.

## The little things

- **Splits follow you.** A new split or tab opens in the same folder, and the folder view follows
  whichever split you click into.
- **Zero setup.** Your `~/.config/ghostty/config` works as-is: theme, font, keybinds.
  <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>R</kbd> reloads it without a restart.
- **Nothing gets lost.** Every tab keeps its own shells and splits while you switch tabs. Closing
  the last split hides the terminal, not the tab.
- **More room when you want it.** <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>T</kbd> hides the top bar,
  and <kbd>⌘</kbd> <kbd>L</kbd> still jumps to the address field.

## FAQ

<details>
<summary><b>Is there a Finder alternative with a built-in terminal?</b></summary>

Yes, that's what Deep Files is: a native macOS file manager with a full Ghostty terminal panel that
follows the folder you're in, and a folder view that follows the shell.

</details>
<details>
<summary><b>Does it work with Claude Code, Codex, vim or other terminal programs?</b></summary>

Yes. It's a real terminal, so anything that runs in Ghostty runs here. While a program is busy,
Deep Files never types into it; the folder sync catches up when the shell prompt comes back.

</details>
<details>
<summary><b>Does it use my Ghostty config?</b></summary>

Yes. `~/.config/ghostty/config` applies as-is: theme, font, keybinds and splits. Deep Files reads it
and never writes to it.

</details>
<details>
<summary><b>Is it really faster than Finder?</b></summary>

At some things, by a lot: it looks inside a zip without unzipping it, and it searches folders
Spotlight doesn't index. Opening an everyday folder of 300 files, it's on screen in 152 ms against
Finder's 225 ms. With 10,000 files the two are about the same. See [the numbers](#speed)
and how they were measured.

</details>
<details>
<summary><b>Is it stable enough to use every day?</b></summary>

It's used every day, and test runs drive the real app the way a person would. But it's much newer
than Finder, so expect the odd rough edge. If you hit one, please
[open an issue](https://github.com/d78ui98/deep-files/issues).

</details>
<details>
<summary><b>How is it different from terminal file managers like yazi, nnn, lf or ranger?</b></summary>

Those run inside a terminal. Deep Files is the other way round: a graphical Mac file manager, with
Quick Look, drag and drop and thumbnails, that has a terminal inside it.

</details>
<details>
<summary><b>How is it different from Path Finder, ForkLift, Commander One or other Finder replacements?</b></summary>

It's free and open source (MIT), and it's the one built around a real terminal: Ghostty, with your
own config, splits and keybinds, kept in the same folder as the file browser.

</details>
<details>
<summary><b>Which Macs does it run on?</b></summary>

The download is for Apple silicon (M1 or later) with macOS 26 or later. On an Intel Mac,
[build it from source](#download).

</details>
<details>
<summary><b>Is it free?</b></summary>

Yes, free and open source under the MIT licence.

</details>

## Credits

Deep Files is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel, with
[Ghostty](https://github.com/ghostty-org/ghostty) by Mitchell Hashimoto and contributors. All MIT;
see [LICENSE](LICENSE).
