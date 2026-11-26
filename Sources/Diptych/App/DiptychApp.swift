import SwiftUI

@main
struct DiptychApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        DocumentGroup(newDocument: MarkdownDocument()) { file in
            ContentView(document: file.$document, fileURL: file.fileURL, isEditable: file.isEditable)
                .background(DocumentWindowConfigurator())   // native window tabs (WindowTabbing.swift)
        }
        .defaultSize(width: 1100, height: 760)
        .commands { DiptychCommands() }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before windows are restored, so WindowTabbing can tell restored windows from new ones.
        WindowTabbing.shared.startObserving()
    }
}
