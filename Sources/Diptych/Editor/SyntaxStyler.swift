import AppKit
import DiptychCore

/// Turns `HighlightToken`s into text attributes.
///
/// Colours are dynamic `NSColor`s, so appearance changes need no restyling. Attributes are written
/// straight into the text storage (never through the text view), so styling registers no undo, does not
/// touch the document's edited state and does not fire `textDidChange`. Fonts have to live in the
/// storage because temporary attributes cannot change layout (heading size, bold).
@MainActor
final class SyntaxStyler {
    private(set) var fontSize: CGFloat
    private(set) var baseFont: NSFont
    private(set) var baseAttributes: [NSAttributedString.Key: Any] = [:]
    private var fontCache: [FontKey: NSFont] = [:]
    private let paragraphStyle: NSParagraphStyle

    private struct FontKey: Hashable {
        var size: CGFloat
        var bold: Bool
    }

    /// Comfortable reading line height, relative to the font's natural height.
    static let lineHeightMultiple: CGFloat = 1.25

    // MARK: Palette (all dynamic)

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let dimmed = NSColor.secondaryLabelColor
    static let codeBackground = dynamic(light: NSColor(white: 0, alpha: 0.06), dark: NSColor(white: 1, alpha: 0.10))
    static let codeForeground = dynamic(
        light: NSColor(srgbRed: 0.72, green: 0.16, blue: 0.36, alpha: 1),
        dark: NSColor(srgbRed: 1.0, green: 0.55, blue: 0.67, alpha: 1))
    static let fenceForeground = dynamic(
        light: NSColor(srgbRed: 0.20, green: 0.25, blue: 0.33, alpha: 1),
        dark: NSColor(srgbRed: 0.80, green: 0.84, blue: 0.90, alpha: 1))
    static let linkText = NSColor.linkColor
    static let linkURL = dynamic(
        light: NSColor(srgbRed: 0.25, green: 0.45, blue: 0.62, alpha: 1),
        dark: NSColor(srgbRed: 0.55, green: 0.72, blue: 0.86, alpha: 1))
    static let quoteMarker = dynamic(
        light: NSColor(srgbRed: 0.12, green: 0.50, blue: 0.25, alpha: 1),
        dark: NSColor(srgbRed: 0.45, green: 0.82, blue: 0.55, alpha: 1))
    static let listMarker = dynamic(
        light: NSColor(srgbRed: 0.80, green: 0.38, blue: 0.0, alpha: 1),
        dark: NSColor(srgbRed: 1.0, green: 0.65, blue: 0.30, alpha: 1))
    static let htmlTag = dynamic(
        light: NSColor(srgbRed: 0.0, green: 0.46, blue: 0.50, alpha: 1),
        dark: NSColor(srgbRed: 0.40, green: 0.82, blue: 0.85, alpha: 1))
    static let imageColor = dynamic(
        light: NSColor(srgbRed: 0.50, green: 0.25, blue: 0.70, alpha: 1),
        dark: NSColor(srgbRed: 0.75, green: 0.60, blue: 0.95, alpha: 1))
    static let frontMatter = dynamic(
        light: NSColor(srgbRed: 0.35, green: 0.38, blue: 0.55, alpha: 1),
        dark: NSColor(srgbRed: 0.65, green: 0.70, blue: 0.90, alpha: 1))

    init(fontSize: CGFloat) {
        self.fontSize = fontSize
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = Self.lineHeightMultiple
        self.paragraphStyle = style
        self.baseFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        rebuildBase()
    }

    func setFontSize(_ size: CGFloat) {
        fontSize = size
        fontCache.removeAll()
        baseFont = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        rebuildBase()
    }

    private func rebuildBase() {
        baseAttributes = [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle,
        ]
    }

    private func font(size: CGFloat, bold: Bool) -> NSFont {
        let key = FontKey(size: size, bold: bold)
        if let f = fontCache[key] { return f }
        let f = NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
        fontCache[key] = f
        return f
    }

    private static func headingScale(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 1.40
        case 2: return 1.25
        case 3: return 1.12
        default: return 1.0
        }
    }

    // MARK: Applying

    private static let styleKeys: [NSAttributedString.Key] = [.backgroundColor, .strikethroughStyle, .obliqueness, .diptychCodeBlock]

    /// Resets `range` to the base look and applies `tokens` (outer tokens first) clipped to `range`.
    /// The caller wraps this in `beginEditing()`/`endEditing()` (or runs it inside `didProcessEditing`).
    ///
    /// Reset adds/removes only the keys this styler owns, so other attributes (such as the underline of
    /// marked text during input-method composition) survive.
    func apply(_ tokens: [HighlightToken], in range: NSRange, storage: NSTextStorage) {
        let length = storage.length
        let range = NSIntersectionRange(range, NSRange(location: 0, length: length))
        guard range.length > 0 else { return }
        for key in Self.styleKeys { storage.removeAttribute(key, range: range) }
        storage.addAttributes(baseAttributes, range: range)

        for token in tokens {
            let r = NSIntersectionRange(token.range, range)
            guard r.length > 0 else { continue }
            switch token.kind {
            case .heading(let level):
                storage.addAttribute(.font, value: font(size: (fontSize * Self.headingScale(level)).rounded(), bold: true), range: r)
            case .strong:
                // Keep the size of an enclosing heading.
                var size = fontSize
                if let f = storage.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont { size = f.pointSize }
                storage.addAttribute(.font, value: font(size: size, bold: true), range: r)
            case .emphasis:
                storage.addAttribute(.obliqueness, value: 0.2, range: r)
            case .strikethrough:
                storage.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: Self.dimmed,
                ], range: r)
            case .inlineCode:
                storage.addAttributes([
                    .backgroundColor: Self.codeBackground,
                    .foregroundColor: Self.codeForeground,
                ], range: r)
            case .fenceBody:
                // No per-glyph background (it looked ragged): EditorTextView paints full-width bands
                // behind every line carrying .diptychCodeBlock.
                storage.addAttributes([
                    .diptychCodeBlock: true,
                    .foregroundColor: Self.fenceForeground,
                ], range: r)
            case .fenceDelimiter:
                storage.addAttributes([.diptychCodeBlock: true, .foregroundColor: Self.dimmed], range: r)
            case .horizontalRule, .setextUnderline, .markup:
                storage.addAttribute(.foregroundColor, value: Self.dimmed, range: r)
            case .linkText, .autolink:
                storage.addAttribute(.foregroundColor, value: Self.linkText, range: r)
            case .linkURL:
                storage.addAttribute(.foregroundColor, value: Self.linkURL, range: r)
            case .image:
                storage.addAttribute(.foregroundColor, value: Self.imageColor, range: r)
            case .blockquoteMarker:
                storage.addAttribute(.foregroundColor, value: Self.quoteMarker, range: r)
            case .listMarker:
                storage.addAttribute(.foregroundColor, value: Self.listMarker, range: r)
            case .htmlTag:
                storage.addAttribute(.foregroundColor, value: Self.htmlTag, range: r)
            case .frontMatter:
                storage.addAttribute(.foregroundColor, value: Self.frontMatter, range: r)
            }
        }
    }
}

extension NSAttributedString.Key {
    /// Marks characters inside a fenced code block (delimiters included); drawn as a full-width band.
    static let diptychCodeBlock = NSAttributedString.Key("DiptychCodeBlock")
}
