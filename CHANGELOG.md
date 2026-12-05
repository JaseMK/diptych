# Changelog

## Unreleased

### New

- **Marp slides** ([#4](https://github.com/JaseMK/diptych/issues/4)). A document whose front matter says
  `marp: true` is shown in the preview as a [Marp](https://marp.app) deck: stacked slides scaled to the pane,
  rendered by marp-core as Marp CLI and the VS Code extension render them, with Marp's directives, image
  syntax (backgrounds, split backgrounds, sizes) and its `default`, `gaia` and `uncover` themes. The switch is
  live: remove `marp: true`, or set it to `false`, and the document is shown as before. The editor doesn't
  change.
- Diptych's own Style, font, width and theme settings don't apply to slides; Marp's theme does.
- In Split view the preview follows the editor slide by slide, and the other way round. Find in the
  preview searches the slides. Remote content blocking applies to slides too, including background images.
- **Export as HTML** writes a standalone deck: Marp's CSS, the slides and Marp's small browser runtime, with
  no Diptych style. **Export as PDF** and **Print** give one slide per page, at the slide's size (960 × 540 pt
  for 16:9), with the theme's backgrounds and colours.

### Notes

- Slides work offline. Emoji are the system's own (not Twemoji images), maths is MathJax's SVG (KaTeX for
  decks with `math: katex`), and the web fonts of the `gaia` theme are not loaded, so that theme uses fallback
  fonts.
- Marp is about 3.7 MB, loaded only when a deck is opened. It is the one vendored file that is built rather
  than downloaded: `scripts/vendor-marp.sh` rebuilds it from pinned packages (see
  `Resources/preview/VENDOR.md`).
- Not included: presenter view and speaker notes, custom theme CSS files, navigation in the exported HTML,
  and PPTX or image export. In the exported HTML of a `math: katex` deck, maths has no KaTeX fonts; MathJax
  (the default) needs none.

## 1.5.1 (2026-12-02)

- **Check for Updates…** in the Diptych menu asks GitHub whether a newer version has been released. If there
  is one, it offers a link to its release page, where you can download it. Diptych only checks when you choose
  the menu item, never on its own, and it doesn't download or install anything.

## 1.5.0 (2026-12-01)

### New

- **Files sidebar.** The left sidebar has two tabs: **Outline** (the headings, as before) and **Files**, a tree of
  the folders and Markdown files around the open document. Click a file, or press Return on it, to open it; a
  file that's already open is brought forward. Folders expand as you go, the current file is highlighted, and
  the tree updates when files are added, renamed or deleted on disk. It's a view of a folder, not a vault:
  nothing is written into the folder.
- **Choosing the folder.** The tree shows the document's own folder, or one you pick: **File ▸ Open Folder…**
  (⌥⌘O), the folder menu at the top of the tree (go up a level, or choose a recent folder), or **Set as Root**
  on a folder's right-click menu. Files you open from the tree, Quick Open or a link in the preview keep the same
  folder, and each window remembers its folder after a relaunch. With no window open, Open Folder… starts a new
  document showing that folder.
- **Quick Open searches the sidebar's folder** rather than only the document's own folder.
- The right-click menu also has **Reveal in Finder** and **Copy Path**.
- A renamed or moved folder is followed when the open file moved with it. A folder that's deleted, or on a
  disk that's ejected, shows "Can't show this folder" until it comes back.

### Changed

- **View ▸ Show/Hide Sidebar** (⌃⌘S) replaces Show/Hide Outline. **View ▸ Outline** (⌃⌘1) and **View ▸ Files**
  (⌃⌘2) switch the sidebar's tab and show it.

### Known limits

- Only folders and Markdown files are listed. A folder shows at most 2,000 items, with a note saying how many
  more there are.

## 1.4.2 (2026-12-01)

- **Fixed: a long paste could leave the cursor off screen.** After pasting text or an image, or dropping a
  file, the editor scrolls to the cursor.

## 1.4.1 (2026-12-01)

- **Fixed: pasting into the editor inserted nothing.** Edit ▸ Paste and ⌘V paste text again, including text
  cut or copied in the editor itself and text copied from web pages. A paste is now one undo step, and the
  Paste items are only enabled when there is text or an image to paste. Thanks to Enrico Daga
  ([#3](https://github.com/JaseMK/diptych/pull/3)).

## 1.4.0 (2026-11-30)

### New

- **Styles for the preview.** Settings ▸ Preview has a new **Style** picker: GitHub (the look so far),
  **Academic** (a LaTeX-like paper with numbered sections) and **Book** (a book serif with centred headings and
  indented paragraphs). Styles work with every colour choice.
- **Your own styles.** Put a `.css` file in `~/Library/Application Support/Diptych/Styles/` ("Open Styles
  Folder…" in the Style picker) and it appears in the picker. Saving the file updates open documents straight
  away. Fonts and images beside the CSS file load through relative `url()`s.
- **Sample styles to start from.** Dracula, Solarized and Nord are copied into the Styles folder the first
  time Diptych 1.4 runs, each with a light and a dark version. Diptych never overwrites a file there, and a
  sample you delete stays deleted. The website has a guide to writing your own:
  <https://jasemk.github.io/diptych/custom-styles.html>.
- Exported HTML, PDF and printing use the chosen style. Font, width and colours still apply to the screen only.
- **Remote images can be blocked.** A new setting, **Load remote content**, has three choices: Always, Not in
  downloaded files (the default) or Never. A file counts as downloaded when macOS has marked it as coming from
  the internet (browsers, Mail, Messages and AirDrop do this). Blocked images show their description in a
  dashed box, and a bar above the preview offers **Load Remote Content** for that window (also in the View
  menu). This stops a downloaded document from telling a server when it was opened.

### Changed

- The preview's "Theme" setting is now called **Colours**.
- The Font setting has a new default, **Style default**, which uses the chosen style's font.

### Known limits

- Fonts that sit beside a user style are not embedded in exported HTML.
- A user style that loads fonts from the web gets them only in windows where remote content is allowed.

## 1.3.2 (2026-11-30)

- **Help ▸ Diptych Help** (⌘?) now opens the Diptych website instead of saying that no help is available.
- The Help menu also has **Keyboard Shortcuts**, which opens the list of shortcuts on the website, and
  **Report a Problem…**, which opens the project's issue tracker on GitHub.

## 1.3.1 (2026-11-30)

- Diptych is now released under the MIT licence. The licence, and the licences of the libraries bundled in
  the preview, are included in the app.
- **About Diptych** shows the copyright and licence, credits for the bundled libraries, and a link to the
  project on GitHub.
- **Help ▸ Acknowledgements** opens the bundled libraries' licences as a read-only document, and
  **Help ▸ Diptych on GitHub** opens the project page.

## 1.3.0 (2026-11-26)

### New

- **Runs on Intel Macs.** The download is now a universal app, so it runs natively on Apple silicon and
  on Intel Macs that have macOS 15 Sequoia or later.
- **Tabs.** Documents open as tabs in the front window, using the standard macOS window tabs, and the tab
  bar shows even with one tab. ⇧⌘[ and ⇧⌘] switch tabs, as do ⌃Tab and ⌃⇧Tab. A new setting, "Open
  documents in tabs", is on by default; with it off, windows follow the System Settings choice. Hiding the
  tab bar is remembered for new windows. Separate windows stay separate when the app reopens them at launch.
- **Quick Open** (File ▸ Quick Open…, ⇧⌘O). Type part of a name to find a Markdown file in the current
  document's folder and its subfolders, or among Recent Documents. Matching ignores case and accents, and
  matched letters are highlighted. Return opens the top match, or the one you moved to with the arrow keys.
- **Mirrored selection.** In Split view, selecting text in one pane selects the same text in the other, and
  with no selection the caret is shown in both. The other pane shows it without taking focus.

### Fixed

- The editor/preview split remembers only the position you drag the divider to. Before, resizes made by
  the window, such as File ▸ Revert To ▸ Browse All Versions, could save a lopsided split, so later windows
  opened with the editor at about 65%.

### Known limits

- The mirrored selection doesn't scroll either pane, so with Sync Scrolling off it can be out of view.
- Quick Open searches at most 5,000 Markdown files and 30,000 entries, 8 folders deep.
- The app is signed ad hoc and not notarised, so macOS asks you to approve it the first time you open it.

## 1.2.0 (2026-11-25)

### New

- **Find in the preview.** In Preview mode, ⌘F opens a find bar above the page, with ⌘G and ⇧⌘G for
  the next and previous match, ⌘E to search for the selection, and a Match Case option. In Split view,
  what you search for in the editor is also highlighted in the preview.
- **Move around tables with Tab.** Tab and Shift-Tab move between cells and re-tidy the table as you go.
  Tab in the last cell adds a row, Return adds a row below, and Return on an empty last row leaves the table.
- **Auto-pairing.** Typing `(`, `[` or a backtick adds the closing character, and typing the closer moves
  over it. Backspace between a pair deletes both. With text selected, typing `*`, `_`, a backtick, `~`, `=`,
  `(` or `[` wraps the selection. Turn this off in Settings ("Auto-pair brackets and wrap selections").
- The outline sidebar remembers its width for new windows.

### Known limits

- In Split view the preview's highlights don't follow the editor's Ignore Case or search options, and can
  lag the find bar by up to 0.2 seconds.
- The app is signed ad hoc and not notarised, so macOS asks you to approve it the first time you open it.

## 1.1.4 (2026-11-19)

- Warns when a file contains damaged UTF-8 instead of opening it silently with replacement characters.

## 1.1.3 (2026-11-18)

- Shift-Return makes a line break inside a list item instead of starting a new item.

## 1.1.2 (2026-11-18)

- Return on an empty list item leaves a blank line, and an empty nested item moves out a level.

## 1.1.1 (2026-11-18)

- The outline is a native collapsible sidebar, plus fixes from testing in the app.

## 1.1.0 (2026-11-18)

- Outline sidebar, status bar with word and character counts, and automatic reload when another app
  changes the file.
- Copy as Rich Text, and a Format menu for links, headings and tidying tables.
- Mermaid diagrams, KaTeX maths, callouts and front matter in the preview.
- Reading settings for the preview: font, text width and theme.

## 1.0.0 (2026-11-18)

- First release: one window per Markdown file, with an editor and a live preview side by side, scroll
  sync, GitHub-flavoured rendering, export to HTML and PDF, and light and dark mode.
