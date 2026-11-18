import AppKit
import DiptychCore

/// File and alert helpers for pasted and dropped images and files. Pure naming and path logic lives in
/// `DiptychCore.ImageAssets`; this only touches the file system and AppKit.
@MainActor
enum EditorMedia {
    /// PNG data for a bitmap on the pasteboard (PNG as is; TIFF and friends converted), or nil.
    static func pngData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        if let tiff = pasteboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) {
            return rep.representation(using: .png, properties: [:])
        }
        return nil
    }

    /// Saves a pasted bitmap next to the document as `<docname>-image-<timestamp>.png` and returns the
    /// Markdown for it.
    static func saveImage(png: Data, documentURL: URL, now: Date = Date()) throws -> String {
        let folder = documentURL.deletingLastPathComponent()
        let docName = documentURL.deletingPathExtension().lastPathComponent
        let base = ImageAssets.pastedImageName(documentName: docName, date: now)
        let name = ImageAssets.uniqueName(base) { exists(folder, $0) }
        let destination = folder.appendingPathComponent(name)
        try png.write(to: destination, options: .withoutOverwriting)
        return ImageAssets.imageMarkdown(relativePath: ImageAssets.relativePath(from: folder, to: destination))
    }

    /// Markdown for dropped files, one item per line. Images outside the document's folder are copied into
    /// it under their own name (never overwriting: `-2`, `-3`, … is appended); images already inside the
    /// folder tree are linked in place. Other files are linked where they are.
    static func markdown(forDropped files: [URL], documentURL: URL) throws -> String {
        let folder = documentURL.deletingLastPathComponent().resolvingSymlinksInPath()
        var items: [String] = []
        var copied: [URL] = []
        // All or nothing: if a later copy fails, remove the copies already made so no orphans are left.
        defer { if items.count < files.count { for url in copied { try? FileManager.default.removeItem(at: url) } } }
        for file in files {
            let source = file.resolvingSymlinksInPath()
            if ImageAssets.isImageFile(source) {
                var target = source
                if !isInside(source, folder) {
                    let name = ImageAssets.uniqueName(source.lastPathComponent) { exists(folder, $0) }
                    target = folder.appendingPathComponent(name)
                    try FileManager.default.copyItem(at: source, to: target)
                    copied.append(target)
                }
                items.append(ImageAssets.imageMarkdown(relativePath: ImageAssets.relativePath(from: folder, to: target)))
            } else {
                items.append(ImageAssets.linkMarkdown(name: source.lastPathComponent,
                                                      relativePath: ImageAssets.relativePath(from: folder, to: source)))
            }
        }
        return items.joined(separator: "\n")
    }

    private static func exists(_ folder: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    private static func isInside(_ file: URL, _ folder: URL) -> Bool {
        let f = folder.standardizedFileURL.pathComponents
        let p = file.standardizedFileURL.pathComponents
        return p.count > f.count && Array(p[0..<f.count]) == f
    }

    // MARK: Alerts

    static func presentSaveFirst(in window: NSWindow?) {
        present(message: "Save the document first",
                detail: "Pasted and dropped images and files are stored next to the document, so it needs a place on disk. Save it, then try again.",
                in: window)
    }

    static func present(error: Error, in window: NSWindow?) {
        present(message: "Couldn't add the file", detail: error.localizedDescription, in: window)
    }

    private static func present(message: String, detail: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
