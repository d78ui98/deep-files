# Contributing to Deep Files

Thanks for wanting to help! Deep Files is a macOS file manager with a Ghostty terminal built in,
forked from [rustyfiles](https://github.com/gelenmedya/rustyfiles). Here is what makes your change
easy to take.

## Where to start

- **Bugs and requests:** [open an issue](https://github.com/d78ui98/deep-files/issues/new).
- **Security problems:** never in public: see [SECURITY.md](SECURITY.md).
- **Something to work on:** any open issue is fair game. If it is big, say in the issue that you
  are working on it, so two people don't build the same thing.

## Here or upstream?

Deep Files keeps close to rustyfiles so it can keep taking its fixes.

- **Here:** the terminal panel, keeping the shell and the folders in the same folder, the Ghostty
  build, and anything about Deep Files' name, icon, website or releases.
- **Upstream first:** fixes to the shared Rust core, archives, Ferry or general file-manager
  behaviour. Send them to [rustyfiles](https://github.com/gelenmedya/rustyfiles) and they reach
  Deep Files at the next merge. If you need it here sooner, a pull request here is fine too: say that
  it is also upstream.

## Building

You need a Mac with macOS 26 or later, the Command Line Tools (`xcode-select --install`),
[Rust](https://rustup.rs) (stable) and [Zig](https://ziglang.org) (`brew install zig`) for
libghostty. Full Xcode is not needed.

```sh
source ~/.cargo/env
macos/build.sh debug                  # or: release. The first build also builds libghostty
open "macos/build/Deep Files.app"
```

Checks:

```sh
cargo test --manifest-path crates/rf-mac/Cargo.toml --target-dir target/mac   # Rust core
RF_SELFTEST=1      "macos/build/Deep Files.app/Contents/MacOS/RustyFiles"      # file operations and undo
RF_DEMO_TERMINAL=1 "macos/build/Deep Files.app/Contents/MacOS/RustyFiles"      # terminal and folder stay in sync
RF_DEMO_KEYS=1     "macos/build/Deep Files.app/Contents/MacOS/RustyFiles"      # Ghostty keys, pressed for real
```

Each `RF_` run prints what it checked and quits.

To work on Ghostty itself, see `macos/ghostty/build-ghostty.sh`: it checks out the Ghostty commit in
`GHOSTTY_COMMIT` and applies `rusty-deep.patch`.

The Windows crates (`crates/rf-app`, `rf-win`, `rf-dialog`, …) came with the fork. Deep Files does
not ship them.

## Pull requests

Working with an AI coding tool? Point it at [AGENTS.md](AGENTS.md) first: the same rules, written
for it.

- **One change per pull request.** No refactoring or tidying beside it.
- **Say what was wrong and how you tried the fix**, with a picture or a short recording for
  anything visible.
- **Keep upstream files close to upstream.** Don't rename files or folders that came from rustyfiles
  (the Swift sources stay in `macos/Sources/RustyFiles`). Mark a change to them with a
  `// rusty-deep:` comment that says why.
- **New settings are off by default** unless the change fixes something, and each has a switch of
  its own in Settings.
- **Commit titles:** short and plain English, under 72 characters, saying what changed for the
  person using the app: "The terminal follows a folder opened from the sidebar".
- **Code comments** explain *why*, in plain English. Don't run `cargo fmt` or reformat lines you
  didn't change.
- **Tests:** add one for logic that can break (parsing, sorting, file operations). The checks above
  must pass.

## License

Deep Files is MIT licensed, like rustyfiles and Ghostty. By sending a pull request you agree that
your contribution is released under the same license.
