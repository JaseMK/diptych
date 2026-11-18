import Foundation
import Testing
@testable import DiptychCore

@Suite struct ExportStylesheetFilterTests {
    @Test func katexCSSIsKeptOutOfExports() {
        let files: [(name: String, css: String)] = [
            ("vendor/gh-markdown.css", "m"),
            ("vendor/katex/katex.min.css", "@font-face{src:url(fonts/KaTeX_Main-Regular.woff2)}"),
            ("preview.css", "p"),
            ("print.css", "x"),
        ]
        let sheets = ExportDocument.orderedStylesheets(files)
        #expect(sheets.map(\.name) == ["vendor/gh-markdown.css", "preview.css", "print.css"])
        #expect(!sheets.contains { $0.css.contains("KaTeX") })
    }

    @Test func otherVendorCSSStillIncluded() {
        let sheets = ExportDocument.orderedStylesheets([("vendor/katex-notes.css", "k"), ("preview.css", "p")])
        #expect(sheets.map(\.name) == ["vendor/katex-notes.css", "preview.css"])
    }
}
