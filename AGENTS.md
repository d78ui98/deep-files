# For AI coding agents working on Deep Files

Short rules for a tool that writes code here (and for the person driving it). The human version is
[CONTRIBUTING.md](CONTRIBUTING.md). Where the two differ, follow this file.

## What this is

Deep Files is a macOS file manager with a Ghostty terminal built in, at `d78ui98/deep-files`. It is a
fork of `gelenmedya/rustyfiles` (remote `upstream`), and it takes rustyfiles' fixes by merging
upstream regularly. Keeping that merge cheap is a goal of every change.

## Before you write anything

1. **Read the code as it is on `main`**, not as an issue or the README describes it.
2. **Check that the work is still open:** read the whole issue, its last comments included, and the
   open pull requests.
3. **Find the cause before the fix.** Reproduce the problem, or measure it, and say in the pull
   request what the cause was. A change that only hides the symptom is not taken.
4. **Is it a fork change or an upstream one?** The terminal panel, the folder–shell sync, the Ghostty
   build and the Deep Files branding belong here. A fix to shared code (Rust core, archives, Ferry,
   general file-manager behaviour) should also go to rustyfiles. Say so in the pull request.

## What goes into a pull request

- **One change.** No refactoring, renaming or tidying beside it.
- **Never run `cargo fmt`** and don't reformat lines you didn't change: the tree is not formatted with
  rustfmt.
- **Don't rename what came from upstream.** `macos/Sources/RustyFiles`, the `RustyFiles` binary, the
  `rf-*` crates and their types keep their names. A rename turns every upstream merge into conflicts.
- **Mark changes to upstream files** with a `// rusty-deep:` comment that says why, as the existing
  ones do (`Updater.swift`, `AppDelegate.swift`). Prefer new files (like `TerminalPanel.swift`) over
  large edits to upstream ones.
- **Only the files of the change.** Keep your own files out: screenshots, plans, notes, tool
  settings. No version bumps, and no edits to `.github/workflows/`, `vendor/`, `Cargo.lock` or the
  Windows crates unless the change is about exactly that.
- **No new dependency** without asking in the issue first.
- **A new setting is off by default** (unless it fixes something) and has its own switch in Settings.

## The code

- **Layout.** `macos/Sources/RustyFiles` is the app (Swift, AppKit). `TerminalPanel.swift` and the
  terminal parts of `BrowserWindowController.swift` are Deep Files' own. `macos/ghostty/` builds
  libghostty: `GHOSTTY_COMMIT` pins the Ghostty version and `rusty-deep.patch` makes it build without
  Xcode. `crates/rf-mac` is the Rust core the app calls through UniFFI. It is a workspace of its
  own, built into `target/mac`. `rf-core`, `rf-archive` and `rf-nearby` are shared with rustyfiles.
  `rf-app`, `rf-win`, `rf-dialog` and `rf-shellguard` are rustyfiles' Windows app: Deep Files doesn't
  ship them, so leave them alone.
- **Nothing waits on the main thread.** Disk, shell and network work runs in the background. A slow
  or failing part must not freeze or take down another one.
- **Never type into a busy terminal.** The folder–shell sync only sends `cd` when the shell is at
  its prompt. Keep that true for any new way of changing folders.
- **The user's Ghostty config is read, never written.**
- **Comments say why**, in plain English, the way the code around them does.
- **Interface texts** are English, in `String(localized: "...")`.

## Building and trying

```sh
source ~/.cargo/env
macos/build.sh debug
cargo test --manifest-path crates/rf-mac/Cargo.toml --target-dir target/mac
RF_SELFTEST=1      "macos/build/Deep Files.app/Contents/MacOS/RustyFiles"
RF_DEMO_TERMINAL=1 "macos/build/Deep Files.app/Contents/MacOS/RustyFiles"
RF_DEMO_KEYS=1     "macos/build/Deep Files.app/Contents/MacOS/RustyFiles"
```

- If you change the terminal panel or the sync, run `RF_DEMO_TERMINAL` and `RF_DEMO_KEYS`. Each
  prints what it checked and quits.
- If you change a public type in `crates/rf-mac`, rebuild with `macos/build.sh`: it regenerates the
  Swift bindings in `macos/Sources/RustyFiles/Generated`.
- Don't change the user's Ghostty config, shell startup files or macOS settings as part of a test.
- Add a test for logic that can break (parsing, sorting, file operations). Timing tests depend on
  the machine: if one fails, run it alone before you believe it, and never loosen its limit.
- **A test fails?** Run it on a clean `main` first. If it fails there too, it is not yours: say so in
  the pull request, and don't "fix", skip or delete it on the way.
- **Benchmarks** in the README and on the website come from `scripts/bench-vs-finder.sh`. If you
  change a number, rerun the script and give the machine it ran on.

## Commits and the pull request's text

- **Each commit title is short, plain English, under 72 characters,** and says what changed for the
  person using the app: "The terminal follows a folder opened from the sidebar", not "feat: sync" or
  "fix review comments". Squash work-in-progress commits before asking for review.
- **Body:** what was wrong and why, what you changed, and how you tried it (macOS version, Mac, the
  steps, a picture for anything visible). Link the issue.
- **Say what you did not try.** "It builds and the tests pass" doesn't mean "it works": if the change
  was never run in the real app, write that.
