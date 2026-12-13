# Privacy policy

Deep Files has no telemetry, no analytics, no crash reporting and no accounts. It does not collect,
store or send any information about you, your files or how you use it.

It only connects to the network when you ask it to. Each connection it can make is listed here,
with what starts it and how to turn it off.

| Connection | When | What is sent | How to turn it off |
|---|---|---|---|
| **Add-on catalogue** from GitHub (`raw.githubusercontent.com`) | When you open Settings › Add-ons, and when you install an add-on | An ordinary request for the catalogue file (shared with rustyfiles), then the add-on's download | Do not open the Add-ons page |
| **Ferry** (files to your other computers) | Only when you turn Ferry on (off by default) | Device discovery and the files you send, on your local network only, directly between your devices | Leave Ferry off |
| **HyperDownload** add-on | Only when it is installed and you start a download | The links you chose to download. The app talks to the downloader on your own Mac (`127.0.0.1`) | Do not install the add-on |
| **Links** (GitHub, the website) | Only when you click them | Your browser opens the page | Do not click them |

Deep Files does **not** check for updates: there are no automatic connections to GitHub or anywhere
else.

**The terminal.** The terminal panel is a real shell. Programs you run in it (`git`, `curl`, Claude
Code and so on) make their own connections, as they would in any terminal. Deep Files does not read
or record what you type or what they print.

Network folders and servers you open are reached because you opened them, with the credentials you
gave macOS.

## What stays on your Mac

- Settings: the `com.deepfiles.mac` preferences (in `~/Library/Preferences`).
- Bookmarks, add-ons and other data: `~/Library/Application Support/Deep Files`.
- The terminal reads your Ghostty config at `~/.config/ghostty/config`, but never changes it.

None of this is sent anywhere.

## Third parties

When one of the connections above is used, that service's own privacy policy applies, for example
[GitHub's](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement).

## Uninstalling

Quit Deep Files and drag **Deep Files.app** from Applications to the Trash. To remove your settings
and data too, delete `~/Library/Application Support/Deep Files` and run
`defaults delete com.deepfiles.mac`.

Questions: open an issue at https://github.com/d78ui98/deep-files/issues.
