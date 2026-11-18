import SwiftUI
import AppKit
import DiptychCore

/// Menu commands. Window-specific actions reach the active window's WindowModel via @FocusedObject;
/// preferences (font size, sync, spelling) are global and go through @AppStorage.
struct DiptychCommands: Commands {
    @FocusedObject private var model: WindowModel?
    @AppStorage(Preferences.fontSize) private var fontSize = Preferences.fontSizeDefault
    @AppStorage(Preferences.syncScrolling) private var syncScrolling = Preferences.syncScrollingDefault

    var body: some Commands {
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

        // Edit ▸ Find (SwiftUI apps don't get the standard Find items; NSTextView's find bar needs them)
        CommandGroup(after: .textEditing) {
            Menu("Find") {
                Button("Find…") { model?.editor.focus(); FindAction.send(.showFindInterface) }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Find and Replace…") { model?.editor.focus(); FindAction.send(.showReplaceInterface) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                Button("Find Next") { model?.editor.focus(); FindAction.send(.nextMatch) }
                    .keyboardShortcut("g", modifiers: .command)
                Button("Find Previous") { model?.editor.focus(); FindAction.send(.previousMatch) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Use Selection for Find") { model?.editor.focus(); FindAction.send(.setSearchString) }
                    .keyboardShortcut("e", modifiers: .command)
            }
            .disabled(model == nil || model?.viewMode == .preview)
        }

        // Format
        CommandMenu("Format") {
            Button("Bold") { model?.toggleEmphasis(marker: "**") }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(model == nil || model?.viewMode == .preview)
            Button("Italic") { model?.toggleEmphasis(marker: "*") }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(model == nil || model?.viewMode == .preview)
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
