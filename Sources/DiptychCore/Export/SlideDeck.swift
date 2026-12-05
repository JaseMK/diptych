import Foundation

/// Marp slides (issue #4): the slide size reported by the page, and the standalone HTML deck.

/// The size of one slide in CSS pixels (from its `<svg viewBox>`), e.g. 1280 × 720 for Marp's 16:9.
public struct SlideSize: Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init?(width: Double, height: Double) {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        self.width = width
        self.height = height
    }

    /// The paper size for one slide per page, in points (1 CSS pixel = 0.75 pt): 1280 × 720 px → 960 × 540 pt.
    public var pageSize: (width: Double, height: Double) { (width * 0.75, height * 0.75) }
}

/// `{type: "slide-size", width, height}` from preview.js after each render; no size when the document is
/// not a deck. Not part of `PreviewMessage` (PLAN.md §3.1), like `remote-content`.
public enum SlideSizeMessage: Equatable, Sendable {
    case deck(SlideSize)
    case notDeck

    public static let messageType = "slide-size"

    /// nil when `body` is not a slide-size message.
    public init?(body: Any) {
        guard let dict = body as? [String: Any], dict["type"] as? String == Self.messageType else { return nil }
        if let w = (dict["width"] as? NSNumber)?.doubleValue, let h = (dict["height"] as? NSNumber)?.doubleValue,
           let size = SlideSize(width: w, height: h) {
            self = .deck(size)
        } else {
            self = .notDeck
        }
    }

    public var size: SlideSize? {
        if case .deck(let size) = self { return size }
        return nil
    }
}

/// A standalone HTML page for a Marp deck: Marp's CSS, the slides stacked, and Marp's browser runtime
/// inlined (auto-scaling, and the WebKit polyfill for `<foreignObject>`). No Diptych style applies.
public struct SlideDeckExport: Equatable, Sendable {
    public var title: String
    /// Sanitised slides from `Diptych.slideDeckForExport` (`<div class="marpit">…</div>`).
    public var slidesHTML: String
    /// Marp's CSS for the deck (theme, directives, the deck's own styles).
    public var css: String
    /// `vendor/marp/marp-browser.js`; empty leaves the page without it (slides still show, unscaled text).
    public var runtimeJS: String
    /// When known, printing the exported page also gives one slide per page.
    public var slideSize: SlideSize?
    public var language: String

    public init(title: String, slidesHTML: String, css: String, runtimeJS: String,
                slideSize: SlideSize? = nil, language: String = "en") {
        self.title = title
        self.slidesHTML = slidesHTML
        self.css = css
        self.runtimeJS = runtimeJS
        self.slideSize = slideSize
        self.language = language
    }

    /// Layout of the page around the slides (Marp's own CSS styles the slides themselves).
    static func pageCSS(slideSize: SlideSize?) -> String {
        var css = """
        body { margin: 0; background: #e9e9eb; }
        div.marpit { padding: 24px; }
        div.marpit > svg[data-marpit-svg] { display: block; width: 100%; height: auto; margin: 0 0 24px; box-shadow: 0 1px 4px rgba(0, 0, 0, 0.25); }
        @media print {
          body { background: none; }
          div.marpit { padding: 0; }
          div.marpit > svg[data-marpit-svg] { margin: 0; box-shadow: none; break-inside: avoid; }
          div.marpit > svg[data-marpit-svg] ~ svg[data-marpit-svg] { break-before: page; page-break-before: always; }
          div.marpit * { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
        }
        """
        if let slideSize {
            css += "\n@page { size: \(Self.number(slideSize.width))px \(Self.number(slideSize.height))px; margin: 0; }"
        }
        return css
    }

    /// The complete HTML document.
    public func render() -> String {
        var out = ""
        out += "<!DOCTYPE html>\n"
        out += "<html lang=\"\(ExportDocument.escapeAttribute(language))\">\n<head>\n"
        out += "<meta charset=\"utf-8\">\n"
        out += "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
        out += "<meta name=\"generator\" content=\"Diptych\">\n"
        out += "<title>\(ExportDocument.escapeHTML(title))</title>\n"
        out += "<style data-source=\"marp\">\n\(ExportDocument.escapeStyleContent(css))\n</style>\n"
        out += "<style data-source=\"diptych-slides\">\n\(Self.pageCSS(slideSize: slideSize))\n</style>\n"
        out += "</head>\n<body>\n"
        out += "\(slidesHTML)\n"
        if !runtimeJS.isEmpty {
            out += "<script data-source=\"marp-browser\">\n\(Self.escapeScriptContent(runtimeJS))\n</script>\n"
        }
        out += "</body>\n</html>\n"
        return out
    }

    /// Makes JavaScript safe to place inside `<script>…</script>`: nothing in it can close the element early.
    public static func escapeScriptContent(_ js: String) -> String {
        js.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
