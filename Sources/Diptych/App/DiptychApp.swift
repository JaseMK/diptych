// PHASE 0 STUB — extended by workstream D (commands, settings).
import SwiftUI

@main
struct DiptychApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: MarkdownDocument()) { file in
            ContentView(document: file.$document, fileURL: file.fileURL)
        }
    }
}
