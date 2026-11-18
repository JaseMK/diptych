import SwiftUI

@main
struct DiptychApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: MarkdownDocument()) { file in
            ContentView(document: file.$document, fileURL: file.fileURL, isEditable: file.isEditable)
        }
        .defaultSize(width: 1100, height: 760)
        .commands { DiptychCommands() }

        Settings {
            SettingsView()
        }
    }
}
