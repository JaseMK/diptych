# Diptych

A small, native macOS app for reading and lightly editing single Markdown files. Raw Markdown on the
left, rendered preview on the right. No vaults, no workspaces: double-click a `.md` file and it opens.

- One window per file, with Save, Autosave, Revert, Recent Documents and versions from the macOS document system.
- Editor only, Split or Preview only, with synchronised scrolling.
- GitHub-flavoured rendering, syntax colouring, light and dark mode.
- Export as HTML or PDF, and Print.

## Requirements

- macOS 15 Sequoia or later, Apple Silicon.
- Swift 6 toolchain (Command Line Tools are enough; Xcode is not needed).
- Node 16+ only if you want to run the JavaScript tests.

## Build, run, install

```sh
make build      # swift build
make test       # swift test, plus node --test Tests/js when JS tests exist
make app        # build/Diptych.app (debug, ad-hoc signed)
make release    # build/Diptych.app (release)
make run        # build the app and open Fixtures/showcase.md
make install    # release build into ~/Applications and register with LaunchServices
make icon       # regenerate App/AppIcon.icns from scripts/make-icon.swift
make clean
```

`scripts/install.sh --system` installs to `/Applications` instead. The app is signed ad hoc, so other
Macs will show a Gatekeeper warning on first open.

## Make Diptych the default for `.md` files

In Finder, select any `.md` file, choose File ▸ Get Info (⌘I), open "Open with", pick Diptych, and
click **Change All…**.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘N / ⌘O / ⌘S | New / Open / Save |
| ⇧⌘E | Export as HTML… |
| ⌥⌘E | Export as PDF… |
| ⌘P | Print… |
| ⌘1 / ⌘2 / ⌘3 | Editor only / Split / Preview only |
| ⌘+ / ⌘− / ⌘0 | Bigger / Smaller / Actual size |
| ⌘B / ⌘I | Bold / Italic (wraps the selection in `**` / `*`) |
| ⌘F | Find in the editor |
| ⌘, | Settings |

Settings cover the default view mode for newly opened files, editor font size (11–24 pt),
scroll sync, and spell checking. Each window remembers its own view mode.

## Project layout

```
App/                 Info.plist template and AppIcon.icns
Sources/DiptychCore/ Pure logic (text decoding, line index, highlighting, export template)
Sources/Diptych/     App shell, editor (AppKit), preview (WKWebView), export, scroll sync
Resources/preview/   HTML/CSS/JS renderer bundled into the app
Tests/               Swift Testing tests (DiptychCoreTests) and JS tests (js)
Fixtures/            Sample documents
scripts/             build-app.sh, install.sh, make-icon.swift
PLAN.md              Design and development plan
```

Files are read as UTF-8 (a BOM is stripped), falling back to system detection and then Windows-1252.
They are saved as UTF-8 with the original line endings (LF, CRLF or CR) kept.
