<p align="center">
  <img src="docs/deep/logo.png" alt="Deep Files logo" width="96">
</p>

<h1 align="center">Deep Files</h1>

<p align="center">
  <b>The Mac file manager with <a href="https://ghostty.org">Ghostty</a> built in.</b><br>
  Click a folder and the terminal goes there. <code>cd</code> in the terminal and the folder view follows.
</p>

<p align="center">
  <a href="https://github.com/d78ui98/deep-files/releases/latest"><img alt="Download for Mac" src="https://img.shields.io/badge/Download_for_Mac-2a78d6?style=for-the-badge&logo=apple&logoColor=white"></a>
</p>

<p align="center">
  <sub>Apple silicon · macOS 26 or later · Free and open source (MIT) · <a href="https://d78ui98.github.io/deep-files/">Website</a></sub>
</p>

<p align="center">
  <img src="docs/deep/sync.gif" alt="Deep Files: folders are opened and the Ghostty terminal underneath follows, then cd in the terminal moves the folder view" width="820">
</p>

- **One window, not two.** A real Ghostty terminal with your own config, theme, splits and keybinds.
  Every tab keeps its own shells.
- **Safe around busy programs.** Vim, a build or an SSH session is never typed into.
- **Zips open like folders.** Look inside an 80 MB zip in 0.06 s, without unzipping it.
- **Made for the keyboard.** <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>↩</kbd> makes the terminal fill the window. Tabs, dual
  pane and a command palette, plus Quick Look and bulk rename.
- **Private.** No telemetry, no account, no automatic update checks. See [PRIVACY.md](PRIVACY.md).

Deep Files is built on [rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel. This fork
adds the Ghostty terminal and keeps it in step with the folder view.

## Watch the film

<p align="center">
  <a href="https://d78ui98.github.io/deep-files/film.html"><img src="docs/deep/film-poster.jpg" alt="Play the Deep Files film: a folder window and a terminal window, still apart" width="820"></a>
</p>

<p align="center">
  <sub>24 seconds, with sound. Click the picture to play it.</sub>
</p>

## Install

1. **[Download the latest release](https://github.com/d78ui98/deep-files/releases/latest)**, unzip it and
   drag **Deep Files.app** into **Applications**.
2. Open it. macOS blocks it the first time, because the app isn't notarized by Apple. Go to
   **System Settings → Privacy & Security** and click **Open Anyway**.

<details>
<summary>Prefer the command line?</summary>

This removes the download flag that makes macOS block the app:

```sh
xattr -dr com.apple.quarantine "/Applications/Deep Files.app"
```

</details>

Deep Files is young. It's used every day, but expect the odd rough edge, and please
[report it](https://github.com/d78ui98/deep-files/issues) when you hit one.

## Compared with Finder

| | Deep Files | Finder |
|---|:-:|:-:|
| Terminal in the same window, in the same folder | ✅ | ❌ |
| Look inside a zip without unzipping it | ✅ | ❌ |
| Search folders Spotlight doesn't index | ✅ | ❌ |
| Dual pane | ✅ | ❌ |
| Command palette | ✅ | ❌ |
| Tabs, Quick Look, drag and drop | ✅ | ✅ |
| Years of testing | ❌ | ✅ |

## Benchmarks

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/deep/memory-dark.svg">
    <img src="docs/deep/memory-light.svg" alt="Peak memory: Deep Files 133 MiB, Finder + Terminal 186 MiB, Finder + Ghostty 286 MiB" width="760">
  </picture>
</p>

<p align="center">
  Peak memory is <b>53% lower</b> than Finder with Ghostty, and <b>28% lower</b> than Finder with Terminal.
</p>

| | Deep Files | Finder |
|---|--:|--:|
| Look inside an 80 MB zip | **0.06 s** | 13.0 s to unzip it, timed with `ditto` |
| Open a folder of 300 files, on screen | **152 ms** | 225 ms |
| Open a folder of 10,000 files, on screen | 200 ms | 216 ms, about the same |

Measured on an Apple M5 with macOS 26.6.2.
[All the numbers, how they were measured, and how to run them yourself](docs/benchmarks.md).

## Shortcuts

**Anywhere**

| To | Press |
|---|---|
| Make the terminal fill the window | <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>↩</kbd> |
| Open the terminal, or jump into it | <kbd>⌃</kbd> <kbd>`</kbd> |
| Command palette | <kbd>⌘</kbd> <kbd>K</kbd> |
| Dual pane | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>D</kbd> |
| New tab | <kbd>⌘</kbd> <kbd>T</kbd> |
| Go to a tab | <kbd>⌃</kbd> <kbd>1</kbd> … <kbd>9</kbd> |
| Hide the top bar | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>T</kbd> |

**The same keys, by where you are**

| Press | In the folder view | In the terminal |
|---|---|---|
| <kbd>⌘</kbd> <kbd>D</kbd> | Duplicate | Split right |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>D</kbd> | Go to Desktop | Split down |
| <kbd>⌘</kbd> <kbd>[</kbd> / <kbd>⌘</kbd> <kbd>]</kbd> | Back / forward | Previous / next split |
| <kbd>⌘</kbd> <kbd>1</kbd> … <kbd>5</kbd> | Change the view | Go to a tab |

The terminal column shows Ghostty's defaults. If you changed them in your Ghostty config, yours apply.

## FAQ

<details>
<summary><b>Will it type into a program I'm running?</b></summary>

No. While vim, a build or anything else is running, Deep Files leaves the terminal alone. The shell
catches up with the folder view when its prompt comes back.

</details>
<details>
<summary><b>Does it change my Ghostty config?</b></summary>

No. It reads `~/.config/ghostty/config` and never writes to it.

</details>
<details>
<summary><b>How is it different from yazi, nnn or ranger?</b></summary>

Those run inside a terminal. Deep Files is the other way round: a graphical Mac file manager with a
terminal inside it.

</details>
<details>
<summary><b>Does it run on an Intel Mac?</b></summary>

There's no Intel download, but you can [build it from source](#build-from-source).

</details>

## Build from source

The core is Rust, the app is Swift and AppKit, and the terminal is libghostty. You don't need full
Xcode, only the free Command Line Tools.

```sh
xcode-select --install                     # Command Line Tools
curl https://sh.rustup.rs -sSf | sh        # Rust
brew install zig                           # builds libghostty

git clone https://github.com/d78ui98/deep-files.git && cd deep-files
source ~/.cargo/env
macos/build.sh release                     # the first build takes a few minutes
open "macos/build/Deep Files.app"
```

Want to help? Start with [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits

[rustyfiles](https://github.com/gelenmedya/rustyfiles) by Özer Güzel, and
[Ghostty](https://github.com/ghostty-org/ghostty) by Mitchell Hashimoto and contributors. All MIT; see
[LICENSE](LICENSE).
