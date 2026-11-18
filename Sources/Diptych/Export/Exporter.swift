// PHASE 0 STUB — replaced by workstream C. Keep the public surface (PLAN.md §3.5).
import AppKit
import DiptychCore

@MainActor
enum Exporter {
    static func exportHTML(markdown: String, preview: PreviewController, documentURL: URL?, window: NSWindow?) {
        NSSound.beep()
    }
    static func exportPDF(preview: PreviewController, documentURL: URL?, window: NSWindow?) {
        NSSound.beep()
    }
    static func print(preview: PreviewController, window: NSWindow?) {
        NSSound.beep()
    }
}
