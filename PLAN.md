# Diptych — Development Plan

A small, native macOS app for reading and lightly editing single Markdown files.
Raw Markdown on the left, rendered preview on the right. No vaults, no workspaces:
double-click a `.md` file and it opens.

---

## 1. Goals and scope

### Version 1 includes
| Area | What it does |
|---|---|
| **Open single files** | Double-click any `.md` / `.markdown` file in Finder, use File ▸ Open, or drag a file onto the Dock icon. One window per file. |
| **Two-pane editing** | Plain-text editor on the left, live-rendered preview on the right, with a draggable divider. |
| **Document handling** | Save, Save As, autosave, Revert, Recent Documents, the unsaved-changes dot, and the title-bar proxy icon. All of these come from the macOS document system. |
| **View modes** | Editor only (⌘1), Split (⌘2), Preview only (⌘3). Shown as a segmented control in the toolbar and in the View menu. |
| **Scroll sync** | The preview follows the editor and the editor follows the preview. It can be turned off under View ▸ Sync Scrolling. |
| **Syntax colouring** | Markdown syntax is coloured in the editor, and fenced code blocks are syntax-highlighted in the preview. |
| **Export** | File ▸ Export as HTML… (a standalone file with styles inlined), File ▸ Export as PDF… (paginated), and File ▸ Print… (⌘P). |
| **GitHub-flavoured rendering** | Tables, task lists, strikethrough, footnotes, autolinks, heading anchors, inline HTML (sanitised), and relative images next to the file. |
| **Light and dark mode** | The app follows the system appearance, in both panes. |
| **Settings (⌘,)** | Default view mode when opening a file, editor font size, sync scrolling on/off, and spell-check on/off. |

### Out of scope for version 1 (candidates for version 2)
Tabs, a file-browser sidebar, Mermaid diagrams, KaTeX maths, WYSIWYG editing, outline/TOC
sidebar, custom preview themes, iCloud, a universal (Intel) build, notarised distribution.

### Platform and constraints
- **Target:** macOS 15 Sequoia or later, Apple Silicon (arm64) only.
- **Toolchain:** Command Line Tools only. Full Xcode is not installed, so the build uses Swift Package Manager plus a
  bundling script, not an `.xcodeproj`.
- **Signing:** ad-hoc (`codesign -s -`). This is fine for personal use. If the app is shared, other Macs will
  show a Gatekeeper warning on first open.
- **No runtime network access is needed.** All rendering libraries are bundled into the app.

### Toolchain check (done 2026-11-18)
A throwaway spike confirmed on this Mac (Swift 6.4, macOS 27 SDK, arm64):
- `swift build -c release` builds a SwiftUI `DocumentGroup` app that uses WebKit.
- `swift test` runs Swift Testing (`import Testing`) tests.
- A hand-assembled `.app` bundle with an `Info.plist` and an ad-hoc signature launches and opens a file.
- The linker prints two harmless warnings about missing `CommandLineTools/Developer/...` search paths.
  These can be ignored.

---

## 2. Architecture

### Overview
```
┌──────────────────────────── Document window ────────────────────────────┐
│ Toolbar: [Editor | Split | Preview]                                      │
│ ┌──────────── EditorPane ────────────┐┃┌─────────── PreviewPane ───────┐ │
│ │ NSTextView (AppKit)                │┃│ WKWebView                     │ │
│ │  • SyntaxStyler colours text       │┃│  • index.html + preview.js    │ │
│ │  • reports top visible line ───────┼╂┼─▶ Diptych.scrollToLine()      │ │
│ │  ◀─ scroll(to:) ───────────────────┼╂┼── postMessage {type:"scroll"} │ │
│ └────────────────────────────────────┘┃└───────────────────────────────┘ │
│                         NSSplitView (collapsible)                       │
└─────────────────────────────────────────────────────────────────────────┘
        ▲ text binding                             ▲ render(markdown)
        │                                          │ (debounced 120 ms)
   MarkdownDocument (FileDocument) ── WindowModel (owns EditorController,
                                       PreviewController, PaneSync)
```

### Key decisions
1. **SwiftUI `DocumentGroup` with a `FileDocument`.** This provides open/save/autosave/recents/versions and
   Finder integration with no extra code.
2. **The editor is AppKit `NSTextView`**, wrapped in `NSViewRepresentable`. SwiftUI's `TextEditor` can't do
   syntax colouring or report its scroll position. `NSTextView` also gives undo, the Find bar
   (⌘F), spell-check and standard text shortcuts for free.
3. **The preview is a `WKWebView`** running bundled JavaScript (`markdown-it` plus plugins, `highlight.js`,
   `DOMPurify`). markdown-it records source line ranges on every block, which is what scroll sync needs.
4. **A custom URL scheme `diptych://`** serves bundled assets and files relative to the open document. Plain
   `loadHTMLString` can't reliably load local images.
   - `diptych://app/<path>` serves files from `Diptych.app/Contents/Resources/preview/`.
   - `diptych://doc/<relative path>` serves files relative to the document's folder, for images.
   - `diptych://file/<absolute path>` serves absolute local paths that appear in image tags.
5. **A per-window `WindowModel`** owns long-lived controllers. The `WKWebView` and `NSTextView` are created once
   per window and survive view-mode changes, so export and scroll sync work even when a pane is hidden.
6. **A pure-AppKit split (`NSSplitViewController`)** hosts both panes. This gives reliable pane collapse,
   animation and divider persistence. SwiftUI's `HSplitView` would destroy collapsed children.
7. **Testable logic lives in `DiptychCore`**, a library with no AppKit/WebKit imports: tokenising, line maths,
   URL mapping, export template and text decoding. Swift Testing tests run against it.

### Repository layout and file ownership
Each path has exactly one owner, so parallel agents never edit the same file.
`L` = lead (Phase 0/2), `A`–`D` = Phase 1 workstreams.

```
MD-Reader/
├── Package.swift                          L  (frozen after Phase 0)
├── Makefile                               D
├── README.md                              D
├── PLAN.md                                L
├── App/
│   ├── Info.plist                         D  (template; version substituted at build)
│   └── AppIcon.icns                       D  (generated, committed)
├── Sources/
│   ├── DiptychCore/                       (no AppKit / WebKit / SwiftUI imports)
│   │   ├── Contracts.swift                L  (frozen after Phase 0)
│   │   ├── LineIndex.swift                B
│   │   ├── TextDecoding.swift             D
│   │   ├── Highlighting/                  B
│   │   ├── Export/                        C
│   │   └── Preview/                       C  (scheme URL ↔ file URL mapping)
│   └── Diptych/
│       ├── App/                           D  (DiptychApp, MarkdownDocument, ContentView,
│       │                                     WindowModel, SplitContainer, Commands,
│       │                                     Settings, Preferences)
│       ├── Editor/                        B
│       ├── Preview/                       C
│       ├── Export/                        C
│       └── Sync/PaneSync.swift            L  (stub in Phase 0, implemented in Phase 2)
├── Resources/preview/                     A  (stub in Phase 0, replaced by A)
│   ├── index.html, preview.js, preview.css, print.css
│   ├── vendor/…                           A
│   └── VENDOR.md                          A  (versions, sources, SHA-256s)
├── Tests/
│   ├── DiptychCoreTests/                  B, C, D each own their own test files
│   └── js/                                A  (node:test)
├── Fixtures/                              L  (shared test documents)
└── scripts/                               D  (build-app.sh, install.sh, make-icon.swift)
```

---

## 3. Contracts (frozen in Phase 0)

All workstreams code against these. A change needs the lead's sign-off, recorded here.

### 3.1 Swift types (`Sources/DiptychCore/Contracts.swift`)
```swift
public enum ViewMode: String, CaseIterable, Codable, Sendable {
    case editor, split, preview
}

/// A position in the source text. `line` is 0-based and fractional:
/// 12.5 means "halfway through line 12".
public struct SourcePosition: Equatable, Codable, Sendable {
    public var line: Double
    public init(line: Double)
}

@MainActor public protocol EditorScrolling: AnyObject {
    /// Scroll so `position` sits at the top of the visible area. Must not echo a scroll event back.
    func scroll(to position: SourcePosition)
}

@MainActor public protocol PreviewScrolling: AnyObject {
    func scroll(to position: SourcePosition)
}

@MainActor public protocol PaneSyncing: AnyObject {
    func editorDidScroll(to position: SourcePosition)   // user-driven scrolls only
    func previewDidScroll(to position: SourcePosition)  // user-driven scrolls only
    func previewDidRender()                             // re-align after each render
}

public enum PreviewMessage: Equatable, Sendable {       // decoded from JS postMessage
    case ready
    case rendered
    case scroll(SourcePosition)
}
```

### 3.2 JavaScript API (`window.Diptych`, in `preview.js`)
| Call (Swift → JS, via `evaluateJavaScript`) | Behaviour |
|---|---|
| `Diptych.render(markdown: string)` | Render into `#content`. Keep scroll position stable. Post `rendered` when done. |
| `Diptych.scrollToLine(line: number)` | Scroll instantly so fractional source `line` is at the top of the viewport. Must **not** post a `scroll` message for the scroll it causes. |
| `Diptych.renderForExport(markdown: string) → string` | Return sanitised, highlighted HTML for the body, with **original** (un-rewritten) URLs and no `data-line-*` attributes. |
| `Diptych.find(query: string, {caseSensitive?, highlightOnly?}) → {index, count, capped}` | Highlight every match of `query` in the rendered text (CSS Custom Highlight API: `dt-find` for all matches, `dt-find-current` for the current one; nothing is added to the DOM). Case-insensitive unless `caseSensitive`. Matches may span inline elements but not blocks. The first match from the previous current match (or the viewport top) becomes current and is scrolled into view; `highlightOnly` highlights without a current match or scrolling (Split-view mirror). `index` is the 0-based current match, -1 for none; `capped` is true at 10 000 matches. A later `render` re-runs the search and posts `find-status` (below). |
| `Diptych.findStep(direction: number) → {index, count, capped}` | Move to the next (`> 0`) or previous match, wrapping; scrolls it into view (opening a closed `<details>` that holds it). |
| `Diptych.clearFind()` | Remove all find highlights and forget the search. |
| `Diptych.selectedText() → string` | The page's text selection (for ⌘E, Use Selection for Find). |

| Message (JS → Swift, `window.webkit.messageHandlers.diptych.postMessage`) | When |
|---|---|
| `{type: "ready"}` | Once the page and libraries have loaded. Swift queues `render` calls until this arrives. |
| `{type: "rendered"}` | After each `render`. |
| `{type: "scroll", line: number}` | On user scroll, throttled to one per animation frame. `line` is the fractional source line at the top of the viewport. |
| `{type: "find-status", index, count, capped}` | After a `render` or a late Mermaid diagram changed the text under an active search. Not part of `PreviewMessage`; `PreviewController` handles it directly. |

### 3.3 Rendered HTML conventions
- Every block element produced from a markdown-it token with a `map` gets
  `data-line-start="<0-based>"` and `data-line-end="<exclusive>"` attributes.
- The body is wrapped in `<article id="content" class="markdown-body">`.
- Relative `src`/`href` values on images are rewritten to `diptych://doc/…`. Absolute paths and `file://`
  values are rewritten to `diptych://file/…`. `http(s)` values are left alone.
- A `<base href="diptych://doc/">` is set so other relative resources resolve the same way.

### 3.4 Link and navigation policy (Preview host)
- `http`, `https` and `mailto` links open in the user's default app (`NSWorkspace.open`). The web view never navigates away.
- `#anchor` links scroll within the preview.
- A link to another local `.md` file opens it in Diptych as a new document window.
- All other navigations are cancelled.

### 3.5 Controller surfaces (set in Phase 0 stubs)
The Phase 0 stubs in `Sources/Diptych/{Editor,Preview,Export,Sync}` define the API that `WindowModel` (D)
calls. B and C replace the stubs but **must keep these members with the same signatures** (adding more is
fine). `SplitContainer` hosts `editor.view` / `preview.view` directly, so no SwiftUI representables are
needed for the panes.

| Type (owner) | Members WindowModel relies on |
|---|---|
| `EditorController` (B) | `weak var sync: PaneSyncing?` · `var onTextChange: ((String) -> Void)?` · `let view: NSScrollView` · `var text: String` · `func setText(_:)` · `func setFontSize(_: CGFloat)` · `func setSpellChecking(_: Bool)` · `func currentTopPosition() -> SourcePosition` · `func scroll(to:)` · `func focus()` |
| `PreviewController` (C) | `weak var sync: PaneSyncing?` · `let webView: WKWebView` · `var view: NSView` · `func setDocumentURL(_: URL?)` (document **file** URL; C derives the folder) · `func render(_:)` (debounced) · `func renderNow(_:)` · `func setZoom(_: CGFloat)` · `func scroll(to:)` · `func exportBodyHTML(for:) async throws -> String` |
| `Exporter` (C) | `static func exportHTML(markdown:preview:documentURL:window:)` · `static func exportPDF(preview:documentURL:window:)` · `static func print(preview:window:)` |
| `PaneSync` (L) | `weak var editor` · `weak var preview` · `var editorTopPosition: () -> SourcePosition` · `var isEnabled: Bool` · `func alignPreviewToEditor()` |

Build note: never run `swift build` and `swift test` concurrently in the same folder; it causes spurious
"plugin for module 'TestingMacros' not found" errors.

---

## 4. Phases

```
Phase 0  Scaffold & contracts       (lead, sequential)        ── size: S
Phase 1  Four parallel workstreams  A · B · C · D             ── size: M each
Phase 2  Integrate + scroll sync    (lead, sequential)        ── size: M
Phase 3  QA, performance, review    (2 parallel agents + lead) ── size: S–M
Phase 4  Fix-ups, install, hand-over (lead)                   ── size: S
```

Phase 1 workstreams run as subagents in separate **git worktrees**. Each builds and tests in its
own `.build` folder, because two concurrent `swift build`s in one folder lock each other. The git
repository is local only, with no remote and nothing pushed.

---

### Phase 0 — Scaffold and contracts (lead)
1. `git init` in `MD-Reader`. Add `.gitignore` (`.build/`, `build/`, `.DS_Store`, `*.xcodeproj`,
   `.swiftpm/`).
2. Write `Package.swift`: tools 6.0, Swift 6 language mode, `.macOS(.v15)`. Targets:
   `DiptychCore` (library), `Diptych` (executable, depends on Core), `DiptychCoreTests`.
3. Write `Contracts.swift` exactly as in §3.1.
4. Add compiling stubs so the app launches end to end:
   - `MarkdownDocument` (UTF-8 read/write), `DiptychApp` with `DocumentGroup`, and a `ContentView` with a
     plain `TextEditor` and a bare `WKWebView`.
   - A `PaneSync` stub that conforms to `PaneSyncing` and does nothing.
   - Stub `Resources/preview/index.html` + `preview.js` that implement the §3.2 API naïvely: `render`
     sets `<pre>` text, `scrollToLine` does nothing, and `ready`/`rendered` are posted.
5. Write a minimal `scripts/build-app.sh` (D will harden it): `swift build`, assemble `build/Diptych.app`,
   copy resources, copy a minimal `Info.plist`, ad-hoc sign.
6. Add `Fixtures/`:
   - `showcase.md`: every supported syntax element, a relative image, internal anchors, a link to
     `other.md`, a 2,000-line code block section, and inline HTML including a `<script>` that must be stripped.
   - `other.md`, `images/diptych-test.png`, `latin1.md` (ISO-8859-1 bytes), `crlf.md` (CRLF line endings).
   - `scripts/gen-large-fixture.sh`, which writes `Fixtures/large.md` (~20,000 lines, ~1 MB, gitignored).
7. **Exit check:** `swift build` and `swift test` pass. `scripts/build-app.sh` produces an app that opens
   `Fixtures/showcase.md` and shows text in both panes. Commit as `Phase 0: scaffold and contracts`.

---

### Phase 1 — Parallel workstreams

Every brief below is self-contained. Each agent must:
- Edit **only** the paths it owns (§2 layout table). If it needs a change elsewhere, it describes the change
  in its final report rather than making it.
- Not change `Package.swift` or `Contracts.swift`.
- Finish with `swift build`, `swift test` (and `node --test Tests/js` for A) passing in its worktree,
  then commit to its branch with a clear message.
- Report: what was built, deviations from contract (should be none), known issues, and how it was verified.

The lead checks each branch with `git diff --name-only main...<branch>` to confirm it stayed within its
owned paths before merging.

---

#### Workstream A — Preview renderer (HTML/CSS/JS)
**Owns:** `Resources/preview/**`, `Tests/js/**`
**Goal:** Turn a Markdown string into polished, safe, GitHub-style HTML inside the web view, with
source-line mapping and scroll functions per §3.2–3.3.

Tasks:
1. **Vendor libraries** as pinned, minified browser builds into `Resources/preview/vendor/`. Download them from
   `cdn.jsdelivr.net/npm/<pkg>@<exact version>/…` or cdnjs, and record each file's version, URL and
   SHA-256 in `VENDOR.md`. Starting pins (use them if they exist, and note it if you pick another):
   - `markdown-it@14.1.0` (`dist/markdown-it.min.js`)
   - `markdown-it-footnote@4.0.0`
   - `markdown-it-task-lists@2.1.1`
   - `markdown-it-anchor@9.2.0` (UMD build)
   - `dompurify@3.1.6` (`dist/purify.min.js`)
   - `highlight.js@11.9.0`: the "common languages" browser build, plus `github` and `github-dark` themes
   - `github-markdown-css@5.5.1` (`github-markdown.css`, which switches light/dark automatically)
2. **`index.html`:** load everything via `diptych://app/…`. Add the `<base>` tag and an
   `<article id="content" class="markdown-body">`. Set a strict CSP: `default-src diptych: https: data:;`
   `script-src diptych://app;` `style-src diptych://app 'unsafe-inline';`. The CSP plus DOMPurify mean
   scripts in documents never run.
3. **`preview.js`:**
   - markdown-it set up with `html: true, linkify: true, typographer: false`, the plugins above, and
     highlight.js for fenced code (auto-detect only when no language is given).
   - Add a core rule that sets `data-line-start`/`data-line-end` from `token.map` on block-open tokens:
     paragraphs, headings, lists, list items, blockquotes, tables, table rows, fences, code blocks and hr.
   - Sanitise with DOMPurify, keeping `data-line-*`, `id`, `class`, task-list checkboxes (disabled) and
     `<details>/<summary>`.
   - Rewrite URLs per §3.3.
   - `render` swaps `#content` contents in a single assignment and keeps the current scroll position.
   - `scrollToLine(line)`: find the last block whose `start ≤ line`. Interpolate between that block's top
     and the next block's top using `(line − start)/(end − start)`. Set `scrollTop` instantly. Set a
     `programmatic` flag that suppresses the next `scroll` event.
   - Scroll reporting: the inverse mapping. Throttle with `requestAnimationFrame`, post
     `{type:"scroll", line}`, and skip programmatic scrolls.
   - `renderForExport` per §3.2.
   - Post `ready` after setup and `rendered` after each render.
   - Wrap every entry point in try/catch, so a bad document shows an inline error block and never a blank pane.
4. **`preview.css`:** comfortable reading layout with a max width of about 860 px, centred, with padding.
   Use system fonts. Code blocks follow light/dark mode via `prefers-color-scheme`, switching between the
   two highlight.js themes. Images fit the width. Tables scroll sideways when wide.
5. **`print.css`** (for `@media print`): page margins, avoid breaking inside code blocks/tables/images, link
   URLs not printed, and always the light theme.
6. **Tests (`Tests/js/*.test.js`, Node 16's built-in `node:test`):** load the vendored UMD files with
   `vm`, then assert:
   - Line attributes on headings, paragraphs, lists, fences and tables.
   - Task lists, footnotes, tables and strikethrough render.
   - URL rewriting rules.
   - `renderForExport` keeps original URLs and drops `data-line-*`.

   DOM-dependent behaviour (DOMPurify, scrolling) is checked in Phase 3 in the real app.

**Done when:** `node --test Tests/js` passes, and opening `index.html` through the Phase 0 stub host renders
`Fixtures/showcase.md` correctly in light and dark mode.

---

#### Workstream B — Editor pane (AppKit)
**Owns:** `Sources/Diptych/Editor/**`, `Sources/DiptychCore/Highlighting/**`,
`Sources/DiptychCore/LineIndex.swift`, `Tests/DiptychCoreTests/{LineIndex,Highlighting}*Tests.swift`
**Goal:** A fast, pleasant Markdown editor with syntax colouring, which reports and accepts scroll positions
per §3.1.

Tasks:
1. **`LineIndex` (Core):** built from a `String`. It maps UTF-16 offset ↔ 0-based line, and
   line → UTF-16 range. It handles `\n`, `\r\n` and `\r`, and rebuilds in O(n). Tests cover empty text,
   a trailing newline, CRLF and emoji/combining characters.
2. **`MarkdownTokenizer` (Core):** a pure function `tokens(in: String) -> [HighlightToken]`, where a token is a
   kind plus an NSRange. It is line-based with fenced-code and front-matter state. Kinds:
   - heading(level) and setext underline
   - emphasis, strong, strikethrough
   - inline code, fence delimiter, fence body
   - link text, link URL, image, autolink
   - blockquote marker, list marker (bullet/number/task box), horizontal rule
   - HTML tag, YAML front matter

   Tests cover each kind, nested emphasis, unclosed fences, and `*` inside code (not emphasis).
3. **`EditorTextView` (an NSTextView subclass) and `EditorController`:**
   - Monospaced system font with size from preferences. Comfortable line height (`lineHeightMultiple`
     about 1.25) and text insets.
   - Wraps to the width of the pane, with no horizontal scroll.
   - `allowsUndo`, `usesFindBar`, `isIncrementalSearchingEnabled`.
   - Turn off smart quotes, smart dashes and text replacement, because they corrupt Markdown.
     Continuous spell-check follows the setting.
   - Tab inserts 4 spaces. Return continues a list or blockquote marker, and Return on an empty list item
     ends the list.
   - ⌘B / ⌘I wrap the selection in `**` / `*`, and toggle off if already wrapped.
4. **`SyntaxStyler`:** applies `MarkdownTokenizer` output as temporary attributes, without touching the
   stored text, using dynamic `NSColor`s that adapt to light/dark.
   - Headings are bold and slightly larger.
   - Markup characters (`#`, `*`, `` ` ``, `>`) are dimmed.
   - Code uses a subtle background colour.
   - Re-style the whole document on edit when it is under 200 KB, otherwise only the visible range plus a
     margin, debounced 50 ms.
5. **`EditorView` (NSViewRepresentable):**
   - Hosts the controller's scroll view.
   - Pushes edits into the `Binding<String>`.
   - In `updateNSView`, replaces the text only if it differs and the change didn't come from the editor
     itself, so the cursor, selection and undo history are kept.
6. **Scroll integration:**
   - `EditorController` conforms to `EditorScrolling`.
   - It observes the clip view's bounds changes to compute the fractional top line, using the layout
     manager or text layout plus `LineIndex`.
   - It calls `PaneSyncing.editorDidScroll` only for user-initiated scrolls (a programmatic-scroll flag
     guards this).

**Done when:** tests pass, and in the Phase 0 shell (temporarily swapped in locally, not committed outside
owned paths) `showcase.md` edits smoothly with correct colours in both appearances. `large.md` typing stays
responsive (no visible lag).

> Undo caveat to verify: typing must register undo on the **window's** undo manager, so the document
> gets its unsaved dot. One ⌘Z must undo one typing chunk, once. If SwiftUI's document binding also
> registers undo (double undo), report it. The lead fixes it in Phase 2.

---

#### Workstream C — Preview host and export (Swift/WebKit)
**Owns:** `Sources/Diptych/Preview/**`, `Sources/Diptych/Export/**`,
`Sources/DiptychCore/Export/**`, `Sources/DiptychCore/Preview/**`,
`Tests/DiptychCoreTests/{Export,SchemeURL}*Tests.swift`
**Goal:** Host the renderer safely, feed it text, bridge messages, and implement HTML/PDF export and printing.

Tasks:
1. **`SchemeURL` (Core):** pure mapping functions.
   - `diptych://app/<p>` → a URL inside the resources folder. Reject `..` escapes.
   - `diptych://doc/<p>` → a URL relative to the document directory, percent-decoded. `nil` if the document
     is untitled.
   - `diptych://file/<abs>` → an absolute file URL.
   - MIME type from the file extension.

   Tests cover each case, spaces/Unicode in paths, and escape attempts.
2. **`DiptychSchemeHandler` (WKURLSchemeHandler):** serves the above. 404 when missing. Never serves
   directories.
3. **`PreviewController`:** owns one `WKWebView`.
   - Configuration:
     - The scheme handler is registered for `diptych`.
     - JavaScript is allowed only for the app's own `preview.js`; the CSP from workstream A blocks scripts in documents.
     - `developerExtrasEnabled` in debug builds only.
     - The background is transparent until the first render, so the pane never flashes white in dark mode.
   - Loads `diptych://app/index.html`. Queues `render` until `ready` arrives.
   - Debounces renders (120 ms after the last keystroke, immediately on first load).
   - Passes the Markdown as a JSON-encoded string literal (no string-interpolation injection).
   - Decodes messages into `PreviewMessage` and forwards them to `PaneSyncing`.
   - Conforms to `PreviewScrolling` by calling `Diptych.scrollToLine`.
   - Implements the navigation policy from §3.4.
   - Updates the document base directory when the document is saved to a new location.
4. **`PreviewView` (NSViewRepresentable):** hosts the controller's web view.
5. **`ExportDocument` (Core):** builds a standalone HTML page from body HTML, title, and the CSS strings
   (markdown CSS, both highlight themes behind `prefers-color-scheme`, print CSS), with UTF-8 meta and a
   viewport meta. Tests check the structure and that `</style>` in content can't break out.
6. **`Exporter`:**
   - *Export as HTML…*: `NSSavePanel` (default name `<doc>.html`, next to the document). Calls
     `Diptych.renderForExport`, wraps the result with `ExportDocument`, and writes it atomically.
     Relative image paths keep working when the file is saved beside the `.md`.
   - *Export as PDF…*: `NSSavePanel` (`<doc>.pdf`). `webView.printOperation(with:)` with
     `jobDisposition = .save` and the save URL, A4/Letter from the system locale, 18 mm margins, and no panel.
   - *Print…*: the same print operation with the standard print panel.
   - Export and print work even when the preview pane is collapsed (the web view still exists,
     just hidden).

**Done when:** tests pass. In the Phase 0 shell (with the stub or A's renderer if merged locally), images in
`Fixtures/images` load, external links open in the browser, a link to `other.md` opens a new window,
`<script>` in `showcase.md` doesn't run, and HTML/PDF exports open correctly in Safari/Preview.

---

#### Workstream D — App shell, settings, packaging and icon
**Owns:** `Sources/Diptych/App/**`, `Sources/DiptychCore/TextDecoding.swift`, `App/**`, `scripts/**`,
`Makefile`, `README.md`, `Tests/DiptychCoreTests/TextDecoding*Tests.swift`
**Goal:** Everything that makes Diptych feel like a proper Mac app.

Tasks:
1. **`TextDecoding` (Core):** decode `Data` as UTF-8 (strip a BOM), falling back to
   `NSString` encoding detection and then Windows-1252. Record which encoding was used and the line-ending
   style. Saving writes UTF-8 and keeps the original line endings. Tests cover UTF-8, a BOM, Latin-1, CRLF
   round-trip and an empty file.
2. **`MarkdownDocument` (FileDocument):**
   - Readable types: `net.daringfireball.markdown` plus `public.plain-text`. Writable: markdown.
   - New documents start empty.
3. **`WindowModel` (`@MainActor ObservableObject`, one per window):** creates and owns the
   `EditorController` (B), the `PreviewController` (C) and the `PaneSync` (L). Holds the view mode.
   Code against the contracts. While B and C are in progress, use their Phase 0 stubs.
4. **`SplitContainer`:** an `NSSplitViewController` representable with two panes.
   - Collapses and expands with animation according to `ViewMode`.
   - Divider position autosaved, with a minimum pane width of 240 pt.
   - Remembers the mode per window via `@SceneStorage`. New windows use the default from Settings.
5. **Toolbar:** a segmented `Picker` for the view mode (SF Symbols: `text.alignleft`,
   `rectangle.split.2x1`, `doc.richtext`). The window title, proxy icon and edited dot are left to the system.
6. **Commands:**
   - View menu: Editor Only ⌘1, Split ⌘2, Preview Only ⌘3, Sync Scrolling (toggle), Bigger ⌘+, Smaller ⌘−,
     Actual Size ⌘0. Font-size commands apply to the editor and scale the preview together.
   - File menu: Export as HTML… ⇧⌘E, Export as PDF… ⌥⌘E, and Print… ⌘P, wired to C's `Exporter`
     through `WindowModel` (use `FocusedValue` to reach the active window).
   - Format menu: Bold ⌘B, Italic ⌘I.
7. **Settings window (`Settings` scene):**
   - Open files in: Split / Preview only / Editor only (default Split).
   - Editor font size (11–24, default 14).
   - Sync scrolling (default on).
   - Check spelling while typing (default off).
   - Store with `@AppStorage`. Key names go in one `Preferences.swift` enum.
8. **`App/Info.plist`:**
   - Bundle identifier `local.diptych.Diptych`, display name Diptych, version placeholders,
     `LSMinimumSystemVersion` 15.0, `NSHighResolutionCapable`, and app category `public.app-category.productivity`.
   - `CFBundleDocumentTypes` for Markdown with role Editor and rank Default, covering the extensions
     `md, markdown, mdown, mkd, mkdn, mdwn`.
   - `UTImportedTypeDeclarations` for `net.daringfireball.markdown`, conforming to `public.plain-text`.
   - Plain text with role Viewer and rank Alternate.
9. **Icon (`scripts/make-icon.swift`):** draws the icon with CoreGraphics at 1024 px. Two rounded panels
   side by side like a hinged diptych: the left shows monospaced lines with a `#`, the right shows a
   rendered heading and text bars, in a soft gradient. Exports the `.iconset` sizes and runs
   `iconutil -c icns`. Commit `App/AppIcon.icns`.
10. **`scripts/build-app.sh [debug|release]`:**
    - Runs `swift build`, then assembles `build/Diptych.app` (`MacOS/`, `Resources/preview`,
      `AppIcon.icns`, `Info.plist` with the version from `git describe` or `0.1.0`).
    - Ad-hoc signs, then verifies with `codesign --verify` and `plutil -lint`.
    - Exits non-zero on any failure.
11. **`scripts/install.sh`:** copies the app to `~/Applications` (or `/Applications` with `--system`), then
    registers it with LaunchServices (`lsregister -f`). It prints how to make Diptych the default app for
    `.md` files: Finder ▸ Get Info ▸ Open with ▸ Diptych ▸ Change All….
12. **`Makefile`:** `build`, `test` (Swift + JS), `app`, `run` (build the app and open `Fixtures/showcase.md`),
    `install`, `icon`, `clean`.
13. **`README.md`:** what Diptych is, requirements, build/install/run commands, how to make it the default
    for `.md` files, the keyboard shortcuts table, and a project layout summary.

**Done when:** tests pass, `make app` produces a signed bundle that shows the icon in Finder and the Dock,
Finder ▸ Open With lists Diptych for `.md`, view modes, settings and menus work with the stub panes, and
⌘N/⌘O/⌘S/Revert/Recents behave normally.

---

### Phase 2 — Integration and scroll sync (lead)
1. Merge branches in order D → B → C → A, running `swift build && swift test && node --test Tests/js` after
   each. Remove the Phase 0 stubs that each workstream replaced.
2. **Implement `PaneSync`:**
   - When enabled, editor scrolls drive the preview, and preview scrolls drive the editor.
   - **Loop guard:** each side flags its own programmatic scrolls (per the contracts). `PaneSync` also
     ignores events from the side it just drove for one run-loop turn, so momentum scrolling doesn't
     ping-pong.
   - **After each render** (`previewDidRender`), re-apply the editor's current top line to the preview.
     The preview then stays aligned while you type.
   - Toggling Sync Scrolling on aligns the preview to the editor immediately.
3. Resolve anything workstreams reported, including the undo caveat from B if it occurred.
4. Make sure that changing the view mode keeps both panes' positions.
5. **Exit check:** every item in §5 in the "Core" and "Sync" groups passes. Commit as
   `Phase 2: integration and scroll sync`.

### Phase 3 — QA and review (two parallel agents, then lead)
- **QA agent:** runs the full §5 checklist against `build/Diptych.app` using screenshots via computer use,
  in light and dark mode. It reports each item as pass or fail, with a screenshot for each failure.
  It only reads and reports; it changes no code.
- **Review agent:** reviews code for correctness, concurrency (Swift 6 `@MainActor` issues), retain
  cycles (`WKScriptMessageHandler` holding the controller strongly), injection in `evaluateJavaScript`, and
  file-handling edge cases. It reports findings and makes no edits.
- **Lead:** performance checks with `Fixtures/large.md`. Targets: opens in under 1 s, typing latency not
  noticeable, re-render under 150 ms (log timings in debug builds).

### Phase 4 — Fix-ups and hand-over (lead)
Fix the confirmed issues from Phase 3, re-run §5, then `make install`. Commit, and tag `v1.0.0` locally.

---

## 5. Acceptance checklist (whole app)

**Core**
- [ ] Double-clicking a `.md` in Finder (with Diptych set as default) opens it in its own window, with no other UI.
- [ ] File ▸ Open, drag-to-Dock-icon, and Open Recent all work.
- [ ] Editing shows the unsaved dot. ⌘S saves. Autosave and Revert ▸ Browse All Versions work.
- [ ] ⌘Z / ⇧⌘Z undo and redo typing correctly (one step per typing chunk, no double undo).
- [ ] Latin-1 and CRLF fixtures open correctly. Saving keeps CRLF line endings and the content.
- [ ] Closing with unsaved changes behaves like other Mac apps.
- [ ] ⌘F find bar works in the editor.

**Rendering**
- [ ] `showcase.md`: headings, lists, nested lists, task lists, tables, footnotes, strikethrough, block
      quotes, code with highlighting, and inline HTML all render like GitHub.
- [ ] The relative image in `Fixtures/images` shows. Remote `https` images show.
- [ ] `<script>` and `onerror=` attributes in the fixture do not run.
- [ ] External links open in the browser. `#anchor` links scroll. A link to `other.md` opens a new Diptych window.
- [ ] The preview updates within about 150 ms of typing pausing, without jumping scroll position.
- [ ] Light and dark mode both look right in both panes, with no white flash on open in dark mode.

**Editor**
- [ ] Syntax colours are correct for every token kind, in both appearances.
- [ ] Smart quotes and dashes are off. Tab inserts spaces. Return continues lists and quotes. ⌘B/⌘I toggle wrapping.
- [ ] Font size commands work and persist.

**View modes**
- [ ] ⌘1/⌘2/⌘3 and the toolbar control switch modes with animation. Divider position is remembered.
- [ ] The mode is remembered per window. The "Open files in" setting applies to newly opened files.

**Sync**
- [ ] Scrolling the editor keeps the corresponding preview section at the top, and the reverse.
- [ ] No jitter or feedback loop with trackpad momentum scrolling.
- [ ] Typing near the bottom of a long document keeps the preview aligned.
- [ ] Turning Sync Scrolling off makes the panes scroll independently.

**Export**
- [ ] Export as HTML produces a standalone file that looks the same in Safari, with images beside it working.
- [ ] Export as PDF produces a paginated PDF with sensible page breaks and light styling.
- [ ] Print… shows the system print panel.
- [ ] Export works while in Editor-only mode.

**Packaging**
- [ ] The icon shows in Finder, the Dock and the app switcher.
- [ ] Finder ▸ Get Info ▸ Open with lists Diptych for `.md`.
- [ ] `make install` puts the app in `~/Applications` and it launches from Spotlight.

**Performance**
- [ ] `large.md` (~1 MB) opens in under 1 s, and typing and scrolling stay smooth.

---

## 6. Risks and mitigations
| Risk | Mitigation |
|---|---|
| SwiftUI `FileDocument` binding plus `NSTextView` causes double undo or a missing edited dot | B verifies early. Fallback: register text changes through the window's `undoManager` only and update the binding without SwiftUI undo, or switch to `ReferenceFileDocument`. |
| External edits to an open file (for example from another editor) aren't picked up | Test in Phase 3. If DocumentGroup doesn't reload, add an `NSFilePresenter` in `WindowModel` that reloads when there are no unsaved changes, and prompts otherwise. |
| `WKWebView` `printOperation` gives a blank PDF if the view is collapsed or has a zero frame | C keeps the web view in the hierarchy with a non-zero frame (hidden by the split, not removed). If it's still blank, render into an off-screen `WKWebView` for export. |
| Scroll sync jitter | Clear ownership of the "driving" side, programmatic-scroll flags on both sides, and rAF throttling. Tune in Phase 2. |
| Swift 6 strict concurrency friction with WebKit delegates | Keep all UI classes `@MainActor`. Use `MainActor.assumeIsolated` only in delegate callbacks that are documented as running on the main thread. |
| No full Xcode (no Instruments, Interface Builder or asset catalogs) | The design needs none of them. The icon is built with `iconutil`, and performance is measured with simple timing logs. |
| Node 16 is old | Only used for `node:test` against vendored UMD files. No npm packages are needed. |

---

## 7. Running the plan with subagents
1. The lead completes Phase 0 on `main` and commits.
2. The lead starts four subagents (A–D) in separate worktrees, each given its §4 brief, §2 ownership rows
   and §3 contracts verbatim.
3. As each finishes, the lead checks the owned-paths diff, builds and tests the branch, then merges in
   the order D → B → C → A.
4. Phase 2 is done by the lead. Phase 3 runs a QA agent and a review agent in parallel. Phase 4 is done by the lead.

Merge conflicts should be impossible by construction, because no two workstreams own the same file.
If one happens, it means a workstream strayed outside its paths, and the lead rejects that part.

### Model assignment (agreed 2026-11-18)
| Work | Model | Effort |
|---|---|---|
| Phase 0, Phase 2, Phase 4 (lead) | Opus 5.5 (this session) | medium / high for Phase 2 |
| A — preview renderer | Sonnet 5.5 | medium |
| B — editor pane | Sonnet 5.5 | high |
| C — preview host + export | Sonnet 5.5 | high |
| D — app shell, packaging, icon | Sonnet 5.5 | medium |
| Phase 3 QA (computer use) | Sonnet 5.5 | medium |
| Phase 3 code review | Opus 5.5 | medium |

---

## 8. Version 1.1

Agreed 2026-11-18. Not in this version: a Quick Look extension and a `diptych` terminal command.

### 8.1 Features and owners

| # | Feature | Workstream |
|---|---|---|
| 1 | Outline sidebar of headings; clicking one jumps both panes | M |
| 2 | Mermaid diagrams and KaTeX maths in the preview, vendored under `Resources/preview/vendor` | P |
| 3 | GitHub-style callouts (`> [!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`) | P |
| 4 | YAML front matter shown as a table | P |
| 5 | Reload automatically when the file changes on disk and there are no unsaved edits | M |
| 6 | Reading settings for the preview: font, text width, theme | P (rendering), M (Settings UI, storage) |
| 7 | Lists: Return continues them (exists in v1); Tab/Shift-Tab on a list item indents/outdents the whole item | E |
| 8 | ⌘K link, ⌥⌘1–6 heading level, ⌥⌘0 paragraph (⌘B/⌘I exist in v1) | E (logic), M (menus) |
| 9 | Paste a URL over a selection to make a link; paste or drop an image to save it beside the document and insert a link | E |
| 10 | Status bar: words, characters, reading time, and the same counts for the selection | M |
| 11 | Format ▸ Tidy Table (⌃⌘T) aligns the table around the cursor | E (logic), M (menu) |
| 12 | Edit ▸ Copy as Rich Text (⌥⇧⌘C): HTML + RTF on the pasteboard, of the selection or the whole document | M |

### 8.2 Contracts (Phase 0, committed on `main` before the workstreams start)

- `DiptychCore/Contracts.swift`: `ReadingSettings { font: .system|.serif|.mono, width: .narrow|.medium|.wide|.full, theme: .auto|.light|.dark|.sepia }`, Codable, with `.default`.
- `Editor/EditorController+V11.swift` (stubs, implemented by E): `insertLink()`, `setHeading(level:)` (0 = paragraph),
  `tidyTable() -> Bool`, `goToLine(_:)` (0-based), `selectedRange`, `selectedText`.
- `EditorController` stored properties: `onSelectionChange: ((NSRange) -> Void)?` (E calls it on every selection
  change), `documentURL: URL?` (M sets it, E reads it to save images).
- `Preview/PreviewController+V11.swift` (stub, implemented by P): `setReadingSettings(_:)`.
- `PreviewController.exportBodyHTML(for:)` keeps its signature. From v1.1 its result must be self-contained:
  Mermaid as inline SVG and maths as MathML, so export, print and Copy as Rich Text need no scripts or fonts.
- Existing contracts in §3 stay frozen. In particular every rendered block keeps `data-line-start`/`data-line-end`,
  and any block whose height changes after render (diagrams, maths) must trigger the page's existing
  layout-changed handling so scroll sync stays correct.

### 8.3 Workstreams and file ownership

Each workstream runs in its own git worktree and edits only its own paths. Everything else is read-only.
`MarkdownTokenizer.swift`, `LineIndex.swift`, `Contracts.swift`, `Package.swift` and `scripts/` are read-only for all.

**P — Preview (Sonnet 5.5, medium).** Owns `Resources/preview/**` (incl. `vendor/`, `VENDOR.md`),
`Tests/js/**`, `Sources/Diptych/Preview/**`, `Sources/Diptych/Export/**`, `Sources/DiptychCore/Export/**`,
`Tests/DiptychCoreTests/Export*`.
- Mermaid: pinned vendored build, loaded only when a document has a ```` ```mermaid ```` fence. Render after
  sanitising; cache SVGs by source so typing elsewhere does not re-render them; show a readable error box for bad
  diagrams; follow light/dark. KaTeX: pinned `katex` + a pinned markdown-it maths plugin, `$…$`, `$$…$$` and
  ```` ```math ```` fences; fonts vendored. Export path uses MathML output and inline SVG.
- Callouts: own markdown-it rule, GitHub colours and icons in light and dark; unknown `[!X]` stays a blockquote.
- Front matter: simple YAML (scalars, quoted strings, flat lists, one level of nesting) as a two-column table;
  anything it cannot parse falls back to today's highlighted block. Keeps `data-line-start="0"`.
- Reading settings: `Diptych.setReadingSettings({font, width, theme})` sets attributes the CSS keys off;
  light/dark are forced by setting the web view's `appearance` (WebKit follows it for `prefers-color-scheme`);
  sepia is CSS on a light appearance. Not applied to export or print.
- JS unit tests for callouts, front matter, maths, and the Mermaid fence output.

**E — Editor (Sonnet 5.5, high).** Owns `Sources/Diptych/Editor/**`,
`Sources/DiptychCore/Highlighting/MarkdownEditing.swift`, new files under `Sources/DiptychCore/Editing/`, and
new test files `Tests/DiptychCoreTests/Editing*`.
- Implement the §8.2 editor stubs. Pure logic (links, headings, table formatting, list indent) in DiptychCore with
  unit tests; the text view only applies `TextEdit`s, each as one undo step.
- ⌘K: selection that is a URL → `[](url)` with the cursor in the brackets; otherwise `[sel](url-from-pasteboard)`
  or `[sel]()` with the cursor in the parentheses.
- Paste: a single http(s)/mailto URL pasted over a non-empty selection outside code → `[sel](url)`.
  Images (pasted bitmap or dropped image file): save PNG/original file into the document's folder as
  `<docname>-image-<yyyyMMdd-HHmmss>.<ext>` (dropped files keep their name; never overwrite, add `-2`…), insert
  `![](relative%20path)`. Untitled document → explain that it must be saved first. Dropped non-image files insert
  a relative link.
- Tidy table: pipes aligned, alignment row preserved (`:--`, `:-:`, `--:`), escaped `\|` and pipes in code spans
  respected, East Asian wide characters count as two columns, cursor stays in the same cell.
- Tab/Shift-Tab with the cursor on a list item indents/outdents the whole item, keeping the cursor's place.
- Call `onSelectionChange` on every selection change.

**M — macOS integration (Sonnet 5.5, medium).** Owns `Sources/Diptych/App/**`, `Sources/Diptych/Sync/**`, new
files under `Sources/DiptychCore/Document/`, new test files `Tests/DiptychCoreTests/Document*`, `README.md`.
- Outline: `DiptychCore/Document/Outline.swift` (ATX and setext headings, skipping code fences, front matter and
  HTML blocks; 0-based lines) with tests. A collapsible sidebar on the left of the window (View ▸ Show Outline,
  ⌃⌘S, remembered), indented by level, current section highlighted while scrolling. Click → `editor.goToLine` and
  the preview jumps to the same line, in every view mode.
- Status bar under the panes: words, characters, reading time (230 wpm); with a selection, its counts too.
  `DiptychCore/Document/TextStats.swift` with tests. Recompute debounced, and fast enough for a 1 MB file.
- Auto-reload: first test what `DocumentGroup` already does when another program rewrites an open, unedited file.
  If it does not reload, add it (file presenter or a file-system watch), never discarding unsaved edits; a file
  that is deleted or moved must not crash or blank the window.
- Copy as Rich Text: `preview.exportBodyHTML(for:)` of the selection (or the whole text), wrapped with the export
  stylesheets; put `.html` and `.rtf` on the general pasteboard.
- Menus in `Commands.swift`: Format ▸ Link (⌘K), Heading ▸ Paragraph/Heading 1–6 (⌥⌘0–6), Tidy Table (⌃⌘T);
  Edit ▸ Copy as Rich Text (⌥⇧⌘C); View ▸ Show/Hide Outline (⌃⌘S), Show/Hide Status Bar.
- Settings: a Preview section with font, width and theme pickers, stored as JSON under one key, applied live to
  every window via `preview.setReadingSettings`.
- Set `editor.documentURL` whenever the file URL changes. Update README's feature list.

### 8.4 Order of work
1. Phase 0 (lead): contracts and stubs above, committed on `main`, tagged nothing.
2. P, E and M run in parallel worktrees. Each runs `swift build`, `swift test` and `node --test Tests/js`
   (never in parallel), and commits to its own branch.
3. Lead merges in the order E → P → M, builds, tests, and wires anything left over.
4. Review (Opus 5.5, medium) and QA (Sonnet 5.5, medium, computer use on scratch copies of the fixtures) in
   parallel; lead fixes findings, rebuilds, installs, checks visually, commits and tags `v1.1.0`.

---

## 9. Future versions (backlog)

Recorded 2026-11-19. The user is using v1.1 day to day for about a week before choosing what comes next.

- **Multiple files in tabs** (requested): several documents in one window, switched with tabs. Note that
  macOS window tabs (Window ▸ Merge All Windows) already work with `DocumentGroup`; the request may be
  met by enabling and polishing those (tab bar shown by default, ⌘⇧[ / ⌘⇧] to switch) before
  building anything custom. Confirm with the user which they want.
- Quick Look extension (press Space on a `.md` file in Finder). Needs Xcode to build an app extension.
- `diptych` terminal command to open files.
- Optional setting to block remote images in the preview (opening a downloaded file currently
  fetches any `http(s)` images it references, which tells their server the file was opened).
- Remember the outline sidebar's width. (Tab between table cells is done, §10.4.)
- Signed and notarised build for sharing (needs a paid Apple Developer account).

## 10. Roadmap to a respected Mac Markdown app

Recorded 2026-11-25. Five areas that would put Diptych level with MarkEdit, Typora and iA Writer. Several
§9 items fit inside these areas, and those are marked. Nothing here is scheduled yet.

### 10.1 Finder and system integration
- **Quick Look extension:** Space on a `.md` file in Finder shows the rendered preview. Reuse
  `Resources/preview/` (HTML, CSS, JS) so it looks the same as the app. (§9)
- **`diptych` terminal command:** `diptych file.md` opens a file and `diptych .` opens a folder (see 10.2). (§9)
- Recent documents in the Dock menu.
- **Problem:** app extensions need an Xcode target. The build is currently SwiftPM with Command Line Tools
  only, so this is the one area that changes the toolchain. Decide on that before starting.

### 10.2 Moving between files
- **Tabs:** ✅ done (merged 2026-11-26). Native macOS window tabs: setting "Open documents in tabs" (on by
  default), tab bar shown with one tab (hiding it is remembered), ⇧⌘[ / ⇧⌘] and ⌃Tab. SwiftUI hands over the
  window only once it's on screen, so `WindowTabbing.swift` joins new windows to the front tab group itself;
  windows that exist when restoration finishes are left alone, except a file the app was launched to open.
  Pure logic in `DiptychCore/Windows/TabbingPolicy.swift`. Not tested in the app: dragging a tab out, and a
  Finder double-click at cold launch.
- **Open Folder:** an optional file-tree sidebar for the folder around the current file. It is not a vault
  and is never required. Designed in §12 (version 1.5).
- **Quick Open (⇧⌘O):** ✅ done (merged 2026-11-26). Fuzzy-finds Markdown files in the front document's
  folder tree plus Recent Documents. Matching, scanning and ranking are in `DiptychCore/QuickOpen/`, the panel
  in `Sources/Diptych/QuickOpen/`. The scanner takes any root folder, so Open Folder can reuse it.
- Builds on the existing `LinkPolicy` `.openDocument` handling of relative `.md` links.

### 10.3 Search everywhere
- **Find in the preview** *(built)*: Preview-only mode has its own find bar (⌘F, ⌘G, ⇧⌘G, ⌘E; Return / ⇧Return / Esc;
  Match Case) above the web view (`PreviewController+Find.swift`, `PreviewFindBar.swift`). In Split view the editor's
  NSTextFinder bar stays the UI and `WindowModel` mirrors its search string into the preview (all matches
  highlighted, no current match). A 5 Hz timer runs only in Split and reads the find bar's search field.
  Limits: the editor's Ignore Case and search-method options are not mirrored (the preview matches plain text,
  case-insensitively), and the highlight lags the bar by up to 0.2 s.
- **Find and Replace:** a proper UI with regex and case options.
- **Find in Folder (⇧⌘F):** once 10.2 exists.

### 10.4 Writing comfort
- **Mirrored selection** *(built, merged 2026-11-26)*: in Split view the cursor and selection are mirrored
  between the panes as source line and column (`DiptychCore/Preview/SourceSelection.swift`, plus alignment in
  `preview.js` that skips link URLs, tags and entities but not code spans or escapes).
- **Auto-pairing:** ✅ done. `(`, `[` and `` ` `` are paired (not `*`, `_`, `"` or `'`, and never inside a word, an
  inline code span or a code block); typing the closer moves over it and Backspace between a pair deletes both.
  Typing `*`, `_`, `` ` ``, `~`, `=`, `(` or `[` with text selected on one line wraps the selection. Setting
  "Auto-pair brackets and wrap selections" (on by default). Logic in `AutoPair.swift`.
- **Focus mode:** dim everything except the current paragraph.
- **Typewriter mode:** keep the cursor line vertically centred.
- **Smart paste:** rich text and HTML from a browser or Google Docs is converted to Markdown.
- **Table editing:** ✅ Tab and ⇧Tab move between cells, Tab in the last cell adds a row, Return adds a row
  below (and leaves the table from an empty last row); the table is re-tidied on each move. Logic in
  `TableNavigation.swift`. Still to do: adding and removing columns.
- **Optional inline rendering in the editor:** hide the syntax markers and show headings at size, like Bear
  or MarkEdit. This is the largest item, so do it last.

### 10.5 Trust and polish
- **Custom preview CSS:** a user stylesheet folder, plus built-in themes (GitHub, Academic, book-style
  serif). HTML and PDF export use the chosen theme.
- **Block remote images:** a setting, on by default for quarantined (downloaded) files. (§9)
- **Accessibility pass:**
  - VoiceOver labels on the outline, status bar and toolbar.
  - The editor follows the system text size.
  - Reduce Motion is respected (for example, smooth scroll sync).
- Remember the outline sidebar's width. (§9)
- **Signed, notarised build with Sparkle auto-update:** needed before anyone else can install the app without
  a Gatekeeper warning. Requires a paid Apple Developer account. (§9)
- **Check for Updates…** *(built 2026-12-01, branch `check-updates`)*: in the Diptych menu under About. It asks
  GitHub's API for the latest release and says whether it's newer, with a button to the release page. Manual only,
  by the user's choice: no automatic checks, and nothing is downloaded or installed (people install themselves).
  Version logic and reading GitHub's reply in `DiptychCore/Updates/UpdateCheck.swift` (tested); the menu item and
  alerts in `UpdateChecker.swift`. Sparkle, above, would replace it if updates are ever installed for people.

### 10.6 Suggested order
1. ~~Tabs and Quick Open (10.2)~~ done. Open Folder is next: §12.
2. ~~Find in the preview (10.3)~~ done. Find and Replace is still to do.
3. Writing comfort (10.4), with inline rendering last.
4. Quick Look and the `diptych` command (10.1), after the Xcode decision.
5. Trust and polish (10.5), with notarisation when the app is ready for other people.

## 11. Version 1.4: custom styles and remote content blocking

Recorded 2026-11-30. Two features from §10.5, built in parallel on two branches off `release-1.4` and merged
there. Workstream T is styles, workstream R is remote content.

### 11.1 Styles (workstream T)

A **style** is a CSS file that changes how the preview looks: typography, spacing, headings, and optionally
colours. It sits on top of the existing colour **theme** (Automatic, Light, Dark, Sepia), which is unchanged.

- **Settings ▸ Preview** gets a **Style:** picker above Font: GitHub (today's look, the default), Academic,
  Book, then a divider and the user's styles by name (file name without `.css`), then "Open Styles Folder…".
  The existing "Theme:" picker is relabelled **Colours:**.
- **Built-in styles** live in `Resources/preview/styles/` (`academic.css`, `book.css`). GitHub has no file.
  Every built-in rule is scoped by `html[data-style="<id>"]`, so loading all of them at once is harmless.
  They use the `--color-*` variables from `gh-markdown.css`, so they work with every colour theme.
- **User styles** are `*.css` files in `~/Library/Application Support/Diptych/Styles/`. The folder is made on
  first "Open Styles Folder…". User styles are not scoped: the chosen one is loaded last, after all built-in
  CSS. Fonts and images next to the CSS file load through relative `url()`s.
- **Serving:** a new scheme host `diptych://style/<path>` maps into the Styles folder (same safety rules as
  `app`: no `..`, must stay inside the folder). The CSP in `index.html` allows `diptych://style` in
  `style-src`; fonts and images are already allowed by `default-src diptych:`.
- **Stored as** `ReadingSettings.style: String`: `"github"`, `"academic"`, `"book"` or `"user:<file name>"`.
  Decoding is tolerant: a missing key means `"github"`, and a user style whose file has gone falls back to
  GitHub in the page (the setting is kept, so the style returns if the file does).
- **Font picker:** a new first option **Style default** (`Font.auto`, the new default) adds no font rule, so the
  style's font shows. System, Serif and Monospaced still override any style. Width is unaffected by styles
  unless a user style sets `--dt-content-width` itself.
- **Page side:** `Diptych.setReadingSettings` also sets `data-style` on `<html>`, and for `user:` styles adds or
  replaces a `<link id="dt-user-style">` at the end of `<head>` (with a `?v=<n>` cache-buster on reload).
- **Live reload:** the app watches the Styles folder. Adding, removing or renaming a file updates the picker;
  saving the chosen file reloads it in every open preview without re-rendering the document.
- **Export and print use the style** (unlike font, width and colours, which stay screen-only): exported HTML
  gets `data-style` on `<html>`, the built-in style CSS, and the user style's CSS inlined last; PDF and print
  apply the style in the off-screen preview. Relative `url()`s in an inlined user style are left as they are
  (documented limit: fonts beside a user style are not embedded in exported HTML).
- **Pure logic in DiptychCore** (`Preview/StyleCatalog.swift`): style id parsing and encoding, listing a folder
  into sorted display names, and the `style` host resolution. Tested with Swift Testing.
- **Notes from building it (workstream T):**
  - `user:<file name>` keeps the extension (`user:Night.css`), so it names exactly one file whatever the case
    of `.css`. The page sets `data-style="user"` for every user style.
  - Settings saved before 1.4 have no `style` key and say `"font": "system"` because System was the default;
    those decode as Style default (`auto`), which looks identical with GitHub but lets a chosen style's font show.
  - `preview.css` now sets body type on `.markdown-body` (class weight) instead of `#content.markdown-body`,
    so a user style's plain `.markdown-body { font-family: … }` takes effect. Layout stays on `#content`.
  - Exported HTML inlines only the chosen built-in style's sheet (not both). Copy as Rich Text's HTML flavour
    shares the export page, so it carries the style too; its RTF flavour is unchanged.
  - The picker keeps a chosen user style whose file has gone, as "Name (missing)", so the setting is visible.
  - The style host resolution lives in `SchemeURL.styleResource` next to the other hosts.

### 11.2 Remote content blocking (workstream R)

Opening a Markdown file loads any `http(s)` images it references, which tells their server the file was
opened. 1.4 lets the user block that.

- **Setting** (Settings, general section) **Load remote content:** Always / Not in downloaded files (default) /
  Never. Stored as a string under `remoteContent`. "Downloaded" means the file has the
  `com.apple.quarantine` extended attribute (browsers, Mail, AirDrop and Messages set it; `git clone` does not).
- **Mechanism:** a compiled `WKContentRuleList` that blocks every `http:` and `https:` sub-resource (images,
  style sheets, fonts, media, fetches), never the top-level document. Link clicks are untouched: they already
  go through the navigation policy. The rule list is compiled once per launch and must be installed before
  `index.html` loads, so nothing leaks before it is in place.
- **Per document:** when content was blocked, a bar at the top of the preview says "Remote images in this
  document are blocked." with a **Load Remote Content** button, like Mail. View ▸ Load Remote Content does the
  same. The choice lasts while the window is open and is not remembered. Loading removes the rule list and
  re-renders.
- **Page side:** after each render, `preview.js` counts remote URLs in `img[src]`, `img[srcset]`,
  `source[srcset|src]`, `video[poster|src]` and `audio[src]` and posts `{type: "remote-content", count}`.
  Blocked images show their alt text in a light dashed box rather than a broken-image icon.
- **Export:** PDF and print use the same blocking as the window they come from. Exported HTML keeps the
  original URLs (it is the user's own file to open elsewhere).
- **Pure logic in DiptychCore** (`Preview/RemoteContentPolicy.swift`): the setting enum, the
  should-block decision (setting × quarantined × allowed-for-this-window), and the rule-list JSON. Tested.
- *Notes from building it (workstream R):* untitled documents are never blocked under "Not in downloaded
  files" (they cannot have been downloaded), but **are** blocked under "Never", since that setting promises
  no remote loads at all. Until a window knows its file, it blocks unless the setting is Always; the
  decision is settled before the first render. Blocked images are hidden and a placeholder `<span>` before
  each shows the alt text as CSS generated content (WebKit draws its own border around a failed image's
  alt text, which cannot be styled away); generated text stays out of find, selection and copy.
  Protocol-relative URLs (`//host/x`) are not counted: under `<base href="diptych://doc/">` they resolve to
  `diptych://` and never reach the network.

### 11.3 File ownership and merging

Both branches start from `release-1.4`. New files are owned by one workstream. A few shared files take small,
additive edits from both, and the lead merges them:

| Path | Owner |
|---|---|
| `DiptychCore/Preview/StyleCatalog.swift`, `SchemeURL.swift`, `Contracts.swift` (ReadingSettings) | T |
| `Resources/preview/styles/`, `index.html` (CSP) | T |
| `Sources/Diptych/Preview/PreviewController+Styles.swift`, `StyleLibrary.swift` (folder watcher) | T |
| `Export/ExportStyles.swift`, `DiptychCore/Export/ExportDocument.swift` | T |
| `DiptychCore/Preview/RemoteContentPolicy.swift` | R |
| `Sources/Diptych/Preview/PreviewController+RemoteContent.swift`, `RemoteContentBar.swift` | R |
| `PreviewController+Find.swift` (container layout for the bar) | R |
| Shared, additive only: `Preferences.swift`, `SettingsView.swift`, `PreviewController.swift`, `OffscreenPreview.swift`, `Exporter.swift`, `WindowModel.swift`, `Commands.swift`, `preview.js`, `preview.css` | T and R |
| `PLAN.md`, `CHANGELOG.md`, `README.md`, `docs/`, version number | lead |

### 11.4 Sample styles

Added 2026-11-30 at the user's request. Three sample user styles ship in `Resources/sample-styles/`
(`Dracula.css`, `Solarized.css`, `Nord.css`), copied to `Contents/Resources/sample-styles/` by `build-app.sh`
(kept out of `preview/`, whose CSS all goes into exports). They are references for people writing their own:

- Each defines a palette as custom properties, maps it onto GitHub's `--color-*` variables, then colours
  headings, links, callouts and highlight.js tokens. Every rule starts `html[data-style="user"]`, which wins
  over the built-in colour themes (Sepia included) and is set for every user style.
- Colours sit inside `@media screen`, so print and PDF stay black on white. Each has a light and a dark
  palette under `prefers-color-scheme`, which follows the Colours setting. Nord also changes the type, outside
  `@media screen`, to show a style can do more than colours. `Dracula.css` is the fully commented one.
- **Installing:** the first time the style library starts (first preview or Settings), samples not offered
  before are copied into the Styles folder, making it if need be. A file of the same name is never
  overwritten, and a sample the user deletes is not copied again: the offered names are kept in
  `offeredSampleStyles`. Logic in `StyleCatalog.samplesToInstall`, tested.
- The palettes' MIT notices are in `THIRD-PARTY-NOTICES.md` and in each file's header.

## 12. Version 1.5: Files sidebar

Recorded 2026-12-01. The Open Folder item from §10.2: a file tree in the left panel, which becomes two tabs
(Outline and Files). It is a view of the folder around the current file, not a vault: nothing is required,
nothing is written into the folder, and every feature works without it.

### 12.1 The panel and its tabs

- **Header:** the "Outline" caption at the top of the panel is replaced by a two-segment icon control:
  Outline (`list.bullet.indent`) and Files (`folder`), with tooltips. Below it is the chosen view. The Outline
  view is unchanged.
- **One choice for the whole app,** stored as `sidebarTab` (`"outline"` or `"files"`, default `"outline"`), like
  `showOutline`. Each tab is its own window with its own panel, so a per-window choice would make the panel
  jump between Outline and Files when switching tabs.
- **One width for both tabs:** the existing `outlineWidth` and its range (140–420, default 220). Long names
  are truncated in the middle and show in full in a tooltip.
- **View menu:** "Show Outline / Hide Outline" (⌃⌘S) becomes **Show Sidebar / Hide Sidebar**, with the same
  shortcut and the same `showOutline` key (no migration). Two new items, **Outline** (⌃⌘1) and **Files**
  (⌃⌘2), show the panel on that tab. ⌘1–3 are the view modes and ⌥⌘1–6 the heading levels; ⌃⌘1 and ⌃⌘2 are free.

### 12.2 The root folder

Each window has a root folder. A new window picks it in this order:

1. **Inherited:** a file opened from another window (Files tree, Quick Open, a relative `.md` link in the
   preview) takes that window's root. Clicking `docs/sub/nested.md` in a tree rooted at `docs/` keeps `docs/`.
2. **A recent root that contains the file:** the deepest one, from `recentFolderRoots` (the last 10 roots the
   user chose with Choose Folder… or Set as Root, newest first).
3. **The file's own folder.**

An untitled document has no root: the Files tab shows "No folder" and a **Choose Folder…** button.

- **Handing over the root:** the opener records `pendingRoot[fileURL] = root` before calling
  `NSDocumentController.openDocument`; the new window takes it in `attach`. If the file was already open, its
  tab is brought forward and keeps its own root.
- **Kept per window** in `@SceneStorage("folderRoot")` (a path; the app is not sandboxed), so restored windows
  keep their roots. A root that no longer exists falls back to rule 2 or 3.
- **Changing it:** the root bar at the top of the Files tab shows the folder's name. Clicking it opens a
  menu: the enclosing folders up to the volume (to go up), the recent roots, and **Choose Folder…**. A folder's
  context menu in the tree has **Set as Root**.
- **File ▸ Open Folder…** (⌥⌘O, free) chooses a folder, sets it as the front window's root and shows the Files
  tab. With no document window open it opens a new untitled document with that root (see §12.7).
- **Quick Open uses the root:** `QuickOpenController.frontWindowAndFolder()` prefers the front window's root
  over the document's folder, so ⇧⌘O searches what the tree shows. Find in Folder (§10.3) will do the same.

### 12.3 The tree

- **What it lists:** folders and Markdown files (`SchemeURL.isMarkdownFile`). Hidden items, packages and the
  folders `FolderScanner.isSkippedFolder` skips (`.git`, `node_modules`, `.build`, `build`, `DerivedData`) are
  left out. Symlinked files are listed; symlinked folders are shown but never expanded (no loops). Folders
  come first, then files, both in Finder order (`localizedStandardCompare`).
- **Loaded lazily:** a folder is listed when it is first expanded, on a background queue, never by walking the
  whole root. A folder with no Markdown files still shows; expanded, it says "No Markdown files". More than
  2,000 entries in one folder: the first 2,000 are shown and a last row says how many were left out.
- **Built on `NSOutlineView`** (in an `NSViewRepresentable`), not SwiftUI `List`/`OutlineGroup`. It loads
  children lazily by design, and gives arrow-key navigation, type-to-select, ⌥-click to expand a whole
  branch and Return to open, for free. It also avoids `@State`, which needs a SwiftUI macro plugin that
  Command Line Tools lacks (see `ContentView`).
- **Opening:** a single click on a file opens it, like the Outline. It follows "Open documents in tabs", and
  a file that's already open has its tab brought forward. Folders expand and collapse on click.
- **The current file** is highlighted, and its enclosing folders are expanded when the window opens, when the
  root changes and when the file is renamed. The row is scrolled into view.
- **Context menu:** Open, Reveal in Finder, Copy Path; for folders also Set as Root.
- **Expansion state is shared by all windows with the same root,** in memory for the session: switching
  tabs shows the same tree. It is not saved across launches; the current file's folders are expanded again.
- **Errors:** a root that can't be read (missing, no permission, a declined privacy prompt for Desktop,
  Documents or a removable volume) shows its error and Choose Folder… in place of the tree. As Quick Open
  notes, a privacy prompt can block the listing thread until answered, so listing never runs on the main thread.

### 12.4 Live updates

- **One FSEvents stream per root,** shared by every window with that root and stopped when the last one
  goes (reference-counted). Latency 0.3 s, file-level events off: an event for a folder re-lists that folder
  only if it has been loaded, and the tree updates in place, keeping selection and expansion.
- A root that is deleted or renamed shows the error state. The open documents are not affected (their own
  `FileWatcher` handles their files).
- FSEvents is in CoreServices, so it needs nothing beyond Command Line Tools.

### 12.5 Pure logic in DiptychCore (tested)

- `Files/FolderListing.swift`: what one folder lists and in what order (filter and sort rules above, the
  2,000-entry cap). Tested against temporary folders, like `QuickOpenScannerTests`.
- `Files/FolderRootPolicy.swift`: picking a new window's root (inherited / deepest recent root / the file's
  folder), updating `recentFolderRoots` (newest first, no duplicates, at most 10, paths compared after
  resolving symlinks), and the chain of folders from the root down to the current file for revealing it.
- Tests: `FilesListingTests.swift`, `FilesRootPolicyTests.swift`.

### 12.6 Files

| Path | Change |
|---|---|
| `DiptychCore/Files/FolderListing.swift`, `FolderRootPolicy.swift` | new |
| `Sources/Diptych/Files/SidebarView.swift` | new: header control, hosts Outline or Files |
| `Sources/Diptych/Files/FileTreeView.swift` | new: `NSOutlineView` wrapper, root bar, context menu |
| `Sources/Diptych/Files/FileTreeModel.swift` | new: per-root nodes and expansion, shared across windows; background listing |
| `Sources/Diptych/Files/FolderEvents.swift` | new: reference-counted FSEvents stream per root |
| `Sources/Diptych/Files/FolderRoots.swift` | new: window registry, handing roots to new windows, recent roots, Choose Folder… |
| `ContentView.swift` | sidebar column shows `SidebarView`; root in `@SceneStorage` |
| `DocumentInfo.swift` | `OutlineSidebar` loses its caption header (moved to `SidebarView`) |
| `WindowModel.swift` | the window's root; takes `pendingRoot` in `attach` |
| `Commands.swift` | Show Sidebar, Outline ⌃⌘1, Files ⌃⌘2, Open Folder… ⌥⌘O |
| `Preferences.swift` | `sidebarTab`, `recentFolderRoots` |
| `QuickOpenController.swift`, `PreviewController.swift` | record `pendingRoot` before opening; Quick Open searches the root |
| `PLAN.md`, `CHANGELOG.md`, `README.md`, `docs/`, version number | lead |

### 12.7 Notes from building it

Built 2026-12-01 on branch `files-sidebar`. DiptychCore logic and FolderEvents were written by two agents in
their own worktrees against stub contracts, then merged; the UI was reviewed by a third agent before testing.

- **Path spelling:** Foundation maps `/private/var` to `/var` only while a path exists, and FSEvents reports a
  deleted root as `/private/var/…`. `FolderRootPolicy` and `FolderEvents.normalize` both drop a leading
  `/private` before `var`, `tmp` and `etc`; tree folders take their event path from the root's normalized path.
- **Symlinks in a listing:** the link's own name decides whether it counts as Markdown (`x.md` → `x.txt` is
  listed, `x.txt` → `x.md` is not). A symlinked folder whose name is skipped or whose target is a package is
  left out.
- **Recent roots:** Choose Folder…, Open Folder…, Set as Root and picking a recent root add to the list; going
  up through the root bar's enclosing folders does not (otherwise `/` or `~` would become every file's root).
- **Restored windows** keep their stored root even when it doesn't contain the file (one chosen with Open
  Folder…), as long as it exists. A root handed over by an opening window only applies when it contains the file.
- **Each window model holds its tree,** so switching every window to Outline keeps expansion and watching.
- **Selection:** the current file is selected when it is revealed. Tree changes keep whatever row the user
  moved to with the keyboard. A tree change reveals the file again only if it dropped out of the tree, or
  the root was re-listed. A file merely inside a collapsed folder doesn't count, so collapsed folders stay
  collapsed.
- **Tested in the app** (2026-12-01, a test copy on a scratch tree, with real clicks and keys):
  - Clicking a file row, and Return on a row reached with the arrow keys, open it in a new tab with the root.
  - The root bar menu goes up a level without adding a recent root.
  - The context menu: Copy Path copies the path, Set as Root records a recent root, and Reveal in Finder
    works (checked by the user).
  - Open Folder… works as a sheet and, with no window open, makes an untitled document with the root.
  - Quick Open searches the window's root.
  - A recent root is picked for a file opened from Finder.
  - A window restored after relaunch keeps a root that doesn't contain its file. Restoration only works
    after a launch without `-ApplePersistenceIgnoreState`.
- **Fixed after testing:** the root bar's Recent Folders section was only rebuilt when that window's root
  changed, so roots chosen in other windows were missing. `FolderRoots` now publishes `recentRoots`. The
  "No Markdown files" note was nearly invisible in `tertiaryLabelColor` and is now `secondaryLabelColor`.
- **VoiceOver** reads the tree (checked by the user): an outline named "Files" with a labelled row per item.
- **Edge cases tested in the app** (2026-12-01): renaming the open file (the tree follows); deleting the root
  ("Can't show this folder", and the tree comes back by itself when the folder does); a folder of 2,100 files
  (2,000 rows and "100 more not shown", opened in under three seconds); a root on a disk image (expanding,
  live updates, ejecting while shown does not block the eject).
- **Fixed after those tests:**
  - Renaming or moving the root folder with the open file inside it made the root fall back to the file's own
    folder. `FolderRootPolicy.movedRoot` now works out where the root went (the file's folders below the root
    must match), `WindowModel.fileURLChanged` follows it, and the recent roots entry is renamed too.
  - FSEvents says nothing when a volume is ejected, so the tree kept listing files that were gone. `FileTree`
    now re-lists on `NSWorkspace` unmount and mount notices for the root's volume: ejecting shows "Can't show
    this folder", and mounting again brings the tree back.

### 12.8 Order of work and decisions

1. DiptychCore listing and root policy, with tests.
2. The panel's tabs and View menu items, with the Files tab empty.
3. The tree: listing, opening, highlighting the current file, context menu.
4. Roots: inheriting, recent roots, the root bar, Open Folder…, Quick Open using the root.
5. FSEvents updates.
6. Test in the app (the test copy with its own bundle id): tabs, restored windows, a large folder, a root on
   an external volume, renaming the open file, deleting the root, VoiceOver on the tree.

Decisions (settled by the user on 2026-12-01, after using the sidebar: keep all three as built):

- **Open Folder… with no window open:** a new untitled document is the simplest way to have a window to
  show the tree in. The alternative is to open the folder's `README.md` or `index.md` when there is one.
- **Only Markdown files:** images and other files are left out to keep the tree focused. Showing them dimmed
  (and opening them in their default app) could come later.
- **Single click opens:** matches the Outline, but opens a tab per click while browsing. Double click is the
  alternative if that feels busy.
