# Diptych

A small, native macOS app for reading and lightly editing single Markdown files. Raw Markdown on the
left, rendered preview on the right. No vaults, no workspaces: double-click a `.md` file and it opens.

- One document per tab or window, with Save, Autosave, Revert, Recent Documents and versions from the macOS document system.
- Editor only, Split or Preview only, with synchronised scrolling.
- GitHub-flavoured rendering, syntax colouring, light and dark mode.
- Export as HTML or PDF, and Print.
- Marp slide decks: a document whose front matter says `marp: true` is shown as slides.

Not yet released (see [CHANGELOG.md](CHANGELOG.md)):

- **Marp slides.** A document whose front matter says `marp: true` is shown in the preview as a
  [Marp](https://marp.app) deck: stacked slides, rendered as Marp CLI and the VS Code extension render them,
  with Marp's directives, image syntax and its `default`, `gaia` and `uncover` themes. Remove the line and the
  document is shown as before. Diptych's own Style and reading settings don't apply to slides. Scroll sync
  and find work slide by slide. Export as HTML gives a standalone deck; Export as PDF and Print give one slide
  per page. Everything works offline: emoji are the system's, and the web fonts of the `gaia` theme are not
  loaded.

New in 1.5:

- **Files sidebar.** The left sidebar has two tabs: Outline (the headings, as before) and Files, a tree of the
  folders and Markdown files around the open document. Click a file to open it, or to bring it forward if it's
  already open; folders expand as you go, and the tree updates as files change on disk. The
  current file is highlighted. It's a view of a folder, not a vault: nothing is written into the folder.
- **Choosing the folder.** The folder shown is the document's own folder, unless you pick another: File ▸ Open
  Folder… (⌥⌘O), the folder menu at the top of the tree (go up a level, or pick a recent folder), or Set as
  Root on a folder's right-click menu. Files you open from the tree, Quick Open or a link keep the same folder,
  and each window remembers its folder after a relaunch. Quick Open searches that folder too.
- View ▸ Show/Hide Sidebar (⌃⌘S, was Show/Hide Outline), plus View ▸ Outline (⌃⌘1) and View ▸ Files (⌃⌘2).
- **Check for Updates…** (1.5.1) in the Diptych menu says whether a newer release is out and links to it. It
  only checks when you choose it, and never downloads or installs anything.

New in 1.4:

- **Styles.** Settings ▸ Preview ▸ Style picks how the preview looks: GitHub, Academic or Book, or a `.css` file
  of your own in `~/Library/Application Support/Diptych/Styles/`. Your style can target `.markdown-body` and use
  the `--color-*` variables so it works in light, dark and sepia. Saved changes show at once, and export and
  print use the style. Dracula, Solarized and Nord samples are put in the folder on first run; the website has
  a [guide to writing your own](https://jasemk.github.io/diptych/custom-styles.html).
- **Remote content blocking.** Settings ▸ Load remote content: Always, Not in downloaded files (default) or
  Never. Blocked documents show a bar with **Load Remote Content** for that window.

New in 1.3 (see [CHANGELOG.md](CHANGELOG.md)):

- **Tabs.** Documents open as tabs in the front window, and the tab bar shows even with one tab. Switch tabs with ⇧⌘[ and ⇧⌘] (or ⌃Tab). Turn this off in Settings ("Open documents in tabs"); windows then follow the System Settings choice. Hiding the tab bar (View ▸ Hide Tab Bar) is remembered for new windows.
- **Quick Open** (File ▸ Quick Open…, ⇧⌘O): type part of a name to find a Markdown file in the current document's folder and its subfolders, or among Recent Documents, and press Return to open it. Matching ignores case and accents. Hidden folders, `.git`, `node_modules`, build folders and `~/Library` are skipped, and the search stops after 5,000 files or 30,000 entries.
- **Mirrored selection.** In Split view the cursor and selection are mirrored between the panes: select text in one (double-click a word in the preview, say) and the same text is selected in the other. With no selection, the caret is shown in both. The pane you are not working in shows it without taking focus.

New in 1.2:

- **Find in the preview.** In Preview mode, ⌘F opens a find bar above the page (⌘G / ⇧⌘G for next and previous, Match Case). In Split view, what you search for in the editor is highlighted in the preview too.
- **Tables:** in a table, Tab and Shift-Tab move between cells (re-tidying the table as they go; Tab in the last cell adds a row), and Return adds a row below. Return on an empty last row leaves the table.
- **Auto-pairing:** typing `(`, `[` or a backtick adds the closing character (not inside a word, a code span or a code block), and typing the closer moves over it. With text selected, `*`, `_`, a backtick, `~`, `=`, `(` or `[` wraps it. Turn this off in Settings ("Auto-pair brackets and wrap selections").
- The outline sidebar remembers its width for new windows.

New in 1.1:

- **Outline sidebar** of the document's headings. Collapse it with the sidebar button, ⌃⌘S or by dragging its edge closed, and drag the edge to resize it. Click a heading to jump both panes to it; the current section is highlighted as you scroll.
- **Status bar** (View ▸ Show/Hide Status Bar) with words, characters and reading time, plus the same counts for the selection.
- **Reloads automatically** when another program changes the open file, as long as you have no unsaved edits. Unsaved edits are never discarded.
- **Copy as Rich Text** (⌥⇧⌘C) puts the selection, or the whole document, on the clipboard as HTML and RTF.
- **Format menu**: Link (⌘K), Heading 1–6 and Paragraph (⌥⌘1–6, ⌥⌘0), Tidy Table (⌃⌘T). Paste a URL over a selection to make a link; paste or drop an image to save it beside the document.
- **Preview extras**: Mermaid diagrams, KaTeX maths, GitHub-style callouts (`> [!NOTE]`), YAML front matter shown as a table.
- **Reading settings** for the preview in Settings: font (System, Serif, Monospaced), text width and theme (Automatic, Light, Dark, Sepia).
- Tab and Shift-Tab indent and outdent a whole list item.

Not included: a Quick Look extension and a `diptych` command-line tool.

## Requirements

- macOS 15 Sequoia or later, on Apple silicon or Intel. Release builds (`make release`, `make dist`) are
  universal; `make app` builds for this Mac only.
- Swift 6 toolchain (Command Line Tools are enough; Xcode is not needed).
- Node 16+ only if you want to run the JavaScript tests, or to rebuild the vendored Marp bundle
  (`scripts/vendor-marp.sh`).

## Build, run, install

```sh
make build      # swift build
make test       # swift test, plus node --test Tests/js when JS tests exist
make app        # build/Diptych.app (debug, ad-hoc signed)
make release    # build/Diptych.app (release)
make run        # build the app and open Fixtures/showcase.md
make install    # release build into /Applications and register with LaunchServices
make icon       # regenerate App/AppIcon.icns from scripts/make-icon.swift
make dist       # release build zipped as build/Diptych.zip, for a GitHub release
make clean
```

`make install` runs `scripts/install.sh --system`. An existing app is updated in place, so this also works
from an account that isn't an administrator, as long as you own the app already there. To install into
`~/Applications` instead, run `scripts/install.sh` with no options. The app is signed ad hoc, so other Macs
will show a Gatekeeper warning on first open.

## Make Diptych the default for `.md` files

In Finder, select any `.md` file, choose File ▸ Get Info (⌘I), open "Open with", pick Diptych, and
click **Change All…**.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘N / ⌘O / ⌘S | New / Open / Save |
| ⇧⌘O | Quick Open… |
| ⌥⌘O | Open Folder… (show a folder in the Files sidebar) |
| ⇧⌘[ / ⇧⌘] | Previous / next tab |
| ⇧⌘E | Export as HTML… |
| ⌥⌘E | Export as PDF… |
| ⌘P | Print… |
| ⌘1 / ⌘2 / ⌘3 | Editor only / Split / Preview only |
| ⌘+ / ⌘− / ⌘0 | Bigger / Smaller / Actual size |
| ⌘B / ⌘I | Bold / Italic (wraps the selection in `**` / `*`) |
| ⌘K | Link |
| Return / ⇧Return | In a list: next item / new line inside the same item. Return on an empty item ends the list |
| ⌥⌘1 – ⌥⌘6 / ⌥⌘0 | Heading 1–6 / Paragraph |
| Tab / ⇧Tab in a table | Next / previous cell (Tab in the last cell adds a row) |
| ⌃⌘T | Tidy the table around the cursor |
| ⌥⇧⌘C | Copy as Rich Text |
| ⌃⌘S | Show / Hide Sidebar |
| ⌃⌘1 / ⌃⌘2 | Sidebar: Outline / Files |
| ⌘F | Find (in the editor, or in the page in Preview mode) |
| ⌘, | Settings |

Settings cover the default view mode for newly opened files, editor font size (11–24 pt),
scroll sync, spell checking, and the preview's font, width and theme. Each window remembers its own view mode.

## Project layout

```
App/                 Info.plist template and AppIcon.icns
Sources/DiptychCore/ Pure logic (text decoding, line index, highlighting, export template)
Sources/Diptych/     App shell, editor (AppKit), preview (WKWebView), export, scroll sync
Resources/preview/   HTML/CSS/JS renderer bundled into the app
Tests/               Swift Testing tests (DiptychCoreTests) and JS tests (js)
Fixtures/            Sample documents
scripts/             build-app.sh, install.sh, make-icon.swift, vendor-marp.sh (+ vendor-marp/)
PLAN.md              Design and development plan
```

Files are read as UTF-8 (a BOM is stripped), falling back to system detection and then Windows-1252.
They are saved as UTF-8 with the original line endings (LF, CRLF or CR) kept.

## Licence

Diptych is released under the [MIT licence](LICENSE). The libraries bundled in its preview (markdown-it and
its plugins, KaTeX, Mermaid, highlight.js, github-markdown-css, DOMPurify, and Marp with its dependencies)
have their own licences, listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Both files are copied
into the app when it is built.
