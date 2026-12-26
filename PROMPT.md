# Markdown preview and JSON colouring in the Deep Files notepad

Follow AGENTS.md. Only edit files: never commit or push.

## What I asked for (my words)
"One slight improvement which I would like to make: like let's say if it's an empty file, right, it
should show like GitHub shows MD file if it's JSON it should show as JSON and highlight like Visual
Code Studio does it."

## Decisions
- "Empty file" was dictated and means "MD file" (assumed).
- .md and .markdown open in Preview, with a Preview / Edit switch and ⇧⌘V. An empty one, a new note
  and every other file open in Edit.
- Preview shows the tab's text, unsaved changes included, and is read-only.
- Colouring is for .json, .jsonl, .ndjson, .geojson and .webmanifest. Other languages, and code
  blocks in Markdown, stay plain for now.
- comrak is the one new dependency (approved 23 December 2026).
- Left out: side-by-side view, folding, autocomplete, Mermaid, maths, a theme picker.

## Must hold
- JSON: colours come from VS Code's default theme files. They are temporary attributes, never in the
  text: no unsaved dot, no undo step, nothing saved or copied. Reading is off the main thread; only
  what is in sight is coloured. Above 5 million characters the text stays plain and says so.
- Markdown: GitHub's dialect and github-markdown-css. Scripts are off, nothing comes from the
  network, HTML in the file is rebuilt from a list of harmless tags. Pictures load only from the
  file's folder; remote ones show their description. Web links open in the browser on a click.
- No key pressed on the page acts on files behind the window or on the hidden text.
- Licence texts ship in the app (Resources/licenses).

## Proof
- Rust: `cargo test --manifest-path crates/rf-mac/Cargo.toml --target-dir target/mac`. With
  `-- --include-ignored`, RF_GFM_SPEC (spec.txt of github/cmark-gfm) and RF_JSON_SUITE
  (test_parsing of nst/JSONTestSuite) it runs GitHub's specification and the JSON suite too.
- App: RF_DEMO_NOTEPAD=views, with RF_DEMO_NOTEPAD_SERVER naming a local server that must see no
  request; =1 and =speed as before. Set RF_NOTEPAD_DIR and start the app with `open`.
- RF_SELFTEST, RF_DEMO_TERMINAL and RF_DEMO_KEYS still pass.
- By hand: README.md beside GitHub and a sample JSON beside VS Code, light and dark.
