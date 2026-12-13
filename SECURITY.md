# Security policy

## Supported versions

Only the latest release gets security fixes. Deep Files does not update itself yet, so check
[Releases](https://github.com/d78ui98/deep-files/releases/latest) and download the new version by
hand.

| Version | Supported |
|---|---|
| Latest release | Yes |
| Anything older | No: update first |

## Reporting a vulnerability

Please report security problems **privately**, not in a public issue:

- **GitHub:** [Report a vulnerability](https://github.com/d78ui98/deep-files/security/advisories/new)
  (the repository's private security advisories).

Tell us what an attacker can do, on which version, and how to reproduce it (a proof of concept
helps). A file manager with a terminal inside touches a lot that comes from elsewhere: archives,
folders from other users or the network, file and folder names that reach the shell, Git
repositories, your Ghostty config, other programs running in the terminal, and Ferry connections on
the local network. Reports about any of them are welcome.

## What happens next

- We confirm the report as soon as we can, usually within a few days.
- We fix it on `main` and ship it in the next release.
- The advisory is published once the fixed release is out, crediting you unless you prefer
  otherwise.

## Scope

In scope: the Deep Files app for macOS, including the terminal panel and the way it keeps the
shell and the folder view in the same folder, the Ghostty build patch (`macos/ghostty/`), the
archive and copy engines, Ferry, and the add-ons.

Shared with upstream: Deep Files is a fork of [rustyfiles](https://github.com/gelenmedya/rustyfiles).
If the problem is in code both apps share (the Rust core, archives, Ferry), please also report it
to rustyfiles through [its security policy](https://github.com/gelenmedya/rustyfiles/security/policy),
so both apps get the fix. Problems in the terminal itself go to
[Ghostty](https://github.com/ghostty-org/ghostty/security).

Out of scope: problems that need an attacker who already runs code as your user, and bugs in macOS
itself (report those to Apple).
