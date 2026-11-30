import AppKit

/// Help ▸ Acknowledgements: opens the bundled THIRD-PARTY-NOTICES.md (the licences of the libraries in the
/// preview) as an ordinary Diptych document.
///
/// The file inside the app bundle must never be edited, because changing it would break the app's code
/// signature. So a copy is made in the temporary folder and marked read-only, which the macOS document
/// system shows as locked.
@MainActor
enum Acknowledgements {
    /// Pages the Help menu opens in the default browser.
    enum Page: String {
        case website = "https://jasemk.github.io/diptych/"
        case shortcuts = "https://jasemk.github.io/diptych/#shortcuts"
        case issues = "https://github.com/JaseMK/diptych/issues"
        case project = "https://github.com/JaseMK/diptych"
    }

    static func show() {
        guard let source = Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "md") else {
            NSSound.beep()   // e.g. running straight from `swift run`, without an app bundle
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Diptych", isDirectory: true)
        let copy = folder.appendingPathComponent("Acknowledgements.md")

        do {
            // If it's already open, just bring it forward; otherwise refresh the copy from the bundle.
            if NSDocumentController.shared.document(for: copy) == nil {
                let files = FileManager.default
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                if files.fileExists(atPath: copy.path) {
                    try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copy.path)
                    try files.removeItem(at: copy)
                }
                try files.copyItem(at: source, to: copy)
                try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: copy.path)
            }
        } catch {
            NSApp.presentError(error)
            return
        }

        Task { @MainActor in
            do {
                _ = try await NSDocumentController.shared.openDocument(withContentsOf: copy, display: true)
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    static func open(_ page: Page) {
        guard let url = URL(string: page.rawValue) else { return }
        NSWorkspace.shared.open(url)
    }
}
