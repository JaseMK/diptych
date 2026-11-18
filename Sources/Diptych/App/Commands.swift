import SwiftUI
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

        // Format
        CommandMenu("Format") {
            Button("Bold") { model?.toggleEmphasis(marker: "**") }
                .keyboardShortcut("b", modifiers: .command)
                .disabled(model == nil)
            Button("Italic") { model?.toggleEmphasis(marker: "*") }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(model == nil)
        }
    }
}
