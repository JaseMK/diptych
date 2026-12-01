import SwiftUI
import AppKit
import DiptychCore

/// Menu commands. Window-specific actions reach the active window's WindowModel via @FocusedObject;
/// preferences (font size, sync, spelling) are global and go through @AppStorage.
struct DiptychCommands: Commands {
    @FocusedObject private var model: WindowModel?
    @AppStorage(Preferences.fontSize) private var fontSize = Preferences.fontSizeDefault
    @AppStorage(Preferences.syncScrolling) private var syncScrolling = Preferences.syncScrollingDefault
    @AppStorage(Preferences.showOutline) private var showOutline = Preferences.showOutlineDefault
    @AppStorage(Preferences.showStatusBar) private var showStatusBar = Preferences.showStatusBarDefault
    @AppStorage(Preferences.sidebarTab) private var sidebarTab = Preferences.sidebarTabDefault

    private var editingDisabled: Bool { model == nil || model?.viewMode == .preview }

    private func showSidebar(_ tab: SidebarTab) {
        sidebarTab = tab.rawValue
        showOutline = true
    }

    var body: some Commands {
        // Diptych ▸ Check for Updates… (UpdateChecker.swift): only when chosen, never automatic.
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { UpdateChecker.shared.check() }
        }

        // File ▸ Quick Open… (QuickOpen/QuickOpenController.swift)
        CommandGroup(after: .newItem) {
            Button("Quick Open…") { QuickOpenController.shared.show() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Open Folder…") { FolderRoots.shared.chooseFolder(for: model) }   // PLAN.md §12.2
                .keyboardShortcut("o", modifiers: [.command, .option])
        }

        // File ▸ Export / Print
        CommandGroup(after: .importExport) {
            Button("Export as HTML…") { model?.exportHTML() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model == nil)
            Button("Export as PDF…") { model?.exportPDF() }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(model == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print…") { model?.printDocument() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(model == nil)
        }

        // View
        CommandGroup(before: .toolbar) {
            Button("Editor Only") { model?.setViewMode(.editor) }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(model == nil)
            Button("Split") { model?.setViewMode(.split) }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(model == nil)
            Button("Preview Only") { model?.setViewMode(.preview) }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(model == nil)
            Divider()
            Toggle("Sync Scrolling", isOn: $syncScrolling)
            Button("Load Remote Content") { model?.loadRemoteContent() }   // PLAN.md §11.2
                .disabled(!(model?.hasBlockedRemoteContent ?? false))
            Divider()
            // The left panel and its tabs (PLAN.md §12.1).
            Button(showOutline ? "Hide Sidebar" : "Show Sidebar") { showOutline.toggle() }
                .keyboardShortcut("s", modifiers: [.control, .command])
            Button("Outline") { showSidebar(.outline) }
                .keyboardShortcut("1", modifiers: [.control, .command])
            Button("Files") { showSidebar(.files) }
                .keyboardShortcut("2", modifiers: [.control, .command])
            Button(showStatusBar ? "Hide Status Bar" : "Show Status Bar") { showStatusBar.toggle() }
            Divider()
            Button("Bigger") { fontSize = Preferences.clampFontSize(fontSize + 1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(fontSize >= Preferences.fontSizeRange.upperBound)
            Button("Smaller") { fontSize = Preferences.clampFontSize(fontSize - 1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(fontSize <= Preferences.fontSizeRange.lowerBound)
            Button("Actual Size") { fontSize = Preferences.fontSizeDefault }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(fontSize == Preferences.fontSizeDefault)
            Divider()
        }

        // Window ▸ tabs (PLAN.md §10.2). AppKit adds Move Tab to New Window, Merge All Windows and its
        // own Show Previous/Next Tab (⌃⇧⇥ / ⌃⇥); WindowTabbing hides those two in favour of these,
        // and their ⌃Tab shortcuts keep working.
        CommandGroup(after: .windowArrangement) {
            Button("Show Previous Tab") { WindowTabbing.selectTab(next: false) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Show Next Tab") { WindowTabbing.selectTab(next: true) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
        }

        // Help menu. Replaces the standard "Diptych Help" item, which only says no help is available
        // (the app has no Help Book). The pages it opens are in Acknowledgements.swift.
        CommandGroup(replacing: .help) {
            Button("Diptych Help") { Acknowledgements.open(.website) }
                .keyboardShortcut("?", modifiers: .command)
            Button("Keyboard Shortcuts") { Acknowledgements.open(.shortcuts) }
            Divider()
            Button("Report a Problem…") { Acknowledgements.open(.issues) }
            Button("Diptych on GitHub") { Acknowledgements.open(.project) }
            Divider()
            Button("Acknowledgements") { Acknowledgements.show() }
        }

        // Edit ▸ Copy as Rich Text
        CommandGroup(after: .pasteboard) {
            Button("Copy as Rich Text") { model?.copyAsRichText() }
                .keyboardShortcut("c", modifiers: [.command, .option, .shift])
                .disabled(model == nil)
        }

        // Edit ▸ Find (SwiftUI apps don't get the standard Find items; NSTextView's find bar needs them).
        // WindowModel routes them: the preview's find bar in Preview-only mode, the editor's otherwise.
        CommandGroup(after: .textEditing) {
            Menu("Find") {
                Button("Find…") { model?.performFind(.showFindInterface) }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Find and Replace…") { model?.performFind(.showReplaceInterface) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                    .disabled(editingDisabled)   // replacing is editor-only
                Button("Find Next") { model?.performFind(.nextMatch) }
                    .keyboardShortcut("g", modifiers: .command)
                Button("Find Previous") { model?.performFind(.previousMatch) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Use Selection for Find") { model?.performFind(.setSearchString) }
                    .keyboardShortcut("e", modifiers: .command)
            }
            .disabled(model == nil)
        }

        // Format
        CommandMenu("Format") {
            Button("Bold") { model?.toggleEmphasis(marker: "**") }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(model == nil || model?.viewMode == .preview)
            Button("Italic") { model?.toggleEmphasis(marker: "*") }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(model == nil || model?.viewMode == .preview)
            Button("Link…") { model?.insertLink() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(editingDisabled)
            Divider()
            Menu("Heading") {
                Button("Paragraph") { model?.setHeading(level: 0) }
                    .keyboardShortcut("0", modifiers: [.command, .option])
                ForEach(1...6, id: \.self) { level in
                    Button("Heading \(level)") { model?.setHeading(level: level) }
                        .keyboardShortcut(KeyEquivalent(Character(String(level))), modifiers: [.command, .option])
                }
            }
            .disabled(editingDisabled)
            Divider()
            Button("Tidy Table") { model?.tidyTable() }
                .keyboardShortcut("t", modifiers: [.command, .control])   // ⌥⌘T is Show/Hide Toolbar
                .disabled(editingDisabled)
        }
    }
}

/// Sends a text-finder action down the responder chain to the focused NSTextView (which has
/// `usesFindBar` enabled). `performTextFinderAction(_:)` reads the action from the sender's tag.
@MainActor
enum FindAction {
    static func send(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
    }
}
