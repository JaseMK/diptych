import Foundation
import DiptychCore

/// Reads the CSS bundled with the preview and wraps rendered HTML into a standalone page.
enum ExportStyles {
    /// All `*.css` files under the bundled `preview` folder (recursively), ordered by
    /// `ExportDocument.orderedStylesheets`. Missing folder or files simply yield fewer sheets.
    static func bundledStylesheets(root: URL? = Bundle.main.resourceURL?.appendingPathComponent("preview", isDirectory: true)) -> [ExportDocument.Stylesheet] {
        guard let root else { return [] }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else { return [] }
        let rootPath = root.standardizedFileURL.path
        var files: [(name: String, css: String)] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "css" {
            guard let css = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var relative = url.standardizedFileURL.path
            if relative.hasPrefix(rootPath + "/") { relative = String(relative.dropFirst(rootPath.count + 1)) }
            files.append((relative, css))
        }
        return ExportDocument.orderedStylesheets(files)
    }

    /// The finished standalone HTML page for `bodyHTML`.
    static func standalonePage(title: String, bodyHTML: String) -> String {
        ExportDocument(title: title, bodyHTML: bodyHTML, stylesheets: bundledStylesheets()).render()
    }
}
