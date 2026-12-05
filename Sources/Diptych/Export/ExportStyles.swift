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

    /// The finished standalone HTML page for `bodyHTML`, in `style` (PLAN.md §11.1): `data-style` on `<html>`,
    /// only that built-in style's sheet, and a user style's CSS inlined last. Relative `url()`s in a user
    /// style are left as they are, so fonts beside it are not embedded.
    static func standalonePage(title: String, bodyHTML: String, style: StyleID = StyleLibrary.chosenStyle) -> String {
        let sheets = ExportDocument.stylesheets(bundledStylesheets(), for: style, userCSS: StyleLibrary.userCSS(for: style))
        return ExportDocument(title: title, bodyHTML: bodyHTML, stylesheets: sheets, style: style).render()
    }

    /// Marp's browser runtime (`vendor/marp/marp-browser.js`), inlined into exported decks (issue #4).
    /// Empty when the file is missing: the deck still shows, without auto-scaling.
    static func marpRuntime(root: URL? = Bundle.main.resourceURL?.appendingPathComponent("preview", isDirectory: true)) -> String {
        guard let url = root?.appendingPathComponent("vendor/marp/marp-browser.js") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// The standalone HTML page for a Marp deck (issue #4).
    static func slideDeckPage(title: String, slidesHTML: String, css: String, slideSize: SlideSize?) -> String {
        SlideDeckExport(title: title, slidesHTML: slidesHTML, css: css, runtimeJS: marpRuntime(), slideSize: slideSize).render()
    }
}
