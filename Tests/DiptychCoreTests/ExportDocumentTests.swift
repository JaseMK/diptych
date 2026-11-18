import Foundation
import Testing
@testable import DiptychCore

@Suite struct ExportDocumentTests {
    @Test func structure() {
        let doc = ExportDocument(
            title: "My Doc",
            bodyHTML: "<h1 id=\"hi\">Hi</h1>",
            stylesheets: [.init(name: "a.css", css: "body{margin:0}")]
        )
        let html = doc.render()
        #expect(html.hasPrefix("<!DOCTYPE html>"))
        #expect(html.contains("<meta charset=\"utf-8\">"))
        #expect(html.contains("<meta name=\"viewport\""))
        #expect(html.contains("<title>My Doc</title>"))
        #expect(html.contains("<style data-source=\"a.css\">\nbody{margin:0}\n</style>"))
        #expect(html.contains("<article id=\"content\" class=\"markdown-body\">\n<h1 id=\"hi\">Hi</h1>\n</article>"))
        // Styles come before the body.
        let styleIndex = html.range(of: "<style")!.lowerBound
        let bodyIndex = html.range(of: "<body>")!.lowerBound
        #expect(styleIndex < bodyIndex)
        #expect(html.hasSuffix("</html>\n"))
    }

    @Test func titleIsEscaped() {
        let html = ExportDocument(title: "</title><script>alert(1)</script>&", bodyHTML: "").render()
        #expect(!html.contains("<script>"))
        #expect(html.contains("<title>&lt;/title&gt;&lt;script&gt;alert(1)&lt;/script&gt;&amp;</title>"))
    }

    @Test func styleContentCannotBreakOut() {
        let evil = "a{color:red}</style><script>alert(1)</script><STYLE>b{}</StYlE>"
        let html = ExportDocument(
            title: "t", bodyHTML: "<p>x</p>",
            stylesheets: [.init(name: "evil.css", css: evil), .init(name: "ok.css", css: "p{}")]
        ).render()
        // Exactly one closing tag per sheet: nothing in the CSS closed its element.
        #expect(html.components(separatedBy: "</style>").count - 1 == 2)
        #expect(!html.lowercased().contains("</style><script>"))
        #expect(html.contains("<\\/style><script>"))   // neutralised, now inside the CSS text
    }

    @Test func mediaAttributeAndAttributeEscaping() {
        let html = ExportDocument(
            title: "t", bodyHTML: "",
            stylesheets: [.init(name: "we\"ird.css", css: "x{}", media: "print")]
        ).render()
        #expect(html.contains("<style data-source=\"we&quot;ird.css\" media=\"print\">"))
    }

    @Test func emptyStylesheetsAreSkipped() {
        let html = ExportDocument(title: "t", bodyHTML: "", stylesheets: [.init(name: "e.css", css: "")]).render()
        #expect(!html.contains("<style"))
    }

    @Test func unicodeBodySurvives() {
        let html = ExportDocument(title: "日本語 ✓", bodyHTML: "<p>héllo 🌍</p>").render()
        #expect(html.contains("日本語 ✓"))
        #expect(html.contains("héllo 🌍"))
    }

    @Test func ordersStylesheets() {
        let files: [(name: String, css: String)] = [
            ("print.css", "p"),
            ("preview.css", "v"),
            ("vendor/github-dark.min.css", "d"),
            ("vendor/github-markdown.css", "m"),
            ("vendor/github.min.css", "l"),
            ("vendor/highlight.min.js", "not css"),
            ("vendor/VENDOR.md", "nope"),
        ]
        let sheets = ExportDocument.orderedStylesheets(files)
        #expect(sheets.map(\.name) == [
            "vendor/github-markdown.css",
            "vendor/github.min.css",
            "vendor/github-dark.min.css",
            "preview.css",
            "print.css",
        ])
        #expect(sheets[0].media == nil)
        #expect(sheets[1].media == nil)
        #expect(sheets[2].media == "screen and (prefers-color-scheme: dark)")
        #expect(sheets[3].media == nil)
        #expect(sheets[4].media == "print")
    }

    @Test func ordersWorkstreamAFileNames() {
        let files: [(name: String, css: String)] = [
            ("preview.css", "v"), ("print.css", "p"),
            ("vendor/hljs-dark.min.css", "d"), ("vendor/hljs-light.min.css", "l"), ("vendor/gh-markdown.css", "m"),
        ]
        let sheets = ExportDocument.orderedStylesheets(files)
        #expect(sheets.map(\.name) == [
            "vendor/gh-markdown.css", "vendor/hljs-light.min.css", "vendor/hljs-dark.min.css", "preview.css", "print.css",
        ])
        #expect(sheets[1].media == "print, screen and (prefers-color-scheme: light)")
        #expect(sheets[2].media == "screen and (prefers-color-scheme: dark)")
    }

    @Test func orderingDegradesGracefully() {
        #expect(ExportDocument.orderedStylesheets([]).isEmpty)
        let only = ExportDocument.orderedStylesheets([("preview.css", "x")])
        #expect(only.count == 1)
    }
}
