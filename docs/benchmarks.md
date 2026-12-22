# Benchmarks

Everything here was measured on an Apple M5 with macOS 26.6.2. To measure your own Mac, see
[Run them yourself](#run-them-yourself).

## Opening a folder, on screen

| Folder | Deep Files | Finder | Difference |
|---|--:|--:|:-:|
| 300 files | **152 ms** | 225 ms | 1.5× faster |
| 10,000 files | 200 ms | 216 ms | about the same |

Drawing is included. Both apps are asked to open the same folder the same way, and the window is watched
from outside through macOS Accessibility until every file is in the list. Both were already running. The
first of 6 rounds is a warm-up; the result is the median of the other 5. Watching adds a little work to
the app being watched, the same for both.

## Memory, start and quit

Deep Files replaces a file manager and a terminal, so it's measured against both together.

| | Deep Files | Finder + Ghostty | Finder + Terminal |
|---|--:|--:|--:|
| Peak memory, all processes | **133 MiB** | 286 MiB | 186 MiB |
| Start and show the folder | **0.30 s** | 0.44 s | 0.44 s |
| Quit | **0.04 s** | 0.14 s | 0.12 s |
| Processes | **3** | 8 | 4 |

Deep Files 1.2.0, Finder 26.4, Ghostty 1.4.0 and Terminal 2.15. Each was started on its own with the same
folder (`~/.cargo/registry/src`), watched for 90 s and quit, taking turns, after one warm-up run. The
result is the median of 5 runs. Finder is quit first so that its start is timed too.

Each app counts with every process it starts, its shell included. Memory is the footprint Activity Monitor
shows. For two apps, memory and processes are added together; start and quit are the slower of the two,
since both would start side by side.

## The Rust core

These time Deep Files' Rust core alone, the same code the app runs, and not the time until the window has
drawn. Best of 5 runs after a warm-up. The files are 22,458 real source files (349 MB) and an 80 MB zip of
them.

| Task | Deep Files | macOS tool | Difference |
|---|--:|--:|:-:|
| Look inside the zip | **0.06 s** | 13.0 s (`ditto -x -k`) | 228× sooner |
| List and sort 100,000 files | **94 ms** | 588 ms (`ls -l`) | 6.3× faster |
| List and sort 10,000 files | **13 ms** | 58 ms (`ls -l`) | 4.5× faster |
| Find every "readme" | **27 ms** | 118 ms (`find -iname`) | 4.4× faster |
| Size of the folder | 61 ms | 61 ms (`du -sk`) | the same |

- **The zip row isn't the same work on both sides.** Deep Files reads the zip's index. Finder has to unzip
  the whole archive before you can see inside, and `ditto` stands in for that here: Finder itself wasn't
  timed.
- **Search and Spotlight:** Spotlight (`mdfind`), which Finder's search uses, found none of the 483
  matches, because the files are in a hidden folder it doesn't index (`~/.cargo`). In folders it does
  index, Spotlight finds files too.
- **Tool times include starting the tool**, which took 1.2 ms.
- **Left out:** asking Finder for the list of 10,000 files through AppleScript took 4.6 s. That mostly
  measures AppleScript, not how fast Finder's window fills.

## Run them yourself

| Script | Measures |
|---|---|
| [`scripts/bench-ui.sh`](../scripts/bench-ui.sh) | opening a folder, on screen |
| [`scripts/bench-resources.sh`](../scripts/bench-resources.sh) | memory, start, quit, processes, CPU time and idle use |
| [`scripts/bench-vs-finder.sh`](../scripts/bench-vs-finder.sh) | the Rust core |
