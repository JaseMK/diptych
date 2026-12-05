import AppKit
import UniformTypeIdentifiers
import WebKit
import DiptychCore

/// File ▸ Export as HTML…, Export as PDF… and Print… (PLAN.md §3.5).
///
/// All three work whatever the preview pane is doing: HTML export only needs the web view's JavaScript,
/// and PDF/print use the live web view when it is visible and otherwise an off-screen copy of the page.
@MainActor
enum Exporter {
    // MARK: - Public surface (PLAN.md §3.5)

    static func exportHTML(markdown: String, preview: PreviewController, documentURL: URL?, window: NSWindow?) {
        let panel = savePanel(type: .html, extension: "html", documentURL: documentURL)
        present(panel, in: window) { url in
            do {
                try await writeHTML(markdown: markdown, preview: preview, documentURL: documentURL, to: url)
            } catch {
                report(error, action: "export HTML", window: window)
            }
        }
    }

    static func exportPDF(preview: PreviewController, documentURL: URL?, window: NSWindow?) {
        let panel = savePanel(type: .pdf, extension: "pdf", documentURL: documentURL)
        present(panel, in: window) { url in
            do {
                try await writePDF(preview: preview, documentURL: documentURL, to: url, window: window)
            } catch {
                report(error, action: "export PDF", window: window)
            }
        }
    }

    static func print(preview: PreviewController, window: NSWindow?) {
        Task { @MainActor in
            do {
                let info = makePrintInfo(saveTo: nil, slideSize: preview.slideSize)
                _ = try await runPrintOperation(preview: preview, info: info, showsPanel: true, window: window)
            } catch {
                report(error, action: "print", window: window)
            }
        }
    }

    // MARK: - HTML

    /// Builds the standalone page and writes it atomically.
    static func writeHTML(markdown: String, preview: PreviewController, documentURL: URL?, to url: URL) async throws {
        let html: String
        if let deck = try await preview.exportSlideDeck(for: markdown) {
            // A Marp deck (issue #4): Marp's CSS and runtime, no Diptych style.
            html = ExportStyles.slideDeckPage(title: displayName(for: documentURL), slidesHTML: deck.html,
                                              css: deck.css, slideSize: preview.slideSize)
        } else {
            let body = try await preview.exportBodyHTML(for: markdown)
            html = ExportStyles.standalonePage(title: displayName(for: documentURL), bodyHTML: body)
        }
        try Data(html.utf8).write(to: url, options: .atomic)
    }

    // MARK: - PDF and print

    /// Writes a paginated PDF (A4 or Letter by region, 18 mm margins) without showing any panel.
    static func writePDF(preview: PreviewController, documentURL: URL?, to url: URL, window: NSWindow?) async throws {
        let info = makePrintInfo(saveTo: url, slideSize: preview.slideSize)
        let ok = try await runPrintOperation(preview: preview, info: info, showsPanel: false, window: window)
        if !ok { throw ExportError.printFailed }
    }

    /// Runs a print operation for the preview, choosing the live web view or an off-screen copy.
    /// Returns whether the operation completed successfully (false when the user cancelled the panel).
    private static func runPrintOperation(preview: PreviewController, info: NSPrintInfo,
                                          showsPanel: Bool, window: NSWindow?) async throws -> Bool {
        let paper = info.paperSize
        let contentWidth = paper.width - info.leftMargin - info.rightMargin

        // The live view prints fine only when it is on screen with a real size and no page zoom.
        let live = preview.webView
        let canUseLive = live.window != nil && !live.isHiddenOrHasHiddenAncestor
            && live.bounds.width > 100 && live.bounds.height > 100 && live.pageZoom == 1

        var offscreen: OffscreenPreview?
        let target: WKWebView
        if canUseLive {
            target = live
        } else {
            let off = OffscreenPreview(documentFolder: preview.documentURL?.deletingLastPathComponent(),
                                       size: NSSize(width: contentWidth, height: paper.height - info.topMargin - info.bottomMargin))
            off.blocksRemoteContent = preview.remoteContent.isBlocking   // same as the window (PLAN.md §11.2)
            try await off.load(markdown: preview.currentMarkdown ?? "")
            offscreen = off
            target = off.webView
        }
        defer { offscreen?.close() }

        // Printing is always light: have the page re-draw Mermaid diagrams with the light theme first
        // (and put them back afterwards in the live view). Failures are harmless.
        _ = try? await target.callAsyncJavaScript("return await Diptych.preparePrint()", contentWorld: .page)
        defer {
            if canUseLive { live.evaluateJavaScript("Diptych.endPrint()", completionHandler: nil) }
        }

        let operation = target.printOperation(with: info)
        operation.showsPrintPanel = showsPanel
        operation.showsProgressPanel = false
        operation.jobTitle = displayName(for: preview.documentURL)
        // WKWebView paginates to its print operation's view frame: give it the printable page size.
        operation.view?.frame = NSRect(x: 0, y: 0, width: contentWidth,
                                       height: paper.height - info.topMargin - info.bottomMargin)

        let hostWindow = window ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible })
        guard let hostWindow else { throw ExportError.noWindow }
        return await PrintRunner().run(operation, in: hostWindow)
    }

    /// Print settings shared by PDF export and the print panel: paper by region, 18 mm margins.
    /// A Marp deck (issue #4) prints one slide per page instead: the paper is the slide, with no margins.
    private static func makePrintInfo(saveTo url: URL?, slideSize: SlideSize? = nil) -> NSPrintInfo {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        let paper = PaperSize.forRegion(Locale.current.region?.identifier)
        info.paperSize = NSSize(width: paper.width, height: paper.height)
        info.orientation = .portrait
        info.topMargin = PaperSize.exportMargin
        info.bottomMargin = PaperSize.exportMargin
        info.leftMargin = PaperSize.exportMargin
        info.rightMargin = PaperSize.exportMargin
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.scalingFactor = 1
        if let slideSize {
            let page = slideSize.pageSize
            info.orientation = page.width > page.height ? .landscape : .portrait
            info.paperSize = NSSize(width: page.width, height: page.height)   // after the orientation, which may swap it
            info.topMargin = 0
            info.bottomMargin = 0
            info.leftMargin = 0
            info.rightMargin = 0
        }
        if let url {
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        }
        return info
    }

    // MARK: - Panels and errors

    private static func savePanel(type: UTType, extension ext: String, documentURL: URL?) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = "\(displayName(for: documentURL)).\(ext)"
        if let folder = documentURL?.deletingLastPathComponent() {
            panel.directoryURL = folder
        }
        return panel
    }

    private static func present(_ panel: NSSavePanel, in window: NSWindow?, onChoose: @escaping @MainActor (URL) async -> Void) {
        let completion: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await onChoose(url) }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private static func displayName(for documentURL: URL?) -> String {
        guard let documentURL else { return "Untitled" }
        let name = documentURL.deletingPathExtension().lastPathComponent
        return name.isEmpty ? "Untitled" : name
    }

    private static func report(_ error: Error, action: String, window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could not \(action)."
        alert.informativeText = error.localizedDescription
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

enum ExportError: LocalizedError {
    case printFailed
    case noWindow

    var errorDescription: String? {
        switch self {
        case .printFailed: return "The print operation did not complete."
        case .noWindow: return "There is no window to run the print operation in."
        }
    }
}

/// Bridges `NSPrintOperation.runModal(for:delegate:didRun:contextInfo:)` to async/await.
///
/// AppKit calls the `didRun` selector on a background thread (the one running the print job), so the
/// callback is deliberately not main-actor isolated; resuming a continuation is thread-safe.
private final class PrintRunner: NSObject, @unchecked Sendable {
    private nonisolated(unsafe) var continuation: CheckedContinuation<Bool, Never>?

    @MainActor
    func run(_ operation: NSPrintOperation, in window: NSWindow) async -> Bool {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            operation.runModal(for: window, delegate: self,
                               didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
        }
    }

    @objc nonisolated func printOperationDidRun(_ operation: NSPrintOperation, success: Bool,
                                                contextInfo: UnsafeMutableRawPointer?) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: success)
    }
}
