import Foundation

/// Builds a standalone HTML page from rendered body HTML plus inlined CSS (PLAN.md §4, workstream C).
public struct ExportDocument: Equatable, Sendable {
    /// One inlined stylesheet. `media` is an optional media query for the `<style media="…">` attribute.
    public struct Stylesheet: Equatable, Sendable {
        public var name: String
        public var css: String
        public var media: String?

        public init(name: String, css: String, media: String? = nil) {
            self.name = name
            self.css = css
            self.media = media
        }
    }

    public var title: String
    public var bodyHTML: String
    public var stylesheets: [Stylesheet]
    public var language: String
    /// The preview style, written as `data-style` on `<html>` so the built-in style's scoped rules apply
    /// (PLAN.md §11.1). nil writes no attribute.
    public var style: StyleID?

    public init(title: String, bodyHTML: String, stylesheets: [Stylesheet] = [], language: String = "en",
                style: StyleID? = nil) {
        self.title = title
        self.bodyHTML = bodyHTML
        self.stylesheets = stylesheets
        self.language = language
        self.style = style
    }

    /// The complete HTML document.
    public func render() -> String {
        var out = ""
        out += "<!DOCTYPE html>\n"
        var htmlAttributes = "lang=\"\(Self.escapeAttribute(language))\""
        if let style { htmlAttributes += " data-style=\"\(Self.escapeAttribute(style.dataStyleAttribute))\"" }
        out += "<html \(htmlAttributes)>\n<head>\n"
        out += "<meta charset=\"utf-8\">\n"
        out += "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
        out += "<meta name=\"color-scheme\" content=\"light dark\">\n"
        out += "<meta name=\"generator\" content=\"Diptych\">\n"
        out += "<title>\(Self.escapeHTML(title))</title>\n"
        for sheet in stylesheets where !sheet.css.isEmpty {
            var attributes = " data-source=\"\(Self.escapeAttribute(sheet.name))\""
            if let media = sheet.media, !media.isEmpty {
                attributes += " media=\"\(Self.escapeAttribute(media))\""
            }
            out += "<style\(attributes)>\n\(Self.escapeStyleContent(sheet.css))\n</style>\n"
        }
        out += "</head>\n<body>\n"
        out += "<article id=\"content\" class=\"markdown-body\">\n\(bodyHTML)\n</article>\n"
        out += "</body>\n</html>\n"
        return out
    }

    // MARK: - Escaping

    /// Escapes text for use as HTML element content.
    public static func escapeHTML(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            default: result.append(character)
            }
        }
        return result
    }

    /// Escapes text for use inside a double-quoted HTML attribute.
    public static func escapeAttribute(_ text: String) -> String {
        escapeHTML(text).replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Makes CSS safe to place inside `<style>…</style>`: nothing in it can close the element early.
    public static func escapeStyleContent(_ css: String) -> String {
        css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
    }

    // MARK: - Choosing and ordering bundled CSS

    /// Orders and classifies the CSS files found in the bundled preview folder.
    ///
    /// Files are identified by name only, so this degrades gracefully when files are missing or renamed:
    /// - `*markdown*` (e.g. `gh-markdown.css`) comes first, unconditionally;
    /// - other vendor CSS (syntax-highlight themes) follows; a theme with `dark` in its name only
    ///   applies on screen in dark mode, and one with `light` only in light mode, so the two never fight;
    /// - `vendor/katex/` CSS is left out (live preview only; exports use MathML);
    /// - the app's own CSS (`preview.css`, …) comes next;
    /// - built-in styles (`styles/*.css`, PLAN.md §11.1) follow, whatever their names say;
    /// - `*print*` CSS comes last and is scoped to `media="print"`.
    ///
    /// - Parameter files: `name` is the path relative to the preview folder, e.g. `vendor/github-dark.min.css`.
    public static func orderedStylesheets(_ files: [(name: String, css: String)]) -> [Stylesheet] {
        struct Ranked { var rank: Int; var sheet: Stylesheet }
        var ranked: [Ranked] = []

        for file in files {
            let lower = file.name.lowercased()
            guard lower.hasSuffix(".css") else { continue }
            // KaTeX's stylesheet and fonts serve the live preview only; exports carry MathML.
            if lower.hasPrefix("vendor/katex/") { continue }
            let base = (lower as NSString).lastPathComponent
            let isVendor = lower.hasPrefix("vendor/")

            var media: String?
            let rank: Int
            if lower.hasPrefix(builtInStylesFolder) {
                rank = 4
            } else if base.contains("print") {
                media = "print"
                rank = 5
            } else if base.contains("dark") {
                media = "screen and (prefers-color-scheme: dark)"
                rank = 2
            } else if base.contains("light") {
                media = "print, screen and (prefers-color-scheme: light)"
                rank = 1
            } else if base.contains("markdown") {
                rank = 0
            } else if isVendor {
                rank = 1
            } else {
                rank = 3
            }
            ranked.append(Ranked(rank: rank, sheet: Stylesheet(name: file.name, css: file.css, media: media)))
        }

        return ranked
            .sorted { ($0.rank, $0.sheet.name) < ($1.rank, $1.sheet.name) }
            .map(\.sheet)
    }

    /// Folder of the built-in styles inside the preview resources (lowercase, with the trailing slash).
    static let builtInStylesFolder = "styles/"

    /// The style sheets for an export in `style` (PLAN.md §11.1): the bundled sheets (already ordered) with
    /// only the chosen built-in style kept, then the user style's CSS, if any, last of all.
    ///
    /// - Parameters:
    ///   - bundled: the result of `orderedStylesheets`.
    ///   - userCSS: the text of the user style's file; nil (or a built-in style) adds nothing.
    public static func stylesheets(_ bundled: [Stylesheet], for style: StyleID, userCSS: String?) -> [Stylesheet] {
        let keep = style.builtInStylesheetPath?.lowercased()
        var sheets = bundled.filter { sheet in
            let lower = sheet.name.lowercased()
            return !lower.hasPrefix(builtInStylesFolder) || lower == keep
        }
        if let name = style.userFileName, let userCSS {
            sheets.append(Stylesheet(name: "Styles/\(name)", css: userCSS))
        }
        return sheets
    }
}
